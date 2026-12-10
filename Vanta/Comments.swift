import SwiftUI

struct VideoComment: Identifiable, Hashable {
    let id: String
    let author: String
    let avatar: URL?
    let text: String
    let likes: Int
    let replies: Int
    let when: Date?
}

/// Comments of one video through the signed-in Google account (YouTube Data API). Pages of 20, best first.
@MainActor
final class CommentsModel: ObservableObject {
    @Published private(set) var items: [VideoComment] = []
    @Published private(set) var loading = false
    @Published private(set) var loaded = false
    @Published private(set) var error: String?
    @Published private(set) var hasMore = false
    private var next: String?
    private var videoID: String?

    func reload(_ id: String, _ account: AccountStore) async {
        videoID = id; items = []; next = nil; hasMore = false; loaded = false; error = nil
        await fetch(account)
    }
    func more(_ account: AccountStore) async { if hasMore { await fetch(account) } }

    private func fetch(_ account: AccountStore) async {
        guard let id = videoID, !loading else { return }
        loading = true; defer { loading = false }
        do {
            let r = try await account.comments(for: id, page: next)
            guard id == videoID else { return } // another video was opened meanwhile
            items += r.items.filter { c in !items.contains { $0.id == c.id } }
            next = r.next; hasMore = r.next != nil; error = nil
        } catch { if id == videoID { self.error = AccountStore.words(error) } }
        if id == videoID { loaded = true }
    }
}

private let relative: RelativeDateTimeFormatter = {
    let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "ko_KR"); f.unitsStyle = .short; return f
}()

/// The row under the video: first comment as a preview, tap opens the full list (like YouTube's own app).
struct CommentsBlock: View {
    @EnvironmentObject var account: AccountStore
    let video: Video
    @StateObject private var model = CommentsModel()
    @State private var open = false

    @ViewBuilder var body: some View {
        if account.available {
            Group {
                if account.signedIn, !(model.error?.contains("다시 로그인") ?? false) { preview } else { signIn }
            }
            .task(id: video.id + (account.signedIn ? "+" : "")) { if account.signedIn { await model.reload(video.id, account) } }
            .sheet(isPresented: $open) { CommentsSheet(model: model) }
        }
    }

    private var preview: some View {
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("댓글").font(Pro.semibold.font(15))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                }
                if let c = model.items.first {
                    HStack(alignment: .top, spacing: 10) {
                        Avatar(name: c.author, url: c.avatar, size: 26)
                        Text(c.text).font(Pro.medium.font(14)).lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                } else if let e = model.error { Text(e).font(Pro.medium.font(13)).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                else if model.loaded { Text("아직 댓글이 없어요").font(Pro.medium.font(13)).foregroundStyle(.secondary) }
                else { ProgressView().controlSize(.small) }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .accessibilityLabel("댓글 보기")
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("댓글").font(Pro.semibold.font(15))
            Text("댓글은 유튜브 공식 방식으로 가져와서 구글 로그인이 필요해요.").font(Pro.medium.font(13)).foregroundStyle(.secondary)
            Button { Task { await account.signIn() } } label: { Label(account.busy ? "로그인 중…" : "Google로 로그인", systemImage: "person.crop.circle").frame(minHeight: 44) }
                .buttonStyle(.bordered).disabled(account.busy)
            if let m = account.message ?? model.error { Text(m).font(.footnote).foregroundStyle(.red) }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct CommentsSheet: View {
    @EnvironmentObject var account: AccountStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: CommentsModel

    var body: some View {
        NavigationStack {
            List {
                if model.items.isEmpty, model.loaded { EmptyState(symbol: "text.bubble", title: model.error ?? "아직 댓글이 없어요", detail: "").emptyRow() }
                ForEach(model.items) { c in
                    HStack(alignment: .top, spacing: 12) {
                        Avatar(name: c.author, url: c.avatar, size: 36)
                        VStack(alignment: .leading, spacing: 5) {
                            Text([c.author, c.when.map { relative.localizedString(for: $0, relativeTo: Date()) }].compactMap { $0 }.joined(separator: " · "))
                                .font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(.secondary).lineLimit(1)
                            Text(c.text).font(Pro.medium.font(15, relativeTo: .subheadline)).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 16) {
                                Label(koCount(c.likes), systemImage: "hand.thumbsup").labelStyle(.titleAndIcon)
                                if c.replies > 0 { Label("답글 \(c.replies)", systemImage: "arrow.turn.down.right") }
                            }
                            .font(Pro.medium.font(12, relativeTo: .caption)).foregroundStyle(.secondary)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .onAppear { if c.id == model.items.last?.id { Task { await model.more(account) } } }
                }
                if model.loading { ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden) }
                else if let e = model.error, !model.items.isEmpty { Text(e).font(Pro.medium.font(13)).foregroundStyle(.secondary).listRowSeparator(.hidden) }
            }
            .listStyle(.plain)
            .navigationTitle("댓글").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
