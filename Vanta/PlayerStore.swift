import SwiftUI
import AVFoundation
import MediaPlayer
import WebKit

/// Time moves 3 times a second. Only the scrubber watches it: publishing it from PlayerStore redrew every screen (and its glass) on each tick.
@MainActor
final class PlayerClock: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class PlayerStore: ObservableObject {
    enum Path { case watch, embed, failed }

    @Published private(set) var current: Video?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var adActive = false      // an ad is being skipped: the app covers the video meanwhile
    let clock = PlayerClock()
    private(set) var position: Double { get { clock.position } set { clock.position = newValue } }
    private(set) var duration: Double { get { clock.duration } set { clock.duration = newValue } }
    @Published private(set) var queue: [Video] = []
    @Published private(set) var path = Path.watch
    @Published private(set) var failure: String?      // set when every way of playing failed
    @Published private(set) var rate: Double = 1
    @Published private(set) var thumb: UIImage?
    @Published private(set) var diagLines: [String] = []
    @Published private(set) var qualityLevels: [String] = [] // what this video offers, best first (empty = only 자동)
    @Published private(set) var quality = QualityMode.auto
    @Published private(set) var fixedQuality: String?          // the resolution chosen under 고급
    @Published private(set) var videoHeight = 0                // pixels high, as the page really plays it now
    @Published var expanded = false
    #if DEBUG
    @Published var demoStill = false // simulator screenshots: show the thumbnail where the video would be
    #endif

    let library = LibraryStore()
    private let yt = PlayerEngine()
    private let embed = EmbedEngine()
    private var index = 0
    private var pendingSeek: Double?
    private var mutedTicks = 0
    private var rateApplied = false
    private var watchdog: Task<Void, Never>?
    private var tickCount = 0
    private static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    /// The web view that is showing the video right now.
    var activeView: WKWebView { path == .embed ? embed.webView : yt.webView }
    var upNext: [Video] { index + 1 < queue.count ? Array(queue[(index + 1)...]) : [] }
    var hasNext: Bool { index + 1 < queue.count }
    var hasPrevious: Bool { index > 0 }
    var nextVideo: Video? { hasNext ? queue[index + 1] : nil }       // the Shorts player shows these sliding in while the finger drags
    var previousVideo: Video? { hasPrevious ? queue[index - 1] : nil }

    func log(_ s: String) {
        diagLines.append("\(Self.stamp.string(from: Date()))  \(s)")
        if diagLines.count > 40 { diagLines.removeFirst() }
    }

    init() {
        yt.onState = { [weak self] in self?.ytState($0, .watch) }
        yt.onTick = { [weak self] t, d, m in self?.tick(t, d, muted: m, .watch) }
        yt.onError = { [weak self] c in self?.escalate(c, .watch) }
        yt.onAd = { [weak self] on in guard let self, self.path == .watch else { return }; self.adActive = on; if on { self.log("광고를 건너뛰는 중") } }
        yt.onMeta = { [weak self] cid, author, title in
            guard let self, var v = self.current, v.channelID == nil else { return }
            v.channelID = cid; if v.channelName.isEmpty { v.channelName = author }; if v.title.isEmpty { v.title = title }
            self.current = v
        }
        yt.onQuality = { [weak self] levels, cur in
            guard let self, self.path == .watch else { return }
            let sorted = levels.sorted { QualityLevel.rank($0) < QualityLevel.rank($1) }
            let first = self.qualityLevels.isEmpty && !sorted.isEmpty
            self.qualityLevels = sorted
            if first, self.quality != .auto { self.applyQuality() } // 자동 leaves the page alone; the video just told what it offers: now the chosen quality can be asked for
            if !cur.isEmpty { self.log("화질 \(QualityLevel.label(cur)) (고를 수 있는 것 \(sorted.count)개)") }
        }
        yt.onSize = { [weak self] h in if let self, self.path == .watch, self.videoHeight != h { self.videoHeight = h } }
        yt.onSignal = { [weak self] k, d in Signals.send(k, stage: "watch", videoID: self?.current?.id, detail: d) }
        yt.onDiag = { [weak self] d in
            self?.log("유튜브 페이지: " + String(d.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ").prefix(150)))
            self?.lastDiag = d
        }
        embed.onState = { [weak self] in self?.ytState($0, .embed) }
        embed.onTick = { [weak self] t, d, m in self?.tick(t, d, muted: m, .embed) }
        embed.onError = { [weak self] c in self?.escalate(c, .embed) }
        _ = NetKind.shared // starts listening for Wi-Fi / mobile data now, so the first video already knows which default quality applies
        setupRemote()
        Signals.flush()
    }
    /// Simulator evidence only: what the watch page's video looks like (size, object-fit, what re-bases position:fixed), written to signals.jsonl.
    func debugVideoSnapshot() {
        #if DEBUG
        yt.snapshot { Signals.send("debug_video_snap", stage: "watch", detail: $0) }
        #endif
    }
    private static var forceEmbed: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "vanta.forceEmbed")
        #else
        false
        #endif
    }
    private var lastDiag: [String: String] = [:]
    private var watchCode = 0 // why the watch page failed; kept so the final message names the real cause (e.g. YouTube's robot check)
    private var leavingWatch = false // a watch-page failure is being recorded; further failures of the same page are ignored

