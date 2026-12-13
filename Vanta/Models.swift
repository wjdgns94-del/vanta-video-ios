import Foundation
import SwiftUI

struct Video: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var channelName: String
    var channelID: String?
    var duration: String?   // "12:34" as YouTube prints it (search only)
    var views: String?      // "조회수 1.2만회" or a plain number from the feed
    var published: String?  // "3일 전" (search only)
    var date: Date?         // exact date (feed only)
    var short: Bool?        // a YouTube Short: played full screen, swipe up for the next one
    var avatar: URL?        // channel picture when the list it came from carried one (related, search)

    static func == (a: Video, b: Video) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    // hq720 is sharp but missing on old videos; Thumb falls back to mq.
    var thumbHQ: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/hq720.jpg") }
    var thumbMQ: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg") }
    var thumbShort: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/oardefault.jpg") } // tall cover; 404 on old non-Shorts
    /// Tall cover first, then the wide ones (cropped to fit) when YouTube has no tall one.
    var shortThumbs: [URL?] { [thumbShort, thumbHQ, thumbMQ] }
    var shareURL: URL { isVideoID(id) ? URL(string: "https://youtu.be/\(id)") ?? Self.home : Self.home }
    private static let home = URL(string: "https://www.youtube.com")!

    /// "조회수 1.2만회 · 3일 전" from whatever this source knows.
    var meta: String {
        let when = published ?? date.map { Self.rel.localizedString(for: $0, relativeTo: Date()) }
        return [views, when].compactMap { $0 }.joined(separator: " · ")
    }
    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "ko_KR"); f.unitsStyle = .short; return f
    }()
}

struct Channel: Codable, Identifiable, Hashable {
    let id: String          // UC… channel id
    var name: String
    var avatar: URL?
    var subscriptionID: String?  // YouTube's id for the subscription (needed to unsubscribe), set by Google sign-in sync
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var video: Video
    var position: Double
    var duration: Double
    var watchedAt: Date
    var id: String { video.id }
    var progress: Double { duration > 0 ? min(1, position / duration) : 0 }
    /// Worth resuming: started, not finished.
    var resumable: Bool { position > 10 && progress < 0.94 }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var videos: [Video] = []
    var ytID: String?    // set for playlists that come from the signed-in Google account
    var remote: Bool?    // true = mirror of a YouTube playlist: read-only here
}

/// Title typeface: Pretendard (SIL OFL 1.1, bundled in Vanta/Fonts). Font.custom falls back to system if a file is missing.
enum Pro: String {
    case medium = "Pretendard-Medium", semibold = "Pretendard-SemiBold", extrabold = "Pretendard-ExtraBold"
    func font(_ size: CGFloat, relativeTo style: Font.TextStyle = .body) -> Font { .custom(rawValue, size: size, relativeTo: style) }
}

/// YouTube's dark theme (the official app's own greys), so every screen sits on the same background.
enum YT {
    static let bg = Color(red: 15 / 255, green: 15 / 255, blue: 15 / 255)        // #0F0F0F page and tab bar
    static let surface = Color(red: 39 / 255, green: 39 / 255, blue: 39 / 255)   // #272727 chips, pills, cards
    static let sheet = Color(red: 33 / 255, green: 33 / 255, blue: 33 / 255)     // #212121 bottom sheets, mini player
    static let primary = Color(red: 241 / 255, green: 241 / 255, blue: 241 / 255) // #F1F1F1
    static let secondary = Color(red: 170 / 255, green: 170 / 255, blue: 170 / 255) // #AAAAAA
}

enum Brand {
    // YouTube's link blue on dark (#3EA6FF): selected state marks and links. Everything else is YouTube's black, white and greys.
    static let accent = Color(red: 62 / 255, green: 166 / 255, blue: 1.0)
    static let red = Color(red: 1, green: 0, blue: 0) // YouTube's red: only the progress bars (watched, scrubber)
}

/// The only shape a YouTube video id has. Anything else never becomes a URL or a player page.
func isVideoID(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil }

func timeString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// A YouTube video id from a pasted link ("youtu.be/…", "watch?v=…", "shorts/…") (a bare 11-letter word is a search, not an id).
func videoID(from text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let re = try! NSRegularExpression(pattern: #"^(?:https?://)?(?:www\.|m\.)?(?:youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|live/|embed/)|youtu\.be/)([A-Za-z0-9_-]{11})"#)
    guard let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
    guard let r = Range(m.range(at: 1), in: t) else { return nil }
    return String(t[r])
}
