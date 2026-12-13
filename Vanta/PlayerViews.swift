import SwiftUI

/// The player lives above the tabs. One web view moves between three places: the full player, the landscape full screen, and the mini bar.
struct PlayerLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var account: AccountStore
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var channelSheet: Channel?
    @State private var drag: CGFloat = 0
    @State private var dragX: CGFloat = 0   // Shorts: sideways drag (the whole screen follows the finger, then the player closes)
    @State private var shortAxis = 0        // Shorts: which way this drag was decided to go, so up/down and sideways are never mixed: 0 undecided, 1 vertical, 2 sideways
    @ObservedObject private var chCache = ChannelInfoCache.shared
    @State private var skipFx: SkipFx?           // double-tap skip: which side, how many seconds in a row
    @State private var heartAt: CGPoint?         // Shorts: where the double-tap heart pops up
    @State private var heartOn = false
    @State private var likeTick = 0
    @State private var tapIcon: String?          // Shorts: the play / pause mark that flashes after a tap
    @State private var fillZoom = false          // pinch out: the picture fills the screen (the bars are cropped), pinch in: back
    @State private var boosting = false          // touch and hold = 2x while the finger stays down
    @State private var preRate: Double = 1
    @State private var rise = false              // a first video rises out of the mini bar position instead of appearing
    @GestureState private var holding = false
    @State private var settingsOpen = false
    @State private var shortComments = false
    @State private var padFull = false // iPad cannot be rotated by the app: full screen is a layout change there

    var body: some View {
        // The reader keeps the safe area (so `safe` holds the real notch / home-bar insets); the content below is laid out on the whole screen and moved back by `safe`.
        GeometryReader { o in
            let safe = o.safeAreaInsets
            let W = o.size.width + safe.leading + safe.trailing, H = o.size.height + safe.top + safe.bottom
            let first = player.current?.short == true
            let full = player.expanded && (rise || first) // Shorts open at once; other videos rise from the mini bar
            let short = full && first // Shorts fill the screen top to bottom, swipe up = next
            let bgOpacity: Double = short ? max(0, 1 - Double(abs(dragX) / max(W, 1))) : 1 // the page behind shows while a Short slides sideways
            let landscape = (W > H && W < 1000) || (full && padFull) // iPad keeps the portrait-style page at any rotation unless asked for full screen
            let side = W >= 1000 && W > H && !landscape && !short // iPad held wide: video + title/comments on the left, related videos in a column on the right (like YouTube's tablet watch page)
            let portraitW: CGFloat = side ? (W * 0.66).rounded() : W
            let portraitH: CGFloat = side ? min(portraitW * 9 / 16, H - safe.top) : min(W * 9 / 16, H * 0.6) // wide iPad windows: the video stops at 60% of the height so the details stay readable (black bars at the sides)
            let fullW: CGFloat = landscape || short ? W : portraitW
            let fullH: CGFloat = landscape || short ? H : portraitH
            let fullY: CGFloat = landscape || short ? 0 : safe.top
            let miniY: CGFloat = (Self.tabBarTop(below: H / 2) ?? H - safe.bottom) - 58.5 // sits right on the real tab bar like YouTube's mini player (or on the home bar when there is none, e.g. iPad's side rail)
            let travel: CGFloat = max(1, miniY - fullY) // how far the video moves between the open page and the mini bar
            // 1 = open, 0 = mini bar; in between while a finger pulls the page down (or the mini bar up): the video, the page and the mini bar all follow it
            let t: CGFloat = Self.openness(full: full, short: short, drag: drag, travel: travel)
            let vw: CGFloat = mix(104, fullW, t)
            let vh: CGFloat = mix(58.5, fullH, t)
            let vx: CGFloat = mix(safe.leading, 0, t)
            let vy: CGFloat = mix(miniY, fullY, t)
            let miniFade: Double = max(0, 1 - Double(t) * 2.5)
            let opened = full || t > 0.001
            ZStack(alignment: .topLeading) {
                if opened {
                    Color.black.opacity(bgOpacity * Double(t)).ignoresSafeArea()
                    if !landscape && !short {
                        // the page under the video keeps its place and just rides down with the video's bottom edge, fading out
                        let slide = vy + vh - (safe.top + portraitH)
                        if side {
                            details(bottom: safe.bottom, related: false).padding(.top, safe.top + portraitH).padding(.trailing, W - portraitW).offset(y: slide).opacity(Double(t))
                            details(bottom: safe.bottom, main: false).padding(.top, safe.top).padding(.leading, portraitW).offset(y: slide).opacity(Double(t))
                        } else {
                            details(bottom: safe.bottom).padding(.top, safe.top + portraitH).offset(y: slide).opacity(Double(t))
                        }
                    }
                }
                if player.current != nil {
                    if t < 0.999 { // mini player: YouTube's flat bar behind video + title, a thin red progress line along its bottom edge
                        Rectangle().fill(YT.sheet).frame(width: W, height: 58.5).offset(x: 0, y: miniY).opacity(miniFade).allowsHitTesting(false)
                        MiniProgress(clock: player.clock).frame(width: W, height: 2).offset(x: 0, y: miniY + 56.5).opacity(miniFade).allowsHitTesting(false)
                    }
                    if short, drag != 0, let n = drag < 0 ? player.nextVideo : player.previousVideo { // the next (or previous) Short rides in under the finger
                        ShortThumb(video: n).frame(width: W, height: H).offset(x: dragX, y: (drag < 0 ? H : -H) + drag)
                    }
                    ZStack {
                        VideoSurface(webView: player.activeView).scaleEffect(fillZoom && full ? Self.fillScale(vw, vh) : 1)
                        if short, player.isLoading, !player.isPlaying, player.path != .failed, let v = player.current { ShortThumb(video: v) } // same picture that slid in, until the video starts
                        #if DEBUG
                        if player.demoStill, let v = player.current { Thumb(video: v, hq: true).frame(maxWidth: .infinity, maxHeight: .infinity).clipped() }
                        #endif
                        if player.adActive { adCover(small: t < 0.5) }
                        if player.path == .failed && t < 0.5 { ZStack { Color.black; Image(systemName: "exclamationmark.triangle").foregroundStyle(.white.opacity(0.7)) } }
                        if t > 0.999 { controls(landscape: landscape, short: short, safe: safe) }
                        if let f = skipFx, full, !short { skipOverlay(f, vw: vw, vh: vh) }
                        if boosting, full { boostPill(top: landscape ? max(safe.top, 12) : 0) }
                        if short, player.path != .failed, let p = heartAt { Image(systemName: "heart.fill").font(.system(size: 76)).foregroundStyle(.white).shadow(color: .black.opacity(0.4), radius: 8).scaleEffect(heartOn ? 1 : 0.4).opacity(heartOn ? 1 : 0).position(p).allowsHitTesting(false) }
                        if short, player.path != .failed, let icon = tapIcon { Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.white).frame(width: 76, height: 76).background(.black.opacity(0.45), in: Circle()).transition(.opacity).allowsHitTesting(false) }
                    }
                    .frame(width: vw, height: vh)
                    .clipShape(Rectangle())
                    .offset(x: vx + (short ? dragX : 0), y: vy + (short ? drag : 0))
                    // Global space: the view moves with the finger (offset), so a local translation would shrink while dragging and never pass the threshold.
                    .gesture(pull(full: full, short: short, landscape: landscape, W: W, H: H, travel: travel))
                    .simultaneousGesture(holdGesture, including: full && !short ? .all : .none)
                    .simultaneousGesture(MagnifyGesture().onEnded { v in pinched(v.magnification) }, including: full && !short ? .all : .none)
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in doubleTap(v.location, vw: vw, short: short) }, including: full ? .all : .none)
                    .onTapGesture { singleTap(full: full, short: short) }
                    .onChange(of: holding) { _, on in if on { startBoost() } else { stopBoost() } }
                    if t < 0.999 { miniBar(x: safe.leading + 104 + 12, y: miniY, h: 58.5, W: W, pull: pull(full: full, short: short, landscape: landscape, W: W, H: H, travel: travel)).opacity(miniFade).allowsHitTesting(t < 0.2) }
                }
            }
            .frame(width: W, height: H, alignment: .topLeading)
            .offset(x: -safe.leading, y: -safe.top)
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86), value: player.expanded)
            .allowsHitTesting(player.current != nil)
        }
        .sheet(isPresented: $settingsOpen) { PlayerSettingsSheet().environmentObject(player) }
        .sheet(isPresented: $shortComments) { shortCommentsSheet }
        .sheet(item: $channelSheet) { c in NavigationStack { ChannelView(channel: c).toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { channelSheet = nil } } } }.environmentObject(player).environmentObject(lib) }
        #if DEBUG
        .task(id: player.current?.id) { // simulator screenshots: -vanta.openQuality 1 opens the ⚙ sheet once the video has told which qualities it offers (-vanta.sheetPage 0|1|2|3 picks the page)
            guard UserDefaults.standard.integer(forKey: "vanta.openQuality") > 0, player.current != nil else { return }
            for _ in 0..<60 { if !player.qualityLevels.isEmpty { break }; try? await Task.sleep(nanoseconds: 1_000_000_000) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            settingsOpen = true
        }
        .task(id: player.current?.id) { // simulator screenshots: -vanta.fx N freezes a gesture state for the picture: 1 double-tap skip, 2 hold 2x, 3 pull to mini half way, 4 Short double-tap heart + pause mark, 6 mini bar pulled up
            let fx = UserDefaults.standard.integer(forKey: "vanta.fx")
            guard fx > 0, player.current != nil else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let b = UIScreen.main.bounds
            switch fx {
            case 1: skipFx = SkipFx(side: 1, total: 30, stamp: Date())
            case 2: boosting = true
            case 3: drag = 260
            case 4: heartAt = CGPoint(x: b.width / 2, y: b.height * 0.45); heartOn = true; tapIcon = "pause.fill"
            case 6: drag = -40
            default: break
            }
        }
        #endif
        .onChange(of: player.isPlaying) { _, _ in kick() }
        .onChange(of: player.current) { _, _ in showControls = true; channelSheet = nil; fillZoom = false; kick() } // a video picked inside the channel sheet must not stay hidden behind it
        .onChange(of: player.current == nil) { _, gone in // the first video rises from the mini bar position (YouTube's open animation); closing resets it
            if gone { rise = false; fillZoom = false; stopBoost() }
            else if !rise { withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)) { rise = true } }
        }
        .onChange(of: player.expanded) { _, on in if !on { padFull = false; fillZoom = false; stopBoost() } }
        .onAppear { rise = player.current != nil }
        .statusBarHidden(player.expanded && player.current != nil && (padFull || (UIDevice.current.userInterfaceIdiom == .phone && UIScreen.main.bounds.width > UIScreen.main.bounds.height)))
    }

    /// Top edge of the tab bar when it sits in the lower half of the window; nil when there is none there (hidden, or on top as on iPad).
    private static func tabBarTop(below y: CGFloat) -> CGFloat? {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        func find(_ v: UIView) -> UITabBar? { if let b = v as? UITabBar { return b }; for s in v.subviews { if let b = find(s) { return b } }; return nil }
        guard let bar = find(w), !bar.isHidden else { return nil }
        let top = bar.convert(bar.bounds, to: w).minY
        return top > y ? top : nil
    }

    // MARK: pieces
    private func adCover(small: Bool) -> some View {
        ZStack {
            Color.black
            VStack(spacing: small ? 0 : 14) {
                if small { ProgressView().tint(.white).controlSize(.small) }
                else {
                    // the app's own mark (same tile as the opening) instead of a bare spinner
                    Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(Brand.accent).frame(width: 64, height: 64)
                        .glassSurface(RoundedRectangle(cornerRadius: 20, style: .continuous)).accessibilityHidden(true)
                    Text("광고를 건너뛰는 중…").font(Pro.semibold.font(15)).foregroundStyle(.white)
                    Text("바로 이어서 볼 수 있어요").font(Pro.medium.font(13)).foregroundStyle(.white.opacity(0.75))
                    ProgressView().tint(Brand.accent)
                }
            }
        }
        .transition(.opacity)
    }

    /// Shorts: the first movement decides the direction for the whole drag. Sideways needs to be clearly sideways; everything else is up/down.
    private func shortDrag(_ t: CGSize) {
        if shortAxis == 0 { shortAxis = abs(t.width) > abs(t.height) * 1.3 ? 2 : 1 }
        if shortAxis == 2 { dragX = t.width }
        else { drag = (t.height < 0 ? player.hasNext : player.hasPrevious) ? t.height : t.height * 0.3 } // nothing further that way: the screen resists
    }

    private func endShortDrag(_ v: DragGesture.Value, W: CGFloat, H: CGFloat) {
        let axis = shortAxis; shortAxis = 0
        let go: Animation? = reduceMotion ? nil : .easeOut(duration: 0.22)
        if axis == 2 {
            let dx = v.translation.width
            if abs(dx) > 100 || abs(v.predictedEndTranslation.width) > W * 0.5 {
                withAnimation(go, completionCriteria: .logicallyComplete) { dragX = dx > 0 ? W : -W } completion: { player.close(); dragX = 0 }
            } else { withAnimation(reduceMotion ? nil : .snappy) { dragX = 0 } }
            return
        }
        let dy = v.translation.height, fly = v.predictedEndTranslation.height
        if (dy < -90 || fly < -300), player.hasNext {
            withAnimation(go, completionCriteria: .logicallyComplete) { drag = -H } completion: { player.next(); drag = 0 }
        } else if (dy > 90 || fly > 300), player.hasPrevious {
            withAnimation(go, completionCriteria: .logicallyComplete) { drag = H } completion: { player.previousShort(); drag = 0 }
        } else {
            if dy > 90 { player.previousShort() } // first Short: swipe down starts it over
            withAnimation(reduceMotion ? nil : .snappy) { drag = 0 }
        }
    }

    // MARK: gestures (the ones YouTube's iPhone app has on the player)
    /// 1 = the page is open, 0 = the mini bar; in between while a finger pulls.
    private static func openness(full: Bool, short: Bool, drag: CGFloat, travel: CGFloat) -> CGFloat {
        if short { return 1 }
        if full { return 1 - min(1, max(0, drag / travel)) }
        return min(1, max(0, -drag / travel))
    }

    /// Pinch out: how much the picture must grow so no black bar is left (a 16:9 picture inside the box).
    private static func fillScale(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
        let cw: CGFloat = min(w, h * 16 / 9)
        let ch: CGFloat = cw * 9 / 16
        return max(1, max(w / max(cw, 1), h / max(ch, 1)))
    }

    /// Drag on the video (or on the mini bar). Open page: pull down = the video shrinks into the mini bar, following the finger; up = full screen. Mini bar: pull up = it opens, following the finger.
    private func pull(full: Bool, short: Bool, landscape: Bool, W: CGFloat, H: CGFloat, travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                if holding { return } // holding for 2x is not a pull
                if short { shortDrag(v.translation) } else if !landscape { drag = v.translation.height }
            }
            .onEnded { v in
                if short { endShortDrag(v, W: W, H: H); return }
                endPull(v, full: full, landscape: landscape, travel: travel)
            }
    }

    private func endPull(_ v: DragGesture.Value, full: Bool, landscape: Bool, travel: CGFloat) {
        let dy = v.translation.height, fly = v.predictedEndTranslation.height
        let spring: Animation? = reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86)
        let back: Animation? = reduceMotion ? nil : .snappy
        if full {
            if landscape { if dy > 90 { rotate(toLandscape: false) }; withAnimation(back) { drag = 0 }; return }
            if dy > min(travel * 0.25, 160) || (dy > 40 && fly > 420) { withAnimation(spring) { player.expanded = false; drag = 0 } } // let go past a quarter of the way, or flick: it settles into the mini bar
            else {
                if dy < -90 { rotate(toLandscape: true) } // swipe up = full screen
                withAnimation(back) { drag = 0 }
            }
        } else {
            if -dy > min(travel * 0.2, 140) || (-dy > 30 && -fly > 350) { withAnimation(spring) { player.expanded = true; drag = 0 } }
            else { withAnimation(back) { drag = 0 } }
        }
    }

    /// Touch and hold = 2x while the finger stays down (YouTube's temporary speed-up). The state resets by itself if the touch is cancelled.
    private var holdGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.45, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($holding) { value, state, _ in
                if case .second(let done, _) = value, done { state = true }
            }
    }
    private func startBoost() {
        guard !boosting, player.isPlaying, player.path != .failed, player.current?.short != true else { return }
        boosting = true; preRate = player.rate; player.setRate(2)
    }
    private func stopBoost() {
        guard boosting else { return }
        boosting = false; player.setRate(preRate)
    }

    /// Pinch out = fill the screen (cuts the bars, and a little of the picture); pinch in = back to the whole picture.
    private func pinched(_ m: CGFloat) {
        if m > 1.1, !fillZoom { withAnimation(reduceMotion ? nil : .snappy) { fillZoom = true } }
        else if m < 0.9, fillZoom { withAnimation(reduceMotion ? nil : .snappy) { fillZoom = false } }
    }

    private func singleTap(full: Bool, short: Bool) {
        guard full else { player.expanded = true; return }
        if short { toggleWithMark(); return }
        if let f = skipFx, Date().timeIntervalSince(f.stamp) < 0.9 { skipTap(f.side); return } // after a double tap, single taps keep skipping the same way (YouTube)
        toggleControls()
    }

    private func doubleTap(_ p: CGPoint, vw: CGFloat, short: Bool) {
        guard player.path != .failed else { return }
        if short { likeByDoubleTap(p); return } // a Short: double tap = like
        let x = p.x / max(vw, 1)
        if x < 0.4 { skipTap(-1) } else if x > 0.6 { skipTap(1) } else { player.toggle() }
    }

    /// side -1 = back, +1 = forward; taps in a row add up (10, 20, 30 seconds).
    private func skipTap(_ side: Int) {
        let now = Date()
        var total = 10
        if let f = skipFx, f.side == side, now.timeIntervalSince(f.stamp) < 1.0 { total = f.total + 10 }
        player.skip(Double(side * 10))
        withAnimation(.easeOut(duration: 0.12)) { skipFx = SkipFx(side: side, total: total, stamp: now) }
        Task { try? await Task.sleep(nanoseconds: 800_000_000); if skipFx?.stamp == now { withAnimation(.easeOut(duration: 0.2)) { skipFx = nil } } }
    }

    private func likeByDoubleTap(_ p: CGPoint) {
        if let v = player.current, !lib.isLiked(v) { lib.toggleLiked(v) } // never un-likes: YouTube's double tap only adds
        heartAt = p; heartOn = false; likeTick += 1
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.5)) { heartOn = true }
        let tick = likeTick
        Task { try? await Task.sleep(nanoseconds: 650_000_000); if likeTick == tick { withAnimation(.easeOut(duration: 0.2)) { heartOn = false } } }
    }

    /// A Short: tap = pause / play, with the mark flashing in the middle.
    private func toggleWithMark() {
        guard player.path != .failed else { player.toggle(); return } // the retry still works, but no mark over the error text
        let mark = player.isPlaying ? "pause.fill" : "play.fill"
        player.toggle()
        withAnimation(.easeOut(duration: 0.12)) { tapIcon = mark }
        Task { try? await Task.sleep(nanoseconds: 600_000_000); withAnimation(.easeOut(duration: 0.25)) { tapIcon = nil } }
    }

    private func skipOverlay(_ f: SkipFx, vw: CGFloat, vh: CGFloat) -> some View {
        let dx: CGFloat = f.side < 0 ? -1 : 1
        return ZStack {
            Ellipse().fill(Color.white.opacity(0.16)).frame(width: vw * 0.62, height: vh * 1.5).offset(x: dx * vw * 0.42)
            VStack(spacing: 2) {
                Image(systemName: f.side < 0 ? "backward.fill" : "forward.fill").font(.system(size: 20))
                Text("\(f.total)초").font(Pro.semibold.font(14))
            }
            .foregroundStyle(.white).offset(x: dx * vw * 0.28)
        }
        .frame(width: vw, height: vh).allowsHitTesting(false).transition(.opacity)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: f.stamp)
    }

    private func boostPill(top: CGFloat) -> some View {
        VStack {
            Label("2배속으로 재생 중", systemImage: "forward.fill").font(Pro.semibold.font(13)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(minHeight: 44).background(.black.opacity(0.6), in: Capsule()).padding(.top, 12 + top)
            Spacer()
        }
        .allowsHitTesting(false).transition(.opacity)
        .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.7), trigger: boosting)
    }

    /// Full screen = turn the app to landscape (the layout already goes full bleed there); back = portrait.
    private func rotate(toLandscape: Bool) {
        if UIDevice.current.userInterfaceIdiom != .phone { withAnimation(reduceMotion ? nil : .snappy) { padFull = toLandscape }; return }
        guard let s = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        s.requestGeometryUpdate(.iOS(interfaceOrientations: toLandscape ? .landscape : .portrait)) { _ in }
    }

    private func toggleControls() { withAnimation(.easeOut(duration: 0.2)) { showControls.toggle() }; kick() }
    private func kick() {
        hideTask?.cancel()
        guard player.isPlaying, showControls else { return }
        hideTask = Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { showControls = false } } }
    }

    @ViewBuilder private func controls(landscape: Bool, short: Bool, safe: EdgeInsets) -> some View {
        let safeTop: CGFloat = landscape || short ? max(safe.top, 12) : 0 // a Short fills the screen, so the buttons must clear the notch / Dynamic Island
        let safeBottom: CGFloat = landscape || short ? safe.bottom : 0   // ...and the home bar
        ZStack {
            if player.path == .failed { failureView(top: safeTop) }
            else if player.path == .embed && showControls {
                VStack { Spacer(); Text("공식 플레이어로 재생 중 · 광고가 나올 수 있어요").font(Pro.medium.font(12)).padding(.horizontal, 12).padding(.vertical, 6).glassSurface(Capsule()).padding(.bottom, 44) }
            }
            if short && player.path != .failed && !player.adActive, let v = player.current {
                shortOverlay(v, bottom: (showControls || !player.isPlaying ? 84 : 28) + safeBottom) // always visible: who and what this Short is, and YouTube's right-hand buttons
            }
            if player.path != .failed && !player.adActive {
                if showControls || !player.isPlaying {
                    LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
                    VStack {
                        HStack(spacing: 10) {
                            roundButton("chevron.down", label: "작게") { player.expanded = false }
                            if landscape { Text(player.current?.title ?? "").font(Pro.semibold.font(15)).lineLimit(1).foregroundStyle(.white) }
                            Spacer()
                            if !short { roundButton(landscape ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", label: landscape ? "전체 화면 끝내기" : "전체 화면") { rotate(toLandscape: !landscape) } }
                            if player.path == .watch { roundButton("pip.enter", label: "화면 속 화면") { player.pip() } }
                            roundButton("gearshape", label: "설정") { settingsOpen = true }
                        }
                        .padding(.horizontal, 12).padding(.top, 8 + safeTop)
                        Spacer()
                        HStack(spacing: 18) {
                            roundButton("backward.end.fill", size: 18, label: "이전") { player.previous() }
                            roundButton("gobackward.10", size: 22, label: "10초 뒤로") { player.skip(-10) }
                            Button { player.toggle() } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 30)).foregroundStyle(.white)
                                    .frame(width: 68, height: 68).glassSurface(Circle(), interactive: true).contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(PressStyle()).accessibilityLabel(player.isPlaying ? "일시정지" : "재생")
                            roundButton("goforward.10", size: 22, label: "10초 앞으로") { player.skip(10) }
                            roundButton("forward.end.fill", size: 18, label: "다음 영상") { player.next() }.opacity(player.hasNext ? 1 : 0.35).disabled(!player.hasNext)
                        }
                        Spacer()
                        Scrubber(clock: player.clock).padding(.horizontal, 16).padding(.bottom, (landscape ? 18 : 8) + safeBottom)
                    }
                    .transition(.opacity)
                }
                if player.isLoading && player.isPlaying == false && player.position < 0.5 { ProgressView().tint(.white).controlSize(.large) }
            }
        }
        .padding(.leading, landscape ? safe.leading : 0).padding(.trailing, landscape ? safe.trailing : 0) // keep controls out from under the notch side
        .tint(.white)
    }

    private func failureView(top: CGFloat) -> some View {
        ZStack {
            Color.black.opacity(0.88)
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 22)).foregroundStyle(.white.opacity(0.8)).accessibilityHidden(true)
                Text(player.failure ?? "재생하지 못했어요").font(Pro.semibold.font(15)).foregroundStyle(.white).multilineTextAlignment(.center)
                Text("잠시 뒤 다시 시도하거나 다른 영상을 골라 보세요.").font(Pro.medium.font(13)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    // the height goes inside the label: a frame around a Button does not enlarge what it responds to
                    Button { player.retry() } label: { Text("다시 시도").frame(minWidth: 72, minHeight: 44) }.buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
                    Button { player.close() } label: { Text("닫기").frame(minWidth: 48, minHeight: 44) }.buttonStyle(.bordered).tint(.white)
                }
            }.padding(12)
            VStack { HStack { roundButton("chevron.down", label: "작게") { player.expanded = false }; Spacer() }.padding(.horizontal, 12).padding(.top, 8 + top); Spacer() }
        }
    }

    private func roundButton(_ symbol: String, size: CGFloat = 17, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44).glassSurface(Circle(), interactive: true)
        }
        .buttonStyle(PressStyle()).accessibilityLabel(label)
    }

    private func miniBar<G: Gesture>(x: CGFloat, y: CGFloat, h: CGFloat, W: CGFloat, pull: G) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(Pro.semibold.font(14)).lineLimit(1)
                Text(player.current?.channelName ?? "").font(Pro.medium.font(12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // the mini bar has a fixed height
            Spacer(minLength: 4)
            Button { player.toggle() } label: { Image(systemName: player.path == .failed ? "arrow.clockwise" : player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 44, height: 44) }
                .accessibilityLabel(player.path == .failed ? "다시 시도" : player.isPlaying ? "일시정지" : "재생")
            Button { player.close() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 44, height: 44).foregroundStyle(.secondary) }
                .accessibilityLabel("닫기")
        }
        .foregroundStyle(.primary)
        .padding(.trailing, 6)
        .frame(width: W - x - 12, height: h, alignment: .leading)
        .contentShape(Rectangle())
        .gesture(pull)
        .onTapGesture { player.expanded = true }
        .offset(x: x, y: y)
    }

    // MARK: Shorts overlay (YouTube's: right-hand buttons, channel + subscribe, title)
    private func shortOverlay(_ v: Video, bottom: CGFloat) -> some View {
        let ch = v.channelID.map { cid in Channel(id: cid, name: v.channelName, avatar: lib.subs.first { $0.id == cid }?.avatar ?? v.avatar ?? chCache.avatar(cid)) }
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                HStack(spacing: 10) {
                    ChannelAvatar(name: v.channelName, id: v.channelID, url: ch?.avatar, size: 32)
                    Text(v.channelName).font(Pro.semibold.font(14)).foregroundStyle(.white).oneLine()
                    if let ch { SubscribeButton(channel: ch) }
                }
                Text(v.title).font(Pro.medium.font(14)).lineLimit(2).foregroundStyle(.white)
            }
            .padding(.leading, 16).padding(.trailing, 76).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 18) {
                Spacer()
                railButton(lib.isLiked(v) ? "hand.thumbsup.fill" : "hand.thumbsup", "좋아요", on: lib.isLiked(v)) { lib.toggleLiked(v) }
                railButton(lib.isDisliked(v) ? "hand.thumbsdown.fill" : "hand.thumbsdown", "싫어요", on: lib.isDisliked(v)) { lib.toggleDisliked(v) }
                railButton("text.bubble", "댓글", on: false) { shortComments = true }
                ShareLink(item: v.shareURL) { railLabel("arrowshape.turn.up.right", "공유", on: false) }
            }
            .padding(.trailing, 8).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
    private func railButton(_ symbol: String, _ text: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { railLabel(symbol, text, on: on) }.buttonStyle(PressStyle()).accessibilityLabel(text)
    }
    private func railLabel(_ symbol: String, _ text: String, on: Bool) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).icon(24).frame(minWidth: 48, minHeight: 40)
            Text(text).font(Pro.medium.font(12))
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 3).frame(minWidth: 56, minHeight: 64).contentShape(Rectangle())
    }
    private var shortCommentsSheet: some View {
        NavigationStack {
            ScrollView {
                if let v = player.current, account.available { CommentsBlock(video: v).padding(16) }
                else { Text("댓글을 보려면 Google 로그인이 필요해요. 나 > 설정에서 로그인할 수 있어요.").font(Pro.medium.font(14)).foregroundStyle(.secondary).padding(24) }
            }
            .navigationTitle("댓글").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { shortComments = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: details under the video (YouTube's watch page: title, views and date, channel row, action pills, comments card, related cards)
    private func details(bottom: CGFloat, main: Bool = true, related: Bool = true) -> some View {
        ScrollView {
            if let v = player.current {
                VStack(alignment: .leading, spacing: 12) {
                    if main { VStack(alignment: .leading, spacing: 4) {
                        Text(v.title.isEmpty ? "불러오는 중…" : v.title).font(Pro.semibold.font(17, relativeTo: .headline)).foregroundStyle(YT.primary).lineLimit(2)
                        if !v.meta.isEmpty { Text(v.meta).font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(YT.secondary) }
                    }
                    .padding(.horizontal, 12).padding(.top, 12) }
                    if main, !v.channelName.isEmpty || v.channelID != nil {
                        let ch = v.channelID.map { cid in Channel(id: cid, name: v.channelName, avatar: lib.subs.first { $0.id == cid }?.avatar ?? v.avatar ?? chCache.avatar(cid)) }
                        (textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))) {
                            Button { if let ch { channelSheet = ch } } label: {
                                HStack(spacing: 10) {
                                    ChannelAvatar(name: v.channelName, id: v.channelID, url: ch?.avatar, size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(v.channelName).font(Pro.semibold.font(14)).oneLine().foregroundStyle(YT.primary)
                                        if let n = v.channelID.flatMap({ chCache.info[$0]?.subs }) { Text(n).font(Pro.medium.font(12)).foregroundStyle(YT.secondary).oneLine() }
                                    }
                                }
                            }.buttonStyle(.plain)
                            Spacer(minLength: 0)
                            if let ch { SubscribeButton(channel: ch) }
                        }
                        .padding(.horizontal, 12)
                    }
                    if main { actions(v); CommentsBlock(video: v).padding(.horizontal, 12) }
                    if related, !player.upNext.isEmpty {
                        // like YouTube's watch page: the related videos are the same big cards as the home feed
                        CardGrid { ForEach(player.upNext.prefix(25)) { VideoCard(video: $0, list: player.queue) } }.padding(.top, 8)
                    }
                }
                .padding(.bottom, 16)
                .task(id: v.channelID) { if let c = v.channelID { chCache.load(c, full: true) } }
            }
        }
        .contentMargins(.bottom, bottom + 12, for: .scrollContent) // the last row must clear the home bar
        .background(YT.bg)
    }

    /// YouTube's action pills, scrolling sideways: like | dislike, share, save, add to a playlist.
    private func actions(_ v: Video) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    Button { lib.toggleLiked(v) } label: { Image(systemName: lib.isLiked(v) ? "hand.thumbsup.fill" : "hand.thumbsup").icon(17).padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(PressStyle()).sensoryFeedback(.selection, trigger: lib.isLiked(v)).accessibilityLabel("좋아요")
                    Rectangle().fill(Color.white.opacity(0.25)).frame(width: 1, height: 24)
                    Button { lib.toggleDisliked(v) } label: { Image(systemName: lib.isDisliked(v) ? "hand.thumbsdown.fill" : "hand.thumbsdown").icon(17).padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(PressStyle()).sensoryFeedback(.selection, trigger: lib.isDisliked(v)).accessibilityLabel("싫어요")
                }
                .foregroundStyle(YT.primary).background(YT.surface, in: Capsule())
                ShareLink(item: v.shareURL) { chipLabel("arrowshape.turn.up.right", "공유", on: false) }
                chip(lib.isSaved(v) ? "bookmark.fill" : "bookmark", lib.isSaved(v) ? "저장됨" : "저장", on: lib.isSaved(v)) { lib.toggleSaved(v) }
                AddChip(video: v)
            }
            .padding(.horizontal, 12)
        }
    }
    private func chip(_ symbol: String, _ text: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(symbol, text, on: on) }.buttonStyle(PressStyle()).sensoryFeedback(.selection, trigger: on)
    }
    private func chipLabel(_ symbol: String, _ text: String, on: Bool) -> some View {
        Label(text, systemImage: symbol).font(Pro.medium.font(14)).foregroundStyle(on ? Brand.accent : YT.primary)
            .padding(.horizontal, 12).frame(minHeight: 44).background(YT.surface, in: Capsule()).contentShape(Capsule())
    }
}