    #if DEBUG
    /// Simulator screenshots only (-vanta.demo 2|3|4): the player screen without the network engine. 2 playing, 3 ad cover, 4 failure.
    func demoPlayer(_ v: Video, list: [Video], mode: Int) {
        queue = list; index = list.firstIndex(of: v) ?? 0; current = v; demoStill = true
        position = 312; duration = 640; isPlaying = mode == 2; isLoading = false; adActive = mode == 3
        qualityLevels = ["hd1080", "hd720", "large", "medium", "small", "tiny"]; videoHeight = 720 // what a real video reports, so the quality menu can be photographed
        if mode == 4 { path = .failed; failure = Self.reason(152) }
        expanded = true
        Task { await loadThumb(v) }
    }
    #endif

    // MARK: transport
    func play(_ v: Video, in list: [Video] = []) {
        queue = list.contains(v) ? list : [v] + list
        index = queue.firstIndex(of: v) ?? 0
        start(queue[index])
        // Opened without a list (link, single result): line up the channel's latest uploads as "다음 영상".
        if queue.count == 1, v.short != true, let cid = v.channelID {
            Task { [weak self] in
                guard let more = try? await ChannelFeed.latest(cid), let self, self.current == v, self.queue.count == 1 else { return }
                self.queue += more.filter { $0 != v }
            }
        }
    }

    func toggle() { guard current != nil else { return }; if isPlaying { pause() } else { resume() } }

    func resume() {
        if path == .failed { retry(); return }
        if path == .embed { embed.play() } else { yt.play() }
    }

    func pause() {
        if path == .embed { embed.pause() } else { yt.pause() }
        isPlaying = false
        updateNowPlaying()
    }

    func next() {
        guard hasNext else { return }
        index += 1; start(queue[index])
    }

    func previous() {
        if position > 3 || index == 0 { seek(to: 0); return }
        index -= 1; start(queue[index])
    }

    /// Shorts: swipe down goes to the previous Short itself (previous() would only restart this one).
    func previousShort() { guard hasPrevious else { seek(to: 0); return }; index -= 1; start(queue[index]) }

    func seek(to s: Double) {
        let t = max(0, duration > 0 ? min(s, duration) : s)
        position = t
        if path == .embed { embed.seek(t) } else { yt.seek(t) }
        updateNowPlaying()
    }
    func skip(_ by: Double) { seek(to: position + by) }

    func setRate(_ r: Double) {
        rate = r
        if path == .embed { embed.setRate(r) } else { yt.setRate(r) }
        updateNowPlaying()
    }
    func pip() { if path == .watch { yt.pip() } }

