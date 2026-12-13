import SwiftUI
import AVKit
import UniformTypeIdentifiers

/// The AirPlay button (YouTube's cast icon): iOS' own route picker.
struct CastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white; v.activeTintColor = .white; v.prioritizesVideoDevices = true
        v.isAccessibilityElement = true; v.accessibilityLabel = "화면 전송"
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

/// YouTube's top row on the main tabs: the app name on the left; cast, notifications, search and the profile picture on the right (search opens as the next page, with a back arrow).
struct TopBar: ViewModifier {
    @Binding var search: Bool
    @AppStorage("vanta.tab") private var tab = 0
    @State private var notifications = false
    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Vanta").font(Pro.extrabold.font(22, relativeTo: .title3)).foregroundStyle(YT.primary).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                CastButton().frame(width: 44, height: 44)
                barButton("bell", "알림") { notifications = true }
                barButton("magnifyingglass", "검색") { search = true }
                Button { tab = 2 } label: { Image(systemName: "person.crop.circle.fill").icon(26).foregroundStyle(YT.secondary).frame(width: 44, height: 44) }
                    .accessibilityLabel("나")
            }
            .padding(.leading, 16).padding(.trailing, 4).frame(height: 52)
            content
        }
        .background(YT.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $search) { SearchView() }
        .navigationDestination(isPresented: $notifications) { NotificationsView() }
    }
    private func barButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 20)).foregroundStyle(YT.primary).frame(width: 44, height: 44) }.accessibilityLabel(label)
    }
}
extension View { func topBar(search: Binding<Bool>) -> some View { modifier(TopBar(search: search)) } }

/// YouTube's bell: the newest uploads of the channels you follow.
struct NotificationsView: View {
    @EnvironmentObject var lib: LibraryStore
    var body: some View {
        List {
            if lib.feed.isEmpty { EmptyState(symbol: "bell", title: "새 알림이 없어요", detail: "구독한 채널이 새 영상을 올리면 여기에 보여요.").emptyRow() }
            ForEach(lib.feed.prefix(30)) { VideoRow(video: $0, list: Array(lib.feed.prefix(30))).listRowSeparator(.hidden).listRowBackground(YT.bg) }
        }
        .listStyle(.plain).background(YT.bg).navigationTitle("알림").navigationBarTitleDisplayMode(.inline).contentMargins(.bottom, 76, for: .scrollContent)
    }
}

