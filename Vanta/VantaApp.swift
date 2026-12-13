import SwiftUI

@main
struct VantaApp: App {
    @StateObject private var player = PlayerStore()
    init() {
        // YouTube's tab bar: near-black, every icon white (the selected one is filled), no hairline.
        let item = UITabBarItemAppearance()
        for s in [item.normal, item.selected] { s.iconColor = .white; s.titleTextAttributes = [.foregroundColor: UIColor.white] }
        let a = UITabBarAppearance()
        a.configureWithOpaqueBackground()
        a.backgroundColor = UIColor(red: 15 / 255, green: 15 / 255, blue: 15 / 255, alpha: 1)
        a.shadowColor = nil
        a.stackedLayoutAppearance = item; a.inlineLayoutAppearance = item; a.compactInlineLayoutAppearance = item
        UITabBar.appearance().standardAppearance = a
        UITabBar.appearance().scrollEdgeAppearance = a
    }
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(player).environmentObject(player.library).environmentObject(player.library.account).preferredColorScheme(.dark).debugSplit()
        }
    }
}

extension View {
    /// Simulator captures: -vanta.splitWidth N lays the app out in a window N points wide on the left, like Split View (the simulator cannot start one). Not in release builds.
    @ViewBuilder func debugSplit() -> some View {
        #if DEBUG
        let w = CGFloat(UserDefaults.standard.double(forKey: "vanta.splitWidth"))
        if w > 0 {
            self.frame(width: w).environment(\.horizontalSizeClass, w < 600 ? .compact : .regular)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).background(Color.black.ignoresSafeArea())
        } else { self }
        #else
        self
        #endif
    }
}

/// YouTube's Shorts mark (no glyph for it in SF Symbols): a tall rounded clip with a play triangle.
enum ShortsIcon {
    static func image(filled: Bool) -> Image {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
            let body = UIBezierPath(roundedRect: CGRect(x: 5.5, y: 2, width: 13, height: 20), cornerRadius: 4.5)
            body.lineWidth = 2
            let tri = UIBezierPath()
            tri.move(to: CGPoint(x: 10, y: 8)); tri.addLine(to: CGPoint(x: 10, y: 16)); tri.addLine(to: CGPoint(x: 16, y: 12)); tri.close()
            UIColor.black.setFill(); UIColor.black.setStroke()
            if filled { body.fill(); tri.fill(with: .clear, alpha: 1) } else { body.stroke(); tri.fill() }
        }
        return Image(uiImage: img.withRenderingMode(.alwaysTemplate))
    }
}

/// A named SF Symbol drawn into a plain template picture, so the tab bar cannot fill it by itself.
enum TabIcon {
    static func image(_ name: String) -> Image {
        let cfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        let sym = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(.black, renderingMode: .alwaysOriginal) ?? UIImage()
        let img = UIGraphicsImageRenderer(size: sym.size).image { _ in sym.draw(at: .zero) }
        return Image(uiImage: img.withRenderingMode(.alwaysTemplate))
    }
}

struct RootView: View {
    @EnvironmentObject var player: PlayerStore
    @AppStorage("vanta.tab") private var tab = 0 // 0 home, 2 library (as before), 3 Shorts, 4 subscriptions; 1 = the old search tab: opens search; 5 = the + sheet (never stays selected)
    @State private var showIntro = RootView.introAtLaunch // once per launch
    @State private var creating = false
    /// Simulator captures that pass -vanta.tab skip the opening tile (a slow runner left it or a black frame on screen); -vanta.introHold still shows it.
    private static var introAtLaunch: Bool {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("-vanta.tab") || UserDefaults.standard.bool(forKey: "vanta.introHold")
        #else
        return true
        #endif
    }
    @Environment(\.horizontalSizeClass) private var hSize
    private var onPad: Bool { UIDevice.current.userInterfaceIdiom == .pad && hSize != .compact } // a narrow iPad window (Split View third, Slide Over) gets the phone tab bar: an 84 pt rail would eat a quarter of it
    private var shown: Int { tab == 1 ? 0 : tab }

