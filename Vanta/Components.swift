import SwiftUI

/// Shows the first picture of `urls` that really is one. i.ytimg.com answers a missing picture with 404 or, for some videos,
/// with a grey 120x90 "..." image and status 200 (AsyncImage counts that as a success), so both are skipped and the next address is tried.
/// While loading it is clear; when none works it shows `fallback`.
struct FallbackImage<Fallback: View>: View {
    let urls: [URL?]
    let fallback: Fallback
    init(urls: [URL?], @ViewBuilder fallback: () -> Fallback) { self.urls = urls; self.fallback = fallback() }
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
            else if failed { fallback }
            else { Color.clear }
        }
        .task(id: urls) {
            image = nil; failed = false
            for case let url? in urls {
                guard let (data, resp) = try? await URLSession.shared.data(from: url), (resp as? HTTPURLResponse)?.statusCode == 200,
                      let img = UIImage(data: data), img.size.width > 120 else { continue } // 120 px wide = YouTube's grey placeholder
                withAnimation(.easeOut(duration: 0.2)) { image = img }
                return
            }
            if !Task.isCancelled { failed = true }
        }
    }
}

/// 16:9 thumbnail. hq720 is sharp but missing on old videos, so it falls back to the 320 px one.
struct Thumb: View {
    let video: Video
    var hq = false
    var body: some View {
        Color(white: 0.14)
            .overlay { FallbackImage(urls: hq ? [video.thumbHQ, video.thumbMQ] : [video.thumbMQ]) { Image(systemName: "play.rectangle").font(.system(size: 22, weight: .light)).foregroundStyle(.white.opacity(0.35)) } }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipped()
    }
}

/// Channel picture, or the first letter on a calm tint when no picture is known.
struct Avatar: View {
    let name: String
    var url: URL?
    var size: CGFloat = 36
    var body: some View {
        Group {
            if let url {
                AsyncImage(url: url) { p in if case .success(let i) = p { i.resizable().scaledToFill() } else { letter } }
            } else { letter }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
    private var letter: some View {
        let h = Double(abs(name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }) % 360) / 360
        return Circle().fill(Color(hue: h, saturation: 0.35, brightness: 0.42))
            .overlay(Text(String(name.first.map(String.init) ?? "·")).font(Pro.semibold.font(size * 0.42)).foregroundStyle(.white.opacity(0.9)))
    }
}

/// Thin bar on a thumbnail: how far you got.
struct WatchedBar: View {
    let progress: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.28))
                Rectangle().fill(Brand.red).frame(width: g.size.width * progress)
            }
        }
        .frame(height: 3)
    }
}

struct DurationBadge: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .padding(8)
    }
}

/// What every video's menu offers (YouTube's ⋮ and long press): save, add to a playlist, share, not interested.
struct VideoMenuItems: View {
    @EnvironmentObject var lib: LibraryStore
    let video: Video
    @Binding var addOpen: Bool
    var body: some View {
        Button { lib.toggleSaved(video) } label: { Label(lib.isSaved(video) ? "저장 취소" : "저장", systemImage: lib.isSaved(video) ? "bookmark.slash" : "bookmark") }
        Button { addOpen = true } label: { Label("재생목록에 추가…", systemImage: "text.badge.plus") }
        ShareLink(item: video.shareURL) { Label("공유", systemImage: "square.and.arrow.up") }
        Button { lib.toggleDisliked(video) } label: { Label("관심 없음", systemImage: "nosign") }
    }
}

/// Context menu every video shares (long press).
struct VideoMenu: ViewModifier {
    let video: Video
    @State private var addOpen = false
    func body(content: Content) -> some View {
        content
            .contextMenu { VideoMenuItems(video: video, addOpen: $addOpen) }
            .sheet(isPresented: $addOpen) { AddToPlaylistSheet(video: video) }
    }
}
extension View { func videoMenu(_ v: Video) -> some View { modifier(VideoMenu(video: v)) } }