/// The "+" tab: a sheet like YouTube's Create sheet, with what this app can do (play a copied link, start a playlist).
struct CreateSheet: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var newName = ""
    @State private var message: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("만들기").font(Pro.semibold.font(18)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 17)).frame(width: 44, height: 44) }.accessibilityLabel("닫기")
            }
            .padding(.leading, 20).padding(.trailing, 8).padding(.top, 8)
            row("link", "링크로 영상 재생") {
                if let id = UIPasteboard.general.string.flatMap({ videoID(from: $0) }) { dismiss(); player.play(Video(id: id, title: "", channelName: "")); player.expanded = true }
                else { message = "복사한 유튜브 링크가 없어요." }
            }
            row("text.badge.plus", "새 재생목록") { newName = ""; naming = true }
            if let message { Text(message).font(Pro.medium.font(13)).foregroundStyle(YT.secondary).padding(.horizontal, 20).padding(.top, 4) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(YT.primary)
        .background(YT.sheet.ignoresSafeArea())
        .presentationDetents([.height(260)]).presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .alert("새 재생목록", isPresented: $naming) {
            TextField("이름", text: $newName)
            Button("만들기") { lib.createPlaylist(name: newName); dismiss() }
            Button("취소", role: .cancel) {}
        }
    }
    private func row(_ symbol: String, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 18)).frame(width: 48, height: 48).background(YT.surface, in: Circle())
                Text(title).font(Pro.medium.font(16))
                Spacer()
            }
            .padding(.horizontal, 20).frame(minHeight: 64).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct HomeView: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @AppStorage("vanta.tab") private var tab = 0
    @State private var openChannel: Channel? // only the simulator-screenshot run sets this from outside
    @State private var search = false
    @State private var topic = 0                       // 0 = 전체 (the recommendations); the others search that word
    @State private var topicVideos: [Int: [Video]] = [:]
    @State private var topicLoading = false
    @State private var homeLoaded = false          // false until the first feed + recommendation round has finished: show loading cards, not "no recommendations"
    private static let topics = ["전체", "음악", "게임", "라이브", "뉴스", "요리", "스포츠", "영화", "애니메이션"]

    private var isWelcome: Bool { lib.subs.isEmpty && lib.history.isEmpty && lib.saved.isEmpty && lib.remote.isEmpty }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    if isWelcome { welcome }
                    else {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            Section { content } header: { chips }
                        }
                        .overlay(alignment: .top) { Color.clear.frame(height: 0).id("top") }
                    }
                }
                .contentMargins(.bottom, player.current != nil ? 76 : 8, for: .scrollContent)
                #if DEBUG
                .task { // simulator captures: -vanta.scrollShelf 1 scrolls the Shorts row into view once it has loaded
                    guard UserDefaults.standard.bool(forKey: "vanta.scrollShelf") else { return }
                    for _ in 0..<120 { if !lib.shorts.isEmpty { break }; try? await Task.sleep(nanoseconds: 500_000_000) } // wait for the Shorts, however slow the runner is
                    for _ in 0..<4 { // a lazy list only knows the real heights of rows it has drawn: scroll again until it lands on the Shorts row
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        proxy.scrollTo("shelf", anchor: .center)
                    }
                }
                #endif
                .refreshable { topicVideos[topic] = nil; await lib.refreshFeed(); await lib.refreshRecommended(); if topic > 0 { await loadTopic() } }
                .onReceive(NotificationCenter.default.publisher(for: .vantaReselect)) { n in // the Home tab tapped again: back to the top, like YouTube
                    if (n.object as? Int) == 0 { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) } }
                }
            }
            .topBar(search: $search)
            .navigationDestination(for: Channel.self) { ChannelView(channel: $0) }
            .navigationDestination(item: $openChannel) { ChannelView(channel: $0) }
            .onAppear { if tab == 1 { tab = 0; search = true } } // -vanta.tab 1 (simulator captures) = the old search tab
            #if DEBUG
            .task { if UserDefaults.standard.bool(forKey: "vanta.openChannel") { try? await Task.sleep(nanoseconds: 6_000_000_000); openChannel = lib.subs.first } }
            #endif
            .task(id: lib.history.first?.id) { // also runs after the first video, so the list appears without a pull
                if lib.lastRefresh.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await lib.refreshFeed() }
                if lib.recommended.isEmpty || (lib.lastRecommend.map({ Date().timeIntervalSince($0) > 600 }) ?? true) { await lib.refreshRecommended() }
                if lib.shorts.isEmpty || (lib.lastShorts.map({ Date().timeIntervalSince($0) > 600 }) ?? true) { await lib.refreshShorts() } // feeds the Shorts row in the middle of the list
                homeLoaded = true
            }
            .task(id: topic) { if topic > 0, topicVideos[topic] == nil { await loadTopic() } }
        }
    }

    private func loadTopic() async {
        let t = topic
        topicLoading = true; defer { topicLoading = false }
        let items = (try? await SearchService.search(Self.topics[t])) ?? []
        let videos = items.compactMap { (i: SearchItem) -> Video? in if case .video(let v) = i { return v } else { return nil } }.filter { !lib.disliked.contains($0.id) }
        topicVideos[t] = videos
    }

    /// YouTube's chip row under the top bar: a compass, then the topics (it stays while the list scrolls).
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button { search = true } label: { Image(systemName: "safari").icon(18).foregroundStyle(YT.primary).frame(minWidth: 44, minHeight: 44).background(YT.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                    .accessibilityLabel("탐색")
                Rectangle().fill(YT.surface).frame(width: 1, height: 28)
                ForEach(Self.topics.indices, id: \.self) { i in
                    Button { topic = i } label: {
                        Text(Self.topics[i]).font(Pro.medium.font(14)).padding(.horizontal, 12).frame(minHeight: 44)
                            .foregroundStyle(topic == i ? Color.black : YT.primary)
                            .background(topic == i ? Color.white : YT.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .accessibilityAddTraits(topic == i ? .isSelected : [])
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 8).background(YT.bg)
    }

    private var forceSkeleton: Bool { // simulator screenshots: -vanta.skeleton 1 keeps the loading cards on screen
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "vanta.skeleton")
        #else
        return false
        #endif
    }

    @ViewBuilder private var content: some View {
        let list = topic == 0 ? lib.recommended : (topicVideos[topic] ?? [])
        if forceSkeleton { SkeletonFeed() }
        else if !list.isEmpty { // YouTube's home: a few videos, then a Shorts row in the middle, then the rest
            CardGrid { ForEach(list.prefix(4)) { VideoCard(video: $0, list: list) } }.padding(.top, 4)
            if topic == 0, !lib.shorts.isEmpty { ShortsShelf(shorts: lib.shorts).id("shelf") }
            if list.count > 4 { CardGrid { ForEach(list.dropFirst(4)) { VideoCard(video: $0, list: list) } } }
        }
        else if topic == 0 ? (lib.recommending || lib.refreshing || !homeLoaded) : topicLoading { SkeletonFeed() }
        else if topic == 0, lib.recommendFailed || (lib.feedFailed > 0 && lib.feed.isEmpty) { // the channels could not be read: say so instead of "nothing yet"
            EmptyState(symbol: "wifi.exclamationmark", title: "불러오지 못했어요", detail: "연결을 확인하고 다시 시도해 주세요.") { Task { await lib.refreshFeed(); await lib.refreshRecommended() } }
        }
        else if topic == 0 { EmptyState(symbol: "sparkles", title: "아직 추천이 없어요", detail: "영상을 한 편 보거나 당겨서 새로고침해 보세요.") }
        else { EmptyState(symbol: "magnifyingglass", title: "불러오지 못했어요", detail: "당겨서 새로고침해 보세요.") { Task { await loadTopic() } } }
    }

    // First launch: nothing to show yet, so say what to do in one glance.
    private var welcome: some View {
        VStack(spacing: 22) {
            Image(systemName: "play.rectangle.fill").font(.system(size: 54)).foregroundStyle(Brand.accent)
            VStack(spacing: 8) {
                Text("광고 없는 내 영상 앱").font(Pro.extrabold.font(26, relativeTo: .title))
                Text("채널을 구독하면 새 영상이 여기에 모여요.\n구독 목록이 있으면 한 번에 가져올 수도 있어요.")
                    .font(Pro.medium.font(15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 12) {
                Button { search = true } label: { Label("영상·채널 검색", systemImage: "magnifyingglass").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Brand.accent).foregroundStyle(.black).controlSize(.large) // black on the accent colour is about 8:1 (white was 2.5:1)
                ImportSubsButton(title: "구독 목록 가져오기").buttonStyle(.bordered).controlSize(.large)
            }
        }
        .padding(.top, 70).padding(.horizontal, 28).frame(maxWidth: 420).frame(maxWidth: .infinity)
    }
}

/// YouTube's Shorts tab opens the vertical player at once; this page is what stays behind it (and what shows when there is nothing to play yet).
struct ShortsTab: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @AppStorage("vanta.tab") private var tab = 0
    @State private var search = false
    @State private var opened = false // opened by itself once per visit to the tab
    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if !lib.shorts.isEmpty { LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 12) { ForEach(lib.shorts) { ShortCard(video: $0, list: lib.shorts) } } }
                    else if lib.shortsLoading { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
                    else if lib.shortsFailed { EmptyState(symbol: "wifi.exclamationmark", title: "불러오지 못했어요", detail: "연결을 확인하고 다시 시도해 주세요.") { Task { await lib.refreshShorts() } } }
                    else { EmptyState(symbol: "play.square.stack", title: "아직 쇼츠 추천이 없어요", detail: "영상을 한 편 보거나 채널을 구독하면 그 기록으로 골라 드려요.") }
                }
                .padding(.horizontal, 12).padding(.top, 8)
            }
            .contentMargins(.bottom, player.current != nil ? 76 : 8, for: .scrollContent)
            .refreshable { await lib.refreshShorts() }
            .topBar(search: $search)
            .task { if lib.shorts.isEmpty || (lib.lastShorts.map({ Date().timeIntervalSince($0) > 600 }) ?? true) { await lib.refreshShorts() } }
            .onAppear { opened = false; openFirst() }
            .onChange(of: lib.shorts) { _, _ in openFirst() }
            .onReceive(NotificationCenter.default.publisher(for: .vantaReselect)) { n in // the Shorts tab tapped again after closing the feed: open it again
                if (n.object as? Int) == 3 { opened = false; openFirst() }
            }
        }
    }
    private func openFirst() {
        #if DEBUG
        // simulator captures take their own pictures of this tab, except -vanta.shortsOpen 1 (the tap-opens-the-feed moment)
        if UserDefaults.standard.integer(forKey: "vanta.demo") > 0, !UserDefaults.standard.bool(forKey: "vanta.shortsOpen") { return }
        #endif
        guard tab == 3, !opened, let first = lib.shorts.first, !(player.expanded && player.current?.short == true) else { return }
        opened = true
        player.play(first, in: lib.shorts); player.expanded = true
    }
}

