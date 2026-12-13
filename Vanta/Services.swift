import Foundation

// All data comes from public, keyless pages: YouTube's search results page and each channel's public RSS feed.
// No YouTube Data API key, no sign-in, no youtubei endpoints.

enum SearchItem: Identifiable {
    case video(Video), channel(Channel)
    var id: String { switch self { case .video(let v): return "v" + v.id; case .channel(let c): return "c" + c.id } }
}

private func fetch(_ url: URL, desktop: Bool = true) async throws -> Data {
    var req = URLRequest(url: url, timeoutInterval: 12) // a hung request must not freeze a screen
    req.setValue(desktop ? "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36" : "Mozilla/5.0", forHTTPHeaderField: "User-Agent")
    req.setValue("ko-KR,ko;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return data
}

enum SearchService {
    /// The search box's suggestions while typing (YouTube's own suggest endpoint, no key). Empty on any failure: the box just shows no suggestions.
    static func suggestions(_ term: String) async -> [String] {
        var c = URLComponents(string: "https://suggestqueries.google.com/complete/search")!
        c.queryItems = [.init(name: "client", value: "firefox"), .init(name: "ds", value: "yt"), .init(name: "hl", value: "ko"), .init(name: "q", value: term)]
        guard let url = c.url, let data = try? await fetch(url), let json = try? JSONSerialization.jsonObject(with: data) as? [Any], json.count > 1, let list = json[1] as? [String] else { return [] }
        return Array(list.prefix(8))
    }
    /// shortcut: reads the JSON YouTube embeds in its results page; if that markup changes, search throws parseFailed and the app sends a search_parse_fail signal.
    /// First page only (no continuation tokens: those need the youtubei endpoints).
    static func search(_ term: String) async throws -> [SearchItem] {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [.init(name: "search_query", value: term)]
        let data = try await fetch(c.url!)
        guard let html = String(data: data, encoding: .utf8), let root = initialData(html) else { throw ServiceError.parseFailed }
        return items(in: root)
    }

    static func initialData(_ html: String) -> Any? {
        guard let a = html.range(of: "var ytInitialData = "), let b = html.range(of: ";</script>", range: a.upperBound..<html.endIndex) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(html[a.upperBound..<b.lowerBound].utf8))
    }

    /// A results card in YouTube's other page shape (lockupViewModel): video and channel cards; playlists and the rest are skipped.
    private static func lockupItem(_ l: [String: Any]) -> SearchItem? {
        func dig(_ o: Any?, _ keys: String...) -> Any? { keys.reduce(o) { ($0 as? [String: Any])?[$1] } }
        guard let id = l["contentId"] as? String else { return nil }
        let meta = dig(l, "metadata", "lockupMetadataViewModel")
        guard let title = dig(meta, "title", "content") as? String else { return nil }
        switch l["contentType"] as? String {
        case "LOCKUP_CONTENT_TYPE_VIDEO":
            guard isVideoID(id) else { return nil }
            let rows = (dig(meta, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []).map { $0["metadataParts"] as? [[String: Any]] ?? [] }
            let byline = rows.first ?? []  // channel name, views, how long ago
            // the channel id sits on the avatar when the card has one, else on the channel name in the first row
            var channel = dig(meta, "image", "decoratedAvatarViewModel", "rendererContext", "commandContext", "onTap", "innertubeCommand", "browseEndpoint", "browseId") as? String
            if channel == nil, let run = (byline.first.flatMap { dig($0, "text", "commandRuns") } as? [[String: Any]])?.first { channel = dig(run, "onTap", "innertubeCommand", "browseEndpoint", "browseId") as? String }
            let pic = (dig(meta, "image", "decoratedAvatarViewModel", "avatar", "avatarViewModel", "image", "sources") as? [[String: Any]])?.last?["url"] as? String
            let badges = (dig(l, "contentImage", "thumbnailViewModel", "overlays") as? [[String: Any]] ?? [])
                .flatMap { dig($0, "thumbnailBottomOverlayViewModel", "badges") as? [[String: Any]] ?? [] }
            let time = badges.compactMap { dig($0, "thumbnailBadgeViewModel", "text") as? String }.first { $0.contains(":") }
            var views: String?, ago: String?
            if byline.count > 1 { views = byline[1]["accessibilityLabel"] as? String; if views == nil { views = dig(byline[1], "text", "content") as? String } }
            if byline.count > 2 { ago = dig(byline[2], "text", "content") as? String }
            return .video(Video(id: id, title: title, channelName: byline.first.flatMap { dig($0, "text", "content") as? String } ?? "", channelID: channel,
                                duration: time, views: views, published: ago, avatar: pic.flatMap(URL.init(string:))))
        case "LOCKUP_CONTENT_TYPE_CHANNEL":
            guard id.hasPrefix("UC") else { return nil }
            var av = (dig(l, "contentImage", "decoratedAvatarViewModel", "avatar", "avatarViewModel", "image", "sources") as? [[String: Any]])?.last?["url"] as? String
            if av?.hasPrefix("//") == true { av = "https:" + av! }
            return .channel(Channel(id: id, name: title, avatar: av.flatMap(URL.init(string:))))
        default: return nil
        }
    }

    /// Walks the page JSON once, in order, and keeps video and channel cards.
    static func items(in root: Any) -> [SearchItem] {
        var out: [SearchItem] = [], seen = Set<String>()
        func text(_ o: Any?) -> String? {
            guard let d = o as? [String: Any] else { return nil }
            if let s = d["simpleText"] as? String { return s }
            return (d["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        }
        func walk(_ o: Any) {
            if let d = o as? [String: Any] {
                for (k, v) in d.sorted(by: { $0.key < $1.key }) where k != "videoRenderer" && k != "channelRenderer" && k != "lockupViewModel" { walk(v) } // order below
                if let r = d["videoRenderer"] as? [String: Any], let id = r["videoId"] as? String, isVideoID(id), seen.insert(id).inserted {
                    let owner = ((r["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first
                    let cid = ((owner?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
                    let pic = ((((r["channelThumbnailSupportedRenderers"] as? [String: Any])?["channelThumbnailWithLinkRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                    out.append(.video(Video(id: id, title: text(r["title"]) ?? "", channelName: text(r["ownerText"]) ?? "", channelID: cid,
                                            duration: text(r["lengthText"]), views: text(r["viewCountText"]), published: text(r["publishedTimeText"]), avatar: pic.flatMap(URL.init(string:)))))
                } else if let l = d["lockupViewModel"] as? [String: Any], let cid = l["contentId"] as? String, let item = lockupItem(l), seen.insert(cid).inserted { // the same page in its other shape (YouTube serves either, by experiment)
                    out.append(item)
                } else if let r = d["channelRenderer"] as? [String: Any], let id = r["channelId"] as? String, seen.insert(id).inserted {
                    var av = ((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
                    if av?.hasPrefix("//") == true { av = "https:" + av! }
                    out.append(.channel(Channel(id: id, name: text(r["title"]) ?? "", avatar: av.flatMap(URL.init(string:)))))
                }
            } else if let a = o as? [Any] { a.forEach(walk) }
        }
        walk(root)
        return out
    }
}

/// YouTube's own "related" list from a video's public watch page (the list beside the player). No key, no sign-in.
/// shortcut: reads lockupViewModel cards; if that markup changes the list comes back empty and the app sends a related_parse_fail signal.
enum RelatedService {
    static func related(_ videoID: String) async throws -> [Video] {
        guard isVideoID(videoID) else { return [] }
        let data = try await fetch(URL(string: "https://www.youtube.com/watch?v=\(videoID)")!)
        guard let html = String(data: data, encoding: .utf8), let root = SearchService.initialData(html) else { throw ServiceError.parseFailed }
        return videos(in: dig(root, "contents", "twoColumnWatchNextResults", "secondaryResults") ?? [String: Any]())
    }

    private static func dig(_ o: Any?, _ keys: String...) -> Any? {
        keys.reduce(o) { ($0 as? [String: Any])?[$1] }
    }

    static func videos(in root: Any) -> [Video] {
        var out: [Video] = []
        func walk(_ o: Any) {
            if let a = o as? [Any] { a.forEach(walk); return }
            guard let d = o as? [String: Any] else { return }
            guard let l = d["lockupViewModel"] as? [String: Any] else { d.values.forEach(walk); return }
            let meta = dig(l, "metadata", "lockupMetadataViewModel")
            guard l["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO", let id = l["contentId"] as? String, isVideoID(id),
                  let title = dig(meta, "title", "content") as? String else { return }
            let rows = (dig(meta, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []).map { row in
                (row["metadataParts"] as? [[String: Any]] ?? []).compactMap { dig($0, "text", "content") as? String }
            }
            let badges = (dig(l, "contentImage", "thumbnailViewModel", "overlays") as? [[String: Any]] ?? [])
                .flatMap { dig($0, "thumbnailBottomOverlayViewModel", "badges") as? [[String: Any]] ?? [] }
            let time = badges.compactMap { dig($0, "thumbnailBadgeViewModel", "text") as? String }.first { $0.contains(":") }
            let stats = rows.count > 1 ? rows[1] : []
            let channel = dig(meta, "image", "decoratedAvatarViewModel", "rendererContext", "commandContext", "onTap", "innertubeCommand", "browseEndpoint", "browseId") as? String
            let pic = (dig(meta, "image", "decoratedAvatarViewModel", "avatar", "avatarViewModel", "image", "sources") as? [[String: Any]])?.last?["url"] as? String
            out.append(Video(id: id, title: title, channelName: rows.first?.first ?? "", channelID: channel, duration: time,
                             views: stats.count > 1 ? "조회수 " + stats[0] + "회" : nil, published: stats.last, avatar: pic.flatMap(URL.init(string:))))
        }
        walk(root)
        return out
    }

    /// One list out of several: take turns between seeds, drop repeats and anything already seen.
    static func mix(_ lists: [[Video]], excluding seen: Set<String>, limit: Int = 60) -> [Video] {
        var out: [Video] = [], used = seen
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where i < l.count && out.count < limit {
                if used.insert(l[i].id).inserted { out.append(l[i]) }
            }
        }
        return out
    }
}

/// Shorts from public pages: a channel's Shorts tab and search results for "<words> #shorts". No key, no sign-in.
/// shortcut: reads shortsLockupViewModel cards; if that markup changes the list is empty and the app sends a shorts_parse_fail signal.
enum ShortsService {
    static func channel(_ id: String, name: String) async throws -> [Video] {
        guard id.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { return [] }
        return try await page(URL(string: "https://www.youtube.com/channel/\(id)/shorts")!, channel: (id, name))
    }
    static func search(_ words: String) async throws -> [Video] {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [.init(name: "search_query", value: String(words.prefix(40)) + " #shorts")]
        return try await page(c.url!, channel: nil)
    }
    private static func page(_ url: URL, channel: (id: String, name: String)?) async throws -> [Video] {
        guard let html = String(data: try await fetch(url), encoding: .utf8), let root = SearchService.initialData(html) else { throw ServiceError.parseFailed }
        return videos(in: root, channel: channel)
    }

    static func videos(in root: Any, channel: (id: String, name: String)? = nil) -> [Video] {
        var out: [Video] = []
        func dig(_ o: Any?, _ keys: String...) -> Any? { keys.reduce(o) { ($0 as? [String: Any])?[$1] } }
        func walk(_ o: Any) {
            if let a = o as? [Any] { a.forEach(walk); return }
            guard let d = o as? [String: Any] else { return }
            guard let l = d["shortsLockupViewModel"] as? [String: Any] else { d.values.forEach(walk); return }
            guard let id = dig(l, "onTap", "innertubeCommand", "reelWatchEndpoint", "videoId") as? String, isVideoID(id),
                  let title = dig(l, "overlayMetadata", "primaryText", "content") as? String else { return }
            let parts = dig(l, "overlayMetadata", "secondRow", "metadataParts") as? [[String: Any]] ?? []
            let stats = parts.first.flatMap { dig($0, "text", "content") as? String }
            out.append(Video(id: id, title: title, channelName: channel?.name ?? "", channelID: channel?.id, views: stats, short: true))
        }
        walk(root)
        return out
    }
}

/// A channel's public page: its picture, name and subscriber count (the page is about 3 MB, so callers cache the result).
/// shortcut: reads the og: meta tags and the "구독자 …명" text; if that markup changes the fields come back nil and the screen keeps its letter picture.
enum ChannelPage {
    struct Info { var name: String?, avatar: URL?, subs: String?, banner: URL?, handle: String?, videos: String?, about: String? }
    static func info(_ id: String) async throws -> Info {
        guard id.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { return Info() }
        guard let html = String(data: try await fetch(URL(string: "https://www.youtube.com/channel/\(id)")!), encoding: .utf8) else { throw ServiceError.parseFailed }
        return parse(html)
    }
    static func parse(_ html: String) -> Info {
        func first(_ pattern: String) -> String? {
            guard let m = try? NSRegularExpression(pattern: pattern).firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }
        func plain(_ s: String) -> String { s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'") }
        let pic = first(#"<meta property="og:image" content="([^"]+)""#).map { plain($0).replacingOccurrences(of: "=s900-", with: "=s176-") }
        let banner = first(#""banner":\{"imageBannerViewModel":\{"image":\{"sources":\[\{"url":"([^"]+)""#)
        return Info(name: first(#"<meta property="og:title" content="([^"]+)""#).map(plain), avatar: pic.flatMap(URL.init(string:)), subs: first(#"(구독자 [0-9][0-9.,]*[천만억]?명)"#),
                    banner: banner.flatMap(URL.init(string:)), handle: first(#""canonicalBaseUrl":"/(@[A-Za-z0-9_.\-]+)""#),
                    videos: first(#""content":"(동영상 [0-9][0-9.,]*[천만억]?개)""#), about: first(#"<meta property="og:description" content="([^"]*)""#).map(plain))
    }
}

enum ServiceError: Error { case parseFailed }

/// A channel's latest uploads from its public RSS feed. Shorts are left out (their link is /shorts/).
enum ChannelFeed {
    static func latest(_ channelID: String) async throws -> [Video] {
        guard channelID.range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { return [] }
        let data = try await fetch(URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)")!, desktop: false)
        let p = FeedParser(); let x = XMLParser(data: data); x.delegate = p
        guard x.parse() else { throw ServiceError.parseFailed }
        return p.videos
    }

    /// Newest first across all channels; one broken channel never hides the others. `failed` lists the channels that errored.
    static func merged(_ channels: [Channel]) async -> (videos: [Video], failed: [Channel]) {
        var all: [Video] = [], failed: [Channel] = []
        for chunk in stride(from: 0, to: channels.count, by: 8).map({ Array(channels[$0..<min($0 + 8, channels.count)]) }) {
            await withTaskGroup(of: (Channel, [Video]?).self) { g in
                for c in chunk { g.addTask { (c, try? await latest(c.id)) } }
                for await (c, r) in g { if let r { all += r } else { failed.append(c) } }
            }
        }
        return (all.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }, failed)
    }
}

private final class FeedParser: NSObject, XMLParserDelegate {
    var videos: [Video] = []
    private var cur: Video?, path: [String] = [], buf = "", isShort = false, views: Int?
    private static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
        path.append(e); buf = ""
        if e == "entry" { cur = Video(id: "", title: "", channelName: ""); isShort = false; views = nil }
        if e == "link", cur != nil, a["rel"] == "alternate", (a["href"] ?? "").contains("/shorts/") { isShort = true }
        if e == "media:statistics", let v = a["views"] { views = Int(v) }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { buf += s }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName q: String?) {
        defer { path.removeLast() }
        guard cur != nil else { return }
        let parent = path.dropLast().last
        switch e {
        case "yt:videoId": cur?.id = buf
        case "yt:channelId": cur?.channelID = buf
        case "title" where parent == "entry": cur?.title = buf
        case "name" where parent == "author": cur?.channelName = buf
        case "published": cur?.date = Self.iso.date(from: buf)
        case "entry":
            if var v = cur, isVideoID(v.id), !isShort {
                v.views = views.map { "조회수 " + koCount($0) + "회" }
                videos.append(v)
            }
            cur = nil
        default: break
        }
    }
}

func koCount(_ n: Int) -> String {
    func one(_ x: Double, _ unit: String) -> String { (x >= 10 ? String(Int(x)) : String(format: "%.1f", x).replacingOccurrences(of: ".0", with: "")) + unit }
    switch n {
    case ..<1000: return String(n)
    case ..<10_000: return one(Double(n) / 1000, "천")
    case ..<100_000_000: return one(Double(n) / 10_000, "만")
    default: return one(Double(n) / 100_000_000, "억")
    }
}

/// Google Takeout "subscriptions.csv": Channel Id,Channel Url,Channel Title (titles may be quoted).
enum SubscriptionCSV {
    static func parse(_ text: String) -> [Channel] {
        text.split(whereSeparator: \.isNewline).dropFirst().compactMap { line in
            let f = fields(String(line))
            guard f.count >= 3, f[0].range(of: #"^UC[A-Za-z0-9_-]{22}$"#, options: .regularExpression) != nil else { return nil }
            return Channel(id: f[0], name: f[2], avatar: nil)
        }
    }
    static func fields(_ line: String) -> [String] {
        var out: [String] = [], cur = "", q = false
        for ch in line {
            if ch == "\"" { q.toggle() } else if ch == "," && !q { out.append(cur); cur = "" } else { cur.append(ch) }
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
