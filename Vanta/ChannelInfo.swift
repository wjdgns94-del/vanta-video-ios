import SwiftUI

/// Channel pictures and subscriber counts by channel id. Related/search lists already carry the picture (Video.avatar);
/// anything else is read once from the channel's public page, one channel at a time, and kept on the device.
@MainActor
final class ChannelInfoCache: ObservableObject {
    static let shared = ChannelInfoCache()
    struct Info: Codable { var avatar: URL?; var subs: String?; var name: String?; var banner: URL?; var handle: String?; var videos: String?; var about: String? }
    @Published private(set) var info: [String: Info]
    private var tried = Set<String>()
    private var chain: Task<Void, Never>?
    private static let key = "vanta.channelInfo"

    private init() {
        info = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Info].self, from: $0) } ?? [:]
    }

    func avatar(_ id: String?) -> URL? { id.flatMap { info[$0]?.avatar } }

    /// full = also the subscriber count (channel screen); otherwise only the picture is needed.
    func load(_ id: String, full: Bool = false) {
        let have = full ? (info[id]?.subs != nil && info[id]?.handle != nil) : info[id]?.avatar != nil
        guard !have, tried.insert(id + (full ? "+" : "")).inserted else { return }
        let before = chain
        chain = Task { await before?.value; await fetch(id) }
    }

    private func fetch(_ id: String) async {
        guard let p = try? await ChannelPage.info(id), p.avatar != nil || p.subs != nil || p.handle != nil else { return }
        var i = info[id] ?? Info()
        i.avatar = p.avatar ?? i.avatar; i.subs = p.subs ?? i.subs; i.name = p.name ?? i.name
        i.banner = p.banner ?? i.banner; i.handle = p.handle ?? i.handle; i.videos = p.videos ?? i.videos; i.about = p.about ?? i.about
        info[id] = i
        while info.count > 400, let k = info.keys.first { info.removeValue(forKey: k) } // shortcut: drops arbitrary old entries, only a cache
        if let d = try? JSONEncoder().encode(info) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

/// Avatar that finds its own picture: the given one, else the cached one, else reads the channel page once.
struct ChannelAvatar: View {
    @ObservedObject private var cache = ChannelInfoCache.shared
    let name: String
    var id: String?
    var url: URL?
    var size: CGFloat = 36
    var body: some View {
        Avatar(name: name, url: url ?? cache.avatar(id), size: size)
            .task(id: id) { if url == nil, let id { cache.load(id) } }
    }
}