    var body: some View {
        HStack(spacing: 0) {
            if onPad { rail }
            tabs
        }
        .background(YT.bg.ignoresSafeArea())
        .tint(.white) // YouTube's own tab bar: the selected tab is white, not coloured
        .overlay { PlayerLayer() }
        .overlay { if showIntro { IntroView { showIntro = false } } }
        #if DEBUG
        .task { // simulator screenshots: -vanta.demo N (see LibraryStore.seedDemo / PlayerStore.demoPlayer), -vanta.tab T, -vanta.query Q
            if UserDefaults.standard.bool(forKey: "vanta.landscape"), let sc = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                sc.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
            }
            if UserDefaults.standard.bool(forKey: "vanta.openCreate") { try? await Task.sleep(nanoseconds: 6_000_000_000); creating = true }
            let mode = UserDefaults.standard.integer(forKey: "vanta.demo")
            guard mode >= 2 else { return }
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            if mode == 7 { // real Shorts: the first one picked from the demo channels' Shorts tabs, in the full-screen vertical player
                await player.library.refreshShorts()
                if let s = player.library.shorts.first { player.play(s, in: player.library.shorts); player.expanded = true }
                return
            }
            let feed = player.library.feed.isEmpty ? [LibraryStore.demoVideo] : player.library.feed // channels unreadable: one fixed video, so the player screens are still taken
            let v = feed[0]
            if mode == 5 { // real playback; -vanta.video <id> plays that video instead of the first one in the feed
                let id = UserDefaults.standard.string(forKey: "vanta.video") ?? ""
                let pick = isVideoID(id) ? Video(id: id, title: "재생 시험", channelName: "") : v
                player.play(pick, in: [pick]); player.expanded = true
                try? await Task.sleep(nanoseconds: 25_000_000_000); player.debugVideoSnapshot()
            }
            else if mode == 6 { player.demoPlayer(v, list: feed, mode: 2); player.expanded = false } // mini player over the tab bar
            else { player.demoPlayer(v, list: feed, mode: mode) }
        }
        #endif
    }

    /// The tab you are already on was tapped again: its list scrolls back to the top (YouTube does the same).
    private func reselect(_ value: Int) { if value == shown { NotificationCenter.default.post(name: .vantaReselect, object: value) } }

    private var tabs: some View {
        Group {
            if onPad { // the rail is the iPad's only tab bar: iPadOS 18's TabView would float a second one on top, so no TabView here
                switch shown {
                case 3: ShortsTab()
                case 4: SubscriptionsTab()
                case 2: LibraryView()
                default: HomeView()
                }
            } else {
                TabView(selection: Binding(get: { shown }, set: { if $0 == 5 { creating = true } else { reselect($0); tab = $0 } })) {
                    HomeView().tabItem { Label { Text("홈") } icon: { TabIcon.image(shown == 0 ? "house.fill" : "house") } }.tag(0)
                    ShortsTab().tabItem { Label { Text("Shorts") } icon: { ShortsIcon.image(filled: shown == 3) } }.tag(3)
                    Color.clear.tabItem { Label { Text("만들기") } icon: { TabIcon.image("plus.circle") } }.tag(5)
                    SubscriptionsTab().tabItem { Label { Text("구독") } icon: { TabIcon.image(shown == 4 ? "rectangle.stack.badge.play.fill" : "rectangle.stack.badge.play") } }.tag(4)
                    LibraryView().tabItem { Label { Text("나") } icon: { TabIcon.image(shown == 2 ? "person.crop.circle.fill" : "person.crop.circle") } }.tag(2)
                }
                // the tab bar swaps every named SF Symbol for its filled form, so the icons are drawn as plain pictures: only the chosen tab is filled, by name above
                .toolbarBackground(YT.bg, for: .tabBar).toolbarBackground(.visible, for: .tabBar)
            }
        }
        .sheet(isPresented: $creating) { CreateSheet().environmentObject(player).environmentObject(player.library) }
    }

    /// iPad: YouTube keeps its tabs in a slim bar on the left.
    private var rail: some View {
        VStack(spacing: 6) {
            railItem("house", "홈", 0)
            railItem("shorts", "Shorts", 3)
            railItem("plus.circle", "만들기", 5)
            railItem("rectangle.stack.badge.play", "구독", 4)
            railItem("person.crop.circle", "나", 2)
            Spacer(minLength: 0)
        }
        .padding(.top, 12).padding(.horizontal, 6).frame(width: 84).background(YT.bg)
    }
    private func railItem(_ symbol: String, _ title: String, _ value: Int) -> some View {
        let on = value != 5 && shown == value
        return Button { if value == 5 { creating = true } else { reselect(value); tab = value } } label: {
            VStack(spacing: 4) {
                Group { if symbol == "shorts" { ShortsIcon.image(filled: on).renderingMode(.template) } else { Image(systemName: symbol).symbolVariant(on ? .fill : .none) } }
                    .font(.system(size: 22)).frame(height: 26)
                Text(title).font(Pro.medium.font(11, relativeTo: .caption2)).lineLimit(1).minimumScaleFactor(0.5) // the rail is 84 pt wide at any text size
            }
            .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 60)
            .background(on ? YT.surface : Color.clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Opening moment (about 0.8 s, once per launch): a play mark on a glass tile that opens up into the home screen.
struct IntroView: View {
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false
    @State private var leaving = false
    var body: some View {
        ZStack {
            Color.black.opacity(leaving ? 0 : 1)
            Image(systemName: "play.fill").font(.system(size: 44)).foregroundStyle(Brand.accent)
                .scaleEffect(risen ? 1 : 0.6).opacity(risen ? 1 : 0)
                .frame(width: 128, height: 128)
                .glassSurface(RoundedRectangle(cornerRadius: 36, style: .continuous))
                .scaleEffect(leaving && !reduceMotion ? 6 : 1)
                .opacity(leaving ? 0 : 1)
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
        .task {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.65)) { risen = true }
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "vanta.introHold") { return }
            #endif
            try? await Task.sleep(nanoseconds: 550_000_000)
            withAnimation(.easeIn(duration: 0.3)) { leaving = true }
            try? await Task.sleep(nanoseconds: 300_000_000)
            done()
        }
    }
}

extension Notification.Name { static let vantaReselect = Notification.Name("vanta.tabReselect") }

/// Hiding the navigation bar switches off UIKit's swipe-from-the-left-edge to go back; this puts it back, like every screen in YouTube's app.
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { viewControllers.count > 1 }
}
