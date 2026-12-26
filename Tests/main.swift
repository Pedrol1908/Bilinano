import AVFoundation
import Foundation
import CoreGraphics

var checks = 0
var failedChecks = 0
func check(_ test: @autoclosure () -> Bool, _ reason: String, line: Int = #line) {
    if !test() {
        FileHandle.standardError.write(Data("Tests/main.swift:\(line): error: \(reason)\n".utf8))
        failedChecks += 1
    }
    checks += 1
}

check(HomeSection.resolve("").map(\.rawValue) == Pai.homeTabs, "default channels")
check(HomeSection.resolve("TECH,TECH,xxx, LIVE") == [.tech,.live], "normalize and deduplicate tabs")
check(GridPolicy.columns(width: 375, stored: 4, accessible: false) == 2, "narrow window clamp")
check(GridPolicy.columns(width: 900, stored: 0, accessible: false) == 5, "tablet grid")
check(GridPolicy.columns(width: 900, stored: 4, accessible: true) == 1, "accessibility")
check(ProgressPolicy.position(server: -1, viewedAt: 0, local: 25, duration: 100) == 25, "unwatched sentinel")
check(ProgressPolicy.position(server: 0, viewedAt: 3, local: 55, duration: 100) == 0, "cloud reset")
check(ProgressPolicy.position(server: 95, viewedAt: 1, local: 0, duration: 100) == -1, "finished at 95%")
check(ProgressPolicy.fraction(-1, 100, later: true) == 0, "watch later sentinel")
check(ProgressPolicy.fraction(100, 0) == 0, "unknown duration")
check(ProgressPolicy.suggestion([(1, 10),(2,16)], current: 1) == nil, "small delta")
check(ProgressPolicy.suggestion([(1,0),(2,17),(3,30)], current: 1)?.0 == 3, "resume furthest part")
check(ProgressPolicy.suggestion([(1,0),(2,17)], current: 2) == nil, "explicit part")
check(ProgressPolicy.fade(remaining: 6) == 0.25 && ProgressPolicy.fade(remaining: 0) == 0, "squared cosine")
check(Pai.speeds.contains(1.3) && Pai.quality[80] == "1080P 高清", "upstream options")
check(Format.clock(Format.seconds("1:02:03")) == "1:02:03", "duration")
check(Format.count(12345) == "1.2万", "count")
let video = Media(Wire(["id":12,"bvid":"BV1234567890","title":"<em>哔</em>","pic":"//example.org/a","duration":"02:01"]))
check(video?.aid == 12 && video?.duration == 121 && video?.title == "哔", "feed fallback")
check(video?.cover.secureURL?.scheme == "https", "protocol-relative URL")
check(Media(Wire(["bvid":"BV1234567890","ad_info":["id":1]])) == nil, "sponsored row")
check(Media(Wire(["bvid":"../../file"])) == nil, "invalid identifier")
check(Set(Pai.mixin).count == 64 && Endpoint.getBangumiPlayUrl.url.hasSuffix("/v2/playurl"), "generated bindings")
let dash = try Streams(Wire(["dash": ["video": [
    ["id":80, "codecs":"av01", "baseUrl":"https://example.org/v1"],
    ["id":64, "codecs":"avc1", "base_url":"https://example.org/v2"],
    ["id":80, "codecs":"hev1", "baseUrl":"https://example.org/v3"]],
    "audio":[["id":30216,"bandwidth":50, "baseUrl":"https://example.org/a1"],["id":30280,"bandwidth":90, "base_url":"https://example.org/a2"]]]]))
check(dash.choices.count == 2 && dash.select(64).id == 64 && dash.select(80).url.lastPathComponent == "v3", "DASH quality")
check(dash.audio?.lastPathComponent == "a2", "best standard audio")
check((try? Streams(Wire())) == nil, "empty stream")
let params = WBI.signed(["keyword": "B站! a"], secret: String(repeating: "x", count: 64), time: 100)
check(params["keyword"] == "B站 a" && params["w_rid"] == "6a2dfb8eeaab6ee2e5a2db0634b1a748", "WbiUtils")
let bullet = try Danmaku.parse(Data([10,10,16,232,7,24,1,58,3,97,98,99]))
check(bullet.first?.text == "abc" && bullet.first?.start == 1, "danmaku protobuf")
check((try? Danmaku.parse(Data([10,12,16]))) == nil, "truncated segment")
check((try? Danmaku.parse(Data([16,1])))?.isEmpty == true, "closed segment")
let trends = Wire(["top_list":[["keyword":"星空"]], "data":["list":[["show_name":"星空"],["keyword":"旅行"]]]])
check(trends.trending == ["星空","旅行"], "pinned and nested trending items")
check(Wire(["code":0, "list":[["keyword":"电影"]]]).payload.trending == ["电影"], "top level hotword response")
let region = CallingRegion.defaults[0]
check(region.code == "86" && region.id == 1 && region.accepts("13300000000"), "phone country policy")
check(!region.accepts("123") && !region.accepts("1330000000b"), "invalid phone")
check(Passport.validCode("012345") && !Passport.validCode("1000") && !Passport.validCode("0000ab"), "SMS format")
let form = Passport.sms(region: region, phone: "13300000000", code: "000007", key: "fixture")
check(form["cid"] == "86" && form["code"] == "000007", "mainland dialing code and leading zeros")
let parsedCookie = try Passport.parse("Cookie: SESSDATA=sample%2F=; Path=/; unknown=ignored\nbili_jct=test; sid=web")
check(parsedCookie.count == 3 && parsedCookie["SESSDATA"] == "sample%2F=", "cookie import and whitelist")
check((try? Passport.parse("a=1")) == nil && (try? Passport.parse("SESSDATA=bad value")) == nil, "reject invalid session")
let webQR = "https://passport.bilibili.com/h5-app/passport/login/scan?qrcode_key=" + String(repeating: "a", count: 32)
check(LoginCode(webQR + "&utm=discard")?.url.absoluteString == webQR, "canonical login page")
check(LoginCode(webQR + "&qrcode_key=b") == nil && LoginCode(webQR + "#x") == nil, "ambiguous login request")
check(LoginCode(webQR.replacingOccurrences(of: "passport.", with: "user@passport.")) == nil, "reject userinfo")
check(LoginCode(webQR.replacingOccurrences(of: "bilibili.com", with: "bilibili.com.example.org")) == nil, "reject spoofed host")
let hd = Passport.qrFields(timestamp: 100)
check(hd["ts"] == "100" && hd["sign"]?.count == 32 && hd["auth_code"] == nil, "HD QR fields")
check(Passport.qrFields(key: "test", timestamp: 100)["platform"] == nil, "HD poll fields")
check(Endpoint.loginByPassword.post && Endpoint.generateHdQrCode.post && !Endpoint.getWebKey.post, "passport methods")
check(Account(Wire(["isLogin":true,"mid":0])) == nil, "empty login identity")
let sampleText = "引号\"和换行\n🌲"
let sampleContent = try Letter.payload(sampleText)
check(Letter.preview(Wire(["msg_type":1,"content":sampleContent])) == sampleText, "private message round trip")
check(Letter.preview(Wire(["msg_type":1,"content":sampleContent,"sys_cancel":1])) == "已撤回一条消息", "withdrawn message")
check(WBI.form(["msg[content]":"a&b"]) == "msg%5Bcontent%5D=a%26b", "form keys and content")
let notices = Mailbox.like.parse(Wire(["latest":["items":[["id":"1"]]],"total":["items":[["id":"2"]],"cursor":["id":2,"time":3]]]))
check(notices.next?["like_time"] == "3" && notices.items.count == 2, "message bucket pagination")
check("https://www.bilibili.com.example.org/".biliLink == nil && "//www.bilibili.com/video".biliLink != nil, "message links")
check(Endpoint.fetchSessionMsgs.url.hasPrefix("https://api.vc.bilibili.com/"), "IM host")
let videoSubject = Subject(dynamic: Wire(["id_str":"199","basic":["comment_id_str":"189","comment_type":11]]))
check(videoSubject.id == "189" && videoSubject.type == 11, "draw comment subject")
check(Subject(dynamic: Wire(["id_str":"1"])).type == 17, "plain dynamic subject")
let nestedReply = videoSubject.post("测试",root:"6",parent:"7")
check(nestedReply["root"] == "6" && nestedReply["parent"] == "7" && nestedReply["oid"] == "189", "nested thread")
check(videoSubject.post("text",root:nil,parent:nil)["parent"] == nil, "top-level comment")
let originalPost = try Wire(data: PostBody.build("hi",user:42,repost:nil,closed:true))
check(originalPost["dyn_req"]["scene"].int == 1 && originalPost["dyn_req"]["option"]["close_comment"].yes, "plain dynamic")
let repost = try Wire(data: PostBody.build("",user:42,repost:"900000000000000043"))
check(repost["dyn_req"]["scene"].int == 4 && repost["web_repost_src"]["dyn_id_str"].text == "900000000000000043", "repost keeps precise ID")
check((try? PostBody.build("  ",user:1,repost:nil)) == nil, "empty dynamic")
check(Remark(Wire(["rpid_str":"82","content":["message":"hello"]]))?.text == "hello", "reply mapping")
check(Pai.partitions.count == Set(Pai.partitions.map(\.0)).count && Pai.seasonTypes[167] == 4, "upstream partition IDs")
check(Listing.rank(0,"").single && !Listing.area(1,"").single, "rank feed only has one page")
let contest = MatchRow(Wire(["id":7,"home_team":["title":"A"],"away_team":["title":"B"],"live_room":49]))
check(contest?.home == "A" && contest?.away == "B" && contest?.roomItem?.room == 49, "tournament details")
let seasonList = SeriesListItem(Wire(["meta":["name":"test","season_id":15,"total":6]]),season:true)
check(seasonList?.series == 15 && seasonList?.total == 6, "season list")
check(Media.author(89, "UP")?.id == "up89" && Media.author(0,"") == nil, "author identity")
check(Media(Wire(["uid":94,"roomid":"63","room_cover":"pic"]),kind:.live)?.mid == 94, "live host")

var historyItem = video!
historyItem.cid = 23
historyItem.progress = 118
historyItem.name = "test"
historyItem.viewedAt = 100
check(VideoReport.parameters(historyItem,position:115,duration:120,start:50)?["progress"] == "-1", "last 5s finish")
check(VideoReport.parameters(historyItem,position:114,duration:120,start:50)?["progress"] == "114", "history progress")
check(VideoReport.parameters(historyItem,position:15,duration:0,start:50) == nil, "unknown duration")
check(VideoReport.page(Wire(["list":[],"cursor":["max":1]])).next == nil, "history empty page")

// 676 · PlaybackHeartbeatPolicyTest and PlaybackPreferencesSettingsTest.
// All inputs are constructed. This test never writes history or accesses a service.
func testPlaybackSession676() throws {
    let suite = "heartbeat-tests-" + UUID().uuidString
    if let prefs = UserDefaults(suiteName:suite) {
        defer { prefs.removePersistentDomain(forName:suite) }
        prefs.set(false,forKey:"syncHistory")
        check(!PlaybackHeartbeat.permitted(prefs),"opting out disables heartbeats")
        prefs.set(true,forKey:"syncHistory")
        prefs.set(true,forKey:"privateMode")
        check(!PlaybackHeartbeat.permitted(prefs),"privacy mode suppresses heartbeats")
        prefs.set(false,forKey:"privateMode")
        prefs.set(false,forKey:"remember")
        check(!PlaybackHeartbeat.permitted(prefs),"do not report when progress memory is off")
        prefs.set(true,forKey:"remember")
        check(PlaybackHeartbeat.permitted(prefs),"only report with memory and sync enabled")
    } else { check(false,"isolated heartbeat settings") }
    let form = PlaybackHeartbeat.fields(aid:123,cid:456,mid:789,position:30,actual:25,start:1_700_000_000,
        duration:300,maximum:35,session:"session-1",csrf:"fixture",track:"fixture-track",language:"zh-Hans")
    check(form["aid"] == "123" && form["cid"] == "456" && form["mid"] == "789","heartbeats bind the history account and part")
    check(form["last_play_progress_time"] == "30" && form["max_play_progress_time"] == "35","recent position and furthest media time differ")
    check(form["total_time"] == "25" && form["actual_played_time"] == "25" && form["played_time"] == "25" && form["paused_time"] == "0","real listening time")
    check(form["video_duration"] == "300" && form["start_ts"] == "1700000000" && form["session"] == "session-1","duration and start")
    check(form["type"] == "3" && form["sub_type"] == "0" && form["sid"] == "0" && form["epid"] == "0","video type")
    check(form["from"] == "6" && form["spmid"] == "main.videodetail.0.0" && form["is_audio_play"] == "2","video heartbeat source")
    check(form["track_id"] == "fixture-track" && form["csrf"] == "fixture" && form["cur_language"] == "zh-Hans","optional fields")
    check(form["real_played_time"] == nil && form["realtime"] == nil && form["bvid"] == nil,"no legacy web fields")
    let start = PlaybackHeartbeat.fields(aid:0,cid:456,mid:0,position:-1,actual:-1,start:-1,session:" ",track:" ")
    check(start["play_type"] == "1" && start["start_ts"] == "0" && start["played_time"] == "0" && start["max_play_progress_time"] == "0","initial values")
    check(start["track_id"] == nil && start["session"] == nil && start["mid"] == nil && start["aid"] == nil && start["csrf"] == nil,"no unknown identifiers")
    let pgc = PlaybackHeartbeat.fields(aid:123,cid:456,mid:654,position:60,actual:60,start:1_700_000_000,
                                      episode:789,season:987,videoType:4,subtype:1,audio:true)
    check(pgc["epid"] == "789" && pgc["sid"] == "987" && pgc["type"] == "4" && pgc["sub_type"] == "1" && pgc["is_audio_play"] == "1","audio and episode fields")
    check(pgc["max_play_progress_time"] == "60" && pgc["play_type"] == "0","position sets a lower bound on maximum")
    check(Endpoint.reportHeartbeat.url == "https://api.bilibili.com/x/report/heartbeat/mobile" &&
          Endpoint.reportHeartbeat.post && Endpoint.reportHistory.url != Endpoint.reportHeartbeat.url,"official heartbeat and separate progress report")
    var timer = PlaybackHeartbeat()
    timer.sample(45,playing:true,now:1)
    let first = timer.due(position:45,now:1,flush:false)
    check(first,"initial heartbeat retains the resume point")
    timer.sample(65,playing:false,now:11)
    timer.sample(106,playing:false,now:16)
    timer.sample(23,playing:true,now:31)
    timer.sample(28,playing:false,now:36)
    check(timer.elapsed == 15 && timer.maximum == 106,"real time ignores seeks, paused time and playback speed")
    let early = timer.due(position:28,now:30,flush:false)
    let interval = timer.due(position:28,now:31,flush:false)
    let duplicate = timer.due(position:28,now:32,flush:true)
    let flush = timer.due(position:27,now:33,flush:true)
    check(!early && interval && !duplicate && flush,"30s interval, explicit flush and duplicate suppression")
    var sample = historyItem
    sample.progress = 28
    sample.duration = 120
    let audio = timer.report(sample,position:28,duration:120,start:50,mid:7,audio:true)
    check(audio?["last_play_progress_time"] == "28" && audio?["max_play_progress_time"] == "106" &&
          audio?["actual_played_time"] == "15" && audio?["is_audio_play"] == "1","audio playback telemetry")
    check(timer.report(sample,position:.nan,duration:120,start:50,mid:7,audio:false) == nil &&
          timer.report(sample,position:28,duration:.infinity,start:50,mid:7,audio:false) == nil &&
          timer.report(sample,position:28,duration:120,start:50,mid:0,audio:false) == nil,"invalid progress and guest requests suppressed")
    let normal = HistoryScope(primary:7)
    var queueItem = sample
    queueItem.cid = 0
    let mark = ListenBookmark(scope:normal,queueID:queueItem.key,itemID:sample.key)
    let decoded = try JSONDecoder().decode(ListenBookmark.self,from:JSONEncoder().encode(mark))
    check(decoded == mark,"bookmark survives restart")
    var gate = ListenStartup()
    let off = gate.begin(enabled:false,active:false,privateMode:false,remember:true,bookmark:mark,scope:normal,queue:[queueItem],history:[sample])
    check(off == nil && !gate.handled,"auto resume defaults off")
    let resume = gate.begin(enabled:true,active:false,privateMode:false,remember:true,bookmark:mark,scope:HistoryScope(primary:7),queue:[queueItem],history:[sample])
    check(resume?.0.key == sample.key && resume?.1 == 28,"resume last resolved part and time from the same account")
    let reentry = gate.begin(enabled:true,active:false,privateMode:false,remember:true,bookmark:mark,scope:normal,queue:[queueItem],history:[sample])
    check(reentry == nil,"no second resume in the same app run")
    func mayResume(active:Bool = false,privacy:Bool = false,remember:Bool = true,scope:HistoryScope = HistoryScope(primary:7),
                   removed:Bool = false,cleared:Bool = false) -> Bool {
        var candidate = ListenStartup()
        return candidate.begin(enabled:true,active:active,privateMode:privacy,remember:remember,bookmark:mark,
                               scope:scope,queue:removed ? [] : [queueItem],history:cleared ? [] : [sample]) != nil
    }
    check(!mayResume(active:true) && !mayResume(privacy:true) && !mayResume(remember:false),"do not override active queues or privacy settings")
    check(!mayResume(scope:HistoryScope(primary:8)) && !mayResume(scope:HistoryScope(primary:7,history:9)),"never resume another user's playback")
    check(!mayResume(removed:true) && !mayResume(cleared:true),"removed queue entry or cleared history revokes resume")
    check(PlayerFeedback.speed(1.5,temporary:true,lockable:true).compactSpeed &&
          PlayerFeedback.speed(0.75,temporary:true,lockable:false).icon == "backward.fill" &&
          !PlayerFeedback.speed(1.5,temporary:false,lockable:false).compactSpeed,"compact hold feedback retains manual speed label")
    let pref = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"listenVideoAutoResume":true}}}"#.utf8))
    check(pref["listenVideoAutoResume"] as? Bool == true,"listen auto resume in playback settings")
}
try testPlaybackSession676()

check(WatchRecap([historyItem],days:7,now:101).completed == 1, "watch recap")
let filterDM = BulletFilter("a,剧透",top:true,bottom:false,scroll:false,color:false)
check(!filterDM.allows(Bullet(mode:5,text:"顶部")) && !filterDM.allows(Bullet(text:"剧透")) && filterDM.allows(Bullet(text:"弹幕")), "danmaku filters")
check(LiveLine(Wire(["user":["base":["name":"tester"]],"text":"test"]))?.username == "tester", "live danmaku author")
let receiving = try Transfer()
let sending = try Transfer()
let requestQR = try TransferRequest.parse(receiving.request.qr)
check(requestQR.receiverDeviceId == receiving.request.receiverDeviceId, "transfer key fingerprint")
check((try? TransferRequest.parse(receiving.request.qr,now:requestQR.expiresAt)) == nil, "expired transfer")
let fixture = TransferAccount(mid:99,sessData:"synthetic-fixture",csrf:"fixture",buvid3:"")
let codes = try sending.send(fixture,to:requestQR)
check(codes.count > 1 && codes.allSatisfy { !$0.contains(fixture.sessData) }, "encrypted multipart transfer")
var chunks = ChunkBuffer()
var envelope = ""
for part in codes.reversed() { if let ready = try chunks.offer(part,request:requestQR) { envelope = ready } }
let received = try receiving.open(envelope)
check(received.sessData == fixture.sessData && received.mid == 99, "RSA and AES-GCM roundtrip")
check((try? sending.open(envelope)) == nil, "wrong device")
check((try? receiving.open(envelope,now:requestQR.expiresAt)) == nil, "expired envelope")
check((try? receiving.open(String(envelope.dropLast(20)) + "AAAAAAAAAAAAAAAAAAAA")) == nil, "tampered envelope")
check((try? chunks.offer(codes[0] + "a",request:requestQR)) == nil, "conflicting chunk")
let keyData = Data(base64Encoded: requestQR.receiverPublicKey.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/"))!
let encrypted = try Passport.encrypt("sample",publicKey:Wire(["hash":"fixture","key":keyData.base64EncodedString()]))
check(Data(base64Encoded:encrypted)?.count == 256, "BiliPai password RSA SPKI format")
let shortVideo = Media(Wire(["player_args":["aid":86,"cid":43,"bvid":"BV1234567890"],"id":20]))
check(shortVideo?.aid == 86 && shortVideo?.cid == 43, "story player arguments")
check(Endpoint.getStoryFeed.url.hasPrefix("https://app.bilibili.com/"), "story host")
check(Endpoint.getSongStream.url.hasPrefix("https://www.bilibili.com/audio/"), "music host")
let visible = PrivacyFields.read(Wire(["disable_show_fans":1,"fav_video":1,"unknown":0,"coins_video":5]))
check(visible.count == 2 && visible["disable_show_fans"] == false && visible["fav_video"] == true, "inverted privacy switches")
check(PrivacyFields.changed(["disable_show_fans":true,"fav_video":true,"unknown":true],original:visible) == ["disable_show_fans":"0"], "only edited server fields")
let malicious = Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"appearance":{"tint":-100,"style":2,"SESSDATA":"ignored"},"playback":{"syncHistory":true},"danmaku":{"dmArea":100,"dmScale":1.5}}}"#.utf8)
let imported = try ConfigProfile.inspect(malicious)
check(imported.count == 2 && imported["style"] as? Int == 2 && imported["dmScale"] as? Double == 1.5, "settings whitelist and bounds")
check((try? ConfigProfile.inspect(Data("{}".utf8))) == nil, "invalid settings")
check((try? DAV(address:"http://example.org",username:"x",password:"y")) == nil, "deny plaintext backup")
check((try? DAV(address:"https://a:b@example.org",username:"x",password:"y")) == nil, "deny embedded credentials")
check((try? DAV(address:"https://example.org/dav/",username:"x",password:"y")) != nil, "valid DAV directory")
check(Endpoint.setMsgDnd.url.hasPrefix("https://api.vc.bilibili.com/link_setting/"), "chat DND routing")
check(Endpoint.createFavFolder.post && Endpoint.editFavFolder.post && Endpoint.deleteFavFolders.post, "favorite mutation routes")
check(!ConfigProfile.allowed.contains("logComments") && !ConfigProfile.allowed.contains("syncHistory"), "protect privacy choices on import")

check(CacheInventory.count(duration:0) == 1, "unknown duration requests just one initial segment")
let suggestions = Wire(["result":["tag":[["term":" <em>推荐</em> "],["value":"推荐"],["name":"测试"],["term":" ","value":"补全"]]]])
check(suggestions.suggestions == ["推荐","测试","补全"], "web suggestions strip markup and retain order")
check(Endpoint.getSearchSuggest.url == "https://s.search.bilibili.com/main/suggest", "upstream suggestion host")
check((try? DAV(address:"https://example.org/dav",username:" ",password:"pw")) == nil, "WebDAV blank username")
check((try? DAV(address:"https://example.org/dav",username:"a",password:" \t")) == nil, "WebDAV blank password")
check((try? DAV(address:"https://example.org/dav?path=.",username:"a",password:"pw")) == nil, "WebDAV query")
var filter = AicuQuery(uid:" 123 ",keyword:" 甲乙 ")
let fields = try filter.parameters(page:2)
check(fields["pn"] == "2" && fields["ps"] == "100" && fields["keyword"] == "甲乙" && fields["mode"] == "0","Aicu query")
check(AicuQuery.positive("+123") == nil && AicuQuery.positive("0") == nil && AicuQuery.positive("123q") == nil,"Aicu invalid IDs")
filter.category = .live; filter.dates = true
filter.start = Date(timeIntervalSince1970:172800); filter.end = Date(timeIntervalSince1970:0)
check((try? filter.parameters(page:1)) == nil, "reversed dates")
filter.end = filter.start
var utc = Calendar(identifier:.gregorian); utc.timeZone = TimeZone(secondsFromGMT:0)!
let timeBounds = try filter.parameters(page:1,calendar:utc)
check(timeBounds["stime"] == "172800" && timeBounds["etime"] == "259199" && timeBounds["mode"] == nil,"inclusive end of day")
let queueRequest = try Aicu.request("queue/stream",fields:["ticket":"abc&x=100+"])
check(queueRequest.url?.host == "api.aicu.cc" && queueRequest.url?.query == "ticket=abc%26x%3D100%2B","ticket encoded once")
check(queueRequest.value(forHTTPHeaderField:"Cookie") == nil && queueRequest.value(forHTTPHeaderField:"Authorization") == nil, "isolated queue request")
var sse = AicuQueue()
for line in [": heartbeat","event: position","data: first","data: second"] { _ = try sse.accept(line) }
let pos = try sse.accept("")
check(pos?.0 == "position" && pos?.1 == "first\nsecond","queue SSE split data")
_ = try sse.accept("event: ready")
let readyEvent = try sse.accept("")
check(readyEvent?.0 == "ready" && readyEvent?.1.isEmpty == true, "queue event resets")
check(AicuLimit("9999999").seconds == 86400 && AicuLimit("-1").seconds == 1, "retry bounds")
let replies = try AicuResults(Wire(["replies":[["rpid":"18446744073709551613","message":"测试","dyn":["oid":"300","type":1],"rank":1]],"cursor":["all_count":155]]),category:.replies,page:1)
check(!replies.ended && replies.rows.first?.root == "18446744073709551613" && replies.rows.first?.source == 300, "preserve decimal IDs")
let liveRows = try AicuResults(Wire(["list":[["roominfo":["roomid":"32"],"danmu":[["id":"1","text":"甲"],["id":"2","text":"乙"]]]],"cursor":["is_end":true]]),category:.live,page:1)
check(liveRows.ended && liveRows.rows.count == 2 && liveRows.rows.first?.source == 32, "Aicu live groups")
let dmRows = try AicuResults(Wire(["videodmlist":[["id":"3","oid":"123","progress":2499]]]),category:.video,page:1)
check(dmRows.rows.first?.progress == 2, "danmaku seek milliseconds")
check((try? AicuResults(Wire(["list":"invalid"]),category:.live,page:1)) == nil,"reject malformed Aicu page")
check((try? Aicu.envelope(Data("{\"code\":-419}".utf8))) == nil,"expired ticket")


let syntheticKey = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
let pushConfig = try PushConfig.parse("{\"v\":1,\"secretKey\":\"\(syntheticKey)\",\"mode\":\"fcm_relay\",\"fcmToken\":\"ignored\"}")
let exportPush = try pushConfig.transfer()
let reimportPush = try PushConfig.parse(exportPush)
check(reimportPush == pushConfig && !exportPush.contains("fcmToken"),"do not transfer device credentials")
check((try? PushConfig.parse("{\"secretKey\":\"bad\"}")) == nil,"reject short AES key")
check((try? PushConfig.parse("{\"relayUrl\":\"http://example.org/\"}",current:pushConfig)) == nil,"reject unencrypted gateway")
// Deterministic fixture built with BiliPai tools/push-test/send_push.py and byte ranges 0..<32 / 0..<12.
let referenceEnvelope = Data(#"{"v":1,"enc":"aes-256-gcm","iv":"AAECAwQFBgcICQoL","ct":"PCCgOf/U7jn5MrWxgN5IXbPmtwTAS3NeUQPHvz8NZd9uMoLe26hm9BGGRc9uMqPQQcxCoXi0zL5GtRA7/n5QBneWIsJZN57ZPniIGpb/a8oCqL0HBRdxFUEqgIAJFNQ2yDEn5lrN9F4="}"#.utf8)
let refMsg = try PushMessage(referenceEnvelope,config:pushConfig,now:1700000000)
check(refMsg.body == "来自上游" && refMsg.id == "demo" && refMsg.digest.count == 64,"upstream v1 push test vector")
check((try? PushMessage(referenceEnvelope,config:pushConfig,now:1700000601)) == nil,"deny stale push")
check((try? PushMessage(referenceEnvelope,config:.generate(),now:1700000000)) == nil,"deny unknown sender")
check((try? PushMessage(Data("{}".utf8),config:pushConfig)) == nil,"deny plaintext push")
check(PushMessage.safeURL("https://bilibili.com.evil.org/") == nil && PushMessage.safeURL("https://t.bilibili.com/123") != nil, "push domains")
let localTest = try PushMessage(PushMessage.sample(pushConfig),config:pushConfig)
check(localTest.type == "test","encrypted notification loopback")


let coreRules = PaiRules.builtins
check(coreRules.count == 5,"all upstream JSON filters compile")
let shortClip = Media(Wire(["bvid":"BV1234567890","duration":45,"title":"日常"]))!
check(coreRules.transform(shortClip) == nil,"short video filter")
let adClip = Media(Wire(["bvid":"BV1234567890","duration":125,"title":"购物广告"]))!
check(coreRules.transform(adClip) == nil,"keyword filter")
let longClip = Media(Wire(["bvid":"BV1234567890","duration":3200,"title":"震惊！  地理课"]))!
check(coreRules.transform(longClip)?.title == "[深度长片] 地理课","BPX title cleanup and badge")
check(coreRules.transform(Bullet(text:"哈哈哈哈哈")) == nil && coreRules.transform(Bullet(text:"剧透")) == nil,"danmaku cleanup")
let highlight = coreRules.transform(Bullet(text:"【同传】示例"))
check(highlight?.color == 0xFFD700 && highlight?.bold == true,"bullet emphasis")
check(PaiRules.skin(dark:false,key:"seekbarAccent") == 0xE05288,"upstream skin token")
check((try? PaiRules(#"{"id":"bad","type":"feed","name":"Bad","rules":[{"field":"title","op":"regex","value":"(a+)+","action":"hide"}]}"#)) == nil,"reject untrusted nested regex")
let goodScript = Data(#"{"id":"demo","title":"示例","modules":[{"title":"列表","functionName":"list","params":[{"name":"p","type":"page"},{"name":"limit","type":"count","defaultValue":"55"}]}]}"#.utf8)
let scriptExample = try PaiScript(source:"fixture",metadata:goodScript)
let inputExample = PaiScript.parameters(scriptExample.options[0]["params"].list,values:[:],page:3,offset:0)
check(inputExample["p"] as? Int == 3 && inputExample["limit"] as? Int == 55,"JS paging and counts")
check((try? PaiScript(source:"fixture",metadata:Data(#"{"id":"demo","title":"示例","permissions":["NETWORK"],"modules":[{"title":"示例","functionName":"a"}]}"#.utf8))) == nil,"unsupported script permission")
check(PaiScript.playable("file:///var/fake.mov") == nil && PaiScript.playable("https://127.0.0.1/a") == nil, "deny local sources")
let sampleStream = "https://example.org/video.m4v"
check(PaiScript.streams(Wire(["videoUrl":sampleStream,"streams":[["url":sampleStream],["url":"bad"]]])).count == 1,"deduplicate script streams")


let chapterSegments = Chapter.normalized([
    Wire(["from":12,"to":45,"content":"中篇"]),Wire(["from":-10,"to":15,"content":"序章"]),
    Wire(["from":21,"to":32,"content":"包含"]),Wire(["from":60,"to":130,"content":"末章"]),
    Wire(["from":49,"to":50,"content":"  "])], duration:100)
check(chapterSegments.count == 3 && chapterSegments[0].start == 0 && chapterSegments[2].end == 100,"clip, sort, discard empty or covered chapters")
check(chapterSegments[1].start == 15 && chapterSegments[1].seek == 12,"display cropped overlap but seek original start")
check(Chapter.at(14.99,in:chapterSegments)?.text == "序章" && Chapter.at(15,in:chapterSegments)?.text == "中篇","chapter boundary")
check(Chapter.at(52,in:chapterSegments) == nil && Chapter.at(100,in:chapterSegments)?.text == "末章","chapter gaps and end")
check(chapterSegments[1].fraction(30) == 0.5 && chapterSegments[1].fraction(110) == 1,"animated segment fill")
check(TwoFingerRate.target(1,axis:1,x:78,y:0,width:600,height:300) == nil,"reject perpendicular speed gesture")
check(TwoFingerRate.target(1,axis:1,x:0,y:73,width:600,height:300) == 0.75,"vertical down decreases rate")
check(TwoFingerRate.target(1,axis:2,x:118,y:0,width:1000,height:500) == 1,"proportional drag threshold")
check(TwoFingerRate.target(1,axis:2,x:120,y:0,width:1000,height:500) == 1.25,"horizontal right increases rate")
check(TwoFingerRate.target(1,axis:2,x:-9000,y:0,width:1000,height:500) == Pai.speeds.first,"speed lower bound")
check(TwoFingerRate.target(1,axis:0,x:100,y:-100,width:100,height:100) == nil,"gesture disabled")


let compressedZ = Data(base64Encoded:"AAAANQAQAAIAAAAFAAAAAXicY2BgkGMQYAABViBmrFZKzk1RslIKcQ0OUaplwCsLAM36CMU=")!
let compressedB = Data(base64Encoded:"AAAAMgAQAAMAAAAFAAAAAYsOgAAAAB4AEAAAAAAABQAAAAF7ImNtZCI6IlRFU1QifQM=")!
let liveEvents = try LivePacket.decode(compressedZ + compressedB)
check(liveEvents.count == 3 && liveEvents.allSatisfy{ $0.op == 5 && String(decoding:$0.body,as:UTF8.self) == "{\"cmd\":\"TEST\"}" },"Brotli and Zlib nested frames")
check((try? LivePacket.decode(compressedZ.dropLast())) == nil,"short live frame")
var damaged = compressedZ
damaged[damaged.endIndex-1] ^= 1
check((try? LivePacket.decode(damaged)) == nil,"Adler-32 on damaged deflate")
check((try? LivePacket.decode(Data(repeating:0,count:16))) == nil,"reject zero length packet")
let availableHosts = LivePacket.servers([Wire(["host":"wrong.example.org","wss_port":443]),Wire(["host":"live.bilibili.com","wss_port":443]),Wire(["host":"live.bilibili.com","wss_port":443])])
check(availableHosts.count == 1 && availableHosts.first?.absoluteString == "wss://live.bilibili.com:443/sub","SSO token sent only to a live host")
let liveData = try Wire(data:Data(#"{"cmd":"DANMU_MSG:4","info":[[0,1,25,16777215,4000],"弹幕测试",[15,"用户",0,0,0,9000],[4,"勋章"],[6]]}"#.utf8))
let liveComment = LiveLine(message:liveData)!
let liveFilter = BulletFilter("",top:false,bottom:false,scroll:false,color:false)
check(liveComment.uid == 15 && liveComment.rank == 9000 && liveComment.medal == "勋章", "live message fields")
check(!liveComment.allows(owner:0,words:liveFilter,blocked:[],minLevel:0,formal:true),"formal-only live chat")
check(!liveComment.allows(owner:0,words:liveFilter,blocked:[],minLevel:8,formal:false),"live rank filter")
check(liveComment.allows(owner:15,words:liveFilter,blocked:[15],minLevel:8,formal:true),"own message exemption")
let scFixture = Wire(["cmd":"SUPER_CHAT_MESSAGE","data":["id":1,"message":"置顶","end_time":99]])
check(LiveLine(message:scFixture,now:100) == nil && LiveLine(message:scFixture,now:80)?.id == "sc-1","paid message expiry")

check(!ConfigProfile.allowed.contains("privacyLock") && !ConfigProfile.allowed.contains("aicuConsent"),"never overwrite local device consent from a backup")
check(!ConfigProfile.allowed.contains("apnsOptIn") && !ConfigProfile.allowed.contains("activeRules"),"imports cannot grant push or plugin permissions")

let chunk = try ChunkRange.parse("bytes 120-149/150",offset:120,bytes:30)
check(chunk.last == 149 && chunk.total == 150,"valid resumed CDN range")
check((try? ChunkRange.parse("bytes 0-29/150",offset:120,bytes:30)) == nil,"refuse partial restart at wrong offset")
check((try? ChunkRange.parse("bytes 120-150/150",offset:120,bytes:31)) == nil,"past last byte")
check((try? ChunkRange.parse("bytes 120-149/150",offset:120,bytes:25)) == nil,"truncated transfer")
check((try? ChunkRange.parse("bytes 0-9223372036854775807/25",offset:0,bytes:1)) == nil,"hostile bounds")
let assetIdentity = CacheIdentity(path:"/track.m4s",entity:"\"v1\"",length:128)
let exampleTrack = URL(string:"https://example.org/track.m4s?expires=123")!
check(assetIdentity.resume(exampleTrack,bytes:12) && !assetIdentity.resume(exampleTrack,bytes:256),"resume within source length")
check(!CacheIdentity(path:"/track.m4s",entity:"",length:128).resume(exampleTrack,bytes:12),"unverified partial bytes restart")
let batch = CacheJob.candidates(longClip,parts:[Part(id:2,title:"A",duration:32),Part(id:3,title:"B",duration:42),Part(id:2,title:"C",duration:85)])
check(batch.map(\.cid) == [2,3],"batch cache deduplicates parts")
let pendingCache = batch.map { CacheJob(item:$0,owner:8,quality:64) }
check(CacheJob.next(pendingCache,owner:8,running:[batch[0].key]).first?.item.cid == 3,"queue slot selection")
check(CacheJob.next(pendingCache,owner:0,running:[]).isEmpty,"do not resume under another identity")


let mirrors = try Streams(Wire(["dash":["video":[
    ["id":64,"baseUrl":"http://a.example.org/v","backup_url":["https://a.example.org/v","file:///tmp/test","https://b.example.org/v","https://c.example.org/v","https://d.example.org/v"]]],
    "audio":[["id":30216,"baseUrl":"file:///audio","backupUrl":["//a.example.org/audio","https://b.example.org/audio"]]]]]))
check(mirrors.select(64).urls.compactMap(\.host) == ["a.example.org","b.example.org","c.example.org"], "distinct HTTPS tracks capped at three")
check(mirrors.audioURLs.count == 2 && mirrors.audio?.scheme == "https","backups include usable audio when primary is invalid")
check(Streams.Track(Wire(["url":"https://login@example.org/v","backup_url":["file:///v"]])) == nil,"reject credential and file URLs")


check(CacheInventory.count(duration:360) == 1 && CacheInventory.count(duration:361) == 2 && CacheInventory.count(duration:Int.max) == 240,"six-minute segments with a 24 hour upper bound")
let offlineRows = [Subtitle(start:0,end:3,text:"测试"),Subtitle(start:3,end:1,text:"bad"),Subtitle(start:-1,end:3,text:"bad")]
check(CacheInventory.filter(offlineRows) == [offlineRows[0]],"filter malformed offline captions")
let offlineAsset = try JSONDecoder().decode([Subtitle].self,from:JSONEncoder().encode(offlineRows))
check(offlineAsset == offlineRows,"offline cue roundtrip")
let chaptersToCache = CacheJob.candidates(longClip,parts:[Part(id:4,title:"P11  附录",duration:100),Part(id:11,title:"P2  引言",duration:10)])
check(OfflineParts.group(chaptersToCache[0],all:chaptersToCache).map(\.id) == [11,4],"offline picker keeps episode ordering")
// 0.8.44 · OfflineEpisodeQueuePolicy and AudioLibraryPolicy
do {
    func stored(_ cid:Int,_ title:String,_ date:Double? = nil,dual:Bool = false) -> SavedVideo {
        var item = longClip
        item.cid = cid
        item.title = title
        return SavedVideo(item:item,separateAudio:dual,bytes:64,createdAt:date)
    }
    let first = stored(80,"课程 · 第1讲",3)
    let second = stored(16,"课程 · EP 2",1,dual:true)
    let third = stored(51,"课程 · p3 示例")
    let fourth = stored(7,"第4集 · 选段")
    let newer = stored(8,"EP 5",15)
    let older = stored(8,"P12 旧版本",5)
    let unknown = stored(42,"片尾",1)
    let sameDate = stored(31,"花絮",1)
    let later = stored(6,"幕后",3)
    var other = longClip
    other.cid = 1
    other.bv = "BV1111111111"
    var pgc = first.item
    pgc.episode = 13
    let episode = SavedVideo(item:pgc,separateAudio:false,bytes:1)
    let rows = [fourth,third,older,later,second,unknown,first,newer,sameDate,episode,
                SavedVideo(item:other,separateAudio:false,bytes:2),stored(0,"P0 无效")]
    let all = OfflineParts.queue(first.item,stored:rows) { _ in true }
    check(all.map(\.cid) == [80,16,51,7,8,31,42,6],"same BV, mixed legacy labels, creation date then CID")
    check(all.first(where:{ $0.cid == newer.item.cid })?.title == newer.item.title,"latest duplicate beats stale label")
    check(OfflineParts.parts(all).first?.title == "第1讲","offline picker renders the leaf")
    check(OfflineParts.queue(pgc,stored:rows) { _ in true }.map(\.key) == [pgc.key],"PGC is not grouped with UGC sharing its BV and CID")
    check(OfflineParts.queue(first.item,stored:rows) { $0.id != first.id }.isEmpty,"removed or broken current stops the queue")
    check(OfflineParts.queue(first.item,stored:[second,third]) { _ in true }.isEmpty,"no implicit switch to the first survivor")
    let checked = OfflineParts.queue(first.item,stored:rows) { !$0.separateAudio }
    check(checked.prefix(2).map(\.cid) == [80,51],"skip unusable dual-track entries on rescan")
    func next(_ mode:CompletionChoice,_ current:Int,automatic:Bool = true) -> CompletionChoice.Action {
        mode.next(current:current,parts:checked.map(\.cid),index:nil,count:0,autoParts:automatic,autoList:false)
    }
    check(next(.automatic,80) == .part(51) && next(.automatic,80,automatic:false) == .stop,"automatic parts obey user preference")
    check(next(.ordered,80,automatic:false) == .part(51) && next(.ordered,6) == .stop,"ordered playback stops at the tail")
    check(next(.loop,6) == .part(80) && next(.repeatOne,80) == .repeatCurrent && next(.stop,80) == .stop,"loop, repeat and stop survive a cache refresh")
    check(DownloadList.episodeIndex("P123abc") == Int.max && DownloadList.episodeIndex("movie2") == Int.max,"legacy labels require number boundaries")
    func handoff(_ item:Media,_ seconds:Double) -> Int {
        OfflineParts.listenPosition(from:first.item,to:item,seconds:seconds,duration:100)
    }
    check(handoff(first.item,18.85) == 18 && handoff(first.item,99.8) == 99,"exact current part wins even near the end")
    check(handoff(second.item,18) == 0 && handoff(other,18) == 0,"no progress leakage across CID or BV")
    check(handoff(first.item,0) == 0 && handoff(first.item,100) == 0,"an explicit zero or end never triggers history lookup")
    check(handoff(first.item,.infinity) == 0 && handoff(first.item,.nan) == 0 && handoff(first.item,-1) == 0,"invalid handoff clocks fall back to zero")
}
let legacyQueue = try JSONDecoder().decode(CacheJob.self,from:JSONEncoder().encode(pendingCache[0]))
check(legacyQueue.resources == nil && legacyQueue.id == pendingCache[0].id,"queue without optional assets remains readable")
// 0.4.63 · automatic retry, progress gate and offline failure classification.
check(DownloadRetry.delay(attempts:0) == 30 && DownloadRetry.delay(attempts:1) == 60 && DownloadRetry.delay(attempts:2) == nil,"two automatic retries, then a manual one")
let firstRetry = DownloadRetry.schedule(attempts:0,now:1_000)
check(firstRetry?.attempts == 1 && firstRetry?.notBefore == 1_030,"first automatic retry waits thirty seconds")
check(DownloadRetry.schedule(attempts:2,now:1_000) == nil,"no third automatic retry")
check(!DownloadRetry.ready(notBefore:1_030,now:1_029) && DownloadRetry.ready(notBefore:1_030,now:1_030),"a waiting retry starts at its deadline")
check(DownloadRetry.retryable(status:503) && DownloadRetry.retryable(status:429) && DownloadRetry.retryable(status:408) && !DownloadRetry.retryable(status:404),"transient status codes are retried")
check(DownloadRetry.retryable(URLError(.timedOut)) && !DownloadRetry.retryable(URLError(.cancelled)),"only transient transport errors are retried")
check(!DownloadRetry.retryable(Failure("视频编号无效")) && DownloadRetry.retryable(Failure("轨道未通过检查，重试将重建文件",DownloadRetry.transient)),"an explicitly transient failure is retried")
var waitingCache = pendingCache[0]
waitingCache.notBefore = 1_030
check(CacheJob.next([waitingCache],owner:8,running:[],now:1_029).isEmpty,"a waiting retry is not started early")
check(CacheJob.next([waitingCache],owner:8,running:[],now:1_030).count == 1,"a due retry is started")
var gate = ProgressGate()
check(gate.emit(0,total:100,now:10)?.downloaded == 0,"the first progress update passes")
check(gate.emit(0,total:100,now:10) == nil,"a repeated progress update is dropped")
check(gate.emit(40,total:100,now:10.05) == nil,"progress is throttled inside the interval")
check(gate.emit(100,total:100,now:10.06)?.downloaded == 100,"completion always passes")
check(gate.emit(60,total:100,now:11) == nil,"progress never moves backwards")
check(gate.emit(60,total:120,now:12)?.total == 120,"a changed total passes")
check(OfflinePlaybackFailure.classify(nil) == .other && OfflinePlaybackFailure.classify(nil).canRetry,"an unknown local failure may be retried")
check(OfflinePlaybackFailure.classify(NSError(domain:NSCocoaErrorDomain,code:NSFileNoSuchFileError)) == .missing,"a missing local file asks for a new download")
check(!OfflinePlaybackFailure.classify(NSError(domain:NSCocoaErrorDomain,code:NSFileReadNoPermissionError)).canRetry,"an unreadable local file is not retried")
check(OfflinePlaybackFailure.classify(NSError(domain:AVFoundationErrorDomain,code:AVError.Code.fileFormatNotRecognized.rawValue)) == .corrupt,"an unsupported container asks for a new download")
check(OfflinePlaybackFailure.classify(NSError(domain:AVFoundationErrorDomain,code:AVError.Code.decodeFailed.rawValue)) == .decode,"a decoder failure may be retried")
// 0.4.64 · download list query policy: filters, sort orders, groups and resume pick.
let a1 = DownloadListRow(id:"a1",title:"教程 第一集",bvid:"BVAAAA11111",cid:1,duration:600,createdAt:300,status:.completed,fileSize:5_000_000)
let a2 = DownloadListRow(id:"a2",title:"教程 第二集",bvid:"BVAAAA11111",cid:2,duration:300,createdAt:200,status:.downloading,fileSize:1_000_000)
let b1 = DownloadListRow(id:"b1",title:"Zeta 音频",bvid:"BVBBBB22222",cid:3,isAudioOnly:true,duration:60,createdAt:100,status:.completed)
let c1 = DownloadListRow(id:"c1",title:"Alpha",createdAt:50)
let c2 = DownloadListRow(id:"c2",title:"Beta",createdAt:40)
let listRows = [a1,a2,b1]
check(DownloadListFilterMode.allCases.count == 5 && DownloadListSortOrder.allCases.count == 6,"five filters and six sort orders")
check(DownloadListSortOrder.allCases.map(\.storageKey) == ["recent_first","oldest_first","size_desc","duration_desc","title_asc","status_first"],"sort keys match upstream")
check(DownloadListSortOrder.fromStorageKey("size_desc") == .sizeDesc && DownloadListSortOrder.fromStorageKey("nope") == .recentFirst && DownloadListSortOrder.fromStorageKey(nil) == .recentFirst,"unknown sort key falls back")
check(DownloadList.statusRank(.downloading) == 0 && DownloadList.statusRank(.merging) == 0 && DownloadList.statusRank(.queued) == 1 && DownloadList.statusRank(.paused) == 2 && DownloadList.statusRank(.failed) == 3 && DownloadList.statusRank(.completed) == 4,"status rank")
check(DownloadList.sortSizeBytes(a1) == 5_000_000 && DownloadList.sortSizeBytes(DownloadListRow(id:"x",title:"x",downloadedSize:30,assetBytes:50)) == 50,"size falls back to the larger of downloaded and assets")
check(DownloadList.filterAndSort(listRows,query:"",order:.recentFirst).map(\.id) == ["a1","a2","b1"],"recent first")
check(DownloadList.filterAndSort(listRows,query:"",order:.oldestFirst).map(\.id) == ["b1","a2","a1"],"oldest first")
check(DownloadList.filterAndSort(listRows,query:"",order:.sizeDesc).map(\.id) == ["a1","a2","b1"],"largest file first")
check(DownloadList.filterAndSort(listRows,query:"",order:.durationDesc).map(\.id) == ["a1","a2","b1"],"longest duration first")
check(DownloadList.filterAndSort(listRows,query:"",order:.statusFirst).map(\.id) == ["a2","a1","b1"],"downloading first")
check(DownloadList.filterAndSort([c2,c1],query:"",order:.titleAsc).map(\.id) == ["c1","c2"],"title order")
check(DownloadList.filterAndSort(listRows,query:"教程",order:.recentFirst).map(\.id) == ["a1","a2"],"query matches the title")
check(DownloadList.filterAndSort(listRows,query:"教程 第二",order:.recentFirst).map(\.id) == ["a2"],"every token must match")
check(DownloadList.filterAndSort(listRows,query:"bvaaaa11111",order:.recentFirst).map(\.id) == ["a1","a2"],"query matches the BV id in any case")
check(DownloadList.filterAndSort(listRows,query:"音频",order:.recentFirst).map(\.id) == ["b1"],"audio only rows match the audio keyword")
check(PinyinMatch.matches("测试视频","ceshi") && PinyinMatch.matches("测试视频","cs"),"full pinyin and initials")
check(DownloadList.groupBucketKey(a1) == "bvid:BVAAAA11111" && DownloadList.groupBucketKey(b1) == "bvid:BVBBBB22222:audio","bucket key falls back to the BV id and marks audio")
check(DownloadList.groupBucketKey(DownloadListRow(id:"g",title:"g",groupKey:"ugc:7")) == "ugc:7","an explicit group key wins")
let listEntries = DownloadList.buildEntries(listRows,groupMultiPart:true)
check(listEntries.count == 2 && listEntries.first?.key == "group_bvid:BVAAAA11111" && listEntries.first?.rows.count == 2,"two parts collapse into one group")
check(listEntries.first?.badge == "分P" && listEntries.last?.key == "b1","a single part stays a card")
let p2 = DownloadListRow(id:"p2",title:"课程 · P3 尾声",episodeLabel:"P3 尾声",bvid:"BVCCCC33333",cid:9,createdAt:10,episodeSortIndex:3)
let p1 = DownloadListRow(id:"p1",title:"课程 · P1 开头",episodeLabel:"P1 开头",bvid:"BVCCCC33333",cid:8,createdAt:20,episodeSortIndex:1)
let ordered = DownloadList.buildEntries([p2,p1],groupMultiPart:true)
check(ordered.first?.rows.map(\.id) == ["p1","p2"],"parts are ordered by episode")
check(DownloadList.multiPartTitle([p2,p1]) == "课程","group title drops the part suffix")
let courseRows = [p1,p2].map { row in
    DownloadListRow(id:row.id + "c",title:row.title,episodeLabel:row.episodeLabel,bvid:row.bvid,cid:row.cid,isCourse:true)
}
check(DownloadList.buildEntries(courseRows,groupMultiPart:true).first?.badge == "课程","course badge")
check(DownloadList.buildEntries(listRows,groupMultiPart:false).count == 3,"grouping can be turned off")
check(DownloadList.filterEntries(listEntries,mode:.completed,allRows:listRows).count == 2,"completed keeps the group and the finished file")
check(DownloadList.filterEntries(listEntries,mode:.inProgress,allRows:listRows).count == 1,"in progress keeps only the active group")
check(DownloadList.filterEntries(listEntries,mode:.audioOnly,allRows:listRows).map(\.key) == ["b1"],"audio only filter")
check(DownloadList.filterEntries([.single(DownloadListRow(id:"m",title:"m",episodeCount:9))],mode:.groups,allRows:[]).count == 1,"multi episode rows appear in the group filter")
check(DownloadList.allToggle(visible:["x","y"],selected:["x"]) == ["x","y"] && DownloadList.allToggle(visible:["x","y"],selected:["x","y"]).isEmpty,"select all toggles visible rows")
check(DownloadList.allToggle(visible:[],selected:["x"]) == ["x"],"empty visible set keeps the selection")
let resumeOld = DownloadListRow(id:"r1",title:"r1",createdAt:1,position:8_000,playedAt:9)
let resumeNew = DownloadListRow(id:"r2",title:"r2",createdAt:2,position:10_000,playedAt:5)
check(DownloadList.mostRecentResume([resumeOld,resumeNew]) { _ in true }?.id == "r1","resume pick prefers the latest playback")
check(DownloadList.mostRecentResume([resumeOld,resumeNew]) { _ in false } == nil,"resume pick respects playability")
check(DownloadList.mostRecentResume([DownloadListRow(id:"r3",title:"r3",position:5_000)]) { _ in true } == nil,"resume pick needs a real position")
check(DownloadList.episodeIndex("P12 标题") == 12 && DownloadList.episodeIndex("第3集") == 3 && DownloadList.episodeIndex("EP7") == 7 && DownloadList.episodeIndex("无编号") == Int.max,"episode index parsing")
check(DownloadList.episodeIndex(nil,title:"P4 附录") == 4 && DownloadList.episodeIndex(nil,title:"标题 · P4 附录") == Int.max,"episode index falls back to the title only when the label starts with P")
let queuedRow = DownloadListRow(job:pendingCache[0])
check(queuedRow.status == .queued && queuedRow.episodeLabel == "A" && queuedRow.bvid == batch[0].bv,"job adapter keeps the part label and status")
// 0.4.65 · video note editor state, visibility, share text, messages and AI draft.
let emptyNote = VideoNoteDocument(title:"t",blocks:[.text(VideoNoteText(text:" "))])
let textNote = VideoNoteDocument(title:"t",blocks:[.text(VideoNoteText(text:"重点")),.text(VideoNoteText(text:""))])
let stampNote = VideoNoteDocument(title:"t",blocks:[.stamp(VideoNoteStamp(seconds:5,cid:1,index:1,cidCount:1,label:"00:05"))])
check(!VideoNoteEditor.hasBody(emptyNote) && VideoNoteEditor.hasBody(textNote) && VideoNoteEditor.hasBody(stampNote),"body needs text or a timestamp")
check(VideoNoteEditor.hasUnsavedDraft(editor:textNote,saved:nil) && !VideoNoteEditor.hasUnsavedDraft(editor:textNote,saved:textNote) && !VideoNoteEditor.hasUnsavedDraft(editor:emptyNote,saved:nil),"a draft is content that differs from the saved note")
check(VideoNoteEditor.primaryActionLabel(editor:emptyNote,saved:nil) == "新建" && VideoNoteEditor.primaryActionLabel(editor:textNote,saved:textNote) == "编辑" && VideoNoteEditor.primaryActionLabel(editor:textNote,saved:stampNote) == "继续编辑","primary action label")
let titled = VideoNoteEditor.editableDocument(editor:VideoNoteDocument(title:" ",blocks:[.text(VideoNoteText(text:"草稿"))]),saved:nil,defaultTitle:"默认标题")
check(titled.title == "默认标题" && titled.blocks.count == 1,"a blank draft title falls back to the video title")
check(VideoNoteEditor.editableDocument(editor:emptyNote,saved:stampNote,defaultTitle:"默认").blocks == stampNote.blocks,"an empty draft keeps the saved note")
let freshNote = VideoNoteEditor.editableDocument(editor:emptyNote,saved:nil,defaultTitle:"默认")
check(freshNote.title == "默认" && freshNote.blocks.count == 1,"a new note starts with one empty paragraph")
check(VideoNoteEditor.shouldLoad(enabled:true,aid:5) && !VideoNoteEditor.shouldLoad(enabled:true,aid:0) && !VideoNoteEditor.shouldLoad(enabled:false,aid:5),"load only for an enabled video with an aid")
check(VideoNoteEditor.shouldShowCard(enabled:true) && !VideoNoteEditor.shouldShowCard(enabled:false),"the card follows the switch")
check(VideoNoteEditor.shouldShowBody(defaultCollapsed:false,userExpanded:false) && !VideoNoteEditor.shouldShowBody(defaultCollapsed:true,userExpanded:false) && VideoNoteEditor.shouldShowBody(defaultCollapsed:true,userExpanded:true),"a collapsed body needs an explicit expand")
let sharedNote = VideoNoteEditor.shareText(videoTitle:"视频标题",bvid:"BV1xx411c7mD",document:textNote)
check(sharedNote.hasPrefix("t\n") && sharedNote.contains("重点") && sharedNote.contains("来自视频：视频标题") && sharedNote.hasSuffix("https://www.bilibili.com/video/BV1xx411c7mD"),"share text ends with the video link")
check(!sharedNote.contains("AI 整理草稿") && VideoNoteEditor.shareText(videoTitle:"视频标题",bvid:"BV1xx411c7mD",document:textNote,isDraft:true).contains("AI 整理草稿，分享前还可以继续改。"),"a draft share carries the draft header")
check(VideoNoteEditor.shareText(videoTitle:"视频标题",bvid:"BV1",document:VideoNoteDocument(title:" ",blocks:[.text(VideoNoteText(text:"正文"))])).hasPrefix("视频标题"),"a blank note title falls back to the video title")
check(VideoNoteEditor.emptyMessage(isLoggedIn:true,forbid:true) == "该视频暂不支持笔记。","forbidden entrance message")
check(VideoNoteEditor.emptyMessage(isLoggedIn:false,forbid:false) == "登录后可以把这条视频的重点留成笔记。","login prompt message")
check(VideoNoteEditor.emptyMessage(isLoggedIn:true,forbid:false) == "还没有笔记，可以边看边记下时间点。","empty note hint")
check(VideoNoteEditor.saveFeedback(fromSummary:true) == "AI 草稿已保存为视频笔记。" && VideoNoteEditor.saveFeedback(fromSummary:false) == "笔记已保存。","save feedback")
check(VideoNoteEditor.conflictMessage(hasExisting:true).contains("追加") && VideoNoteEditor.conflictMessage(hasExisting:false).contains("确认后再保存"),"conflict messages")
let noteOutline = [VideoNoteOutline(seconds:30,title:"开场",parts:[VideoNoteOutlinePart(seconds:45,content:"要点一")])]
let aiDraft = VideoNoteEditor.draft(title:"AI 视频",summary:" 总结内容 ",outline:noteOutline,cid:9,pageIndex:2,cidCount:3,existing:nil)
check(aiDraft.title == "AI 视频" && aiDraft.blocks.count == 7,"draft has the heading, summary, two stamps, two texts and a spacer")
check(aiDraft.blocks.first == .text(VideoNoteText(text:"AI 总结\n",bold:true)),"draft starts with the bold heading")
let draftStamps = aiDraft.blocks.compactMap { block -> VideoNoteStamp? in
    if case .stamp(let row) = block { return row }
    return nil
}
check(draftStamps.map(\.label) == ["00:30","00:45"] && draftStamps.allSatisfy { $0.cid == 9 && $0.index == 2 && $0.cidCount == 3 },"draft stamps carry the page and cid")
let appendedDraft = VideoNoteEditor.draft(title:"AI 视频",summary:"",outline:[],cid:1,pageIndex:1,cidCount:1,existing:textNote)
check(appendedDraft.blocks.count == textNote.blocks.count + 3 && appendedDraft.title == "t","an existing note keeps its blocks and gets the draft appended")
let encodedDraft = VideoNoteCodec.encode(aiDraft)
let draftTagRows = (try? JSONSerialization.jsonObject(with:Data(encodedDraft.tags.utf8))) as? [Any]
check((draftTagRows?.count ?? 0) == 2 && encodedDraft.contentLength > 0,"only timestamps become tags")
check(VideoNoteCodec.decode(title:aiDraft.title,content:encodedDraft.content).blocks.count == 7,"the draft roundtrips through the codec")
// 0.4.66 · the AI draft opens in the note editor and merges into the saved note.
check(appendedDraft.blocks.first == textNote.blocks.first,"an appended draft keeps the existing blocks first")
check(appendedDraft.blocks.contains { block in
    if case .text(let row) = block { return row.highlight && row.bold }
    return false
},"the appended draft marks itself with a highlighted banner")
check(VideoNoteEditor.draft(title:" ",summary:"",outline:[],cid:0,pageIndex:0,cidCount:0,existing:nil).title == "视频笔记","a blank title falls back to 视频笔记")
// 0.4.68 · public video note list, paging and link hygiene.
let publicRowA:[String:Any] = ["cvid":11,"title":"要点","summary":"摘要","pubtime":"2026-01-02",
    "web_url":"https://www.bilibili.com/video/BV1/note/11","likes":3,"has_like":true,
    "author":["mid":5,"name":"UP","face":"https://i0.hdslb.com/x.jpg"] as [String:Any]]
let publicRowB:[String:Any] = ["cvid":12,"title":"无作者"]
let publicWire = Wire(["data":["list":[publicRowA,publicRowB],
    "page":["total":12,"size":10,"num":1] as [String:Any],
    "show_public_note":true,"message":""] as [String:Any]])
let publicList = VideoNotePublic.list(publicWire)
check(publicList.notes.count == 2 && publicList.notes.first?.cvid == 11 && publicList.notes.first?.likes == 3 && publicList.notes.first?.hasLike == true,"public notes keep id, likes and like state")
check(publicList.notes.first?.author?.name == "UP" && publicList.notes.first?.author?.mid == 5,"public notes carry the author")
check(publicList.notes.last?.author == nil,"a note without an author object has none")
check(publicList.page.total == 12 && publicList.page.size == 10 && publicList.showPublic,"page totals and the public switch are parsed")
check(VideoNotePublic.nextPage(loaded:0) == 1 && VideoNotePublic.nextPage(loaded:10) == 2 && VideoNotePublic.nextPage(loaded:25) == 3,"next page follows the loaded count")
check(!VideoNotePublic.ended(loaded:10,total:12) && VideoNotePublic.ended(loaded:12,total:12),"loading ends at the total")
check(VideoNotePublic.ended(loaded:10,total:12,received:0) && !VideoNotePublic.ended(loaded:10,total:12,received:10),"an empty page also ends the list")
check(VideoNotePublic.safeWebURL("https://www.bilibili.com/x") != nil && VideoNotePublic.safeWebURL("http://a.example.org/x") != nil,"http and https note links are accepted")
check(VideoNotePublic.safeWebURL("javascript:alert(1)") == nil && VideoNotePublic.safeWebURL("") == nil && VideoNotePublic.safeWebURL("https://") == nil,"other or empty note links are rejected")
// 0.4.69 · A/B loop points: 500 ms minimum span, swap and clamp rules.
private func checkChapterBarAndCaptions(_ chapters:[Chapter]) throws {
    check(ChapterBar.current(at:15,chapters:chapters)?.seek == 12 &&
          ChapterBar.current(at:52,chapters:chapters) == nil &&
          ChapterBar.current(at:110,chapters:chapters) == nil,"chapter button respects cropped overlap, gaps and final boundary")
    for choice in [1,2] {
        check(ChapterBar.buttonWidth(width:320,choice:choice,hasChapters:true,large:false) == 40 &&
              ChapterBar.buttonWidth(width:844,choice:choice,hasChapters:true,large:false) == 156 &&
              ChapterBar.buttonWidth(width:844,choice:choice,hasChapters:true,large:true) == 40,
              "chapter title collapses to a labeled icon on narrow screens and large accessibility sizes")
    }
    check(ChapterBar.buttonWidth(width:720,choice:0,hasChapters:true,large:false) == 0 &&
          ChapterBar.buttonWidth(width:520,choice:2,hasChapters:false,large:false) == 0 &&
          ChapterBar.buttonWidth(width:.nan,choice:1,hasChapters:true,large:false) == 0,
          "no phantom chapter slot when hidden, unavailable or in a transient rotated frame")
    let points = AbLoop(aMs:25_000,bMs:75_000)
    let track = LoopTrack(points,duration:100)
    check(track.a == 0.25 && track.b == 0.75 && track.span == (0.25...0.75),"AB timeline endpoints and span")
    let lone = LoopTrack(AbLoop(aMs:5_000),duration:10)
    check(lone.a == 0.5 && lone.b == nil && lone.span == nil && LoopTrack.voice(AbLoop()).isEmpty,
          "single A shows a tick without a fabricated loop span")
    let slide = LoopTrack.filmstrip(points,duration:100,target:25,step:2,unit:60,width:300)
    check(slide.a == 0.5 && slide.b == nil && slide.span == (0.5...1),"filmstrip clips the interval without inventing a visible B")
    let middle = LoopTrack.filmstrip(points,duration:100,target:50,step:2,unit:60,width:300)
    check(middle.a == nil && middle.b == nil && middle.span == (0.0...1),"entire strip between loop endpoints")
    check(LoopTrack(points,duration:.infinity).a == nil && LoopTrack(points,duration:0).span == nil &&
          LoopTrack.filmstrip(points,duration:100,target:.nan,step:2,unit:60,width:300).span == nil,
          "unresolved duration and invalid scrub target cannot trap or draw stale marks")
    check(FullscreenMenu.read("speed,volume|bottom|more")?.order.contains(.loop) == true,
          "AB control added even to existing customized menus")
    typealias Palette = CaptionPalette
    check(Palette.parse("#fb7299") == 0xFB7299 && Palette.parse("80DEEA") == 0x80DEEA &&
          Palette.hex(0x42) == "#000042","opaque hex colors round trip without losing leading zeros")
    for malformed in ["", "#123", "#01234567", "red", "00 000", "##aabbcc", "ABCDEF\n", "+12abc", "0x1234", "９９９９９９"] {
        check(Palette.parse(malformed) == nil,"reject malformed caption colors")
    }
    let old = Palette(text:"",stroke:"",yellow:true)
    let pink = Palette(text:"#fb7299",stroke:"#80deea",yellow:true)
    check(old.foreground == 0xFFFF00 && old.highlight == 0xFFFFFF && old.outline == 0 &&
          pink.foreground == 0xFB7299 && pink.outline == 0x80DEEA && pink.highlight == 0xFFFF00,
          "honor legacy yellow only until explicit palette chosen")
    check(Palette.strokePercent(2,size:20) == -10 && Palette.strokePercent(7,size:25) == -20 &&
          Palette.strokePercent(.nan,size:18) == 0 && Palette.strokePercent(2,size:0) == 0,
          "real glyph outline width respects scale and preserves fill")
    let phrase = Subtitle(start:0,end:2,text:"你🎬你",words:[.init(text:"你",start:0,end:1),.init(text:"你",start:1,end:2)])
    check(Palette.activeWord(phrase,at:1) == NSRange(location:3,length:1) && Palette.activeWord(phrase,at:2) == nil,
          "Karaoke uses UTF16 ranges after emoji and repeated words")
    let legacy = Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"subtitles":{"captionYellow":true}}}"#.utf8)
    let migrated = try ConfigProfile.inspect(legacy)
    check(migrated[Palette.textKey] as? String == "#FFFF00" && migrated[Palette.strokeKey] as? String == "#000000",
          "an older yellow profile overrides newer custom colors on import")
    let suite = "bilipai.palette." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName:suite) else { throw Failure("无法创建字幕偏好测试") }
    defer { defaults.removePersistentDomain(forName:suite) }
    defaults.set("#FB7299",forKey:Palette.textKey)
    defaults.set("00bbaa",forKey:Palette.strokeKey)
    defaults.set(2,forKey:"chapterPosition")
    let saved = try ConfigProfile.inspect(ConfigProfile.make(defaults))
    check(saved[Palette.textKey] as? String == "#FB7299" && saved[Palette.strokeKey] as? String == "#00BBAA" &&
          saved["chapterPosition"] as? Int == 2,"palette and chapter placement exported through the normal profile path")
    defaults.set(123456,forKey:Palette.textKey)
    defaults.set("#FF",forKey:Palette.strokeKey)
    let bad = try ConfigProfile.inspect(ConfigProfile.make(defaults))
    check(bad[Palette.textKey] == nil && bad[Palette.strokeKey] == nil,"reject non-string and truncated colors on import")
}
try checkChapterBarAndCaptions(chapterSegments)

check(!AbLoop().isActive && !AbLoop().hasAnyPoint,"an empty AB loop is inactive")
let pointA = AbLoopPolicy.setA(AbLoop(),positionMs:12_000,durationMs:100_000)
check(pointA.aMs == 12_000 && pointA.bMs == nil && pointA.hasAnyPoint && !pointA.isActive,"A alone is not active")
let spanLoop = AbLoopPolicy.setB(pointA,positionMs:30_000,durationMs:100_000)
check(spanLoop.aMs == 12_000 && spanLoop.bMs == 30_000 && spanLoop.isActive,"B after A activates the loop")
check(spanLoop.shouldLoopBack(30_000) && !spanLoop.shouldLoopBack(29_999),"the loop fires at B")
check(AbLoopPolicy.setB(AbLoop(aMs:12_000,bMs:nil),positionMs:5_000,durationMs:100_000) == AbLoop(aMs:5_000,bMs:12_000),"an earlier B becomes the new A")
check(AbLoopPolicy.setB(AbLoop(aMs:12_000,bMs:nil),positionMs:12_400,durationMs:100_000) == AbLoop(aMs:12_000,bMs:nil),"a span under 500 ms is rejected")
check(AbLoopPolicy.setA(AbLoop(aMs:1_000,bMs:9_000),positionMs:8_800,durationMs:100_000) == AbLoop(aMs:8_800,bMs:nil),"moving A too close drops B")
check(AbLoopPolicy.clamp(120_000,durationMs:100_000) == 100_000 && AbLoopPolicy.clamp(-5,durationMs:0) == 0,"points are clamped to the media")
check(AbLoopPolicy.summary(AbLoop(aMs:65_000,bMs:125_000)) == "01:05 - 02:05","summary shows both points")
check(AbLoopPolicy.summary(AbLoop(aMs:65_000)) == "已设 A 01:05" && AbLoopPolicy.summary(AbLoop()) == "未开启","summary covers one point and none")
let loopFractions = AbLoopPolicy.progress(AbLoop(aMs:25_000,bMs:75_000),durationMs:100_000)
check(loopFractions.start == 0.25 && loopFractions.end == 0.75 && AbLoopPolicy.progress(AbLoop(),durationMs:0).start == nil,"progress fractions follow the media length")
// 0.4.70 · danmaku block rules: split, match, partition and import.
check(DanmakuRules.split("a,b，c") == ["a","b","c"],"commas split plain rules")
check(DanmakuRules.split("re:^a{1,3}$,b") == ["re:^a{1,3}$","b"],"a brace regex keeps its commas")
check(DanmakuRules.split("/a,b/,c") == ["/a,b/","c"],"an inline slash regex keeps its commas")
check(DanmakuRules.split("re:[a,b]+,x") == ["re:[a,b]+","x"],"a bracket regex keeps its commas")
check(DanmakuRules.parse("a\nb,a\n") == ["a","b"],"rules are parsed per line and deduplicated")
check(DanmakuRules.parse("re:a,b\nc") == ["re:a,b","c"],"a regex line is never split")
check(DanmakuRules.matches(content:"AB",rule:"ab") && !DanmakuRules.matches(content:"AB",rule:"cd"),"keywords ignore case")
check(DanmakuRules.matches(content:"123",rule:"re:\\d+") && DanmakuRules.matches(content:"abc",rule:"/^a/"),"regex rules match with both prefixes")
check(DanmakuRules.matcher("re:[") == nil,"an invalid regex has no matcher")
check(DanmakuRules.matches(content:"x",rule:"uid:abc",userHash:"ABC") && !DanmakuRules.matches(content:"x",rule:"uid:abc",userHash:""),"user rules need the sender hash")
check(!DanmakuRules.blocks(content:"",rules:["a"]) && !DanmakuRules.blocks(content:"a",rules:[]),"blank content and empty rules never block")
check(DanmakuRules.blocks(content:"x",rules:["uid:abc"],userHash:"abc"),"a user rule can block on the hash alone")
let ruleSections = DanmakuRules.partition(["a","re:b","uid:c","a"])
check(ruleSections.keyword == ["a"] && ruleSections.regex == ["re:b"] && ruleSections.userHash == ["uid:c"],"rules are partitioned by kind")
check(DanmakuRules.group("re:x") == .regex && DanmakuRules.group("uid:x") == .userHash && DanmakuRules.group("x") == .keyword,"group follows the prefix")
check(DanmakuRules.normalizeRegexInput("abc") == "regex:abc" && DanmakuRules.normalizeRegexInput("re:abc") == "re:abc","regex input gains a prefix only when missing")
check(DanmakuRules.normalizeUserHashInput("abc") == "uid:abc" && DanmakuRules.normalizeUserHashInput("@abc") == "uid:abc" && DanmakuRules.normalizeUserHashInput("hash:123") == "hash:123","user input keeps the hash prefix")
check(DanmakuRules.normalizeUserHashRule("user:abc") == "uid:abc" && DanmakuRules.normalizeUserHashRule("plain") == nil,"only user prefixes become rules")
check(DanmakuRules.append("a",rule:"b") == "a\nb" && DanmakuRules.append("a",rule:"a") == "a","appending keeps one copy")
check(DanmakuRules.appendUserHash("a",userHash:"123") == "a\nhash:123","a numeric hash keeps the hash prefix")
check(DanmakuRules.merge(keyword:["a"],regex:["b"],userHash:["c"]) == ["a","regex:b","uid:c"],"merged sections gain their prefixes")
check(DanmakuRules.parseJSON("{\"keywords\":[\"a\"],\"regex\":[\"b\"],\"uids\":[\"c\"]}") == ["a","regex:b","uid:c"],"a JSON object maps every section")
check(DanmakuRules.parseJSON("[\"a\",\"b\"]") == ["a","b"] && DanmakuRules.parseJSON("plain") == nil,"a JSON array of rules is accepted")
check(DanmakuRules.parseImport("  ").error == "文件内容为空","an empty import is rejected")
check(DanmakuRules.parseImport("{oops").error == "JSON 屏蔽规则格式无效","broken JSON is rejected")
check(DanmakuRules.parseImport("<!DOCTYPE x><items><item>a</item></items>").error == "XML 屏蔽规则不支持 DOCTYPE","XML with DOCTYPE is rejected")
let xmlImport = DanmakuRules.parseImport("<items><item enabled=\"false\">x</item><item>y</item></items>")
check(xmlImport.rules == ["y"] && xmlImport.skippedDisabled == 1 && xmlImport.canImport,"disabled XML rules are skipped")
let xmlFilter = DanmakuRules.parseImport("<filters><filter enabled=' 0 '>skip</filter><filter><![CDATA[hello]]> &amp; world</filter></filters>")
check(xmlFilter.rules == ["hello & world"] && xmlFilter.skippedDisabled == 1, "filter containers preserve XML text and skip disabled entries")
check(!DanmakuRules.parseImport("<items><item>x</items>").canImport, "reject malformed XML instead of importing a partial list")
let prefixImport = DanmakuRules.parseImport("t=普通\nr=abc\nu=hash1")
check(prefixImport.rules == ["普通","regex:abc","uid:hash1"],"t= r= u= prefixes are normalised")
check(DanmakuRules.parseImport("re:[").invalid == ["re:["],"an invalid regex is reported instead of imported")
// 0.4.71 · the import sheet only enables apply when something parsed.
check(DanmakuRules.parseImport("a").canImport && !DanmakuRules.parseImport("  ").canImport,"apply needs at least one rule")
let importedRules = DanmakuRules.parseImport("re:a,b\nc")
check(importedRules.rules == ["re:a,b","c"] && importedRules.sections.regex == ["re:a,b"] && importedRules.sections.keyword == ["c"],"imported rules keep their kind")
// 0.4.72 · history content filters and the filtered paging rule.
check(HistoryContentFilter.allCases.map(\.label) == ["全部","视频","番剧","直播","专栏"],"five history filters keep their labels")
check(HistoryContentFilter.all.listType == nil && HistoryContentFilter.video.listType == "archive" && HistoryContentFilter.pgc.listType == nil && HistoryContentFilter.live.listType == "live" && HistoryContentFilter.article.listType == "article","only three filters ask the server for a type")
var liveHistory = longClip
liveHistory.kind = .live
var seasonHistory = longClip
seasonHistory.kind = .season
var userHistory = longClip
userHistory.kind = .user
let historyRows = [longClip,liveHistory,seasonHistory,userHistory]
check(HistoryFilter.kind(longClip) == .video && HistoryFilter.kind(liveHistory) == .live && HistoryFilter.kind(seasonHistory) == .pgc && HistoryFilter.kind(userHistory) == .video,"history kinds follow the media kind")
check(HistoryFilter.apply(historyRows,filter:.all).count == 4 && HistoryFilter.apply(historyRows,filter:.video).map(\.kind) == [.video,.user],"video keeps archives and unknown rows")
check(HistoryFilter.apply(historyRows,filter:.pgc).map(\.kind) == [.season] && HistoryFilter.apply(historyRows,filter:.live).map(\.kind) == [.live] && HistoryFilter.apply(historyRows,filter:.article).isEmpty,"bangumi, live and article filters keep only their own kind")
check(!HistoryFilter.shouldLoadMore(filter:.all,filtered:0,hasMore:true,loading:false) && HistoryFilter.shouldLoadMore(filter:.video,filtered:0,hasMore:true,loading:false),"an empty filtered page keeps paging except for all")
check(!HistoryFilter.shouldLoadMore(filter:.video,filtered:1,hasMore:true,loading:false) && !HistoryFilter.shouldLoadMore(filter:.video,filtered:0,hasMore:false,loading:false) && !HistoryFilter.shouldLoadMore(filter:.video,filtered:0,hasMore:true,loading:true),"paging stops on rows, end of list or an active request")
// 0.4.73 · search filters: publish time, zones, order and duration labels.
check(SearchPubTime.allCases.map(\.label) == ["不限","最近一天","最近一周","最近半年","自定义"],"five publish-time filters keep their labels")
let searchNow = Date(timeIntervalSince1970: 1_781_000_000)
let dayRange = SearchFilters.pubTimeRange(.day,now:searchNow)
check(dayRange.begin != nil && dayRange.end != nil && dayRange.end! - dayRange.begin! == 86_399,"one day spans from midnight to 23:59:59")
let weekRange = SearchFilters.pubTimeRange(.week,now:searchNow)
check(weekRange.end! - weekRange.begin! == 6 * 86_400 + 86_399,"one week starts six days back")
let halfYearRange = SearchFilters.pubTimeRange(.halfYear,now:searchNow)
let halfYearSpan = halfYearRange.end! - halfYearRange.begin!
check(abs(halfYearSpan - (179 * 86_400 + 86_399)) <= 3_600,"half a year starts 179 days back within a daylight-saving hour")
check(SearchFilters.pubTimeRange(.all,now:searchNow) == SearchPubTimeRange(begin:nil,end:nil),"no range for all")
check(SearchFilters.pubTimeRange(.custom,now:searchNow,customBegin:100,customEnd:200) == SearchPubTimeRange(begin:100,end:200),"a custom range passes through")
check(SearchFilters.zones.count == 22 && SearchFilters.zoneLabel(0) == "全部" && SearchFilters.zoneLabel(13) == "番剧" && SearchFilters.zoneLabel(221) == "美食" && SearchFilters.zoneLabel(115) == "时尚","the zone table matches the upstream ids")
check(SearchFilters.zoneLabel(999) == "分区999","an unknown zone keeps its id")
check(SearchFilters.orderLabel("") == "默认排序" && SearchFilters.orderLabel("click") == "播放多" && SearchFilters.orderLabel("nope") == "默认排序","order chips fall back to the default")
check(SearchFilters.durations.map(\.1) == ["全部时长","0-10分钟","10-30分钟","30-60分钟","60分钟+"],"duration labels follow the request values")
check(SearchFilters.durationSelection(0).isEmpty && SearchFilters.durationSelection(2) == [2] && SearchFilters.selectedDuration([]) == 0 && SearchFilters.selectedDuration([3]) == 3,"only one duration is kept")
check(!SearchFilters.hasActive(durations:[],tid:0,pubTime:.all) && SearchFilters.hasActive(durations:[1],tid:0,pubTime:.all) && SearchFilters.hasActive(durations:[],tid:4,pubTime:.all) && SearchFilters.hasActive(durations:[],tid:0,pubTime:.day),"active filters follow duration, zone and publish time")
check(SearchFilters.landingSections == ["热门","历史","发现"],"the landing sections keep their order")
// 0.4.74 · resume suggestions across parts: 15 s minimum, 8 s minimum gain.
let resumeSources = [ResumeSource(bvid:"BV1",cid:1,label:"P1"),ResumeSource(bvid:"BV1",cid:2,label:"P2"),ResumeSource(bvid:"BV1",cid:3,label:"P3")]
let resumeWatched: [Int:Int] = [1:0,2:20_000,3:30_000]
let resumeLookup: (String, Int) -> Int = { _, cid in resumeWatched[cid] ?? 0 }
check(ResumePlayback.suggestion(requestCid:2,firstCid:1,currentBvid:"BV1",currentCid:2,sources:resumeSources,progress:resumeLookup) == nil,"an explicit part never suggests another one")
check(ResumePlayback.suggestion(requestCid:0,firstCid:1,currentBvid:"BV1",currentCid:1,sources:resumeSources,progress:resumeLookup)?.cid == 3,"a later part wins over an earlier one")
check(ResumePlayback.suggestion(requestCid:0,firstCid:1,currentBvid:"BV1",currentCid:3,sources:resumeSources,progress:resumeLookup)?.cid == 2,"without a later part the nearest earlier one wins")
let quietLookup: (String, Int) -> Int = { _, cid in cid == 1 ? 0 : 10_000 }
check(ResumePlayback.suggestion(requestCid:0,firstCid:1,currentBvid:"BV1",currentCid:1,sources:resumeSources,progress:quietLookup) == nil,"progress under fifteen seconds is ignored")
let nearLookup: (String, Int) -> Int = { _, cid in cid == 1 ? 20_000 : 25_000 }
let nearSources = [ResumeSource(bvid:"BV1",cid:1,label:"P1"),ResumeSource(bvid:"BV1",cid:2,label:"P2")]
check(ResumePlayback.suggestion(requestCid:0,firstCid:1,currentBvid:"BV1",currentCid:1,sources:nearSources,progress:nearLookup) == nil,"a few seconds ahead is not worth a prompt")
let duplicatedSources = resumeSources + [ResumeSource(bvid:"BV1",cid:2,label:"P2")]
check(ResumePlayback.suggestion(requestCid:0,firstCid:1,currentBvid:"BV1",currentCid:1,sources:duplicatedSources,progress:resumeLookup)?.cid == 3,"duplicate parts are counted once")
let resumePick = ResumeSuggestion(bvid:"BV1",cid:3,label:"P3",positionMs:30_000)
check(ResumePlayback.promptKey(resumePick) == "BV1#3","the prompt key is bvid and cid")
check(!ResumePlayback.shouldPrompt(nil,enabled:true,prompted:{ _ in false }) && !ResumePlayback.shouldPrompt(resumePick,enabled:false,prompted:{ _ in false }),"no prompt without a suggestion or when disabled")
check(!ResumePlayback.shouldPrompt(resumePick,enabled:true,prompted:{ _ in true }) && ResumePlayback.shouldPrompt(resumePick,enabled:true,prompted:{ _ in false }),"each target is offered once")
check(ResumePlayback.seasonLabel(number:"2",title:"第二集") == "第2集 第二集" && ResumePlayback.seasonLabel(number:"3",title:"") == "第3集" && ResumePlayback.seasonLabel(number:"4 · P2",title:"附录") == "第4集 附录","collection rows become 第N集 labels")
let promptDefaults = UserDefaults(suiteName:"resume-prompt-test") ?? .standard
promptDefaults.removePersistentDomain(forName:"resume-prompt-test")
ResumePromptStore.clear(defaults:promptDefaults)
check(!ResumePromptStore.prompted("BV1#3",defaults:promptDefaults),"nothing is remembered at first")
ResumePromptStore.remember("BV1#3",defaults:promptDefaults)
ResumePromptStore.remember("BV1#3",defaults:promptDefaults)
check(ResumePromptStore.prompted("BV1#3",defaults:promptDefaults) && (promptDefaults.stringArray(forKey:ResumePromptStore.key) ?? []).count == 1,"a target is remembered once")
ResumePromptStore.clear(defaults:promptDefaults)
check(!ResumePromptStore.prompted("BV1#3",defaults:promptDefaults),"clearing forgets the targets")
// 0.4.76 · card progress: cloud history wins, 95% counts as finished.
let localProgress = ProgressDisplayPolicy.resolve(server:0,duration:100,localMs:30_000)
check(localProgress.seconds == 30 && localProgress.fraction == 0.3 && localProgress.showBar,"local progress shows when the server has none")
let cloudProgress = ProgressDisplayPolicy.resolve(server:10,duration:100,localMs:50_000,viewedAt:123)
check(cloudProgress.seconds == 10 && cloudProgress.fraction == 0.1,"a cloud record wins over the local position")
let finishedProgress = ProgressDisplayPolicy.resolve(server:-1,duration:100,viewedAt:123)
check(finishedProgress.seconds == -1 && finishedProgress.fraction == 1 && finishedProgress.showBar,"a finished record shows a full bar")
check(!ProgressDisplayPolicy.resolve(server:-1,duration:100).showBar,"minus one without a record is no history")
check(ProgressDisplayPolicy.resolve(server:96,duration:100,viewedAt:1).seconds == -1,"ninety-six percent counts as finished")
let noDuration = ProgressDisplayPolicy.resolve(server:50,duration:0)
check(!noDuration.showBar && noDuration.fraction == 0,"no duration means no bar")
check(ProgressDisplayPolicy.resolve(server:0,duration:100,localMs:96_000).seconds == -1,"a finished local position counts as finished")
let laterDone = ProgressDisplayPolicy.watchLater(progress:-1,duration:100,viewed:true)
check(!laterDone.showBar && laterDone.fraction == 0,"a watched later row keeps no bar")
check(ProgressDisplayPolicy.watchLater(progress:40,duration:100,viewed:false).fraction == 0.4,"watch later keeps its own fraction")
check(ProgressDisplayPolicy.historyLabel(-1,duration:100) == "已看完" && ProgressDisplayPolicy.historyLabel(0,duration:0) == "已看" && ProgressDisplayPolicy.historyLabel(0,duration:100) == "01:40" && ProgressDisplayPolicy.historyLabel(30,duration:100) == "00:30/01:40","history progress labels")
// 0.4.77 · the offline page offers the cached video watched the furthest.
var secondClip = longClip
secondClip.cid = 4242
let offlineOne = SavedVideo(item: longClip, separateAudio: false, bytes: 10)
let offlineTwo = SavedVideo(item: secondClip, separateAudio: false, bytes: 20)
let pickedOffline = DownloadList.offlineResume([offlineOne,offlineTwo]) { entry in entry.item.cid == 4242 ? 90_000 : 12_000 }
check(pickedOffline?.item.cid == 4242,"the cached video watched the furthest is offered")
check(DownloadList.offlineResume([offlineOne]) { _ in 3_000 } == nil,"a position under five seconds is not offered")
check(DownloadList.offlineResume([offlineOne]) { _ in 12_000 }?.item.cid == longClip.cid,"a single watched video is offered")
// 0.4.78 · sleep timer fade: window, squared cosine curve and wind-down messages.
do {
    let one = Media(Wire(["bvid":"BV1234567890","cid":4]))!
    let target = SleepTimer.Target(one)!
    var other = one
    other.cid = 0
    check(target.keeps(other) && target != SleepTimer.Target(other),"an unresolved reload does not itself finish a sleep timer")
    other.cid = 5
    check(!target.keeps(other) && target == SleepTimer.Target(one),"switching parts cancels stop after current")
    other.cid = 4
    other.bv = "BV1234567891"
    check(!target.keeps(other) && !target.keeps(nil),"another BV or a disposed player cannot inherit stop after current")
    let session = UUID(),player = UUID()
    func event(_ minutes:Int?,end:Bool = false) -> SleepTimer.Finished {
        SleepTimer.Finished(player:player,session:session,item:one.key,listening:false,
                            afterCurrent:end,minutes:minutes,lateNight:true)
    }
    let prior = event(45)
    check(prior.repeatSetting == 45 && event(0).repeatSetting == 15 && event(nil).repeatSetting == 15,
          "repeat the original timer, otherwise fall back to 15 minutes")
    check(event(nil,end:true).repeatSetting == -1 && event(nil,end:true).message == "本集已播完，晚安好梦",
          "repeat the part instead of the quick countdown")
    check(prior.matches(player:player,session:session,item:one.key) && prior.id != event(45).id &&
          !prior.matches(player:UUID(),session:session,item:one.key) &&
          !prior.matches(player:player,session:UUID(),item:one.key) &&
          !prior.matches(player:player,session:session,item:other.key),"ignore stale timer actions")
}
do {
    var mute = PlayerMuteSession()
    check(!mute.muted && PlayerMuteSession.gain(1,fade:1,temporaryMute:false) == 1,"new player session starts unmuted")
    mute.record(true,active:true)
    mute.record(false,active:false)
    check(mute.muted,
          "an inactive player cannot clear the next player's manual mute")
    mute.record(false,active:true)
    check(PlayerMuteSession.gain(0.75,fade:1,temporaryMute:true) == 0 && !mute.muted &&
          PlayerMuteSession.gain(0.75,fade:1,temporaryMute:false) == 0.75 &&
          PlayerMuteSession.gain(0.75,fade:0.5,temporaryMute:false) == 0.375,"temporary segment mute never changes manual preference")
}
check(SleepTimer.normalizeFade(1) == 3 && SleepTimer.normalizeFade(500) == 120 && SleepTimer.normalizeFade(20) == 20,"fade duration is clamped to three and one hundred twenty seconds")
check(SleepTimer.parseFade("12") == 12 && SleepTimer.parseFade("2") == nil && SleepTimer.parseFade("121") == nil && SleepTimer.parseFade("abc") == nil && SleepTimer.parseFade("  ") == nil,"only a whole number inside the range parses")
check(SleepTimer.fadeWindow(remaining:60,enabled:true,configured:12) == 12 && SleepTimer.fadeWindow(remaining:5,enabled:true,configured:12) == 5,"the fade window never exceeds the remaining time")
check(SleepTimer.fadeWindow(remaining:60,enabled:false,configured:12) == 0 && SleepTimer.fadeWindow(remaining:0,enabled:true,configured:12) == 0,"a disabled or expired timer has no window")
check(SleepTimer.postWakeDelay(remaining:60,window:12) == 48 && SleepTimer.postWakeDelay(remaining:5,window:12) == 0,"the post wake delay stops at the window")
check(abs(SleepTimer.fadeFactor(elapsed:0,total:12) - 1) < 0.001 && SleepTimer.fadeFactor(elapsed:12,total:12) == 0,"the fade starts at full volume and ends silent")
check(abs(SleepTimer.fadeFactor(elapsed:6,total:12) - 0.25) < 0.001,"half way through the fade the squared cosine gives a quarter")
check(SleepTimer.fadeFactor(elapsed:6,total:0) == 0,"no window means silence")
check(!SleepTimer.isLateNight(hour:22,minute:29) && SleepTimer.isLateNight(hour:22,minute:30) && SleepTimer.isLateNight(hour:23) && SleepTimer.isLateNight(hour:4,minute:59) && !SleepTimer.isLateNight(hour:5),"late night runs from 22:30 to just before 05:00")
check(!SleepTimer.isLateNight(hour:24) && !SleepTimer.isLateNight(hour:-1),"invalid hours are never late night")
check(SleepTimer.windDownMessage(afterCurrent:true,lateNight:true) == "本集已播完，晚安好梦" && SleepTimer.windDownMessage(afterCurrent:false,lateNight:true) == "晚安，今晚就先到这里啦","late night messages")
check(SleepTimer.windDownMessage(afterCurrent:true,lateNight:false) == "当前内容已播完，已暂停播放" && SleepTimer.windDownMessage(afterCurrent:false,lateNight:false) == "定时结束，已轻柔暂停播放","daytime messages")
// 0.4.79 · SponsorBlock: categories, behaviors, server and segment rules.
check(SponsorBlock.categories.count == 16 && SponsorBlock.category("sponsor")?.title == "赞助" && SponsorBlock.category("poi_highlight")?.actions == ["poi"],"twelve original categories and four AI labels keep their titles and actions")
check(SponsorBlock.skipCategories.count == 11 && !SponsorBlock.skipCategories.contains("poi_highlight"),"only eleven categories skip")
let autoBehaviors = SponsorBlock.defaults()
check(autoBehaviors["sponsor"] == .automatic && autoBehaviors["intro"] == .automatic && autoBehaviors["padding"] == .automatic,"auto skip fills every skipping category")
let manualBehaviors = SponsorBlock.defaults(autoSkip:false,sponsor:false)
check(manualBehaviors["sponsor"] == .disabled && manualBehaviors["intro"] == .manual,"a disabled category is ignored and the rest stay manual")
check(SponsorBehavior.automatic.skips && SponsorBehavior.skipOnce.skips && !SponsorBehavior.manual.skips && !SponsorBehavior.marker.skips && !SponsorBehavior.disabled.skips,"only two behaviors skip on their own")
check(SponsorBlock.normalizeServerURL("https://dav.example.org") == "https://dav.example.org/api" && SponsorBlock.normalizeServerURL("https://dav.example.org/api/") == "https://dav.example.org/api","a bare host gains the api suffix")
check(SponsorBlock.normalizeServerURL("ftp://x") == nil && SponsorBlock.normalizeServerURL("https://x/?q=1") == nil && SponsorBlock.normalizeServerURL("https://user@x") == nil && SponsorBlock.normalizeServerURL("  ") == nil,"other schemes, queries and credentials are rejected")
check(SponsorBlock.resolveServerURL("https://bsbsb.top/api") == SponsorBlock.defaultBase && SponsorBlock.resolveServerURL("") == SponsorBlock.defaultBase && SponsorBlock.resolveServerURL("https://ok.example.org/api") == "https://ok.example.org/api","retired or empty hosts fall back to the default")
let generatedUserID = SponsorBlock.generateUserID()
check(generatedUserID.count == 32 && SponsorBlock.validateUserID(generatedUserID) == nil,"a generated user id is thirty two letters and digits")
check(SponsorBlock.validateUserID("short") == "用户 ID 至少需要 30 个字符" && SponsorBlock.validateUserID(String(repeating:"a",count:30) + "-") == "用户 ID 只能包含字母和数字","user id rules")
let segmentJSON = Data("""
[{"segment":[10.5,20],"UUID":"a","category":"sponsor","actionType":"skip"},
 {"segment":[30,40],"UUID":"b","category":"intro","actionType":"mute"},
 {"segment":[50,60],"UUID":"c","category":"poi_highlight","actionType":"poi"}]
""".utf8)
let segments = SponsorBlockSegments.parse(segmentJSON)
check(segments.count == 3 && segments.first?.start == 10.5 && segments.first?.end == 20,"segments parse and sort by start")
check(SponsorBlockSegments.skipTarget(segments,at:15,behaviors:autoBehaviors) == 20,"a covered sponsor segment skips to its end")
check(SponsorBlockSegments.skipTarget(segments,at:35,behaviors:autoBehaviors) == nil && SponsorBlockSegments.skipTarget(segments,at:55,behaviors:autoBehaviors) == nil,"mute and poi segments never seek")
check(SponsorBlockSegments.skipTarget(segments,at:15,behaviors:["sponsor":.manual]) == nil,"a manual category waits for the user")
check(SponsorBlockSegments.parse(Data("nope".utf8)).isEmpty && SponsorBlockSegments.parse(Data("[]".utf8)).isEmpty,"broken or empty payloads give no segments")
// 0.4.80 · segment matching remembers what was skipped and builds the lookup URL.
let matchedSegment = SponsorBlockSegments.match(segments,at:15,behaviors:autoBehaviors)
check(matchedSegment?.uuid == "a" && matchedSegment?.end == 20,"matching returns the covering segment")
check(SponsorBlockSegments.match(segments,at:15,behaviors:autoBehaviors,alreadySkipped:["a"]) == nil,"a skipped segment is not offered twice")
check(SponsorBlockSegments.skipTarget(segments,at:15,behaviors:autoBehaviors,alreadySkipped:["a"]) == nil,"the target also respects the skip record")
let lookup = SponsorBlockClient.segmentsURL(base:"https://bsb.prts.cc/api",bvid:"BV1xx411c7mD",cid:42,categories:["sponsor","intro"])
check(lookup?.absoluteString.contains("/skipSegments?") == true && lookup?.absoluteString.contains("videoID=BV1xx411c7mD") == true && lookup?.absoluteString.contains("cid=42") == true,"the lookup URL carries the video, part and categories")
check(SponsorBlockClient.segmentsURL(base:"https://bsb.prts.cc/api",bvid:"",cid:42,categories:["sponsor"]) == nil && SponsorBlockClient.segmentsURL(base:"https://bsb.prts.cc/api",bvid:"BV1",cid:0,categories:["sponsor"]) == nil,"an empty video or part has no lookup URL")
// 0.4.81 · the hash endpoint groups every matching video.
check(SponsorBlockClient.hashPrefix("BV1xx411c7mD") == "4df8","the hash prefix is the first four hex digits of sha256")
check(SponsorBlockClient.hashURL(base:"https://bsb.prts.cc/api",prefix:"4df8")?.absoluteString == "https://bsb.prts.cc/api/skipSegments/4df8","the hash lookup keeps the base path")
check(SponsorBlockClient.hashURL(base:"https://bsb.prts.cc/api",prefix:"") == nil && SponsorBlockClient.hashURL(base:"https://bsb.prts.cc/api",prefix:"zzzz") == nil,"an invalid prefix has no URL")
let groupedJSON = Data("""
[{"videoID":"BV1xx411c7mD","segments":[{"segment":[5,9],"UUID":"g1","category":"intro","actionType":"skip"}]},
 {"videoID":"BVOTHER","segments":[{"segment":[1,2],"UUID":"g2","category":"sponsor","actionType":"skip"}]}]
""".utf8)
let grouped = SponsorBlockSegments.parseGrouped(groupedJSON,bvid:"BV1xx411c7mD")
check(grouped.count == 1 && grouped.first?.uuid == "g1","only the matching video keeps its segments")
check(SponsorBlockSegments.parseGrouped(groupedJSON,bvid:"BVNONE").isEmpty,"an unknown video gives no segments")
// 0.4.82 · manual and marker behaviors get a banner instead of a silent skip.
let manualSegments = SponsorBlockSegments.parse(Data("""
[{"segment":[10,20],"UUID":"m1","category":"sponsor","actionType":"skip"},
 {"segment":[30,40],"UUID":"m2","category":"intro","actionType":"skip"},
 {"segment":[50,60],"UUID":"m3","category":"outro","actionType":"skip"}]
""".utf8))
let manualBehaviors2: [String: SponsorBehavior] = ["sponsor":.manual,"intro":.marker,"outro":.disabled]
check(SponsorBlockSegments.marker(manualSegments,at:15,behaviors:manualBehaviors2)?.uuid == "m1","a manual segment still offers the banner")
check(SponsorBlockSegments.marker(manualSegments,at:35,behaviors:manualBehaviors2)?.uuid == "m2" && SponsorBlockSegments.marker(manualSegments,at:55,behaviors:manualBehaviors2) == nil,"marker shows and disabled stays hidden")
check(SponsorBlockSegments.marker(manualSegments,at:25,behaviors:manualBehaviors2) == nil,"outside every segment there is no banner")
check(SponsorBlockSegments.markers(manualSegments,behaviors:manualBehaviors2).map(\.uuid) == ["m1","m2"],"progress markers skip disabled categories")
check(SponsorBlockSegments.marker(manualSegments,at:15,behaviors:autoBehaviors)?.uuid == "m1","automatic segments also expose a marker")
// 0.4.83 · progress bar ranges clamp to the duration and keep poi highlights.
let trackBehaviors: [String: SponsorBehavior] = ["sponsor":.automatic,"intro":.automatic,"poi_highlight":.marker]
let trackRows = SponsorBlockSegments.tracks(segments,duration:55,behaviors:trackBehaviors)
check(trackRows.map(\.uuid) == ["a","b","c"] && trackRows.last?.end == 55,"progress tracks include mute markers and clip the tail")
check(SponsorBlockSegments.tracks(segments,duration:0,behaviors:trackBehaviors).isEmpty,"no duration gives no progress tracks")
check(SponsorBlockSegments.tracks(segments,duration:55,behaviors:["sponsor":.disabled,"intro":.disabled,"poi_highlight":.disabled]).isEmpty,"disabled categories draw no progress tracks")
let clippedTrack = SponsorBlockSegments.tracks([SponsorSegment(start:-5,end:10,category:"sponsor",action:"skip",uuid:"n")],duration:20,behaviors:["sponsor":.automatic])
check(clippedTrack.first?.start == 0 && clippedTrack.first?.end == 10,"a negative start clamps to zero")
// 0.4.84 · community voting keeps the upstream body shape.
let upvote = SponsorBlockClient.voteBody(userID:"user123",segmentID:"uuid-1",voteType:1,category:nil)
let upvoteText = upvote.flatMap { String(data:$0,encoding:.utf8) } ?? ""
check(upvoteText.contains("\"UUID\":\"uuid-1\"") && upvoteText.contains("\"userID\":\"user123\"") && upvoteText.contains("\"type\":1"),"an upvote carries the segment, user and type")
let categoryVote = SponsorBlockClient.voteBody(userID:"user123",segmentID:"uuid-2",voteType:nil,category:"sponsor")
let categoryVoteText = categoryVote.flatMap { String(data:$0,encoding:.utf8) } ?? ""
check(categoryVoteText.contains("\"category\":\"sponsor\"") && !categoryVoteText.contains("\"type\""),"a category vote replaces the type")
check(SponsorBlockClient.voteBody(userID:"user123",segmentID:"uuid-3",voteType:1,category:"sponsor") == nil && SponsorBlockClient.voteBody(userID:"user123",segmentID:"uuid-3",voteType:nil,category:nil) == nil && SponsorBlockClient.voteBody(userID:"",segmentID:"uuid-3",voteType:1,category:nil) == nil,"vote bodies reject conflicting or empty fields")
check(SponsorBlockClient.voteBody(userID:"user123",segmentID:"uuid-4",voteType:2,category:nil) == nil,"vote types are limited to zero, one and twenty")
check(SponsorBlockClient.voteURL(base:"https://bsb.prts.cc/api/")?.absoluteString == "https://bsb.prts.cc/api/voteOnSponsorTime" && SponsorBlockClient.voteURL(base:"  ") == nil,"the vote URL joins the server path")
check(SponsorBlockClient.hashURL(base:"https://bsb.prts.cc/api///",prefix:"4df8")?.absoluteString == "https://bsb.prts.cc/api/skipSegments/4df8" && SponsorBlockClient.voteURL(base:"https://bsb.prts.cc/api/?q=1") == nil, "normalize trailing separators and reject an ambiguous base")
check(SponsorBlockVote.up.rawValue == 1 && SponsorBlockVote.down.rawValue == 0 && SponsorBlockVote.undo.rawValue == 20,"vote types keep their upstream values")
// 0.4.85 · contribution parsing, validation and request shape.
check(SponsorBlockContribution.parseTime("01:02.345") == 62345 && SponsorBlockContribution.parseTime("1:02:03.5") == 3723500,"contribution times parse minutes and hours")
check(SponsorBlockContribution.parseTime("1:60") == nil && SponsorBlockContribution.parseTime("1.2345") == nil && SponsorBlockContribution.parseTime("  ") == nil,"invalid contribution times are rejected")
check(SponsorBlockContribution.formatTime(62345) == "01:02.345","contribution times format with milliseconds")
let contributionDraft = SponsorSegmentDraft(startMs:10_500,endMs:20_000,category:"sponsor",actionType:"skip")
check(SponsorBlockContribution.valid(contributionDraft,durationMs:60_000) && !SponsorBlockContribution.valid(contributionDraft,durationMs:15_000),"draft times stay inside the video")
check(SponsorBlockContribution.valid(SponsorSegmentDraft(startMs:0,endMs:0,category:"exclusive_access",actionType:"full"),durationMs:60_000) && SponsorBlockContribution.valid(SponsorSegmentDraft(startMs:5_000,endMs:5_000,category:"poi_highlight",actionType:"poi"),durationMs:60_000),"full and poi drafts use their special shapes")
check(!SponsorBlockContribution.valid(SponsorSegmentDraft(startMs:0,endMs:5_000,category:"padding",actionType:"mute"),durationMs:60_000),"category action pairs are enforced")
let contributionBody = SponsorBlockContribution.body(bvid:"BV1xx411c7mD",cid:42,userID:"user123",duration:120.5,drafts:[contributionDraft])
let contributionText = contributionBody.flatMap { String(data:$0,encoding:.utf8) } ?? ""
check(contributionText.contains("\"videoID\":\"BV1xx411c7mD\"") && contributionText.contains("\"cid\":\"42\"") && contributionText.contains("\"userID\":\"user123\"") && contributionText.contains("\"videoDuration\":120.5"),"submission body carries video, user and duration")
check(contributionText.contains("\"segment\":[10.5,20]") && contributionText.contains("\"category\":\"sponsor\"") && contributionText.contains("\"actionType\":\"skip\""),"submission body carries the segment in seconds")
check(SponsorBlockContribution.body(bvid:"BV1xx411c7mD",cid:42,userID:"user123",duration:120.5,drafts:[]) == nil && SponsorBlockContribution.body(bvid:"",cid:42,userID:"user123",duration:120.5,drafts:[contributionDraft]) == nil,"submission bodies reject empty fields")
check(SponsorBlockContribution.actions("jumpscare") == ["mute"] && SponsorBlockContribution.actions("poi_highlight") == ["poi"] && SponsorBlockContribution.actions("sponsor") == ["skip","mute","full"],"submission actions follow the upstream category table")



let cuts = EpisodeCut.read(Wire(["op":["start":-100,"end":90200],"ed":["start":110000,"end":150000]]))!
check(cuts.count == 2 && cuts[0].destination(at:0,duration:130,consumed:[]) == 90.2,"opening uses milliseconds and clamps negative start")
check(cuts[0].destination(at:90.2,duration:130,consumed:[]) == nil && cuts[0].destination(at:30,duration:130,consumed:[.opening]) == nil,"exclusive end, only skip once")
check(cuts[1].destination(at:119,duration:130,consumed:[.opening]) == 130,"credits do not overshoot the episode")
check(EpisodeCut.read(Wire(["op":["start":200,"end":20]])) == nil,"reject malformed opening")


let laterQuery = ShelfQuery(keyword:" 试试看 ",unfinished:true,order:.earliest)
let laterPage = laterQuery.fields(page:0)
check(laterPage["pn"] == "1" && laterPage["asc"] == "true" && laterPage["viewed"] == "2" && laterPage["key"] == "试试看","watch later params")
let laterData = Wire(["count":31,"ps":30,"list":[["bvid":"BV1234567890","aid":5]]])
check(laterQuery.read(laterData,page:1).1 && !laterQuery.read(laterData,page:2).1,"watch later page count")
let favoriteData = Wire(["has_more":true,"medias":[["type":2,"bv_id":"BV1234567890","id":9],["type":12,"id":7]]])
let favoriteRows = ShelfQuery(folder:55).read(favoriteData,page:1)
check(favoriteRows.0.map(\.aid) == [9] && favoriteRows.1,"accept bv_id and keep non-video favorites out of batch changes")
let fromLater = try ShelfEdit.move.request(user:12,source:nil,target:24,ids:[8,9])
check(fromLater.0.url.hasSuffix("/toview/move") && fromLater.1["mid"] == nil && fromLater.1["resources"] == "8,9","watch later move uses bare ids")
let fromFavorites = try ShelfEdit.copy.request(user:12,source:13,target:24,ids:[8,9])
check(fromFavorites.1["mid"] == "12" && fromFavorites.1["resources"] == "8:2,9:2" && fromFavorites.1["src_media_id"] == "13","favorite copy uses typed video ids")
let cleanWatched = try ShelfEdit.clearWatched.request(user:12,source:nil,target:nil,ids:[])
check(cleanWatched.1 == ["clean_type":"2"],"clean only watched entries")
check((try? ShelfEdit.clearAll.request(user:12,source:34,target:nil,ids:[])) == nil,"never apply watch later deletion to a folder")
check((try? ShelfEdit.delete.request(user:12,source:nil,target:nil,ids:[])) == nil,"empty selection cannot clear a list")
check((try? ShelfEdit.move.request(user:12,source:13,target:13,ids:[42])) == nil,"block self move")
check((try? ShelfEdit.reorder([1,2,3,4],[4,1,3,2])) == "0:0:4:2,1:2:3:2","minimal ordered predecessor payload")
check((try? ShelfEdit.reorder([1,2,3],[1,1,3])) == nil,"reject stale or duplicate order")


let officialGuide = "https://passport.bilibili.com/security?tmp_token=sample&request_id=test"
check(LoginContinuation(Wire(["url":officialGuide,"status":2])) != nil,"official secondary login challenge")
check(LoginContinuation(Wire(["url":officialGuide,"status":0])) == nil,"ignore completed login response URL")
check(LoginContinuation(Wire(["url":officialGuide + "&tmp_token=b","status":2])) == nil,"ambiguous login continuation")
check(LoginContinuation(Wire(["url":officialGuide.replacingOccurrences(of:"passport.bilibili.com",with:"example.org"),"status":2])) == nil,"reject outside challenge")
check(CompletionChoice.automatic.next(current:2,parts:[2,4],index:0,count:2,autoParts:true,autoList:true) == .part(4),"play next part before switching video")
check(CompletionChoice.automatic.next(current:4,parts:[2,4],index:0,count:2,autoParts:true,autoList:false) == .stop,"respect disabled external continuation")
check(CompletionChoice.loop.next(current:4,parts:[2,4],index:1,count:2,autoParts:false,autoList:false) == .entry(0),"playlist loop")
check(CompletionChoice.repeatOne.next(current:4,parts:[2,4],index:nil,count:0,autoParts:true,autoList:true,interacting:true) == .stop,"do not interrupt comment editing")
// FullscreenDoubleTapPolicyTest and independent side intervals.
do {
    func hit(_ x:Double,_ enabled:Bool = true,_ intended:Bool = true,
             _ playing:Bool = true,_ waiting:Bool = false) -> PlayerTap {
        PlayerTap.action(x:x,seekEnabled:enabled,intended:intended,playing:playing,buffering:waiting,
                         backward:5,forward:30,legacy:10)
    }
    check(hit(0.29) == .seek(-5) && hit(0.71) == .seek(30),"two independent seek zones")
    check(hit(0.3) == .toggle && hit(0.7) == .toggle && hit(.nan) == .toggle,"inclusive center zone")
    check(hit(0.1,false) == .toggle && hit(0.85,false) == .toggle,"disabled side seeks keep double-tap pause")
    check(hit(0.9,true,false,false) == .toggle && hit(0.9,true,false,false,true) == .toggle,
          "resume from pause, including stale buffering")
    check(hit(0.1,true,true,false,true) == .seek(-5) && hit(0.9,true,true,false,false) == .toggle,
          "only intended playback may seek while buffering")
    check(PlayerTap.route(custom:true,full:false,seekEnabled:false) &&
          !PlayerTap.route(custom:false,full:false,seekEnabled:true) &&
          !PlayerTap.route(custom:false,full:true,seekEnabled:false),"keep native player gestures independent")
    check(PlayerTap.seconds(0,legacy:25) == 25 && PlayerTap.seconds(999,legacy:0) == 10 &&
          PlayerTap.seconds(15,legacy:60) == 15,"migrate old gamepad values until direction explicitly selected")
    let data = Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"doubleTapForwardSeconds":30,"doubleTapBackwardSeconds":7}}}"#.utf8)
    let restored = try ConfigProfile.inspect(data)
    check(restored["doubleTapForwardSeconds"] as? Int == 30 && restored["doubleTapBackwardSeconds"] == nil,
          "restore supported directions independently")
}


let videoPage = WebContext(URL(string:Endpoint.getVideoInfo.url + "?bvid=BV1234567890")!)
check(videoPage.referer == "https://www.bilibili.com/video/BV1234567890" && videoPage.origin == "https://www.bilibili.com","video view context")
check(WebContext(URL(string:Endpoint.getPlayUrl.url+"?bvid=BV1234567890&cid=10")!) == videoPage,"playback and detail refer to same page")
check(WebContext(URL(string:Endpoint.getVideoInfo.url+"?bvid=x%0Ay")!).referer == videoPage.origin,"invalid video id does not enter request headers")
check(WebContext(URL(string:Endpoint.getDynamicFeed.url)!).origin == "https://t.bilibili.com","dynamic feed origin")
check(WebContext(URL(string:Endpoint.getFavoriteList.url+"?media_id=8")!).referer == videoPage.origin+"/list/ml8","folder page origin")
check(WebContext(URL(string:Endpoint.getFavFolders.url)!,owner:"42").referer == "https://space.bilibili.com/42/favlist","owner folder list")
check(WebContext(URL(string:Endpoint.getDanmakuSeg.url)!).referer == videoPage.origin,"v2 segmented danmaku follows ApiClient default")
check(WebContext(URL(string:"https://api.bilibili.com/x/v1/dm/list.so")!).referer == videoPage.origin+"/video/","legacy danmaku page")
check(WebContext(URL(string:Endpoint.getLivePlayUrl.url+"?room_id=10")!).referer == "https://live.bilibili.com/10","room origin")
let selectedPart = Media(Wire(["bvid":"BV1234567890","cid":2,"progress":17,"view_at":19]))!
let metadata = try VideoMetadata(Wire(["bvid":selectedPart.bv,"cid":3,"pages":[["cid":2,"duration":61],["cid":3,"duration":87],["cid":2],["cid":0]]]),expected:selectedPart.bv)
check(metadata.parts.map(\.id) == [2,3],"discard duplicate or missing CIDs")
check(metadata.resolve(selectedPart).cid == 2 && metadata.resolve(selectedPart).progress == 17 && metadata.resolve(selectedPart).duration == 61,"confirmed part resumes correctly")
var missingPart = selectedPart
missingPart.cid = 99
check(metadata.resolve(missingPart).cid == 3 && metadata.resolve(missingPart).progress == 0,"do not resume a removed part in the default part")
let noPages = try VideoMetadata(Wire(["bvid":selectedPart.bv,"cid":3]),expected:selectedPart.bv)
// VideoDetailInternalBvidSyncPolicyTest. Test playback and cache identity separately.
do {
    let replaced = try metadata.playbackSelection(missingPart,requireExact:false)
    check(replaced.item.cid == 3 && replaced.item.duration == 87 && replaced.obsolete == missingPart,
          "C04 obsolete season part adopts the loaded CID")
    check(replaced.item.progress == 0 && replaced.item.viewedAt == 0 &&
          RelatedReturn.seek(17,from:missingPart,to:replaced.item) == 0 &&
          !Streams.matchesInitial(missingPart,replaced.item),"C04 old seek and stream never cross the CID change")
    let valid = try metadata.playbackSelection(selectedPart,requireExact:false)
    check(valid.item.cid == 2 && valid.item.progress == 17 && valid.obsolete == nil,
          "C04 a valid nondefault part survives the collection repair")
    let exact = try metadata.playbackSelection(selectedPart,requireExact:true)
    check(exact.item == valid.item && exact.obsolete == nil,"C04 exact online retry keeps the cached nondefault part")
    let stable = try metadata.playbackSelection(replaced.item,requireExact:false)
    check(stable.item.key == replaced.item.key && stable.obsolete == nil,"C04 authoritative CID does not reload")
    let portraitExact = EpisodeGuide.exactPart(online:false,portrait:true,explicit:true)
    check((try? metadata.playbackSelection(missingPart,requireExact:portraitExact)) == nil,
          "a removed portrait picker target cannot silently play the first part")
    check(!EpisodeGuide.exactPart(online:false,portrait:false,explicit:true) &&
          !EpisodeGuide.exactPart(online:false,portrait:true,explicit:false) &&
          EpisodeGuide.exactPart(online:true,portrait:false,explicit:false),
          "preserve history repair and strict offline-to-online selection")
    let order = EpisodeGuide.toggling(130,in:Array(1...128))
    check(order.count == 128 && order.first == 2 && order.last == 130 &&
          EpisodeGuide.toggling(0,in:order) == order && !EpisodeGuide.toggling(130,in:order).contains(130),
          "only explicit collection ids can share bounded descending preferences")
    let unlisted = try noPages.playbackSelection(selectedPart,requireExact:false)
    check(unlisted.item.cid == 3 && unlisted.obsolete == selectedPart,"C04 playable detail without a page list")
    check((try? noPages.playbackSelection(selectedPart,requireExact:true)) == nil &&
          (try? metadata.playbackSelection(missingPart,requireExact:true)) == nil,
          "C04 never change parts when switching from cache to online")
    var alternate = selectedPart
    alternate.cid = 0
    let unspecified = try metadata.playbackSelection(alternate,requireExact:false)
    check(unspecified.item.cid == 3 && unspecified.obsolete == nil,"C04 a missing feed CID is not obsolete")
    alternate.bv = "BV0000000000"
    check((try? metadata.playbackSelection(alternate,requireExact:false)) == nil,"C04 reject another BV")
    alternate.bv = ""
    check((try? metadata.playbackSelection(alternate,requireExact:false)) == nil,"C04 reject blank BV")
    alternate = missingPart
    alternate.interactive = true
    check((try? metadata.playbackSelection(alternate,requireExact:false)) == nil,"C04 never adopt a different interactive branch")
    let noDefault = try VideoMetadata(Wire(["bvid":selectedPart.bv,"pages":[["cid":2]]]),expected:selectedPart.bv)
    check((try? noDefault.playbackSelection(missingPart,requireExact:false)) == nil,
          "C04 never invent a replacement when the loaded CID is missing")
}
check(noPages.resolve(selectedPart).cid == 2,"requested CID survives omitted pages")
check((try? VideoMetadata(Wire(["bvid":"BV0000000000","cid":2]),expected:selectedPart.bv)) == nil,"mismatched BV")
check((try? VideoMetadata(Wire(["bvid":selectedPart.bv,"cid":2,"redirect_url":"https://www.bilibili.com/"]),expected:selectedPart.bv)) == nil,"never play a redirected detail as a regular video")
var viewCache = VideoDetailCache()
viewCache.insert(metadata,now:10)
check(viewCache.cached(selectedPart.bv,now:129)?.media.cid == 3 && viewCache.cached(selectedPart.bv,now:130) == nil,"unselected metadata has two-minute lifetime")
for index in 0..<48 {
    let key = String(format:"BV%010d",index)
    viewCache.insert(try VideoMetadata(Wire(["bvid":key,"cid":1]),expected:key),now:Double(index + 11))
}
check(viewCache.cached(selectedPart.bv,now:70) == nil && viewCache.cached("BV0000000047",now:70) != nil,"evict oldest after 48 entries")

let secondary = LoginContinuation(Wire(["url":officialGuide,"status":2]))!
check(secondary.source == "risk" && secondary.temporary == "sample" && secondary.requestID == "test","secondary session fields")
check(LoginContinuation(Wire(["url":officialGuide+"&source=phone&source=sms","status":2])) == nil,"do not choose between duplicate source tags")
check(LoginContinuation(Wire(["url":officialGuide+"&source=phone","status":2]))?.source == "phone","honor official source")
check(LoginContinuation(Wire(["url":"https://passport.bilibili.com/security?tmp_token=one&request_id=a%0Ab","status":2])) == nil,"no control characters in request ID")
check((try? LoginContinuation.boundPhone(Wire(["account_info":["tel_verify":false]]))) == nil,"phone verification unavailable")
check((try? LoginContinuation.boundPhone(Wire(["account_info":["tel_verify":true,"hide_tel":"13000000000"]]))) == "已绑定手机号","never display a raw phone number")
check((try? LoginContinuation.boundPhone(Wire(["account_info":["tel_verify":true,"hide_tel":"130****0000"]]))) == "130****0000","show masked hint")
check((try? LoginContinuation.captcha(Wire(["gee_gt":"demo"]))) == nil,"reject incomplete puzzle")
let secondPuzzle = try LoginContinuation.captcha(Wire(["gee_gt":"gt","gee_challenge":"challenge","recaptcha_token":"test"]))
check(secondPuzzle["geetest"]["challenge"].text == "challenge" && secondPuzzle["token"].text == "test","reuse geetest panel")
check((try? secondary.sendFields([:])) == nil,"never send without proof")
let smsBody = try secondary.sendFields(["token":"T","challenge":"C","validate":"V","seccode":"S"])
check(smsBody["gee_challenge"] == "C" && smsBody["gee_validate"] == "V" && smsBody["gee_seccode"] == "S" && smsBody["recaptcha_token"] == "T" && smsBody["sign"]?.count == 32,"bound SMS includes proof and signature")
let verifiedSMS = try secondary.verificationFields(code:"000123",ticket:"abc")
check(verifiedSMS["code"] == "000123" && verifiedSMS["request_id"] == "test" && verifiedSMS["source"] == "risk" && verifiedSMS["captcha_key"] == "abc","verify bound challenge")
check((try? secondary.verificationFields(code:"000000",ticket:"")) == nil,"ticket required")
check((try? secondary.verificationFields(code:"123",ticket:"key")) == nil,"do not submit incomplete code")
let oauthForm = try Passport.exchangeFields(code:"sample",buvid:"abc",timestamp:123)
check(oauthForm["grant_type"] == "authorization_code" && oauthForm["buvid"] == oauthForm["local_id"] && oauthForm["ts"] == "123","authorization exchange")
check((try? Passport.exchangeFields(code:"",buvid:"abc",timestamp:123)) == nil,"do not exchange an empty authorization")
check(Passport.hdAccess(Wire(["token_info":["access_token":"test"]])) == "test" && Passport.hdAccess(Wire(["access_token":"demo"])) == "demo","HD phone and scan payloads")
check(Passport.hdAccess(Wire(["access_token":"bad\nkey"])) == nil && Passport.clean(["access_token":"test"]).isEmpty,"app credential excluded from cookies")
check((try? Passport.deviceFields(access:nil,csrf:"",buvid:"",timestamp:0)) == nil,"web login lacks HD credentials")
let deviceForm = try Passport.deviceFields(access:"test",csrf:"sample",buvid:"buvid",timestamp:123)
check(deviceForm["buvid"] == "buvid" && deviceForm["mobi_app"] == "android_hd" && deviceForm["access_key"] == "test" && deviceForm["sign"]?.count == 32,"device query bound to HD login")
check((try? Passport.activityRows(Wire(["list":[]]),devices:true)) == nil,"missing devices is not an empty device list")
check((try? Passport.activityRows(Wire(["list":[]]),devices:false))?.isEmpty == true,"allow empty login records")
check(!Endpoint.safeCenterGetInfo.post && Endpoint.safeCenterPreCapture.post && Endpoint.safeCenterGetInfo.url.contains("passport.bilibili.com/x/safecenter/") && Endpoint.oauth2AccessToken.post && !Endpoint.getAccountLoginDevices.post,"login and device routes")

let peerRoute = Streams.Track(Wire(["baseUrl":"https://node.mountaintoys.cn/a","backupUrl":["https://media.bilivideo.com/b","https://mirror.bilivideo.com/c"]]))!
check(peerRoute.urls.compactMap(\.host) == ["media.bilivideo.com","mirror.bilivideo.com","node.mountaintoys.cn"],"prefer conventional CDN and retain original route")
check(MediaRoute.isPeer(URL(string:"https://test.bilivideo.com/audio?os=mcdn&ts=1")!),"mcdn query")
check(MediaRoute.isPeer(URL(string:"https://test.bilivideo.com:9090/audio")!) && !MediaRoute.isPeer(URL(string:"https://test.bilivideo.com:443/audio")!),"nonstandard media ports")
check(!MediaRoute.isPeer(URL(string:"https://mountaintoys.cn.example.org/audio")!),"suffix boundary")
// 0.8.45 · PiliPlayerMenuSession, CdnRegionPolicy and CdnTransferRuntime.
do {
    let primary = "https://upos-sz-mirrorali.bilivideo.com/v.m4s?deadline=3000&tag=secret"
    let second = "https://upos-sz-mirrorcos.bilivideo.com/v.m4s?deadline=3000&tag=other"
    let third = "https://edge.bilivideo.cn/v.m4s"
    let sound = "https://sound.bilivideo.com/a.m4s"
    let spare = "https://backup.bilivideo.com/a.m4s"
    let authored:[String:Any] = ["id":80,"baseUrl":primary,"backupUrl":[second,third]]
    let voice:[String:Any] = ["id":30280,"baseUrl":sound,"backupUrl":[spare]]
    let raw = Wire(["dash":["video":[authored],"audio":[voice]]])
    let streams = try Streams(raw)
    let video = streams.select(80).urls,audio = streams.audioURLs
    let item = Media(Wire(["bvid":"BV1234567890","cid":73]))!
    let scope = HistoryScope(primary:17),iteration = UUID(),pair = UUID()
    func menu(media:Media? = nil,owner:HistoryScope? = nil,player:UUID? = nil,items:UUID? = nil,
              source:Streams? = nil,picture:[URL]? = nil,sound:[URL]? = nil,missing:MissingMediaFiles = MissingMediaFiles(),
              health:PlaybackCDNHealth = PlaybackCDNHealth(),time:TimeInterval = 100) -> PlaybackCDN? {
        let response = source ?? streams
        let track = response.select(80)
        return PlaybackCDN(item:media ?? item,scope:owner ?? scope,iteration:player ?? iteration,
            pair:items ?? pair,streams:response,track:track,voice:response.ordinary,
            video:picture ?? track.urls,audio:sound ?? response.audioURLs,
            missing:missing,health:health,uptime:time,now:1000)
    }
    if let menuPlan = menu(),menuPlan.options.count == 3 {
        let rows = menuPlan.options,selection = rows[1]
        check(rows[0].current && menuPlan.change(rows[0]) == nil,"opening CDN choices or reselecting the active pair is a no-op")
        check(rows[0].title.contains("阿里云") && rows[1].title.contains("腾讯云") &&
              rows.allSatisfy { !$0.title.contains("?") && !$0.title.contains("secret") && !$0.title.contains("m4s") },
              "display labels contain neither source URLs nor query parameters")
        let moved = menuPlan.change(selection)
        check(moved?.video == [video[1],video[0],video[2]] && moved?.audio == [audio[1],audio[0]] && moved?.soundOnly == false,
              "prioritize existing signed pair and retain both ordered fallback lists")
        check(menuPlan.change(rows[2])?.audio.first == audio.first,"missing second backup sound falls back to the first authorized voice")
        let mixed = menu(picture:[video[1],video[0]],sound:[audio[0],audio[1]])
        let checked = mixed?.options.filter { $0.current } ?? []
        check(checked.count == 1 && checked.first?.title.contains("基础音频") == true &&
              checked.first.flatMap { mixed?.change($0) } == nil,
              "unchanged video plus a newly selected base voice is the unique read-only active pair")
        let switched = menu(picture:moved?.video,sound:moved?.audio)
        check(switched?.options.first(where:{ $0.current })?.id == selection.id &&
              switched?.change(rows[0]) == nil,"a snapshot cannot be reused after its current line changed")
        var next = item
        next.cid += 1
        check(menu(media:next)?.change(selection) == nil && menu(owner:HistoryScope(primary:17))?.change(selection) == nil,
              "CID and account session bind manual CDN callbacks")
        let refreshed = try Streams(raw)
        check(menu(player:UUID())?.change(selection) == nil && menu(items:UUID())?.change(selection) == nil &&
              menu(source:refreshed)?.change(selection) == nil,"player, installed pair and response identity are all required")
        check(menu(picture:[video[0],video[2]])?.change(selection) == nil,"do not revive an exhausted mirror after recovery")
        var files = MissingMediaFiles()
        files.begin(part:item.key,session:scope.session)
        files.record(main:.init(code:403,uri:video[1].absoluteString),separate:nil,video:video[1],audio:nil,listen:false)
        check(menu(missing:files)?.change(selection) == nil,"expired media-file aliases stay blocked even after URL reordering")
        var health = PlaybackCDNHealth()
        health.failed(video[1],item:item.key,session:scope.session,now:100)
        check(menu(health:health,time:129.99)?.change(selection) == nil && menu(health:health,time:130)?.change(selection) != nil,
              "failed hosts cool for thirty monotonic seconds")
        health.failed(audio[1],item:item.key,session:scope.session,now:100)
        if let cool = menu(health:health,time:110),let pick = cool.options.last,let move = cool.change(pick) {
            check(move.video == [video[2],video[0]] && move.audio == [audio[0]],
                  "both fallback lists exclude cooling hosts, not just visible choices")
        } else { check(false,"one safe video mirror remains during cooldown") }
        let expired:[String:Any] = ["id":80,"baseUrl":primary,"backupUrl":[second,third+"?deadline=999"]]
        let unsafe:[String:Any] = ["id":30280,"baseUrl":sound,"backupUrl":[spare+"?access_key=fixture"]]
        let guarded = try Streams(Wire(["dash":["video":[expired],"audio":[unsafe]]]))
        if let plan = menu(source:guarded),let pick = plan.options.last,let move = plan.change(pick) {
            check(move.video == [video[1],video[0]] && move.audio == [audio[0]],
                  "expired or credential-bearing backups are absent from manual switch recovery")
        } else { check(false,"signed video with one allowed alternative remains selectable") }
        check(!health.cooling(video[1],item:next.key,session:scope.session,now:110) &&
              !health.cooling(video[1],item:item.key,session:UUID(),now:110),"cooldown is isolated by episode and account")
    } else { check(false,"three current DASH CDN pairs expected") }
    let mux = try Streams(Wire(["durl":[["url":primary,"backup_url":[second]]]]))
    if let plan = menu(source:mux),let option = plan.options.last {
        let change = plan.change(option)
        check(change?.video.first?.absoluteString == second && change?.audio.isEmpty == true,"muxed media stays single-file")
    } else { check(false,"muxed CDN menu") }
    let one:[String:Any] = ["id":80,"baseUrl":primary]
    let audioMirrors = try Streams(Wire(["dash":["video":[one],"audio":[voice]]]))
    if let plan = menu(source:audioMirrors),let option = plan.options.last {
        let change = plan.change(option)
        check(change?.soundOnly == true && change?.video.first == video.first && change?.audio.first == audio.last,
              "an extra sound mirror keeps the current picture")
    } else { check(false,"audio-only CDN switch missing") }
    var restricted = item
    restricted.episodeRestriction = "不可播放"
    check(menu(media:restricted) == nil && menu(sound:[]) == nil && menu(picture:[URL(string:third+"?injected=1")!]) == nil,
          "restricted, mismatched and unpaired DASH input never becomes a menu")
    check(menu(picture:[video[0]],sound:[audio[0]]) == nil,"omit a menu with only the installed pair")
    let rejected = ["http://media.bilivideo.com/v","https://user@media.bilivideo.com/v","https://media.bilivideo.com:9090/v",
                    "https://media.bilivideo.com.invalid/v","https://media.bilivideo.com/v#tag",
                    "https://media.bilivideo.com/v?os=mcdn","https://mcdn.bilivideo.com/v",
                    "https://media.bilivideo.com/v?access_key=invalid","https://media.bilivideo.com/v?SESSDATA=invalid",
                    "https://media.bilivideo.com/v?deadline=1000","https://media.bilivideo.com/v?deadline=invalid"]
    check(rejected.allSatisfy { !PlaybackCDN.allowed(URL(string:$0)!,now:1000) } &&
          PlaybackCDN.allowed(video[0],now:1000),"validate authorized URL shape, expiry, credentials and peer exclusions")
    check(!PlaybackCDN.resume(paused:true,requested:true,running:false,buffering:true) &&
          PlaybackCDN.resume(paused:false,requested:true,running:false,buffering:true) &&
          !PlaybackCDN.resume(paused:false,requested:false,running:false,buffering:false),
          "a native pause wins over stale playback intent, while buffering preserves play")
}
let storyVars = ["score":75.0,"flag":1.0,"a":3.0,"b":4.0,"threshold":4.0]
check(StoryExpression.allows("",[:]) && StoryExpression.allows("  ",[:]),"blank story condition")
check(StoryExpression.allows("$score>=70 && $score<=80",storyVars),"story range expression")
check(StoryExpression.allows("$score>=90 || $flag==1",storyVars),"story alternatives")
check(!StoryExpression.allows("$score<60 && $flag==1",storyVars),"story conjunction")
check(StoryExpression.allows("$a+$b*2>=11 && ($a+$b)>=7",storyVars),"story arithmetic precedence")
check(!StoryExpression.allows("($a+$b)/2>$threshold",storyVars),"grouped story arithmetic")
check(StoryExpression.allows("$unknown<=0",[:]) && !StoryExpression.allows("$unknown>0",[:]),"story missing variables are zero")
check(StoryExpression.allows("this is not expression",[:]) && !StoryExpression.allows("FALSE",[:]),"BiliPai invalid condition policy")
check(StoryExpression.allows("($flag==1 && $score>4) && $a!=2",storyVars),"grouped boolean expression")
var branchValues:[String:Double] = [:]
StoryExpression.apply("$a=1; $b=$a+2; $c=$b; $x=($a+$b)*2; $y=$x/4; $n=-3; $m=$n*2",to:&branchValues)
check(branchValues == ["a":1,"b":3,"c":3,"x":8,"y":2,"n":-3,"m":-6],"story assignment ordering")
StoryExpression.apply("random();$x=$x*; $b=invalid; $a=1==2; $m=" + String(repeating:"-",count:128)+"5",to:&branchValues)
check(branchValues["x"] == 8 && branchValues["a"] == 1 && branchValues["m"] == -6,"ignore invalid and over-nested actions")
let choiceFallback = StoryChoice(Wire(["platform_action":"jump    13  27","id":12]),index:1,current:9,variables:[:])
check(choiceFallback?.cid == 27 && choiceFallback?.edge == 12,"explicit edge with JUMP fallback for cid")
check(StoryChoice(Wire(["id":14]),index:0,current:9,variables:[:])?.cid == 9,"same file fallback for missing cid")
check(StoryChoice(Wire(["platform_action":"JUMP 32"]),index:0,current:9,variables:[:]) == nil,"invalid edge jump")
check(StoryChoice(Wire(["cid":18,"platform_action":"JUMP 12 17"]),index:0,current:9,variables:[:])?.cid == 18,"explicit cid wins")
let storyRoot = StoryGraph(version:7)
check(storyRoot.params(bv:"BV1234567890",edge:nil)["edge_id"] == nil && storyRoot.params(bv:"BV1234567890",edge:88)["edge_id"] == "88","omit edge on first request")
let edgeFixture = try Wire(data:Data(#"""
{"edge_id":1,"hidden_vars":[{"id_v2":"score","value":3}],"story_list":[{"edge_id":1,"start_pos":1500,"is_current":1},{"edge_id":2,"start_pos":9000}],"edges":{"dimension":{"width":1800,"height":920},"questions":[{"choices":[{"id":66,"is_hidden":1}]},{"id":7,"type":2,"title":"故事","start_time_r":2500,"duration":4000,"pause_video":1,"choices":[{"id":7,"option":"左","x":150,"y":455},{"id":3,"condition":"$score>10"},{"platform_action":"JUMP 2 99","native_action":"$score=$score+2","option":"右","is_default":1,"x":1240,"y":530}]}]}}
"""#.utf8))
let storyEdge = try storyRoot.reading(edgeFixture,cid:10)
let storyQuestion = storyEdge.question!
check(storyQuestion.title == "故事" && storyQuestion.choices.count == 2 && storyQuestion.coordinates,"use first question with eligible choices")
check(storyQuestion.preferred?.edge == 2 && storyQuestion.preferred?.cid == 99,"explicit default branch")
check(storyQuestion.trigger == 4 && storyQuestion.countdown == 4 && storyQuestion.pause,"edge-relative timer and pause")
let nextFixture = Wire(["edge_id":2,"edges":["questions":[["duration":-1,"choices":[["id":120,"condition":"$score==5"]]]]]])
let followingEdge = try storyEdge.reading(nextFixture,cid:99,via:storyQuestion.preferred)
check(followingEdge.variables["score"] == 5 && storyEdge.variables["score"] == 3,"transactional choice")
check(followingEdge.start == 9 && followingEdge.question?.countdown == nil && followingEdge.question?.preferred?.edge == 120,"cached start time and default first option")
check((try? storyEdge.reading(nextFixture,cid:10,via:storyQuestion.preferred)) == nil,"reject mismatched target CID")
check((try? storyEdge.reading(Wire(),cid:99,via:storyQuestion.preferred)) == nil,"failed edge leaves state untouched")
let ending = try followingEdge.reading(Wire(["edge_id":120,"is_leaf":1]),cid:99,via:followingEdge.question?.preferred)
check(ending.question == nil && ending.edge == 120,"leaf ends interaction")
check(Media(Wire(["is_stein_gate":1,"bvid":"BV1234567890"]))?.interactive == true,"interactive detail flag")
// InteractiveVideoChoicePolicyTest, VideoPlaybackViewModel and InteractiveChoiceOverlay.
do {
    check(Media(Wire(["rights":["is_stein_gate":1],"bvid":"BV1234567890"]))?.interactive == true,
          "nested rights also identify interactive content")
    check(Media(Wire(["rights":["is_stein_gate":0],"bvid":"BV1234567890"]))?.interactive != true,
          "ordinary videos are not interactive")
    func prompt(_ offset:Int) -> StoryQuestion {
        let fields:[String:Any] = ["start_time_r":offset,"duration":5000,"pause_video":1,
                                   "choices":[["id":1],["id":2,"is_default":1]]]
        return StoryQuestion(Wire(fields),dimension:Wire(),start:2,current:10,variables:[:])!
    }
    let timed = prompt(3000)
    let last = prompt(-1)
    var state = StoryPresentation()
    check(last.trigger == nil && prompt(-1500).trigger == nil && prompt(0).trigger == 2 && timed.trigger == 5,
          "negative start_time_r waits for the end, zero stays edge-relative")
    check(!state.allows(last,position:0,automatic:true) && !state.allows(last,position:99,automatic:false),
          "neither the monitor nor the detail-page button may preempt the end event")
    check(!state.allows(timed,position:4.999,automatic:true) && state.allows(timed,position:5,automatic:true) &&
          !state.allows(timed,position:.nan,automatic:false),"inclusive timed trigger, rejecting unknown clocks")
    state.didShow(timed)
    check(!state.allows(timed,position:6,automatic:true) && state.allows(timed,position:6,automatic:false),
          "a dismissed timed choice can be reopened without retriggering every tick")
    state.didEnd(visible:nil)
    check(state.allows(timed,position:6,automatic:true) && state.allows(prompt(99999),position:6,automatic:true),
          "offer any pending question once at completion before repeat or auto-next")
    check(state.allows(last,position:6,automatic:true) && last.countdown == 5 && last.preferred?.edge == 2,
          "a graph arriving after playback ended still presents its timed default choice")
    state.didShow(last)
    state.didEnd(visible:nil)
    check(!state.allows(last,position:6,automatic:true) && state.allows(last,position:6,automatic:false),
          "duplicate finish events never reopen a dismissed end choice")
    state.replay()
    check(!state.ended && !state.allows(last,position:0,automatic:true) &&
          state.allows(timed,position:5,automatic:true),"replay starts a new trigger cycle")
    state.didShow(timed)
    state.didEnd(visible:timed.id)
    check(!state.allows(timed,position:6,automatic:true),"finishing with a visible prompt preserves its countdown")
    check(followingEdge.playbackPosition(from:99,to:99) == 9 &&
          followingEdge.playbackPosition(from:10,to:99) == 0,"seek within a CID but reset the clock on a new CID")
    let row = StoryChoiceRows([CGSize(width:72,height:44),CGSize(width:72,height:54),CGSize(width:110,height:44)],width:180)
    check(row.size == CGSize(width:180,height:108) && row.frames.count == 3 &&
          row.frames[0].origin == CGPoint(x:10,y:5) && row.frames[1].minX == 98 && row.frames[2].origin == CGPoint(x:35,y:64),
          "wrap centered buttons in order with spacing and independent row heights")
    let narrow = StoryChoiceRows([CGSize(width:400,height:112)],width:120)
    check(narrow.frames.first?.width == 120 && StoryChoiceRows([],width:nil).size == .zero,
          "a long option or empty group cannot create an endless wrap")
}

let trackOptions = CaptionTrack.read([
    Wire(["lan":"ai-zh","lan_doc":"中文","id":3,"ai_type":1,"subtitle_url":"//aisubtitle.hdslb.com/bfs/subtitle/c.json?a=1"]),
    Wire(["lan":"zh-CN","lan_doc":"官方中文","id":1,"subtitle_url":"http://i0.hdslb.com/bfs/subtitle/a.json?sign=abc"]),
    Wire(["lan":"zh-CN","lan_doc":"官方中文","id":1,"subtitle_url":"https://i0.hdslb.com/bfs/subtitle/a.json?sign=xyz"]),
    Wire(["lan":"en-US","id":2,"subtitle_url":"https://subtitle.bilibili.com/subtitle/b.json"]),
    Wire(["lan":"jp","id":4,"subtitle_url":"https://hdslb.com.example.com/subtitle/c.json"]),
    Wire(["lan":"fr","id":5,"subtitle_url":"https://i0.hdslb.com/a.jpg"])
])
check(trackOptions.count == 3 && trackOptions[0].language == "zh-CN" && trackOptions.last?.ai == true,"order native tracks, strip untrusted hosts and duplicates")
check(trackOptions[0].url?.scheme == "https" && !trackOptions[0].id.contains("sign="),"secure subtitle URL and stable key")
let captionChoice = CaptionTrack.defaults(trackOptions,preferred:"en-US")
check(captionChoice.1?.offline(0).url == nil && captionChoice.1?.offline(0).language == "en-US","offline tracks retain languages only")
check(captionChoice.0?.language == "zh-CN" && captionChoice.1?.language == "en-US","upstream bilingual default")
check(CaptionAuto.chinese.mode(trackOptions.last,nil,muted:false) == .primary,"allow AI Chinese")
check(CaptionAuto.withoutAI.mode(trackOptions.last,captionChoice.1,muted:false) == .secondary,"non-AI second track")
check(CaptionAuto.automatic.mode(trackOptions.last,nil,muted:false) == .off && CaptionAuto.automatic.mode(trackOptions.last,nil,muted:true) == .primary,"muted AI preference")
check(CaptionAuto.on.mode(nil,nil,muted:true) == .off && CaptionAuto.on.mode(captionChoice.0,captionChoice.1,muted:false) == .bilingual,"availability")
check(!CaptionTrack.trusted(URL(string:"https://user@i0.hdslb.com/subtitle/a")!),"do not forward credentials")
let subtitleJSON = Data(#"""
{"body":[{"from":3.3,"to":4,"content":"后"},{"from":1,"to":3.1,"content":"甲乙","words":[{"word":"甲","start":1,"end":1.8},{"text":"乙","start_time":1900,"end_time":3200},{"content":"坏","start":22,"end":24}]},{"from":2.4,"to":2.4,"content":"drop"},{"to":2,"content":"drop"}]}
"""#.utf8)
let subtitleLines = try CaptionDocument.decode(subtitleJSON,name:"test.bcc")
check(subtitleLines.count == 2 && subtitleLines[0].words?.count == 2 && subtitleLines[0].words?.last?.end == 3.1,"time units, word clipping and invalid cues")
check(CaptionDocument.row(subtitleLines,at:3.25)?.text == "甲乙" && CaptionDocument.row(subtitleLines,at:3.3)?.text == "后","fill a short gap only up to the next line")
check(CaptionDocument.row(subtitleLines,at:4.29) == nil && CaptionDocument.row(subtitleLines,at:1.1,delay:0.2) == nil,"subtitle gap limit and positive delay")
let wordFile = try CaptionDocument.encode(subtitleLines,format:.json)
check((try? CaptionDocument.decode(wordFile,name:"words.json")) == subtitleLines,"preserve word timing through JSON export")
let bilingualCues = [Subtitle(start:0.25,end:12.123,text:"你好\nhello"),Subtitle(start:3721.95,end:3723,text:"end")]
for format in CaptionDocument.Format.allCases {
    let encoded = try CaptionDocument.encode(bilingualCues,format:format)
    let decoded = try CaptionDocument.decode(encoded,name:"file."+format.rawValue)
    check(decoded == bilingualCues,"round trip " + format.rawValue)
}
let vttData = try CaptionDocument.encode([Subtitle(start:0,end:2,text:"<a> & b")],format:.vtt)
check((try? CaptionDocument.decode(vttData,name:"caption.vtt"))?.first?.text == "<a> & b","literal WebVTT markup escaping")
let utf16SRT = "\u{feff}1\r\n00:00:01,150 --> 00:00:02,500\r\n字幕一\r\n".data(using:.utf16LittleEndian)!
check((try? CaptionDocument.decode(utf16SRT,name:"demo.srt"))?.first?.text == "字幕一","UTF16 subtitle import")
let vttFile = Data("WEBVTT\n\nNOTE Test\ncomment\n\nA\n00:02.050 --> 00:03.040 align:start\n<b>hi</b>\n".utf8)
check((try? CaptionDocument.decode(vttFile,name:"sample.vtt"))?.first == Subtitle(start:2.05,end:3.04,text:"hi"),"VTT notes, cue ids, settings and styling")
let assFile = Data("[Events]\nFormat: Layer, Start, End, Text\nDialogue: 0,0:00:01.30,0:00:03.70,{\\i1}你,好\\N世界".utf8)
check((try? CaptionDocument.decode(assFile,name:"sample.ass"))?.first == Subtitle(start:1.3,end:3.7,text:"你,好\n世界"),"ASS text and style overrides")
check((try? CaptionDocument.decode(Data("broken".utf8),name:"bad.srt")) == nil,"reject corrupt subtitles")
let oldInventory = try JSONDecoder().decode(CacheInventory.self,from:Data(#"{"requested":{"captions":true,"danmaku":false},"captions":true,"segments":[],"size":33,"expected":0}"#.utf8))
check(oldInventory.availableCaptions == [.legacy] && CacheInventory.subtitleFile(0) == "subtitles.json","legacy offline subtitle file")
var newInventory = CacheInventory(requested:CacheOptions(captions:true))
newInventory.captions = true
newInventory.captionTracks = trackOptions.enumerated().map { $0.element.offline($0.offset) }
let packedInventory = try JSONEncoder().encode(newInventory)
check(!String(decoding:packedInventory,as:UTF8.self).contains("sign="),"no expiring links in offline inventory")
let restoredTracks = try JSONDecoder().decode(CacheInventory.self,from:packedInventory).availableCaptions
check(restoredTracks.count == 3 && restoredTracks.last?.file == 2 && restoredTracks.allSatisfy { $0.url == nil },"offline multitrack inventory roundtrip")

let dashFixture = try Wire(data:Data(#"""
{"cur_language":"en","ai_audio":{"items":[{"lang_code":"en","lang_doc":"English"},{"lang_code":"en"},{"lang_code":"en&x=1"},{"lang_code":"zh-Hans"}]},
"dash":{"video":[
{"id":80,"codecs":"hvc1.1","bandwidth":400,"baseUrl":"https://v.test/h"},
{"id":80,"codecs":"HEV1.2","bandwidth":200,"baseUrl":"https://v.test/l"},
{"id":80,"codecs":"hev1","baseUrl":"https://v.test/unknown"},
{"id":80,"codecs":"avc1","bandwidth":550,"baseUrl":"https://v.test/a"},
{"id":80,"codecs":"av01","bandwidth":120,"baseUrl":"https://v.test/av1"},
{"id":126,"codecs":"dvhe.5","baseUrl":"https://v.test/dv"},
{"id":116,"codecs":"vp09","baseUrl":"https://v.test/vp9"}],
"audio":[
{"id":30280,"codecs":"mp4a.40.2","bandwidth":192000,"baseUrl":"https://v.test/192"},
{"id":30280,"codecs":"mp4a.40.2","bandwidth":180000,"baseUrl":"https://v.test/180"},
{"id":30216,"bandwidth":64000,"baseUrl":"https://v.test/64"},
{"id":0,"bandwidth":900000,"baseUrl":"https://v.test/invalid"},
{"id":30232,"baseUrl":""}],
"dolby":{"type":1,"audio":[{"id":30255,"codecs":"E_AC_3","bandwidth":768000,"baseUrl":"https://v.test/atmos"}]},
"flac":{"audio":{"id":30251,"codecs":"fLaC","bandwidth":900000,"baseUrl":"https://v.test/lossless"}}}}
"""#.utf8))
let allStreams = try Streams(dashFixture,available:Set(VideoCodec.allCases))
check(Pai.audioQuality.count == 6 && Pai.audioQuality[30216] == "64K" && Pai.audioQuality[30251] == "Hi-Res无损","audio options extracted from upstream")
check(allStreams.languages.map(\.id) == ["en","zh-Hans"] && allStreams.language == "en","retain available languages and reject invalid or repeated IDs")
check(allStreams.choices.map(\.id) == [126,80] && allStreams.select(80).url.lastPathComponent == "l","HEVC family, lower known bandwidth, exclude unsupported codecs")
check(allStreams.alternatives(for:allStreams.select(80)).map { $0.url.lastPathComponent } == ["h","unknown","a","av1"],"same quality alternatives without repeats")
let limitedStreams = try Streams(dashFixture,preference:TrackPreference(first:.av1,second:.avc),available:[.hevc,.avc])
check(limitedStreams.choices.count == 1 && limitedStreams.select(127).codec == "avc1","skip unsupported DV and AV1, use secondary codec")
let av1Streams = try Streams(dashFixture,preference:TrackPreference(first:.av1,second:.avc),available:[.av1,.hevc,.avc])
check(av1Streams.select(80).codec == "av01","AV1 when supported and requested")
check(allStreams.sounds.map(\.id) == [30251,30255,30280,30216],"distinct playable audio sorted by family and bitrate")
check(allStreams.selection(-1).sound?.track.url.lastPathComponent == "192","auto retains best ordinary audio")
check(allStreams.selection(30216).sound?.id == 30216 && allStreams.selection(30216,rate:3).reason == nil,"exact ordinary track survives fast playback")
check(allStreams.selection(30250).sound?.id == 30255 && allStreams.selection(30250).reason == nil,"equivalent Dolby ID")
check(allStreams.selection(30251,rate:1.5).sound?.kind == .lossless,"allow lossless at threshold")
check(allStreams.selection(30251,rate:1.51).sound?.id == 30280 && allStreams.selection(30251,rate:1.51).reason == .speed,"fall back above threshold")
check(allStreams.selection(30250,rate:2).reason == .speed && allStreams.selection(30255,rate:1).sound?.id == 30255,"restore Dolby after reducing speed")
check(allStreams.selection(12345).sound?.id == 30280 && allStreams.selection(12345).reason == .unavailable,"unavailable raw ID falls back to ordinary")
check(TrackPreference.requested(-2,last:9876) == 9876 && TrackPreference.requested(-2,last:-2) == -1 && TrackPreference.requested(30216,last:30251) == 30216,"follow last or use concrete setting")
let oddTracks = try Streams(Wire(data:Data(#"""
{"dash":{"video":[{"id":80,"baseUrl":"https://v.test/v"}],"audio":[{"id":902,"codecs":"ec3","baseUrl":"https://v.test/e"},{"id":906,"codecs":"mp4a","baseUrl":"https://v.test/m"}],
"dolby":{"type":0,"audio":[{"id":30250,"baseUrl":"https://v.test/hidden"}]},"flac":{"audio":{"id":900,"baseUrl":"https://v.test/f"}}}}
"""#.utf8)))
check(oddTracks.sounds.map(\.id) == [900,902,906],"exclude disabled Dolby, retain raw identifiers")
check(oddTracks.selection(900,rate:2).sound?.id == 906 && oddTracks.selection(900).sound?.id == 900,"noncanonical FLAC restores correctly")
check(oddTracks.selection(30251).sound?.id == 902 && oddTracks.selection(30251).reason == .unavailable,"missing Hi-Res falls back to Dolby")
check(oddTracks.selection(902,rate:2).reason == .speed,"Dolby codec on noncanonical raw identifier")
let premiumOnly = try Streams(Wire(["dash":["video":[["id":64,"baseUrl":"https://v.test/v"]],"audio":[["id":30251,"baseUrl":"https://v.test/f"]]]]))
check(premiumOnly.selection(-1).sound == nil && premiumOnly.selection(-1).reason == .noTrack,"do not enable a premium track implicitly")
check(Streams.Sound(Wire(["id":30250,"codecs":"mp4a","baseUrl":"https://v.test/a"]))?.kind == .standard,"a raw Dolby ID cannot turn AAC into Dolby")
for blocked in [Wire(["v_voucher":"private"]),Wire(["video_info":["v_voucher":"private"]])] {
    do { try Streams.requireAccess(blocked); check(false,"must not retry challenge as legacy") }
    catch let failure as Failure { check(failure.code == -352 && !failure.message.contains("private"),"challenge before media fallback") }
}
let restoredOptions = try JSONDecoder().decode(CacheOptions.self,from:Data(#"{"captions":false,"danmaku":false}"#.utf8))
check(restoredOptions.preference == nil,"queued downloads predate track preferences")
let manualOption = CacheOptions(preference:TrackPreference(first:.av1,second:.avc,audio:30251))
let savedOption = try JSONDecoder().decode(CacheOptions.self,from:JSONEncoder().encode(manualOption))
check(savedOption.preference?.audio == 30251 && savedOption.preference?.first == .av1,"queued downloads retain selection")
let trackProfile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"firstCodec":"av01","secondCodec":"av01","defaultAudio":30251,"lastAudio":30216}}}"#.utf8))
check(trackProfile["defaultAudio"] as? Int == 30251 && trackProfile["secondCodec"] as? String == "avc1" && trackProfile["lastAudio"] == nil,"validate codec and audio profile")

check([Endpoint.sendSmsCodeByApp,Endpoint.loginBySmsApp,Endpoint.loginByPasswordApp].allSatisfy { $0.post && $0.url.hasPrefix("https://passport.bilibili.com/x/passport-login/") },"HD passport endpoints")
let hdProfile = HDLogin(model:"iPhone",system:"iOS27.1",buvid:"unit-test",identifier:"fixture",millis:123456)
let hdNoProof = try hdProfile.send(region:region,phone:"13300000000",proof:nil)
check(hdNoProof["cid"] == "86" && hdNoProof["ts"] == "123" && hdNoProof["recaptcha_token"] == nil && hdNoProof["login_session_id"]?.count == 32,"HD country code and challenge-free first request")
check(hdNoProof["device_id"] == nil && hdNoProof["sign"]?.count == 32,"minimal SMS send parameters")
let demoProof = ["token":"fixture","challenge":"challenge","validate":"verified","seccode":"code"]
let hdWithProof = try hdProfile.send(region:region,phone:"13300000000",proof:demoProof)
check(hdWithProof["gee_challenge"] == "challenge" && hdWithProof["recaptcha_token"] == "fixture" && hdWithProof["sign"] != hdNoProof["sign"],"HD user verification proof for SMS")
check((try? hdProfile.send(region:region,phone:"13300000000",proof:["token":"incomplete"])) == nil,"reject partial proofs")
check((try? hdProfile.send(region:region,phone:"123",proof:nil)) == nil,"validate region before sending")
let hdSMS = try hdProfile.sms(region:region,phone:"13300000000",code:"000007",ticket:"demo",encrypted:"abc+/=")
check(hdSMS["cid"] == "86" && hdSMS["code"] == "000007" && hdSMS["captcha_key"] == "demo","HD SMS preserves leading zeroes")
check(hdSMS["device_name"] == "iPhone" && hdSMS["device_platform"] == "iOS27.1" && hdSMS["device_id"] == hdSMS["bili_local_id"],"truthful device model and consistent local identity")
check(hdSMS["dt"] == "abc%2B%2F%3D" && hdSMS["from_url"] == "bilibili%3A%2F%2Fuser_center%2Fmine","pre-encode HD fields")
check((try? hdProfile.sms(region:region,phone:"13300000000",code:"123456",ticket:"",encrypted:"test")) == nil,"do not submit expired SMS ticket")
check(Passport.component("a b*~+") == "a%20b*%7E%2B","HD form escaping differs from WBI")
let hdDeviceValue = try Passport.encryptedDeviceValue(Wire(["key":keyData.base64EncodedString()]))
check(Data(base64Encoded:hdDeviceValue)?.count == 256,"HD one-time device credential uses RSA")
check((try? Passport.encrypt("sample",publicKey:Wire(["key":keyData.base64EncodedString()]))) == nil,"password requires server salt")
let loginPasswordForm = try hdProfile.password(username:" person ",cipher:encrypted,encrypted:hdDeviceValue,proof:demoProof)
check(loginPasswordForm["username"] == "person" && loginPasswordForm["password"] == encrypted && loginPasswordForm["password"] != "sample","submit only encrypted password")
check(loginPasswordForm["gee_validate"] == "verified" && loginPasswordForm["gee_seccode"] == "code" && loginPasswordForm["permission"] == "ALL","HD password proof mapping")
let loginCheckURL = "https://passport.bilibili.com/h5/security?recaptcha_token=abcd%2B123&gee_gt=c&gee_challenge=t%3D"
check(HDChallenge.read(loginCheckURL)?["token"].text == "abcd+123" && HDChallenge.read(loginCheckURL)?["geetest"]["challenge"].text == "t=","HD captcha URL decode")
check(HDChallenge.read(loginCheckURL+"&gee_gt=duplicate") == nil && HDChallenge.read(loginCheckURL.replacingOccurrences(of:"passport.",with:"user@passport.")) == nil,"reject ambiguous captcha parameters")
check(HDChallenge.read(loginCheckURL.replacingOccurrences(of:"bilibili.com",with:"bilibili.com.test")) == nil && HDChallenge.read(loginCheckURL+"&foo=bar") != nil,"captcha URLs restricted to official hosts")
let manualProofRequest = Wire(["code":-105,"data":["url":loginCheckURL]])
do { try HDChallenge.check(manualProofRequest,sending:false,proved:false); check(false,"HD challenge not shown") }
catch let step as HDChallenge { check(step.data?["token"].text == "abcd+123","manual password challenge requested") }
do { try HDChallenge.check(manualProofRequest,sending:false,proved:true); check(false,"prevent repeated proof submission") }
catch is Failure { check(true,"challenge again requires new user action") }
do { try HDChallenge.check(Wire(["code":0,"data":["captcha_key":""]]),sending:true,proved:false); check(false,"missing ticket not sent") }
catch let step as HDChallenge { check(step.data == nil,"request fallback challenge if key missing") }
try HDChallenge.check(Wire(["code":0,"data":["captcha_key":"ok"]]),sending:true,proved:false)
check((try? HDChallenge.check(Wire(),sending:false,proved:false)) == nil,"reject missing passport status")

check(OfflineNames.clean(" .A/:*?__B  片段... ") == "A_B 片段","sanitize unsafe title and repeated spaces")
check(OfflineNames.clean(".....") == "" && OfflineNames.clean("../x\\..") == "x","no path traversal through export titles")
check(OfflineNames.clean(String(repeating:"你",count:200)).utf8.count == 159,"bound export names without splitting characters")
var safeExports = OfflineNames()
var namedEpisode = batch[0]
namedEpisode.title = "片段"; namedEpisode.name = "作者"
let safeBase = safeExports.media(namedEpisode,quality:"720P")
check(safeBase == "片段_作者_720P" && safeExports.media(namedEpisode,quality:"720P") == "片段_作者_720P (2)","stable duplicate file names")
check(safeExports.subtitle(base:safeBase,track:trackOptions[0],count:2) == safeBase+".zh-CN.srt","language suffix when bilingual")
check(safeExports.subtitle(base:safeBase,track:trackOptions[0],count:2) == safeBase+".zh-CN (2).srt","duplicated subtitles retain extension")
check(safeExports.subtitle(base:safeBase,track:trackOptions[0],count:1) == safeBase+".srt","single subtitle title")
check(OfflineNames.separate(video:"DVHE",audio:"aac") && OfflineNames.separate(video:"video/dolby-vision",audio:"mp4a"),"preserve Dolby Vision tracks")
check(OfflineNames.separate(video:"avc1",audio:"ec-3") && OfflineNames.separate(video:"avc1",audio:"flac"),"non-AAC stays split")
check(!OfflineNames.separate(video:"hvc1",audio:"aac ") && !OfflineNames.separate(video:"avc1",audio:"audio/mp4a-latm"),"AAC media remux allowed")
let sampleDir = URL(fileURLWithPath:"Android/app/src/debug/assets",isDirectory:true)
let splitTestArchive = URL(fileURLWithPath:"build/split-\(UUID().uuidString).zip")
let sourceVideo = sampleDir.appendingPathComponent("player_speed_video.mp4")
let sourceSound = sampleDir.appendingPathComponent("player_speed_standard.m4a")
try DownloadArchive.write(video:sourceVideo,audio:sourceSound,to:splitTestArchive)
check((try? DownloadArchive.write(video:sourceVideo,audio:sourceSound,to:splitTestArchive)) == nil,"never overwrite an existing archive")
let damagedArchive = splitTestArchive.appendingPathExtension("incomplete")
check((try? DownloadArchive.write(video:sourceVideo,audio:sampleDir.appendingPathComponent("missing"),to:damagedArchive)) == nil && !FileManager.default.fileExists(atPath:damagedArchive.path),"remove interrupted export")
let py = Process()
py.executableURL = URL(fileURLWithPath:"/usr/bin/env")
py.arguments = ["python3","-c",#"""
import sys,zipfile,pathlib
with zipfile.ZipFile(sys.argv[1]) as z:
    assert z.namelist() == ['video.mp4','audio.m4a']
    assert z.testzip() is None
    for index,name in enumerate(z.namelist()):
        assert z.getinfo(name).compress_type == zipfile.ZIP_STORED
        assert z.read(name) == pathlib.Path(sys.argv[index+2]).read_bytes()
"""#,splitTestArchive.path,sourceVideo.path,sourceSound.path]
try py.run()
py.waitUntilExit()
check(py.terminationStatus == 0,"independent ZIP integrity and byte comparison for BiliPai media")
try FileManager.default.removeItem(at:splitTestArchive)

check(PictureUse.letter.limit == 1 && PictureUse.comment.limit == 9 && PictureUse.dynamic.limit == 18,"upstream picture counts")
check(PictureUse.maxBytes == 15*1024*1024 && PictureUse.letter.endpoint.url == PictureUse.comment.endpoint.url,"BFS image limits and shared endpoint")
let imPhoto = try ImageForm(bytes:Data([1,2,3]),use:.letter,csrf:"testcsrf")
let imBody = String(decoding:imPhoto.body,as:UTF8.self)
check(imBody.contains("name=\"file_up\"; filename=\"image.jpg\"") && imBody.contains("image/jpeg\r\n\r\n") && imBody.hasSuffix("--\(imPhoto.boundary)--\r\n"),"private multipart file")
check(!imBody.contains("name=\"category\"") && imBody.contains("\r\n\r\nim\r\n") && imBody.contains("testcsrf"),"private image purpose and CSRF")
let publicPhoto = try ImageForm(bytes:Data([4]),use:.dynamic,csrf:"testcsrf")
let publicBody = String(decoding:publicPhoto.body,as:UTF8.self)
check(publicBody.contains("name=\"category\"") && publicBody.contains("\r\n\r\ndaily\r\n") && publicBody.contains("\r\n\r\nnew_dyn\r\n"),"public image purpose")
check((try? ImageForm(bytes:Data(),use:.comment,csrf:"abc")) == nil && (try? ImageForm(bytes:Data([1]),use:.letter,csrf:"")) == nil,"reject empty image and missing CSRF")
check((try? ImageForm(bytes:Data(count:PictureUse.maxBytes+1),use:.dynamic,csrf:"abc")) == nil,"reject oversized picture")
let bfsImage = try UploadedPicture(Wire(["image_url":"//i0.hdslb.com/bfs/album/example.jpg","image_width":320,"image_height":123,"img_size":37.5]))
check(bfsImage.url.hasPrefix("https://") && bfsImage.size == 37.5,"validated upload receipt")
check((try? UploadedPicture(Wire(["image_url":"https://i0.hdslb.com.test/image","image_width":2,"image_height":2]))) == nil,"reject untrusted upload receipts")
check((try? UploadedPicture(Wire(["image_url":"https://i0.hdslb.com/image","image_width":0,"image_height":2]))) == nil,"reject invalid image dimensions")
let photoContent = try bfsImage.message()
let photoJSON = try Wire(data:Data(photoContent.utf8))
check(photoJSON["original"].yes && photoJSON["width"].int == 320 && photoJSON["size"].real == 37.5 && photoJSON["imageType"].text == "jpeg","private image content")
let mediaLetter = Letter(Wire(["msg_key":"902000000000000011","msg_seqno":44,"sender_uid":66,"msg_type":2,"content":photoContent]))!
check(mediaLetter.image == bfsImage.url && mediaLetter.mayWithdraw(user:66) && !mediaLetter.mayWithdraw(user:32),"withdraw own picture only")
let erasedLetter = Letter(Wire(["msg_key":"123","sender_uid":66,"msg_type":2,"msg_status":1,"content":photoContent]))!
check(erasedLetter.withdrawn && erasedLetter.image.isEmpty && erasedLetter.url == nil && !erasedLetter.mayWithdraw(user:66),"withdrawn pictures have no media")
let noKeyLetter = Letter(Wire(["sender_uid":66,"msg_seqno":44,"msg_type":1,"content":sampleContent]))!
check(!noKeyLetter.mayWithdraw(user:66) && noKeyLetter.id == "seq-44","never withdraw using sequence number")
let recallEvent = Letter(Wire(["msg_type":5,"sender_uid":66,"msg_key":"9000000000001","content":mediaLetter.key]))!
let mergedLetters = Letter.applyWithdrawals([recallEvent,mediaLetter,noKeyLetter])
check(mergedLetters.count == 2 && mergedLetters.first?.withdrawn == true && mergedLetters.first?.image == "" && mergedLetters.last?.text == sampleText,"withdrawal events update matching key only")
let commentPics = try UploadedPicture.comments([bfsImage])!
let commentJSON = try Wire(data:Data(commentPics.utf8))
check(commentJSON.list.first?["img_src"].text == bfsImage.url && commentJSON.list.first?["img_width"].int == 320,"image comment fields")
check((try? UploadedPicture.comments(Array(repeating:bfsImage,count:10))) == nil,"reject too many comment images")
let attachmentSubject = Subject(id:"44",type:1)
let publishedComment = attachmentSubject.post("",root:nil,parent:nil,pictures:commentPics,sync:true)
check(publishedComment["pictures"] == commentPics && publishedComment["sync_to_dynamic"] == "1","explicit share for picture comment")
check(attachmentSubject.post("a",root:"1",parent:"2",sync:true)["sync_to_dynamic"] == nil && attachmentSubject.post("a",root:nil,parent:nil)["sync_to_dynamic"] == nil,"never automatically share or share replies")
let picturePost = try Wire(data:PostBody.build("",user:1,repost:nil,title:" 标题 ",pictures:[bfsImage]))
let pictureRequest = picturePost["dyn_req"]
check(pictureRequest["scene"].int == 2 && pictureRequest["pics"].list.first?["img_size"].real == 37.5,"dynamic image scene")
check(pictureRequest["content"]["title"].text == "标题" && pictureRequest["content"]["contents"].list.first?["raw_text"].text == " ","pure image dynamic fallback")
check((try? PostBody.build("hi",user:1,repost:"2",pictures:[bfsImage])) == nil && (try? PostBody.build("a",user:1,repost:nil,pictures:Array(repeating:bfsImage,count:19))) == nil,"do not attach images to reposts or exceed upstream count")
check((try? PostBody.build("a",user:1,repost:nil,title:String(repeating:"字",count:21))) == nil,"dynamic title limit")

let mailSystemData = Wire([["id":315,"cursor":"90000000000000333","content":#"{"web":"公告 #{规则}{https://www.bilibili.com/read/cv21}","app":"other"}"#] as [String:Any]])
let mailSystem = Mailbox.system.parse(mailSystemData)
let mailRow = mailSystem.items[0]
check(mailRow.content == "公告 #{规则}{https://www.bilibili.com/read/cv21}", "system content uses web string")
check(mailSystem.next?["cursor"] == "90000000000000333", "system server cursor advances on short pages")
let mailRead = try Notice.readFields(mailRow.cursor,token:"test")
check(mailRead["cursor"] == "90000000000000333" && mailRead["has_up"] == "0" && mailRead["csrf"] == "test", "system read cursor")
let mailDelete = try Wire(data:mailRow.systemDeletion(token:"test"))
check(mailDelete["ids"].list.map(\.int) == [315] && mailDelete["station_ids"].list.isEmpty, "deleting uses row ID, never read cursor")
check(mailDelete["mobi_app"].text == "android" && mailDelete["type"].int == 4 && mailDelete["csrf"].text == "test", "system deletion envelope")
let cursorOnly = Notice(Wire(["cursor":"345"]),box:.system)!
check((try? cursorOnly.systemDeletion(token:"test")) == nil && (try? mailRow.deletion()) == nil, "reject deletion with missing id or wrong endpoint")
check((try? Notice.readFields(0,token:"test")) == nil && (try? mailRow.systemDeletion(token:"")) == nil, "missing read position or token")
let linkedText = NoticeText.parse(mailRow.content + " av1234 BV1xx411c7XD")
check(String(linkedText.characters) == "公告 规则 av1234 BV1xx411c7XD", "system link label")
check(linkedText.runs.compactMap { $0.link?.path } == ["/read/cv21","/video/av1234","/video/BV1xx411c7XD"], "system link destinations")
check(NoticeText.resolve(#"https:\/\/www.bilibili.com\/?x=1\u0026y=2"#)?.query == "x=1&y=2", "escaped link")
check(NoticeText.resolve("javascript:alert(1)") == nil && NoticeText.resolve("http://example.com@host.com") == nil, "invalid scheme or user info")
let doubleLike = Mailbox.like.parse(Wire(["latest":["items":[["id":55,"notice_state":1]]],"total":["items":[["id":55]]]]))
check(doubleLike.items.count == 2 && doubleLike.items[0].id != doubleLike.items[1].id && doubleLike.items[0].muted, "same card id is valid in both like buckets")
let muteFields = try doubleLike.items[0].preference(mute:true)
let enableFields = try doubleLike.items[1].preference(mute:false)
check(muteFields["tp"] == "0" && muteFields["notice_state"] == "1" && enableFields["notice_state"] == "0", "like reminder state")
check(muteFields["id"] == "55" && enableFields["id"] == "55", "both like buckets use the numeric server id")
for (box,tp) in [(Mailbox.reply,"1"),(.like,"0"),(.at,"2")] {
    let fields = try Notice(Wire(["id":85]),box:box)!.deletion()
    check(fields["tp"] == tp && fields["id"] == "85", "feed delete type " + tp)
}
let likePage = Wire(["items":[["user":["mid":"122","nickname":"小明"],"like_time":111] as [String:Any]],"page":["is_end":false]] as [String:Any])
let firstLikes = LikeRecord.parse(likePage,page:1,last:0)
check(firstLikes.items.first?.profile.name == "小明" && firstLikes.next == ["pn":"2","last_mid":"122"], "like detail continuation")
check(LikeRecord.parse(likePage,page:2,last:122).next == nil && LikeRecord.parse(Wire(),page:1,last:0).next == nil, "like detail stops on repeated cursor")
let newContact = Conversation(contact:firstLikes.items[0].profile)!
check(newContact.sessionFields == ["talker_id":"122","session_type":"1"] && newContact.name == "小明", "person conversation fields")
check(Endpoint.removeSession.post && Endpoint.removeSession.url.contains("api.vc.bilibili.com") && Endpoint.deleteSystemNotice.post && !Endpoint.updateSystemNoticeCursor.post, "pinned notification endpoints")

let feedLocation = NoticeDestination(Wire(["business_id":1,"subject_id":"3333","root_id":42,"target_id":42,"source_id":201,"native_uri":"?comment_secondary_id=99"]))
check(feedLocation.comment?.requested == 99 && feedLocation.comment?.root == 42, "feed root and fallback target")
let feedWithoutRoot = NoticeDestination(Wire(["business":"动态","subject_id":3333,"source_id":201]))
check(feedWithoutRoot.comment?.target == 201 && feedWithoutRoot.comment?.subject.type == 17, "preserve child without root")
let feedDirect = NoticeDestination(Wire(["native_uri":"bilibili://comment/detail/12/444/18?comment_id=201"]))
check(feedDirect.comment?.subject.id == "444" && feedDirect.comment?.target == 201 && feedDirect.comment?.root == 18, "native detail path and query")
let feedDM = NoticeDestination(Wire(["business_id":1,"subject_id":321,"target_id":"123","native_uri":"bilibili://video/321?dm_progress=8199"]))
check(feedDM.comment == nil && feedDM.second == 8 && feedDM.videoFields["aid"] == "321", "danmaku milliseconds are not comment IDs")
let feedDMZero = NoticeDestination(Wire(["uri":"https://www.bilibili.com/video/BV1xx411c7XD?dm_progress=0","subject_id":333,"root_id":45]))
check(feedDMZero.second == 0 && feedDMZero.comment == nil && feedDMZero.bv == "BV1xx411c7XD", "first frame danmaku link")
check(NoticeDestination(Wire(["uri":"https://evil.invalid/video/av12?dm_progress=1"])).canPlay == false, "untrusted host is not a video")
check(NoticeDestination(Wire(["business":"视频弹幕","subject_id":99,"source_id":333])).comment == nil, "explicit danmaku no comment")
check(NoticeDestination(Wire(["subject_id":333,"target_id":9])).comment == nil, "unknown comment business")
let testFloor = feedLocation.comment!
func sampleReplyLocation(_ id:Int,_ root:Int,_ parent:Int,_ type:Int = 1,_ oid:Int = 3333) -> Wire {
    Wire(["root":["rpid":id,"oid":oid,"type":type,"root":root,"parent":parent,"content":["message":"sample"]] as [String:Any]])
}
let resolvedChild = try testFloor.verify(sampleReplyLocation(99,44,88),id:99)
check(resolvedChild.root == 44 && resolvedChild.entry.id == "99", "server root beats stale route and intermediate parent")
check(testFloor.fields(99) == ["oid":"3333","type":"1","root":"99"], "query the exact target itself")
let resolvedFloor = try testFloor.verify(sampleReplyLocation(44,0,0),id:44)
check(resolvedFloor.root == 44, "confirmed first level")
for wrong in [sampleReplyLocation(99,0,88),sampleReplyLocation(99,-1,0),sampleReplyLocation(101,44,88),
              sampleReplyLocation(99,44,88,12),sampleReplyLocation(99,44,88,1,500),sampleReplyLocation(99,99,0),Wire()] {
    check((try? testFloor.verify(wrong,id:99)) == nil, "reject missing or mismatched target")
}
let aicuSample = AicuEntry(id:"201",text:"样本",time:20,object:"3333",type:17,root:"")
check(CommentAnchor(aicu:aicuSample,category:.replies)?.requested == 201, "Aicu unresolved root")
check(CommentAnchor(aicu:aicuSample,category:.video) == nil, "Aicu danmaku never enters reply flow")
check(CommentAnchor(aicu:AicuEntry(id:"100",text:"",time:0,object:"123",type:11),category:.replies) == nil, "legacy image id is not a dynamic id")

check(Pai.startTimeoutMS == 5000 && Pai.stallTimeoutMS == 10000 && Pai.startupBufferMS == 500, "BiliPai buffering thresholds")
var stallPolicy = StallWatch()
func selectBackup(_ now:Double,_ buffer:Double = 0,playing:Bool = true,alternative:Bool = true) -> Bool {
    stallPolicy.check(now:now,waiting:true,wantsPlay:playing,advanced:false,forward:buffer,hasAlternative:alternative)
}
check(!selectBackup(0) && !selectBackup(4.999), "do not switch prematurely")
check(!selectBackup(5,0.501) && selectBackup(6,0.5), "startup threshold includes 500ms")
check(!selectBackup(10) && !selectBackup(17,playing:false), "pause cancels timeout")
check(!selectBackup(30) && !selectBackup(33) && !selectBackup(39,alternative:false), "never switch without another candidate")
check(!stallPolicy.check(now:40,waiting:false,wantsPlay:true,advanced:true,forward:1,hasAlternative:true), "rendered frame starts normal playback")
check(!selectBackup(41) && !selectBackup(46) && !selectBackup(50.99), "mid-play stall uses longer threshold")
check(!selectBackup(51,0.01) && selectBackup(52), "do not discard forward buffered media")
check(!selectBackup(60) && !selectBackup(59) && !selectBackup(61), "negative elapsed time restarts wait")
check(!selectBackup(70,Double.nan) && !selectBackup(80), "invalid buffer length cannot choose host")
let mediaTimeout = NSError(domain:NSURLErrorDomain,code:NSURLErrorTimedOut)
let wrappedMediaError = NSError(domain:"AVFoundationErrorDomain",code:-11800,userInfo:[NSUnderlyingErrorKey:mediaTimeout])
check(SourceRecovery.classify(status:0,error:wrappedMediaError) == .network, "underlying network error")
check(SourceRecovery.classify(status:0,error:NSError(domain:"AVFoundationErrorDomain",code:-11833)) == .other, "decoder error does not renew playback")
check(SourceRecovery.classify(status:403,error:nil) == .network, "expired media gets new playurl once")
for status in [401,412,429,451] {
    check(SourceRecovery.classify(status:status,error:wrappedMediaError) == .denied, "do not retry platform restriction \(status)")
}
// PlaybackCdnFallbackPolicyTest (697). No media requests or signed URL persistence.
do {
    let host = "https://upos-hz-mirrorakam.akamaized.net"
    let path = "/upgcxcode/77/57/44484985777/44484985777-1-30032.m4s"
    let video = URL(string:host + path + "?e=old")!
    let signed = URL(string:host.uppercased() + path + "?e=new#t=5")!
    let alternate = URL(string:"https://upos-sz-mirrorcosov.bilivideo.com" + path + "?e=new")!
    let audio = URL(string:host + path.replacingOccurrences(of:"30032",with:"30232") + "?e=new")!
    let part = "BV1bY4y1v7Mb#41"
    let session = UUID()
    var files = MissingMediaFiles()
    files.begin(part:part,session:session)
    func report(_ status:Int,_ url:URL?) -> MissingMediaFiles.Report {
        .init(code:status,uri:url?.absoluteString)
    }
    for status in [0,401,412,429,451,500,503,NSURLErrorTimedOut] {
        files.record(main:report(status,video),separate:nil,video:video,audio:audio,listen:false)
    }
    files.record(main:report(404,alternate),separate:report(567,nil),video:video,audio:audio,listen:false)
    check(files.alternatives([signed,alternate,audio]) == [signed,alternate,audio],
          "unrelated status, redirected URL and missing URI must not exclude a media file")
    files.record(main:report(567,video),separate:nil,video:video,audio:audio,listen:false)
    files.begin(part:part,session:session)
    check(files.preferred([signed,alternate]) == [alternate] && files.alternatives([audio]) == [audio],
          "a re-signed missing picture on one mirror leaves its sound and the other mirror available")
    check(files.preferred([video,signed]) == [video,signed] && files.alternatives([video,signed]).isEmpty,
          "keep an all-missing fresh list for finite recovery without cycling its failed aliases")
    let encoded = URL(string:host + "/media/a%2Fb.m4s")!
    let decoded = URL(string:host + "/media/a/b.m4s")!
    files.record(main:nil,separate:report(404,encoded),video:alternate,audio:encoded,listen:false)
    check(files.alternatives([encoded,decoded,alternate]) == [decoded,alternate],
          "audio errors use the raw path and preserve the current video")
    files.record(main:report(403,audio),separate:nil,video:alternate,audio:audio,listen:true)
    check(files.alternatives([audio,alternate]) == [alternate],"listen mode maps the main item to its audio URL")
    files.begin(part:"BV1bY4y1v7Mb#42",session:session)
    check(files.alternatives([signed,audio,encoded]) == [signed,audio,encoded],"another part gets independent mirrors")
    files.record(main:report(403,video),separate:report(404,audio),video:video,audio:audio,listen:false)
    check(files.alternatives([signed,audio,alternate]) == [alternate],"simultaneous failed items use their own statuses")
    files.begin(part:"BV1bY4y1v7Mb#42",session:UUID())
    check(files.alternatives([signed,audio]) == [signed,audio],"account session changes clear missing media memory")
}
// NextContinuationPreheaterTest. These fixtures never start a URL task.
do {
    check(NextContinuation.delay(duration:60,position:0,speed:1) == 35 &&
          NextContinuation.delay(duration:60,position:0,speed:2) == 17.5 &&
          NextContinuation.delay(duration:60,position:45,speed:1) == 0,"preheat lead uses media time and playback speed")
    check(NextContinuation.delay(duration:9.99,position:2,speed:1) == nil &&
          NextContinuation.delay(duration:60,position:59,speed:1) == nil &&
          NextContinuation.delay(duration:60,position:0,speed:.nan) == 35,"skip short and finished items, handle invalid speed")
    func link(_ wifi:Bool = true,_ cellular:Bool = false,_ expensive:Bool = false,_ limited:Bool = false) -> Bool {
        NextContinuation.allowsNetwork(connected:true,wifi:wifi,cellular:cellular,expensive:expensive,constrained:limited)
    }
    check(link() && !link(false) && !link(true,true) && !link(true,false,true) && !link(true,false,false,true),
          "only unmetered Wi-Fi can warm the next video")
    func canWarm(_ mask:Int) -> Bool {
        NextContinuation.allowed(enabled:mask & 1 == 0,privateMode:mask & 2 != 0,lowPower:mask & 4 != 0,
            audioOnly:mask & 8 != 0,portrait:mask & 16 != 0,slow:mask & 32 != 0)
    }
    check(canWarm(0) && (1...63).allSatisfy { !canWarm($0) },"opt-in, privacy, power, audio, portrait and slow network gates")
    let source = Media(Wire(["bvid":"BV1bY4y1v7Mb","cid":41,"title":"Part"]))!
    let queued = Media(Wire(["bvid":"BV17x411w7KC","title":"Queue"]))!
    check(NextContinuation.planned(.part(42),queued:queued) == .stop &&
          NextContinuation.planned(.repeatCurrent,queued:queued) == .stop &&
          NextContinuation.planned(.part(42),queued:nil) == .part(42),"queue takes precedence when the last P would loop")
    check(NextContinuation.retryDelay(failures:1,remaining:7) == 2 &&
          NextContinuation.retryDelay(failures:1,remaining:4) == nil &&
          NextContinuation.retryDelay(failures:2,remaining:24) == nil,"bounded tail retry without last-second work")
    check(NextContinuation.reopenRestricted(restricted:true,status:-1020,network:true,denied:false) &&
          !NextContinuation.reopenRestricted(restricted:false,status:0,network:true,denied:false) &&
          !NextContinuation.reopenRestricted(restricted:true,status:403,network:true,denied:false) &&
          !NextContinuation.reopenRestricted(restricted:true,status:0,network:true,denied:true),
          "only a warmed item can return once to ordinary playback after a network restriction")
    let part = NextContinuation.target(source:source,action:.part(42),entries:[],queued:nil)
    check(part?.bv == source.bv && part?.cid == 42 &&
          NextContinuation.target(source:source,action:.entry(0),entries:[queued],queued:nil) == queued &&
          NextContinuation.target(source:source,action:.stop,entries:[],queued:queued) == queued,"explicit parts, collections and CID-less queues")
    check(NextContinuation.target(source:source,action:.part(41),entries:[],queued:nil) == nil &&
          NextContinuation.target(source:source,action:.stop,entries:[queued],queued:nil) == nil &&
          NextContinuation.target(source:source,action:.repeatCurrent,entries:[],queued:queued) == nil,
          "never fetch the same part, a speculative suggestion or a repeated item")
    let scope = HistoryScope()
    func key(_ owner:HistoryScope,_ quality:Int = 80,_ speed:Float = 1) -> NextContinuation.Key {
        NextContinuation.Key(scope:owner,source:source.key,target:queued.key,quality:quality,preference:TrackPreference(),speed:speed)
    }
    func reuse(_ next:NextContinuation.Key,_ revision:Int = 1,_ now:Double = 30) -> Bool {
        key(scope).reusable(for:next,revision:1,currentRevision:revision,created:1,now:now)
    }
    check(reuse(key(scope)) && !reuse(key(HistoryScope())) && !reuse(key(scope),2) && !reuse(key(scope),1,46) &&
          !reuse(key(scope,64)) && !reuse(key(scope,80,2)),"no stale reuse across sessions, revision, age, quality or speed changes")
}
var mediaRetries = SourceRecovery()
check(mediaRetries.next(.denied,quality:80,choices:[64],audioOnly:false) == .stop, "restriction stops recovery")
check(mediaRetries.next(.network,quality:80,choices:[32,80,64],audioOnly:false) == .refresh, "refresh after backups")
check(mediaRetries.next(.network,quality:80,choices:[32,80,64],audioOnly:false) == .lower(64), "only nearest lower quality")
check(mediaRetries.next(.network,quality:64,choices:[32,64],audioOnly:false) == .stop, "finite recovery")
var audioRetries = SourceRecovery()
check(audioRetries.next(.network,quality:80,choices:[32],audioOnly:true) == .refresh && audioRetries.next(.network,quality:80,choices:[32],audioOnly:true) == .stop, "audio-only skips video downgrade")

check(Pai.qrDelayMS == 900 && Pai.transferLimit == 79_000 && Pai.transferRawLimit == 512_000 && Pai.transferMinSize == 512,"Android transfer interval and limits")
let miniPayload = Data(repeating:65,count:511)
let miniPacked = try TransferPayload.encode(miniPayload)
check(miniPacked == miniPayload,"leave small payloads uncompressed")
let compressible = Data(String(repeating:"BiliPai 测试内容 ",count:1000).utf8)
let packedTransfer = try TransferPayload.encode(compressible)
let unpackedTransfer = try TransferPayload.decode(packedTransfer)
check(packedTransfer.starts(with:[0x1f,0x8b]) && packedTransfer.count < compressible.count && unpackedTransfer == compressible, "compressed transfer payload")
var corruptTransfer = packedTransfer
corruptTransfer[corruptTransfer.count-8] ^= 1
check((try? TransferPayload.decode(corruptTransfer)) == nil, "gzip checksum")
var shortTransfer = packedTransfer
shortTransfer[shortTransfer.count-4] ^= 1
check((try? TransferPayload.decode(shortTransfer)) == nil, "gzip size")
check((try? TransferPayload.encode(Data(repeating:0,count:512001))) == nil, "decompressed limit")
check((try? TransferPayload.decode(Data(repeating:0,count:79001))) == nil, "encoded limit")
let gzipTest = Process()
let gzipBytes = Pipe()
gzipTest.executableURL = URL(fileURLWithPath:"/usr/bin/env")
gzipTest.standardOutput = gzipBytes
gzipTest.arguments = ["python3","-c",#"""
import gzip,base64,sys
sample = ("BiliPai 测试内容 "*1000).encode()
assert gzip.decompress(base64.b64decode(sys.argv[1])) == sample
sys.stdout.buffer.write(gzip.compress(sample,compresslevel=1,mtime=0))
"""#,packedTransfer.base64EncodedString()]
try gzipTest.run()
let externalGzip = gzipBytes.fileHandleForReading.readDataToEndOfFile()
gzipTest.waitUntilExit()
let roundTripGzip = try TransferPayload.decode(externalGzip)
check(gzipTest.terminationStatus == 0 && roundTripGzip == compressible,"independent gzip encoder and decoder interoperability")
let largeTestAccount = TransferAccount(mid:99,sessData:String(repeating:"TEST-ONLY-",count:125),csrf:"fixture",buvid3:"")
let compressedCodes = try sending.send(largeTestAccount,to:requestQR)
var cycling = ChunkBuffer()
var assembled = ""
for code in compressedCodes.reversed() {
    _ = try cycling.offer(code,request:requestQR)
    if let full = try cycling.offer(code,request:requestQR) { assembled = full }
}
let largeReceived = try receiving.open(assembled)
check(cycling.count == compressedCodes.count && largeReceived.sessData == largeTestAccount.sessData, "compressed encrypted transfer with duplicate frames")
let expiredRequest = TransferRequest(version:1,transferId:requestQR.transferId,receiverDeviceId:requestQR.receiverDeviceId,receiverPublicKey:requestQR.receiverPublicKey,expiresAt:Transfer.now-1000)
check((try? cycling.offer(compressedCodes[0],request:expiredRequest)) == nil,"do not accumulate expired QR chunks")

// WatchLaterPlaybackPolicy, WatchLaterScreen and PlaylistManager
check(WatchPlayback.position(selectedPart,resolved:metadata.resolve(selectedPart),remember:true,privateMode:false) == 17,"use the clicked part's watch later progress")
check(WatchPlayback.position(missingPart,resolved:metadata.resolve(missingPart),remember:true,privateMode:false) == 0,"never seek to progress from a removed part")
check(WatchPlayback.position(selectedPart,resolved:selectedPart,remember:true,privateMode:true) == 0,"private playback does not resume watch later")
check(WatchPlayback.position(selectedPart,resolved:selectedPart,remember:false,privateMode:false) == 0,"respect remember switch for watch later")
var completedLater = selectedPart
completedLater.progress = -1
check(WatchPlayback.position(completedLater,resolved:selectedPart,remember:true,privateMode:false) == 0,"negative progress starts at zero")
check(WatchPlayback.index(current:nil,count:3,direction:1,wrap:false) == 0,"start all at first displayed item")
check(WatchPlayback.index(current:1,count:3,direction:1,wrap:false) == 2,"sequential listen")
check(WatchPlayback.index(current:2,count:3,direction:1,wrap:false) == nil,"stop at end of watch later")
check(WatchPlayback.index(current:0,count:3,direction:-1,wrap:false) == nil,"no previous before start")
check(WatchPlayback.index(current:2,count:3,direction:1,wrap:true) == 0,"retain original listen queue wrap")
check(WatchPlayback.index(current:0,count:0,direction:1,wrap:true) == nil,"empty listen queue")
var loadedLater = ShelfPages()
let defaultLater = ShelfQuery()
loadedLater.append(laterData,query:defaultLater,number:1)
check(loadedLater.total == 31 && loadedLater.page == 1 && loadedLater.next == 2 && !loadedLater.manual,"start paging watch later")
check(loadedLater.matches(ShelfQuery(order:.long)) && !loadedLater.matches(ShelfQuery(order:.earliest)),"reuse pages only for local sorts")
check(!loadedLater.matches(ShelfQuery(unfinished:true)) && !loadedLater.matches(ShelfQuery(keyword:"新")),"do not mix filters")
loadedLater.append(Wire(["count":7,"ps":2,"list":[["aid":5,"bvid":"BV0000000001"],["aid":7,"bvid":"BV1234567890"]]]),query:defaultLater,number:2)
check(loadedLater.items.count == 1 && loadedLater.next == 3 && loadedLater.manual,"duplicate ids disable automatic loading")
loadedLater.append(Wire(["count":6,"ps":2,"list":[["aid":6,"bvid":"BV0000000002","duration":45]]]),query:defaultLater,number:3)
check(loadedLater.items.map(\.aid) == [5,6] && loadedLater.next == nil && !loadedLater.manual,"manual continue after a repeated page")
check(ShelfOrder.long.display(loadedLater.items).map(\.aid) == [6,5],"play and listen in displayed order")
let reversedFolder = ShelfQuery(folder:55,order:.earliest)
var folderPages = ShelfPages()
check(folderPages.firstPage(for:reversedFolder,folderCount:41) == 3,"reverse favorites pagination")
folderPages.append(favoriteData,query:reversedFolder,number:3)
check(!folderPages.sortable && folderPages.next == 2 && !folderPages.matches(ShelfQuery(folder:55)),"unsupported entries keep reordering disabled")

// FeedBatchDownload: preserve the displayed BV order and only admit usable parts.
let feedPicture = Media(Wire(["bvid":"BV0000000011","contentType":"picture"]))!
let feedSeries = Media(Wire(["bvid":"BV0000000012","content_type":"bangumi"]))!
let feedEpisode = Media(Wire(["bvid":"BV0000000013","episodeId":5]))!
let feedSecond = Media(Wire(["bvid":"BV0000000014","title":"第二条","cid":30]))!
let feedNoCID = Media(Wire(["bvid":"BV0000000015","title":"还未加载详情"]))!
let feedRequest = FeedCacheRequest(owner:24,items:[selectedPart,feedPicture,feedSeries,feedEpisode,feedSecond,selectedPart,feedNoCID])
check(feedRequest.videos.map(\.bv) == [selectedPart.bv,feedSecond.bv,feedNoCID.bv],"batch filter and BV de-duplication before loading parts")
let feedParts = CacheJob.candidates(metadata.media,parts:metadata.parts)
let feedResults:[String:FeedCacheRequest.Probe] = [
    feedSecond.bv:.init(bv:feedSecond.bv,parts:[feedSecond],qualities:[64,80]),
    feedNoCID.bv:.init(bv:feedNoCID.bv,issue:"暂时不可用"),
    selectedPart.bv:.init(bv:selectedPart.bv,parts:feedParts + feedParts + [feedSecond],qualities:[64,120,999])]
let feedPlan = feedRequest.selection(feedResults)
check(feedPlan.items.map(\.cid) == [2,3,30],"filter wrong BV and duplicate parts then keep display order")
check(feedPlan.qualities == [120,80,64] && feedPlan.preferred == 64,"highest common recognized quality")
check(feedPlan.failures.count == 1 && feedPlan.failures[0].contains("暂时不可用"),"retain errors alongside valid selections")
var feedRetry = feedResults
var feedNew = feedNoCID
feedNew.cid = 42
feedRetry[feedNew.bv] = .init(bv:feedNew.bv,parts:[feedNew],qualities:[16])
check(feedRequest.selection(feedRetry).preferred == 120,"fall back to highest available when quality intersection is empty")
check(feedRequest.selection(feedRetry).items.map(\.cid) == [2,3,30,42] && feedRequest.selection(feedRetry).failures.isEmpty,"retry inserts only recovered parts")
let badFeedPlan = feedRequest.selection([feedNew.bv:.init(bv:feedNew.bv,parts:[feedNew],qualities:[999])])
check(badFeedPlan.preferred == nil && badFeedPlan.items.isEmpty && badFeedPlan.failures.count == 1,"unknown qualities cannot create batch jobs")
check(feedRequest.selection([feedNew.bv:.init(bv:feedNew.bv,parts:[feedNoCID],qualities:[80])]).items.isEmpty,"missing cid cannot enter queue")
check(!CacheJob.validBV("BV../x000000") && CacheJob.validBV(selectedPart.bv),"valid BV before probing")

let loginFixtureID = String(repeating:"a",count:32)
let tvFixtureQR = "https://passport.bilibili.com/x/passport-tv-login/h5/qrcode/auth?auth_code=" + loginFixtureID
check(LoginCode(tvFixtureQR)?.matches(loginFixtureID,tv:true) == true,"TV QR matches issued request")
check(LoginCode(webQR)?.matches(loginFixtureID,tv:false) == true,"web QR matches issued request")
check(LoginCode(tvFixtureQR)?.matches(loginFixtureID,tv:false) == false,"QR mode cannot be swapped")
check(LoginCode(webQR)?.matches(String(repeating:"b",count:32),tv:false) == false,"a stale QR cannot match a refreshed request")
check(LoginCode(tvFixtureQR + "&unused=value")?.url.absoluteString == tvFixtureQR,"canonical login QR omits unrelated parameters")
check(Passport.loginAddress(tvFixtureQR) && Passport.loginAddress(webQR),"official QR hosts")
check(!Passport.loginAddress(webQR.replacingOccurrences(of:"https://",with:"http://")),"QR links require TLS")
check(!Passport.loginAddress(webQR.replacingOccurrences(of:"passport.",with:"user@passport.")),"no credentials embedded in QR hosts")
check(!Passport.loginAddress("https://fakebilibili.com/") && !Passport.loginAddress("https://passport.bilibili.com:8443/"),"reject lookalike QR host and alternate port")
check(LoginCode("bilipai://transfer/fixture") == nil,"login QR saver cannot export transfer content")

// Synthetic only. Exercise the same attempt state and request builders used by LoginPage.
let smsClock = Date(timeIntervalSince1970:1000)
let smsWeb = SMSLogin.Destination(region:region,phone:"+86 173-0000-0000",hd:false)
let smsHD = SMSLogin.Destination(region:region,phone:"17300000000",hd:true)
let smsChanged = SMSLogin.Destination(region:region,phone:"17300000001",hd:false)
let smsWrongCountry = SMSLogin.Destination(region:region,phone:"+1 17300000000",hd:true)
let smsOtherRegion = SMSLogin.Destination(region:CallingRegion(id:5,code:"852",name:"HK"),phone:"12345678",hd:false)
check(smsWeb.valid && smsHD.valid && smsWeb.phone == smsHD.phone && smsWeb != smsHD,"normalize same-region prefixes and separate HD and web challenges")
check(!smsWrongCountry.valid && !SMSLogin.Destination(region:region,phone:"17300000000x",hd:false).valid,"do not silently change another destination")
var loginTrial = SMSLogin()
check(!loginTrial.begin(smsWrongCountry,now:smsClock),"reject invalid country before network")
check(loginTrial.begin(smsWeb,now:smsClock),"start web SMS")
let firstRequest = loginTrial.pending!
let smsSendFields = try firstRequest.destination.webFields(demoProof)
check(smsSendFields["cid"] == "86" && smsSendFields["tel"] == smsHD.phone && smsSendFields["source"] == "main_web" && smsSendFields["seccode"] == demoProof["seccode"],"web send follows PassportApi")
check((try? smsWeb.webFields([:])) == nil && (try? smsHD.webFields(demoProof)) == nil,"web proof and interface required")
check((try? loginTrial.confirm("  ",for:firstRequest,current:smsWeb,now:smsClock)) == nil,"blank SMS ticket is not success")
check(!loginTrial.sent(to:smsWeb) && loginTrial.credential(for:smsWeb,code:"012345") == nil,"no SMS login without accepted ticket")
check((try? loginTrial.confirm("test",for:firstRequest,current:smsChanged,now:smsClock)) == nil,"ignore send response after destination change")
check((try? loginTrial.confirm("test",for:firstRequest,current:smsHD,now:smsClock)) == nil,"ignore send response after interface switch")
check((try? loginTrial.confirm("test",for:firstRequest,current:smsOtherRegion,now:smsClock)) == nil,"ignore send response after country change")
check(loginTrial.begin(smsWeb,now:smsClock),"allow a new attempt after challenge cancellation")
let secondRequest = loginTrial.pending!
check((try? loginTrial.confirm("test",for:firstRequest,current:smsWeb,now:smsClock)) == nil,"reject a late response even for the same number")
try loginTrial.confirm("web-ticket",for:secondRequest,current:smsWeb,now:smsClock)
check(loginTrial.sent(to:smsWeb) && !loginTrial.sent(to:smsHD) && !loginTrial.sent(to:smsChanged),"bind SMS session to exact endpoint and recipient")
check(!loginTrial.begin(smsWeb,now:smsClock.addingTimeInterval(59.9)) && loginTrial.sent(to:smsWeb),"prevent rapid duplicate send without clearing the current ticket")
check(loginTrial.credential(for:smsWeb,code:"000012") == "web-ticket" && loginTrial.credential(for:smsWeb,code:"12345") == nil,"SMS AutoFill accepts six digits including zeros")
check(loginTrial.credential(for:smsWeb,code:"0000123") == nil && loginTrial.credential(for:smsWeb,code:"12b456") == nil,"reject extra or nonnumeric codes")
let webSMSSubmit = Passport.sms(region:region,phone:smsWeb.phone,code:"000012",key:loginTrial.credential(for:smsWeb,code:"000012")!)
check(webSMSSubmit["cid"] == "86" && webSMSSubmit["tel"] == smsSendFields["tel"] && webSMSSubmit["captcha_key"] == "web-ticket" && webSMSSubmit["code"] == "000012","web login preserves key and code")
loginTrial.invalidate()
check(!loginTrial.sent(to:smsWeb) && !loginTrial.begin(smsHD,now:smsClock.addingTimeInterval(30)),"change of interface discards ticket and keeps cooldown")
check(loginTrial.begin(smsHD,now:smsClock.addingTimeInterval(60)),"allow deliberate resend after cooldown")
let hdTrialRequest = loginTrial.pending!
let hdTrialSend = try hdProfile.send(region:smsHD.region,phone:smsHD.phone,proof:nil)
check(hdTrialSend["cid"] == "86" && hdTrialSend["tel"] == smsWeb.phone && hdTrialSend["recaptcha_token"] == nil,"HD SMS initial send uses dialling code")
let hdRedirected = Wire(["code":-105,"data":["recaptcha_url":loginCheckURL]])
do { try HDChallenge.check(hdRedirected,sending:true,proved:false); check(false,"HD send did not request manual verification") }
catch let step as HDChallenge { check(step.data?["token"].text == "abcd+123" && !loginTrial.sent(to:smsHD),"HD challenge never counts as a sent message") }
let hdTrialVerified = try hdProfile.send(region:smsHD.region,phone:smsHD.phone,proof:demoProof)
check(hdTrialVerified["tel"] == hdTrialSend["tel"] && hdTrialVerified["gee_validate"] == demoProof["validate"],"manual verification keeps destination")
try loginTrial.confirm("hd-ticket",for:hdTrialRequest,current:smsHD,now:smsClock.addingTimeInterval(61))
let hdTrialForm = try hdProfile.sms(region:smsHD.region,phone:smsHD.phone,code:"000012",ticket:loginTrial.credential(for:smsHD,code:"000012")!,encrypted:"fixture")
check(hdTrialForm["cid"] == "86" && hdTrialForm["captcha_key"] == "hd-ticket" && hdTrialForm["code"] == "000012","HD login preserves ticket and leading zeros")
loginTrial.invalidate()
check(loginTrial.credential(for:smsHD,code:"000012") == nil && loginTrial.pending == nil,"cleanup SMS session on exit")

// Regression: web SMS delivered, then the server rejected the login with 86005.
for field in ["cid","tel","source"] {
    check(webSMSSubmit[field] == smsSendFields[field],"send and submit must retain " + field)
}
check(webSMSSubmit["source"] == "main_web" && webSMSSubmit["cid"] != String(region.id),"web login must not switch source or use the picker id")
check(!webSMSSubmit.keys.contains("validate") && !smsSendFields.keys.contains("code"),"never leak a submitted OTP into a new send request")
let otherSMSForm = try smsOtherRegion.webFields(demoProof)
check(otherSMSForm["cid"] == "852" && otherSMSForm["tel"] == "12345678","Hong Kong dialling code is not region 5")
let usSMSChoice = CallingRegion(id:4,code:"1",name:"US")
check(Passport.webSMS(region:usSMSChoice,phone:"2025550100")["cid"] == "1","US dialling code is not region 4")
let wireSMSForm = WBI.form(webSMSSubmit).split(separator:"&").map(String.init)
check(wireSMSForm.contains("cid=86") && wireSMSForm.contains("source=main_web") && wireSMSForm.contains("code=000012"),"verify encoded mainland form with leading zeroes")
check(hdTrialForm["cid"] == hdTrialSend["cid"] && hdTrialForm["tel"] == hdTrialSend["tel"] && hdTrialForm["source"] == nil,"retain verified HD flow")

// VideoPlayerOverlayCastPolicyTest. A receiver is distinct from a prepared URL.
do {
    var route = ProjectionRemote()
    let pair = UUID()
    let initial = route.revision
    check(route.systemControls(dedicated:false,external:false,current:pair) &&
          !route.systemControls(dedicated:true,external:false,current:pair) &&
          !route.systemControls(dedicated:true,external:true,current:pair),
          "a prepared file does not create a remote session")
    let clipped = ProjectionRemote.bounds(clock:7,duration:40,live:false,ranges:[(0.001,9.999),(20,20)])
    check(clipped?.upperBound == 5999.0/600 && clipped?.lowerBound == 1.0/600 &&
          ProjectionRemote.bounds(clock:10,duration:40,live:false,ranges:[(0,10),(20,20)]) == nil,
          "exclude the first tick inside an unavailable gap")
    let drag = ProjectionRemote.Drag(seek:7,range:0...10)
    check(drag.accepts(4,current:clipped,seek:7) && !drag.accepts(4,current:30...40,seek:7) &&
          !drag.accepts(4,current:clipped,seek:8) && !drag.accepts(10,current:clipped,seek:7) &&
          !drag.accepts(30,current:20...40,seek:7),"do not clamp an old drag into a new seek window")
    let window = ProjectionRemote.bounds(clock:25,duration:40,live:false,ranges:[(0,10),(20,50)])
    check(window == (20.0...40.0) &&
          ProjectionRemote.bounds(clock:15,duration:40,live:false,ranges:[(0,10),(20,20)]) == nil,
          "use the current contiguous seek window, without crossing gaps")
    check(ProjectionRemote.bounds(clock:2,duration:40,live:true,ranges:[(0,40)]) == nil &&
          ProjectionRemote.bounds(clock:2,duration:.infinity,live:false,ranges:[(0,40)]) == nil &&
          ProjectionRemote.bounds(clock:2,duration:40,live:false,ranges:[(.nan,10),(0,0),(0,.infinity)]) == nil,
          "no seeking on live streams, unknown durations or malformed ranges")
    route.observe(pair:pair,changedRoute:false,window:window)
    let first = route.revision
    check(first != initial && route.accepts(first,current:pair,external:true) &&
          route.systemControls(dedicated:true,external:true,current:pair) &&
          !route.accepts(first,current:UUID(),external:true) && !route.accepts(first,current:pair,external:false),
          "control only the exact item on a real external route")
    check(route.destination(2) == 20 && route.destination(50) == 40 && route.destination(23.5) == 23.5 &&
          route.destination(.nan) == nil,"clamp skip and fractional slider seeks to the receiver window")
    route.observe(pair:pair,changedRoute:false,window:nil)
    check(first == route.revision && route.destination(22) == nil && route.accepts(first,current:pair,external:true),
          "changing seek support does not interrupt play/pause")
    route.observe(pair:pair,changedRoute:true,window:window)
    check(first != route.revision && !route.accepts(first,current:pair,external:true),
          "reject a pending drag from an earlier receiver even on the same item")
    let next = route.revision
    route.observe(pair:UUID(),changedRoute:false,window:nil)
    check(next != route.revision && !route.systemControls(dedicated:true,external:true,current:pair),
          "changing tracks invalidates old route controls")
    route.observe(pair:nil,changedRoute:true,window:window)
    check(!route.active && route.window == nil && route.systemControls(dedicated:false,external:false,current:pair) &&
          !route.systemControls(dedicated:true,external:false,current:pair),"disconnect removes remote controls")
}

// VideoCastPolicy. No account, actual media request or physical receiver.
var castItem = selectedPart
castItem.aid = 103
let castGuest = try Projection.fields(castItem,quality:0,access:nil,timestamp:1234)
check(castGuest["object_id"] == "103" && castGuest["cid"] == "2" && castGuest["playurl_type"] == "1","TV cast regular item")
check(castGuest["qn"] == "80" && castGuest["ts"] == "1234" && castGuest["is_proj"] == "1","cast default quality")
check(castGuest["sign"]?.count == 32 && castGuest["appkey"] == Pai.tvApp && castGuest["access_key"] == nil && castGuest["mobile_access_key"] == nil,"no app credential for guest")
castItem.episode = 905
let castEpisode = try Projection.fields(castItem,quality:64,access:"synthetic",timestamp:1234)
check(castEpisode["object_id"] == "905" && castEpisode["playurl_type"] == "2" && castEpisode["qn"] == "64","series cast uses episode id")
check(castEpisode["appkey"] == Pai.hdApp && castEpisode["mobi_app"] == "android_hd" && castEpisode["access_key"] == castEpisode["mobile_access_key"],"match HD app authorization")
castItem.cid = 0
check((try? Projection.fields(castItem,quality:80,access:nil)) == nil,"no TV request for unknown part")
let singleCast = try Projection(Wire(["quality":64,"durl":[["url":"https://v.bilivideo.com/file","backup_url":["https://v.bilivideo.com/file","https://v.bilivideo.cn/file"]]]]))
check(singleCast.urls.count == 2 && singleCast.quality == 64 && singleCast.urls[0].host == "v.bilivideo.com","TV single file and distinct backups")
check((try? Projection(Wire(["dash":["video":[["baseUrl":"https://v.bilivideo.com/video"]]]]))) == nil,"never hand separate DASH video to a receiver as a complete title")
check((try? Projection(Wire(["durl":[["url":"https://v.bilivideo.com/a"],["url":"https://v.bilivideo.com/b"]]]))) == nil,"no partial multi-segment cast")
check((try? Projection(Wire(["durl":[["url":"https://v.bilivideo.com/a?access_key=fixture"]]]))) == nil,"no API access key in receiver URL")
check((try? Projection(Wire(["durl":[["url":"https://bilivideo.com.example.org/a"]]]))) == nil,"reject media lookalike domain")
check((try? Projection(Wire(["v_voucher":"challenge","durl":[["url":"https://v.bilivideo.com/file"]]]))) == nil,"respect verification before projecting")

// Track the last host even if AVPlayer remains in .playing without advancing time.
var lastURLWatch = PlaybackDeadline()
check(!lastURLWatch.expired(now:1,time:.nan,wantsPlay:true) && !lastURLWatch.expired(now:10.999,time:0,wantsPlay:true),"startup final host grace period")
check(lastURLWatch.expired(now:11,time:0,wantsPlay:true),"startup final host deadline")
check(!lastURLWatch.expired(now:12,time:0,wantsPlay:true) && !lastURLWatch.expired(now:13,time:1,wantsPlay:true),"playing frames reset final host timer")
check(!lastURLWatch.expired(now:32.99,time:1,wantsPlay:true) && lastURLWatch.expired(now:33,time:1,wantsPlay:true),"frozen playing clock has a bounded recovery")
check(!lastURLWatch.expired(now:50,time:4,wantsPlay:true) && !lastURLWatch.expired(now:75,time:4,wantsPlay:false),"never retry while paused")
check(!lastURLWatch.expired(now:90,time:4,wantsPlay:true) && !lastURLWatch.expired(now:85,time:4,wantsPlay:true),"restart timers after pause or clock reset")
lastURLWatch.interrupt()
check(!lastURLWatch.expired(now:200,time:15,wantsPlay:true),"seeking starts a new window")
check(abs((SoundSync.anchor(video:10,rate:1.5,offset:0,duration:30) ?? 0) - 10.18) < 0.0001,"1.5x correction follows the moving picture")
check(abs((SoundSync.anchor(video:10,rate:2,offset:300,duration:30) ?? 0) - 9.94) < 0.0001,"respect route latency in the scheduled audio target")
check(SoundSync.anchor(video:0,rate:1,offset:300,duration:30) == nil && SoundSync.anchor(video:29.9,rate:1.5,offset:0,duration:30) == nil,"no anchor inside delayed silence or across the end")
check(SoundSync.anchor(video:.nan,rate:1,offset:0,duration:30) == nil && SoundSync.anchor(video:3,rate:0,offset:0,duration:30) == nil,"never schedule an invalid or paused clock")
check(SoundSync.alignOnPause(target:4.825,audio:4.674,seeking:false),"align the observed 151 ms mini-player lag before restoration")
check(SoundSync.alignOnPause(target:4.825,audio:4.976,seeking:false),"pause handles a leading track as well")
check(!SoundSync.alignOnPause(target:4.825,audio:4.808,seeking:false),"no extra seek on an aligned pause")
check(!SoundSync.alignOnPause(target:4.825,audio:4.674,seeking:true),"pause never replaces a pending seek")
check(!SoundSync.alignOnPause(target:5,audio:.nan,seeking:false),"invalid paused audio cannot trigger a seek")
check(!SoundSync.alignOnPause(target:SoundCalibration.position(5,offset:300,duration:30),audio:4.7,seeking:false),"pause honors the user's route calibration")
check(SoundSync.canResume(video:20,audio:20.02,offset:0,rate:1.5,seeking:false),"resume aligned sound without waiting for a timer tick")
check(!SoundSync.canResume(video:20,audio:20.04,offset:0,rate:1.5,seeking:false),"wait for pending audio correction")
check(!SoundSync.canResume(video:0,audio:0,offset:300,rate:1.5,seeking:false),"honor positive route delay")
check(!SoundSync.canResume(video:20,audio:20,offset:0,rate:1.5,seeking:true),"do not resume over a seek")
check(!SoundSync.canResume(video:.nan,audio:20,offset:0,rate:1.5,seeking:false),"reject invalid time")
check(SoundSync.correct(video:16,sound:1,playing:false,rate:1,elapsed:0.3),"native seek updates sound while paused")
check(!SoundSync.correct(video:16,sound:15.95,playing:false,rate:1,elapsed:2),"ignore small paused jitter")
check(!SoundSync.correct(video:16,sound:15.7,playing:true,rate:1,elapsed:0.4),"avoid back to back correction seeks")
check(SoundSync.correct(video:16,sound:15.7,playing:true,rate:1,elapsed:2),"correct sustained sound drift")
check(!SoundSync.correct(video:.nan,sound:0,playing:true,rate:1,elapsed:1),"no invalid clock seeks")

let guideData = try Wire(data:Data(#"""
{"bvid":"BV0000000010","cid":3,"copyright":2,"owner":{"mid":10,"name":"Host"},
"staff":[{"mid":20,"title":"Music","name":"M"},{"mid":10,"title":"Lead"},{"mid":20},{"mid":0}],
"is_upower_exclusive":true,"is_upower_preview":true,
"pages":[{"page":1,"cid":2,"part":"First","first_frame":"cover"},{"cid":3,"part":"Second"},{"cid":3}],
"ugc_season":{"title":"Alpha","intro":"Intro","cover":"album","sections":[
{"episodes":[]},{"title":"One","episodes":[{"bvid":"BV0000000010","cid":2,"arc":{"title":"First","stat":{"view":0}}}]},
{"title":"Two","episodes":[{"bvid":"BV0000000010","cid":2,"title":"Chapter","pages":[{"cid":2},{"cid":3,"part":"Wanted","first_frame":"frame","duration":42}]},
{"bvid":"BV0000000011","cid":4,"aid":17,"arc":{"duration":100,"stat":{"view":58,"danmaku":0},"rights":{"pay":1}}},{"bvid":"bad"}]}]}}
"""#.utf8))
// VideoHonorNavigationPolicyTest, VideoInfoDisplayPolicyTest and the actual view-response path.
do {
    func honor(_ fields:[String:Any]) -> VideoHonor? { VideoHonor(Wire(fields),aid:71) }
    let weekly = "https://www.bilibili.com/v/popular/weekly?num=133"
    let explicit = honor(["type":2,"weekly_recommend_num":88,"honor_url":weekly,"honor_name":"第 101 期每周必看"])
    check(explicit?.text == "第101期每周必看" && explicit?.destination == .weekly(88),"explicit week before URL or text")
    check(honor(["type":2,"honor_url":weekly,"desc":"第 96 期"])?.destination == .weekly(133),"website supplies the issue")
    check(honor(["type":2,"honor_url":"bilibili://popular/weekly?number=9"])?.destination == .weekly(9),"app week route")
    check(honor(["type":2,"desc":"第 107 期每周必看"])?.destination == .weekly(107),"recover week from caption")
    check(honor(["type":2,"honor_url":"https://bilibili.com.example/v/popular/weekly?num=9"])?.destination == .weekly(nil),
          "unknown week opens the native picker, never a lookalike host")
    check(honor(["type":1])?.destination == .precious && honor(["type":4])?.destination == .popular,
          "must-watch and popular use separate native pages")
    check(honor(["type":3,"desc":5])?.text == "全站排行榜最高第5名" &&
          honor(["type":3,"desc":"5"])?.destination == .ranking,"ranking accepts a JSON number or a string")
    check(honor(["type":3,"honor_name":"全站最高第 7 名"])?.text == "全站最高第7名","normalize spacing supplied by the server")
    check(honor(["type":9,"honor_name":"额外标签","honor_url":"file:///tmp/x"]) == nil &&
          honor(["type":4,"aid":72]) == nil,"ignore unsafe or unrelated honors")

    let stamp = 1_704_067_200
    let utc = TimeZone(secondsFromGMT:0)!
    func label(_ seconds:Int,area:String = "",title:String = "") -> VideoPublishTime? {
        VideoPublishTime(stamp:stamp,partition:area,title:title,now:Date(timeIntervalSince1970:Double(stamp+seconds)),zone:utc)
    }
    check(label(7200)?.label == "2024-01-01 00:00" && label(7200)?.highlighted == false,"regular videos show precise local time")
    check(label(7200,area:"环球资讯")?.label == "发布时间 2小时前  ·  2024-01-01 00:00","news retains relative duration")
    check(label(86400,title:"记者会")?.label == "发布时间 昨天 00:00  ·  2024-01-01 00:00","title keywords use the local calendar")
    check(label(345600,title:"新闻")?.label == "发布时间 2024-01-01 00:00","older news never duplicates a date")
    check(VideoPublishTime(stamp:0,partition:"",title:"") == nil && VideoPublishTime(stamp:Int.max,partition:"",title:"") == nil,
          "ignore absent and malformed publication times")
    let detail = try VideoMetadata(Wire(data:Data(#"""
    {"bvid":"BV1234567890","aid":71,"cid":18,"tid":202,"tname":"资讯","title":"测试","pubdate":1704067200,
     "argue_info":{"argue_msg":"  虚构演绎  "},"rights":{"no_reprint":1,"is_stein_gate":1,"is_cooperation":1},
     "honor_reply":{"honor":[{"type":1},{"type":1},{"type":2,"weekly_recommend_num":3},{"type":4,"aid":72}]}}
    """#.utf8)),expected:"BV1234567890")
    let info = detail.guide.publication(for:detail.media,online:true)
    check(info?.area == 202 && info?.partition == "资讯" && info?.time?.highlighted == true,"use the confirmed view response")
    check(info?.declarations == ["虚构演绎","未经作者授权，请勿转载"],"server declaration and rights notices remain separate")
    check(info?.honors.map(\.text) == ["入站必刷收录","第3期每周必看"],"deduplicate in server order")
    check(detail.guide.badges == ["互动视频","联合投稿"],"interactive and team badges may coexist")
    var other = detail.media
    other.cid += 1
    check(detail.guide.publication(for:other,online:true)?.bv == detail.media.bv,"another part shares the publication")
    other.bv = "BV0000000002"
    check(detail.guide.publication(for:other,online:true) == nil && detail.guide.publication(for:detail.media,online:false) == nil,
          "another video or an offline page cannot inherit this metadata")
    let flags = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"video_argue_msg_shown":false}}}"#.utf8))
    check(flags["video_argue_msg_shown"] as? Bool == false,"declaration visibility survives backup")
    let hiddenOwner = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"videoDetailShowOwnerFollow":false}}}"#.utf8))
    check(hiddenOwner["videoDetailShowOwnerFollow"] as? Bool == false,"primary follow visibility survives backup")
}

let guideMetadata = try VideoMetadata(guideData,expected:"BV0000000010")
let menuGuide = guideMetadata.guide
let guideCurrent = guideMetadata.media
check(menuGuide.groups.count == 3 && menuGuide.hasParts && menuGuide.hasCollection,"retain both parts and nonempty collection sections")
check(menuGuide.current(guideCurrent,collection:false)?.number == "P2" && menuGuide.groups.first?.rows.first?.cover == "cover","part numbering fallback and first frame")
let guideFound = menuGuide.current(guideCurrent,collection:true)
check(guideFound?.number == "1 · P2" && guideFound?.item.cid == 3 && guideFound?.item.duration == 42 && guideFound?.cover == "frame","prefer the exact CID across sections")
check(menuGuide.visible(collection:true,query:"wanTed",reversed:true).first?.rows.first?.id == guideFound?.id,"search nested parts")
check(menuGuide.visible(collection:true,query:"",reversed:true).last?.rows.first?.item.aid == 17,"reverse within each section and skip malformed entries")
check(menuGuide.menuGroups(reverseSeason:true).last?.rows.map(\.item.cid) == [4,2,3],
      "reversing collection videos keeps nested pages in ascending order")
check(menuGuide.groups[1].rows.first?.views == 0 && menuGuide.groups[1].rows.first?.bullets == nil,"unknown and zero counts are distinct")
check(menuGuide.groups.last?.rows.last?.access == "付费" && menuGuide.groups.last?.rows.last?.item.duration == 100,"use episode rights and duration")
check(menuGuide.badges == ["充电专属 · 可试看","联合投稿"] && menuGuide.coinLimit == 1,"cooperation and reprint limits")
check(menuGuide.team.map(\.id) == [10,20] && menuGuide.team.first?.role == "Lead","owner comes first without duplicate contributors")
// VideoInfoDisplayPolicyTest and UserAvatarCornerMarkTest via real detail decoding.
private func checkCreatorTeamMembers() throws {
    let bv = "BV0000000010"
    let original:[String:Any] = ["mid":10,"name":"主 UP","face":"https://i0.hdslb.com/lead.png"]
    func detail(_ staff:[[String:Any]],owner:[String:Any],joint:Bool = false) throws -> VideoMetadata {
        let values:[String:Any] = ["bvid":bv,"cid":3,"owner":owner,"staff":staff,
                                   "rights":["is_cooperation":joint ? 1 : 0]]
        return try VideoMetadata(Wire(values),expected:bv)
    }
    let lead:[String:Any] = ["mid":"10","title":" 发起人 ","name":"另一名称","face":"//i0.hdslb.com/other.png",
                             "official":["type":0],"vip":["status":1,"type":2]]
    let painter:[String:Any] = ["mid":30,"name":"画师","face":"//i1.hdslb.com/p.png","title":"绘制",
                                "vip":["status":1,"type":1],"official":["type":-1]]
    let studio:[String:Any] = ["mid":"20","name":"配音","official":["type":1],"vip":["status":1,"type":2]]
    let shadow:[String:Any] = ["mid":20,"name":"重复资料","title":"替换","official":["type":0]]
    let expired:[String:Any] = ["mid":12,"title":" ","vip":["status":0,"type":2],"face":"https://invalid.example/p.png"]
    let mixed = try detail([painter,studio,lead,shadow,["mid":10,"title":"重复"],expired],owner:original)
    let rows = mixed.guide.team
    check(rows.map(\.id) == [10,30,20,12] && rows.allSatisfy { $0.author.kind == .user && $0.appearance.owner == $0.id },
          "deduplicate by MID only and keep the original order after the owner")
    guard rows.count == 4 else { throw Failure("创作团队成员数错误") }
    check(rows[0].author.name == "主 UP" && rows[0].author.cover == mixed.media.avatar && rows[0].role == "发起人" &&
          rows[0].appearance.mark == .personal && rows[0].appearance.annual && mixed.guide.creatorAppearance == rows[0].appearance,
          "the main profile keeps its own identity and takes the first matching staff badge")
    check(rows[1].appearance.mark == .vip && !rows[1].appearance.annual && rows[1].role == "绘制" &&
          rows[1].author.cover == "https://i1.hdslb.com/p.png","monthly member with a protocol-relative staff avatar")
    check(rows[2].appearance.mark == .organization && rows[2].appearance.annual && rows[2].author.name == "配音" &&
          rows[2].role == "创作成员","a duplicate must not override verification, annual status, name or title")
    check(rows[3].appearance.mark == nil && !rows[3].appearance.annual && rows[3].author.cover.isEmpty &&
          rows[3].author.name == "UID 12" && rows[3].role == "创作成员","expired VIP and missing contributor details")
    let omitted = try detail([studio],owner:original)
    check(omitted.guide.team.map(\.id) == [10,20] && omitted.guide.team.first?.role == "UP 主" &&
          omitted.guide.team.first?.author.cover == omitted.media.avatar && omitted.guide.creatorAppearance == nil &&
          omitted.guide.team.first?.appearance.mark == nil,"synthesizing the lead cannot borrow a member's verification")
    let sparse = try detail([lead],owner:["mid":10])
    check(sparse.guide.team.first?.author.name == "另一名称" &&
          sparse.guide.team.first?.author.cover == "https://i0.hdslb.com/other.png",
          "same-MID staff data fills missing main profile fields")
    let flagOnly = try detail([],owner:original,joint:true)
    check(flagOnly.guide.team.isEmpty && flagOnly.guide.badges.contains("联合投稿"),"a cooperation flag alone supplies no members")
    let invalid:[[String:Any]] = [["mid":true],["mid":0],["mid":-2],["mid":10.1],["mid":"10.0"],["mid":"9223372036854775808"]]
    let malformed = try detail(invalid,owner:original)
    check(malformed.guide.team.isEmpty && malformed.guide.creatorAppearance == nil,"malformed IDs never become author actions")
    let badRole = try detail(invalid + [["mid":14,"official":["type":true],"vip":["status":true],"title":true]],owner:original)
    check(badRole.guide.team.map(\.id) == [10,14] && badRole.guide.team.last?.appearance.mark == nil &&
          badRole.guide.team.last?.role == "创作成员","untyped flags and malformed role labels cannot impersonate a verified member")
    let wrongOwner = Wire(["owner":["mid":11],"staff":[lead,studio]] as [String:Any])
    let wrongVideo = Wire(["bvid":"BV0000000011","staff":[lead,studio]] as [String:Any])
    check(EpisodeGuide(wrongOwner,media:mixed.media,parts:[]).team.isEmpty &&
          EpisodeGuide(wrongVideo,media:mixed.media,parts:[]).team.isEmpty,"never attach another creator or video's team")
    var episode = mixed.media
    episode.episode = 81
    check(EpisodeGuide(Wire(["staff":[lead]]),media:episode,parts:[]).team.isEmpty,
          "ordinary contributors are not inferred for an episode")
}
try checkCreatorTeamMembers()

check(menuGuide.continuation(guideCurrent).map(\.cid) == [2,4],"avoid playing a nested part twice when advancing a collection")
check(EpisodeGuide.playlist([guideCurrent]).available == false,"hide singleton playlists")
check(WatchingNow(guideCurrent,enabled:true,active:true,ready:true,offline:false)?.cid == 3,"watching count binds to current part")
check(WatchingNow(guideCurrent,enabled:false,active:true,ready:true,offline:false) == nil && WatchingNow(guideCurrent,enabled:true,active:false,ready:true,offline:false) == nil,"skip disabled and offscreen polling")
check(WatchingNow(guideCurrent,enabled:true,active:true,ready:true,offline:true) == nil && WatchingNow(guideCurrent,enabled:true,active:true,ready:false,offline:false) == nil,"no polling when offline or loading")
check(WatchingNow.label(Wire(["total":"9.4万+","count":"20"])) == "9.4万+ 人正在看" && WatchingNow.label(Wire(["count":"10"])) == nil,"only use all-platform count")

// CreatorTeamSection + VideoInteractionStatusCacheTest, 697.
private func checkMemberFollow(_ guide:EpisodeGuide,_ media:Media) {
    let scope = HistoryScope(primary:12,history:13)
    let other = HistoryScope(primary:13)
    func candidate(_ item:Media,_ mid:Int = 20,as actorScope:HistoryScope,offline:Bool = false) -> MemberFollow.Target? {
        MemberFollow.Target(guide,source:item,mid:mid,scope:actorScope,offline:offline)
    }
    var next = media
    next.cid = 2
    guard let target = candidate(media,as:scope),let part = candidate(next,as:scope),
          let separate = candidate(media,as:other) else {
        check(false,"ordinary video staff member with an authenticated viewer"); return
    }
    check(target.key == part.key && target != part && target.key != separate.key,
          "the same MID has one relation per session but a new action context on another part")
    check(target.fields == ["fid":"20"],"query only the selected contributor, never the primary uploader")
    var lead = media
    lead.aid = 123
    if let request = ActionTarget(lead,owner:scope.primary,session:scope.session) {
        check(MemberFollow.ownerKey(request,scope:scope)?.mid == lead.mid &&
              MemberFollow.ownerKey(request,scope:HistoryScope(primary:scope.primary)) == nil &&
              MemberFollow.ownerKey(request,scope:other) == nil,
              "owner actions belong to a specific login, even for the same primary MID")
    } else { check(false,"expected a primary video action") }
    var copy = MemberFollow()
    if let read = copy.beginRead(target),copy.finish(read,result:.following),let ask = copy.action(target) {
        copy.invalidate(target.key)
        check(copy.beginWrite(ask,confirmed:true) == nil && copy.state(target) == .unknown,
              "profile actions retire pending member confirmations")
    } else { check(false,"failed to set up a pending member action") }
    check(candidate(media,10,as:scope) == nil && candidate(media,21,as:scope) == nil &&
          candidate(media,as:HistoryScope(primary:20)) == nil,"exclude owner, unknown and self")
    check(candidate(media,as:HistoryScope()) == nil && candidate(media,as:scope,offline:true) == nil,
          "guest and offline playback must not query or mutate member state")
    next.episode = 123
    check(candidate(next,as:scope) == nil,"a season episode cannot reuse UGC contributors")
    next = media
    next.bv = "BV0000000011"
    check(candidate(next,as:scope) == nil,"the same uploader's next video cannot reuse an old contributor list")
    next = media
    next.cid = 0
    check(candidate(next,as:scope) == nil,"unresolved part cannot authorize an action")
    func allowed(_ current:HistoryScope,_ viewer:Int?,locked:Bool = false,hidden:Bool = false) -> Bool {
        target.allowed(current,account:viewer,locked:locked,privateMode:hidden)
    }
    check(allowed(scope,12) && !allowed(scope,13) && !allowed(scope,nil) && !allowed(other,13) &&
          !allowed(HistoryScope(primary:12,history:13),12),"require current primary login and exact session")
    check(!allowed(scope,12,locked:true) && !allowed(scope,12,hidden:true),"private and locked pages suppress member requests")
    func parse(_ attribute:Any,mid:Any = 20,code:Any = 0) -> MemberFollow.State? {
        let payload:[String:Any] = ["code":code,"data":["mid":mid,"attribute":attribute]]
        return try? MemberFollow.relation(Wire(payload),mid:20)
    }
    check(parse(0) == .notFollowing && parse(2) == .following && parse(6) == .mutual,
          "decode non-follow, follow and mutual relationships")
    check(parse(1) == .quiet && parse(128) == .blocked,"special relations remain distinguishable")
    check(parse(4) == nil && parse(false) == nil && parse(2.5) == nil && parse(NSNull()) == nil &&
          parse(2,mid:10) == nil && parse(2,mid:20.5) == nil,"require exact member and known integer attribute")
    check(parse(0,code:-101) == nil && parse(2,code:false) == nil &&
          (try? MemberFollow.relation(Wire(["code":0]),mid:20)) == nil &&
          (try? MemberFollow.relation(Wire(["data":["mid":20,"attribute":2]]),mid:20)) == nil,
          "malformed or denied responses cannot permit an action")
    var book = MemberFollow()
    check(book.state(target) == .unknown && book.action(target) == nil,"no toggle before GET")
    guard let old = book.beginRead(part),let read = book.beginRead(target),
          let parallel = book.beginRead(separate) else { check(false,"issue member queries"); return }
    check(read.form == nil && book.state(target) == .loading && book.beginRead(target) == nil,
          "one query per target and no POST body on reads")
    check(!book.finish(old,result:.mutual) && book.state(target) == .loading,
          "a late response for an older part cannot publish over a fresh read")
    check(book.finish(read,result:.notFollowing) && !book.finish(read,result:.mutual) &&
          book.finish(parallel,result:.following) && book.state(separate) == .following &&
          book.state(target) == .notFollowing,"ignore replay and isolate signed-in viewers")
    guard let follow = book.action(target),let adding = book.beginWrite(follow,confirmed:false) else {
        check(false,"issue a single follow without a destructive confirmation"); return
    }
    check(!follow.unfollow && adding.form == ["fid":"20","act":"1"] && book.state(target) == .writing,
          "the selected MID is used for POST and CSRF is added only by exchange")
    check(book.action(target) == nil && book.beginWrite(follow,confirmed:true) == nil &&
          book.beginRead(part) == nil,"no duplicate write or overlapping read until readback")
    check(book.finish(adding,result:.mutual) && book.state(target) == .mutual &&
          book.beginWrite(follow,confirmed:true) == nil,"confirmed mutual status retires the prior button")
    guard let previous = book.action(target),previous.unfollow,
          book.beginWrite(previous,confirmed:false) == nil,
          let refresh = book.beginRead(target),book.finish(refresh,result:.following),
          let undo = book.action(target),undo.unfollow else { check(false,"unfollow requires confirmation"); return }
    check(book.beginWrite(previous,confirmed:true) == nil,"a refresh invalidates an open confirmation")
    guard let removing = book.beginWrite(undo,confirmed:true) else { check(false,"confirm unfollow"); return }
    check(removing.form == ["fid":"20","act":"2"] && book.finish(removing,result:.notFollowing) &&
          book.state(target) == .notFollowing,"confirm exact unfollow readback")
    for failure in [nil,.notFollowing,.blocked] as [MemberFollow.State?] {
        guard let request = book.action(target),let writing = book.beginWrite(request,confirmed:false) else {
            check(false,"start write before interrupted or mismatched response"); return
        }
        check(book.finish(writing,result:failure) && book.state(target) == .failed &&
              book.action(target) == nil && book.beginWrite(request,confirmed:false) == nil,
              "interruption, stale relation and special status never trigger a retry POST")
        guard let recheck = book.beginRead(target),recheck.form == nil,book.finish(recheck,result:.notFollowing)
        else { check(false,"a fresh GET restores member actions"); return }
    }
    for restricted in [MemberFollow.State.quiet,.blocked] {
        guard let token = book.beginRead(target) else { check(false,"read special relation"); return }
        check(book.finish(token,result:restricted) && book.state(target) == restricted && book.action(target) == nil,
              "private follows and blocked users are read-only here")
    }
    guard let pending = book.beginRead(target) else { check(false,"request before logout"); return }
    book = MemberFollow()
    check(!book.finish(pending,result:.following) && book.state(target) == .unknown &&
          book.state(separate) == .unknown,"logout retires all tokens and member relations")
}
checkMemberFollow(menuGuide,guideCurrent)

// CollectionSubscriptionPolicyTest + CollectionEpisodePolicy, 697.
private func checkCollectionSubscriptions(_ guideCurrent:Media) throws {
    let raw = try Wire(data:Data(#"""
    {"ugc_season":{"title":"  A  ","sections":[{"season_id":0,"episodes":[
       {"bvid":"BV0000000010","cid":43,"pages":[{"cid":43},{"cid":44}]}]},
       {"season_id":97,"episodes":[{"bvid":"BV0000000010","cid":45,"pages":[{"cid":45},{"cid":47}]},{"bvid":"BV0000000011","cid":46}]}]}}
    """#.utf8))
    var media = guideCurrent
    media.cid = 45
    media.aid = 0
    let guide = EpisodeGuide(raw,media:media,parts:[])
    let scope = HistoryScope(primary:11,history:22)
    let other = HistoryScope(primary:22)
    guard let target = CollectionSubscription.Target(guide,source:media,scope:scope,offline:false) else {
        check(false,"UGC section fallback resolves a valid local target"); return
    }
    check(target.id == 97 && target.storageKey == "11_97" && guide.collectionPosition(media) == "2/3",
          "prefer exact CID and count outer episodes across sections in server order")
    check(target.relationFields == ["bvid":media.bv],"relation accepts BV without an aid")
    let (add,form) = target.command(subscribe:true)
    let (remove,undo) = target.command(subscribe:false)
    check(add.post && remove.post && add.url == "https://api.bilibili.com/x/v3/fav/season/fav" &&
          remove.url == "https://api.bilibili.com/x/v3/fav/season/unfav" &&
          form == ["platform":"web","season_id":"97"] && form == undo,
          "use season ID, never a folder ID, and leave CSRF insertion to exchange")
    media.cid = 47
    check(guide.collectionPosition(media) == "2/3","a repeated BV's nested CID stays with the correct outer episode")
    media.cid = 44
    media.aid = 902
    check(guide.collectionPosition(media) == "1/3","locate the first outer episode by its nested CID")
    check(CollectionSubscription.Target(guide,source:media,scope:scope,offline:false)?.relationFields ==
          ["bvid":media.bv,"aid":"902"],"relation carries a known aid")
    check(CollectionSubscription.Target(guide,source:media,scope:scope,offline:true) == nil &&
          CollectionSubscription.Target(guide,source:media,scope:HistoryScope(),offline:false) == nil &&
          CollectionSubscription.Target(EpisodeGuide.playlist([media,guideCurrent]),source:media,scope:scope,offline:false) == nil,
          "offline, guest and external queues cannot create subscriptions")
    media.bv = "BV0000000011"
    check(CollectionSubscription.Target(guide,source:media,scope:scope,offline:false) == nil,
          "a replaced video cannot reuse the old guide")
    func allowed(_ current:HistoryScope,_ account:Int?,locked:Bool = false,hidden:Bool = false) -> Bool {
        target.allowed(current,account:account,locked:locked,privateMode:hidden)
    }
    check(allowed(scope,11) && !allowed(scope,22) && !allowed(other,22) && !allowed(scope,nil) &&
          !allowed(HistoryScope(primary:11,history:22),11),"reject history identity, account changes and stale sessions")
    check(!allowed(scope,11,locked:true) && !allowed(scope,11,hidden:true),"lock and private mode suppress subscriptions")
    check(CollectionSubscription.flag(Wire(["season_fav":true,"favorite":false])) == true &&
          CollectionSubscription.flag(Wire(["season_fav":0,"favorite":true])) == false &&
          CollectionSubscription.flag(Wire(["favorite":true])) == nil &&
          CollectionSubscription.flag(Wire(["season_fav":2])) == nil,"season favorite is separate from video favorite")
    func readRelation(_ code:Any) -> Bool? {
        let payload:[String:Any] = ["code":code,"data":["season_fav":true]]
        return (try? CollectionSubscription.relation(Wire(payload))).flatMap(CollectionSubscription.flag)
    }
    check(readRelation(0) == true && readRelation(false) == nil && readRelation("error") == nil &&
          readRelation(1.2) == nil && readRelation(-101) == nil,"malformed or denied relation responses cannot authorize a subscription")
    let subscribed = Wire(["season_fav":true])
    let removed = Wire(["season_fav":false])
    check((try? CollectionSubscription.confirm(subscribed,previous:false)) == true &&
          (try? CollectionSubscription.confirm(removed,previous:true)) == false,
          "a completed subscription change requires matching readback")
    check((try? CollectionSubscription.confirm(subscribed,previous:true)) == nil &&
          (try? CollectionSubscription.confirm(removed,previous:false)) == nil &&
          (try? CollectionSubscription.confirm(Wire(["favorite":1]),previous:nil)) == nil,
          "missing or stale readback requires query, never a second mutation")
    check((try? CollectionSubscription.confirm(removed,previous:nil)) == false &&
          (try? CollectionSubscription.confirm(subscribed,previous:nil)) == true,
          "manual refresh accepts either explicit server state")
    var book = CollectionSubscription()
    check(book.begin(target,expected:true) == nil && book.begin(target,expected:false) == nil,
          "unknown subscription cannot trigger a mutation")
    check(book.receive(false,for:target,since:nil),"a fresh relation fills the current session")
    let stamp = book.revision(target)
    guard let first = book.begin(target,expected:false) else { check(false,"start season subscription"); return }
    check(book.begin(target,expected:false) == nil && !book.receive(false,for:target,since:stamp),
          "duplicate subscriptions and late reads are ignored")
    check(book.finish(first,result:true) && book.value(target) == true && !book.finish(first,result:false),
          "a success is applied only once")
    check(!book.receive(false,for:target,since:stamp) && book.begin(target,expected:false) == nil,
          "old results and stale button actions cannot reverse a confirmed change")
    guard let second = book.begin(target,expected:true) else { check(false,"start cancellation"); return }
    check(book.finish(second,result:nil) && book.value(target) == nil && book.begin(target,expected:true) == nil,
          "ambiguous write failure needs a fresh lookup")
    guard let refresh = book.begin(target,expected:nil) else { check(false,"start retry"); return }
    check(refresh.expected == nil && book.finish(refresh,result:false) && book.value(target) == false,
          "manual retry reads status without resubmitting cancellation")
}
try checkCollectionSubscriptions(guideCurrent)

// CollectionEpisodePolicyTest and PlayerEpisodeMenuPolicyTest (697).
do {
    let raw = try Wire(data:Data(#"""
    {"ugc_season":{"id":17,"sections":[{"episodes":[
       {"bvid":"BV0000000011","cid":20,"arc":{"pubdate":30}},
       {"bvid":"BV0000000010","cid":21,"arc":{"pubdate":5}},
       {"bvid":"BV0000000010","cid":30,"title":"Group","arc":{"pubdate":10,"duration":120},
        "pages":[{"cid":30,"page":1},{"cid":31,"page":2,"part":"Target"}]},
       {"bvid":"BV0000000012","cid":40,"arc":{"pubdate":1}}]}]}}
    """#.utf8))
    var media = guideCurrent
    media.cid = 31
    let guide = EpisodeGuide(raw,media:media,parts:[])
    let active = guide.current(media,collection:true)
    let recent = guide.visible(collection:true,query:"",reversed:true,recent:true,current:active)
    let cards = recent.first?.cards(nested:true) ?? []
    check(active?.item.cid == 31 && recent.first?.rows.map(\.item.cid) == [30,31,20,21,40],
          "RECENT elevates the exact outer episode and preserves other source positions")
    check(cards.map { $0.rows.count } == [2,1,1,1] && cards.first?.contains(active) == true &&
          cards.first?.first.outerDuration == 120 && cards.first?.rows.last?.partTitle == "P2 · Target",
          "one card per outer episode with its own original part order")
    let original = guide.visible(collection:true,query:"",reversed:false,recent:true)
    check(original.first?.rows.map(\.item.cid) == [20,21,30,31,40] &&
          original.first?.cards(nested:true).map { $0.rows.count } == [1,1,2,1],
          "no current match keeps the original order and adjacent duplicate BVs stay separate")
    let edges = EpisodeGuide.boundaries(recent,nested:true)
    check(edges?.first == active?.anchor && edges?.last == cards.last?.id,"boundary navigation uses grouped row identities")
    let found = guide.visible(collection:true,query:"target",reversed:false,recent:true,current:active)
    let one = EpisodeGuide.boundaries(found,nested:true)
    check(one?.first == active?.anchor && one?.last == active?.anchor &&
          found.first?.cards(nested:true).first?.first.item.cid == 31,"filtered singleton retains its exact part and parent anchor")
    check(EpisodeGuide.boundaries([],nested:true) == nil && recent.first?.cards(nested:false).count == 5,
          "empty search disables boundaries and nonvideo menus keep every original row")
    let reversed = guide.visible(collection:true,query:"",reversed:true)
    check(reversed.first?.rows.map(\.item.cid) == [20,30,31,21,40] &&
          guide.menuGroups(reverseSeason:false,recent:true,current:active).first?.rows.first?.item.cid == 30,
          "descending order preserves nested pages and full screen uses the same current episode")
    check(EpisodeGuide.exactPart(online:false,portrait:false,explicit:true,selected:true) &&
          !EpisodeGuide.exactPart(online:false,portrait:false,explicit:true),
          "manual picks reject stale CIDs without disabling repair of obsolete queued parts")
}

// VideoPlayerSectionPolicyTest and PiliEpisodeNavigation.
private func checkFullscreenEpisodeSwipes() throws {
    let source = try Wire(data:Data(#"""
    {"bvid":"BV0000000012","cid":201,
     "pages":[{"cid":0},{"cid":201,"page":1,"part":"First"},{"cid":202,"page":2,"part":"Second"}],
     "ugc_season":{"id":701,"sections":[
        {"episodes":[{"bvid":"BV0000000013","cid":300,"arc":{"pubdate":30}},
                     {"bvid":"BV0000000011","cid":100,"arc":{"pubdate":10}}]},
        {"episodes":[{"bvid":"BV0000000012","cid":201,"arc":{"ctime":20}},
                     {"bvid":"BV0000000014","cid":400},
                     {"bvid":"BV0000000015","cid":500}]}]}}
    """#.utf8))
    let info = try VideoMetadata(source,expected:"BV0000000012")
    let guide = info.guide
    let part1 = info.media
    var part2 = part1
    part2.cid = 202
    // PortraitCollectionPolicyTest and PortraitPlaybackAdvancePolicyTest.
    do {
        guard let first = PortraitSeries(source:part1,guide:guide),
              let second = PortraitSeries(source:part2,guide:guide) else { throw Failure("竖屏分 P 测试数据不可用") }
        let direct = second.neighbors(includeSeason:true,reverse:false)
        let reverse = second.neighbors(includeSeason:true,reverse:true)
        check(direct.before.map(\.cid) == [100,201] && direct.after.map(\.cid) == [300,400,500],
              "portrait previous season before previous P, current BV parts ahead of other episodes")
        check(reverse.before.map(\.cid) == [500,400,300,201] && reverse.after.map(\.cid) == [100],
              "reverse only the display order of portrait collection episodes")
        guard case let .target(p2) = first.end(mode:.automatic,autoParts:true,autoList:true),
              case let .target(next) = second.end(mode:.ordered,autoParts:false,autoList:false),
              let tail = PortraitSeries(source:direct.after[2],guide:EpisodeGuide(),inherited:guide),
              case let .target(wrapped) = tail.end(mode:.loop,autoParts:false,autoList:false)
        else { throw Failure("竖屏合集续播策略异常") }
        check(p2.key == part2.key && next.cid == 300 && wrapped.cid == 100 &&
              tail.end(mode:.ordered,autoParts:true,autoList:true) == .stop,
              "next part, chronological next episode, loop inside collection, stop before recommendations")
        check(first.end(mode:.automatic,autoParts:false,autoList:true) == .stop &&
              second.end(mode:.automatic,autoParts:true,autoList:false) == .stop &&
              second.end(mode:.repeatOne,autoParts:false,autoList:false) == .replay,
              "portrait part and season toggles are independent")
        var seed = part2
        seed.cid = 0
        var deck = PortraitDeck()
        deck.append([seed])
        let inserted = deck.expand(second,at:seed,enabled:true,reverse:false)
        let order = deck.rows.map(\.key)
        check(inserted == 2 && deck.rows.map(\.cid) == [100,201,0,300,400,500] &&
              deck.cid(seed) == 202 && deck.owns(part2,slot:seed),
              "CID-less portrait seed keeps its scroll slot after part resolution")
        let duplicates = deck.expand(second,at:seed,enabled:true,reverse:false)
        deck.append([seed,next])
        check(duplicates == 0 && deck.rows.map(\.key) == order,"metadata refresh and late recommendations never duplicate pages")
        let tap = deck.select(part1,from:seed.key,series:second)
        let back = deck.select(part2,from:part1.key,series:first)
        check(tap == part1.key && back == seed.key && deck.rows.count == order.count,
              "manual part selection and detail return reuse exact CID aliases")
        var unknown = next
        unknown.cid = 0
        var later = PortraitDeck()
        later.append([direct.before[0],seed,unknown])
        let previous = later.expand(second,at:seed,enabled:true,reverse:false)
        check(previous == 1 && later.rows.map(\.cid) == [100,201,0,0],"recommendations expand parts but do not inject unrelated seasons")
        let chosen = later.select(next,from:seed.key,series:second)
        check(chosen == unknown.key && later.cid(unknown) == next.cid,"explicit season tap binds a CID-less recommendation")
        var invalid = next
        invalid.cid = 999
        check(later.select(invalid,from:seed.key,series:second) == nil,"mismatched positive CID never falls back to a different part")
        var pager = PortraitSwitchPolicy()
        _ = pager.seed(keys:[seed.key])
        pager.remember(key:next.key,position:89,play:false)
        check(pager.handoff(from:seed.key,to:next.key,keys:order,completed:true) &&
              !pager.handoff(from:seed.key,to:next.key,keys:order,completed:true) && pager.committed == seed.key,
              "one pending automatic transition, no early playback owner change")
        check(pager.settle(candidate:next.key,keys:order,scrolling:false,offset:300,height:100) == next.key &&
              pager.restore(key:next.key) == .init(position:0,play:true),"settled collection target restarts from zero")
        check(pager.handoff(from:next.key,to:seed.key,keys:order,completed:true),"arm cancellable portrait transition")
        pager.cancelHandoff()
        check(pager.handoff(from:next.key,to:part1.key,keys:order,completed:false),"interrupted transition does not block a new selection")
    }
    check(guide.collectionID == 701 && guide.canSwipe && guide.published.map(\.item.cid) == [100,201,300,400,500],
          "swipe collection uses stable publish order across sections and missing dates")
    let target = guide.swipeTarget(current:part1,forward:true,reverseSeason:false)
    check(target?.item == guide.groups[0].rows[1].item && target?.number == "P2" && target?.title == "Second",
          "swipe parts before season without losing filtered page identity")
    check(guide.swipeTarget(current:part2,forward:false,reverseSeason:true)?.item.cid == 201 &&
          guide.swipeTarget(current:part1,forward:false,reverseSeason:false)?.item.cid == 100,
          "swipe previous page then previous season episode")
    check(guide.swipeTarget(current:part2,forward:true,reverseSeason:false)?.item.cid == 300 &&
          guide.swipeTarget(current:part2,forward:true,reverseSeason:true)?.item.cid == 100 &&
          guide.continuation(part2,reversed:true).map(\.cid) == [500,400,300,201,100],
          "swipe and continuous playback share reversed season boundaries")
    let ascending = guide.visible(collection:true,query:"",reversed:false)
    let descending = guide.visible(collection:true,query:"",reversed:true)
    check(ascending.map { $0.rows.map(\.item.cid) } == [[100,300],[201,400,500]],
          "collection sheet sorts each section by date with missing dates last")
    check(descending.map { $0.rows.map(\.item.cid) } == [[300,100],[500,400,201]],
          "collection descending reverses equal dates and unknown dates within their section")
    let menu = guide.menuGroups(reverseSeason:true)
    check(menu.first?.rows.map(\.item.cid) == [201,202] &&
          menu.dropFirst().flatMap(\.rows).map(\.id) == descending.flatMap(\.rows).map(\.id),
          "fullscreen menu and collection sheet share order without reversing the current parts")
    for reversed in [false,true] {
        let entries = guide.continuation(part2,reversed:reversed)
        let i = EpisodeGuide.playbackIndex(of:part2,in:entries,external:false)
        let expected = reversed ? 100 : 300
        let index = entries.firstIndex { $0.cid == expected }
        let remote = PlayerRemoteSession.adjacent(current:i,count:entries.count,next:true,wrap:false)
        check(index != nil && remote == index,"remote next after the last part respects collection order")
        let next = CompletionChoice.automatic.next(current:part2.cid,parts:[201,202],index:i,
            count:entries.count,autoParts:true,autoList:true)
        check(index.map { next == .entry($0) } == true,
              "autoplay after P2 finds the parent BV even when the collection stores P1")
        check(EpisodeGuide.playbackIndex(of:part2,in:entries,external:true) == nil,
              "external queues never substitute another CID of the same BV")
    }
    var foreign = part1
    foreign.cid = 303
    check(guide.swipeTarget(current:foreign,forward:true,reverseSeason:false) == nil,
          "obsolete swipe selection never skips an unknown part")
    let standalone = try VideoMetadata(Wire(["bvid":part1.bv,"cid":201,"pages":[["cid":201],["cid":202]]]),expected:part1.bv)
    check(standalone.guide.swipeTarget(current:part1,forward:false,reverseSeason:false) == nil &&
          standalone.guide.swipeTarget(current:part2,forward:true,reverseSeason:false) == nil &&
          !EpisodeGuide.playlist([part1,part2]).canSwipe,"swipe never wraps or borrows an external playlist")
    check(ScreenDrag.mode(x:400,width:800,dx:2,dy:16,switchEpisodes:true) == .episode &&
          ScreenDrag.mode(x:400,width:800,dx:2,dy:16) == nil,"swipe center vertical is opt-in at gesture start")
    check(ScreenDrag.mode(x:120,width:800,dx:3,dy:40,switchEpisodes:true) == .shade &&
          ScreenDrag.mode(x:680,width:800,dx:3,dy:40,switchEpisodes:true) == .volume &&
          ScreenDrag.mode(x:400,width:800,dx:50,dy:20,switchEpisodes:true) == .seek,
          "swipe preserves both vertical edges and horizontal seek")
    var gesture = ViewportSwipe(key:part1.key,x:400,y:200,width:800,height:400,switchEpisodes:true)!
    check(gesture.update(key:part1.key,x:400,y:197,width:800,height:400,touches:1) == nil &&
          gesture.update(key:part1.key,x:402,y:185,width:800,height:400,touches:1) == .episode,
          "swipe starts only after slop")
    check(gesture.update(key:part1.key,x:402,y:110,width:800,height:400,touches:2) == nil && gesture.invalid &&
          gesture.update(key:part1.key,x:402,y:92,width:800,height:400,touches:1) == nil,
          "pinch cancels the pending episode swipe")
    let up = EpisodeSwipeMotion(drag:-80,height:400,hasTarget:true)
    check(up.commit && up.offset == -80 && up.progress == 1 &&
          !EpisodeSwipeMotion(drag:79.99,height:400,hasTarget:true).commit,"swipe commit at one fifth of the viewport")
    check(!EpisodeSwipeMotion(drag:55,height:200,hasTarget:true).commit &&
          EpisodeSwipeMotion(drag:56,height:200,hasTarget:true).commit &&
          EpisodeSwipeMotion(drag:500,height:200,hasTarget:true).offset == 200,"swipe minimum 56 points and full height clamp")
    let edge = EpisodeSwipeMotion(drag:-400,height:400,hasTarget:false)
    check(!edge.commit && edge.offset < 0 && edge.offset > -32 &&
          abs(edge.offset + EpisodeSwipeMotion(drag:400,height:400,hasTarget:false).offset) < 0.001,
          "swipe resistance is symmetric and never commits beyond the boundary")
    check(!EpisodeSwipeMotion(drag:.infinity,height:400,hasTarget:true).commit &&
          EpisodeSwipeMotion(drag:100,height:0,hasTarget:true).offset == 0,"swipe rejects invalid motion")
    let settings = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"collectionSwipeSwitchEnabled":false}}}"#.utf8))
    check(settings["collectionSwipeSwitchEnabled"] as? Bool == false,"swipe preference survives a profile restore")
}
try checkFullscreenEpisodeSwipes()

// FullscreenPlayerOverlay and VideoPlayerSectionPolicy.
// VideoPlayerSectionPolicyTest, VideoGestureFeedbackPolicyTest.
do {
    func window(_ full:Bool = false,portrait:Bool = false,center:Bool = true,inline:Bool = true,
                reverse:Bool = false,minimize:Bool = true) -> PlayerWindowSwipe {
        PlayerWindowSwipe(key:"movie",full:full,portrait:portrait,center:center,inline:inline,
                          reverse:reverse,minimize:minimize)
    }
    let normal = window(),full = window(true),reverse = window(reverse:true)
    check(normal.hint(-25)?.progress == 0.5 && normal.hint(-50)?.commit == false &&
          normal.hint(-50.1)?.commit == true && normal.hint(-150)?.progress == 1,
          "fullscreen entry is strictly beyond 50 points although progress is clamped")
    check(normal.hint(-70)?.action == .enter && window(portrait:true).hint(-70)?.action == .portrait &&
          full.hint(51)?.action == .exit && full.hint(-120) == nil,"inline orientation and full exit use opposite directions")
    check(reverse.hint(60)?.action == .enter && reverse.hint(-60) == nil &&
          window(true,reverse:true).hint(-60)?.action == .exit && window(true,reverse:true).hint(70) == nil,
          "reverse mode cannot accidentally navigate back")
    check(normal.hint(32)?.progress == 0.5 && normal.hint(63.9)?.commit == false &&
          normal.hint(64)?.commit == true && normal.hint(64)?.action == .back,
          "downward navigation has its own inclusive 64-point threshold")
    check(normal.hint(.nan) == nil && normal.hint(.infinity) == nil && normal.hint(0) == nil &&
          window(minimize:false).hint(75) == nil,"invalid or disallowed movements cannot emit an action")
    check(window(center:false).hint(-60)?.action == .enter && !window(true,center:false).available &&
          !window(center:false,inline:false,minimize:false).available,"inline-only preference cannot capture fullscreen swipes")
    func gesture(_ config:PlayerWindowSwipe,x:Double = 200,episode:Bool = false) -> ViewportSwipe? {
        ViewportSwipe(key:"movie",x:x,y:140,width:400,height:300,switchEpisodes:episode,window:config)
    }
    check(gesture(normal,x:100) == nil && gesture(normal,x:310) == nil &&
          gesture(normal,x:120) != nil && gesture(normal,x:280) != nil,"inline gesture is restricted to the viewport center")
    var up = gesture(normal)!
    check(up.update(key:"movie",x:203,y:72,width:400,height:300,touches:1,context:normal) == nil &&
          up.windowClaimed,"the window gesture does not also send an AVKit seek")
    _ = up.update(key:"movie",x:203,y:71,width:400,height:300,touches:2,context:normal)
    check(up.invalid && !up.windowClaimed,"a second finger cancels the pending action")
    var changed = gesture(normal)!
    _ = changed.update(key:"movie",x:200,y:60,width:400,height:300,touches:1,context:reverse)
    check(changed.invalid && !changed.windowClaimed,"a setting or presentation change invalidates the original contact")
    var horizontal = gesture(normal)!
    _ = horizontal.update(key:"movie",x:260,y:141,width:400,height:300,touches:1,context:normal)
    check(horizontal.invalid && !horizontal.windowClaimed,"do not add horizontal scrubbing to inline playback")
    var episodes = gesture(full,episode:true)!
    check(episodes.update(key:"movie",x:200,y:224,width:400,height:300,touches:1,context:full) == .episode &&
          !episodes.windowClaimed,"the existing episode gesture has priority")
    var left = gesture(full,x:90)!,right = gesture(full,x:315)!,middle = gesture(full)!
    check(left.update(key:"movie",x:91,y:80,width:400,height:300,touches:1,context:full) == .shade &&
          right.update(key:"movie",x:314,y:80,width:400,height:300,touches:1,context:full) == .volume &&
          middle.update(key:"movie",x:260,y:143,width:400,height:300,touches:1,context:full) == .seek,
          "fullscreen levels and horizontal progress retain their original routes")
    let profile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"centerSwipeToFullscreenEnabled":false,"portraitSwipeToFullscreenEnabled":true,"portraitSwipeDownMinimizeEnabled":false,"fullscreenGestureReverse":true,"videoPageStoryEnabled":false}}}"#.utf8))
    check(profile["centerSwipeToFullscreenEnabled"] as? Bool == false &&
          profile["portraitSwipeToFullscreenEnabled"] as? Bool == true &&
          profile["portraitSwipeDownMinimizeEnabled"] as? Bool == false &&
          profile["fullscreenGestureReverse"] as? Bool == true &&
          profile["videoPageStoryEnabled"] as? Bool == false,"window gesture settings survive backup restore")
}
check(ScreenDrag.span(30) == 30 && ScreenDrag.span(-1) == 0,"short clip follows duration")
check(abs(ScreenDrag.span(600)-86.07) < 0.1 && ScreenDrag.span(1380) == 100,"official medium clip curve")
check(ScreenDrag.span(2700) == 120 && abs(ScreenDrag.span(3600)-249.72) < 0.2,"long clip seek curve")
check(ScreenDrag.accepts(x:48,y:48,width:800,height:400) && !ScreenDrag.accepts(x:760,y:70,width:800,height:400),"leave side edges for system gestures")
check(!ScreenDrag.accepts(x:400,y:360,width:800,height:400) && !ScreenDrag.accepts(x:400,y:28,width:800,height:400),"exclude system player controls")
check(ScreenDrag.mode(x:400,width:800,dx:12,dy:10) == .seek && ScreenDrag.mode(x:400,width:800,dx:11,dy:10) == nil,"require horizontal intent")
check(ScreenDrag.mode(x:80,width:800,dx:1,dy:20) == .shade && ScreenDrag.mode(x:670,width:800,dx:-2,dy:-20) == .volume,"side gestures target the player")
check(ScreenDrag.target(start:14,duration:30,dx:50,width:100,fixed:0) == 29,"preview a relative position")
check(ScreenDrag.target(start:90,duration:100,dx:50,width:100,fixed:30) == 100 && ScreenDrag.target(start:3,duration:50,dx:-20,width:100,fixed:30) == 0,"clamp both ends")
check(ScreenDrag.target(start:0,duration:30,dx:12,width:0,fixed:0) == nil && ScreenDrag.target(start:0,duration:.nan,dx:12,width:400,fixed:0) == nil,"ignore invalid timelines")
check(ScreenDrag.cancel(x:10,y:20,width:800,height:400) && ScreenDrag.cancel(x:700,y:50,width:800,height:400) && !ScreenDrag.cancel(x:300,y:20,width:800,height:400),"two upper corners cancel a seek")
check(!ScreenDrag.commit(start:0,target:0.799) && ScreenDrag.commit(start:10,target:10.8),"tiny drags ignored")
check(ScreenDrag.temporaryRate(0) == 2 && ScreenDrag.temporaryRate(44) == 2.5 && ScreenDrag.temporaryRate(-88) == 1.25,"hold speed step boundaries")
check(ScreenDrag.temporaryRate(900) == 5 && ScreenDrag.temporaryRate(-900) == 0.5 && ScreenDrag.temporaryRate(.nan) == 2,"hold speed limits")

let compatibleFields = try CompatiblePlayback.fields(guideCurrent,quality:120)
check(compatibleFields["platform"] == "html5" && compatibleFields["fnval"] == "1" && compatibleFields["qn"] == "80" && compatibleFields["cid"] == "3","single file HTML5 fields")
check(compatibleFields["access_key"] == nil && compatibleFields["sessdata"] == nil,"public playback fields omit credentials")
for failure in [401,403,412,429,451,-101,-352,-412,-10403] {
    check(!CompatiblePlayback.allowed(guideCurrent,code:failure,offline:false),"respect platform status \(failure)")
}
check(!CompatiblePlayback.allowed(guideCurrent,code:0,offline:true),"never send offline item for public fallback")
let oneFileInfo = Wire(["quality":64,"durl":[["url":"https://test.bilivideo.com/one.mp4","length":27000,"backup_url":["https://test.bilivideo.com/backup.mp4"]]]])
let oneFileRoute = try CompatiblePlayback.read(oneFileInfo)
check(oneFileRoute.choices.count == 1 && oneFileRoute.select(80).urls.count == 2 && oneFileRoute.select(80).id == 64 && oneFileRoute.duration == 27 && oneFileRoute.sounds.isEmpty,"validated single file route and backup")
check((try? CompatiblePlayback.read(Wire(["durl":[["url":"https://test.bilivideo.com/one.mp4"],["url":"https://test.bilivideo.com/two.mp4"]]]))) == nil,"never play an incomplete multi-segment file")
check((try? CompatiblePlayback.read(Wire(["durl":[["url":"https://not-bilibili.invalid/one.mp4"]]]))) == nil,"do not trust arbitrary fallback hosts")
check((try? CompatiblePlayback.read(Wire(["v_voucher":"required","durl":[["url":"https://test.bilivideo.com/one.mp4"]]]))) == nil,"respect playback verification")

// Per-output calibration keeps the primary video clock unchanged.
check(SoundCalibration.normalize(-999) == -300 && SoundCalibration.normalize(999) == 300,"clamp sound calibration")
check(SoundCalibration.normalize(13) == 25 && SoundCalibration.normalize(-12) == 0,"25 ms calibration increments")
check(SoundCalibration.position(5,offset:250,duration:60) == 4.75,"advance picture relative to audio")
check(SoundCalibration.position(5,offset:-250,duration:60) == 5.25,"delay picture relative to audio")
check(SoundCalibration.position(0.1,offset:300,duration:60) == 0 && SoundCalibration.position(59.9,offset:-300,duration:60) == 60,"bound audio target at media edges")
check(SoundCalibration.position(.nan,offset:-25,duration:60) == 0 && SoundCalibration.delta(video:5,audio:.nan) == nil,"skip unknown playback times")
check(SoundCalibration.delta(video:1.5,audio:1.6) == 100 && SoundCalibration.delta(video:5,audio:4.9) == -100,"signed audio versus picture difference")

// Scope video interactions to a specific signed-in account and BV/aid pair.
var testActionMedia = guideCurrent
testActionMedia.aid = 12
let videoActor = ActionTarget(testActionMedia,owner:7,limit:1)!
check(ActionTarget(testActionMedia,owner:nil) == nil && ActionTarget(guideCurrent,owner:7) == nil,"no scoped actions without account and aid")
check(videoActor.matches(testActionMedia,owner:7) && !videoActor.matches(testActionMedia,owner:8),"account switches invalidate video dialogs")
check(videoActor.limit == 1 && videoActor.relationFields["aid"] == "12" && videoActor.folderFields["rid"] == "12" && videoActor.folderFields["type"] == "2","reprint coin limit and folder lookup bind to selected video")
var secondActionMedia = testActionMedia
secondActionMedia.cid = 6
check(videoActor.matches(secondActionMedia,owner:7),"all parts share video reactions")
secondActionMedia.aid = 44
check(!videoActor.matches(secondActionMedia,owner:7),"stale video response rejected")
let reactionSample = VideoResponseState(videoActor,Wire(["like":true,"attention":false,"favorite":1,"coin":1]))
check(reactionSample.liked == true && reactionSample.follows == false && reactionSample.favorite == true && reactionSample.coins == 1,"read video action states")
let missingSample = VideoResponseState(videoActor,Wire(["coin":-2,"favorite":"unknown"]))
check(missingSample.favorite == nil && missingSample.coins == nil && missingSample.liked == nil,"missing state must not falsely clear a reaction")

// P2: ViewInfo.stat counts stay separate from the signed-in viewer's states.
check(Format.stat(0) == "0" && Format.stat(9_999) == "9999" && Format.stat(10_000) == "1.0万" &&
      Format.stat(12_345) == "1.2万" && Format.stat(100_000_000) == "1.0亿",
      "P2 stat formatting matches upstream FormatUtils.formatStat including one decimal place")
let countJSON = try Wire(data:Data("{\"stat\":{\"like\":9223372036854775808,\"coin\":-3,\"favorite\":0,\"share\":\"42\",\"reply\":1.5}}".utf8))["stat"]
check(countJSON["like"].actionCount == .overflow,"P2 overflow is not wrapped or treated as zero")
check(countJSON["coin"].actionCount == .negative,"P2 negative count stays distinct")
check(countJSON["favorite"].actionCount == .known(0),"P2 real zero is known zero")
check(countJSON["share"].actionCount == .known(42),"P2 integer strings are accepted")
check(countJSON["reply"].actionCount == .invalid,"P2 fractional counts are invalid")
check(countJSON["missing"].actionCount == .missing,"P2 absent field is missing")
check(Wire(["count":true])["count"].actionCount == .invalid && Wire(["count":NSNull()])["count"].actionCount == .missing,
      "P2 booleans and null are not counts")
check(VideoActionCount.parse("42万") == .invalid && VideoActionCount.parse("3.2") == .invalid &&
      VideoActionCount.parse(" 0007 ") == .known(7) && VideoActionCount.parse("12e2") == .invalid,
      "only integer digits may be supplied as statistics")
let parsedStats = VideoActionStats(Wire(["like":12_345,"coin":0,"favorite":-1,"share":0,"reply":42]))
check(parsedStats.text(for:.like,fallback:"点赞") == "1.2万" &&
      parsedStats.text(for:.coin,fallback:"投币") == "0" &&
      parsedStats.text(for:.favorite,fallback:"收藏") == "收藏" &&
      parsedStats.text(for:.share,fallback:"分享") == "分享" &&
      parsedStats.text(for:.reply,fallback:"评论") == "评论 42",
      "P2 known zero, formatted totals, share fallback and invalid counts stay distinct")
let missingStats = VideoActionStats()
check(missingStats.text(for:.like,fallback:"点赞") == "点赞" &&
      missingStats.text(for:.coin,fallback:"投币") == "投币" &&
      missingStats.text(for:.share,fallback:"分享") == "分享" &&
      missingStats.text(for:.reply,fallback:"评论") == "评论",
      "P2 missing counts show action text, never fabricated zero")
check(VideoActionCount.known(Int.max).adding(1) == .overflow &&
      VideoActionCount.known(0).adding(-1) == .known(0) &&
      VideoActionCount.known(5).adding(-2) == .known(3) &&
      VideoActionCount.missing.adding(1) == .missing &&
      VideoActionCount.overflow.adding(-1) == .overflow,
      "P2 count deltas clamp at zero and saturate to overflow without trapping")

var statsMedia = Media(Wire(["bvid":"BV1234567890","aid":12,"cid":3,"title":"统计样本"]))!
statsMedia.actionStats = VideoActionStats(Wire(["like":100,"coin":200,"favorite":300,"share":400,"reply":500]))
let metadataWithStats = try VideoMetadata(Wire(["bvid":"BV1234567890","aid":12,"cid":3,
    "stat":["like":100,"coin":200,"favorite":300,"share":400,"reply":500]]),expected:"BV1234567890")
check(metadataWithStats.media.actionStats?.like == .known(100) &&
      metadataWithStats.media.actionStats?.coin == .known(200) &&
      metadataWithStats.media.actionStats?.favorite == .known(300) &&
      metadataWithStats.media.actionStats?.share == .known(400) &&
      metadataWithStats.media.actionStats?.reply == .known(500),
      "P2 getVideoInfo stat flows through VideoMetadata into Media")
let metadataNoStats = try VideoMetadata(Wire(["bvid":"BV1234567890","cid":3]),expected:"BV1234567890")
check(metadataNoStats.media.actionStats == nil,"P2 omitted stat stays unknown rather than zero")
var encodedMedia = try JSONSerialization.jsonObject(with:JSONEncoder().encode(statsMedia)) as! [String:Any]
encodedMedia.removeValue(forKey:"actionStats")
let legacyDecoded = try JSONDecoder().decode(Media.self,from:JSONSerialization.data(withJSONObject:encodedMedia))
check(legacyDecoded.actionStats == nil && legacyDecoded.bv == statsMedia.bv && legacyDecoded.aid == statsMedia.aid,
      "P2 old cached Media without actionStats still decodes")
let newDecoded = try JSONDecoder().decode(Media.self,from:JSONEncoder().encode(statsMedia))
check(newDecoded.actionStats == statsMedia.actionStats,"P2 action stats round-trip through the cache model")

var statsActionMedia = testActionMedia
statsActionMedia.actionStats = VideoActionStats(Wire(["like":100,"coin":200,"favorite":300,"share":400,"reply":500]))
let statsActor = ActionTarget(statsActionMedia,owner:7,limit:2)!
var engagement = VideoResponseState(statsActor,Wire(["like":false,"favorite":false,"coin":0]))
check(engagement.stats?.like == .known(100) && engagement.coins == 0,
      "P2 relation seed carries totals while personal coin count starts at zero")
engagement.applyLike(true)
check(engagement.liked == true && engagement.stats?.like == .known(101),"P2 confirmed like increments total once")
engagement.applyLike(true)
check(engagement.stats?.like == .known(101),"P2 repeated confirmed like does not double count")
engagement.applyLike(false)
check(engagement.liked == false && engagement.stats?.like == .known(100),"P2 confirmed unlike decrements total once")
engagement.applyFavorite(true)
engagement.applyFavorite(true)
check(engagement.favorite == true && engagement.stats?.favorite == .known(301),"P2 favorite selection and total update once")
engagement.applyFavorite(false)
check(engagement.stats?.favorite == .known(300),"P2 unfavorite decrements total")
engagement.applyCoin(added:1,personalTotal:1,alsoLike:false)
check(engagement.coins == 1 && engagement.stats?.coin == .known(201) && engagement.liked == false,
      "P2 personal coin count and total coin count update separately")
engagement.applyCoin(added:1,personalTotal:2,alsoLike:true)
check(engagement.coins == 2 && engagement.stats?.coin == .known(202) && engagement.liked == true &&
      engagement.stats?.like == .known(101),"P2 coin plus like updates both totals only for confirmed additions")
engagement.applyCoin(added:1,personalTotal:2,alsoLike:true)
check(engagement.stats?.coin == .known(202) && engagement.stats?.like == .known(101),
      "P2 duplicate already-liked coin callback is idempotent for totals")
engagement.applyCoin(added:1,personalTotal:1,alsoLike:false)
engagement.applyCoin(added:3,personalTotal:3,alsoLike:true)
check(engagement.coins == 2 && engagement.stats?.coin == .known(202),"stale or impossible coin replies cannot change either count")
var noStats = VideoResponseState(videoActor,Wire(["like":false]))
noStats.applyLike(true)
check(noStats.liked == true && noStats.stats == nil,"absent total object stays absent")
var unknownEngagement = VideoResponseState(videoActor,Wire(["like":false]),stats:VideoActionStats())
unknownEngagement.applyLike(true)
check(unknownEngagement.liked == true && unknownEngagement.stats?.like == .missing &&
      unknownEngagement.stats?.text(for:.like,fallback:"点赞") == "点赞",
      "P2 unknown total is not fabricated when personal like succeeds")
var overflowEngagement = VideoResponseState(statsActor,Wire(["like":false]))
overflowEngagement.stats?.like = .known(Int.max)
overflowEngagement.applyLike(true)
check(overflowEngagement.stats?.like == .overflow &&
      overflowEngagement.stats?.text(for:.like,fallback:"点赞") == "点赞",
      "P2 total overflow falls back to text instead of wrapping or showing zero")
check(videoActor.id != ActionTarget(secondActionMedia,owner:7)!.id &&
      statsActor.matches(statsActionMedia,owner:7) && !statsActor.matches(statsActionMedia,owner:8),
      "P2 stale video and account callbacks cannot match the current action target")

let viewerSession = UUID()
let scopedTarget = ActionTarget(testActionMedia,owner:7,session:viewerSession)!
check(scopedTarget.matches(testActionMedia,owner:7,session:viewerSession) &&
      !scopedTarget.matches(testActionMedia,owner:7,session:UUID()) &&
      scopedTarget.id != ActionTarget(testActionMedia,owner:7,session:UUID())!.id,
      "a later login with the same owner must reject prior action responses")
let testFolderList = Wire(["list":[["id":29,"fid":99,"mid":7,"fav_state":1],["id":10,"mid":7,"fav_state":1],["fid":12,"attr":1,"fav_state":0],["id":4,"fav_state":0]]])
let oldVideoFolders = try VideoFolders(videoActor,testFolderList)
check(oldVideoFolders.original == [29,10] && oldVideoFolders.entries.map(\.id) == [29,10,12,4] && oldVideoFolders.entries[2].hidden,"prefer media ID, fallback to fid and preserve privacy flag")
check(!oldVideoFolders.changed && (try? oldVideoFolders.changes(comparedWith:oldVideoFolders)) == nil,"no request for unchanged folders")
var editedVideoFolders = oldVideoFolders
editedVideoFolders.selected = [12,4]
let changedFolderFields = try editedVideoFolders.changes(comparedWith:oldVideoFolders)
check(changedFolderFields["add_media_ids"] == "4,12" && changedFolderFields["del_media_ids"] == "10,29" && changedFolderFields["rid"] == "12","submit only sorted disjoint additions and removals")
let laterVideoFolders = try VideoFolders(videoActor,Wire(["list":[["id":29,"fav_state":0],["id":12,"fav_state":1],["id":4,"fav_state":0]]]))
check((try? editedVideoFolders.changes(comparedWith:laterVideoFolders)) == nil,"abort after server changes")
let otherActorFolders = try VideoFolders(ActionTarget(secondActionMedia,owner:7)!,testFolderList)
check((try? editedVideoFolders.changes(comparedWith:otherActorFolders)) == nil,"never edit another video with this selection")
check((try? VideoFolders(videoActor,Wire(["list":[["id":9,"mid":6,"fav_state":1]]]))) == nil,"reject another account's folders")
check((try? VideoFolders(videoActor,Wire(["list":[["id":9,"fav_state":1],["id":9,"fav_state":0]]]))) == nil,"reject inconsistent duplicate folder ids")
check((try? VideoFolders(videoActor,Wire(["list":[["id":9]]]))) == nil,"missing folder status cannot silently replace favorites")
editedVideoFolders.selected = [12,10,48]
check((try? editedVideoFolders.changes(comparedWith:oldVideoFolders)) == nil,"reject unknown folder ID")

// VideoActionFeedbackPolicy, VideoEngagementViewModel and ActionRepository.
// This suite only creates local request fields. It never opens a connection.
func exerciseTripleActions() throws {
    let session = UUID()
    let original = ActionTarget(statsActionMedia,owner:7,session:session)!
    let repost = ActionTarget(statsActionMedia,owner:7,limit:1,session:session)!
    let laterSession = ActionTarget(statsActionMedia,owner:7,session:UUID())!
    let changedOwner = ActionTarget(statsActionMedia,owner:8,session:session)!
    let changedVideo = ActionTarget(secondActionMedia,owner:7,session:session)!
    let unreacted = Wire(["like":0,"dislike":0,"coin":0,"favorite":0])
    let folderList = Wire(["list":[["id":44,"fid":88,"mid":7,"fav_state":0,"title":"默认收藏夹"],
                                  ["id":17,"mid":7,"fav_state":0,"title":"稍后阅读"]]])
    let folders = try VideoFolders(original,folderList)
    let start = VideoResponseState(original,unreacted)
    let clean = try TripleProgress(start,folders:folders)
    check(clean.plan.cost == 2 && clean.plan.steps == [.like,.coin(2),.favorite(44)],"original triple order and two coins")
    check(clean.plan.folderName == "默认收藏夹" && !clean.complete,"name comes from the first folder, not sorted id")
    let plan = try TriplePlan(VideoResponseState(repost,unreacted),folders:VideoFolders(repost,folderList))
    check(plan.steps == [.like,.coin(1),.favorite(44)] && plan.cost == 1,"reposts cost one coin")
    let one = VideoResponseState(original,Wire(["like":0,"coin":1,"favorite":0]))
    let topUp = try TriplePlan(one,folders:folders)
    check(topUp.cost == 0 && topUp.steps == [.like,.favorite(44)],"never top up a prior coin to two")
    let existing = try TripleProgress(VideoResponseState(original,Wire(["like":1,"coin":1,"favorite":1])),folders:nil)
    check(existing.complete && existing.plan.steps.isEmpty && existing.plan.cost == 0,"already complete requires no action")
    let coinOnly = try TriplePlan(VideoResponseState(original,Wire(["like":1,"coin":0,"favorite":1])),folders:nil)
    check(coinOnly.steps == [.coin(2)],"skip prior favorite and like")
    let missing = VideoResponseState(original,Wire(["like":1,"favorite":1]))
    check((try? TriplePlan(missing,folders:nil)) == nil,"unknown cannot authorize spending")
    check(VideoResponseState(original,Wire(["coin":false])).coins == nil,"false is not a personal coin count")
    check((try? TriplePlan(start,folders:nil)) == nil,"no default folder, no coin request")
    let empty = try VideoFolders(original,Wire(["count":0]))
    check((try? TriplePlan(start,folders:empty)) == nil,"no empty default folder")
    let moved = try VideoFolders(original,Wire(["list":[["id":48,"mid":7,"fav_state":0]]]))
    let changed = try TriplePlan(start,folders:moved)
    check(clean.plan != changed && clean.plan != topUp,"changed folder or payment invalidates confirmation")
    let alreadySaved = try VideoFolders(original,testFolderList)
    check((try? TriplePlan(start,folders:alreadySaved)) == nil,"favorite and folder disagreement prevents a charge")
    let previousFolders = try VideoFolders(laterSession,folderList)
    check((try? TriplePlan(start,folders:previousFolders)) == nil,"folder selection invalid after signing in again")
    let malformedList = Wire(["list":[["id":0,"fav_state":0],["id":32,"fav_state":0]]])
    check((try? VideoFolders(original,malformedList)) == nil,"never replace invalid first folder by the second")
    let fractional = Wire(["list":[["id":12.9,"fav_state":0]]])
    check((try? VideoFolders(original,fractional)) == nil,"do not truncate a malformed favorite folder id")
    let impossible = VideoResponseState(repost,Wire(["like":1,"coin":2,"favorite":1]))
    check((try? TriplePlan(impossible,folders:nil)) == nil,"invalid server coin count for a repost")

    var full = clean
    let id = original.id
    for step in clean.plan.steps {
        let next = full.take(current:id)
        check(next == step,"only the next approved step is available")
        let duplicate = full.take(current:id)
        check(duplicate == nil,"a pending operation cannot be sent twice")
        full.finish(.dislike(true),as:.confirmed,current:id)
        check(full.pending == step,"unrelated response cannot complete an operation")
        full.finish(step,as:.confirmed,current:id)
        full.finish(step,as:.confirmed,current:id)
    }
    check(full.complete && full.outcomes.count == 3 && full.state.coins == 2,"triple finishes once")
    check(full.state.stats?.like.intValue == 101 && full.state.stats?.favorite.intValue == 301 &&
          full.state.stats?.coin.intValue == 202,"combined coin and like do not double-increment")
    let after = full.take(current:id)
    check(after == nil,"confirmation cannot be replayed")
    for stale in [laterSession.id, changedOwner.id, changedVideo.id] {
        var late = clean
        _ = late.take(current:id)
        late.finish(.like,as:.confirmed,current:stale)
        let resumed = late.take(current:id)
        check(late.stopped && late.state.liked == false && resumed == nil,"stale results cannot alter counts or continue")
    }
    var loggedOut = clean
    let skipped = loggedOut.take(current:nil)
    check(skipped == nil && loggedOut.stopped,"sign out cancels authorization")
    var partial = clean
    for step in clean.plan.steps {
        _ = partial.take(current:id)
        partial.finish(step,as:step == .coin(2) ? .rejected : .confirmed,current:id)
    }
    check(!partial.complete && partial.state.liked == true && partial.state.coins == 0 &&
          partial.state.favorite == true,"preserve other successful actions after a rejected coin")
    var mixed = clean
    for step in clean.plan.steps {
        _ = mixed.take(current:id)
        mixed.finish(step,as:step == .like ? .rejected : .confirmed,current:id)
    }
    check(!mixed.complete && mixed.state.liked == true && mixed.outcomes.first == .rejected,
          "combined like does not conceal an earlier rejected action")
    for result in [TripleProgress.Result.uncertain,.blocked] {
        var pending = clean
        _ = pending.take(current:id)
        pending.finish(.like,as:.confirmed,current:id)
        _ = pending.take(current:id)
        pending.finish(.coin(2),as:result,current:id)
        pending.finish(.coin(2),as:.confirmed,current:id)
        let retry = pending.take(current:id)
        check(pending.stopped && retry == nil && pending.outcomes.count == 2 && pending.state.coins == 0 &&
              pending.state.favorite == false,"uncertain charge or blocked request forbids retries and further actions")
    }

    var vote = start
    vote.applyDislike(true)
    check(vote.disliked == true && vote.stats?.like.intValue == 100,"dislike cannot decrease an unrelated like")
    vote.applyLike(true)
    check(vote.disliked == false && vote.stats?.like.intValue == 101,"like clears dislike")
    vote.applyDislike(true)
    vote.applyDislike(true)
    check(vote.disliked == true && vote.liked == false && vote.stats?.like.intValue == 100,"only remove the prior like once")
    vote.applyDislike(false)
    check(vote.disliked == false && vote.liked == false,"undoing dislike never adds a like")
    check(VideoMutation.dislike(true).accepts(65007) && !VideoMutation.dislike(false).accepts(65007),"already disliked")
    check(VideoMutation.dislike(false).accepts(65005) && !VideoMutation.dislike(true).accepts(65005),"not disliked yet")
    check(!VideoMutation.like.accepts(65005) && !VideoMutation.coin(1).accepts(65007),"dislike codes do not confirm unrelated actions")
    check(VideoMutation.responseCode(Wire(["code":0])) == 0 && VideoMutation.responseCode(Wire(["code":"-101"])) == -101,"numeric API response")
    for bad in [Wire(),Wire(["code":false]),Wire(["code":"0x"]),Wire(["code":0.5]),Wire(["code":""])] {
        check(VideoMutation.responseCode(bad) == nil,"do not accept a malformed response as success")
    }
    let up = try VideoMutation.like.request(target:original,access:"local-fixture",timestamp:5)
    let down = try VideoMutation.dislike(true).request(target:original,access:"local-fixture",timestamp:5)
    let undo = try VideoMutation.dislike(false).request(target:original,access:nil,timestamp:5)
    check(up.0.post && up.1 == ["aid":"12","like":"1"],"web like receives no app credential")
    check(down.0.post && down.0.url == Endpoint.dislikeVideo.url && down.1["dislike"] == "0" &&
          down.1["access_key"] == "local-fixture" && undo.1 == ["aid":"12","dislike":"1"],"first-party dislike directions")
    let web = try VideoMutation.coin(2).request(target:original,access:nil,timestamp:5)
    let app = try VideoMutation.coin(1,alsoLike:false).request(target:original,access:"local-fixture",timestamp:5)
    check(web.0.post && web.0.url == Endpoint.coinVideo.url && web.1 == ["aid":"12","multiply":"2","select_like":"1"],"web coin with like")
    check(app.0.post && app.0.url == Endpoint.coinVideoApp.url && app.1["select_like"] == "0" &&
          app.1["ts"] == "5" && app.1["sign"]?.count == 32,"app coin is a single signed request")
    let save = try VideoMutation.favorite(44).request(target:original,access:"local-fixture",timestamp:5)
    check(save.0.post && save.1["access_key"] == nil && save.1["rid"] == "12" && save.1["add_media_ids"] == "44","favorite only the chosen media folder")
    check((try? VideoMutation.coin(2).request(target:repost,access:nil,timestamp:1)) == nil &&
          (try? VideoMutation.favorite(0).request(target:original,access:nil,timestamp:1)) == nil,"invalid costs and destinations refused")
}
try exerciseTripleActions()

check(PlayerRestart.position(12.78,duration:90) == 12,"manual retry retains volatile progress without depending on history")
check(PlayerRestart.position(85,duration:90) == 0 && PlayerRestart.position(84.999,duration:90) == 84,"within five seconds of the end starts over")
check(PlayerRestart.position(12,duration:0) == 12 && PlayerRestart.position(.nan,duration:0) == nil && PlayerRestart.position(0,duration:90) == nil,"unknown clocks use the normal resume policy")
check(PlayerRestart.part(guideCurrent,confirmed:true) == guideCurrent.cid && PlayerRestart.part(guideCurrent,confirmed:false) == nil,"preserve only a confirmed page when reloading")
var branchRetry = guideCurrent
branchRetry.interactive = true
check(PlayerRestart.part(branchRetry,confirmed:true) == nil,"do not treat an interactive node as an ordinary part")

check(PlayerRestart.sample(17.23,playable:true,seeking:false) == 17.23,"take the paused time even between timer ticks")
check(PlayerRestart.sample(0,playable:false,seeking:false) == nil,"unloaded zero cannot replace resume position")
check(PlayerRestart.sample(3.2,playable:true,seeking:true) == nil,"do not take the old timestamp during a pending seek")
check(PlayerRestart.sample(0,playable:true,seeking:false) == 0,"native scrub to the beginning")
check(PlayerRestart.sample(.infinity,playable:true,seeking:false) == nil && PlayerRestart.sample(-1,playable:true,seeking:false) == nil,"ignore invalid player clocks")

check(RateChoices.parse(" 1.37x ") == 1.37 && RateChoices.parse("0.1") == 0.1 && RateChoices.parse("8") == 8,"upstream custom speed syntax")
check(["0.01","8.01","-1","1.234","1.","1e1","NaN","2×","2..3"].allSatisfy { RateChoices.parse($0) == nil },"ignore invalid or out of range speeds")
// SoftwareDecodeOverloadBannerPolicyTest: avoid mistaking a seek, startup,
// buffered pause or short jitter for a network problem. Use deterministic time.
private func checkWeakPlayback() throws {
    let scope = WeakPlayback.Scope(session:UUID(),media:"A:1",quality:80,link:.wifi)
    let offer = WeakPlayback.Offer(scope:scope,quality:64,reason:.long)
    let choices = [80,16,64,112,32,0,-1]
    check(offer.valid(scope,choices:choices) && WeakPlayback.lower(16,choices) == nil,
          "suggest nearest available lower video track, independent of order")
    check(!offer.valid(nil,choices:choices) && !offer.valid(scope,choices:[80,16]) &&
          !offer.valid(.init(session:scope.session,media:"A:2",quality:80,link:.wifi),choices:choices) &&
          !offer.valid(.init(session:scope.session,media:"A:1",quality:80,link:.cellular),choices:choices) &&
          !offer.valid(.init(session:UUID(),media:"A:1",quality:80,link:.wifi),choices:choices),
          "stale network, episode, session or track choices cannot change playback")
    var learning = WeakPlayback.Learning()
    var watch = WeakPlayback()
    func poll(_ ms:Int,_ waiting:Bool,_ forward:Double = 0) -> WeakPlayback.Reason? {
        watch.sample(ms,waiting:waiting,forward:forward,learning:learning)
    }
    func waitFor(_ start:Int,_ duration:Int,_ forward:Double = 0) -> WeakPlayback.Reason? {
        var result:WeakPlayback.Reason?
        for time in stride(from:start,to:start+duration,by:100) {
            if let reason = poll(time,true,forward) { result = reason }
        }
        return poll(start+duration,true,forward) ?? result
    }
    check(waitFor(0,8000) == nil,"initial loading never counts")
    _ = poll(8200,false)
    check(waitFor(8500,8000,2.51) == nil,"ample buffered content is not a network stall")
    watch.transition(16600,seek:true)
    _ = poll(16700,false)
    check(waitFor(18000,8200) == nil,"seek grace covers the entire resulting stall")
    _ = poll(26300,false)
    check(waitFor(26500,7499,2.5) == nil && poll(34000,true,2.5) == .long,"sustained network underrun threshold")
    _ = poll(34100,false)
    for t in stride(from:34600,through:42100,by:500) { _ = poll(t,false) }
    check(!watch.recovered(42099) && watch.recovered(42100),"eight seconds of uninterrupted recovery")
    watch = WeakPlayback()
    _ = poll(0,false)
    func stall(_ time:Int,_ duration:Int) -> WeakPlayback.Reason? {
        let result = waitFor(time,duration)
        return poll(time+duration,false) ?? result
    }
    check(stall(1000,1199) == nil && stall(4000,1600) == nil && stall(6500,1400) == nil,
          "ignore short jitter, merge closely spaced stalls")
    check(stall(9800,1300) == nil && waitFor(13000,1200) == .frequent(3),
          "third effective stall may suggest lower quality before recovery")
    check(watch.recent(34200) && !watch.recent(34201),"manual feedback window ends at twenty seconds")
    watch.dismiss()
    check(waitFor(14400,9000) == nil && watch.dismissed,"dismissal suppresses repeats for the same scope")
    watch = WeakPlayback()
    _ = poll(0,false)
    _ = stall(500,1600)
    _ = stall(4000,1700)
    for t in stride(from:6000,through:53000,by:1000) { _ = poll(t,false) }
    check(stall(53500,1900) == nil,"expired stalls do not count")
    learning.record(.dismissed,now:100)
    check(learning.score == 2 && learning.cooldown == 700 && learning.profile.long == 9500,
          "dismissal raises the threshold and backs off ten minutes")
    learning.record(.recovered,now:800)
    check(learning.score == 3 && learning.cooldown == 1700,"second, automatic dismissal backs off fifteen minutes")
    let suite = "bilipai.weak."+UUID().uuidString
    guard let prefs = UserDefaults(suiteName:suite) else { throw Failure("无法新建弱网测试偏好") }
    defer { prefs.removePersistentDomain(forName:suite) }
    learning.save(.wifi,prefs)
    check(WeakPlayback.Learning.load(.wifi,prefs) == learning && WeakPlayback.Learning.load(.cellular,prefs).score == 0,
          "Wi-Fi does not change cellular settings")
    learning.record(.accepted,now:1800)
    learning.record(.manual,now:1900)
    check(learning.score == 0 && learning.strikes == 0 && learning.cooldown == 0,"accepted and manual feedback differ")
    for _ in 0..<8 { learning.record(.accepted,now:2000) }
    check(learning.profile.long == 5500 && learning.profile.count == 2,"sensitivity is bounded")
    for _ in 0..<8 { learning.record(.dismissed,now:3000) }
    check(learning.profile.long == 15000 && learning.cooldown == 10200,"maximum backoff is two hours")
}
try checkWeakPlayback()

check(RateChoices.list("") == Pai.speeds && RateChoices.list("2.5,2,2,0.75") == [0.75,1,2,2.5],"retain normal speed and sort distinct options")
check(RateChoices.list(RateChoices.encode([0.1,1,1.35,7.99])) == [0.1,1,1.35,7.99],"speed menu round trip")
check(RateChoices.hold(0.5) == 1 && RateChoices.hold(2.443) == 2.44 && RateChoices.hold(.nan) == 2,"long press base rate bounds")
check(RateChoices.holdPresets == [1.5,2,3,4,6,8],"upstream long press presets")
check(RateChoices.parseHold(" 1.37x ") == 1.37 && RateChoices.parseHold("1") == 1 && RateChoices.parseHold("8") == 8,"long press supports off-menu hundredths")
check(["","0.99","1.234","NaN","8.01","3e0"].allSatisfy { RateChoices.parseHold($0) == nil },"invalid direct long press entries")
check(RateChoices.nearest(.nan,in:[1,1.5,2]) == 1 && RateChoices.nearest(3,in:[]) == 1,"nonfinite target and absent menu")
check(RateChoices.nearest(1.75,in:[1,1.5,2]) == 1.5,"choose first sorted entry on equal distance")
do {
    let suite = "bilipai.rate."+UUID().uuidString
    guard let prefs = UserDefaults(suiteName:suite) else { throw Failure("无法新建倍速测试偏好") }
    defer { prefs.removePersistentDomain(forName:suite) }
    prefs.set(1.37,forKey:"initialRate")
    prefs.set(3.15,forKey:"holdRate")
    check(RateChoices.preferred(prefs) == 1.37,"first menu retains legacy default")
    prefs.set(true,forKey:"rememberRate")
    check(RateChoices.preferred(prefs) == 1,"no previous selection uses normal speed")
    prefs.set(1.8,forKey:"recentRate")
    check(RateChoices.menu(prefs).contains(1.8) && RateChoices.preferred(prefs) == 1.8,"remembered legacy rate is selectable")
    RateChoices.saveMenu([2,1.5,1.5],prefs)
    check(RateChoices.display(RateChoices.menu(prefs),current:1.75) == [1,1.5,1.75,2],
          "speed selection includes an off-list current rate in order without saving it")
    check(RateChoices.display([1],current:1) == [1] &&
          RateChoices.display([1,2],current:.nan) == [1,2],"speed menu keeps normal speed unique and rejects invalid rates")
    check(RateChoices.menu(prefs) == [1,1.5,2],"explicit menu drops deleted legacy values")
    check(prefs.double(forKey:"initialRate") == 1.5 && prefs.double(forKey:"recentRate") == 2,"both removed rates remap immediately")
    RateChoices.saveMenu([1.37,1.5,1.8,2],prefs)
    check(RateChoices.preferred(prefs) == 2,"adding removed rate back does not restore stale recent speed")
    prefs.set(false,forKey:"rememberRate")
    check(RateChoices.preferred(prefs) == 1.5 && prefs.double(forKey:"holdRate") == 3.15,"independent default and off-menu hold")
    prefs.set("1,1.25,3",forKey:"rateOptions")
    check(RateChoices.preferred(prefs) == 1.25,"stale imported speed resolves before reconciliation")
    RateChoices.reconcile(prefs)
    check(prefs.double(forKey:"initialRate") == 1.25 && prefs.double(forKey:"recentRate") == 1.25,"import reconciles both local selections")
    prefs.removeObject(forKey:"recentRate")
    RateChoices.saveMenu(Pai.speeds,prefs)
    check(RateChoices.menu(prefs) == Pai.speeds && prefs.object(forKey:"recentRate") == nil,"reset does not invent a recent speed")
}
check(ScreenDrag.temporaryRate(44,base:1.25,mode:0) == 1.25 && ScreenDrag.temporaryRate(44,base:1.25) == 1.5,"disable slide and set preset origin")
check(ScreenDrag.temporaryRate(31.99,mode:2) == 2 && ScreenDrag.temporaryRate(32,mode:2) == 2.1 && ScreenDrag.temporaryRate(-46,mode:2) == 1.8,"continuous rate deadzone and tenths")
check(ScreenDrag.temporaryRate(-800,mode:2) == 0.5 && ScreenDrag.temporaryRate(800,mode:2) == 5,"continuous range")
do {
    func accepts(input:Bool = true,full:Bool = false,picture:Bool = false,locked:Bool = false,
                 multiple:Bool = false,ready:Bool = true,live:Bool = false,audio:Bool = false,blocked:Bool = false) -> Bool {
        InlineRate.permits(input:input,fullscreen:full,picture:picture,locked:locked,multiple:multiple,
                           ready:ready,live:live,audioOnly:audio,blocked:blocked)
    }
    func begins(key:String? = "one",playing:Bool = true,buffering:Bool = false,held:Bool = false,
                x:Double = 175,y:Double = 100) -> Bool {
        InlineRate.begins(key:key,current:"one",playing:playing,buffering:buffering,held:held,
                          x:x,y:y,width:350,height:200)
    }
    check(accepts() && begins(),"ordinary inline playback can temporarily accelerate")
    check(!accepts(input:false) && !accepts(blocked:true) && !accepts(locked:true),"text input, panels and locked controls block a hold")
    check(!accepts(full:true) && !accepts(picture:true) && !accepts(multiple:true),"fullscreen, picture-in-picture and two fingers are exclusive")
    check(!accepts(ready:false) && !accepts(live:true) && !accepts(audio:true),"inline hold only on ready video")
    check(!begins(key:nil) && !begins(key:"other") && !begins(held:true),"stale touches and existing holds cannot take ownership")
    check(!begins(playing:false) && !begins(buffering:true),"a hold cannot start paused or buffering playback")
    check(!begins(x:10) && !begins(y:1) && !begins(y:185),"leave edges and scrubber available")
    var temporary = HeldRate()
    temporary.begin(1.37)
    temporary.begin(2)
    check(temporary.release() == 1.37 && temporary.release() == nil,"slide keeps the original manual rate and cancellation is idempotent")
}
check(ScreenDrag.lock(startY:120,y:96,height:400) && ScreenDrag.lock(startY:180,y:225,height:300),"upper and lower lock zones")
check(!ScreenDrag.lock(startY:110,y:96,height:400) && !ScreenDrag.lock(startY:160,y:76,height:300),"lock minimum travel and height cap")
check(ScreenDrag.unlock(startX:400,width:800,dy:24,elapsed:1) && !ScreenDrag.unlock(startX:399,width:800,dy:50,elapsed:2),"unlock only from right half")
check(!ScreenDrag.unlock(startX:600,width:800,dy:70,elapsed:0.999) && !ScreenDrag.unlock(startX:600,width:800,dy:23,elapsed:2),"unlock travel and time thresholds")
// VideoPlayerSectionPolicyTest: reapply only after the locking touch ends.
do {
    var hold = HeldRate()
    check(!hold.shouldRestore(observed:1,desired:2),"untouched native speed changes are not overridden")
    hold.begin(1.25)
    hold.lock()
    check(!hold.shouldRestore(observed:1,desired:2),"do not fight the finger during a speed change")
    _ = hold.release()
    check(!hold.shouldRestore(observed:0,desired:2) && !hold.shouldRestore(observed:2.0005,desired:2) &&
          !hold.shouldRestore(observed:.nan,desired:2),"a paused or nearly aligned player must never be restarted")
    check(hold.shouldRestore(observed:1,desired:2) && !hold.shouldRestore(observed:1,desired:2),
          "one correction for a persistent decoder drift")
    check(!hold.shouldRestore(observed:2,desired:2) && hold.shouldRestore(observed:1,desired:2),
          "a second lock drift is distinct after recovery")
    check(hold.release(force:true) == 1.25 && !hold.shouldRestore(observed:1,desired:2),
          "unlock clears the drift correction without losing the original rate")
}
check(ScreenDrag.lock(startY:108,y:36,height:220,inline:true) &&
      !ScreenDrag.lock(startY:107,y:36,height:220,inline:true) &&
      !ScreenDrag.lock(startY:110,y:37,height:220,inline:true),
      "inline locking requires both the 36 point zone and 72 points of travel")
check(ScreenDrag.lock(startY:27,y:99,height:120,inline:true) &&
      !ScreenDrag.lock(startY:14,y:89,height:120,inline:true),
      "small inline hosts cap either lock zone at one quarter of their height")
check(ScreenDrag.unlock(startX:175,width:350,dy:72,elapsed:1,inline:true) &&
      !ScreenDrag.unlock(startX:175,width:350,dy:71,elapsed:1,inline:true),
      "only the longer inline downward gesture unlocks on the right")
var sessionRate = HeldRate()
sessionRate.lock()
check(!sessionRate.locked,"no lock outside hold")
sessionRate.begin(1.25)
sessionRate.begin(2.0)
sessionRate.lock()
check(sessionRate.release() == nil && sessionRate.locked && sessionRate.previous == 1.25,"hold preserves original and locked speed on release")
check(sessionRate.release(force:true) == 1.25 && !sessionRate.locked && sessionRate.previous == nil,"explicit unlock restores once")
sessionRate.begin(1.5)
check(sessionRate.release() == 1.5 && sessionRate.release() == nil,"normal hold release")
// GestureLevelOverlay and VideoGestureFeedbackPolicyTest at upstream 675.
check(PlayerFeedback.percentage(.nan) == 0 && PlayerFeedback.percentage(.infinity) == 0 &&
      PlayerFeedback.percentage(-0.1) == 0 && PlayerFeedback.percentage(1.3) == 100 &&
      PlayerFeedback.percentage(0.679) == 68,"finite feedback range and rounded percentage")
check(PlayerFeedback.speaker(0) == "speaker.slash.fill" && PlayerFeedback.speaker(1) == "speaker.wave.1.fill" &&
      PlayerFeedback.speaker(25) == "speaker.wave.1.fill" && PlayerFeedback.speaker(26) == "speaker.wave.2.fill" &&
      PlayerFeedback.speaker(60) == "speaker.wave.2.fill" && PlayerFeedback.speaker(61) == "speaker.wave.3.fill",
      "upstream muted, low, medium, high volume thresholds")
check(PlayerFeedback.volume(68,muted:true).icon == "speaker.slash.fill" &&
      PlayerFeedback.volume(68,muted:true).text == "68%" && PlayerFeedback.brightness(36).meter == 0.36,
      "explicit mute and adjustable saved level remain distinct")
check(PlayerFeedback.rollDuration(previous:50,current:51,elapsed:0.08,step:1,reduced:false) == 0.095 &&
      PlayerFeedback.rollDuration(previous:50,current:51,elapsed:0.01,step:1,reduced:false) == 0.0266 &&
      PlayerFeedback.rollDuration(previous:56,current:49,elapsed:1,step:1,reduced:false) == 0.0266,
      "rapid and multi-step feedback use shortened transition")
check(PlayerFeedback.rollDuration(previous:1,current:1,elapsed:1,step:0.1,reduced:false) == 0 &&
      PlayerFeedback.rollDuration(previous:1,current:2,elapsed:1,step:0.1,reduced:true) == 0,
      "reduced motion and steady feedback do not animate")
check(PlayerFeedback.speed(6,temporary:true,lockable:true).text == "6×" &&
      PlayerFeedback.message("-10 秒","gobackward").label == "-10 秒","signed direction and temporary speed feedback")
check(ScreenDrag.temporaryRate(5,base:6,mode:2) == 6 && ScreenDrag.temporaryRate(500,base:6,mode:2) == 6 &&
      ScreenDrag.temporaryRate(-32,base:6,mode:2) == 5.9,"continuous hold above five retains the configured speed")
check(ScreenDrag.temporaryRate(5,base:6,mode:1) == 6 && ScreenDrag.temporaryRate(44,base:6,mode:1) == 6 &&
      ScreenDrag.temporaryRate(-44,base:6,mode:1) == 5,"preset hold preserves a high base speed as an extra step")
let glassProfile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerGlass":false}}}"#.utf8))
check(glassProfile["playerGlass"] as? Bool == false,"player feedback preference can be restored")
let menuProfile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"rateOptions":"2.75,1.25,2.75","initialRate":1.25,"holdRate":0.5,"holdSlide":7,"holdLock":true,"recentRate":2}}}"#.utf8))
check(menuProfile["rateOptions"] as? String == "1,1.25,2.75" && menuProfile["holdLock"] as? Bool == true && menuProfile["initialRate"] as? Double == 1.25,"normalized speed settings")
check(menuProfile["holdRate"] == nil && menuProfile["holdSlide"] == nil && menuProfile["recentRate"] == nil,"do not import bad gestures or session rates")

check(Pai.frameTimeoutMS == 2500 && Pai.surfaceTimeoutMS == 1200,"use BiliPai surface and first frame deadlines")
var surfaceTimeout = SurfaceWatch()
check(surfaceTimeout.check(now:0,visible:true,starting:true,hasFrame:false,inline:true) == .wait,"first frame window")
check(surfaceTimeout.check(now:1.19,visible:true,starting:true,hasFrame:false,inline:true) == .wait,"ignore short presentation delay")
check(surfaceTimeout.check(now:1.21,visible:true,starting:true,hasFrame:false,inline:true) == .rebind,"one inline reattachment")
check(surfaceTimeout.check(now:2.5,visible:true,starting:true,hasFrame:false,inline:true) == .wait,"do not repeatedly rebind")
check(surfaceTimeout.check(now:3.72,visible:true,starting:true,hasFrame:false,inline:true) == .replace,"a moving clock without any visible frame must recover")
check(surfaceTimeout.check(now:4,visible:true,starting:true,hasFrame:true,inline:true) == .wait,"new frame clears previous recovery state")
check(surfaceTimeout.check(now:5,visible:true,starting:true,hasFrame:false,inline:false) == .wait && surfaceTimeout.check(now:6.4,visible:true,starting:true,hasFrame:false,inline:false) == .wait,"do not detach a fullscreen display")
check(surfaceTimeout.check(now:7.5,visible:true,starting:true,hasFrame:false,inline:false) == .replace,"fullscreen can still switch sources")
check(surfaceTimeout.check(now:9,visible:true,starting:true,hasFrame:false,inline:true) == .wait && surfaceTimeout.check(now:15,visible:false,starting:true,hasFrame:false,inline:true) == .wait && surfaceTimeout.check(now:16,visible:true,starting:true,hasFrame:false,inline:true) == .wait,"exclude background and hidden screens")
check(surfaceTimeout.check(now:24,visible:true,starting:false,hasFrame:false,inline:true) == .wait,"paused and pending seek states cannot initiate fallback")
var silentTrack = AudioTrackWatch()
check(!silentTrack.missing(now:0,expected:true,ready:true,selected:false) && !silentTrack.missing(now:2.49,expected:true,ready:true,selected:false),"allow time for track discovery")
check(silentTrack.missing(now:2.5,expected:true,ready:true,selected:false),"audio-only player loaded a video-only file")
check(!silentTrack.missing(now:5,expected:true,ready:true,selected:true) && !silentTrack.missing(now:8,expected:true,ready:true,selected:false),"a selected muted track resets the clock")
check(!silentTrack.missing(now:12,expected:false,ready:true,selected:false) && !silentTrack.missing(now:16,expected:true,ready:false,selected:false),"do not mistake a single-file or still loading item for failed audio")
check(premiumOnly.isDash && (try? Streams(Wire(["durl":[["url":"https://v.test/s.mp4"]]])))?.isDash == false,"distinguish missing independent audio and a muxed response")

do {
    let item = NSObject(),host = NSObject(),other = NSObject()
    let token = SurfaceWatch.Output(item,host)
    let stale = SurfaceWatch.Output(other,host)
    var watch = SurfaceWatch()
    watch.bind(token)
    func step(_ now:Double,_ position:Double? = nil,visible:Bool = true,frame:Bool = false,
              inline:Bool = true,loss:Bool = true,old:Bool = false) -> SurfaceWatch.Action {
        watch.check(now:now,visible:visible,starting:position != nil,hasFrame:frame,inline:inline,
                    token:old ? stale : token,pausedLoss:loss,position:position)
    }
    check(Pai.surfaceDelayMS == 80,"initial paused output delay from BiliPai")
    check(step(0,loss:false) == .wait && step(1,loss:false) == .wait,"no output loss on a fresh paused item")
    check(step(2,inline:false) == .wait && step(3,inline:false) == .wait,"never detach AVKit fullscreen")
    check(step(4) == .wait && step(4.06) == .wait,"allow output to settle")
    check(step(5,visible:false) == .wait && step(9) == .wait,"background is excluded from the initial wait")
    check(step(15,old:true) == .wait && step(9.09) == .rebind,"ignore a replaced item's delayed callback")
    check(step(10) == .wait && step(190) == .wait,"a paused item may stay paused indefinitely")
    check(step(200,4) == .wait && step(204,4) == .wait,"stationary playback cannot trigger another attachment")
    check(step(205,5) == .wait && step(206) == .wait,"a pause resets the retry clock")
    check(step(207,5) == .wait && step(208.21,6) == .rebind,"retry once only after time actually advanced")
    check(step(209,7) == .wait && step(210,frame:true) == .wait,"new frame clears recovery state")
    check(step(211) == .wait && step(211.1) == .rebind,"a later loss can recover independently")
    watch.bind(stale)
    check(step(218,old:true) == .wait && step(218.1,old:true) == .rebind,"new item does not inherit prior timing")
}
// Resolve the preference once. Every pause can then clear that intent.
for mask in 0..<16 {
    let live = mask & 1 != 0, continuing = mask & 2 != 0
    let audio = mask & 4 != 0, enabled = mask & 8 != 0
    for override in [nil, false, true] as [Bool?] {
        let requested = PlaybackStart.requested(forced:override,live:live,continuing:continuing,audio:audio,autoplay:enabled)
        check(requested == (override ?? (mask != 0)), "startup override and defaults \(mask) \(String(describing:override))")
    }
    let resume = PlaybackStart.resume(allowed:live,valid:continuing,ready:audio,waiting:enabled)
    let expected:PlaybackStart.Resume
    switch mask {
    case 7,15: expected = .play
    case 11: expected = .pending
    default: expected = .cancel
    }
    check(resume == expected, "resume once or wait for the matching source \(mask)")
}
var audioBreak = PlaybackInterruption()
audioBreak.begin(playing:true,requested:true)
audioBreak.begin(playing:false,requested:false)
check(audioBreak.end(allowed:true) && !audioBreak.end(allowed:true),"interruption resumes a playing session at most once")
audioBreak.begin(playing:false,requested:true)
check(audioBreak.end(allowed:true),"preserve buffering intent")
audioBreak.begin(playing:false,requested:false)
check(!audioBreak.end(allowed:true),"do not resume user-paused media")
audioBreak.begin(playing:true,requested:true)
audioBreak.cancelResume()
check(!audioBreak.end(allowed:true),"route loss or remote pause clears earlier resume intent")
audioBreak.begin(playing:true,requested:true)
check(!audioBreak.end(allowed:false) && !audioBreak.active,"respect denied automatic resumption")

check(premiumOnly.needsSound(premiumOnly.selection(-1),listen:true) && !premiumOnly.needsSound(premiumOnly.selection(-1),listen:false),"never play video-only DASH as music, but keep video UI available")
check(!premiumOnly.needsSound(premiumOnly.selection(30251),listen:true) && premiumOnly.needsSound(premiumOnly.selection(30251,rate:2),listen:true),"manual audio selection and fast premium-only handling")
check(!allStreams.needsSound(allStreams.selection(-1),listen:true),"ordinary audio still starts automatically")

let sessionID = UUID()
let homeHistory = HistoryScope(primary:21,session:sessionID)
let watchHistory = HistoryScope(primary:21,history:44,session:sessionID)
let guestHistory = HistoryScope(primary:0,history:44,session:sessionID)
check(homeHistory.history == 21 && !homeHistory.separate && watchHistory.separate,"default and separately selected watching identities")
check(guestHistory.history == 0 && guestHistory.accepts(guestHistory,loggedIn:nil),"guests cannot use a signed-in history destination")
check(!watchHistory.accepts(homeHistory,loggedIn:21) && watchHistory.accepts(watchHistory,loggedIn:21),"do not write from an old history assignment")
check(!watchHistory.accepts(watchHistory,loggedIn:44) && !watchHistory.accepts(HistoryScope(primary:44,history:44,session:sessionID),loggedIn:44),"check primary identity independently from playback history")
check(!watchHistory.accepts(HistoryScope(primary:21,history:44),loggedIn:21),"re-login with the same IDs invalidates earlier work")
let remotePlay = Wire(["last_play_cid":11,"last_play_time":23498])
check(HistoryScope.resumeSeconds(remotePlay,cid:11) == 23 && HistoryScope.resumeSeconds(remotePlay,cid:12) == nil,"server milliseconds are scoped to the exact CID")
check(HistoryScope.resumeSeconds(Wire(["last_play_cid":11]),cid:11) == nil && HistoryScope.resumeSeconds(Wire(["last_play_cid":11,"last_play_time":-1]),cid:11) == 0,"missing and completed history have distinct meaning")
check(HistoryScope.initialPosition(local:30,remote:12,duration:100) == 12 && HistoryScope.initialPosition(local:30,remote:nil,duration:100) == 30,"confirmed server position precedes local and failure uses local")
check(HistoryScope.initialPosition(local:30,remote:95,duration:100) == 0 && HistoryScope.initialPosition(local:30,remote:0,duration:100) == 0,"finish and restart do not resurrect stale local progress")
func permitsRemote(_ scope:HistoryScope,remember:Bool = true,secret:Bool = false,enabled:Bool = true,jump:Int? = nil,later:Bool = false) -> Bool {
    scope.shouldRead(item:guideCurrent,remember:remember,privateMode:secret,enabled:enabled,jump:jump,watchLater:later)
}
check(permitsRemote(homeHistory) && !permitsRemote(guestHistory),"only signed-in viewers fetch remote progress")
check(!permitsRemote(homeHistory,secret:true) && !permitsRemote(homeHistory,enabled:false) && !permitsRemote(homeHistory,remember:false),"respect privacy and resume preferences")
check(!permitsRemote(homeHistory,jump:0) && !permitsRemote(homeHistory,jump:63),"explicit jump wins including restart at zero")
check(!permitsRemote(homeHistory,later:true) && permitsRemote(watchHistory,later:true),"never reuse primary watch-later progress across identities")
check(HistoryCall.progress.endpoint.url == Endpoint.getPlayerInfo.url && HistoryCall.report.endpoint.post && !HistoryCall.list.endpoint.post,"isolate history sessions to official history and progress endpoints")
check(!ConfigProfile.allowed.contains("historyOwners") && !ConfigProfile.allowed.contains("cloudResume"),"a shared settings file cannot switch users or turn on cloud history")

let officialCoverVideo = Media(Wire(["bvid":"BV1ab1234CDe","title":"test","pic":"//i.example/normal.webp","pic_4_3":"//i.example/tall.webp","stat":["reply":42]]))!
check(officialCoverVideo.commentCount == 42 && CardRatio.official.sources(officialCoverVideo).map(\.lastPathComponent) == ["tall.webp","normal.webp"],"official cover with regular fallback and comment count")
check(CardRatio.standard.sources(officialCoverVideo).map(\.lastPathComponent) == ["normal.webp"] && CardRatio.wide.sources(officialCoverVideo).count == 1,"only 4:3 requests the official variant")
let otherCoverVideo = Media(Wire(["bvid":"BV1ab1234CDf","title":"test","pic":"https://i.example/v","cover43":"https://i.example/v"]))!
check(CardRatio.official.sources(otherCoverVideo).count == 1 && otherCoverVideo.commentCount == nil,"deduplicate identical covers and leave unknown counts absent")
let brokenCover = Media(Wire(["bvid":"BV1ab1234CDg","title":"test","pic":"//i.example/fallback","pic_4_3":"file:///x","cover43":"//i.example/backup"]))!
check(CardRatio.official.sources(brokenCover).first?.lastPathComponent == "backup","cover43 works when pic_4_3 is not a network image")
check(CardRatio.standard.ratio == 1.6 && CardRatio.official.ratio == 4.0/3 && CardRatio.wide.ratio == 16.0/9,"upstream global ratios")
check(CardRatio.pixels(width:171.5,scale:3) == 576 && CardRatio.pixels(width:1000,scale:3) == 1024 && CardRatio.pixels(width:.nan,scale:3) == 0,"bounded pixel widths")
check(CoverWindow.budget(width:512,height:320) == 12 && CoverWindow.budget(width:1024,height:640) == 4,"decoded RGBA budget")
check(CoverWindow.budget(width:Int.max,height:Int.max) == 0 && CoverWindow.budget(width:0,height:1) == 0,"invalid cover dimensions do not overflow")
check(CoverWindow.range(visible:["b","e","gone"],ids:["a","b","c","e","g"]) == 1...3,"visible keys resolve against the current filtered list")
check(CoverWindow.range(visible:["old"],ids:["new"]) == nil,"do not preload around stale keys")
check(CoverWindow.candidates(3...8,total:24,columns:2,budget:12,backwards:false,nearOnly:false,constrained:false) == Array(9...16),"one near row plus three far rows")
check(CoverWindow.candidates(6...9,total:24,columns:2,budget:3,backwards:true,nearOnly:false,constrained:false) == [5,4,3],"backwards prefetch keeps closest items")
check(CoverWindow.candidates(3...8,total:24,columns:2,budget:12,backwards:false,nearOnly:true,constrained:false) == [9,10],"while scrolling only the near row is eligible")
check(CoverWindow.candidates(3...8,total:9,columns:2,budget:12,backwards:false,nearOnly:false,constrained:false).isEmpty && CoverWindow.candidates(0...3,total:20,columns:2,budget:12,backwards:true,nearOnly:false,constrained:false).isEmpty,"stop at both boundaries")
check(CoverWindow.candidates(3...8,total:24,columns:2,budget:12,backwards:false,nearOnly:false,constrained:true).isEmpty,"no speculation in data saver mode")

check(Chapter.adjacent(10.49,in:chapterSegments,forward:true)?.seek == 12,"next chapter uses original point, not cropped display start")
check(Chapter.adjacent(10.5,in:chapterSegments,forward:true)?.seek == 60,"next chapter excludes points within 1500 ms")
check(Chapter.adjacent(58.5,in:chapterSegments,forward:true) == nil,"last chapter has no next chapter")
check(Chapter.adjacent(15,in:chapterSegments,forward:false)?.seek == 0,"exact three-second boundary seeks previous")
check(Chapter.adjacent(15.001,in:chapterSegments,forward:false)?.seek == 12,"past three seconds restart chapter")
check(Chapter.adjacent(1,in:chapterSegments,forward:false)?.seek == 0,"first chapter restarts even within three seconds")
check(Chapter.adjacent(2,in:Array(chapterSegments.dropFirst()),forward:false) == nil && Chapter.adjacent(.nan,in:chapterSegments,forward:true) == nil,"ignore gaps before the first chapter and invalid clocks")
check(Chapter.normalized([Wire(["from":"NaN","to":15,"content":"bad"]),Wire(["from":10,"to":"inf","content":"bad"])],duration:20).isEmpty,"drop nonfinite ranges")
check(Chapter.tapSide(0.45) == nil && Chapter.tapSide(0.55) == nil && Chapter.tapSide(1.1) == nil,"two-finger chapter dead zone and outside video")
var chapterTapProbe = ChapterTap()
check(chapterTapProbe.take(key:"a",x:0.8,at:0) == nil && chapterTapProbe.take(key:"a",x:0.6,at:0.42) == true,"two taps up to 420 ms")
check(chapterTapProbe.take(key:"a",x:0.65,at:1) == nil && chapterTapProbe.take(key:"a",x:0.61,at:1.43) == nil,"late tap starts a new pair")
check(chapterTapProbe.take(key:"a",x:0.2,at:1.6) == nil && chapterTapProbe.take(key:"a",x:0.4,at:1.81) == false,"both taps must be on the same side")
check(chapterTapProbe.take(key:"a",x:0.2,at:2) == nil && chapterTapProbe.take(key:"b",x:0.2,at:2.1) == nil,"never jump across part changes")
check(chapterTapProbe.take(key:"b",x:0.5,at:2.2) == nil && chapterTapProbe.take(key:"b",x:0.2,at:2.3) == nil,"centre cancels a pending pair")
var offlineChapterInventory = CacheInventory(requested:CacheOptions())
let oldChapterManifest = try! JSONEncoder().encode(offlineChapterInventory)
check((try? JSONDecoder().decode(CacheInventory.self,from:oldChapterManifest))?.chapters == nil,"previous offline manifests remain readable")
offlineChapterInventory.chapters = [Chapter(start:0,end:8,seek:0,text:"开场",image:"https://i.example/preview").offline]
let chapterManifest = try! JSONEncoder().encode(offlineChapterInventory)
let restoredChapterManifest = try! JSONDecoder().decode(CacheInventory.self,from:chapterManifest)
check(restoredChapterManifest.chapters?.first?.image == "" && restoredChapterManifest.summary.contains("1 章") && restoredChapterManifest.chapters?.first?.text == "开场","persist offline points without thumbnail links even with subtitles disabled")
check(ConfigProfile.allowed.contains("twoFingerChapter"),"chapter gesture is included in shared playback settings")

var waitingSoundWatch = PlaybackDeadline()
check(!waitingSoundWatch.expired(now:0,time:0,wantsPlay:true),"start checking independent sound")
for n in 1...9 {
    waitingSoundWatch.repositioned()
    check(!waitingSoundWatch.expired(now:Double(n),time:Double(n)*1.25,wantsPlay:true,rendering:n%2 == 0),"sync jumps are not rendered sound")
}
waitingSoundWatch.repositioned()
check(waitingSoundWatch.expired(now:10,time:12.5,wantsPlay:true,rendering:false),"changing timestamps during preroll cannot starve recovery")
var runningSoundWatch = PlaybackDeadline()
check(!runningSoundWatch.expired(now:0,time:0,wantsPlay:true) && !runningSoundWatch.expired(now:1,time:1,wantsPlay:true),"sound advances normally before a stall")
check(!runningSoundWatch.expired(now:20,time:19,wantsPlay:true,rendering:false) && runningSoundWatch.expired(now:21,time:21,wantsPlay:true,rendering:false),"stalled audio cannot pass as playback by matching video seeks")
runningSoundWatch.interrupt()
check(!runningSoundWatch.expired(now:25,time:35,wantsPlay:false) && !runningSoundWatch.expired(now:86,time:36,wantsPlay:true),"pause and explicit seek reset timers")
var ordinaryFallbackCheck = AudioRecovery()
let lowerSound = ordinaryFallbackCheck.next(after:allStreams.ordinary!,options:allStreams.sounds)
check(lowerSound?.id == 30216 && lowerSound?.kind == .standard,"fall through to an alternate standard before renewing")
check(ordinaryFallbackCheck.next(after:lowerSound!,options:allStreams.sounds) == nil && ordinaryFallbackCheck.failed == [30280,30216],"never cycle between two failed tracks or enable a premium format")
for (video,sound,listen,decoder,fault,expected) in [
    (false,true,false,true,SourceRecovery.Fault.other,true),
    (true,false,true,true,.other,true),
    (true,false,false,true,.other,false),
    (true,true,false,true,.other,false),
    (false,true,false,false,.other,false),
    (false,true,false,true,.network,false),
    (false,true,false,true,.denied,false)
] {
    for option in allStreams.sounds {
        let fast = AudioRecovery.skipMirrors(selected:option,video:video,sound:sound,listen:listen,decoder:decoder,fault:fault)
        check(fast == (expected && option.kind == .lossless),"only skip mirrors on a confirmed Hi-Res decoder fault")
    }
}
var losslessRecoveryCheck = AudioRecovery()
check(losslessRecoveryCheck.next(after:allStreams.sounds[0],options:allStreams.sounds)?.id == 30280,"prefer ordinary recovery for a failed Hi-Res track")
var aliasAudioCheck = AudioRecovery()
let aliasedSound = Streams.Sound(Wire(["id":30232,"baseUrl":allStreams.ordinary!.track.url.absoluteString]))!
check(aliasAudioCheck.next(after:aliasedSound,options:allStreams.sounds)?.id == 30216,"skip a different quality that points to the same failed resource")

let likeScopeProbe = HistoryScope(primary:321,history:987)
let likeRoomProbe = LiveLikeTarget(room:123,anchor:999,scope:likeScopeProbe)
check(LiveLikeTarget.count(held:0) == 1 && LiveLikeTarget.count(held:0.6499) == 1,"one tap before the hold threshold")
check(LiveLikeTarget.count(held:0.65) == 2 && LiveLikeTarget.count(held:0.7299) == 2,"first hold tick at 650 ms")
check(LiveLikeTarget.count(held:0.73) == 3 && LiveLikeTarget.count(held:1.45) == 12 && LiveLikeTarget.mergeDelay == 800,"repeat 80 ms with an 800 ms merge window")
check(LiveLikeTarget.count(held:.infinity) == 1 && LiveLikeTarget.count(held:-0.5) == 1,"invalid durations never generate repeats")
let likeFieldsProbe = likeRoomProbe.fields(count:5,csrf:"fixture")!
check(likeFieldsProbe == ["room_id":"123","anchor_id":"999","uid":"321","click_time":"5","csrf":"fixture","web_location":"444.8"],"room likes always use primary login and resolved room")
check(LiveLikeTarget(room:999,anchor:0,scope:likeScopeProbe).fields(count:1,csrf:"x")?["anchor_id"] == nil,"omit unknown anchor")
check(likeRoomProbe.fields(count:0,csrf:"x") == nil && likeRoomProbe.fields(count:1,csrf:"") == nil && likeRoomProbe.fields(count:Int.max,csrf:"x") == nil,"do not post empty or overflowed batches")
check(LiveLikeTarget(room:0,anchor:99,scope:likeScopeProbe).fields(count:1,csrf:"x") == nil && LiveLikeTarget(room:1,anchor:0,scope:HistoryScope()).fields(count:1,csrf:"x") == nil,"no likes to unconfirmed rooms or from guests")
check(Endpoint.clickLikeLiveRoom.post && Endpoint.clickLikeLiveRoom.url.hasSuffix("/likeReportV3") && WBI.signed(likeFieldsProbe,secret:String(repeating:"a",count:64),time:100)["w_rid"]?.count == 32,"include the live CSRF field in the signed form")
let likeSwitchProbe = LiveLikeTarget(room:123,anchor:999,scope:HistoryScope(primary:321,history:987))
check(likeSwitchProbe != likeRoomProbe && LiveLikeTarget(room:124,anchor:999,scope:likeScopeProbe) != likeRoomProbe,"do not share like batches across login sessions or rooms")
let stickerMap = Wire(["[赞]":["url":"https://i.example/one"],"[赞]好":["emoticon_url":"https://i.example/two"],"[无]":["url":""]])
check(LiveEmotes.only("[赞]好 [赞]",direct:Wire(),inline:stickerMap),"longest sticker wins over a prefix")
check(!LiveEmotes.only("这是[赞]",direct:Wire(),inline:stickerMap) && !LiveEmotes.only("[无]",direct:Wire(),inline:stickerMap),"keep mixed messages and unresolved tags")
check(!LiveEmotes.only("[捂脸] 😄",direct:Wire(),inline:Wire()),"plain emoji and square brackets have no resource")
let historicalSticker = LiveLine(Wire(["uid":23,"text":"表情","emoticon":["url":"//i.example/e"],"isadmin":1]))!
check(historicalSticker.imageOnly && historicalSticker.allows(owner:1,words:liveFilter,blocked:[],minLevel:0,formal:false),"off by default, including history")
check(!historicalSticker.allows(owner:1,words:liveFilter,blocked:[],minLevel:0,formal:false,hideImages:true) && historicalSticker.allows(owner:23,words:liveFilter,blocked:[23],minLevel:0,formal:true,hideImages:true),"privileged image-only comments filtered but never one's own")
var stickerHeader = [Any](repeating:0,count:16)
stickerHeader[15] = ["extra":#"{"id_str":"m17","emots":{"[赞]":{"url":"https://i.example/e"}}}"#]
let liveStickerEvent = Wire(["cmd":"DANMU_MSG:4","info":[stickerHeader,"[赞] [赞]",[15,"用户"]] as [Any]])
check(LiveLine(message:liveStickerEvent)?.imageOnly == true && LiveLine(message:liveStickerEvent)?.id == "m17","live extra carries id and inline resource map")
stickerHeader[13] = ["emoticon_url":"https://i.example/e"]
check(LiveLine(message:Wire(["cmd":"DANMU_MSG","info":[stickerHeader,"直播表情",[1,"用户"]] as [Any]]))?.imageOnly == true,"modern live direct sticker")
check(LiveLine(message:Wire(["cmd":"ROOM_SILENT_ON"]))?.allows(owner:9,words:liveFilter,blocked:[0],minLevel:60,formal:true,hideImages:true) == true && LiveLine(message:scFixture,now:80)?.allows(owner:9,words:liveFilter,blocked:[0],minLevel:60,formal:true,hideImages:true) == true,"never hide system or active paid notices as stickers")

func samplePost(_ id:String,_ stamp:Int,mid:Int = 33) -> Update {
    Update(Wire(["id_str":id,"modules":["module_author":["mid":mid,"name":"测试作者","pub_ts":stamp],
         "module_dynamic":["desc":["text":"测试动态"]]]]))!
}
let knownPost = DynamicPostMark(id:"18446744073709551613",date:100)
check(DynamicPostMark(id:"18446744073709551614",date:100).newer(than:knownPost),"tie break uses unsigned dynamic identifiers")
check(!DynamicPostMark(id:knownPost.id,date:111).newer(than:knownPost),"an edit does not turn the same post unread")
check(!DynamicPostMark(id:"draft2",date:0).newer(than:knownPost),"do not assume opaque id changes mean a newer post")
check(DynamicPostMark(id:"11",date:101).newer(than:knownPost),"timestamps take precedence over unequal numeric ids")
var authorReadProbe = AuthorReadState()
authorReadProbe.refresh([33:true,44:true,55:false],selected:nil)
check(authorReadProbe.visible == [33,44],"initial unread dots")
authorReadProbe.collect([samplePost("999",50),samplePost("41",130),samplePost("30",70)],selected:33)
authorReadProbe.read(33)
check(authorReadProbe.seen[33]?.id == "41" && authorReadProbe.visible == [44],"older pinned and category posts cannot move a read snapshot back")
authorReadProbe.refresh([44:true],selected:nil)
check(authorReadProbe.dismissed.contains(33),"a missing author is not a cleared flag")
authorReadProbe.refresh([33:true,44:false],selected:nil)
check(authorReadProbe.visible.isEmpty,"no stale read dot on refresh")
authorReadProbe.collect([samplePost("44",130)],selected:nil)
check(authorReadProbe.visible == [33] && !authorReadProbe.dismissed.contains(33),"a higher same-second id reactivates a read author")
authorReadProbe.read(44)
authorReadProbe.refresh([33:true,44:false],selected:33)
check(authorReadProbe.visible.isEmpty && !authorReadProbe.dismissed.contains(44),"clear explicit server zeros and hide currently selected author")
authorReadProbe.refresh([33:true,44:true],selected:nil)
check(authorReadProbe.visible == [33,44],"returning to all restores unselected updates")
var authorPages = AuthorSnapshot()
let portalCursor = try authorPages.add(Wire(["has_more":true,"items":[["mid":1,"has_update":true],["mid":2,"has_update":false]],"offset":"next"]))
check(portalCursor == "next" && authorPages.flags == [1:true,2:false],"parse joined author pages")
let endAuthors = try authorPages.add(Wire(["has_more":false,"items":[["mid":2,"has_update":false],["mid":3,"has_update":true]]]))
check(endAuthors == nil && authorPages.flags == [1:true,2:false,3:true],"merge repeated authors when flags agree")
func rejectsAuthorPage(_ row:Wire) -> Bool {
    var copy = authorPages
    do { _ = try copy.add(row); return false } catch { return true }
}
check(rejectsAuthorPage(Wire(["items":[]])) && rejectsAuthorPage(Wire(["has_more":false])),"reject missing page fields")
check(rejectsAuthorPage(Wire(["items":[["mid":1,"has_update":0]],"has_more":false])),"reject conflicting snapshots")
check(rejectsAuthorPage(Wire(["items":[["mid":4,"has_update":true]],"has_more":true,"offset":"next"])),"stop a repeated offset")
check(rejectsAuthorPage(Wire(["items":[["mid":2,"has_update":false]],"has_more":true,"offset":"other"])),"stop if pagination added no authors")
let legacyAuthorFlags = try AuthorSnapshot.legacy(Wire(["items":[["user_profile":["info":["uid":88]],"has_update":1],["user_profile":["info":["uid":89]],"has_update":7]]]))
check(legacyAuthorFlags == [88:true],"accept only valid legacy author flags")
let authorProbeMe = Account(Wire(["isLogin":true,"mid":1,"uname":"本人"]))!
let authorListProbe = [FollowedAuthor(id:1,name:"重复",face:""),FollowedAuthor(id:33,name:"乙",face:""),FollowedAuthor(id:45,name:"甲",face:""),FollowedAuthor(id:46,name:"丙",face:"")]
check(FollowedAuthor.sorted(authorListProbe,me:authorProbeMe,order:.updates,pinned:[46],hidden:[],showHidden:false,living:[45],activity:authorReadProbe).map(\.id) == [1,46,45,33],"self once then pinned, live and unread authors")
check(FollowedAuthor.sorted(authorListProbe,me:authorProbeMe,order:.unread,pinned:[],hidden:[1,46],showHidden:false,living:[45],activity:authorReadProbe).map(\.id) == [33,45],"hide self and prefer unread over live in updates-only sorting")
check(FollowedAuthor.sorted(authorListProbe,me:authorProbeMe,order:.recent,pinned:[],hidden:[1,46],showHidden:true,living:[45],activity:authorReadProbe).map(\.id) == [1,45,33,46],"reveal hidden users without losing settings")

// PlayerAudioEffectPolicyTest, PiliPlayerMenuPolicyTest and BluetoothAudioExperiencePolicyTest.
private func checkPlaybackDynamics() {
    typealias Mode = PlaybackSoundPreset
    check(Mode.gain(1.26) == 1.25 && Mode.gain(.nan) == 1 && Mode.gain(9) == 3 && Mode.gain(-1) == 1,
          "amplification uses finite 5 percent steps within the upstream range")
    check(Mode.resetGain(1.25,protected:true,headphones:true,changed:true) &&
          !Mode.resetGain(1,protected:true,headphones:true,changed:true) &&
          !Mode.resetGain(1.25,protected:true,headphones:true,changed:false) &&
          !Mode.resetGain(1.25,protected:false,headphones:true,changed:true) &&
          !Mode.resetGain(1.25,protected:true,headphones:false,changed:true),
          "restore unity on protected headphone entry or replacement only")
    check(Mode.allCases.count == 5 && Mode.night.profile.threshold == -24 && Mode.night.profile.limit == -2 &&
          Mode.commute.profile.eq.0 == -5.5 && Mode.bass.profile.eq.4 == 2.5 &&
          Mode.loudness.profile.ratio == 3.2 && Mode.off.profile.ratio == 1,
          "retain all five cutoff profiles and compression choices")
    var clean = PlaybackDynamics(.off,gain:1,sampleRate:48000)
    let same = clean.process(-0.6,0.4)
    check(same.0 == -0.6 && same.1 == 0.4,"unmodified path is unity")
    var boost = PlaybackDynamics(.off,gain:2,sampleRate:44100)
    let quiet = boost.process(0.04,-0.05)
    check(abs(quiet.0-0.08) < 0.0001 && abs(quiet.1+0.1) < 0.0001,"input boost is applied to both channels")
    var stereo = PlaybackDynamics(.off,gain:3,sampleRate:.nan)
    let peak = stereo.process(0.8,0.4)
    check(abs(peak.0-1) < 0.00001 && abs(peak.1-0.5) < 0.00001,
          "a loud attack preserves the ratio between channels")
    for _ in 0..<1200 { _ = stereo.process(0.8,0.4) }
    let held = stereo.process(0.01,0.005)
    for _ in 0..<12000 { _ = stereo.process(0,0) }
    let restored = stereo.process(0.01,0.005)
    check(held.0 < restored.0 && restored.0 <= 0.03 && abs(restored.0-2*restored.1) < 0.00001,
          "linked limiting releases after a quiet interval")
    check(Mode.gain(.infinity) == 1 && Mode.gain(-.infinity) == 1,"nonfinite boost is never applied")
    for preset in Mode.allCases {
        for hz in [8000.0,44100.0,96000.0] {
            var chain = PlaybackDynamics(preset,gain:3,sampleRate:hz)
            var valid = true
            for n in 0..<1200 {
                let sample = n == 0 ? Float.nan : Float(sin(Double(n)*0.1))
                let (l,r) = chain.process(sample,-sample)
                if !l.isFinite || !r.isFinite || abs(l) > 1 || abs(r) > 1 || abs(l+r) > 0.001 { valid = false }
            }
            check(valid,"finite linked stereo output and bounded peaks across cutoff rates")
        }
    }
    var chain = StereoPCM(.init(mono:true,normalize:false,effect:.off,amplification:2))
    chain.prepare(44100)
    var samples:[Int16] = [2000,0,-2000,0]
    samples.withUnsafeMutableBufferPointer { data in
        guard let p = data.baseAddress else { return }
        chain.render(p,p.advanced(by:1),frames:2,step:2)
    }
    check(samples == [2000,2000,-2000,-2000],"downmix and boost are applied once in the expected order")
}
checkPlaybackDynamics()

// MonoDownmixAudioSinkTest + LoudnessNormalizationAudioProcessorTest.
private func checkStereoPCM() {
    typealias Mode = StereoPCM.Mode
    let mono = Mode(mono:true),normalize = Mode(normalize:true)
    var startup = StereoPCM.Startup()
    check(!startup.expired(status:0,time:0,playing:false) && !startup.expired(status:0,time:60,playing:true)
          && !startup.expired(status:0,time:500,playing:true),"pausing or seeking does not consume tap startup time")
    for tick in 1...3 {
        check(!startup.expired(status:0,time:500+Double(tick),playing:true),"allow sample delivery to settle")
    }
    check(startup.expired(status:0,time:504,playing:true) && !startup.expired(status:1,time:505,playing:true)
          && startup.expired(status:-2,time:505,playing:false),"silent taps time out and source errors bypass immediately")
    check(!Mode().enabled && mono.enabled && normalize.enabled,"each PCM stage defaults to off")
    let mp4 = URL(fileURLWithPath:"/offline/a.mp4")
    check(StereoPCM.allowed(mp4,live:false,external:false) &&
          StereoPCM.allowed(URL(string:"https://example.invalid/x.m4s?key=a"),live:false,external:false),
          "file-backed MP4 and progressive audio use the already loaded asset")
    check(!StereoPCM.allowed(mp4,live:true,external:false) && !StereoPCM.allowed(mp4,live:false,external:true) &&
          !StereoPCM.allowed(URL(string:"https://example.invalid/x.m3u8"),live:false,external:false),
          "do not install a tap on live streams, HLS or external playback")
    var p = StereoPCM(mono)
    var integers:[Int16] = [3000,-1000,500,500,.min,.max,.max,.max,.min,.min,27]
    integers.withUnsafeMutableBufferPointer { data in
        guard let base = data.baseAddress else { return }
        p.render(base,base.advanced(by:1),frames:data.count/2,step:2)
    }
    check(integers == [1000,1000,500,500,0,0,.max,.max,.min,.min,27],
          "mono widens signed samples, rounds toward zero and ignores an unmatched tail")
    var left:[Float] = [1,0.25,-1],right:[Float] = [-1,0.75,0]
    left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            guard let a = l.baseAddress,let b = r.baseAddress else { return }
            p.render(a,b,frames:3,step:1)
        }
    }
    check(left == [0,0.5,-0.5] && left == right,"independent Float planes downmix before output")
    var a = StereoPCM(normalize)
    func block(_ samples:[Float]) -> [Float] {
        var values = samples
        values.withUnsafeMutableBufferPointer { data in
            guard let base = data.baseAddress else { return }
            a.render(base,base.advanced(by:1),frames:data.count/2,step:2)
        }
        return values
    }
    let quiet = block([0.01,-0.01])
    check(abs(a.gain-1.112) < 0.00001 && abs(quiet[0]-0.01112) < 0.00001 && quiet[0] == -quiet[1],
          "both channels use one eight-percent gain step")
    let before = a.gain
    check(block([0,0]) == [0,0] && a.gain == before,"silence leaves the previous gain intact")
    check(block([1,-1]) == [1,-1] && a.gain < before,"clip the amplified sample without corrupting channel polarity")
    for _ in 0..<200 { _ = block([1,1]) }
    check(a.gain >= 0.4 && a.gain < 0.401,"loud audio converges toward the minimum gain")
    var loud = StereoPCM(normalize)
    func attenuated() -> Int16 {
        var samples:[Int16] = [26000,26000]
        samples.withUnsafeMutableBufferPointer { data in
            guard let p = data.baseAddress else { return }
            loud.render(p,p.advanced(by:1),frames:1,step:2)
        }
        return samples[0]
    }
    for _ in 0..<30 { _ = attenuated() }
    check(attenuated() < 18000 && attenuated() < 18000,"converged attenuation continues on the next signed block")
    loud = StereoPCM(Mode())
    check(attenuated() == 26000,"turning off normalization restores the original signed samples")
    check(block([.nan,.infinity]) == [0,0],"non-finite input cannot corrupt the active gain")
    a = StereoPCM(Mode(mono:true,normalize:true))
    check(block([1,-1]) == [0,0] && a.gain == 1,"mono precedes RMS analysis and a new item resets history")
    a = StereoPCM(Mode())
    check(block([0.001,-0.2]) == [0.001,-0.2],"disabled processing is transparent")
}
checkStereoPCM()

let frameOptions = FrameMode.allCases
check(frameOptions.count == 9 && frameOptions.allSatisfy { $0.gravity(full:false,pip:false,width:900,height:410,videoWidth:90,videoHeight:160) == .fit },"always fit when returning inline")
check(frameOptions.allSatisfy { $0.gravity(full:true,pip:true,width:900,height:410,videoWidth:90,videoHeight:160) == .fit },"never force a crop in system picture in picture")
check(FrameMode.width.gravity(full:true,pip:false,width:800,height:400,videoWidth:90,videoHeight:160) == .fill,"match width by cropping the tall source")
check(FrameMode.height.gravity(full:true,pip:false,width:800,height:400,videoWidth:90,videoHeight:160) == .fit,"match height by fitting the tall source")
check(FrameMode.width.gravity(full:true,pip:false,width:320,height:690,videoWidth:640,videoHeight:360) == .fit,"fit width for a wide source on a phone")
check(FrameMode.height.gravity(full:true,pip:false,width:320,height:690,videoWidth:640,videoHeight:360) == .fill,"fill height for a wide source on a phone")
check(FrameMode.width.gravity(full:true,pip:false,width:320,height:690,videoWidth:0,videoHeight:0) == .fit && FrameMode.height.gravity(full:true,pip:false,width:.nan,height:300,videoWidth:90,videoHeight:160) == .fit,"use fit until both geometries are known")
check(FrameMode.stretch.gravity(full:true,pip:false,width:400,height:800,videoWidth:800,videoHeight:450) == .stretch && FrameMode.fill.gravity(full:true,pip:false,width:400,height:800,videoWidth:800,videoHeight:450) == .fill,"direct full-screen native modes")
var frameChoices = FrameSession()
frameChoices.set(.height,for:"a")
check(frameChoices.mode(for:"a",default:0) == .height && frameChoices.mode(for:"b",default:0) == .fit,"session choice is local to a video")
check(frameChoices.mode(for:"b",default:1) == .fill && frameChoices.mode(for:"b",default:99) == .fit,"safe default and corrupt setting fallback")
for number in 0..<16 { frameChoices.set(.width,for:"v\(number)") }
check(frameChoices.mode(for:"a",default:0) == .fit && frameChoices.mode(for:"v0",default:0) == .width,"bound remembered temporary modes to 16 items")
check(ConfigProfile.allowed.contains("fullFrame") && ConfigProfile.allowed.contains("rememberFrame") && !ConfigProfile.allowed.contains("controlsLocked"),"share only persistent full-screen choices")

check(VideoCodec.family(" H264.high ") == .avc && VideoCodec.family("HVC1.1") == .hevc,"upstream decoder aliases")
var codecSession = VideoCodecSession()
check(codecSession.options(allStreams,quality:80) == [.hevc,.avc,.av1],"one setting per supported codec at the current quality")
check(codecSession.options(limitedStreams,quality:80) == [.avc,.hevc],"unsupported AV1 and Dolby absent from inline controls")
check(codecSession.options(allStreams,quality:126) == [.dolby] && codecSession.options(allStreams,quality:32).isEmpty,"do not mix resolutions in the codec picker")
let previousPreference = TrackPreference(first:.hevc,second:.avc,audio:30216)
let newPreference = previousPreference.prioritizing(.avc)
check(newPreference.first == .avc && newPreference.second == .hevc && newPreference.audio == 30216,"swap preferred and alternate codec without touching audio")
check(previousPreference.prioritizing(.av1).second == .avc,"retain other preferred fallback")
codecSession.choose(.avc)
let manuallySelected = codecSession.select(allStreams,80)
check(manuallySelected.id == 80 && manuallySelected.url.lastPathComponent == "a","manual same-quality change")
check(codecSession.select(allStreams,126).id == 126,"temporary unavailable preference preserves requested quality")
check(codecSession.select(allStreams,80) == manuallySelected,"keep manual choice on return")
let decoderBackup = codecSession.fallback(allStreams,after:manuallySelected,second:.hevc)
check(decoderBackup?.url.lastPathComponent == "l","skip failed decoder and same-URL retries in favor of secondary")
check(codecSession.options(allStreams,quality:80) == [.hevc,.av1] && codecSession.select(allStreams,80) == decoderBackup,"decoder cooldown within the current item")
check(codecSession.alternatives(allStreams,after:allStreams.select(80)).allSatisfy { VideoCodec.family($0.codec) != .avc },"network backup will not loop back to a failed decoder")
let noLoop = codecSession.fallback(allStreams,after:allStreams.select(80),second:.avc)
check(noLoop == nil && codecSession.failed == [.hevc,.avc],"no fallback cycle or risky automatic AV1 promotion")
var av1Failure = VideoCodecSession()
let safeCodec = av1Failure.fallback(av1Streams,after:av1Streams.select(80),second:.av1)
check(safeCodec?.codec == "avc1" && av1Failure.select(av1Streams,80) == safeCodec,"AV1 failure selects AVC instead of retrying AV1")
let unsupportedFallback = av1Failure.fallback(limitedStreams,after:av1Streams.select(80),second:.hevc)
check(unsupportedFallback == nil,"ignore stale decoder error from an earlier track list")
var noDolby = VideoCodecSession()
let regularBackup = noDolby.fallback(allStreams,after:allStreams.select(80),second:.dolby)
check(regularBackup?.codec == "avc1","do not automatically enable Dolby Vision on a decoder fault")
let dvOnly = noDolby.fallback(allStreams,after:allStreams.select(126),second:.avc)
check(dvOnly == nil,"never silently lower quality for a decoder fault")

var cacheRoute = Media(Wire(["bvid":"BV0000000001","cid":27,"aid":8,"title":"Offline"]))!
check(CacheJob.canPlayOnline(cacheRoute),"normal cached part may request online playback")
cacheRoute.interactive = true
check(!CacheJob.canPlayOnline(cacheRoute),"no online jump into a different story")
cacheRoute.interactive = false
cacheRoute.episode = 23
check(!CacheJob.canPlayOnline(cacheRoute),"episode streams need their own online route")
cacheRoute.episode = 0
cacheRoute.cid = 0
check(!CacheJob.canPlayOnline(cacheRoute),"never switch to a different part if cached CID is missing")

// VideoAspectRatioLayoutPolicyTest: fixed frames letterbox the container, while the
// source-axis and native-size modes get an explicit centred viewport.
check(FrameMode.allCases.count == 9 && FrameMode.menu.count == 9 && Set(FrameMode.menu).count == 9,"nine fullscreen frames")
check(FrameMode.fit.rawValue == 0 && FrameMode.height.rawValue == 4 && FrameMode.ratio16x9.rawValue == 5 && FrameMode.scaleDown.rawValue == 8,"stored frame preferences stay valid")
let fourThree = FrameMode.ratio4x3.viewport(width:2400,height:1080,videoWidth:0,videoHeight:0)
check(fourThree.width == 1440 && fourThree.height == 1080,"4:3 frame pillarboxed in 21:9")
let sixteenNine = FrameMode.ratio16x9.viewport(width:2400,height:1080,videoWidth:0,videoHeight:0)
check(sixteenNine.width == 1920 && sixteenNine.height == 1080,"16:9 frame pillarboxed in 21:9")
let tabletFrame = FrameMode.ratio16x9.viewport(width:2560,height:1600,videoWidth:0,videoHeight:0)
check(tabletFrame.width == 2560 && tabletFrame.height == 1440,"16:9 frame letterboxed in 16:10")
let wideFrame = FrameMode.fit.viewport(width:2400,height:1080,videoWidth:1920,videoHeight:1080)
check(wideFrame.width == 2400 && wideFrame.height == 1080 && FrameMode.fill.fills && FrameMode.stretch.fills && !FrameMode.ratio16x9.fills,"fill modes keep the container")
let sourceWide = FrameMode.width.viewport(width:2400,height:1080,videoWidth:160,videoHeight:90)
check(sourceWide.width == 2400 && sourceWide.height == 1350,"equal width follows the source")
let sourceHigh = FrameMode.height.viewport(width:2400,height:1080,videoWidth:160,videoHeight:90)
check(sourceHigh.width == 1920 && sourceHigh.height == 1080,"equal height follows the source")
let nativeSize = FrameMode.original.viewport(width:2400,height:1080,videoWidth:160,videoHeight:90)
check(nativeSize.width == 160 && nativeSize.height == 90,"native size keeps the source pixels")
let limitedFrame = FrameMode.scaleDown.viewport(width:2400,height:1080,videoWidth:4800,videoHeight:2160)
check(limitedFrame.width == 2400 && limitedFrame.height == 1080,"limit scales down to the container")
let smallFrame = FrameMode.scaleDown.viewport(width:2400,height:1080,videoWidth:160,videoHeight:90)
check(smallFrame.width == 160 && smallFrame.height == 90,"limit never upscales")
check(FrameMode.ratio16x9.target == 16.0/9 && FrameMode.ratio4x3.target == 4.0/3 && FrameMode.fit.target == nil,"fixed frames expose their ratio")
check(FrameMode.ratio4x3.gravity(full:true,pip:false,width:2400,height:1080,videoWidth:0,videoHeight:0) == .fit,"fixed frames fit inside their viewport")
check(FrameMode.fill.gravity(full:true,pip:false,width:2400,height:1080,videoWidth:0,videoHeight:0) == .fill,"fill crops")
check(FrameMode.stretch.gravity(full:true,pip:false,width:2400,height:1080,videoWidth:0,videoHeight:0) == .stretch,"stretch ignores the source ratio")
check(FrameMode.original.gravity(full:false,pip:false,width:2400,height:1080,videoWidth:0,videoHeight:0) == .fit,"inline playback stays fitted")
check(FrameMode.width.gravity(full:true,pip:false,width:2400,height:1080,videoWidth:1920,videoHeight:1080) == .fill && FrameMode.width.gravity(full:true,pip:false,width:1600,height:1200,videoWidth:1920,videoHeight:1080) == .fit,"equal width only fills when the source is wider")
let nativeScale = FrameMode.original.viewportScale(full:true,pip:false,width:2400,height:1080,videoWidth:160,videoHeight:90)
check(abs(nativeScale - 1.0/12) < 1e-12,"native size scales the fitted picture down")
check(FrameMode.scaleDown.viewportScale(full:true,pip:false,width:2400,height:1080,videoWidth:3840,videoHeight:2160) == 1,"limit leaves a 4K source in the 1080p container")
let smallScale = FrameMode.scaleDown.viewportScale(full:true,pip:false,width:2400,height:1080,videoWidth:160,videoHeight:90)
check(abs(smallScale - 1.0/12) < 1e-12,"limit never upscales a small source")
check(FrameMode.ratio16x9.viewportScale(full:true,pip:false,width:2400,height:1080,videoWidth:160,videoHeight:90) == 1,"fixed frames leave the picture to gravity")
check(FrameMode.original.viewportScale(full:false,pip:false,width:2400,height:1080,videoWidth:160,videoHeight:90) == 1,"inline playback never scales")
check(FrameMode.original.viewportScale(full:true,pip:true,width:2400,height:1080,videoWidth:160,videoHeight:90) == 1,"picture in picture never scales")
var frameMemory = FrameSession()
frameMemory.set(.ratio4x3,for:"BV1")
check(frameMemory.mode(for:"BV1",default:0) == .ratio4x3 && frameMemory.mode(for:"BV2",default:5) == .ratio16x9,"frame memory keeps the new modes")

// NavigationDanmakuReturnPolicyTest, VideoPlayerSectionPolicyTest and
// regression for ordinary text overlapping the player header in player-zoom.png.
do {
    var state = BulletHostState()
    func work(visible:Bool = true,frame:Bool = true,playing:Bool = true,buffering:Bool = false,
              picture:Bool = false,audio:Bool = false) -> BulletHostState.Work {
        state.work(visible:visible,firstFrame:frame,playing:playing,buffering:buffering,picture:picture,audio:audio)
    }
    check(!state.returning && work() == .running,"normal playback runs without focus polling")
    check(work(playing:false) == .still && work(buffering:true) == .still,"pause and buffering preserve a frame")
    check(work(visible:false) == .hidden && work(picture:true) == .hidden && work(audio:true) == .hidden,
          "zero-size video, external PiP and audio-only stop the local canvas")
    state.dragging = true
    check(state.returning && work() == .running,"return preview retains the shared AVKit frame")
    check(work(frame:false) == .still && work(playing:false) == .still,"no surface and no play intent both freeze the preview")
    state.dragging = false
    state.removing = true
    check(state.returning && work() == .running && work(frame:false) == .still,"removal follows surface visibility")
    state.covered = true
    check(work() == .hidden,"collapsed player overrides a late return")
    state.covered = false
    state.background = true
    check(work() == .hidden,"background wins over a stale gesture")
    state = BulletHostState()
    check(work() == .running,"cancelled transition leaves no retained pause")
    let inset = BulletChrome(top:40,bottom:64).band(382)
    check(inset.top == 40 && inset.bottom == 318 && inset.height == 278,"reserve measured control bars")
    check(inset.center(23,textHeight:24) == 52 && inset.center(350,textHeight:24) == 306,
          "ordinary and fixed comments cannot paint through chrome")
    check(inset.center(190,textHeight:20) == 190,"unobstructed center stays in place")
    check(BulletChrome(top:42,bottom:65).band(58).center(22,textHeight:24) == nil,"short player may have no safe text area")
    check(BulletChrome(top:.nan,bottom:-100).band(140).height == 140,"transient invalid measurements discarded")
    check(BulletChrome().band(.infinity).height == 0,"ignore unmeasured infinite host")
}

// TimedDanmakuWindowTest. Compare out-of-order entries, inclusive endpoints,
// gaps, repeated frames and backwards seeks with a full interval scan.
do {
    struct Scene:Sendable,Equatable {
        let id:Int
        let start,end:Double
    }
    let long = Scene(id:0,start:0,end:50)
    let short = Scene(id:1,start:10,end:11)
    let future = Scene(id:2,start:30,end:31)
    let sameTime = Scene(id:3,start:30,end:31)
    let bad = Scene(id:4,start:2,end:1)
    let invalid = Scene(id:5,start:.nan,end:1)
    let window = TimedDanmakuWindow([future,short,bad,long,sameTime,invalid]) { ($0.start,$0.end) }
    check(window.nextStart == 0 && window.active(at:-0.1).isEmpty,"earliest start after ordering and validation")
    check(window.active(at:10) == [long,short] && window.active(at:11) == [long,short],"both endpoints inclusive")
    check(window.active(at:11.01) == [long],"retire an expired scene independently")
    check(window.active(at:20) == [long] && window.nextStart == 30,"seek preserves an earlier long scene")
    check(window.active(at:30) == [long,future,sameTime],"same-start order survives index construction")
    check(window.active(at:30) == [long,future,sameTime],"paused frame cannot activate twice")
    check(window.active(at:51).isEmpty && window.nextStart == nil,"after last scene")
    check(window.active(at:10.5) == [long,short],"backward seek rebuilds cursor")
    check(window.active(at:.nan).isEmpty && window.active(at:.infinity).isEmpty &&
          window.active(at:10.5) == [long,short],"invalid clock leaves snapshot intact")
    let empty = TimedDanmakuWindow([Scene]()) { ($0.start,$0.end) }
    check(empty.nextStart == nil && empty.active(at:1).isEmpty,"empty track")
    var scenes:[Scene] = []
    for i in 0..<1024 {
        let start = Double(i/3)*0.125
        scenes.append(Scene(id:i,start:start,end:start+Double((i*7)%43)*0.25))
    }
    let replay = TimedDanmakuWindow(scenes) { ($0.start,$0.end) }
    var identical = true
    for tick in 0..<1024 {
        let time = Double(tick % 37 == 0 ? (tick*13)%1500 : tick)/30
        if replay.active(at:time) != scenes.filter({ $0.start <= time && $0.end >= time }) { identical = false; break }
    }
    check(identical,"indexed playback equals a full scan over 1024 mixed frames")
}

// VideoDetailFullscreenOrientationPolicyTest, LandscapeEndDrawerLayoutPolicyTest
// and VideoCommentSheetHost.fullscreenCommentScrollMemory.
do {
    func eligible(_ full:Bool = true,portrait:Bool = false,pip:Bool = false,blocked:Bool = false) -> Bool {
        LandscapeCommentPolicy.available(expanded:full,portrait:portrait,picture:pip,blocked:blocked)
    }
    check(eligible(),"expanded near-square windows do not need a landscape ratio")
    check(!eligible(false) && !eligible(portrait:true),"inline and explicit portrait do not own the landscape panel")
    check(!eligible(pip:true) && !eligible(blocked:true),"PiP, unavailable video, lock and controls exclude comments")
    for (width,expected) in [(0,0),(222,222),(393,320),(599,320),(600,348),(1199,348),(1200,380),(1599,380),(1600,420)] {
        check(LandscapeCommentPolicy.width(Double(width)) == Double(expected),"drawer width \(width)")
    }
    check(LandscapeCommentPolicy.width(.nan) == 0 && LandscapeCommentPolicy.width(.infinity) == 0,
          "invalid bounds must not leak into the drawer frame")
    func swipe(_ x:Double,_ y:Double = 0,_ v:Double = 0,left:Bool = false) -> Bool {
        LandscapeCommentPolicy.dismiss(left:left,width:320,x:x,y:y,vx:v)
    }
    check(swipe(135) && !swipe(134),"right panel crosses 42 percent")
    check(swipe(-135,left:true) && !swipe(-134,left:true),"left panel mirrors drag")
    check(swipe(18,0,900) && swipe(-18,0,-900,left:true),"short outward fling")
    check(!swipe(18,0,-1000) && !swipe(18,0,899),"reversal and low speed settle back")
    check(!swipe(145,231,2000) && !swipe(-145,0,1000),"scroll and inward drag never dismiss")
    check(!swipe(.nan) && !swipe(20,.infinity,999),"reject invalid coordinates")
    check(LandscapeCommentPolicy.displacement(left:true,width:320,x:-412,y:10) == 320,"drag cannot pass its edge")
    var sessions = PlaybackCommentPositions(aid:617)
    let inline = sessions.current,wide = sessions.session(wide:true)
    sessions.save(inline,wide:false,offset:97)
    sessions.save(wide,wide:true,offset:51)
    check(inline !== wide && inline.offset == 97 && wide.offset == 51,"same page different scroll offsets")
    sessions.save(inline,wide:true,offset:196)
    sessions.save(wide,wide:false,offset:30)
    check(inline.offset == 97 && wide.offset == 51,"no cross-presentation write")
    sessions.select(1)
    sessions.select(-1)
    check(sessions.current === inline && sessions.session(wide:true) === wide,"invalid and duplicate sort preserve position")
    sessions.select(0)
    check(sessions.current.sort == 0 && sessions.session(wide:true).sort == 0,"sort shared across both presentations")
    sessions.save(inline,wide:false,offset:900)
    sessions.save(wide,wide:true,offset:900)
    check(inline.offset == 97 && wide.offset == 51 && sessions.current.offset == 0 && sessions.session(wide:true).offset == 0,
          "old callbacks cannot update either list after resorting")
    let other = PlaybackCommentPositions(aid:618)
    other.save(sessions.current,wide:false,offset:100)
    check(other.current.offset == 0 && sessions.current.offset == 0,"new page rejects prior subject")
}

// VideoDetailInlineCollapseStateTest / InlineCollapseMotionTest and
// PlayerCollapseAutoPausePolicyTest. Y is positive towards later rows.
do {
    func pane(_ key:String = "A",height:Double = 256,visible:Bool = true,enabled:Bool = true) -> InlineViewport {
        InlineViewport(key:key,width:400,height:800,expanded:height,enabled:enabled,visible:visible)
    }
    let wide = pane(),tall = pane(height:456)
    check(wide.range == 200 && pane(height:37).range == 0 && pane(enabled:false).range == 0,"inline compact height is bounded")
    check(InlineViewport.scrim(0.5) == 0.21 && InlineViewport.scrim(5) == 0.42,"darken the picture without washing it out")
    check(InlineViewport.toolbar(0.55) == 0 && abs(InlineViewport.toolbar(1)-1) < 0.001,"toolbar begins late")
    check(InlineViewport.target(travel:0,range:100,velocity:800) == nil &&
          InlineViewport.target(travel:100,range:100,velocity:-800) == nil,"list keeps momentum at either endpoint")
    check(InlineViewport.target(travel:49,range:100,velocity:0) == 0 &&
          InlineViewport.target(travel:50,range:100,velocity:0) == 100,"slow drags settle at halfway")
    check(InlineViewport.target(travel:12,range:100,velocity:400) == 100 &&
          InlineViewport.target(travel:95,range:100,velocity:-400) == 0,"fast reversal overrides midpoint")
    var sample = InlineTravel()
    sample.attach(wide)
    let run = sample.begin(at:0)
    var displayed = sample
    var heights = 0
    var listOffset:Double?
    for y in 1...20000 {
        listOffset = sample.follow(run,y:Double(y))
        if sample.differsInHeight(from:displayed) { displayed = sample; heights += 1 }
    }
    check(heights == 200 && displayed.travel == 200,"list motion after collapse never republishes player height")
    check(listOffset == 19800 && sample.finish(run,y:20000)?.y == 20000,"height gating keeps the full list offset")
    print("Inline height trace inputs 20000 updates \(heights) list \(Int(listOffset ?? -1))")
    var motion = InlineTravel()
    motion.attach(wide)
    let intro = motion.begin(at:0)
    check(motion.follow(intro,y:0.5) == 0.5 && motion.travel == 0,"ignore subpoint layout jitter")
    check(motion.follow(intro,y:70) == 0 && motion.travel == 70,"header consumes first seventy points")
    check(motion.display(tall) == 140 && motion.travel == 70,"new height displays current fraction before reconciliation")
    motion.attach(pane(visible:false))
    check(motion.travel == 0 && motion.display(tall) == 140,"temporary zero travel retains fraction")
    motion.attach(tall)
    check(motion.travel == 140,"expanded-height-only change scales visible progress")
    motion.attach(wide)
    check(motion.travel == 70 && motion.finish(intro,y:200) == nil,"late release from previous viewport has no effect")
    let comments = motion.begin(at:70)
    check(motion.follow(comments,y:275) == 75 && motion.travel == 200,"overflow belongs to the selected list")
    let closed = motion.finish(comments,y:275)
    check(closed?.collapsed == true && closed?.listOffset == 75 && closed?.y == 275,"completed collapse owns the pause")
    check(motion.finish(comments,y:200) == nil,"settle cannot run twice")
    let list = motion.begin(at:275)
    check(motion.follow(list,y:225) == 25 && motion.travel == 200,"pull list back before expanding")
    check(motion.finish(list,y:225)?.collapsed == nil,"scrolling the list alone never pauses")
    let reverse = motion.begin(at:225)
    check(motion.follow(reverse,y:170) == 0 && motion.travel == 170,"pulling past the list top expands")
    motion.release(reverse,speed:700)
    let opened = motion.finish(reverse,y:165)
    check(opened?.collapsed == false && opened?.y == 0,"fast pull expands even near the collapsed end")
    check(closed?.generation != motion.generation,"late animation callback loses ownership")
    let first = motion.begin(at:0)
    _ = motion.follow(first,y:150)
    let second = motion.begin(at:150)
    check(motion.finish(first,y:200) == nil && motion.travel == 150,"a new drag detaches an old fling")
    _ = motion.follow(second,y:98)
    motion.attach(pane("B"))
    check(motion.travel == 0 && motion.finish(second,y:100) == nil,"switching part invalidates old offset and settle")
    let fresh = motion.begin(at:0)
    _ = motion.follow(fresh,y:40)
    motion.release(fresh,speed:450)
    check(motion.finish(fresh,y:40)?.travel == 200,"fast swipe closes on new part")
    motion.attach(pane("B",enabled:false))
    check(motion.travel == 0,"disabling restores expanded geometry")
    let off = motion.begin(at:0)
    check(motion.follow(off,y:190) == 190 && motion.finish(off,y:190)?.collapsed == nil,"disabled keeps list movement independent")
    let owner = InlinePauseOwner(key:"A",command:2)
    let changed = InlinePauseOwner(key:"A",command:3)
    func command(_ collapsed:Bool,_ playing:Bool,_ previous:InlinePauseOwner?,_ current:InlinePauseOwner,
                 ended:Bool = false,active:Bool = true) -> InlinePauseOwner.Action {
        InlinePauseOwner.action(active:active,collapsed:collapsed,playing:playing,requested:playing,
                                ended:ended,owner:previous,current:current)
    }
    check(command(true,true,nil,owner) == .pause,"user closure pauses actual playback when enabled")
    check(command(true,false,nil,owner) == .none,"already paused remains user-owned")
    check(command(false,false,owner,owner) == .resume,"only collapse-owned pause resumes")
    check(command(false,false,owner,changed) == .none,"manual pause or timer invalidates resume")
    check(command(false,false,owner,InlinePauseOwner(key:"B",command:2)) == .none,"cannot resume a new part")
    check(command(false,false,owner,owner,ended:true) == .none,"no accidental restart at end")
    check(command(true,true,nil,owner,active:false) == .none,"disabled or background never pauses")
    check(InlinePauseOwner.action(active:true,collapsed:true,playing:false,requested:true,ended:false,
                                  owner:nil,current:owner) == .none,"buffering is not playing")
}

// After both fingers lift a fresh drag must seek in the original viewport.
do {
    func fresh() -> ViewportSwipe { ViewportSwipe(key:"A",x:305,y:261,width:750,height:382)! }
    var one = fresh()
    check(one.update(key:"A",x:310,y:261,width:750,height:382,touches:1) == nil,"unscaled swipe ignores tap jitter")
    check(one.update(key:"A",x:321,y:262,width:750,height:382,touches:1) == .seek,"first clear horizontal swipe claims seek")
    check(one.update(key:"A",x:450,y:247,width:750,height:382,touches:1) == .seek,"horizontal mode survives a curved path")
    let target = ScreenDrag.target(start:8,duration:30,dx:450-one.x,width:one.width,fixed:0) ?? -1
    check(target > 13 && target < 14 && ScreenDrag.commit(start:8,target:target),"145 point playback drag advances from 8s while zoomed")
    check(one.update(key:"A",x:452,y:247,width:750,height:382,touches:2) == nil && one.invalid,"a second contact cancels the swipe")
    check(one.update(key:"A",x:475,y:247,width:750,height:382,touches:1) == nil,"remaining pinch contact cannot seek")
    var switched = fresh()
    check(switched.update(key:"B",x:450,y:261,width:750,height:382,touches:1) == nil && switched.invalid,"swipe never transfers parts")
    var rotated = fresh()
    check(rotated.update(key:"A",x:450,y:261,width:382,height:750,touches:1) == nil && rotated.invalid,"rotation drops stale coordinates")
    check(ViewportSwipe(key:"A",x:401,y:365,width:750,height:382) == nil,"the scrubber owns the bottom edge")
    var left = ViewportSwipe(key:"A",x:88,y:145,width:750,height:382)!
    check(left.update(key:"A",x:87,y:185,width:750,height:382,touches:1) == .shade,"custom vertical dimmer uses stable bounds")
    var right = ViewportSwipe(key:"A",x:635,y:155,width:750,height:382)!
    check(right.update(key:"A",x:634,y:102,width:750,height:382,touches:1) == .volume,"custom vertical volume uses stable bounds")
}

// VideoPlayerZoomGestureModifier, VideoPlayerSectionPolicyTest and
// PlayerZoomGestureUiRegressionTest. Coordinates are in an unscaled 240pt viewport.
do {
    func pair(_ x:Double,_ y:Double,_ radius:Double) -> ViewportGesture.Sample {
        ViewportGesture.Sample(x-radius,y,x+radius,y)!
    }
    let origin = pair(120,120,36)
    check(ViewportGesture.Sample(0,0,0,0) == nil && ViewportGesture.Sample(.nan,0,0,1) == nil,
          "two contacts must be separate and finite")
    check(ViewportGesture.Sample(156,120,84,120) == origin,"contact order does not change the centroid")
    check(!ViewportGesture.allowsTransform(full:false,verticalVideo:false,locked:false),"regular inline player leaves two fingers to chapters")
    check(ViewportGesture.allowsTransform(full:false,verticalVideo:true,locked:false),"tall inline allows zoom")
    check(ViewportGesture.allowsTransform(full:true,verticalVideo:false,locked:false),"expanded allows zoom")
    check(!ViewportGesture.allowsTransform(full:true,verticalVideo:true,locked:true),"lock wins over zoom")
    var pinch = ViewportGesture(start:origin,scale:1,canZoom:true,axis:2)
    check(pinch.move(pair(122,119,39)) == .waiting,"pinch jitter stays below slop")
    check(pinch.move(pair(120,120,72)) == .transform(anchor:origin,dx:0,dy:0,factor:2),"pinch wins over speed and applies initial span")
    check(pinch.pinching,"pinch release may snap")
    check(pinch.move(pair(150,112,90)) == .transform(anchor:pair(120,120,72),dx:30,dy:-8,factor:1.25),
          "pinch continues with incremental scale and a moving midpoint")
    check(pinch.move(pair(180,112,90)) == .transform(anchor:pair(150,112,90),dx:30,dy:0,factor:1),
          "two-finger pan after pinch cannot acquire speed")
    check(pinch.chapterFraction(elapsed:0.1,width:300) == nil,"a pinch cannot become a chapter tap")
    let follow = PlayerZoom.pinch(x:10,y:-20,centroid:(160,100),dx:20,dy:12,old:2,new:3,width:240,height:240)
    check(follow.x == 15 && follow.y == -8,"anchored zoom adds the new midpoint displacement exactly once")
    var movement = ViewportGesture(start:origin,scale:2,canZoom:true,axis:2)
    check(movement.move(pair(180,120,37)) == .transform(anchor:origin,dx:60,dy:0,factor:1),"parallel swipe on enlarged picture pans without stepping rate")
    check(!movement.pinching,"parallel swipe must not trigger snap")
    check(movement.move(pair(182,120,54)) == .transform(anchor:pair(180,120,37),dx:2,dy:0,factor:1.5),
          "transition from parallel motion to pinch retains initial radius")
    var speed = ViewportGesture(start:origin,scale:1,canZoom:true,axis:2)
    check(speed.move(pair(131,120,45)) == .waiting,"competing speed requires a higher pinch threshold")
    check(speed.move(pair(140,120,51)) == .speed(axis:2,dx:20,dy:0),"drag that dominates span takes horizontal speed")
    check(speed.move(pair(122,145,90)) == .speed(axis:2,dx:2,dy:25),"locked speed does not turn into pinch")
    check(!speed.pinching && speed.chapterFraction(elapsed:0.1,width:300) == nil,"speed cannot snap or skip")
    var vertical = ViewportGesture(start:origin,scale:1,canZoom:true,axis:1)
    check(vertical.move(pair(150,120,36)) == .waiting,"vertical rate ignores horizontal travel")
    check(vertical.move(pair(120,40,36)) == .speed(axis:1,dx:0,dy:-80),"vertical speed lock")
    var left = ViewportGesture(start:pair(60,120,30),scale:1,canZoom:false,axis:0)
    check(left.chapterFraction(elapsed:0.26,width:240) == 0.25,"two-finger chapter accepts 260ms")
    check(left.chapterFraction(elapsed:0.261,width:240) == nil,"long two-finger press is not a chapter tap")
    check(left.chapterFraction(elapsed:-1,width:240) == nil && left.chapterFraction(elapsed:0.1,width:0) == nil,
          "stale and invalid chapter measurements are rejected")
    check(left.move(pair(76,120,30)) == .waiting && left.move(pair(60,120,30)) == .waiting,
          "regular inline swipe does not transform")
    check(left.chapterFraction(elapsed:0.1,width:240) == nil,"a returning swipe does not switch chapters")
    var reset = ViewportGesture(start:origin,scale:1,canZoom:true,axis:0)
    check(reset.chapterFraction(elapsed:0.1,width:240) == nil,"center tap does not change chapters")
    check(reset.move(pair(120,120,45)) == .transform(anchor:origin,dx:0,dy:0,factor:1.25),"no competing speed uses regular slop")
}

// VideoPlayerZoomGestureModifier: rubber band, fill snap and pan clamp.
check(abs(PlayerZoom.rubberBand(current:1,factor:0.95) - 0.9825) < 1e-9 && PlayerZoom.rubberBand(current:1,factor:0.5) == PlayerZoom.minimum,"pinch below 1x is damped and floored")
check(PlayerZoom.rubberBand(current:2,factor:1.5) == 3,"pinch inside the range is raw")
check(abs(PlayerZoom.rubberBand(current:1,factor:5.5) - 5.175) < 1e-9,"pinch above 5x is damped")
check(PlayerZoom.rubberBand(current:9,factor:9) == PlayerZoom.maximum,"zoom above 5x is capped")
check(PlayerZoom.rubberBand(current:0.5,factor:0.1) == PlayerZoom.minimum,"pinch below 1x has a floor")
check(!PlayerZoom.zoomed(1.005) && PlayerZoom.zoomed(1.02),"zoom threshold")
check(abs(PlayerZoom.fillScale(width:2400,height:1080,videoWidth:1920,videoHeight:1080) - 1.25) < 1e-9,"fill scale for 16:9 in 21:9")
check(PlayerZoom.fillScale(width:1920,height:1080,videoWidth:1920,videoHeight:1080) == 1,"no fill needed")
check(PlayerZoom.fillScale(width:100,height:100,videoWidth:0,videoHeight:0) == 1,"unknown source")
let snappedRelease = PlayerZoom.release(scale:1.24,fill:1.25,snap:true)
check(snappedRelease.snappedToFill && snappedRelease.resetPan && snappedRelease.scale == 1.25,"pinch release snaps to fill")
check(PlayerZoom.release(scale:1.02,fill:1.25,snap:true).scale == 1,"small pinch returns to 1x")
check(PlayerZoom.release(scale:1.005,fill:1.25,snap:false).resetPan,"unsnapped release still resets a flat pan")
check(PlayerZoom.release(scale:9,fill:1.25,snap:false).scale == 5,"release clamps to 5x")
let clampedPan = PlayerZoom.pan(x:0,y:0,dx:900,dy:-900,scale:2,width:400,height:200)
check(clampedPan.x == 200 && clampedPan.y == -100,"pan stays inside the scaled frame")
let flatPan = PlayerZoom.pan(x:0,y:0,dx:50,dy:50,scale:1,width:400,height:200)
check(flatPan.x == 0 && flatPan.y == 0,"no pan at 1x")
let centredZoom = PlayerZoom.pinch(x:0,y:0,centroid:(200,100),dx:0,dy:0,old:1,new:2,width:400,height:200)
check(centredZoom.x == 0 && centredZoom.y == 0,"zoom around the centre keeps the pan")
let cornerZoom = PlayerZoom.pinch(x:0,y:0,centroid:(0,0),dx:0,dy:0,old:1,new:2,width:400,height:200)
check(cornerZoom.x == 200 && cornerZoom.y == 100,"zoom around a corner pans toward it")


// LivePlaybackPolicy: candidate order, quality table, advance, recovery and probes.
let liveWire = Wire(["current_quality":10000,"playurl_info":["playurl":[
    "g_qn_desc":[["qn":10000,"desc":"原画"],["qn":400,"desc":"蓝光"]],
    "stream":[
        ["protocol_name":"http_stream","format":[["format_name":"flv","codec":[
            ["codec_name":"avc","current_qn":10000,"accept_qn":[10000,400],"base_url":"/live/a.flv","url_info":[["host":"https://a.example.org","extra":"?token=1"]]]]]]],
        ["protocol_name":"http_hls","format":[["format_name":"fmp4","codec":[
            ["codec_name":"avc","current_qn":10000,"accept_qn":[10000,400],"base_url":"/live/b.m3u8","url_info":[["host":"https://b.example.org","extra":"?token=2"],["host":"https://c.example.org","extra":"?token=3"]]]]]]]
    ]]]])
let liveRoom = Live.read(liveWire,requestedQn:10000)!
check(liveRoom.candidates.count == 2 && liveRoom.candidates[0].protocolName == "http_hls","HLS candidate sorts first")
check(liveRoom.primaryURL == "https://b.example.org/live/b.m3u8?token=2" && liveRoom.hlsURL == liveRoom.primaryURL,"primary and HLS URL")
check(liveRoom.candidates[0].urls.count == 2 && liveRoom.candidates[0].currentQuality == 10000,"candidate URLs and quality")
check(liveRoom.qualityList.map(\.qn) == [10000,400],"accept_qn wins over the shared table")
check(liveRoom.candidates[1].formatName == "flv" && liveRoom.candidates[1].urls.first == "https://a.example.org/live/a.flv?token=1","fallback candidate keeps its own URL")
check(Live.read(Wire(["durl":[["url":"https://a.example.org/x.flv"]]]),requestedQn:80)?.candidates.first?.formatName == "flv","durl fallback")
check(Live.read(Wire(["durl":[]]),requestedQn:80) == nil,"no live source")
check(Live.defaultQuality(video:80) == 400 && Live.defaultQuality(video:64) == 250 && Live.defaultQuality(video:32) == 150 && Live.defaultQuality(video:16) == 80,"live quality tiers")
check(LiveQuality.label(10000) == "原画" && LiveQuality.label(123) == "123","quality labels")
check(Live.recovery(.behindLiveWindow) == .seekToLiveEdge && Live.recovery(.http(404)) == .tryNextSource && Live.recovery(.http(200)) == LiveRecovery.none,"error recovery table")
check(Live.failure(status:404,error:nil) == .http(404) && Live.failure(status:0,error:NSError(domain:NSURLErrorDomain,code:-1009)) == .connection && Live.failure(status:0,error:NSError(domain:"AVFoundationErrorDomain",code:-11800)) == .decoding,"live failure classification")
check(Live.ewma(previousMs:0,sampleMs:500) == 500 && Live.ewma(previousMs:1000,sampleMs:2000) == 1350 && Live.ewma(previousMs:1000,sampleMs:20_000) == 5900,"live latency ewma clamps and blends")
check(Live.recovery(.connection) == .tryNextSource && Live.recovery(.decoding) == .tryNextSource && Live.recovery(.other) == LiveRecovery.none,"io and decoder failures retry")
check(Live.advance(liveRoom,candidate:0,url:0) == .nextSource(candidate:0,url:1,play:"https://c.example.org/live/b.m3u8?token=3"),"next URL inside the candidate")
check(Live.advance(liveRoom,candidate:0,url:1) == .nextSource(candidate:1,url:0,play:"https://a.example.org/live/a.flv?token=1"),"next candidate after the last URL")
check(Live.advance(liveRoom,candidate:1,url:0) == .reloadCurrentQuality(qn:10000),"reload when every source is spent")
check(Live.advance(liveRoom,candidate:5,url:0) == .reloadCurrentQuality(qn:10000),"unknown candidate reloads")
let threeLines = LiveResolved(requestedQuality:400,candidates:[
    LiveCandidate(protocolName:"http_hls",formatName:"fmp4",codecName:"avc",
        urls:["https://a.example.org/1","https://b.example.org/2","https://c.example.org/3"],
        currentQuality:400,qualityList:[])])
check(Live.advance(threeLines,candidate:0,url:0,cooling:{ $0.contains("b.example.org") }) == .nextSource(candidate:0,url:2,play:"https://c.example.org/3"),"a cooling host is skipped inside the candidate")
check(Live.advance(threeLines,candidate:0,url:0,cooling:{ _ in true }) == .nextSource(candidate:0,url:1,play:"https://b.example.org/2"),"an entirely cooling candidate still advances one line")
check(Live.hasAlternative(liveRoom,candidate:0,url:0,fallback:0) && !Live.hasAlternative(liveRoom,candidate:1,url:0,fallback:0),"alternative source detection")
check(Live.hasAlternative(LiveResolved(requestedQuality:80,candidates:[]),candidate:0,url:0,fallback:2),"fallback URL count without candidates")
check(Live.preferredIndex(liveRoom.candidates,preference:"http_stream|flv|avc") == 1,"stored preference")
check(Live.preferredIndex(liveRoom.candidates,preference:"http_hls|ts|avc") == 0 && Live.preferredIndex(liveRoom.candidates,preference:nil) == 0,"missing format falls back to protocol")
check(Live.playable(liveRoom.candidates,preference:"http_stream|flv|avc")?.candidate == 0 && Live.playable(liveRoom.candidates,preference:"http_stream|flv|avc")?.play == "https://b.example.org/live/b.m3u8?token=2","quality switch skips a non-HLS preference")
check(Live.playable(LiveResolved(requestedQuality:80,candidates:[LiveCandidate(protocolName:"http_stream",formatName:"flv",codecName:"avc",urls:["https://a.example.org/x.flv"],currentQuality:80,qualityList:[])]).candidates,preference:nil) == nil,"a room without HLS has no playable candidate")
check(Live.shouldScheduleFirstFrameTimeout(playURL:"https://a.example.org/x",playWhenReady:true,ready:false,alternative:true) && !Live.shouldScheduleFirstFrameTimeout(playURL:nil,playWhenReady:true,ready:false,alternative:true),"first frame timeout budget")
check(Live.shouldRecoverUnexpectedEnd(ended:true,playWhenReady:true,roomLive:true,mini:false) && !Live.shouldRecoverUnexpectedEnd(ended:true,playWhenReady:true,roomLive:true,mini:true),"unexpected live end")
check(Live.shouldAutoExitFullscreenOnEnded(ended:true,enabled:true,confirmedEnded:true,fullscreen:true) && !Live.shouldAutoExitFullscreenOnEnded(ended:true,enabled:false,confirmedEnded:true,fullscreen:true),"auto exit fullscreen")
check(Live.shouldAutoEnterMiniPlayer(enabled:true,active:true,matches:true,playWhenReady:true,bufferingOrReady:true,stopOnExit:false) && !Live.shouldAutoEnterMiniPlayer(enabled:true,active:true,matches:true,playWhenReady:true,bufferingOrReady:true,stopOnExit:true),"auto mini player")
let liveProbes = ["b.example.org":LiveProbe(reachable:true,latencyMS:90),"c.example.org":LiveProbe(reachable:true,latencyMS:40),"a.example.org":LiveProbe(reachable:false,latencyMS:10)]
let liveFastest = Live.fastest(liveRoom.candidates,active:0,probes:liveProbes)
check(liveFastest?.candidate == 0 && liveFastest?.url == 1 && liveFastest?.latency == 40,"fastest reachable host inside the active candidate")
check(Live.fastest(liveRoom.candidates,active:0,probes:["a.example.org":LiveProbe(reachable:true,latencyMS:5)])?.candidate == 1,"fall back to another candidate when the active one is unreachable")
check(Live.fastest(liveRoom.candidates,active:0,probes:[:]) == nil,"no probes no target")
check(Live.host("https://B.example.org/x") == "b.example.org","host extraction")

// SubtitleFontFile: extension, size budget, bare file names and system fallback.
check((try? SubtitleFont.validate(displayName:"Song.ttf",bytes:1024)) == "ttf" && (try? SubtitleFont.validate(displayName:"Song.TTC",bytes:1024)) == "ttc","font extensions")
check((try? SubtitleFont.validate(displayName:"Song.exe",bytes:1024)) == nil,"reject other containers")
check((try? SubtitleFont.validate(displayName:"Song",bytes:1024)) == nil,"reject a missing extension")
check((try? SubtitleFont.validate(displayName:"Song.otf",bytes:0)) == nil,"reject an empty file")
check((try? SubtitleFont.validate(displayName:"Song.otf",bytes:SubtitleFont.byteLimit)) == "otf" && (try? SubtitleFont.validate(displayName:"Song.otf",bytes:SubtitleFont.byteLimit+1)) == nil,"32 MiB budget")
check(SubtitleFont.safeStoredName("a.ttf") && !SubtitleFont.safeStoredName("../a.ttf") && !SubtitleFont.safeStoredName("a/b.ttf") && !SubtitleFont.safeStoredName("") && !SubtitleFont.safeStoredName("."),"bare stored names")
check(SubtitleFont.storedName("id","ttf") == "id.ttf","stored name")
let fontA = SubtitleFontFile(id:"1",displayName:"A.ttf",fileName:"1.ttf",postScript:"AFont-Regular",bytes:100,addedAt:1)
let fontB = SubtitleFontFile(id:"2",displayName:"B.otf",fileName:"2.otf",postScript:"BFont-Bold",bytes:200,addedAt:2)
var fontList = SubtitleFont.add(fontA,to:[])
fontList = SubtitleFont.add(fontB,to:fontList)
check(fontList.map(\.postScript) == ["AFont-Regular","BFont-Bold"],"append imported fonts")
check(SubtitleFont.add(fontA,to:fontList).count == 2,"the same face is not added twice")
check(SubtitleFont.remove("1",from:fontList).map(\.id) == ["2"],"remove by id")
var manyFonts = [SubtitleFontFile]()
for index in 0..<20 {
    manyFonts = SubtitleFont.add(SubtitleFontFile(id:"\(index)",displayName:"F\(index).ttf",fileName:"\(index).ttf",postScript:"Face-\(index)",bytes:1,addedAt:Double(index)),to:manyFonts)
}
check(manyFonts.count == SubtitleFont.capacity && manyFonts.last?.id == "19","cap the library")
check(SubtitleFont.current(fontList,postScript:"BFont-Bold")?.id == "2" && SubtitleFont.current(fontList,postScript:"") == nil,"current face")
check(SubtitleFont.resolve(fontList,postScript:"AFont-Regular",exists:{ _ in false }) == nil,"a missing file falls back to the system face")
check(SubtitleFont.resolve(fontList,postScript:"AFont-Regular",exists:{ _ in true })?.id == "1","a present file is used")
check(SubtitleFont.decode(SubtitleFont.encode(fontList)) == fontList,"library round trip")
check(SubtitleFont.decode(Data()).isEmpty && SubtitleFont.decode(Data("bad".utf8)).isEmpty,"damaged library")

// VideoNoteContentCodec: delta encode, decode, plain text, tags and summary.
let noteDocument = VideoNoteDocument(title:"示例",blocks:[
    .text(VideoNoteText(text:"开场",bold:true)),
    .text(VideoNoteText(text:"列表",list:true)),
    .quote(VideoNoteQuote(text:"引用")),
    .stamp(VideoNoteStamp(seconds:65,cid:7,index:2,cidCount:0,label:"01:05"))
])
let noteEncoded = VideoNoteCodec.encode(noteDocument)
let noteRows = ((try? JSONSerialization.jsonObject(with:Data(noteEncoded.content.utf8))) as? [Any]) ?? []
check(noteRows.count == 4,"delta block count")
let noteFirst = noteRows.first as? [String:Any] ?? [:]
let noteSecond = noteRows.dropFirst().first as? [String:Any] ?? [:]
let noteThird = noteRows.dropFirst(2).first as? [String:Any] ?? [:]
let noteFourth = noteRows.dropFirst(3).first as? [String:Any] ?? [:]
check(noteFirst["insert"] as? String == "开场" && ((noteFirst["attributes"] as? [String:Any])?["bold"] as? NSNumber)?.boolValue == true,"bold text keeps attributes")
check(noteSecond["insert"] as? String == "列表\n" && (noteSecond["attributes"] as? [String:Any])?["list"] as? String == "bullet","list text gains a newline")
check(noteThird["insert"] as? String == "引用\n" && ((noteThird["attributes"] as? [String:Any])?["blockquote"] as? NSNumber)?.boolValue == true,"quote gains a newline")
let noteTag = (noteFourth["insert"] as? [String:Any])?["tag"] as? [String:Any] ?? [:]
check(noteFourth["attributes"] == nil && noteTag["cid"] as? Int == 7 && noteTag["cidCount"] as? Int == 1 && noteTag["key"] as? String == "3","timestamp tag without attributes")
check(VideoNoteCodec.plainText(noteDocument) == "开场列表引用[01:05]","plain text")
check(noteEncoded.summary == "开场列表引用[01:05]" && noteEncoded.contentLength == "开场列表引用[01:05]".utf16.count,"summary and UTF-16 length")
check(VideoNoteCodec.tags(noteDocument.blocks).contains("\"pos\":3") && !VideoNoteCodec.tags([.text(VideoNoteText(text:"a"))]).contains("pos"),"tags list only timestamps")
check(VideoNoteCodec.summary(String(repeating:"a",count:100)).count == 80 && VideoNoteCodec.summary("一🌲二") == "一🌲二","summary cap keeps emoji")
let noteRoundTrip = VideoNoteDocument(title:"回环",blocks:[
    .text(VideoNoteText(text:"粗体",bold:true,highlight:true,italic:true,underline:true,strike:true)),
    .quote(VideoNoteQuote(text:"引用")),
    .stamp(VideoNoteStamp(seconds:5,cid:1,index:0,cidCount:2,label:"00:05"))
])
check(VideoNoteCodec.decode(title:"回环",content:VideoNoteCodec.encode(noteRoundTrip).content).blocks == noteRoundTrip.blocks,"delta round trip")
check(VideoNoteCodec.decode(title:"x",content:"not json").blocks.isEmpty,"damaged note payload")
check(VideoNoteCodec.decode(title:"x",content:"[{\"insert\":{\"tag\":{\"seconds\":\"30\"}}}]").blocks == [.stamp(VideoNoteStamp(seconds:30,cid:0,index:0,cidCount:1,label:"00:30"))],"missing tag fields fall back")
check(VideoNote.stamp(0) == "00:00" && VideoNote.stamp(65) == "01:05" && VideoNote.stamp(3600) == "60:00" && VideoNote.stamp(-5) == "00:00","timestamp format")
check(VideoNoteError.classify(code:-101,message:"").errorDescription == "请先登录" && VideoNoteError.classify(code:-111,message:"") == .missingCsrf && VideoNoteError.classify(code:79513,message:"") == .forbidden,"note error table")
check(VideoNoteError.classify(code:5,message:"boom").errorDescription == "boom" && VideoNoteError.classify(code:5,message:"").errorDescription == "笔记接口返回异常：5","generic api error")
let notePayload = VideoNotePayload(aid:12,noteID:nil,title:"标题",summary:"摘要",content:"[]",tags:"[]",contentLength:3)
check(notePayload.valid && notePayload.fields(csrf:"token").count == 12 && !notePayload.fields(csrf:"token").contains { $0.0 == "note_id" },"payload without a note id")
let savedPayload = VideoNotePayload(aid:12,noteID:"9",title:"标题",summary:"摘要",content:"[]",tags:"[]",contentLength:3,publish:true)
check(savedPayload.fields(csrf:"token").last.map({ $0.0 == "note_id" && $0.1 == "9" }) == true && savedPayload.fields(csrf:"token").contains { $0.0 == "publish" && $0.1 == "1" },"payload keeps the note id and publish flag")
check(!VideoNotePayload(aid:12,noteID:nil,title:"",summary:"",content:"[]",tags:"[]",contentLength:0).valid,"an empty note is not sent")
check(VideoNote.firstNoteID(["","  ","42"]) == "42" && VideoNote.firstNoteID([""," "]) == nil,"first archive id")
check(VideoNote.forbid(Wire(["forbid_note_entrance":true])) && !VideoNote.forbid(Wire([String:String]())),"forbid state defaults to false")

// DynamicVoteModels: payload merge, gating, selection rules and the request body.
let votePayload = DynamicVoteRules.payload(Wire(["vote_info":[
    "vote_id":12,"title":"今晚吃什么","desc":"","end_time":100,"join_num":9,"choice_cnt":2,
    "options":[["opt_idx":1,"opt_desc":"面","cnt":6],["opt_idx":2,"opt_desc":"饭","cnt":3]]],
    "my_votes":[1]]))
let resolvedVote = votePayload.resolved!
check(resolvedVote.voteID == 12 && resolvedVote.myVotes == [1],"payload merges the outer my_votes")
check(resolvedVote.heading == "今晚吃什么" && resolvedVote.maxChoices == 2 && resolvedVote.multi,"vote heading and multi flag")
check(resolvedVote.option(2)?.count == 3 && resolvedVote.option(9) == nil,"vote options parse")
check(DynamicVoteRules.payload(Wire(["vote_info":["title":"无效"]])).resolved == nil,"a zero vote id is rejected")
check(DynamicVoteRules.payload(Wire([String:String]())).resolved == nil,"a missing vote payload is rejected")
let singleVote = DynamicVote(voteID:3,title:"",desc:"说明",endTime:0,joinCount:1,choiceCount:0,myVotes:[],options:[])
check(singleVote.heading == "说明" && singleVote.maxChoices == 1 && !singleVote.multi,"single choice defaults")
check(DynamicVote(voteID:3,title:"",desc:"",endTime:0,joinCount:0,choiceCount:0,myVotes:[],options:[]).heading == "投票","empty heading fallback")
check(!resolvedVote.ended(now:99) && resolvedVote.ended(now:100),"vote end boundary")
check(!singleVote.ended(now:1_000_000_000_000),"a zero end time never closes")
check(DynamicVoteRules.toggle([],index:2,limit:1) == [2] && DynamicVoteRules.toggle([2],index:2,limit:1).isEmpty,"single choice replaces")
check(DynamicVoteRules.toggle([],index:2,limit:2) == [2] && DynamicVoteRules.toggle([2],index:3,limit:2) == [2,3],"multi choice adds")
check(DynamicVoteRules.toggle([2,3],index:4,limit:2) == [2,3] && DynamicVoteRules.toggle([2,3],index:2,limit:2) == [3],"multi choice caps and removes")
let openVote = DynamicVote(voteID:5,title:"开放",desc:"",endTime:100,joinCount:3,choiceCount:2,myVotes:[],
    options:[DynamicVoteOption(index:1,text:"甲",count:1,image:""),DynamicVoteOption(index:2,text:"乙",count:2,image:"")])
check(DynamicVoteRules.canSubmit(openVote,selected:[1],now:99,csrf:"token") && !DynamicVoteRules.canSubmit(openVote,selected:[1],now:99,csrf:" ") && !DynamicVoteRules.canSubmit(openVote,selected:[1],now:100,csrf:"token"),"canSubmit checks csrf and the end time")
check(!DynamicVoteRules.canSubmit(openVote,selected:[9],now:99,csrf:"token") && !DynamicVoteRules.canSubmit(openVote,selected:[],now:99,csrf:"token"),"unknown or empty selection is rejected")
check(!DynamicVoteRules.canSubmit(resolvedVote,selected:[1],now:99,csrf:"token"),"an already voted poll cannot submit again")
var votedVote = resolvedVote
votedVote.myVotes = [1]
check(!DynamicVoteRules.canSubmit(votedVote,selected:[2],now:99,csrf:"token") && DynamicVoteRules.initialSelection(votedVote) == [1],"an already voted poll is locked")
let voteBody = DynamicVoteRequest.make(voteID:12,options:[1,2],voter:8,dynamicID:" 42 ",anonymous:true,csrf:"token")
check(voteBody.status == 1 && voteBody.dynamicID == 42 && voteBody.csrfToken == "token","anonymous vote request")
check(voteBody.body()["vote_id"] as? Int == 12 && (voteBody.body()["votes"] as? [Int]) == [1,2],"vote body keys")
check(DynamicVoteRequest.make(voteID:12,options:[1],voter:8,dynamicID:"abc",anonymous:false,csrf:"t").dynamicID == 0,"a non numeric dynamic id becomes zero")
let voteBodyData = try? JSONSerialization.data(withJSONObject:voteBody.body(),options:[.sortedKeys])
let voteBodyRound = ((try? JSONSerialization.jsonObject(with:voteBodyData ?? Data())) as? [String:Any]) ?? [:]
check(voteBodyRound["vote_id"] as? Int == 12 && voteBodyRound["voter_uid"] as? Int == 8 && (voteBodyRound["votes"] as? [Int])?.count == 2,"vote body serialises to JSON")
check(voteBodyRound["csrf_token"] as? String == "token" && voteBodyRound["status"] as? Int == 1,"vote body keeps csrf and the anonymous status")

// DynamicCreateVoteDialog: title, option count, choices and duration window.
let newVote = DynamicCreateVote(title:"晚饭",duration:3600,
    options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:"饭",image:"")])
check(newVote.valid && (newVote.body()["vote_info"] as? [String:Any]) != nil,"a filled poll is valid")
check(!DynamicCreateVote(title:" ",duration:3600,options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:"饭",image:"")]).valid,"a blank title is rejected")
check(!DynamicCreateVote(title:"晚饭",duration:30,options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:"饭",image:"")]).valid,"a duration under a minute is rejected")
check(!DynamicCreateVote(title:"晚饭",duration:90*24*60*60+1,options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:"饭",image:"")]).valid,"a duration over ninety days is rejected")
check(!DynamicCreateVote(title:"晚饭",duration:3600,options:[DynamicCreateVoteOption(text:"面",image:"")]).valid,"a single option is rejected")
check(!DynamicCreateVote(title:"晚饭",duration:3600,options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:" ",image:"")]).valid,"a blank option is rejected")
check(!DynamicCreateVote(title:"晚饭",choiceCount:3,duration:3600,options:[DynamicCreateVoteOption(text:"面",image:""),DynamicCreateVoteOption(text:"饭",image:"")]).valid,"choices above the option count are rejected")
var editedVote = newVote
editedVote.voteID = 9
let editedInfo = (editedVote.body()["vote_info"] as? [String:Any]) ?? [:]
check(editedInfo["vote_id"] as? Int == 9 && (editedInfo["options"] as? [[String:Any]])?.count == 2,"an edited poll carries its vote id")
check(DynamicVoteRules.statusLine(openVote,now:99) == "最多选 2 项 · 3 人参与","multi choice status line")
check(DynamicVoteRules.statusLine(openVote,now:100) == "投票已结束 · 3 人参与","ended status line")
check(DynamicVoteRules.statusLine(votedVote,now:99) == "已投票 · 9 人参与" && DynamicVoteRules.statusLine(singleVote,now:1) == "1 人参与","voted and plain status lines")

// MessageManagementRepository: report reasons, gating and the form fields.
check(MessageReport.reasons.count == 7 && MessageReport.initial == 4 && MessageReport.label(4) == "广告骚扰" && MessageReport.label(99) == "","report reasons")
check(MessageReport.reasons.first?.id == 1 && MessageReport.reasons.last?.id == 0 && MessageReport.reasons[3].label == "广告骚扰","report reason order")
var report = MessageReport(mid:8,messageKey:42,reason:4,description:"")
check(report.canSubmit && report.resolvedDescription() == "广告骚扰","a typed reason submits without a description")
report.reason = 0
check(!report.canSubmit && report.resolvedDescription() == "其他问题","other needs a description")
report.description = "  说明  "
check(report.canSubmit && report.resolvedDescription() == "说明","a typed description is trimmed")
check(!MessageReport(mid:0,messageKey:nil,reason:4,description:"").canSubmit,"an unknown target is rejected")
let reportFields = MessageReport(mid:8,messageKey:42,reason:5,description:"").fields(csrf:"token")
check(reportFields.count == 9 && reportFields["biz_code"] == "4" && reportFields["module"] == "604" && reportFields["accused_uid"] == "8" && reportFields["object_id"] == "8","report form fields")
check(reportFields["comment"] == "{\"group_id\":0,\"msg_key\":\"42\"}" && reportFields["extra"] == "{\"msg_keys\":[]}","report json fields")
check(MessageReport(mid:8,messageKey:nil,reason:5,description:"").fields(csrf:"t")["comment"] == "{\"group_id\":0}","a report without a message key")
// The poll lives under additional.vote; major.vote is the older link card.
check(DynamicVoteRules.voteID(Wire(["modules":["module_dynamic":["additional":["vote":["vote_id":77]]]]])) == 77,"vote under additional")
check(DynamicVoteRules.voteID(Wire(["modules":["module_dynamic":["major":["vote":["vote_id":88]]]]])) == 88,"vote under a link card")
check(DynamicVoteRules.voteID(Wire(["modules":["module_dynamic":["major":["article":["id":3]]]]])) == 0,"a dynamic without a poll")

// PersonalFavoriteRepository: four non-video categories and their removal mapping.
let favoriteArticles = FavoriteCategory.articles(Wire(["has_more":true,"items":[
    ["opus_id":"77","content":"标题行\n正文","author":["name":"作者"],"publish_time":"2026-01-01","stat":["like":"5"],"cover":["url":"https://i0.hdslb.com/a.jpg"]],
    ["opus_id":"0"]]]))
check(favoriteArticles.items.count == 1 && favoriteArticles.more,"articles keep valid ids and has_more")
check(favoriteArticles.items.first?.title == "标题行" && favoriteArticles.items.first?.subtitle == "作者 · 2026-01-01 · 5赞" && favoriteArticles.items.first?.cover.hasSuffix("a.jpg") == true,"article fields")
let favoriteNotes = FavoriteCategory.notes(Wire(["list":[
    ["note_id":"5","title":"","summary":"","message":"说明","arc":["pic":"https://i0.hdslb.com/b.jpg"]],
    ["cvid":9,"title":"标题"]]]),published:false)
check(favoriteNotes.items.count == 2 && favoriteNotes.items[0].title == "视频笔记" && favoriteNotes.items[0].subtitle == "说明","note fallbacks")
check(favoriteNotes.items[1].id == 9 && favoriteNotes.items[1].badge == "未发布" && favoriteNotes.items[0].cover.hasSuffix("b.jpg") == true,"note cvid fallback and badge")
check(!FavoriteCategory.notes(Wire(["list":[]]),published:true).more,"a short note page ends")
let favoriteTopics = FavoriteCategory.topics(Wire(["topic_list":["items":[["id":3,"name":""],["id":0,"name":"x"]]]]))
check(favoriteTopics.items.count == 1 && favoriteTopics.items[0].title == "话题3","topic name fallback")
let favoriteCourses = FavoriteCategory.courses(Wire(["items":[
    ["season_id":12,"title":"课程名","status":"已完结","ctime":"2026-01-01","cover":"https://i0.hdslb.com/c.jpg","marks":["精选"]]]]))
check(favoriteCourses.items.count == 1 && favoriteCourses.items[0].url == "https://www.bilibili.com/cheese/play/ss12","course url")
check(favoriteCourses.items[0].subtitle == "已完结 · 2026-01-01" && favoriteCourses.items[0].badge == "精选","course subtitle and badge")
var noteField = ""
if case .form(_,let field)? = FavoriteSection.note.removal { noteField = field }
var publishedField = ""
if case .form(_,let field)? = FavoriteSection.published.removal { publishedField = field }
check(noteField == "note_ids" && publishedField == "note_ids","note removal field")
var topicField = ""
if case .form(_,let field)? = FavoriteSection.topic.removal { topicField = field }
var courseField = ""
if case .form(_,let field)? = FavoriteSection.course.removal { courseField = field }
check(topicField == "topic_id" && courseField == "season_id","topic and course removal field")
var articleUsesOpus = false
if case .opus? = FavoriteSection.article.removal { articleUsesOpus = true }
check(articleUsesOpus,"article removal posts the opus body")
let opusRemoval = try? FavoriteCategory.opusBody(77,favorite:false)
check((opusRemoval?["action"] as? Int) == 4 && ((opusRemoval?["entity"] as? [String:Any])?["object_id_str"] as? String) == "77","opus removal body")
check(((opusRemoval?["entity"] as? [String:Any])?["type"] as? [String:Any])?["biz"] as? Int == 2,"opus body biz code")
check((try? FavoriteCategory.opusBody(77,favorite:true))?["action"] as? Int == 3,"opus favourite body")
check((try? FavoriteCategory.opusBody(0,favorite:false)) == nil,"an invalid opus id is rejected")
check(FavoriteSection.course.pageSize == 20 && FavoriteSection.topic.pageSize == 24 && FavoriteSection.note.pageSize == 10,"category page sizes")
check(FavoriteSection.allCases.map(\.title) == ["收藏文章","视频笔记","已发布笔记","话题收藏","课程收藏"],"category picker order")

// WebDavBackupPolicy: snapshot naming, PROPFIND parsing, retention and directory probes.
check(WebDav.fileName(0) == "bilipai-backup-19700101-000000.zip" && WebDav.fileName(1_700_000_000_000) == "bilipai-backup-20231114-221320.zip","webdav snapshot name is UTC")
check(WebDav.isSnapshot("bilipai-backup-20231114-221320.zip") && !WebDav.isSnapshot("notes.txt") && !WebDav.isSnapshot("bilipai-backup-2023.zip"),"snapshot name pattern")
let davXML = """
<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
 <d:response><d:href>/BiliPai/backups/bilipai-backup-20231114-221320.zip</d:href>
  <d:propstat><d:prop><d:getlastmodified>Tue, 14 Nov 2023 22:13:20 GMT</d:getlastmodified>
  <d:getcontentlength>1024</d:getcontentlength></d:prop></d:propstat></d:response>
 <d:response><d:href>/BiliPai/backups/bilipai-backup-20230101-000000.zip</d:href>
  <d:propstat><d:prop><d:getcontentlength>2048</d:getcontentlength></d:prop></d:propstat></d:response>
 <d:response><d:href>/BiliPai/backups/notes.txt</d:href></d:response>
</d:multistatus>
"""
let davEntries = WebDav.parse(davXML)
let iosBackup = WebDav.settingsName(1700000000000)
check(iosBackup == "bilipai-ios-settings-20231114-221320.json" && WebDav.isSettingsSnapshot(iosBackup), "iOS settings have a distinct JSON name")
check(!WebDav.isSettingsSnapshot(WebDav.legacySettings) && !WebDav.isSettingsSnapshot("../" + iosBackup), "exclude legacy profiles and invalid names from automatic deletion")
let mixedDav = davXML.replacingOccurrences(of:"notes.txt", with:iosBackup)
let iosEntries = WebDav.parse(mixedDav,settingsOnly:true)
check(iosEntries.count == 1 && iosEntries.first?.fileName == iosBackup && iosEntries.first?.lastModified == 1700000000000,"select only iOS JSON snapshots in a shared directory")
let olderIOS = WebDavBackupEntry(fileName: WebDav.settingsName(1600000000000), sizeBytes: 1024, lastModified: 1600000000000)
check(WebDav.settingsToPrune(davEntries + iosEntries + [olderIOS],maxRetained:1) == [olderIOS], "never delete Android backup ZIPs during iOS pruning")
check(davEntries.count == 2,"webdav parse keeps only snapshots")
check(davEntries[0].fileName == "bilipai-backup-20231114-221320.zip" && davEntries[0].sizeBytes == 1024,"webdav entry fields")
check(davEntries[1].lastModified > 0,"webdav falls back to the file name for time")
check(WebDav.selectLatest(davEntries)?.fileName == davEntries[0].fileName,"webdav latest entry")
check(WebDav.prune(davEntries,maxRetained:1).map(\.fileName) == ["bilipai-backup-20230101-000000.zip"],"webdav prune keeps the newest")
check(WebDav.prune(davEntries,maxRetained:0).isEmpty && WebDav.prune(davEntries,maxRetained:7).isEmpty,"webdav prune boundaries")
check(WebDav.normalizeBase(" https://dav.example.org/ ") == "https://dav.example.org","base url trim")
check(WebDav.normalizeRemoteDir("\\a\\b") == "/a/b" && WebDav.normalizeRemoteDir("") == "/BiliPai/backups" && WebDav.normalizeRemoteDir("../x") == "/x","remote dir is rebuilt")
check(WebDav.collectionURL("https://dav.example.org/x") == "https://dav.example.org/x/","collection url")
let davSnapshot = try? WebDav.snapshotURL(base:"https://dav.example.org/",remoteDir:"BiliPai/backups",
                                          fileName:"bilipai-backup-20231114-221320.zip")
check(davSnapshot == "https://dav.example.org/BiliPai/backups/bilipai-backup-20231114-221320.zip","snapshot url")
check((try? WebDav.snapshotURL(base:"https://dav.example.org",remoteDir:"x",fileName:"notes.txt")) == nil,"snapshot url rejects other names")
check(WebDav.validBase("https://dav.example.org") && !WebDav.validBase("https://u:p@dav.example.org") && !WebDav.validBase("https://dav.example.org/?a=1") && !WebDav.validBase("ftp://dav.example.org"),"webdav base url rules")
check(WebDav.directoryAction(probe:207) == .exists && WebDav.directoryAction(probe:404) == .create && WebDav.directoryAction(probe:500) == .createOrVerify && WebDav.directoryAction(probe:nil) == .createOrVerify,"directory probe decision")
check(WebDav.directoryProbeError(probe:401,url:"u").contains("认证失败") && WebDav.directoryProbeError(probe:403,url:"u").contains("无权限") && WebDav.directoryProbeError(probe:500,url:"u").contains("HTTP 500"),"directory probe errors")
check(WebDav.retentionPresets == [5,7,15,30,0] && WebDav.defaultMaxRemote == 7 && WebDav.autoIntervalHours == 24 && WebDav.autoFlexHours == 2,"webdav defaults")
check(!WebDav.size(0).isEmpty && !WebDav.size(1_048_576).isEmpty,"webdav size label")
var davMany = [WebDavBackupEntry]()
for index in 0..<10 {
    davMany.append(WebDavBackupEntry(fileName:"bilipai-backup-2023010" + String(index) + "-000000.zip",
                                     sizeBytes:index,lastModified:Double(index)))
}
check(WebDav.prune(davMany,maxRetained:WebDav.defaultMaxRemote).count == 3,"default retention keeps seven")
check(WebDav.propfindBody.contains("getlastmodified") && WebDav.propfindBody.contains("getcontentlength"),"propfind body asks for both properties")
check(WebDav.isComplete(base:"https://dav.example.org",username:"u",password:"p") && !WebDav.isComplete(base:"https://dav.example.org",username:" ",password:"p"),"webdav config completeness")
check(WebDav.shouldAutoBackup(enabled:true,base:"https://dav.example.org",username:"u",password:"p") && !WebDav.shouldAutoBackup(enabled:false,base:"https://dav.example.org",username:"u",password:"p"),"auto backup scheduling")

// BangumiReviewRepository: score clamp, page cursor rule and the write fields.
check(BangumiReviewRules.clampScore(0) == 2 && BangumiReviewRules.clampScore(5) == 5 && BangumiReviewRules.clampScore(11) == 10,"review score clamp")
check(BangumiReviewRules.text("  好看  ") == "好看","review text is trimmed")
let reviewPage = BangumiReviewRules.page(Wire(["list":[["id":1],["id":2]],"next":"c2","count":9]),cursor:"c1")
check(reviewPage.items.count == 2 && reviewPage.next == "c2" && reviewPage.count == 9 && reviewPage.more,"review page continues")
check(!BangumiReviewRules.page(Wire(["list":[],"next":"c2"]),cursor:"c1").more,"an empty page ends")
check(!BangumiReviewRules.page(Wire(["list":[["id":1]],"next":"c1"]),cursor:"c1").more,"a repeated cursor ends")
check(BangumiReviewRules.page(Wire(["list":[["id":1]],"total":4]),cursor:"").count == 4,"count falls back to total")
let reviewPost = BangumiReviewRules.postFields(mediaID:7,score:99,content:" 好 ",shareFeed:true,csrf:"t")
check(reviewPost["score"] == "10" && reviewPost["content"] == "好" && reviewPost["share_feed"] == "1" && reviewPost["media_id"] == "7","review post fields")
let reviewModify = BangumiReviewRules.modifyFields(mediaID:7,reviewID:3,score:1,content:"改",csrf:"t")
check(reviewModify["score"] == "2" && reviewModify["review_id"] == "3" && reviewModify["csrf"] == "t","review modify fields")
check(BangumiReviewRules.deleteFields(mediaID:7,reviewID:3,csrf:"t") == ["media_id":"7","review_id":"3","csrf":"t"],"review delete fields")
check(BangumiReviewRules.likeFields(mediaID:7,reviewID:3,csrf:"t")["review_type"] == "2","review reaction keeps review_type 2")
check(BangumiReviewType.short.endpoint.url.hasSuffix("/pgc/review/short/list") && BangumiReviewType.long.endpoint.url.hasSuffix("/pgc/review/long/list"),"review type endpoints")

// FollowGroupOrderRepository: id list rules, drift checks and the form fields.
let followFields = try? FollowGroupOrder.fields([3,1,2],csrf:"t")
check(followFields?["tagids"] == "3,1,2" && followFields?["csrf"] == "t","follow order keeps the given order")
check((try? FollowGroupOrder.fields([],csrf:"t")) == nil && (try? FollowGroupOrder.fields([1,0],csrf:"t")) == nil,"follow order rejects empty or non-positive ids")
check((try? FollowGroupOrder.fields([1,1],csrf:"t")) == nil && (try? FollowGroupOrder.fields([1,2],csrf:" ")) == nil,"follow order rejects duplicates and a blank csrf")
check((try? FollowGroupOrder.validate(original:[1,2,3],ordered:[3,1,2])) != nil,"a permutation is accepted")
check((try? FollowGroupOrder.validate(original:[1,2,3],ordered:[3,1])) == nil,"a shorter list is rejected")
check((try? FollowGroupOrder.validate(original:[1,2,3],ordered:[1,2,4])) == nil,"a different set is rejected")
check((try? FollowGroupOrder.validate(current:[1,2,3],original:[1,2,3])) != nil && (try? FollowGroupOrder.validate(current:[1,2,4],original:[1,2,3])) == nil,"server drift is rejected")
let followGroups = try? FollowGroupOrder.groups(Wire(["data":[["tagid":2],["tagid":7]]]))
check(followGroups == [2,7],"follow groups parse")
check((try? FollowGroupOrder.groups(Wire(["data":[["tagid":2],["tagid":2]]]))) == nil,"duplicate groups are rejected")
check((try? FollowGroupOrder.groups(Wire([String:String]()))) == nil,"missing group data is rejected")
check(FollowGroupOrder.sortable([0,4,-1,9]) == [4,9],"the default group is dropped")
// 0.4.67 · group items keep names and counts for the reorder page.
let groupItems = try? FollowGroupOrder.items(Wire(["data":[["tagid":2,"name":"同学","count":12],["tagid":7,"name":"","count":0]]]))
check(groupItems?.map(\.tagid) == [2,7] && groupItems?.first?.name == "同学" && groupItems?.first?.count == 12,"group items keep the server order, names and counts")
check(groupItems?.last?.name.isEmpty == true && groupItems?.last?.count == 0,"a group without a name keeps an empty label")
check((try? FollowGroupOrder.items(Wire(["data":[["tagid":2],["tagid":2]]]))) == nil,"duplicate group items are rejected")

// SpaceShopRepository: product parsing, label joins and the web link sanitizer.
let shopPage = SpaceShop.page(Wire(["showMoreTab":true,"showMoreDesc":"","clickUrl":"bilibili://mall?url=https%3A%2F%2Fmall.bilibili.com%2Flist","data":[
    ["title":"徽章","cover":["url":"https://i0.hdslb.com/a.jpg"],"cardUrl":"https://mall.bilibili.com/item/1",
     "netPrice":["pricePrefix":"￥","priceSymbol":"","netPrice":"39"],
     "belowLabels":[["title":"新品"],["title":""]],
     "benefitInfos":[["prefix":"赠","amount":"2","suffix":"件"],["prefix":"","amount":"","suffix":""]],
     "itemSourceName":"官方"],
    ["title":"","cover":["url":""],"cardUrl":"","netPrice":["priceSymbol":"$","netPrice":"5"]]]]))
check(shopPage.products.count == 2,"shop products parse")
check(shopPage.products[0].title == "徽章" && shopPage.products[0].cover.hasSuffix("a.jpg") && shopPage.products[0].source == "官方","shop product fields")
check(shopPage.products[0].price == "￥ 39" && shopPage.products[1].price == "$5","shop price joins prefix and amount")
check(shopPage.products[0].labels == "新品" && shopPage.products[0].benefits == "赠2件","shop labels and benefits skip empty rows")
check(shopPage.moreURL == "https://mall.bilibili.com/list" && shopPage.moreLabel == "查看更多","shop more link and label")
check(SpaceShop.page(Wire(["showMoreTab":false,"clickUrl":"https://mall.bilibili.com/x","data":[]])).moreURL == nil,"a hidden more tab yields no link")
check(SpaceShop.page(Wire(["showMoreDesc":"去逛逛","data":[]])).moreLabel == "去逛逛","shop more label override")
check(SpaceShop.webURL("https://mall.bilibili.com/a") == "https://mall.bilibili.com/a","shop web url keeps http links")
check(SpaceShop.webURL("bilibili://mall?url=https%3A%2F%2Fmall.bilibili.com%2Fb") == "https://mall.bilibili.com/b","shop web url unwraps the query")
check(SpaceShop.webURL("javascript:alert(1)") == nil && SpaceShop.webURL("/relative/path") == nil,"shop web url rejects other schemes")
check(SpaceShop.webURL("bilibili://mall?url=javascript:alert(1)") == nil && SpaceShop.webURL("") == nil,"shop web url rejects an unsafe target")
let upowerPage = SpaceShop.upower(Wire(["data":["privilege_type":2,"rank_info":[["mid":3,"nickname":"用户","avatar":"a","day":9]],"level_info":[["privilege_type":1,"name":"舰长","member_total":5],["privilege_type":2,"name":"提督","member_total":2]]]]))
check(upowerPage.items.first?.mid == 3 && upowerPage.levels.count == 2 && upowerPage.selected == 2 && upowerPage.total == 7,"space upower rank parses items and levels")
let guardPage = SpaceShop.guardPage(Wire(["data":["guard_top_list":[["uid":9,"username":"舰长","face":"f","guard_level":3]],"has_more":1]]))
check(guardPage.items.first?.uid == 9 && guardPage.items.first?.guardLevel == 3 && guardPage.hasMore,"space guard parses members and more flag")
let medalPage = SpaceShop.medalPage(Wire(["data":["count":1,"name":"勋章墙","list":[["target_name":"主播","target_icon":"i","link":"https://live.bilibili.com/1","live_status":1,"medal_info":["wearing_status":1],"uinfo_medal":["id":5,"ruid":9,"name":"粉丝牌","level":12]]]]]))
check(medalPage.items.first?.medalName == "粉丝牌" && medalPage.items.first?.medalLevel == 12 && medalPage.items.first?.wearing == true && medalPage.count == 1,"space medal wall parses medal identity")

// DynamicCreateRepository.edit: upload id format, signed query and the text body.
check(DynamicEdit.uploadID(mid:8,seconds:1_700_000_000,random:1234) == "8_1700000000_1234","edit upload id")
check(BangumiFollowStatus.want.label == "想看" && BangumiFollowStatus.watching.label == "在看" && BangumiFollowStatus.watched.label == "看过" && BangumiFollowStatus.label(0) == "已追" && BangumiFollowStatus(rawValue:4) == nil,"bangumi follow status labels")
check(BangumiFollowStatus.allCases.map(\.rawValue) == [1,2,3],"bangumi follow status has three filters")
let hiddenHomeBvids = HomeNotInterested.values(" BV1, BV2, ,BV1 ")
let hiddenHomeMedia = Media(Wire(["bvid":"BV1xx411c7mD","title":"x"]))!
let hiddenHomeCreator = Media(Wire(["bvid":"BV1xx411c7mE","title":"y","mid":12,"tname":"美食"]))!
check(hiddenHomeBvids == ["BV1","BV2"] && HomeNotInterested.add(" BV3 ",to:"BV1,BV2") == "BV1,BV2,BV3","home not interested list trims and deduplicates")
check(HomeNotInterested.filter([hiddenHomeMedia],bvids:["BV1xx411c7mD"]).isEmpty && HomeNotInterested.filter([hiddenHomeMedia],bvids:[]).count == 1,"home not interested hides by bvid")
check(HomeNotInterested.mids("12, 13, x, 0") == [12,13] && HomeNotInterested.add(mid:14,to:"12") == "12,14","home not interested parses creator ids")
check(HomeNotInterested.filter([hiddenHomeCreator],bvids:[],mids:[12]).isEmpty && HomeNotInterested.filter([hiddenHomeCreator],bvids:[],keywords:["美食"]).isEmpty && HomeNotInterested.filter([hiddenHomeCreator],bvids:[],keywords:["游戏"]).count == 1,"home not interested hides by creator and partition")
let titleKeywords = HomeNotInterested.extractKeywords("美食视频 真的 好吃 Cooking2026")
check(titleKeywords.contains("cooking2026") && !titleKeywords.contains("真的") && HomeNotInterested.add(keywords:["美食"],to:"游戏") == "游戏,美食","home not interested extracts title keywords")
let topicSorts = TopicSortOption.list(Wire(["topic_card_list":["topic_sort_by_conf":["all_sort_by":[
    ["sort_by":0,"sort_name":"默认"],["sort_by":1,"sort_name":"最新"],["sort_by":1,"sort_name":"重复"]]]]]))
check(topicSorts.map(\.sortBy) == [0,1] && topicSorts.last?.sortName == "最新","topic sort options deduplicate and keep names")
let topicInfo = TopicInfo.read(Wire(["topic_info":["topic_item":["id":9,"name":"测试话题","description":"说明","share_pic":"p","share_url":"https://t.example/9","view":12,"discuss":3,"dynamics":4],"topic_creator":["uid":7,"name":"作者","face":"f"]]]))
check(topicInfo?.id == 9 && topicInfo?.name == "测试话题" && topicInfo?.view == 12 && topicInfo?.discuss == 3 && topicInfo?.dynamics == 4,"topic detail reads item stats")
check(topicInfo?.shareURL == "https://t.example/9" && topicInfo?.sharePic == "p" && topicInfo?.creatorMID == 7 && topicInfo?.creatorName == "作者","topic detail keeps share target and creator")
check(DynamicEdit.uploadID(mid:8,seconds:1,random:99).hasSuffix("_1000") && DynamicEdit.uploadID(mid:8,seconds:1,random:99999).hasSuffix("_9999"),"upload id random is clamped")
let editQuery = DynamicEdit.query(csrf:"t",uploadID:"u")
check(editQuery.count == 5 && editQuery["platform"] == "web" && editQuery["csrf"] == "t" && editQuery["w_dyn_req.upload_id"] == "u","edit query fields")
check(editQuery["x-bili-device-req-json"]?.contains("333.1368") == true && editQuery["w_dyn_req.meta"]?.contains("create.dynamic.web") == true,"edit query json payloads")
let editBody = try? DynamicEdit.body(dynamicID:"900",text:" 改了 ",title:"",uploadID:"u")
let editReq = editBody?["dyn_req"] as? [String:Any]
let editContent = editReq?["content"] as? [String:Any]
let editContents = editContent?["contents"] as? [[String:Any]]
check(editBody?["dyn_id_str"] as? String == "900" && editReq?["scene"] as? Int == 1 && editReq?["upload_id"] as? String == "u","edit body shape")
check(editContents?.first?["raw_text"] as? String == "改了" && editContents?.first?["type"] as? Int == 1,"edit body keeps the trimmed text")
check(editContent?["title"] == nil,"an empty title is omitted")
let titledEdit = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:" 标题 ",uploadID:"u"))?["dyn_req"] as? [String:Any]
check((titledEdit?["content"] as? [String:Any])?["title"] as? String == "标题","a title is trimmed and kept")
check((try? DynamicEdit.body(dynamicID:" ",text:"改",title:"",uploadID:"u")) == nil,"a blank dynamic id is rejected")
check((try? DynamicEdit.body(dynamicID:"900",text:"   ",title:"",uploadID:"u")) == nil,"empty text is rejected")
let pictureEdit = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:"",uploadID:"u",scene:2))?["dyn_req"] as? [String:Any]
check(pictureEdit?["scene"] as? Int == 2,"the scene can be overridden for a picture edit")
let pictureList = [DynamicPicture(url:"https://i0.hdslb.com/a.jpg",width:1200,height:900,size:2048)]
let pictureBody = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:"",uploadID:"u",
                                         pictures:pictureList))?["dyn_req"] as? [String:Any]
let picturePics = pictureBody?["pics"] as? [[String:Any]]
check(pictureBody?["scene"] as? Int == 2,"pictures switch the scene to 2")
check(picturePics?.first?["img_src"] as? String == "https://i0.hdslb.com/a.jpg","edit keeps the existing picture")
check(picturePics?.first?["img_width"] as? Int == 1200 && picturePics?.first?["img_height"] as? Int == 900,"edit keeps the picture size fields")
let topicEdit = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:"",uploadID:"u",
                                         topic:DynamicEditTopic(id:12,name:"测试话题")))?["dyn_req"] as? [String:Any]
check((topicEdit?["topic"] as? [String:Any])?["id"] as? Int == 12 && (topicEdit?["topic"] as? [String:Any])?["name"] as? String == "测试话题","edit carries the topic")
let optionEdit = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:"",uploadID:"u",
                                          option:DynamicEditOption(privatePub:1,closeComment:1)))?["dyn_req"] as? [String:Any]
check((optionEdit?["option"] as? [String:Any])?["private_pub"] as? Int == 1 && (optionEdit?["option"] as? [String:Any])?["close_comment"] as? Int == 1,"edit carries the publish options")
let voteEdit = (try? DynamicEdit.body(dynamicID:"900",text:"改",title:"",uploadID:"u",voteID:77,voteTitle:"投票标题"))?["dyn_req"] as? [String:Any]
let voteItems = (voteEdit?["content"] as? [String:Any])?["contents"] as? [[String:Any]]
check(voteItems?.count == 3 && voteItems?[1]["type"] as? Int == 4 && voteItems?[1]["biz_id"] as? String == "77" && voteItems?[1]["raw_text"] as? String == "投票标题","edit keeps the poll item")
check(DynamicPicture(url:"u",width:1,height:2,size:0).fields["img_size"] as? Double == 0,"picture size can be zero")

// Update.pictures follows the pinned upstream fixtures:
// SpaceModelsParsingTest.kt:413 (draw.items src/width/height) and
// DynamicOpusAuthorTimestampTest.kt:53 (opus.pics url/width/height).
let drawFixture = Wire(["id_str":"123456","modules":[
    "module_author":["name":"作者","face":"","pub_ts":1],
    "module_dynamic":["desc":["text":"正文"],
        "major":["type":"MAJOR_TYPE_DRAW","draw":["items":[
            ["src":"https://i0.hdslb.com/bfs/new_dyn/orig.jpg","width":1080,"height":1080]]]]]]])
let drawUpdate = Update(drawFixture)!
check(drawUpdate.pictures.count == 1 && drawUpdate.pictures[0].url.hasSuffix("orig.jpg"),"draw pictures use src")
check(drawUpdate.pictures[0].width == 1080 && drawUpdate.pictures[0].height == 1080 && drawUpdate.pictures[0].size == 0,"draw pictures carry width and height without a size")
let opusFixture = Wire(["id_str":"123456","modules":[
    "module_author":["name":"作者","face":"","pub_ts":1],
    "module_dynamic":["desc":["text":"正文"],
        "major":["type":"MAJOR_TYPE_OPUS","opus":["pics":[
            ["url":"http://i0.hdslb.com/first.jpg","width":1080,"height":2400],
            ["url":"http://i0.hdslb.com/first.jpg","width":1080,"height":2400]]]]]]])
let opusUpdate = Update(opusFixture)!
check(opusUpdate.pictures.count == 1 && opusUpdate.pictures[0].height == 2400,"opus pictures dedupe by url")
check(opusUpdate.images == opusUpdate.pictures.map(\.url),"images reuse the picture list")
check(opusUpdate.pictures[0].fields["img_src"] as? String == "http://i0.hdslb.com/first.jpg","picture fields keep the source url")

// Season detail sections keep the main episodes first and chapter groups in upstream order.
let seasonParentFixture = Media(Wire(["season_id":777,"title":"示例番剧"]), kind: .season)!
let seasonFixture = Wire([
    "episodes":[["id":1001,"bvid":"BV0000000101","title":"1","long_title":"开始","duration":1440000],
                ["id":1002,"bvid":"BV0000000102","title":"2","long_title":"继续","duration":1440000]],
    "section":[
        ["id":9,"title":"花絮","episodes":[["id":1003,"bvid":"BV0000000103","title":"SP1","long_title":"幕后","duration":600000]]],
        ["id":10,"title":"空章节","episodes":[]]]])
let seasonGroups = SeasonSection.read(seasonFixture, parent: seasonParentFixture)
check(seasonGroups.count == 2 && seasonGroups[0].title == "正片" && seasonGroups[0].items.count == 2 && seasonGroups[1].title == "花絮" && seasonGroups[1].items.count == 1,"season sections keep main episodes and nonempty chapters")
check(seasonGroups[1].items[0].episode == 1003 && seasonGroups[1].items[0].title == "第SP1集 幕后","chapter episodes keep episode id and fallback title")
check(SeasonSection.read(Wire(["episodes":[],"section":[]]), parent: seasonParentFixture).isEmpty,"empty season detail has no sections")

// BangumiSectionMergePolicyTest / BangumiExternalPlaylistPolicyTest /
// BangumiResumePolicyTest / BangumiSeasonActionPolicyTest.
private func checkSeasonSections() {
    let season = Media(Wire(["season_id":42,"title":"测试番剧"]),kind:.season)!
    let ep1:[String:Any] = ["id":11,"title":"1","long_title":"开场","cid":111,"duration":1440000]
    let ep2:[String:Any] = ["id":12,"title":"2","cid":112,"duration":1500000,"aid":1201,"badge":"会员"]
    let pv1:[String:Any] = ["id":21,"cid":121,"show_title":"先导预告","duration":64000]
    let pv2:[String:Any] = ["id":22,"cid":122,"show_title":"正式预告","duration":98000]
    let embedded:[String:Any] = ["id":2,"title":"预告","episodes":[pv1]]
    let extra:[String:Any] = ["id":2,"title":"PV","episodes":[pv1,pv2]]
    let alt:[String:Any] = ["id":11,"title":"不应替换","cid":911]
    let fallback:Wire = Wire(["main_section":["episodes":[alt,ep2]],"section":[extra]] as [String:Any])
    let incomplete = Wire(["season_id":42,"episodes":[ep1]] as [String:Any])
    check(SeasonCatalog.needsSupplement(incomplete),"missing sections request a supplement")
    check(SeasonCatalog.needsSupplement(Wire(["episodes":[],"section":[]])),"empty main still requests a supplement")
    check(SeasonCatalog.needsSupplement(Wire(["episodes":[ep1],"section":NSNull()] as [String:Any])),"null sections request a supplement")
    check(!SeasonCatalog.needsSupplement(Wire(["episodes":[ep1],"section":[]])),"explicit empty sections are authoritative with main")
    check(!SeasonCatalog.matches(Wire(["season_id":43]),parent:season),"reject a mismatched season")
    check(!SeasonCatalog.matches(Wire(),parent:season),"reject an absent detail payload")
    check(SeasonSection.read(Wire(["season_id":41]),parent:season,extra:fallback).isEmpty,"never use another season's supplement as a detail")
    let mismatch = Wire(["season_id":43,"section":[extra]] as [String:Any])
    check(SeasonSection.read(incomplete,parent:season,extra:mismatch).count == 1,"extra sections must be for this season")
    let supplement = SeasonCatalog(parent:season,detail:Wire(["season_id":42]),extra:fallback)
    check(supplement.sections.map(\.id) == [0,2],"fallback can fill both main and extension")
    let failed = SeasonCatalog(parent:season,detail:incomplete,incomplete:true)
    check(failed.incomplete && failed.sections.first?.items.first?.episode == 11,"failed fallback keeps embedded main")
    let detail:[String:Any] = [
        "season_id":42,"media_id":57,"title":"正片测试","episodes":[ep1],"section":[embedded],
        "user_status":["progress":["last_ep_id":22,"last_time":35]],
        "publish":["pub_time_show":"2026年1月开播"],"season_type_name":"番剧",
        "areas":[["name":"日本"],["name":"中国"],["name":"第三项"]],"styles":["原创","热血","原创","第四项"],
        "seasons":[["season_id":42,"season_title":"第一季"],["season_id":43,"season_title":"第二季"],
                   ["season_id":43,"season_title":"重复"]]
    ]
    let catalog = SeasonCatalog(parent:season,detail:Wire(detail),extra:fallback)
    check(catalog.sections.map(\.title) == ["正片","预告"],"embedded section titles and order win")
    check(catalog.sections.first?.items.map(\.episode) == [11,12],"only append new main episodes")
    check(catalog.sections.last?.items.map(\.episode) == [21,22],"merge preview section and remove duplicates")
    check(catalog.group(for:999) == nil && catalog.group(for:0) == nil,"unknown group is not the main playlist")
    let main = catalog.sections[0].playlist
    let preview = catalog.sections[1].playlist
    check(main.count == 2 && main[0].cid == 111 && main[0].title == "第1集 开场","embedded episode wins and remains playable without BV")
    check(main[0].aid == 0 && main[0].bv.isEmpty && main[0].id == "ep11" && main[0].season == 42,"PGC identity never reuses ep id as aid")
    check(main[0].duration == 1440 && main[1].duration == 1500,"convert duration from milliseconds")
    check(main[1].episodeBadge == "会员" && main[1].episodeRestriction == nil && main[1].aid == 1201,"badge is not an access decision")
    check(Media(Wire(ep1)) == nil,"ordinary video still needs BV")
    check(catalog.group(for:22)?.playlist.map(\.episode) == [21,22],"only advance within preview group")
    check(EpisodeGuide.playlist(preview).current(preview[1],collection:true)?.number == "2","preview playlist start index")
    check(EpisodeGuide.playlist(preview).current(main[0],collection:true) == nil,"main cannot match a preview playlist")
    check(catalog.seasons.map(\.title) == ["第一季","第二季"],"related seasons exclude duplicate rows")
    check(catalog.metadata == ["番剧","2026年1月开播","日本","中国","原创","热血"],"metadata follows source order and limits")
    check(catalog.canReview && catalog.restrictions.isEmpty,"missing flags do not fabricate restrictions")
    let playing = SeasonPlayback(preview[0])
    check(catalog.current(playing:nil,local:[],remember:true,cloud:true)?.episode == 22,"history can select a preview")
    check(catalog.current(playing:nil,local:[],remember:true,cloud:false)?.episode == 11,"a separate history account ignores primary progress")
    check(catalog.current(playing:nil,local:[],remember:false,cloud:true)?.episode == 11,"respect disabled resume")
    check(catalog.current(playing:playing,local:[],remember:true,cloud:true)?.episode == 21,"current playback takes precedence after navigation")
    var another = preview[0]
    another.season = 900
    check(catalog.current(playing:SeasonPlayback(another),local:[],remember:true,cloud:true)?.episode == 22,"ignore a different season after navigation")
    let route = Media(Wire(["season_id":42,"ep_id":12]),kind:.season)!
    let explicit = SeasonCatalog(parent:route,detail:Wire(detail),extra:fallback)
    check(explicit.current(playing:nil,local:[],remember:true,cloud:true)?.episode == 12,"explicit entry episode before history")
    check(explicit.resume(main[1],local:[],remember:true,cloud:true) == 0,"never seek using a different episode")
    check(catalog.resume(preview[1],local:[],remember:true,cloud:true) == 35,"last_time is seconds")
    check(catalog.resume(preview[1],local:[],remember:true,cloud:false) == 0,"separate cloud sessions cannot leak position")
    var replay = preview[1]
    replay.progress = 17
    check(catalog.resume(preview[1],local:[replay],remember:true,cloud:true) == 17,"respect local replay before stale server progress")
    check(catalog.resume(preview[1],local:[replay],remember:false,cloud:true) == 0,"private mode suppresses saved positions")
    replay.progress = 97
    check(catalog.resume(preview[1],local:[replay],remember:true,cloud:true) == 0,"finished preview restarts")
    let restricted:[String:Any] = [
        "media_id":57,"rights":["area_limit":1,"allow_dm":0,"allow_download":0,"allow_review":0,"is_preview":1],
        "payment":["tip":"按平台规则观看","price":"8"],"episodes":[ep1]]
    let denied = SeasonCatalog(parent:season,detail:Wire(restricted))
    check(!denied.canReview && denied.restrictions == ["试看","地区受限","不可下载","暂不可点评","无弹幕","按平台规则观看"],"restriction labels and review policy")
    check(denied.sections[0].playlist.isEmpty && denied.sections[0].items[0].episodeHidesBullets == true,"restricted episodes stay visible but do not play")
    check(SeasonPlayback(denied.sections[0].items[0]) == nil,"restricted rows cannot become current")
    let missing = Wire(["episodes":[["id":15],["cid":121],["cid":121],["bvid":"BV0000000103"],
                                     ["bvid":"BV0000000103"],["title":"PV"],["title":"PV"]]] as [String:Any])
    let display = SeasonSection.read(missing,parent:season)
    check(display.count == 1 && display[0].items.count == 4 && display[0].playlist.isEmpty,"missing ID dedupes by cid, bv, then title without starting an invalid video")
    let titled:[String:Any] = ["title":"SP","type":4,"episodes":[pv1]]
    let more:[String:Any] = ["title":"SP","type":4,"episodes":[pv2]]
    let other:[String:Any] = ["title":"SP","type":5,"episodes":[ep1]]
    let noID = SeasonSection.read(Wire(["section":[titled,more,other]]),parent:season)
    check(noID.count == 2 && noID[0].items.count == 2 && noID[0].id != noID[1].id,"fallback section keys use type and title")
    let blank:[String:Any] = ["id":2,"title":"  ","episodes":[pv1]]
    let filled = SeasonSection.read(Wire(["section":[blank]]),parent:season,extra:fallback)
    check(filled.last?.title == "PV" && filled.last?.items.count == 2,"fill a missing section title")
    let reason:[String:Any] = ["code":6002003,"message":"地区限制"]
    let deniedPayload = Wire(["not_playable_reason":reason])
    var blocked = false
    do { try Streams.requireAccess(deniedPayload) }
    catch let failure as Failure { blocked = failure.code == 6002003 && failure.message.contains("地区限制") }
    catch {}
    check(blocked,"successful envelope with no video_info preserves the restriction instead of falling back")
    let previewPayload = Wire(["video_info":["quality":16],"not_playable_reason":reason] as [String:Any])
    check((try? Streams.requireAccess(previewPayload)) != nil,"available nested video remains authoritative")
}
checkSeasonSections()

// Live vote panel follows LiveRepository.parseLiveVoteInfo: trim text, drop empty
// questions/options and clamp percentages before the SwiftUI card renders them.
let votePanelFixture = Wire(["code":0,"data":["vote_info":[
    "status":4,"question":"  今晚看什么  ","duration":60000,"left_duration":45000,
    "result_text":"","etime_str":"20:30","interaction_id":88,
    "options":[["idx":1,"desc":"A","percent":0.75],
               ["idx":2,"desc":"   ","percent":2.0],
               ["idx":3,"desc":"B","percent":-1.0]]]]])
let voteInfo = LiveVoteRules.panel(votePanelFixture)!
check(voteInfo.isActive && voteInfo.question == "今晚看什么" && voteInfo.options.count == 2,"vote panel trims question and skips blank options")
check(voteInfo.options[0].percent == 0.75 && voteInfo.options[1].percent == 0 && voteInfo.interactionID == 88,"vote percentages clamp to zero through one")
let voteHistory = LiveVoteRules.history(Wire(["code":0,"data":["history":[
    ["question":"旧投票","status":2,"options":[["idx":1,"desc":"X","percent":1.0]]],
    ["question":"   ","status":0]]]]))
check(voteHistory.count == 1 && voteHistory[0].question == "旧投票","vote history skips blank questions")
let voteSnapshot = LiveVoteSnapshot(current:voteInfo,history:[voteInfo,voteHistory[0]])
check(voteSnapshot.votes.count == 2 && voteSnapshot.votes[0].id == "interaction-88" && voteSnapshot.votes[1].id == "question-旧投票","vote snapshot puts current first and de-duplicates")
check(LiveVoteRules.panel(Wire(["code":-1,"data":["vote_info":["question":"x"]]])) == nil,"vote panel honors error code")
check(LiveVoteRules.history(Wire(["code":0,"data":[]])).isEmpty,"missing vote history is empty")

// LivePeripheral messages follow LiveRealtimeMessagePolicy systemMessage text.
let liveGiftLine = LiveLine(message: Wire(["cmd":"SEND_GIFT","data":["uname":"小明","giftName":"辣条","num":3,"id":"g1"]]))!
check(liveGiftLine.system && liveGiftLine.username == "礼物" && liveGiftLine.text == "小明 赠送 辣条 x3","gift message text")
let liveComboLine = LiveLine(message: Wire(["cmd":"COMBO_SEND","data":["username":"小红","gift_name":"小心心","total_num":2,"id":"g2"]]))!
check(liveComboLine.text == "小红 赠送 小心心 x2","combo gift fallback fields")
let liveSpecialGift = LiveLine(message: Wire(["cmd":"SPECIAL_GIFT","data":["uname":"小刚","id":"g3"]]))!
check(liveSpecialGift.text == "小刚 赠送 特殊礼物 x1","special gift fallback name")
let liveGuardLine = LiveLine(message: Wire(["cmd":"GUARD_BUY","data":["username":"小王","guard_level":3,"num":2,"id":"u1"]]))!
check(liveGuardLine.system && liveGuardLine.text == "小王 开通 舰长 x2","guard purchase text")
let liveGuardRenew = LiveLine(message: Wire(["cmd":"USER_TOAST_MSG","data":["uname":"小李","guardLevel":2,"id":"u2"]]))!
check(liveGuardRenew.text == "小李 续费 提督","guard renew text")
let liveFollowLine = LiveLine(message: Wire(["cmd":"INTERACT_WORD","data":["uname":"小张","msg_type":2,"uid":7,"id":"i1"]]))!
check(liveFollowLine.system && liveFollowLine.text == "小张 关注了主播","interact follow text")

// DM_INTERACTION nested vote payload mirrors LiveRealtimeMessagePolicy.parseVoteInteraction.
let liveVoteEvent = Wire(["cmd":"DM_INTERACTION","data":["type":101,"data":#"{"question":" 今晚投谁 ","status":4,"options":[{"idx":1,"desc":"A","percent":0.25},{"idx":2,"desc":"B","percent":0.75},{"idx":3,"desc":"C","percent":0.9}],"left_duration":15000,"interaction_id":77}"#]])
let liveVoteParsed = LiveVoteRules.interaction(liveVoteEvent)!
check(liveVoteParsed.question == "今晚投谁" && liveVoteParsed.options.count == 2,"realtime vote parses nested JSON and caps options")
check(liveVoteParsed.status == 4 && liveVoteParsed.remainingMillis == 15000 && liveVoteParsed.interactionID == 77,"realtime vote keeps timing fields")
check(LiveVoteRules.interaction(Wire(["cmd":"DM_INTERACTION","data":["type":103,"data":"{}"]])) == nil,"other interactions are ignored")
let liveVotePlain = Wire(["cmd":"DM_INTERACTION","data":["type":101,"data":#"{"question":"无状态","options":[{"idx":1,"desc":"A"}]}"#]])
check(LiveVoteRules.interaction(liveVotePlain)?.status == 4,"missing vote status defaults active")
check(LiveVoteRules.interaction(Wire(["cmd":"DM_INTERACTION","data":["type":101,"data":"not-json"]])) == nil,"invalid nested vote JSON is ignored")

// DynamicEditOption only emits fields that the edit form actually toggled.
let optionOnlyPrivate = DynamicEditOption(privatePub:1)
check(optionOnlyPrivate.fields.count == 1 && optionOnlyPrivate.fields["private_pub"] as? Int == 1,"edit option keeps only set fields")
let optionTimed = DynamicEditOption(timerPubTime:123)
check(optionTimed.fields["timer_pub_time"] as? Int == 123 && optionTimed.fields["close_comment"] == nil,"edit option timer field")
check(DynamicEditOption().fields.isEmpty,"empty edit option has no fields")

// BrowsePage batch follow selection: only positive season rows count, duplicate ids collapse.
let batchSeason = Media(Wire(["season_id":5]), kind: .season)!
let batchVideo = Media(Wire(["bvid":"BV0000000201"]))!
check(BangumiBatchSelection.seasons([batchSeason,batchSeason,batchVideo]) == [5],"batch selection dedupes season ids")
check(BangumiBatchSelection.isAll(selected:Set([5]),ids:[5]) && !BangumiBatchSelection.isAll(selected:Set(),ids:[5]) && !BangumiBatchSelection.isAll(selected:Set(),ids:[]),"batch selection all-state requires a nonempty selection")
check(BangumiBatchSelection.toggle(selected:Set(),ids:[5,9]) == Set([5,9]) && BangumiBatchSelection.toggle(selected:Set([5,9]),ids:[5,9]).isEmpty,"batch selection toggle selects all or clears")

// LiveRealtimeMessagePolicy room notice and blocking messages become system lines.
let liveBlockMessage = LiveLine(message: Wire(["cmd":"ROOM_BLOCK_MSG","data":["uid":1]]))!
check(liveBlockMessage.system && liveBlockMessage.text == "有用户被禁言","room block message")
let liveWarning = LiveLine(message: Wire(["cmd":"WARNING"]))!
check(liveWarning.text == "直播间收到警告","warning fallback")
let liveCutOff = LiveLine(message: Wire(["cmd":"CUT_OFF","msg":"已结束"]))!
check(liveCutOff.text == "已结束","cutoff explicit message")
let liveCutOff2 = LiveLine(message: Wire(["cmd":"CUT_OFF_V2","data":["msg":"违规"]]))!
check(liveCutOff2.text == "违规","cutoff data message")
let livePreparing = LiveLine(message: Wire(["cmd":"PREPARING"]))!
check(livePreparing.text == "主播暂未开播","preparing message")

// DM_INTERACTION announcement text and follow count follow LiveRealtimeMessagePolicy.
check(LiveVoteRules.announcement(voteInfo) == "投票：今晚看什么｜A 75% / B 0%｜剩余 45s","vote announcement includes options and remaining time")
let followCountEvent = Wire(["cmd":"DM_INTERACTION","data":["type":103,"data":#"{"cnt":12}"#]])
check(LiveVoteRules.followCount(followCountEvent) == 12,"follow interaction count")
check(LiveVoteRules.followCount(Wire(["cmd":"DM_INTERACTION","data":["type":103,"data":#"{"cnt":0}"#]])) == nil,"zero follow count is ignored")
let noticeLine = LiveLine(notice: "测试公告", username: "投票")
check(noticeLine.system && noticeLine.text == "测试公告" && noticeLine.username == "投票","live notice line")

check(DynamicEditOption(closeComment:1).fields["close_comment"] as? Int == 1 && DynamicEditOption(closeComment:1).fields["up_choose_comment"] == nil,"edit option closed comment")
check(DynamicEditOption(upChooseComment:1).fields["up_choose_comment"] as? Int == 1 && DynamicEditOption(upChooseComment:1).fields["close_comment"] == nil,"edit option selected comment")

check(LiveVoteRules.refreshSeconds == 10,"vote panel refresh interval")

// LocalSponsorStore: 2-second fingerprint buckets, suppression and import merge.
let localRecord = LocalSponsorSegmentRecord(id:"a",bvid:"BV1",cid:1,startMs:3999,endMs:5999,category:"sponsor",actionType:"skip")
check(LocalSponsorPolicy.fingerprint(category:"sponsor",startMs:3999,endMs:5999) == "sponsor:2:4","local sponsor fingerprint buckets")
let localSegment = localRecord.toSponsorSegment()
let localSuppress = [SuppressedSponsorSegment(bvid:"BV1",cid:1,fingerprint:"sponsor:2:4")]
check(LocalSponsorPolicy.isSuppressed(localSuppress,bvid:"BV1",cid:1,segment:localSegment),"local sponsor suppression by fingerprint")
check(!LocalSponsorPolicy.isSuppressed(localSuppress,bvid:"BV1",cid:2,segment:localSegment),"local sponsor suppression respects cid")
let localMerged = LocalSponsorPolicy.merge(existing:LocalSponsorLibrary(),imported:LocalSponsorLibrary(segments:[localRecord]))
check(localMerged.0.segments.count == 1 && localMerged.1 == 1,"local sponsor import adds a valid segment")
let localDuplicate = LocalSponsorLibrary(segments:[LocalSponsorSegmentRecord(id:"b",bvid:"BV1",cid:1,startMs:4500,endMs:6500)])
check(LocalSponsorPolicy.merge(existing:LocalSponsorLibrary(segments:[localRecord]),imported:localDuplicate).1 == 0,"local sponsor import merges near duplicate")
let localInvalid = LocalSponsorLibrary(segments:[LocalSponsorSegmentRecord(id:"c",bvid:"BV1",startMs:100,endMs:100)])
check(LocalSponsorPolicy.merge(existing:LocalSponsorLibrary(),imported:localInvalid).1 == 0,"local sponsor import drops invalid range")
check(LocalSponsorPolicy.merge(existing:LocalSponsorLibrary(),imported:LocalSponsorLibrary(upRules:[LocalSponsorUpRule(upMid:3,updatedAtMs:5)])).1 == 1,"local sponsor import adds up rule")

let localUpRule = LocalSponsorUpRule(upMid:7,upName:"UP7",skipIntroSeconds:10,skipOutroSeconds:5,enabled:true)
let localUpSegments = LocalSponsorPolicy.upRuleSegments(rule:localUpRule,bvid:"BV1",cid:2,videoDurationSeconds:100)
check(localUpSegments.count == 2 && localUpSegments[0].category == "intro" && localUpSegments[0].start == 0 && localUpSegments[0].end == 10 && localUpSegments[0].uuid == "local_up_intro_7_BV1_2","local up rule intro segment")
check(localUpSegments[1].category == "outro" && localUpSegments[1].start == 95 && localUpSegments[1].end == 100 && localUpSegments[1].uuid == "local_up_outro_7_BV1_2","local up rule outro segment")
check(LocalSponsorPolicy.upRuleSegments(rule:LocalSponsorUpRule(upMid:7,skipIntroSeconds:10),bvid:"BV1",cid:2,videoDurationSeconds:10).isEmpty,"local up rule rejects short video")
check(LocalSponsorPolicy.upRuleSegments(rule:LocalSponsorUpRule(upMid:7,skipIntroSeconds:10,enabled:false),bvid:"BV1",cid:2,videoDurationSeconds:100).isEmpty,"local up rule respects enabled")

// VideoshotDataTest + player toolbar and scroll rules in Android.
let grid = Wire(["img_x_len":2,"img_y_len":2,"image":["//i0.hdslb.com/1.jpg"]])
let approxShots = PlayerShots(grid,duration:4)
check(approxShots?.frame(at:3.7)?.x == 160 && approxShots?.frame(at:3.7)?.y == 90,"uniform videoshot fallback chooses bottom right")
check(approxShots?.frame(at:-1)?.x == 0 && approxShots?.frame(at:99)?.x == 160,"videoshot clamps both edges")
check(approxShots?.frame(at:.infinity) == nil && PlayerShots(grid,duration:0) == nil,"invalid preview times never reach integer conversion")
let timedShots = PlayerShots(Wire(["img_x_len":2,"img_y_len":1,"image":["//i0.hdslb.com/1.jpg","//i0.hdslb.com/2.jpg"],"index":[0,1,2,3]]),duration:4)
check(timedShots?.timeline == [0,1,2,3],"seconds timeline retained")
check(timedShots?.frame(at:1.999)?.x == 160 && timedShots?.frame(at:2)?.url.lastPathComponent == "2.jpg","exact sprite boundary")
check(timedShots?.frame(at:2)?.url.scheme == "https","preview image uses TLS")
let milliShots = PlayerShots(Wire(["image":["//i0.hdslb.com/a.jpg"],"index":[0,1000,2000,3000]]),duration:4)
check(milliShots?.timeline == [0,1,2,3] && milliShots?.frame(at:2.8)?.x == 320,"millisecond timeline matches the same sample")
check(PlayerShots(Wire(["image":["//i0.hdslb.com/a.jpg"],"img_x_len":0]),duration:2) == nil,"reject zero grid")
check(PlayerShots(Wire(["image":["//i0.hdslb.com/a.jpg"],"img_x_len":Int.max]),duration:2) == nil,"reject oversized grids before multiplication")
check(PlayerShots(Wire(["image":["https://hdslb.com.invalid/a"]]),duration:2)?.frame(at:1) == nil,"do not load untrusted sprite hosts")
check(PlayerShots(Wire(["image":["//i0.hdslb.com/a.jpg"],"index":[0,5,1]]),duration:8) == nil,"reject unsorted timeline")
// TopControlBarPolicyTest.fullscreenTopBarItemVisibility_appliesToSingleVideoPortraitFullscreenWithoutAffectingInlineOrSimplified
do {
    typealias Item = PlayerHeaderItem
    let all = Set(Item.allCases)
    check(all.count == 18 && Item.primary + Item.interaction == Item.allCases,"all Android top-bar preference groups")
    check(Item.priority.count == 17 && Set(Item.priority) == all.subtracting([.status]),"each action has one place in the overflow order")
    check(Item.home.shown(full:true,simplified:false,visible:[.home]),"selected home button")
    check(!Item.pip.shown(full:true,simplified:false,visible:[.home]),"portrait full-screen obeys hidden PiP")
    check(Item.pip.shown(full:false,simplified:false,visible:[.home]),"inline does not use full-screen settings")
    check(Item.pip.shown(full:true,simplified:true,visible:[.home]),"simplified short feed retains its own controls")
    let portrait = Item.layout(width:320,portrait:true,offline:false,ugc:true,available:all,visible:all)
    let compact = portrait.row + portrait.menu
    check(portrait.row == [.comment,.related,.like] && compact.count == 15 && !portrait.clock,
          "narrow phone reserves back, title and overflow controls")
    check(!compact.contains(.cast) && !compact.contains(.audio) && compact.contains(.pip),"orientation-specific actions")
    let wide = Item.layout(width:844,portrait:false,offline:false,ugc:true,available:all,visible:all)
    check(wide.clock && wide.row + wide.menu == Item.priority && wide.menu.count == 3,"landscape clock and ordered overflow")
    for portrait in [true,false] {
        let only = Item.layout(width:393,portrait:portrait,offline:false,ugc:true,available:all,visible:[.home,.pip])
        check(!only.clock && only.row == [.pip,.home] && only.menu.isEmpty,"shared settings in both full-screen orientations")
        let hidden = Item.layout(width:1024,portrait:portrait,offline:false,ugc:true,available:all,visible:[])
        check(hidden.row.isEmpty && hidden.menu.isEmpty && !hidden.clock,"hidden items cannot reappear via overflow")
    }
    let offline = Item.layout(width:.nan,portrait:false,offline:true,ugc:true,available:all,visible:all)
    check(offline.row.isEmpty && !offline.clock && !offline.menu.contains(.like) && !offline.menu.contains(.send) &&
          !offline.menu.contains(.cast) && offline.menu.contains(.sponsor),"invalid width and offline sources retain only supported actions")
    check(offline.menu.contains(.audio),"landscape handoff stays available on cached UGC")
    let limited = Item.layout(width:640,portrait:false,offline:false,ugc:false,available:[.audio,.dislike,.summary,.style],visible:all)
    check(limited.row == [.style] && limited.menu.isEmpty,"UGC and unavailable actions stay hidden")
    let input = Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"show_fs_top_comment":false,"show_fs_top_pip":true,"show_fs_top_home":"oops","show_fs_top_other":true}}}"#.utf8)
    let restored = try ConfigProfile.inspect(input)
    check(restored[Item.comment.rawValue] as? Bool == false && restored[Item.pip.rawValue] as? Bool == true &&
          restored[Item.home.rawValue] == nil && restored["show_fs_top_other"] == nil,"valid visibility keys survive backup")
    var media = Media(Wire(["bvid":"BV1234567890","cid":12]))!
    let parts = [Part(id:11,title:"A",duration:60),Part(id:12,title:"B",duration:120)]
    check(Item.positionURL(media,parts:parts,second:12.9)?.absoluteString == "https://www.bilibili.com/video/BV1234567890?p=2&t=12",
          "share public web URL with the correct part and elapsed second")
    media.cid = 99
    check(Item.positionURL(media,parts:parts,second:12) == nil && Item.positionURL(media,parts:[],second:.nan) == nil,
          "unknown part or invalid timestamp cannot point another device to the wrong moment")
    media.episode = 77
    check(Item.positionURL(media,parts:parts,second:0)?.absoluteString == "https://www.bilibili.com/bangumi/play/ep77?t=0",
          "episodes do not inherit UGC part numbers")
    media.interactive = true
    check(Item.positionURL(media,parts:[],second:1) == nil,"a timestamp cannot identify an interactive story branch")
}
// FullscreenMenuCustomizationTest and PlayerMenuEditor. No AVKit or account.
private func checkFullscreenMenu() throws {
    typealias Item = FullscreenMenu.Item
    var menu = FullscreenMenu()
    let wide = PlayerSurfacePolicy.BottomBar(.center,width:844,largeType:false)
    let regular = menu.layout(wide,available:true)
    check(regular.bottomQuality && regular.bottomSpeed && regular.menu.contains(.quality) &&
          !regular.menu.contains(.speed),"quality defaults to both surfaces and speed to the bottom")
    check(FullscreenMenu.read("speed,unknown,volume,speed|bottom|more")?.order ==
          [.speed,.volume] + Item.allCases.filter { $0 != .speed && $0 != .volume },
          "restore known choices once and append newly supported menu items")
    check(FullscreenMenu.read("speed|more|both") == nil && FullscreenMenu.read("unknown|both|more") == nil &&
          FullscreenMenu.read(String(repeating:"x",count:2049)) == nil,"corrupt preferences cannot remove controls")
    menu.shift(.overflow,up:true)
    menu.shift(.speed,up:false)
    check(menu.order == Item.allCases,"moving past either end is a no-op")
    menu.move(IndexSet(integer:menu.order.count-1),to:0)
    menu.shift(.quality,up:true)
    check(menu.order.first == .speed && menu.order.last == .header && Set(menu.order) == Set(Item.allCases),
          "drag sorting and VoiceOver moves retain every entry")
    menu.move(IndexSet([0,1]),to:menu.order.count)
    check(Array(menu.order.suffix(2)) == [.speed,.overflow],"multi-row move preserves relative order")
    menu.quality = .bottom
    menu.speed = .bottom
    let both = menu.layout(wide,available:true)
    check(both.bottomQuality && both.bottomSpeed && !both.menu.contains(.speed) && !both.menu.contains(.quality),
          "a wide bar respects bottom-only placements")
    let compact = menu.layout(.init(.bottom,width:390,largeType:false),available:true)
    check(!compact.bottomQuality && compact.bottomSpeed && compact.menu.contains(.quality) &&
          !compact.menu.contains(.speed),"only quality overflows first")
    for width in [CGFloat(280),844] {
        let result = menu.layout(.init(.bottom,width:width,largeType:width == 844),available:true)
        check(!result.bottomQuality && !result.bottomSpeed && result.menu == menu.order,
              "small widths and accessibility sizes never make either action unreachable")
    }
    menu.speed = .more
    menu.quality = .more
    let more = menu.layout(wide,available:true)
    check(!more.bottomQuality && !more.bottomSpeed && more.menu == menu.order,
          "more-only controls follow the saved order")
    let missing = menu.layout(wide,available:false)
    check(!missing.bottomQuality && !missing.menu.contains(.quality) && missing.menu.contains(.speed),
          "a missing quality ladder cannot hide speed")
    menu.pin(.cover)
    menu.show(.volume,false)
    menu.show(.timer,false)
    let suite = "bilipai.fullmenu." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName:suite) else { throw Failure("无法创建菜单偏好测试") }
    defer { defaults.removePersistentDomain(forName:suite) }
    defaults.set(menu.encoded,forKey:FullscreenMenu.key)
    defaults.set(true,forKey:StereoPCM.Mode.monoKey)
    defaults.set(false,forKey:StereoPCM.Mode.normalizeKey)
    defaults.set(false,forKey:"weakPlaybackPrompt")
    defaults.set(MediaButtonMode.smart.rawValue,forKey:MediaButtonMode.key)
    defaults.set("private-stats",forKey:"weakPlayback.wifi")
    let saved = try ConfigProfile.inspect(ConfigProfile.make(defaults))
    check(saved[StereoPCM.Mode.monoKey] as? Bool == true && saved[StereoPCM.Mode.normalizeKey] as? Bool == false &&
          saved["weakPlaybackPrompt"] as? Bool == false && saved[MediaButtonMode.key] as? String == MediaButtonMode.smart.rawValue &&
          saved["weakPlayback.wifi"] == nil,"export media preferences without per-network learning history")
    check(FullscreenMenu.read(saved[FullscreenMenu.key] as? String ?? "") == menu,
          "fullscreen layout survives saving and profile export/import")
}
try checkFullscreenMenu()

// DanmakuCloudRuleSyncPolicyTest, DanmakuClickPolicyTest and
// DanmakuPoolSheet: deterministic input only. No service or login.
private func checkPoolActions() throws {
    typealias Pool = FullscreenBulletPool
    let scope = HistoryScope(primary:123456789)
    let owner = Pool.ownerHash(scope.primary)
    let other = Bullet(start:4,text:"same",userID:"cbf43926",id:"11",likes:2)
    let duplicate = Bullet(start:5,text:"same",userID:"userB",id:"12",likes:3)
    var mine = Bullet.confirmed(Wire(["dmid":13]),text:"own",time:6,mode:1,size:25,color:0xffffff,uid:scope.primary)
    mine.likes = 5
    let old = Bullet(start:361,text:"previous window",id:"14",likes:150)
    let snapshot = BulletSnapshot(rows:[other,duplicate,mine,old])
    let source = BulletWindow.Source(session:UUID(),key:"BV1234567890#7",cid:7,offline:false,scope:scope)
    let page = Pool.Page(source:source,generation:UUID(),revision:snapshot.revision,segments:[1])
    check(owner == "cbf43926" && Pool.ownerHash(0) == nil && Pool.ownerHash(-5) == nil,
          "bind only a positive owner using the standard CRC32 wire tag")
    check(Pool.isCreator(other,hash:owner) && !Pool.isCreator(mine,hash:owner) &&
          !Pool.isCreator(Bullet(),hash:nil),"creator badge requires the exact sender label")
    check(!other.mine(scope.primary) && mine.mine(scope.primary),
          "a creator badge is not evidence that this is my own message")
    guard let target = DanmakuActionTarget(row:other,source:source,scope:scope),
          let selfTarget = DanmakuActionTarget(row:mine,source:source,scope:scope) else {
        throw Failure("无法构造弹幕列表身份")
    }
    check(!target.mine && selfTarget.mine && (try? DanmakuAction.recall.request(target)) == nil,
          "no recall for a sender that matches only the creator badge")
    let rows = Pool.rows(snapshot,options:BulletOptions(merge:false),query:"",hot:true,
                         page:page,votes:["11":DanmakuVote(count:9,liked:true)])
    check(rows.map(\.id) == ["11","13","12"] && rows.first?.likes == 9,
          "confirmed count includes our vote exactly once and old segments are excluded")
    check(page.contains(other,in:snapshot) && !page.contains(old,in:snapshot) &&
          !page.contains(other,in:BulletSnapshot(rows:[other])),"outside and superseded snapshots cannot be acted on")
    var fake = other
    fake.isSelf = true
    check(!page.contains(fake,in:snapshot),"cannot change the representative's self bit")
    fake = other
    fake.userID = mine.userID
    check(!page.contains(fake,in:snapshot),"cannot substitute the representative's sender")
    fake = other
    fake.originalText = other.text
    fake.text = "same ×2"
    fake.duplicateCount = 2
    check(page.contains(fake,in:snapshot),"a folded representative retains the original text and identity")
    let stale = Pool.Page(source:source,generation:page.generation,revision:UUID(),segments:[1])
    check(Pool.rows(snapshot,options:BulletOptions(),query:"",hot:false,page:stale).isEmpty,
          "a worker cannot publish another window's snapshot")
    var changed = source
    changed.scope = HistoryScope(primary:scope.primary)
    check(page != Pool.Page(source:changed,generation:page.generation,revision:page.revision,segments:[1]) &&
          page != Pool.Page(source:source,generation:UUID(),revision:page.revision,segments:[1]),
          "relogin or leaving and returning to a segment invalidates the old row")
    let offline = BulletWindow.Source(session:source.session,key:source.key,cid:source.cid,
                                      offline:true,aid:source.aid,scope:source.scope)
    check(DanmakuActionTarget(row:other,source:offline,scope:scope) == nil,
          "offline rows can be read but cannot acquire an online action target")
}
try checkPoolActions()

private func checkDanmakuIdentitySources() throws {
    typealias Pool = FullscreenBulletPool
    let scope = HistoryScope(primary:71,history:89)
    let source = BulletWindow.Source(session:UUID(),key:"BVfixture#1",cid:1,offline:false,scope:scope)
    func target(_ row:Bullet) -> DanmakuActionTarget? {
        DanmakuActionTarget(row:row,source:source,scope:scope)
    }
    // Field 6 = "71", field 7 = "X". A matching numeric hash has no
    // bearing on the independent field 29, even in a weighted response.
    func parse(_ suffix:[UInt8],weighted:Bool = false) throws -> Bullet {
        let body:[UInt8] = [8,39,50,2,55,49,58,1,88] + suffix
        let data = Data([10,UInt8(body.count)] + body)
        guard let row = try Danmaku.parse(data,weighted:weighted).first else { throw Failure("弹幕身份样本缺失") }
        return row
    }
    let raw = try parse([])
    let xmlData = Data(#"<i><d p="1,1,25,16777215,0,0,71,40">X</d></i>"#.utf8)
    guard let xml = try Danmaku.parseXML(xmlData).first else { throw Failure("XML 弹幕身份样本缺失") }
    let unmarked = try parse([232,1,0],weighted:true)
    let invalid = try parse([232,1,2])
    let repeated = try parse([232,1,0,232,1,1])
    for row in [raw,xml,unmarked,invalid,repeated] {
        guard let untrusted = target(row) else { throw Failure("缺少弹幕只读身份") }
        check(row.userID == "71" && row.localMID == nil && !row.mine(71) && !untrusted.mine &&
              untrusted.senderRule == "hash:71" && (try? DanmakuAction.recall.request(untrusted)) == nil,
              "a numeric midHash never enables recall without authoritative self evidence")
    }
    let marked = try parse([232,1,1],weighted:true)
    guard let remote = target(marked) else { throw Failure("服务端本人标记丢失") }
    check(remote.mine && remote.senderRule == nil && (try? DanmakuAction.recall.request(remote)) != nil,
          "a single protocol self marker still authorizes the original comment")
    let snapshot = BulletSnapshot(rows:[raw,xml])
    let page = Pool.Page(source:source,generation:UUID(),revision:snapshot.revision,segments:[1])
    let merged = Pool.rows(snapshot,options:BulletOptions(),query:"",hot:false,page:page)
    guard let first = merged.first,let folded = target(first) else { throw Failure("缺少合并弹幕") }
    check(merged.count == 1 && first.duplicateCount == 2 && first.id == raw.id &&
          page.contains(first,in:snapshot) && !folded.mine && (try? DanmakuAction.recall.request(folded)) == nil,
          "folding, forwarding and opening a numeric sender preserve representative identity")
    var forged = first
    forged.localMID = 71
    check(!page.contains(forged,in:snapshot) && target(forged) == nil,"a modified sender origin cannot pass a snapshot")
    func echo(_ data:Wire,_ uid:Int = 71) -> Bullet {
        Bullet.confirmed(data,text:"X",time:1,mode:1,size:25,color:0xffffff,uid:uid)
    }
    let own = echo(Wire(["dmid_str":"41","dmid":41] as [String:Any]))
    guard let mine = target(own) else { throw Failure("已确认的本机弹幕没有互动身份") }
    check(own.userID.isEmpty && own.mine(71) && !own.mine(89) && mine.mine && mine.senderRule == nil &&
          (try? DanmakuAction.recall.request(mine)) != nil,"a confirmed post belongs to its sending account only")
    check(Pool.isCreator(own,hash:Pool.ownerHash(71),ownerID:71) && !Pool.isCreator(own,hash:"71",ownerID:89),
          "local creator marks compare MIDs, never MID against a hash")
    let wrong = echo(Wire(["dmid":42]),89)
    var window = BulletWindow()
    window.move(to:source,time:0,duration:60)
    check(!window.add(wrong,for:source) && target(wrong) == nil && window.add(own,for:source),
          "the history account cannot supply an echo for the active login")
    let badIDs = [Wire(),Wire(["dmid":true]),Wire(["dmid":"041"]),Wire(["dmid":0]),
                  Wire(["dmid_str":"41","id":"42"]),Wire(["dmid_str":"9223372036854775808"])]
    for response in badIDs {
        let local = echo(response)
        check(local.id.hasPrefix("local-") && target(local) == nil,"no write target for an unconfirmed dmid")
    }
    check(target(echo(Wire(["dmid":41]),0)) == nil,"a missing login cannot produce a confirmed identity")
}
try checkDanmakuIdentitySources()

private func checkMenuShortcuts() {
    typealias Item = FullscreenMenu.Item
    let wide = PlayerSurfacePolicy.BottomBar(.bottom,width:844,largeType:false)
    let old = FullscreenMenu.read("speed,volume,playback_info|bottom|more")
    check(old?.shortcut == nil && old?.hidden.isEmpty == true && old?.quality == .bottom && old?.speed == .more,
          "the previous menu upgrade preserves both placements without inventing a shortcut")
    check(FullscreenMenu.read("speed|bottom|more|download") == nil,"truncated custom menu ignored")
    let damaged = FullscreenMenu.read("speed|bottom|more|speed|quality,overflow,speed,volume,bad,volume")
    check(damaged?.shortcut == nil && damaged?.hidden == [.volume],"reject unknown or protected slots")
    let protected = FullscreenMenu.read("speed|bottom|bottom|download|download,quality,speed,overflow")
    check(protected?.shortcut == .download && protected?.hidden.isEmpty == true,"shortcut survives conflicting saved visibility")
    var menu = FullscreenMenu()
    for item in Item.allCases { menu.show(item,false) }
    check(menu.layout(wide,available:true).menu == [.overflow,.quality],
          "hiding all optional actions preserves overflow and both default quality entries")
    menu.quality = .bottom
    for shortcut in FullscreenMenu.shortcuts {
        menu.pin(shortcut)
        menu.show(shortcut,false)
        let full = menu.layout(wide,available:true)
        check(!menu.hidden.contains(shortcut) && full.preferred == shortcut,"selecting a hidden shortcut reveals it")
        let missing = menu.layout(wide,available:true,supported:[])
        check(missing.preferred == nil && !missing.menu.contains(shortcut),"unavailable shortcut leaves no blank header slot")
        let all = Set(PlayerHeaderItem.allCases)
        for width in [Double.nan,180,205,206,320,844,1024] {
            let top = PlayerHeaderItem.layout(width:width,portrait:width < 430,offline:false,ugc:true,
                                              available:all,visible:all,preferred:full.preferred)
            let ordinary = PlayerHeaderItem.layout(width:width,portrait:width < 430,offline:false,ugc:true,
                                                   available:all,visible:all)
            check((top.shortcut == shortcut) == (width >= 206) && full.remaining(top).contains(shortcut) == !(width >= 206),
                  "one selected shortcut across header and overflow at each capacity")
            check(top.row + top.menu == ordinary.row + ordinary.menu && full.remaining(top).contains(.overflow),
                  "displaced existing controls keep order and remain reachable")
        }
        menu.pin(nil)
        menu.show(shortcut,false)
        check(!menu.layout(wide,available:true).menu.contains(shortcut),"an unpinned shortcut is hideable again")
    }
    for quality in [FullscreenMenu.Position.both,.bottom,.more] {
        menu.quality = quality
        for speed in [FullscreenMenu.Position.bottom,.more] {
            menu.speed = speed
            for width in [CGFloat(279),300,429,430,844] {
                for large in [false,true] {
                    let result = menu.layout(.init(.none,width:width,largeType:large),available:true)
                    check((result.bottomSpeed || result.menu.contains(.speed)) &&
                          (result.bottomQuality || result.menu.contains(.quality)),
                          "bottom placements cannot strand a control on any screen")
                }
            }
        }
    }
    var item = Media(Wire(["bvid":"BV1234567890","cid":12]))!
    item.cover = "//i0.hdslb.com/bfs/archive/test.jpg"
    check(FullscreenMenu.supported(item,ready:true,offline:false) == Set(FullscreenMenu.shortcuts),
          "all four upstream shortcuts available for loaded online UGC")
    check(!FullscreenMenu.supported(item,ready:true,offline:false,pool:false).contains(.pool) &&
          FullscreenMenu.supported(item,ready:true,offline:true,pool:false) == [.info],
          "stopped, disabled and superseded bullet sources remove the pool")
    check(FullscreenMenu.supported(item,ready:true,offline:true) == [.info,.pool],"offline menu has no image download or cache picker")
    item.cover = "https://i0.hdslb.com.invalid/a"
    item.episodeHidesBullets = true
    check(FullscreenMenu.supported(item,ready:true,offline:false) == [.info,.download] &&
          FullscreenMenu.supported(item,ready:false,offline:false) == [.info],"ignore prohibited danmaku and foreign covers")
    let rows = BulletSnapshot(rows:[Bullet(start:6,text:"Alpha",likes:8),Bullet(start:2,text:"Beta",likes:1),
                                    Bullet(start:3,text:"blocked",likes:20),Bullet(start:.nan,text:"invalid")])
    let options = BulletOptions(words:"blocked",merge:false)
    check(FullscreenBulletPool.rows(rows,options:options,query:"",hot:false).map(\.text) == ["Beta","Alpha"],
          "pool uses visible rows and valid seek times")
    check(FullscreenBulletPool.rows(rows,options:options,query:" a ",hot:true).map(\.text) == ["Alpha","Beta"] &&
          FullscreenBulletPool.rows(rows,options:options,query:"ALP",hot:true).map(\.text) == ["Alpha"],
          "pool searches a fixed snapshot case-insensitively and sorts by likes")
}
checkMenuShortcuts()

private func checkPlayerChrome() throws {
    typealias Progress = PlayerSurfacePolicy.BottomProgress
    func placement(_ width:Double = 390,_ height:Double = 220,expanded:Bool = false,
                   hidden:Bool = false,ready:Bool = true,loading:Bool = false,
                   dragging:Bool = false,feedback:Bool = false) -> PlayerSurfacePolicy.PlayButton {
        PlayerSurfacePolicy.playButton(ready:ready,loading:loading,preview:dragging,feedback:feedback,
            expanded:expanded,hideCenter:hidden,width:width,height:height)
    }
    check(placement() == .center && placement(844,390,expanded:true) == .center,
          "enabled center control fits inline and landscape fullscreen")
    check(placement(hidden:true) == .bottom && placement(844,390,expanded:true,hidden:true) == .bottom,
          "hidden center always leaves the bottom control")
    check(placement(390,844,expanded:true) == .bottom && placement(390,844) == .center,
          "only portrait fullscreen forces the bottom control")
    check(placement(390,164) == .bottom && placement(390,165) == .center && placement(200,240) == .bottom,
          "short and narrow windows keep the control reachable")
    check(placement(390,250,feedback:true) == .bottom && placement(390,251,feedback:true) == .center,
          "temporary gesture feedback cannot cover play")
    check(placement(loading:true) == .bottom && placement(ready:false,loading:true) == .none,
          "rebuffering leaves pause available after initial preparation")
    func cardButton(_ width:Double,_ height:Double,large:Bool = false) -> PlayerSurfacePolicy.PlayButton {
        PlayerSurfacePolicy.playButton(ready:true,loading:false,preview:false,feedback:false,expanded:true,
            hideCenter:false,width:width,height:height,nextCard:true,largeType:large)
    }
    check(cardButton(375,200) == .bottom && cardButton(667,320) == .bottom &&
          placement(375,200,expanded:true) == .center,"end card leaves the play target outside its hit area")
    check(cardButton(844,320) == .bottom && cardButton(900,320) == .center &&
          cardButton(844,390) == .center && cardButton(844,390,large:true) == .bottom,
          "allow space for a large-type end card")
    check(placement(.infinity,200) == .none && placement(320,.nan) == .none,"invalid viewport cannot host controls")
    typealias Bar = PlayerSurfacePolicy.BottomBar
    for placement in [PlayerSurfacePolicy.PlayButton.center,.bottom,.none] {
        let narrow = Bar(placement,width:375,largeType:false)
        check(narrow.menuActions && narrow.menu(hasActions:true) && !narrow.inlineSkips &&
              narrow.menuSkips == (placement == .bottom),"narrow actions remain in overflow while play moves or scrub starts")
    }
    let tiny = Bar(.bottom,width:200,largeType:false)
    check(tiny.shortClock && tiny.menuRate && tiny.menu(hasActions:false),"tiny windows keep transport and expansion reachable")
    let accessible = Bar(.bottom,width:844,largeType:true)
    check(accessible.menuActions && accessible.menuRate && accessible.menuSkips && !accessible.inlineSkips,
          "accessibility text sizes avoid packing all actions into a single row")
    let wide = Bar(.bottom,width:560,largeType:false)
    check(wide.inlineSkips && !wide.menuSkips && !wide.menuActions && !wide.menuRate,
          "normal wide bottom row retains the two skip targets")
    check(!Bar(.center,width:375,largeType:false).menu(hasActions:false),"no empty overflow menu")
    func canAdjust(_ ready:Bool,_ duration:Double,visible:Bool = true) -> Bool {
        PlayerSurfacePolicy.canAdjustTimeline(visible:visible,ready:ready,duration:duration)
    }
    check(canAdjust(true,30) && !canAdjust(false,30) && !canAdjust(true,0) &&
          !canAdjust(true,.infinity) && !canAdjust(true,30,visible:false),"touch and VoiceOver require a visible, seekable timeline")
    func loading(_ hint:String? = nil,busy:Bool = false,buffering:Bool = false,picture:Bool = false,
                 checking:Bool = false,first:Bool = false,playing:Bool = true) -> String? {
        PlayerSurfacePolicy.loadingMessage(recovery:hint,busy:busy,buffering:buffering,requestingPicture:picture,
            checkingMP4:checking,waitingForFrame:first,playing:playing)
    }
    check(loading(first:true) == "正在等待首帧" && loading(first:true,playing:false) == nil,
          "only an actual first-frame spinner reserves the center")
    check(loading(checking:true) == "正在检查兼容播放" && loading(buffering:true,first:true) == "正在缓冲" &&
          loading(busy:true) == "正在准备播放" && loading(picture:true) == "正在进入画中画",
          "each loading state has an accessible label")
    check(loading("正在更换线路",busy:true,buffering:true,checking:true) == "正在更换线路" && loading() == nil,
          "only one recovery indicator owns the center")
    check(placement(dragging:true) == .none && placement(hidden:true,dragging:true) == .none,
          "do not overlap the active scrub preview")
    check(PlayerTap.shouldPause(intended:true,playing:false,buffering:true) &&
          PlayerTap.shouldPause(intended:true,playing:true,buffering:false),
          "requested playback can be paused during playback or rebuffering")
    check(!PlayerTap.shouldPause(intended:false,playing:false,buffering:true) &&
          !PlayerTap.shouldPause(intended:false,playing:true,buffering:false) &&
          !PlayerTap.shouldPause(intended:true,playing:false,buffering:false),
          "stale clock, interrupted buffering and ended playback all offer play")
    for code in 0...3 {
        for full in [false,true] {
            let expected = code == 0 || (code == 2 && full) || (code == 3 && !full)
            check(Progress.visible(code,expanded:full,controls:false) == expected,
                  "collapsed timeline behavior \(code) fullscreen \(full)")
            check(!Progress.visible(code,expanded:full,controls:true),"expanded controls never duplicate the timeline")
        }
    }
    check(!Progress.visible(4,expanded:true,controls:false) && !Progress.visible(-1,expanded:false,controls:false),
          "invalid progress preferences are hidden")
    let suite = "bilipai.chrome." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName:suite) else { throw Failure("无法新建播放器测试偏好") }
    defer { defaults.removePersistentDomain(forName:suite) }
    for code in 0...3 {
        let hidden = code.isMultiple(of:2)
        defaults.set(hidden,forKey:"hideCenterPlayback")
        defaults.set(code,forKey:"bottomProgressBehavior")
        let restored = try ConfigProfile.inspect(ConfigProfile.make(defaults))
        check(restored["hideCenterPlayback"] as? Bool == hidden && restored["bottomProgressBehavior"] as? Int == code,
              "center and thin progress preferences survive backup \(code)")
    }
    let rejected = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerHeat":true,"bottomProgressBehavior":2.5,"hideCenterPlayback":7}}}"#.utf8))
    check(rejected["bottomProgressBehavior"] == nil && rejected["hideCenterPlayback"] == nil,
          "malformed control preferences cannot override local settings")
}
try checkPlayerChrome()
check(PlayerSurfacePolicy.position(x:-1,width:20,duration:5) == 0 && PlayerSurfacePolicy.position(x:30,width:20,duration:5) == 5,"scrubbing clamps")
check(PlayerSurfacePolicy.position(x:5,width:20,duration:20) == 5 && PlayerSurfacePolicy.position(x:0,width:0,duration:1) == nil,"scrub maps actual usable width")
for code in 0...8 {
    let tall = PlayerSurfacePolicy.rule(code,tall:true)
    let wide = PlayerSurfacePolicy.rule(code,tall:false)
    let first = PlayerSurfacePolicy.changing(0,tall:true,to:tall)
    check(PlayerSurfacePolicy.changing(first,tall:false,to:wide) == code,"collapse preferences round trip \(code)")
}
check(PlayerSurfacePolicy.allowCollapse(7,tall:true,paused:false) && !PlayerSurfacePolicy.allowCollapse(7,tall:false,paused:false),"mixed tall and wide rule")
check(PlayerSurfacePolicy.allowCollapse(4,tall:false,paused:true) && !PlayerSurfacePolicy.allowCollapse(4,tall:true,paused:false),"pause-only rule")
check(PlayerSurfacePolicy.controlDelay(0,defaultSeconds:5) == 5 &&
      PlayerSurfacePolicy.controlDelay(0,defaultSeconds:3) == 3,"native tools and shield keep their default intervals")
check(PlayerSurfacePolicy.controlDelay(-1,defaultSeconds:3) == nil &&
      PlayerSurfacePolicy.controlDelay(-1,defaultSeconds:5) == nil,"never hide also applies to the fullscreen lock")
check([8,15,30].allSatisfy { seconds in
    PlayerSurfacePolicy.controlDelay(seconds,defaultSeconds:5) == seconds &&
    PlayerSurfacePolicy.controlDelay(seconds,defaultSeconds:3) == seconds
},"selected duration applies to both native fullscreen controls")
check(PlayerSurfacePolicy.controlDelay(-3,defaultSeconds:5) == 5 &&
      PlayerSurfacePolicy.controlDelay(300,defaultSeconds:3) == 3,"invalid values fall back to the per-control default")
check(PlayerSurfacePolicy.hideDelay(-1,playing:true,accessible:false,active:true) == nil,"permanent controls")
check(PlayerSurfacePolicy.hideDelay(15,playing:true,accessible:false,active:true) == 15,"selected controls timeout")
check(PlayerSurfacePolicy.hideDelay(8,playing:true,accessible:true,active:true) == nil && PlayerSurfacePolicy.hideDelay(8,playing:false,accessible:false,active:true) == nil,"readers and pause keep controls visible")
check(PlayerSurfacePolicy.hideDelay(30,playing:true,accessible:false,active:false) == nil,"do not hide controls in background")

// VideoProgressScrubbingPolicy: different widths, partial final frame and end clamping.
check(timedShots?.sampleStep == 1 && approxShots?.sampleStep == 1,"filmstrip interval follows timeline or frame count")
let stripShots = PlayerShots(grid,duration:121)
check(stripShots?.sampleStep == 15,"long filmstrip step bounded")
check(stripShots?.dimensions(340).height == 46 && stripShots?.dimensions(900).height == 60 && stripShots?.dimensions(600).height == 54,"filmstrip height steps")
check(stripShots?.tiles(at:0,width:360).first?.left == 180,"filmstrip starts at playhead")
// VideoProgressScrubbingPolicyTest and SeekPreviewBubblePolicyTest.
if let shots = stripShots,let first = shots.frame(at:0),let last = shots.frame(at:121) {
    let portrait = 9.0/16
    let tile = shots.dimensions(390,videoAspect:portrait)
    check(tile.height == 58 && tile.width == 32,"portrait filmstrip uses taller, narrower cells")
    check(shots.dimensions(300,videoAspect:portrait).width == 30 &&
          shots.dimensions(600,videoAspect:portrait).height == 68 &&
          shots.dimensions(900,videoAspect:0.99).width == 56,"portrait preview dimensions respect both size limits")
    check(shots.dimensions(390,videoAspect:.nan).width == shots.dimensions(390).width &&
          shots.dimensions(390,videoAspect:1).height == 46,"invalid and square videos keep standard filmstrip dimensions")
    check(first.sourceRect(sheetWidth:320,sheetHeight:180,aspect:portrait) == CGRect(x:55,y:0,width:51,height:90),
          "remove pillarboxes from a 160x90 cell before filling a vertical tile")
    check(last.sourceRect(sheetWidth:320,sheetHeight:180,aspect:portrait) == CGRect(x:215,y:90,width:51,height:90),
          "a crop is local to the correct sprite row and column")
    check(first.sourceRect(sheetWidth:320,sheetHeight:180,aspect:16.0/9) == CGRect(x:0,y:0,width:160,height:90) &&
          first.sourceRect(sheetWidth:320,sheetHeight:180,aspect:.nan) == CGRect(x:0,y:0,width:160,height:90),
          "landscape and unknown ratios retain the complete cell")
    check(first.sourceRect(sheetWidth:100,sheetHeight:200,aspect:0.625) == CGRect(x:0,y:10,width:50,height:80),
          "a narrower source is cropped vertically without stretching")
    check(last.sourceRect(sheetWidth:159,sheetHeight:89,aspect:nil) == CGRect(x:80,y:45,width:79,height:44) &&
          first.sourceRect(sheetWidth:1,sheetHeight:0,aspect:portrait) == nil,"downsampled sheets use shared integer edges")
    let start = shots.tiles(at:0,width:390,videoAspect:portrait)
    check(start.first?.width == tile.width && start.first?.left == 195,"vertical tile placement uses the actual cell width")
    if let tail = shots.tiles(at:121,width:390,videoAspect:portrait).last {
        check(abs(tail.width-tile.width/15) < 0.001 && abs(tail.left+tail.width-195) < 0.001,
              "the partial last tile still ends at the playhead")
    } else { check(false,"vertical filmstrip must contain the end tile") }
} else { check(false,"missing vertical sprite sample") }
let tailTiles = stripShots?.tiles(at:121,width:360)
if let tile = tailTiles?.last {
    check(tile.id == 8 && abs(tile.left + tile.width - 180) < 0.001,"partial final frame ends at playhead")
} else { check(false,"filmstrip includes the last frame") }
check(stripShots?.tiles(at:10,width:0).isEmpty == true && stripShots?.tiles(at:.infinity,width:360).isEmpty == true,"zero width and invalid target return no tiles")

// LocalSponsorStore, SponsorBlockPlaybackSession and SponsorContributionDraftMemory regressions.
func checkLocalSponsorPlayback() {
    var config = SponsorBlockConfig()
    config.enabled = true
    config.userID = String(repeating:"A",count:32)
    config.contributionEnabled = true
    config.dataSourceMode = .localOnly
    check(config.localEnabled && config.activeServer.isEmpty && !config.sends(offline:false),"local mode disables lookup, upload and remote votes")
    check(SponsorBlock.categories.allSatisfy { SponsorBlockContribution.actions($0.key) == $0.actions },"editor actions agree with the category table")
    check(SponsorBlockContribution.actions("jumpscare") == ["mute"] && SponsorBlockContribution.actions("not-a-category").isEmpty,"invalid action/category cannot be uploaded")
    check(SponsorBlockContribution.ms(.infinity) == nil && SponsorBlockContribution.ms(.nan) == nil && SponsorBlockContribution.ms(Double(Int.max)/1000) == nil,"reject unsafe float-to-Int conversion")
    let old = Data(#"{"enabled":true,"serverURL":"https://example.org","userID":"","behaviors":{"intro":"manual"}}"#.utf8)
    let restoredConfig = try? JSONDecoder().decode(SponsorBlockConfig.self,from:old)
    check(restoredConfig?.mode == .remoteOnly && restoredConfig?.behavior("intro") == .manual,"legacy settings keep original source and behavior")
    let parsed = SponsorBlockSegments.parseGrouped(Data("""
      [{"videoID":"BV1","cid":2,"segments":[{"UUID":"x","category":"intro","segment":[1,3]}]},
       {"videoID":"BV1","cid":"1","segments":[
        {"UUID":"y","category":"sponsor","cid":2,"segment":[3,4]},
        {"UUID":"p","category":"poi_highlight","segment":[8,8],"actionType":"poi"},
        {"UUID":"f","category":"aigc_video","segment":[0,0],"actionType":"full"},
        {"UUID":"z","category":"intro","segment":[0,"inf"]}]}]
    """.utf8),bvid:"BV1",cid:1,server:"https://example.org/api")
    check(parsed.map(\.uuid) == ["f","p"] && parsed.last?.server == "https://example.org/api","part-scoped hash lookup, point and whole-video marker")
    check(SponsorBlockSegments.tracks(parsed,duration:80,behaviors:["poi_highlight":.marker,"aigc_video":.marker]).map(\.uuid) == ["p"],"point is visible without marking the entire bar")
    var item = Media(Wire(["bvid":"BV1xx411c7mD","cid":1,"aid":1,"title":"示例","duration":100]))!
    item.mid = 7
    var library = LocalSponsorLibrary()
    library.upsert(LocalSponsorUpRule(upMid:7,skipIntroSeconds:900,skipOutroSeconds: -5),now:5)
    check(library.upRules.first?.skipIntroSeconds == 300 && library.upRules.first?.skipOutroSeconds == 0,"UP rule clamps")
    library.upsert(LocalSponsorUpRule(upMid:7),now:6)
    check(library.upRules.isEmpty,"zero removes rule")
    library.upsert(localUpRule,now:7)
    check(library.query(item,duration:100).count == 2,"same creator generates intro and outro")
    var other = item
    other.mid = 9
    check(library.query(other,duration:100).isEmpty,"unrelated creator is untouched")
    let zero = SponsorSegmentDraft(startMs:0,endMs:0,category:"aigc_video",actionType:"full")
    let point = SponsorSegmentDraft(startMs:4500,endMs:4500,category:"poi_highlight",actionType:"poi")
    let mark = SponsorSegmentDraft(startMs:2000,endMs:7000,category:"sponsor",actionType:"skip")
    do {
        try library.save([zero,mark,mark,point],for:item,duration:100,now:9)
        try library.save([mark],for:item,duration:100,now:10,confirm:true)
        check(library.segments.count == 3,"retry and confirmation reuse a saved local row")
        var different = item
        different.cid = 2
        check(library.query(different,duration:100).allSatisfy(\.rule),"manual annotations are part scoped")
        let roundTrip = try SponsorFile.decode(SponsorFile.encode(library))
        check(roundTrip == library && LocalSponsorPolicy.merge(existing:LocalSponsorLibrary(),imported:roundTrip).0.segments.count == 3,"local JSON export/reimport keeps full and POI shapes")
        let local = library.query(item,duration:100)
        let remote = SponsorSegment(start:1,end:8,category:"sponsor",action:"skip",uuid:"a")
        let localResult = SponsorResolution.segments(remote:[remote],local:local,config:config,duration:100)
        check(localResult.allSatisfy(\.local) && !localResult.contains(where:{ $0.rule && $0.category == "intro" }),"manual rows outrank UP in local mode")
        config.dataSourceMode = .hybrid
        check(config.sends(offline:false) && !config.sends(offline:true),"mixed upload requires online playback")
        config.contributionEnabled = false
        check(!config.sends(offline:false) && config.canReadServer(offline:false),"hybrid local-only writes")
        let mixed = SponsorResolution.segments(remote:[remote,remote],local:local,config:config,duration:100)
        check(mixed.map(\.category) == ["aigc_video","sponsor","poi_highlight","outro"] && mixed[1] == remote,"remote wins conflicts but keeps a local point, label and tail")
        config.dataSourceMode = .remoteOnly
        check(SponsorResolution.segments(remote:[remote],local:local,config:config,duration:100) == [remote],"remote-only drops local rows")
        let record = library.segments[0]
        library.suppress(record.toSponsorSegment(),for:item,now:11)
        check(library.suppressed.first?.fingerprint == "sponsor:2:6" && library.segments.count == 2,"Android suppression fingerprint uses two-second buckets in seconds")
        try library.save([mark],for:item,duration:100,now:12)
        check(library.suppressed.isEmpty && library.segments.count == 3,"explicitly re-adding a record restores its fingerprint")
        try library.changeCategory(library.segments[0].id,to:"intro",now:13)
        check(library.segments.first?.category == "intro","local category edited")
        let before = library
        do {
            try library.changeCategory(library.segments[0].id,to:"aigc_video",now:14)
            check(false,"invalid recategorization must throw")
        } catch { check(library == before,"invalid edit did not mutate library") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let store = SponsorFile(url:folder.appendingPathComponent("sponsor_block_local_library.json"))
        try store.edit { value,_ in value = library }
        let readBack = try store.read()
        check(readBack == library,"atomic local library round trip")
        let damaged = Data("broken".utf8)
        try damaged.write(to:store.url)
        do {
            try store.edit { value,_ in value = LocalSponsorLibrary() }
            check(false,"reject an unreadable existing library")
        } catch {
            let bytes = try Data(contentsOf:store.url)
            check(bytes == damaged,"existing corrupted data was not replaced")
        }
    } catch { check(false,"unexpected sponsor storage error \(error)") }
    var cursor = SponsorCursor()
    let ranges = [SponsorSegment(start:1,end:3,category:"sponsor",action:"skip",uuid:"a")]
    check(cursor.update(2,rows:ranges,config:config).skip != nil,"automatic skip")
    check(cursor.update(2.99,rows:ranges,config:config).skip == nil,"tail tick cannot loop")
    cursor.seek(0,rows:ranges)
    check(cursor.update(2,rows:ranges,config:config).skip != nil,"explicit rewind rearms automatic skip")
    config.behaviors["sponsor"] = "skipOnce"
    cursor = SponsorCursor()
    check(cursor.update(1,rows:ranges,config:config,advancing:false).skip == nil,
          "paused seeking does not consume a one-time skip")
    check(cursor.update(1,rows:ranges,config:config).skip != nil,"skipOnce first encounter")
    cursor.seek(0,rows:ranges)
    check(cursor.update(2,rows:ranges,config:config).skip == nil,"skipOnce survives seek")
    let mute = [SponsorSegment(start:3,end:5,category:"sponsor",action:"mute",uuid:"m")]
    _ = cursor.update(3,rows:mute,config:config,advancing:false)
    check(cursor.shouldMute,"protect both tracks before the first resumed audio sample")
    cursor.seek(2,rows:mute)
    check(!cursor.shouldMute,"a paused scrub out of a mute window restores the volume")
    check(cursor.update(3,rows:mute,config:config).skip == nil && cursor.shouldMute,"mute never seeks")
    check(cursor.update(4.9,rows:mute,config:config).skip == nil && cursor.shouldMute,"mute remains until end")
    _ = cursor.update(5,rows:mute,config:config)
    check(!cursor.shouldMute,"mute ends")
    cursor.seek(2,rows:mute)
    _ = cursor.update(4,rows:mute,config:config)
    check(!cursor.shouldMute,"once mute is not replayed")
    config.behaviors["sponsor"] = "manual"
    cursor = SponsorCursor()
    check(cursor.update(4,rows:mute,config:config).marker != nil && !cursor.shouldMute,"manual mute segment offers skip")
    config.minimumSeconds = 3
    check(cursor.update(4,rows:mute,config:config).marker == nil,"short segments stay markers only")
    let key = SponsorDraftTarget(session:UUID(),bv:"BV1",cid:1)
    let drafts = [SponsorFields(start:"1.25"),SponsorFields(end:"8",category:"intro")]
    var memory = SponsorDraftMemory()
    check(memory.restore(for:key,now:0) == nil,"fresh editor empty")
    memory.remember(drafts,for:key,now:1)
    let restored = memory.restore(for:key,now:301)
    check(restored == drafts && restored?[0].end == nil,"300 second boundary inclusive, implicit end retained")
    check(restored?[0].draft(defaultEnd:"6",duration:9000)?.endMs == 6000 && restored?[1].draft(defaultEnd:"6",duration:9000)?.endMs == 8000,"only implicit times follow the new clock")
    check(memory.restore(for:key,now:301.01) == nil,"draft expiry")
    memory.remember(drafts,for:key,now:100)
    check(memory.restore(for:key,now:90) == nil,"discard future timestamp")
    for changed in [SponsorDraftTarget(session:key.session,bv:"BV1",cid:2),
                    SponsorDraftTarget(session:key.session,bv:"BV2",cid:1),
                    SponsorDraftTarget(session:UUID(),bv:"BV1",cid:1)] {
        memory.remember(drafts,for:key,now:1)
        check(memory.restore(for:changed,now:2) == nil && memory.restore(for:key,now:3) == nil,"account, video or part change clears old entries")
    }
}
checkLocalSponsorPlayback()

// LocalCommentBlockTest, CommentMediaPolicyTest and ReplyComponentsPolicyTest
func checkLocalCommentRules() {
    func sample(_ text:String,_ name:String = "Tester",_ uid:Int = 1,_ extra:[String:Any] = [:]) -> CommentContent {
        var content = extra
        content["message"] = text
        return CommentContent(Wire(["member":["mid":uid,"uname":name],"content":content]))
    }
    var rules = LocalCommentRules()
    check(rules.add(.author,"-1 Bob") == nil && rules.add(.author,"0") == nil,"only positive author UIDs")
    check(rules.add(.author,"42 Old name") != nil && rules.add(.author,"042 Renamed") == nil,"author rule normalizes ID and ignores memo on duplicate")
    _ = rules.add(.nickname,"\u{FEFF}＠Cafe\u{0301}\u{200B}")
    _ = rules.add(.exactNickname,"＠Alice")
    _ = rules.add(.nickname,"👩‍💻")
    var filter = LocalCommentFilter(rules)
    check(filter.blocks(sample("reply","Renamed",42)) && !filter.blocks(sample("reply","Old name",43)),"UID survives rename and does not block an unrelated name")
    check(filter.blocks(sample("reply","Caf\u{200B}é馆")) && !filter.blocks(sample("回复 @Café","Bob")),"nickname normalizes accents and ignores invisible formatting")
    check(!filter.blocks(sample("reply","👩💻")),"emoji joiner remains meaningful")
    check(filter.blocks(sample("x","@Alice")) && filter.blocks(sample("x","alice")) && !filter.blocks(sample("x","Alice B")),"exact nickname respects normalized whole field")
    if let edit = rules.add(.nickname,"alice") {
        check(!rules.entries.contains(where:{ $0.kind == .exactNickname }) && LocalCommentFilter(rules).blocks(sample("x","Alice B")),"nickname mode replaces equivalent rule")
        _ = rules.add(.exactNickname,"Bob")
        check(rules.undo(edit) && !rules.undo(edit),"targeted undo once")
        let restored = LocalCommentFilter(rules)
        check(restored.blocks(sample("x","Bob")) && restored.blocks(sample("x","Alice")) && !restored.blocks(sample("x","Alice B")),"undo restores displaced exact rule and keeps unrelated changes")
    } else { check(false,"mode change should produce undo record") }
    _ = rules.add(.keyword,"Ab.c")
    check(LocalCommentFilter(rules).blocks(sample("含 AB.C")) && !LocalCommentFilter(rules).blocks(sample("ABXC")),"literal keyword matching")
    rules.enabled = false
    check(!LocalCommentFilter(rules).blocks(sample("ab.c","Bob",42)),"master switch preserves rules")
    let data = (try? JSONEncoder().encode(rules)) ?? Data()
    check(LocalCommentRules.read(data) == rules,"local rules survive storage")
    rules = LocalCommentRules()
    rules.mentions = .pure
    filter = LocalCommentFilter(rules)
    check(filter.blocks(sample("回复 @Alice：＠Bob")) && filter.blocks(sample("[@Tester，@Bob]")),"pure mentions and reply prefix")
    check(!filter.blocks(sample("@Alice，正文")) && !filter.blocks(sample("@Bob：")),"punctuation and body stop pure match")
    rules.mentions = .multiple
    filter = LocalCommentFilter(rules)
    check(filter.blocks(sample("@Tester")) && filter.blocks(sample("回复 @A：@B @C")) && filter.blocks(sample("看 @Alice，＠Bob")),"multi mode includes pure mentions and real pairs")
    check(!filter.blocks(sample("回复 @A：@B 你说得对")),"prefix does not count toward two")
    rules.mentions = .any
    filter = LocalCommentFilter(rules)
    check(!filter.blocks(sample(" 回复 ＠Alice B : 请发到 user@example.com")) && !filter.blocks(sample("只有 @，没有昵称")),"email and empty mention are ignored")
    check(filter.blocks(sample("联系 user@example.com 或 @Alice")) && filter.blocks(sample("看这个@Tester")),"real mention still recognized")
    rules = LocalCommentRules()
    rules.pureEmotes = true
    filter = LocalCommentFilter(rules)
    check(filter.blocks(sample("[doge]")) && filter.blocks(sample("回复 @Alice： [doge] [热词]","A",1,["emote":["[热词]":["text":"热词"]]])),"known emotes and metadata")
    for valid in ["[doge] 哈哈","普通评论","[置顶]","[[doge]","[doge][说明]","回复 @Alice： "] {
        check(!filter.blocks(sample(valid)),"unknown or mixed emotes retained")
    }
    check(!filter.blocks(sample("[doge]","A",1,["pictures":[["img_src":"a"]]])) &&
          !filter.blocks(sample("[笑哭]","A",1,["vote":["id":1]])),"media and poll protected")
    rules = LocalCommentRules()
    rules.blockGoods = true
    filter = LocalCommentFilter(rules)
    let goods = sample("详情","A",1,["urls":["x":["extra":["goods_item_id":"1"]]]])
    check(filter.blocks(goods) && !filter.blocks(goods,root:true),"goods marker spares thread context")
    check(filter.blocks(sample("https://gaoneng.bilibili.com/tetris")),"goods link")
    let thread = Remark(Wire(["rpid_str":"1","content":["message":"root"],
        "replies":[["member":["mid":"42","uname":"Old"],"content":["message":"hidden"]]]]))
    _ = rules.add(.author,"42")
    check(thread?.snippets.count == 1 && thread?.snippets.filter({ !LocalCommentFilter(rules).blocks($0) }).isEmpty == true,"nested previews retain author metadata")
    check(ReplyMedia.moments("自用18: 07\n19：30",limit:1200).map(\.seconds) == [1087,1170],"full-width timestamp and spaces")
    check(ReplyMedia.moments("1:02:03 3:5",limit:4000).map(\.seconds) == [3723],"hour timestamp and invalid second width")
    check(ReplyMedia.moments("99:59 01:00",limit:120).map(\.seconds) == [60],"skip beyond duration")
    check(ReplyMedia.moments("👩‍💻 [01:01] https://example.org/02:02 01:42",limit:300).map(\.seconds) == [102],"do not link inside emote tokens or URLs")
    check(ReplyMedia.original("//i0.hdslb.com/example.JPG@100w_200h.webp") == "https://i0.hdslb.com/example.JPG","original picture on supported CDN")
    check(ReplyMedia.original("https://i0.hdslb.com/a.jpg@100w.webp?k=x")?.contains("@100w.webp?k=x") == true,"preserve signatures")
    check(ReplyMedia.aspect(Wire(["img_width":100,"img_height":600])) == 0.5 &&
          ReplyMedia.aspect(Wire(["img_width":800,"img_height":100])) == 2 &&
          ReplyMedia.aspect(Wire()) == 4.0/3,"comment picture aspect clamps")
    check([1,2,3,4,5,9].map(ReplyMedia.columns) == [1,2,2,2,3,3],"single picture then two or three columns")
}
checkLocalCommentRules()

private func checkPlayerDrag() {
    check(PhoneExpansion.request(0,phone:true,portraitAction:false) == .horizontal,"phone expand requests landscape")
    check(PhoneExpansion.request(0,phone:true,portraitAction:true) == .vertical,"dedicated portrait action")
    check(PhoneExpansion.request(1,phone:true,portraitAction:false) == nil,"keep orientation")
    check(PhoneExpansion.request(2,phone:true,portraitAction:false) == .vertical,"portrait choice")
    check(PhoneExpansion.request(3,phone:true,portraitAction:false) == .horizontal,"landscape choice")
    check(PhoneExpansion.request(3,phone:false,portraitAction:false) == nil,"iPad window remains user controlled")
    check(TimelineDrag(origin:0,x:60,width:0,duration:400,relative:false) == nil,"invalid timeline")
    var drag = TimelineDrag(origin:100,x:100,width:400,duration:400,relative:false)!
    let chapters = [Chapter(start:160,end:300,seek:160,text:"第二章",image:"")]
    drag.update(x:163,up:0,allowFine:true,snap:true,chapters:chapters)
    check(drag.commit == 160 && drag.chapter == "第二章","near chapter snaps to start")
    drag.update(x:163,up:36,allowFine:true,snap:true,chapters:chapters)
    check(drag.fine && drag.chapter == nil && drag.time == 160,"fine entry anchored at last preview")
    drag.update(x:171,up:21,allowFine:true,snap:true,chapters:chapters)
    check(drag.fine && drag.time == 162 && drag.chapter == nil,"fine movement without chapter magnet")
    // Upstream 675 VideoProgressScrubbingPolicyTest: leaving fine scrubbing
    // reanchors at the previous touch (171) instead of jumping to raw touchX 164.
    // Old absolute expectation: 164. New anchored expectation: 162 + (164 - 171) = 155.
    drag.update(x:164,up:12,allowFine:true,snap:false,chapters:chapters)
    check(!drag.fine && drag.commit == 155,"leave fine reanchors at the previous touch and disables snap")
    drag.update(x:104,up:0,allowFine:true,snap:true,chapters:chapters)
    check(drag.cancelled && drag.commit == nil && drag.time == 100,"return to origin cancels seek")
    // Continuing the same gesture after the cancelled origin uses the relative
    // anchor from the fine exit (old absolute expectation 91, new 162 + (91 - 171) = 82).
    drag.update(x:91,up:0,allowFine:true,snap:true,chapters:chapters)
    check(!drag.cancelled && drag.commit == 82,"drag past origin resumes relative seek")
    var relative = TimelineDrag(origin:5,x:200,width:400,duration:100,relative:true)!
    check(relative.time == 5,"relative drag origin")
    relative.update(x:140,up:50,allowFine:false,snap:false,chapters:[])
    check(relative.commit == 0 && !relative.fine,"relative clamp at start")
    relative.update(x:144,up:0,allowFine:true,snap:false,chapters:[])
    check(relative.commit == 1,"reverse immediately at lower bound")
    relative.update(x:144,up:40,allowFine:true,snap:false,chapters:[])
    relative.update(x:244,up:40,allowFine:true,snap:false,chapters:[])
    check(relative.time == 16,"short clip minimum 60s fine window")
    relative.update(x:244,up:0,allowFine:true,snap:false,chapters:[])
    check(relative.time == 16 && !relative.fine,"relative re-anchor on fine exit")
    relative.update(x:700,up:0,allowFine:true,snap:false,chapters:[])
    relative.update(x:696,up:0,allowFine:true,snap:false,chapters:[])
    check(relative.time == 99,"reverse immediately at upper bound")

    // Upstream 675 VideoProgressScrubbingPolicyTest.absolute scrub session...
    // 400 s, 1000 pt, start at x=500 -> 200, enter fine while moving to 700 -> 220,
    // hold x=700 while exiting -> 220 (not 280), continue to 750 -> 240 (not 300).
    var upstream400 = TimelineDrag(origin:100,x:500,width:1000,duration:400,relative:false)!
    check(upstream400.time == 200,"675 absolute track starts at 200 seconds")
    upstream400.update(x:700,up:90,allowFine:true,snap:false,chapters:[])
    check(upstream400.fine && upstream400.time == 220,"675 fine entry anchors on the previous touch")
    upstream400.update(x:700,up:5,allowFine:true,snap:false,chapters:[])
    check(!upstream400.fine && upstream400.time == 220,"675 fine exit holds position while touch stays still")
    upstream400.update(x:750,up:5,allowFine:true,snap:false,chapters:[])
    check(!upstream400.fine && upstream400.time == 240,"675 post-fine movement continues relatively")

    // Disabled fine scrubbing only offers enablement after an intentional upward
    // release; retreating below the exit threshold or disallowing fine clears it.
    var offer = TimelineDrag(origin:20,x:200,width:1000,duration:100,relative:false)!
    offer.update(x:600,up:35,allowFine:false,snap:false,chapters:[])
    check(!offer.shouldOfferFineScrubbingOnRelease,"675 upward intent below enter threshold does not offer")
    offer.update(x:600,up:36,allowFine:false,snap:false,chapters:[])
    check(!offer.fine && offer.commit == 60 && offer.shouldOfferFineScrubbingOnRelease,
          "675 disabled fine keeps normal target and records upward intent")
    offer.update(x:600,up:20,allowFine:false,snap:false,chapters:[])
    check(offer.shouldOfferFineScrubbingOnRelease,"675 intent survives above exit threshold")
    offer.update(x:600,up:12,allowFine:false,snap:false,chapters:[])
    check(!offer.shouldOfferFineScrubbingOnRelease,"675 retreat to exit threshold clears offer")
    offer.update(x:600,up:50,allowFine:false,snap:false,chapters:[])
    check(offer.shouldOfferFineScrubbingOnRelease,"675 fresh upward intent is observed again")
    offer.update(x:600,up:50,allowFine:false,snap:true,chapters:[])
    offer.update(x:600,up:0,allowFine:true,snap:false,chapters:[])
    check(!offer.shouldOfferFineScrubbingOnRelease,"675 disallowed fine clears offer")

    var originOffer = TimelineDrag(origin:50,x:250,width:1000,duration:100,relative:true)!
    originOffer.update(x:450,up:40,allowFine:false,snap:true,chapters:[])
    check(originOffer.shouldOfferFineScrubbingOnRelease,"675 upward attempt can offer before origin cancel")
    originOffer.update(x:255,up:40,allowFine:false,snap:true,chapters:[])
    check(originOffer.cancelled && originOffer.commit == nil && !originOffer.shouldOfferFineScrubbingOnRelease,
          "675 returning to origin cancels both seek and enable offer")

    // Guide and preview hints: one process-wide 1.5 second guide; snap/cancel
    // feedback remains available after the guide expires.
    FineScrubGuide.resetForTesting()
    check(FineScrubGuide.duration == 1.5 && FineScrubGuide.claim() && !FineScrubGuide.claim(),
          "675 first fine guide is claimed once per process")
    FineScrubGuide.resetForTesting()
    FineScrubGuide.markShown()
    check(!FineScrubGuide.claim(),"675 confirming the enable offer suppresses the first guide")
    FineScrubGuide.resetForTesting()
    var hintDrag = TimelineDrag(origin:100,x:500,width:1000,duration:400,relative:false)!
    check(hintDrag.hint(allowFine:true,showGuide:true) == "上滑进入精准时间轴" &&
          hintDrag.hint(allowFine:true,showGuide:false) == nil,
          "675 absolute fine hint disappears after first guide expires")
    hintDrag.update(x:500,up:90,allowFine:true,snap:true,chapters:[])
    check(hintDrag.hint(allowFine:true,showGuide:false) == "精准时间轴",
          "675 active fine feedback stays visible after guide")
    hintDrag.update(x:500,up:0,allowFine:true,snap:true,chapters:[Chapter(start:200,end:210,seek:200,text:"锚点",image:"")])
    check(hintDrag.hint(allowFine:true,showGuide:false)?.hasPrefix("吸附 · ") == true,
          "675 snap feedback stays visible after guide")
    let relativeHint = TimelineDrag(origin:10,x:100,width:1000,duration:100,relative:true)!
    check(relativeHint.hint(allowFine:true,showGuide:false) == nil &&
          relativeHint.hint(allowFine:true,showGuide:true) == "相对拖动 · 上滑精准",
          "675 relative fine hint follows guide visibility")
    check(TimelineDrag(origin:10,x:100,width:1000,duration:100,relative:false)!.hint(allowFine:false) == nil,
          "675 disabled fine does not show a fine hint")
}
checkPlayerDrag()

private func checkHeat() {
    let data = Wire(["step_sec":3,"events":["default":[0,8853,8011,0]]] as [String:Any])
    let heat = ProgressHeat(data:data,duration:12)
    check(heat?.step == 3 && heat?.points.map(\.position) == [0,3,6,9],"read upstream PBP response")
    check(heat?.points.map(\.hot) == [false,true,true,false],"high heat marks")
    check(ProgressHeat(data:Wire(["data":data.valueMap ?? [:]]),duration:12)?.points == heat?.points,"nested data accepted")
    check(ProgressHeat(step:0,values:[1],duration:2) == nil &&
          ProgressHeat(step:3,values:[0,-1],duration:2) == nil &&
          ProgressHeat(step:2,values:[1,Double.infinity],duration:2) == nil,"no invalid or fabricated heat")
    var bins = DanmakuDensity(duration:600)!
    for second in [0.0,1.999,2,5,599,600,-1,700,Double.nan] { bins.add(second) }
    check(bins.step == 2 && bins.counts.count == 300 && bins.counts.reduce(0,+) == 5,"adaptive bucket bounds")
    check(Array(bins.counts.prefix(4)) == [2,1,1,0] && bins.counts.last == 1,"grouped danmaku")
    check(bins.heat?.points[1].intensity == 0.5 && bins.heat?.points.first?.intensity == 1,"normalize heat by maximum")
    check(DanmakuDensity(duration:10800)?.counts.count == 1080 && DanmakuDensity(duration:0) == nil,"long videos and invalid duration")
    let chapters = [Chapter(start:21,end:50,seek:21,text:"重点",image:"")]
    let samples = ProgressHeat(step:10,values:[0,2,9,3,10,1,7,1,9,2],duration:100)!
    check(samples.peaks(duration:100,chapters:chapters) == [40,80],"peaks skip near chapters and values under 72 percent")
    let packed = ProgressHeat(step:1,values:[0,1,0,1,0,1,0,1,0],duration:100)!
    check(packed.peaks(duration:100,chapters:[]) == [1,7],"minimum peak spacing")
    check(samples.trace(width:3,duration:100).count <= 4 &&
          samples.trace(width:3,duration:100).contains(where:{ $0.intensity == 1 }),"downsampling keeps highest peak")
    check(NextHighlight.after(10,duration:100,peaks:[40],chapters:chapters)?.time == 40,"ahead peak wins over closer chapter")
    check(NextHighlight.after(10,duration:100,peaks:[12,99],chapters:chapters)?.time == 21,"chapter fallback skips too close and ending peaks")
    check(NextHighlight.after(20,duration:300,peaks:[141],chapters:chapters) == nil &&
          NextHighlight.after(1,duration:15,peaks:[10],chapters:[]) == nil,"do not suggest distant targets or very short videos")
    var drag = TimelineDrag(origin:10,x:20,width:100,duration:100,relative:false)!
    drag.update(x:40.9,up:0,allowFine:true,snap:true,chapters:chapters,peaks:[40])
    check(drag.time == 40 && drag.chapter == "高能时刻","timeline peak snap")
    drag.update(x:40.9,up:40,allowFine:true,snap:true,chapters:chapters,peaks:[40])
    drag.update(x:41.9,up:40,allowFine:true,snap:true,chapters:chapters,peaks:[40])
    check(abs(drag.time-40.6) < 0.001 && drag.chapter == nil,"fine scrubbing ignores peaks")
}
checkHeat()
let surfaceSettings = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerControlsTimeout":7,"playerCollapseMode":9,"phoneExpansion":2,"playerHeat":true,"playerSnap":false,"localCommentBlockRules":"hidden"}}}"#.utf8))
check(surfaceSettings["phoneExpansion"] as? Int == 2 && surfaceSettings["playerHeat"] as? Bool == true &&
      surfaceSettings["playerSnap"] as? Bool == false,"new player preferences")
check(surfaceSettings["playerControlsTimeout"] == nil && surfaceSettings["playerCollapseMode"] == nil &&
      surfaceSettings["localCommentBlockRules"] == nil,"ignore invalid player options and private comment rules")

// PlaylistManagerShufflePolicyTest and PlaylistMemoryCheckpointTest.
private func checkVideoQueueRecovery() throws {
    let a1 = Media(Wire(["bvid":"BV0000000010","cid":101,"title":"第一段"]))!
    let a2 = Media(Wire(["bvid":"BV0000000010","cid":102,"title":"第二段"]))!
    let b = Media(Wire(["bvid":"BV0000000011","cid":201,"title":"视频 B"]))!
    let c = Media(Wire(["bvid":"BV0000000012","cid":301,"title":"视频 C"]))!
    let d = Media(Wire(["bvid":"BV0000000013","cid":401,"title":"视频 D"]))!
    var q = VideoUpNext()
    check(q.current == nil && q.previous == nil && q.items.isEmpty,"empty queue has no active item")
    check(q.put(a2,first:false,current:a1) && q.current == a1 && q.items == [a2],"same BV distinct CID can queue")
    check(!q.put(a2,first:false,current:a1) && !q.put(a1,first:true,current:a1),"same identity cannot duplicate")
    check(q.put(b,first:false,current:a1) && q.put(c,first:false,current:a1),"append two other videos")
    check(q.queued(after:a1,mode:.ordered) == a2 && q.queued(after:d,mode:.ordered) == nil,"opening unrelated detail does not autoplay saved queue")
    check(q.confirm(a2) && q.current == a2 && q.previous == a1,"switch selection by cid")
    q.setShuffle(true)
    let old = q.revision
    check(q.put(a1,first:true,current:a2) && q.lineup == [a2,a1,b,c],"move earlier part after current")
    check(old != q.revision,"queue edits invalidate earlier requests")
    q.move(2,to:0)
    check(q.lineup == [a2,c,a1,b] && q.selected == a2.key && q.designated == a1.key,"move unrelated item keeps current and next")
    q.remove(c)
    q.remove(a2)
    check(q.lineup == [a2,a1,b] && q.queued(after:a2,mode:.automatic) == a1,"removing another item preserves override and refuses current")
    let persisted = try JSONEncoder().encode(q.snapshot)
    let snapshot = try JSONDecoder().decode(PlaylistSnapshot.self,from:persisted)
    var restored = VideoUpNext(stored:snapshot)
    check(restored.snapshot == q.snapshot && restored.revision != q.revision,"checkpoint restores queue order and allocates a new session")
    check(restored.confirm(a1) && restored.designated == nil && restored.previous == a2,"first rendered frame consumes override once")
    check(restored.confirm(a2,goingBack:true) && restored.queued(after:a2,mode:.ordered) == a1,"go back and replay shuffle history")
    check(restored.confirm(a1) && restored.queued(after:a1,mode:.ordered) == b,"forward does not reset visited tracks")
    restored.clear()
    check(restored.current == a1 && restored.items.isEmpty && restored.previous == nil,"clear keeps only playing item")
    check(restored.put(c,first:false,current:b) && restored.lineup == [b,c],"do not revive old playback after clearing a queue")
    var legacy = snapshot
    legacy.traversal = nil
    legacy.savedTransport = PlaylistTransport(playlistMode:.shuffle,shuffleEnabled:false)
    legacy.currentIndex = 99
    legacy.nextOverrideIndex = 99
    let oldBytes = try JSONEncoder().encode(legacy)
    let oldCopy = VideoUpNext(stored:try JSONDecoder().decode(PlaylistSnapshot.self,from:oldBytes))
    check(oldCopy.shuffled && oldCopy.loop && oldCopy.current == b && oldCopy.designated == nil,"legacy shuffle migrates to repeat all and bounds the cursor")
    legacy.isExternal = true
    check(VideoUpNext(stored:legacy).lineup.isEmpty,"external lists cannot overwrite the video queue")
    var missingCID = c
    missingCID.cid = 0
    var awaiting = VideoUpNext()
    check(awaiting.put(missingCID,first:true,current:a1),"an unresolved recommendation can be queued")
    check(!awaiting.confirm(d) && awaiting.designated == missingCID.key,"unrelated completion cannot consume override")
    check(awaiting.confirm(c) && awaiting.current == c && awaiting.lineup.count == 2 && awaiting.designated == nil,"adopt resolved cid without duplication")
    var blocked = b
    blocked.episode = 321
    check(!awaiting.put(blocked,first:true,current:c),"episodes stay in the season playlist")
    blocked.episode = 0
    blocked.interactive = true
    check(!awaiting.put(blocked,first:false,current:c),"interactive branches stay in their own session")
    var invalid = snapshot
    invalid.items = [a1,a1,blocked,a2]
    invalid.currentIndex = 2
    invalid.nextOverrideIndex = 3
    let cleaned = VideoUpNext(stored:invalid)
    check(cleaned.lineup == [a1,a2] && cleaned.selected == a1.key && cleaned.designated == a2.key,"clean duplicate and invalid rows without shifting identity")
    var multipart = VideoUpNext()
    _ = multipart.put(b,first:true,current:a1)
    check(multipart.next(current:a1,related:[c],mode:.ordered,allowRelated:true,hasNextPart:true) == nil,
          "ordered playback finishes parts before the designated queue entry")
    check(multipart.next(current:a1,related:[c],mode:.loop,allowRelated:true,hasNextPart:false,inCollection:true) == nil,
          "collection playback never leaks into the local queue")
    check(!multipart.confirm(a2) && !multipart.confirm(a2,partOrigin:b.key) &&
          !multipart.confirm(d,partOrigin:a1.key),"unrelated videos and stale part changes cannot replace the active slot")
    check(multipart.confirm(a2,partOrigin:a1.key) && multipart.lineup == [a2,b] && multipart.current == a2 &&
          multipart.designated == b.key,"advance to unqueued part in place and keep the designated item")
    check(multipart.next(current:a2,related:[c],mode:.ordered,allowRelated:true,hasNextPart:false) == b,
          "after the last part the queue takes precedence over related videos")
    _ = multipart.put(a1,first:false,current:a2)
    check(multipart.confirm(a1,partOrigin:a2.key) && multipart.lineup == [a2,b,a1] && multipart.current == a1,
          "explicit part keeps its own slot")
    do {
        var season = VideoUpNext()
        _ = season.put(a1,first:true,current:b)
        _ = season.put(c,first:false,current:b)
        season.setShuffle(true)
        let before = season.revision
        check(!season.confirm(a2,obsolete:c) && !season.confirm(a2,obsolete:a2) && season.revision == before &&
              season.designated == a1.key,"C04 refuse unverified queue repair")
        check(season.confirm(a2,obsolete:a1) && season.lineup == [b,a2,c] && season.current == a2 &&
              season.designated == nil && season.previous == b,"C04 replace obsolete queue target after first frame")
        check(season.queued(after:a2,mode:.ordered) == c && !season.confirm(a2),
              "C04 shuffle resumes without replaying the repaired part")
        _ = season.put(d,first:true,current:a2)
        check(season.confirm(a1,obsolete:a2) && season.current == a1 && season.designated == d.key &&
              season.previous == b,"C04 repairing the current part preserves another override")
        let afterRepair = VideoUpNext(stored:season.snapshot)
        check(afterRepair.snapshot == season.snapshot && afterRepair.previous == b,
              "C04 queue repair persists without the obsolete key")
        var duplicate = VideoUpNext()
        _ = duplicate.put(a1,first:true,current:b)
        _ = duplicate.put(a2,first:false,current:b)
        check(duplicate.confirm(a2,obsolete:a1) && duplicate.lineup == [b,a2] && duplicate.current == a2 &&
              duplicate.designated == nil,"C04 collapse duplicate real and obsolete parts")
        var rewind = VideoUpNext()
        _ = rewind.put(b,first:false,current:a1)
        rewind.setShuffle(true)
        _ = rewind.confirm(b)
        check(rewind.confirm(a2,goingBack:true,obsolete:a1) && rewind.previous == nil &&
              rewind.queued(after:a2,mode:.ordered) == b,"C04 back repairs old shuffle identity and retains forward history")
    }
    var sequence = VideoUpNext()
    _ = sequence.put(b,first:false,current:a1)
    _ = sequence.confirm(b)
    check(sequence.queued(after:b,mode:.ordered) == nil && sequence.queued(after:b,mode:.loop) == a1,"sequential stops, loop wraps")
    sequence.setLoop(true)
    check(sequence.queued(after:b,mode:.ordered) == a1 && sequence.queued(after:b,mode:.stop) == nil &&
          sequence.queued(after:b,mode:.repeatOne) == nil,"repeat-one and stop still override queue loop")
    // Restart in the middle of a round and append a page. Keep receipts by
    // identity so reordering or inserting a new item never replays a visited CID.
    var random = VideoUpNext()
    let lease = random.revision
    random.appendPage([a1,a2,b,b,c],current:a1,revision:lease)
    check(random.lineup == [a1,a2,b,c],"page append skips current and duplicate items")
    random.appendPage([d],current:a1,revision:lease)
    check(random.lineup == [a1,a2,b,c],"late page cannot add to a new queue revision")
    random.setShuffle(true)
    var visited:Set<String> = [a1.key]
    for index in 0..<4 {
        guard let current = random.current,let candidate = random.queued(after:current,mode:.ordered) else {
            check(false,"shuffle unexpectedly stopped at \(index)")
            return
        }
        check(visited.insert(candidate.key).inserted && candidate == random.queued(after:current,mode:.ordered),"stable preview and no repeat in a round")
        check(random.confirm(candidate),"confirm new queue item")
        if index == 0 {
            random.move(0,to:2)
            check(random.put(d,first:false,current:candidate),"append late arrival to active queue")
            random = VideoUpNext(stored:try JSONDecoder().decode(PlaylistSnapshot.self,from:JSONEncoder().encode(random.snapshot)))
        }
    }
    check(visited == Set([a1.key,a2.key,b.key,c.key,d.key]),"random visits every part once after a restart")
    if let current = random.current {
        check(random.queued(after:current,mode:.ordered) == nil,"ordered shuffle stops after one pass")
        random.setLoop(true)
        let next = random.queued(after:current,mode:.ordered)
        check(next != nil && next != current,"repeat-all starts a fresh cycle away from the current part")
    }
}
try checkVideoQueueRecovery()

private func checkDrawer() {
    let initial = Media(Wire(["bvid":"BV0000000001","cid":1,"title":"开场"]))!
    let a = Media(Wire(["bvid":"BV0000000002","cid":2,"title":"中段"]))!
    let b = Media(Wire(["bvid":"BV0000000003","cid":3,"title":"结尾"]))!
    var queue = VideoUpNext()
    check(!queue.put(initial,first:true,current:initial),"skip current video")
    check(queue.put(a,first:false,current:initial) && queue.put(b,first:false,current:initial),"append upcoming")
    check(!queue.put(b,first:false,current:initial) && queue.items == [a,b],"do not duplicate queue")
    check(queue.put(b,first:true,current:initial) && queue.items == [b,a],"play next promotes an existing item")
    func pick(_ mode:CompletionChoice = .automatic,related:Bool = false,part:Bool = false) -> Media? {
        queue.next(current:initial,related:[initial,a],mode:mode,allowRelated:related,hasNextPart:part)
    }
    check(pick(related:true) == b && pick() == b,"explicit up next before related")
    check(pick(.stop) == nil && pick(.repeatOne) == nil && pick(part:true) == nil,"repeat, stop and remaining parts take priority")
    queue.move(0,to:1)
    queue.move(10,to:0)
    check(queue.items == [a,b] && pick() == b,"reorder keeps the user-designated next item")
    queue.remove(b)
    check(pick() == a,"removing the override restores queue order")
    queue.remove(a)
    check(pick() == nil && pick(related:true) == a,"related videos require opt-in and skip current")
    check(VideoUpNext.seconds(position:25,duration:29,style:2) == nil &&
          VideoUpNext.seconds(position:22,duration:30,style:2) == 8,"short clips do not show the countdown")
    check(VideoUpNext.seconds(position:24.85,duration:30,style:1) == nil &&
          VideoUpNext.seconds(position:25,duration:30,style:1) == 5,"top hint five second window")
    check(VideoUpNext.seconds(position:28.4,duration:30,style:2) == 2 &&
          VideoUpNext.seconds(position:30,duration:30,style:2) == nil &&
          VideoUpNext.seconds(position:26,duration:30,style:0) == nil,"round up, end, and disabled mode")
}
checkDrawer()


// PlayerKeyboardPolicyTest, CustomShortcutPolicyTest and FullscreenKeyboardPolicy.
do {
    var keys = PlayerKeyMap()
    func mapping(_ expanded:Bool = false,_ locked:Bool = false,_ active:Bool = true) -> [PlayerKey:PlayerKeyAction] {
        keys.bindings(enabled:active,locked:locked,expanded:expanded,custom:true,exit:active)
    }
    let table = mapping()
    let full = mapping(true)
    check(mapping(true,true) == [PlayerKey("l"):.slot(.lock)],"only L unlocks a locked player")
    check(mapping(false,false,false).isEmpty && mapping(true,true,false).isEmpty,"inactive inputs have no shortcuts")
    check(table[PlayerKey("esc")] == nil && full[PlayerKey("esc")] == .exit,"escape belongs to an expanded player")
    check(table[PlayerKey("k")] == .slot(.play) && table[PlayerKey("enter")] == .slot(.fullscreen),"default aliases")
    check(table[PlayerKey("j")] == .step(-10) && table[PlayerKey("right")] == .step(5),"short and long defaults")
    check(full[PlayerKey("left",shift:true)] == .step(-10) && full[PlayerKey("right",shift:true)] == .step(10),"long steps")
    check(full[PlayerKey("1",shift:true)] == .rate(1) && full[PlayerKey("2",shift:true)] == .rate(2),"speed keys")
    check(PlayerKeyAction.step(-10).destination(clock:2,duration:10) == 0 &&
          PlayerKeyAction.step(10).destination(clock:4,duration:10) == 10,"seek limits")
    check(PlayerKeyAction.digit(2).destination(clock:0,duration:.nan) == nil &&
          PlayerKeyAction.step(10).destination(clock:5,duration:0) == nil,"wait for duration")
    for digit in 0...9 {
        let time = table[PlayerKey(String(digit))]?.destination(clock:10,duration:300) ?? -1
        check(abs(time-Double(digit*30)) < 0.001,"number seeks to a fraction of the entire video")
    }
    for slot in PlayerShortcut.allCases {
        check(mapping(slot == .lock)[PlayerKey(slot.defaultKey)] == .slot(slot),"default player binding \(slot)")
    }
    keys.bind(PlayerKey("f"),to:.play)
    check(keys[.fullscreen] == PlayerKey("space") && keys[.play] == PlayerKey("f"),"conflict swaps both reachable controls")
    check(mapping()[PlayerKey("k")] == nil && mapping()[PlayerKey("enter")] == nil,"customized shortcuts disable aliases")
    var alternate = PlayerKeyMap()
    alternate.bind(PlayerKey("p"),to:.mute)
    alternate.bind(PlayerKey("p"),to:.play)
    check(alternate[.mute] == PlayerKey("m") && alternate[.play] == PlayerKey("p"),"release an occupied custom shortcut to its default")
    alternate.bind(PlayerKey("m"),to:.fullscreen)
    alternate.bind(PlayerKey("f"),to:.next)
    check(alternate[.mute] == PlayerKey("]") && PlayerKeyMap(alternate.encoded) == alternate,
          "keep all actions accessible when the original key is already used elsewhere")
    for invalid in ["[]","{}","null","false"] {
        let record = #"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"keyboardControls":true,"playerKeyboardOverrides":\#(invalid)}}}"#
        let imported = try ConfigProfile.inspect(Data(record.utf8))
        check(imported[PlayerKeyMap.preference] == nil,"ignore a malformed preference without resetting shortcuts")
    }
    let reset = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerKeyboardOverrides":""}}}"#.utf8))
    check(reset[PlayerKeyMap.preference] as? String == "","explicitly reset shortcuts")
    keys.bind(PlayerKey("p",shift:true),to:.lock)
    check(mapping(true,true) == [PlayerKey("p",shift:true):.slot(.lock)],"custom unlock binding")
    check(PlayerKeyMap(keys.encoded) == keys,"keyboard preferences survive relaunch")
    keys.bind(PlayerKey("esc"),to:.mute)
    check(keys[.mute] == PlayerKey("m"),"never assign escape")
    keys.bind(PlayerKey("1"),to:.mute)
    check(mapping()[PlayerKey("1")] == .slot(.mute),"custom slot overrides a numeric shortcut")
    for raw in [#"{"play":{"name":"m","shift":false}}"#,#"{"play":{"name":"esc","shift":false}}"#,
                #"{"bad":{"name":"a","shift":true}}"#,"false","[]",String(repeating:"0",count:4200)] {
        check(PlayerKeyMap(raw) == nil,"reject conflicting, reserved or malformed shortcut mappings")
    }
}

// PlayerErrorRecoveryPolicy / PlaybackStallRecoveryPolicy. Keep the last
// selected URL through one local recovery. Only the URL branch consumes URLs.
do {
    let op = PlayerTimeoutRecovery.localSeek
    let other = NSError(domain:NSURLErrorDomain,code:NSURLErrorTimedOut)
    let challenge = NSError(domain:NSURLErrorDomain,code:NSURLErrorUserAuthenticationRequired)
    let wrapped = NSError(domain:NSURLErrorDomain,code:NSURLErrorNetworkConnectionLost,userInfo:[NSUnderlyingErrorKey:challenge])
    let nested = NSError(domain:op.domain,code:op.code,userInfo:[NSUnderlyingErrorKey:wrapped])
    let cancelled = NSError(domain:NSURLErrorDomain,code:NSURLErrorUserCancelledAuthentication)
    let sample = Media(Wire(["bvid":"BV0000000001","cid":1,"title":"sample"]))!
    check(CompatiblePlayback.allowed(sample,code:0,offline:false),"valid control for denied playback")
    for (status,issue,expected) in [(503,nested,challenge.code),(0,wrapped,challenge.code),(0,cancelled,cancelled.code),
                                    (401,other,401),(412,op,412),(429,challenge,429),(451,wrapped,451)] {
        let resolved = SourceRecovery.resolve(status:status,error:issue)
        check(resolved.fault == .denied && resolved.code == expected,"denial precedes fallback with original code")
        check(!CompatiblePlayback.allowed(sample,code:resolved.code,offline:false),"no MP4 fallback on denial")
        var actions = SourceRecovery()
        check(actions.next(resolved.fault,quality:80,choices:[16],audioOnly:false) == .stop,"refusal ends automatic requests")
        var media = PlayerTimeoutRecovery()
        check(!media.consume(issue,status:status) && media.retries == 0,"denial does not consume a local retry")
    }
    var media = PlayerTimeoutRecovery()
    check(!media.consume(other) && media.consume(op) && !media.consume(other) && !media.consume(op),
          "a network retry cannot reset the same media's local timeout allowance")
    let first = UUID(),second = UUID()
    var local = LocalSeekDeadline()
    let limit = Double(Pai.stallTimeoutMS)/1000
    func observe(_ ticket:UUID?,_ now:Double,_ eligible:Bool = true) -> Bool {
        local.expired(ticket:ticket,now:now,eligible:eligible)
    }
    check(!observe(first,0) && !observe(first,limit+1),"a suspended app must not accrue timeout")
    check(!observe(first,1) && !observe(first,1.5,false) && !observe(nil,2),"clock rollback, network and completion reset seek deadline")
    let count = Int(limit*2)
    check((0..<count).allSatisfy { !observe(first,Double($0)/2) },"wait the entire local deadline")
    check((0..<count).allSatisfy { !observe(second,limit+Double($0)/2) },"the new seek owns its own deadline")
    check(observe(second,limit*2) && !observe(second,limit*2+0.1),"single uninterrupted seek timeout")
}

// 677 continuation · A/B policy regressions. Constructed values only.
do {
    let unknownAV = NSError(domain: AVFoundationErrorDomain, code: -11800)
    let localAV = NSError(domain: "BiliPaiPlayerTimeout", code: 1)
    let localText = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [NSLocalizedDescriptionKey: "Detaching surface timed out."])
    let urlTimeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
    let wrappedURL = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: urlTimeout])
    check(PlayerTimeoutRecovery.isLocalTimeout(localAV) && PlayerTimeoutRecovery.isLocalTimeout(localText), "local AV timeout is distinct")
    check(!PlayerTimeoutRecovery.isLocalTimeout(urlTimeout) && !PlayerTimeoutRecovery.isLocalTimeout(wrappedURL), "URL timeouts stay on the network path")
    check(!PlayerTimeoutRecovery.isLocalTimeout(unknownAV), "generic AVFoundation error must not override decoder or network recovery")
    for status in [401,412,429,451] {
        check(!PlayerTimeoutRecovery.isLocalTimeout(localText,status:status) &&
              SourceRecovery.classify(status:status,error:localText) == .denied, "HTTP refusal wins over explicit player timeout")
    }
    let wrappedLocal = NSError(domain:"BiliPaiPlayerTimeout",code:1,userInfo:[NSUnderlyingErrorKey:urlTimeout])
    check(!PlayerTimeoutRecovery.isLocalTimeout(wrappedLocal), "nested URL error wins over explicit player timeout")
    var timeoutRecovery = PlayerTimeoutRecovery()
    check(timeoutRecovery.consume(localAV) && !timeoutRecovery.consume(localAV), "local timeout retries at most once")
    timeoutRecovery.reset()
    check(timeoutRecovery.consume(localAV), "manual reset starts a new media budget")
    var trackGate = TrackSwitchGate<Int>()
    trackGate.begin(from: 80, to: 64, position: 12.5, autoplay: true)
    trackGate.begin(from: 64, to: 32, position: 13, autoplay: false)
    check(!trackGate.commit(ifReady: true, current: 64), "stale track cannot commit a newer switch")
    let rolled = trackGate.rollback(for: 32)
    check(rolled?.previous == 80 && rolled?.position == 13 && rolled?.autoplay == false && trackGate.pending == nil, "rapid second switch rolls back to the original playable track")
    trackGate.begin(from: 80, to: 64, position: 20, autoplay: true)
    check(!trackGate.commit(ifReady: false, current: 64) && trackGate.pending != nil && trackGate.commit(ifReady: true, current: 64), "commit only after the target is ready")
    check(PlaybackRemoteIntent.playIsNoop(requested: true, playing: true, buffering: false, interruption: false) && !PlaybackRemoteIntent.playIsNoop(requested: false, playing: false, buffering: true, interruption: true), "duplicate remote play is idempotent")
    check(PlaybackRemoteIntent.pauseIsNoop(requested: false, playing: false, buffering: false) && !PlaybackRemoteIntent.pauseIsNoop(requested: true, playing: true, buffering: false), "duplicate remote pause is idempotent")
    check(PlaybackHandoff.onDetailDisappear(fullScreen: false, pictureInPicture: true, handedOff: false) == .keep && PlaybackHandoff.onDetailDisappear(fullScreen: false, pictureInPicture: false, handedOff: false) == .stop, "PiP handoff retains the player; a real exit stops it")
    // VideoDetailEntryWorkHandoffTest, VideoDetailEntryLoadPolicyTest.
    do {
        var gate = DetailEntryWork(stagger:true)
        func tick(_ body:Bool? = true,_ player:Bool? = true,_ visible:Bool = true) -> DetailEntryWork.Phase? {
            gate.frame(visible:visible,bodyPlaced:body,playerPlaced:player)
        }
        check(gate.playbackReady(reusing:true,settled:false) && !gate.playbackReady(reusing:false,settled:true),
              "mini restoration can keep its live player, a fresh entry still waits")
        check(tick(false) == nil && tick(false) == nil && gate.phase == .content,
              "display callbacks cannot bypass absent phone body placement")
        check(tick(true,true,false) == nil && gate.phase == .content,"leaving before layout never starts media")
        check(tick() == .playback && gate.playbackReady(reusing:false,settled:true) &&
              !gate.playbackReady(reusing:false,settled:false),"one settled body frame opens playback only on the visible entry")
        check(tick(true,false) == nil && tick(true,false) == nil && !gate.commentsReady,
              "comments wait for player placement, not decoded video")
        check(tick() == nil && tick(true,true,false) == nil && !gate.commentsReady,
              "leaving after playback cancels the pending comment frame")
        check(tick() == nil && tick() == .comments && gate.commentsReady && !gate.relatedReady,
              "resuming starts at the last completed phase without replaying playback")
        check(tick() == nil && tick(true,true,false) == nil && !gate.relatedReady,
              "leaving after comment release cancels the pending recommendation frame")
        check(tick() == nil && tick() == .related && gate.relatedReady,
              "related publication is two frames after comments even if playback buffers")
        gate.suspend()
        check(tick() == nil && gate.relatedReady,"returning or switching parts does not replay entry work")
        gate = DetailEntryWork(stagger:true)
        let wide = (1...6).map { _ in tick(nil,nil) }
        check(wide == [nil,.playback,nil,.comments,nil,.related],"without layout signals use two frames per release")
        gate = DetailEntryWork(stagger:false)
        check(gate.relatedReady && tick() == nil,"unstaggered routes never install the entry frame loop")
        check(DetailEntryWork.fadeMS(automatic:true,reduced:false,failed:false) == 150 &&
              DetailEntryWork.fadeMS(automatic:true,reduced:true,failed:false) == 100 &&
              DetailEntryWork.fadeMS(automatic:false,reduced:false,failed:false) == 0 &&
              DetailEntryWork.fadeMS(automatic:true,reduced:false,failed:true) == 0,
              "automatic, reduced, manual and failed cover handoffs use independent reveal rules")
    }
    var handoffWatch = SurfaceWatch()
    let monitorA = NSObject(),monitorB = NSObject()
    let a = SurfaceWatch.Output(monitorA,monitorA)
    let b = SurfaceWatch.Output(monitorA,monitorB)
    handoffWatch.bind(a)
    check(handoffWatch.check(now: 0, visible: true, starting: true, hasFrame: false, inline: true, token: a) == .wait, "current surface identity starts a watch")
    check(handoffWatch.check(now: 5, visible: true, starting: true, hasFrame: false, inline: true, token: b) == .wait && handoffWatch.check(now: 1.2, visible: true, starting: true, hasFrame: false, inline: true, token: a) == .rebind, "stale callback neither rebinds nor resets the current watch")
    check(FreeDragReturn.shouldCommit(dx:40,dy:0,velocityX:900,velocityY:0,width:390,height:844,density:1), "short outward fling in SwiftUI points")
    check(!FreeDragReturn.shouldCommit(dx:93,dy:0,velocityX:0,velocityY:0,width:390,height:844,density:1) &&
           FreeDragReturn.shouldCommit(dx:94,dy:0,velocityX:0,velocityY:0,width:390,height:844,density:1), "24 percent short side in points")
    check(FreeDragReturn.shouldCommit(dx: 40, dy: 50, velocityX: 0, velocityY: 0, width: 1080, height: 2400, density: 3) == false, "small slow free drag cancels")
    check(FreeDragReturn.shouldCommit(dx: 220, dy: -260, velocityX: 0, velocityY: 0, width: 1080, height: 2400, density: 3), "far free drag commits")
    check(FreeDragReturn.shouldCommit(dx: 110, dy: 40, velocityX: 2800, velocityY: 500, width: 1080, height: 2400, density: 3), "outward flick commits")
    check(!FreeDragReturn.shouldCommit(dx: 320, dy: 0, velocityX: -2600, velocityY: 0, width: 1080, height: 2400, density: 3), "inward fling cancels")
    check(FreeDragReturn.claim(enabled: false, downY: 500, playerBottom: 400, totalDx: 80, totalDy: 80, touchSlop: 10, childConsumed: false, allowHorizontalSwipe: true, allowPullDown: true, postScrollUnconsumedX: 0, postScrollUnconsumedY: 0, density: 3) == .yield, "default-off free drag yields")
    check(FreeDragReturn.claim(enabled: true, downY: 300, playerBottom: 400, totalDx: 80, totalDy: 80, touchSlop: 10, childConsumed: false, allowHorizontalSwipe: true, allowPullDown: true, postScrollUnconsumedX: 0, postScrollUnconsumedY: 0, density: 3) == .yield, "player region keeps its own gestures")
    check(FreeDragReturn.claim(enabled: true, downY: 500, playerBottom: 400, totalDx: 0, totalDy: -30, touchSlop: 10, childConsumed: false, allowHorizontalSwipe: true, allowPullDown: true, postScrollUnconsumedX: 0, postScrollUnconsumedY: 0, density: 3) == .yield, "upward scroll is never claimed")
    check(FreeDragReturn.claim(enabled: true, downY: 500, playerBottom: 400, totalDx: 80, totalDy: 10, touchSlop: 10, childConsumed: true, allowHorizontalSwipe: true, allowPullDown: true, postScrollUnconsumedX: 24, postScrollUnconsumedY: 0, density: 3) == .claim, "boundary overscroll claims a horizontal return")
    check(PlayerZoomInput.allowsPinch(ready: true, audioOnly: false, live: false, pictureInPicture: false, hasError: false) && !PlayerZoomInput.allowsPinch(ready: true, audioOnly: true, live: false, pictureInPicture: false, hasError: false), "pinch only on video output")
    check(!PlayerZoomInput.allowsPan(scale: 1, pinching: false, controlsVisible: false, chapterPosition: 1, startX: 50, startY: 100, width: 400, height: 300), "1x pan stays disabled")
    check(PlayerZoomInput.allowsPan(scale: 2, pinching: false, controlsVisible: true, chapterPosition: 2, startX: 200, startY: 160, width: 400, height: 300) && !PlayerZoomInput.allowsPan(scale: 2, pinching: false, controlsVisible: true, chapterPosition: 2, startX: 200, startY: 40, width: 400, height: 300), "zoom pan avoids the visible top timeline")
    var collapse = InlineCollapseState(offsetPx: -100)
    collapse.reconcileLayout(collapseEnabled: true, collapseRangePx: 200, widthPx: 360, heightPx: 800)
    collapse.reconcileLayout(collapseEnabled: true, collapseRangePx: 0, widthPx: 800, heightPx: 360)
    collapse.reconcileLayout(collapseEnabled: true, collapseRangePx: 320, widthPx: 800, heightPx: 900)
    check(abs(collapse.offsetPx + 160) < 0.001 && !collapse.restoreRequested, "transient zero range keeps collapse fraction")
    collapse.reconcileLayout(collapseEnabled: true, collapseRangePx: 120, widthPx: 800, heightPx: 900)
    check(abs(collapse.offsetPx + 120) < 0.001 && collapse.layoutReconciled, "shrinking range clamps without expanding")
    var tabCollapse = InlineCollapseState(offsetPx: -120)
    tabCollapse.reconcileLayout(collapseEnabled: true, collapseRangePx: 300)
    let pre = InlineCollapseState.preScroll(currentOffsetPx: tabCollapse.offsetPx, deltaPx: -30, minOffsetPx: -300, enabled: true, fullscreen: false)
    check(tabCollapse.consume(pre) == -30 && tabCollapse.offsetPx == -150, "tab switch keeps shared partial collapse")
    var offCollapse = InlineCollapseState(offsetPx: -120)
    offCollapse.reconcileLayout(collapseEnabled: false, collapseRangePx: 300)
    check(offCollapse.offsetPx == 0 && offCollapse.restoreRequested, "disabled collapse requests animated restore")
    let tablet1280 = TabletVideoLayoutPolicy.resolve(widthDp: 1280)
    let tablet1920 = TabletVideoLayoutPolicy.resolve(widthDp: 1920)
    let compact = TabletVideoLayoutPolicy.resolve(widthDp: 844, heightDp: 390)
    check(tablet1280.primaryRatio == 0.72 && tablet1280.playerMaxWidthDp == 1080 && tablet1280.infoMaxWidthDp == 1000, "1280 tablet split policy")
    check(tablet1920.primaryRatio == 0.66 && tablet1920.playerMaxWidthDp == 1240 && tablet1920.infoMaxWidthDp == 1160, "ultrawide tablet split policy")
    check(compact.primaryRatio == 0.56 && !compact.useTabletopLayout, "compact landscape phone balances panes")
    let compactPlayer = TabletVideoLayoutPolicy.theaterPlayerSize(availableWidthDp: 844 * 0.56, screenHeightDp: 390, theater: false, tabletop: false, maxWidthDp: compact.playerMaxWidthDp)
    check(compactPlayer.height <= 390 * 0.68 + 0.5, "compact landscape caps player height")
    check(TabletVideoLayoutPolicy.shouldDockTabletopControls(tabletop: true, lowerHeightDp: 360, companionPane: false) && !TabletVideoLayoutPolicy.shouldDockTabletopControls(tabletop: true, lowerHeightDp: 200, companionPane: false), "tabletop docking leaves room for details")
    check(VideoStatusBarBackdrop.shouldRenderBlur(hasFrame: true, hasCover: false, collapseProgress: 0.2, reduceTransparency: false, increasedContrast: false) && !VideoStatusBarBackdrop.shouldRenderBlur(hasFrame: true, hasCover: false, collapseProgress: 1, reduceTransparency: false, increasedContrast: false), "top backdrop follows live frame and collapse")
    check(!VideoStatusBarBackdrop.shouldRenderBlur(hasFrame: true, hasCover: false, collapseProgress: 0.2, reduceTransparency: true, increasedContrast: false) && VideoStatusBarBackdrop.fallbackOpacity(reduceTransparency: true, increasedContrast: false) == 1, "reduce transparency falls back to opaque readable backdrop")
}

// BiliPai 680 · detail tags follow the selected part and active account.
do {
    let source = Media(Wire(["bvid":"BV0000000001","aid":88,"cid":33]))!
    let scope = HistoryScope(primary:8)
    let tagRequest = DetailTagRequest(source,scope:scope,online:true)!
    check(Endpoint.getVideoTags.url == "https://api.bilibili.com/x/web-interface/view/detail/tag" &&
          tagRequest.fields == ["bvid":source.bv,"cid":"33"],"680 request tags for the current CID")
    var first = source
    first.cid = 0
    check(DetailTagRequest(first,scope:scope,online:true)?.fields == ["bvid":source.bv] &&
          DetailTagRequest(source,scope:scope,online:false) == nil,"no spurious CID and no offline request")
    let tags = DetailTag.parse([Wire(["tag_name":" 音乐 "]),Wire(["tag_name":"音乐"]),
        Wire(["tag_type":"bgm","tag_name":"音乐","music_id":"77"]),
        Wire(["tag_type":"bgm","tag_name":"无法打开","jump_url":"https://example.invalid/song"]),
        Wire(["tag_name":" "]),Wire(["tag_name":"视频"])])
    check(tags.map(\.title) == ["音乐","音乐","视频"] && tags[1].track["music_id"].text == "77","keep song identity apart from the same named topic")
    check(DetailTag.visible(tags,loaded:tagRequest,current:tagRequest,showBGM:false).map(\.title) == ["音乐","视频"], "680 hide soundtrack unless enabled")
    check(DetailTag.visible(tags,loaded:tagRequest,current:tagRequest,showBGM:true) == tags,"680 opt in to soundtrack chip")
    first.cid = 34
    check(DetailTag.visible(tags,loaded:tagRequest,current:DetailTagRequest(first,scope:scope,online:true),showBGM:true).isEmpty &&
          DetailTag.visible(tags,loaded:tagRequest,current:DetailTagRequest(source,scope:HistoryScope(primary:8),online:true),showBGM:true).isEmpty,
          "680 ignore previous part and previous session responses")
}

do {
    var gate = BulletDurationGate()
    check(BulletDurationGate.hint(player:61,metadata:40) == 61 && BulletDurationGate.hint(player:.nan,metadata:40) == 40 &&
          BulletDurationGate.hint(player:0,metadata:-1) == 0, "680 positive player duration wins over metadata")
    check(gate.deferFirstWindow(cid:1,enabled:true,cached:false,hint:0,now:20) &&
          gate.deferFirstWindow(cid:1,enabled:true,cached:false,hint:0,now:20.599) &&
          !gate.deferFirstWindow(cid:1,enabled:true,cached:false,hint:0,now:20.6) && !gate.waiting,"unknown duration waits up to 600 ms")
    check(!gate.deferFirstWindow(cid:0,enabled:true,cached:false,hint:0,now:21) &&
          !gate.deferFirstWindow(cid:1,enabled:false,cached:false,hint:0,now:21) &&
          !gate.deferFirstWindow(cid:1,enabled:true,cached:true,hint:0,now:21), "no duration delay for invalid, disabled, and cached sources")
    check(gate.deferFirstWindow(cid:1,enabled:true,cached:false,hint:0,now:24) &&
          !gate.deferFirstWindow(cid:1,enabled:true,cached:false,hint:102,now:24.1) && !gate.waiting, "known duration immediately releases first window")
}

do {
    let initial = FreeDragReturn.Pose()
    func pose(_ dx:Double,_ dy:Double) -> FreeDragReturn.Pose {
        FreeDragReturn.follow(dx:dx,dy:dy,touchX:50,touchY:648,width:390,height:844,grab:initial)
    }
    check(pose(0,0) == initial && pose(.nan,18) == initial, "680 drag begins with exact size")
    let a = pose(60,80),b = pose(-60,80)
    check(a.scale == b.scale && a.tilt > 0 && abs(a.tilt + b.tilt) < 0.00001, "680 mirrored tilt and equal scale for equal distance")
    let angle = a.tilt * Double.pi / 180
    let x = a.x + a.scale * (-145 * cos(angle) - 226 * sin(angle))
    let y = a.y + a.scale * (-145 * sin(angle) + 226 * cos(angle))
    check(abs(x - (-145 + 60)) < 0.0001 && abs(y - (226 + 80)) < 0.0001, "680 off-center finger stays attached")
    // Upstream 681 replaces 680's exponential scale with a fixed floor.
    let frames = (0...100).map { pose(0,Double($0)*10) }
    check(zip(frames,frames.dropFirst()).allSatisfy { $0.0.scale >= $0.1.scale },"681 drag scale never increases while moving away")
    check(abs(pose(312,0).scale - 0.60) < 0.0001 && pose(1200,0).scale == pose(312,0).scale,
          "681 stop resizing after reaching sixty percent")
    check(abs(pose(0,1000).y - pose(0,900).y - 100) < 0.001,"681 still follows finger past the scaling endpoint")
    let curve = (0...100).map { FreeDragReturn.returnFraction(Double($0)/100) }
    check(curve.first == 0 && curve.last == 1 && zip(curve,curve.dropFirst()).allSatisfy { $0.0 <= $0.1 },"681 bounded open fraction")
    check(FreeDragReturn.releaseVelocity(.nan) == 0 && FreeDragReturn.releaseVelocity(-6200) == -4800 &&
          FreeDragReturn.releaseVelocity(0) == 0,"681 zero is a measured release and extreme velocities are bounded")
    var drag = FreeDragReturn.Motion()
    drag.begin(now:10,dx:0,dy:0)
    drag.follow(dx:60,dy:80,touchX:50,touchY:648,width:390,height:844)
    drag.cancel(now:11,velocityX:100,velocityY:0)
    check(drag.sample(now:11) == a,"681 short cancellation starts with the full released pose")
    let held = drag.sample(now:11.06)
    let remaining = 1 - FreeDragReturn.returnFraction(60.0/170)
    check(abs(held.x - (a.x * remaining + 6 * remaining * remaining)) < 0.001 &&
          abs(held.y - a.y * remaining) < 0.001,"681 bounded two-dimensional inertia during cancel")
    check(drag.sample(now:11.2) == initial && held != initial && held != a, "680 exact rest after cancel")
    drag.begin(now:11.06,dx:20,dy:0)
    drag.follow(dx:20,dy:0,touchX:100,touchY:540,width:390,height:844)
    check(drag.sample(now:11.06) == held && drag.release == nil, "680 regrab follows the in-flight pose without a jump")
}

// PageFreeDragPolicyTest and SharedContainerFreeDragTest · phone media detail.
do {
    typealias Drag = FreeDragReturn
    let host = CGRect(x:32,y:54,width:390,height:800)
    let chapter = CGRect(x:42,y:450,width:370,height:58)
    func region(top:Bool = true,discussion:Bool = false,rtl:Bool = false) -> Drag.Region {
        Drag.Region(owner:"A",host:host,top:294,blocked:[chapter],atTop:top,discussion:discussion,rtl:rtl)
    }
    func enabled(phone:Bool = true,size:CGSize = CGSize(width:390,height:844),full:Bool = false,
                 reduced:Bool = false,suppressed:Bool = false) -> Bool {
        Drag.Region.eligible(phone:phone,size:size,fullscreen:full,reduced:reduced,suppressed:suppressed)
    }
    check(enabled() && !enabled(phone:false) && !enabled(size:CGSize(width:844,height:390)) && !enabled(full:true),
          "only portrait phones can start a media page return")
    check(!enabled(reduced:true) && !enabled(suppressed:true),"reduce motion and local presentations prevent even a release")
    let details = region()
    check(!details.accepts(CGPoint(x:120,y:294)) && !details.accepts(CGPoint(x:100,y:490)),
          "player, window swipe, and horizontal chapter controls keep their own gestures")
    check(!details.accepts(CGPoint(x:46,y:390)) && !region(rtl:true).accepts(CGPoint(x:408,y:390)) &&
          details.accepts(CGPoint(x:56,y:390)),"reserve the native leading-edge pop on either layout direction")
    func intent(_ x:Int,_ y:Int,from:Int = 375,in area:Drag.Region) -> Drag.Claim {
        area.claim(from:CGPoint(x:120,y:from),to:CGPoint(x:120+x,y:from+y))
    }
    check(intent(-26,0,in:details) == .claim && intent(26,0,in:region(rtl:true)) == .claim,
          "media pages retain both horizontal directions")
    check(intent(0,28,in:details) == .claim && intent(0,28,in:region(top:false)) == .yield,
          "downward drag needs the expanded list top")
    let discussion = region(discussion:true)
    check(intent(0,28,in:discussion) == .yield && intent(-26,0,in:discussion) == .claim,
          "comment refresh owns pull-down, a nonediting reader can return horizontally")
    check(intent(0,-20,from:789,in:details) == .yield && intent(0,-20,from:790,in:details) == .claim,
          "bottom swipe starts exactly 64 points above a nonzero host origin")
    check(intent(0,-20,from:810,in:region(top:false)) == .claim &&
          intent(0,-20,from:810,in:discussion) == .claim,"bottom swipe is independent of top or refresh state")
    func edge(_ down:Double,_ allow:Bool) -> Drag.Claim {
        Drag.claim(enabled:true,downY:down,playerBottom:600,totalDx:0,totalDy:-60,touchSlop:18,
            childConsumed:true,allowHorizontalSwipe:true,allowPullDown:true,postScrollUnconsumedX:0,
            postScrollUnconsumedY:0,density:3,allowBottomSwipeUp:allow,hostHeight:2400)
    }
    check(edge(2208,true) == .claim && edge(2207,true) == .yield && edge(2300,false) == .yield &&
          edge(.nan,true) == .yield,"respect Android density, opt-out, and invalid geometry")
    var gesture = Drag.Track(region:details,down:CGPoint(x:120,y:400),time:1)!
    check(gesture.move(CGPoint(x:121,y:400),time:1.01) == .continueDrag && gesture.anchor == nil,
          "no early claim on touch jitter")
    check(gesture.move(CGPoint(x:140,y:400),time:1.03) == .claim && gesture.delta == .zero,
          "the accepting touch is the free-drag anchor")
    _ = gesture.move(CGPoint(x:223,y:400),time:1.07)
    var fling = gesture
    check(fling.end(CGPoint(x:223,y:400),time:1.08) && fling.shouldCommit,"fast outward lift commits")
    check(gesture.end(CGPoint(x:223,y:400),time:1.35) && gesture.velocity == .zero && !gesture.shouldCommit,
          "holding at 83 points prevents a stale fling and excludes the 20 points before capture")
    var crossing = Drag.Track(region:details,down:CGPoint(x:130,y:833),time:2)!
    _ = crossing.move(CGPoint(x:130,y:810),time:2.03)
    check(crossing.move(CGPoint(x:130,y:240),time:2.4) == .claim && crossing.shouldCommit,
          "an owned gesture can continue over the video")
    check(Drag.Track(region:details,down:CGPoint(x:120,y:475),time:3) == nil,"chapter drag never becomes a page return")
    let profile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"videoFreeDragReturn":false}}}"#.utf8))
    check(profile["videoFreeDragReturn"] as? Bool == false,"backup preserves the explicit return toggle")
}

// ReplyComponentsPolicyTest and ProfileLayoutPolicyTest (681).
do {
    check(ReplyPrimaryTap.resolve(canReply:true,hasThread:true) == .reply,"reply action takes precedence over opening a thread")
    check(ReplyPrimaryTap.resolve(canReply:true,hasThread:false) == .reply,"direct reply works on a child")
    check(ReplyPrimaryTap.resolve(canReply:false,hasThread:true) == .thread,"a thread remains reachable without a reply action")
    check(ReplyPrimaryTap.resolve(canReply:false,hasThread:false) == .none,"no synthetic target")
    let subject = Subject(id:"777",type:1)
    var root = Remark(Wire(["rpid_str":"71","rcount":5] as [String:Any]))!
    let child = Remark(Wire(["rpid_str":"72","member":["uname":"样本"]] as [String:Any]))!
    let preview = CommentPreview(Wire(["rpid_str":"72"]))!
    root.includeReply(preview)
    root.includeReply(preview)
    check(root.replies == 6 && root.previews.map(\.id) == ["72"],"direct reply appears once under the correct parent")
    let fields = try subject.submission("正文",thread:root,reply:nil,pictures:nil,sync:true)
    check(fields["root"] == "71" && fields["parent"] == "71" && fields["message"] == "正文" && fields["sync_to_dynamic"] == nil,
          "direct response is not a public dynamic")
    let nested = try subject.submission("正文",thread:root,reply:child,pictures:nil,sync:true)
    check(nested["root"] == "71" && nested["parent"] == "72" && nested["sync_to_dynamic"] == nil,"reply sheet keeps parent and root separate")
    check(ProfileScroll.depth(rail:0,feed:18.5) == 18.5 && ProfileScroll.depth(rail:50,feed:18.5) == 50,"profile header uses deeper measured pane")
    check(ProfileScroll.depth(rail:-12,feed:.nan) == 0 && ProfileScroll.depth(rail:4,feed:.infinity) == 4,"ignore overscroll and invalid geometry")
    check(ProfileScroll.parallax(offset:100,height:300) == -35 && ProfileScroll.parallax(offset:1000,height:300) == -135,"profile parallax clamps at 45 percent")
    check(ProfileScroll.parallax(offset:-10,height:300) == 0 && ProfileScroll.parallax(offset:100,height:0) == 0,"profile no pull overshoot")
}

// VideoInfoSection and UserAvatarCornerMarkTest. Upper-case Official for
// the card, lower-case official for video staff. Do not infer roles from names.
private func checkCreatorAppearance() {
    typealias Look = CreatorAppearance
    func card(_ official:Any,_ active:Any = 1,_ type:Any = 2,_ mid:Any = "9") -> Look? {
        let fields:[String:Any] = ["mid":mid,"Official":["type":official],"vip":["status":active,"type":type],
                                    "pendant":["image":"//i0.hdslb.com/bfs/garb/a.png"]]
        return Look.card(Wire(["card":fields]),owner:9)
    }
    check(card(0)?.mark == .personal && card(1)?.mark == .organization,"verified creator takes priority over VIP")
    check(card(0)?.annual == true && card(0)?.description == "个人认证，年度大会员",
          "verification does not cancel annual name color or VoiceOver membership")
    check(card(-1)?.mark == .vip && card(-1)?.description == "年度大会员","annual member without verification")
    check(card(-1,1,1)?.mark == .vip && card(-1,1,1)?.annual == false,"monthly VIP uses normal name")
    check(card(-1,0,2)?.mark == nil && card(-1,0,2)?.annual == false,"expired annual membership is hidden")
    check(card(5)?.mark == nil && card("unknown")?.mark == nil && card(false)?.mark == nil,
          "unknown roles and booleans never manufacture verification")
    check(card(-1,true)?.mark == nil && card(-1,1,true)?.annual == false,"membership fields are integers")
    check(Look.card(Wire(["card":["mid":9]]),owner:9)?.mark == nil,"missing official type is not personal")
    check(card(1,1,2,7) == nil && Look.card(Wire(["card":["mid":true]]),owner:1) == nil &&
          Look.card(Wire(["card":["vip":["status":1]]]),owner:9) == nil,"require the correct numeric owner")
    let row:[String:Any] = ["mid":9,"official":["type":1],"vip":["type":2,"status":1]]
    let staff = Look.staff(Wire(row),owner:9)
    check(staff?.mark == .organization && staff?.annual == true && staff?.pendant == nil,"matching staff fallback")
    check(Look.current(nil,fallback:staff,owner:9) == staff && Look.current(card(0),fallback:staff,owner:9)?.mark == .personal &&
          Look.current(card(0),fallback:staff,owner:42) == nil,"fresh card supersedes own staff, never another creator")
    check(card(0)?.pendant?.absoluteString == "https://i0.hdslb.com/bfs/garb/a.png" &&
          Look.image("http://i2.biliimg.com/a.webp")?.scheme == "https","normalize official pendant hosts")
    for path in ["//i0.hdslb.com.example.org/a","https://example.org/a","https://a@i0.hdslb.com/a",
                 "https://i0.hdslb.com:1234/a","file:///tmp/a","data:image/png,abc","https://i0.hdslb.com/"] {
        check(Look.image(path) == nil,"reject external or unusable creator image")
    }
}
checkCreatorAppearance()

// VideoInfoDisplayPolicy, VideoInfoSection and RelatedVideoNavigationReturnPolicyTest.
do {
    check(VideoInfoPolicy.initialExpanded(hasDescription:false,hasTags:true,defaultExpanded:true), "C01 only tags honor preference")
    check(!VideoInfoPolicy.initialExpanded(hasDescription:true,hasTags:true,defaultExpanded:false), "C01 collapsed by default")
    check(VideoInfoPolicy.cardLabels(Wire(["card":["mid":"9"],"follower":0,"archive_count":-1]),owner:9) == ["0粉丝"], "C01 actual zero in user card")
    check(VideoInfoPolicy.cardLabels(Wire(["archive_count":"0","follower":true]),owner:9) == ["0视频"], "C01 invalid boolean cannot become a count")
    check(VideoInfoPolicy.cardLabels(Wire(["card":["mid":"7"],"follower":0]),owner:9).isEmpty, "C01 ignore mismatched creator")
    check(VideoInfoPolicy.likeBurst(bottomInset:0).anchor == .bottomTrailing, "C01 like above controls aligned to trailing edge")
    let note = "🎧 https://www.bilibili.com/video/BV1xx411c7mD?t=42，bv1xx411c7mD #苹果# @甲"
    let text = VideoInfoPolicy.linkedDescription(note)
    check(String(text.characters) == note, "C01 preserve characters and punctuation")
    let targets = text.runs.compactMap { $0.link }.compactMap { DescriptionDestination($0) }
    let clip = Media(Wire(["bvid":"BV1xx411c7mD","title":"BV1xx411c7mD"]))!
    check(targets == [.video(clip,42),.video(clip,nil),.topic("苹果"),.users("甲")],"C01 route links once and in source order")
    let profile = VideoInfoPolicy.richDescription([Wire(["type":2,"raw_text":"作者","biz_id":"37"]),Wire(["raw_text":" 分享"])],fallback:"旧内容")
    check(String(profile.characters) == "@作者 分享" && profile.runs.first?.link?.absoluteString == "https://space.bilibili.com/37","C01 desc_v2 uses exact MID")
    check(String(VideoInfoPolicy.richDescription([Wire(["raw_text":"  "])],fallback:"简介").characters) == "简介","C01 blank segments fall back")
    check(VideoInfoPolicy.descriptionTargets("file:///BV1xx411c7mD ftp://server/BV1xx411c7mD abBV1xx411c7mD").isEmpty, "C01 unsupported schemes and invalid boundaries")
    check(DescriptionDestination(URL(string:"https://bilibili.com.invalid/video/BV1xx411c7mD")!) == nil &&
          DescriptionDestination(URL(string:"https://www.bilibili.com/video/BV1xx411c7mD?p=3")!) == nil, "C01 never reinterpret other hosts or lose part selectors")
}
do {
    let source = Media(Wire(["bvid":"BV0000000001","aid":1,"cid":1]))!
    let a = Media(Wire(["bvid":"BV0000000002","aid":2,"cid":21,"title":"A","mid":7,"dimension":["width":100,"height":200]]))!
    var a2 = a; a2.cid = 22; a2.title = "B"
    let b = Media(Wire(["bvid":"BV0000000003","aid":3,"cid":31,"title":"C","mid":8]))!
    let raw = [source,a,a,a2,b]
    func projected(videos:String = "",owners:String = "",keywords:String = "") -> [Media] {
        RelatedVideoPolicy.visible(raw,current:source.bv,hiddenVideos:videos,hiddenAuthors:owners,keywords:keywords,project:{ $0 })
    }
    check(projected() == [a,a2,b] && projected()[0].portrait, "C04 keep server order, both parts and dimensions")
    check(projected(videos:b.bv,keywords:"a") == [a2] && projected(owners:"7") == [b], "C04 settings filter before continuing playback")
    check(RelatedVideoPolicy.visible(raw,current:source.bv,hiddenVideos:"",hiddenAuthors:"",keywords:"",project:{ _ in nil }).isEmpty, "C04 all hidden")
    let anchor = RelatedRowAnchor(bvid:a2.bv,cid:22,row:1,listIndex:3,offset:140)
    check(anchor.indexAfterReorder([a2,a,b]) == 2 && anchor.indexAfterReorder([a,b,a2]) == 4 &&
          anchor.indexAfterReorder([b,a2,a2]) == 3 && anchor.indexAfterReorder([a,b]) == nil, "C04 exact upstream reorder examples include header rows")
    let gate = RelatedDeparture(), session = HistoryScope(primary:8)
    gate.scrollY = 156
    gate.select(a,row:0,parent:source,session:session)
    gate.select(a2,row:1,parent:source,session:session)
    let saved = gate.commit(a2,parent:source,session:session,seconds:33.8,playing:false)
    check(saved?.position == 33 && saved?.play == false && saved?.anchor.offset == 156 && saved?.anchor.cid == 22, "C04 latest accepted row keeps paused parent")
    check(saved?.accepts(HistoryScope(primary:8)) == false && saved?.accepts(session) == true, "C04 new session cannot replay another scope")
    check(gate.commit(a2,parent:source,session:session,seconds:0,playing:true) == nil, "C04 committed once")
    gate.select(b,row:2,parent:source,session:session)
    check(gate.commit(b,parent:a2,session:session,seconds:0,playing:true) == nil, "C04 late return cannot replace new media")
    check(RelatedReturn.seek(33,from:a,to:a2) == 0 && RelatedReturn.seek(33,from:a,to:a) == 33, "C04 no progress from a removed part")
}

// SpaceAggregateRequestPolicyTest and VideoOwnerLiveBadge (697). No network.
private func checkCreatorBroadcasts() throws {
    typealias Status = CreatorBroadcast
    let api = Endpoint.getSpaceAggregate
    check(!api.post && api.url == "https://app.bilibili.com/x/v2/space","use the pinned public space endpoint")
    let fields = try Status.fields(mid:2,time:123)
    let keys:Set<String> = ["vmid","build","version","c_locale","channel","mobi_app","platform",
                            "s_locale","statistics","ts","appkey","sign"]
    check(Set(fields.keys) == keys && fields["vmid"] == "2" && fields["ts"] == "123" &&
          fields["statistics"] == #"{"appId":1,"platform":3,"version":"8.43.0","abtest":""}"# &&
          fields["appkey"] == Pai.hdApp && fields["sign"]?.isEmpty == false &&
          Passport.hd(fields.filter { $0.key != "sign" })["sign"] == fields["sign"],
          "guest space request uses exactly the upstream guest fields")
    check((try? Status.fields(mid:0,time:123)) == nil,"invalid creator IDs never start a request")
    func envelope(_ live:[String:Any],owner:Int = 2,code:Int = 0) -> Wire {
        let data:[String:Any] = ["live":live,"card":["mid":owner]]
        return Wire(["code":code,"data":data])
    }
    func read(_ live:[String:Any]) -> Status? {
        try? Status.read(envelope(live),mid:2)
    }
    let room:[String:Any] = ["liveStatus":1,"roomid":"42","url":"https://live.bilibili.com/81"]
    check(read(room) == .live(42) && read(["liveStatus":2,"roomid":42]) == .off &&
          read(["liveStatus":0]) == .off,"positive room ID wins over URL, loops and offline creators are hidden")
    check(read(["liveStatus":"1","roomid":0,"url":"https://live.bilibili.com/87?from=video"]) == .live(87) &&
          read(["liveStatus":1,"url":"bilibili://live/88"]) == .live(88),
          "live links resolve to a room number only")
    for raw in ["https://live.bilibili.com.example.org/77","https://user@live.bilibili.com/77",
                "https://live.bilibili.com:8443/77","bilibili://live/-1","file:///77","https://live.bilibili.com/7x"] {
        check(read(["liveStatus":1,"roomid":false,"url":raw]) == .live(nil),
              "a verified live status without a usable room is display-only")
    }
    check((try? Status.read(envelope(room,owner:12),mid:2)) == nil &&
          (try? Status.read(envelope(room,code:-352),mid:2)) == nil &&
          (try? Status.read(Wire(["code":0]),mid:2)) == nil &&
          read(["liveStatus":true]) == nil,"refusal, wrong owner and malformed data cannot publish a badge")
    let absent = Wire(["code":0,"data":["card":["mid":2]]])
    check((try? Status.read(absent,mid:2)) == .off,"a successful missing live record clears the badge")
    let scope = HistoryScope(primary:8)
    guard var item = Media(Wire(["bvid":"BV1234567890","cid":10,"mid":2])),
          let visit = Status.Visit(item,scope:scope,online:true,permitted:true) else {
        check(false,"missing owner live visit")
        return
    }
    let display = Status.Display(visit:visit,status:.live(42))
    let target = display.room(for:visit,author:"UP")
    check(target?.kind == .live && target?.mid == 2 && target?.room == 42 &&
          target?.link?.absoluteString == "https://live.bilibili.com/42" &&
          Status.Display(visit:visit,status:.live(nil)).room(for:visit,author:"UP") == nil,
          "only a valid explicit action produces a canonical live destination")
    check(Status.Visit(item,scope:scope,online:false,permitted:true) == nil &&
          Status.Visit(item,scope:scope,online:true,permitted:false) == nil,
          "offline and private playback do not request a badge")
    item.cid += 1
    let otherPart = Status.Visit(item,scope:scope,online:true,permitted:true)
    check(display.room(for:otherPart,author:"UP") == nil && visit.owner == otherPart?.owner,
          "same creator shares the short cache but a late old episode action is rejected")
    item.episode = 6
    check(Status.Visit(item,scope:scope,online:true,permitted:true) == nil,"no creator request on an episode")
    var cache = CreatorBroadcastCache()
    var starts = 0
    func stub() -> Task<Status,Error> {
        starts += 1
        return Task { .off }
    }
    let key = visit.owner
    let first = cache.acquire(key,make:stub),second = cache.acquire(key,make:stub)
    check(starts == 1 && first.flight == second.flight && first.reader != second.reader,
          "two concurrent readers share one creator request")
    cache.release(first)
    try cache.commit(.live(42),lease:second,now:10)
    cache.release(second)
    let other = Status.Owner(mid:key.mid,scope:HistoryScope(primary:8))
    check(cache.cached(other,now:15) == nil && cache.cached(key,now:39.999) == .live(42) &&
          cache.cached(key,now:40) == nil,"the cache is account-session scoped and expires after thirty seconds")
    let failed = cache.acquire(key,make:stub)
    cache.release(failed)
    check(cache.cached(key,now:41) == nil,"a failure or last-reader cancellation leaves no cache entry")
    let stale = cache.acquire(key,make:stub)
    cache.clear()
    let replacement = cache.acquire(key,make:stub)
    check(stale.flight != replacement.flight && (try? cache.commit(.live(1),lease:stale,now:42)) == nil,
          "late completion after privacy lock cannot replace a new request")
    cache.release(stale)
    try cache.commit(.off,lease:replacement,now:42)
    cache.release(replacement)
    check(cache.cached(key,now:42) == .off,"confirmed non-live results are cacheable")
    for id in 3...34 {
        let lease = cache.acquire(Status.Owner(mid:id,scope:scope),make:stub)
        try cache.commit(.off,lease:lease,now:43)
        cache.release(lease)
    }
    check(cache.cached(key,now:44) == nil && cache.cached(Status.Owner(mid:3,scope:scope),now:44) == .off,
          "retain exactly the 32 most recent successful creator lookups")
}
try checkCreatorBroadcasts()

// 677 continuation · C/D/E/F/G/H policy regressions. Constructed values only.
do {
    check(VideoInfoPolicy.initialExpanded(hasDescription: false, hasTags: false, defaultExpanded: true) == false && VideoInfoPolicy.initialExpanded(hasDescription: true, hasTags: false, defaultExpanded: true), "C01 description expansion")
    check(VideoInfoPolicy.ownerStats(followers: 0, videos: 0) == ["0粉丝", "0视频"] && VideoInfoPolicy.ownerStats(followers: nil, videos: 2) == ["2视频"] && VideoInfoPolicy.ownerStats(followers: 9, videos: -1) == ["9粉丝"], "C01 unknown vs real zero")
    let targets = VideoInfoPolicy.descriptionTargets("简介 https://www.bilibili.com/video/BV1xx411c7mD 和 BV1xx411c7mD")
    check(targets.count == 2 && targets.allSatisfy { $0 == "https://www.bilibili.com/video/BV1xx411c7mD" }, "C01 URL and inline BV links")
    let placement = VideoInfoPolicy.feedbackPlacement(fullscreen: true, landscape: true, bottomInset: 24)
    check(placement.anchor == .bottomTrailing && placement.bottomInset == 24 && placement.sideInset == 24 && VideoInfoPolicy.likeBurst(bottomInset: 24).bottomInset == 88, "C01 feedback avoids controls")
    let memory = CommentScrollMemory(); let hotSession = memory.open(aid: 123, sort: 3)
    memory.save(hotSession, index: 12, offset: 85)
    let restoredSession = memory.open(aid: 123, sort: 3)
    check(restoredSession === hotSession && restoredSession.index == 12 && restoredSession.offset == 85, "C02 same sort restores scroll")
    let newestSession = memory.open(aid: 123, sort: 2)
    memory.save(hotSession, index: 99, offset: 999)
    check(newestSession.index == 0 && newestSession.offset == 0, "C02 sort switch starts at top")
    check(hotSession.index == 12 && hotSession.offset == 85 && memory.open(aid:123, sort:3).index == 0, "old scroll writes cannot revive stale sessions")
    memory.clear(); check(memory.open(aid: 123, sort: 3).index == 0, "C02 clear resets memory")
    let topTarget = CommentReplyPolicy.targets(replyID: 1001, replyRoot: 0)
    let subTarget = CommentReplyPolicy.targets(replyID: 2002, replyRoot: 1001)
    let freshTarget = CommentReplyPolicy.targets(replyID: nil, replyRoot: nil)
    check(topTarget.root == 1001 && topTarget.parent == 1001 && subTarget.root == 1001 && subTarget.parent == 2002 && freshTarget.root == 0 && freshTarget.parent == 0, "C03 reply root/parent targets")
    check(CommentReplyPolicy.message("  你好  ", replyName: "Alice", replyRoot: 1001) == " 回复 @Alice : 你好" && CommentReplyPolicy.message("  你好  ", replyName: "Alice", replyRoot: 0) == "你好", "C03 reply prefix")
    check(CommentReplyPolicy.shouldRecover(code: 12006, offsetPresent: false, oid: 1, type: 1, root: 10, target: 11) && !CommentReplyPolicy.shouldRecover(code: 12006, offsetPresent: true, oid: 1, type: 1, root: 10, target: 11) && !CommentReplyPolicy.shouldRecover(code: -403, offsetPresent: false, oid: 1, type: 1, root: 10, target: 11), "C03 recovery gate")
    let gate = RelatedNavigationGate(); var departures: [String] = []
    let rejectedClick = gate.prepare { departures.append("old") }
    let acceptedClick = gate.prepare { departures.append("selected") }
    rejectedClick(); check(departures.isEmpty, "C04 stale navigation does not pause")
    acceptedClick(); acceptedClick(); check(departures == ["selected"], "C04 only last commit once")
    gate.invalidate(); let lateClick = gate.prepare { departures.append("late") }; gate.invalidate(); lateClick(); check(departures == ["selected"], "C04 invalidated navigation ignored")
    let m1 = Media(Wire(["bvid": "BV0000000001", "cid": 21, "title": "A"]))!
    let m2 = Media(Wire(["bvid": "BV0000000002", "cid": 22, "title": "B"]))!
    let m3 = Media(Wire(["bvid": "BV0000000001", "cid": 23, "title": "A2"]))!
    let anchor = RelatedRowAnchor(bvid: "BV0000000002", cid: 22, row: 1, listIndex: 3, offset: 140)
    check(anchor.indexAfterReorder([m1, m2, m3]) == 3 && anchor.indexAfterReorder([m1, m3, m2]) == 4 && anchor.indexAfterReorder([m1, m3]) == nil, "C04 return anchor uses BV and CID")
    check(RelatedVideoPolicy.dedupe([m1, m3]).count == 2, "C04 distinct parts are not collapsed by BV")
    var prefs = PlaylistTransportPreferences(); let baseTransport = PlaylistTransport(playlistMode: .repeatAll, shuffleEnabled: false); prefs.restore(baseTransport)
    let temporary = prefs.request(PlaylistTransport(playlistMode: .repeatOne, shuffleEnabled: true))
    check(!prefs.commit(temporary, remember: false) && prefs.saved == baseTransport, "C05/E05 temporary order never replaces saved transport")
    let older = prefs.request(PlaylistTransport(playlistMode: .repeatOne, shuffleEnabled: false))
    let newer = prefs.request(PlaylistTransport(playlistMode: .repeatAll, shuffleEnabled: true))
    check(prefs.commit(newer, remember: true) && !prefs.commit(older, remember: true) && prefs.saved == newer.transport, "C05/E05 late preference cannot overwrite newer selection")
    check(PlaylistPolicy.resolveRestoredTransport(storedMode: .shuffle, storedShuffle: false) == PlaylistTransport(playlistMode: .repeatAll, shuffleEnabled: true), "C05 old shuffle restores repeat-all plus shuffle")
    let snapshot = PlaylistSnapshot(items: [m1, m3], currentIndex: 1, savedTransport: baseTransport, isExternal: true, source: .watchLater, nextOverrideIndex: 0, userEdited: false)
    let decodedSnapshot = try JSONDecoder().decode(PlaylistSnapshot.self, from: JSONEncoder().encode(snapshot))
    check(decodedSnapshot.items.map(\.cid) == [21, 23] && decodedSnapshot.currentIndex == 1 && decodedSnapshot.source == .watchLater, "C05 snapshot keeps exact part and source")
    check(PlaylistPolicy.resolveStartIndex(count: 2, requested: 99) == 1 && PlaylistPolicy.resolveStartIndex(count: 0, requested: 2) == -1 && PlaylistPolicy.validNextOverride(0, current: 1, count: 2) == 0 && PlaylistPolicy.validNextOverride(1, current: 1, count: 2) == nil, "C05 restore validates index and next override")
    check(!PlaylistPolicy.shouldApplyCollection(audio: true, keepExternal: true) && PlaylistPolicy.shouldApplyCollection(audio: true, keepExternal: false) && PlaylistPolicy.shouldYieldSpace(audio: true, source: .space, pageCount: 2, playableSeasonCount: 0) && !PlaylistPolicy.shouldYieldSpace(audio: true, source: .favorite, pageCount: 2, playableSeasonCount: 2), "C05/E05 external queue priority")
    check(DanmakuSegmentWindow.index(positionMs: 0) == 1 && DanmakuSegmentWindow.index(positionMs: 359_999) == 1 && DanmakuSegmentWindow.index(positionMs: 360_000) == 2 && DanmakuSegmentWindow.index(positionMs: 3_599_999) == 10, "D02 six minute segments")
    check(DanmakuSegmentWindow.window(positionMs: 0, totalSegments: 10) == [1, 2] && DanmakuSegmentWindow.window(positionMs: 1_440_000, totalSegments: 10) == [4, 5, 6] && DanmakuSegmentWindow.window(positionMs: 3_240_000, totalSegments: 10) == [9, 10], "D02 clipped adjacent window")
    check(!DanmakuSegmentWindow.shouldReplace(active: [1, 2], positionMs: 120_000, totalSegments: 10) && DanmakuSegmentWindow.shouldReplace(active: [1, 2], positionMs: 720_000, totalSegments: 10), "D02 replace only after boundary")
    check(!DanmakuSegmentWindow.shouldRequest(active: [1, 2], pending: [1, 2, 3], inFlight: true, positionMs: 360_000, totalSegments: 10) && DanmakuSegmentWindow.shouldRequest(active: [1, 2], pending: [], inFlight: false, positionMs: 120_000, totalSegments: 10, hasMissing: true), "D02 in-flight dedupe and missing retry")
    check(DanmakuSegmentWindow.shouldCancelPending(pending: [4, 5, 6], positionMs: 0, totalSegments: 10) && !DanmakuSegmentWindow.shouldCancelPending(pending: [4, 5, 6], positionMs: 1_440_000, totalSegments: 10), "D02 return cancels stale pending window")
    let dupBullets = (0..<5).map { DanmakuMergeItem(id: "id\($0)", timeMs: $0 * 100, text: "重复弹幕") }
    let merged5 = DanmakuMergerPolicy.merge(dupBullets, intervalMs: 500)
    check(merged5.count == 1 && merged5[0].text == "重复弹幕 x5" && merged5[0].count == 5 && merged5[0].originalText == "重复弹幕", "D04 merge x5 keeps original")
    check(DanmakuMergerPolicy.merge(Array(dupBullets.prefix(2)), intervalMs: 500, countThreshold: 3)[0].text == "重复弹幕", "D04 count threshold")
    check(DanmakuMergerPolicy.merge([DanmakuMergeItem(id: "a", timeMs: 0, text: "t"), DanmakuMergeItem(id: "b", timeMs: 600, text: "t")], intervalMs: 500).count == 2, "D04 outside window")
    let anchored = [0, 15_000, 15_001].map { DanmakuMergeItem(id: "t\($0)", timeMs: $0, text: "重复弹幕") }
    let anchoredMerged = DanmakuMergerPolicy.merge(anchored, intervalMs: 15_000)
    check(anchoredMerged.map(\.timeMs) == [0, 15_001] && anchoredMerged.map(\.text) == ["重复弹幕 x2", "重复弹幕"], "D04 first-anchored inclusive window")
    let liked = [(0, 3), (10_000, 10), (20_000, 7), (30_000, 0)].map { DanmakuMergeItem(id: "l\($0.0)", timeMs: $0.0, text: "相同内容", likes: $0.1) }
    let likedMerged = DanmakuMergerPolicy.merge(liked, intervalMs: 15_000)
    check(likedMerged.map(\.timeMs) == [0, 20_000] && likedMerged.map(\.likes) == [13, 7] && liked.map(\.likes) == [3, 10, 7, 0], "D04 likes sum without mutating source")
    let sameText = [DanmakuMergeItem(id: "1", timeMs: 0, text: "同文"), DanmakuMergeItem(id: "2", timeMs: 0, text: "同文")]
    check(DanmakuMergerPolicy.deduplicate(sameText).count == 2 && DanmakuMergerPolicy.deduplicate([sameText[0], sameText[0]]).count == 1, "D01 identity dedupe not text dedupe")
    check(DanmakuMergerPolicy.merge(dupBullets,suppressThreshold:5).isEmpty, "suppress counted groups at the configured threshold")
    check(DanmakuMergerPolicy.merge(dupBullets,mergeIntoSingle:false).count == 5, "disabling merging preserves individual bullets")
    check(AdvancedDanmakuParser.parse("[1,1,\"\",3,\"ok\"]",startTimeMs:0)?.translationDurationMs == 3000, "missing animation duration uses full duration")
    check(AdvancedDanmakuParser.parse("[1,1,\"\",1e100,\"bad\"]",startTimeMs:0) == nil, "huge duration cannot trap during integer conversion")
    let adv = AdvancedDanmakuParser.parse("[0.5,0.3,\"1-0.5\",3,\"BAS 弹幕\",45,90,0.8,0.6,2,500,\"true\",\"\",\"0\",\"M0,0L100,100\"]", startTimeMs: 10_000)
    check(adv?.content == "BAS 弹幕" && adv?.durationMs == 3000 && adv?.translationDurationMs == 2000 && adv?.translationDelayMs == 500 && adv?.alphaStart == 1 && adv?.alphaEnd == 0.5 && adv?.rotateZ == 45 && adv?.rotateY == 90 && adv?.noStroke == true && adv?.easing == .quadraticEaseOut, "D03 mode7 fields")
    check(adv?.path.count == 3 && abs((adv?.path[2].x ?? 0) - 100.0 / 672.0) < 0.0001 && abs((adv?.path[2].y ?? 0) - 100.0 / 438.0) < 0.0001, "D03 path prepends start and normalizes pixels")
    let px = AdvancedDanmakuParser.parse("[336,219,\"\",2,\"像素定位\",0,0]", startTimeMs: 0)
    check(abs((px?.startX ?? 0) - 0.5) < 0.0001 && abs((px?.startY ?? 0) - 0.5) < 0.0001, "D03 integer pixel coordinates")
    check(AdvancedDanmakuParser.parse("not json", startTimeMs: 0) == nil && AdvancedDanmakuParser.parse("[0.5,0.5]", startTimeMs: 0) == nil, "D03 malformed mode7 rejected")
    let trAdv = AdvancedDanmakuParser.parse("[0.5,0.5,\"\",4,\"位移\",0,0,0.9,0.9,2,1000]", startTimeMs: 0)
    check(trAdv?.translationProgress(elapsedMs: 500) == 0 && abs((trAdv?.translationProgress(elapsedMs: 2000) ?? 0) - 0.5) < 0.0001 && trAdv?.translationProgress(elapsedMs: 3000) == 1, "D03 delay and duration window")
    let fadeAdv = AdvancedDanmakuParser.parse("[0.5,0.5,\"1-0\",2,\"淡出\",0,0]", startTimeMs: 0)
    check(fadeAdv?.alpha(at: 0) == 1 && abs((fadeAdv?.alpha(at: 1000) ?? 0) - 0.5) < 0.0001 && fadeAdv?.alpha(at: 2000) == 0, "D03 alpha range")
    let pathAdv = AdvancedDanmakuParser.parse("[0,0,\"\",2,\"路径\",0,0,0,0,0,0,\"\",\"\",\"1\",\"M0,0L100,0L100,100\"]", startTimeMs: 0)
    let p25 = pathAdv?.pathPoint(at: 0.25) ?? (x: 0, y: 0)
    let p75 = pathAdv?.pathPoint(at: 0.75) ?? (x: 0, y: 0)
    check(abs(p25.x - 50.0 / 672.0) < 0.001 && abs(p75.y - 50.0 / 438.0) < 0.001, "D03 length-weighted path interpolation")
    let badPath = AdvancedDanmakuParser.parse("[0.5,0.5,\"\",2,\"路径\",0,0,0,0,0,0,\"\",\"\",\"1\",\"M0,0L999999999999999999999999999999999999,100\"]", startTimeMs: 0)
    check(badPath?.path.count == 2, "D03 invalid path token stops without hanging")
    let plan40 = ResumableDownloadPlan.resolve(existingBytes: 40, totalBytes: 100, acceptsRanges: true)
    let planNoRange = ResumableDownloadPlan.resolve(existingBytes: 40, totalBytes: 100, acceptsRanges: false)
    let planDone = ResumableDownloadPlan.resolve(existingBytes: 100, totalBytes: 100, acceptsRanges: true)
    let planTooLong = ResumableDownloadPlan.resolve(existingBytes: 101, totalBytes: 100, acceptsRanges: true)
    check(plan40.append && plan40.rangeStartBytes == 40 && plan40.initialDownloadedBytes == 40 && plan40.totalBytes == 100, "F02 range resume")
    check(!planNoRange.append && planNoRange.rangeStartBytes == 0 && planDone.alreadyComplete && !planDone.append && !planTooLong.append && !planTooLong.alreadyComplete, "F02 restart, complete and oversized temp")
    check(DownloadAssetPolicy.chunkRanges(totalBytes: 10, chunks: 4) == [0...2, 3...5, 6...7, 8...9] && DownloadAssetPolicy.shouldUseParallelChunks(supportsRanges: true, totalBytes: 8 * 1024 * 1024) && !DownloadAssetPolicy.shouldUseParallelChunks(supportsRanges: false, totalBytes: 8 * 1024 * 1024), "F02 chunk plan")
    check(DownloadAssetPolicy.shouldReuseCompleted(totalBytes: 100, outputBytes: 100) && DownloadAssetPolicy.shouldDiscardCompleted(totalBytes: 100, outputBytes: 101) && DownloadAssetPolicy.completedChunkBytes(received: 0, expected: 10) == 0 && DownloadAssetPolicy.completedChunkBytes(received: 11, expected: 10) == 0, "F02 completed asset guards")
    check(!LiveAudioPolicy.bindsVideoSurface(audioOnly: true) && LiveAudioPolicy.bindsVideoSurface(audioOnly: false) && !LiveAudioPolicy.rendersDanmaku(enabled: true, audioOnly: true) && LiveAudioPolicy.rendersDanmaku(enabled: true, audioOnly: false), "G02 audio-only surface and danmaku policy")
    check(LiveForegroundPolicy.shouldRebindSurface(audioOnly: false, hasView: true, hasPlayer: true) && !LiveForegroundPolicy.shouldRebindSurface(audioOnly: true, hasView: true, hasPlayer: true), "G02 no video rebind in audio mode")
    check(LiveForegroundPolicy.shouldKick(requested: true, playing: false, readyOrBuffering: true) && !LiveForegroundPolicy.shouldKick(requested: false, playing: false, readyOrBuffering: true), "G02 kick only with play intent")
    check(LiveForegroundPolicy.shouldResume(wasActive: true, userPaused: false, sameRoom: true, ended: false) && !LiveForegroundPolicy.shouldResume(wasActive: true, userPaused: true, sameRoom: true, ended: false), "G02 manual pause survives foreground")
    let health = LiveDanmakuHealth.connected(atMs: 1_000); let hbHealth = health.heartbeatReply(atMs: 31_000); let bmHealth = health.businessMessage(atMs: 45_000)
    check(hbHealth.lastServerFrameAtMs == 31_000 && hbHealth.lastHeartbeatReplyAtMs == 31_000 && bmHealth.lastServerFrameAtMs == 45_000 && bmHealth.lastBusinessMessageAtMs == 45_000, "G03 heartbeat and business frames refresh health")
    check(health.action(atMs: 76_000) == .keepAlive && health.action(atMs: 77_001) == .reconnect && LiveDanmakuHealth.connected(atMs: 0).action(atMs: 75_000) == .keepAlive && LiveDanmakuHealth.connected(atMs: 0).action(atMs: 75_001) == .reconnect, "G03 75 second monotonic silence timeout")
    let manualHealth = health.disconnected()
    check(manualHealth.action(atMs: 120_000) == .keepAlive && manualHealth.heartbeatReply(atMs: 2_000) == manualHealth && manualHealth.businessMessage(atMs: 2_000) == manualHealth, "G03 manual disconnect ignores late frames")
    check(PortraitFeedPolicy.itemKey(bv: "BV1A", cid: 10, index: 0, previous: []) == "BV1A#10" && PortraitFeedPolicy.itemKey(bv: "BV1B", cid: 20, index: 2, previous: ["BV1B#20"]) == "BV1B#20#2" && PortraitFeedPolicy.itemKey(bv: "", cid: 0, index: 3, previous: []) == "page:3", "G05 stable pager keys")
    check(!PortraitFeedPolicy.canPage(zoomScale: 2) && PortraitFeedPolicy.canPage(zoomScale: 1) && !PortraitFeedPolicy.canPage(zoomScale: 1, commentOverlay: true), "G05 zoom and overlays block paging")
    check(PortraitFeedPolicy.shouldRestoreTemporaryRate(isCurrentPage: false, isLongPressing: true, locked: false) && PortraitFeedPolicy.shouldRestoreTemporaryRate(isCurrentPage: false, isLongPressing: false, locked: true) && !PortraitFeedPolicy.shouldRestoreTemporaryRate(isCurrentPage: true, isLongPressing: true, locked: true), "G05 leave page restores temporary speed")
    check(PortraitFeedPolicy.trimMetadata(order: ["BV1", "BV2", "BV3", "BV4"], maxSize: 2, keep: ["BV1"]) == ["BV1", "BV4"], "G05 metadata cap keeps active key")
    check(HomeFeedRequestPolicy.requestColumns(5) == 4 && HomeFeedRequestPolicy.requestColumns(0) == 1 && HomeFeedRequestPolicy.requestColumns(20) == 4 && HomeFeedRequestPolicy.windowSizeType(columns: 1) == 1 && HomeFeedRequestPolicy.windowSizeType(columns: 2) == 1 && HomeFeedRequestPolicy.windowSizeType(columns: 3) == 2 && HomeFeedRequestPolicy.windowSizeType(columns: 4) == 3, "H01 request columns and window type")
    check(HomeFeedRequestPolicy.pull(flush: .initial) == "true" && HomeFeedRequestPolicy.pull(flush: .refresh) == "true" && HomeFeedRequestPolicy.pull(flush: .append) == "false" && HomeFeedRequestPolicy.Flush.initial.rawValue == 5 && HomeFeedRequestPolicy.Flush.refresh.rawValue == 6 && HomeFeedRequestPolicy.Flush.append.rawValue == 8, "H01 flush values")
    var cursors = HomeFeedSourceCursors(); cursors.advance(succeeded: ["web", "desktop"], next: [:])
    check(cursors.index(for: "web") == 1 && cursors.index(for: "desktop") == 1 && cursors.index(for: "mobile") == 0 && HomeFeedSourceCursors(storage: cursors.storage) == cursors, "H01 per-source cursors")
    check(DynamicReturnPolicy.normalizeMinutes(999) == 5 && DynamicReturnPolicy.normalizeMinutes(-1) == 5 && DynamicReturnPolicy.normalizeMinutes(30) == 30 && DynamicReturnPolicy.label(minutes: 0) == "关闭" && DynamicReturnPolicy.label(minutes: 5) == "5 分钟", "H03 refresh minute normalization")
    check(DynamicReturnPolicy.thresholdMs(minutes: 0) == nil && DynamicReturnPolicy.thresholdMs(minutes: 3) == 180_000 && DynamicReturnPolicy.thresholdMs(minutes: 5) == 300_000 && DynamicReturnPolicy.thresholdMs(minutes: 999) == 300_000, "H03 refresh thresholds")
    check(!DynamicReturnPolicy.shouldCheckOnReturn(loaded: true, loggedIn: true, selectedUserID: nil, refreshing: false, loading: false, leftAtMs: 10_000, nowMs: 309_999, thresholdMs: 300_000) && DynamicReturnPolicy.shouldCheckOnReturn(loaded: true, loggedIn: true, selectedUserID: nil, refreshing: false, loading: false, leftAtMs: 10_000, nowMs: 310_000, thresholdMs: 300_000), "H03 return threshold boundary")
    check(!DynamicReturnPolicy.shouldCheckOnReturn(loaded: true, loggedIn: true, selectedUserID: 42, refreshing: false, loading: false, leftAtMs: 10_000, nowMs: 400_000, thresholdMs: 300_000) && !DynamicReturnPolicy.shouldCheckOnReturn(loaded: true, loggedIn: true, selectedUserID: nil, refreshing: false, loading: false, leftAtMs: 10_000, nowMs: 400_000, thresholdMs: nil), "H03 single-UP filter and disabled refresh")
    check(DynamicReturnPolicy.shouldAutoRefresh(updateCount: 3, active: true, selectedUserID: nil, refreshing: false, loading: false, sameAccount: true) && !DynamicReturnPolicy.shouldAutoRefresh(updateCount: 0, active: true, selectedUserID: nil, refreshing: false, loading: false, sameAccount: true) && !DynamicReturnPolicy.shouldAutoRefresh(updateCount: 3, active: true, selectedUserID: nil, refreshing: false, loading: false, sameAccount: false), "H03 refresh and scroll-to-top gate")
    check(DynamicReturnPolicy.displayedUpdates([11, 22, 33], redDotVisible: false).isEmpty && DynamicReturnPolicy.displayedUpdates([11, 22, 33], redDotVisible: true) == [11, 22, 33], "H03 red-dot display switch only")
    let clickedCover = HomeCoverReturnEntry(bvid: "BV_A", url: "selected", cacheKey: "clicked", width: 320, height: 180)
    let otherCover = HomeCoverReturnEntry(bvid: "BV_B", url: "other", cacheKey: "other", width: 320, height: 180)
    check(HomeCoverReturnPolicy.candidates(visible: [otherCover], sourceBvid: "BV_A", maxCount: 1, clicked: clickedCover).map(\.cacheKey) == ["clicked"], "H05 clicked cover wins")
    let mismatchedCover = HomeCoverReturnEntry(bvid: "BV_B", url: "selected", cacheKey: "clicked", width: 320, height: 180)
    check(HomeCoverReturnPolicy.candidates(visible: [otherCover], sourceBvid: "BV_A", maxCount: 1, clicked: mismatchedCover).map(\.cacheKey) == ["other"] && HomeCoverReturnPolicy.candidates(visible: [otherCover], sourceBvid: "BV_A", maxCount: 0, clicked: clickedCover).isEmpty, "H05 mismatched clicked cover falls back and zero budget disables")
    let hugeCover = HomeCoverReturnEntry(bvid: "BV_X", url: "huge", cacheKey: "huge", width: Int.max, height: Int.max)
    check(hugeCover.estimatedDecodeBytes == nil && HomeCoverReturnPolicy.candidates(visible: [hugeCover, otherCover], sourceBvid: nil, maxCount: 2).map(\.cacheKey) == ["other"], "H05 invalid cover dimensions skipped")
    check(DockDragPolicy.normalizedVelocity(8, range: 0...4) == 2 && DockDragPolicy.normalizedVelocity(-8, range: 0...4) == -2 && DockDragPolicy.normalizedVelocity(8, range: 0...1) == 8, "H05 drag velocity normalization")
    check(DockDragPolicy.dragStartDecision(dx: 10, dy: 12, touchSlop: 16, verticalAxisOnly: false) == .wait && DockDragPolicy.dragStartDecision(dx: 20, dy: 8, touchSlop: 16, verticalAxisOnly: false) == .start && DockDragPolicy.dragStartDecision(dx: 6, dy: 22, touchSlop: 16, verticalAxisOnly: false) == .cancel, "H05 drag start decision")
    check(DockDragPolicy.dragStartDecision(dx: 6, dy: 12, touchSlop: 16, verticalAxisOnly: false, cancelOnCrossAxis: false) == .wait && DockDragPolicy.dragStartDecision(dx: 4, dy: 24, touchSlop: 16, verticalAxisOnly: false, cancelOnCrossAxis: false) == .start && DockDragPolicy.dragStartDecision(dx: 8, dy: 14, touchSlop: 16, verticalAxisOnly: true) == .wait && DockDragPolicy.dragStartDecision(dx: 6, dy: 20, touchSlop: 16, verticalAxisOnly: true) == .start && DockDragPolicy.dragStartDecision(dx: 22, dy: 8, touchSlop: 16, verticalAxisOnly: true) == .cancel, "H05 drag axis decisions")
    var dockAccum: Double = 0; for _ in 0..<5 { dockAccum = DockDragPolicy.accumulateScroll(previous: dockAccum, delta: 4) }
    check(DockDragPolicy.compactIntent(accumulatedPx: dockAccum, thresholdPx: 24) == nil, "H05 below compact threshold")
    dockAccum = DockDragPolicy.accumulateScroll(previous: dockAccum, delta: 4); check(DockDragPolicy.compactIntent(accumulatedPx: dockAccum, thresholdPx: 24) == true, "H05 compact at threshold")
    dockAccum = DockDragPolicy.accumulateScroll(previous: dockAccum, delta: -3); check(DockDragPolicy.compactIntent(accumulatedPx: dockAccum, thresholdPx: 24) == nil, "H05 reversal resets accumulator")
    dockAccum = DockDragPolicy.accumulateScroll(previous: dockAccum, delta: -21); check(DockDragPolicy.compactIntent(accumulatedPx: dockAccum, thresholdPx: 24) == false, "H05 expand at reverse threshold")
    check(DockDragPolicy.shouldUseScrollCompact(enabled: true, hasAudio: false, retainingAudio: false) && !DockDragPolicy.shouldUseScrollCompact(enabled: true, hasAudio: true, retainingAudio: false) && !DockDragPolicy.shouldUseScrollCompact(enabled: true, hasAudio: false, retainingAudio: true), "H05 audio ownership blocks compact")
    check(DockDragPolicy.compactExtent(expanded: 360, button: 56, progress: 0) == 360 && DockDragPolicy.compactExtent(expanded: 360, button: 56, progress: 1) == 56 && !DockDragPolicy.shouldClip(progress: 0) && DockDragPolicy.shouldClip(progress: 0.5), "H05 compact extent and clip")
}
let nestedHistory = VideoReport.page(Wire(["list":[["bvid":"BV1234567890","cid":11,"history":["cid":22],"title":"h"]],"cursor":["max":1,"view_at":1,"business":"archive"]]))
check(nestedHistory.items.first?.cid == 22, "E03 history row prefers nested history.cid")
check(CaptionMode.bilingual.available(primary:false,secondary:true) == .secondary &&
      CaptionMode.bilingual.available(primary:true,secondary:false) == .primary,"one valid subtitle file keeps the surviving track")
check(CaptionMode.off.available(primary:true,secondary:true) == .off &&
      CaptionMode.primary.available(primary:false,secondary:false) == .off,"manual off and missing files leave subtitles disabled")
check(CaptionMode.secondary.available(primary:true,secondary:false) == .primary &&
      CaptionMode.primary.available(primary:false,secondary:true) == .secondary,"subtitle selection falls back to the available side")
check(!PlaybackRemoteIntent.playIsNoop(requested:true,playing:false,buffering:false,interruption:false),
      "a newly installed, paused player must receive play even with a prior request")
// The real wire parser, source cache, filters and display model share these rows.
// All fixtures are synthetic. No credential, network request or account write is needed.
do {
    func varint(_ raw:Int) -> [UInt8] {
        var value = raw
        var bytes:[UInt8] = []
        while value >= 128 { bytes.append(UInt8(value & 127) | 128); value >>= 7 }
        bytes.append(UInt8(value))
        return bytes
    }
    func message(_ tag:Int,_ bytes:[UInt8]) -> [UInt8] {
        varint(tag*8+2) + varint(bytes.count) + bytes
    }
    func entry(_ id:Int,_ text:String,mode:Int = 1,user:String = "alpha",likes:Int = 0,at:Int = 1000) -> [UInt8] {
        var fields = [UInt8(8)] + varint(id)
        fields += [16] + varint(at)
        fields += [24] + varint(mode)
        fields += message(7,Array(text.utf8))
        fields += message(6,Array(user.utf8))
        fields += [120] + varint(likes)
        if id == 11 {
            fields += message(12,Array("11".utf8))
            fields += varint(28*8) + [2]
            fields += varint(29*8) + [1]
        }
        return message(1,fields)
    }
    // BasScriptParserTest / BasDurationTest · expressions never execute.
    do {
        let templated = #"""
        def text T(c="default" alias=c; x0=10% lifetime=2s shade=0xff00ff) {
            content=alias x=x0 duration=lifetime color=shade
        }
        let first=T(50%, c="首条", alias="优先命名", lifetime=1s250ms,)
        let second=T("后续")
        let copy=(first { content="副本" x=20% })
        set second {x=60%} 5s
        """#
        let scene = BasScene.parse(templated)
        check(scene?.elements.map(\.name) == ["first","second","copy"] && scene?.content == "优先命名\n后续\n副本",
              "named arguments reserve their slots, references resolve recursively and only objects add captions")
        check(scene?.elements.first?.duration == 1250 && scene?.duration == 2000 &&
              scene?.elements.last?.duration == 1250 && scene?.colorful == true,
              "template units survive a copy and explicit lifetimes win over sets")
        check(scene?.elements.first?.frame(0,width:300,height:100,stage:300)?.x == 150 &&
              scene?.elements.last?.frame(0,width:300,height:100,stage:300)?.x == 60,
              "instance overrides never modify the original attributes")
        let parsed = try Danmaku.parse(Data(entry(851,templated,mode:9)))
        check(parsed.count == 1 && parsed.first?.bas?.duration == 2000 && parsed.first?.rawText == scene?.content &&
              BulletOptions(words:"后续").visible(parsed).isEmpty && BulletOptions(words:"default").visible(parsed).count == 1,
              "mode 9 filtering sees only instantiated captions, not defaults or commands")

        let anonymous = BasScene.parse(#"""
        def text @bas_0 {content="keep" duration=1s}
        def text T(c="default") {content=c}
        set (T("animated")) {alpha=0} 1s
        set (text {content="inline"}) {x=20%} 2s
        let copy=(T("copy") {x=30% duration=3s})
        """#)
        check(anonymous?.elements.map(\.name) == ["@bas_0","@bas_1","@bas_2","copy"] &&
              anonymous?.content == "keep\nanimated\ninline\ncopy","anonymous set targets skip existing identifiers")
        check(anonymous?.elements.map(\.duration) == [1000,1000,2000,3000] &&
              anonymous?.elements.dropFirst().first?.frame(500,width:100,height:100,stage:100)?.alpha == 0.5,
              "inline constructor and template animations keep independent lifetimes")
        let path = BasScene.parse(#"""
        def path T(lifetime=2s image="M0 0 L1 1") {duration=lifetime d=image}
        let a=T(5s)
        let b=(T(lifetime=9s) {duration=7500ms})
        set a {} 30s
        set b {} 40s
        """#)
        check(path?.duration == 7500 && path?.elements.count == 2 &&
              path?.elements.allSatisfy { $0.vector != nil } == true,"typed geometry templates obey explicit lifetime overrides")
        let escaped = BasScene.parse(#"def text T(c="unused"){content=c duration=250ms} let a=T("duration=30s \" set a {} 88s // \t") set a {} 1s"#)
        check(escaped?.content == "duration=30s \" set a {} 88s // \t" && escaped?.duration == 250,
              "quoted arguments cannot inject timing or statements")
        let nested = BasScene.parse(#"def text T(parentName="root"){parent=parentName} def text root{} let kid=((T() {x=1}) {x=2 y=3})"#)
        check(nested?.elements.first?.children == [1] && nested?.elements.last?.number("x") == 2,
              "nested overrides preserve the resolved parent")
        let replaced = BasScene.parse(#"def text a {content="old"} set a {} 9s let b=(a {}) def text a {content="new" x=1 x=2}"#)
        check(replaced?.content == "new\nold" && replaced?.duration == 9000 && replaced?.elements.first?.number("x") == 2,
              "redefinition preserves references by name and snapshots earlier copies")
        let hidden = BasScene.parse(#"def text old {} set old {} 20s def text old(label="unused") {content=label} let fresh=old()"#)
        check(hidden?.duration == 4000 && hidden?.elements.map(\.name) == ["fresh"],
              "a template replaces an existing object without inheriting its timeline")
        let immutable = BasScene.parse(#"def text t {duration=1s} set t {duration=20s parent="ghost" zIndex=9 x=50%} 2s"#)
        check(immutable?.elements.first?.events.map(\.key) == ["x"] && immutable?.duration == 1000,
              "immutable definition properties cannot turn into animation tracks")
        let invalidCalls = [
            "let a=Missing()", "def text T(x=1){x=x} let a=T(y=2)", "def text T(x=1){x=x} let a=T(1,2)",
            "def text T(x=1){x=missing} let a=T()", "def text T(x=1,y=2) {} let a=T()",
            "def text T(a=b b=a){x=a} let a=T()", "def text T(x=1){x=x} let a=T(x)",
            "def text T(x=1){x=x} let a=T(2s)", "def text T(t=1s){duration=t} let a=T(1)",
            "def text T(x=1){x=x} let a=T(-0xff)", "def text t {} set (t) {} 1s",
            "def text t {} apply t(x=1)", "def text t {} clone t", "def button T(){target=av{av=0}} let a=T()",
            "def text T(){target=seek {time=1s}} let a=T()", "def text T(){} set T {} 1s",
            "def text T(){} let a=T() run()"
        ]
        check(invalidCalls.allSatisfy { BasScene.parse($0) == nil },"reject malformed calls, cycles and actions as entire rows")
        let nestedLimit = "let a=" + String(repeating:"(",count:64) + "text{}" + String(repeating:")",count:64)
        let parameters = (0..<33).map { "x\($0)=1" }.joined(separator:" ")
        let objects = "def text T() {} " + (0..<25).map { "let a\($0)=T()" }.joined(separator:" ")
        let chain = (0..<31).map { "x\($0)=x\($0+1)" }.joined(separator:" ")
        let cost = "def text T(" + chain + " x31=1){x=x0 y=x0} " + (0..<18).map { "let a\($0)=T()" }.joined(separator:" ")
        check(BasScene.parse(nestedLimit) == nil && BasScene.parse("def text T("+parameters+"){} let a=T()") == nil &&
              BasScene.parse(objects) == nil && BasScene.parse(cost) == nil,
              "bounded expression depth, parameters, live object count and total reference work")
        let afterInvalid = try Danmaku.parse(Data(entry(852,cost,mode:9) + entry(853,"下一条")))
        check(afterInvalid.map(\.text) == ["下一条"],"a failed expansion never leaks a partial overlay or drops the next row")
    }
    // BasScriptParserTest and BasTimelineTest. Only seek may affect playback.
    do {
        let script = #"""
        def button T(label="default" destination=1m position=10%) {
            text=label x=position target=seek {time=destination} textColor=0x000000
        }
        let a=T("第一章",position=25%,destination=20.5s500ms)
        let b=(a {text="拷贝" x=10% fillColor=0xff0000})
        set a {text="下一章" x=75% fontSize=32 scale=4} 2s
        """#
        let rows = try Danmaku.parse(Data(entry(848,script,mode:9)))
        guard let scene = rows.first?.bas,scene.elements.count == 2,
              let pose = scene.elements[0].frame(1000,width:200,height:90,stage:200) else {
            throw Failure("BAS 按钮模板解析失败")
        }
        check(scene.elements.allSatisfy { $0.button && $0.destinationMS == 21000 } &&
              scene.elements[1].content == "拷贝","bind a typed seek through a template and its copy")
        check(pose.text == "下一章" && pose.x == 100 && pose.font == 32 && pose.scale == 1 &&
              scene.content.contains("第一章") && scene.content.contains("下一章"),"only mutable button channels animate and labels remain filterable")
        check(scene.isColorful(base:0xffffff,tint:0xffffff),"a white plugin tint cannot hide the colored button background")
        let long = BasScene.parse("def button b {text=\"章节\" target=seek {time=30m}}")
        check(long?.elements.first?.destinationMS == 1800000 && long?.duration == 4000,"long destination does not extend the scene")
        check(BasScene.parse("def button b {target=seek {}}")?.elements.first?.destinationMS == 0,
              "empty seek object points to the start")
        check(BasScene.parse("def button b {}")?.elements.first?.destinationMS == nil,"untargeted buttons do not activate")
        let invalid = [
            #"def button b {target=url {time=2s}}"#,#"def button b {target=av {page=1}}"#,
            #"def button b {target=bangumi {episodeId=0}}"#,#"def button b {target="https://example.invalid"}"#,
            #"def button b {target=seek {time=1s url="ignored"}}"#,#"def button b {target=seek {time=-1s}}"#,
            #"def button b {target=seek {time=25h}}"#,#"def button b {target=seek {time=1s} target=seek {}}"#,
            #"def button b {target=seek {time=1s}} set b {target=seek{time=2s}} 1s"#,
            #"def button b {textColor=1%}"#,#"def button b {target=seek {time=2s}} run()"#,
            #"def text t {duration=6m}"#,#"def button b {duration=6m}"#
        ]
        check(invalid.allSatisfy { BasScene.parse($0) == nil },"reject external destinations, extra fields, actions and extended lifetimes")
        let stage = CGRect(x:20,y:10,width:120,height:90)
        var sample = pose
        sample.x = 10
        sample.y = 5
        sample.scale = 2
        let glyphs = CGSize(width:20,height:15)
        let layout = scene.elements[0].buttonLayout(sample,glyphs:glyphs,stage:stage)
        check(layout?.rect == CGRect(x:30,y:15,width:120,height:70) &&
              layout?.visible == CGRect(x:30,y:15,width:110,height:70) &&
              layout?.label == CGRect(x:70,y:35,width:40,height:30) && layout?.destination == 21000,
              "button padding, scale, letterbox origin and crop use the painted geometry")
        check(scene.elements[0].buttonLayout(sample,glyphs:glyphs,stage:stage,tint:0xffffff)?.destination == nil,
              "an opaque background matching the tinted label cannot hide a seek")
        sample.x = 115
        check(scene.elements[0].buttonLayout(sample,glyphs:glyphs,stage:stage)?.destination == nil,
              "offscreen label leaves no clickable strip")
        sample.x = 0
        sample.text = "  "
        check(scene.elements[0].buttonLayout(sample,glyphs:glyphs,stage:stage)?.destination == nil &&
              scene.elements[0].buttonLayout(sample,glyphs:CGSize(width:5000,height:1),stage:stage) == nil,
              "no blank label or oversized surface can be a target")
    }
    do {
        typealias Target = BulletHitMap.Button
        let map = BulletHitMap()
        let revision = UUID(),scene = UUID(),point = CGPoint(x:60,y:55)
        let size = CGSize(width:300,height:160)
        guard let owner = map.replaceWindow(visibleItemCount:2) else { throw Failure("无弹幕窗口") }
        let rect = CGRect(x:30,y:30,width:130,height:50)
        let low = Target(scene:scene,node:0,rect:rect,start:1,end:3,milliseconds:0)
        let high = Target(scene:scene,node:1,rect:rect,start:1,end:3,milliseconds:21250)
        func publish(_ rows:[Target],_ frame:UInt64) {
            map.publishButtons(rows,media:2,issued:frame,revision:revision,size:size,owner:owner)
        }
        let cover = Target(scene:scene,node:2,rect:rect,start:1,end:3,milliseconds:nil)
        publish([low,cover],0)
        check(map.captureButton(point,at:2,revision:revision,size:size) == nil,
              "a noninteractive upper layer must not forward taps to an obscured button")
        let cropped = Target(scene:scene,node:3,rect:CGRect(x:290,y:50,width:80,height:40),start:1,end:3,
                             milliseconds:300,label:CGRect(x:310,y:60,width:40,height:20))
        publish([cropped],1)
        check(map.captureButton(CGPoint(x:295,y:65),at:2,revision:revision,size:size) == nil,
              "padding alone after cropping cannot seek")
        publish([low,high],2)
        guard let held = map.captureButton(point,at:2,revision:revision,size:size) else { throw Failure("未命中 BAS 按钮") }
        func confirm(_ end:CGPoint,now:Double = 2,duration:Double = 60) -> Double? {
            guard case .seek(let value)? = map.confirmButton(held,point:end,at:now,revision:revision,
                                                               size:size,duration:duration) else { return nil }
            return value
        }
        check(confirm(point) == 21.25,"the topmost painted button wins")
        check(confirm(CGPoint(x:69,y:55)) == nil && !held.accepts(CGPoint(x:60,y:64)),"drag slop cancels a tap even inside the rect")
        check(confirm(point,duration:21.25) == nil && confirm(point,duration:.nan) == nil,
              "only an in-range time on the current video can be selected")
        check(confirm(point,now:2.6) == nil && map.captureButton(point,at:2,revision:UUID(),size:size) == nil &&
              map.captureButton(point,at:2,revision:revision,size:.zero) == nil,"stale, resized and replaced frames cannot seek")
        publish([low],3)
        publish([low,high],1)
        check(confirm(point) == nil,"a late canvas cannot restore an obscured button")
        publish([],4)
        check(map.currentButton(held,revision:revision,size:size) && !map.currentButton(held,revision:revision,size:.zero),
              "a confirmed release survives double-tap arbitration only in its original viewport")
        check(map.captureButton(point,at:2,revision:revision,size:size) == nil,"the first empty frame clears old targets")
        publish([high],5)
        _ = map.replaceWindow(visibleItemCount:2)
        publish([high],6)
        check(confirm(point) == nil && !map.currentButton(held,revision:revision,size:size),
              "old owner cannot reactivate a touch")
    }
    // BasScenePainter.transform and BasTimeline: BAS text only, never mode 7.
    do {
        let script = #"""
        def text T(rx=10 ry=15){rotateX=rx rotateY=ry content="倾斜"}
        let a=T(20,30)
        set a {rotateX=60 rotateY=-30 rotateZ=90} 2s
        """#
        let rows = try Danmaku.parse(Data(entry(860,script,mode:9)))
        guard let label = rows.first?.bas?.elements.first else { throw Failure("BAS 三维文字测试数据无效") }
        let middle = label.frame(1000,width:200,height:100,stage:200)
        check(middle?.rotateX == 40 && middle?.rotateY == 0 && middle?.degrees == 45,
              "three axes from one set coexist and interpolate from bound values")
        check(label.frame(2000,width:200,height:100,stage:200) == nil &&
              label.frame(0,width:200,height:100,stage:200)?.rotateY == 30,
              "a reverse seek restores the source angle and the end stays exclusive")
        let overlap = BasScene.parse(#"def text t{} set t {x=80 scale=2 alpha=0} 2s set t {rotateY=120} 2s"#)
        let next = overlap?.elements.first?.frame(1000,width:200,height:100,stage:200)
        check(next?.x == 0 && next?.scale == 1 && next?.rotateY == 60 && next?.alpha == 0.5,
              "later tilt replaces overlapping spatial channels while retaining alpha")
        let order = BasScene.parse(#"""
        def text first {zIndex=1}
        def text outer {zIndex=-2}
        def text last {zIndex=1}
        def text child {parent=outer zIndex=2}
        def text low {parent=outer zIndex=-8}
        set first {zIndex=-5 rotateX=45} 1s
        """#)
        check(order?.roots == [1,0,2] && order?.elements.dropFirst().first?.children == [4,3] &&
              order?.elements.first?.events.map(\.key) == ["rotateX"],
              "zIndex is fixed, stable for equal siblings, and children stay in their own parent")
        let invalid = [#"def text a {rotateX=1s}"#,#"def text a {rotateY="45"}"#,
                       #"def text a {rotateX=-100001}"#,#"def text a{} set a {rotateY=1e100} 1s"#,
                       #"def path p {d="M0 0L5 2" rotateY=30}"#]
        check(invalid.allSatisfy { BasScene.parse($0) == nil },
              "tilt keeps unit, numeric, finite, range and type checks")
    }
    do {
        typealias World = BasScene.World
        typealias Frame = BasScene.Element.Frame
        let stage = CGRect(x:10,y:20,width:200,height:100)
        let ink = CGRect(x:0,y:0,width:40,height:20)
        func pose(_ x:Double,_ y:Double,rx:Double = 0,ry:Double = 0,rz:Double = 0,scale:Double = 1) -> Frame {
            Frame(x:x,y:y,scale:scale,alpha:1,rotateX:rx,rotateY:ry,degrees:rz,font:24,color:0xffffff,text:"A")
        }
        func near(_ point:CGPoint?,_ x:Double,_ y:Double) -> Bool {
            guard let point else { return false }
            return abs(Double(point.x)-x) < 0.000001 && abs(Double(point.y)-y) < 0.000001
        }
        let flat = World().placing(pose(100,50,rz:90,scale:2),box:ink.size,anchorX:0.5,anchorY:0.5)
        let plane = flat.screen(stage:stage,ink:ink)
        check(plane?.cost == 1 && plane?.affine != nil && near(plane?.point(20,10),110,70) &&
              near(plane?.point(21,10),110,72),"flat nodes retain anchor, rotation, scale and viewport offset")
        let tilt = World().placing(pose(100,50,ry:60),box:ink.size,anchorX:0,anchorY:0)
        let screen = tilt.screen(stage:stage,ink:ink)
        let lowAngle = World().placing(pose(100,50,ry:1),box:ink.size,anchorX:0,anchorY:0)
        check(lowAngle.screen(stage:stage,ink:ink,displayScale:3) != nil &&
              lowAngle.screen(stage:stage,ink:CGRect(x:0,y:0,width:3000,height:32),displayScale:3) == nil &&
              lowAngle.screen(stage:stage,ink:CGRect(x:0,y:0,width:850,height:600),displayScale:3) == nil,
              "bound the physical side length and area of a 3x tilted text layer")
        check(lowAngle.screen(stage:stage,ink:ink,displayScale:.nan) == nil,
              "invalid rendering scale cannot allocate a projection filter")
        let d = 100.0/tan(27.5*Double.pi/180)
        let far = 1 + sqrt(300.0)/d
        check(screen?.affine == nil && (screen?.cost ?? 0) >= 4 && near(screen?.point(20,10),110+10/far,70+10/far),
              "positive Y rotation moves positive local x away from the camera")
        let child = tilt.placing(pose(20,10,ry:-60),box:ink.size,anchorX:0,anchorY:0)
        let nested = child.screen(stage:stage,ink:ink)
        check(near(nested?.point(0,0),110+10/far,70+10/far) && near(nested?.point(10,0),110+20/far,70+10/far),
              "counter-rotation restores the child orientation without losing the inherited depth")
        let pitch = World().placing(pose(100,50,rx:60),box:ink.size,anchorX:0,anchorY:0)
        let close = 1 - sqrt(300.0)/d
        check(near(pitch.screen(stage:stage,ink:ink)?.point(10,20),110+10/close,70+10/close),
              "positive X rotation brings positive local y toward the viewer")
        let edge = World().placing(pose(100,50,rx:90),box:ink.size,anchorX:0,anchorY:0)
        let crossed = CGRect(x:0,y:0,width:10,height:300)
        check(edge.screen(stage:stage,ink:ink) == nil && pitch.screen(stage:stage,ink:crossed) == nil &&
              pitch.screen(stage:.zero,ink:ink) == nil,"singular, camera-crossing and empty viewports skip drawing")
        check(tilt.screen(stage:stage,ink:CGRect(x:0,y:0,width:4096,height:2048)) == nil &&
              tilt.screen(stage:stage,ink:.infinite) == nil,"bound projected raster surfaces before adding a filter")
    }
    // BasTimelineTest and BasDanmakuFilterPolicyTest, including BPX styling.
    do {
        let branches = BasScene.parse(#"""
        def text T(owner="missing"){parent=owner content="child"}
        let a=T()
        def text b {parent=a content="descendant"}
        def text c {content="visible"}
        def path shape {d="M0 0L2 3"}
        let invalid=T("shape")
        let valid=T("c")
        """#)
        check(branches?.roots == [2,3] && branches?.elements.count == 6,
              "missing and non-text parents hide only their subtrees, without promoting them to roots")
        check(branches?.elements.first?.children == [1] && branches?.elements.dropFirst(2).first?.children == [5] &&
              branches?.content.contains("descendant") == true,
              "detached descendants and the visible branch retain their own parents and filter text")
        let cycle = "def text a {parent=b} def text b {parent=a} def text visible {}"
        let tooDeep = "def text t0 {} " + (1...7).map { "def text t\($0) {parent=t\($0-1)}" }.joined(separator:" ")
        check(BasScene.parse(cycle) == nil && BasScene.parse(tooDeep) == nil,
              "a valid sibling cannot excuse a parent cycle or excessive depth")

        let changed = BasScene.parse(#"""
        def text a {}
        set a {x=80 alpha=0.5} 2s
        set a {scale=0 rotateZ=90 color=0xff0000} 3s
        def path a {d="M0 0 L10 10"}
        """#)
        let frame = changed?.elements.first?.frame(1000,width:100,height:50,stage:100)
        check(changed?.duration == 3000 && changed?.elements.first?.events.map(\.key).sorted() == ["alpha","x"],
              "retyping retains the original timeline length and only legal path channels")
        check(frame?.x == 40 && frame?.scale == 1 && frame?.degrees == 0 && frame?.alpha == 0.75,
              "discard incompatible transforms before overlap resolution")
        check(changed?.colorful == true && changed?.isColorful(base:0xff0000,tint:0xffffff) == false,
              "source transition colors count until the plugin replaces them")
        let same = BasScene.parse(#"def text a {} set a {scale=3} 2s def text a {content="new"}"#)
        check(same?.elements.first?.frame(1000,width:100,height:50,stage:100)?.scale == 2,
              "same-type replacement preserves valid animations")

        let rule = try PaiRules(#"{"id":"bas.white","name":"white","type":"danmaku","rules":[{"field":"type","op":"eq","value":"9","action":"highlight","style":{"color":"ffffff"}}]}"#)
        func styled(_ id:Int,_ paint:String) throws -> Bullet {
            let script = "def path p {d=\"M0 0L10 10\" fillColor=0xff0000 " + paint + "}"
            let parsed = try Danmaku.parse(Data(entry(id,script,mode:9)))
            guard let raw = parsed.first,let row = rule.bullet(raw),row.basOverride == 0xffffff else {
                throw Failure("BAS 插件样式测试数据不可用")
            }
            return row
        }
        let outlined = try styled(854,"borderWidth=2 borderColor=0x102030")
        let transparent = try styled(855,"borderWidth=2 borderAlpha=0 borderColor=0x102030")
        let thin = try styled(856,"borderWidth=0 borderColor=0x102030")
        let white = try styled(857,"borderWidth=2 borderColor=0xffffff")
        let hiddenColors = BulletOptions(color:true,merge:false)
        check(hiddenColors.visible([outlined]).isEmpty && BulletOptions().visible([outlined]) == [outlined],
              "a white BPX fill cannot erase a visible authored colored border")
        check(hiddenColors.visible([transparent,thin,white]) == [transparent,thin,white],
              "transparent, zero-width and white borders stay visible after a white override")
    }
    // BasScriptParserTest / BasTimelineTest / BasDanmakuFilterPolicyTest.
    do {
        let script = #"def text blocked { content = "开头" x = 10% color = 0xffffff } set blocked { x = 50% color = 0x000000 } 1s then set blocked { content = "后续" alpha = 0 } 2s"#
        var wire:[UInt8] = [16,100,24,9,72,3]
        wire += message(7,Array(script.utf8))
        wire += message(6,Array("owner".utf8))
        let input = message(1,wire) + entry(73,script,mode:9)
        let special = try Danmaku.parse(Data(input),weighted:true)
        guard let row = special.first,let scene = row.bas,let node = scene.elements.first else {
            throw Failure("BAS fixture missing")
        }
        check(row.mode == 9 && row.start == 0.1 && row.weight == 3 && scene.duration == 3000 &&
              row.rawText == "开头\n后续","BAS retains visible text and protobuf metadata")
        let middle = node.frame(500,width:200,height:100,stage:200)
        let late = node.frame(2000,width:400,height:100,stage:400)
        let back = node.frame(500,width:400,height:100,stage:400)
        check(middle?.x == 60 && middle?.color == 0x808080 && late?.text == "后续" &&
              late?.alpha == 0.5 && back?.x == 120 && back?.text == "开头","BAS resize and backward seek resample RGB and position")
        let window = TimedDanmakuWindow([row]) { scene.window($0.start) }
        check(window.sample(at:0.09).items.isEmpty && window.sample(at:0.1).items.count == 1 &&
              window.sample(at:3.1).items.isEmpty && window.sample(at:2).items.count == 1 &&
              node.frame(3000,width:1,height:1,stage:1) == nil,"BAS does not inherit the mode 7 window shoulders")
        check(BulletOptions(words:"blocked",top:true,bottom:true,scroll:true).visible(special).count == 2 &&
              BulletOptions(words:"后续").visible(special).isEmpty &&
              BulletOptions(color:true).visible(special).isEmpty &&
              BulletOptions(advanced:false).visible(special).isEmpty,"BAS excludes commands from the filter and does not merge")
        var mine = row
        mine.isSelf = true
        check(BulletOptions(weight:4).visible([row,mine]) == [mine] &&
              BulletOptions(words:"uid:owner",weight:4).visible([mine]).isEmpty,
              "BAS self bypasses only the weight threshold")
        let path = #"def path shape { d = "M0,0L10,10Z" viewBox = "0 0 10 20" width = 50% fillColor = 0xff0000 }"#
        let xml = #"<i><d p="1,9,25,16777215,0,0,a,12">"# + path + "</d></i>"
        let vector = try Danmaku.parseXML(Data(xml.utf8))
        check(vector.first?.bas?.elements.first?.vector?.box?.height == 20 && vector.first?.bas?.duration == 4000 &&
              BulletOptions(color:true).visible(vector).isEmpty,"legacy BAS path and authored fill color")
        // 0.8.45 · BasScenePainter, PathParser and BasPathFrameTest.
        do {
            typealias Shape = BasScene.Vector
            let relative = Shape.makePath("m1 2 3 4h2v-1z l-2-1")
            check(relative?.currentPoint == CGPoint(x:-1,y:1),"relative moves, implicit lines and the close-point origin")
            let compact = Shape.makePath("M.5-.25 L1e1+2.5e-1")
            check(compact?.currentPoint == CGPoint(x:10,y:0.25),"numbers may touch a sign and use signed exponents")
            let curve = Shape.makePath("M0 0c2 0 4 2 6 2s4 2 6 2q3 2 6 0t6 0")
            var cubic:[CGPoint] = [],quad:[CGPoint] = []
            curve?.applyWithBlock { element in
                switch element.pointee.type {
                case .addCurveToPoint:cubic.append(element.pointee.points[0])
                case .addQuadCurveToPoint:quad.append(element.pointee.points[0])
                default:break
                }
            }
            check(cubic == [CGPoint(x:2,y:0),CGPoint(x:8,y:2)] &&
                  quad == [CGPoint(x:15,y:6),CGPoint(x:21,y:2)],"smooth relative cubic and quadratic controls reflect independently")
            let upper = Shape.makePath("M0 0 A10 10 0 0 1 20 0")
            let lower = Shape.makePath("M0 0 a2 2 0 00 20 0")
            check(abs((upper?.boundingBoxOfPath.minY ?? 0)+10) < 0.001 &&
                  abs((lower?.boundingBoxOfPath.maxY ?? 0)-10) < 0.001,"arc sweep, compact flags and radii correction")
            let rotated = Shape.makePath("M3 5 a16 6 30 1 1 12 3 16 6 -30 0 0 10 -2")
            check(rotated?.currentPoint == CGPoint(x:25,y:6),"rotated relative arc and implicit second destination")
            let degenerate = Shape.makePath("M0 0 A0 4 0 0 0 8 0 A2 2 0 1 1 8 0")
            check(degenerate?.currentPoint == CGPoint(x:8,y:0),"zero radius becomes a line and a repeated endpoint is a no-op")
            let malformed = ["","L1 1","M0 0L","M0 0A2 2 0 2 0 1 1","M0 0a2 2 0 01 1",
                             "M0 0,,1 1","M0 0z 1 1","M0 0h99999h2","M0 NaN","M1e999 0","M1e- 0",
                             "M0 0"+String(repeating:"h1",count:512),
                             "M0 0"+String(repeating:"a2 2 0 1 1 1 0",count:80),
                             "M0 0"+String(repeating:" ",count:8192)]
            check(malformed.allSatisfy { Shape.makePath($0) == nil },"reject invalid flags, numbers, separators and over-budget expanded paths")
            let longPath = Shape.makePath("M0 0"+String(repeating:"h1",count:511))
            if let longPath {
                let shape = Shape(path:longPath,box:nil)
                check(shape.cost(fill:true,stroke:true) == 16 && shape.cost(fill:false,stroke:false) == 0,
                      "frame budget charges both passes without rescanning the path")
            } else { check(false,"512-command path accepted") }
            if let natural = Shape.makePath("M-20 -4L10 -4") {
                let shape = Shape(path:natural,box:nil)
                let original = shape.layout(width:200,height:100)
                check(original?.size == CGSize(width:30,height:0) && original?.factor == 1 && original?.clip == false,
                      "a horizontal stroke retains its negative origin and ignores dimensions without a viewBox")
                let boxed = Shape(path:natural,box:CGRect(x:-5,y:2,width:20,height:10))
                let fitted = boxed.layout(width:100,height:100)
                check(fitted?.clip == true && fitted?.factor == 5 && fitted?.offset == CGPoint(x:25,y:15),
                      "centered meet transform accounts for nonzero viewBox origin")
                check(boxed.layout(width:nil,height:30)?.size == CGSize(width:60,height:30) &&
                      boxed.layout(width:60,height:nil)?.size == CGSize(width:60,height:30),
                      "one supplied dimension preserves aspect ratio")
                check(boxed.layout(width:0,height:nil) == nil && boxed.layout(width:.infinity,height:nil) == nil,
                      "invalid and unbounded layouts skip drawing")
            } else { check(false,"negative coordinates in an open path") }
            let authored = #"def path frame { d="M0 0a10 10 0 0 1 20 0" alpha=0 fillAlpha=0.25 borderAlpha=0.5 borderWidth=3 borderColor=0x102030 } set frame { alpha=1 } 2s"#
            if let part = BasScene.parse(authored)?.elements.first,let geometry = part.vector {
                let opacity = part.frame(1000,width:100,height:100,stage:100)?.alpha ?? -1
                let paint = BasScene.VectorPaint(part,tint:0xabcdef,opacity:opacity)
                check(paint.fill == 0xabcdef && paint.border == 0x102030 && paint.width == 3 && paint.drawsBorder,
                      "tint affects only fill and preserves independent authored border")
                check(paint.fillAlpha == 0.125 && paint.borderAlpha == 0.25 && geometry.segments >= 5,
                      "timeline opacity multiplies independent style alpha exactly once")
                check(part.frame(0,width:100,height:100,stage:100)?.alpha == 0 &&
                      part.frame(2000,width:100,height:100,stage:100) == nil,"path seek and exclusive end")
            } else { check(false,"BAS path with arc reaches retained geometry") }
        }
        let parallel = #"def text a { content = "A" duration = 3s } def text b { parent = a content = "B" } { set a { x = 100 alpha = 0.5 } 1s set a { y = 50 } 1s } then set b { fontSize = [5%, "ease"] } 2s"#
        let group = BasScene.parse(parallel)
        let first = group?.elements.first?.frame(500,width:200,height:200,stage:200)
        let child = group?.elements.last?.frame(1000,width:200,height:200,stage:200)
        check(group?.duration == 3000 && group?.roots == [0] && group?.elements.first?.children == [1] &&
              first?.x == 0 && first?.y == 25 && first?.alpha == 0.75 && child?.font == 10 &&
              group?.elements.first?.frame(1000,width:200,height:200,stage:200)?.alpha == 0.5,
              "parallel transforms use source order, retain other channels and compile before then")
        let steps = #"def text a { content = "\u5f39\x41" duration = 1m2s3ms } set a { x = [100,"steps(4)"] } 1s"#
        let timed = BasScene.parse(steps)
        check(timed?.duration == 62003 && timed?.content == "弹A" &&
              timed?.elements.first?.frame(499,width:100,height:100,stage:100)?.x == 25,"BAS escapes, ordered time components and per-property easing")
        var tinted = vector.first ?? row
        tinted.basOverride = 0xffffff
        check(BulletOptions(color:true).visible([tinted]) == [tinted],"explicit white replaces original BAS color for filtering")
        let manyLines = #"def text t { content = ""# + String(repeating:#"a\r"#,count:16) + #"" }"#
        let bad = [manyLines,#"def text a { parent = a }"#,#"def button a { target = seek { time = 1 } }"#,
                   #"def text a { x = 1e100 }"#,#"def text a { duration = 1s2m }"#,
                   #"def text a { rotateY = 100001 }"#,#"def path p { d = "https://example.invalid" }"#,
                   #"def text a { content = "安全" } run()"#,String(repeating:"{",count:1000),
                   #"def text a { } set a { x = 50 } 1s, "steps(1,jump-none)""#]
        check(bad.allSatisfy { BasScene.parse($0) == nil },"reject unsafe and unsupported BAS rows without partial execution")
        let fallback = try Danmaku.parse(Data(entry(20,bad[1],mode:9) + entry(21,"保留")))
        check(fallback.map(\.text) == ["保留"],"rejected mode 9 never appears as ordinary text")
        var allowance = BasScene.Budget()
        check(!allowance.admit(16385) && (0..<16).allSatisfy { _ in allowance.admit(16384) } &&
              !allowance.admit(1),"per-script and per-response decode limits")
    }
    var fixture = entry(9,"同文",likes:4)
    fixture += entry(10,"同文",user:"beta",likes:5)
    fixture += entry(9,"同文",likes:4)
    fixture += entry(0,"匿名") + entry(0,"匿名")
    fixture += entry(11,"自己的",mode:6)
    fixture += entry(12,#"[0,0,"1-0",4,"折线",30,0,336,219,2,1000,"true","","0","M0,0l100,0l0,100"]"#,mode:7)
    fixture += entry(13,"[0,0]",mode:7)
    fixture += entry(14,"ignored",mode:8)
    let parsed = try Danmaku.parse(Data(fixture))
    check(parsed.count == 7,"mode 7 survives the protobuf reader, invalid/script rows are skipped")
    let reverse = parsed.first { $0.id == "11" }
    check(reverse?.mode == 6 && reverse?.isSelf == true && reverse?.duplicateCount == 2,"wire metadata for reverse danmaku")
    let advanced = parsed.last?.advanced
    let middle = advanced?.position(at:2000)
    check(advanced?.startTimeMs == 1000 && advanced?.content == "折线" && advanced?.position(at:500).x == 0,"advanced row starts at its media timestamp and honors delay")
    check(abs((middle?.x ?? 0) - 100.0/672) < 0.0001 && abs((middle?.y ?? 0) - 50.0/438) < 0.0001,"quadratic easing respects path length")
    check(advanced?.alpha(at:4000) == 0 && advanced?.translationProgress(elapsedMs:4000) == 1,"advanced row finishes with final opacity")
    var cache = BulletWindow()
    let session = UUID()
    let identity = BulletWindow.Source(session:session,key:"A",cid:1,offline:false)
    cache.move(to:identity,time:360,duration:3600)
    let current = cache.next(now:1)!
    check(current.segment == 2 && current.allowXML && cache.next(now:2) == nil,"one initial anchor request precedes neighbors")
    let missing = cache.accept(current,rows:nil,now:2)
    check(!missing,"failed requests are not empty segments")
    let previous = cache.next(now:2)!
    cache.accept(previous,rows:parsed,now:2)
    let after = cache.next(now:3)!
    cache.accept(after,rows:[],now:3)
    check(cache.next(now:16.99) == nil && previous.segment == 1 && after.segment == 3,"healthy neighbors and empty results survive the retry interval")
    let retry = cache.next(now:17)!
    check(retry.segment == 2 && !retry.allowXML,"only the failed segment retries at 15 seconds")
    cache.accept(retry,rows:[],now:17)
    let rows = cache.rows
    check(rows.filter { $0.text == "同文" }.count == 2 && rows.filter { $0.id.isEmpty }.count == 2,"IDs deduplicate without deleting independent anonymous records")
    let merged = BulletOptions().visible(rows)
    let first = merged.first { $0.rawText == "同文" }
    check(first?.text == "同文 x2" && first?.likes == 9 && first?.id == "9" && first?.userID == "alpha","post-filter merge preserves the first identity and original text")
    check(rows.first?.text == "同文" && BulletOptions(merge:false).visible(rows) == rows,"disabling merging restores independent rows")
    let rules = DanmakuRules.appendUserHash("",userHash:"alpha")
    let afterBlock = BulletOptions(words:rules).visible(rows)
    check(afterBlock.first?.userID == "beta" && afterBlock.first?.text == "同文","blocking the first sender rebuilds the merge using raw rows")
    check(!Bullet(userID:"12abc").mine(12) && !Bullet(userID:"12").mine(12),"opaque hashes do not match numeric account IDs")
    check(!BulletOptions(advanced:false).visible(rows).contains { $0.mode == 7 },"advanced visibility is independent of the standard layer")
    let local = Bullet.confirmed(Wire(["dmid_str":"97"]),text:"本地",time:362,mode:1,size:25,color:0xffffff,uid:1)
    let inserted = cache.add(local,for:identity)
    let duplicate = cache.add(local,for:identity)
    check(inserted && !duplicate && cache.rows.last?.text == "『 本地 』","confirmed echo inserts once, including while paused")
    cache.move(to:identity,time:2500,duration:3600)
    let stale = cache.next(now:20)!
    cache.move(to:identity,time:360,duration:3600)
    let returned = cache.next(now:21)!
    let late = cache.accept(stale,rows:parsed,now:21)
    check(!late && cache.pending == returned,"A-B-A seek discards stale completions")
    cache.accept(returned,rows:[Bullet(start:362,text:"本地",id:"97")],now:22)
    check(cache.rows.count == 1 && cache.rows.first == local,"server echo and replaced local timeline replay once")
    let other = BulletWindow.Source(session:session,key:"B",cid:2,offline:true)
    cache.move(to:other,time:360,duration:900)
    let offline = cache.next(now:22)!
    check(!offline.allowXML && cache.rows.isEmpty && !cache.add(local,for:identity),"offline and different-CID sources cannot reuse old data")
    let xml = #"<i><d p="359.999,1,25,16777215,0,0,a,11">前</d><d p="360,5,18,7,0,0,b,12">后&amp;续</d><d p="720,6,25,7,0,0,c,13">第三</d><d p="1080,1,25,7">窗外</d></i>"#
    let legacy = try Danmaku.parseXML(Data(xml.utf8))
    check(legacy.count == 4 && legacy[1].text == "后&续" && legacy[1].userID == "b","legacy XML keeps IDs and exact boundaries")
    cache.move(to:identity,time:360,duration:1800)
    let xmlFirst = cache.next(now:24)!
    cache.accept(xmlFirst,rows:legacy,now:24,wholeVideo:true)
    check(cache.rows.map(\.id) == ["11","12","13"] && cache.next(now:25) == nil,"whole-video fallback is sliced into three disjoint segments")
    cache.move(to:identity,time:720,duration:1800)
    check(cache.rows.map(\.id) == ["12","13"],"window evicts the prior segment at exactly 720 seconds")
    check((try? Danmaku.parseXML(Data("<!DOCTYPE i><i/>".utf8))) == nil,"reject XML declarations with externally defined types")
    check(DanmakuSegmentWindow.index(positionMs:Double.greatestFiniteMagnitude) == Int.max,"extreme position never traps")
}
// Validate the actual request builder with synthetic roots, children and images.
do {
    let thread = Remark(Wire(["rpid_str":"1001","member":["uname":"主楼"],"replies":[
        ["rpid_str":"91","content":["message":"精选"]],
        ["rpid_str":"91","content":["message":"重复"]],
        ["content":["message":"无标识预览"]]
    ]]))!
    let child = Remark(Wire(["rpid_str":"2002","member":["uname":" Alice "]]))!
    let post = Subject(id:"123",type:1)
    let plain = try post.submission(" 正文 ",thread:nil,reply:nil,pictures:nil,sync:true)
    check(plain["message"] == "正文" && plain["sync_to_dynamic"] == "1" && plain["root"] == nil,"root comments may sync, without reply targets")
    let main = try post.submission(" 你好 ",thread:thread,reply:nil,pictures:nil,sync:true)
    check(main["parent"] == "1001" && main["root"] == "1001" && main["message"] == "你好" && main["sync_to_dynamic"] == nil,"a thread reply references the root twice")
    let childPost = try post.submission(" 你好 ",thread:thread,reply:child,pictures:"[]",sync:true)
    check(childPost["parent"] == "2002" && childPost["root"] == "1001" && childPost["message"] == " 回复 @Alice : 你好" && childPost["sync_to_dynamic"] == nil && childPost["pictures"] == "[]","nested reply sends the correct child prefix and root")
    check((try? post.submission("x",thread:nil,reply:child,pictures:nil,sync:false)) == nil,"an orphan reply cannot become a new top-level post")
    let fetched = ["1001","91","93","94"].compactMap { CommentPreview(Wire(["rpid":$0])) }
    let expanded = CommentPreview.merge(thread.previews,with:fetched,excluding:thread.id,limit:3)
    check(expanded.map(\.id) == ["91","inline-2","93"] && expanded.first?.content.body == "精选","server-selected preview comes first and excludes the root and duplicates")
    check(CommentPreview.merge(thread.previews,with:[],excluding:thread.id,limit:1).count == 2,"a missing supplement retains all server-selected replies")
    check(CommentPreview.target(limit:25,total:12,existing:0) == 10 && CommentPreview.target(limit:0,total:20,existing:0) == 1 && CommentPreview.target(limit:3,total:0,existing:0) == 0,"preview requests respect visible limits and totals")
}
// PlayerBackgroundPlaybackSessionTest and the session exceptions in MiniPlayerManager.
do {
    typealias Target = PlayerBackgroundChoices.Target
    typealias Exit = PlaybackExitBehavior
    let scope = HistoryScope(primary:42)
    let first = Media(Wire(["bvid":"BV1234567890","cid":1]))!
    var second = first
    second.cid = 2
    let a = Target(first,scope:scope)!
    let live = Target(Media(Wire(["roomid":12]),kind:.live),scope:scope)!
    var choices = PlayerBackgroundChoices()
    check(choices.selection(for:a) == nil && Target(first,scope:nil) == nil,"no session override without a scoped selection")
    choices.select(false,for:a)
    check(choices.selection(for:Target(second,scope:scope)) == false,"a temporary veto survives part changes in the same BV")
    second.bv = "BV0000000012"
    check(choices.selection(for:Target(second,scope:scope)) == nil && choices.selection(for:live) == nil,
          "video and live session choices cannot leak to other content")
    check(PlayerBackgroundChoices().selection(for:a) == nil &&
          choices.selection(for:Target(first,scope:HistoryScope(primary:42))) == nil,"another player or login does not inherit a selection")
    choices.select(true,for:live)
    choices.select(nil,for:a)
    check(choices.selection(for:a) == nil && choices.selection(for:live) == true,"restore the global value for only this video")
    choices.clear()
    check(choices.selection(for:live) == nil,"stopping the player clears retained temporary choices")
    choices.select(true,for:a)
    for room in 1...16 {
        choices.select(false,for:Target(Media(Wire(["roomid":room]),kind:.live),scope:scope)!)
    }
    check(choices.selection(for:a) == nil && choices.selection(for:live) == false,"keep only the last sixteen content entries")
    for mode in Exit.allCases {
        check(mode.applyingBackground(nil,storedMode:mode.miniMode) == mode,"a missing override follows global settings")
        let off = mode.applyingBackground(false,storedMode:mode.miniMode)
        check(off == .stop && !off.automaticPicture && !off.allowsMini(active:true,navigating:false,explicit:false),
              "temporary off vetoes background audio and automatic windows")
        check(off.keepAudio(pictureActive:true,pictureRequested:false) && off.allowsMini(active:true,navigating:false,explicit:true),
              "temporary off does not cancel a manual window")
        let on = mode.applyingBackground(true,storedMode:mode.miniMode)
        check(on == (mode == .stop ? .audio : mode),"temporary on preserves the existing navigation choice")
    }
    let legacy = Exit.stop.applyingBackground(true,storedMode:.both)
    check(legacy.automaticPicture && !legacy.allowsMini(active:true,navigating:false,explicit:false),
          "a temporary opt-in restores a configured system PiP transition without overriding stop on back")
}

// PlaybackConsolidatedPolicyTest and BackgroundPlaybackPolicyTest.
do {
    typealias Exit = PlaybackExitBehavior
    check(Exit.resolve(stop:nil,audio:nil,mode:nil) == .stop,"new installations stop on exit")
    check(Exit.resolve(stop:nil,audio:nil,mode:99) == .stop,"unrecognized mode alone never opts into background playback")
    check(Exit.resolve(stop:nil,audio:nil,mode:1) == .mini && Exit.resolve(stop:nil,audio:nil,mode:3) == .both,
          "legacy mini-only installations keep their effective background defaults")
    check(Exit.resolve(stop:false,audio:nil,mode:nil) == .audio && Exit.resolve(stop:nil,audio:false,mode:2) == .stop,
          "restore the old values for missing individual switches")
    let mapped:[Exit] = [.audio,.mini,.picture,.both]
    for stop in [true,false] {
        for audio in [true,false] {
            for mode in 0...3 {
                let actual = Exit.resolve(stop:stop,audio:audio,mode:mode)
                let wanted:Exit = stop || !audio ? .stop : mapped[mode]
                check(actual == wanted,"exit behavior maps both vetoes and all four legacy window settings")
                check(actual.automaticPicture == (wanted == .picture || wanted == .both),
                      "only system modes request automatic system picture")
                check(actual.allowsMini(active:true,navigating:false,explicit:false) == (wanted == .mini || wanted == .both),
                      "audio in background alone does not take over navigation back")
                check(actual.allowsMini(active:true,navigating:false,explicit:true) &&
                      !actual.allowsMini(active:true,navigating:true,explicit:true) &&
                      !actual.allowsMini(active:false,navigating:false,explicit:true),
                      "manual mini needs an active session and cannot follow a new video")
                check(actual.keepAudio(pictureActive:false,pictureRequested:false) == (wanted != .stop) &&
                      actual.keepAudio(pictureActive:true,pictureRequested:false) &&
                      actual.keepAudio(pictureActive:false,pictureRequested:true),
                      "manual picture has ownership independently of the background switch")
            }
        }
    }
    let domain = "BiliPai.Tests.Exit." + UUID().uuidString
    if let settings = UserDefaults(suiteName:domain) {
        defer { settings.removePersistentDomain(forName:domain) }
        check(Exit.read(settings) == .stop,"no keys start in the upstream stop mode")
        settings.set(2,forKey:Exit.modeKey)
        check(Exit.read(settings) == .picture && settings.object(forKey:Exit.audioKey) == nil &&
              settings.object(forKey:Exit.stopKey) == nil,"opening exit settings must not rewrite missing legacy keys")
        settings.set("1",forKey:Exit.modeKey)
        settings.set("YES",forKey:Exit.audioKey)
        settings.set("NO",forKey:Exit.stopKey)
        check(Exit.read(settings) == .mini,"launch argument string values keep the selected mini mode")
        for choice in Exit.allCases {
            choice.write(to:settings)
            let reopened = UserDefaults(suiteName:domain)!
            check(Exit.read(reopened) == choice && reopened.bool(forKey:Exit.stopKey) == (choice == .stop) &&
                  reopened.bool(forKey:Exit.audioKey) == choice.background && reopened.integer(forKey:Exit.modeKey) == choice.miniMode.rawValue,
                  "each of the five options writes one consistent legacy triple")
            let data = try ConfigProfile.make(reopened)
            let result = try ConfigProfile.inspect(data)
            check(result[Exit.audioKey] as? Bool == choice.background && result[Exit.stopKey] as? Bool == (choice == .stop) &&
                  result[Exit.modeKey] as? Int == choice.miniMode.rawValue,"exit mode round-trips through settings backup")
        }
    } else { check(false,"exit settings suite unavailable") }
    let partial = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"miniPlayerMode":3}}}"#.utf8))
    check(partial[Exit.stopKey] as? Bool == false && partial[Exit.audioKey] as? Bool == true &&
          partial[Exit.modeKey] as? Int == 3,"legacy mini-only imports avoid merging with a previous stop veto")
    let unrelated = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerHeat":true}}}"#.utf8))
    check(unrelated[Exit.modeKey] == nil && unrelated[Exit.audioKey] == nil &&
          unrelated[Exit.stopKey] == nil,"unrelated backups cannot reset the current playback mode")
}

do {
    for option in MiniPlayerMode.allCases {
        func mini(_ manual:Bool,_ enabled:Bool = true,_ leaving:Bool = false,
                  _ stop:Bool = false,_ background:Bool = true) -> Bool {
            option.allowsMini(active:enabled,navigating:leaving,stop:stop,background:background,explicit:manual)
        }
        check(mini(false) == (option == .inApp || option == .both),"auto mini is opt-in per mode")
        check(mini(true,true,false,true,false) && !mini(true,false) && !mini(true,true,true),"explicit mini requires an owner and cannot follow the next video")
        check(!mini(false,true,false,true) && !mini(false,true,false,false,false),"no automatic mini with either exit veto")
        check(option.allowsSystem(active:true,stop:false,background:true) == (option == .system || option == .both) &&
              !option.allowsSystem(active:true,stop:true,background:true) && !option.allowsSystem(active:false,stop:false,background:true) &&
              !option.allowsSystem(active:true,stop:false,background:false),"automatic PiP eligibility")
    }
    let first = UUID(),next = UUID(),a = UUID(),b = UUID()
    var seat = VideoSeat()
    check(!seat.ownsDetail,"no ambient output for a detached player")
    seat.enter(first)
    check(seat.ownsDetail,"detail owns ambient video output")
    check(seat.leave(first,to:a) && !seat.leave(first,to:nil),"duplicate disappear cannot stop mini")
    check(!seat.ownsDetail,"floating handoff cannot keep the ambient output")
    check(!seat.take(b,detail:nil) && seat.take(a,detail:next) && !seat.take(a,detail:nil),"restore consumes exactly one owner")
    check(seat.ownsDetail,"restore re-enables ambient output on the detail seat")
    check(!seat.leave(first,to:a) && seat.leave(next,to:b) && !seat.take(a,detail:nil),"late close after re-entering mini has no effect")
    check(seat.take(b,detail:nil) && seat == VideoSeat(),"close releases the active seat")
    let screen = CGSize(width:390,height:844)
    let phone = MiniLayout(screen:screen,aspect:16.0/9,requested:nil)
    check(phone.dock(CGPoint(x:84,y:132)) == CGPoint(x:12,y:132) &&
          phone.dock(CGPoint(x:85,y:132)) == CGPoint(x:158,y:132),"mini snap to the closest edge with right midpoint tie")
    var motion = MiniMotion()
    motion.begin(CGPoint(x:215,y:445),at:1)
    motion.drag(CGPoint(x:212,y:442),at:1.01)
    check(!motion.active,"mini tiny movement stays a tap")
    motion.drag(CGPoint(x:195,y:435),at:1.04)
    motion.drag(CGPoint(x:175,y:425),at:1.08)
    check(motion.offset == CGSize(width:-40,height:-20) &&
          abs(motion.springVelocity(distance:-100) - 5) < 0.001,"mini velocity uses window motion and preserves direction")
    motion.pinch(80,limits:0.75...1.5)
    motion.pinch(160,limits:0.75...1.5)
    check(motion.resizing && motion.zoom == 1.5 && motion.springVelocity(distance:40) == 0,
          "mini pinch cancels drag velocity and caps the size")
    motion.pinch(128,limits:0.75...1.5)
    check(abs(motion.zoom - 1.2) < 0.001,"mini pinch can reverse directly from the limit")
    motion.releasePair()
    motion.drag(CGPoint(x:-40,y:100),at:1.5)
    check(motion.resizing && motion.offset == CGSize(width:-40,height:-20),"mini pinch owns the remaining finger")
    motion.pinch(40,limits:0.75...1.5)
    check(abs(motion.zoom - 1.2) < 0.001,"mini new finger establishes a fresh span")
    motion.pinch(5,limits:0.75...1.5)
    check(motion.zoom == 0.75,"mini pinch clamps the lower size")
    motion = MiniMotion()
    motion.begin(CGPoint(x:100,y:100),at:2)
    motion.drag(CGPoint(x:120,y:140),at:2.02)
    motion.drag(CGPoint(x:120,y:140),at:2.30)
    check(motion.active && !motion.resizing && motion.springVelocity(distance:12) == 0,
          "mini stopped drag carries no stale fling speed")
    motion = MiniMotion()
    motion.begin(CGPoint(x:100,y:100),at:3)
    motion.drag(CGPoint(x:135,y:100),at:3.02)
    for step in 1...12 {
        motion.drag(CGPoint(x:135,y:100 + step*4),at:3.02 + Double(step)*0.02)
    }
    check(motion.velocity.width == 0 && abs(motion.velocity.height-200) < 0.001,
          "vertical samples expire the earlier horizontal fling independently")
    motion.pinch(40,limits:0.75...1.5)
    check(motion.velocity == .zero,"a second finger clears both axes before release")
    let flick = phone.release(CGPoint(x:14,y:400),velocity:CGSize(width:600,height:-300),scale:3,armed:nil)
    check(flick.target == CGPoint(x:158,y:334) && flick.stash == nil &&
          flick.initial.width > 0 && flick.initial.height > 0,
          "projected release crosses the midpoint and carries vertical travel")
    let wall = phone.release(CGPoint(x:12,y:62),velocity:CGSize(width:-200,height:-2400),scale:2,armed:nil)
    check(wall.target == CGPoint(x:12,y:62) && wall.initial == .zero && wall.stash == nil,
          "outward motion at the top left does not spring through the wall")
    let left = phone.release(CGPoint(x:48,y:420),velocity:CGSize(width:-1500,height:80),scale:3,armed:nil)
    let right = phone.release(CGPoint(x:130,y:420),velocity:CGSize(width:1350,height:-100),scale:3,armed:nil)
    check(left.stash == .left && right.stash == .right && left.initial == .zero,
          "fast outward horizontal flings near either edge stash the card")
    let verticalFling = phone.release(CGPoint(x:20,y:200),velocity:CGSize(width:-1800,height:1600),scale:3,armed:nil)
    check(verticalFling.stash == nil && verticalFling.target == CGPoint(x:12,y:508),
          "physical pixel speed cap and diagonal dominance prevent a false edge stash")
    let middle = phone.release(CGPoint(x:85,y:200),velocity:CGSize(width:-1600,height:20),scale:3,armed:nil)
    check(middle.stash == nil && middle.target.x == 12,"an outward flick far from both edges only docks")
    let invalidFling = phone.release(CGPoint(x:50,y:200),velocity:CGSize(width:CGFloat.nan,height:CGFloat.infinity),
                                     scale:Double.nan,armed:nil)
    check(invalidFling.target == CGPoint(x:12,y:200) && invalidFling.initial == .zero,
          "invalid release velocities fall back to nearest-edge docking")
    let armed = phone.release(CGPoint(x:12,y:200),velocity:CGSize(width:1500,height:0),scale:2,armed:.left)
    check(armed.stash == .left && armed.initial == .zero,"an already armed edge takes priority over velocity")
    check(phone.preview(11) == nil && phone.preview(-2)?.side == .left &&
          phone.preview(-2)?.progress == 0.5 && phone.preview(190)?.progress == 1,
          "edge preview has a quiet zone and saturates at the pull threshold")
    let parked = CGPoint(x:12,y:256)
    check(phone.restore(.left,handleY:phone.handleOrigin(parked)) == parked &&
          phone.restore(.right,handleY:phone.maxHandleY).y == phone.maxY &&
          phone.restore(.left,handleY:-200).y == phone.minY,"handle restoration preserves center within safe bounds")
    check(MiniLayout.pullToRestore(.left,dx:28) && !MiniLayout.pullToRestore(.right,dx:28) &&
          MiniLayout.pullToRestore(.right,dx:-28) && !MiniLayout.pullToRestore(.left,dx:27.9),
          "pulling inward by 28 points restores the handle on either side")
    check(phone.width == 220 && phone.height == 123.75 && phone.seek && phone.expand && phone.close && !phone.headerPlay,"phone transport layout")
    check(phone.minWidth == 168 && phone.maxWidth == 366 && phone.clamp(nil) == CGPoint(x:158,y:608.25),"phone resize and bottom-right entry")
    check(phone.clamp(CGPoint(x:-12,y:-20)) == CGPoint(x:12,y:62) &&
          phone.clamp(CGPoint(x:5000,y:5000)) == phone.clamp(nil),"drag remains clear of top and bottom controls")
    check(phone.stash(12,previous:nil) == nil && phone.stash(-16,previous:nil) == .left &&
          phone.stash(-7,previous:.left) == .left && phone.stash(-6,previous:.left) == nil &&
          phone.stash(186,previous:nil) == .right && phone.stash(.nan,previous:.right) == nil,"edge pull uses hysteresis")
    let vertical = MiniLayout(screen:screen,aspect:9.0/16,requested:nil)
    check(vertical.height == 201.5 && vertical.close && !vertical.expand && vertical.bottom && !vertical.seek,"portrait keeps minor actions in the menu")
    let compact = MiniLayout(screen:screen,aspect:2.5,requested:100)
    check(compact.width == 168 && compact.headerPlay && !compact.bottom && !compact.expand,"short player merges transport into first row")
    let wide = MiniLayout(screen:CGSize(width:1024,height:800),aspect:.nan,requested:.infinity)
    check(wide.width == 300 && wide.radius == 17 && wide.handleWidth == 42,"tablet defaults and invalid inputs")
    let landscape = MiniLayout(screen:CGSize(width:844,height:390),aspect:0.2,requested:2000)
    check(landscape.height <= 196.001 && abs(landscape.width / landscape.height - 0.45) < 0.0001,"rotation fits portrait output")
}
do {
    for option in MiniPlayerMode.allCases {
        check(option.preferSystem(supported:true) == (option == .system || option == .both) &&
              !option.preferSystem(supported:false),"PiP preference degrades to mini on unsupported devices")
    }
    func restorePicture(_ current:Bool = true,_ authorized:Bool = true,_ visible:Bool = true,
                        _ busy:Bool = false,_ other:Bool = false) -> PictureReturn {
        PictureReturn.target(current:current,authorized:authorized,attached:visible,restoring:busy,otherPresentation:other)
    }
    check(restorePicture() == .keep && restorePicture(true,true,false) == .rebuild,"only detached players need a new detail")
    check(restorePicture(false) == .refuse && restorePicture(true,false) == .refuse,"stale PiP must not cross accounts")
    for away in [false,true] {
        for enabled in [false,true] {
            for stop in [false,true] {
                check(PictureReturn.pauseAfterFailure(backgrounded:away,background:enabled,stop:stop) ==
                      (away && (stop || !enabled)),"system window refusal respects background preference")
            }
        }
    }
    check(restorePicture(true,true,false,true) == .refuse && restorePicture(true,true,false,false,true) == .refuse,"an existing presentation blocks duplicate returns")
}
do {
    func response(_ ids:[Int],_ offered:[Int]) throws -> Streams {
        let formats = offered.map { ["quality":$0,"need_vip":$0 == 112] as [String:Any] }
        let tracks = ids.map { ["id":$0,"codecid":7,"baseUrl":"https://example.com/\($0).m4s","codecs":"avc1"] as [String:Any] }
        return try Streams(Wire(["support_formats":formats,"cur_language":"zh","dash":[
            "duration":90,"video":tracks,"audio":[["id":30280,"baseUrl":"https://example.com/first-audio.m4s"]]
        ]]))
    }
    if var request = Media(Wire(["bvid":"BV1xx411c7mD","aid":1,"cid":42,"title":"预取检查"])) {
        request.cid = 42
        var other = request
        check(Streams.matchesInitial(request,other),"same BV and part can reuse the speculative response")
        other.bv = "BV1xx411c7mE"
        check(!Streams.matchesInitial(request,other),"same CID on another BV is not a match")
        other = request
        other.cid += 1
        check(!Streams.matchesInitial(request,other),"different part cannot use the speculative response")
        other = request
        other.episode = 9
        check(!Streams.matchesInitial(request,other),"a redirected episode must use the series endpoint")
    } else { check(false,"invalid speculative response fixture") }
    let base = try response([120,80],[129,120,112,80,64])
    check(Streams.initialQuality(16) == 16 && Streams.initialQuality(32) == 32 &&
          Streams.initialQuality(80) == 129 && Streams.initialQuality(0) == 129,"request the directory except for low-quality preferences")
    check(base.vipQualities == [112] && base.choices.map(\.id) == [120,80],"server flags mark premium tiers but cannot create a route")
    check(base.supplement(target:80) == .background(112) && base.supplement(target:127) == .background(112) &&
          base.supplement(target:0) == .background(112),"playable SDR does not wait for the missing lower tier")
    check(base.supplement(target:112) == .beforeStart(112) && base.supplement(target:64) == .beforeStart(112) &&
          base.supplement(target:32) == .none,"wait only for requested unavailable lower qualities")
    let complete = try response([80,64],[129,120,80,64])
    check(complete.supplement(target:129) == .none,"never query inaccessible higher tiers")
    let hdr = try response([129],[129,120,80])
    check(hdr.supplement(target:127) == .beforeStart(120) && hdr.supplement(target:80) == .beforeStart(120),"HDR-only needs SDR before selecting a track")
    let supplement = try Streams(Wire(["cur_language":"en","dash":["duration":42,"video":[
        ["id":120,"codecid":7,"codecs":"avc1","baseUrl":"https://example.com/repeated"],
        ["id":112,"codecid":7,"codecs":"avc1","baseUrl":"https://example.com/avc"],
        ["id":112,"codecid":12,"codecs":"hev1","backupUrl":["https://example.com/hevc"]],
        ["id":64,"codecid":7,"codecs":"avc1","baseUrl":""]
    ]]]),available:[.avc,.hevc])
    let richer = base.addingVideos(supplement)
    check(richer.choices.map(\.id) == [120,112,80] && richer.variants.filter({ $0.id == 112 }).count == 2 &&
          richer.select(120).url == base.select(120).url,"merge by quality and codec, prefer initial URL and reject empty URLs")
    check(richer.sounds == base.sounds && richer.duration == 90 && richer.language == "zh" &&
          richer.response == base.response && richer.supplement(target:80) == .none,"preserve response, audio and language, no second supplement")
    let invalidTracks = try Streams(Wire(["support_formats":[["quality":80]],"dash":["video":[
        ["id":0,"codecs":"avc1","baseUrl":"https://example.com/invalid"],
        ["id":-1,"codecs":"avc1","baseUrl":"https://example.com/invalid2"],
        ["id":120,"codecs":"av01","baseUrl":"https://example.com/av1"]
    ]]]),available:[.av1,.avc])
    check(invalidTracks.choices.map(\.id) == [120] && invalidTracks.compatible(with:[.avc]) == nil,
          "nonpositive DASH tiers never qualify as a compatible video")
    check(invalidTracks.addingVideos(complete).compatible(with:[.avc])?.select(129).id == 80,
          "select only real lower tiers after filtering unsupported AV1")
    let onlyDolby = try Streams(Wire(["support_formats":[["quality":80]],"dash":["video":[
        ["id":126,"codecs":"dvh1","baseUrl":"https://example.com/dv"]
    ]]]),available:[.dolby])
    check(onlyDolby.compatible(with:[.avc]) == nil &&
          onlyDolby.addingVideos(complete).compatible(with:[.avc])?.choices.map(\.id) == [80,64],"supplement unsupported Dolby with playable SDR")
}
private func checkBluetoothPlaybackResume() throws {
    typealias Resume = BluetoothPlaybackResume
    let scope = HistoryScope(primary:42)
    let target = Resume.Target(media:"sample:1",owner:scope,player:UUID(),pair:UUID())
    func ready(_ from:Resume.Route = .media,_ to:Resume.Route = .other,
               enabled:Bool = true,active:Bool = true,live:Bool = false,position:Double = 14) -> Resume {
        var value = Resume()
        value.disconnected(previous:from,current:to,enabled:enabled,active:active,live:live,
                           target:target,now:5,position:position,revision:2)
        return value
    }
    func consume(_ key:Resume.Target? = nil,now:Double = 6,position:Double = 14,
                 revision:UInt = 2,seekable:Bool = true,enabled:Bool = true,
                 route:Resume.Route = .other) -> Resume.Plan? {
        var value = ready(position:position)
        return value.consume(target:key ?? target,enabled:enabled,route:route,now:now,
                             position:position,revision:revision,seekable:seekable)
    }
    check(ready().pending && !ready(.other).pending && !ready(.call).pending && !ready(.unknown).pending,
          "only a lost Bluetooth media output arms a resume")
    check(!ready(.media,.media).pending && !ready(.media,.call).pending && !ready(.media,.unknown).pending,
          "call, handoff and indeterminate routes are not disconnects")
    check(!ready(active:false).pending && !ready(live:true).pending && !ready(enabled:false).pending &&
          !ready(position:.nan).pending,"no rewind for a paused session, live stream or invalid event")
    check(consume(now:605)?.rewind == 11.5 && consume(now:605.001) == nil && consume(now:4) == nil &&
          consume(now:.infinity) == nil,"ten minute monotonic window includes its boundary")
    check(consume(position:3)?.rewind == 0.5 && consume(position:2.999) == Resume.Plan(rewind:nil) &&
          consume(seekable:false) == Resume.Plan(rewind:nil),"early or unseekable playback fades without a jump")
    check(consume(enabled:false) == nil && consume(route:.call) == nil && consume(route:.media)?.rewind == 11.5,
          "recheck settings and route on the actual user resume")
    for replacement in [
        Resume.Target(media:"sample:2",owner:scope,player:target.player,pair:target.pair),
        Resume.Target(media:target.media,owner:HistoryScope(primary:42),player:target.player,pair:target.pair),
        Resume.Target(media:target.media,owner:scope,player:UUID(),pair:target.pair),
        Resume.Target(media:target.media,owner:scope,player:target.player,pair:UUID())
    ] {
        check(consume(replacement) == nil,"do not apply an old route ticket after an item, login or track replacement")
    }
    var once = ready()
    check(once.consume(target:target,enabled:true,route:.other,now:6,position:14,revision:2,seekable:true)?.rewind == 11.5 &&
          once.consume(target:target,enabled:true,route:.other,now:7,position:14,revision:2,seekable:true) == nil,
          "the explicit command and native observer cannot rewind twice")
    var early = ready(position:2.95)
    check(early.consume(target:target,enabled:true,route:.other,now:6,position:3.05,revision:2,seekable:true,nativeRate:1)
          == Resume.Plan(rewind:nil),"one native observation cannot move an early disconnect past the three-second threshold")
    var fast = ready(position:10)
    check(fast.destination == 7.5 && fast.consume(target:target,enabled:true,route:.media,now:6,position:11.28,
          revision:2,seekable:true,nativeRate:8)?.rewind == 7.5 && fast.destination == nil,
          "the first 8x native tick still rewinds from the disconnect, not from a later sample")
    var movedBack = ready(position:10)
    check(movedBack.consume(target:target,enabled:true,route:.media,now:6,position:9.4,revision:2,seekable:true,nativeRate:8)
          == Resume.Plan(rewind:nil),"high speed never masks a backward native scrub")
    var scrub = ready()
    check(scrub.consume(target:target,enabled:true,route:.other,now:7,position:26,revision:2,seekable:true) == Resume.Plan(rewind:nil)
          && consume(revision:3) == Resume.Plan(rewind:nil),"manual seeks override the rewind")
    var fade = Resume.Fade()
    check(fade.advance(now:0,running:false) == 0 && fade.advance(now:9,running:true) == 0,"mute until audio advances")
    var gain:Float = 0
    for step in 1...10 { gain = fade.advance(now:9+Double(step)*0.016,running:true) }
    check(abs(gain-0.75) < 0.001 && fade.advance(now:12,running:false) == gain &&
          fade.advance(now:15,running:true) == gain,"quadratic half ramp and rebuffering pause")
    check(PlayerMuteSession.gain(0.4,fade:0.5*gain,temporaryMute:true) == 0 &&
          abs(PlayerMuteSession.gain(0.4,fade:0.5*gain,temporaryMute:false)-0.15) < 0.001,
          "the fade cannot raise the user level or override a segment mute")
    for step in 1...11 { gain = fade.advance(now:15+Double(step)*0.016,running:true) }
    check(gain == 1,"fade ends at unity")
    let settings = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"bluetoothDisconnectRewindEnabled":false}}}"#.utf8))
    check(settings[Resume.key] as? Bool == false,"opt out survives profile import")
}
try checkBluetoothPlaybackResume()
do {
    for mode in MediaButtonMode.allCases {
        for next in [false,true] {
            let step = MediaButtonMode.Step.skip(next ? 15 : -15)
            check(mode.step(next:next,hasTrack:true,live:true) == .track,"live uses queue, not timed seeks")
            check(mode.step(next:next,hasTrack:false,live:true) == .unavailable,"live without adjacent track")
            check(mode.step(next:next,hasTrack:true,live:false) == (mode == .seek ? step : .track),"queue has adjacent item")
            check(mode.step(next:next,hasTrack:false,live:false) == (mode == .queue ? .unavailable : step),"single video behavior")
        }
    }
    let id = UUID()
    var session = PlayerRemoteSession(id)
    check(!session.receive(session:id,time:99,active:false),"detached output refuses commands")
    check(!session.receive(session:UUID(),time:98,active:true),"different iteration refuses commands")
    check(!session.receive(session:id,time:.infinity,active:true),"invalid timestamps do not poison session")
    check(session.receive(session:id,time:2,active:true),"first headset event")
    check(!session.receive(session:id,time:2,active:true),"one callback per headset event")
    check(!session.receive(session:id,time:1,active:true),"older media event ignored")
    check(session.receive(session:id,time:2.1,active:true),"distinct rapid taps accepted")
    if var first = Media(Wire(["bvid":"BV1xx411c7mD","aid":1,"title":"播放列表定位"])) {
        first.cid = 1
        var second = first
        second.cid = 2
        var unbound = first
        unbound.cid = 0
        var other = second
        other.bv = "BV1xx411c7mE"
        let entries = [unbound,first,second,other]
        let selected = PlayerRemoteSession.playlistIndex(of:second,in:entries)
        check(selected == 2,"exact part takes precedence over a generic row and the first part")
        check(PlayerRemoteSession.adjacent(current:selected,count:entries.count,next:true,wrap:false) == 3,
              "next starts from the matching part")
        check(PlayerRemoteSession.adjacent(current:selected,count:entries.count,next:false,wrap:false) == 1,
              "previous starts from the matching part")
        check(PlayerRemoteSession.playlistIndex(of:second,in:[first,other]) == nil,
              "neither a different part nor the same CID in another video can own playback")
        check(PlayerRemoteSession.playlistIndex(of:second,in:[first,unbound]) == 1,
              "a generic video row is an allowed fallback")
    } else { check(false,"invalid playlist media fixture") }
    check(PlayerRemoteSession.adjacent(current:nil,count:3,next:true,wrap:true) == nil,"no invented queue selection")
    check(PlayerRemoteSession.adjacent(current:0,count:1,next:false,wrap:true) == nil,"never repeat only item by mistake")
    check(PlayerRemoteSession.adjacent(current:2,count:3,next:true,wrap:false) == nil,"stop at end")
    check(PlayerRemoteSession.adjacent(current:2,count:3,next:true,wrap:true) == 0,"wrap playlist forward")
    check(PlayerRemoteSession.adjacent(current:0,count:3,next:false,wrap:true) == 2,"wrap playlist backward")
    check(PlayerRemoteSession.adjacent(current:1,count:3,next:false,wrap:false) == 0,"previous episode")
    check(PlayerRemoteCommand.skip(-15).target(clock:4,duration:20,live:false) == 0,"clamp backward")
    check(PlayerRemoteCommand.skip(15).target(clock:8,duration:20,live:false) == 20,"clamp forward")
    check(PlayerRemoteCommand.seek(3.5).target(clock:8,duration:20,live:false) == 3.5,"fractional scrub")
    check(PlayerRemoteCommand.seek(.nan).target(clock:8,duration:20,live:false) == nil,"invalid scrub")
    check(PlayerRemoteCommand.skip(15).target(clock:8,duration:20,live:true) == nil,"never seek a live stream")
    check(PlayerRemoteCommand.pause.target(clock:8,duration:20,live:false) == nil,"pause cannot seek")
}
do {
    // PortraitInWindowFullscreenMotionTest. Use a single aspect-fit
    // movie and interpolate its clip separately from the surface scale.
    func motion(_ aspect:Double? = 9.0/16,phone:Bool = true,portrait:Bool = true,
                shared:Bool = true,reduced:Bool = false,height:CGFloat = 844) -> PortraitWindowMotion? {
        PortraitWindowMotion(window:CGSize(width:390,height:height),inline:440,aspect:aspect,
            phone:phone,portrait:portrait,reduced:reduced,shared:shared)
    }
    check(PortraitWindowMotion.aspect(CGSize(width:1080,height:1920)) == 9.0/16 &&
          PortraitWindowMotion.aspect(CGSize(width:0,height:1920)) == nil &&
          PortraitWindowMotion.aspect(CGSize(width:1080,height:CGFloat.nan)) == nil,
          "use only a measured, finite presentation ratio")
    check(motion(phone:false) == nil && motion(portrait:false) == nil && motion(reduced:true) == nil &&
          motion(shared:false) == nil,"tablet, landscape, reduced motion and a replaced surface bypass the morph")
    check(motion(nil) == nil && motion(.nan) == nil && motion(height:350) == nil,
          "skip an unmeasured movie or invalid portrait geometry")
    if let window = motion() {
        let first = window.frame(0),last = window.frame(1)
        check(first.hostHeight == 440 && first.scale == 1 && last.hostHeight == 844 && last.scale == 1,
              "settle both directions without keeping a scaled host")
        let middle = window.frame(0.5)
        check(middle.moving && middle.hostHeight == 844 && middle.visibleHeight == 642 &&
              abs(390*middle.scale - (440*9.0/16 + 390)/2) < 0.0001,
              "uniform image scale interpolates fitted video widths independently of the aperture")
        check(!window.frame(-0.1).moving && !window.frame(1.2).moving && !window.frame(.nan).moving,
              "never apply an overshoot transform to a settled player")
    } else { check(false,"missing portrait window motion") }
    check(motion(16.0/9)?.frame(0.5).scale == 1,"wide movies stay width-fitted through a portrait resize")
    var placement = PlayerPlacement()
    let small = CGSize(width:922,height:1331)
    let large = CGSize(width:922,height:1840)
    check(placement.place(small),"initial host measurement")
    let old = placement.revision
    check(!placement.place(.zero) && placement.current(old,host:small),"ignore zero rebind bounds")
    check(!placement.place(CGSize(width:CGFloat.nan,height:1)) && placement.size == small,"ignore invalid host")
    for n in 0..<7 {
        let previous = placement.revision
        placement.transition(true)
        check(placement.size == nil && !placement.current(previous,host:small),"forget inline dimensions on entry")
        check(placement.place(large) && !placement.place(large),"coalesce duplicate measured sizes")
        let full = placement.revision
        if n == 3 || n == 5 {
            check(placement.place(CGSize(width:922,height:2048)) && !placement.current(full,host:large),"ignore replaced fullscreen refresh")
        }
        placement.transition(false)
        check(placement.size == nil && !placement.current(full,host:large),"old fullscreen cannot repair inline output")
        check(placement.place(small) && !placement.current(old,host:small),"same size after return uses a new revision")
    }
}
// StoryFeedPolicyTest, StoryFeedSessionTest and VideoDimensionPolicyTest.
do {
    typealias Story = StoryFeedPolicy
    let bv = "BV1xx411c7mD"
    let row = Wire(["goto":"vertical_av","id":93,"bvid":" ","param":"123",
                    "player_args":["bvid":bv,"aid":9,"cid":7],
                    "dimension":["width":1920,"height":1080,"rotate":1]] as [String:Any])
    check(Story.verticalURI("bilibili://video/12?player_width=1920&player_height=1080&player_rotate=1") == true,"portrait from rotated URI")
    check(Story.verticalURI("bilibili://video/12?player_width=0&player_height=1080") == nil,"invalid dimensions ignored")
    if var card = Media(Wire(["bvid":bv,"pic":"https://i0.hdslb.com/portrait.jpg@480w_600h"])) {
        check(Story.direct(card,enabled:true,minimum:1,scheduled:false),"direct portrait entry uses cover dimensions")
        check(!Story.direct(card,enabled:true,minimum:1.25,scheduled:false),"cover equals threshold")
        card.portrait = true
        check(!Story.direct(card,enabled:false,minimum:1,scheduled:false),"direct portrait entry off by default")
        check(!Story.direct(card,enabled:true,minimum:1,scheduled:true),"keep scheduled playback")
        card.interactive = true
        check(!Story.direct(card,enabled:true,minimum:1,scheduled:false),"interactive navigation stays with detail")
    } else { check(false,"portrait card fixture") }
    let clip = Story.Candidate(row,source:.story)
    check(clip?.lookup(minimum:1.5) == nil,"known rotated dimensions need no lookup")
    let entry = clip?.resolve(minimum:1.5)
    check(entry?.keys == ["aid:9","bvid:\(bv)","id:93"] && entry?.media.cid == 7,
          "vertical_av takes player_args, preserving a separate Story id")
    check(entry?.media.portrait == true,"rotate=1 swaps width and height")
    let plain = Story.Candidate(Wire(["bvid":bv,"id":93] as [String:Any]),source:.story)
    check(plain?.resolve(minimum:nil)?.media.aid == 0 && plain?.resolve(minimum:nil)?.media.cid == 0,
          "a card id never becomes an aid, missing CID remains resolvable")
    check(plain?.lookup(minimum:1) == ["bvid":bv] && plain?.resolve(minimum:1) == nil,
          "unknown dimensions must be verified in vertical-only mode")
    check(Story.Candidate(Wire(["id":93]),source:.story) == nil,"unplayable card id alone")
    check(Story.Candidate(Wire(["goto":"live","bvid":bv]),source:.story) == nil,"ignore live cards")
    check(Story.Candidate(Wire(["bvid":bv,"is_ad":true] as [String:Any]),source:.story) == nil,"ignore sponsored cards")
    let byAid = Story.Candidate(Wire(["param":"42","goto":"av"]),source:.story)
    check(byAid?.lookup(minimum:nil) == ["aid":"42"] && byAid?.resolve(minimum:nil) == nil,
          "resolve an aid through metadata before creating playable Media")
    let detail = Wire(["bvid":bv,"aid":42,"dimension":["width":12,"height":15]] as [String:Any])
    check(byAid?.resolve(detail:detail,minimum:1)?.media.bv == bv,"aid-only metadata identity")
    check(byAid?.resolve(detail:detail,minimum:1.25) == nil,"strict threshold excludes equality")
    let foreign = Wire(["bvid":bv,"aid":43] as [String:Any])
    check(byAid?.resolve(detail:foreign,minimum:nil) == nil,"reject mismatched aid")
    let home = Story.Candidate(Wire(["bvid":bv,"id":93] as [String:Any]),source:.home)
    check(home?.aid == 93 && home?.storyID == 93,"HOME fallback maps id to aid")
    check(Story.ratio(-1) == 0.8 && Story.ratio(2) == 1.5 && Story.ratio(.nan) == 1,"safe ratio range")
    for angle in [-90,90,270,450] {
        check(Story.vertical(Wire(["width":16,"height":9,"rotate":angle]),minimum:1) == true,
              "normalize quarter-turn metadata")
    }
    for status in [401,403,412,429,451,-101,-352,-403,-412] {
        check(Story.denied(Failure("refused",status)),"do not switch recommendations after refusal")
    }
    check(Story.unavailable(Failure("server",503)) && Story.unavailable(URLError(.timedOut)),"unavailable Story endpoint")
    check(!Story.unavailable(Failure("locked")) && !Story.unavailable(URLError(.cancelled)),"no fallback for local failures")
    check(!Story.unavailable(Failure("limited",412)) && !Story.unavailable(Failure("identity",-101)),"keep refused Story page")
    check(Story.denied(CancellationError()) && !Story.denied(Failure("unavailable",503)),"cancel versus unavailable")
}
do {
    typealias Story = StoryFeedPolicy
    var cursor = Story.Cursor()
    let fields = cursor.fields(seed:"BV1xx411c7mD")
    check(fields["display_id"] == "1" && fields["ps"] == "20" && fields["bvid"] == "BV1xx411c7mD",
          "start Story at display 1 with the selected video")
    for _ in 0..<2 { _ = cursor.received(rawEmpty:false,appended:false,onlyVertical:false) }
    check(cursor.source == .story && cursor.displayID == 3,"skip duplicate pages without resetting playback")
    _ = cursor.received(rawEmpty:false,appended:false,onlyVertical:false)
    check(cursor.source == .home && cursor.fields(seed:"")["fresh_idx"] == "0","third duplicate switches to HOME once")
    _ = cursor.received(rawEmpty:true,appended:false,onlyVertical:false)
    _ = cursor.received(rawEmpty:true,appended:false,onlyVertical:false)
    check(cursor.received(rawEmpty:true,appended:false,onlyVertical:false) == .exhausted && cursor.homePage == 3,
          "HOME duplicates stop after three requests")
    cursor.begin()
    check(cursor.fields(seed:"")["fresh_type"] == "4" && cursor.homePage == 3,"retry at next unread HOME cursor")
    check(cursor.received(rawEmpty:false,appended:true,onlyVertical:false) == .ready && cursor.homePage == 4,
          "successful retry advances once")
    var vertical = Story.Cursor()
    _ = vertical.received(rawEmpty:true,appended:false,onlyVertical:true)
    check(vertical.source == .home && vertical.displayID == 2,"empty Story page immediately falls back")
    for _ in 0..<5 { _ = vertical.received(rawEmpty:false,appended:false,onlyVertical:true) }
    check(vertical.received(rawEmpty:false,appended:false,onlyVertical:true) == .exhausted && vertical.homePage == 6,
          "vertical filter has a six-page bound")
    let entries = (1...402).compactMap { id -> Story.Entry? in
        let bv = String(format:"BV%010d",id)
        guard let item = Media(Wire(["bvid":bv,"aid":id] as [String:Any])) else { return nil }
        return Story.Entry(media:item,storyID:id + 500)
    }
    var queue = Story.Queue()
    queue.cursor = cursor
    queue.append(entries)
    check(queue.items.count == 402,"append preserves feed order")
    if let first = entries.first {
        var alias = first.media
        alias.bv = "BV1xx411c7mD"
        check(!queue.append([Story.Entry(media:alias)]),"deduplicate by aid")
        alias.aid = 0
        check(!queue.append([Story.Entry(media:alias,storyID:first.storyID)]),"deduplicate by Story id")
        alias.bv = first.media.bv
        check(!queue.append([Story.Entry(media:alias)]),"deduplicate by BV")
        for item in entries.prefix(320) { queue.visit(item.media.id) }
        queue.visit(first.media.id)
        let tail = queue.unread(minimum:nil)
        check(tail.watched.count == 900 && tail.items.count == 60 && tail.items.first?.media.aid == 321,
              "forward unread tail stays bounded after revisiting an older clip")
        var tighter = queue.unread(minimum:1)
        check(tighter.items.isEmpty && !tighter.append([first]) && tighter.cursor.homePage == 4,
              "vertical-only mode drops unfiltered rows, preserves watched aliases and HOME cursor")
    }
    var store = Story.Store()
    let account = HistoryScope(primary:12)
    let old = store.claim(scope:account,minimum:nil,now:0)
    let owner = store.claim(scope:account,minimum:nil,now:0)
    store.save(queue,lease:old.0,now:1)
    check(store.claim(scope:account,minimum:nil,now:2).1.items.isEmpty,"superseded owner cannot save")
    store.save(queue,lease:owner.0,now:2)
    let current = store.claim(scope:account,minimum:nil,now:3)
    check(current.1.items.isEmpty,"older lease cannot overwrite a later claim")
    store.save(queue,lease:current.0,now:4)
    let restored = store.claim(scope:account,minimum:nil,now:1804)
    check(restored.1.items.count == 60 && restored.1.cursor.homePage == 4,"resume within thirty minutes")
    store.save(queue,lease:restored.0,now:1804)
    let expired = store.claim(scope:account,minimum:nil,now:3605)
    check(expired.1.items.isEmpty && expired.1.watched.isEmpty,"expire consumed and unread state together")
    store.save(queue,lease:expired.0,now:3605)
    let fresh = store.claim(scope:HistoryScope(primary:12),minimum:nil,now:3606)
    check(fresh.1.items.isEmpty && fresh.1.cursor.source == .story,"same account with a new login has a clean feed")
}

do {
    let pages = ["BV1A#10","BV1A#11","BV1B#20","BV1C#0"]
    var pager = PortraitSwitchPolicy()
    check(pager.seed(keys:[]) == nil,"empty portrait feed has no player")
    check(pager.seed(keys:pages) == pages[0],"first portrait page owns player")
    check(pager.seed(keys:Array(pages.dropFirst())) == nil,"append cannot reseed portrait player")
    check(pager.settle(candidate:pages[1],keys:pages,scrolling:true,offset:800,height:800) == nil,"tracking never starts an intermediate portrait page")
    check(pager.settle(candidate:pages[2],keys:pages,scrolling:true,offset:1600,height:800) == nil,"fast flick skips intermediate portrait requests")
    check(pager.settle(candidate:pages[0],keys:pages,scrolling:false,offset:0,height:800) == nil,"cancelled portrait swipe keeps original player")
    check(pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:400,height:800) == nil,"exact portrait midpoint is ambiguous")
    check(pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:190,height:800) == nil,"off-center candidate does not own the screen")
    check(pager.settle(candidate:nil,keys:pages,scrolling:false,offset:500,height:800) == nil,"missing candidate requires aligned geometry")
    check(pager.settle(candidate:nil,keys:pages,scrolling:false,offset:0,height:0) == nil,"ignore unmeasured portrait page")
    check(pager.settle(candidate:nil,keys:pages,scrolling:false,offset:.infinity,height:800) == nil,"invalid portrait offset is safe")
    check(pager.settle(candidate:pages[3],keys:pages,scrolling:false,offset:3200,height:800) == nil,"ignore removed portrait page")
    check(pager.committed == pages[0],"no speculative portrait replacement")
    check(pager.settle(candidate:nil,keys:pages,scrolling:false,offset:1599.5,height:800) == pages[2],"aligned geometry survives a missing candidate")
    pager.remember(key:pages[0],position:27.75,play:false)
    check(pager.restore(key:pages[2]) == nil,"unvisited portrait page uses normal preference")
    check(pager.settle(candidate:pages[2],keys:pages,scrolling:false,offset:800,height:800) == pages[1],"aligned geometry wins over late candidate")
    pager.remember(key:pages[2],position:6,play:true)
    check(pager.restore(key:pages[1]) == nil,"portrait snapshots distinguish parts of same BV")
    check(pager.settle(candidate:pages[0],keys:pages,scrolling:false,offset:5,height:800) == pages[0],"portrait settled center returns to first part")
    check(pager.restore(key:pages[0]) == PortraitSwitchPolicy.Snapshot(position:27,play:false),"manual portrait return keeps time and user pause")
    pager.remember(key:pages[0],position:.nan,play:true)
    check(pager.restore(key:pages[0]) == PortraitSwitchPolicy.Snapshot(position:27,play:false),"invalid portrait time cannot replace a good snapshot")
    pager.suspend(key:pages[0],play:true)
    pager.suspend(key:pages[0],play:false)
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.ordered,automatic:true) == .stop,"suspended portrait player cannot advance")
    check(pager.resume(key:pages[1]) == nil,"another CID cannot consume portrait intent")
    check(pager.resume(key:pages[0]) == true,"second suspension preserves original playback intent")
    check(pager.resume(key:pages[0]) == nil,"portrait resume is consumed once")
    pager.suspend(key:pages[0],play:false)
    check(pager.resume(key:pages[0]) == false,"foregrounding cannot unpause a user-paused video")
    pager.suspend(key:pages[0],play:true)
    _ = pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:800,height:800)
    check(pager.resume(key:pages[1]) == nil,"replacement clears stale foreground intent")
    pager = PortraitSwitchPolicy()
    _ = pager.seed(keys:pages)
    check(pager.restore(key:pages[0]) == nil,"a fresh account has no previous user's snapshot")
}
do {
    let pages = ["BV1A#10","BV1A#11","BV1B#20"]
    var pager = PortraitSwitchPolicy()
    _ = pager.seed(keys:pages)
    check(pager.finish(key:pages[0],keys:pages,scrolling:true,active:true,mode:.loop,automatic:true) == .stop,"portrait drag wins over automatic advancement")
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:false,mode:.repeatOne,automatic:true) == .stop,"hidden portrait feed cannot restart")
    check(pager.finish(key:pages[1],keys:pages,scrolling:false,active:true,mode:.ordered,automatic:true) == .stop,"late portrait completion belongs to another CID")
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.stop,automatic:true) == .stop,"explicit portrait stop")
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.repeatOne,automatic:false) == .repeatCurrent,"portrait repeat stays on the same page")
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.automatic,automatic:false) == .stop,"respect disabled portrait part continuation")
    check(pager.finish(key:pages[0],keys:[pages[0],"BV1A#0"],scrolling:false,active:true,mode:.automatic,automatic:true) == .stop,"unknown CID is not the next part")
    pager.remember(key:pages[0],position:55,play:true)
    pager.remember(key:pages[1],position:26,play:false)
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.automatic,automatic:true) == .entry(1),"portrait auto advances to a known next part")
    check(pager.committed == pages[0],"portrait auto request waits for actual page movement")
    check(pager.finish(key:pages[0],keys:pages,scrolling:false,active:true,mode:.ordered,automatic:true) == .stop,"duplicate end cannot schedule a second page")
    _ = pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:800,height:800)
    pager.remember(key:pages[0],position:60,play:false)
    check(pager.restore(key:pages[1]) == PortraitSwitchPolicy.Snapshot(position:0,play:true),"auto-advance ignores paused target snapshot")
    check(pager.finish(key:pages[1],keys:pages,scrolling:false,active:true,mode:.automatic,automatic:true) == .stop,"normal feed recommendation is not an automatic next part")
    check(pager.finish(key:pages[1],keys:pages,scrolling:false,active:true,mode:.ordered,automatic:false) == .entry(2),"explicit ordered playback allows next recommendation")
    _ = pager.settle(candidate:pages[2],keys:pages,scrolling:false,offset:1600,height:800)
    _ = pager.restore(key:pages[2])
    check(pager.finish(key:pages[2],keys:pages,scrolling:false,active:true,mode:.ordered,automatic:true) == .stop,"portrait ordered playback stops at tail")
    check(pager.finish(key:pages[2],keys:pages,scrolling:false,active:true,mode:.loop,automatic:false) == .entry(0),"portrait loop wraps at tail")
    _ = pager.settle(candidate:pages[2],keys:pages,scrolling:false,offset:1600,height:800)
    check(pager.finish(key:pages[2],keys:pages,scrolling:false,active:true,mode:.loop,automatic:false) == .entry(0),"cancelled automatic motion releases pending request")
    _ = pager.settle(candidate:pages[0],keys:pages,scrolling:false,offset:0,height:800)
    check(pager.restore(key:pages[0]) == PortraitSwitchPolicy.Snapshot(position:0,play:true),"loop returns to the beginning")
    _ = pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:800,height:800)
    _ = pager.settle(candidate:pages[0],keys:pages,scrolling:false,offset:0,height:800)
    check(pager.restore(key:pages[0]) == nil,"manual return cannot restore a saved end position")
    check(pager.finish(key:pages[0],keys:[pages[0]],scrolling:false,active:true,mode:.loop,automatic:false) == .repeatCurrent,"one-item portrait loop needs no scroll")
}
do {
    var pager = PortraitSwitchPolicy()
    let pages = (0...128).map { "BV1#\($0)" }
    _ = pager.seed(keys:pages)
    for key in pages { pager.remember(key:key,position:9,play:false) }
    check(pager.restore(key:pages[0]) == nil,"portrait snapshot retention is bounded at 128")
    _ = pager.settle(candidate:pages[1],keys:pages,scrolling:false,offset:600,height:600)
    check(pager.restore(key:pages[1]) == PortraitSwitchPolicy.Snapshot(position:9,play:false),"snapshot retention only evicts oldest item")
}

// DanmakuDensityTest.kt and DanmakuSurfacePolicyTest.kt, BiliPai 687.
do {
    var meter = DanmakuRenderPolicy()
    meter.draw(visible:1,now:0)
    meter.draw(visible:4,now:2900)
    meter.draw(visible:3,now:3000)
    check(meter.load == .active,"four visible rows restart the sparse window")
    meter.draw(visible:3,now:5999)
    check(meter.load == .active,"short sparse period keeps full motion")
    meter.draw(visible:3,now:6000)
    check(meter.load == .sparse,"three seconds of low density")
    meter.draw(visible:5,now:6010)
    check(meter.load == .sparse,"five rows retain sparse mode")
    meter.draw(visible:6,now:6020)
    check(meter.load == .active,"six rows restore active mode")
    meter.draw(visible:1,now:7000)
    meter.reset()
    meter.draw(visible:1,now:12000)
    check(meter.load == .active,"a seek clears earlier sparse time")
    meter.running(false,now:13000)
    meter.running(true,now:60000)
    meter.draw(visible:1,now:61999)
    check(meter.load == .active,"long pause does not count as low density")
    meter.draw(visible:1,now:62000)
    check(meter.load == .sparse,"resume retains only actual playing time")
}
do {
    typealias Motion = DanmakuRenderPolicy
    var meter = Motion()
    check(meter.load == .idle,"new overlay has no frame demand")
    meter.draw(visible:0,now:0,delay:5000)
    check(meter.load == .idle,"long gap has no frame demand")
    meter.draw(visible:0,now:0,delay:3000)
    check(meter.load == .idle,"exactly three seconds returns to idle")
    meter.draw(visible:0,now:0,delay:500)
    check(meter.load == .active,"short gap wakes idle density before the next row")
    meter.draw(visible:8,now:500)
    meter.draw(visible:0,now:600,delay:400)
    check(meter.load == .active,"briefly empty active overlay")
    meter.draw(visible:0,now:1000,delay:5000)
    check(meter.load == .idle,"release after the last active draw")
    meter.draw(visible:0,now:6000)
    check(meter.load == .active,"scheduled wake before actual text")
    meter.draw(visible:1,now:6100)
    meter.draw(visible:1,now:9200)
    check(meter.load == .sparse,"sparse on the resumed clock")
    meter.draw(visible:0,now:9300,delay:400)
    check(meter.load == .sparse,"short gap preserves sparse mode")
    meter.draw(visible:0,now:9500,delay:-1)
    check(meter.load == .idle,"no rows remain")
    meter.draw(visible:1,now:15000)
    check(meter.load == .active,"new segment restarts idle animation")
    meter.reset()
    check(meter.load == .idle,"release on stop")
    check(Motion.delay(visible:0,time:1,next:nil,speed:1) == -1,"no remaining row, no polling")
    check(Motion.delay(visible:1,time:1,next:nil,speed:1) == 0,"visible row animates even at the tail")
    check(Motion.delay(visible:0,time:0,next:0.16,speed:1) == 0,"160 ms is immediate")
    check(Motion.delay(visible:0,time:1,next:2,speed:2) == 420,"2x wake is 80 ms before the next row")
    check(Motion.delay(visible:0,time:1,next:2,speed:0.5) == 1920,"slow playback stretches the gap")
    check(Motion.delay(visible:0,time:1,next:2,speed:.nan) == 920,"invalid playback rate uses 1x")
    check(Motion.delay(visible:0,time:1,next:.infinity,speed:1) == -1,"ignore invalid time")
}
do {
    typealias Motion = DanmakuRenderPolicy
    func target(_ fps:Double,_ preference:Motion.Preference = .automatic,thermal:Motion.Thermal = .normal,
                speed:Double = 1,peak:Double = 120,load:Motion.Load = .sparse,
                playing:Bool = true,mode90:Bool = true,jank:Bool = false) -> Double {
        Motion.target(load:load,playing:playing,peak:peak,fps:fps,speed:speed,preference:preference,
                      thermal:thermal,supports90:mode90,jank:jank)
    }
    check(target(30,playing:false) == 0,"pause drops real-time demand")
    check(target(30,load:.idle) == 0,"auto releases idle frames")
    check(target(30,.saving,load:.idle) == 60,"explicit saving preference survives idle")
    check(target(30,.smooth,load:.idle) == 120,"explicit smooth preference survives idle")
    check(target(30,peak:.nan) == 0 && target(30,peak:0) == 0,"invalid display peak")
    check(target(30,load:.active) == 120,"active overlay requests the peak")
    check(target(30,mode90:false) == 120,"do not request unadvertised 90 Hz")
    check(target(29.97) == 90 && target(30) == 90,"sparse 30 fps has even 90 Hz cadence")
    check(target(24) == 120 && target(30,speed:2) == 120 && target(0) == 120,"preserve source cadence")
    check(target(30,jank:true) == 60 && target(30,.smooth,jank:true) == 120,"explicit smooth choice overrides jank cap")
    check(target(30,thermal:.elevated) == 30 && target(30,thermal:.elevated,speed:2) == 60,"thermal cap follows effective video speed")
    check(target(60,.smooth,thermal:.critical) == 30,"critical heat supersedes smooth preference")
    check(target(60,thermal:.elevated,peak:48) == 48,"never exceed the physical display")
    var hold = Motion.Hold()
    hold.update(request:0,immediate:false,now:0)
    check(hold.rate == 0 && hold.deadline == nil,"inactive link needs no release timer")
    hold.update(request:120,immediate:false,now:1)
    hold.update(request:0,immediate:false,now:1000)
    hold.update(request:0,immediate:false,now:5999)
    check(hold.rate == 120 && hold.deadline == 6000,"repeated pauses cannot extend the five-second hold")
    hold.update(request:120,immediate:false,now:5999)
    check(hold.rate == 120 && hold.deadline == nil,"resume cancels the pending release")
    hold.update(request:60,immediate:false,now:6000)
    check(hold.rate == 60,"power cap takes effect immediately")
    hold.update(request:0,immediate:false,now:6100)
    hold.update(request:0,immediate:false,now:11100)
    check(hold.rate == 0 && hold.deadline == nil,"release at the deadline")
    hold.update(request:120,immediate:false,now:11200)
    hold.update(request:120,immediate:true,now:11300)
    check(hold.rate == 0 && hold.deadline == nil,"background and ended release override a positive request")
}


// 687 IntroReadingPositionUiTest and RelatedReadingPositionUiTest.
// Synthetic measurements exercise the policy separately from UIKit rendering.
do {
    let current = DetailReadingScope(video:"BV0000000001",session:UUID())
    let other = DetailReadingScope(video:"BV0000000002",session:current.session)
    let login = DetailReadingScope(video:current.video,session:UUID())
    var choice = IntroExpansion()
    choice.set(true,for:current)
    check(choice.value(current) == true && choice.value(other) == nil,"687 manual expansion belongs to this video")
    choice.set(false,for:current)
    check(choice.value(current) == false && choice.value(login) == nil,"687 collapse overrides the default only in this session")
    choice.select(other)
    choice.select(current)
    check(choice.value(current) == nil,"687 a video change clears the previous manual override")
    var anchor = DetailReadingPosition()
    anchor.select(current)
    let article = "第1段 阅读👍。第2段 测试排版。第3段 文字继续换行。"
    var inline = DetailReadingFrames(title:CGRect(x:0,y:60,width:260,height:48),
        body:CGRect(x:0,y:180,width:260,height:80),
        layout:IntroTextLayout(text:article,width:260,lines:[
            .init(character:0,y:0),.init(character:8,y:20),.init(character:16,y:40),.init(character:24,y:60)
        ]))
    var pane = DetailReadingFrames(title:CGRect(x:0,y:28,width:150,height:60),
        body:CGRect(x:0,y:112,width:150,height:150),
        layout:IntroTextLayout(text:article,width:150,lines:[
            .init(character:0,y:0),.init(character:4,y:18),.init(character:8,y:36),
            .init(character:12,y:54),.init(character:16,y:72),.init(character:20,y:90)
        ]))
    func target(_ frames:DetailReadingFrames,_ keys:[String] = [],expanded:Bool = true,
                ready:Bool = true,failed:Bool = false) -> DetailReadingPosition.Move {
        anchor.target(current,frames:frames,keys:keys,expanded:expanded,ready:ready,failed:failed)
    }
    anchor.record(202.5,current:current,frames:inline,keys:[])
    check(target(pane) == .place(150.5),"687 reflow restores the same UTF-16 passage and clipped pixels")
    check(target(pane,expanded:false) == .discard,"687 closing the description cancels a pending correction")
    check(target(pane,ready:false) == .wait && target(pane,failed:true) == .wait,"687 loading and error screens do not take an anchor")
    var stale = pane
    stale.body?.size.width = 254
    check(target(stale) == .wait,"687 wait for a measurement at the actual pane width")
    stale = pane
    stale.layout = IntroTextLayout(text:"不同的简介",width:150,lines:[.init(character:0,y:0)])
    check(target(stale) == .wait,"687 a different passage never inherits a character from the old one")
    anchor.record(169,current:current,frames:pane,keys:[])
    check(target(inline) == .place(203),"687 continued reading in the narrow pane supersedes the initial passage")
    anchor.collapse(current)
    check(target(inline) == .discard,"687 opening the passage again cannot revive a cancelled line")
    anchor.record(77,current:current,frames:inline,keys:[])
    check(target(pane) == .place(45),"687 title restores relative to its new origin")
    anchor.record(15,current:current,frames:inline,keys:[])
    check(target(pane) == .place(15),"687 an untouched recommendations list cannot skip the introduction")
    let a = Media(Wire(["bvid":"BV0000000002","aid":2,"cid":21]))!
    var b = a
    b.cid = 22
    let row = RelatedRowAnchor(bvid:b.bv,cid:b.cid,row:1,listIndex:2,offset:12)
    check(row.indexAfterReorder([b,a],firstRowIndex:0) == 0 && row.indexAfterReorder([a,b],firstRowIndex:1) == 2,
          "687 list and pane use their own header counts")
    check(row.indexAfterReorder([a],firstRowIndex:0) == nil && row.indexAfterReorder([b],firstRowIndex:-1) == nil,
          "687 a missing part or invalid header is not a destination")
    inline.rows = [b.key:CGRect(x:0,y:500,width:260,height:60)]
    anchor.record(512,current:current,frames:inline,keys:[b.key,a.key])
    check(target(pane) == .wait && target(pane,[a.key]) == .wait,"687 empty or filtered recommendations retain the exact part")
    check(target(pane,[a.key,b.key]) == .mount(b.key),"687 first mount an offscreen lazy target by identity")
    pane.rows[b.key] = CGRect(x:0,y:300,width:150,height:88)
    check(target(pane,[a.key,b.key]) == .place(312),"687 keep row clipping after a delayed reorder")
    anchor.record(307,current:current,frames:pane,keys:[a.key,b.key])
    check(target(inline,[b.key,a.key]) == .place(507),"687 second layout can advance the row position")
    anchor.selectRow(b.key,y:416,frame:inline.rows[b.key]!,current:current)
    check(target(pane,[b.key]) == .place(216),"687 a tapped related video keeps its offset below the viewport top")
    anchor.record(.nan,current:current,frames:pane,keys:[b.key])
    anchor.record(10,current:login,frames:pane,keys:[b.key])
    check(target(pane,[b.key]) == .place(216),"687 ignore late callbacks and invalid offsets")
    anchor.record(23,current:current,frames:pane,keys:[b.key])
    check(target(inline,[b.key]) == .place(23),"687 a user scroll overrides the pending recommendation")
    anchor.select(login)
    check(anchor.anchor == nil && target(inline) == .discard,"687 account change retires the reading anchor")
}

// A render callback may arrive after a same-revision filter or paused seek.
do {
    var order = DanmakuRenderPolicy.FrameOrder()
    check(order.accept(110) && order.accept(113),"count reports follow frame submission, not media position")
    check(!order.accept(112) && !order.accept(108),"late empty frame cannot put newer visible bullets to sleep")
    check(order.accept(113),"layout can repaint the current frame")
    check(order.accept(125) && !order.accept(124),"reset rejects work submitted before the jump")
}

// VideoCommentLayoutSwitchUiTest.kt and CommentScrollMemoryTest.kt
do {
    var page = PlaybackCommentPositions(aid:777)
    let inline = page.current.layout
    let landscape = page.session(wide:true).layout
    typealias Row = CommentLayoutPolicy.Row
    func row(_ host:UUID,_ index:Int,_ top:Double,_ height:Double = 80) -> Row {
        Row(owner:host,id:"reply-\(index)",index:index,top:top,height:height)
    }
    let phone = inline.attach()
    check(inline.measure([row(phone,12,1200)],owner:phone,exists:{ _ in true }) == .none,"new comment host starts at the top")
    check(inline.save(1235,owner:phone) && inline.anchor?.index == 12 && inline.anchor?.inset == 35,"remember first visible reply and offset")
    let tablet = inline.attach()
    check(tablet != phone && !inline.save(0,owner:phone),"layout handoff rejects late offsets from the old view")
    inline.detach(phone)
    check(inline.measure([row(phone,12,1200)],owner:tablet,exists:{ _ in true }) == .none,"old comment measurements cannot move the new layout")
    check(inline.measure([row(tablet,5,480)],owner:tablet,exists:{ _ in true }) == .reveal("reply-12"),"materialize saved reply in the new column")
    check(inline.measure([row(tablet,6,570)],owner:tablet,exists:{ _ in true }) == .none,"lazy list reveal is only requested once")
    check(inline.measure([row(tablet,12,830)],owner:tablet,exists:{ _ in true }) == .align(865),"narrow to wide uses reflowed row top plus inset")
    check(inline.measure([row(tablet,12,839)],owner:tablet,exists:{ _ in true }) == .none,"late preview sizing cannot keep pulling the reader back")
    inline.touch(tablet)
    check(inline.save(1657,owner:tablet),"tablet remains scrollable")
    _ = inline.measure([row(tablet,24,1640)],owner:tablet,exists:{ _ in true })
    check(inline.anchor?.index == 24 && inline.anchor?.inset == 17,"fast fling offset can precede row measurement")
    let compact = inline.attach()
    check(inline.measure([row(compact,24,2100)],owner:compact,exists:{ _ in true }) == .align(2117),"tablet back to phone preserves reply 24")
    _ = inline.measure([row(compact,29,2640)],owner:compact,exists:{ _ in true })
    check(inline.save(2644,owner:compact) && inline.anchor?.index == 29,"scroll continues beyond the transferred comment")
    let drawer = landscape.attach()
    _ = landscape.measure([row(drawer,4,420)],owner:drawer,exists:{ _ in true })
    check(landscape.save(430,owner:drawer) && inline.anchor?.index == 29,"fullscreen comments keep their own reading position")
    page.select(1)
    check(page.current.layout === inline && page.session(wide:true).layout === landscape,"same sort retains both comment positions")
    page.select(0)
    check(page.current.layout.anchor == nil && page.session(wide:true).layout.anchor == nil,"sorting resets hidden and visible comment hosts")
    check(!page.current.layout.save(999,owner:compact) && !page.session(wide:true).layout.save(123,owner:drawer),"old sort cannot write either new host")
    let other = PlaybackCommentPositions(aid:778)
    check(other.current.layout.anchor == nil && !other.current.layout.save(800,owner:compact),"changing video starts with a fresh layout")
}
do {
    let layout = CommentLayoutPolicy()
    let first = layout.attach()
    _ = layout.measure([.init(owner:first,id:"r",index:6,top:100,height:260)],owner:first,exists:{ _ in true })
    check(layout.save(330,owner:first),"capture inside long comment")
    let second = layout.attach()
    check(layout.measure([.init(owner:second,id:"r",index:7,top:525,height:64)],owner:second,exists:{ _ in true }) == .align(588),"reordered and shortened reply clamps its inset")
    check(layout.anchor?.index == 7,"reply identity wins over an obsolete index")
    let third = layout.attach()
    layout.touch(third)
    check(layout.measure([.init(owner:third,id:"r",index:7,top:120,height:80)],owner:third,exists:{ _ in true }) == .none,"a fresh gesture cancels outstanding restoration")
    check(!layout.save(.nan,owner:third) && !layout.save(-3,owner:third),"invalid geometry does not corrupt comment memory")
    let fourth = layout.attach()
    check(layout.measure([.init(owner:fourth,id:"replacement",index:7,top:524,height:60)],owner:fourth,exists:{ _ in false }) == .none,"deleted reply never restores a replacement by index")
    check(layout.anchor == nil,"discard stale comment identity")
    layout.detach(fourth)
    check(!layout.save(25,owner:fourth),"detached comment list cannot overwrite a later position")
}

do {
    typealias Render = DanmakuRenderPolicy
    check(Render.terminal(paused:true,position:30,duration:30),"paused at the actual end releases display demand")
    check(Render.terminal(paused:true,position:29.92,duration:30),"allow final-frame timestamp rounding")
    check(!Render.terminal(paused:false,position:30,duration:30),"late end cannot stop a replay already running")
    check(!Render.terminal(paused:true,position:0,duration:30),"late end cannot latch after rewinding the same item")
    check(!Render.terminal(paused:true,position:0,duration:0.1),"a short video's first frame is not its end")
    check(!Render.terminal(paused:true,position:.nan,duration:30) &&
          !Render.terminal(paused:true,position:10,duration:.infinity),"unknown media geometry cannot latch an end")
}

// 687 reading handoff: measurements, delayed recommendations and user input.
do {
    var gate = DetailScrollLease()
    let phone = UUID(), side = UUID()
    check(!gate.owns(nil) && !gate.canRestore(nil),"an unmounted list has no reading authority")
    gate.attach(phone)
    check(gate.owns(phone) && !gate.canRestore(phone),"wait for the layout before restoration")
    gate.touch(phone)
    gate.mounted(phone)
    check(!gate.canRestore(phone),"a touch before the mounting task resumes cancels positioning")
    gate.attach(side)
    gate.mounted(phone)
    check(!gate.canRestore(side),"an old mount cannot signal readiness for the new owner")
    gate.mounted(side)
    gate.touch(phone)
    gate.detach(phone)
    check(gate.canRestore(side) && !gate.owns(phone),"late touch and teardown from the old pane are harmless")
    gate.touch(side)
    gate.mounted(side)
    check(gate.owns(side) && !gate.canRestore(side),"a late recommendation never takes over a manually scrolled list")
    gate.detach(side)
    check(!gate.owns(side) && !gate.canRestore(side),"retired list ignores late geometry")
    var layout = DetailReadingFrames()
    let a = CGRect(x:0,y:90,width:300,height:32)
    let b = CGRect(x:0,y:140,width:300,height:280)
    layout.merge(DetailReadingFrames(title:a).assigned(to:side))
    layout.merge(DetailReadingFrames(body:b).assigned(to:phone))
    check(layout.owner == side && layout.title == a && layout.body == nil,"refuse frames from another layout")
    layout.merge(DetailReadingFrames(body:b).assigned(to:side))
    check(layout.title == a && layout.body == b,"title and body merge under the same lease")
}
do {
    let layout = CommentLayoutPolicy()
    let before = layout.attach()
    _ = layout.measure([.init(owner:before,id:"A",index:0,top:10,height:100),
                        .init(owner:before,id:"B",index:1,top:125,height:60)],owner:before,exists:{ _ in true })
    check(layout.save(125,owner:before) && layout.anchor?.id == "B","a visible reply beats the previous divider gap")
    let after = layout.attach()
    check(!layout.owns(nil) && !layout.owns(before) && layout.owns(after),"only the current comment host can resume")
    check(layout.measure([],owner:before,exists:{ _ in false }) == .none && layout.anchor?.id == "B",
          "a retired page cannot discard a pending comment")
    check(layout.measure([],owner:after,exists:{ _ in false }) == .none && layout.anchor == nil,
          "filtered replies do not receive a programmatic reveal")
    check(layout.measure([.init(owner:after,id:"B",index:0,top:25,height:60)],owner:after,
                         exists:{ _ in true }) == .none,"showing a filtered comment later does not move the reader")
}

// Filtering an already mounted list must also retire its measured frames.
do {
    let layout = CommentLayoutPolicy()
    let id = layout.attach()
    let a = CommentLayoutPolicy.Row(owner:id,id:"reply",index:0,top:100,height:120)
    _ = layout.measure([a],owner:id,exists:{ _ in true })
    check(layout.save(110,owner:id) && layout.anchor?.id == "reply","an attached list captures its visible reply")
    _ = layout.measure([],owner:id,exists:{ _ in false })
    check(layout.anchor == nil,"filtering all comments retires the current anchor even when no handoff is pending")
    check(layout.save(110,owner:id) && layout.anchor == nil,"an empty comment list cannot re-capture old row geometry")
    _ = layout.measure([a],owner:id,exists:{ _ in false })
    check(layout.save(110,owner:id) && layout.anchor == nil,"late geometry cannot restore a removed comment")
    let next = layout.attach()
    let b = CommentLayoutPolicy.Row(owner:next,id:"new",index:0,top:100,height:120)
    _ = layout.measure([b],owner:next,exists:{ _ in true })
    _ = layout.measure([a],owner:next,exists:{ _ in false })
    check(layout.save(110,owner:next) && layout.anchor?.id == "new","old geometry cannot evict current measurements")
}


// DanmakuProtoPolicyTest, DanmakuSegmentWindowPolicyTest and the real
// per-player window. No service calls or wall-clock sleeps in these cases.
do {
    let modern = Data([0x1a,3,65,66,67,0x22,6,8,0xc0,0xfc,0x15,16,16,0x40,100])
    let old = Data([0x1a,6,8,0xc0,0xfc,0x15,16,8,0x22,4,8,1,16,1])
    check((try? Danmaku.metadataCount(modern)) == 16 && (try? Danmaku.metadataCount(old)) == 8,
          "687 web/view both dmSge schemas skip text, flags and total comment counts")
    check((try? Danmaku.metadataCount(Data([0x22,5,8,0xe7,7,16,7]))) == nil &&
          (try? Danmaku.metadataCount(Data([0x22,6,8,0xe8,7,16,0x91,0x4e]))) == nil,
          "687 reject pageSize under 1000 or total over 10000")
    check((try? Danmaku.metadataCount(Data([0x22,6,8,0xe8,7,16,0x90,0x4e]))) == 10000,
          "687 metadata boundaries are inclusive")
    for bad in [Data([0x0a,2,0x38]),Data([0x80]),Data([0x1d,0]),Data([0,0]),Data([0x0a,1,0x80])] {
        check((try? Danmaku.parse(bad)) == nil,"687 truncated or field-zero wire data remains missing")
    }
    check((try? Danmaku.parse(Data())) == [] && (try? Danmaku.parse(Data([0x1a,0]))) == [],
          "687 a legitimate empty segment is cacheable")
    do {
        _ = try Danmaku.metadataCount(Data(" \n{\"code\":-412}".utf8))
        check(false,"687 refused body must not be a duration fallback")
    } catch { check(Danmaku.stopRequests(error),"687 JSON verification refusal cancels the segment chain") }
    let segments = [Data(),Data(),Data(),Data([10,10,16,232,7,24,1,58,3,97,98,99])]
    // ProtoWireCodecTest, BiliGrpcExceptionTest, BiliGrpcCancellationTest.
    // Pure wire fixtures, no transport or access to the saved account.
    do {
        typealias RPC = DanmakuGRPC
        check(RPC.body(cid:150,number:2) == Data([0,0,0,0,7,16,150,1,24,1,32,2]),
              "DmSegMobile fields 2/3/4 and an uncompressed big-endian unary request")
        check(RPC.body(cid:0,number:1) == nil && RPC.body(cid:1,number:0) == nil &&
              RPC.body(cid:1,number:Int(Int32.max)+1) == nil,"reject invalid CID or out-of-range mobile segment")
        func fixture(_ cookies:[String:String],owner:Int = 0,privateMode:Bool = false) -> URLRequest? {
            RPC.request(cid:150,number:2,wifi:true,owner:owner,cookies:cookies,privateMode:privateMode)
        }
        let guest = ["buvid3":"unit-test","sid":"not-forwarded"]
        let request = fixture(guest)
        check(request?.url?.absoluteString == "https://app.bilibili.com/bilibili.community.service.dm.v1.DM/DmSegMobile" &&
              request?.httpMethod == "POST" && request?.allowsCellularAccess == false &&
              request?.httpBody == RPC.body(cid:150,number:2) &&
              request?.value(forHTTPHeaderField:"Cookie") == "buvid3=unit-test" &&
              request?.value(forHTTPHeaderField:"Authorization") == nil,
              "guest reuses an existing device cookie only on the fixed first-party endpoint")
        check(fixture([:]) == nil && fixture(guest,privateMode:true) == nil &&
              fixture(["buvid3":"broken;cookie"]) == nil && fixture(guest,owner:3) == nil,
              "no fabricated device, no private-mode mobile request, no mismatched identity")
        let signedIn = ["buvid3":"unit-test","DedeUserID":"3","SESSDATA":"offline-fixture","bili_jct":"discard"]
        check(fixture(signedIn) == nil && fixture(signedIn,owner:4) == nil &&
              fixture(signedIn,owner:3)?.value(forHTTPHeaderField:"Cookie") ==
              "buvid3=unit-test; DedeUserID=3; SESSDATA=offline-fixture",
              "a signed-in request never changes to guest or a second owner")
        let raw = Data([10,12,16,232,7,24,1,58,3,97,98,99,72,9])
        let identity = Data([0,0,0,0,14]) + raw
        let decoded = try RPC.decode(identity,status:nil,encoding:nil)
        let parsed = try Danmaku.parseOnline(decoded,weighted:true)
        check(decoded == raw && parsed.first?.weight == 9 && parsed.first?.text == "abc",
              "the existing parser sees real field 9 unchanged even without exposed trailers")
        let sliced = (Data([255]) + identity).dropFirst()
        check((try? RPC.unframe(sliced,encoding:"gzip")) == raw &&
              (try? RPC.unframe(Data([0,0,0,0,0]),encoding:nil)) == Data(),
              "a non-zero Data startIndex and a valid empty segment are supported")
        for bad in [Data(),Data([0,0,0,0]),Data([2,0,0,0,0]),Data([0,255,255,255,255]),
                    identity + Data([0]),Data(identity.dropLast()),Data([1,0,0,0,0])] {
            check((try? RPC.unframe(bad,encoding:nil)) == nil,"bad length, compression flag or trailing bytes rejected")
        }
        #if canImport(zlib)
        func packet(_ encoded:String) -> Data {
            let content = Data(base64Encoded:encoded)!
            return Data([1,0,0,0,UInt8(content.count)]) + content
        }
        let packed = packet("H4sIAAAAAAAC/+PiEXjBLsFoxZyYlOzBCQAgr6GFDgAAAA==")
        let zero = packet("H4sIAAAAAAAC/wMAAAAAAAAAAAA=")
        check((try? RPC.unframe(packed,encoding:"gzip")) == raw &&
              (try? RPC.unframe(zero,encoding:"gzip")) == Data(),"gzip frame and zero-length gzip protobuf")
        var corrupt = packed
        corrupt[corrupt.count-5] ^= 1
        var oversized = packed
        oversized[oversized.count-1] = 1
        check((try? RPC.unframe(corrupt,encoding:"gzip")) == nil &&
              (try? RPC.unframe(oversized,encoding:"gzip")) == nil &&
              (try? RPC.unframe(packed,encoding:"identity")) == nil,"reject CRC errors, large ISIZE and mismatched encoding")
        #endif
        func policy(_ status:String,_ message:String? = nil,http:Int = 200) -> RPC.Retry? {
            do { try RPC.checkStatus(http:http,status:status,message:message);return nil }
            catch { return RPC.retry(error) }
        }
        check(policy("0") == nil && policy("14") == .cooldown && policy("2","-404") == .web &&
              policy("0",http:503) == .cooldown,"numeric business errors do not disable the mobile transport")
        check(policy("16") == .stop && policy("7") == .stop && policy("8") == .stop &&
              policy("2","%2D101") == .stop && policy("2","-352") == .stop && policy("2","unrecognized") == .stop &&
              policy("0",http:403) == .stop && policy("0",http:302) == .stop &&
              policy("16",http:503) == .stop,"never retry denied or redirected segments")
        check(policy("1") == .stop && RPC.retry(CancellationError()) == .stop &&
              RPC.retry(URLError(.cancelled)) == .stop && RPC.retry(URLError(.userAuthenticationRequired)) == .stop &&
              RPC.retry(URLError(.timedOut)) == .cooldown,"only recoverable transport failures enable HTTP fallback")
        do {
            _ = try RPC.decode(Data(),status:nil,encoding:nil)
            check(false,"an unobservable trailers-only failure is never a successful segment")
        } catch { check(Danmaku.stopRequests(error),"unknown trailer status prevents a second request") }
        var backoff = RPC.Backoff()
        backoff.record(.web,at:1)
        check(backoff.permits(1),"per-segment errors do not affect neighbors")
        backoff.record(.cooldown,at:7)
        check(!backoff.permits(36.999) && backoff.permits(37),"transport cooldown expires at 30 seconds, not before")
    }
    let sizes = segments.map { (try? Danmaku.parseOnline($0))?.count ?? -1 }
    check(sizes == [0,0,0,1],"D02 empty segments before a populated fourth segment are successful")
    for data in [Data([0x10,1]),Data(#"{"code":-509}"#.utf8),Data(#"{"code":-111}"#.utf8),Data(#"{"code":-412}"#.utf8)] {
        do {
            _ = try Danmaku.parseOnline(data)
            check(false,"D02 denied segments cannot be cached or counted for heat")
        } catch {
            check(Danmaku.stopRequests(error),"D02 closure or JSON refusal stops auxiliary reads")
        }
    }
    for code in [401,403,412,429,451,-101,-111,-352,-403,-412,-509] {
        check(Danmaku.stopRequests(Failure("blocked",code)),"687 no XML or adjacent requests after a refusal")
    }
    check(Danmaku.stopRequests(CancellationError()) && Danmaku.stopRequests(URLError(.userAuthenticationRequired)) &&
          Danmaku.stopRequests(URLError(.userCancelledAuthentication)) && !Danmaku.stopRequests(URLError(.timedOut)) &&
          !Danmaku.stopRequests(Failure("unavailable",503)),"687 separate cancellations and challenges from retryable failures")
    do {
        _ = try Danmaku.parse(Data([0x10,1]),rejectClosed:true)
        check(false,"687 disabled server state must end online loading")
    } catch {
        check(Danmaku.restriction(error) == .closed && Danmaku.stopRequests(error),
              "687 explicit server closure disables sending and skips XML")
    }
    do {
        _ = try Danmaku.parse(Data([0x10,1,0x80]),rejectClosed:true)
        check(false,"687 missing payload bytes must be detected")
    } catch {
        check(Danmaku.restriction(error) == nil,"687 a truncated reply cannot disable the composer")
    }
    check((try? Danmaku.parse(Data([0x1a,0]),rejectClosed:true)) == [] &&
          (try? Danmaku.parse(Data([0x10,1]))) == [],"687 empty and closed data remain compatible with cache parsing")
    check(Danmaku.restriction(Failure("auth",412)) == .denied &&
          Danmaku.restriction(Failure("disabled",36704)) == .postingDisabled &&
          Danmaku.restriction(Failure("forbidden",36711)) == .postingDisabled &&
          Danmaku.restriction(Failure("missing",404)) == nil && Danmaku.restriction(URLError(.timedOut)) == nil &&
          Danmaku.restriction(CancellationError()) == nil,"687 only an explicit server decision restricts posting")
    let session = UUID()
    let a = BulletWindow.Source(session:session,key:"A#1",cid:1,offline:false,aid:22)
    let other = BulletWindow.Source(session:session,key:"B#2",cid:2,offline:false,aid:23)
    var window = BulletWindow()
    window.move(to:a,time:0,duration:30)
    let pending = window.beginMetadata()!
    window.move(to:a,time:1200,duration:30)
    check(window.beginMetadata() == nil && window.next(now:0) == nil && window.metadata == pending,
          "687 moving the clock while metadata loads cannot launch another request")
    window.move(to:other,time:0,duration:7200)
    window.move(to:a,time:1200,duration:30)
    let current = window.beginMetadata()!
    let stale = window.finishMetadata(pending,count:1,stop:true)
    check(!stale && !window.stopped && window.metadata == current,"687 a stale A-B-A response cannot stop the new owner")
    window.finishMetadata(current,count:16,stop:false)
    window.move(to:a,time:1200,duration:30)
    check(window.segments == [3,4,5] && window.beginMetadata() == nil,"687 CID total supersedes the previous short duration")
    window.move(to:a,time:6900,duration:9000)
    check(window.segments == [15,16],"687 authoritative metadata also clips an overlong duration")
    let oldSegment = window.next(now:1)!
    window.move(to:other,time:0,duration:7200)
    let refused = window.beginMetadata()!
    check(!window.accept(oldSegment,rows:[Bullet(text:"stale")],now:2) && window.metadata == refused,
          "687 outgoing segment cannot replace metadata for the new CID")
    window.finishMetadata(refused,count:2,stop:true)
    check(window.stopped && window.next(now:200) == nil && window.beginMetadata() == nil,
          "687 no automatic fallback or retry after a metadata refusal")
    window.move(to:a,time:0,duration:720)
    let unknown = window.beginMetadata()!
    window.finishMetadata(unknown,count:nil,stop:false)
    let early = window.next(now:3)!
    window.move(to:a,time:360,duration:720)
    let primary = window.next(now:4)!
    check(primary.segment == 2 && !window.accept(early,rows:[Bullet(text:"late")],now:4) && window.pending == primary,
          "687 on a two-segment seek the new anchor takes precedence even when both windows equal [1,2]")
    window.accept(primary,rows:nil,now:4,stop:true)
    check(window.stopped && window.next(now:999) == nil && window.rows.isEmpty,"687 denied segment cannot trigger neighbor retries")
    // DanmakuManager / DanmakuContentRepository. The same protobuf can
    // carry unrelated HTTP ranks or trusted gRPC cloud weights.
    do {
        let bytes = Data([10,7,24,1,58,1,65,72,3])
        let normal = try Danmaku.parseOnline(bytes)
        let cloud = try Danmaku.parseOnline(bytes,weighted:true)
        let missing = try Danmaku.parseOnline(Data([10,5,24,1,58,1,66]),weighted:true)
        let oldXML = try Danmaku.parseXML(Data(#"<i><d p="0,1,25,16777215,0,0,x,1,2">A</d></i>"#.utf8))
        check(normal.count == 1 && normal.first?.weight == nil && oldXML.first?.weight == nil &&
              cloud.first?.weight == 3 && missing.first?.weight == 0,"source determines cloud ranks, including omitted protobuf defaults")
        check(BulletOptions(weight:4).visible(normal) == normal && BulletOptions(weight:4).visible(oldXML) == oldXML &&
              BulletOptions(weight:4).visible(cloud).isEmpty && BulletOptions(weight:3).visible(cloud) == cloud &&
              BulletOptions(weight:1).visible(missing).isEmpty,"filter known ranks only, inclusive boundary")
        var window = BulletWindow()
        let owner = BulletWindow.Source(session:UUID(),key:"cloud#1",cid:1,offline:false)
        window.move(to:owner,time:0,duration:720)
        let first = window.next(now:0)!
        window.accept(first,rows:normal,now:0)
        let neighbor = window.next(now:1)!
        let before = window.snapshot(replacing:BulletSnapshot())!
        check(window.move(to:owner,time:0,duration:720,requireWeights:true) && window.pending == nil &&
              !window.accept(neighbor,rows:normal,now:1,stop:true) && !window.stopped,
              "switch cancels pending prefetch, stale refusals do not suppress the new source")
        let weighted = window.next(now:2)!
        check(weighted.segment == 1 && weighted.requireWeights &&
              !window.move(to:owner,time:0,duration:720,requireWeights:true) && window.pending == weighted,
              "positive level changes re-filter the current source without a second fetch")
        window.accept(weighted,rows:cloud,now:2,weighted:true)
        check(window.snapshot(replacing:before) == nil,"hold the previous window until source change prefetch finishes")
        let preload = window.next(now:3)!
        check(preload.requireWeights && preload.segment == 2,"neighbor prefetch inherits the cloud source")
        window.accept(preload,rows:[],now:3,weighted:true)
        check(window.snapshot(replacing:before)?.rows == cloud && window.next(now:60) == nil,
              "an empty trusted neighbor is a successful segment")
        let local = Bullet(start:1,text:"local",id:"1",isSelf:true)
        check(window.add(local,for:owner),"retain pending echo while switching sources")
        window.move(to:owner,time:0,duration:720,requireWeights:false)
        let ordinary = window.next(now:4)!
        check(!ordinary.requireWeights,"disabling the filter returns to HTTP")
        window.accept(ordinary,rows:normal,now:4)
        let stale = window.next(now:5)!
        window.move(to:owner,time:0,duration:720,requireWeights:true)
        let newer = window.next(now:5)!
        check(!window.accept(stale,rows:[],now:5) && !window.accept(weighted,rows:[],now:5,weighted:true),
              "source A-B-A rejects both older request tokens")
        window.accept(newer,rows:normal,now:5)
        let rest = window.next(now:5)!
        window.accept(rest,rows:normal,now:5)
        check(window.rows == cloud + [local] && window.next(now:99) == nil,
              "fallback replaces neither previous cloud data nor an authoritative empty cloud segment")
        var cold = BulletWindow()
        cold.move(to:owner,time:0,duration:10,requireWeights:true)
        let fallback = cold.next(now:1)!
        cold.accept(fallback,rows:normal,now:2)
        check(cold.rows == normal && cold.next(now:31.99) == nil,"show fallback without treating HTTP values as cloud ranks")
        let retry = cold.next(now:32)!
        cold.accept(retry,rows:normal,now:32)
        check(cold.next(now:500) == nil && cold.rows == normal,"no continuous prefetch loop on HTTP fallback")
        var offline = BulletWindow()
        let file = BulletWindow.Source(session:UUID(),key:"local#2",cid:2,offline:true)
        offline.move(to:file,time:0,duration:20)
        let disk = offline.next(now:1)!
        check(!offline.move(to:file,time:0,duration:20,requireWeights:true) && offline.pending == disk &&
              !disk.requireWeights && !disk.allowXML,"local source never re-fetches when filter level changes")
        var catalog = CacheInventory(requested:CacheOptions(danmaku:true))
        catalog.segments = [1,2]
        catalog.cloudSegments = [2]
        let restored = try JSONDecoder().decode(CacheInventory.self,from:JSONEncoder().encode(catalog))
        check(restored.cloudSegments == [2] && CacheInventory.file(1) == "dm-1.pb" &&
              CacheInventory.file(1,weighted:true) != CacheInventory.file(1),
              "only explicitly weighted files and segments are eligible for offline filtering")
    }
    let video = BulletWindow.Source(session:session,key:"C#3",cid:3,offline:false)
    let first = Bullet(start:1,text:"one",id:"1")
    let second = Bullet(start:360,text:"two",id:"2")
    let third = Bullet(start:720,text:"three",id:"3")
    window.move(to:video,time:0,duration:1440)
    var shown = window.snapshot(replacing:BulletSnapshot())!
    let firstRequest = window.next(now:5)!
    window.accept(firstRequest,rows:[first],now:5)
    shown = window.snapshot(replacing:shown)!
    check(shown.rows == [first],"687 first anchor publishes before neighbors")
    let secondRequest = window.next(now:5)!
    window.accept(secondRequest,rows:[second],now:5)
    shown = window.snapshot(replacing:shown)!
    window.move(to:video,time:360,duration:1440)
    check(window.snapshot(replacing:shown) == nil,"687 no interim renderer reset while prefetching segment 3")
    let thirdRequest = window.next(now:6)!
    window.accept(thirdRequest,rows:[third],now:6)
    shown = window.snapshot(replacing:shown)!
    window.move(to:video,time:720,duration:1440)
    check(window.snapshot(replacing:shown) == nil && shown.rows == [first,second,third],
          "687 a rolling window keeps the displayed anchor across eviction")
    let failed = window.next(now:7)!
    window.accept(failed,rows:nil,now:7)
    shown = window.snapshot(replacing:shown)!
    check(shown.rows == [second,third],"687 release the prior segment once a neighbor fails")
    window.move(to:video,time:0,duration:1440)
    window.move(to:video,time:720,duration:1440)
    let back = window.next(now:8)!
    window.accept(back,rows:[third],now:8)
    check(failed.segment == 4 && back.segment == 3 && window.next(now:21.999) == nil,
          "687 a quick excursion does not reset the missing segment retry deadline")
    let retry = window.next(now:22)!
    check(retry.segment == 4 && window.next(now:22) == nil,"687 one retry becomes eligible exactly after 15 seconds")
    window.accept(retry,rows:[],now:22)
    check(window.next(now:200) == nil && window.snapshot(replacing:shown) == nil,
          "687 a valid empty retry does not flash the canvas or fetch again")
    var slow = BulletWindow()
    slow.move(to:video,time:360,duration:1440)
    let slowCenter = slow.next(now:0)!
    slow.accept(slowCenter,rows:nil,now:17)
    let slowBefore = slow.next(now:17)!
    slow.accept(slowBefore,rows:nil,now:34)
    let untried = slow.next(now:34)!
    check(untried.segment == 3,"687 two slow responses cannot starve an untried healthy neighbor")
    slow.accept(untried,rows:[third],now:51)
    check(slow.next(now:51)?.segment == 2,"687 once all neighbors have been tried retry the oldest eligible miss")
    let offline = BulletWindow.Source(session:session,key:"C#3",cid:3,offline:true,aid:24)
    window.move(to:offline,time:0,duration:50)
    let local = window.next(now:30)!
    window.accept(local,rows:nil,now:31)
    check(window.beginMetadata() == nil && !local.allowXML && window.next(now:500) == nil &&
          window.snapshot(replacing:shown)?.isEmpty == true,
          "687 corrupt local media never contacts the network or spins a retry timer")
}

// D03 · AdvancedDanmakuParserTest, AdvancedDanmakuOverlay and SpecialDanmakuThermalPolicyTest.
do {
    func parseMode7(_ json:String) -> AdvancedDanmaku? {
        AdvancedDanmakuParser.parse(json,startTimeMs:10_000)
    }
    func nearMode7(_ value:Double?,_ expected:Double) -> Bool { abs((value ?? .infinity)-expected) < 0.000001 }
    let relative = parseMode7(#"[0.5,0.5,"",2,"相对路径",0,0,0,0,0,0,"","","1","M100,100l50,0l0,50"]"#)
    check(relative?.path.count == 4 && nearMode7(relative?.path.last?.x,150.0/672) &&
          nearMode7(relative?.path.last?.y,150.0/438),"mode 7 prepends the origin and applies relative commands")
    let pixels = parseMode7(#"[0,0,"",2,"小数",0,0,0,0,2,0,"","","1","M 0,0 \n L 10.5, 21.25 \n l -3,2.5 1,1"]"#)
    check(pixels?.path.count == 4 && nearMode7(pixels?.path.last?.x,8.5/672) &&
          nearMode7(pixels?.path.last?.y,24.75/438),"mode 7 fractional path units are pixels, including repeated pairs and whitespace")
    let clipped = parseMode7(#"[0,0,"",1,"边界",0,0,0,0,1,0,"","","1","M0,0 L700,-20 l-100,120"]"#)
    check(nearMode7(clipped?.path.last?.x,600.0/672) && nearMode7(clipped?.path.last?.y,100.0/438),
          "mode 7 relative cursor uses original coordinates outside the visible frame")
    let malformed = parseMode7(#"[0,0,"",1,"非法",0,0,0,0,1,0,"","","1","M0,0 L10,10 100001,4 L80,90"]"#)
    check(malformed?.path.count == 1,"mode 7 outlier rejects the incomplete command and stops at the previous command")
    let flags = parseMode7(#"[" 336 ",219," 1 - 0 ",2,"字段",0,0,true,false,false,false,1,"",false]"#)
    check(flags?.endX == 0.5 && flags?.endY == 0.5 && flags?.translationDurationMs == 2000 &&
          flags?.noStroke == false && flags?.easing == .linear && flags?.alphaEnd == 0,
          "mode 7 booleans are not coordinates or zero-valued easing and numeric one is not a stroke flag")
    let linear = parseMode7(#"[0,0,"1-0",2,"旋转",90,90,336,219,2,0,true,"","0"]"#)
    check(linear?.path.isEmpty == true && linear?.noStroke == true && linear?.position(at:1000).x == 0.375,
          "mode 7 without a path interpolates the declared endpoints with easing")
    let bounds = CGRect(x:12,y:30,width:800,height:400)
    let glyphs = CGSize(width:40,height:20)
    let pose = linear?.placement(media:11,bounds:bounds,text:glyphs)
    check(pose?.center == CGPoint(x:332,y:190) && pose?.alpha == 0.5 && pose?.degrees == 90,
          "mode 7 translates within the video and rotates about the text center, keeping a 90 degree yaw readable")
    let before = linear?.placement(media:9.9,bounds:bounds,text:glyphs)
    let after = linear?.placement(media:12.1,bounds:bounds,text:glyphs)
    check(before?.center == CGPoint(x:32,y:40) && before?.alpha == 1 &&
          after?.center == CGPoint(x:432,y:240) && after?.alpha == 0,
          "mode 7 includes and clamps both 100 ms shoulders")
    check(linear?.placement(media:9.899,bounds:bounds,text:glyphs) == nil &&
          linear?.placement(media:12.101,bounds:bounds,text:glyphs) == nil,
          "mode 7 hides immediately outside the padded animation window")
    check(AdvancedDanmaku.fontSize(scale:0.1) == 7.5 && AdvancedDanmaku.fontSize(scale:1) == 25 &&
          AdvancedDanmaku.fontSize(scale:8) == 50,"mode 7 uses the parser size and user scale independent of viewport width")

    let delayed = DanmakuPlaybackTime(media:10,offset:4)
    let early = DanmakuPlaybackTime(media:10,offset:-4)
    check(delayed.standard == 6 && early.standard == 14 && delayed.media == early.media,
          "mode 7 follows the media clock, only ordinary rows use dmOffset")
    check(delayed.next(ordinary:9,advanced:11) == 11 && early.next(ordinary:15,advanced:12) == 11 &&
          delayed.next(ordinary:8,advanced:nil) == 12,"next wake compares both types in media seconds")
    check(DanmakuPlaybackTime(media:4,offset:99).standard == 0 && DanmakuPlaybackTime(media:4,offset:-99).standard == 64,
          "ordinary offset is limited to a minute and cannot make playback negative")
    let window = TimedDanmakuWindow([linear].compactMap { $0 }) { $0.displayWindow }
    let pending = window.sample(at:9.899)
    let onScreen = window.sample(at:9.9)
    check(pending.items.isEmpty && pending.next == 9.9 && onScreen.items.count == 1 && onScreen.next == nil,
          "advanced rows and next wake belong to a single window sample")
    check(window.sample(at:12.1).items.count == 1 && window.sample(at:12.101).items.isEmpty &&
          window.sample(at:8).next == 9.9,"mode 7 window rewinds without leaking a previous frame")

    check(DanmakuFramePulse.interval(thermal:.normal,count:36) == 0 &&
          DanmakuFramePulse.interval(thermal:.elevated,count:12) == 0.014583333 &&
          DanmakuFramePulse.interval(thermal:.elevated,count:13) == 0.029166667 &&
          DanmakuFramePulse.interval(thermal:.critical,count:1) == 0.029166667,
          "special frame interval follows the 12-object threshold with VSync jitter tolerance")
    var pulse = DanmakuFramePulse()
    pulse.step(timestamp:1,media:10,jump:1,thermal:.elevated,count:13)
    pulse.step(timestamp:1.016,media:10.016,jump:1,thermal:.elevated,count:13)
    check(pulse.serial == 2 && pulse.specialTime(moving:true,jump:1,media:10.016) == 10,
          "a dense elevated frame holds advanced animation only")
    pulse.step(timestamp:1.033,media:10.033,jump:1,thermal:.elevated,count:13)
    check(pulse.specialTime(moving:true,jump:1,media:10.033) == 10.033 &&
          pulse.specialTime(moving:false,jump:1,media:10.05) == nil &&
          pulse.specialTime(moving:true,jump:2,media:10.02) == nil,
          "special animation advances on a permitted frame and releases on pause or seek")
    pulse.step(timestamp:1.034,media:5,jump:2,thermal:.critical,count:1)
    check(pulse.specialTime(moving:true,jump:2,media:5) == 5,"mode 7 seeks immediately across a held frame")
    pulse.step(timestamp:1.035,media:5.001,jump:2,thermal:.critical,count:0)
    check(pulse.specialTime(moving:true,jump:2,media:5.001) == nil,"empty window releases thermal hold for the next row")
}

// b153a7191 DanmakuConfigPolicyTest and DanmakuPlaybackSyncPolicyTest.
// BasScriptParserTest and BasDanmakuOverlay: entirely synthetic, no network.
private func checkBasNavigation() throws {
    typealias Link = BasNavigation
    func parsed(_ target:String) -> Link? {
        BasScene.parse("def button b {text=\"打开\" target=\(target)}")?.elements.first?.attributes["target"]?.link
    }
    let aid = 1700012345
    guard let video = parsed("av {page=2; av=1700012345 time=1m30s}"),
          let episode = parsed("bangumi {seasonId=1699 episodeId=80041 time=250ms}"),
          let season = parsed("bangumi {seasonId=1699}"),
          let bv = CardVideoID("av\(aid)")?.bvid else { throw Failure("BAS 站内按钮解析失败") }
    check(video.destination == .video(aid,2) && video.seconds == 90 && video.prompt.contains("av1700012345"),
          "ID tokens do not use the smaller color limit")
    check(episode.destination == .bangumi(1699,80041) && episode.milliseconds == 250 && episode.seconds == 0,
          "keep the precise BAS time until the integer Detail navigation boundary")
    check(parsed("av {av=1}")?.destination == .video(1,1) &&
          parsed("bangumi {episodeId=2}")?.destination == .bangumi(nil,2),"numeric route defaults")
    check(parsed("av {av=2251799813685247 time=24h}")?.milliseconds == 86_400_000,
          "AV upper bound excludes the BV marker bit")
    for target in ["av {}", "av {av=0}", "av {av=01}", "av {av=+1}", "av {av=-1}",
                   "av {av=1.0}", "av {av=1e3}", "av {av=1%}", "av {av=0x10}", "av {av=１}",
                   "av {av=2251799813685248}", "av {av=9223372036854775808}", "av {av=2 page=0}",
                   "av {av=2 page=2147483648}", "av {av=2 time=25h}", "av {av=2 time=10}",
                   "av {av=1 av=2}", "av {av=2 time=0s time=1s}", "av {av=2 episodeId=1}",
                   "av {bvid=\"BV1234567890\"}", "av {av=2 bvid=\"BV1234567890\"}",
                   "av {av=2 url=\"https://example.invalid\"}", "av {av=1} run()",
                   "bangumi {}", "bangumi {seasonId=0}", "bangumi {episodeId=\"42\"}",
                   "bangumi {seasonId=1699 page=1}", "url {url=\"javascript:alert(1)\"}"] {
        check(BasScene.parse("def button b {target=\(target)}") == nil,"reject malformed or executable BAS navigation")
    }
    let pages = [["cid":11,"page":1,"duration":29],["cid":22,"page":2,"duration":91]]
    func metadata(_ rows:[[String:Int]]) throws -> VideoMetadata {
        try VideoMetadata(Wire(["aid":aid,"bvid":bv,"cid":11,"pages":rows]),expected:bv)
    }
    let detail = try metadata(pages),short = try metadata([["cid":22,"page":2,"duration":90]])
    check(video.video(detail)?.cid == 22 && video.video(short) == nil && parsed("av {av=1}")?.video(detail) == nil,
          "honor the requested page and reject another AV or out-of-range timestamps")
    check(parsed("av {av=1700012345 page=3}")?.video(detail) == nil,"no fallback to a different part")
    let refreshed = try metadata([pages[0]])
    guard let exact = video.video(detail) else { throw Failure("缺少选定分 P") }
    let strict = EpisodeGuide.exactPart(online:false,portrait:false,explicit:true,selected:true)
    let deleted = try? refreshed.playbackSelection(exact,requireExact:strict)
    check(deleted == nil,"BAS must not play the main part if the confirmed part was deleted")
    let entries = [["id":80040,"cid":20,"duration":20000],["id":80041,"cid":21,"duration":31000]]
    let info = Wire(["season_id":1699,"episodes":entries])
    check(season.bangumi(info)?.episode == 80040 && episode.bangumi(info)?.cid == 21,
          "season starts on main episode one, explicit episodes use their own CID")
    check(episode.bangumi(Wire(["season_id":1700,"episodes":entries])) == nil &&
          episode.bangumi(Wire(["season_id":1699,"episodes":[entries[0]]])) == nil &&
          episode.bangumi(Wire(["season_id":1699,"episodes":entries,"rights":["area_limit":1]])) == nil,
          "no season, episode or restricted playback substitution")
    let map = BulletHitMap(),scene = UUID(),revision = UUID(),size = CGSize(width:300,height:180)
    let rect = CGRect(x:20,y:20,width:100,height:48),point = CGPoint(x:42,y:40)
    guard let owner = map.replaceWindow(visibleItemCount:1) else { throw Failure("没有 BAS 窗口") }
    func publish(_ link:Link,_ frame:UInt64) {
        let row = BulletHitMap.Button(scene:scene,node:1,rect:rect,start:0,end:3,milliseconds:nil,label:rect,link:link)
        map.publishButtons([row],media:1,issued:frame,revision:revision,size:size,owner:owner)
    }
    publish(video,1)
    guard let held = map.captureButton(point,at:1,revision:revision,size:size) else { throw Failure("BAS 站内按钮未命中") }
    func release() -> BulletHitMap.Action? {
        map.confirmButton(held,point:point,at:1,revision:revision,size:size,duration:10)
    }
    check(release() == .ask(video),"the first click can only request confirmation, never seek the current item")
    publish(episode,2)
    check(release() == nil,"changing the target during a press cancels the click")
    let scope = HistoryScope()
    let origin = Link.Origin(media:"a#1",scope:scope,revision:revision,seek:1)
    let moved = Link.Origin(media:"a#1",scope:scope,revision:revision,seek:2)
    var gate = Link.Gate()
    gate.offer(video,from:origin)
    guard let first = gate.pending else { throw Failure("确认框缺少播放目标") }
    check(gate.approved == nil && !gate.consume(first,current:origin),"unconfirmed targets cannot navigate")
    gate = Link.Gate()
    gate.accept(first,current:origin)
    check(gate.approved == nil,"dismissal invalidates a delayed confirmation")
    gate.offer(episode,from:origin)
    guard let second = gate.pending else { throw Failure("确认框已失效") }
    gate.accept(first,current:origin)
    check(gate.approved == nil && gate.pending == second,"a stale alert cannot approve a new request")
    gate.accept(second,current:origin)
    check(gate.approved == second && !gate.consume(second,current:moved),"a seek while loading invalidates the result")
    gate.offer(episode,from:origin)
    guard let last = gate.pending else { throw Failure("站内确认不可用") }
    gate.accept(last,current:origin)
    check(gate.consume(last,current:origin) && !gate.consume(last,current:origin),"one confirmation allows only one navigation")
}
try checkBasNavigation()

private func checkDanmakuFlow() throws {
    let standard = DanmakuFlow().timing(width:1080)
    check(standard.scrollMillis == 8000 && standard.pinnedMillis == 4000,
          "default flow uses eight seconds and four seconds for pinned rows")
    func duration(_ factor:Double) -> Int {
        DanmakuFlow(duration:7,speedFactor:factor).timing(width:1080).scrollMillis
    }
    check(duration(0.5) == 14000 && duration(1) == 7000 &&
          duration(2) == 3500 && duration(3) == 2333,
          "larger scrolling speed factors shorten the crossing in whole milliseconds")
    check(duration(0) == 14000 && duration(5) == 2333 && duration(.nan) == 7000,
          "clamp out-of-range factors and fall back to normal for invalid data")
    check(DanmakuFlow.label(0.7) == "慢" && DanmakuFlow.label(1) == "中" &&
          DanmakuFlow.label(1.5) == "快","speed slider labels use the same direction as motion")
    let fixed = DanmakuFlow(duration:7,pinnedDuration:18,fixedVelocity:true,displayScale:3)
    check(fixed.timing(width:360).scrollMillis == 7000 && fixed.timing(width:720).scrollMillis == 14000 &&
          fixed.timing(width:720).pinnedMillis == 18000,"use physical pixels only for fixed scrolling motion")
    check(fixed.timing(width:0).scrollMillis == 7000 && fixed.timing(width:60).scrollMillis == 5250 &&
          fixed.timing(width:1600).scrollMillis == 17500,"unknown width and both viewport scale limits")
    let bounds = DanmakuFlow(duration:0.1,pinnedDuration:100).timing(width:1080)
    let invalid = DanmakuFlow(duration:.infinity,pinnedDuration:.nan,playbackRate:.nan).timing(width:50)
    check(bounds.scrollMillis == 1000 && bounds.pinnedMillis == 50000 &&
          invalid.scrollMillis == 8000 && invalid.pinnedMillis == 4000,
          "explicit timings accept one to fifty seconds, invalid timings use defaults")
    let fast = DanmakuFlow(duration:7,playbackRate:2).timing(width:400)
    let slow = DanmakuFlow(duration:7,playbackRate:0.25).timing(width:400)
    check(fast.scrollMillis == 3500 && fast.pinnedMillis == 2000 &&
          slow.scrollMillis == 28000 && slow.pinnedMillis == 16000,
          "wall lifetimes follow video rate for scrolling and fixed rows")
    check(fast.scroll == 7 && slow.scroll == 7 && fast.pinned == 4 && slow.pinned == 4 &&
          fast.progress(3.5,pinned:false) == 0.5 && slow.progress(2,pinned:true) == 0.5,
          "media time already includes the video rate and must not be accelerated twice")
    let capped = DanmakuFlow(playbackRate:8).timing(width:400)
    check(capped.scrollMillis == 2000 && capped.pinnedMillis == 1000 &&
          capped.scroll == 16 && capped.pinned == 8,"render speed caps at 4x while AVPlayer can run at 8x")
    let combined = DanmakuFlow(duration:7,speedFactor:3,playbackRate:2).timing(width:400)
    check(combined.scrollMillis == 1167 && combined.pinnedMillis == 2000 &&
          combined.lookback == 4 && combined.isPinned(4) && combined.isPinned(5) && !combined.isPinned(6),
          "truncate the base duration before rounding wall time and preserve independent pinned rows")
    check(combined.progress(0,pinned:false) == 0 && combined.progress(4,pinned:true) == nil &&
          combined.progress(-1,pinned:false) == nil && combined.progress(.nan,pinned:true) == nil,
          "rows are visible starting at their timestamp and expire at the exclusive end")
    let converted = DanmakuFlow(duration:2,pinnedDuration:20,staticToScroll:true).timing(width:400)
    check(!converted.isPinned(4) && !converted.isPinned(5) && converted.lookback == 2,
          "converted top and bottom rows occupy rolling lanes and inherit their lifetime")
    let delayed = DanmakuPlaybackTime(media:1,offset:3)
    let first = DanmakuPlaybackTime(media:3,offset:3)
    check(delayed.standard == 0 && delayed.ordinaryCursor == -2 && first.ordinaryCursor == 0 &&
          standard.progress(delayed.ordinaryCursor,pinned:true) == nil &&
          standard.progress(first.ordinaryCursor,pinned:true) == 0,
          "a row at zero stays pending until its positive delay elapses")
    let wake = delayed.next(ordinary:0,advanced:nil)
    check(DanmakuRenderPolicy.delay(visible:0,time:delayed.media,next:wake,speed:2) == 920 &&
          delayed.next(ordinary:0,advanced:2) == 2,
          "idle wake uses the unmodified player rate and respects earlier mode 7 data")
    let lane = DanmakuLane(start:1,width:76,reverse:false)
    check(lane.accepts(at:2,width:50,reverse:false,viewport:924,duration:10) &&
          !lane.accepts(at:2,width:180,reverse:false,viewport:924,duration:10),
          "reserve extra clearance for faster trailing text before sharing the same lane")
    check(!lane.accepts(at:9,width:64,reverse:true,viewport:924,duration:10) &&
          lane.accepts(at:11,width:64,reverse:true,viewport:924,duration:10),
          "opposite directions cannot collide in an occupied lane")
    let restored = try ConfigProfile.inspect(Data(#"""
    {"app":"BiliPai","schemaVersion":1,"sections":{"danmaku":{
       "dmDuration":50,"dmStaticDuration":1,"dmSpeed":2.75,
       "dmFixedVelocity":true,"dmStaticToScroll":false,"dmRefreshMode":2}}}
    """#.utf8))
    check(restored["dmDuration"] as? Double == 50 && restored["dmStaticDuration"] as? Double == 1 &&
          restored["dmSpeed"] as? Double == 2.75 && restored["dmFixedVelocity"] as? Bool == true &&
          restored["dmStaticToScroll"] as? Bool == false && restored["dmRefreshMode"] as? Int == 2,
          "flow settings restore with fractional speed and independent switches")
    let rejected = try ConfigProfile.inspect(Data(#"""
    {"app":"BiliPai","schemaVersion":1,"sections":{"danmaku":{
       "dmDuration":7,"dmStaticDuration":0,"dmSpeed":3.1,"dmRefreshMode":4}}}
    """#.utf8))
    check(rejected.count == 1 && rejected["dmDuration"] as? Double == 7,
          "legacy seven-second preference survives invalid new fields")
}
try checkDanmakuFlow()

// WebMaskParserTest, f58fb242f and MaskDanmaku. No network.
private func checkOfficialMasks() throws {
    let target = OfficialMask.Target(session:UUID(),key:"BV0000000012#4",cid:4)
    let info = Wire(["dm_mask":["cid":4,"fps":64,"mask_url":"//i0.hdslb.com/bfs/dm/test.webmask"]])
    let source = OfficialMask.Source(info,target:target)
    check(source?.url.absoluteString == "https://i0.hdslb.com/bfs/dm/test.webmask" && source?.fps == 60,
          "official mask uses the current player metadata and caps frame rate")
    let next = OfficialMask.Target(session:target.session,key:"BV0000000012#5",cid:5)
    check(OfficialMask.Source(info,target:next) == nil && OfficialMask.Source(Wire(),target:target) == nil,
          "a missing mask or different part is never reused")
    check(OfficialMask.address("https://i0.hdslb.com.example.org/a") == nil &&
          OfficialMask.address("https://x@i0.hdslb.com/a") == nil &&
          OfficialMask.address("https://i0.hdslb.com:8888/a") == nil &&
          OfficialMask.address("file:///tmp/local.svg") == nil,"official masks reject foreign and local URLs")
    func words(_ fields:[Int]) -> Data {
        var data = Data()
        for n in fields {
            var be = UInt32(n).bigEndian
            withUnsafeBytes(of:&be) { data.append(contentsOf:$0) }
        }
        return data
    }
    var archive = Data("MASK".utf8)
    archive.append(words([1,0,2,9,0,7,48,8,10000,6,64]))
    archive.append(Data(repeating:0,count:32))
    let chunks = OfficialMask.index(archive)
    check(chunks == [.init(start:0,end:10000,bytes:48..<64),.init(start:10000,end:20000,bytes:64..<80)],
          "MASK v1 has a big-endian 16-byte index and ignores reserved fields")
    var broken = archive
    broken[47] = 48
    check(OfficialMask.index(broken).isEmpty && OfficialMask.index(Data(archive.prefix(40))).isEmpty &&
          OfficialMask.index(Data(repeating:0,count:64)).isEmpty,"reject duplicate offsets, short index and wrong signature")
    var cache = OfficialMask.SessionCache()
    let old = cache.generation
    if let source,let reader = MaskReader(archive,source:source) {
        let stored = cache.store(reader,for:target,generation:old)
        let another = OfficialMask.Target(session:UUID(),key:target.key,cid:target.cid)
        check(stored && cache.cached(for:target) === reader && cache.cached(for:next) == nil &&
              cache.cached(for:another) == nil,"resume the same downloaded mask without sharing across CIDs or sessions")
        cache.clear()
        let late = cache.store(reader,for:target,generation:old)
        let fresh = cache.generation
        let mismatch = cache.store(reader,for:next,generation:fresh)
        check(!late && !mismatch && cache.cached(for:target) == nil,
              "memory pressure and explicit disable prevent a delayed fetch from restoring the old source")
    } else { check(false,"mask source and index fixture must initialize") }
    let svg = #"<svg viewBox="0 0 10 10"><rect x="2" width="8" height="10"/></svg>"#
    let xml = Data(svg.utf8)
    let payload = Data(("data:image/svg+xml;base64," + xml.base64EncodedString()).utf8)
    var packed = words([xml.count,0,120])
    packed.append(xml)
    var body = packed
    body.append(words([payload.count,0,460]))
    body.append(payload)
    body.append(words([900000,0,720]))
    let chunk = OfficialMask.Chunk(start:0,end:10000,bytes:48..<64)
    var edge = words([xml.count,0,10000])
    edge.append(xml)
    let boundary = OfficialMask.frames(edge,chunk:chunk,fps:20)
    check(boundary.first?.start == 10000 && boundary.first?.end == 10050,
          "the last sample on a chunk boundary survives for one frame")
    let rows = OfficialMask.frames(body,chunk:chunk,fps:20)
    check(rows.map(\.start) == [120,460] && rows.map(\.end) == [460,720],
          "raw and base64 SVG frames retain the first record and stop at malformed payloads")
    #if canImport(zlib)
    let compressed = Data(base64Encoded:"H4sIAAAAAAAC/2NgYHBigIAKm+KydIWyzNRyp/wKWyUDBQMFQxBSsrMpSk0uUQCKGSkplGemlGTYKlkoKWSkZqZnlNgqAVXo29noAzXbAQA99/jhTgAAAA==")!
    check(OfficialMask.inflateChunk(compressed) == packed,"GZIP payload decodes and verifies its trailer")
    var damaged = compressed
    damaged[damaged.count-5] ^= 1
    check(OfficialMask.inflateChunk(damaged) == nil && OfficialMask.inflateChunk(Data(compressed.dropLast())) == nil &&
          OfficialMask.inflateChunk(compressed,budget:10) == nil,
          "bad CRC and short GZIP input are ignored")
    #endif
    let window = OfficialMask.Window(target:target,frames:rows)
    check(window.drawing(at:0.119) == nil && window.drawing(at:0.12) != nil &&
          window.drawing(at:0.72) == nil && window.drawing(at:0.4) != nil &&
          window.drawing(at:.nan) == nil,"seek and backwards lookup choose the correct unshifted frame")
    let rect = CGRect(x:10,y:20,width:100,height:100)
    let matte = window.drawing(at:0.3)?.placed(in:rect)
    let horizontal = VideoFlip(horizontal:true)
    let reflected = window.drawing(at:0.3)?.placed(in:rect,flip:horizontal)
    check(reflected?.allows(CGPoint(x:108,y:50)) == false && reflected?.allows(CGPoint(x:80,y:50)) == true &&
          reflected?.allows(CGPoint(x:108,y:8)) == true,"the official matte reflects with the video and retains letterboxes")
    let sampleEdge = CGRect(x:0.125,y:0.25,width:0.25,height:0.125)
    let both = VideoFlip(horizontal:true,vertical:true)
    check(horizontal.sample(sampleEdge).minX == 0.625 && horizontal.sample(sampleEdge).minY == 0.25 &&
          both.sample(sampleEdge).minY == 0.625 && both.sample(both.sample(sampleEdge)) == sampleEdge,"glow samples the reflected source edges")
    check(both.enabled && both.x == -1 && both.y == -1 && !VideoFlip().enabled,"axes are independent and reset together")
    func permit(_ custom:Bool = true,_ ordinary:Bool = true,_ remote:Bool = false,_ picture:Bool = false,_ q:Int = 80) -> Bool {
        VideoFlip.available(custom:custom,ordinary:ordinary,remote:remote,picture:picture,quality:q)
    }
    check(permit() && !permit(false) && !permit(true,false) && !permit(true,true,true) && !permit(true,true,false,true)
          && [125,126,129].allSatisfy { !permit(true,true,false,false,$0) },"do not transform native controls, HDR, PiP or external playback")
    check(matte?.allows(CGPoint(x:12,y:50)) == false && matte?.allows(CGPoint(x:40,y:50)) == true &&
          matte?.allows(CGPoint(x:12,y:8)) == true,"edge occlusion uses the entire viewport and preserves letterboxes")
    let nested = #"<svg viewBox="0 0 10 10"><g transform="translate(0 10) scale(.1,-.1)"><path fill-rule="evenodd" d="M0 0h100v100H0Z M25 25 l50 0 0 50 -50 0z"/></g></svg>"#
    func viewport(_ aspect:String,_ shape:String) -> MaskDrawing.Placement? {
        let text = "<svg width='200' height='100' viewBox='10 20 100 100' \(aspect)>\(shape)</svg>"
        return MaskDrawing.decode(Data(text.utf8))?.placed(in:CGRect(x:0,y:0,width:200,height:100))
    }
    let full = "<rect x='10' y='20' width='100' height='100'/>"
    let centered = viewport("",full)
    check(centered?.allows(CGPoint(x:12,y:50)) == false && centered?.allows(CGPoint(x:60,y:50)) == true &&
          centered?.allows(CGPoint(x:188,y:50)) == false,"xMidYMid meet centers a square viewBox in a wider viewport")
    let stretched = viewport("preserveAspectRatio='none'",full)
    check(stretched?.allows(CGPoint(x:12,y:50)) == true && stretched?.allows(CGPoint(x:188,y:50)) == true,
          "none scales both axes independently and honors the nonzero viewBox origin")
    let sliced = viewport("preserveAspectRatio='xMaxYMax slice'","<rect x='10' y='70' width='100' height='25'/>")
    check(sliced?.allows(CGPoint(x:12,y:5)) == true && sliced?.allows(CGPoint(x:12,y:75)) == false,
          "slice crops the oversize axis using the requested alignment")
    let tiny = "<svg viewBox='0 0 1e-300 1'><rect width='1' height='1'/></svg>"
    check(MaskDrawing.decode(Data(tiny.utf8)) == nil,"near-zero viewport dimensions cannot overflow the placement")
    let transformed = MaskDrawing.decode(Data(nested.utf8))?.placed(in:rect)
    check(transformed?.allows(CGPoint(x:60,y:70)) == false && transformed?.allows(CGPoint(x:20,y:30)) == true,
          "inverted Potrace scale and even-odd holes preserve the person silhouette")
    let shapes = #"<svg width="100px" height="100"><defs><circle r="100"/></defs><polygon points="0,0 40,0 0,40"/><circle cx="70" cy="70" r="10"/></svg>"#
    let primitives = MaskDrawing.decode(Data(shapes.utf8))?.placed(in:rect)
    check(primitives?.allows(CGPoint(x:20,y:30)) == true && primitives?.allows(CGPoint(x:80,y:90)) == true &&
          primitives?.allows(CGPoint(x:60,y:70)) == false,"shape union ignores definitions outside the painted group")
    check(MaskDrawing.decode(Data("<!DOCTYPE svg><svg/>".utf8)) == nil &&
          MaskDrawing.decode(Data("<svg><script/></svg>".utf8)) == nil &&
          MaskDrawing.decode(Data("<svg><path d='M0,0 C NaN'/></svg>".utf8)) == nil,
          "untrusted or unsupported SVG never substitutes a generic mask")
    let hits = BulletHitMap(),revision = UUID(),size = CGSize(width:120,height:140)
    let hit = BulletHitMap.Hit(rect:rect,row:Bullet(start:0,text:"test"))
    hits.publish([hit],at:0.3,revision:revision,size:size,mask:matte)
    check(hits.capture(CGPoint(x:12,y:50),at:0.3,revision:revision,size:size) == nil &&
          hits.capture(CGPoint(x:40,y:50),at:0.3,revision:revision,size:size) != nil,
          "a hidden portion of a partially visible row is not a tap target")
    let preferences = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"danmaku":{"dmOfficialMask":true}}}"#.utf8))
    check(preferences["dmOfficialMask"] as? Bool == true,"restore only the opt-in flag, never mask content")
}
try checkOfficialMasks()

// D04 · e44cced2a DanmakuClickCapture, DanmakuContextMenu, DanmakuReportParityPolicyTest
do {
    let revision = UUID(),size = CGSize(width:320,height:180)
    let point = CGPoint(x:15,y:12),rect = CGRect(x:0,y:0,width:80,height:22)
    let rows = [Bullet(start:1,text:"看 01:00",userID:" aBc ",id:"31",likes:7),
                Bullet(start:2,text:"看 01:00",userID:"123",id:"32",likes:2)]
    let first = BulletOptions().visible(rows)[0]
    let next = Bullet(start:1.1,text:"下一条",id:"33")
    let hits = BulletHitMap()
    hits.publish([.init(rect:rect,row:next),.init(rect:rect,row:first)],at:1,revision:revision,size:size)
    check(hits.capture(point,at:2,revision:revision,size:size) == nil,"tap rejects stale canvas time")
    check(hits.capture(point,at:1,revision:UUID(),size:size) == nil,"tap rejects stale source")
    check(hits.capture(point,at:1,revision:revision,size:.zero) == nil,"tap rejects stale viewport")
    let token = hits.capture(point,at:1,revision:revision,size:size)!
    hits.publish([.init(rect:rect,row:next)],at:1.3,revision:revision,size:size)
    check(hits.frozen(revision:revision,size:size)?.row.id == "31","touch-down freezes the topmost row")
    let chosen = hits.confirm(token,revision:revision,size:size)
    check(chosen?.text == "看 01:00 x2" && chosen?.rawText == "看 01:00" && chosen?.likes == 9,"moving rows do not replace the merged tap while a double tap is pending")
    check(hits.confirm(token,revision:revision,size:size) == nil,"tap confirmation is single-use")
    check(hits.frozen(revision:revision,size:size)?.row == chosen,"confirmed row is held while the menu is open")
    hits.release(token)
    check(hits.frozen(revision:revision,size:size) == nil,"dismiss releases the confirmed row")
    let cancelled = hits.capture(point,at:1.3,revision:revision,size:size)!
    hits.release(cancelled)
    check(hits.confirm(cancelled,revision:revision,size:size) == nil,"cancelled drags and double taps cannot open a menu")
    let fresh = hits.capture(point,at:1.3,revision:revision,size:size)!
    hits.release(cancelled)
    check(hits.frozen(revision:revision,size:size)?.row == next,"late cancellation cannot release another touch")
    check(hits.confirm(fresh,revision:revision,size:.zero) == nil,"orientation change invalidates pending capture")
    let old = hits.capture(point,at:1.3,revision:revision,size:size)!
    hits.clear()
    hits.publish([.init(rect:rect,row:next)],at:1.3,revision:revision,size:size)
    check(hits.confirm(old,revision:revision,size:size) == nil,"hiding and restoring a layer cannot revive its pending tap")

    let previousMap = BulletHitMap()
    previousMap.publish([.init(rect:rect,row:first)],at:3,revision:revision,size:size)
    let pendingID = previousMap.capture(point,at:3,revision:revision,size:size)!
    let replacementMap = BulletHitMap()
    previousMap.publish([.init(rect:rect,row:first)],at:3,revision:revision,size:size)
    check(replacementMap.confirm(pendingID,revision:revision,size:size) == nil &&
          replacementMap.frozen(revision:revision,size:size) == nil,"D04 an old canvas cannot move its touch into a new playhead")
    check(Danmaku.postProgress(359.9999) == 359999 && Danmaku.postProgress(360) == 360000 &&
          Danmaku.postProgress(.infinity) == nil && Danmaku.postProgress(-1) == nil,
          "D04 the server and the echo use the same millisecond before a segment boundary")
    let action = DanmakuInteractionPolicy.self
    check(action.jumpSeconds(first.rawText,duration:120) == 60,"jump comes from the merged original, not the displayed count")
    check(action.jumpSeconds("🎬 1:02:03 好看",duration:4000) == 3723,"three-part danmaku timestamp")
    check(action.jumpSeconds("99:59",duration:6000) == 5999,"two-part timestamp accepts up to 99 minutes")
    check(["00:00","02:00","02:01","01:99","100:00","1:2",":1:00","1:00:","1:60:00","01:01:60","1:00:01:02"].allSatisfy {
        action.jumpSeconds($0,duration:120) == nil
    },"reject invalid and out-of-video timestamps")
    check(action.jumpSeconds("100:00",duration:99999) == nil && action.jumpSeconds("1:60:00",duration:99999) == nil,"never take a suffix of malformed timestamps")
    check(action.jumpSeconds("01:00",duration:.nan) == nil && action.jumpSeconds("01:00",duration:0) == nil,"unknown duration cannot seek")
    let block = action.keyword(first.rawText)!
    check(BulletOptions(words:block).visible(rows).isEmpty,"block merged original before remerging")
    for raw in ["regex:.*","/foo/","@user","uid:123","一，二","A,B","abc\nregex:.*","[\"hello\"]"] {
        let rule = action.keyword(raw)!
        let stored = DanmakuRules.append("原有",rule:rule)
        check(DanmakuRules.parse(stored) == ["原有",rule] && DanmakuRules.matches(content:raw,rule:rule),"literal keyword roundtrip \(raw)")
        check(!DanmakuRules.matches(content:"foo",rule:rule,userHash:"123"),"comment cannot inject a block rule \(raw)")
    }
    let sender = action.sender(first,mid:123)!
    check(sender == "uid:aBc" && BulletOptions(words:sender).visible(rows) == [rows[1]],"trim opaque hash and rebuild from the remaining sender")
    check(action.sender(rows[1],mid:123) == "hash:123" && action.sender(rows[1],mid:456) == "hash:123",
          "numeric protocol hashes remain explicit and independent of the viewer's MID")
    check(action.sender(Bullet(userID:"xx\nregex:.*"),mid:0) == nil && action.sender(Bullet(userID:"abc",isSelf:true),mid:0) == nil,"refuse line injection and local echoes")
}

do {
    let cancelled = URLError(.cancelled)
    let origin = BulletWindow.Source(session:UUID(),key:"retry#1",cid:1,offline:false,aid:42)
    var page = BulletWindow()
    page.move(to:origin,time:0,duration:60)
    check(Danmaku.stopRequests(cancelled) && Danmaku.restriction(cancelled) == nil,
          "cancel does not switch to XML or permanently stop the segment window")
    if let info = page.beginMetadata() {
        page.finishMetadata(info,count:nil,stop:Danmaku.restriction(cancelled) != nil)
    } else { check(false,"expected the initial segment index request") }
    if let request = page.next(now:0) {
        page.accept(request,rows:nil,now:1,stop:Danmaku.restriction(cancelled) != nil)
        check(!page.stopped && page.next(now:15.99) == nil,"a cancelled segment still respects the retry deadline")
        check(page.next(now:16)?.segment == 1,"cancelled URL session may recover on this CID")
    } else { check(false,"cancelled metadata may still use the duration hint") }
}
// Android 02dd47ca5 · DanmakuClickPolicyTest, DanmakuManager and ByteDanceDanmakuEngine.
do {
    let policy = DanmakuInteractionPolicy.self
    check(policy.shouldPerformHitTest(0) && policy.shouldPerformHitTest(8_000),"accept exact click budget")
    check(!policy.shouldPerformHitTest(-1) && !policy.shouldPerformHitTest(8_001),"reject invalid and dense windows")
    let special = TimedDanmakuWindow([1,9]) { (Double($0),Double($0)+1) }
    let frame = special.sample(at:1.5)
    check(special.count == 2 && frame.items == [1] && frame.next == 9,"count the entire advanced window")
    check(!policy.shouldPerformHitTest(7_999 + special.count),"off-screen advanced items count toward the budget")
    special.trimCache()
    check(special.nextStart == 1 && special.count == 2 && frame.items == [1],"trim resets cursors and keeps in-flight values intact")
    check(special.active(at:1.6) == [1] && special.active(at:9.1) == [9],"rebuild after trim, even at an adjacent timestamp")

    let hits = BulletHitMap(),revision = UUID()
    let size = CGSize(width:320,height:180),point = CGPoint(x:5,y:5)
    let rect = CGRect(x:0,y:0,width:20,height:20)
    let first = BulletHitMap.Hit(rect:rect,row:Bullet(text:"first",id:"1"))
    let next = BulletHitMap.Hit(rect:rect,row:Bullet(text:"next",id:"2"))
    let initial = hits.replaceWindow(visibleItemCount:8_000)!
    hits.publish([first],at:1,revision:revision,size:size,owner:initial)
    let pending = hits.capture(point,at:1,revision:revision,size:size)!
    let dense = hits.replaceWindow(visibleItemCount:8_001)
    check(dense == nil && hits.confirm(pending,revision:revision,size:size) == nil,"dense replacement drops a pending menu")
    hits.publish([first],at:1,revision:revision,size:size,owner:initial)
    check(hits.capture(point,at:1,revision:revision,size:size) == nil,"late draw cannot restore a dense window's hit map")
    let current = hits.replaceWindow(visibleItemCount:1)!
    hits.publish([next],at:1,revision:revision,size:size,owner:current)
    hits.publish([first],at:1,revision:revision,size:size,owner:initial)
    hits.clear(owner:initial)
    let tap = hits.capture(point,at:1,revision:revision,size:size)!
    check(hits.confirm(tap,revision:revision,size:size) == next.row,"late draw and disappear cannot overwrite a reused revision")
    check(hits.frozen(revision:revision,size:size,owner:initial) == nil,"old renderer cannot freeze a new selection")
    hits.clear(owner:current)
    hits.publish([next],at:1,revision:revision,size:size,owner:current)
    check(hits.frozen(revision:revision,size:size,owner:current) == nil &&
          hits.capture(point,at:1,revision:revision,size:size) == nil,"hide drops selection and rejects queued frames")
}

// DanmakuRepositoryPolicyTest, DanmakuClickPolicyTest, DanmakuReportParityPolicyTest,
// DanmakuContextMenuPolicyTest. In-memory data only, no service actor or HTTP.
do {
    let scope = HistoryScope(primary:71,history:89)
    let source = BulletWindow.Source(session:UUID(),key:"BVfixture",cid:414,offline:false,scope:scope)
    let other = Bullet(text:"别人",userID:"aabbccdd",id:"123456789",likes:3)
    let local = Bullet.confirmed(Wire(["dmid_str":"123456790"]),text:"我的",time:2,mode:1,size:25,color:0xffffff,uid:71)
    let marked = Bullet(text:"服务端标记",userID:"e812f",id:"123456791",isSelf:true)
    guard let target = DanmakuActionTarget(row:other,source:source,scope:scope),
          let mine = DanmakuActionTarget(row:local,source:source,scope:scope),
          let claimed = DanmakuActionTarget(row:marked,source:source,scope:scope) else { throw Failure("弹幕身份构造失败") }
    check(!target.mine && target.sender == "aabbccdd" && target.senderRule != nil,"anonymous sender preserved without attempting to identify owner")
    check(mine.mine && claimed.mine && mine.sender == nil && claimed.senderRule == nil,"confirmed local MID and protocol self flag authorize own menu")
    check(!other.mine(89) && !Bullet(userID:"89").mine(scope.primary),"separate watch history owner cannot recall a danmaku")
    check(DanmakuActionTarget(row:other,source:source,scope:HistoryScope()) == nil,"guest cannot acquire a write target")
    let offline = BulletWindow.Source(session:source.session,key:source.key,cid:source.cid,offline:true,scope:scope)
    check(DanmakuActionTarget(row:other,source:offline,scope:scope) == nil,"offline playback has no write target")
    let badSource = BulletWindow.Source(session:source.session,key:source.key,cid:0,offline:false,scope:scope)
    check(DanmakuActionTarget(row:other,source:badSource,scope:scope) == nil,"invalid CID cannot target an action")
    for id in ["","0","-1","+12","01","local-123","9223372036854775808"] {
        check(DanmakuActionTarget(row:Bullet(id:id),source:source,scope:scope) == nil,"reject non-server or noncanonical dmid")
    }
    let login = HistoryScope(primary:71,history:89)
    check(DanmakuActionTarget(row:other,source:source,scope:login) == nil,"same account relogin invalidates old menu scope")
    let next = BulletWindow.Source(session:UUID(),key:source.key,cid:source.cid,offline:false,scope:scope)
    check(DanmakuActionTarget(row:other,source:next,scope:scope) != target,"reopening the same video starts a different session")
    check(DanmakuAction.preview("  这是一条很长很长很长很长的弹幕内容  ") == "这是一条很长很长很长很长的弹幕...","recall preview matches upstream")
    check(DanmakuAction.preview("  一 \n  二  ") == "一 二","recall preview flattens whitespace")
    check(DanmakuReport.reasons.map { $0.id } == [1,2,3,4,5,6,7,8,9,10,12,13,11],"danmaku reason order and server codes")
    check(DanmakuReport(reason:0,explanation:"") == nil && DanmakuReport(reason:99,explanation:"test") == nil &&
          DanmakuReport(reason:11,explanation:" \n ") == nil,"missing or invalid reason and empty Other cannot submit")
    check(DanmakuReport(reason:8,explanation:"old draft")?.explanation == "","hidden explanation does not follow a changed reason")
    guard let report = DanmakuReport(reason:11,explanation:"  说明  ") else { throw Failure("弹幕举报表单构造失败") }
    let stats = try DanmakuAction.stats.request(target)
    check(!stats.0.post && stats.1 == ["oid":"414","ids":"123456789"],"stats uses oid and ids")
    let like = try DanmakuAction.like(true).request(target)
    let unlike = try DanmakuAction.like(false).request(target)
    check(like.0.post && like.1["oid"] == "414" && like.1["op"] == "1" && unlike.1["op"] == "2" &&
          like.1["dmid"] == target.dmid && like.1["platform"] == "web_player","like and unlike form data")
    check(like.1["spmid"] == "333.788.0.0" && like.1["from_spmid"] == "333.788.0.0" &&
          like.1["polaris_app_id"] == "100" && like.1["polaris_platform"] == "5" &&
          like.1["statistics"] == #"{"appId":100,"platform":5,"abtest":"","version":""}"#,"player source fields match upstream")
    let reportForm = try DanmakuAction.report(report).request(target)
    check(reportForm.0.post && reportForm.1 == ["cid":"414","dmid":target.dmid,"reason":"11","content":"说明"],"trimmed report uses cid and dmid")
    let recall = try DanmakuAction.recall.request(mine)
    check(recall.0.post && recall.1 == ["cid":"414","dmid":mine.dmid],"recall uses cid and dmid only")
    for status in [-101,-111,-352,-412,401,403,412,429,36704] {
        check(!DanmakuAction.permitsFollowUp(after:Failure("denied",status)),
              "refused report must not submit another network write")
    }
    check(!DanmakuAction.permitsFollowUp(after:CancellationError()) &&
          !DanmakuAction.permitsFollowUp(after:URLError(.cancelled)),"cancellation stops both network writes")
    check(DanmakuAction.permitsFollowUp(after:Failure("invalid report",-400)),
          "independently chosen block can still follow an invalid report form")
    let sender = try DanmakuAction.blockSender.request(target)
    check(sender.0.post && sender.1 == ["type":"2","filter":"aabbccdd"],"sender block only submits the selected sender")
    check((try? DanmakuAction.recall.request(target)) == nil && (try? DanmakuAction.report(report).request(mine)) == nil &&
          (try? DanmakuAction.blockSender.request(mine)) == nil,"action layer checks ownership independently from UI")
    check([stats,like,unlike,reportForm,recall,sender].allSatisfy { $0.1["csrf"] == nil && $0.1["access_key"] == nil },"forms leave credentials to the bound session")
    for invalid in [true,false,0,-1,1.5,"+14","014","1e2","14 ","9223372036854775808",NSNull()] as [Any] {
        let bad: [String:Any] = ["type":2,"id":invalid,"filter":"aabbccdd"]
        let response = Wire(["code":0,"data":bad] as [String:Any])
        check((try? DanmakuAction.blockSender.result(response,for:target)) == nil,
              "cloud block requires a positive integer identifier")
    }
    let validBlock = Wire(["code":0,"data":["type":2,"id":14,"filter":"aabbccdd"]] as [String:Any])
    let textBlock = Wire(["code":0,"data":["type":2,"id":"14","filter":"aabbccdd"]] as [String:Any])
    check((try? DanmakuAction.blockSender.result(textBlock,for:target)) == .blocked,
          "cloud block accepts a canonical decimal ID string")
    let wrongBlock = Wire(["code":0,"data":["type":2,"id":14,"filter":"different"]] as [String:Any])
    check((try? DanmakuAction.blockSender.result(validBlock,for:target)) == .blocked &&
          (try? DanmakuAction.blockSender.result(wrongBlock,for:target)) == nil,"cloud block must confirm the selected sender")
    let good = Wire(["code":0,"data":[target.dmid:["likes":98,"user_like":1,"id_str":target.dmid]]] as [String:Any])
    check((try? DanmakuAction.stats.result(good,for:target)) == .stats(DanmakuVote(count:98,liked:true)),"stats matches exact dmid")
    check((try? DanmakuAction.stats.result(good,for:mine)) == nil,"wrong dmid cannot replace current vote")
    let mixed = Wire([target.dmid:["likes":98,"user_like":0,"id_str":"555"] as [String:Any]])
    check(DanmakuVote(data:mixed,dmid:target.dmid) == nil,"mismatched id_str does not change menu")
    check(DanmakuVote(data:Wire([target.dmid:["likes":-4,"user_like":0]]),dmid:target.dmid)?.count == 0,"clamp negative vote count")
    check((try? DanmakuAction.like(false).result(Wire(["code":65006]),for:target)) == .existingLike(true) &&
          (try? DanmakuAction.like(true).result(Wire(["code":65004]),for:target)) == .existingLike(false),"server repeat replies repair local state")
    check((try? DanmakuAction.report(report).result(Wire(["code":65006]),for:target)) == nil,"repeat-like code is not report success")
    check((try? DanmakuAction.recall.result(Wire(["code":false]),for:mine)) == nil &&
          (try? DanmakuAction.like(true).result(Wire(["code":"invalid"]),for:target)) == nil,"reject boolean or malformed success")
    for code in [36301,36302,36303,-101,-111] {
        check((try? DanmakuAction.recall.result(Wire(["code":code]),for:mine)) == nil,"recall limit, permission and expiry are failures")
    }
    check(DanmakuVote(count:Int.max,liked:false).confirming(true).count == Int.max &&
          DanmakuVote(count:0,liked:true).confirming(false).count == 0,"vote updates saturate")
    var window = BulletWindow()
    window.move(to:source,time:0,duration:600)
    guard let pending = window.next(now:0) else { throw Failure("弹幕测试分段未启动") }
    let duplicateRows = [Bullet(start:1,text:"相同",userID:"A",id:target.dmid,likes:2),
                         Bullet(start:2,text:"相同",userID:"B",id:"77",likes:40)]
    let mergedVote = BulletOptions().visible(duplicateRows).first
    check(mergedVote?.likes == 42 && mergedVote?.id == target.dmid && mergedVote?.targetLikes == 2,
          "a merged vote uses the individual dmid count, not all 42 votes")
    check(BulletOptions(merge:false).visible(duplicateRows).last?.targetLikes == 40,
          "unmerged vote uses the individual count")
    _ = window.remember(.existingLike(true),for:target,fallbackCount:mergedVote?.targetLikes ?? 0)
    check(window.votes[target.dmid] == DanmakuVote(count:2,liked:true),"65006 repairs state without counting another vote")
    _ = window.remember(.existingLike(false),for:target,fallbackCount:0)
    check(window.votes[target.dmid] == DanmakuVote(count:2,liked:false),"65004 repairs state without deducting another vote")
    check(window.remember(.stats(.init(count:3,liked:false)),for:target,fallbackCount:0),"save confirmed stats in this window")
    _ = window.remember(.liked(true),for:target,fallbackCount:0)
    _ = window.remember(.liked(true),for:target,fallbackCount:0)
    check(window.votes[target.dmid] == DanmakuVote(count:4,liked:true),"duplicate likes do not inflate count")
    check(window.remember(.reported,for:target,fallbackCount:0) && window.reported.contains(target.dmid),"remember report across menu reopen")
    check(!window.remember(.recalled(""),for:target,fallbackCount:0) && !window.remember(.reported,for:mine,fallbackCount:0),"reject mismatched owner responses")
    check(window.add(marked,for:source) && window.remember(.recalled(""),for:claimed,fallbackCount:0),"remove confirmed local echo")
    check(!window.add(marked,for:source) && !window.remember(.reported,for:target,fallbackCount:0),"reject repeat report and late local echo after recall")
    _ = window.accept(pending,rows:[marked,other],now:1)
    check(window.rows.map { $0.id } == [other.id],"late segment cannot revive a recalled row")
    window.move(to:next,time:0,duration:600)
    check(window.recalled.isEmpty && window.reported.isEmpty && window.votes.isEmpty &&
          !window.remember(.liked(true),for:target,fallbackCount:0),"new same-CID session rejects stale results and starts clean")
}

// Toggle during a pending segment and during the subsequent metadata read.
// Keep the current login's server confirmations without keeping render data.
do {
    let scope = HistoryScope(primary:41,history:42)
    let owner = BulletWindow.Source(session:UUID(),key:"BVtoggle",cid:400,offline:false,aid:20,scope:scope)
    let first = Bullet(start:1,text:"同文",userID:"sender",id:"101")
    let mine = Bullet(start:2,text:"同文",userID:"41",id:"102",isSelf:true)
    guard let target = DanmakuActionTarget(row:first,source:owner,scope:scope),
          let own = DanmakuActionTarget(row:mine,source:owner,scope:scope) else { throw Failure("开关弹幕测试身份错误") }
    var window = BulletWindow()
    window.move(to:owner,time:0,duration:720)
    let meta = window.beginMetadata()!
    window.finishMetadata(meta,count:2,stop:false)
    let initial = window.next(now:0)!
    window.accept(initial,rows:[first,mine],now:0)
    let neighbor = window.next(now:1)!
    let vote = DanmakuVote(count:12,liked:true)
    check(window.remember(.stats(vote),for:target,fallbackCount:0) &&
          window.remember(.reported,for:target,fallbackCount:0) &&
          window.remember(.recalled("ok"),for:own,fallbackCount:0),"confirm three actions on two server ids")
    window.reset(keeping:owner)
    check(window.source == nil && window.retainedSource == owner && window.pending == nil &&
          window.metadata == nil && window.segments.isEmpty && window.rows.isEmpty && window.next(now:30) == nil,
          "hidden layer releases readers, retries and rows")
    check(!window.remember(.liked(false),for:target,fallbackCount:0) && !window.add(mine,for:owner),
          "hidden layer rejects stale action responses and echoes")
    window.move(to:owner,time:0,duration:720)
    let interrupted = window.beginMetadata()!
    window.reset(keeping:owner)
    window.reset(keeping:owner)
    let hidden = window
    window.move(to:owner,time:0,duration:720)
    let latest = window.beginMetadata()!
    check(!window.finishMetadata(interrupted,count:nil,stop:true) && window.metadata == latest && !window.stopped,
          "an old metadata refusal cannot stop the resumed layer")
    window.finishMetadata(latest,count:2,stop:false)
    let reload = window.next(now:40)!
    check(!window.accept(neighbor,rows:[mine],now:41) && window.pending == reload,
          "pre-toggle neighbor cannot replace the new anchor")
    window.accept(reload,rows:[first,mine],now:41,wholeVideo:true)
    check(window.rows == [first] && !window.add(mine,for:owner) && window.recalled.contains(mine.id),
          "XML and late echo cannot restore a confirmed recall after re-enabling")
    check(window.votes[first.id] == vote && window.reported.contains(first.id) &&
          !window.remember(.reported,for:target,fallbackCount:0),"confirmed votes and reports survive two toggles")
    let again = HistoryScope(primary:41,history:42)
    let other = HistoryScope(primary:90,history:42)
    let history = HistoryScope(primary:41,history:71,session:scope.session)
    let variants:[BulletWindow.Source] = [
        .init(session:owner.session,key:owner.key,cid:400,offline:false,aid:20,scope:again),
        .init(session:owner.session,key:owner.key,cid:400,offline:false,aid:20,scope:other),
        .init(session:owner.session,key:owner.key,cid:400,offline:false,aid:20,scope:history),
        .init(session:owner.session,key:owner.key,cid:400,offline:false,aid:20),
        .init(session:UUID(),key:owner.key,cid:400,offline:false,aid:20,scope:scope),
        .init(session:owner.session,key:owner.key,cid:401,offline:false,aid:20,scope:scope),
        .init(session:owner.session,key:"BVother",cid:400,offline:false,aid:20,scope:scope),
        .init(session:owner.session,key:owner.key,cid:400,offline:false,aid:21,scope:scope),
        .init(session:owner.session,key:owner.key,cid:400,offline:true,aid:20,scope:scope)
    ]
    for variant in variants {
        var switched = hidden
        switched.move(to:variant,time:0,duration:720)
        check(switched.votes.isEmpty && switched.reported.isEmpty && switched.recalled.isEmpty &&
              switched.retainedSource == nil && !switched.remember(.liked(false),for:target,fallbackCount:0),
              "login, history, session, key, CID, aid and offline changes reject retained actions")
        var switchedWhileHidden = hidden
        switchedWhileHidden.reset(keeping:variant)
        switchedWhileHidden.move(to:owner,time:0,duration:720)
        check(switchedWhileHidden.votes.isEmpty && switchedWhileHidden.reported.isEmpty &&
              switchedWhileHidden.recalled.isEmpty,"hidden A-B-A switch discards the first owner's actions")
    }
    var stopped = hidden
    stopped.reset()
    stopped.move(to:owner,time:0,duration:720)
    check(stopped.votes.isEmpty && stopped.reported.isEmpty && stopped.recalled.isEmpty,
          "a full playback reset is not a display toggle")
}

// Exercise the actual request actor with scripted HTTP responses. No URLSession is used.
private actor SponsorScript {
    struct Reply: Sendable {
        let code:Int
        let body:String
        let headers:[String:String]
        init(_ code:Int,_ body:String = "",_ headers:[String:String] = [:]) {
            self.code = code
            self.body = body
            self.headers = headers
        }
    }
    private var replies:[Reply]
    private(set) var requests:[URLRequest] = []
    init(_ replies:[Reply]) { self.replies = replies }
    nonisolated func loader() -> SponsorSegmentLoader {
        SponsorSegmentLoader(sender:{ request in try await self.send(request) })
    }
    private func send(_ request:URLRequest) throws -> (Data,URLResponse) {
        requests.append(request)
        guard let url = request.url,!replies.isEmpty else { throw SponsorLoadError.invalid }
        let reply = replies.removeFirst()
        guard let response = HTTPURLResponse(url:url,statusCode:reply.code,httpVersion:nil,headerFields:reply.headers)
        else { throw SponsorLoadError.invalid }
        return (Data(reply.body.utf8),response)
    }
}

private func exerciseSponsorRequests() async -> [(Bool,String)] {
    var results:[(Bool,String)] = []
    let bv = "BV1bY4y1v7Mb"
    let primary = SponsorBlock.defaultBase
    let legacy = "https://legacy.invalid/api"
    let path = "/api/skipSegments/" + SponsorBlockClient.hashPrefix(bv)
    let grouped = #"[{"videoID":"BV1bY4y1v7Mb","segments":[{"cid":41,"category":"sponsor","segment":[2,5],"UUID":"first"},{"cid":42,"category":"intro","segment":[3,6],"UUID":"second"}]}]"#
    let direct = #"[{"category":"sponsor","segment":[2,5],"UUID":"one"}]"#
    let script = SponsorScript([.init(200,grouped),.init(404)])
    let loader = script.loader()
    async let badge = try? loader.badge(bv,server:primary)
    async let first = try? loader.load(bases:[primary],bvid:bv,cid:41,categories:["sponsor","intro"])
    let (flag,part) = await (badge,first)
    let next = try? await loader.load(bases:[primary],bvid:bv,cid:42,categories:["sponsor","intro"])
    let calls = await script.requests
    results.append((flag?.present == true && part?.map(\.uuid) == ["first"] && next?.map(\.uuid) == ["second"],
                    "shared request retains separate badge and per-part decisions"))
    results.append((calls.count == 1 && calls.first?.url?.path == path && calls.first?.url?.query == nil &&
                    calls.first?.value(forHTTPHeaderField:"Cookie") == nil &&
                    calls.first?.value(forHTTPHeaderField:"Origin") == "https://github.com/jay3-yy/BiliPai",
                    "overlapping badge and playback use one hash request without the BV or cookies"))
    await loader.clear()
    let lost = await loader.peek(bv,server:primary)
    let fresh = try? await loader.badge(bv,server:primary)
    let empty = try? await loader.load(bases:[primary],bvid:bv,cid:41,categories:["sponsor"])
    let count = await script.requests.count
    results.append((lost == nil && fresh?.present == false && empty?.isEmpty == true && count == 2,
                    "clearing both caches rechecks the next 404 once"))

    let old = SponsorScript([.init(405),.init(200,direct),.init(200,"[]")])
    let fallback = old.loader()
    let scoped = try? await fallback.load(bases:[legacy],bvid:bv,cid:41,categories:["aigc_video","sponsor"])
    let before = await fallback.peek(bv,server:legacy)
    let whole = try? await fallback.badge(bv,server:legacy)
    let urls = await old.requests.compactMap { $0.url?.absoluteString }
    results.append((scoped?.first?.uuid == "one" && before == nil && whole?.present == false &&
                    urls == [legacy + "/skipSegments/0000",legacy + "/skipSegments?videoID=" + bv + "&cid=41&category=sponsor",
                             legacy + "/skipSegments?videoID=" + bv + "&category=sponsor"],
                    "legacy capability is probed once and scoped queries never seed all-part badges"))

    let refusal = SponsorScript([.init(429,"",["Retry-After":"300"])])
    let blocked = refusal.loader()
    let denied = try? await blocked.badge(bv,server:primary)
    let blockedAgain = try? await blocked.load(bases:[primary],bvid:"BVother",cid:42,categories:["intro"])
    let refusedCount = await refusal.requests.count
    results.append((denied == nil && blockedAgain == nil && refusedCount == 1,"429 stops mirror, retry and legacy requests for this origin"))

    let mirror = SponsorScript([.init(503),.init(200,grouped,["Cache-Control":"no-store"]),.init(200,grouped)])
    let multiple = mirror.loader()
    let once = try? await multiple.load(bases:[primary],bvid:bv,cid:41,categories:["sponsor"])
    let notSaved = await multiple.peek(bv,server:primary)
    let recheck = try? await multiple.badge(bv,server:primary)
    let hosts = await mirror.requests.compactMap { $0.url?.host }
    results.append((once?.first?.server == SponsorBlock.backupBase && notSaved == nil && recheck?.present == true &&
                    hosts == [primary,SponsorBlock.backupBase,SponsorBlock.backupBase].compactMap { URL(string:$0)?.host },
                    "a 503 selects the backup, no-store is not cached and a healthy mirror remains preferred"))
    if let item = Media(Wire(["bvid":bv,"cid":41,"aid":1,"title":"离线测试","duration":100])) {
        var config = SponsorBlockConfig()
        config.userID = String(repeating:"A",count:32)
        config.enabled = true
        let store = SponsorScript([.init(200,grouped)])
        let onlyWifi = store.loader()
        let saved = try? await onlyWifi.download(item,config:config,wifi:true)
        let replay = saved.flatMap { OfflineSponsorPolicy.decode($0,for:item,config:config) }
        let requests = await store.requests
        results.append((replay?.map(\.uuid) == ["first"] && requests.count == 1 &&
                        requests.first?.allowsCellularAccess == false,"Wi-Fi-only snapshot covers the requested part without cellular data"))
        let transient = SponsorScript([.init(200,grouped,["Cache-Control":"no-store"])])
        let rejected = try? await transient.loader().download(item,config:config,wifi:false)
        results.append((rejected == nil,"sponsor no-store prevents disk persistence too"))
        let offline = SponsorScript([])
        let local = offline.loader()
        config.dataSourceMode = .localOnly
        let skip = try? await local.download(item,config:config,wifi:true)
        let skipped = await offline.requests
        results.append((skip == nil && skipped.isEmpty,"local-only download does not probe or send any requests"))
    } else { results.append((false,"offline fixture requires a valid media item")) }
    return results
}

// main.swift is synchronous. Bound the wait and keep the worker independent of the main queue.
private final class SponsorRequestChecks: @unchecked Sendable {
    private let finished = DispatchSemaphore(value:0)
    private var results:[(Bool,String)] = []
    func run() {
        Task.detached {
            self.results = await exerciseSponsorRequests()
            self.finished.signal()
        }
        guard finished.wait(timeout:.now() + 10) == .success else {
            check(false,"sponsor request tests timed out")
            return
        }
        for (passed,message) in results { check(passed,message) }
    }
}
SponsorRequestChecks().run()

// OfflineSponsorPlayback, DownloadPersistencePolicyTest and LocalSponsorDetectorTest.
private func checkOfflineSponsors() {
    guard let item = Media(Wire(["bvid":"BV1bY4y1v7Mb","cid":41,"aid":1,"title":"离线测试","duration":100])) else {
        check(false,"missing offline test fixture")
        return
    }
    let modern = CacheInventory(requested:CacheOptions(),hasSponsorSnapshot:true)
    let legacy = try? JSONDecoder().decode(CacheInventory.self,from:Data(#"{"requested":{"captions":false,"danmaku":false},"captions":false,"segments":[],"expected":0,"size":0}"#.utf8))
    check(legacy != nil && legacy?.hasSponsorSnapshot == nil && modern.summary.contains("已存空降数据"),"pre-snapshot downloads still decode")
    var config = SponsorBlockConfig()
    config.userID = String(repeating:"Z",count:32)
    let remote = SponsorSegment(start:2,end:6,category:"sponsor",action:"skip",uuid:"r",server:SponsorBlock.backupBase)
    let local = SponsorSegment(start:12,end:16,category:"sponsor",action:"skip",uuid:"mine",local:true)
    let original = SavedVideo(item:item,separateAudio:true,bytes:1200,createdAt:7)
    let revision = UUID()
    func supplement(_ live:SavedVideo,_ length:Int = 217) -> SavedVideo? {
        OfflineSponsorPolicy.replacing(original,current:live,length:length,revision:revision)
    }
    guard let next = supplement(original) else { check(false,"legacy cache cannot be supplemented"); return }
    check(next.bytes == 1417 && next.resources?.size == 217 && next.resources?.sponsorBytes == 217 &&
          next.createdAt == 7 && next.item.key == original.item.key && next.separateAudio &&
          OfflineSponsorPolicy.attachment(next) != OfflineSponsorPolicy.file,"supplement preserves legacy movie identity and accounts for its new attachment")
    check(supplement(next) == nil && supplement(original,0) == nil &&
          supplement(original,OfflineSponsorPolicy.limit + 1) == nil,"reject superseded, empty or oversized supplement")
    var redownload = original
    redownload.createdAt = 8
    check(supplement(redownload) == nil,"late supplement cannot overwrite a re-downloaded video")
    let replacement = OfflineSponsorPolicy.replacing(next,current:next,length:107,revision:UUID())
    check(replacement?.bytes == 1307 && replacement?.resources?.size == 107,
          "replacing a damaged attachment subtracts the old bytes exactly once")
    var competing = next
    competing.resources?.sponsorRevision = UUID()
    check(OfflineSponsorPolicy.replacing(next,current:competing,length:217,revision:UUID()) == nil,
          "identical byte counts cannot hide a concurrent replacement")
    let invalid = SavedVideo(item:item,separateAudio:false,bytes:Int64.max)
    check(OfflineSponsorPolicy.replacing(invalid,current:invalid,length:1,revision:UUID()) == nil,
          "corrupt metadata cannot overflow the cache index")
    check(!OfflineSponsorPolicy.eligible(item,config:config),"disabled assistant never downloads attachments")
    config.enabled = true
    config.dataSourceMode = .hybrid
    guard let payload = OfflineSponsorPolicy.encode([remote,local],for:item,config:config),
          let decoded = OfflineSponsorPolicy.decode(payload,for:item,config:config) else {
        check(false,"offline snapshot must round trip")
        return
    }
    let json = String(decoding:payload,as:UTF8.self)
    check(!json.contains(config.userID) && !json.contains("https://") && !json.contains("mine"),"attachment stores no server address, local rows or user identifier")
    check(decoded.map(\.uuid) == ["r"] && decoded[0].server == nil && !decoded[0].allowsFeedback(offline:true),"offline community feedback remains unavailable")
    let empty = OfflineSponsorPolicy.encode([],for:item,config:config)
    check(empty.flatMap { OfflineSponsorPolicy.decode($0,for:item,config:config) } == [],"successful empty snapshot remains distinct from failed reads")
    var other = item
    other.cid += 1
    check(OfflineSponsorPolicy.decode(payload,for:other,config:config) == nil,"cannot apply cached data from another part")
    other.cid = item.cid
    other.bv = "BV0000107750"
    check(OfflineSponsorPolicy.decode(payload,for:other,config:config) == nil,"cannot apply cached data from another video")
    config.serverURL = SponsorBlock.backupBase
    check(OfflineSponsorPolicy.decode(payload,for:item,config:config) == nil,"different primary ignores the previous snapshot even when its mirror served it")
    config.serverURL = SponsorBlock.defaultBase
    config.dataSourceMode = .localOnly
    check(OfflineSponsorPolicy.decode(payload,for:item,config:config) == nil,"local-only ignores remote data already on disk")
    config.dataSourceMode = .hybrid
    check(OfflineSponsorPolicy.decode(payload.dropLast(),for:item,config:config) == nil,"truncated attachment is ignored")
    var bad = remote
    bad.end = .infinity
    check(OfflineSponsorPolicy.encode([bad],for:item,config:config) == nil,"reject nonfinite segment")
    let chapters = [Chapter(start:1,end:10,seek:1,text:"品牌合作",image:""),
                    Chapter(start:10,end:11,seek:10,text:"互动提醒",image:""),
                    Chapter(start:11,end:25,seek:11,text:"尾声",image:""),
                    Chapter(start:80,end:120,seek:80,text:"Ending",image:"")]
    let inferred = OfflineSponsorPolicy.detected(chapters,duration:100)
    check(inferred.map(\.category) == ["sponsor","outro"] && inferred.last?.end == 100,"ignore one second and early outro, clip to duration")
    check(OfflineSponsorPolicy.category("  OP  ",start:240,duration:500) == "intro" &&
          OfflineSponsorPolicy.category("OP",start:241,duration:500) == nil,"intro cutoff")
    check(OfflineSponsorPolicy.category("关于广告设计方案中的常见错误与经验总结",start:2,duration:600) == nil &&
          OfflineSponsorPolicy.category("推广",start:2,duration:600) == "sponsor","short generic terms cannot match a long chapter title")
    check(OfflineSponsorPolicy.category("ED",start:55,duration:100) == "outro" &&
          OfflineSponsorPolicy.category("前情回顾",start:55,duration:100) == "preview","outro cutoff and preview")
    var library = LocalSponsorLibrary()
    func play(_ rows:[SponsorSegment]) -> [SponsorSegment] {
        OfflineSponsorPolicy.playback(item,remote:rows,library:library,chapters:chapters,duration:100,config:config)
    }
    check(play(decoded).map(\.uuid) == ["r"],"do not infer chapters when valid remote rows exist")
    let fallback = play([])
    guard let first = fallback.first else { check(false,"missing chapter fallback"); return }
    var cursor = SponsorCursor()
    let step = cursor.update(2,rows:fallback,config:config)
    check(first.chapter && first.local && first.allowsFeedback(offline:true) && step.skip == nil && step.marker == first,
          "inferred chapter is manual by default even for automatic sponsor categories")
    config.localLowConfidenceManualOnly = false
    check(cursor.update(2,rows:fallback,config:config).skip == first,"explicitly enabling inferred automatic skips honors the category setting")
    config.localDetectChaptersEnabled = false
    check(play([]).isEmpty,"independent chapter opt-out")
    config.localDetectChaptersEnabled = true
    library.suppress(first,for:item,now:1)
    check(play([]).map(\.category) == ["outro"],"respect local suppression of a chapter")
    check(remote.canHideCached(config,offline:true) && !remote.canHideCached(config,offline:false) &&
          !first.canHideCached(config,offline:true),"local-only hide action is separate from votes and local editing")
    library.suppress(remote,for:item,now:2)
    check(play(decoded).map(\.category) == ["outro"],"hybrid suppresses community rows before choosing chapter fallback")
    let saved = LocalSponsorSegmentRecord(id:remote.uuid,bvid:item.bv,cid:item.cid,startMs:30000,endMs:34000)
    var libraryCopy = LocalSponsorLibrary(segments:[saved])
    libraryCopy.suppress(remote,for:item,now:3)
    check(libraryCopy.segments == [saved] && libraryCopy.suppressed.count == 1,
          "hiding a community row cannot delete an unrelated local entry with the same identifier")
    check(libraryCopy.query(item,duration:100) == [saved.toSponsorSegment()] &&
          libraryCopy.visible(decoded,for:item,config:config).isEmpty,
          "remote UUID collisions do not hide unrelated local time ranges")
    let legacyHide = SuppressedSponsorSegment(bvid:item.bv,cid:item.cid,segmentId:remote.uuid,fingerprint:"")
    check(LocalSponsorPolicy.isSuppressed([legacyHide],bvid:item.bv,cid:item.cid,segment:remote),
          "existing suppression entries keep matching their IDs")
    var nextPart = item
    nextPart.cid += 1
    check(library.visible(decoded,for:item,config:config).isEmpty &&
          library.visible(decoded,for:nextPart,config:config) == decoded &&
          library.visible(decoded,for:other,config:config) == decoded,"community suppression is scoped to video and part")
    libraryCopy.suppressed.removeAll()
    check(libraryCopy.visible(decoded,for:item,config:config) == decoded,"restoring a hidden marker works without a network refresh")
    var blank = remote
    blank.uuid = " "
    libraryCopy.suppress(blank,for:item,now:4)
    check(!blank.canHideCached(config,offline:true) && libraryCopy.suppressed.isEmpty,"empty remote ID cannot hide a time range")
    config.dataSourceMode = .remoteOnly
    check(!remote.canHideCached(config,offline:true) && library.visible(decoded,for:item,config:config) == decoded,
          "remote-only mode neither offers nor applies local suppression")
    check(play([]).isEmpty && play(decoded).map(\.uuid) == ["r"],"remote-only ignores local rules and never synthesizes chapters")
    let mute = SponsorSegment(start:2,end:8,category:"jumpscare",action:"mute",uuid:"mute")
    _ = cursor.update(3,rows:[mute],config:config)
    check(cursor.shouldMute,"mute entered")
    cursor.retainMutes(at:3,rows:[remote])
    check(!cursor.shouldMute,"removing an active mute restores audio even when other rows remain")
}
checkOfflineSponsors()

// SponsorBlockClientPolicyTest and SponsorFeedBadgePolicyTest (0.14.8). No real network.
do {
    let bv = "BV1bY4y1v7Mb"
    let other = "BV0000107750"
    let server = SponsorBlock.backupBase
    let body = Data("""
        [{"videoID":"BV0000107750","segments":[{"cid":"41","category":"selfpromo","segment":[3,5],"UUID":"collision"}]},
         {"videoID":"BV1bY4y1v7Mb","segments":[
            {"cid":"42","category":"sponsor","segment":[10,15],"UUID":"other-part"},
            {"cid":41,"category":"sponsor","segment":[18.913,32.876],"UUID":"selected"},
            {"cid":41,"category":"intro","segment":[1,3],"UUID":"disabled-intro"},
            {"category":"sponsor","segment":[34,35],"UUID":"unscoped"},
            {"cid":"41","category":"aigc_voiceover","actionType":"full","segment":[0,0],"UUID":"voiceover"}]}]
        """.utf8)
    check(SponsorBlockClient.hashPrefix(bv) == SponsorBlockClient.hashPrefix(other),"fixture shares one four-digit prefix")
    let decoded = try? SponsorBucket.decode(body,status:200,server:server,etag:"v1",now:10)
    check(decoded?.expires == 310 && decoded?.badge(bv) == true && decoded?.badge(other) == false,"five-minute hash result separates sponsor from self promotion")
    let selected = decoded?.rows(bv,cid:41,categories:["sponsor","aigc_voiceover"]) ?? []
    check(selected.map(\.uuid) == ["voiceover","selected"] && selected.last?.server == server,"matching part and category only, retain original mirror")
    check(decoded?.rows(other,cid:41,categories:["selfpromo"]).first?.uuid == "collision","hash collisions remain independently addressable")
    check(decoded?.rows(bv,cid:0,categories:["sponsor"]).count == 3,"badge lookup covers the whole video")
    check(decoded?.rows(bv,cid:43,categories:["sponsor"]).isEmpty == true,"unscoped hash rows never skip a different part")
    let invalidIDs = Data("""
        [{"videoID":"BV1bY4y1v7Mb","segments":[
          {"cid":true,"category":"sponsor","segment":[10,15]},
          {"cid":1,"category":"sponsor","segment":[false,15]},
          {"cid":1,"category":"sponsor","segment":[0,true]},
          {"cid":-1,"category":"sponsor","segment":[10,15]},
          {"cid":"9223372036854775808","category":"sponsor","segment":[10,15]}]},
         {"videoID":"BV1bY4y1v7Mb","cid":true,"segments":[{"category":"sponsor","segment":[2,4]}]},
         {"videoID":"BV1bY4y1v7Mb","cid":1,"segments":[{"category":"sponsor","cid":"2","segment":[2,4]}]}]
        """.utf8)
    let rejected = try? SponsorBucket.decode(invalidIDs,status:200,server:server,now:0)
    check(rejected?.badge(bv) == false && rejected?.rows(bv,cid:1,categories:["sponsor"]).isEmpty == true,
          "malformed time, boolean cid and conflicting parent never become valid skips on part one")
    let refreshed = try? SponsorBucket.decode(Data(),status:304,server:server,stale:decoded,now:310)
    check(refreshed?.expires == 610 && refreshed?.etag == "v1" && refreshed?.badge(bv) == true,"304 keeps body and original validator")
    let replaced = try? SponsorBucket.decode(Data(),status:304,server:server,etag:"v2",stale:refreshed,now:610)
    check(replaced?.etag == "v2" && replaced?.badge(other) == false,"304 can replace the validator")
    check((try? SponsorBucket.decode(Data(),status:304,server:server,now:0)) == nil,"reject orphan 304")
    let empty = try? SponsorBucket.decode(Data(),status:404,server:server,now:25)
    check(empty?.expires == 145 && empty?.badge(bv) == false,"404 is a two-minute negative response")
    check((try? SponsorBucket.decode(Data("[]".utf8),status:200,server:server,now:25))?.expires == 145,"empty 200 shares the 404 lifetime")
    let noStore = try? SponsorBucket.decode(Data(),status:304,server:server,control:"private, No-Store",stale:decoded,now:310)
    check(noStore?.expires == 0 && noStore?.badge(bv) == true,"no-store response is usable only for current consumers")
    check((try? SponsorBucket.probe(Data("[]".utf8),status:200,server:server)) == true,"custom grouped node can return an empty array")
    check((try? SponsorBucket.probe(Data("[{}]".utf8),status:200,server:server)) == nil,"malformed probes never enable legacy lookup")
    for status in [404,405,501] {
        check((try? SponsorBucket.probe(Data(),status:status,server:server)) == false,"legacy capability signal \(status)")
    }
    for status in [401,403,412,429] {
        check((try? SponsorBucket.probe(Data(),status:status,server:server)) == nil &&
              !SponsorLoadError.status(status).canFailOver,"explicit refusal \(status) blocks retry on a mirror or by ID")
    }
    check(SponsorLoadError.status(503).canFailOver,"server faults allow another hash mirror")
    check(SponsorBucket.cooldown("5") == 5 && SponsorBucket.cooldown(nil) == 30,"honor Retry-After seconds or default cooldown")
    check(SponsorBucket.cooldown("Thu, 01 Jan 1970 00:01:00 GMT",now:Date(timeIntervalSince1970:40)) == 20,"honor HTTP date without consulting the network")
    let direct = SponsorBlockClient.directURL(base:server,bvid:bv,cid:0,categories:["sponsor","sponsor","aigc_script"])
    check(direct?.absoluteString == server + "/skipSegments?videoID=" + bv + "&category=sponsor","all-part lookup omits cid and removes legacy-unsupported markers")
    let part = SponsorBlockClient.segmentsURL(base:server,bvid:bv,cid:41,categories:["sponsor","intro"])
    check(part?.absoluteString == server + "/skipSegments?videoID=" + bv + "&cid=41&category=intro&category=sponsor","legacy part queries encode repeated categories in sorted order")
    let directBody = Data(#"[{"category":"sponsor","segment":[3,5],"UUID":"legacy"}]"#.utf8)
    let legacy = try? SponsorBucket.decode(directBody,status:200,server:server,directID:bv,now:0)
    check(legacy?.rows(bv,cid:41,categories:["sponsor"]).first?.uuid == "legacy","part-specific direct result may omit cid")
    check(SponsorBlockClient.segmentsURL(base:server,bvid:bv,cid:41,categories:["aigc_video"]) == nil,"do not issue unsupported legacy requests")
    var config = SponsorBlockConfig()
    config.userID = String(repeating:"A",count:32)
    check(SponsorFeedGate(bv,config:config,offline:false) == nil,"no queries while disabled")
    config.enabled = true
    check(SponsorFeedGate(bv,config:config,offline:false)?.server == SponsorBlock.defaultBase,"old preferences inherit default enabled feed badges")
    // SponsorFeedBadgePolicyTest and IdUtils.av2bv. All aliases share one request and local lookup key.
    let canonical = "BV17x411w7KC"
    let expectedGate = SponsorFeedGate(canonical,config:config,offline:false)
    check(expectedGate?.bvid == canonical &&
          ["  BV17x411w7KC  ","bv17x411w7KC","av170001","AV170001"," aV170001 "].allSatisfy {
              SponsorFeedGate($0,config:config,offline:false) == expectedGate
          },"preserve case-sensitive BV suffixes and normalize AV card aliases before badge lookup")
    check(CardVideoID("av286347735")?.bvid == "BV17f4y1R7YS" &&
          CardVideoID("av2251799813685247")?.bvid == "BV1aPPTfmvQq","known AV and largest allowed 51-bit aid")
    check(["","BV","bV17x411w7KC","BV1?","av","av0","av-1","av+1","av 2","avabc","av１２",
           "av2251799813685248","av9999999999999999999999","170001","bangumi:12345","dynamic:67890"].allSatisfy {
               SponsorFeedGate($0,config:config,offline:false) == nil
           },"no badge lookup for malformed, overflow or non-video identifiers")
    let avCard = Media(Wire(["bvid":"av170001","title":"App feed"]))
    check(avCard?.bv == canonical && avCard?.aid == 170001 &&
          Media(Wire(["bv_id":"bv17x411w7KC"]))?.bv == canonical,
          "video rows reach the recommendation and player card views with a canonical BV")
    check(Media(Wire(["bvid":"BVshort"])) == nil && Media(Wire(["id":170001,"param":170001])) == nil &&
          Media(Wire(["bvid":"av170001","is_ad":1])) == nil,
          "wire video validation still rejects short, unrelated and advertising rows")
    check(SponsorFeedGate("av170001",config:config,offline:true) == nil &&
          SponsorFeedGate(bv,config:config,offline:true) == nil,"no remote-only queries while offline")
    config.dataSourceMode = .hybrid
    let offline = SponsorFeedGate(bv,config:config,offline:true)
    check(offline?.server == "" && offline?.local == true,"offline hybrid cards only read the local library")
    let offlineAV = SponsorFeedGate("av170001",config:config,offline:true)
    let localAV = LocalSponsorLibrary(segments:[
        LocalSponsorSegmentRecord(id:"alias",bvid:canonical,cid:1,startMs:2000,endMs:4000)
    ])
    check(offlineAV?.server == "" && offlineAV?.local == true && localAV.hasSponsor(offlineAV?.bvid ?? ""),
          "offline AV cards find existing local BV records without a network route")
    config.dataSourceMode = .localOnly
    check(SponsorFeedGate(bv,config:config,offline:false)?.server == "","local-only mode has no remote route")
    config.feedBadgeEnabled = false
    check(SponsorFeedGate(bv,config:config,offline:false) == nil,"independent feed opt-out")
    check([1,2,3,4,5,100].map { SponsorFeedGate.retrySeconds($0) } == [5,10,20,40,60,60],"bounded exponential retry")
    let first = LocalSponsorSegmentRecord(id:"s",bvid:bv,cid:2,startMs:500,endMs:2700)
    let second = LocalSponsorSegmentRecord(id:"p",bvid:other,cid:1,startMs:500,endMs:2700,category:"selfpromo")
    var library = LocalSponsorLibrary(segments:[first,second])
    check(library.hasSponsor(bv) && !library.hasSponsor(other),"local badges look across parts but count only sponsorship")
    library.suppressed = [SuppressedSponsorSegment(bvid:bv,cid:1,segmentId:"s",fingerprint:"")]
    check(library.hasSponsor(bv),"suppressing a different part does not hide this badge")
    library.suppressed[0].cid = 2
    check(!library.hasSponsor(bv),"local suppression removes the last sponsor badge")
    var cache = SponsorCache<String,Int>(limit:2)
    cache.put("a",1)
    cache.put("b",2)
    _ = cache.get("a")
    cache.put("c",3)
    let oldest = cache.get("b")
    let touched = cache.get("a")
    check(oldest == nil && touched == 1,"bounded LRU promotes reused entries")
    cache.put("a",nil)
    check(cache.get("a") == nil,"no-store replaces even an expired entry")
    cache.clear()
    check(cache.get("c") == nil,"clear removes remaining values")
}

// AmbientFramePolicyTest, PlayerAmbientGlowPolicyTest
do {
    typealias Ambient = AmbientFramePolicy
    check(Ambient.sampleSize(1920,1080) == (96,54) && Ambient.sampleSize(1080,1920) == (54,96),"ambient preserves both aspect ratios")
    check(Ambient.sampleSize(1,10000) == (1,96) && Ambient.sampleSize(1,1) == (96,96),"ambient narrow and square frames")
    check(Ambient.intervalMS(saving:false,still:false) == 125 && Ambient.intervalMS(saving:true,still:true) == 500,"ambient moving and reduced rates")
    check(Ambient.intervalMS(saving:true,still:false) == 250 && Ambient.intervalMS(saving:false,still:true) == 250,"ambient low power or static halves cadence")
    check(abs(Ambient.opacity(strength:2,full:true,light:true)-0.672) < 0.00001,"ambient fullscreen strength")
    check(abs(Ambient.opacity(strength:0,full:false,light:true)-0.081) < 0.00001,"ambient light theme softens inline glow")
    check(Ambient.opacity(strength:9,full:false,light:false) == 0.30,"ambient invalid level falls back to standard")
    let screen = CGRect(x:0,y:0,width:2000,height:900)
    let pillar = CGRect(x:200,y:0,width:1600,height:900)
    let sides = Ambient.edges(video:pillar,viewport:screen,full:true)
    check(sides.count == 2 && sides.first?.bounds == CGRect(x:-50,y:0,width:250,height:900) &&
          sides.last?.bounds == CGRect(x:1800,y:0,width:250,height:900),"ambient full height side strips extend past viewport")
    check(sides.allSatisfy { $0.mirrorX && !$0.mirrorY && $0.source.height == 1 && $0.source.minY == 0 },"ambient pillarbox mirrors outward only")
    let box = CGRect(x:100,y:80,width:1100,height:680)
    let all = Ambient.edges(video:box,viewport:screen,full:true)
    let corner = all.first { $0.x == -1 && $0.y == -1 }
    check(all.count == 8 && corner?.bounds == CGRect(x:-25,y:-20,width:125,height:100),"ambient edge and corner geometry")
    check(corner?.mirrorX == true && corner?.mirrorY == true && corner?.source.width == 0.16 && corner?.source.height == 0.16,"ambient corner shares mirrored edge depth")
    check(all.allSatisfy { $0.bounds.intersection(box).isEmpty },"ambient never covers real picture")
    let inline = Ambient.edges(video:box,viewport:screen,full:false)
    let left = inline.first { $0.x == -1 && $0.y == 0 }
    check(inline.count == 5 && inline.allSatisfy { $0.y <= 0 && !$0.mirrorX && !$0.mirrorY },"inline glow excludes bottom and lower corners")
    check(left?.source.minX == 0.10 && left?.source.minY == 0.22 && left?.bounds.width == 30,"inline uses the inset source and 30 point radius")
    check(Ambient.edges(video:screen,viewport:screen,full:false).isEmpty &&
          Ambient.edges(video:screen.insetBy(dx:-40,dy:-40),viewport:screen,full:true).isEmpty,"no sampling consumer on filled or zoomed picture")
    check(Ambient.edges(video:.null,viewport:screen,full:true).isEmpty &&
          Ambient.edges(video:screen.offsetBy(dx:2500,dy:0),viewport:screen,full:true).isEmpty,"reject missing and off-screen video geometry")

    var analyzer = AmbientFrameAnalyzer()
    func rows(_ bar:UInt8,_ fill:UInt8) -> [UInt8] {
        var result = [UInt8]()
        for y in 0..<54 {
            let value = y < 8 || y >= 46 ? bar : fill
            for _ in 0..<96 { result.append(contentsOf:[value,value,value,255]) }
        }
        return result
    }
    let bars = rows(0,255),full = CGRect(x:0,y:0,width:96,height:54),crop = CGRect(x:0,y:8,width:96,height:38)
    check(analyzer.analyze(bars,width:96,height:54,nowMS:0) == full && analyzer.transitionMS == 120,"ambient first frame is uncropped")
    check(analyzer.analyze(bars,width:96,height:54,nowMS:400) == full &&
          analyzer.analyze(bars,width:96,height:54,nowMS:1000) == full,"ambient detects bars at most once a second")
    check(analyzer.analyze(bars,width:96,height:54,nowMS:2000) == crop,"ambient confirms embedded bars over three samples")
    for tick in [3000,4000,5000] {
        check(analyzer.analyze(rows(16,255),width:96,height:54,nowMS:tick) == crop,"ambient established edge hysteresis")
    }
    check(analyzer.analyze(rows(0,0),width:96,height:54,nowMS:6000) == crop && analyzer.transitionMS == 96,"ambient dark cut retains bars and catches up quickly")
    check(analyzer.analyze(rows(30,30),width:96,height:54,nowMS:6125) == crop && analyzer.transitionMS == 140,"ambient medium cut uses intermediate blend")
    let flat = rows(30,30)
    _ = analyzer.analyze(flat,width:96,height:54,nowMS:6250)
    _ = analyzer.analyze(flat,width:96,height:54,nowMS:9250)
    check(analyzer.still && analyzer.transitionMS == 180,"ambient detects three seconds of stillness")
    _ = analyzer.analyze(bars,width:96,height:54,nowMS:9375)
    check(!analyzer.still && analyzer.transitionMS == 96,"ambient motion immediately restores cadence")
    check(analyzer.analyze(bars,width:54,height:96,nowMS:9500) == CGRect(x:0,y:0,width:54,height:96) &&
          analyzer.transitionMS == 120,"ambient rotation invalidates old crop even with equal pixel count")
    check(analyzer.analyze([],width:96,height:54,nowMS:9600) == nil,"ambient rejects truncated RGBA")
    let profile = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"videoAmbient":true,"videoAmbientStrength":2,"videoAmbientSaving":false}}}"#.utf8))
    check(profile["videoAmbient"] as? Bool == true && profile["videoAmbientStrength"] as? Int == 2 &&
          profile["videoAmbientSaving"] as? Bool == false,"ambient preferences round trip")
    let bad = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"videoAmbient":false,"videoAmbientStrength":8}}}"#.utf8))
    check(bad["videoAmbientStrength"] == nil,"ambient profile rejects unknown strength")
}

// C04 / 689 · RelatedVideoFilterTest, VideoTagFilterTest and RelatedVideoPublicationGateTest.
do {
    let scope = HistoryScope(primary:7)
    let another = HistoryScope(primary:7)
    let first = Media(Wire(["bvid":"BV0000000001","aid":1,"cid":11,"title":"普通日常","dimension":["width":100,"height":200]]))!
    var second = first
    second.cid = 12
    let third = Media(Wire(["bvid":"BV0000000002","aid":2,"cid":21,"title":"Sponsored 广告标题但标签无关"]))!
    let all = [first,third,second]
    let a = RelatedLookupKey(scope:scope,bv:first.bv)
    let b = RelatedLookupKey(scope:scope,bv:third.bv)
    let words = RelatedTagPolicy.keywords(" sponsored \n Sponsored \n  \n宠物\n")
    check(words == ["sponsored","宠物"],"C04 trim and deduplicate tag keywords")
    let mapped = RelatedTagPolicy.originals(all) { rows in
        var rewritten = rows[0]
        rewritten.title = "temporary"
        rewritten.portrait = false
        return [rows[2],rewritten]
    }
    check(mapped == [second,first] && mapped.last?.portrait == true,"C04 transformed order restores original metadata and CID")
    let alien = RelatedTagPolicy.originals(all) { rows in
        var item = rows[0]
        item.aid = 8
        return [item]
    }
    check(alien.isEmpty,"C04 a plugin cannot introduce a different archive")
    let names = try? RelatedTagPolicy.tags(Wire([["tag_name":" 摄影 "],["tag_name":" 宠物日常 "],["name":"ignored"]]))
    check(names == ["摄影","宠物日常"],"C04 read actual archive tag names only")
    check((try? RelatedTagPolicy.tags(Wire(["error":1]))) == nil,"C04 invalid tag data must not poison the empty cache")
    var policy = RelatedTagPolicy()
    let blank = policy.project(all,scope:scope,words:[],now:0,prefetch:true)
    check(blank.visible == all && blank.missing.isEmpty,"C04 disabled rules never request tags")
    var unknown = first
    unknown.bv = ""
    let invalid = policy.project([unknown],scope:scope,words:words,now:0,prefetch:true)
    check(invalid.missing.isEmpty && invalid.visible == [unknown],"C04 missing identities never generate a request")
    let provisional = policy.project(all,scope:scope,words:words,now:0,prefetch:true)
    check(provisional.visible == all && provisional.missing == [a,b],"C04 publish immediately and query missing BVs once per batch")
    policy.loaded(["生活","Sponsored Content"],for:a,now:10)
    let cached = policy.project(all,scope:scope,words:words,now:12,prefetch:false)
    check(cached.visible == [third] && cached.missing.isEmpty,"C04 cached-only re-filter covers all parts without reading video titles")
    let changed = policy.project(all,scope:scope,words:["游戏"],now:13,prefetch:true)
    check(changed.visible == all && changed.missing == [b],"C04 a changed rule reuses successful tags")
    policy.loaded([],for:b,now:14)
    let fresh = policy.project(all,scope:scope,words:words,now:1809.9,prefetch:true)
    check(fresh.visible == [third] && fresh.missing.isEmpty,"C04 successful empty tags are cached")
    let expired = policy.project(all,scope:scope,words:words,now:1810,prefetch:true)
    check(expired.visible == all && expired.missing == [a],"C04 thirty-minute TTL is absolute")
    let isolated = policy.project([third],scope:another,words:words,now:1810,prefetch:true)
    check(isolated.missing.first?.scope == another,"C04 never reuse a previous session's cache")
    let videos = (0..<41).map { i -> Media in
        var copy = first
        copy.bv = "BV0000000\(i+100)"
        return copy
    }
    let large = policy.project(videos,scope:scope,words:words,now:2000,prefetch:true)
    check(large.visible == videos && large.missing.count == 32 && large.missing.last?.bv == videos[31].bv,"C04 cap outstanding tag lookups without truncating the list")
    check(RelatedTagPolicy.interval == 0.25 && RelatedTagPolicy.simultaneous == 2,"C04 throttle and concurrency defaults")
    var slots = RelatedTagSlots<Int>()
    let ids = (0..<34).map { _ in UUID() }
    check(slots.enter(ids[0],0) == .started && slots.enter(ids[1],1) == .started,
          "C04 two tag requests may start")
    check((2..<32).allSatisfy { slots.enter(ids[$0],$0) == .queued },"C04 wait for a tag permit")
    check(slots.enter(ids[32],32) == .rejected,"C04 keep the request cap during rapid navigation")
    check(slots.cancelWaiting(ids[2]) == 2 && slots.cancelWaiting(ids[2]) == nil &&
          slots.enter(ids[32],32) == .queued,"C04 cancelled tag query immediately frees its waiting slot")
    check(slots.cancelWaiting(ids[0]) == nil && slots.leave(ids[0]) == 3 &&
          slots.leave(ids[0]) == nil,"C04 only the owner hands off its active permit once")
    check(slots.cancelWaiting(ids[3]) == nil && slots.leave(ids[3]) == 4,
          "C04 cancellation during handoff cannot resume a waiter twice")
    check((5...32).allSatisfy { slots.cancelWaiting(ids[$0]) == $0 },"C04 discard queued work when the detail closes")
    check(slots.leave(ids[1]) == nil && slots.leave(ids[4]) == nil &&
          slots.enter(ids[33],33) == .started,"C04 a new video can start after a cancelled batch")
    policy.failed(a,code:0,now:2000)
    check(!policy.mayRequest(a,now:2029),"C04 failed requests retain their row and wait 30 seconds")
    check(policy.mayRequest(a,now:2030),"C04 per-BV retry cooldown expires")
    policy.failed(a,code:0,now:2030)
    check(!policy.mayRequest(a,now:2089),"C04 repeated failures back off")
    policy.failed(a,code:429,now:2090)
    check(!policy.mayRequest(b,now:2209),"C04 server rate limit stops unrelated pending work")
    policy.loaded(["x"],for:a,now:2190)
    check(!policy.mayRequest(b,now:2209),"C04 a late success cannot shorten a live cooldown")
    check(policy.mayRequest(b,now:2210),"C04 global cooldown expires at two minutes")
    for code in [401,403,412,429,-101,-352,-403,-412,-429] {
        check(!RelatedTagPolicy.retry(Failure("",code)),"C04 refusal never triggers automatic retry \(code)")
    }
    check(RelatedTagPolicy.retry(URLError(.timedOut)) && !RelatedTagPolicy.retry(CancellationError()),"C04 timeout may retry, cancellation cannot")
    var pages = RelatedMemory<[Media]>(limit:2,ttl:45)
    let c = RelatedLookupKey(scope:scope,bv:"BV0000000003")
    pages.set(all,for:a,now:1)
    pages.set([third],for:b,now:2)
    _ = pages.get(a,now:3)
    pages.set([],for:c,now:4)
    check(pages.get(b,now:4) == nil,"C04 evict the least recently read entry")
    check(pages.get(a,now:45.99) == all,"C04 account-scoped metadata remains valid before 45 seconds")
    check(pages.get(a,now:46) == nil,"C04 reads never extend successful metadata cache expiry")
    func batch(_ current:String,_ ready:String,_ active:Bool,account:HistoryScope) -> RelatedTagBatch? {
        RelatedTagBatch(detail:current,published:ready,scope:account,keywords:"标签",rules:[],source:all,active:active)
    }
    check(batch("A","B",true,account:scope) == nil && batch("A","A",false,account:scope) == nil,"C04 stale and hidden details cannot publish auxiliary work")
    check(batch("A","A",true,account:scope) != batch("A","A",true,account:another),"C04 session replacement cancels a previous batch")
}

// OfficialVibrationTrackParserTest + iOS media/session boundaries.
do {
    typealias Track = OfficialVibration
    let bv = "BV0000000001"
    let file = "//i0.hdslb.com/bfs/vibration/main.ahap?version=7"
    let primary = Track.Source.file(file)
    let fallback = Track.Source.supplemental(Wire(["bvid":bv,"cid":21,"vibrate_url":"https://i1.hdslb.com/bfs/a.he"]),bv:bv,cid:21)
    check(primary?.scheme == "https" && fallback?.path == "/bfs/a.he","official vibration URLs")
    let target = Track.Source(bv:bv,cid:21,primary:primary,fallback:fallback)
    check(target?.url == primary && target != Track.Source(bv:bv,cid:22,primary:primary,fallback:fallback),
          "official vibration uses playurl first, keyed by video AND part")
    check(Track.Source(bv:bv,cid:21,primary:nil,fallback:fallback)?.url == fallback &&
          Track.Source(bv:bv,cid:0,primary:primary,fallback:nil) == nil &&
          Track.Source(bv:"",cid:21,primary:nil,fallback:fallback) == nil,"vibration fallback needs a confirmed identity")
    check(Track.Source.supplemental(Wire(["bvid":bv,"cid":22,"vibrate_url":file]),bv:bv,cid:21) == nil &&
          Track.Source.supplemental(Wire(["bvid":"other","vibrate_url":file]),bv:bv,cid:21) == nil,
          "discard another part's history response")
    for bad in ["https://i0.hdslb.com.evil.invalid/a.he","https://u:p@i0.hdslb.com/a.he",
                "https://i0.hdslb.com:777/a.he","file:///tmp/a.ahap","//127.0.0.1/a"] {
        check(Track.Source.file(bad) == nil,"a vibration file must stay on official HTTPS servers")
    }
    do {
        let root = Wire(["event":["shake":["file":file]],"durl":[["url":"https://fixture.invalid/video","length":30500]]])
        let single = try Streams(root)
        let wrapped = try Streams(Wire(["video_info":root.valueMap ?? [:]]))
        check(single.vibrationFile == primary && wrapped.vibrationFile == primary,"decode playurl.event.shake.file")
    } catch { check(false,"unexpected vibration playurl error") }
    let suite = "official-vibration-" + UUID().uuidString
    if let settings = UserDefaults(suiteName:suite) {
        defer { settings.removePersistentDomain(forName:suite) }
        check(Track.allowed(settings),"both haptic toggles default on")
        settings.set(false,forKey:Track.master)
        check(!Track.allowed(settings),"master vetoes track")
        settings.set(true,forKey:Track.master)
        settings.set(false,forKey:Track.enabled)
        check(!Track.allowed(settings),"track vetoes master")
    } else { check(false,"vibration test settings") }

    func decode(_ json:String) -> [Track.Event] { Track.timeline(Data(json.utf8)) }
    let ahap = decode("""
    {"Pattern":[
      {"Event":{"Time":1.25,"EventType":"HapticContinuous","EventDuration":0.4,
        "EventParameters":[{"ParameterID":"HapticIntensity","ParameterValue":0.85},
                           {"ParameterID":"HapticSharpness","ParameterValue":0.3}]}},
      {"Event":{"Time":0.5,"EventType":"HapticTransient",
        "EventParameters":[{"ParameterID":"HapticIntensity","ParameterValue":0.6},
                           {"ParameterID":"HapticSharpness","ParameterValue":0.7}]}}
    ]}
    """)
    check(ahap == [Track.Event(ms:500,duration:0,intensity:0.6,sharpness:0.7),
                   Track.Event(ms:1250,duration:400,intensity:0.85,sharpness:0.3)],
          "AHAP seconds, duration, parameters and stable sorting")
    check(ahap.first?.envelope().isEmpty == true && ahap.last?.envelope().last?.intensity == 0,
          "transient needs no curve, continuous must release")
    let rich = decode("""
    {"PatternList":[
      {"AbsoluteTime":3000,"Pattern":[{"Event":{"Type":"continuous","RelativeTime":150,"Duration":400,
        "Parameters":{"Curve":[{"Time":200,"Intensity":85,"Frequency":60},{"Time":0,"Intensity":40,"Frequency":20}]}}}]},
      {"AbsoluteTime":1000,"Pattern":[{"Event":{"Type":"transient","RelativeTime":250,
        "Parameters":{"Intensity":92,"Frequency":70}}}]}
    ]}
    """)
    check(rich.first == Track.Event(ms:1250,duration:0,intensity:0.92,sharpness:0.7) && rich.count == 2,
          "RichTap v2 pattern groups use milliseconds")
    let curve = [Track.Point(ms:0,intensity:0.4,sharpness:0.2),Track.Point(ms:200,intensity:0.85,sharpness:0.6)]
    check(rich.last == Track.Event(ms:3150,duration:400,intensity:0.85,sharpness:0.6,curve:curve),
          "RichTap v2 curve sorted by offset with peak strength")
    check(rich.last?.envelope() == curve + [Track.Point(ms:400,intensity:0,sharpness:0.6)],
          "release after the last RichTap sample")
    let v1 = decode("""
    {"Pattern":[{"Type":"continuous","RelativeTime":0.5,"Duration":1,"Parameters":{"Intensity":0.3,"Frequency":200}},
                {"Type":"continuous","RelativeTime":1,"Duration":6000,"Parameters":{"Intensity":2}},
                {"Type":"transient","RelativeTime":-1},{"Type":"continuous","Parameters":{"Intensity":0}},
                {"Event":{"EventType":"HapticTransient","EventParameters":[{"ParameterID":"HapticIntensity","ParameterValue":0}]}},
                {"Time":"1e150","EventType":"HapticTransient"},{"Time":"NaN","EventType":"HapticTransient"}]}
    """)
    check(v1 == [Track.Event(ms:1,duration:20,intensity:0.3,sharpness:1),
                 Track.Event(ms:1,duration:5000,intensity:0.02,sharpness:0.5)],
          "RichTap v1 bounds and duplicates, ignore negative, zero intensity or unusable timestamps")
    check(decode("not json").isEmpty && decode("[]").isEmpty && decode("").isEmpty,"invalid timeline is silent")
    var large = Data(#"{"Pattern":[{"Type":"transient"}]}"#.utf8)
    large.append(Data(repeating:32,count:Track.limit-large.count))
    check(Track.timeline(large).count == 1,"4 MiB inclusive")
    large.append(32)
    check(Track.timeline(large).isEmpty,"declared and streamed vibration files capped at 4 MiB")
    let dense = Track.Event(ms:0,duration:500,intensity:0.9,sharpness:0.6,
        curve:(0...40).map { Track.Point(ms:$0*10,intensity:0.8,sharpness:0.3) })
    let sampled = dense.envelope()
    check(dense.envelope(maxPoints:1).isEmpty && sampled.count == 16 && sampled.last?.intensity == 0 &&
          sampled.last?.ms == 500 && sampled.dropLast().last?.ms == 400 &&
          zip(sampled,sampled.dropFirst()).allSatisfy { $0.ms < $1.ms },"respect Core Haptics curve size and release")
    let events = [Track.Event(ms:1000,duration:0,intensity:0.5,sharpness:0.5),
                  Track.Event(ms:1020,duration:0,intensity:0.9,sharpness:0.6),
                  Track.Event(ms:3000,duration:200,intensity:0.7,sharpness:0.4)]
    var cursor = Track.Cursor(events)
    check(cursor.poll(1000,playing:false) == nil && cursor.poll(500,playing:true) == nil,"pause is silent")
    check(cursor.poll(1050,playing:true) == events[1] && cursor.poll(1050,playing:true) == nil,
          "only the strongest due pulse plays once")
    check(cursor.poll(3500,playing:true) == nil && cursor.poll(2900,playing:true) == nil &&
          cursor.poll(3020,playing:true) == events[2],"skip stale pulses on seek both ways")
    var early = Track.Cursor(events)
    var late = Track.Cursor(events)
    check(early.poll(1140,playing:true) == events[1] && late.poll(1141,playing:true) == nil,"first-frame tolerance 120 ms")
    early.seek(to:1001)
    check(early.poll(1010,playing:true) == nil && early.poll(1020,playing:true) == events[1],
          "small explicit seek never plays the skipped pulse")
    var tied = Track.Cursor([events[0],Track.Event(ms:1000,duration:0,intensity:0.5,sharpness:0.9)])
    check(tied.poll(1000,playing:true)?.sharpness == 0.9,"equal intensity prefers the later event")
}

// D05: PiliSubtitleSessionTest, SubtitleOverridePolicyTest and BiliSubtitlePolicyTest.
do {
    let zh = CaptionTrack(id:"zh",language:"zh-CN",label:"中文",ai:false,
                          url:URL(string:"https://i0.hdslb.com/subtitle/zh?refresh=1"))
    let en = CaptionTrack(id:"en",language:"en",label:"English",ai:false,
                          url:URL(string:"https://i0.hdslb.com/subtitle/en?refresh=1"))
    let imported = CaptionTrack(id:"local",language:"",label:"A.srt",ai:false)
    let cue = Subtitle(start:1,end:2,text:"A")
    var request = CaptionRequest()
    request.select(.bilingual)
    check(request.missing(zh,en,loaded:[]) == [zh,en],"D05 two empty tracks initially need two loads")
    request.failed(primary:true,secondary:false)
    check(request.visible == .primary && request.wanted == .bilingual,"D05 do not lose bilingual intent on partial failure")
    check(request.missing(zh,en,loaded:["zh"]) == [en],"D05 retry only the failed secondary track")
    request.failed(primary:false,secondary:true)
    check(request.visible == .secondary && request.missing(zh,en,loaded:["en"]) == [zh],"D05 retry the missing primary")
    request.failed(primary:false,secondary:false)
    check(request.visible == .off && request.missing(zh,en,loaded:[]) == [zh,en],"D05 retry both after a total failure")
    request.select(request.wanted)
    check(request.visible == .bilingual && request.missing(zh,en,loaded:["zh","en"]).isEmpty,"D05 restore both after retry")
    check(request.missing(zh,zh,loaded:[]) == [zh],"D05 never load the same ID twice")
    request.select(.off)
    check(request.missing(zh,en,loaded:[]).isEmpty && request.wanted == .off,"D05 explicit off cancels pending retry")
    let account = HistoryScope(primary:12)
    let next = HistoryScope(primary:12)
    let bv = "BV0000000001"
    func identity(_ cid:Int) -> CaptionShelf.Key {
        CaptionShelf.Key(scope:account,bv:bv,cid:cid)!
    }
    var shelf = CaptionShelf()
    shelf.switchTo(account)
    let binding = shelf.generation
    check(CaptionShelf.Key(scope:account,bv:"",cid:1) == nil && CaptionShelf.Key(scope:account,bv:bv,cid:0) == nil,
          "D05 ignore incomplete identities")
    let doc = CaptionShelf.Document(tracks:[imported,en],lines:["local":[cue],"en":[cue]],first:imported,
        second:en,requested:.off,offset:0.125,local:false)
    shelf.save(doc,for:identity(1),generation:binding)
    check(shelf.take(identity(2)) == nil,"D05 new CID has no imported subtitle, offset or mode")
    check(shelf.take(CaptionShelf.Key(scope:account,bv:"BV0000000002",cid:1)!) == nil,"D05 same CID on another BV is isolated")
    if let back = shelf.take(identity(1)) {
        check(back.offset == 0.125 && back.tracks == [imported] && back.cues == ["local":[cue]],"D05 recover only imported cues and offset")
        check(back.resolve(options:[zh,en],offline:false)?.2 == .off && back.secondID == nil,
              "D05 keep a disabled imported track without a server URL")
    } else { check(false,"D05 imported document vanished on A B A") }
    let online = CaptionShelf.Document(tracks:[imported,en],lines:["local":[cue],"en":[cue]],first:en,
        second:nil,requested:.off,offset:-0.638,local:false)
    check(online.mode == nil && online.firstID == nil && online.offset == -0.638 && online.tracks == [imported],
          "D05 online official mode uses new preferences even when an import is on the shelf")
    // PiliSubtitleSessionTest: a manual native choice survives releasing the downloaded text.
    var newEnglish = en
    newEnglish.url = URL(string:"https://i0.hdslb.com/subtitle/en?refresh=2")
    var newChinese = zh
    newChinese.url = URL(string:"https://i0.hdslb.com/subtitle/zh?refresh=2")
    func manualNative(_ mode:CaptionMode) -> CaptionShelf.Document {
        CaptionShelf.Document(tracks:[en,zh],lines:[en.id:[cue],zh.id:[cue]],first:en,second:zh,
                              requested:mode,offset:0.5,local:false,explicit:true)
    }
    let chosen = manualNative(.bilingual)
    let refreshed = chosen.resolve(options:[newChinese,newEnglish],offline:false,preferred:"zh")
    check(chosen.hasNativeChoice && chosen.tracks.isEmpty && chosen.cues.isEmpty && chosen.firstID == nil &&
          chosen.secondID == nil,"D05 keep only native keys for explicit choices, never the old tracks or downloaded text")
    check(refreshed?.0 == newEnglish && refreshed?.1 == newChinese && refreshed?.2 == .bilingual,
          "D05 explicit native pair follows new URLs without reversing its order")
    check(chosen.resolve(options:[en.offline(0),zh.offline(1)],offline:true) == nil &&
          chosen.resolve(options:[en.offline(0)],offline:false) == nil,"D05 native choices never reopen a cached file")
    check(chosen.resolve(options:[newChinese],offline:false) == nil &&
          chosen.resolve(options:[newEnglish],offline:false)?.2 == .primary,
          "D05 missing native primary falls back to defaults and missing secondary keeps the selected primary")
    check(manualNative(.secondary).resolve(options:[newChinese],offline:false)?.0 == newChinese &&
          manualNative(.secondary).resolve(options:[newEnglish],offline:false) == nil,
          "D05 only a selected native secondary can move to the first slot")
    let silent = manualNative(.off)
    check(silent.resolve(options:[newChinese],offline:false)?.2 == .off &&
          silent.resolve(options:[newEnglish],offline:false)?.2 == .off,
          "D05 explicit native off survives an updated manifest")
    let empty = chosen.pending(offset:0.25)
    check(empty.resolve(options:[],offline:false) == nil && empty.resolve(options:[newEnglish,newChinese],offline:false)?.2 == .bilingual,
          "D05 an empty manifest cannot substitute a native URL or erase the next restore")
    let automatic = CaptionShelf.Document(tracks:[en,zh],lines:[:],first:en,second:zh,
                                           requested:.bilingual,offset:0,local:false)
    check(!automatic.hasNativeChoice && automatic.resolve(options:[newChinese,newEnglish],offline:false) == nil,
          "D05 do not pin initial automatic language preferences as manual choices")
    let local = CaptionShelf.Document(tracks:[zh.offline(0),en.offline(1)],lines:["en":[cue]],first:en.offline(1),
        second:zh.offline(0),requested:.bilingual,offset:80,local:true)
    let rebound = local.resolve(options:[en.offline(0),zh.offline(1)],offline:true)
    check(rebound?.0 == en.offline(0) && rebound?.1 == zh.offline(1) && rebound?.2 == .bilingual && local.cues.isEmpty,
          "D05 match local IDs against reordered files and reload their bodies")
    check(local.resolve(options:[en.offline(0)],offline:true)?.2 == .primary,"D05 removed offline companion falls back to primary")
    check(local.resolve(options:[zh.offline(0)],offline:true) == nil && local.resolve(options:[en],offline:false) == nil,
          "D05 stale file and online source cannot inherit offline selection")
    let otherFile = [zh.offline(4)]
    check(local.resolve(options:otherFile,offline:true) == nil,
          "D05 a leftover cached companion cannot become the primary after file removal")
    check(local.resolve(options:[en,zh],offline:false) == nil,
          "D05 a new online manifest cannot inherit cached track choices")
    let solo = CaptionShelf.Document(tracks:[en.offline(1),zh.offline(0)],lines:[:],
        first:en.offline(1),second:zh.offline(0),requested:.secondary,offset:0,local:true)
    let kept = solo.resolve(options:otherFile,offline:true)
    check(kept?.0 == zh.offline(4) && kept?.1 == nil && kept?.2 == .primary,
          "D05 explicit secondary remains visible using the new file index")
    let withText = CaptionShelf.Document(tracks:[en.offline(1),imported],lines:["local":[cue]],
        first:en.offline(1),second:imported,requested:.bilingual,offset:0,local:true)
    let standalone = withText.resolve(options:otherFile,offline:true)
    check(standalone?.0 == imported && standalone?.1 == nil && standalone?.2 == .primary,
          "D05 imported companion survives the removal of its cached primary")
    let hidden = CaptionShelf.Document(tracks:[en.offline(1),zh.offline(0)],lines:[:],
        first:en.offline(1),second:zh.offline(0),requested:.off,offset:0,local:true)
    check(hidden.resolve(options:otherFile,offline:true)?.2 == .off,
          "D05 an outdated primary does not turn a disabled secondary on")
    check(local.offset == 60 && CaptionShelf.offset(-61) == -60 && CaptionShelf.offset(.infinity) == 0 &&
          CaptionShelf.offset(-0.1003) == -0.1,"D05 offset clamps at 60 seconds and rounds to milliseconds")
    for cid in 1...24 { shelf.save(doc,for:identity(cid),generation:binding) }
    let recent = shelf.take(identity(1))
    check(recent != nil,"D05 retain all 24 documents")
    shelf.save(doc,for:identity(1),generation:binding)
    _ = shelf.take(identity(25))
    shelf.save(doc,for:identity(25),generation:binding)
    check(shelf.take(identity(2)) == nil && shelf.take(identity(1)) != nil,"D05 evict least recently used CID on the 25th visit")
    shelf.switchTo(next)
    shelf.save(doc,for:identity(1),generation:binding)
    check(shelf.take(identity(1)) == nil && shelf.take(CaptionShelf.Key(scope:next,bv:bv,cid:1)!) == nil,
          "D05 relogin rejects late previous session writes")
    shelf.switchTo(account)
    check(shelf.take(identity(24)) == nil,"D05 changing account clears the shelf")
    let oldBinding = shelf.generation
    shelf.save(doc,for:identity(1),generation:oldBinding)
    shelf.switchTo(nil)
    shelf.switchTo(account)
    shelf.save(doc,for:identity(1),generation:oldBinding)
    check(shelf.take(identity(1)) == nil,"D05 privacy lock clears documents and rejects old players")
    func mixed(_ first:CaptionTrack,_ second:CaptionTrack,_ mode:CaptionMode) -> CaptionShelf.Document {
        CaptionShelf.Document(tracks:[first,second],lines:["local":[cue]],first:first,second:second,
                              requested:mode,offset:0,local:false)
    }
    check(mixed(imported,en,.secondary).resolve(options:[zh],offline:false) == nil,
          "D05 a hidden imported primary cannot take over a selected online language")
    check(mixed(en,imported,.primary).resolve(options:[zh],offline:false) == nil,
          "D05 hidden imported companion remains unselected")
    let importedOnly = mixed(en,imported,.secondary).resolve(options:[],offline:false)
    check(importedOnly?.0 == imported && importedOnly?.2 == .primary,"D05 recover an active imported companion")
    let bilingual = mixed(imported,en,.bilingual).resolve(options:[zh],offline:false)
    check(bilingual?.0 == imported && bilingual?.1 == zh && bilingual?.2 == .bilingual,
          "D05 mixed bilingual rebinds an import to a fresh native track")
    let japanese = CaptionTrack(id:"ja",language:"ja",label:"日本語",ai:false,
                               url:URL(string:"https://i0.hdslb.com/subtitle/ja?new=1"))
    let reverse = mixed(en,imported,.bilingual)
    let paired = reverse.resolve(options:[en,japanese],offline:false,preferred:"ja")
    check(paired?.0 == japanese && paired?.1 == imported && paired?.2 == .bilingual,
          "D05 fresh native primary preserves imported secondary order")
    let pending = reverse.resolve(options:[],offline:false)
    check(pending?.0 == imported && pending?.1 == nil && pending?.2 == .primary,
          "D05 display the imported track alone until the manifest returns")
    let reentry = reverse.pending(offset:-0.375)
    let resumedPair = reentry.resolve(options:[en,japanese],offline:false,preferred:"ja")
    check(reentry.offset == -0.375 && resumedPair?.0 == japanese && resumedPair?.1 == imported &&
          resumedPair?.2 == .bilingual && reentry.cues == reverse.cues,
          "D05 leaving a temporary preview keeps the chosen order and updated delay")
    let primaryImport = mixed(imported,en,.bilingual).resolve(options:[en,japanese],offline:false,preferred:"ja")
    check(primaryImport?.0 == imported && primaryImport?.1 == japanese && primaryImport?.2 == .bilingual,
          "D05 imported primary follows the current manifest preference")
    let noCrossing = reverse.resolve(options:[japanese.offline(0)],offline:false)
    check(noCrossing?.0 == imported && noCrossing?.1 == nil,
          "D05 mixed tracks never use a stale offline index as an online language")
    let disabled = CaptionShelf.Document(tracks:[en.offline(0)],lines:[:],first:en.offline(0),
        second:nil,requested:.off,offset:0,local:true)
    check(disabled.resolve(options:[zh.offline(0)],offline:true)?.2 == .off,
          "D05 offline manual off survives deletion of its selected track")
}

do {
    typealias Placement = DanmakuRenderPolicy.Placement
    let inline = CGSize(width:402,height:227)
    let wide = CGSize(width:750,height:402)
    let rect = CGRect(x:17.66,y:0,width:714.67,height:402)
    let before = Placement(CGRect(origin:.zero,size:inline),overlay:inline)
    let after = Placement(rect,overlay:wide)
    check(before != nil && after != nil && after != before,"D03 rotation changes paused video placement")
    check(after != Placement(rect,overlay:inline),"D03 canvas resize updates even before the AVKit fit")
    check(after == Placement(rect,overlay:wide),"D03 stable paused geometry does not request more frames")
    check(Placement(.zero,overlay:wide) == nil && Placement(.infinite,overlay:wide) == nil &&
          Placement(rect,overlay:.zero) == nil,"D03 drop transient unplaced bounds")
    check(Placement(rect.offsetBy(dx:-150,dy:-20),overlay:wide) != nil,"D03 keep the full cropped frame origin")
}

// VideoClipStudioPolicyTest plus the start/end sliders from VideoClipStudioSheet.
private func checkPlayerClipPermission() throws {
    typealias Access = PlayerClipPermission
    let bv = "BV1bY4y1v7Mb"
    func detail(_ rights:[String:Any]) throws -> Media {
        try VideoMetadata(Wire(["bvid":bv,"cid":714,"rights":rights] as [String:Any]),expected:bv).media
    }
    var allowed = try detail(["download":1,"pay":0,"no_share":0])
    check(Access.eligible(allowed),"clip requires an explicit grant in video detail")
    func tracks(_ preview:Bool,_ quality:Int) throws -> Streams {
        let entry:[String:Any] = ["id":quality,"codecid":7,"codecs":"avc1","baseUrl":"https://example.com/video"]
        let dash:[String:Any] = ["duration":42,"video":[entry]]
        let data:[String:Any] = ["is_preview":preview,"dash":dash]
        return try Streams(Wire(data),available:[.avc])
    }
    let normal = try tracks(false,80),preview = try tracks(true,112)
    let merged = normal.addingVideos(preview)
    check(!normal.clipRestricted && preview.clipRestricted && merged.clipRestricted &&
          preview.addingVideos(normal).clipRestricted && !normal.addingVideos(normal).clipRestricted,
          "supplementary tracks cannot lift an export restriction")
    let cached = normal.cacheMetadata(allowed)
    check(Access.eligible(cached) && cached.duration == 42 && !Access.eligible(preview.cacheMetadata(allowed)) &&
          !Access.eligible(merged.cacheMetadata(cached)) && Access.eligible(allowed),
          "saving restricted streams revokes the clip flag without changing video detail")
    let previous = try detail([:])
    check(!Access.eligible(normal.cacheMetadata(previous)),"caching cannot create a grant")
    check(!Access.eligible(previous),"old media without an export flag must not expose editing")
    for rights:[String:Any] in [["download":0],["download":true],["download":1,"pay":1],["download":1,"no_share":1],
                               ["download":1,"ugc_pay":1],["download":1,"no_download":"?"],["download":1,"is_preview":1]] {
        let denied = try detail(rights)
        check(!Access.eligible(denied),"restrictions and malformed permissions override export")
    }
    allowed.episode = 77
    check(!Access.eligible(allowed),"do not infer episode rights from ordinary video permissions")
    allowed.episode = 0
    allowed.interactive = true
    check(!Access.eligible(allowed),"a branch is not a continuous exportable timeline")
    check(!Access.restrictedStream(Wire(["is_drm":false,"is_preview":false])) &&
          Access.permits(Wire(["download":1,"no_share":false] as [String:Any])),
          "false boolean restrictions differ from a missing numeric permission")
    let empty = Wire()
    check(!Access.restrictedStream(empty) && Access.restrictedStream(Wire(["is_preview":1])) &&
          Access.restrictedStream(Wire(["is_drm":1])) && Access.restrictedStream(Wire(["drm_tech_type":1])),
          "exclude previews and protected streams before AVFoundation")
    let old = FullscreenMenu.read("speed,volume|bottom|more")
    check(old?.order.filter { $0 == .clip }.count == 1 && !FullscreenMenu.shortcuts.contains(.clip),
          "append the editor to a custom menu once without changing its pinned item")
}
try checkPlayerClipPermission()
private func checkPlayerClipRange() {
    typealias Clip = PlayerClipRange
    let mid = Clip.initial(currentMS:20_000,totalMS:120_000)
    check(mid == Clip(startMS:20_000,endMS:35_000),"clip begins at the current playback time")
    check(Clip.initial(currentMS:115_000,totalMS:120_000) == Clip(startMS:105_000,endMS:120_000),
          "clip borrows backwards to fill the last fifteen seconds")
    check(Clip.initial(currentMS:-10,totalMS:9_000) == Clip(startMS:0,endMS:9_000) &&
          Clip.initial(currentMS:3,totalMS:0) == Clip(startMS:0,endMS:0),"short and unknown source durations")
    let exact = Clip.initial(currentMS:970,totalMS:1_000)
    check(!Clip.canEdit(totalMS:1_000) && exact.valid(totalMS:1_000) && Clip.canEdit(totalMS:1_001) &&
          !Clip.initial(currentMS:30,totalMS:999).valid(totalMS:999),"one second can export but does not need sliders")
    check(Clip.normalized(startMS:10_000,endMS:10_200,totalMS:50_000).durationMS == 1_000 &&
          Clip.normalized(startMS:5_000,endMS:95_000,totalMS:120_000) == Clip(startMS:5_000,endMS:65_000),
          "normalize duration bounds of one and sixty seconds")
    check(mid.movingStart(50_000,totalMS:120_000) == Clip(startMS:50_000,endMS:51_000) &&
          mid.movingStart(119_999,totalMS:120_000) == Clip(startMS:119_000,endMS:120_000),
          "moving A through B pushes B and borrows a second at the end")
    check(mid.movingEnd(11_000,totalMS:120_000) == Clip(startMS:10_000,endMS:11_000) &&
          mid.movingEnd(99_000,totalMS:120_000) == Clip(startMS:39_000,endMS:99_000) &&
          mid.movingEnd(25_000,totalMS:120_000) == Clip(startMS:20_000,endMS:25_000),
          "moving B preserves it when the start must move to fit")
    check(!Clip(startMS:-1,endMS:1_000).valid(totalMS:1_100) &&
          !Clip(startMS:1,endMS:61_002).valid(totalMS:90_000) &&
          !Clip(startMS:4_000,endMS:3_000).valid(totalMS:10_000) && !mid.valid(totalMS:34_999),
          "reject forged and stale selections before export")
    check(Clip.milliseconds(2.3456) == 2_346 && Clip.milliseconds(-1) == nil &&
          Clip.milliseconds(.nan) == nil && Clip.milliseconds(.infinity) == nil &&
          Clip.milliseconds(.greatestFiniteMagnitude) == nil,"only representable playback seconds become milliseconds")
    check(Clip.label(-1) == "00:00" && Clip.label(3_612_997) == "60:12","labels use minutes, truncating fractions")
    let name = Clip(startMS:80_000,endMS:95_000).filename(title:"教程/A:B*C?\"测试\"",mode:.mp4)
    check(name == "教程_A_B_C_测试_01m20s-01m35s.mp4","replace runs of forbidden filename characters and preserve Chinese text")
    let short = Clip(startMS:0,endMS:12_000)
    check(short.filename(title:"   ",mode:.m4a) == "BiliPai_Clip_00m00s-00m12s.m4a" &&
          short.filename(title:"../\\:\u{0}\n",mode:.mp4) == "BiliPai_Clip_00m00s-00m12s.mp4",
          "blank and path-like titles use the fallback name")
    let stem = String(repeating:"文",count:31)
    check(short.filename(title:stem+"🍎Z",mode:.m4a) == stem+"_00m00s-00m12s.m4a",
          "do not split a surrogate pair at the Android title limit")
    check(PlayerClipMode.mp4.mimeType == "video/mp4" && PlayerClipMode.m4a.mimeType == "audio/mp4" &&
          PlayerClipMode.allCases.map(\.rawValue) == ["mp4","m4a"],"native clip formats and MIME types")
    for total in [Int64(1_000),1_001,15_000,60_000,60_001,180_000,.max] {
        for point in [Int64.min,-1,0,1,999,1_000,55_000,total,.max] {
            let input = Clip.initial(currentMS:point,totalMS:total)
            let candidates = [input,mid.movingStart(point,totalMS:total),mid.movingEnd(point,totalMS:total),
                              Clip.normalized(startMS:point,endMS:.max,totalMS:total)]
            check(candidates.allSatisfy {
                $0.valid(totalMS:total) && Clip.normalized(startMS:$0.startMS,endMS:$0.endMS,totalMS:total) == $0
            },"clip adjustments stay bounded and idempotent at Int64 edges")
        }
    }
}
checkPlayerClipRange()

// VideoSharePolicyTest and ContentSharePolicyTest.preciseShareKeepsCurrentPartAndUsesOnlyRequestedPosition.
// ExternalDragSourcePolicyTest. Only in-memory preview selections.
private func checkVideoPreviewDrag() throws {
    typealias Drag = VideoPreviewDrag
    let scope = HistoryScope(primary:71,history:89)
    let bv = "BV1xx411c7mD"
    let rows = [Part(id:22,title:"第二节",duration:300,number:2)]
    func make(_ title:String) throws -> VideoShareDraft {
        guard var media = Media(Wire(["bvid":bv,"cid":22])) else { throw Failure("无法构造分享样本") }
        media.name = "不应出现在拖拽文本中的作者"
        media.cover = "https://i0.hdslb.com/cover.jpg?token=private"
        media.title = title
        guard let draft = VideoShareDraft(media,parts:rows,second:95.125) else { throw Failure("无法构造分 P 分享样本") }
        return draft
    }
    let draft = try make("  精准\t 空降\n示例  ")
    func ticket(_ entry:VideoShareDraft,session:HistoryScope,precise:Bool = true,
                card:Bool = false,url:URL? = nil,id:UUID? = nil,
                enabled:Bool = true,hidden:Bool = false,active:Bool = true) -> Drag? {
        Drag(entry,current:entry,scope:session,precise:precise,cardMode:card,rendered:url,image:id,
             enabled:enabled,privateMode:hidden,available:active)
    }
    func plain(_ entry:VideoShareDraft) -> String? {
        guard let text = ticket(entry,session:scope),let bytes = text.bytes(current:text,jpeg:nil) else { return nil }
        return String(data:bytes,encoding:.utf8)
    }
    let address = "https://www.bilibili.com/video/" + bv + "?p=2&t=95.125"
    let blank = try make("  ")
    let unsafe = try make("https://example.invalid/?token=private")
    let long = try make(String(repeating:"字",count:47)+"🍎Z")
    check(plain(draft) == "精准 空降 示例 " + address && plain(blank) == address && plain(unsafe) == address,
          "use only the one-line title and canonical public URL, never other metadata")
    check(plain(long) == String(repeating:"字",count:47) + " " + address,
          "do not split a surrogate pair at 48 UTF16 units")
    guard let text = ticket(draft,session:scope),let base = ticket(draft,session:scope,precise:false)
    else { throw Failure("缺少拖拽文本") }
    let next = HistoryScope(primary:71,history:89)
    check(text.typeIdentifier == "public.utf8-plain-text" && text.bytes(current:base,jpeg:nil) == nil &&
          text.bytes(current:ticket(draft,session:next),jpeg:nil) == nil && text.bytes(current:nil,jpeg:nil) == nil,
          "a progress switch, same-account relogin or dismissed sheet retires the drag")
    check(ticket(draft,session:scope,enabled:false) == nil && ticket(draft,session:scope,hidden:true) == nil &&
          ticket(draft,session:scope,active:false) == nil,"disabled sharing, private mode and inactive previews have no payload")
    check(Drag(draft,current:blank,scope:scope,precise:true,cardMode:false,rendered:nil,image:nil,
               enabled:true,privateMode:false,available:true) == nil,"a replaced preview cannot use the old title")
    let exact = draft.url(precise:true),id = UUID()
    check(ticket(draft,session:scope,card:true) == nil &&
          ticket(draft,session:scope,card:true,url:draft.url(precise:false),id:id) == nil &&
          ticket(draft,session:scope,url:exact,id:id) == nil,"no card before render, no stale URL or mixed representations")
    guard let card = ticket(draft,session:scope,card:true,url:exact,id:id) else { throw Failure("卡片拖拽标识无效") }
    let replacement = ticket(draft,session:scope,card:true,url:exact,id:UUID())
    let marker = Data([0xff,0xd8,0xff,0xe0,0xff,0xd9])
    check(card.typeIdentifier == "public.jpeg" && card.bytes(current:card,jpeg:marker) == marker &&
          card.bytes(current:replacement,jpeg:marker) == nil && text.bytes(current:text,jpeg:marker) == nil,
          "only the same rendered card may supply its in-memory JPEG")
    check(card.bytes(current:card,jpeg:nil) == nil && card.bytes(current:card,jpeg:Data(address.utf8)) == nil &&
          card.bytes(current:card,jpeg:Data(marker.dropLast())) == nil,"no fallback to a URL or incomplete card")
    check(Drag.defaultEnabled && Drag.permits(Wire()) && Drag.permits(Wire(["no_share":false])) &&
          !Drag.permits(Wire(["no_share":1])) && !Drag.permits(Wire(["no_share":"?"])),"honor platform share restrictions")
    let suite = "bilipai.drag." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName:suite) else { throw Failure("拖拽备份样本不可用") }
    defer { defaults.removePersistentDomain(forName:suite) }
    defaults.set(false,forKey:Drag.key)
    let backup = try ConfigProfile.inspect(ConfigProfile.make(defaults))
    check(backup[Drag.key] as? Bool == false,"restore a disabled external drag setting from the profile")
}
try checkVideoPreviewDrag()

private func checkVideoShareDraft() {
    typealias Draft = VideoShareDraft
    let bv = "BV1aRG46aEnz"
    let base = "https://www.bilibili.com/video/" + bv
    var media = Media(Wire(["bvid":bv,"cid":22]))!
    media.name = " 鹿乃ちゃん "
    media.title = " Uzi回应送老婆贵价项链 "
    media.views = 363_000
    media.cover = " //i0.hdslb.com/bfs/archive/test.jpg "
    let first = Part(id:11,title:"第一节",duration:180)
    let third = Part(id:22,title:"第三节",duration:300,number:3)
    let parts = [first,third]
    guard let draft = Draft(media,parts:parts,second:125.600) else {
        check(false,"share payload is available for ordinary video"); return
    }
    check(draft.title == "Uzi回应送老婆贵价项链" && draft.owner == "鹿乃ちゃん" &&
          draft.views == "36.3万" && draft.meta == "UP主：鹿乃ちゃん  ·  播放：36.3万",
          "trim and join the visible metadata from the current video")
    check(draft.cover?.absoluteString == "https://i0.hdslb.com/bfs/archive/test.jpg" &&
          draft.filename == "BiliPai_share_card_Uzi回应送老婆贵价项链.jpg","trusted cover and sanitized image display name")
    check(draft.page == 3 && draft.key == media.key && draft.bv == bv && draft.canTime &&
          draft.milliseconds == 125600 && draft.stamp == "2:05","preserve original part numbers even when an intervening part was omitted")
    check(draft.url(precise:false).absoluteString == base + "?p=3" &&
          draft.url(precise:true).absoluteString == base + "?p=3&t=125.6" &&
          draft.text(precise:true) == "【Uzi回应送老婆贵价项链】\n" + base + "?p=3&t=125.6",
          "the default omits the timestamp and optional precise sharing keeps the current part")
    media.cid = 11
    media.views = 0
    media.title = "鹿乃 翻唱《 我、和我们 》"
    media.cover = "https://i0.hdslb.com.invalid/private"
    let start = Draft(media,parts:parts,second:0)
    check(start?.url(precise:true).absoluteString == base && start?.canTime == false &&
          start?.filename == "BiliPai_share_card_鹿乃_翻唱《_我、和我们_》.jpg" &&
          start?.meta == "UP主：鹿乃ちゃん" && start?.cover == nil,"omit page one, absent views and untrusted image hosts")
    check(draft.key != media.key && draft.url(precise:true).absoluteString == base + "?p=3&t=125.6",
          "a part change cannot mutate a prepared handoff")
    for (seconds,suffix) in [(0.001,"0.001"),(0.01,"0.01"),(36.101,"36.101"),(90.0,"90")] {
        let precise = Draft(media,parts:parts,second:seconds)
        check(precise?.url(precise:true).absoluteString == base + "?t=" + suffix &&
              precise?.url(precise:false).absoluteString == base,"timestamp has no padding beyond millisecond precision")
    }
    media.name = ""
    media.title = " \n "
    let unconfirmed = Draft(media,parts:[],second:125)
    check(unconfirmed?.canTime == false && unconfirmed?.url(precise:true).absoluteString == base,
          "missing part metadata never grants a timestamp on page one")
    check(Draft(media,parts:[first,first],second:2) == nil &&
          Draft(media,parts:[first,Part(id:23,title:"编号冲突",duration:52,number:1)],second:2) == nil,
          "ambiguous CID and duplicated page numbers cannot point into other parts")
    let plain = Draft(media,parts:[],second:.nan)
    check(plain?.title == bv && plain?.meta == "" && plain?.text(precise:true) == "【" + bv + "】\n" + base &&
          plain?.canTime == false,"blank titles fall back to BV, empty metadata and invalid time are omitted")
    media.title = "标题\r\n第二行／测试: \\|*?"
    let safe = Draft(media,parts:parts,second:-1)
    check(safe?.text(precise:false).split(separator:"\n").count == 2 &&
          safe?.filename.contains("/") == false && safe?.filename.contains("\\") == false &&
          safe?.filename.contains(":") == false && safe?.milliseconds == 0,"shared text and filename contain no injected lines or path separators")
    media.title = String(repeating:"文",count:60)
    check(Draft(media,parts:parts,second:5)?.filename == "BiliPai_share_card_" + String(repeating:"文",count:40) + ".jpg",
          "cap the display name like VideoSharePolicy")
    media.interactive = true
    check(Draft(media,parts:parts,second:5)?.canTime == false,"do not imply a timestamp can select an interactive node")
    media.interactive = false
    media.cid = 22
    let ordered = [first,Part(id:22,title:"第二节",duration:300)]
    check(Draft(media,parts:ordered,second:5)?.page == 2,"use the matched row index when page metadata is absent")
    media.cid = 33
    check(Draft(media,parts:parts,second:15) == nil,"never identify a changed CID as the first page")
    media.episode = 42
    check(Draft(media,parts:[],second:15) == nil,"the regular video composer does not replace episode sharing")
    media.episode = 0
    media.kind = .live
    check(Draft(media,parts:[],second:15) == nil,"the regular video composer does not replace live sharing")
    media.kind = .video
    media.bv = "BV12345678?x"
    check(Draft(media,parts:[],second:15) == nil,"reject query injection in a BV identifier")
}
checkVideoShareDraft()

// ContentSharePolicyTest / DynamicApiContractTest / VideoDynamicShareRepository.
private func checkVideoDynamicShare() {
    typealias Share = VideoDynamicShare
    typealias Gate = VideoShareDelivery
    let scope = HistoryScope(primary:81,history:82)
    let aid = 987654321
    let code = "BV1aRG46aEnz"
    var media = Media(Wire(["bvid":code,"cid":99,"aid":aid]))!
    let part = Part(id:99,title:"合集",duration:600,number:3)
    guard let draft = VideoShareDraft(media,parts:[part],second:125.6),
          let target = Share.Target(draft:draft,aid:aid,scope:scope,precise:true),
          let alternate = Share.Target(draft:draft,aid:aid,scope:HistoryScope(primary:81,history:82),precise:true)
    else { check(false,"a confirmed video and account permit composing"); return }
    check(target.url.absoluteString == "https://www.bilibili.com/video/BV1aRG46aEnz?p=3&t=125.6" &&
          target.key == media.key && target.scope == scope,"freeze part, account and optional progress")
    check(Share.Target(draft:draft,aid:0,scope:scope) == nil &&
          Share.Target(draft:draft,aid:aid,scope:HistoryScope()) == nil,"a guest or unknown archive cannot post")
    media.cid = 0
    let missing = VideoShareDraft(media,parts:[],second:0)
    check(missing.flatMap { Share.Target(draft:$0,aid:aid,scope:scope) } == nil,"no dynamic without a confirmed CID")
    let limit = String(repeating:"文",count:1999)
    check(Share.fit(limit+"🙂") == limit && Share.fit(limit+"文") == limit+"文" &&
          Share.fit(limit+"👩‍🔬") == limit,"2000 UTF-16 units never split a grapheme")
    var share = Share()
    check(share.begin(target:target,text:limit+"🙂",alsoComment:true) == nil &&
          share.begin(target:target,text:"a\u{0}b",alsoComment:true) == nil && !share.busy,
          "reject oversized and embedded-NUL submissions before writing")
    let topic = DynamicEditTopic(id:75,name:"讨论")
    let text = "你好 @小明 同学 @小明同学 @A.+ #讨论#"
    guard let first = share.begin(target:target,text:text,alsoComment:true,mentions:["小明":42,"A.+":43],topic:topic),
          let data = try? Wire(data:first.dynamic) else { check(false,"scene five video payload"); return }
    let request = data["dyn_req"]
    let source = data["web_repost_src"]
    let fields = request["content"]["contents"].list
    check(request["scene"].int == 5 && source["revs_id"]["dyn_type"].int == 8 &&
          source["revs_id"]["rid"].int == aid && !source["dyn_id_str"].exists,
          "native UGC dynamic uses archive resource identity, not CID or episode")
    check(request["upload_id"].text.hasPrefix("0_") && request["meta"]["app_meta"]["mobi_app"].text == "web" &&
          Share.query["x-bili-web-req-json"] == #"{"spm_id":"333.999"}"# && Share.query["csrf"] == nil,
          "use create-feed identity and do not cache CSRF in the draft")
    check(fields.map { $0["raw_text"].text }.joined() == text &&
          fields.filter { $0["type"].int == 2 }.map { $0["biz_id"].text } == ["42","43"],
          "preserve text, match mentions literally and reject name prefixes")
    check(request["topic"]["id"].int == 75 && request["topic"]["name"].text == "讨论" &&
          request["topic"]["from_source"].text == "dyn.web.list","selected topic survives while its marker is present")
    check(first.comment?["oid"] == String(aid) && first.comment?["type"] == "1" &&
          first.comment?["message"] == text && first.comment?["sync_to_dynamic"] == nil,
          "a separate root video comment must not create a second dynamic")
    check(share.busy && share.locked && !share.published && !first.commentOnly &&
          share.begin(target:target,text:text,alsoComment:true) == nil,"suppress double tap")
    check(share.finish(first,.retryComment) && share.published && share.locked && share.canRetryComment &&
          !share.finish(first,.done),"accept the first matching receipt only")
    check(share.begin(target:alternate,text:text,alsoComment:true) == nil,"same account with a new session cannot resume an old comment")
    guard let retry = share.begin(target:target,text:"已修改",alsoComment:false) else {
        check(false,"retry the original comment"); return
    }
    check(retry.id == first.id && retry.attempt != first.attempt && retry.commentOnly &&
          retry.comment == first.comment && retry.dynamic == first.dynamic,"only retry the frozen comment after publication")
    check(!share.finish(first,.done) && share.busy && share.finish(retry,.done) && share.done &&
          share.begin(target:target,text:text,alsoComment:true) == nil,"late receipts cannot close another attempt or re-enable publication")
    var plain = Share()
    guard let bare = plain.begin(target:target,text:"",alsoComment:true,topic:topic),
          let empty = try? Wire(data:bare.dynamic) else { check(false,"allow an empty caption"); return }
    check(bare.comment == nil && !empty["dyn_req"]["topic"].exists &&
          empty["dyn_req"]["content"]["contents"].list.first?["raw_text"].text == "分享内容",
          "empty caption has the upstream fallback, no removed topic, no blank comment")
    check(plain.finish(bare,.failed) && !plain.locked && !plain.published,"an explicit pre-publication rejection permits editing")
    guard let next = plain.begin(target:target,text:"更正",alsoComment:false) else {
        check(false,"fresh submit after rejection"); return
    }
    check(next.id != bare.id && next.comment == nil && plain.finish(next,.uncertain) && plain.locked &&
          !plain.done && plain.begin(target:target,text:"更正",alsoComment:false) == nil,
          "an ambiguous write never automatically repeats a dynamic")
    var uncertain = Share()
    guard let note = uncertain.begin(target:target,text:text,alsoComment:true) else {
        check(false,"comment attempt"); return
    }
    check(uncertain.finish(note,.commentUncertain) && uncertain.published && uncertain.locked &&
          !uncertain.canRetryComment && !uncertain.done,"a lost comment receipt cannot cause a duplicate")
    var switched = Share()
    if let ticket = switched.begin(target:target,text:text,alsoComment:false) {
        check(switched.finish(ticket,.stale) && switched.locked && !switched.done &&
              switched.begin(target:alternate,text:text,alsoComment:false) == nil,"session changes end the whole submission")
    } else { check(false,"create session guard") }

    // The Service actor separately rejects re-entry while it awaits a response.
    var gate = Gate()
    check(!gate.begin(retry) && gate.begin(first) && !gate.begin(first) && !gate.begin(bare),
          "no orphaned comment, repeated token or concurrent second writer")
    check(!gate.finish(retry,result:.done) && gate.finish(first,result:.retryComment) &&
          !gate.begin(first) && gate.begin(retry) && !gate.begin(retry),"delivery gate binds each attempt to its confirmed dynamic")
    check(!gate.finish(first,result:.done) && gate.finish(retry,result:.done) && !gate.begin(retry),
          "ignore stale completion and comment replay")
    let ok = Wire(["code":0])
    let failure = Wire(["code":-101])
    check(Gate.outcome(ok,comment:false) == .done && Gate.outcome(ok,comment:true) == .done &&
          Gate.outcome(failure,comment:false) == .failed && Gate.outcome(failure,comment:true) == .retryComment,
          "separate create and reply acknowledgements")
    check(Gate.outcome(Wire(),comment:false) == .uncertain &&
          Gate.outcome(Wire(["code":"invalid"]),comment:true) == .commentUncertain,
          "missing or malformed server codes cannot be treated as zero")
    func detail(_ bv:String,_ id:Int,_ redirect:String = "",code:Int = 0) -> Wire {
        let item:[String:Any] = ["bvid":bv,"aid":id,"redirect_url":redirect]
        return Wire(["code":code,"data":item] as [String:Any])
    }
    check(Gate.matches(detail(code,aid),target:target) && !Gate.matches(detail(code,99),target:target) &&
          !Gate.matches(detail("BV1aRG46aEny",aid),target:target) &&
          !Gate.matches(detail(code,aid,"https://www.bilibili.com/bangumi/play/ep1"),target:target) &&
          !Gate.matches(detail(code,aid,code:-404),target:target),"revalidate archive and reject changed or redirected resources")
}
checkVideoDynamicShare()

// MessageShareState, ContentSharePayload and MessageShareGrpcRepository.
private func checkVideoMessageShare() {
    typealias Share = VideoMessageShare
    let scope = HistoryScope(primary:81,history:82)
    let changed = HistoryScope(primary:81,history:82)
    var media = Media(Wire(["bvid":"BV1aRG46aEnz","cid":22,"aid":99]))!
    media.title = "演示"
    media.name = "作者"
    media.cover = "https://i0.hdslb.com/bfs/archive/demo.jpg?private=temporary"
    let part = Part(id:22,title:"节选",duration:301,number:3)
    guard let draft = VideoShareDraft(media,parts:[part],second:125.6),
          let target = Share.Target(draft:draft,aid:99,ownerID:7,scope:scope,precise:true),
          let other = Share.Target(draft:draft,aid:99,ownerID:7,scope:changed,precise:true),
          let content = try? Wire(data:Data(target.content.utf8))
    else { check(false,"prepare private share payload"); return }
    check(content["id"].text == "99" && content["source"].int == 5 &&
          content["author_id"].text == "7" && content["title"].text == content["headline"].text &&
          content["url"].text == "https://www.bilibili.com/video/BV1aRG46aEnz?p=3&t=125.6" &&
          content["thumb"].text == "https://i0.hdslb.com/bfs/archive/demo.jpg","UGC card uses aid and public media metadata")
    check(Share.Target(draft:draft,aid:0,ownerID:7,scope:scope) == nil &&
          Share.Target(draft:draft,aid:99,ownerID:7,scope:HistoryScope()) == nil,"guest or missing archive cannot send")
    let raw:[[String:Any]] = [
        ["session_type":2,"talker_id":10],["session_type":1,"talker_id":"11"],
        ["session_type":1,"talker_id":11],["session_type":1,"talker_id":0]
    ]
    let recent = Share.recent(Wire(["session_list":raw]))
    check(recent.map(\.id) == [11] && recent.first?.name == "用户11","skip group chats and invalid or repeated peers")
    let following = Wire(["total":51,"list":[["mid":"12","uname":"Ming"]]] as [String:Any])
    let page = Share.following(following,page:1)
    check(page.more && !Share.following(following,page:2).more && page.items.map(\.id) == [12],
          "following pages use the reported total in blocks of fifty")
    let profile = Wire(["card":["mid":"13","name":"丙"]])
    guard let user = Share.user(profile,uid:13),let first = recent.first,let second = page.items.first else {
        check(false,"manual and previous recipients"); return
    }
    check(Share.user(profile,uid:14) == nil && Share.manualUID(" 13 ",scope:scope) == 13 &&
          Share.manualUID("81",scope:scope) == nil && Share.manualUID("-1",scope:scope) == nil &&
          Share.manualUID("12a",scope:scope) == nil,"manual UID must match the returned person and never the sender")
    var state = Share()
    state.merge([first,first,Share.Recipient(id:81,name:"本人",avatar:"")],scope:scope)
    state.merge(page.items,scope:scope)
    state.merge([user],scope:changed)
    check(state.contacts.map(\.id) == [11,12] && state.visible("MING") == [second] &&
          state.visible("11") == [first],"merge contacts by UID and ignore late account responses")
    check(state.add(user,scope:scope) && state.toggle(first,scope:scope) && state.toggle(second,scope:scope) &&
          state.selected.count == 3,"verified manual user is placed first and auto-selected")
    let edge = String(repeating:"文",count:99)
    check(Share.fit(edge+"🙂") == edge && Share.fit(edge+"文") == edge+"文" &&
          !state.begin(target:target,note:edge+"🙂"),"do not split a grapheme at the note limit")
    check(!state.begin(target:other,note:"错") && state.begin(target:target,note:" 留言 ") &&
          !state.begin(target:target,note:"重复") && !state.toggle(first,scope:scope),"freeze selection and suppress a repeated send")
    guard let card = state.next(scope:scope) else { check(false,"first card"); return }
    check(card.receiver == 13 && !card.noteOnly && card.note == "留言" && state.next(scope:scope) == nil &&
          state.finish(card,.sent(10),scope:scope),"one in-flight attempt for this sheet")
    guard let note = state.next(scope:scope) else { check(false,"confirmed card permits note"); return }
    check(note.noteOnly && note.id == card.id && note.attempt != card.attempt && !state.finish(card,.sent(10)) &&
          state.finish(note,.rejected),"a duplicate card receipt cannot confirm a rejected note")
    guard let failed = state.next(scope:scope) else { check(false,"next peer"); return }
    check(failed.receiver == 11 && state.finish(failed,.rejected),"card rejection does not schedule a note")
    guard let unknown = state.next(scope:scope) else { check(false,"last peer"); return }
    check(unknown.receiver == 12 && state.finish(unknown,.sent(0)) && state.uncertain == 1 &&
          state.failed == 2 && state.selected == Set([11,13]) && state.canSend && !state.busy,
          "a missing acknowledgement is not a retryable rejection")
    guard state.begin(target:target,note:"修改"),let retry = state.next(scope:scope) else {
        check(false,"retry rejected phases only"); return
    }
    check(retry.noteOnly && retry.note == "留言" && retry.id == card.id && retry.attempt != note.attempt &&
          state.finish(retry,.sent(20)),"a note retry never duplicates the confirmed card")
    guard let again = state.next(scope:scope) else { check(false,"second rejected phase"); return }
    check(!again.noteOnly && again.id != failed.id && again.receiver == 11 && state.finish(again,.sent(21)),
          "an explicitly rejected card starts a new delivery")
    guard let last = state.next(scope:scope) else { check(false,"note after successful card retry"); return }
    check(last.noteOnly && state.finish(last,.sent(22)) && state.completed == 2 && state.uncertain == 1 &&
          !state.canSend && !state.done && state.next(scope:scope) == nil,"never resend an uncertain peer")
    var cancelled = Share()
    cancelled.add(user,scope:scope)
    guard cancelled.begin(target:target,note:""),let sending = cancelled.next(scope:scope) else {
        check(false,"one peer card only"); return
    }
    check(!cancelled.finish(sending,.sent(50),scope:changed) && cancelled.stopped && !cancelled.canSend &&
          cancelled.contacts.isEmpty && cancelled.uncertain == 1,"a changed session invalidates pending receipts and contacts")
    var success = Share()
    success.add(first,scope:scope)
    guard success.begin(target:target,note:"  "),let only = success.next(scope:scope) else {
        check(false,"send without a note"); return
    }
    check(success.finish(only,.sent(51)) && success.done && success.completed == 1 &&
          !success.canSend && !success.finish(only,.sent(51)),"blank note is skipped and the delivered batch is closed")
}
checkVideoMessageShare()

// VideoEnhancementSessionPolicyTest, Anime4KOutputPolicyTest and related policies.
private func checkEnhancementPolicy() {
    typealias Enhancement = PlayerEnhancement
    var settings = Enhancement()
    check(settings.algorithm == .anime4k && settings.preset == .fast &&
          !settings.initialEnabled(pluginEnabled:true),"new media starts on the direct output")
    check(settings.confirmsRemember(true) && !settings.confirmsRemember(false),
          "warn before enabling persistent enhancement")
    settings.toggle(true)
    check(!settings.rememberedEnabled,"a one-video toggle does not change stored state")
    settings.remember(true,current:true)
    check(!settings.confirmsRemember(true) && settings.initialEnabled(pluginEnabled:true) &&
          !settings.initialEnabled(pluginEnabled:false),"restoring requires both host and user consent")
    settings.toggle(false)
    check(!settings.initialEnabled(pluginEnabled:true),"remember a subsequent off switch")
    settings.toggle(true)
    settings.remember(false,current:true)
    check(!settings.rememberAcrossVideos && !settings.rememberedEnabled,"forget the switch when disabling memory")
    var guardState = Enhancement.LoadGuard()
    check(guardState.shouldApplyLoadedConfig,"initial load may apply")
    guardState.markLocalChange()
    check(!guardState.shouldApplyLoadedConfig,"a late load cannot overwrite a user change")
    let legacy = Enhancement.decode(#"{"preset":"QUALITY"}"#)
    check(legacy.algorithm == .anime4k && legacy.preset == .quality &&
          !legacy.rememberAcrossVideos && !legacy.rememberedEnabled,"preserve old quality config without enabling memory")
    check(Enhancement.decode(#"{"preset":"BALANCED"}"#) == Enhancement() &&
          Enhancement.read(#"{"algorithm":"OTHER"}"#) == nil,"migrate the retired preset and reject unknown algorithms")
    let old = Enhancement.decode(#"{"fsrSharpness":0.69,"extra":true}"#)
    check(old.sharpness == 0.7 && Enhancement.normalize(-0.2) == 0 && Enhancement.normalize(1.2) == 1 &&
          Enhancement.normalize(.nan) == 0.9 && abs(Enhancement().rcasStops-0.2) < 0.0001,"discrete sharpness and RCAS stops")
    var quality = Enhancement(preset:.quality,sharpness:0.7,rememberAcrossVideos:true,rememberedEnabled:true)
    check(quality.adjusted(.normal) == quality && quality.adjusted(.elevated).preset == .fast &&
          quality.adjusted(.critical).algorithm == .fsr && quality.adjusted(.critical).sharpness == 0.7 &&
          quality.preset == .quality && quality.algorithm == .anime4k,"thermal changes never replace the saved selection")
    quality.algorithm = .fsr
    quality.sharpness = 0.36
    check(quality.adjusted(.critical) == quality && quality.sharpness == 0.4 &&
          Enhancement.decode(quality.encoded) == quality,"FSR remains fixed and config round trips")
    check(Enhancement.thermal(status:0,lowPower:true) == .elevated &&
          Enhancement.thermal(status:0,lowPower:false,headroom:0.88) == .elevated &&
          Enhancement.thermal(status:3,lowPower:false) == .critical &&
          Enhancement.thermal(status:0,lowPower:true,headroom:1) == .critical,"heat takes priority over power saving")
    check(Enhancement.Preset.fast.shaderFiles.count == 7 &&
          Enhancement.Preset.quality.shaderFiles.contains("Anime4K_Restore_CNN_VL.glsl"),
          "the two Kazumi profiles retain distinct stage order")
    check(Enhancement.input(width:1920,height:1080,maxTexture:4096) == .init(width:1920,height:1080) &&
          Enhancement.input(width:7680,height:4320,maxTexture:4096) == .init(width:4096,height:2304),
          "retain native dimensions unless they exceed a texture")
    check(Enhancement.target(width:1280,height:720,outputWidth:3840,outputHeight:2160,maxTexture:4096) ==
          .init(width:2560,height:1440),"FSR maximum scale is two per edge")
    check(Enhancement.target(width:1920,height:1080,outputWidth:3840,outputHeight:2160,maxTexture:2048) ==
          .init(width:2048,height:1152),"respect texture limits without changing aspect")
    check(Enhancement.allowsFSR(width:1200,height:600,outputWidth:1000,outputHeight:500) &&
          !Enhancement.allowsFSR(width:1201,height:600,outputWidth:1000,outputHeight:500) &&
          !Enhancement.allowsFSR(width:0,height:600,outputWidth:1000,outputHeight:500),"guard both source axes at 1.2x")
    check(Enhancement.input(width:0,height:20,maxTexture:40) == .minimum &&
          Enhancement.target(width:1080,height:1920,outputWidth:1,outputHeight:1,maxTexture:4096) ==
          .init(width:1080,height:1920),"invalid dimensions and native portrait output")
    let fit = Enhancement.transform(width:1920,height:1080,outputWidth:2400,outputHeight:1080,mode:.fit)
    let crop = Enhancement.transform(width:1920,height:1080,outputWidth:2400,outputHeight:1080,mode:.crop)
    check(abs(fit.scaleX-0.8) < 0.0001 && fit.scaleY == 1 && crop.scaleX == 1 &&
          abs(crop.scaleY-1.25) < 0.0001,"ultrawide fit and crop use complementary axes")
    let portrait = Enhancement.transform(width:1080,height:1920,outputWidth:1920,outputHeight:1080,mode:.fit)
    check(abs(portrait.scaleX-0.31640625) < 0.0001 &&
          Enhancement.transform(width:1920,height:1080,outputWidth:2400,outputHeight:1080,mode:.stretch) == .identity,
          "portrait aspect is preserved unless stretching was requested")
    func bypass(_ enabled:Bool = true,_ available:Bool = true,hdr:Bool = false,pip:Bool = false,
                audio:Bool = false,started:Bool = true) -> Enhancement.Bypass {
        Enhancement.bypass(enabled:enabled,available:available,hdr:hdr,pip:pip,audioOnly:audio,started:started)
    }
    check(bypass() == .none && bypass(false,false,hdr:true) == .disabled && bypass(true,false) == .unavailable &&
          bypass(hdr:true,pip:true) == .hdr && bypass(pip:true) == .pip &&
          bypass(audio:true) == .audioOnly && bypass(started:false) == .inactive,"bypass priority follows Anime4KOutputPolicy")
    func fallback(_ ms:Int,request:Bool = true,ready:Bool = true,shown:Bool = false,play:Bool = true,items:Int = 1) -> Bool {
        Enhancement.fallback(requested:request,ready:ready,displayed:shown,playing:play,items:items,elapsedMS:ms)
    }
    check(!fallback(2999) && fallback(3000) && !fallback(4000,shown:true) &&
          !fallback(4000,play:false) && !fallback(4000,ready:false) &&
          !fallback(4000,request:false) && !fallback(4000,items:0),"watchdog applies only while waiting on an active player")
    let restored:[String:Any] = [Enhancement.key:quality.encoded,Enhancement.pluginKey:true]
    let root:[String:Any] = ["app":"BiliPai","schemaVersion":1,"sections":["playback":restored]]
    let archive = try? JSONSerialization.data(withJSONObject:root)
    let values = archive.flatMap { try? ConfigProfile.inspect($0) }
    check((values?[Enhancement.key] as? String) == quality.encoded &&
          (values?[Enhancement.pluginKey] as? Bool) == true,"backup restores validated enhancement settings")
}
checkEnhancementPolicy()

func checkPlayerDLNAProtocol() {
    typealias DLNA = PlayerDLNAProtocol
    let host = "192.168.10.8"
    let adText = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.10.8:49152/tv/root.xml\r\nST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n\r\n"
    check(DLNA.searches.count == 4,"SSDP renderer, transport, root and all")
    check(DLNA.advertisement(Data(adText.utf8),source:"192.168.10.9") == nil,"SSDP must match sender")
    let departure = "NOTIFY * HTTP/1.1\r\nNTS: ssdp:byebye\r\nLOCATION: http://192.168.10.8/device.xml\r\n\r\n"
    check(DLNA.advertisement(Data(departure.utf8),source:host) == nil,"ignore departed TV")
    guard let ad = DLNA.advertisement(Data(adText.utf8),source:host) else { check(false,"renderer without USN"); return }
    check(ad.renderer,"MediaRenderer classified")
    let type = "urn:schemas-upnp-org:service:AVTransport:1"
    let xml = """
    <root><device><friendlyName>Router</friendlyName><deviceList><device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>TV &amp; screen</friendlyName><modelName>Receiver</modelName>
    <serviceList><service><serviceType>\(type)</serviceType><controlURL>AVTransport:1/go</controlURL>
    </service></serviceList></device></deviceList></device></root>
    """
    guard let device = DLNA.device(Data(xml.utf8),from:ad) else { check(false,"embedded AVTransport endpoint"); return }
    check(device.name == "TV & screen" && device.model == "Receiver","label belongs to selected device")
    check(device.controlURL.absoluteString == "http://192.168.10.8:49152/tv/AVTransport:1/go","relative colon control URL")
    let redirect = xml.replacingOccurrences(of:"AVTransport:1/go",with:"http://192.168.10.9/go")
    check(DLNA.device(Data(redirect.utf8),from:ad) == nil,"control endpoint cannot move hosts")
    check(DLNA.device(Data(("<!DOCTYPE root>" + xml).utf8),from:ad) == nil,"reject device DTD")
    check(DLNA.seconds("1:05:32.25") == 3932.25 && DLNA.seconds("0:60:00") == nil,"DLNA time range")
    check(DLNA.seconds("00:00:nan") == nil && DLNA.seconds("NOT_IMPLEMENTED") == nil,"bad DLNA clocks")
    guard let url = URL(string:"https://stream.bilivideo.com/o.mp4?a=1&b=2"),
          let secret = URL(string:"https://stream.bilivideo.com/o.mp4?access_key=blocked") else { check(false,"DLNA fixture"); return }
    check(!DLNA.validMedia(secret) && DLNA.validMedia(url),"never transmit account keys")
    let request = try? DLNA.request(.setURL(url,"A & B","<name>"),device:device)
    let body = String(decoding:request?.httpBody ?? Data(),as:UTF8.self)
    check(request?.httpShouldHandleCookies == false && request?.httpMethod == "POST","cast uses anonymous SOAP")
    check(body.contains("A &amp;amp; B") && body.contains("&amp;lt;name&amp;gt;"),"nested DIDL escaping")
    let info = """
    <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
    <u:GetPositionInfoResponse xmlns:u="\(type)"><RelTime>00:00:05.50</RelTime>
    <TrackDuration>0:01:00</TrackDuration></u:GetPositionInfoResponse></s:Body></s:Envelope>
    """
    let reply = try? DLNA.response(Data(info.utf8),action:.position,device:device)
    check(reply?.position == 5.5 && reply?.duration == 60,"fractional position reply")
    check((try? DLNA.response(Data(info.utf8),action:.play,device:device)) == nil,"unrelated SOAP reply is not acknowledgement")
}
checkPlayerDLNAProtocol()


// VideoCastPolicyTest and VideoPlayerOverlayCastPolicyTest.
func checkPlayerCastRoutes() throws {
    typealias Cast = PlayerCastRoutePolicy
    typealias Row = [String:Any]
    let root = "https://v.bilivideo.com/"
    func row(_ id:Int,_ codec:String,_ name:String,_ bandwidth:Int = 200_000) -> Row {
        ["id":id,"codecs":codec,"base_url":root+name+".m4s","bandwidth":bandwidth]
    }
    let aac = row(30280,"mp4a.40.2","aac")
    let ec3 = row(30250,"ec-3","dolby",400_000)
    let avc = row(64,"AVC1.4d401e","avc")
    let hevc = row(80,"hvc1.2.4.L153","hevc")
    let av1 = row(80,"av01.0.13M.10","av1")
    func pair(_ videos:[Row],_ audios:[Row],_ target:Int = 80) -> Cast.Pair? {
        let dash:Row = ["video":videos,"audio":audios,"duration":124,"min_buffer_time":1.5,
                        "dolby":["type":1,"audio":[ec3]],"flac":["audio":aac]]
        return try? Cast.dash(response:Wire(["dash":dash]),quality:target)
    }
    let first = pair([av1,hevc,avc],[ec3,aac])
    check(first?.video.id == 64 && first?.video.url.lastPathComponent == "avc.m4s","TV prefers AVC over HEVC and AV1 at higher quality")
    check(first?.audio.id == 30280,"TV accepts AAC only")
    check(first?.durationMS == 124000 && first?.minBufferTimeMS == 1500,"TV manifest seconds to milliseconds")
    check(pair([av1,hevc],[aac])?.video.codec.hasPrefix("hvc1") == true,"TV recognizes hvc1 as HEVC")
    let lower = row(32,"avc1","lower")
    let upper = row(116,"avc1","upper")
    check(pair([upper,lower,avc],[aac],80)?.video.id == 64,"TV takes highest available quality below target")
    check(pair([upper,avc],[aac],16)?.video.id == 64,"TV takes lowest higher quality when all exceed target")
    check(pair([avc,upper],[aac],116)?.video.id == 116,"TV exact tier precedes lower tier")
    check(pair([row(64,"avc1","slow",400_000),avc],[aac])?.video.bandwidth == 200_000,"TV prefers lower video bandwidth on ties")
    check(pair([avc],[row(30216,"MP4A","higher",300_000),aac])?.audio.id == 30216,"TV prefers highest AAC bandwidth")
    check(pair([avc],[]) == nil && pair([avc],[ec3]) == nil,"TV ignores FLAC and Dolby audio collections")
    check(pair([], [aac]) == nil,"TV needs both tracks")
    var unsafe = avc
    unsafe["base_url"] = root+"bad.m4s?access_key=fixture"
    check(pair([unsafe],[aac]) == nil,"TV refuses API credentials in DASH")
    unsafe["backupUrl"] = [root+"backup.m4s"]
    check(pair([unsafe],[aac])?.video.url.lastPathComponent == "backup.m4s","TV keeps eligible track backup")
    var encoded = avc
    encoded["segment_base"] = ["initialization":"0-612","index_range":"613-910"]
    encoded["width"] = 1280
    encoded["height"] = 720
    encoded["frame_rate"] = "24000/1001"
    let detail:Row = ["timelength":125041,"dash":["video":[encoded],"audio":[aac],"duration":125,"minBufferTime":0.25] as Row]
    let exact = try Cast.dash(response:Wire(["video_info":detail]),quality:0)
    check(exact?.durationMS == 125041 && exact?.minBufferTimeMS == 250,"TV prefers precise timelength inside video_info")
    check(exact?.video.width == 1280 && exact?.video.height == 720 && exact?.video.frameRate == "24000/1001","TV preserves video metadata")
    check(exact?.video.initialization == "0-612" && exact?.video.indexRange == "613-910","TV parses segment_base byte ranges")
    encoded["segment_base"] = ["initialization":"0--20","index_range":"100-30"]
    let malformed = pair([encoded],[aac])
    check(malformed != nil && malformed?.video.indexRange == nil && malformed?.video.initialization == nil,"TV drops malformed byte ranges")
    check(Cast.permitsEmptyRoute(Wire(["durl":[] as [Row]])) && !Cast.permitsEmptyRoute(Wire()),"TV distinguishes empty media from malformed envelope")
    check(!Cast.permitsEmptyRoute(Wire(["v_voucher":"verify","durl":[] as [Row]] as Row)),"TV never treats voucher as empty response")
    let blocked:Row = ["video_info":detail,"rights":["area_limit":1]]
    check((try? Cast.dash(response:Wire(blocked),quality:64)) == nil,"TV respects nested rights refusal")
    let mux = root+"file.mp4"
    let raw = Wire(["durl":[["url":mux]]])
    let stream = try Streams(raw)
    guard let item = Media(Wire(["bvid":"BV1234567890","aid":12,"cid":34] as Row)) else {
        check(false,"cast item fixture")
        return
    }
    func accepts(_ error:Error = Cast.NoSingleFile(),authorized:Bool = true,played:Bool = true,
                 muxed:Bool = true,split:Bool = false,current:String? = nil,source:Streams? = nil) -> Bool {
        Cast.direct(after:error,media:item,streams:source ?? stream,current:URL(string:current ?? mux),
                    separateAudio:split,authorized:authorized,played:played,muxed:muxed) != nil
    }
    check(accepts() && accepts(URLError(.timedOut)),"TV fallback uses only a previously authorized muxed URL")
    check(!accepts(authorized:false) && !accepts(played:false) && !accepts(muxed:false) && !accepts(split:true),"TV fallback requires a played mux and no separate audio")
    check(!accepts(current:root+"different.mp4"),"TV fallback URL must match current response")
    check(!accepts(CancellationError()) && !accepts(URLError(.cancelled)) && !accepts(URLError(.userAuthenticationRequired)),"TV cannot downgrade cancellation or credential failure")
    for code in [0,-101,-352,-403,-10403,401,403,412,429,451] {
        check(!accepts(Failure("fixture",code)),"TV rejects account, status and verification failures")
    }
    let split = try Streams(Wire(["dash":["video":[avc],"audio":[aac]]]),available:[.avc])
    check(!accepts(current:root+"avc.m4s",source:split),"TV rejects a DASH video without its companion")
    let restricted = Wire(["durl":[["url":mux]],"is_pay_preview":1] as Row)
    let preview = try Streams(restricted)
    let rewritten = try? CompatiblePlayback.read(restricted)
    check(!accepts(source:preview) && rewritten.map({ !accepts(source:$0) }) != false,"TV preserves preview restrictions through legacy playback or rejects the preview")
}
try checkPlayerCastRoutes()


func checkCastRelayPolicy() {
    typealias Relay = PlayerCastRelayPolicy
    let local = "192.168.50.23",peer = "192.168.50.24",host = "192.168.50.23:8901"
    guard let url = URL(string:"https://upos-sz-mirroraliov.bilivideo.com/video.mp4?deadline=123"),
          let single = Relay(local:local,receiver:peer,port:8901,source:.single(url)),
          let replacement = Relay(local:local,receiver:peer,port:8901,source:.single(url)) else {
        check(false,"cast relay trusted single media route")
        return
    }
    check(single.mediaURL != replacement.mediaURL,"fresh relay paths for repeated casts")
    check(single.mediaURL.host == local && single.mediaURL.port == 8901 && single.mediaURL.query == nil,
          "relay exposes no CDN URL or query")
    check(Relay(local:"127.0.0.1",receiver:peer,port:8901,source:.single(url)) == nil,"no loopback route")
    check(Relay(local:local,receiver:local,port:8901,source:.single(url)) == nil,"no self route")
    check(Relay(local:local,receiver:"8.8.8.8",port:8901,source:.single(url)) == nil,"no remote receiver")
    check(Relay(local:local,receiver:peer,port:8901,source:.single(URL(fileURLWithPath:"/movie.mp4"))) == nil,
          "relay cannot expose local files")
    func request(_ path:String,_ method:String = "GET",_ extra:String = "") -> Data {
        Data("\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\n\(extra)\r\n".utf8)
    }
    func localReply(_ result:Relay.Reply) -> String {
        if case .local(let data) = result { return String(decoding:data,as:UTF8.self) }
        return ""
    }
    let path = single.mediaURL.path
    check(localReply(single.resolve(request(path),peer:"192.168.50.25")).hasPrefix("HTTP/1.1 403"),"reject other clients")
    check(localReply(replacement.resolve(request(path),peer:peer)).hasPrefix("HTTP/1.1 404"),"old relay paths expire")
    check(localReply(single.resolve(request(path+"?url=https://example.org"),peer:peer)).hasPrefix("HTTP/1.1 404"),
          "no URL-to-proxy parameter")
    check(localReply(single.resolve(request(path,"POST"),peer:peer)).hasPrefix("HTTP/1.1 405"),"no uploads")
    check(localReply(single.resolve(request(path,"OPTIONS"),peer:peer)).contains("Access-Control-Allow-Origin: *"),
          "cast receiver preflight")
    for extra in ["Host: 127.0.0.1\r\n","Content-Length: 2\r\n","Transfer-Encoding: chunked\r\n",
                  "Range: bytes=1-\r\nRange: bytes=2-\r\n"] {
        check(localReply(single.resolve(request(path,"GET",extra),peer:peer)).hasPrefix("HTTP/1.1 400"),
              "reject ambiguous cast request headers")
    }
    for bad in ["bytes=-0","bytes=90-87","bytes=1-2,5-8","items=0-","bytes=9223372036854775808-"] {
        check(localReply(single.resolve(request(path,"GET","Range: \(bad)\r\n"),peer:peer)).hasPrefix("HTTP/1.1 416"),
              "reject invalid single byte range \(bad)")
    }
    let packet = request(path,"GET","Range: bytes=20-39\r\nCookie: private\r\nAuthorization: secret\r\n")
    guard case .upstream(let get,let route) = single.resolve(packet,peer:peer),
          let ok = HTTPURLResponse(url:url,statusCode:206,httpVersion:"HTTP/1.1",headerFields:[
            "Content-Range":"bytes 20-39/80","Content-Length":"20","Set-Cookie":"private","Content-Type":"video/mp4"
          ]),let result = single.response(ok,for:route) else {
        check(false,"relay accepts consistent partial response")
        return
    }
    check(get.url == url && get.value(forHTTPHeaderField:"Range") == "bytes=20-39" &&
          get.value(forHTTPHeaderField:"Cookie") == nil && get.value(forHTTPHeaderField:"Authorization") == nil,
          "relay creates a separate media request")
    let head = String(decoding:result.head,as:UTF8.self)
    check(result.length == 20 && !result.chunked && result.body && head.contains("Content-Range: bytes 20-39/80")
          && !head.contains("private"),"partial bytes and no credentials")
    if let bad = HTTPURLResponse(url:url,statusCode:206,httpVersion:"HTTP/1.1",headerFields:[
        "Content-Range":"bytes 19-38/80","Content-Length":"20"]) {
        check(single.response(bad,for:route) == nil,"reject shifted response ranges")
    }
    if case .upstream(_,let metadata) = single.resolve(request(path,"HEAD"),peer:peer),
       let headers = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Length":"80"]),
       let reply = single.response(headers,for:metadata) {
        check(!reply.body && reply.length == nil && String(decoding:reply.head,as:UTF8.self).contains("Content-Length: 80"),
              "HEAD exposes the size without emitting a body")
    } else { check(false,"HEAD route") }
    if case .upstream(_,let full) = single.resolve(request(path),peer:peer),
       let raw = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"video/mp4"]),
       let reply = single.response(raw,for:full) {
        check(reply.body && reply.chunked && reply.length == nil,"chunked response for unknown size")
    } else { check(false,"full route") }
    let video:[String:Any] = ["id":80,"baseUrl":"https://x.bilivideo.com/v.m4s?deadline=456",
                              "codecs":"avc1.640028","bandwidth":8_000_000,"width":1920,"height":1080,
                              "frameRate":"60","SegmentBase":["Initialization":"0-999","indexRange":"1000-1999"],
                              "segment_base":["initialization":"0-999","index_range":"1000-1999"]]
    let audio:[String:Any] = ["id":30280,"baseUrl":"https://x.bilivideo.com/a.m4s",
                              "codecs":"mp4a.40.2","bandwidth":192_000]
    let dash:[String:Any] = ["video":[video],"audio":[audio],"minBufferTime":1.5,"min_buffer_time":1.5]
    let payload = Wire(["timelength":123_456,"dash":dash])
    guard let pair = try? PlayerCastRoutePolicy.dash(response:payload,quality:80),
          let relay = Relay(local:local,receiver:peer,port:8901,source:.dash(pair)) else {
        check(false,"MPD prepared from TV response")
        return
    }
    let mpdPath = relay.mediaURL.path
    let mpd = localReply(relay.resolve(request(mpdPath),peer:peer))
    check(mpdPath.hasPrefix("/dash/") && mpdPath.hasSuffix(".mpd") && relay.contentType == "application/dash+xml",
          "manifest path and content type")
    check(mpd.contains("mediaPresentationDuration=\"PT123.456S\"") && mpd.contains("minBufferTime=\"PT1.500S\"") &&
          mpd.contains("Representation id=\"80\"") && mpd.contains("Representation id=\"30280\""),
          "DASH timestamps and both selected streams")
    check(mpd.contains("indexRange=\"1000-1999\"") && mpd.contains("<Initialization range=\"0-999\"/>"),
          "DASH segment byte ranges")
    check(!mpd.contains("bilivideo") && !mpd.contains("deadline") && mpd.contains("<BaseURL>http://\(host)/stream/"),
          "only per-session local routes appear in the MPD")
    let headOnly = localReply(relay.resolve(request(mpdPath,"HEAD"),peer:peer))
    check(headOnly.contains("Content-Length: ") && !headOnly.contains("<MPD"),"no HEAD manifest body")
    let suffix = localReply(relay.resolve(request(mpdPath,"GET","Range: bytes=-7\r\n"),peer:peer))
    check(suffix.hasPrefix("HTTP/1.1 206") && suffix.hasSuffix("</MPD>\n"),"manifest suffix ranges")
}
checkCastRelayPolicy()



// VideoPlayerOverlayCastPolicyTest: source changes while a device is active.
func checkPlayerCastContinuation() throws {
    typealias Cast = PlayerCastContinuationPolicy
    guard let movie = Media(Wire(["bvid":"BV1234567890","aid":12,"cid":34] as [String:Any])),
          let video = URL(string:"https://v.bilivideo.com/video.m4s?version=1"),
          let newVideo = URL(string:"https://v.bilivideo.com/video.m4s?version=2"),
          let audio = URL(string:"https://v.bilivideo.com/audio.m4s"),
          let otherAudio = URL(string:"https://v.bilivideo.com/audio-2.m4s"),
          let first = URL(string:"https://v.bilivideo.com/movie.mp4?version=1"),
          let second = URL(string:"https://v.bilivideo.com/movie.mp4?version=2"),
          let location = URL(string:"http://192.168.1.10:8000/description.xml"),
          let control = URL(string:"http://192.168.1.10:8000/control"),
          let otherControl = URL(string:"http://192.168.1.10:8000/other") else {
        check(false,"TV continuation fixtures")
        return
    }
    let scope = HistoryScope(primary:12,history:34)
    let detail = UUID(),session = UUID()
    func context(_ account:HistoryScope,_ entry:UUID,_ pair:UUID,_ endpoint:URL) -> Cast.Context {
        let device = PlayerDLNADevice(name:"TV",model:nil,location:location,controlURL:endpoint,
                                      serviceType:"urn:schemas-upnp-org:service:AVTransport:1")
        return Cast.Context(scope:account,detail:entry,session:pair,device:device)
    }
    let current = context(scope,detail,session,control)
    let initial = Cast.Signature(media:movie,quality:80,video:video,audio:audio)
    let quality = Cast.Signature(media:movie,quality:64,video:video,audio:audio)
    let route = Cast.Destination(url:first)
    let replacement = Cast.Destination(url:second)
    let state = Cast.State(context:current,signature:initial,destination:route)
    func reload(_ signature:Cast.Signature?) -> Bool {
        state.shouldReload(context:current,signature:signature,active:true)
    }
    check(!reload(nil) && !reload(initial),"TV no reload while missing or unchanged")
    check(reload(quality),"TV quality change reload")
    check(reload(Cast.Signature(media:movie,quality:80,video:newVideo,audio:audio)),"TV signed URL change reload")
    check(reload(Cast.Signature(media:movie,quality:80,video:video,audio:otherAudio)),"TV audio change reload")
    check(reload(Cast.Signature(media:movie,quality:80,video:video,audio:nil)),"TV separate to single file reload")
    var part = movie
    part.cid += 1
    let next = Cast.Signature(media:part,quality:80,video:video,audio:audio)
    check(reload(next),"TV part change reload")
    check(!state.shouldReload(context:nil,signature:next,active:true),"TV must have an active route")
    check(!state.shouldReload(context:current,signature:next,active:false),"TV inactive route cannot restart")
    for other in [context(HistoryScope(primary:12,history:34),detail,session,control),
                  context(HistoryScope(primary:56,session:scope.session),detail,session,control),
                  context(scope,UUID(),session,control),context(scope,detail,UUID(),control),
                  context(scope,detail,session,otherControl)] {
        check(!state.shouldReload(context:other,signature:quality,active:true),"TV rejects changed account, login, page, session or receiver")
        check(state.plan(context:other,signature:quality,active:true,destination:replacement,
                         position:15,playing:true) == .ignore,"TV rechecks context after resolving URL")
    }
    check(state.plan(context:current,signature:quality,active:true,destination:route,
                     position:120,playing:true) == .update,"TV same URL only updates signature")
    check(state.plan(context:current,signature:next,active:true,destination:replacement,
                     position:43.5,playing:false) == .recast(start:43.5,autoplay:false),"TV paused position is retained")
    check(state.plan(context:current,signature:next,active:true,destination:replacement,
                     position:70,playing:true) == .recast(start:70,autoplay:true),"TV playing position is retained")
    for invalid in [-1.0,Double.nan,Double.infinity,31_536_001] {
        check(state.plan(context:current,signature:next,active:true,destination:replacement,
                         position:invalid,playing:false) == .recast(start:0,autoplay:false),"TV clamps invalid clock safely")
    }
    let relayed = Cast.Destination(source:.single(first))
    check(relayed != route && relayed == Cast.Destination(source:.single(first)),"TV distinguishes direct from relayed media")
    let videoRow:[String:Any] = ["id":80,"codecs":"avc1.640028","base_url":video.absoluteString]
    let audioRow:[String:Any] = ["id":30280,"codecs":"mp4a.40.2","base_url":audio.absoluteString]
    let info:[String:Any] = ["timelength":23456,"dash":["video":[videoRow],"audio":[audioRow]]]
    guard let pair = try PlayerCastRoutePolicy.dash(response:Wire(info),quality:80) else {
        check(false,"TV continuation DASH fixture")
        return
    }
    let changed = PlayerCastRoutePolicy.Pair(video:pair.video,audio:pair.audio,durationMS:pair.durationMS+1,
                                           minBufferTimeMS:pair.minBufferTimeMS)
    let dash = Cast.Destination(source:.dash(pair))
    check(dash == Cast.Destination(source:.dash(pair)) && dash != Cast.Destination(source:.dash(changed)),
          "TV ignores transient relay paths and notices MPD changes")
}
try checkPlayerCastContinuation()


func checkPlayerTelevisionRemote() {
    typealias Remote = PlayerTelevisionRemotePolicy
    let session = UUID()
    func state(_ at:Double,_ duration:Double = 240,id:UUID? = nil,playing:Bool = true,
               buffering:Bool = false,hidden:Bool = false) -> Remote.State {
        Remote.State(id:id ?? session,title:"测试视频",device:"客厅电视",playing:playing,
            buffering:buffering,position:at,duration:duration,hidden:hidden)
    }
    let current = state(60)
    check(current.percent == 25 && current.detail == "正在投屏 · 客厅电视","TV playback progress and receiver")
    check(state(60,playing:false).status == "已暂停","TV pause")
    check(state(60,buffering:true).status == "缓冲中" && state(60,buffering:true).rate == 0,"TV buffering freezes progress")
    check(state(60,0).percent == nil && state(.nan,.infinity).duration == 0,"TV unknown duration")
    check(state(-1).percent == 0 && state(300).percent == 100,"TV progress clamps")
    check(state(60,hidden:true).title == "BiliPai" && state(60,hidden:true).detail == nil,"TV private metadata")
    var policy = Remote()
    check(policy.publish(current,at:1),"first TV item")
    check(!policy.publish(state(70),at:1.5),"throttle fast TV progress")
    check(policy.publish(state(70),at:3),"TV progress changed after two seconds")
    check(!policy.publish(state(70.1),at:7.9),"TV small changes coalesce")
    check(policy.publish(state(70.1),at:8),"TV refresh after five seconds")
    check(policy.publish(state(70.1,playing:false),at:8.1),"TV pause bypasses throttle")
    check(policy.publish(state(70.1,playing:false,hidden:true),at:8.2),"TV privacy bypasses throttle")
    check(policy.publish(state(70.1,id:UUID(),playing:false,hidden:true),at:8.3),"new TV session replaces actions")
    check(Remote.action(.stop,id:session,current:UUID(),enabled:true,playing:true) == nil,"TV stale stop rejected")
    check(Remote.action(.play,id:session,current:session,enabled:false,playing:false) == nil,"TV locked play rejected")
    check(Remote.action(.stop,id:session,current:session,enabled:true,playing:true) == .stop,"TV stop is distinct")
    check(Remote.action(.toggle,id:session,current:session,enabled:true,playing:true) == .pause,"TV toggle uses TV state")
}
checkPlayerTelevisionRemote()



// PortraitProgressBarLayoutPolicyTest, PortraitProgressSyncPolicyTest,
// PortraitSeekUiSyncPolicyTest, SeekTickHapticPolicyTest and VideoProgressScrubbingPolicyTest.
func checkPortraitProgress() {
    typealias P = PortraitProgressPolicy
    let phone = P.layout(width:393)
    check(phone.touch == 48 && phone.thumb == 12 && phone.corner == 4 && phone.font == 18,"portrait phone touch targets")
    check(phone.portraitY == -250 && phone.landscapeY == -124 && phone.idle == 2 && phone.dragging == 5,"portrait phone dimensions")
    check(phone.inset(6) == 20 && phone.inset(48) == 48 && phone.touchHeight >= 44,"portrait insets use larger edge only")
    let medium = P.layout(width:600)
    check(medium.touch == 52 && medium.thumb == 13 && medium.corner == 5 && medium.font == 19,"portrait medium edge")
    let tablet = P.layout(width:840)
    check(tablet.touch == 56 && tablet.thumb == 14 && tablet.corner == 5 && tablet.font == 20,"portrait tablet layout")
    let wide = P.layout(width:1600)
    check(wide.touch == 64 && wide.thumb == 16 && wide.corner == 6 && wide.font == 22,"portrait ultra-wide layout")
    check(P.preview(width:390,height:259,aspect:0.5) == nil,"portrait short screen uses text bubble")
    let vertical = P.preview(width:390,height:812,aspect:9.0/16)
    check(vertical?.width == 120 && vertical?.height == 213 && vertical?.offset == -250,"portrait vertical thumbnail")
    let compact = P.preview(width:700,height:350,aspect:16.0/9)
    check(compact?.width == 158 && compact?.height == 89 && compact?.offset == -137,"portrait low-height thumbnail")
    check(P.left(x:-10,width:300,bubble:120) == 0 && P.left(x:400,width:300,bubble:120) == 180,"portrait thumbnail side clipping")
    check(P.tilt(velocity:900) == 1.75 && P.tilt(velocity:-900) == -1.75 && P.tilt(velocity:.infinity) == 0,"portrait speed tilt")
    check(!P.accepts(snapshot:"",snapshotCID:1,current:"",currentCID:1),"portrait no blank BVID sync")
    check(P.accepts(snapshot:"BV1",snapshotCID:0,current:"BV1",currentCID:2),"portrait CID resolved later")
    check(!P.accepts(snapshot:"BV1",snapshotCID:1,current:"BV1",currentCID:2),"portrait rejects different part")
    check(!P.accepts(snapshot:"BV1",snapshotCID:1,current:"BV2",currentCID:1),"portrait rejects different video")
    check(P.clamped(150,duration:120) == 120 && P.clamped(-8,duration:100) == 0 && P.clamped(42,duration:0) == 42,"portrait committed bounds")
    check(P.holding(25,clock:1) && !P.holding(25,clock:24.5) && !P.holding(nil,clock:1),"portrait pending seek tolerance")
    check(P.target(x:1,width:3,duration:2) == 0.667 && P.target(x:3,width:0,duration:20) == nil,"portrait rounds tap to millisecond")
    guard var relative = P.Drag(origin:70,x:15,width:100,duration:100,relative:true,now:1),
          var absolute = P.Drag(origin:70,x:15,width:100,duration:100,relative:false,now:1) else {
        check(false,"portrait drag initialization")
        return
    }
    check(relative.target == 70 && absolute.target == 15,"portrait independent drag origins")
    check(relative.move(x:65,now:1.01) == nil && relative.target == 100,"portrait quick crossing rate limit")
    check(relative.move(x:64,now:1.08) != nil && relative.target == 99,"portrait immediate reversal at end")
    _ = relative.move(x:-80,now:1.3)
    _ = relative.move(x:-78,now:1.5)
    check(relative.target == 2,"portrait immediate reversal at start")
    _ = absolute.move(x:80,now:1.1)
    check(absolute.target == 80 && absolute.origin == 70,"portrait absolute horizontal target")
}
checkPortraitProgress()



// PortraitCommentPresentationPolicyTest.kt and viewport alignment after pinch.
func checkPortraitCommentPresentation() {
    typealias P = PortraitCommentPolicy
    let shown = P(width:600,height:1000,aspect:nil,drag:0)
    check(shown.height == 600 && shown.offset == 0 && shown.progress == 1,"portrait comments main sheet fraction")
    check(abs(shown.scale - 0.58) < 0.001 && abs(shown.translation + 180) < 0.001,"portrait comments use top scale anchor")
    let half = P(width:600,height:1000,aspect:0.5,drag:300)
    check(half.progress == 0.5 && abs(half.scale - 0.79) < 0.001 && abs(half.translation + 90) < 0.001,
          "portrait comments track vertical drag")
    let wide = P(width:600,height:1000,aspect:16.0/9,drag:0,verticalOffset:-48)
    check(wide.translation > 0 && abs(wide.translation + 621 * wide.scale - 400) < 0.001,
          "portrait comments align visible picture instead of letterbox")
    let hidden = P(width:600,height:1000,aspect:16.0/9,drag:900,verticalOffset:-48)
    check(hidden.progress == 0 && hidden.scale == 1 && hidden.translation == 0 && hidden.offset == 600,
          "portrait comments return to the unscaled viewport")
    let zoomed = P(width:600,height:1000,aspect:16.0/9,drag:-200,zoom:2,verticalOffset:30)
    check(zoomed.progress == 1 && abs(zoomed.translation + 868 * zoomed.scale - 400) < 0.001,
          "portrait comments respect local zoom and pan")
    check(!P.dismiss(offset:131,height:600) && P.dismiss(offset:132,height:600),"portrait comments dismissal boundary")
    check(!P.dismiss(offset:10,height:0) && !P.dismiss(offset:.nan,height:600),"portrait comments invalid drag cannot dismiss")
    let empty = P(width:.nan,height:0,aspect:.infinity,drag:.nan)
    check(empty.scale == 1 && empty.translation == 0 && empty.progress == 0,"portrait comments empty layout")
}
checkPortraitCommentPresentation()



// PortraitVideoLoadPolicyTest and PortraitPrefetchWindowExecutorTest (BiliPai 697).
func checkPortraitPreloadWindow() {
    typealias Window = PortraitPreloadPolicy
    check(Window.quality(0) == 64 && Window.quality(-1) == 64 &&
          Window.quality(80) == 80 && Window.quality(125) == 125 && Window.quality(127) == 127,
          "portrait quality keeps explicit choices and falls back to 720p")
    check(Window.videoHeadBytes == 1572864 && Window.audioHeadBytes == 262144 && Window.warmSeconds == 3,
          "portrait Wi-Fi head limits and single-item preparation duration")
    check(Window.count(wifi:true,enabled:false,available:5) == 2 &&
          Window.count(wifi:true,enabled:true,available:5) == 3 &&
          Window.count(wifi:false,enabled:true,available:5) == 1 &&
          Window.count(wifi:false,enabled:false,available:5) == 0,
          "portrait preload quotas distinguish Wi-Fi and opted-in cellular")
    check(Window.count(wifi:true,enabled:true,available:1) == 1 &&
          Window.count(wifi:true,enabled:true,available:-1) == 0,
          "portrait play URL quota bounded by remaining pages")
    func at(_ offset:Double,_ page:Int = 1,_ scrolling:Bool = true) -> Window.Position? {
        Window.position(offset:offset,pageHeight:100,count:4,committed:page,scrolling:scrolling)
    }
    check(at(124)?.candidate == nil && at(125)?.candidate == 2 && at(75)?.candidate == 0 &&
          at(74,1,false)?.candidate == nil,"portrait prefetch starts at quarter-page in both directions")
    check(at(150)?.early == nil && at(151)?.early == 2 && at(49)?.early == 0 &&
          at(151,1,false)?.early == nil,"portrait early binding starts only after crossing midpoint")
    check(at(-30,0)?.candidate == nil && at(340,3)?.candidate == nil &&
          at(.infinity) == nil && at(.nan) == nil && at(1000) == nil &&
          Window.position(offset:0,pageHeight:0,count:4,committed:0,scrolling:true) == nil &&
          Window.position(offset:0,pageHeight:100,count:0,committed:0,scrolling:true) == nil,
          "portrait ignores overscroll targets and unusable geometry")
    guard let first = Media(Wire(["bvid":"BV1234567890","aid":12,"cid":34] as [String:Any])) else {
        check(false,"portrait window fixture")
        return
    }
    var second = first,third = first,fourth = first,unknown = first
    second.cid = 35
    third.cid = 36
    fourth.cid = 37
    unknown.bv = "BV1234567891"
    unknown.cid = 0
    var blocked = first,invalid = first,duplicate = second
    blocked.interactive = true
    invalid.bv = "  "
    duplicate.aid = 99
    let rows = [first,second,duplicate,blocked,invalid,third,fourth,unknown]
    check(Window.targets(rows:rows,anchor:0,wifi:true,enabled:false) == [second,third],
          "portrait forward quota skips invalid rows and same BV/CID duplicates")
    check(Window.targets(rows:rows,anchor:0,candidate:1,wifi:true,enabled:true,
                         queued:second.key) == [third,fourth],
          "portrait does not fetch the queued Wi-Fi item twice or grow the window")
    check(Window.targets(rows:rows,anchor:5,candidate:1,warmAnchor:true,
                         wifi:true,enabled:false) == [second,third,fourth,unknown],
          "portrait prioritizes a reverse swipe and crossed anchor before the next pages")
    check(Window.targets(rows:rows,anchor:6,wifi:false,enabled:true) == [unknown] &&
          Window.targets(rows:rows,anchor:6,candidate:5,warmAnchor:true,wifi:false,enabled:false).isEmpty,
          "portrait unresolved CID remains eligible but disabled cellular suppresses every target")
    check(Window.targets(rows:rows,anchor:7,candidate:5,wifi:true,enabled:true) == [third] &&
          Window.targets(rows:rows,anchor:8,candidate:5,wifi:true,enabled:true).isEmpty,
          "portrait reverse swipe works at end and stale anchor is rejected")
    let shift = Window.delta(active:[first.key,second.key],targets:[second,third,third])
    check(shift.cancel == [first.key] && shift.start == [third],
          "portrait executor cancels stale jobs and retains in-flight identities")
    let close = Window.delta(active:[second.key,third.key],targets:[])
    check(close.cancel == [second.key,third.key] && close.start.isEmpty,
          "leaving portrait mode drops the remaining jobs")
}
checkPortraitPreloadWindow()

do {
    let keys = ["a#1","b#2","c#3"]
    var swipe = PortraitSwitchPolicy()
    _ = swipe.seed(keys:keys)
    check(swipe.cross(1,keys:keys) == keys[1] && swipe.cross(1,keys:keys) == nil,
          "crossing a portrait midpoint transfers ownership only once")
    swipe.remember(key:keys[0],position:28.8,play:false)
    check(swipe.cross(0,keys:keys) == keys[0] && swipe.restore(key:keys[0]) == .init(position:28,play:false),
          "reversing the same drag restores position and pause intent")
    check(swipe.handoff(from:keys[0],to:keys[2],keys:keys,completed:true) &&
          swipe.cross(1,keys:keys) == nil && swipe.committed == keys[0],
          "automatic paging does not start intermediate clips")
    check(swipe.settle(candidate:keys[2],keys:keys,scrolling:false,offset:200,height:100) == keys[2],
          "automatic paging transfers ownership after settling")
}


// GoogleCastRoutePolicyTest, GoogleCastMediaLoaderTest and Media3CastPlaybackPolicyTest.
func checkGoogleCastPolicy() {
    typealias Cast = GoogleCastPolicy
    guard let receiver = Cast.route(id:"tv",name:"Living Room",description:"Chromecast",
                                   isDefaultOrBluetooth:false,supportsCast:true),
          let media = URL(string:"https://example.com/stream.mpd?part=2") else {
        check(false,"Google Cast fixtures")
        return
    }
    check(Cast.route(id:"bt",name:"Headphones",isDefaultOrBluetooth:true,supportsCast:true) == nil &&
          Cast.route(id:"other",name:"Speaker",isDefaultOrBluetooth:false,supportsCast:false) == nil,
          "Google Cast filters local, Bluetooth and non-Cast routes")
    let anonymous = Cast.Route(id:"tv2",name:"  ")
    check(receiver.description == "Chromecast" && anonymous.name == "Unknown Device" &&
          anonymous.description == nil,"Google Cast preserves device descriptions and falls back for empty labels")
    let list = [receiver,anonymous,Cast.Route(id:"tv",name:"Duplicate"),Cast.Route(id:" ",name:"Invalid")]
    check(Cast.routes(list) == [receiver,anonymous] && Cast.routes(list,permitted:false).isEmpty,
          "Google Cast keeps discovery order and clears the list on permission loss")
    let blank = Cast.Request(url:media,title:" \n",creator:" ",contentType:" ",startMS:-200)
    check(blank.title == "BiliPai Video" && blank.subtitle == nil && blank.contentType == "video/mp4" &&
          blank.startMS == 0 && blank.autoplay,"Google Cast applies media defaults and clamps negative starts")
    let remote = Cast.Request(url:media,title:" Title ",creator:" Author ",contentType:" application/dash+xml ",
                              startMS:4100,autoplay:false)
    check(remote.url == media && remote.contentType == "application/dash+xml" &&
          remote.title == "Title" && remote.subtitle == "Author" && remote.startMS == 4100 && !remote.autoplay,
          "Google Cast preserves manifest, creator, position and remote pause on reload")
    check(Cast.scanMS == 8000 && Cast.pollMS == 100 && Cast.syncMS == 1000 &&
          Cast.waiting(ready:false,elapsedMS:9999) && !Cast.waiting(ready:false,elapsedMS:10000) &&
          !Cast.waiting(ready:true,elapsedMS:500),"Google Cast uses Media3 scan, connection and position intervals")
    let session = Cast.Session(routeID:receiver.id,remoteID:"remote")
    let replacement = Cast.Session(routeID:receiver.id,remoteID:"remote")
    func command(_ action:Cast.Command,_ current:Cast.Session,device:String = "tv",
                 connection:String = "remote",connected:Bool = true) -> Cast.Command? {
        Cast.command(action,session:current,expected:session.id,routeID:device,remoteID:connection,connected:connected)
    }
    check(command(.play,session) == .play && command(.pause,session) == .pause &&
          command(.stop,session) == .stop && command(.seek(-20),session) == .seek(0) &&
          command(.seek(4300),session) == .seek(4300),"Google Cast controls target the current session")
    check(command(.stop,replacement) == nil && command(.pause,session,device:"tv2") == nil &&
          command(.play,session,connection:"switched") == nil && command(.seek(2),session,connected:false) == nil,
          "Google Cast ignores commands from old loads, devices and remote sessions")
    func snapshot(_ phase:Cast.Phase,item:Bool,connected:Bool = true,connection:String = "remote",
                  duration:Int = -1,seekable:Bool = false) -> Cast.State {
        Cast.state(session:session,routeID:receiver.id,remoteID:connection,connected:connected,hasItem:item,
                   phase:phase,playing:phase == .ready,positionMS:-2,durationMS:duration,bufferedMS:-3,
                   seekable:seekable,deviceLabel:receiver.name,title:remote.title)
    }
    check(snapshot(.ready,item:true,connected:false) == Cast.State() &&
          snapshot(.ready,item:true,connection:"new") == Cast.State(),
          "Google Cast rejects stale media after disconnect and remote replacement")
    let pending = snapshot(.buffering,item:false)
    check(!snapshot(.idle,item:false).active && snapshot(.idle,item:true).active &&
          pending.active && pending.buffering && !pending.playing,
          "Google Cast requires an item or a non-idle player on the live receiver")
    check(pending.positionMS == 0 && pending.durationMS == 0 && pending.bufferedMS == 0 && !pending.canSeek,
          "Google Cast normalizes unavailable timing values")
    let ready = snapshot(.ready,item:true,duration:12000)
    check(ready.active && ready.playing && !ready.buffering && ready.canSeek &&
          ready.sessionID == session.id && ready.deviceLabel == receiver.name && ready.title == "Title" &&
          snapshot(.ready,item:true,seekable:true).canSeek,
          "Google Cast exposes the controlled session and honors seekability or a known duration")
}
checkGoogleCastPolicy()


// PortraitDetailPresentationPolicyTest, LargeScreenVideoLayoutPolicyTest,
// VideoDetailInlineCollapseStateTest, VideoDetailInlineCollapseMotionTest,
// TabletVideoLayoutPolicyTest and PlayerCollapseAutoPausePolicyTest.
func checkInlinePresentation() {
    typealias P = InlinePresentationPolicy
    let vertical = P(aspect:9.0/16,portrait:false)
    let square = P(aspect:1,portrait:false)
    let fourThirds = P(aspect:4.0/3,portrait:true)
    let wide = P(aspect:21.0/9,portrait:true)
    check(vertical.vertical && vertical.tall && !square.vertical && square.tall,"portrait and square use the tall rule")
    check(fourThirds.tall && !fourThirds.vertical && !wide.tall && !wide.vertical,"current part aspect replaces old card orientation")
    check(P(aspect:.nan,portrait:true).vertical && !P(aspect:nil,portrait:false).tall,"inline fallback while resolving a part")
    check(vertical.base(width:400,height:800) == 520 && vertical.base(width:800,height:1200) == 624,
          "portrait preview respects phone and wide portrait bounds")
    check(fourThirds.base(width:400,height:800) == 300 && square.base(width:400,height:800) == 400 &&
          wide.base(width:400,height:800) == 225,"landscape and square height follows content up to 16:9")
    check(vertical.base(width:800,height:400) == 200 && fourThirds.base(width:800,height:400) == 200,
          "short single-column windows leave room for the details")
    check(abs(P.theater(base:225,height:800)-319.5) < 0.001 && P.theater(base:520,height:800) == 520,
          "theater grows up to its cap without shrinking a tall picture")
    func target(_ media:P,_ paused:Bool,_ tab:Int) -> Double {
        media.compact(width:400,height:800,expanded:media.base(width:400,height:800),paused:paused,section:tab)
    }
    check(target(vertical,false,0) == 225 && target(fourThirds,false,1) == 225 && target(square,false,2) == 225,
          "tall playing preview remains 16:9 on every tab")
    check(target(vertical,true,0) == 56 && target(vertical,true,1) == 56 && target(vertical,true,2) == 225 &&
          target(wide,false,1) == 56,"paused introduction and comments expose the playback toolbar")
    check(P.paused(playing:false,buffering:false,autoPaused:false) &&
          !P.paused(playing:false,buffering:false,autoPaused:true) &&
          !P.paused(playing:false,buffering:true,autoPaused:false),"automatic pause does not resize the collapsed player")
    check(P.stage(progress:1,compact:225,blocked:false) == .hidden &&
          P.stage(progress:1,compact:56,blocked:true) == .hidden,"compact and fullscreen keep native controls")
    check(P.stage(progress:0.979,compact:56,blocked:false) == .fading &&
          P.stage(progress:0.98,compact:56,blocked:false) == .covered,"fading controls cannot intercept video input")
    check(P.action(willPause:false,position:0,duration:60) == .start &&
          P.action(willPause:false,position:33,duration:60) == .resume &&
          P.action(willPause:true,position:59.9,duration:60) == .replay &&
          P.action(willPause:true,position:15,duration:60) == .pause,"folded video action matches playback intent")
    let compact = InlineViewport(key:"A",width:400,height:800,expanded:520,enabled:true,visible:true,compact:225)
    let paused = InlineViewport(key:"A",width:400,height:800,expanded:520,enabled:true,visible:true,compact:56)
    var motion = InlineTravel()
    motion.attach(compact)
    let first = motion.begin(at:0)
    _ = motion.finish(first,y:295)
    motion.attach(paused)
    check(motion.travel == 295,"pausing alone cannot jump from compact to toolbar")
    let next = motion.begin(at:295)
    _ = motion.finish(next,y:464)
    motion.attach(compact)
    check(motion.travel == 295 && motion.finish(next,y:464) == nil,"returning to a short range clamps and rejects stale settle")
}
checkInlinePresentation()
do {
    let settings = try ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"playback":{"playerCollapseMode":7,"pauseOnPlayerCollapse":true}}}"#.utf8))
    check(settings["pauseOnPlayerCollapse"] as? Bool == true && settings["playerCollapseMode"] as? Int == 7,
          "playback profile preserves independent collapse and auto-pause choices")
}



func checkDanmakuTypeface() {
    typealias Face = DanmakuTypeface
    check(Face.standard == 5 && Face.level(Int.min) == 1 && Face.level(Int.max) == 9 &&
          (1...9).allSatisfy { Face.level($0) == $0 },
          "danmaku user typeface preserves nine levels and clamps before applying bold")
    let normal = BasScene.parse(#"def text a {content="A"}"#)?.elements.first
    let label = BasScene.parse(#"def button b {text="B" target=seek {time=2s}}"#)?.elements.first
    check(normal?.typeLevel(1) == 7 && normal?.typeLevel(9) == 9 && normal?.typeFamily == .sans &&
          label?.typeLevel(1) == 1 && label?.typeLevel(8) == 8 && label?.destinationMS == 2000,
          "BAS text is bold by default and button text follows the user's weight")
    let authored = BasScene.parse(#"def text t {content="x" fontFamily="serif" bold=0}"#)?.elements.first
    check(authored?.typeFamily == .serif && authored?.typeLevel(2) == 2 && authored?.typeLevel(8) == 8 &&
          Face.Family(" monospace ") == .monospaced && Face.Family("sans-serif-condensed") == .condensed &&
          Face.Family("SimHei") == .sans && Face.Family("unknown") == .sans,
          "BAS family and explicit nonbold text survive materialization with a safe fallback")
    check(BasScene.parse(#"def button b {fontFamily="serif"}"#) == nil &&
          BasScene.parse(#"def button b {bold=1}"#) == nil,
          "font support keeps button properties within the BAS grammar")
    let glyphs = Face.layout(CGSize(width:11.25,height:18))
    let frame = label?.frame(0,width:300,height:100,stage:300)
    let box = frame.flatMap { label?.buttonLayout($0,glyphs:glyphs,stage:CGRect(x:0,y:0,width:300,height:100)) }
    check(Face.layout(.zero).width == 1 && glyphs.width == 12 && box?.rect.width == 52 &&
          box?.rect.height == 38 && box?.destination == 2000,
          "BAS rounded glyph layout and target area share the same padded button box")
    let saved = try? ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"danmaku":{"dmWeight":11,"dmFontWeight":3}}}"#.utf8))
    let out = try? ConfigProfile.inspect(Data(#"{"app":"BiliPai","schemaVersion":1,"sections":{"danmaku":{"dmFontWeight":10}}}"#.utf8))
    check(saved?["dmWeight"] as? Int == 11 && saved?["dmFontWeight"] as? Int == 3 &&
          out != nil && out?["dmFontWeight"] == nil,
          "font weight and cloud threshold are independent backed-up settings")
}
checkDanmakuTypeface()


// VideoInfoSection / BgmInfo / ViewGrpcRepository. No network in these fixtures.
func checkDetailMusic() {
    typealias Music = DetailMusicPolicy
    let account = HistoryScope(primary:41,history:9)
    guard let video = Media(Wire(["bvid":"BV1234567890","aid":12,"cid":34] as [String:Any])),
          let key = Music.Key(video,scope:account,online:true) else {
        check(false,"detail music fixtures")
        return
    }
    var part = video
    part.cid = 35
    guard let second = Music.Key(part,scope:account,online:true),
          let replacement = Music.Key(video,scope:HistoryScope(primary:41,history:9),online:true) else {
        check(false,"detail music part and account")
        return
    }
    var episode = video
    episode.episode = 2
    check(key.fields == ["aid":"12","cid":"34"] && Music.Key(video,scope:account,online:false) == nil &&
          Music.Key(episode,scope:account,online:true) == nil,
          "detail music targets confirmed online UGC parts only")
    let tags = DetailTag.parse([
        Wire(["tag_name":"音乐"]),
        Wire(["tag_type":"bgm","tag_name":"发现主题曲","cover":"//i0.hdslb.com/tag.png",
              "jump_url":"https://music.bilibili.com/h5/music-detail?music_id=71"]),
        Wire(["tag_type":"bgm","tag_name":"发现插曲","jump_url":"bilibili://music?music_id=72"]),
        Wire(["tag_type":"bgm","tag_name":"无效","jump_url":"https://example.com/music-detail?music_id=73"])
    ])
    check(tags.map(\.music) == ["","71","72"] && Music.musicID(in:"https://www.bilibili.com/?music_id=9").isEmpty,
          "detail music reads trusted music-detail URLs and app links without treating arbitrary query values as IDs")
    var model = Music()
    model.playerInfo(Wire(["bgm_info":["music_title":"发现单曲","music_id":"70","actor":"歌手"]]),for:key)
    check(model.songs(for:key,tags:tags).isEmpty,"detail music waits for the multi-track result")
    model.finish([],for:key)
    let one = model.songs(for:key,tags:tags)
    check(one.count == 1 && one.first?.music == "70" && Music.heading(one) == "发现音乐《单曲》 · 歌手",
          "detail music keeps the player song before falling back to tags")
    model.finish([Wire(["music_title":"发现第一首","music_id":"1","actor":"演唱者",
                        "cover_url":" ","cover":"//i0.hdslb.com/cover.png","mv_cover":"//i0.hdslb.com/mv.png"]),
                  Wire(["music_id":"2"]),Wire(["music_title":"发现","music_id":"2"]),Wire(["actor":"无效"])],for:key)
    let songs = model.songs(for:key,tags:tags)
    check(songs.map(\.music) == ["1","2","2"] && Music.heading(songs) == "发现音乐《第一首》等3首音乐" &&
          songs.last?.title == "未知音乐","detail music preserves API order and repeats and omits unusable rows")
    check(songs.first?.cover == "https://i0.hdslb.com/cover.png" && Music.missingCovers(songs) == ["2"],
          "detail music resolves cover_url, cover and mv_cover before requesting each missing cover once")
    check(songs.first?.link?.host == "music.bilibili.com" &&
          songs.first?.link?.query?.contains("music_id=1&cid=34&aid=12&na_close_hide=1&isMulti=1") == true,
          "detail music builds part-specific links when the server omits jump_url")
    check(model.songs(for:second,tags:[]).isEmpty && model.songs(for:replacement,tags:[]).isEmpty,
          "detail music rejects stale part and login responses")
    model.finish(nil,for:second)
    let fallback = model.songs(for:second,tags:tags)
    check(model.failed && fallback.map(\.music) == ["71","72"] &&
          fallback.first?.cover == "https://i0.hdslb.com/tag.png",
          "detail music falls back to the current part's tags after an unavailable endpoint")
    model.retry()
    check(model.loaded == nil && !model.failed && model.songs(for:second,tags:tags).isEmpty,
          "detail music retries never flash old content")
}
checkDetailMusic()


func checkCommandDanmaku() {
    typealias Item = CommandDanmaku
    func parse(_ name:String,_ extra:String,_ content:String = "") -> Item? {
        Item.parse(id:name,name:name,content:content,extra:extra,progress:1000)
    }
    check(parse("PANEL_STATE","{}","hidden") == nil && parse("UPGRADE_STATE","{}","hidden") == nil &&
          parse("UPOWER_STATE","{}","hidden") == nil && parse("unknown",#"{"data":{"msg":"note"}}"#)?.title == "note",
          "command state is never visual and a nested message can become a hint")
    let link = parse("#LINK#",#"{"aid":170001,"title":"linked"}"#,"old")
    check(link?.bvid == CardVideoID("av170001")?.bvid && link?.title == "linked" &&
          parse("#LINK#",#"{"bvid":"https://example.invalid","title":"x"}"#)?.bvid.isEmpty == true,
          "linked commands permit video identifiers only")
    check(link?.active(999) == false && link?.active(1000) == true && link?.active(3999) == true &&
          link?.active(4000) == false && Item.time(.nan) == nil && Item.time(1.001) == 1001,
          "unshifted command time uses a half-open window and rejects invalid clocks")
    let attention = parse("#ATTENTION#",#"{"duration":5500,"type":2,"posX_2":120,"posY_2":-10}"#)
    let box = CGRect(x:10,y:20,width:360,height:180)
    let origin = attention?.placement(in:box,card:CGSize(width:120,height:50))
    check(attention?.duration == 5500 && attention?.attention == 2 && origin == CGPoint(x:238,y:32),
          "attention ratios clamp inside the inset rather than overflowing the viewport")
    guard let vote = parse("VIDEO_VOTE_MSG",#"{"vote_id":45,"options":[{"id":"different","idx":7,"desc":"A"},{"opt_idx":3,"label":"B"}]}"#),
          let grade = parse("GRADE_MSG",#"{"grade_id":"81","count":0,"avg_score":4.8,"options":[{"score":6,"desc":"first"},{"score":6,"desc":"ignored"},4,7]}"#)
    else { check(false,"command ballot fixtures"); return }
    check(vote.options.map(\.id) == [7,3] && vote.duration == 8000 && vote.active(8999) && !vote.active(9000) &&
          parse("#VOTE#",#"{"id":2,"choices":{"3":"ok"},"my_vote":3}"#)?.selection == 3,
          "vote identifiers, alternate payloads, selection and duration follow the command response")
    check(grade.options.map(\.id) == [6,4] && grade.options.first?.label == "first" &&
          grade.stats.count == 0 && grade.stats.average == 4.8 &&
          parse("#GRADE#",#"{"grade_id":1}"#)?.options.map(\.id) == Item.scores,
          "legal grade slots preserve the first real option and missing choices use the upstream defaults")
    check(grade.viewport(video:box,surface:CGSize(width:380,height:220),bottom:60).height == 140 &&
          vote.viewport(video:box,surface:CGSize(width:380,height:220),bottom:60).height == 180,
          "only the overlap above the letterbox is reserved and ordinary polls keep full height")
    guard let option = grade.options.first,let answer = vote.options.first else { check(false,"grade and vote options"); return }
    var state = CommandDanmakuSession()
    var source = BulletWindow.Source(session:UUID(),key:"A",cid:1,offline:false,aid:8)
    state.install([grade,vote],for:source)
    let first = state.begin(grade,option)
    let duplicate = state.begin(grade,option)
    check(first && !duplicate && state.waiting(grade),"submission has a session-bound duplicate guard")
    state.finish(grade,accepted:option)
    let repeatGrade = state.begin(grade,option)
    check(!repeatGrade && state.summary(grade).count == nil && state.selected(grade) == 6,
          "accepted score survives a missing summary and clears stale aggregates")
    let refresh = parse("VIDEO_GRADE_MSG",#"{"grade_id":81,"mid_score":6,"avg_score":7,"count":8}"#)
    let refreshed = state.refresh(grade,from:[refresh].compactMap { $0 })
    check(refreshed && state.summary(grade).count == 8 && state.summary(grade).average == 7,
          "grade refresh matches the submitted ballot")
    _ = state.begin(vote,answer)
    state.finish(vote,accepted:nil)
    let retry = state.begin(vote,answer)
    state.finish(vote,accepted:answer)
    state.close(vote)
    state.install([grade,vote],for:source)
    check(retry && state.active(at:1.2) == [grade] && state.selected(vote) == 7,
          "same-source reload and a backwards seek retain a dismissal and an accepted vote")
    source = BulletWindow.Source(session:UUID(),key:"B",cid:2,offline:false,aid:9)
    state.install([grade,vote],for:source)
    check(state.active(at:1).count == 2 && state.selected(vote) == nil,"a new CID cannot inherit old choices")
    let encoded:[UInt8] = [8,12,34,4,35,85,80,35,42,1,65,48,1]
    for tag:UInt8 in [58,66,74] {
        let payload = Data([26,5,8,232,7,16,3,74,1,255,tag,UInt8(encoded.count)]+encoded)
        let metadata = try? Danmaku.metadata(payload)
        check(metadata?.count == 3 && metadata?.cards.first?.kind == .up &&
              metadata?.cards.first?.title == "A" && metadata?.cards.first?.start == 1,
              "legacy and current command fields coexist with segment counts and a bad optional command")
    }
}
checkCommandDanmaku()


// VideoFrameAnnotationPolicyTest.kt and VideoPostcardModels.kt.
func checkFrameAnnotationPolicy() {
    typealias P = FrameAnnotationPolicy
    check(P.hover(pointer:true,scrubbing:false,x:25,width:100,duration:60) == 15,
          "hover previews the exact cursor time")
    check(P.hover(pointer:false,scrubbing:false,x:25,width:100,duration:60) == nil &&
          P.hover(pointer:true,scrubbing:true,x:25,width:100,duration:60) == nil &&
          P.hover(pointer:true,scrubbing:false,x:25,width:100,duration:0) == nil,"touch and drag cannot enter hover mode")
    check(P.pressureScale(nil) == 1 && P.pressureScale(.nan) == 1 && P.pressureScale(0) == 1,
          "unavailable stylus pressure keeps the nominal width")
    check(P.pressureScale(0.1) < P.pressureScale(0.9) && abs(P.pressureScale(2.5) - 1.55) < 0.001,
          "stylus pressure grows and saturates at the upstream limit")
    guard let edge = P.Sample(x:-20,y:200,width:180,height:100,pressure:nil),
          let point = P.Sample(x:25,y:50,width:100,height:100,pressure:1) else {
        check(false,"frame coordinates resolve in a valid canvas")
        return
    }
    check(edge.x == 0 && edge.y == 1 && point.x == 0.25 && point.y == 0.5 &&
          P.Sample(x:0,y:0,width:0,height:0,pressure:nil) == nil,"frame samples clamp within actual image bounds")
    let mark = P.Stroke(ink:.blue,tip:.medium,points:[edge])
    check(mark.width(shortSide:1000) == 11 && mark.width(shortSide:30) == 2,
          "annotation PNG width uses the original shorter side and minimum width")
    let nearby = P.nearby([(5,"A"),(6,"较远"),(7,"重复"),(9.9,"重复"),(10,"最近"),(16,"超出窗口")],at:10)
    check(nearby == ["最近","重复","较远"],"frame quotes select nearest unique danmaku only")
    check(P.quote(primary:"  第一行\t 字幕 ",secondary:"第二行",nearby:nearby) == "第一行 字幕\n第二行" &&
          P.quote(primary:"相同",secondary:" 相同",nearby:nearby) == "相同","dual subtitles normalize and de-duplicate")
    check(P.quote(primary:nil,secondary:nil,nearby:nearby) == "最近" && P.line("甲乙丙丁",limit:3) == "甲乙…",
          "nearby danmaku fallback and text bound")
}
checkFrameAnnotationPolicy()


do {
    let blocks = FrameOCRPolicy.normalize(["  "," 第一行\r\n  \n 第二行 ","\n","val x = 42","末尾"])
    check(blocks.map(\.id) == [0,1,2] && blocks.first?.text == "第一行\n第二行",
          "frame OCR normalizes line breaks and drops empty results")
    check(FrameOCRPolicy.join(blocks,selected:[2,0]) == "第一行\n第二行\n\n末尾" &&
          FrameOCRPolicy.join(blocks,selected:[]).isEmpty,"frame OCR retains model order")
    check(FrameOCRPolicy.failure("download module").contains("首次准备") &&
          FrameOCRPolicy.failure("unsupported").contains("系统") &&
          FrameOCRPolicy.failure("unknown").contains("未能识别"),"frame OCR provides local failure hints")
}

do {
    typealias Card = FramePostcardPolicy
    check(Card.timestamp(-500) == "00:00" && Card.timestamp(261000) == "04:21" &&
          Card.timestamp(3725000) == "1:02:05","postcard time spans hours")
    check(Card.Template.cinema.quoted(" A \n B") == "「A\nB」" &&
          Card.Template.polaroid.quoted(" ") == "" &&
          Card.Template.atmosphere.quoted(" 原文 ") == "原文","postcard template quotation")
    check(Card.Template.cinema.height(aspect:0.25) == 840 &&
          Card.Template.polaroid.height(aspect:0.4) == 820 &&
          Card.Template.atmosphere.height(aspect:0.6) == 820,"postcard center crop bounds")
    check(Card.note(" 短句 "," 感想 ") == "短句\n\n感想" && Card.note(" ","心情") == "心情",
          "postcard note separates optional mood and quote")
}


// HotDanmakuPolicyTest / DanmakuConfig plus AVKit overlay hit and vote semantics.
func checkHotDanmaku() {
    typealias Hot = HotDanmakuPolicy
    func row(_ id:Int,_ ms:Int,_ likes:Int,_ text:String? = nil) -> Bullet {
        Bullet(start:Double(ms)/1000,text:text ?? "row \(id)",id:String(id),likes:likes)
    }
    let index = Hot.Index([row(4,20001,999),row(3,20000,11),row(1,4999,999),
                           row(2,5000,10),row(5,20000,12),row(6,5000,10)])
    check(index.select(ms:20000).map(\.id) == ["5","3","2","6"],
          "hot danmaku includes both ends of the preceding 15 seconds and excludes future rows")
    let ties = Hot.Index([row(4,0,30),row(3,0,30),row(2,0,40,"same"),
                          row(1,100,50,"same"),row(1,0,50),row(5,0,10)])
    check(ties.select(ms:100).map(\.id) == ["1","3","4","5"] && ties.select(ms:100).first?.text == "same",
          "hot danmaku breaks ties by numeric ID then original order and deduplicates by ID then text")
    check(Hot.Index([row(0,0,100),row(1,0,100," "),row(2,0,9),row(3,-1,100)]).select(ms:0).isEmpty,
          "hot danmaku rejects nonpositive IDs, blank text, low counts and negative starts")
    let first = Hot.Index([row(1,0,10)])
    let replaced = Hot.Index([row(2,30000,20)])
    check(first.select(ms:0).first?.id == "1" && first.select(ms:30000).isEmpty &&
          replaced.select(ms:30000).first?.id == "2" && replaced.select(ms:0).isEmpty,
          "hot danmaku seeks and same-size replacements use the current index")
    let ranked = [row(1,0,50),row(2,0,40),row(3,0,30),row(4,0,20)]
    func fit(_ width:Double) -> Hot.Layout {
        Hot.fit(ranked,available:width) { item in
            Hot.Width(label:item.id == "1" ? 100 : 18,count:20)
        }
    }
    check(fit(316).entries.map(\.row.id) == ["2","3","4"] && fit(315).entries.count == 2 &&
          fit(212).entries.count == 2 && fit(211).entries.count == 1 &&
          fit(100).entries.count == 1 && fit(99).entries.isEmpty,
          "hot danmaku fits up to three shortest complete entries including equal edge gaps")
    check(fit(100).hides(row(8,1,1,"row 2")) && fit(100).hides(row(2,5,12,"changed")) &&
          !fit(100).hides(row(3,7,22)),"hot danmaku suppresses exactly presented IDs and text")
    check(Hot.slot(enabled:true,height:200,lineHeight:17) == 30 &&
          Hot.slot(enabled:true,height:20,lineHeight:40) == 20 &&
          Hot.slot(enabled:false,height:200,lineHeight:40) == 0,
          "hot slot is bounded and independent of current banner membership")
    var merged = row(5,123,20)
    merged.originalLikes = 5
    merged.duplicateCount = 2
    check(Hot.increment(Int.max) == Int.max && Hot.count(merged,vote:.init(count:6,liked:true)) == 21 &&
          Hot.count(ranked[0],vote:.init(count:54,liked:false)) == 54,
          "hot danmaku distinguishes confirmed per-ID counts from merged totals")
    let map = BulletHitMap(),revision = UUID(),size = CGSize(width:320,height:200)
    let point = CGPoint(x:35,y:12)
    guard let owner = map.replaceWindow(visibleItemCount:4) else {
        check(false,"hot map window fixture")
        return
    }
    let hit = Hot.Hit(rect:CGRect(x:24,y:0,width:22,height:30),row:ranked[0],action:.like)
    map.publishHot([hit],at:1,revision:revision,size:size,owner:owner,issued:10)
    guard let press = map.captureHot(point,at:1,revision:revision,size:size) else {
        check(false,"hot button touch-down")
        return
    }
    check(map.confirmHot(press,point,at:1,revision:revision,size:size) &&
          !map.confirmHot(press,point,at:2,revision:revision,size:size) &&
          !map.confirmHot(press,point,at:1,revision:UUID(),size:size),
          "hot controls reject stale time or replacement timeline")
    let other = Hot.Hit(rect:hit.rect,row:ranked[1],action:.repeatText)
    map.publishHot([other],at:1,revision:revision,size:size,owner:owner,issued:12)
    map.publishHot([hit],at:1,revision:revision,size:size,owner:owner,issued:11)
    check(!map.confirmHot(press,point,at:1,revision:revision,size:size),
          "a late canvas callback cannot retarget a pending hot like into a send")
    map.clear(owner:owner)
    check(map.captureHot(point,at:1,revision:revision,size:size) == nil,
          "leaving the host clears hot controls")
}
checkHotDanmaku()

do {
    let plain = VideoHDRPolicy(hdr:false,controls:true,bullets:true)
    let disabled = VideoHDRPolicy(hdr:true,controls:true,bullets:true,soften:false)
    check(!plain.constrained && plain.brightness == 1 && plain == disabled,"HDR unchanged for SDR and disabled presentation")
    let full = VideoHDRPolicy(hdr:true,controls:true,bullets:true)
    let bars = VideoHDRPolicy(hdr:true,controls:true,bullets:false)
    let text = VideoHDRPolicy(hdr:true,controls:false,bullets:true)
    let clean = VideoHDRPolicy(hdr:true,controls:false,bullets:false)
    check(full.brightness == 0.78 && full.headroom == 1.6 && bars.headroom == 1.8 && bars.brightness == 1,
          "HDR with controls only dims visible danmaku")
    check(text.headroom == 2.5 && text.brightness == 0.78 && clean == plain,"HDR releases headroom in cinema mode")
}


// UpPreviewSheetPolicyTest, PortraitCommentPresentationPolicyTest and
// PortraitVideoPager's seed selection and committed-page handoff.
func checkUPPreview() {
    typealias P = UPPreviewPolicy
    check(P.count("-1") == nil && P.count("") == nil && P.count("0") == 0,"UP preview unknown count remains distinct from zero")
    check(!P.dismiss(offset:0,velocity:2000) && !P.dismiss(offset:95.5,velocity:1199) &&
          P.dismiss(offset:96,velocity:0) && P.dismiss(offset:1,velocity:1200),"UP preview pull and downward fling thresholds")
    let shown = PortraitCommentPolicy(width:1080,height:2000,aspect:0.5,drag:0,author:true)
    check(shown.height == 1280 && abs(shown.scale - 0.3312) < 0.001,"UP preview uses the remaining upper band")
    let half = PortraitCommentPolicy(width:1080,height:2000,aspect:0.5,drag:640,author:true)
    check(half.progress == 0.5 && abs(half.scale - 0.6656) < 0.001,"UP preview follows drag without changing comments")
    let comments = PortraitCommentPolicy(width:1080,height:2000,aspect:0.5,drag:0)
    check(comments.height == 1200 && abs(comments.scale - 0.58) < 0.001,"portrait comments retain their existing scale")
    check(P.relative(1,now:86401) == "昨天" && P.relative(1,now:86400 * 30 + 1) == "1 个月前","UP preview relative milestones")
    guard let author = Media.author(105,"作者"),
          let current = Media(Wire(["bvid":"BV1xx411c7mD","mid":105])),
          let other = Media(Wire(["bvid":"BV17x411w7KC","mid":105])) else {
        check(false,"UP preview media construction")
        return
    }
    var stranger = other
    stranger.mid = 99
    let selected = P.videos([stranger,current,other,other],author:author,excluding:current.bv)
    check(selected.count == 1 && selected.first?.key == other.key,"UP preview only seeds unique other uploads from this creator")
    var deck = PortraitDeck()
    deck.append([current])
    check(deck.selectUpload(stranger,from:current.key,owner:author.mid) == nil,"wrong owner cannot navigate")
    check(deck.selectUpload(other,from:current.key,owner:author.mid) == other.key,"UP preview inserts selected upload")
    deck.append([current,other])
    check(deck.rows.count == 2 && deck.selectUpload(other,from:current.key,owner:author.mid) == other.key,
          "UP preview and recommendation pages share a single slot")
}
checkUPPreview()



func checkVideoCommentPolicy() {
    typealias P = VideoCommentPolicy
    check(!P.backToTop(index:0,offset:199,scale:3) && P.backToTop(index:0,offset:200,scale:3) &&
          P.backToTop(index:1,offset:0,scale:2) && !P.backToTop(index:0,offset:.nan,scale:2),
          "comment back-to-top follows the first visible item and 600 physical pixels")
    check(P.count(authoritative:0,detail:77,sameSubject:true) == 0 &&
          P.count(authoritative:41,detail:8,sameSubject:false) == 8 &&
          P.count(authoritative:13,detail:nil,sameSubject:false) == nil &&
          P.count(authoritative:nil,detail:-3,sameSubject:true) == 0,
          "server zero is meaningful and a stale comment subject cannot publish counts")
    let totals = Wire(["page":["count":20,"acount":54],"cursor":["all_count":112],"root":["rcount":130]])
    check(P.total(totals,thread:false) == 112 && P.total(totals,thread:true) == 130 &&
          P.total(Wire(["page":["count":0]]),thread:false) == 0 && P.total(Wire(),thread:false) == nil,
          "main-list and thread totals follow the upstream field precedence")
    check(P.moreChildren(page:2,size:20,received:0,loaded:20,total:64,ended:true) &&
          !P.moreChildren(page:4,size:20,received:0,loaded:20,total:64,ended:false) &&
          !P.moreChildren(page:2,size:20,received:8,loaded:28,total:28,ended:false),
          "sparse sub-reply pages continue within the declared floor and end at the boundary")
    func reply(_ id:String,_ text:String) -> Remark {
        Remark(Wire(["rpid_str":id,"content":["message":text]] as [String:Any]))!
    }
    let scope = HistoryScope(primary:44)
    let floor = P.Floor(subject:Subject(id:"91",type:1),root:"62",scope:scope)
    var sent = P.Sent()
    sent.include(reply("2","earlier"),for:floor)
    sent.include(reply("3","later"),for:floor)
    sent.include(reply("2","updated"),for:floor)
    let first = sent.rows(for:floor,after:[reply("1","remote")])
    check(first.map(\.id) == ["1","2","3"] && first[1].text == "updated",
          "accepted thread sends append once in send order, replacement preserves the slot")
    let second = sent.rows(for:floor,after:[reply("2","server"),reply("4","remote")])
    check(second.map(\.id) == ["2","4","3"] && second[0].text == "server",
          "remote ordering wins while unacknowledged thread sends remain at the end")
    sent.acknowledge(["2"],for:floor)
    let other = P.Floor(subject:floor.subject,root:floor.root,scope:HistoryScope(primary:44))
    check(sent.rows(for:other,after:[]).isEmpty && sent.rows(for:floor,after:[]).map(\.id) == ["3"],
          "a new login session cannot borrow a local thread tail")
    sent.retain(nil)
    check(!sent.pending(floor),"leaving a thread releases pending replies")
}
checkVideoCommentPolicy()


// VideoPostcardModels.buildPostcardNoteBlocks and the private editor handoff.
func checkFrameNoteHandoff() {
    typealias Policy = FrameNotePolicy
    let scope = HistoryScope(primary:17)
    let captureID = UUID()
    guard let draft = Policy.Draft(id:captureID,scope:scope,aid:44,cid:11,positionMS:61099,
        parts:[10,11,12],quote:" 台词 \r\n  第二行  ",mood:" 心情\t 短注 "),
        let ocr = Policy.Draft(id:captureID,scope:scope,aid:44,cid:11,positionMS:-3,
            parts:[],quote:" OCR 摘录 ",mood:""),
        let moment = Policy.Draft(id:captureID,scope:scope,aid:44,cid:11,positionMS:7000,
            parts:[10,11],quote:"",mood:" ") else {
        check(false,"private capture draft fixtures")
        return
    }
    check(draft.stamp == VideoNoteStamp(seconds:61,cid:11,index:1,cidCount:3,label:"01:01") &&
          draft.blocks == [.stamp(draft.stamp),.quote(.init(text:"台词\n第二行")),.text(.init(text:"心情 短注"))],
          "postcard handoff keeps original time, zero-based part, quote and mood in separate blocks")
    check(ocr.stamp.seconds == 0 && ocr.stamp.index == 0 && ocr.stamp.cidCount == 1 &&
          ocr.blocks == [.stamp(ocr.stamp),.quote(.init(text:"OCR 摘录"))] &&
          moment.blocks == [.stamp(moment.stamp)],"OCR has no mood and a bare screenshot can preserve a timestamp")
    let long = Policy.clean(String(repeating:"😀",count:95))
    check(long.hasSuffix("…") && long.utf16.count <= 160 && !long.contains("�"),
          "postcard quotes respect the Kotlin limit without broken surrogate pairs")
    check(Policy.Key(scope:HistoryScope(),aid:44) == nil && Policy.Key(scope:scope,aid:0) == nil &&
          Policy.Key(scope:HistoryScope(primary:17),aid:44) != draft.key,
          "cloud drafts require a signed-in owner, AV and original login session")
    let saved = VideoNoteDocument(title:"旧笔记",blocks:[.text(.init(text:"原有正文"))])
    let open = VideoNoteDocument(title:"正在编辑",blocks:[.text(.init(text:"未保存内容"))])
    let merged = draft.appending(to:open,saved:saved,title:"默认标题")
    check(merged.title == open.title && merged.blocks == open.blocks + draft.blocks,
          "private capture appends after the unsaved editor instead of overwriting it")
    let encoded = VideoNoteCodec.encode(merged)
    let payload = VideoNotePayload(aid:44,noteID:"21",title:merged.title,summary:encoded.summary,
        content:encoded.content,tags:encoded.tags,contentLength:encoded.contentLength,publish:false)
    let fields = Dictionary(uniqueKeysWithValues:payload.fields(csrf:"fixture"))
    check(fields["publish"] == "0" && fields["note_id"] == "21" &&
          VideoNoteCodec.decode(title:merged.title,content:encoded.content) == merged,
          "manual save stays private and the timestamp and quotation round-trip")
    do {
        let a = try Policy.Baseline.archive(Wire(["noteIds":["21"]]))
        let b = try Policy.Baseline.archive(Wire(["data":["note_ids":["21"]]]))
        let blank = try Policy.Baseline.archive(Wire(["noteIds":[String]()]))
        check(a == "21" && b == "21" && blank == nil,
              "private note lookup reads both unwrapped and enveloped archive responses")
        let raw = #"[{"insert":"正文","attributes":{"color":"red"}}]"#
        let baseline = try Policy.Baseline.read(Wire(["title":"已有标题","content":raw]),id:"21",aid:44)
        guard let previous = baseline.saved else { check(false,"read private note fixture");return }
        let update = draft.appending(to:previous,saved:previous,title:"标题")
        let result = try baseline.encode(update)
        let wire = try Wire(data:Data(result.content.utf8))
        check(wire.list.first?["attributes"]["color"].text == "red" && update.title == previous.title,
              "appending a timestamp preserves existing rich text attributes")
        let unknown = Wire(["content":#"[{"insert":{"image":"unsupported"}}]"#])
        check((try? Policy.Baseline.read(unknown,id:"21",aid:44)) == nil,
              "an unknown note embed cannot silently become a blank document")
        var edits = Policy.Sessions()
        let first = UUID(),other = UUID()
        let obtained = edits.acquire(draft.key,owner:first)
        let concurrent = edits.acquire(ocr.key,owner:other)
        check(obtained && !concurrent,"one editor controls each account and AV across capture sources")
        edits.finish(draft.key,owner:first,draft:.init(baseline:baseline,editor:update,last:draft,fromSummary:false))
        edits.finish(draft.key,owner:other,draft:nil)
        check(edits.draft(draft.key)?.editor == update && edits.draft(draft.key)?.last == draft,
              "a stale editor cannot erase a retained private draft")
        edits.invalidate(scope)
        check(edits.draft(draft.key) == nil,"retired sessions cannot resume a private note")
    } catch { check(false,"private capture note parsing") }
}
checkFrameNoteHandoff()

do {
    func expired(_ status:Int,_ first:String?,_ second:String? = nil,at now:Int64 = 100_000) -> Bool {
        func route(_ query:String?) -> URL? { query.flatMap { URL(string:"https://example.org/play?" + $0) } }
        return SourceRecovery.expired(status:status,video:route(first),audio:route(second),nowMS:now)
    }
    check(expired(403,"foo=1&deadline=100") && !expired(403,"deadline=100",at:99_999),
          "signed media expires exactly at its deadline, not at the cache margin")
    check(expired(403,"deadline=101","deadline=99") && expired(403,nil,"deadline=1"),
          "audio or video expiry refreshes the selected playback pair")
    check(!expired(403,"deadline=0&deadline=-1&deadline=x","deadline=9223372036854776") &&
          expired(403,"deadline=bad&deadline=10") && !expired(403,"deadline=101&deadline=10"),
          "ignore invalid or overflowing deadlines, then take the first valid field per URL")
    check(!expired(401,"deadline=1") && !expired(404,"deadline=1") &&
          !expired(403,"xdeadline=1&Deadline=1"),"only a matching 403 can fast refresh")
    var chain = SourceRecovery()
    check(chain.renewExpired() && !chain.renewExpired() &&
          chain.next(.network,quality:80,choices:[64,80],audioOnly:false) == .lower(64),
          "a refreshed URL cannot loop on repeated expiry")
    var regular = SourceRecovery()
    check(regular.next(.network,quality:80,choices:[64],audioOnly:false) == .refresh &&
          !regular.renewExpired(),"ordinary and expiry recovery share the refresh allowance")
}


// SsdpCastClientTest and LocalProxyServerPolicyTest (BiliPai 700).
func checkTVReceiver876() {
    typealias Monitor = PlayerDLNAMonitorPolicy
    var tv = Monitor()
    check(tv.observe("STOPPED",hasPosition:true,nowMS:0) == .live("STOPPED"),"TV prepared before Play")
    check(tv.observe("STOPPED",hasPosition:true,nowMS:1000) == .live("STOPPED"),"TV still prepared")
    check(tv.observe(" playing\n",hasPosition:true,nowMS:2000) == .live("PLAYING"),"TV normalized first Play")
    check(tv.observe("STOPPED",hasPosition:true,nowMS:3000) == .live("STOPPED"),"TV transient stop")
    check(tv.observe("PAUSED_PLAYBACK",hasPosition:true,nowMS:4000) == .live("PAUSED_PLAYBACK"),"TV interrupted stop streak")
    check(tv.observe("STOPPED",hasPosition:true,nowMS:5000) == .live("STOPPED"),"TV first post-pause stop")
    check(tv.observe("STOPPED",hasPosition:true,nowMS:6000) == .finished,"TV confirmed end")
    var lost = Monitor()
    check(lost.observe(nil,hasPosition:false,nowMS:0) == .missing,"TV missing both probes")
    check(lost.observe(nil,hasPosition:true,nowMS:25000) == .live(""),"TV position response resets timeout")
    check(lost.observe(" \t",hasPosition:false,nowMS:31000) == .missing,"TV starts fresh timeout")
    check(lost.observe(nil,hasPosition:false,nowMS:60999) == .missing,"TV timeout excludes 29999 ms")
    check(lost.observe(nil,hasPosition:false,nowMS:61000) == .timeout,"TV timeout includes 30000 ms")
    var idle = Monitor()
    check(idle.observe("NO_MEDIA_PRESENT",hasPosition:false,nowMS:0) == .live("NO_MEDIA_PRESENT"),"TV tolerates transient empty slot")
    check(idle.observe("NO_MEDIA_PRESENT",hasPosition:false,nowMS:1000) == .finished,"TV empty slot confirmed")
    var paused = Monitor()
    _ = paused.observe("PAUSED_PLAYBACK",hasPosition:false,nowMS:0)
    _ = paused.observe("STOPPED",hasPosition:false,nowMS:1000)
    _ = paused.observe(nil,hasPosition:false,nowMS:2000)
    check(paused.observe("STOPPED",hasPosition:false,nowMS:3000) == .finished,"TV missing poll does not erase a stop sample")

    typealias Relay = PlayerCastRelayPolicy
    let host = "192.168.1.2",peer = "192.168.1.3"
    let video:[String:Any] = ["id":80,"base_url":"https://x.bilivideo.com/v.m4s?deadline=1","codecs":"avc1.640028"]
    let audio:[String:Any] = ["id":30280,"base_url":"https://x.bilivideo.com/a.m4s?deadline=2","codecs":"mp4a.40.2"]
    let payload:[String:Any] = ["timelength":22000,"dash":["video":[video],"audio":[audio]]]
    guard let pair = try? PlayerCastRoutePolicy.dash(response:Wire(payload),quality:80),
          let current = Relay(local:host,receiver:peer,port:8855,source:.dash(pair)),
          let pending = Relay(local:host,receiver:peer,port:8855,source:.dash(pair)) else {
        check(false,"TV pending DASH fixtures")
        return
    }
    func packet(_ path:String) -> Data {
        Data("GET \(path) HTTP/1.1\r\nHost: \(host):8855\r\n\r\n".utf8)
    }
    func denied(_ path:String,by relay:Relay) -> Bool {
        guard case .local(let response) = relay.resolve(packet(path),peer:peer) else { return false }
        return String(decoding:response,as:UTF8.self).hasPrefix("HTTP/1.1 404")
    }
    let key = pending.mediaURL.deletingPathExtension().lastPathComponent
    check(key.utf8.count == 32 && key.allSatisfy { $0.isHexDigit },"TV listener uses full 16-byte token")
    check(denied(current.mediaURL.path,by:pending) && denied(pending.mediaURL.path,by:current),"TV prepared and active manifests are isolated")
    check(denied("/stream/video.m4s",by:pending) && denied("/stream/\(key)/movie.mp4",by:pending),
          "TV rejects missing token and unregistered resource")
    for (track,url) in [("video",pair.video.url),("audio",pair.audio.url)] {
        let path = "/stream/\(key)/\(track).m4s"
        check(denied(path,by:current) && denied(path+"?url=https://example.org",by:pending),
              "TV track cannot cross sessions or take URL arguments")
        guard case .upstream(let request,_) = pending.resolve(packet(path),peer:peer) else {
            check(false,"TV dual track available while prepared")
            return
        }
        check(request.url == url,"TV prepared track bound to exact authorized URL")
    }
}
checkTVReceiver876()


func checkReplyThreadPolicy() {
    typealias Tree = ReplyThreadPolicy
    let links = [Tree.Link(id:"4",parent:"3"),.init(id:"2",parent:"1"),
                 .init(id:"6",parent:"1"),.init(id:"3",parent:"2"),.init(id:"5",parent:"2")]
    let tree = Tree.build(links,root:"1",threaded:true,collapsed:[])
    let flat = Tree.build(links,root:"1",threaded:false,collapsed:["2"])
    check(flat.map(\.id) == links.map(\.id) && flat.allSatisfy { $0.depth == 0 },
          "classic mode keeps the original page order without folding")
    check(tree.map(\.id) == ["2","3","4","5","6"] && tree.map(\.depth) == [1,2,3,2,1] &&
          tree.map(\.descendants) == [3,1,0,0,0],
          "threaded replies resolve an out-of-order parent and preserve sibling order")
    let narrow = Tree.build(links,root:"1",threaded:true,collapsed:["2","3"])
    let expanded = Tree.build(links,root:"1",threaded:true,collapsed:["3"])
    check(narrow.map(\.id) == ["2","6"] && expanded.map(\.id) == ["2","3","5","6"],
          "an outer branch can be reopened without losing a nested fold")
    let deep = tree.first { $0.id == "4" }
    check(deep?.parent == 3 && deep?.continues(0) == true && deep?.continues(1) == true &&
          deep?.continues(30) == false,"deep rails preserve actual parent source and avoid unsafe shifts")
    let detached = Tree.build([.init(id:"8",parent:"7"),.init(id:"9",parent:"9"),
                               .init(id:"10",parent:"11"),.init(id:"11",parent:"10"),.init(id:"8",parent:"1")],
                              root:"1",threaded:true,collapsed:[])
    check(detached.map(\.id) == ["8","9","10","11"] && detached.first?.detached == true &&
          detached.first?.parent == nil,"hidden, cyclic and self parents stay detached and usable")
    let chain = (1...1800).map { Tree.Link(id:String($0),parent:String($0-1)) }
    let long = Tree.build(chain,root:"0",threaded:true,collapsed:[])
    check(long.last?.depth == 1800 && long.first?.descendants == 1799,
          "building a deep thread never relies on recursive calls")
    check([519.0,520,680,840].map { Tree.depthLimit($0) } == [2,3,4,5] &&
          Tree.alreadyMentions(" 回复 @甲 ：你好",name:"甲") &&
          Tree.alreadyMentions("回覆@甲:你好",name:"甲") && !Tree.alreadyMentions("回复 @甲乙:你好",name:"甲"),
          "pane thresholds and reply prefixes match the threaded row contract")
    let exit = Tree.phase(1,index:2,tree:true,exiting:true,blur:true,scale:2)
    let enter = Tree.phase(1,index:0,tree:false,exiting:false,blur:false,scale:3)
    let still = Tree.phase(0,index:0,tree:true,exiting:false,blur:true,scale:3)
    check(exit.x == -4 && exit.y == 0 && exit.blur == 7.5 && abs(exit.opacity-0.76)<0.00001 &&
          enter.x == 7 && enter.y == 2.5 && enter.blur == 0 && still.blur == 0 && still.opacity == 1,
          "only reply rows use the two-stage focus effect; a low blur budget preserves translation")
    let item = Remark(Wire(["rpid_str":"77","parent_str":"55","parent":33] as [String:Any]))
    check(item?.threadParent == "55","preserve the server's full parent identifier")
    check([0,9,10,120].allSatisfy { VideoCommentPolicy.count(authoritative:$0,detail:9,sameSubject:true) == $0 } &&
          VideoCommentPolicy.count(authoritative:120,detail:nil,sameSubject:false) == nil,
          "updated comment totals do not leak across subjects or turn an unknown value into zero")
}
checkReplyThreadPolicy()


func checkPortraitPagerLockAndLoading() {
    typealias Lock = PortraitPagerLockPolicy
    let owner = Lock.Owner(bv:"BV1",cid:42)
    check(owner != nil && Lock.Owner(bv:"BV1",cid:0) == nil && Lock.Owner(bv:"",cid:42) == nil,
          "portrait lock only targets a resolved video part")
    check(Lock.retained(owner,current:nil,inPip:false) == owner && !Lock.locked(owner,current:nil,inPip:false),
          "temporary missing page retains ownership without blocking an unknown surface")
    check(Lock.retained(owner,current:owner,inPip:false) == owner && Lock.locked(owner,current:owner,inPip:false),
          "same part remains locked after pager reconstruction")
    check(Lock.retained(owner,current:Lock.Owner(bv:"BV1",cid:43),inPip:false) == nil,
          "advancing to a different part clears a portrait lock")
    check(Lock.retained(owner,current:Lock.Owner(bv:"BV2",cid:42),inPip:false) == nil,
          "a different video does not inherit the lock")
    check(Lock.retained(owner,current:owner,inPip:true) == nil && !Lock.locked(owner,current:owner,inPip:true),
          "picture in picture cancels even a matching lock")
    check(!Lock.locked(nil,current:nil,inPip:false) && Lock.retained(nil,current:owner,inPip:false) == nil,
          "an empty lock and an empty page do not lock the pager")
    check(Lock.userScroll(blocked:false,manipulating:false,scrubbing:false,locked:false)
          && !Lock.userScroll(blocked:false,manipulating:false,scrubbing:false,locked:true),
          "portrait screen lock prevents manual paging")
    check(!Lock.userScroll(blocked:true,manipulating:false,scrubbing:false,locked:false)
          && !Lock.userScroll(blocked:false,manipulating:true,scrubbing:false,locked:false)
          && !Lock.userScroll(blocked:false,manipulating:false,scrubbing:true,locked:false),
          "unlocking never overrides an overlay, gesture or seek")
    typealias Speed = PlaybackNetworkSpeedPolicy
    func sample(_ bytes:Int64,_ time:Double,_ count:Int = 1,_ start:Double = 7,_ bitrate:Double = 8192) -> Speed.Sample {
        Speed.Sample(eventCount:count,started:Date(timeIntervalSince1970:start),
                     bytes:bytes,time:time,observedBitrate:bitrate)
    }
    let base = sample(5000,1)
    check(Speed.reading(base,after:nil) == Speed.Reading(bytesPerSecond:1024,estimated:true),
          "first network reading explicitly estimates throughput from observed bits")
    check(Speed.reading(sample(6024,1.5),after:base) == Speed.Reading(bytesPerSecond:2048,estimated:false),
          "continuous bytes divided by monotonic seconds override the estimate")
    check(Speed.reading(sample(5000,2),after:base) == nil && Speed.reading(sample(100,2),after:base) == nil,
          "stalls and counter resets cannot reuse a stale bitrate")
    check(Speed.reading(sample(6000,2,2),after:base) == nil && Speed.reading(sample(6000,2,1,8),after:base) == nil,
          "new log events cannot leak byte deltas from the previous session")
    check(Speed.reading(sample(6000,1),after:base) == nil && Speed.reading(sample(6000,10),after:base) == nil,
          "reject nonadvancing clocks or discontinuous readings after suspension")
    check(Speed.reading(sample(-1,1,1,7,.infinity),after:nil) == nil
          && Speed.reading(sample(-1,1,1,7,.nan),after:nil) == nil,
          "invalid bitrate never enters an integer conversion")
    check(Speed.format(1536) == "1.5 KB/s" && Speed.format(10240) == "10 KB/s"
          && Speed.format(1572864) == "1.5 MB/s" && Speed.format(0) == nil,
          "playback throughput uses the upstream KB and MB thresholds")
    check(Speed.loadingText(" 加载中… ",bytesPerSecond:nil) == "加载中… 0.00 KB/s"
          && Speed.loadingText("缓冲中",bytesPerSecond:1024,estimated:true) == "缓冲中... 约 1.0 KB/s"
          && Speed.loadingText("加载中...",bytesPerSecond:1024) == "加载中... 1.0 KB/s",
          "one ellipsis, explicit estimate and no-data fallback")
}
checkPortraitPagerLockAndLoading()

do {
    typealias Exit = PlaybackExitBehavior
    check(Exit.shouldPauseOnBackground(buffering:false,keep:false,active:true),
          "disabled background audio pauses a running listener too")
    check(Exit.shouldPauseOnBackground(buffering:true,keep:false,active:false) &&
          !Exit.shouldPauseOnBackground(buffering:false,keep:false,active:false),
          "queued loading is stopped without changing a manually idle player")
    check(!Exit.shouldPauseOnBackground(buffering:true,keep:true,active:true) &&
          !Exit.shouldPauseOnBackground(buffering:false,keep:Exit.stop.keepAudio(pictureActive:false,pictureRequested:true),active:true),
          "background audio and ongoing manual PiP transitions retain playback")
}


// FullscreenPlayerOverlayPolicyTest: the mini output bridges the request
// only when an iPhone scene is actually expected to rotate.
func checkMiniRotation880() {
    typealias P = MiniFullscreenRotationPolicy
    let phone = CGSize(width:411,height:890)
    let large = CGSize(width:600,height:1024)
    let wide = CGSize(width:890,height:411)
    let auto = PhoneExpansion.request(0,phone:true,portraitAction:false)
    check(P.timeoutMS == 450,"mini expansion reaches the fallback after 450 ms")
    check(P.shouldWait(expanding:true,request:auto,portrait:true,window:phone,screen:phone),"mini expansion waits for phone landscape")
    check(!P.shouldWait(expanding:false,request:auto,portrait:true,window:phone,screen:phone),"mini detail or native surface skips wait")
    check(!P.shouldWait(expanding:true,request:auto,portrait:false,window:wide,screen:wide),"mini landscape is ready")
    check(!P.shouldWait(expanding:true,request:auto,portrait:true,window:wide,screen:phone),"mini wide layout is ready before orientation callback")
    check(!P.shouldWait(expanding:true,request:auto,portrait:true,window:large,screen:large),"mini large scene skips orientation wait at 600 points")
    check(!P.shouldWait(expanding:true,request:auto,portrait:true,window:phone,screen:large),"mini tablet split window skips wait")
    check(!P.shouldWait(expanding:true,request:auto,portrait:true,window:CGSize(width:320,height:800),screen:phone),"mini smaller scene skips wait")
    check(!P.shouldWait(expanding:true,request:auto,portrait:true,window:phone,screen:phone,timedOut:true),"mini timed-out request cannot block handoff")
    for request in [PhoneExpansion.request(1,phone:true,portraitAction:false),
                    PhoneExpansion.request(2,phone:true,portraitAction:false),
                    PhoneExpansion.request(3,phone:false,portraitAction:false)] {
        check(!P.shouldWait(expanding:true,request:request,portrait:true,window:phone,screen:phone),
              "mini unchanged, portrait or iPad window never awaits rotation")
    }
}
checkMiniRotation880()


func checkVideoSummaryPolicy() {
    typealias Summary = VideoSummaryPolicy
    func status(_ code:Int,_ stid:String = "") -> Summary.State {
        Summary.response(Wire(["code":code,"stid":stid] as [String:Any]))
    }
    check(status(1," 0 ") == .queued && status(1," ") == .noSpeech && status(1,"9") == .empty,
          "summary distinguishes server queue, missing speech and no content")
    check(status(-1) == .unsupported && status(0) == .empty && status(7) == .empty,
          "unsupported or missing summary does not poll")
    let part:[String:Any] = ["timestamp":88,"content":" 重点 "]
    let group:[String:Any] = ["timestamp":-1,"title":" 第一章 ","part_outline":[part]]
    let model:[String:Any] = ["summary":"  ","outline":[group]]
    let data = Wire(["code":0,"model_result":model] as [String:Any])
    let outline = VideoNoteOutline(seconds:0,title:"第一章",parts:[VideoNoteOutlinePart(seconds:88,content:"重点")])
    check(Summary.response(data) == .available(.init(summary:"",outline:[outline])),
          "a summary can be outline-only and keeps chapter and child seconds")
    check(Summary.response(Wire(["model_result":["summary":" 正文 "]])) == .available(.init(summary:"正文",outline:[])),
          "summary text works without an outline")
    check(Summary.failure(Failure("login",-101)) == .unauthorized &&
          Summary.failure(Failure("verification",-412)) == .apiError &&
          Summary.failure(Failure("business",429)) == .apiError,
          "business errors must not be classified as HTTP throttling")
    check([408,412,425,429,500,503,599].allSatisfy { Summary.failure(Summary.HTTPFailure(status:$0)) == .retryable },
          "summary retries transient HTTP statuses")
    check([400,403,404,600].allSatisfy { Summary.failure(Summary.HTTPFailure(status:$0)) == .failure },
          "other HTTP failures never poll")
    check(Summary.failure(URLError(.timedOut)) == .retryable &&
          Summary.failure(URLError(.cancelled)) == nil && Summary.failure(CancellationError()) == nil,
          "cancellation is not a request failure")
    var retries = Summary.Retry()
    let queued = (0..<7).compactMap { _ in retries.schedule(.queued,background:false) }
    check(queued == [3,8,15,30,60,120] && retries.queued == 6,"finite summary queue schedule")
    let failures = (0..<3).compactMap { _ in retries.schedule(.retryable,background:false) }
    check(failures == [3,8] && retries.requests == 2,"request retry budget is separate from the queue")
    var background = Summary.Retry()
    check((0..<4).compactMap { _ in background.schedule(.queued,background:true) } == [15,15,15,30],
          "summary requests back off in background")
    check(background.schedule(.unauthorized,background:false) == nil &&
          background.schedule(.empty,background:false) == nil && background.schedule(.apiError,background:false) == nil,
          "terminal summary statuses do not schedule retries")
    check(Summary.prompt(.queued,next:8)?.action == nil && Summary.prompt(.queued,next:nil)?.action == "重新获取" &&
          Summary.prompt(.retryable,next:nil)?.action == "重试" && Summary.prompt(.noSpeech,next:nil)?.action == nil,
          "manual refresh only after the automatic retry or queue budget ends")
    check(Summary.timestamp(-3) == "00:00" && Summary.timestamp(1) == "00:01" &&
          Summary.timestamp(88) == "01:28" && Summary.timestamp(3661) == "61:01",
          "AI timestamps use zero-padded total minutes and seconds")
    check(Summary.target(88,duration:100) == 88 && Summary.target(-1,duration:100) == nil &&
          Summary.target(100,duration:100) == nil && Summary.target(1,duration:.nan) == nil,
          "summary seeks are in seconds within the current media")
    let stamp = Summary.Part(22,in:[11,22,33])
    check(stamp.index == 1 && stamp.count == 3 && Summary.Part(22,in:[]).count == 1,
          "AI note stamps retain zero-based page index and page count")
    let scope = HistoryScope(primary:7), seat = UUID()
    let row:[String:Any] = ["bvid":"BV1xx411c7mD","cid":22,"aid":21]
    guard var media = Media(Wire(row)),let visit = Summary.Visit(media,scope:scope,seat:seat) else {
        check(false,"summary visit should accept a resolved ordinary video")
        return
    }
    check(visit.fields["up_mid"] == nil && visit.fields["cid"] == "22" &&
          visit.owns(media,seat:seat,scope:scope,loggedIn:7),"summary omits an unavailable author ID")
    check(!visit.owns(media,seat:UUID(),scope:scope,loggedIn:7) &&
          !visit.owns(media,seat:seat,scope:HistoryScope(primary:7),loggedIn:7),
          "opening the same video again or logging in again invalidates old requests")
    media.mid = 12
    media.cid = 23
    check(!visit.owns(media,seat:seat,scope:scope,loggedIn:7) &&
          Summary.Visit(media,scope:scope,seat:seat)?.fields["up_mid"] == "12",
          "a new part rejects stale taps and includes its known author")
    media.episode = 9
    check(Summary.Visit(media,scope:scope,seat:seat) == nil,"episodes never use the ordinary video summary endpoint")
}
checkVideoSummaryPolicy()


func checkVideoCommentActions() {
    typealias Policy = CommentTranslationPolicy
    typealias Mention = CommentMentionPolicy
    check(Policy.offer(hint:2,message:"中文") && Policy.offer(hint:1,message:"Cool") &&
          Policy.offer(hint:3,message:"回复 中文名字：Nice video!") &&
          !Policy.offer(hint:0,message:"view没货啊") && !Policy.offer(hint:1,message:"谢谢 UP 主"),
          "positive server hint and foreign prose survive language-detection misses")
    check(["こんにちは","বাংলা","Прекрасное видео","안녕하세요","𐐀𐐨𐐻"].allSatisfy { Policy.offer(hint:0,message:$0) } &&
          !Policy.offer(hint:0,message:"回复 @Alice: @username [happy] 中文 https://example.com/path") &&
          !Policy.offer(hint:0,message:"中文 😀🎉 → © 123"),
          "Unicode script detection ignores URLs, mentions, reply prefixes, emotes and symbols")
    check(Policy.unescape("&amp; &#39; &#x1F600; &unknown; &lt;") == "& ' 😀 &unknown; <",
          "translation entities decode once without loading markup")
    let scope = HistoryScope(primary:7)
    let subject = Subject(id:"91",type:1)
    guard let key = Policy.Key(subject:subject,reply:"44",scope:scope),
          let request = try? Policy.request(key,buvid:nil) else { check(false,"translation key and request"); return }
    check(request.url?.absoluteString == "https://grpc.biliapi.net/bilibili.main.community.reply.v1.Reply/TranslateReply" &&
          request.httpMethod == "POST" && !request.httpShouldHandleCookies &&
          request.value(forHTTPHeaderField:"Cookie") == nil && request.value(forHTTPHeaderField:"Authorization") == nil &&
          request.httpBody == Data([0,0,0,0,7,8,1,16,91,26,1,44]),"read-only translation sends packed reply identifiers only")
    let sample = Data([10,11,8,44,18,7,138,1,4,10,2,79,75])
    check((try? Policy.response(sample,rpid:44)) == "OK" && (try? Policy.response(sample,rpid:45)) == nil &&
          (try? Policy.response(sample+sample,rpid:44)) == nil && (try? Policy.response(Data(sample.dropLast()),rpid:44)) == nil,
          "only the requested map key and field 17 translation are accepted")
    var cache = Policy.Cache()
    let first = cache.begin(key)
    let repeated = cache.begin(key)
    cache.finish(key,message:"结果")
    cache.toggle(key)
    let other = Policy.Key(subject:subject,reply:"44",scope:HistoryScope(primary:7))!
    check(first && !repeated && cache.values[key]?.visible == false && cache.values[other] == nil,
          "duplicate requests and old account sessions cannot populate the current reply")
    cache.toggle(key)
    let newFetch = cache.begin(key)
    check(cache.values[key]?.visible == true && !newFetch,"switching to an existing translation performs no new request")
    for i in 100...355 {
        let next = Policy.Key(subject:subject,reply:String(i),scope:scope)!
        _ = cache.begin(next)
        cache.finish(next,message:"x")
    }
    check(cache.values.count == 256 && cache.values[key] == nil,"the reply translation session bounds its cache")
    let draft = "😀 @old 后缀"
    let result = Mention.inserting(["甲","乙"],in:draft,cursor:7)
    check(Mention.query(draft,cursor:7)?.text == "old" && result?.text == "😀 @甲 @乙  后缀" &&
          result?.cursor == 9 && Mention.query(draft,cursor:8) == nil,
          "multi-select replaces the query up to the UTF-16 caret and preserves the suffix")
    check(Mention.inserting(["A"],in:"ab",cursor:1)?.text == "a@A b" &&
          Mention.inserting(["A"],in:String(repeating:"x",count:997),cursor:997)?.cursor == 1000 &&
          Mention.inserting(["A"],in:String(repeating:"x",count:998),cursor:998) == nil &&
          Mention.inserting(["A"],in:"😀",cursor:1) == nil,
          "mention insertion is atomic at the limit and cannot split a surrogate pair")
}
checkVideoCommentActions()

do {
    func back(landscape:Bool = true,stable:Bool = true,comments:Bool = true,enabled:Bool = true,shown:Bool = false) -> DetailBackPolicy {
        DetailBackPolicy.target(expanded:true,landscape:landscape,stable:stable,enabled:enabled,
                                canComment:comments,showing:shown,theater:true)
    }
    check(back() == .comments && back(shown:true) == .keepLandscape,
          "landscape return can show comments before leaving the page")
    check(back(landscape:false) == .exitFull && back(stable:false) == .exitFull &&
          back(comments:false) == .exitFull && back(enabled:false) == .exitFull,
          "portrait, transition and unavailable comments always collapse fullscreen")
    check(DetailBackPolicy.target(expanded:false,landscape:true,stable:true,enabled:true,
        canComment:true,showing:false,theater:true) == .exitTheater,"exit theater before leaving inline video")
}


// RelatedVideoCardLayoutPolicyTest, RelatedVideoItemPiliPlusStyleTest,
// RelatedVideoActionPolicyTest and iOS confirmation behavior.
func checkRelatedVideoCards884() {
    typealias P = RelatedVideoCardPolicy
    func stacked(_ pixels:Double,_ list:Double = 0,_ card:Double = 0,_ scale:Double = 1) -> Bool {
        P.stacked(width:pixels/scale,listInset:list,cardInset:card,scale:scale)
    }
    check(stacked(319) && !stacked(320) && !stacked(480),"related horizontal threshold")
    check(stacked(351,8,8) && !stacked(352,8,8),"related list and row padding")
    check(stacked(933,8,10,2.625) && !stacked(934,8,10,2.625),"related fractional density edge rounding")
    check(stacked(24,8,10) && stacked(0) && stacked(.nan),"related narrow or transient viewport")
    guard let zone = TimeZone(secondsFromGMT:0),
          let now = ISO8601DateFormatter().date(from:"2026-08-25T12:00:00Z"),
          var row = Media(Wire(["bvid":"BV1234567890","cid":121,"mid":42,"title":"今天 游戏 Cooking2026",
                                "tname":"生活"] as [String:Any])) else {
        check(false,"related card fixtures")
        return
    }
    func date(_ token:String) -> String {
        guard let stamp = ISO8601DateFormatter().date(from:token) else { return "" }
        return P.published(Int(stamp.timeIntervalSince1970),now:now,zone:zone)
    }
    check(date("2026-08-24T09:30:00Z") == "昨天 09:30","related local yesterday time")
    check(date("2026-08-20T09:30:00Z") == "08-20","related same year")
    check(date("2025-08-20T09:30:00Z") == "2025-08-20","related past year")
    check(P.owner(row) == "UP主42","related owner fallback")
    let words = P.keywords(row.title)
    check(words == ["游戏","cooking2026"],"related normalized non-stop keywords")
    check(P.keywords("一二 三四 五六 七八 九十 甲乙 丙丁 aaa bbb ccc ddd eee").count == 10,
          "related keyword limits by language")
    let hidden = P.Hidden(videos:"",authors:"",words:"")
    check(hidden.applying(.creator(42),to:row,confirmed:false) == hidden,"related cancel leaves preferences intact")
    check(hidden.applying(.creator(73),to:row,confirmed:true) == hidden,"related rejects stale uploader")
    check(hidden.applying(.creator(42),to:row,confirmed:true).authors == "42","related local uploader filter")
    let similar = hidden.applying(.similar(words),to:row,confirmed:true)
    check(similar.videos == row.bv && HomeNotInterested.values(similar.words) == words,
          "related confirmed similar-content filter also hides selected card")
    check(hidden.applying(.video,to:row,confirmed:true) == P.Hidden(videos:row.bv,authors:"",words:""),
          "related video-only filter")
    row.mid = 0
    check(!P.filters(row).contains(.creator(0)) && P.owner(row) == "UP主","related unknown owner unavailable")
}
checkRelatedVideoCards884()


func danmakuFilters885() {
    typealias Palette = DanmakuColorPolicy
    check(Palette.colors.count == 14 && Set(Palette.colors.map(\.id)).count == 14 &&
          Palette.colors[1].id == 0xFE0302 && Palette.colors[9].id == 0x4266BE,"885 sender palette")
    check(Palette.parse("  #abcDeF  ") == 0xABCDEF && Palette.parse("000000") == 0 &&
          Palette.parse("#fff") == nil && Palette.parse("#FF000000") == nil &&
          Palette.parse("++1234") == nil,"885 custom RGB accepts six hex digits only")
    let member = Wire(["isLogin":true,"mid":87,"vip":["status":1]] as [String:Any])
    check(Palette.vip(member,owner:87) && !Palette.vip(member,owner:88) &&
          !Palette.vip(Wire(["isLogin":true,"mid":87,"vip":["status":0]] as [String:Any]),owner:87),
          "885 membership must match the posting user")
    check(Palette.Post(-1,vip:false) == nil && Palette.Post(-2,vip:true) == nil &&
          Palette.Post(0x1000000,vip:true) == nil,"885 reject unauthorized or invalid color")
    check(Palette.Post(-1,vip:true)?.fields == ["color":"16777215","colorful":"60001"] &&
          Palette.Post(0xFFFFFF,vip:true)?.fields == ["color":"16777215"] &&
          Palette.Post(0,vip:false)?.fields == ["color":"0"],"885 never post the sentinel")
    func parse(_ mode:UInt8,_ text:String,first:UInt8 = 0xE1) -> Bullet? {
        let body = [UInt8(24),mode,58,UInt8(text.utf8.count)] + Array(text.utf8)
        let flags:[UInt8] = [0xC0,1,first,0xD4,3]
        let bytes = Data([UInt8(10),UInt8(body.count+flags.count)] + body + flags)
        return (try? Danmaku.parse(bytes))?.first
    }
    guard let rainbow = parse(1,"text"),let plain = parse(1,"text",first:0xE0),
          let authored = parse(7,"[1,1,\"\",3,\"ok\"]") else {
        check(false,"885 protobuf field 24"); return
    }
    check(rainbow.vipGradient && rainbow.color == 0xFFFFFF && !plain.vipGradient &&
          !authored.vipGradient,"885 gradual color belongs to ordinary text")
    let hidden = BulletOptions(color:true,merge:false).visible([rainbow,plain,authored])
    check(hidden == [plain,authored] && BulletOptions(advanced:false).visible([authored]).isEmpty,
          "885 white gradient filtered independently of advanced text")
    check(BulletOptions(scroll:true,merge:false).visible([rainbow,authored]) == [authored] &&
          BulletOptions(color:true).visible([rainbow,plain]) == [plain],"885 filter before merge")
    let frame = PortraitDanmakuFrame(video:CGRect(x:0,y:290.8,width:400,height:225),landscape:true,safeTop:44)
    let size = CGSize(width:400,height:820)
    let above = frame.area(mode:1,size:size,top:24,bottom:760,line:25)
    check(above?.rect == CGRect(x:0,y:44,width:400,height:246) && above?.fill == true,
          "885 upper band respects notch and uses the whole available height")
    check(frame.area(mode:0,size:size,top:0,bottom:820,line:25)?.rect == frame.video &&
          frame.area(mode:2,size:size,top:64,bottom:760,line:25)?.rect == CGRect(x:0,y:64,width:400,height:696),
          "885 viewport and full-screen stay distinct")
    let zoom = PortraitDanmakuFrame(video:CGRect(x:-200,y:58,width:800,height:450),landscape:true,safeTop:44)
    let fallback = zoom.area(mode:1,size:size,top:0,bottom:800,line:25)
    check(fallback?.rect == CGRect(x:0,y:58,width:400,height:450) && fallback?.fill == false &&
          zoom.area(mode:1,size:CGSize(width:800,height:400),top:0,bottom:400,line:25) == nil,
          "885 insufficient letterbox falls back to clipped video only on portrait pager")
}
danmakuFilters885()


func checkPortraitMainPlayerHandoff() {
    typealias Policy = PortraitMainPlayerSyncPolicy
    let seat = UUID(),scope = HistoryScope(primary:12)
    guard var first = Media(Wire(["bvid":"BV1xx411c7mD","cid":22,"aid":4] as [String:Any])),
          let visit = Policy.Visit(first,position:37.8,play:false,scope:scope,seat:seat) else {
        check(false,"ordinary video can enter an independent portrait session")
        return
    }
    check(visit.snapshot.jump == 37 && visit.snapshot.part == 22 && !visit.snapshot.play,
          "portrait seed preserves the resolved part and a paused position")
    check(visit.accepts(scope,user:12,seat:seat) && !visit.accepts(scope,user:12,seat:UUID()) &&
          !visit.accepts(HistoryScope(primary:12),user:12,seat:seat),
          "old video seats and a new login of the same account cannot claim a snapshot")
    visit.observe(first,position:38.2,play:false)
    check(visit.snapshot.seconds == 37.8,"portrait detail snapshot ignores sub-second polling noise")
    visit.observe(first,position:39,play:false)
    check(visit.snapshot.seconds == 39,"one second of movement commits a snapshot")
    visit.observe(first,position:39.1,play:true)
    check(visit.snapshot.play && visit.snapshot.seconds == 39.1,"play intent changes commit immediately")
    visit.observe(first,position:39.9,play:true,final:true)
    check(visit.snapshot.seconds == 39.9,"exit bypasses periodic progress throttling")
    var second = first
    second.cid = 24
    second.cover = "new-part"
    visit.select(second,part:24,position:11,play:false)
    visit.observe(first,position:40,play:true,final:true)
    check(visit.snapshot.part == 24 && visit.snapshot.jump == 11 && !visit.snapshot.play,
          "an old callback cannot attach its cursor to another part")
    var other = second
    other.bv = "BV17x411w7KC"
    other.cid = 0
    other.cover = "new-video"
    visit.select(other,part:nil,position:42,play:true)
    check(visit.snapshot.part == nil && visit.snapshot.jump == nil && visit.snapshot.item.cover == "new-video",
          "unresolved early selection never borrows the last video's CID or cursor")
    visit.observe(second,position:55,play:false,final:true)
    check(visit.snapshot.item.bv == other.bv && visit.snapshot.part == nil,
          "old BV cannot overwrite the selected video's unresolved identity")
    other.cid = 31
    visit.observe(other,position:0,play:false)
    check(visit.snapshot.part == 31 && visit.snapshot.jump == 0,"newly resolved part commits immediately")
    visit.observe(other,position:.nan,play:true,final:true)
    check(!visit.snapshot.play && visit.snapshot.jump == 0,"reject non-finite AVPlayer positions")
    let author = Media(Wire(["mid":81]),kind:.user)
    visit.finish(author:author)
    visit.select(first,part:22,position:4,play:true)
    visit.observe(other,position:99,play:true,final:true)
    check(visit.snapshot.part == 31 && !visit.snapshot.play,"a frozen exit is immune to late teardown callbacks")
    check(visit.takeAuthor() == nil && !visit.canRestore(visible:true,active:true,external:false,locked:false),
          "wait for the portrait host to disappear before navigation or playback")
    visit.dismiss()
    check(!visit.canRestore(visible:true,active:true,external:false,locked:false) &&
          visit.takeAuthor()?.mid == 81 && visit.takeAuthor() == nil,
          "defer author navigation until dismissal and consume it once")
    check(!visit.canRestore(visible:false,active:true,external:false,locked:false) &&
          !visit.canRestore(visible:true,active:true,external:true,locked:false) &&
          !visit.canRestore(visible:true,active:false,external:false,locked:false) &&
          !visit.canRestore(visible:true,active:true,external:false,locked:true) &&
          visit.canRestore(visible:true,active:true,external:false,locked:false),
          "restore only on the visible, unlocked foreground detail page")
    first.cid = 0
    check(Policy.Visit(first,position:1,play:true,scope:scope,seat:seat) == nil,
          "cannot launch an exact-position handoff from an unresolved detail part")
    first.cid = 22
    first.interactive = true
    check(Policy.Visit(first,position:1,play:true,scope:scope,seat:seat) == nil,
          "interactive playback retains its existing detail session")
}
checkPortraitMainPlayerHandoff()


func checkBpxPlayerTracks() {
    typealias Track = BpxPlayerTrackPolicy
    let official = Chapter(start:0,end:30,seek:0,text:"官方开场",image:"original")
    let payload = Wire([
        "markers":[
            ["startSec":1,"endSec":15,"label":"重复起点应忽略"],
            ["startSec":120,"endSec":NSNull(),"label":" 高能片段 "],
            ["startSec":45,"endSec":90,"label":"核心原理"],
            ["startSec":500,"endSec":520,"label":"超出时长应过滤"]
        ] as [[String:Any]],
        "subtitles":[
            ["fromSec":12.5,"toSec":15,"content":"第二句"],
            ["fromSec":5,"toSec":5,"content":"零时长丢弃"],
            ["fromSec":2,"toSec":4.2,"content":"  第一句  "],
            ["fromSec":8,"toSec":9,"content":"   "]
        ] as [[String:Any]],
        "danmaku":[["timeSec":3,"text":"另一类轨道"]]
    ] as [String:Any])
    let track = Track([payload])
    let merged = track.chapters(official:[official],duration:300)
    check(merged.map(\.start) == [0,45,120] && merged.map(\.end) == [30,90,300],
          "BPX marker order, explicit ends, duration clamp and inclusive one-second duplicate window")
    check(merged.first == official && merged.map(\.text) == ["官方开场","✦ 核心原理","✦ 高能片段"],
          "official chapter keeps its image and title, extensions have a distinct prefix")
    check(track.chapters(official:merged,duration:300) == merged,
          "applying the same extension twice does not create duplicate chapter IDs")
    check(track.cues == [Subtitle(start:2,end:4.2,text:"第一句"),Subtitle(start:12.5,end:15,text:"第二句")],
          "external subtitle times remain seconds after millisecond normalization")
    let local = CaptionTrack(id:"import",language:"",label:"本机",ai:false)
    let native = CaptionTrack(id:"official",language:"zh-CN",label:"中文",ai:false)
    let combined = track.tracks([local,native])
    check(combined == [local,native,Track.external] && track.tracks(combined) == combined,
          "BPX adds exactly one external track after existing imports and official captions")
    check(Track.external.id == "bpx_external_track" && Track.external.language == "bpx-ext" &&
          Track.external.url == nil && Track.external.file == nil && !Track.external.ai,
          "external cues use an in-memory track rather than a fetchable URL")
    let empty = Track([])
    check(empty.isEmpty && empty.tracks(combined) == [local,native] &&
          empty.chapters(official:[official],duration:300) == [official],
          "removing extension output keeps all unrelated tracks and chapters")
    let a = Wire(["markers":[
        ["startSec":-0.2,"label":"negative"],
        ["startSec":20.5,"label":" "],
        ["startSec":50.0,"endSec":49.5,"label":"倒置"],
        ["startSec":Double.nan,"label":"invalid"]
    ] as [[String:Any]]])
    let b = Wire(["markers":[
        ["startSec":10,"label":"A"],
        ["startSec":11,"label":"B"],
        ["startSec":32,"label":"C"],
        ["startSec":70,"endSec":99,"label":"D"]
    ] as [[String:Any]]])
    let extra = Track([a,b]).chapters(official:[],duration:80)
    check(extra.map(\.seek) == [10,21,32,50,70] && extra.map(\.end) == [11,32,50,70,80],
          "BPX fills missing ends from the next sorted marker before deduplicating")
    check(extra.first(where:{ $0.start == 21 })?.text == "✦ 扩展标记",
          "blank marker label falls back to the upstream title")
    let overlap = Chapter(start:30,end:40,seek:27,text:"重叠官方章节",image:"art")
    let repeated = Track([Wire(["markers":[["startSec":27],["startSec":30]]])])
    check(repeated.chapters(official:[official,overlap],duration:80) == [official,overlap],
          "a clipped official segment keeps its seek identity and its unique display start")
    let invalid = Wire(["subtitles":[
        ["fromSec":-1.1,"toSec":1.2256,"content":"首句"],
        ["fromSec":1.0001,"toSec":1.0004,"content":"毫秒内倒置"],
        ["fromSec":Double.infinity,"toSec":2.0,"content":"非有限数"],
        ["fromSec":true,"toSec":3.0,"content":"布尔值"],
        ["fromSec":2.0007,"toSec":3.0,"content":"末句"]
    ] as [[String:Any]]])
    check(Track([invalid]).cues == [Subtitle(start:0,end:1.226,text:"首句"),Subtitle(start:2.001,end:3,text:"末句")],
          "clamp negative starts and reject invalid or zero-length millisecond intervals")
    let many = Wire([
        "markers":(0..<65).map { ["startSec":3*$0] },
        "subtitles":(0..<1501).map { ["fromSec":$0,"toSec":$0+1,"content":"字幕"] as [String:Any] }
    ] as [String:Any])
    let pair = Track([many,payload])
    check(pair.markerCount == 68 && pair.cues.count == 1502,
          "per-extension BPX limits apply before merging, not to the combined response")
    check(Track([Wire(["value":payload.valueMap ?? [:]]),Wire(["view_points":[["from":5]]])]).isEmpty,
          "only the native loadTracks root fields are accepted")
}
checkBpxPlayerTracks()

let offlineTrackRows = BpxPlayerTrackPolicy([Wire(["danmaku":[
    ["timeSec":0,"timeMs":12500,"text":"外部","mode":"TOP","color":"#AA223344"],
    ["timeSec":1.125,"timeMs":500,"text":"  早  ","mode":"bottom","color":"16777215"],
    ["timeSec":2,"text":"   "]
] as [[String:Any]]])]).bullets
check(offlineTrackRows.map(\.start) == [1.125,12.5] && offlineTrackRows.map(\.mode) == [4,5] &&
      offlineTrackRows.map(\.color) == [0xFFFFFF,0x223344] &&
      offlineTrackRows.allSatisfy { Bullet.validID($0.id).isEmpty && !$0.isSelf },
      "BPX time precedence, colors, mode and no server action identity")
let inMemoryOnly = CaptionShelf.Document(tracks:[BpxPlayerTrackPolicy.external],
    lines:[BpxPlayerTrackPolicy.external.id:[Subtitle(start:0,end:2,text:"临时字幕")]],
    first:BpxPlayerTrackPolicy.external,second:nil,requested:.primary,offset:0,local:false)
check(inMemoryOnly.tracks.isEmpty && inMemoryOnly.cues.isEmpty,"BPX cues never persist as imported subtitles")


func checkBpxOfflineManifest() {
    func source(_ permissions:String = #"{videoContext:["metadata"]}"#) -> String {
        """
        // Local-only player extension.
        globalThis.BPX = {
          manifest: {
            bpxVersion: 2, minAppVersionCode: 700, id: "local.player.example", name: "离线章节", version: "1.2.0",
            author: {name: '本机作者'}, permissions: \(permissions),
            mounts: [{slot:"player.track",id:"track"}],
            settings: [{key:"gap",type:"slider",min:5,max:60,default:10},{key:"label",type:"text",default:"示例"}],
          },
          handlers: { loadTracks(ctx) { throw Error("Preview must not run this code"); } }
        };
        """
    }
    guard let script = try? BpxLocalTrack(source()) else {
        check(false,"BPX static ordinary manifest")
        return
    }
    check(script.metadata && script.id == "local.player.example" && script.entry == "loadTracks" &&
          script.digest.count == 64,"BPX preview reads literal fields and source digest without executing handlers")
    check(script.settings["gap"] as? Int == 10 && script.settings["label"] as? String == "示例",
          "local BPX passes typed defaults")
    let input:[String:Any] = ["bvid":"BV1xx411c7mD","cid":42,"title":"测试","desc":"简介","durationSec":180,
                              "url":"untrusted","account":"never","progress":50,"access":"never"]
    let safe = (try? script.context(input)) ?? [:]
    check(Set(safe.keys) == ["bvid","aid","cid","title","desc","durationSec","url"] &&
          safe["url"] as? String == "https://www.bilibili.com/video/BV1xx411c7mD",
          "BPX video metadata is allowlisted and URLs are built locally")
    let none = try? BpxLocalTrack(source("{}")).context(input)
    check(none?.isEmpty == true,"an extension without metadata scope receives no video details")
    let forbidden = [#"{networkDomains:["example.com"]}"#,"{storage:true}","{clipboardWrite:true}",
                     "{externalPlayback:true}","{playerControl:true}","{openExternalLink:true}",
                     "{draftRead:true}",#"{videoContext:["historySummary"]}"#,#"{events:["play"]}"#,
                     "{unknown:false}","{storage:0}","{storage:true,storage:false}"]
    check(forbidden.allSatisfy { (try? BpxLocalTrack(source($0))) == nil },
          "unsupported, duplicate and malformed grants fail closed")
    check((try? BpxLocalTrack(source().replacingOccurrences(of:"player.track",with:"player.control"))) == nil &&
          (try? BpxLocalTrack(source().replacingOccurrences(of:"bpxVersion: 2",with:"bpxVersion: 3"))) == nil &&
          (try? BpxLocalTrack(source().replacingOccurrences(of:"minAppVersionCode: 700",with:"minAppVersionCode: 701"))) == nil,
          "only an offline player.track on a compatible protocol and host can be installed")
    check((try? BpxLocalTrack(source().replacingOccurrences(of:"type:\"text\"",with:"type:\"secret\""))) == nil,
          "local tracks cannot collect secrets")
    check((try? BpxLocalTrack(source("{storage:compute()}"))) == nil &&
          (try? BpxLocalTrack(source().replacingOccurrences(of:"throw Error",with:"return fetch"))) == nil &&
          (try? BpxLocalTrack("runFirst(); " + source())) == nil,
          "reject dynamic manifests, forbidden global access and preamble code")
    check((try? BpxLocalTrack(source() + String(repeating:" ",count:BpxLocalTrack.maxSource))) == nil,
          "BPX source size limit covers the whole input, including ignored trailing text")
}
checkBpxOfflineManifest()


func testDanmakuComposer888() {
    typealias Composer = DanmakuComposerPolicy
    check(Composer.control(width:720,space:96) == .capsule && Composer.control(width:720,space:95) == .menu &&
          Composer.control(width:719,space:144) == .menu,"888 preserve the minimum measured capsule width")
    check(Composer.control(width:479,space:44) == .compact && Composer.control(width:479,space:43) == .menu &&
          Composer.control(width:480,space:88) == .menu,"888 narrow fullscreen does not squeeze the clock")
    check(Composer.accepts(String(repeating:"弹",count:100)) && !Composer.accepts(String(repeating:"弹",count:101)) &&
          !Composer.accepts(String(repeating:"😀",count:51)),"888 Android's 100 UTF-16 units")
    let allowed = Composer.author(user:7,creator:7,verified:true,ordinaryVideo:true,repeatText:false)
    check(allowed && !Composer.author(user:7,creator:8,verified:true,ordinaryVideo:true,repeatText:false) &&
          !Composer.author(user:7,creator:7,verified:false,ordinaryVideo:true,repeatText:false) &&
          !Composer.author(user:7,creator:7,verified:true,ordinaryVideo:false,repeatText:false) &&
          !Composer.author(user:7,creator:7,verified:true,ordinaryVideo:true,repeatText:true),
          "888 no UP option for another author, unconfirmed source, season or repeat")
    var draft = Composer.Draft(text:"  hello  ",color:-1,size:18,mode:4)
    func submission(_ vip:Bool,_ author:Bool) -> Composer.Submission? {
        Composer.Submission(draft,aid:8,cid:10,progress:9123,vip:vip,author:author)
    }
    let normal = submission(true,true)
    check(normal?.attention == false && normal?.fields["colorful"] == "60001" &&
          normal?.fields["msg"] == "hello" && normal?.fields["oid"] == "10" &&
          normal?.fields["mode"] == "4" && normal?.fields["fontsize"] == "18" &&
          normal?.fields["checkbox_type"] == nil && normal?.fields["data"] == nil &&
          submission(false,true) == nil,"888 ordinary posts never imply an UP identity or attention command")
    draft.attention = true
    let command = submission(false,true)
    let args = ["aid":"8","cid":"10","type":"5","progress":"9123","plat":"1",
                "data":#"{"duration":6000,"posX":240,"posY":160}"#]
    check(command?.attention == true && command?.fields == args && submission(true,false) == nil,
          "888 explicit author attention uses only the command endpoint fields")
    check(Composer.receivedCommand(Wire(["id":1,"mid":7,"oid":10]),user:7,cid:10) &&
          !Composer.receivedCommand(Wire(["id":1,"mid":7,"oid":11]),user:7,cid:10) &&
          !Composer.receivedCommand(Wire(["code":0]),user:7,cid:10),
          "888 null command data or a stale CID is not a receipt")
    let session = UUID()
    let one = BulletWindow.Source(session:session,key:"part",cid:10,offline:false,aid:8,scope:HistoryScope(primary:7))
    let saved = Composer.Saved(source:one,draft:draft)
    var two = one
    two.scope = HistoryScope(primary:7)
    check(saved.restore(for:one) == draft && saved.restore(for:two) == Composer.Draft(),
          "888 same user after a session change cannot inherit a command draft")
    draft.text = "   "
    check(submission(true,true) == nil,"888 no whitespace-only send")
}
testDanmakuComposer888()


// EpisodeSheetLayoutPolicyTest and CollectionEpisodeAccessPolicy.
func checkEpisodeSheet889() {
    typealias P = EpisodeSheetPolicy
    check(P.height(800,landscape:false) == 480 && P.height(1400,landscape:false) == 560,
          "episode portrait fraction and maximum")
    check(P.height(360,landscape:false) == 216 && P.height(0,landscape:false) == 0,
          "episode short portrait window")
    check(P.height(360,landscape:true) == 306 && P.height(800,landscape:true) == 480,
          "episode landscape bottom height")
    let safe = CGSize(width:400,height:800)
    check(P.frame(safe,fullscreen:false,detailWidth:0,playerHeight:230).height == 480,
          "episode bottom respects safe window height")
    check(P.frame(safe,fullscreen:false,detailWidth:0,playerHeight:780).height == 20,
          "episode inline leaves playing video uncovered")
    let wide = CGSize(width:1160,height:580)
    check(P.frame(wide,fullscreen:true,detailWidth:0,playerHeight:580) == P.Frame(width:500,height:580,side:true),
          "episode full side panel ignores bottom sheet height limit")
    check(P.frame(wide,fullscreen:false,detailWidth:412,playerHeight:580) == P.Frame(width:412,height:580,side:true),
          "episode split window uses actual detail column")
    check(P.matches(bv:"BV1",aid:5,detailBV:"BV1",detailAid:5) &&
          P.matches(bv:"",aid:5,detailBV:"BV1",detailAid:5),"episode badge same BV or matching AID fallback")
    check(!P.matches(bv:"BV1",aid:5,detailBV:"BV2",detailAid:5) &&
          !P.matches(bv:"BV1",aid:5,detailBV:"BV1",detailAid:7),"episode badge rejects conflicting identities")
    check(P.label(Wire(["rights":["pay":1]]),Wire(["is_upower_exclusive_with_qa":1])) == "充电专属",
          "episode charging metadata takes precedence over paid label")
    check(P.label(Wire(["badge":"课程"]),Wire()) == "课堂" &&
          P.label(Wire(["badge":" 充电 "]),Wire()) == "充电专属","episode normalizes server badges")
    check(P.share(mid:123,season:456)?.absoluteString == "https://space.bilibili.com/123/channel/collectiondetail?sid=456" &&
          P.share(mid:0,season:456) == nil,"episode season link uses its own owner and ID")
    guard let item = Media(Wire(["bvid":"BV1234567890","cid":444] as [String:Any])) else {
        check(false,"episode section fixtures")
        return
    }
    let a = EpisodeGuide.Row(id:"s-0",number:"1",title:"A",cover:"",item:item)
    let b = EpisodeGuide.Row(id:"s-1",number:"2",title:"B",cover:"",item:item)
    let groups = [EpisodeGuide.Group(id:0,name:"上",rows:[a]),EpisodeGuide.Group(id:3,name:"下",rows:[b])]
    check(P.section(groups,chosen:nil,current:b) == 3 && P.section(groups,chosen:0,current:b) == 0,
          "episode current section and explicit selection use section identities")
    check(P.section(groups,chosen:1,current:b) == 3 && P.section([],chosen:0,current:nil) == nil,
          "episode stale section falls back safely")
}
checkEpisodeSheet889()


func specialSources890() {
    typealias Policy = SpecialDanmakuPolicy
    func field(_ id:UInt8,_ raw:String) -> Data {
        Data([id*8+2,UInt8(raw.utf8.count)] + Array(raw.utf8))
    }
    var data = field(5,"//i0.hdslb.com/special/1.bin")
    data.append(field(6,"https://i0.hdslb.com/special/1.bin"))
    data.append(field(6,"http://i1.hdslb.com/special/2.bin"))
    data.append(field(5,"https://i0.hdslb.com.invalid/example"))
    data.append(Data([42,2,8,1]))
    let metadata = try? Danmaku.metadata(data)
    check(metadata?.special.map(\.absoluteString) == ["https://i0.hdslb.com/special/1.bin",
          "https://i1.hdslb.com/special/2.bin"],"890 legacy and current specialDms deduplicate without flags")
    check(Policy.resource(Data("file:///tmp/a".utf8)) == nil &&
          Policy.resource(Data("https://u@i0.hdslb.com/a".utf8)) == nil &&
          Policy.resource(Data("https://i0.hdslb.com:4430/a".utf8)) == nil,
          "890 no local files credentials or arbitrary ports from metadata")
    check(Policy.length(status:206,header:"bytes 12-15/16",body:4,offset:12,count:10,known:16) == 16 &&
          Policy.length(status:200,header:nil,body:16,offset:12,count:4,known:16) == 16,
          "890 short final range and bounded no-Range fallback")
    check(Policy.length(status:206,header:"bytes 11-14/16",body:4,offset:12,count:4,known:16) == nil &&
          Policy.length(status:206,header:"bytes 12-15/17",body:4,offset:12,count:4,known:16) == nil &&
          Policy.length(status:206,header:"bytes 12-15/16",body:1,offset:12,count:4,known:16) == nil &&
          Policy.length(status:200,header:nil,body:-1,offset:0,count:4,known:nil) == nil,
          "890 mismatched offset total body and unknown response length")
    let clock = DanmakuPlaybackTime(media:200,offset:20)
    let authored = Policy.Entry(offset:0,length:10,ms:1_000,mode:9)
    let ordinary = Policy.Entry(offset:10,length:10,ms:185_000,mode:1)
    check(authored.eligible(clock,end:nil) && !authored.eligible(clock,end:199) &&
          authored.eligible(clock,end:201) && !ordinary.eligible(clock,end:nil),
          "890 a cold seek considers older BAS and applies the user's delay only to ordinary rows")
    check(Policy.fresh(clock,now:DanmakuPlaybackTime(media:201.49,offset:20)) &&
          !Policy.fresh(clock,now:DanmakuPlaybackTime(media:201.5,offset:20)) &&
          !Policy.fresh(clock,now:DanmakuPlaybackTime(media:199,offset:20)) &&
          !Policy.fresh(clock,now:DanmakuPlaybackTime(media:200,offset:0)),
          "890 refresh guard handles seeks and offset changes")
    var window = BulletWindow()
    let identity = BulletWindow.Source(session:UUID(),key:"x",cid:4,offline:false,aid:12)
    let other = BulletWindow.Source(session:UUID(),key:"x",cid:4,offline:false,aid:12)
    window.move(to:identity,time:0,duration:40)
    let one = Bullet(start:1,text:"special",id:"45")
    check(!window.supplement([one],for:other) && window.supplement([one,one],for:identity) &&
          window.rows == [one],"890 stale delivery rejected and public IDs deduplicated")
    window.move(to:other,time:0,duration:40)
    check(window.rows.isEmpty && !window.supplement([one],for:identity),
          "890 switching sessions releases supplementary scenes")
}
specialSources890()


// PortraitMainPlayerSyncPolicyTest / PortraitVideoPager shared-player entry.
func checkPortraitHandoff891() {
    typealias Sync = PortraitMainPlayerSyncPolicy
    let scope = HistoryScope(primary:41),seat = UUID()
    guard var a = Media(Wire(["bvid":"BV1234567890","cid":10,"aid":88] as [String:Any])),
          var b = Media(Wire(["bvid":"BV1234567891","cid":20,"aid":89] as [String:Any])),
          let visit = Sync.Visit(a,position:12.25,play:false,scope:scope,seat:seat),
          let replacement = Sync.Visit(a,position:12.25,play:false,scope:scope,seat:seat) else {
        check(false,"portrait shared player fixtures")
        return
    }
    let loan = Sync.Loan(visit)
    check(loan.owns(visit,scope:scope,user:41,seat:seat),"portrait exact presentation owns shared transport")
    check(!loan.owns(replacement,scope:scope,user:41,seat:seat) &&
          !loan.owns(visit,scope:scope,user:41,seat:UUID()) &&
          !loan.owns(visit,scope:HistoryScope(primary:41),user:41,seat:seat) &&
          !loan.owns(visit,scope:scope,user:42,seat:seat),"portrait late callback cannot release another visit or account")
    visit.markShared()
    check(visit.shared && loan.matches(visit.snapshot,source:a) && !visit.snapshot.play,
          "portrait paused same video remains eligible")
    var unbound = a
    unbound.cid = 0
    check(Sync.Loan.ownsSlot(a,resolved:10,source:a,original:unbound),
          "portrait confirmed detail CID wins over original recommendation with no CID")
    check(Sync.Loan.ownsSlot(unbound,resolved:nil,source:a,original:unbound) &&
          !Sync.Loan.ownsSlot(unbound,resolved:11,source:a,original:unbound),
          "portrait unresolved slot can acquire current media, conflicting part cannot")
    a.cid = 11
    check(!loan.matches(visit.snapshot,source:a),"portrait different part cannot reuse old snapshot")
    visit.select(b,part:20,position:0,play:true)
    visit.observe(b,position:4.75,play:true,final:true)
    visit.dismiss()
    check(loan.matches(visit.snapshot,source:b) && !loan.matches(visit.snapshot,source:a) &&
          visit.snapshot.seconds == 4.75 && visit.snapshot.play,"portrait committed switched video returns without old seek")
    b.aid = 90
    check(!loan.matches(visit.snapshot,source:b),"portrait rejects contradictory video IDs")
    unbound.bv = b.bv
    if let unresolved = Sync.Snapshot(unbound,position:nil,play:true) {
        check(!loan.matches(unresolved,source:b),"portrait unresolved exit requires exact recovery")
    } else { check(false,"portrait unresolved fixture") }
}
checkPortraitHandoff891()


func testOfflineSpecial892() {
    typealias Policy = SpecialDanmakuPolicy
    guard var item = Media(Wire(["bvid":"BV1234567890","title":"local"])) else {
        check(false,"892 local video fixture")
        return
    }
    item.aid = 123
    item.cid = 456
    guard let slot1 = Policy.Asset(item:item,slot:1,bytes:1024),
          let slot3 = Policy.Asset(item:item,slot:3,bytes:33) else {
        check(false,"892 local asset fixture")
        return
    }
    check(slot1.name == "dm_special_1.pb" && slot1.name != CacheInventory.file(1) &&
          slot1.name != CacheInventory.file(1,weighted:true),"892 distinguish standard weighted and special files")
    check(Policy.Asset(item:item,slot:0,bytes:1) == nil &&
          Policy.Asset(item:item,slot:1,bytes:Policy.fileLimit+1) == nil &&
          Policy.Asset(item:item,slot:1,bytes:0) == nil,"892 reject unowned or empty offline assets")
    let offline = BulletWindow.Source(session:UUID(),key:item.key,cid:item.cid,offline:true,aid:item.aid)
    var catalog = CacheInventory(requested:CacheOptions(danmaku:true))
    let legacy = try? JSONEncoder().encode(catalog)
    let decoded = legacy.flatMap { try? JSONDecoder().decode(CacheInventory.self,from:$0) }
    check(decoded != nil && decoded?.specialDanmaku == nil,"892 an older manifest needs no new fields")
    catalog.expected = 2
    catalog.expectedSpecial = 3
    catalog.specialDanmaku = [slot3,slot1,slot1]
    var copy = SavedVideo(item:item,separateAudio:false,bytes:2048,resources:catalog)
    let assets = Policy.saved(copy,for:offline)
    check(assets == [slot1,slot3],"892 partial manifest keeps real slots and discards duplicates")
    let online = BulletWindow.Source(session:offline.session,key:item.key,cid:item.cid,offline:false,aid:item.aid)
    check(Policy.saved(copy,for:online).isEmpty,"892 online visit never takes a local attachment")
    var next = offline
    next.aid += 1
    check(Policy.saved(copy,for:next).isEmpty,"892 no cross-video attachment even with same key")
    copy.resources = CacheInventory(requested:CacheOptions(danmaku:false))
    check(Policy.saved(copy,for:offline).isEmpty,"892 no fallback when danmaku was not requested")
    check(Policy.standardCount(2,duration:1200) == 2 && Policy.standardCount(nil,duration:361) == 2,
          "892 metadata count wins over a stale player duration")
    var window = BulletWindow()
    window.move(to:offline,time:361,duration:10,cachedSegments:2)
    let example = Bullet(start:362,text:"local",id:"85")
    check(window.segments.contains(2) && window.beginMetadata() == nil &&
          window.supplement([example],for:offline) && window.rows == [example],
          "892 local segments and special files share a timeline without web/view")
    window.move(to:online,time:0,duration:10)
    check(window.rows.isEmpty && !window.supplement([example],for:offline),
          "892 offline task completion cannot repaint a new online visit")
}
testOfflineSpecial892()

func checkVideoConversation() {
    typealias Policy = VideoConversationPolicy
    func row(_ id:Int,_ parent:Int,_ dialog:Int,_ root:Int = 777) -> Remark {
        Remark(Wire(["rpid":id,"parent":parent,"dialog":dialog,"root":root]))!
    }
    let scope = HistoryScope(primary:12)
    let floor = VideoCommentPolicy.Floor(subject:Subject(id:"100",type:1),root:"777",scope:scope)
    let anchor = row(901,902,999)
    guard let key = Policy.Key(floor:floor,anchor:anchor) else { check(false,"nested dialog key"); return }
    check(Policy.Key(floor:floor,anchor:row(999,777,999)) == nil &&
          Policy.Key(floor:floor,anchor:row(901,902,0)) == nil &&
          Policy.Key(floor:floor,anchor:row(901,902,999,888)) == nil,
          "only nested replies with a server dialog in this floor can open the conversation")
    check(key.matches(floor) && !key.matches(.init(subject:floor.subject,root:floor.root,scope:HistoryScope(primary:12))) &&
          !key.matches(.init(subject:Subject(id:"101",type:1),root:floor.root,scope:scope)),
          "same uid after login and different video reject stale conversations")
    let rows = [row(999,777,0),row(902,999,0),anchor,anchor,row(903,902,0),row(904,444,999,888),row(905,333,33)]
    let visit = Policy.Visit(key:key,anchor:anchor,rows:rows,sent:[row(906,901,0),row(907,333,22)])
    check(visit.local.map(\.id) == ["999","902","901","903"] && visit.sent.map(\.id) == ["906"],
          "match dialog root, parent and siblings without crossing floors, duplicating ids or leaking unrelated sends")
    check(Policy.Visit(key:key,anchor:anchor,rows:[],sent:[]).local.map(\.id) == ["901"],
          "empty local recovery retains the selected reply")
    var fresh = row(931,0,0,0)
    Policy.confirm(&fresh,root:"777",child:anchor)
    check(fresh.threadRoot == "777" && fresh.threadParent == "901" && fresh.threadDialog == "999",
          "confirmed local reply inherits its selected descendant's conversation")
    fresh = row(932,0,0,0)
    Policy.confirm(&fresh,root:"777",child:row(999,777,999))
    check(fresh.threadDialog == "0","direct root child cannot infer the server's dialog id")
    check(Policy.text(Data([65,237,160,189,237,184,128,66])) == "A😀B","paired CESU-8 in dialog text")
    do {
        let request = try Policy.request(key,offset:nil,buvid:nil)
        let expected = Data([8,100,16,1,24,137,6,32,231,7])
        check(request.url?.path == "/bilibili.main.community.reply.v1.Reply/DialogList" &&
              request.httpBody == Data([0,0,0,0,10]) + expected && !request.httpShouldHandleCookies &&
              request.value(forHTTPHeaderField:"Authorization") == nil,
              "first DialogList request has no cursor or account credentials")
        let after = try Policy.request(key,offset:"A",buvid:nil)
        let expectedAfter = expected + Data([50,7,8,20,18,1,65,24,0])
        check(after.httpBody == Data([0,0,0,0,19]) + expectedAfter,"continue with field six and the exact server offset")
        let reply = Data([26,15,16,133,7,98,3,10,1,65,106,5,8,45,18,1,85])
        let stream = Data([18,5,104,1,128,1,23]) + reply + reply + Data([42,3,10,1,65])
        let first = try Policy.response(stream,key:key)
        check(first.next == "A" && first.disabled && first.total == 23 && first.items.map(\.id) == ["901"],
              "parse DialogList control and opaque cursor with one row per rpid")
        check(first.items.first?.name == "U" && first.items.first?.text == "A" && first.items.first?.mid == 45 &&
              first.items.first?.threadRoot == "777","wire author, message and missing request identity")
        let end = try Policy.response(Data([10,2,32,1,42,3,10,1,66]),key:key)
        check(end.next == nil && end.items.isEmpty,"end flag wins over stale token")
        check((try? Policy.response(reply,key:key)) == nil &&
              (try? Policy.response(Data([10,2,32,1,26,4,16,42,24,101]),key:key)) == nil,
              "unfinished page without cursor and foreign subject both rejected")
        var offsets = Policy.Offsets()
        try offsets.accept(first,after:nil)
        try offsets.accept(.init(items:[],next:"B",total:nil,disabled:false),after:"A")
        do { try offsets.accept(first,after:"B"); check(false,"cyclic dialog cursor") } catch {
            check(true,"cyclic dialog cursor rejected")
        }
    } catch { check(false,"valid conversation request and reply fixture") }
}
checkVideoConversation()


func checkDeviceAudioRouting() {
    typealias Policy = PlayerRouteAudioPolicy
    let a = Policy(.bluetooth,uid:"one")
    let b = Policy(.bluetooth,uid:"two")
    let speaker = Policy(.speaker)
    check(a.profile != b.profile && a.profile == Policy(.bluetooth,uid:"one").profile &&
          a.profile?.count == 34 && a.profile?.contains("one") == false,"per-output preferences without plaintext identifiers")
    check(a.syncKey != a.effectKey && speaker.profile == "speaker" && Policy(.call).profile == nil,
          "output effects, calibration and call routes")
    for output in [a,Policy(.wired),Policy(.usb)] {
        check(output.request(Pai.autoAudio,enabled:true) == 30251 &&
              output.request(30232,enabled:true) == 30232 &&
              output.request(Pai.autoAudio,enabled:false) == Pai.autoAudio,"Hi-Res only for automatic headphone policy")
        check(output.choose(Pai.autoAudio,enabled:true,available:[30250,30280],ordinary:true) == Pai.autoAudio,
              "missing lossless track must not upgrade to Dolby")
    }
    for value in [30250,30251,30255] {
        check(speaker.request(value,enabled:true) == Pai.autoAudio &&
              speaker.choose(value,enabled:true,available:[value],ordinary:false) == value,
              "speaker falls back only if an ordinary track is available")
        check(Policy(.call).request(value,enabled:true) == value && Policy(.unknown).request(value,enabled:true) == value,
              "do not replace tracks on unknown or call routes")
    }
    var session = Policy.Session()
    session.moved(to:a)
    session.start(Pai.autoAudio)
    session.chose(30251,at:a)
    session.settingsChanged()
    check(!session.pending,"manual selection survives settings changes on the same device")
    session.moved(to:speaker)
    check(session.pending && session.preferred == 30251 && session.manual == nil,"re-evaluate manual preference on route change")
    session.handled()
    session.chose(30280,at:b)
    check(session.pending && session.manual == nil,"late manual commit for another device cannot claim current output")
    var pending = Policy.Session()
    pending.start(Pai.autoAudio)
    pending.chose(30232,at:Policy(.unknown))
    pending.moved(to:b)
    check(!pending.pending && pending.manual == b,"hold manual selection for first resolved output")
}
checkDeviceAudioRouting()


func checkBluetoothCalibrator895() {
    typealias Policy = BluetoothCalibratorPolicy
    check(Policy.beat(-300) == [.init(0,.click),.init(300,.light),.init(370,.dark)],
          "calibration click leads the flash for delayed sound")
    check(Policy.beat(0) == [.init(0,.light),.init(0,.click),.init(70,.dark)],
          "calibration zero starts light and sound together")
    check(Policy.beat(26) == [.init(0,.light),.init(25,.click),.init(70,.dark)],
          "calibration snaps to 25 ms and keeps the flash lit during the click")
    check(Policy.beat(Int.max) == [.init(0,.light),.init(70,.dark),.init(300,.click)] &&
          Policy.beat(Int.min) == Policy.beat(-300),"calibration clamps both extremes before negation")
    check(Policy.period == 800 && stride(from:-300,through:300,by:25).allSatisfy { value in
        let events = Policy.beat(value)
        let times = events.map(\.at)
        return times == times.sorted() && times.allSatisfy { $0 >= 0 && $0 < Policy.period }
    },"calibration events cannot overrun the next beat")
    let wave = [UInt8](Policy.pulse())
    guard wave.count == 44+1234*2 else { check(false,"calibration 28 ms PCM length"); return }
    check(String(decoding:wave.prefix(4),as:UTF8.self) == "RIFF" &&
          String(decoding:wave[8..<16],as:UTF8.self) == "WAVEfmt " &&
          String(decoding:wave[36..<40],as:UTF8.self) == "data","calibration WAV container")
    func word(_ index:Int) -> Int { Int(wave[index]) + Int(wave[index+1])*256 }
    check(word(4) == wave.count-8 && word(20) == 1 && word(22) == 1 &&
          word(24) == 44100 && word(34) == 16 && word(40) == 2468,"calibration PCM16 mono header")
    var peak = 0
    for i in stride(from:44,to:wave.count,by:2) {
        peak = max(peak,abs(Int(Int16(truncatingIfNeeded:word(i)))))
    }
    check(word(44) == 0 && word(wave.count-2) == 0 && peak > 14000 && peak <= 14745,
          "calibration Hann envelope and peak limit")
    let revision = UUID()
    let output = Policy.Output(revision:revision,kind:"A2DP",uid:"Device A")
    check(output.accepts(output) && !output.accepts(nil) &&
          !output.accepts(.init(revision:revision,kind:"A2DP",uid:"Device B")) &&
          !output.accepts(.init(revision:revision,kind:"HFP",uid:"Device A")) &&
          !output.accepts(.init(revision:UUID(),kind:"A2DP",uid:"Device A")),
          "calibration rejects disconnected, switched, profile-changed and reconnected outputs")
}
checkBluetoothCalibrator895()


func checkPortraitDanmakuDraft() {
    let source = BulletWindow.Source(session:UUID(),key:"BV-P1",cid:7,offline:false,aid:91,scope:HistoryScope(primary:12))
    let draft = DanmakuComposerPolicy.Draft(text:"草稿",color:0x336699,size:18,mode:5,attention:true)
    let saved = DanmakuComposerPolicy.Saved(source:source,draft:draft)
    check(saved.restore(for:source) == draft,"reopening portrait input keeps its unsent message and style")
    let sent = draft.sentInPager
    check(!sent.ready && !sent.attention && sent.mode == 5 && sent.size == 18 && sent.color == 0x336699,
          "portrait success clears command and text only")
    let part = BulletWindow.Source(session:source.session,key:"BV-P2",cid:8,offline:false,aid:91,scope:source.scope)
    check(saved.restore(for:part) == DanmakuComposerPolicy.Draft(),"the next CID never inherits a portrait draft")
}
checkPortraitDanmakuDraft()

precondition(failedChecks == 0, "\(failedChecks) of \(checks) policy and model checks failed")
print("Passed \(checks) BiliPai policy and model checks.")
