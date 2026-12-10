import Foundation
import UIKit

/// Failure signals for the repair loop. Format "vanta.signal.v1", one JSON object per line:
///   schema, ts (ISO8601 UTC), kind, app_ver, build, ios, device, script_rev, stage ("watch"|"embed"|"app"), code (Int|null), video_id (String|null), detail ({String:String}, no search terms)
/// kinds: play_fail (code 150 page never opened a player, 151 bot/sign-in check, 152 stuck, 153 web engine died, 154 muted, 100/101/2/5 embed errors; the official player's own errors are 1000 + its code),
///        play_gave_up (every path failed), embed_fallback (watch page failed, ads can't be hidden in the embed),
///        ad_leak (an ad survived skipping for 8 s), ad_seen (an ad appeared and was skipped; at most once a day), rules_compile_fail,
///        script_not_injected (page loaded, no hello from player.js), auth_fail (Google sign-in or sync failed; detail.step sign_in|refresh|sync), search_parse_fail, related_parse_fail, shorts_parse_fail (no Shorts for any channel or title), feed_fail (every channel feed failed), debug_video_snap (debug builds only: size of the watch page's video).
/// Every signal is kept in Documents/signals.jsonl (private to the app: no Files-app sharing; Settings > 최근 신호 기록 shows it) and, if Info.plist SignalEndpoint is set, POSTed as that JSON body.
/// The endpoint is empty by default: no key and no server ship with the app. Unsent signals wait in UserDefaults and retry on the next signal or launch.
@MainActor
enum Signals {
    private static let pendingKey = "vanta.signals.pending", lastKey = "vanta.signals.last"
    private static let quiet: [String: TimeInterval] = ["ad_seen": 86_400] // kinds with their own repeat window; others 30 minutes
    private static var sending = false

    static var endpoint: URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "SignalEndpoint") as? String, s.hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
    private static var fileURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("signals.jsonl") }

    static func send(_ kind: String, stage: String = "app", code: Int? = nil, videoID: String? = nil, detail: [String: String] = [:]) {
        // Same kind + video + code is reported once per window so a broken page does not flood the line.
        let key = "\(kind)|\(stage)|\(videoID ?? "")|\(code ?? 0)"
        var last = UserDefaults.standard.dictionary(forKey: lastKey) as? [String: Double] ?? [:]
        let now = Date().timeIntervalSince1970
        if let t = last[key] ?? last[kind], now - t < (quiet[kind] ?? 1800) { return }
        last[key] = now; if quiet[kind] != nil { last[kind] = now }
        if last.count > 200 { last = last.filter { now - $0.value < 86_400 } }
        UserDefaults.standard.set(last, forKey: lastKey)

        let info = Bundle.main.infoDictionary
        let body: [String: Any] = [
            "schema": "vanta.signal.v1", "ts": ISO8601DateFormatter().string(from: Date()), "kind": kind,
            "app_ver": info?["CFBundleShortVersionString"] as? String ?? "", "build": info?["CFBundleVersion"] as? String ?? "",
            "ios": UIDevice.current.systemVersion, "device": machine(), "script_rev": PlayerEngine.scriptRev, "stage": stage,
            "code": code.map { $0 as Any } ?? NSNull(), "video_id": videoID.map { $0 as Any } ?? NSNull(), "detail": detail.mapValues { String($0.prefix(160)) },
        ]
        guard JSONSerialization.isValidJSONObject(body), let line = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let text = String(data: line, encoding: .utf8) else { return }
        append(text)
        guard endpoint != nil else { return }
        var pending = UserDefaults.standard.stringArray(forKey: pendingKey) ?? []
        pending.append(text); if pending.count > 30 { pending.removeFirst(pending.count - 30) }
        UserDefaults.standard.set(pending, forKey: pendingKey)
        flush()
    }

    /// Sends what is waiting; failures stay queued. Never blocks playback (fire and forget).
    static func flush() {
        guard let url = endpoint, !sending, !(UserDefaults.standard.stringArray(forKey: pendingKey) ?? []).isEmpty else { return }
        sending = true
        Task {
            var pending = UserDefaults.standard.stringArray(forKey: pendingKey) ?? []
            while let text = pending.first {
                var req = URLRequest(url: url, timeoutInterval: 10)
                req.httpMethod = "POST"; req.httpBody = Data(text.utf8)
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                guard let (_, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true else { break }
                pending.removeFirst()
                UserDefaults.standard.set(pending, forKey: pendingKey)
            }
            sending = false
        }
    }

    static func recent(_ n: Int = 20) -> [String] {
        guard let s = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return Array(s.split(separator: "\n").suffix(n).map(String.init))
    }

    private static func append(_ line: String) {
        var s = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        s += line + "\n"
        let lines = s.split(separator: "\n", omittingEmptySubsequences: true)
        if lines.count > 200 { s = lines.suffix(200).joined(separator: "\n") + "\n" } // keep the file small
        try? s.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private static func machine() -> String {
        var u = utsname(); uname(&u)
        return withUnsafePointer(to: &u.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
    }
}
