import json,urllib.request
def get(u): return json.load(urllib.request.urlopen(urllib.request.Request(u,headers={'User-Agent':'Mozilla/5.0'}),timeout=30))
apps=[("youtube","544007664"),("appletv","1174078549"),("nebula","1584325099"),("vimeo","425194759"),("twitch","460177396"),("plex","383457673"),("infuse","1136220934"),("netflix","363590051")]
for k,i in apps:
    try:
        r=get(f"https://itunes.apple.com/lookup?id={i}&country=us")["results"]
        if not r: print(k,"none"); continue
        a=r[0]; print(k,a["trackName"],a.get("averageUserRating"),a.get("userRatingCount")); print(a["description"][:350].replace("\n"," "))
        for n,u in enumerate(a["screenshotUrls"][:3]):
            open(f"shots/{k}{n}.jpg","wb").write(urllib.request.urlopen(urllib.request.Request(u.rsplit("/",1)[0]+"/392x696bb.jpg",headers={'User-Agent':'Mozilla/5.0'})).read())
        print("---")
    except Exception as e: print(k,"ERR",e)
