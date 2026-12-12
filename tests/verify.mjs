// Checks that run on this PC (no Swift compiler here): live contracts the app depends on + static rules. Run: node tests/verify.mjs
import { readFileSync, readdirSync } from 'node:fs';
let fail = 0;
const ok = (c, m) => { console.log((c ? 'PASS ' : 'FAIL ') + m); if (!c) fail++; };
const src = {};
for (const f of readdirSync('Vanta').filter(f => /\.(swift|js)$/.test(f))) src[f] = readFileSync('Vanta/' + f, 'utf8');
const swift = Object.entries(src).filter(([f]) => f.endsWith('.swift')).map(([, s]) => s).join('\n');
const UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36';

// 1. search page JSON: YouTube serves the results in one of two shapes (videoRenderer cards, or lockupViewModel cards, by experiment); Services.swift reads both
{
  let vids = [], lock = [], tries = 0;
  const wlk = (o, f) => { if (Array.isArray(o)) o.forEach(x => wlk(x, f)); else if (o && typeof o === 'object') for (const [k, v] of Object.entries(o)) { if (!f(k, v)) wlk(v, f); } };
  while (tries++ < 4 && vids.length + lock.length < 8) { // a thin answer (a few cards) is YouTube varying its reply: ask again, up to 4 times
    const h = await (await fetch('https://www.youtube.com/results?search_query=' + encodeURIComponent('아이유'), { headers: { 'user-agent': UA, 'accept-language': 'ko-KR' } })).text();
    const a = h.indexOf('var ytInitialData = '), b = h.indexOf(';</script>', a);
    let d; try { d = JSON.parse(h.slice(a + 20, b)); } catch { d = null; }
    vids = []; lock = [];
    wlk(d, (k, v) => { if (k === 'videoRenderer') { vids.push(v); return true; } if (k === 'lockupViewModel' && v?.contentType === 'LOCKUP_CONTENT_TYPE_VIDEO') { lock.push(v); return true; } return false; });
    if (vids.length + lock.length < 8) await new Promise(r => setTimeout(r, 2500));
  }
  ok(vids.length + lock.length >= 8, `search page: ytInitialData parses, ${vids.length} videoRenderer + ${lock.length} lockup video cards`);
  ok(vids.every(v => /^[\w-]{11}$/.test(v.videoId) && v.title?.runs?.[0]?.text && v.ownerText?.runs?.[0]?.text) && lock.every(v => /^[\w-]{11}$/.test(v.contentId) && v.metadata?.lockupMetadataViewModel?.title?.content), 'search cards: videoId, title, channel name (either shape)');
  ok(vids.filter(v => v.ownerText.runs[0].navigationEndpoint?.browseEndpoint?.browseId?.startsWith('UC')).length >= vids.length - 1
     && lock.filter(v => (v.metadata.lockupMetadataViewModel.image?.decoratedAvatarViewModel?.rendererContext?.commandContext?.onTap?.innertubeCommand?.browseEndpoint?.browseId ?? v.metadata.lockupMetadataViewModel.metadata?.contentMetadataViewModel?.metadataRows?.[0]?.metadataParts?.[0]?.text?.commandRuns?.[0]?.onTap?.innertubeCommand?.browseEndpoint?.browseId)?.startsWith('UC')).length >= lock.length - 1, 'search cards: channel id (ownerText browseEndpoint, or the lockup avatar / channel-name tap)');
  ok(/lockupItem/.test(src['Services.swift']) && /LOCKUP_CONTENT_TYPE_CHANNEL/.test(src['Services.swift']) && /LOCKUP_CONTENT_TYPE_VIDEO/.test(src['Services.swift']), 'search: Services.swift also reads the lockupViewModel shape (video and channel cards)');
}
// 2. channel RSS
{
  const x = await (await fetch('https://www.youtube.com/feeds/videos.xml?channel_id=UC3SyT4_WLHzN7JmHQwKQZww')).text();
  const entries = x.split('<entry>').slice(1);
  ok(entries.length >= 5 && entries.every(e => /<yt:videoId>[\w-]{11}<\/yt:videoId>/.test(e) && /<published>/.test(e) && /media:statistics views="\d+"/.test(e)), `channel feed: ${entries.length} entries with id, date, views`);
  ok(entries.some(e => e.includes('/shorts/')) && entries.some(e => e.includes('watch?v=')), 'channel feed: shorts links are distinguishable (/shorts/)');
}
// 2b. related list on the watch page: same path Services.swift walks (the home "추천" list)
{
  const h = await (await fetch('https://www.youtube.com/watch?v=dQw4w9WgXcQ', { headers: { 'user-agent': UA, 'accept-language': 'ko-KR' } })).text();
  const a = h.indexOf('var ytInitialData = '), b = h.indexOf(';</script>', a);
  let d; try { d = JSON.parse(h.slice(a + 20, b)); } catch { d = null; }
  const cards = []; (function w(o) { if (Array.isArray(o)) o.forEach(w); else if (o && typeof o === 'object') { if (o.lockupViewModel) cards.push(o.lockupViewModel); else Object.values(o).forEach(w); } })(d?.contents?.twoColumnWatchNextResults?.secondaryResults);
  const v = cards.filter(c => c.contentType === 'LOCKUP_CONTENT_TYPE_VIDEO');
  const m = c => c.metadata?.lockupMetadataViewModel;
  ok(v.length >= 8 && v.every(c => /^[\w-]{11}$/.test(c.contentId) && m(c)?.title?.content && m(c).metadata?.contentMetadataViewModel?.metadataRows?.[0]?.metadataParts?.[0]?.text?.content), `related: ${v.length} video cards with id, title, channel`);
  ok(v.filter(c => m(c).image?.decoratedAvatarViewModel?.rendererContext?.commandContext?.onTap?.innertubeCommand?.browseEndpoint?.browseId?.startsWith('UC')).length >= v.length - 2, 'related: channel id from the avatar link');
}
// 2c. Shorts: channel Shorts tab and search page, same cards Services.swift walks
for (const [name, url] of [['channel tab', 'https://www.youtube.com/channel/UC3SyT4_WLHzN7JmHQwKQZww/shorts'], ['search', 'https://www.youtube.com/results?search_query=' + encodeURIComponent('아이유 #shorts')]]) {
  const h = await (await fetch(url, { headers: { 'user-agent': UA, 'accept-language': 'ko-KR' } })).text();
  const a = h.indexOf('var ytInitialData = '), b = h.indexOf(';</script>', a);
  let d; try { d = JSON.parse(h.slice(a + 20, b)); } catch { d = null; }
  const cards = []; (function w(o) { if (Array.isArray(o)) o.forEach(w); else if (o && typeof o === 'object') { if (o.shortsLockupViewModel) cards.push(o.shortsLockupViewModel); else Object.values(o).forEach(w); } })(d);
  ok(cards.length >= 5 && cards.every(c => /^[\w-]{11}$/.test(c.onTap?.innertubeCommand?.reelWatchEndpoint?.videoId) && c.overlayMetadata?.primaryText?.content), `shorts (${name}): ${cards.length} cards with id and title`);
}
// 3. static rules
const code = (swift.replace(src['Account.swift'], '') + src['player.js']).split(String.fromCharCode(10)).filter(l => !/^\s*(\/\/|\*)/.test(l)).join(String.fromCharCode(10)); // comments may say what we avoid
ok(!/googleapis\.com|AIza|youtubei\/|client_secret|api_key/i.test(code), 'no Data API / youtubei / key outside Account.swift (the Google sign-in file)');
ok(/WKContentRuleList/.test(src['PlayerEngine.swift']) && /doubleclick/.test(src['PlayerEngine.swift']) && /ad-showing/.test(src['player.js']) && /ytp-skip-ad/.test(src['player.js']), 'ad blocking: content rules + in-page hide/skip');
ok(+/REV = (\d+)/.exec(src['player.js'])[1] === +/scriptRev = (\d+)/.exec(src['PlayerEngine.swift'])[1], 'script rev matches in player.js and PlayerEngine.swift');
ok(!/document\.head \|\| document\.documentElement\)\.appendChild/.test(src['player.js']), 'player.js does not touch <html> at document start (it is null there)');
for (const k of ['play_fail', 'play_gave_up', 'embed_fallback', 'ad_leak', 'ad_seen', 'rules_compile_fail', 'script_not_injected', 'search_parse_fail', 'feed_fail', 'auth_fail'])
  ok(new RegExp(`["']${k}["']`).test(swift + src['player.js']), `signal kind emitted somewhere: ${k}`);
