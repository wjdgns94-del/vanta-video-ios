// Runs inside m.youtube.com's watch page (injected at document start by PlayerEngine.swift) in its own isolated content world:
// the page's scripts cannot see window.vanta or the "yt" message channel. It shares the DOM but not the page's JS globals.
// Shows only the <video> (fills the web view), hides/skips ads, keeps playing, and reports to the app via window.webkit.messageHandlers.yt.
// shortcut: relies on YouTube's player markup (.ad-showing, skip-button classes). When YouTube changes it, the app sends an
// ad_leak / ad_seen signal (see Signals.swift); update the selectors here and bump REV.
(function () {
  var REV = 3;
  if (window.__vanta || location.protocol === 'about:') return;
  window.__vanta = 1;
  function post(o) { try { window.webkit.messageHandlers.yt.postMessage(o); } catch (e) {} }
  // (keeping the page "visible" in the background is done by a tiny page-world script in PlayerEngine.swift)

  // Only the video is visible and it fills the view; the app draws every control and the ad cover.
  var s = document.createElement('style');
  // A position:fixed video is sized against the nearest ancestor that has a transform/filter/contain, not the screen: YouTube's player
  // wrappers have those (the video came out about 58% high). Switch them off everywhere; nothing else on the page is shown anyway.
  s.textContent = 'html,body,body *{visibility:hidden!important;transform:none!important;filter:none!important;contain:none!important;perspective:none!important;will-change:auto!important;translate:none!important;scale:none!important;overflow:visible!important;clip-path:none!important;clip:auto!important;mask:none!important;border-radius:0!important}' +
    'html,body{background:#000!important;overflow:hidden!important}' +
    'video{visibility:visible!important;position:fixed!important;left:0!important;top:0!important;width:100vw!important;height:100vh!important;' +
    'object-fit:contain!important;object-view-box:none!important;aspect-ratio:auto!important;max-width:none!important;max-height:none!important;margin:0!important;padding:0!important;border:0!important;background:#000!important;z-index:2147483647!important}';
  // At document start there is no <html> yet (Afterglow's copy of this line threw here and killed the whole script).
  function addStyle() { var r = document.head || document.documentElement; if (r && !s.parentNode) r.appendChild(s); return !!s.parentNode; }
  if (!addStyle()) { var mo = new MutationObserver(function () { if (addStyle()) mo.disconnect(); }); mo.observe(document, { childList: true, subtree: true }); }

  var AD = '.ad-showing,.ad-interrupting';
  var SKIP = '.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button-container button';
  var userPaused = false, lastS = -1, muted = false, waited = 0, ended = false, reported = false, stuck = 0, lastT = -1;
  var inAd = false, adMs = 0, leakSent = false, lastAd = 0;

  function vid() { return document.querySelector('video'); }
  // The style above hides every element, and innerText skips hidden ones: switch it off for this one synchronous read (no paint in between).
  function pageText() {
    if (!document.body) return '';
    s.disabled = true; var t = document.body.innerText || ''; s.disabled = false;
    return t.replace(/\s+/g, ' ');
  }
  // Short, search-term-free description of the page so a repair can see what changed.
  function snap() {
    var p = document.querySelector('.html5-video-player,#player,#movie_player') || document.body;
    var cls = {};
    if (p) [p].concat([].slice.call(p.querySelectorAll('[class*="ad"],[class*="Ad"]')).slice(0, 40)).forEach(function (n) {
      String(n.className).split(/\s+/).forEach(function (c) { if (/ad/i.test(c)) cls[c] = 1; });
    });
    var v = vid(), box = '', fit = '', pos = '', anc = '', clipped = '';
    if (v) {
      var r = v.getBoundingClientRect(), cs = getComputedStyle(v);
      box = Math.round(r.width) + 'x' + Math.round(r.height) + '@' + Math.round(r.left) + ',' + Math.round(r.top) + ' view ' + innerWidth + 'x' + innerHeight;
      fit = cs.objectFit; pos = cs.position; box += ' src ' + v.videoWidth + 'x' + v.videoHeight + ' attr ' + String(v.getAttribute('style')).slice(0, 60);
      for (var q = v.parentElement; q; q = q.parentElement) { var o = getComputedStyle(q); if (o.overflow !== 'visible' || o.clipPath !== 'none') { clipped += q.tagName + '.' + String(q.className).slice(0, 20) + '[' + o.overflow + '] '; } }
      for (var a = v.parentElement; a; a = a.parentElement) { // first ancestor that would re-base position:fixed
        var c = getComputedStyle(a);
        if (c.transform !== 'none' || c.filter !== 'none' || c.contain !== 'none' || c.perspective !== 'none' || c.willChange !== 'auto') { anc = a.tagName + '.' + String(a.className).slice(0, 30); break; }
      }
    }
    return {
      videoBox: box, objectFit: fit, position: pos, rebasedBy: anc, clippedBy: clipped.slice(0, 120),
      rev: REV, url: location.pathname, title: (document.title || '').slice(0, 40),
      text: pageText().slice(0, 120),
      video: !!v, ready: v ? v.readyState : -1, adClasses: Object.keys(cls).slice(0, 14).join(' '),
      skipBtn: !!document.querySelector(SKIP), playerClass: p && p.className ? String(p.className).slice(0, 80) : ''
    };
  }
  function fail(code) {
    if (reported) return; reported = true;
    post({ e: 'diag', v: snap() }); post({ e: 'error', v: code });
  }
  window.vanta = {
    play: function () { userPaused = false; var v = vid(); if (v) { var p = v.play(); if (p && p.catch) p.catch(function () {}); } },
    pause: function () { userPaused = true; var v = vid(); if (v) v.pause(); },
    seek: function (t) { var v = vid(); if (v) v.currentTime = t; },
    rate: function (r) { var v = vid(); if (v) v.playbackRate = r; },
    pip: function () { var v = vid(); if (v && v.webkitSetPresentationMode) v.webkitSetPresentationMode('picture-in-picture'); },
    snap: snap
  };
  function meta() {
    // From the DOM only: the page's own JS variables (ytInitialPlayerResponse) are not visible from this world.
    var m = document.querySelector('meta[itemprop="channelId"]'), id = m && m.content;
    if (!id) { var h = document.querySelector('a[href^="/channel/UC"]'); id = h && ((/\/channel\/(UC[\w-]{22})/.exec(h.getAttribute('href')) || [])[1]); }
    var n = document.querySelector('[itemprop="author"] [itemprop="name"]'), t = document.querySelector('meta[property="og:title"]');
    if (id) post({ e: 'meta', c: id, a: (n && (n.getAttribute('content') || n.textContent)) || '', t: (t && t.getAttribute('content')) || '' });
    return !!id;
  }
  // Commands from the app arrive as window messages (see PlayerEngine.swift).
  window.addEventListener('message', function (e) {
    var d = e.data;
    // the page-world script (PlayerEngine.swift) reports the qualities the player offers; only plain strings are forwarded
    if (e.source === window && d && d.__vantaQ === 1 && Array.isArray(d.levels)) { post({ e: 'q', levels: d.levels.slice(0, 14).map(String), cur: String(d.cur || '') }); return; }
    if (e.source !== window || !d || typeof d.__vantaCmd !== 'string') return;
    var a = d.a, n = typeof a === 'number' && isFinite(a);
    switch (d.__vantaCmd) {
      case 'play': window.vanta.play(); break;
      case 'pause': window.vanta.pause(); break;
      case 'seek': if (n && a >= 0) window.vanta.seek(a); break;
      case 'rate': if (n && a >= 0.25 && a <= 4) window.vanta.rate(a); break;
      case 'pip': window.vanta.pip(); break;
      case 'snap': post({ e: 'snap', v: snap() }); break;
    }
  });
  post({ e: 'hello', v: REV });
  var metaTries = 0;
  function state(x) { if (x !== lastS) { lastS = x; post({ e: 'state', v: x }); } }
  // Stop YouTube's own autoplay-next: tell the app, then leave the page.
  document.addEventListener('ended', function (e) {
    // Our own ad skip seeks the ad to its end, which fires 'ended' too: that is not the end of the video the user is watching.
    if (inAd || Date.now() - lastAd < 3000 || document.querySelector(AD)) return;
    if (e.target && e.target.tagName === 'VIDEO' && !ended) { ended = true; state(0); location.href = 'about:blank'; }
  }, true);

  setInterval(function () {
    var v = vid();
    if (!v) {
      waited += 0.3;
      if (waited > 12) fail(/not a bot|봇이 아|로봇이 아|unusual traffic|Sign in to confirm/i.test(pageText()) ? 151 : 150);
      return;
    }
    if (metaTries >= 0 && ++metaTries < 40) { if (meta()) metaTries = -1; }
    if (document.querySelector(AD)) {
      if (!inAd) { inAd = true; adMs = 0; leakSent = false; post({ e: 'ad', v: 1 }); post({ e: 'sig', k: 'ad_seen' }); }
      adMs += 300; lastAd = Date.now();
      var b = document.querySelector(SKIP);
      if (b) b.click();
      v.muted = true; muted = true;
      if (isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.1) v.currentTime = v.duration;
      // An ad that survives skipping for 8 s means the markup changed: tell the app once.
      if (adMs > 8000 && !leakSent) { leakSent = true; post({ e: 'sig', k: 'ad_leak', d: snap() }); }
      state(3); return;
    }
    if (inAd) { inAd = false; post({ e: 'ad', v: 0 }); }
    if (muted) { v.muted = false; muted = false; }
    if (v.muted && !userPaused) { v.muted = false; v.volume = 1; var u = document.querySelector('.ytp-unmute'); if (u) u.click(); }
    if (v.paused && !userPaused && !v.ended) { var p = v.play(); if (p && p.catch) p.catch(function () {}); }
    state(v.paused ? (userPaused ? 2 : 3) : (v.readyState < 3 ? 3 : 1));
    if (Math.abs(v.currentTime - lastT) > 0.05) { lastT = v.currentTime; stuck = 0; } else if (!userPaused) { stuck += 0.3; if (stuck > 10) fail(152); }
    post({ e: 'tick', t: v.currentTime, d: v.duration, m: v.muted, w: v.videoWidth, h: v.videoHeight });
  }, 300);
})();
