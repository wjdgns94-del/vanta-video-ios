import SwiftUI
import WebKit

/// Plays a YouTube video from the mobile watch page (no API key). The page shows only the <video>; the app draws every control.
/// Ads are cut two ways: a WKContentRuleList blocks ad hosts/endpoints, and player.js hides/skips any ad that still gets through.
/// shortcut: depends on YouTube's page markup (see player.js); breakage is reported through Signals (ad_leak, script_not_injected, play_fail).
@MainActor
final class PlayerEngine: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    static let scriptRev = 1 // keep equal to REV in player.js (tests/verify.mjs checks)
    let webView: WKWebView
    var onState: ((Int) -> Void)?
    var onTick: ((Double, Double, Bool) -> Void)?
    var onError: ((Int) -> Void)?
    var onAd: ((Bool) -> Void)?
    var onMeta: ((String, String, String) -> Void)? // channel id, author, title
    var onSignal: ((String, [String: String]) -> Void)?
    var onDiag: (([String: String]) -> Void)?

    private let ucc = WKUserContentController()
    private var rulesReady = false
    private var pendingID: String?
    private var gotHello = false

    static let idPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9_-]{11}$")
    private static let allowedHosts = ["youtube.com", "google.com", "gstatic.com", "googlevideo.com", "ytimg.com"]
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
        let src = Bundle.main.url(forResource: "player", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        if let src { ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 220), configuration: cfg)
        super.init()
        if src == nil { Task { @MainActor [weak self] in self?.onSignal?("script_not_injected", ["why": "player.js missing from bundle"]) } }
        ucc.add(WeakHandler(self), name: "yt")
        webView.customUserAgent = Self.safariUA
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isUserInteractionEnabled = false // our controls sit on top; taps never reach YouTube's page
        webView.scrollView.isScrollEnabled = false
        webView.isOpaque = false; webView.backgroundColor = .black; webView.scrollView.backgroundColor = .black
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "vanta-ads", encodedContentRuleList: Self.rules) { [weak self] list, err in
            Task { @MainActor in
                guard let self else { return }
                if let list { self.ucc.add(list) } else { self.onSignal?("rules_compile_fail", ["err": err?.localizedDescription ?? "nil"]) }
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
    func play() { webView.evaluateJavaScript("window.vanta&&vanta.play()") }
    func pause() { webView.evaluateJavaScript("window.vanta&&vanta.pause()") }
    func stop() { pendingID = nil; webView.load(URLRequest(url: URL(string: "about:blank")!)) }
    func seek(_ s: Double) {
        guard s.isFinite, s >= 0 else { return }
        webView.evaluateJavaScript("window.vanta&&vanta.seek(\(s))")
    }
    func setRate(_ r: Double) { webView.evaluateJavaScript("window.vanta&&vanta.rate(\(r))") }
    func pip() { webView.evaluateJavaScript("window.vanta&&vanta.pip()") }

    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any], let e = b["e"] as? String else { return }
        switch e {
        case "hello": gotHello = true
        case "state": if let v = b["v"] as? Int { onState?(v) }
        case "error": if let v = b["v"] as? Int { onError?(v) }
        case "ad": onAd?((b["v"] as? Int) == 1)
        case "tick": if let t = b["t"] as? Double, let d = b["d"] as? Double { onTick?(t, d, b["m"] as? Bool ?? false) }
        case "meta": if let c = b["c"] as? String { onMeta?(c, b["a"] as? String ?? "", b["t"] as? String ?? "") }
        case "sig": if let k = b["k"] as? String { onSignal?(k, Self.strings(b["d"])) }
        case "diag": onDiag?(Self.strings(b["v"]))
        default: break
        }
    }
    private static func strings(_ o: Any?) -> [String: String] {
        (o as? [String: Any] ?? [:]).mapValues { "\($0)" }
    }

    // Keep the web view on YouTube pages: link taps and other sites are refused, new windows are never opened.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard a.targetFrame?.isMainFrame ?? true, let url = a.request.url else { decisionHandler(.allow); return }
        if url.absoluteString == "about:blank" { decisionHandler(.allow); return }
        let host = url.host?.lowercased() ?? ""
        let ok = Self.allowedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        decisionHandler(ok && a.navigationType != .linkActivated ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        guard w.url?.host?.hasSuffix("youtube.com") == true else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, self.webView.url?.host?.hasSuffix("youtube.com") == true, !self.gotHello else { return }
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
    var onState: ((Int) -> Void)?
    var onTick: ((Double, Double, Bool) -> Void)?
    var onError: ((Int) -> Void)?

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsPictureInPictureMediaPlayback = true
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 220), configuration: cfg)
        super.init()
        cfg.userContentController.add(WeakHandler(self), name: "yt")
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.scrollView.isScrollEnabled = false
        webView.isOpaque = false; webView.backgroundColor = .black; webView.scrollView.backgroundColor = .black
    }

    func load(videoID id: String, start: Double) {
        let r = NSRange(id.startIndex..., in: id)
        guard PlayerEngine.idPattern.firstMatch(in: id, range: r) != nil else { onError?(2); return }
        let html = """
        <!doctype html><meta name=viewport content="width=device-width,initial-scale=1"><style>html,body,#p{margin:0;width:100%;height:100%;background:#000;overflow:hidden}</style><body><div id=p></div>
        <script>
        function post(o){try{webkit.messageHandlers.yt.postMessage(o)}catch(e){}}
        var pl;
        window.vanta={play:function(){pl&&pl.playVideo()},pause:function(){pl&&pl.pauseVideo()},seek:function(t){pl&&pl.seekTo(t,true)},rate:function(r){pl&&pl.setPlaybackRate(r)}};
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';tag.onerror=function(){post({e:'error',v:150})};document.head.appendChild(tag);
        window.onYouTubeIframeAPIReady=function(){pl=new YT.Player('p',{width:'100%',height:'100%',videoId:'\(id)',
          playerVars:{playsinline:1,autoplay:1,controls:0,rel:0,fs:0,disablekb:1,iv_load_policy:3,start:\(Int(start)),origin:'https://www.youtube.com'},
          events:{onReady:function(e){e.target.unMute();e.target.playVideo()},
                  onStateChange:function(e){var s=e.data;post({e:'state',v:(s===-1||s===5)?3:s})},
                  onError:function(e){post({e:'error',v:e.data})}}})};
        setInterval(function(){if(pl&&pl.getCurrentTime&&pl.isMuted){if(pl.isMuted()&&pl.getPlayerState()===1)pl.unMute();post({e:'tick',t:pl.getCurrentTime(),d:pl.getDuration(),m:pl.isMuted()})}},400);
        </script>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://www.youtube.com"))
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
        guard let b = m.body as? [String: Any], let e = b["e"] as? String else { return }
        switch e {
        case "state": if let v = b["v"] as? Int { onState?(v) }
        case "error": if let v = b["v"] as? Int { onError?(v) }
        case "tick": if let t = b["t"] as? Double, let d = b["d"] as? Double { onTick?(t, d, b["m"] as? Bool ?? false) }
        default: break
        }
    }
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard a.targetFrame?.isMainFrame ?? true, let url = a.request.url else { decisionHandler(.allow); return }
        let host = url.host?.lowercased() ?? ""
        let ok = url.absoluteString == "about:blank" || host == "youtube.com" || host.hasSuffix(".youtube.com")
        decisionHandler(ok && a.navigationType != .linkActivated ? .allow : .cancel)
    }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { onError?(153) }
}

/// Shows whichever engine's web view is active. One container, so the web view can move between the full player and the mini bar.
struct VideoSurface: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.backgroundColor = .black; v.clipsToBounds = true; return v }
    func updateUIView(_ c: UIView, context: Context) {
        guard webView.superview !== c else { return }
        c.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = c.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        c.addSubview(webView)
    }
}
