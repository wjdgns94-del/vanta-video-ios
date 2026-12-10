import SwiftUI
import AuthenticationServices
import CryptoKit
import Security

/// Google sign-in the official way: OAuth 2.0 for iOS apps (PKCE, system sign-in sheet via ASWebAuthenticationSession), never a web view.
/// It needs one value from Google Cloud: the iOS OAuth client ID (Info.plist GoogleClientID <- Config.xcconfig GOOGLE_CLIENT_ID). Empty = sign-in stays off.
/// Scope: youtube (read + write subscriptions, playlists, likes). Tokens: refresh token in the Keychain, access token in memory.
/// What it gives (YouTube Data API v3): your subscriptions, your playlists and their videos, your liked videos; subscribe/unsubscribe/like write-through.
/// What the API does not give: the personalised home feed, watch history, "Watch later" (not exposed). Quota: 10,000 units a day; a sync costs a few dozen.
/// shortcut: while the Google consent screen is in "Testing" the refresh token dies after 7 days; sync then asks you to sign in again.
@MainActor
final class AccountStore: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var signedIn = false
    @Published private(set) var name: String?
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var lastSync: Date?

    private weak var library: LibraryStore?
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var session: ASWebAuthenticationSession?
    private static let tokenKey = "vanta.google.refresh"
    private static let api = "https://www.googleapis.com/youtube/v3/"

    init(library: LibraryStore) {
        self.library = library
        super.init()
        // UserDefaults is wiped when the app is deleted but the Keychain is not: no marker = fresh install, so drop any token left behind.
        if !UserDefaults.standard.bool(forKey: "vanta.installed") { Keychain.delete(Self.tokenKey); UserDefaults.standard.set(true, forKey: "vanta.installed") }
        signedIn = Keychain.get(Self.tokenKey) != nil
        name = UserDefaults.standard.string(forKey: "vanta.google.name")
        lastSync = UserDefaults.standard.object(forKey: "vanta.google.sync") as? Date
    }

    static var clientID: String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String, s.hasSuffix(".apps.googleusercontent.com") else { return nil }
        return s
    }
    var available: Bool { Self.clientID != nil }
    private var redirectScheme: String { "com.googleusercontent.apps." + (Self.clientID ?? "").replacingOccurrences(of: ".apps.googleusercontent.com", with: "") }
    private var redirectURI: String { redirectScheme + ":/oauth2redirect" }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    // MARK: sign in / out
    func signIn() async {
        guard let cid = Self.clientID, !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            let verifier = Self.randomString(48)
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            let state = Self.randomString(16)
            var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
            c.queryItems = [
                .init(name: "client_id", value: cid), .init(name: "redirect_uri", value: redirectURI), .init(name: "response_type", value: "code"),
                .init(name: "scope", value: "https://www.googleapis.com/auth/youtube https://www.googleapis.com/auth/youtube.force-ssl"), .init(name: "code_challenge", value: challenge),
                .init(name: "code_challenge_method", value: "S256"), .init(name: "state", value: state),
            ]
            let back = try await webSignIn(c.url!)
            let q = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard q.first(where: { $0.name == "state" })?.value == state, let code = q.first(where: { $0.name == "code" })?.value else {
                throw AccountError.msg("로그인이 취소됐거나 응답이 올바르지 않아요.")
            }
            let t = try await Self.tokenRequest(["client_id": cid, "code": code, "code_verifier": verifier, "grant_type": "authorization_code", "redirect_uri": redirectURI])
            guard let refresh = t["refresh_token"] as? String else { throw AccountError.msg("구글이 로그인 정보를 주지 않았어요. 다시 시도해 주세요.") }
            Keychain.set(refresh, for: Self.tokenKey)
            store(access: t)
            signedIn = true
            await pull()
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            message = nil
        } catch {
            message = Self.words(error)
            Signals.send("auth_fail", detail: ["step": "sign_in", "err": Self.words(error)])
        }
    }

    func signOut() {
        if let t = Keychain.get(Self.tokenKey), let u = URL(string: "https://oauth2.googleapis.com/revoke") { // best effort
            var r = URLRequest(url: u, timeoutInterval: 10); r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(("token=" + Self.form(t)).utf8)
            URLSession.shared.dataTask(with: r).resume()
        }
        Keychain.delete(Self.tokenKey)
        accessToken = nil; signedIn = false; name = nil; message = nil
        UserDefaults.standard.removeObject(forKey: "vanta.google.name")
        library?.clearRemote()
    }

    private func webSignIn(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: redirectScheme) { back, err in
                if let back { cont.resume(returning: back) } else { cont.resume(throwing: err ?? URLError(.cancelled)) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { cont.resume(throwing: AccountError.msg("로그인 창을 열 수 없어요.")) }
        }
    }

    // MARK: tokens
    private func store(access t: [String: Any]) {
        accessToken = t["access_token"] as? String
        expiry = Date().addingTimeInterval((t["expires_in"] as? Double ?? 3000) - 60)
    }

    private func token() async throws -> String {
        if let a = accessToken, expiry > Date() { return a }
        guard let cid = Self.clientID, let refresh = Keychain.get(Self.tokenKey) else { throw AccountError.msg("로그인이 필요해요.") }
        do {
            store(access: try await Self.tokenRequest(["client_id": cid, "refresh_token": refresh, "grant_type": "refresh_token"]))
        } catch AccountError.invalidGrant {
            Keychain.delete(Self.tokenKey); signedIn = false; accessToken = nil
            Signals.send("auth_fail", detail: ["step": "refresh", "err": "invalid_grant"])
            throw AccountError.msg("로그인이 만료됐어요. 다시 로그인해 주세요.")
        }
        guard let a = accessToken else { throw AccountError.msg("로그인 정보를 받지 못했어요.") }
        return a
    }

    private static func tokenRequest(_ f: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(f.map { $0.key + "=" + form($0.value) }.sorted().joined(separator: "&").utf8)
        let (d, resp) = try await URLSession.shared.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        if (resp as? HTTPURLResponse)?.statusCode == 200 { return j }
        if j["error"] as? String == "invalid_grant" { throw AccountError.invalidGrant }
        throw AccountError.msg("구글 로그인 서버가 거절했어요 (\(j["error"] as? String ?? "오류")).")
    }

    // MARK: YouTube Data API
    @discardableResult
    private func call(_ method: String, _ path: String, _ query: [String: String] = [:], body: [String: Any]? = nil) async throws -> [String: Any] {
        var c = URLComponents(string: Self.api + path)!
        c.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        for attempt in 0..<2 {
            var r = URLRequest(url: c.url!, timeoutInterval: 15)
            r.httpMethod = method
            let tk = try await token()
            r.setValue("Bearer " + tk, forHTTPHeaderField: "Authorization")
            if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            let (d, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401, attempt == 0 { accessToken = nil; continue } // expired early: refresh once
            if (200..<300).contains(code) { return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
            let parsed = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
            let errs = (parsed?["error"] as? [String: Any])?["errors"] as? [[String: Any]]
            let reason = errs?.first?["reason"] as? String ?? "\(code)"
            switch reason {
            case "quotaExceeded": throw AccountError.msg("오늘 유튜브 사용 한도를 다 썼어요. 내일 다시 시도해 주세요.")
            case "insufficientPermissions", "forbidden" where code == 403 && path == "commentThreads": throw AccountError.msg("댓글을 보려면 다시 로그인해 주세요.")
            case "commentsDisabled": throw AccountError.msg("이 영상은 댓글을 막아 뒀어요.")
            default: throw AccountError.msg("유튜브가 요청을 거절했어요 (\(reason)).")
            }
        }
        throw AccountError.msg("유튜브에 연결하지 못했어요.")
    }

    private func pages(_ path: String, _ query: [String: String], max: Int = 4) async throws -> [[String: Any]] {
        var items: [[String: Any]] = [], next: String?
        for _ in 0..<max {
            var q = query; q["maxResults"] = "50"; if let next { q["pageToken"] = next }
            let j = try await call("GET", path, q)
            items += j["items"] as? [[String: Any]] ?? []
            next = j["nextPageToken"] as? String
            if next == nil { break }
        }
        return items
    }

    /// Pulls subscriptions, playlists (with videos) and liked videos into the library. Reads only; costs a few dozen quota units.
    func sync() async {
        guard signedIn, !busy else { return }
        busy = true; message = nil
        defer { busy = false }
        await pull()
    }

    private func pull() async {
        guard let lib = library else { return }
        do {
            let me = try await call("GET", "channels", ["part": "snippet", "mine": "true"])
            if let first = (me["items"] as? [[String: Any]])?.first, let n = (first["snippet"] as? [String: Any])?["title"] as? String {
                name = n; UserDefaults.standard.set(n, forKey: "vanta.google.name")
            }
            let subs = try await pages("subscriptions", ["part": "snippet", "mine": "true", "order": "alphabetical"], max: 20).compactMap { it -> Channel? in
                guard let sn = it["snippet"] as? [String: Any], let cid = (sn["resourceId"] as? [String: Any])?["channelId"] as? String else { return nil }
                let th = (sn["thumbnails"] as? [String: Any])?["default"] as? [String: Any]
                return Channel(id: cid, name: sn["title"] as? String ?? "", avatar: (th?["url"] as? String).flatMap(URL.init(string:)), subscriptionID: it["id"] as? String)
            }
            var lists: [Playlist] = []
            for p in try await pages("playlists", ["part": "snippet", "mine": "true"]) {
                guard let pid = p["id"] as? String, let title = (p["snippet"] as? [String: Any])?["title"] as? String else { continue }
                let vids = try await pages("playlistItems", ["part": "snippet", "playlistId": pid], max: 4).compactMap { Self.video(playlistItem: $0) }
                lists.append(Playlist(name: title, videos: vids, ytID: pid, remote: true))
            }
            let liked = try await pages("videos", ["part": "snippet,contentDetails", "myRating": "like"], max: 3).compactMap { Self.video(videoItem: $0) }
            lists.insert(Playlist(name: "좋아요 표시한 영상", videos: liked, ytID: "LL", remote: true), at: 0)
            lib.applyRemote(subs: subs, playlists: lists, liked: Set(liked.map(\.id)))
            lastSync = Date(); UserDefaults.standard.set(lastSync, forKey: "vanta.google.sync")
        } catch {
            message = Self.words(error)
            if (error as? AccountError)?.isSession != true { Signals.send("auth_fail", detail: ["step": "sync", "err": Self.words(error)]) }
        }
    }

    /// One page (20) of a video's top-level comments, best first. Official Data API, reads only; 1 quota unit per call.
    /// shortcut: needs the Google sign-in (YouTube has no keyless public comment list); relevance order, no replies.
    func comments(for videoID: String, page: String? = nil) async throws -> (items: [VideoComment], next: String?) {
        var q = ["part": "snippet", "videoId": videoID, "order": "relevance", "maxResults": "20", "textFormat": "plainText"]
        if let page { q["pageToken"] = page }
        let j = try await call("GET", "commentThreads", q)
        let items = (j["items"] as? [[String: Any]] ?? []).compactMap { t -> VideoComment? in
            guard let id = t["id"] as? String, let sn = t["snippet"] as? [String: Any],
                  let c = (sn["topLevelComment"] as? [String: Any])?["snippet"] as? [String: Any],
                  let text = c["textDisplay"] as? String, !text.isEmpty else { return nil }
            return VideoComment(id: id, author: (c["authorDisplayName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "@")),
                                avatar: (c["authorProfileImageUrl"] as? String).flatMap(URL.init(string:)), text: text,
                                likes: c["likeCount"] as? Int ?? 0, replies: sn["totalReplyCount"] as? Int ?? 0,
                                when: (c["publishedAt"] as? String).flatMap { Self.iso.date(from: $0) })
        }
        return (items, j["nextPageToken"] as? String)
    }
    private static let iso = ISO8601DateFormatter()

    // MARK: write-through (best effort; the local library already changed)
    func setSubscribed(_ c: Channel, _ on: Bool) async {
        guard signedIn else { return }
        do {
            if on {
                let j = try await call("POST", "subscriptions", ["part": "snippet"], body: ["snippet": ["resourceId": ["kind": "youtube#channel", "channelId": c.id]]])
                if let id = j["id"] as? String { library?.setSubscriptionID(id, for: c.id) }
            } else {
                var sid = c.subscriptionID
                if sid == nil {
                    let found = try await call("GET", "subscriptions", ["part": "id", "mine": "true", "forChannelId": c.id])
                    sid = (found["items"] as? [[String: Any]])?.first?["id"] as? String
                }
                if let sid { try await call("DELETE", "subscriptions", ["id": sid]) }
            }
        } catch { message = Self.words(error) }
    }

    func setLiked(_ v: Video, _ on: Bool) async {
        guard signedIn else { return }
        do { try await call("POST", "videos/rate", ["id": v.id, "rating": on ? "like" : "none"]) } catch { message = Self.words(error) }
    }

    // MARK: parsing + helpers
    private static func video(playlistItem it: [String: Any]) -> Video? {
        guard let sn = it["snippet"] as? [String: Any], let id = (sn["resourceId"] as? [String: Any])?["videoId"] as? String, isVideoID(id), let title = sn["title"] as? String,
              title != "Private video", title != "Deleted video" else { return nil }
        return Video(id: id, title: title, channelName: sn["videoOwnerChannelTitle"] as? String ?? "", channelID: sn["videoOwnerChannelId"] as? String)
    }
    private static func video(videoItem it: [String: Any]) -> Video? {
        guard let id = it["id"] as? String, isVideoID(id), let sn = it["snippet"] as? [String: Any], let title = sn["title"] as? String else { return nil }
        let iso = (it["contentDetails"] as? [String: Any])?["duration"] as? String
        return Video(id: id, title: title, channelName: sn["channelTitle"] as? String ?? "", channelID: sn["channelId"] as? String,
                     duration: iso.flatMap { isoDuration($0) })
    }
    /// "PT1H2M3S" -> "1:02:03"
    static func isoDuration(_ s: String) -> String? {
        guard let m = try? NSRegularExpression(pattern: #"^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$"#).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func n(_ i: Int) -> Int { Range(m.range(at: i), in: s).flatMap { Int(s[$0]) } ?? 0 }
        let h = n(1), mi = n(2), se = n(3)
        return h > 0 ? String(format: "%d:%02d:%02d", h, mi, se) : String(format: "%d:%02d", mi, se)
    }
    static func words(_ e: Error) -> String {
        if case AccountError.msg(let s) = e { return s }
        return (e as? URLError) != nil ? "연결을 확인해 주세요." : e.localizedDescription
    }
    private static func form(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))) ?? s }
    private static func randomString(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n); _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return Data(b).base64URL
    }
}

enum AccountError: Error {
    case msg(String), invalidGrant
    var isSession: Bool { if case .msg(let s) = self { return s.contains("로그인") }; return true }
}

private extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
}

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.vantaplayer.client", kSecAttrAccount as String: key]
    }
    static func set(_ value: String, for key: String) {
        delete(key)
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func delete(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