/// YouTube's Subscriptions tab: channel pictures on top ("모두" opens the whole list), then the newest videos from those channels.
struct SubscriptionsTab: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption) private var nameWidth: CGFloat = 64 // the channel name under its picture grows with the text
    @State private var search = false
    /// The channels that could not be read, by name (first three, then "외 N곳").
    private var failedNames: String {
        let n = lib.feedFailedChannels.map { $0.name.isEmpty ? "이름 없는 채널" : $0.name }
        return n.prefix(3).joined(separator: ", ") + (n.count > 3 ? " 외 \(n.count - 3)곳" : "")
    }
    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !lib.subs.isEmpty {
                        HStack(alignment: .top, spacing: 0) {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) { // lazy: only the channels on screen fetch their picture
                                    ForEach(lib.subs) { c in
                                        NavigationLink(value: c) {
                                            VStack(spacing: 6) {
                                                ChannelAvatar(name: c.name, id: c.id, url: c.avatar, size: 56)
                                                Text(c.name).font(Pro.medium.font(12, relativeTo: .caption)).oneLine().frame(width: nameWidth).foregroundStyle(YT.primary)
                                            }
                                        }
                                        .buttonStyle(PressStyle())
                                    }
                                }
                                .padding(.horizontal, 12)
                            }
                            NavigationLink { SubsView() } label: { Text("모두").font(Pro.semibold.font(14)).foregroundStyle(Brand.accent).frame(minWidth: 44, minHeight: 44).padding(.trailing, 8) }
                        }
                    }
                    if lib.feed.isEmpty {
                        if lib.refreshing { SkeletonFeed() }
                        else if lib.feedFailed > 0 && !lib.subs.isEmpty { EmptyState(symbol: "wifi.exclamationmark", title: "불러오지 못했어요", detail: "못 읽은 채널: \(failedNames)\n연결을 확인하고 다시 시도해 주세요.") { Task { await lib.refreshFeed() } } }
                        else { EmptyState(symbol: "tray", title: "아직 새 영상이 없어요", detail: lib.subs.isEmpty ? "채널을 구독하면 여기에 최신 영상이 모여요." : "당겨서 새로고침해 보세요.") }
                    } else {
                        if lib.feedFailed > 0 {
                            (textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))) {
                                Text("못 불러온 채널: \(failedNames)").font(Pro.medium.font(13)).foregroundStyle(.secondary).lineLimit(textSize.isAccessibilitySize ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
                                Button("다시 시도") { Task { await lib.refreshFeed() } }.buttonStyle(.bordered).font(Pro.semibold.font(13)).frame(minHeight: 44)
                            }.padding(.horizontal, 16)
                        }
                        CardGrid { ForEach(lib.feed) { VideoCard(video: $0, list: lib.feed) } }
                    }
                }
                .padding(.top, 4)
                .overlay(alignment: .top) { Color.clear.frame(height: 0).id("top") }
            }
            .contentMargins(.bottom, player.current != nil ? 76 : 8, for: .scrollContent)
            .refreshable { await lib.refreshFeed() }
            .onReceive(NotificationCenter.default.publisher(for: .vantaReselect)) { n in
                if (n.object as? Int) == 4 { withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) } }
            }
            }
            .topBar(search: $search)
            .navigationDestination(for: Channel.self) { ChannelView(channel: $0) }
            .task { if lib.lastRefresh.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await lib.refreshFeed() } }
        }
    }
}

