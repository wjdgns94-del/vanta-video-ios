import sys,pathlib
from playwright.sync_api import sync_playwright
JS=pathlib.Path("Vanta/player.js").read_text(encoding="utf-8")
UA="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
BRIDGE="window.__msgs=[];window.webkit={messageHandlers:{yt:{postMessage:function(o){window.__msgs.push(o)}}}};"
Q="""(()=>{const v=document.querySelector('video');if(!v)return 'no video';const r=v.getBoundingClientRect(),c=getComputedStyle(v);
return JSON.stringify({box:[r.left,r.top,r.width,r.height],vw:v.videoWidth,vh:v.videoHeight,fit:c.objectFit,pos:c.objectPosition,ovb:c.objectViewBox,clip:c.clipPath,aspect:c.aspectRatio,tr:c.transform,inset:c.inset,maxw:c.maxWidth,style:v.getAttribute('style'),paused:v.paused,t:v.currentTime})})()"""
with sync_playwright() as p:
    b=p.webkit.launch()
    c=b.new_context(user_agent=UA,viewport={"width":402,"height":226},is_mobile=True,locale="ko-KR")
    pg=c.new_page(); pg.add_init_script(BRIDGE+JS)
    pg.goto("https://m.youtube.com/watch?v="+sys.argv[1],wait_until="domcontentloaded"); pg.wait_for_timeout(15000)
    print(pg.evaluate(Q)); pg.screenshot(path=sys.argv[2]); b.close()