/// A grid of cards: one column edge to edge on a phone (YouTube's feed), several columns with a small margin on a wide screen.
/// One line at normal sizes; at the accessibility text sizes the line wraps instead of cutting information off.
private struct OneLine: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View { content.lineLimit(size.isAccessibilitySize ? nil : 1) }
}
/// A symbol that grows with the text size like the words next to it.
private struct ScaledIcon: ViewModifier {
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 0
    let weight: Font.Weight
    init(_ size: CGFloat, _ weight: Font.Weight) { _size = ScaledMetric(wrappedValue: size, relativeTo: .body); self.weight = weight }
    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}
extension View {
    func oneLine() -> some View { modifier(OneLine()) }
    func icon(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View { modifier(ScaledIcon(size, weight)) }
}

struct CardGrid<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @ViewBuilder let content: () -> Content
    var body: some View {
        let wide = sizeClass == .regular && !textSize.isAccessibilitySize // big text: one column, like a phone
        LazyVGrid(columns: wide ? [GridItem(.adaptive(minimum: 340), spacing: 16, alignment: .top)] : [GridItem(.flexible())], spacing: wide ? 20 : 0) { content() }
            .padding(.horizontal, wide ? 16 : 0)
    }
}

/// YouTube's feed card: the thumbnail runs edge to edge on a phone (rounded on iPad), under it the channel picture, a two line title, "channel · views · time", and the ⋮ menu.
struct VideoCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    let video: Video
    let list: [Video]
    @State private var addOpen = false
    private var watched: Double? { lib.history.first { $0.id == video.id }.map(\.progress).flatMap { $0 > 0.02 && $0 < 0.94 ? $0 : nil } }

    var body: some View {
        let wide = sizeClass == .regular
        VStack(alignment: .leading, spacing: 0) {
            Button { player.play(video, in: list); player.expanded = true } label: {
                Thumb(video: video, hq: true)
                    .overlay(alignment: .bottomTrailing) { if let d = video.duration { DurationBadge(text: d) } }
                    .overlay(alignment: .bottom) { if let w = watched { WatchedBar(progress: w) } }
                    .clipShape(RoundedRectangle(cornerRadius: wide ? 12 : 0, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.99))
            HStack(alignment: .top, spacing: 0) {
                Button { player.play(video, in: list); player.expanded = true } label: {
                    HStack(alignment: .top, spacing: 12) {
                        ChannelAvatar(name: video.channelName, id: video.channelID, url: lib.subs.first { $0.id == video.channelID }?.avatar ?? video.avatar, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            // iPad grid (several columns side by side): two lines reserved so neighbouring cards line up; a phone has one column, no gap
                            Text(video.title).font(Pro.semibold.font(15, relativeTo: .body)).lineLimit(textSize.isAccessibilitySize ? 8 : 2, reservesSpace: wide && !textSize.isAccessibilitySize).multilineTextAlignment(.leading).foregroundStyle(YT.primary)
                            Text([video.channelName, video.meta].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(YT.secondary).oneLine().multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.99))
                Menu { VideoMenuItems(video: video, addOpen: $addOpen) } label: {
                    Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 16, weight: .semibold)).foregroundStyle(YT.primary).frame(width: 44, height: 44)
                }
                .accessibilityLabel("더보기")
            }
            .padding(.leading, wide ? 0 : 12).padding(.trailing, wide ? 0 : 0).padding(.top, 12).padding(.bottom, wide ? 4 : 16)
        }
        .contextMenu { VideoMenuItems(video: video, addOpen: $addOpen) }
        .sheet(isPresented: $addOpen) { AddToPlaylistSheet(video: video) }
        .accessibilityElement(children: .contain)
    }
}