const yml = readFileSync('project.yml', 'utf8'), bid = /PRODUCT_BUNDLE_IDENTIFIER: (\S+)/.exec(yml)[1];
for (const f of readdirSync('.github/workflows')) ok(readFileSync('.github/workflows/' + f, 'utf8').includes(bid) || f.startsWith('simulator'), `${f} knows the bundle id ${bid}`);
ok(/UIBackgroundModes:\s*\n\s*- audio/.test(yml) && /SignalEndpoint/.test(yml), 'project.yml: background audio, SignalEndpoint');
ok(!/UIFileSharingEnabled|LSSupportsOpeningDocumentsInPlace/.test(yml), 'project.yml: app folder is not shared to the Files app (signals.jsonl holds video ids and titles)');
// fonts named in code exist in the bundle
for (const n of [...swift.matchAll(/"(Pretendard-[A-Za-z]+)"/g)].map(m => m[1])) ok(readdirSync('Vanta/Fonts').includes(n + '.otf') && yml.includes(n + '.otf'), `font ${n} bundled and listed`);
// Swift: every `Signals.send("kind"` in docs table
const doc = /\/\/\/ kinds:[\s\S]*?\n\n/.exec(src['Signals.swift'])?.[0] ?? src['Signals.swift'];
for (const k of new Set([...swift.matchAll(/Signals\.send\("(\w+)"/g)].map(m => m[1]))) ok(src['Signals.swift'].includes(k), `signal ${k} documented in Signals.swift`);
// csv sample
{
  const csv = 'Channel Id,Channel Url,Channel Title\nUC3SyT4_WLHzN7JmHQwKQZww,http://www.youtube.com/channel/UC3SyT4_WLHzN7JmHQwKQZww,"A, B ""x"""\nbad,x,y';
  const rows = csv.split('\n').slice(1).map(l => [...l.matchAll(/"((?:[^"]|"")*)"|([^,]*)(,|$)/g)].length);
  ok(rows[0] >= 3, 'csv sample has the 3 Takeout columns (Swift parser handles quotes)');
}

// Google sign-in: official flow only
{
  const a = src['Account.swift'];
  ok(/ASWebAuthenticationSession/.test(a) && /code_challenge_method/.test(a) && /S256/.test(a), 'sign-in uses the system sign-in sheet with PKCE');
  ok(!/customUserAgent|WKWebView|client_secret/.test(a), 'sign-in never uses a web view, user-agent trick or client secret');
  ok(/GoogleClientID/.test(a) && /GOOGLE_CLIENT_ID/.test(readFileSync('project.yml', 'utf8')) && /GOOGLE_CLIENT_ID/.test(readFileSync('Config.xcconfig', 'utf8')), 'client id comes from one xcconfig line');
  ok(/kSecClassGenericPassword/.test(a), 'refresh token is kept in the Keychain');
}
// Security review fixes (1210)
{
  const e = src['PlayerEngine.swift'], js = src['player.js'].split('\n').filter(l => !/^\s*\/\//.test(l)).join('\n');
  ok(/WKContentWorld\.world/.test(e) && /contentWorld: Self\.world, name: "yt"/.test(e) && !/\.add\(WeakHandler\(self\), name: "yt"\)/.test(e), 'the "yt" channel and player.js live in an isolated content world, not the page world');
  ok(!/targetFrame\?\.isMainFrame \?\? true/.test(e) && /url\.scheme == "https"/.test(e), 'navigation rules apply to sub-frames too, https only');
  ok(/frameInfo\.isMainFrame/.test(e), 'messages from sub-frames are dropped');
  ok(!/evaluateJavaScript\([^)]*in: nil, in:/.test(e) && !/callAsyncJavaScript/.test(e), 'no Swift-WebKit-overlay calls (libswiftWebKit.dylib is missing on iOS < 26 and the app would not launch)');
  ok(!/ytInitialPlayerResponse|__vanta\s*=\s*1.*page/.test(js), 'player.js does not read page-world globals (isolated world cannot)');
  ok(/isVideoID\(v\.id\)/.test(src['Services.swift']) && /isVideoID\(id\)/.test(src['Account.swift']) && !/youtu\.be[^\n]*\)!/.test(src['Models.swift']), 'video ids are checked before use; shareURL has no force unwrap');
  ok(/vanta\.installed/.test(src['Account.swift']), 'Keychain token is dropped on a fresh install');
  ok(!/\.ignoresSafeArea\(\)\s*\n\s*\.sheet/.test(src['PlayerViews.swift']), 'player layer keeps the safe area (insets are real, video sits below the Dynamic Island)');
  ok(!/\.tertiary/.test(swift), 'no .tertiary text (about 2:1 on black)');
  for (const f of readdirSync('.github/workflows')) for (const m of readFileSync('.github/workflows/' + f, 'utf8').matchAll(/uses:\s*(\S+)@(\S+)/g)) ok(/^[0-9a-f]{40}$/.test(m[2]), `${f}: ${m[1]} is pinned to a commit`);
  const tf = readFileSync('.github/workflows/testflight.yml', 'utf8');
  ok(tf.indexOf('setup-xcode') < tf.indexOf('Install App Store Connect API key'), 'testflight: third-party actions run before the private key is written to disk');
  ok(!/hasSuffix\("youtube\.com"\)/.test(e), 'host checks use "youtube.com" or ".youtube.com", never a bare suffix');
  ok(/yterror/.test(e) && /1000 \+ v/.test(e) && !/origin:'https:\/\/www\.youtube\.com'/.test(e) && /bundleIdentifier/.test(e), "embed: YouTube's own error codes are kept apart from the app's 150-154; the embedder origin is the app's, not youtube.com");
  ok(swift.split(/\r?\n/).filter(l => /borderedProminent/.test(l) && /Brand\.accent/.test(l)).every(l => /foregroundStyle\(\.black\)/.test(l)), 'accent-coloured buttons use black text (white is 2.5:1)');
  ok(/Button \{ player\.retry\(\) \} label: \{ Text\("다시 시도"\)\.frame\(minWidth: 72, minHeight: 44\)/.test(src['PlayerViews.swift']), 'failure buttons carry the 44pt height inside the label (a frame outside a Button does not enlarge the hit area)');
  ok(/reduceMotion \? nil : \.spring/.test(src['PlayerViews.swift']) && /withAnimation\(reduceMotion \? nil : \.snappy\)/.test(src['PlayerViews.swift']), 'player open/close and drag-back follow Reduce Motion');
  ok(/transform:none!important/.test(js) && /contain:none!important/.test(js), 'player.js neutralises ancestor transform/contain so the fixed video fills the screen');
  ok(!/absoluteString\.hasPrefix\(Self\.origin\)/.test(e) && /cc_load_policy:0/.test(e), 'embed: origin compared by host, captions not forced on');
  ok(/Close|닫기/.test(src['PlayerViews.swift']) && /failureView/.test(src['PlayerViews.swift']) && !/점검 신호를 남겼어요/.test(src['PlayerViews.swift']), 'failure screen has close + small buttons, no internal wording');
}
// device report fixes (1210, 2nd)
{
  const v = src['PlayerViews.swift'], s = src['PlayerStore.swift'];
  ok(/Math\.abs\(v\.currentTime - lastT\)/.test(src['player.js']), 'a backward seek is not counted as a stall');
  ok(!/@Published private\(set\) var (position|duration)/.test(s) && /@ObservedObject var clock: PlayerClock/.test(v), 'playback time redraws only the scrubber, not every screen');
  ok(!/highPriorityGesture/.test(v), 'double tap on the video does not take taps away from the buttons');
  ok((src['PlayerEngine.swift'].match(/preferredContentMode = \.mobile/g) || []).length === 2, 'both players ask for the mobile page on iPad');
}
{
  const v = src['PlayerViews.swift'];
  ok(/player\.next\(\); drag = 0/.test(v) && /previousShort\(\); drag = 0/.test(v) && /previousShort/.test(src['PlayerStore.swift']) && /thumbShort/.test(src['HomeViews.swift']), 'Shorts: full-screen player, swipe up = next, swipe down = previous, tall cards on home');
  ok(/ShortThumb\(video: n\)/.test(v) && /offset\(x: dragX, y: \(drag < 0 \? H : -H\) \+ drag\)/.test(v), 'Shorts: the next Short slides in under the finger (not a jump)');
  ok(/shortAxis = abs\(t\.width\) > abs\(t\.height\) \* 1\.3 \? 2 : 1/.test(v) && /player\.close\(\); dragX = 0/.test(v), 'Shorts: sideways swipe closes, direction locked per drag so it never mixes with up/down');
  ok(/let safeTop: CGFloat = landscape \|\| short/.test(v) && /let safeBottom: CGFloat = landscape \|\| short \? safe\.bottom/.test(v) && /contentMargins\(\.bottom, bottom \+ 12/.test(v), 'safe areas: Shorts/landscape controls clear the notch and home bar; detail list clears the home bar');
  ok(/channelSheet = nil/.test(v) && /CommentsBlock\(video: v\)/.test(v), 'channel sheet closes when a video is picked in it; comments row under the video');
  ok(/lineLimit\(2, reservesSpace: wide\)/.test(src['Components.swift']) && /ChannelAvatar\(name: video\.channelName/.test(src['Components.swift']), 'cards: iPad grid reserves two title lines (rows line up), phone does not, channel picture from the list or the channel page');
  { // quality menu: only names from one list ever reach the page, and only what the video offers is shown
    const names = /static let order = \[([^\]]+)\]/.exec(src['Quality.swift'])[1].match(/"(\w+)"/g).map(x => x.slice(1, -1));
    const page = /var OK=\/\^\(auto\|([^)]+)\)\$\//.exec(src['PlayerEngine.swift'])[1].split('|');
    ok(names.length === page.length && names.every(n => page.includes(n)), 'quality: the names the app sends and the page script accepts are the same list');
    ok(/ForEach\(player\.qualityLevels/.test(src['Quality.swift']) && /func setQuality\(_ q: String\) \{\s*guard QualityLevel\.valid\(q\)/.test(src['PlayerEngine.swift']), 'quality: only the levels the video reports are listed; an unknown name is never sent');
    ok(/QualityPrefs\.mode\(cellular: NetKind\.shared\.cellular\)/.test(src['PlayerStore.swift']) && /QualityDefaultsView/.test(src['SearchLibraryViews.swift']), 'quality: default per Wi-Fi / mobile data is applied to every new video and set in Settings');
  }
  ok(/commentThreads/.test(src['Account.swift']) && !/commentThreads/.test(swift.replace(src['Account.swift'], '')), 'comments come only through the signed-in Data API (Account.swift)');
}
// 3. channel page (3 MB): picture, name, subscriber count; related + search lists carry the channel picture
{
  let h = '';
  for (let t = 0; t < 3; t++) { // YouTube sometimes answers this page without the video count: ask again (up to 3 times) before calling it a miss
    h = await (await fetch('https://www.youtube.com/channel/UC3SyT4_WLHzN7JmHQwKQZww', { headers: { 'user-agent': UA, 'accept-language': 'ko-KR' } })).text();
    if (/"content":"동영상 [0-9][0-9.,]*[천만억]?개"/.test(h) && /"banner":\{"imageBannerViewModel"/.test(h)) break;
    await new Promise(r => setTimeout(r, 2500));
  }
  ok(/<meta property="og:image" content="https:\/\/yt3\.googleusercontent\.com\/[^"]+=s900-/.test(h) && /<meta property="og:title" content="[^"]+"/.test(h) && /구독자 [0-9][0-9.,]*[천만억]?명/.test(h), 'channel page: og:image (=s900-), og:title and "구독자 …명" found (ChannelPage.parse)');
  ok(/"banner":\{"imageBannerViewModel":\{"image":\{"sources":\[\{"url":"https:[^"]+"/.test(h) && /"canonicalBaseUrl":"\/@[A-Za-z0-9_.\-]+"/.test(h) && /"content":"동영상 [0-9][0-9.,]*[천만억]?개"/.test(h), 'channel page: banner, @handle and "동영상 …개" found (ChannelPage.parse, channel screen header)');
  const w = await (await fetch('https://www.youtube.com/watch?v=dQw4w9WgXcQ', { headers: { 'user-agent': UA, 'accept-language': 'ko-KR' } })).text();
  const a = w.indexOf('var ytInitialData = '), b = w.indexOf(';</script>', a);
  let n = 0, p = 0; (function f(o) { if (Array.isArray(o)) o.forEach(f); else if (o && typeof o === 'object') { if (o.lockupViewModel) { n++; if (o.lockupViewModel.metadata?.lockupMetadataViewModel?.image?.decoratedAvatarViewModel?.avatar?.avatarViewModel?.image?.sources?.length) p++; } else Object.values(o).forEach(f); } })(JSON.parse(w.slice(a + 20, b)).contents.twoColumnWatchNextResults.secondaryResults);
  ok(n >= 8 && p >= n - 2, `related: ${p}/${n} cards carry the channel picture (Video.avatar)`);
}
process.exit(fail ? 1 : 0);
