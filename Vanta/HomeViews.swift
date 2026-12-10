import SwiftUI
import UniformTypeIdentifiers

struct HomeView: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @AppStorage("vanta.tab") private var tab = 0
    @State private var openChannel: Channel? // only the simulator-screenshot run sets this from outside
    @State private var shelf = 0 // 0 recommended, 1 subscriptions

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if lib.subs.isEmpty && lib.history.isEmpty && lib.saved.isEmpty && lib.remote.isEmpty { welcome } else { content }
                }
                .padding(.horizontal, 16).padding(.top, 8)
            }
            .contentMargins(.bottom, player.current != nil ? 76 : 8, for: .scrollContent)
            .refreshable { await lib.refreshFeed(); await lib.refreshRecommended(); if shelf == 2 { await lib.refreshShorts() } }
            .navigationTitle("홈")
            .navigationDestination(for: Channel.self) { ChannelView(channel: $0) }
            .navigationDestination(item: $openChannel) { ChannelView(channel: $0) }
            #if DEBUG
            .task { if UserDefaults.standard.bool(forKey: "vanta.openChannel") { try? await Task.sleep(nanoseconds: 6_000_000_000); openChannel = lib.subs.first } }
            #endif
            .task(id: shelf) { if shelf == 2, lib.shorts.isEmpty || (lib.lastShorts.map({ Date().timeIntervalSince($0) > 600 }) ?? true) { await lib.refreshShorts() } }
            .task(id: lib.history.first?.id) { // also runs after the first video, so the list appears without a pull
                if lib.lastRefresh.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await lib.refreshFeed() }
                if lib.recommended.isEmpty || (lib.lastRecommend.map({ Date().timeIntervalSince($0) > 600 }) ?? true) { await lib.refreshRecommended() }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if !lib.resumeShelf.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(text: "이어보기")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) { ForEach(lib.resumeShelf) { ResumeCard(entry: $0) } }
                }
                .padding(.horizontal, -16).contentMargins(.horizontal, 16, for: .scrollContent)
            }
        }
        if !lib.subs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(lib.subs) { c in
                        NavigationLink(value: c) {
                            VStack(spacing: 6) {
                                Avatar(name: c.name, url: c.avatar, size: 58)
                                Text(c.name).font(Pro.medium.font(12, relativeTo: .caption)).lineLimit(1).frame(width: 66).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(PressStyle())
                    }
                }
            }
            .padding(.horizontal, -16).contentMargins(.horizontal, 16, for: .scrollContent)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Picker("보기", selection: $shelf) { Text("추천").tag(0); Text("구독 새 영상").tag(1); Text("쇼츠").tag(2) }.pickerStyle(.segmented).frame(maxWidth: 360)
                if (shelf == 0 ? lib.recommending : shelf == 1 ? lib.refreshing : lib.shortsLoading) { ProgressView().controlSize(.small) }
            }
            if shelf == 0 {
                if !lib.recommended.isEmpty { LazyVGrid(columns: cardColumns, spacing: 24) { ForEach(lib.recommended) { VideoCard(video: $0, list: lib.recommended) } } }
                else if lib.recommending { Color.clear.frame(height: 200) }
                else { EmptyState(symbol: "sparkles", title: "아직 추천이 없어요", detail: "영상을 한 편 보거나 당겨서 새로고침해 보세요.") }
            } else if shelf == 2 {
                if !lib.shorts.isEmpty { LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)], spacing: 12) { ForEach(lib.shorts) { ShortCard(video: $0, list: lib.shorts) } } }
                else if lib.shortsLoading { Color.clear.frame(height: 200) }
                else { EmptyState(symbol: "play.square.stack", title: "아직 쇼츠 추천이 없어요", detail: "영상을 한 편 보거나 채널을 구독하면 그 기록으로 골라 드려요.") }
            } else if lib.feed.isEmpty {
                if lib.refreshing { Color.clear.frame(height: 200) }
                else { EmptyState(symbol: "tray", title: "아직 새 영상이 없어요", detail: lib.subs.isEmpty ? "채널을 구독하면 여기에 최신 영상이 모여요." : "당겨서 새로고침해 보세요.") }
            } else {
                if lib.feedFailed > 0 { Text("채널 \(lib.feedFailed)곳은 불러오지 못했어요. 당겨서 다시 시도해 보세요.").font(Pro.medium.font(13)).foregroundStyle(.secondary) }
                LazyVGrid(columns: cardColumns, spacing: 24) { ForEach(lib.feed) { VideoCard(video: $0, list: lib.feed) } }
            }
        }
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
                Button { tab = 1 } label: { Label("영상·채널 검색", systemImage: "magnifyingglass").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Brand.accent).foregroundStyle(.black).controlSize(.large) // black on the accent colour is about 8:1 (white was 2.5:1)
                ImportSubsButton(title: "구독 목록 가져오기").buttonStyle(.bordered).controlSize(.large)
            }
        }
        .padding(.top, 70).padding(.horizontal, 12).frame(maxWidth: 420).frame(maxWidth: .infinity)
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
                .overlay { AsyncImage(url: video.thumbShort) { p in if case .success(let i) = p { i.resizable().scaledToFill() } } }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(Pro.semibold.font(13, relativeTo: .footnote)).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(.white)
                        if !video.meta.isEmpty { Text(video.meta).font(Pro.medium.font(11, relativeTo: .caption2)).lineLimit(1).foregroundStyle(.white.opacity(0.85)) }
                    }
                    .padding(8).padding(.top, 24).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .accessibilityLabel("쇼츠, \(video.title)")
    }
}