/// A row of Short cards under a "Shorts" heading (the channel page and the middle of the home list); a tap opens the full-screen feed on that list.
struct ShortsShelf: View {
    let shorts: [Video]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Shorts").font(Pro.semibold.font(18)).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) { ForEach(shorts.prefix(12)) { ShortCard(video: $0, list: shorts).frame(width: 130) } }.padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 12)
    }
}

/// Tall card for a Short: tap opens the full-screen Shorts player on this list.
struct ShortCard: View {
    @EnvironmentObject var player: PlayerStore
    let video: Video
    let list: [Video]
    var body: some View {
        Button { player.play(video, in: list); player.expanded = true } label: {
            Color(white: 0.14).aspectRatio(9 / 16, contentMode: .fit)
                .overlay { FallbackImage(urls: video.shortThumbs) { Image(systemName: "play.square").font(.system(size: 24, weight: .light)).foregroundStyle(.white.opacity(0.35)) } }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(Pro.semibold.font(13, relativeTo: .footnote)).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(.white)
                        if !video.meta.isEmpty { Text(video.meta).font(Pro.medium.font(11, relativeTo: .caption2)).oneLine().foregroundStyle(.white.opacity(0.85)) }
                    }
                    .padding(8).padding(.top, 36).frame(maxWidth: .infinity, alignment: .leading).dynamicTypeSize(...DynamicTypeSize.xxxLarge) // the card is a fixed 130 pt column: its text stops growing before it spills out
                    .background(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.78), location: 0.3), .init(color: .black.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)) // dark already where the title starts
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .accessibilityLabel("쇼츠, \(video.title)")
    }
}

