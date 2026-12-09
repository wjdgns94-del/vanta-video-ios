# Ad-path probe: loads real watch pages in WebKit (iPhone UA) with the app's script and ad-host blocking,
# and reports for each video whether an ad appeared and how long it took to clear. Run: python tests/adprobe.py ID...
import sys, json, re, time, pathlib
from playwright.sync_api import sync_playwright
JS = (pathlib.Path(__file__).parent.parent / "Vanta" / "player.js").read_text(encoding="utf-8")
UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
BLOCK = re.compile(r"doubleclick\.net|googlesyndication\.com|googleadservices\.com|youtube\.com/(pagead/|api/stats/ads|ptracking|get_midroll)")
BRIDGE = "window.__msgs=[];window.webkit={messageHandlers:{yt:{postMessage:function(o){window.__msgs.push(o)}}}};"
NOBLOCK = "--noblock" in sys.argv
ids = [a for a in sys.argv[1:] if not a.startswith("--")] or ["dQw4w9WgXcQ"]
with sync_playwright() as p:
    b = p.webkit.launch()
    for vid in ids:
        c = b.new_context(user_agent=UA, viewport={"width": 390, "height": 220}, is_mobile=True, has_touch=True, locale="ko-KR")
        if not NOBLOCK: c.route(BLOCK, lambda r: r.abort())
        pg = c.new_page()
        pg.add_init_script(BRIDGE + JS)
        try:
            pg.goto(f"https://m.youtube.com/watch?v={vid}", wait_until="domcontentloaded", timeout=45000)
            pg.wait_for_timeout(22000)
            m = pg.evaluate("window.__msgs")
        except Exception as e:
            print(vid, "ERR", str(e)[:100]); c.close(); continue
        ads = [x for x in m if x.get("e") == "ad"]
        sig = [x.get("k") for x in m if x.get("e") == "sig"]
        err = [x.get("v") for x in m if x.get("e") == "error"]
        ticks = [x for x in m if x.get("e") == "tick"]
        last = ticks[-1] if ticks else None
        print(vid, "adEvents", [a["v"] for a in ads], "sig", sig, "err", err, "lastTick", last and (round(last["t"], 1), last["m"], last.get("w")))
        c.close()
    b.close()
