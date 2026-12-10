import SwiftUI

/// 16:9 thumbnail. hq720 is sharp but 404s on old videos, so it falls back to the 320 px one.
struct Thumb: View {
    let video: Video
    var hq = false
    var body: some View {
        AsyncImage(url: hq ? video.thumbHQ : video.thumbMQ, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            switch phase {
            case .success(let img): img.resizable().scaledToFill()
            case .failure: if hq { Thumb(video: video) } else { Rectangle().fill(Color(white: 0.14)) }
            default: Rectangle().fill(Color(white: 0.14))
            }
        }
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
        Text(text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(8)
    }
}

/// Context menu every video shares: save, add to a playlist, share.
struct VideoMenu: ViewModifier {
    @EnvironmentObject var lib: LibraryStore
    let video: Video
    @State private var addOpen = false
    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button { lib.toggleSaved(video) } label: { Label(lib.isSaved(video) ? "저장 취소" : "저장", systemImage: lib.isSaved(video) ? "bookmark.slash" : "bookmark") }
                Button { addOpen = true } label: { Label("재생목록에 추가…", systemImage: "text.badge.plus") }
                ShareLink(item: video.shareURL) { Label("공유", systemImage: "square.and.arrow.up") }
            }
            .sheet(isPresented: $addOpen) { AddToPlaylistSheet(video: video) }
    }
}
extension View { func videoMenu(_ v: Video) -> some View { modifier(VideoMenu(video: v)) } }

/// Full-width card: big thumbnail, then channel picture, title and a quiet meta line. The home feed's unit.
struct VideoCard: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    let video: Video
    let list: [Video]
    private var watched: Double? { lib.history.first { $0.id == video.id }.map(\.progress).flatMap { $0 > 0.02 && $0 < 0.94 ? $0 : nil } }

    var body: some View {
        Button { player.play(video, in: list); player.expanded = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                Thumb(video: video, hq: true)
                    .overlay(alignment: .bottomTrailing) { if let d = video.duration { DurationBadge(text: d) } }
                    .overlay(alignment: .bottom) { if let w = watched { WatchedBar(progress: w) } }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                HStack(alignment: .top, spacing: 12) {
                    ChannelAvatar(name: video.channelName, id: video.channelID, url: lib.subs.first { $0.id == video.channelID }?.avatar ?? video.avatar, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        // iPad grid (several columns side by side): two lines reserved so the channel line and views of neighbouring cards line up; a phone has one column, no gap
                        Text(video.title).font(Pro.semibold.font(16, relativeTo: .body)).lineLimit(2, reservesSpace: sizeClass == .regular).multilineTextAlignment(.leading).foregroundStyle(.primary)
                        Text([video.channelName, video.meta].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(Pro.medium.font(13, relativeTo: .footnote)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .videoMenu(video)
        .accessibilityLabel("\(video.title), \(video.channelName)")
    }
}

/// Compact row: scanning lists (search, up next, saved).
struct VideoRow: View {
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
                    Text(video.title).font(Pro.semibold.font(15, relativeTo: .subheadline)).lineLimit(3).multilineTextAlignment(.leading)
                        .foregroundStyle(isCurrent ? Brand.accent : .primary)
                    Text(video.channelName).font(Pro.medium.font(13, relativeTo: .footnote)).foregroundStyle(.secondary).lineLimit(1)
                    if !video.meta.isEmpty { Text(video.meta).font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(.secondary).lineLimit(1) } // the dimmest gray was about 2:1 on black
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

struct SubscribeButton: View {
    @EnvironmentObject var lib: LibraryStore
    let channel: Channel
    var body: some View {
        let on = lib.isSubscribed(channel.id)
        Button { withAnimation(.snappy) { lib.toggleSub(channel) } } label: {
            Text(on ? "구독 중" : "구독").font(Pro.semibold.font(14)).padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(on ? Color.secondary : Color.black)
                .background(on ? AnyShapeStyle(Color.white.opacity(0.12)) : AnyShapeStyle(Color.white), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .sensoryFeedback(.success, trigger: on)
        .accessibilityLabel(on ? "구독 중, 누르면 취소" : "구독")
    }
}

struct EmptyState: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(Pro.semibold.font(18))
            Text(detail).font(Pro.medium.font(14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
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

/// Wide screens (iPad) get as many columns as fit; a phone gets one.
let cardColumns = [GridItem(.adaptive(minimum: 340), spacing: 20, alignment: .top)]

/// Tall cover of a Short for the full-screen player: the same picture slides in under the finger and covers the player until the video starts.
struct ShortThumb: View {
    let video: Video
    var body: some View {
        Color.black.overlay {
            AsyncImage(url: video.thumbShort) { p in
                switch p {
                case .success(let img): img.resizable().scaledToFill()
                case .failure: Thumb(video: video, hq: true)
                default: Color.clear
                }
            }
        }
        .clipped()
    }
}