struct ChannelView: View {
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ObservedObject private var cache = ChannelInfoCache.shared
    let channel: Channel
    @State private var videos: [Video] = []
    @State private var shorts: [Video] = []
    @State private var state = 0 // 0 loading, 1 done, 2 failed
    @State private var tab = 0   // 0 home, 1 videos, 2 Shorts (loaded when first needed)
    @State private var shortsState = 0
    private static let tabs = ["홈", "동영상", "Shorts"]
    private var info: ChannelInfoCache.Info? { cache.info[channel.id] }
    private var name: String { channel.name.isEmpty ? (info?.name ?? "") : channel.name }
    private var metaLine: String { [info?.handle, info?.subs, info?.videos].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                Section { tabContent } header: { tabBar }
            }
        }
        .contentMargins(.bottom, 76, for: .scrollContent)
        .background(YT.bg)
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .task { cache.load(channel.id, full: true); await load() }
        .task(id: tab) { if tab != 1, shortsState != 1 { await loadShorts() } }
    }

    /// YouTube's channel header: banner, picture and name, "@handle · subscribers · videos", the about line, a wide subscribe button.
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let b = info?.banner {
                AsyncImage(url: b) { p in if case .success(let i) = p { i.resizable().scaledToFill() } else { Rectangle().fill(YT.surface) } }
                    .frame(maxWidth: .infinity).aspectRatio(sizeClass == .regular ? 6 : 3.4, contentMode: .fit).clipped()
            }
            HStack(alignment: .top, spacing: 16) {
                ChannelAvatar(name: name, id: channel.id, url: channel.avatar, size: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(Pro.extrabold.font(22, relativeTo: .title2)).lineLimit(2).foregroundStyle(YT.primary)
                    if !metaLine.isEmpty { Text(metaLine).font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(YT.secondary) }
                    if let a = info?.about, !a.isEmpty { Text(a + " ›").font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(YT.secondary).oneLine() }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            SubscribeButton(channel: channel, wide: true).padding(.horizontal, 16).padding(.bottom, 4)
        }
    }

    /// YouTube's underlined tabs.
    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Self.tabs.indices, id: \.self) { i in
                    Button { tab = i } label: {
                        Text(Self.tabs[i]).font(Pro.semibold.font(14)).foregroundStyle(tab == i ? YT.primary : YT.secondary)
                            .padding(.horizontal, 16).frame(minHeight: 48)
                            .overlay(alignment: .bottom) { Rectangle().fill(tab == i ? Color.white : Color.clear).frame(height: 2) }
                    }
                    .accessibilityAddTraits(tab == i ? .isSelected : [])
                }
            }
        }
        .background(YT.bg).overlay(alignment: .bottom) { Rectangle().fill(YT.surface).frame(height: 0.5) }
    }

    @ViewBuilder private var tabContent: some View {
        if tab == 2 { shortsTab }
        else {
            switch state {
            case 0: ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            case 2: VStack(spacing: 12) {
                EmptyState(symbol: "wifi.exclamationmark", title: "영상을 불러오지 못했어요", detail: "잠시 뒤에 다시 시도해 보세요.")
                Button("다시 시도") { Task { await load() } }.buttonStyle(.bordered)
            }
            default:
                if videos.isEmpty { EmptyState(symbol: "film", title: "영상이 없어요", detail: "이 채널은 최근 올린 영상이 없어요.") }
                else if tab == 0 { // 홈: the newest videos, then a Shorts shelf, then the rest
                    CardGrid { ForEach(videos.prefix(3)) { VideoCard(video: $0, list: videos) } }.padding(.top, 8)
                    if !shorts.isEmpty { ShortsShelf(shorts: shorts) }
                    if videos.count > 3 { CardGrid { ForEach(videos.dropFirst(3)) { VideoCard(video: $0, list: videos) } } }
                }
                else { CardGrid { ForEach(videos) { VideoCard(video: $0, list: videos) } }.padding(.top, 8) }
            }
        }
    }

    @ViewBuilder private var shortsTab: some View {
        if shortsState == 0 { ProgressView().frame(maxWidth: .infinity).padding(.top, 60) }
        else if shorts.isEmpty { EmptyState(symbol: "play.square.stack", title: "쇼츠가 없어요", detail: shortsState == 2 ? "불러오지 못했어요. 잠시 뒤에 다시 시도해 보세요." : "이 채널은 쇼츠가 없어요.") }
        else { LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .top)], spacing: 8) { ForEach(shorts) { ShortCard(video: $0, list: shorts) } }.padding(8) }
    }

    private func load() async {
        state = 0
        do { videos = try await ChannelFeed.latest(channel.id); state = 1 } catch { state = 2 }
    }
    private func loadShorts() async {
        shortsState = 0
        do { shorts = try await ShortsService.channel(channel.id, name: name); shortsState = 1 } catch { shortsState = 2 }
    }
}

/// Picks Google Takeout's subscriptions.csv (Takeout > YouTube > subscriptions) and adds those channels.
struct ImportSubsButton: View {
    @EnvironmentObject var lib: LibraryStore
    let title: String
    @State private var picking = false
    @State private var message: String?
    var body: some View {
        Button { picking = true } label: { Label(title, systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText, .plainText]) { r in
                guard case .success(let url) = r else { message = "파일을 열지 못했어요."; return }
                let ok = url.startAccessingSecurityScopedResource(); defer { if ok { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url), data.count < 5_000_000, let text = String(data: data, encoding: .utf8) else { message = "파일을 읽지 못했어요."; return }
                let n = lib.importCSV(text)
                message = n > 0 ? "채널 \(n)개를 가져왔어요." : "새로 가져올 채널이 없어요. Google 테이크아웃의 subscriptions.csv 파일인지 확인해 주세요."
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("확인") {} }
    }
}
