# A backward seek must not look like a stall: fake <video> whose clock we drive, then jump back 60 s and wait past the 10 s stall limit.
import pathlib, sys
from playwright.sync_api import sync_playwright
JS = (pathlib.Path(__file__).parent.parent / "Vanta" / "player.js").read_text(encoding="utf-8")
BRIDGE = "window.__msgs=[];window.webkit={messageHandlers:{yt:{postMessage:function(o){window.__msgs.push(o)}}}};"
FAKE = """const v=document.querySelector('video');let t=100;
Object.defineProperty(v,'currentTime',{get:()=>t,set:x=>{t=x}});Object.defineProperty(v,'paused',{get:()=>false});
Object.defineProperty(v,'readyState',{get:()=>4});v.play=()=>Promise.resolve();setInterval(()=>{t+=0.1},100)"""
with sync_playwright() as p:
    b = p.webkit.launch(); pg = b.new_page(); pg.add_init_script(BRIDGE + JS)
    pg.route('https://sim.test/**', lambda r: r.fulfill(body="<video></video>", content_type='text/html'))
    pg.goto('https://sim.test/watch'); pg.evaluate(FAKE); pg.wait_for_timeout(1500)
    pg.evaluate("window.postMessage({__vantaCmd:'seek',a:40},'*')"); pg.wait_for_timeout(13000)
    m = pg.evaluate("window.__msgs"); b.close()
errs = [x for x in m if x.get("e") == "error"]; last = [x for x in m if x.get("e") == "tick"][-1]["t"]
ok = not errs and 40 <= last < 70
print(("PASS" if ok else "FAIL"), f"seek back 60 s: errors={errs} position={last:.1f}")
sys.exit(0 if ok else 1)