/// Thin red line along the bottom of the mini player: how far the video is.
struct MiniProgress: View {
    @ObservedObject var clock: PlayerClock
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.2))
                Rectangle().fill(Brand.red).frame(width: g.size.width * min(1, max(0, clock.duration > 0 ? clock.position / clock.duration : 0)))
            }
        }
    }
}

struct AddChip: View {
    let video: Video
    @State private var open = false
    var body: some View {
        Button { open = true } label: {
            Label("재생목록", systemImage: "text.badge.plus").font(Pro.medium.font(14)).foregroundStyle(YT.primary)
                .padding(.horizontal, 12).frame(minHeight: 44).background(YT.surface, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .sheet(isPresented: $open) { AddToPlaylistSheet(video: video) }
    }
}

/// Drag to seek. While dragging, the time under the thumb is what you will get; the player only moves when you let go.
struct Scrubber: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var player: PlayerStore
    @ObservedObject var clock: PlayerClock
    @State private var dragging: Double?
    var body: some View {
        let dur = max(clock.duration, 1)
        let pos = dragging ?? clock.position
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.28))
                    Capsule().fill(Brand.red).frame(width: g.size.width * min(1, max(0, pos / dur)))
                    // YouTube's red knob rides the end of the bar and grows while it is held
                    Circle().fill(Brand.red).frame(width: dragging == nil ? 12 : 18, height: dragging == nil ? 12 : 18)
                        .offset(x: g.size.width * min(1, max(0, pos / dur)) - (dragging == nil ? 6 : 9))
                }
                .frame(height: dragging == nil ? 4 : 8).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragging = min(1, max(0, $0.location.x / g.size.width)) * dur }
                    .onEnded { v in player.seek(to: min(1, max(0, v.location.x / g.size.width)) * dur); dragging = nil })
                .animation(reduceMotion ? nil : .snappy(duration: 0.15), value: dragging == nil)
            }
            .frame(height: 40)
            HStack {
                Text(timeString(pos)).font(.system(size: 12, weight: .medium).monospacedDigit())
                Spacer()
                Text(timeString(clock.duration)).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.white.opacity(0.85))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("재생 위치")
        .accessibilityValue("\(timeString(pos)) / \(timeString(clock.duration))")
        .accessibilityAdjustableAction { d in player.skip(d == .increment ? 10 : -10) }
    }
}

/// Double-tap skip bookkeeping: which side, how many seconds in a row, when.
struct SkipFx: Equatable {
    var side: Int
    var total: Int
    var stamp: Date
}

/// Linear blend: t = 0 gives a, t = 1 gives b.
private func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
