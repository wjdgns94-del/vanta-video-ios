import SwiftUI
import WebKit

/// Plays a YouTube video from the mobile watch page (no API key). The page shows only the <video>; the app draws every control.
/// Ads are cut two ways: a WKContentRuleList blocks ad hosts/endpoints, and player.js hides/skips any ad that still gets through.
/// shortcut: depends on YouTube's page markup (see player.js); breakage is reported through Signals (ad_leak, script_not_injected, play_fail).
@MainActor
final class PlayerEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    static let scriptRev = 3 // keep equal to REV in player.js (tests/verify.mjs checks)
    let webView: WKWebView
    var onState: ((Int) -> Void)?
    var onTick: ((Double, Double, Bool) -> Void)?
    var onError: ((Int) -> Void)?
    var onAd: ((Bool) -> Void)?
    var onMeta: ((String, String, String) -> Void)? // channel id, author, title
    var onSignal: ((String, [String: String]) -> Void)?
    var onDiag: (([String: String]) -> Void)?
    var onQuality: (([String], String) -> Void)? // the picture qualities this video offers (best first) and the one playing now
    var onSize: ((Int) -> Void)?                 // height in pixels of the picture the video is showing

    private let ucc = WKUserContentController()
    private var rulesReady = false
    private var pendingID: String?
    private var gotHello = false

    static let idPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{11}$")
    private static let allowedHosts = ["youtube.com", "google.com", "gstatic.com", "googlevideo.com", "ytimg.com"]
    /// player.js and the "yt" message channel live in their own content world: scripts on YouTube's page (and ad frames) cannot see or call them.
    private static let world = WKContentWorld.world(name: "vanta")
    /// Runs in the page's own world: keeps the page from pausing itself when the app is in the background, and is the only place that can reach the page's own player object.
    /// The page's own player object (movie_player) is only reachable from the page world, so quality is read and set here. It talks to player.js by window messages.
    /// shortcut: relies on movie_player's getAvailableQualityLevels / setPlaybackQualityRange; if the page drops them the quality list stays empty and only 자동 is offered.
    private static let pageScript = #"""
    try{Object.defineProperty(document,'hidden',{get:function(){return false}});Object.defineProperty(document,'visibilityState',{get:function(){return 'visible'}})}catch(e){}
    document.addEventListener('visibilitychange',function(e){e.stopImmediatePropagation()},true);
    (function(){
      var OK=/^(auto|highres|hd2880|hd2160|hd1440|hd1080|hd720|large|medium|small|tiny)$/, sent='';
      function P(){return document.getElementById('movie_player')||document.querySelector('.html5-video-player')}
      window.addEventListener('message',function(e){
        var d=e.data; if(e.source!==window||!d||d.__vantaCmd!=='quality'||typeof d.q!=='string'||!OK.test(d.q))return;
        var p=P(); if(!p)return;
        try{ if(d.q==='auto'){ if(p.setPlaybackQualityRange)p.setPlaybackQualityRange('tiny','highres'); if(p.setPlaybackQuality)p.setPlaybackQuality('auto'); }
             else { if(p.setPlaybackQualityRange)p.setPlaybackQualityRange(d.q,d.q); if(p.setPlaybackQuality)p.setPlaybackQuality(d.q); } }catch(x){}
      });
      setInterval(function(){
        var p=P(); if(!p||!p.getAvailableQualityLevels)return;
        try{ var l=p.getAvailableQualityLevels()||[], c=(p.getPlaybackQuality&&p.getPlaybackQuality())||'', k=l.join(',')+'|'+c;
             if(k!==sent){ sent=k; window.postMessage({__vantaQ:1,levels:l,cur:c},'*'); } }catch(x){}
      },1000);
    })();
    """#
    private static let channelPattern = try! NSRegularExpression(pattern: "^UC[A-Za-z0-9_-]{22}$")
    private static let safariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private static let rules = #"""
    [{"trigger":{"url-filter":"doubleclick\\.net"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"googlesyndication\\.com"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"googleadservices\\.com"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"youtube\\.com/pagead/"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"youtube\\.com/api/stats/ads"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"youtube\\.com/ptracking"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"youtube\\.com/get_midroll"},"action":{"type":"block"}}]
    """#

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.userContentController = ucc
        cfg.defaultWebpagePreferences.preferredContentMode = .mobile // iPad would otherwise treat the page as desktop while we send an iPhone agent
        let src = Bundle.main.url(forResource: "player", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        if let src { ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world)) }
        ucc.addUserScript(WKUserScript(source: Self.pageScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 220), configuration: cfg)
        super.init()
        if src == nil { Task { @MainActor [weak self] in self?.onSignal?("script_not_injected", ["why": "player.js missing from bundle"]) } }
        webView.configuration.userContentController.add(WeakHandler(self), contentWorld: Self.world, name: "yt") // the web view works on a copy of cfg, so add to its own controller
        webView.customUserAgent = Self.safariUA
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false // our controls sit on top; taps never reach YouTube's page
        webView.scrollView.isScrollEnabled = false
        webView.isOpaque = false; webView.backgroundColor = .black; webView.scrollView.backgroundColor = .black
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "vanta-ads", encodedContentRuleList: Self.rules) { [weak self] list, err in
            Task { @MainActor in
                guard let self else { return }
                if let list { self.webView.configuration.userContentController.add(list) } else { self.onSignal?("rules_compile_fail", ["err": err?.localizedDescription ?? "nil"]) }
                self.rulesReady = true
                if let id = self.pendingID { self.pendingID = nil; self.navigate(id) }
            }
        }
    }

    // Only ids that match the YouTube id shape ever build a URL (no injection).
    func load(videoID: String) {
        let r = NSRange(videoID.startIndex..., in: videoID)
        guard Self.idPattern.firstMatch(in: videoID, range: r) != nil else { onError?(2); return }
        if rulesReady { navigate(videoID) } else { pendingID = videoID }
    }
    private func navigate(_ id: String) {
        gotHello = false
        webView.load(URLRequest(url: URL(string: "https://m.youtube.com/watch?v=\(id)")!))
    }
    // Commands reach player.js (isolated world) as window messages: the in-world evaluateJavaScript overload comes from the Swift WebKit overlay,
    // which iOS runtimes before 26 do not have (the app then fails to launch with "libswiftWebKit.dylib not loaded").
    // A page script can post the same message, but all it can do is play/pause/seek the video it already controls; it never gets the app channel.
    private func run(_ cmd: String, _ arg: Double? = nil) {
        let a = arg.map { $0.isFinite ? ",a:\($0)" : "" } ?? ""
        webView.evaluateJavaScript("window.postMessage({__vantaCmd:'\(cmd)'\(a)},'*')")
    }
    func play() { run("play") }
    func pause() { run("pause") }
    func stop() { pendingID = nil; webView.load(URLRequest(url: URL(string: "about:blank")!)) }
    func seek(_ s: Double) {
        guard s.isFinite, s >= 0 else { return }
        run("seek", s)
    }
    func setRate(_ r: Double) { run("rate", r) }
    func pip() { run("pip") }
    /// q is a YouTube quality name ("auto", "hd1080", …); anything else is dropped here and again in the page.
    func setQuality(_ q: String) {
        guard QualityLevel.valid(q) else { return }
        webView.evaluateJavaScript("window.postMessage({__vantaCmd:'quality',q:'\(q)'},'*')")
    }
    /// What the page looks like right now (title, first words, ad classes), for the failure signal. Always calls back (empty after 1.5 s if the script is not there).
    private var snapDone: (([String: String]) -> Void)?
    func snapshot(_ done: @escaping ([String: String]) -> Void) {
        snapDone = done
        run("snap")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let d = self?.snapDone { self?.snapDone = nil; d([:]) }
        }
    }

    static func isYouTubeHost(_ h: String) -> Bool { let h = h.lowercased(); return h == "youtube.com" || h.hasSuffix(".youtube.com") }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, Self.isYouTubeHost(m.frameInfo.securityOrigin.host) || m.frameInfo.securityOrigin.host.isEmpty,
              let b = m.body as? [String: Any], let e = b["e"] as? String else { return }
        switch e {
        case "hello": gotHello = true
        case "state": if let v = b["v"] as? Int { onState?(v) }
        case "error": if let v = b["v"] as? Int { onError?(v) }
        case "ad": onAd?((b["v"] as? Int) == 1)
        case "tick": if let t = b["t"] as? Double, let d = b["d"] as? Double { onTick?(t, d, b["m"] as? Bool ?? false) }
            if let h = b["h"] as? Int { onSize?(h) }
        case "q": if let l = b["levels"] as? [String], let c = b["cur"] as? String { onQuality?(l.filter(QualityLevel.valid).filter { $0 != "auto" }, QualityLevel.valid(c) ? c : "") }
        case "meta": if let c = b["c"] as? String, Self.channelPattern.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) != nil {
            onMeta?(c, String((b["a"] as? String ?? "").prefix(120)), String((b["t"] as? String ?? "").prefix(200)))
        }
        case "sig": if let k = b["k"] as? String { onSignal?(k, Self.strings(b["d"])) }
        case "diag": onDiag?(Self.strings(b["v"]))
        case "snap": if let d = snapDone { snapDone = nil; d(Self.strings(b["v"])) }
        default: break
        }
    }
    private static func strings(_ o: Any?) -> [String: String] {
        (o as? [String: Any] ?? [:]).mapValues { "\($0)" }
    }

    // Keep the web view on YouTube/Google pages: link taps and other sites are refused (main frame and every sub-frame), new windows are never opened.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "about" { decisionHandler(.allow); return } // about:blank, about:srcdoc
        let host = url.host?.lowercased() ?? ""
        let ok = url.scheme == "https" && Self.allowedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        decisionHandler(ok && a.navigationType != .linkActivated ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard Self.isYouTubeHost(w.url?.host ?? "") else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, Self.isYouTubeHost(self.webView.url?.host ?? ""), !self.gotHello else { return }
            self.onSignal?("script_not_injected", ["url": self.webView.url?.path ?? ""])
        }
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        if (e as NSError).code != NSURLErrorCancelled { onDiag?(["open_failed": e.localizedDescription]); onError?(150) }
    }
    // iOS may kill the web process of a hidden page; treat it as a failure so playback moves on instead of hanging.
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { onDiag?(["web_engine": "terminated"]); onError?(153) }
}

@MainActor
final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}

/// Second way to play when the watch page fails: YouTube's official IFrame Player API. It cannot hide ads, so it is only the fallback.
@MainActor
final class EmbedEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let webView: WKWebView
    private static let world = WKContentWorld.world(name: "vanta-embed")
    var onState: ((Int) -> Void)?
    var onTick: ((Double, Double, Bool) -> Void)?
    var onError: ((Int) -> Void)?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.defaultWebpagePreferences.preferredContentMode = .mobile
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 220), configuration: cfg)
        super.init()
        // The page script cannot reach the app directly (the player iframe is same-origin with it): it posts a window message, and this
        // forwarder in an isolated world relays only messages that came from the page's own window.
        let relay = "window.addEventListener('message',function(e){if(e.source!==window||!e.data||e.data.__vanta!==1)return;try{webkit.messageHandlers.yt.postMessage(e.data.m)}catch(x){}});"
        let ucc = webView.configuration.userContentController // the web view works on a copy of cfg: add to its own controller
        ucc.addUserScript(WKUserScript(source: relay, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Self.world))
        ucc.add(WeakHandler(self), contentWorld: Self.world, name: "yt")
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.scrollView.isScrollEnabled = false
        webView.isOpaque = false; webView.backgroundColor = .black; webView.scrollView.backgroundColor = .black
    }

    /// The page that hosts the official player. YouTube asks API clients for a real referrer that names the app: the app's own bundle id, not youtube.com.
    static let origin = "https://" + (Bundle.main.bundleIdentifier ?? "app.vantaplayer.client").lowercased()
    static func isYouTubeHost(_ h: String) -> Bool { let h = h.lowercased(); return h == "youtube.com" || h.hasSuffix(".youtube.com") }

    func load(videoID id: String, start: Double) {
        let r = NSRange(id.startIndex..., in: id)
        guard PlayerEngine.idPattern.firstMatch(in: id, range: r) != nil else { onError?(1002); return }
        let html = """
        <!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><style>html,body,#p{margin:0;width:100%;height:100%;background:#000;overflow:hidden}</style><body><div id=p></div>
        <script>
        function post(o){window.postMessage({__vanta:1,m:o},'*')}
        var pl;
        window.vanta={play:function(){pl&&pl.playVideo()},pause:function(){pl&&pl.pauseVideo()},seek:function(t){pl&&pl.seekTo(t,true)},rate:function(r){pl&&pl.setPlaybackRate(r)}};
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';tag.onerror=function(){post({e:'error',v:150})};document.head.appendChild(tag);
        window.onYouTubeIframeAPIReady=function(){pl=new YT.Player('p',{width:'100%',height:'100%',videoId:'\(id)',
          playerVars:{playsinline:1,autoplay:1,controls:0,cc_load_policy:0,rel:0,fs:0,disablekb:1,iv_load_policy:3,start:\(Int(start)),origin:'\(Self.origin)'},
          events:{onReady:function(e){e.target.unloadModule&&e.target.unloadModule('captions');e.target.unMute();e.target.playVideo()},
                  onStateChange:function(e){var s=e.data;post({e:'state',v:(s===-1||s===5)?3:s})},
                  onError:function(e){post({e:'yterror',v:e.data})}}})};
        setInterval(function(){if(pl&&pl.getCurrentTime&&pl.isMuted){if(pl.isMuted()&&pl.getPlayerState()===1)pl.unMute();post({e:'tick',t:pl.getCurrentTime(),d:pl.getDuration(),m:pl.isMuted()})}},400);
        </script>
        """
        webView.loadHTMLString(html, baseURL: URL(string: Self.origin))
    }
    func play() { webView.evaluateJavaScript("window.vanta&&vanta.play()") }
    func pause() { webView.evaluateJavaScript("window.vanta&&vanta.pause()") }
    func stop() { webView.load(URLRequest(url: URL(string: "about:blank")!)) }
    func seek(_ s: Double) {
        guard s.isFinite, s >= 0 else { return }
        webView.evaluateJavaScript("window.vanta&&vanta.seek(\(s))")
    }
    func setRate(_ r: Double) { webView.evaluateJavaScript("window.vanta&&vanta.rate(\(r))") }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, let b = m.body as? [String: Any], let e = b["e"] as? String else { return }
        switch e {
        case "state": if let v = b["v"] as? Int { onState?(v) }
        case "error": if let v = b["v"] as? Int { onError?(v) }
        case "yterror": if let v = b["v"] as? Int { onError?(1000 + v) } // YouTube's own player errors (2, 5, 100, 101, 150, 152...) live in the 1000s, apart from the app's 150-154
        case "tick": if let t = b["t"] as? Double, let d = b["d"] as? Double { onTick?(t, d, b["m"] as? Bool ?? false) }
        default: break
        }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url else { decisionHandler(.cancel); return }
        let host = url.host?.lowercased() ?? ""
        let ok = url.scheme == "about" || (url.scheme == "https" && (Self.isYouTubeHost(host) || (a.navigationType == .other && a.targetFrame?.isMainFrame == true && host == URL(string: Self.origin)?.host)))
        decisionHandler(ok && a.navigationType != .linkActivated ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { onError?(153) }
}

/// Shows whichever engine's web view is active. One container, so the web view can move between the full player and the mini bar.
/// The taps on the picture are caught here by UIKit recognizers: SwiftUI's onTapGesture on a view that holds a web view stopped firing on iOS 26 (Apple FB19394663, "onTapGesture not triggered on Map views").
struct VideoSurface: UIViewRepresentable {
    let webView: WKWebView
    var allowsDouble = false                  // false (mini bar): a single tap acts at once instead of waiting to see if a second one follows
    var onTap: () -> Void = {}
    var onDoubleTap: (CGFloat) -> Void = { _ in } // x of the second tap as a fraction of the width
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var allowsDouble = false
        var onTap: () -> Void = {}
        var onDoubleTap: (CGFloat) -> Void = { _ in }
        private var touchDown: TimeInterval = 0
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { touchDown = touch.timestamp; return true }
        private var held: Bool { ProcessInfo.processInfo.systemUptime - touchDown > 0.45 } // a touch-and-hold (2x speed) is not a tap
        @objc func single(_ g: UITapGestureRecognizer) { if !held { onTap() } }
        @objc func double(_ g: UITapGestureRecognizer) {
            guard let v = g.view, !held else { return }
            onDoubleTap(g.location(in: v).x / max(v.bounds.width, 1))
        }
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 ? allowsDouble : true }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true } // the pull / hold / pinch gestures of the page keep working
    }
    func makeUIView(context: Context) -> UIView {
        let v = UIView(); v.backgroundColor = .black; v.clipsToBounds = true
        let c = context.coordinator
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.double)); double.numberOfTapsRequired = 2; double.delegate = c
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.single)); single.delegate = c
        single.require(toFail: double)
        v.addGestureRecognizer(double); v.addGestureRecognizer(single)
        return v
    }
    func updateUIView(_ c: UIView, context: Context) {
        context.coordinator.allowsDouble = allowsDouble; context.coordinator.onTap = onTap; context.coordinator.onDoubleTap = onDoubleTap
        guard webView.superview !== c else { return }
        c.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = c.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        c.addSubview(webView)
    }
}
