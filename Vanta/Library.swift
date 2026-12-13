import Foundation
import SwiftUI

/// Everything the user keeps, on this device only: subscribed channels, saved videos, playlists, watch history, the cached feed.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var subs: [Channel] = []
    @Published private(set) var saved: [Video] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var feed: [Video] = []
    @Published private(set) var recommended: [Video] = []
    @Published private(set) var recommending = false
    @Published private(set) var recommendFailed = false // the last recommendation round brought nothing back (offline, blocked): the screens say so instead of "no recommendations"
    var feedFailed: Int { feedFailedChannels.count }
    @Published private(set) var shortsFailed = false
    @Published private(set) var shorts: [Video] = []
    @Published private(set) var shortsLoading = false
    private(set) var lastShorts: Date?
    private(set) var lastRecommend: Date?
    @Published private(set) var refreshing = false
    @Published private(set) var feedFailedChannels: [Channel] = [] // channels whose feed could not be read in the last refresh
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var remote: [Playlist] = []   // mirrors of the signed-in Google account's playlists (read-only)
    @Published private(set) var liked: Set<String> = []   // video ids the account has liked
    @Published private(set) var disliked: Set<String> = []  // "관심 없음" / dislike: kept on this device, hidden from the lists below
    lazy var account = AccountStore(library: self)

    init() {
        subs = Self.read("vanta.subs"); saved = Self.read("vanta.saved"); playlists = Self.read("vanta.playlists")
        history = Self.read("vanta.history"); feed = Self.read("vanta.feed"); recommended = Self.read("vanta.recommended"); shorts = Self.read("vanta.shorts"); remote = Self.read("vanta.remote")
        liked = Set(UserDefaults.standard.stringArray(forKey: "vanta.liked") ?? [])
        disliked = Set(UserDefaults.standard.stringArray(forKey: "vanta.disliked") ?? [])
        lastRefresh = UserDefaults.standard.object(forKey: "vanta.feedAt") as? Date
        #if DEBUG
        if UserDefaults.standard.integer(forKey: "vanta.demo") > 0 { Task { await seedDemo() } }
        #endif
    }

    // MARK: subscriptions + feed
    func isSubscribed(_ id: String?) -> Bool { id != nil && subs.contains { $0.id == id } }
    func toggleSub(_ c: Channel) {
        var pushed = c
        if let i = subs.firstIndex(where: { $0.id == c.id }) { pushed = subs[i]; subs.remove(at: i); feed.removeAll { $0.channelID == c.id }; Task { await account.setSubscribed(pushed, false) } }
        else { subs.insert(c, at: 0); Task { await refreshFeed() }; Task { await account.setSubscribed(c, true) } }
        Self.write(subs, "vanta.subs"); Self.write(feed, "vanta.feed")
    }
    func setSubscriptionID(_ id: String, for channelID: String) {
        guard let i = subs.firstIndex(where: { $0.id == channelID }) else { return }
        subs[i].subscriptionID = id; Self.write(subs, "vanta.subs")
    }

    // MARK: Google account mirror
    func applyRemote(subs incoming: [Channel], playlists lists: [Playlist], liked ids: Set<String>) {
        for r in incoming {
            if let i = subs.firstIndex(where: { $0.id == r.id }) { subs[i].avatar = r.avatar ?? subs[i].avatar; subs[i].subscriptionID = r.subscriptionID }
            else { subs.append(r) }
        }
        var out = lists
        for i in out.indices { if let old = remote.first(where: { $0.ytID == out[i].ytID }) { out[i].id = old.id } } // keep ids stable so open screens stay valid
        remote = out; liked = ids
        Self.write(subs, "vanta.subs"); Self.write(remote, "vanta.remote"); UserDefaults.standard.set(Array(ids), forKey: "vanta.liked")
        Task { await refreshFeed(); await refreshRecommended() }
    }
    func clearRemote() {
        remote = []; liked = []
        for i in subs.indices { subs[i].subscriptionID = nil }
        Self.write(subs, "vanta.subs"); Self.write(remote, "vanta.remote"); UserDefaults.standard.removeObject(forKey: "vanta.liked")
    }
    func isLiked(_ v: Video) -> Bool { liked.contains(v.id) }
    func toggleLiked(_ v: Video) {
        let on = !liked.contains(v.id)
        if on { liked.insert(v.id); disliked.remove(v.id); UserDefaults.standard.set(Array(disliked), forKey: "vanta.disliked") } else { liked.remove(v.id) }
        UserDefaults.standard.set(Array(liked), forKey: "vanta.liked")
        Task { await account.setLiked(v, on) }
    }
    func isDisliked(_ v: Video) -> Bool { disliked.contains(v.id) }
    func toggleDisliked(_ v: Video) {
        if disliked.contains(v.id) { disliked.remove(v.id) }
        else {
            disliked.insert(v.id)
            if liked.contains(v.id) { toggleLiked(v) }
            recommended.removeAll { $0.id == v.id }; feed.removeAll { $0.id == v.id }; shorts.removeAll { $0.id == v.id }
            Self.write(recommended, "vanta.recommended"); Self.write(feed, "vanta.feed"); Self.write(shorts, "vanta.shorts")
        }
        UserDefaults.standard.set(Array(disliked), forKey: "vanta.disliked")
    }
    /// Adds channels from a Takeout subscriptions.csv; returns how many were new.
    @discardableResult
    func importCSV(_ text: String) -> Int {
        let new = SubscriptionCSV.parse(text).filter { c in !subs.contains { $0.id == c.id } }
        subs += new; Self.write(subs, "vanta.subs")
        if !new.isEmpty { Task { await refreshFeed() } }
        return new.count
    }
    func refreshFeed() async {
        guard !refreshing else { return }
        guard !subs.isEmpty else { feed = []; return }
        refreshing = true
        let r = await ChannelFeed.merged(subs)
        refreshing = false
        feedFailedChannels = r.failed
        if r.videos.isEmpty && r.failed.count == subs.count { Signals.send("feed_fail", detail: ["channels": "\(subs.count)"]); return } // keep the cached feed
        feed = Array(r.videos.filter { !disliked.contains($0.id) }.prefix(120)); lastRefresh = Date()
        Self.write(feed, "vanta.feed"); UserDefaults.standard.set(lastRefresh, forKey: "vanta.feedAt")
    }

    // MARK: recommendations
    /// "추천": YouTube's related lists for what was watched, liked and saved here (new uploads from subscriptions fill in when that is little).
    /// The official API has no personal home feed, so this is the closest thing to it without it.
    func refreshRecommended() async {
        guard !recommending else { return }
        let liked = remote.first { $0.ytID == "LL" }?.videos ?? []
        var seen = Set<String>()
        let seeds = (history.prefix(3).map(\.id) + liked.prefix(2).map(\.id) + saved.prefix(1).map(\.id) + feed.prefix(3).map(\.id))
            .filter { seen.insert($0).inserted }.prefix(5)
        guard !seeds.isEmpty else { return }
        recommending = true; defer { recommending = false }
        let lists = await withTaskGroup(of: (Int, [Video]).self, returning: [[Video]].self) { g in
            for (i, id) in seeds.enumerated() { g.addTask { (i, (try? await RelatedService.related(id)) ?? []) } }
            var out = Array(repeating: [Video](), count: seeds.count)
            for await (i, v) in g { out[i] = v }
            return out
        }
        let mixed = RelatedService.mix(lists, excluding: Set(history.map(\.id)).union(seeds).union(disliked))
        recommendFailed = mixed.isEmpty
        if mixed.isEmpty { Signals.send("related_parse_fail", detail: ["seeds": "\(seeds.count)"]); return } // keep the cached list
        recommended = mixed; lastRecommend = Date()
        Self.write(recommended, "vanta.recommended")
    }

    /// "쇼츠": Shorts from the channels you watched, liked, saved and subscribe to, plus Shorts found by the titles you watched last.
    /// YouTube has no public "your Shorts feed", so this follows your history here instead of your account's.
    func refreshShorts() async {
        guard !shortsLoading else { return }
        let liked = remote.first { $0.ytID == "LL" }?.videos ?? []
        let watched: [Video] = history.map(\.video) + liked + saved
        var seenChannels = Set<String>()
        var pairs: [(id: String, name: String)] = []
        for v in watched { if let c = v.channelID { pairs.append((id: c, name: v.channelName)) } }
        for c in subs.prefix(3) { pairs.append((id: c.id, name: c.name)) }
        let channels = pairs.filter { seenChannels.insert($0.id).inserted }.prefix(3)
        let words = history.prefix(2).map(\.video.title).filter { !$0.isEmpty }
        guard !channels.isEmpty || !words.isEmpty else { return }
        shortsLoading = true; defer { shortsLoading = false }
        let lists = await withTaskGroup(of: (Int, [Video]).self, returning: [[Video]].self) { g in
            for (i, c) in channels.enumerated() { g.addTask { (i, (try? await ShortsService.channel(c.id, name: c.name)) ?? []) } }
            for (j, w) in words.enumerated() { g.addTask { (channels.count + j, (try? await ShortsService.search(w)) ?? []) } }
            var out = Array(repeating: [Video](), count: channels.count + words.count)
            for await (i, v) in g { out[i] = v }
            return out
        }
        let mixed = RelatedService.mix(lists, excluding: Set(history.map(\.id)).union(disliked))
        shortsFailed = mixed.isEmpty
        if mixed.isEmpty { Signals.send("shorts_parse_fail", detail: ["channels": "\(channels.count)", "searches": "\(words.count)"]); return } // keep the cached list
        shorts = mixed; lastShorts = Date()
        Self.write(shorts, "vanta.shorts")
    }

    // MARK: saved + playlists
    func isSaved(_ v: Video) -> Bool { saved.contains(v) }
    func toggleSaved(_ v: Video) {
        if let i = saved.firstIndex(of: v) { saved.remove(at: i) } else { saved.insert(v, at: 0) }
        Self.write(saved, "vanta.saved")
    }
    private func savePlaylists() { Self.write(playlists, "vanta.playlists") }
    private func edit(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&playlists[i]); savePlaylists()
    }
    @discardableResult
    func createPlaylist(name: String, videos: [Video] = []) -> UUID {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = Playlist(name: n.isEmpty ? "새 재생목록" : String(n.prefix(60)), videos: videos)
        playlists.append(p); savePlaylists(); return p.id
    }
    func toggle(_ v: Video, in id: UUID) {
        edit(id) { if let i = $0.videos.firstIndex(of: v) { $0.videos.remove(at: i) } else { $0.videos.append(v) } }
    }
    func removeVideos(at o: IndexSet, from id: UUID) { edit(id) { $0.videos.remove(atOffsets: o) } }
    func moveVideos(from o: IndexSet, to d: Int, in id: UUID) { edit(id) { $0.videos.move(fromOffsets: o, toOffset: d) } }
    func rename(_ id: UUID, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { edit(id) { $0.name = String(n.prefix(60)) } }
    }
    func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; savePlaylists() }

    // MARK: history
    func resumePoint(_ id: String) -> Double? { history.first { $0.id == id }.flatMap { $0.resumable ? $0.position : nil } }
    func started(_ v: Video) {
        if let i = history.firstIndex(where: { $0.id == v.id }) { var e = history.remove(at: i); e.watchedAt = Date(); history.insert(e, at: 0) }
        else { history.insert(HistoryEntry(video: v, position: 0, duration: 0, watchedAt: Date()), at: 0) }
        if history.count > 200 { history.removeLast() }
        Self.write(history, "vanta.history")
    }
    func progress(_ v: Video, position: Double, duration: Double) {
        guard let i = history.firstIndex(where: { $0.id == v.id }) else { return }
        history[i].position = position; history[i].duration = duration
        Self.write(history, "vanta.history")
    }
    func clearHistory() { history = []; Self.write(history, "vanta.history") }
    var resumeShelf: [HistoryEntry] { history.filter(\.resumable).prefix(10).map { $0 } }

    // MARK: storage
    private static func read<T: Decodable>(_ key: String) -> [T] {
        guard let d = UserDefaults.standard.data(forKey: key), let v = try? JSONDecoder().decode([T].self, from: d) else { return [] }
        return v
    }
    private static func write<T: Encodable>(_ list: [T], _ key: String) {
        if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: key) }
    }

    #if DEBUG
    /// Simulator screenshots only (-vanta.demo 1): subscribe to a few real public channels so every screen has content.
    private func seedDemo() async {
        if subs.isEmpty {
            subs = [Channel(id: "UC3SyT4_WLHzN7JmHQwKQZww", name: "이지금 [IU Official]", avatar: nil),
                    Channel(id: "UCF0pVplsI8R5kcAqgtoRqoA", name: "Popular Music", avatar: nil),
                    Channel(id: "UC-9-kyTW8ZkZNDHQJ6FgpwQ", name: "Music", avatar: nil)]
        }
        await refreshFeed()
        let shown = feed.isEmpty ? [Self.demoVideo] : feed // channels unreadable on the runner: the screens still get one fixed video
        if saved.isEmpty { saved = Array(shown.prefix(4)) }
        if playlists.isEmpty { createPlaylist(name: "나중에 볼 것", videos: Array(shown.prefix(5))) }
        if history.isEmpty, let v = shown.first { history = [HistoryEntry(video: v, position: 312, duration: 640, watchedAt: Date())] }
    }
    /// A fixed, long-lived public video for the capture player screens when no channel could be read.
    static let demoVideo = Video(id: "dQw4w9WgXcQ", title: "시연 영상", channelName: "Vanta")
    #endif
}
