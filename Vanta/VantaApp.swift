import SwiftUI

@main
struct VantaApp: App {
    @StateObject private var player = PlayerStore()
    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(player).environmentObject(player.library).environmentObject(player.library.account).preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var player: PlayerStore
    @AppStorage("vanta.tab") private var tab = 0 // 0 home, 2 library (as before), 3 Shorts, 4 subscriptions; 1 = the old search tab: opens search
    @State private var showIntro = true // once per launch

    var body: some View {
        TabView(selection: Binding(get: { tab == 1 ? 0 : tab }, set: { tab = $0 })) {
            HomeView().tabItem { Label("홈", systemImage: "house.fill") }.tag(0)
            ShortsTab().tabItem { Label("Shorts", systemImage: "play.square.stack.fill") }.tag(3)
            SubscriptionsTab().tabItem { Label("구독", systemImage: "rectangle.stack.badge.play.fill") }.tag(4)
            LibraryView().tabItem { Label("보관함", systemImage: "play.square.fill") }.tag(2)
        }
        .tint(.white) // YouTube's own tab bar: the selected tab is white, not coloured
        .overlay { PlayerLayer() }
        .overlay { if showIntro { IntroView { showIntro = false } } }
        #if DEBUG
        .task { // simulator screenshots: -vanta.demo N (see LibraryStore.seedDemo / PlayerStore.demoPlayer), -vanta.tab T, -vanta.query Q
            if UserDefaults.standard.bool(forKey: "vanta.landscape"), let sc = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                sc.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape))
            }
            let mode = UserDefaults.standard.integer(forKey: "vanta.demo")
            guard mode >= 2 else { return }
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            if mode == 7 { // real Shorts: the first one picked from the demo channels' Shorts tabs, in the full-screen vertical player
                await player.library.refreshShorts()
                if let s = player.library.shorts.first { player.play(s, in: player.library.shorts); player.expanded = true }
                return
            }
            guard let v = player.library.feed.first else { return }
            if mode == 5 { // real playback; -vanta.video <id> plays that video instead of the first one in the feed
                let id = UserDefaults.standard.string(forKey: "vanta.video") ?? ""
                let pick = isVideoID(id) ? Video(id: id, title: "재생 시험", channelName: "") : v
                player.play(pick, in: [pick]); player.expanded = true
                try? await Task.sleep(nanoseconds: 25_000_000_000); player.debugVideoSnapshot()
            }
            else if mode == 6 { player.demoPlayer(v, list: player.library.feed, mode: 2); player.expanded = false } // mini player over the tab bar
            else { player.demoPlayer(v, list: player.library.feed, mode: mode) }
        }
        #endif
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