    // MARK: quality
    /// The level to ask the page for under the current choice.
    private var qualityTarget: String {
        switch quality {
        case .auto: return "auto"
        case .higher: return qualityLevels.first ?? "auto"
        case .saver: return qualityLevels.last ?? "auto"
        case .advanced: return fixedQuality.flatMap { qualityLevels.contains($0) ? $0 : nil } ?? "auto"
        }
    }
    private func applyQuality() { if path == .watch { yt.setQuality(qualityTarget) } }
    func setQuality(_ m: QualityMode, fixed: String? = nil) { quality = m; fixedQuality = m == .advanced ? fixed : nil; applyQuality() }
    /// What the menu row shows: "자동(720p)" or the chosen name.
    var qualitySummary: String {
        switch quality {
        case .auto: return videoHeight > 0 && path == .watch ? "자동(\(videoHeight)p)" : "자동"
        case .advanced: return fixedQuality.map(QualityLevel.label) ?? "자동"
        default: return quality.title
        }
    }

    func close() {
        watchdog?.cancel(); stopEngines()
        current = nil; queue = []; isPlaying = false; isLoading = false; adActive = false; expanded = false
        updateNowPlaying()
    }

    func retry() { if let v = current { start(v) } }

    // MARK: start / escalate
    private func start(_ v: Video) {
        watchdog?.cancel(); stopEngines()
        current = v
        position = 0; duration = 0; isLoading = true; isPlaying = false; adActive = false; failure = nil
        thumb = nil; mutedTicks = 0; rateApplied = false; path = .watch; lastDiag = [:]; leavingWatch = false; watchCode = 0
        qualityLevels = []; videoHeight = 0; fixedQuality = nil
        quality = QualityPrefs.mode(cellular: NetKind.shared.cellular) // the default for this connection (Wi-Fi or mobile data)
        pendingSeek = library.resumePoint(v.id)
        log("재생 시작: \(v.title.prefix(40))")
        library.started(v)
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { log("오디오 세션 오류: \(error.localizedDescription)") }
        updateNowPlaying()
        if Self.forceEmbed { path = .embed; embed.load(videoID: v.id, start: pendingSeek ?? 0); arm(v, seconds: 12) } // simulator check of the official-player path only
        else { yt.load(videoID: v.id); arm(v, seconds: 15) }
        Task { [weak self] in await self?.loadThumb(v) }
    }

