import sys,re,pathlib
from playwright.sync_api import sync_playwright
JS=pathlib.Path("Vanta/player.js").read_text(encoding="utf-8")
UA="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
BRIDGE="window.__msgs=[];window.webkit={messageHandlers:{yt:{postMessage:function(o){window.__msgs.push(o)}}}};"
BLOCK=re.compile(r"doubleclick\.net|googlesyndication\.com|googleadservices\.com|youtube\.com/(pagead/|api/stats/ads|ptracking|get_midroll)")
block = sys.argv[1]=="block"
with sync_playwright() as p:
    b=p.webkit.launch()
    for vid in sys.argv[2:]:
        c=b.new_context(user_agent=UA,viewport={"width":390,"height":220},is_mobile=True,locale="ko-KR")
        if block: c.route(BLOCK,lambda r:r.abort())
        pg=c.new_page(); pg.add_init_script(BRIDGE+JS)
        pg.goto(f"https://m.youtube.com/watch?v={vid}",wait_until="domcontentloaded"); pg.wait_for_timeout(20000)
        m=pg.evaluate("window.__msgs")
        print(vid,[x for x in m if x.get("e") in("error","diag","meta","hello")][:4])
        print(pg.evaluate("(()=>{const v=document.querySelector('video');return JSON.stringify({rs:v&&v.readyState,t:v&&v.currentTime,paused:v&&v.paused,err:v&&v.error&&v.error.code,net:v&&v.networkState,ad:!!document.querySelector('.ad-showing')})})()"))
        c.close()
    b.close()
