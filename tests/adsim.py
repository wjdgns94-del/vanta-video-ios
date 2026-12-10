# Simulated ad page (the real one cannot be forced): checks player.js hides ads, clicks skip, reports ad_seen / ad_leak, and the video CSS.
import pathlib, sys
from playwright.sync_api import sync_playwright
JS = (pathlib.Path(__file__).parent.parent / "Vanta" / "player.js").read_text(encoding="utf-8")
BRIDGE = "window.__msgs=[];window.webkit={messageHandlers:{yt:{postMessage:function(o){window.__msgs.push(o)}}}};"
HTML = """<html><body><div id=p class="html5-video-player ad-showing"><video></video><button class="ytp-skip-ad-button" style="display:none">skip</button></div></body></html>"""
fail = 0
def serve(pg, html):
    pg.route('https://sim.test/**', lambda r: r.fulfill(body=html, content_type='text/html'))
    pg.goto('https://sim.test/watch')
def ok(c, m):
    global fail; print(("PASS " if c else "FAIL ") + m); fail += 0 if c else 1
with sync_playwright() as p:
    b = p.webkit.launch()
    # 1. skip button works: ad clears
    pg = b.new_page(viewport={"width": 390, "height": 220}); pg.add_init_script(BRIDGE + JS)
    serve(pg, HTML)
    pg.evaluate("document.querySelector('.ytp-skip-ad-button').addEventListener('click',()=>document.getElementById('p').classList.remove('ad-showing'))")
    pg.evaluate("document.querySelector('.ytp-skip-ad-button').style.display='block'")
    pg.wait_for_timeout(1500)
    m = pg.evaluate("window.__msgs")
    ok({"e": "ad", "v": 1} in m and {"e": "ad", "v": 0} in m, "ad start then clear reported")
    ok({"e": "sig", "k": "ad_seen"} in m, "ad_seen signal")
    ok(not any(x.get("k") == "ad_leak" for x in m), "no ad_leak when the skip button works")
    ok(any(x.get("e") == "hello" for x in m), "hello message")
    r = pg.evaluate("(()=>{const v=document.querySelector('video');const s=getComputedStyle(v);return [s.position,s.visibility,getComputedStyle(document.getElementById('p')).visibility]})()")
    ok(r == ["fixed", "visible", "hidden"], f"only the video is visible and fixed: {r}")
    # 2. unskippable ad: ad_leak after 8 s with a page snapshot
    pg2 = b.new_page(viewport={"width": 390, "height": 220}); pg2.add_init_script(BRIDGE + JS)
    serve(pg2, HTML.replace("ytp-skip-ad-button", "renamed-button"))
    pg2.wait_for_timeout(9500)
    m2 = pg2.evaluate("window.__msgs"); leak = [x for x in m2 if x.get("k") == "ad_leak"]
    ok(len(leak) == 1, "ad_leak sent exactly once")
    ok(bool(leak) and leak[0]["d"].get("rev") == int(JS.split("var REV = ")[1].split(";")[0]) and "ad-showing" in leak[0]["d"].get("adClasses", "") and leak[0]["d"].get("skipBtn") is False, "ad_leak carries rev, ad classes, skipBtn=false")
    b.close()
sys.exit(1 if fail else 0)
