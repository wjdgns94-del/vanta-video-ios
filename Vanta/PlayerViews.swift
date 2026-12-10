import SwiftUI

/// The player lives above the tabs. One web view moves between three places: the full player, the landscape full screen, and the mini bar.
struct PlayerLayer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @EnvironmentObject var account: AccountStore
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var channelSheet: Channel?
    @State private var drag: CGFloat = 0
    @State private var dragX: CGFloat = 0   // Shorts: sideways drag (the whole screen follows the finger, then the player closes)
    @State private var shortAxis = 0        // Shorts: which way this drag was decided to go, so up/down and sideways are never mixed: 0 undecided, 1 vertical, 2 sideways
    @ObservedObject private var chCache = ChannelInfoCache.shared
    @State private var flash: Double?
    @State private var settingsOpen = false
    @State private var shortComments = false
    @State private var padFull = false // iPad cannot be rotated by the app: full screen is a layout change there

    var body: some View {
        // The reader keeps the safe area (so `safe` holds the real notch / home-bar insets); the content below is laid out on the whole screen and moved back by `safe`.
        GeometryReader { o in
            let safe = o.safeAreaInsets
            let W = o.size.width + safe.leading + safe.trailing, H = o.size.height + safe.top + safe.bottom
            let full = player.expanded
            let short = full && player.current?.short == true // Shorts fill the screen top to bottom, swipe up = next
            let bgOpacity: Double = short ? max(0, 1 - Double(abs(dragX) / max(W, 1))) : 1 // the page behind shows while a Short slides sideways
            let landscape = (W > H && W < 1000) || (full && padFull) // iPad keeps the portrait-style page at any rotation unless asked for full screen
            let vw: CGFloat = full ? W : 104
            let portraitH: CGFloat = min(W * 9 / 16, H * 0.6) // wide iPad windows: the video stops at 60% of the height so the details stay readable (black bars at the sides)
            let fullH: CGFloat = landscape || short ? H : portraitH
            let vh: CGFloat = full ? fullH : 58.5
            let vx: CGFloat = full ? 0 : safe.leading
            let fullY: CGFloat = landscape || short ? 0 : safe.top
            let miniY: CGFloat = (Self.tabBarTop(below: H / 2) ?? H - safe.bottom) - 58.5 // sits right on the real tab bar like YouTube's mini player (or on the home bar when there is none, e.g. iPad's side rail)
            let vy: CGFloat = full ? fullY : miniY
            ZStack(alignment: .topLeading) {
                if full {
                    Color.black.opacity(bgOpacity).ignoresSafeArea()
                    if !landscape && !short {
                        details(bottom: safe.bottom).padding(.top, safe.top + portraitH)
                    }
                }
                if player.current != nil {
                    if !full { // mini player: YouTube's flat bar behind video + title, a thin red progress line along its bottom edge
                        Rectangle().fill(YT.sheet).frame(width: W, height: vh).offset(x: 0, y: vy).allowsHitTesting(false)
                        MiniProgress(clock: player.clock).frame(width: W, height: 2).offset(x: 0, y: vy + vh - 2).allowsHitTesting(false)
                    }
                    if short, drag != 0, let n = drag < 0 ? player.nextVideo : player.previousVideo { // the next (or previous) Short rides in under the finger
                        ShortThumb(video: n).frame(width: W, height: H).offset(x: dragX, y: (drag < 0 ? H : -H) + drag)
                    }
                    ZStack {
                        VideoSurface(webView: player.activeView)
                        if short, player.isLoading, !player.isPlaying, player.path != .failed, let v = player.current { ShortThumb(video: v) } // same picture that slid in, until the video starts
                        #if DEBUG
                        if player.demoStill, let v = player.current { Thumb(video: v, hq: true).frame(maxWidth: .infinity, maxHeight: .infinity).clipped() }
                        #endif
                        if player.adActive { adCover(small: !full) }
                        if player.path == .failed && !full { ZStack { Color.black; Image(systemName: "exclamationmark.triangle").foregroundStyle(.white.opacity(0.7)) } }
                        if full { controls(landscape: landscape, short: short, safe: safe) }
                    }
                    .frame(width: vw, height: vh)
                    .clipShape(Rectangle())
                    .offset(x: vx + (short ? dragX : 0), y: vy + (full ? (short ? drag : max(0, drag)) : 0))
                    // Global space: the view moves with the finger (offset), so a local translation would shrink while dragging and never pass the threshold.
                    .gesture(DragGesture(minimumDistance: 12, coordinateSpace: .global).onChanged { v in
                        if short { shortDrag(v.translation) } else if !landscape { drag = v.translation.height }
                    }.onEnded { v in
                        if short { endShortDrag(v, W: W, H: H); return }
                        let dy = v.translation.height
                        if dy > 90 { if landscape { rotate(toLandscape: false) } else { player.expanded = false } }
                        else if dy < -90, !landscape { rotate(toLandscape: true) } // swipe up = full screen
                        withAnimation(reduceMotion ? nil : .snappy) { drag = 0 }
                    }, including: full ? .all : .none)
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in
                        guard full, player.path != .failed else { return }
                        let x = v.location.x / max(vw, 1)
                        if x < 0.4 { skipFlash(-10) } else if x > 0.6 { skipFlash(10) } else { player.toggle() }
                    })
                    .onTapGesture { if full { toggleControls() } else { player.expanded = true } }
                    .overlay(alignment: .center) {
                        if let f = flash, full { Text(f > 0 ? "+10초" : "-10초").font(Pro.semibold.font(17)).foregroundStyle(.white).padding(.horizontal, 16).frame(minHeight: 44).glassSurface(Capsule()).transition(.opacity).allowsHitTesting(false) }
                    }
                    if !full { miniBar(x: vx + vw + 12, y: vy, h: vh, W: W) }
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
        #endif
        .onChange(of: player.isPlaying) { _, _ in kick() }
        .onChange(of: player.current) { _, _ in showControls = true; channelSheet = nil; kick() } // a video picked inside the channel sheet must not stay hidden behind it
        .onChange(of: player.expanded) { _, on in if !on { padFull = false } }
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

    private func skipFlash(_ by: Double) {
        player.skip(by)
        withAnimation(.easeOut(duration: 0.15)) { flash = by }
        Task { try? await Task.sleep(nanoseconds: 700_000_000); withAnimation(.easeOut(duration: 0.2)) { flash = nil } }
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
                        HStack(spacing: 34) {
                            roundButton("gobackward.10", size: 22, label: "10초 뒤로") { player.skip(-10) }
                            Button { player.toggle() } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 30)).foregroundStyle(.white)
                                    .frame(width: 68, height: 68).glassSurface(Circle(), interactive: true).contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(PressStyle()).accessibilityLabel(player.isPlaying ? "일시정지" : "재생")
                            roundButton("goforward.10", size: 22, label: "10초 앞으로") { player.skip(10) }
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

    private func miniBar(x: CGFloat, y: CGFloat, h: CGFloat, W: CGFloat) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "").font(Pro.semibold.font(14)).lineLimit(1)
                Text(player.current?.channelName ?? "").font(Pro.medium.font(12)).foregroundStyle(.secondary).lineLimit(1)
            }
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
                    Text(v.channelName).font(Pro.semibold.font(14)).foregroundStyle(.white).lineLimit(1)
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
            Image(systemName: symbol).font(.system(size: 24)).frame(width: 48, height: 40)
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
    private func details(bottom: CGFloat) -> some View {
        ScrollView {
            if let v = player.current {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(v.title.isEmpty ? "불러오는 중…" : v.title).font(Pro.semibold.font(17, relativeTo: .headline)).foregroundStyle(YT.primary).lineLimit(2)
                        if !v.meta.isEmpty { Text(v.meta).font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(YT.secondary) }
                    }
                    .padding(.horizontal, 12).padding(.top, 12)
                    if !v.channelName.isEmpty || v.channelID != nil {
                        let ch = v.channelID.map { cid in Channel(id: cid, name: v.channelName, avatar: lib.subs.first { $0.id == cid }?.avatar ?? v.avatar ?? chCache.avatar(cid)) }
                        HStack(spacing: 12) {
                            Button { if let ch { channelSheet = ch } } label: {
                                HStack(spacing: 10) {
                                    ChannelAvatar(name: v.channelName, id: v.channelID, url: ch?.avatar, size: 36)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(v.channelName).font(Pro.semibold.font(14)).lineLimit(1).foregroundStyle(YT.primary)
                                        if let n = v.channelID.flatMap({ chCache.info[$0]?.subs }) { Text(n).font(Pro.medium.font(12)).foregroundStyle(YT.secondary).lineLimit(1) }
                                    }
                                }
                            }.buttonStyle(.plain)
                            Spacer(minLength: 0)
                            if let ch { SubscribeButton(channel: ch) }
                        }
                        .padding(.horizontal, 12)
                    }
                    actions(v)
                    CommentsBlock(video: v).padding(.horizontal, 12)
                    if !player.upNext.isEmpty {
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
                    Button { lib.toggleLiked(v) } label: { Image(systemName: lib.isLiked(v) ? "hand.thumbsup.fill" : "hand.thumbsup").font(.system(size: 17)).padding(.horizontal, 14).frame(minHeight: 36).contentShape(Rectangle()) }
                        .buttonStyle(PressStyle()).sensoryFeedback(.selection, trigger: lib.isLiked(v)).accessibilityLabel("좋아요")
                    Rectangle().fill(Color.white.opacity(0.25)).frame(width: 1, height: 20)
                    Button { lib.toggleDisliked(v) } label: { Image(systemName: lib.isDisliked(v) ? "hand.thumbsdown.fill" : "hand.thumbsdown").font(.system(size: 17)).padding(.horizontal, 14).frame(minHeight: 36).contentShape(Rectangle()) }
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
            .padding(.horizontal, 12).frame(minHeight: 36).background(YT.surface, in: Capsule()).contentShape(Capsule())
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
                .padding(.horizontal, 12).frame(minHeight: 36).background(YT.surface, in: Capsule()).contentShape(Capsule())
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
