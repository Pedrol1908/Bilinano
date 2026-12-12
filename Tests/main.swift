import Foundation

var checks = 0
func check(_ test: @autoclosure () -> Bool, _ reason: String) {
    precondition(test(), reason)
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
    "audio":[["bandwidth":50, "baseUrl":"https://example.org/a1"],["bandwidth":90, "base_url":"https://example.org/a2"]]]]))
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
print("Passed \(checks) BiliPai policy and model checks.")