    /// If the current path has not produced moving playback in `seconds`, move on to the next path instead of spinning.
    private func arm(_ v: Video, seconds: UInt64) {
        watchdog?.cancel()
        let p = path
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, let self, self.current == v, self.path == p, !(self.isPlaying && self.position > 0.5) else { return }
            if self.adActive { self.arm(v, seconds: 10); return } // still skipping an ad; ad_leak reports if that never ends
            self.escalate(152, p)
        }
    }

    private static func reason(_ code: Int) -> String {
        switch code {
        case 150: return "유튜브 재생 화면이 열리지 않았어요."
        case 151: return "유튜브가 로봇 확인을 요구해요."
        case 152: return "영상이 시작되지 않았어요."
        case 153: return "재생 엔진이 멈췄어요."
        case 154: return "소리가 꺼진 채로 재생돼요."
        case 100, 101: return "이 영상은 앱 재생이 막혀 있어요."
        case 1100: return "이 영상은 삭제됐거나 비공개예요."
        case 1101, 1150, 1152, 1153: return "이 영상은 공식 재생기에서도 재생이 막혀 있어요."
        case 1002, 1005: return "유튜브 재생기가 영상을 열지 못했어요."
        default: return "이 영상은 재생할 수 없어요."
        }
    }

    /// Watch page -> official embed -> give up (with a retry button). Every step is reported through Signals.
    private func escalate(_ code: Int, _ from: Path) {
        guard let v = current, path == from, from != .failed else { return }
        let stage = from == .watch ? "watch" : "embed"
        watchdog?.cancel(); mutedTicks = 0; adActive = false
        if from == .watch {
            guard !leavingWatch else { return }
            leavingWatch = true
            log("실패 코드 \(code) (\(stage))")
            // Ask the page what it looks like before leaving it: that is what tells "YouTube blocked this network" from "our script broke".
            yt.snapshot { [weak self] snap in
                guard let self, self.current == v, self.path == .watch else { return }
                if !snap.isEmpty { self.lastDiag = snap }
                // The page loaded but shows YouTube's "confirm you're not a bot" wall: that is 151, whatever the watchdog saw.
                let seen = (code == 152 && snap["text", default: ""].range(of: "not a bot|봇이 아|로봇이 아|unusual traffic", options: [.regularExpression, .caseInsensitive]) != nil) ? 151 : code
                self.watchCode = seen
                Signals.send("play_fail", stage: stage, code: seen, videoID: v.id, detail: self.lastDiag)
                let at = self.pendingSeek ?? self.position // keep the place when the watch page dies mid-video
                self.yt.stop(); self.path = .embed; self.position = 0; self.isLoading = true; self.isPlaying = false
                self.embed.load(videoID: v.id, start: at)
                Signals.send("embed_fallback", stage: "embed", videoID: v.id)
                self.log("공식 임베드로 다시 시도 (광고가 나올 수 있어요)")
                self.arm(v, seconds: 12)
            }
            return
        }
        log("실패 코드 \(code) (\(stage))")
        Signals.send("play_fail", stage: stage, code: code, videoID: v.id, detail: [:])
        embed.stop(); yt.stop()
        path = .failed; isLoading = false; isPlaying = false
        failure = Self.reason(watchCode == 151 ? 151 : code)
        Signals.send("play_gave_up", stage: "embed", code: code, videoID: v.id)
        updateNowPlaying()
    }

    private func loadThumb(_ v: Video) async {
        guard let url = v.thumbMQ, let (d, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: d), current == v else { return }
        thumb = img; updateNowPlaying()
    }

    private func stopEngines() { yt.stop(); embed.stop() }

    // MARK: engine events
    private func ytState(_ s: Int, _ from: Path) {
        guard path == from else { return }
        switch s {
        case 1: isPlaying = true; isLoading = false
        case 2: isPlaying = false
        case 3: isLoading = true
        case 0: finished()
        default: break
        }
        updateNowPlaying()
    }

    private func tick(_ t: Double, _ d: Double, muted: Bool, _ from: Path) {
        guard from == path, t.isFinite else { return }
        position = t
        if d.isFinite, d > 0 { duration = d }
        if let s = pendingSeek, t < 1.5, d > s { pendingSeek = nil; if from == .watch { yt.seek(s) } } // embed starts at `start`
        else if t >= 1.5 { pendingSeek = nil }
        if isPlaying, !rateApplied { rateApplied = true; if rate != 1 { setRate(rate) } } // a new page starts at 1x
        // The page says "playing" but the sound is off: try again for ~3 s, then give up on this path.
        if isPlaying, muted {
            mutedTicks += 1
            if mutedTicks == 10 { log("소리가 꺼져 있어 켜는 중"); if from == .watch { yt.play() } else { embed.play() } }
            if mutedTicks > 30 { escalate(154, from); return }
        } else { mutedTicks = 0 }
        tickCount += 1
        if tickCount % 10 == 0 { updateNowPlaying() }
        if tickCount % 17 == 0, let v = current, d.isFinite, d > 0 { library.progress(v, position: t, duration: d) }
    }

    private func finished() {
        isPlaying = false
        if let v = current { library.progress(v, position: 0, duration: duration) } // watched to the end: not a "continue" item
        if hasNext { next() } else { updateNowPlaying() }
    }

    // MARK: lock screen
    private func setupRemote() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        c.skipForwardCommand.preferredIntervals = [10]
        c.skipBackwardCommand.preferredIntervals = [10]
        c.skipForwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(10) }; return .success }
        c.skipBackwardCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(-10) }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in self?.seek(to: t) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let v = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: v.title, MPMediaItemPropertyArtist: v.channelName,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position, MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0.0,
        ]
        if let img = thumb { info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img } }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