struct ResumeCard: View {
    @EnvironmentObject var player: PlayerStore
    let entry: HistoryEntry
    var body: some View {
        Button { player.play(entry.video, in: [entry.video]); player.expanded = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                Thumb(video: entry.video, hq: true)
                    .overlay(alignment: .bottom) { WatchedBar(progress: entry.progress) }
                    .overlay {
                        Image(systemName: "play.fill").font(.system(size: 18)).foregroundStyle(.white).frame(width: 44, height: 44)
                            .glassSurface(Circle())
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(entry.video.title).font(Pro.semibold.font(14, relativeTo: .subheadline)).lineLimit(1).foregroundStyle(.primary)
                Text("\(timeString(entry.position)) / \(timeString(entry.duration))").font(Pro.medium.font(12).monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 250)
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .accessibilityLabel("이어보기, \(entry.video.title)")
    }
}

struct ChannelView: View {
    @EnvironmentObject var lib: LibraryStore
    let channel: Channel
    @State private var videos: [Video] = []
    @State private var state = 0 // 0 loading, 1 done, 2 failed
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 14) {
                    Avatar(name: channel.name, url: channel.avatar, size: 64)
                    Text(channel.name).font(Pro.extrabold.font(22, relativeTo: .title2)).lineLimit(2)
                    Spacer(minLength: 0)
                    SubscribeButton(channel: channel)
                }
                switch state {
                case 0: ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                case 2: VStack(spacing: 12) {
                    EmptyState(symbol: "wifi.exclamationmark", title: "영상을 불러오지 못했어요", detail: "잠시 뒤에 다시 시도해 보세요.")
                    Button("다시 시도") { Task { await load() } }.buttonStyle(.bordered)
                }
                default:
                    if videos.isEmpty { EmptyState(symbol: "film", title: "영상이 없어요", detail: "이 채널은 최근 올린 영상이 없어요.") }
                    else { LazyVGrid(columns: cardColumns, spacing: 24) { ForEach(videos) { VideoCard(video: $0, list: videos) } } }
                }
            }
            .padding(16)
        }
        .contentMargins(.bottom, 76, for: .scrollContent)
        .navigationTitle(channel.name).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }
    private func load() async {
        state = 0
        do { videos = try await ChannelFeed.latest(channel.id); state = 1 } catch { state = 2 }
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