/// Compact row: scanning lists (search, up next, saved).
struct VideoRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    let video: Video
    let list: [Video]
    private var isCurrent: Bool { player.current == video }

    var body: some View {
        Button { player.play(video, in: list); player.expanded = true } label: {
            HStack(alignment: .top, spacing: 12) {
                Thumb(video: video)
                    .frame(width: 148)
                    .overlay(alignment: .bottomTrailing) { if let d = video.duration { DurationBadge(text: d).scaleEffect(0.85, anchor: .bottomTrailing) } }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.title).font(Pro.semibold.font(15, relativeTo: .subheadline)).lineLimit(textSize.isAccessibilitySize ? 8 : 3).multilineTextAlignment(.leading)
                        .foregroundStyle(isCurrent ? Brand.accent : .primary)
                    Text(video.channelName).font(Pro.medium.font(13, relativeTo: .footnote)).foregroundStyle(.secondary).oneLine()
                    if !video.meta.isEmpty { Text(video.meta).font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(.secondary).oneLine() } // the dimmest gray was about 2:1 on black
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .videoMenu(video)
        .accessibilityLabel("\(video.title), \(video.channelName)")
    }
}

/// YouTube's subscribe pill: white with black text; once subscribed a grey pill with a bell.
struct SubscribeButton: View {
    @EnvironmentObject var lib: LibraryStore
    let channel: Channel
    var wide = false
    var body: some View {
        let on = lib.isSubscribed(channel.id)
        Button { withAnimation(.snappy) { lib.toggleSub(channel) } } label: {
            HStack(spacing: 6) {
                if on { Image(systemName: "bell").font(.system(size: 14, weight: .medium)) }
                Text(on ? "구독중" : "구독").font(Pro.semibold.font(14))
            }
            .padding(.horizontal, 16).frame(maxWidth: wide ? .infinity : nil, minHeight: 44)
            .foregroundStyle(on ? YT.primary : Color.black)
            .background(on ? AnyShapeStyle(YT.surface) : AnyShapeStyle(Color.white), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .sensoryFeedback(.success, trigger: on)
        .accessibilityLabel(on ? "구독 중, 누르면 취소" : "구독")
    }
}

struct EmptyState: View {
    let symbol: String, title: String, detail: String
    var retry: (() -> Void)? = nil // a failure message offers "다시 시도"
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(Pro.semibold.font(18))
            Text(detail).font(Pro.medium.font(14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let retry { Button("다시 시도", action: retry).buttonStyle(.bordered).padding(.top, 4) }
        }
        .padding(36).frame(maxWidth: .infinity)
    }
}

extension View {
    /// An empty-state message inside a List: centered, no separators, no row background.
    func emptyRow() -> some View { listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets()) }
}

struct SectionTitle: View {
    let text: String
    var body: some View { Text(text).font(Pro.extrabold.font(22, relativeTo: .title2)).frame(maxWidth: .infinity, alignment: .leading) }
}


/// Tall cover of a Short for the full-screen player: the same picture slides in under the finger and covers the player until the video starts.
struct ShortThumb: View {
    let video: Video
    var body: some View {
        Color.black.overlay {
            FallbackImage(urls: video.shortThumbs) { Color.clear }
        }
        .clipped()
    }
}

/// Grey placeholder cards while a feed loads: YouTube shows these (shaped like the cards) instead of a spinner.
struct SkeletonFeed: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false
    var body: some View {
        let wide = sizeClass == .regular
        CardGrid {
            ForEach(0..<(wide ? 6 : 3), id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    Rectangle().fill(YT.surface).aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: wide ? 12 : 0, style: .continuous))
                    HStack(alignment: .top, spacing: 12) {
                        Circle().fill(YT.surface).frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(YT.surface).frame(height: 14)
                            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(YT.surface).frame(width: 180, height: 12)
                        }
                    }
                    .padding(.horizontal, wide ? 0 : 12)
                }
                .padding(.bottom, 16)
            }
        }
        .opacity(dim ? 0.45 : 1)
        .onAppear { guard !reduceMotion else { return }; withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true } }
        .accessibilityElement(children: .ignore).accessibilityLabel("불러오는 중")
    }
}
