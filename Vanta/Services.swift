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
                for (k, v) in d.sorted(by: { $0.key < $1.key }) where k != "videoRenderer" && k != "channelRenderer" { walk(v) } // order below
                if let r = d["videoRenderer"] as? [String: Any], let id = r["videoId"] as? String, isVideoID(id), seen.insert(id).inserted {
                    let owner = ((r["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first
                    let cid = ((owner?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
                    out.append(.video(Video(id: id, title: text(r["title"]) ?? "", channelName: text(r["ownerText"]) ?? "", channelID: cid,
                                            duration: text(r["lengthText"]), views: text(r["viewCountText"]), published: text(r["publishedTimeText"]))))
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

    /// Newest first across all channels; one broken channel never hides the others. `failed` counts channels that errored.
    static func merged(_ channels: [Channel]) async -> (videos: [Video], failed: Int) {
        var all: [Video] = [], failed = 0
        for chunk in stride(from: 0, to: channels.count, by: 8).map({ Array(channels[$0..<min($0 + 8, channels.count)]) }) {
            await withTaskGroup(of: [Video]?.self) { g in
                for c in chunk { g.addTask { try? await latest(c.id) } }
                for await r in g { if let r { all += r } else { failed += 1 } }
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
