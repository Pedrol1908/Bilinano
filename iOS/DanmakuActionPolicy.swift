// GPL-3.0 · ApiClient, DanmakuRepository, DanmakuThumbupResponse,
// DanmakuContextMenu, DanmakuReportForm, DanmakuManager and VideoPlaybackViewModel.
import Foundation
import CoreFoundation

struct DanmakuActionTarget:Equatable,Sendable {
    let source:BulletWindow.Source
    let scope:HistoryScope
    let dmid:String
    let mine:Bool
    let sender:String?
    let senderRule:String?

    init?(row:Bullet,source:BulletWindow.Source,scope:HistoryScope) {
        guard source.scope == scope,scope.primary > 0,source.cid > 0,!source.key.isEmpty,!source.offline,
              let value = Int64(row.id),value > 0,String(value) == row.id else { return nil }
        self.source = source
        self.scope = scope
        dmid = row.id
        // Neither a creator badge nor a numeric midHash is ownership.
        // A stale local echo cannot become another account's report target.
        if row.localMID != nil,!row.mine(scope.primary) { return nil }
        mine = row.mine(scope.primary)
        let hash = row.userID.trimmed
        let valid = !hash.isEmpty && hash.utf8.count <= 64 &&
            hash.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
        let rule = valid ? DanmakuInteractionPolicy.sender(row,mid:scope.primary) : nil
        senderRule = rule
        sender = rule == nil ? nil : hash
    }
    var lockKey:String { "\(scope.primary):\(source.cid):\(dmid)" }
}

struct DanmakuVote:Equatable,Sendable {
    let count:Int
    let liked:Bool
    init(count:Int,liked:Bool) {
        self.count = max(0,count)
        self.liked = liked
    }
    init?(data:Wire,dmid:String) {
        let entry = data[dmid]
        guard let fields = entry.valueMap,
              !entry["id_str"].exists || entry["id_str"].text == dmid else { return nil }
        func number(_ key:String) -> Int? {
            guard let raw = fields[key] else { return nil }
            if let value = raw as? NSNumber,CFGetTypeID(value) == CFBooleanGetTypeID() { return nil }
            return Int(entry[key].text)
        }
        guard let count = number("likes"),let flag = number("user_like"),(0...1).contains(flag) else { return nil }
        self.init(count:count,liked:flag == 1)
    }
    func confirming(_ value:Bool) -> Self {
        guard value != liked else { return self }
        let next = value ? min(Int.max-1,count)+1 : max(0,count-1)
        return Self(count:next,liked:value)
    }
}

struct DanmakuReport:Equatable,Sendable {
    static let reasons:[(id:Int,label:String)] = [
        (1,"违法违禁"),(2,"色情低俗"),(3,"赌博诈骗"),(4,"人身攻击"),(5,"侵犯隐私"),(6,"垃圾广告"),
        (7,"引战"),(8,"剧透"),(9,"恶意刷屏"),(10,"视频无关"),(12,"青少年不良信息"),(13,"违法信息外链"),(11,"其它")
    ]
    let reason:Int
    let title:String
    let explanation:String
    init?(reason:Int,explanation:String) {
        guard let choice = Self.reasons.first(where:{ $0.id == reason }),
              reason != 11 || !explanation.trimmed.isEmpty else { return nil }
        self.reason = reason
        title = choice.label
        // The explanation field is visible only for Other. Never submit text
        // from a discarded choice when the user changes the reason.
        self.explanation = reason == 11 ? explanation.trimmed : ""
    }
}

enum DanmakuAction:Equatable,Sendable {
    case stats,like(Bool),report(DanmakuReport),recall,blockSender
    enum Result:Equatable,Sendable {
        case stats(DanmakuVote),liked(Bool),existingLike(Bool),reported,recalled(String),blocked
    }
    static func permitsFollowUp(after error:Error) -> Bool {
        // An independent block choice can still be applied locally. A denied
        // or cancelled report cannot trigger a second network submission.
        !Danmaku.stopRequests(error) && (error as? Failure)?.code != -111
    }
    static func preview(_ text:String) -> String {
        let value = text.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        return String(value.prefix(15)) + (value.count > 15 ? "..." : "")
    }
    func request(_ target:DanmakuActionTarget) throws -> (Endpoint,[String:String]) {
        let endpoint:Endpoint
        let fields:[String:String]
        let path:String
        let cid = String(target.source.cid),dmid = target.dmid
        switch self {
        case .stats:
            endpoint = .getDanmakuThumbupStats
            path = "x/v2/dm/thumbup/stats"
            fields = ["oid":cid,"ids":dmid]
        case .like(let enabled):
            endpoint = .likeDanmaku
            path = "x/v2/dm/thumbup/add"
            fields = ["oid":cid,"dmid":dmid,"op":enabled ? "1" : "2","platform":"web_player",
                      "polaris_app_id":"100","polaris_platform":"5","spmid":"333.788.0.0","from_spmid":"333.788.0.0",
                      "statistics":#"{"appId":100,"platform":5,"abtest":"","version":""}"#]
        case .report(let form):
            guard !target.mine else { throw Failure("不能举报自己的弹幕") }
            endpoint = .reportDanmaku
            path = "x/dm/report/add"
            fields = ["cid":cid,"dmid":dmid,"reason":String(form.reason),"content":form.explanation]
        case .recall:
            guard target.mine else { throw Failure("只能撤回自己的弹幕") }
            endpoint = .recallDanmaku
            path = "x/dm/recall"
            fields = ["cid":cid,"dmid":dmid]
        case .blockSender:
            guard !target.mine,let sender = target.sender else { throw Failure("无法确认弹幕发送者") }
            endpoint = .addDanmakuFilterRule
            path = "x/dm/filter/user/add"
            fields = ["type":"2","filter":sender]
        }
        guard endpoint.post == (self != .stats),endpoint.url == "https://api.bilibili.com/" + path else {
            throw Failure("弹幕互动接口发生变化")
        }
        return (endpoint,fields)
    }
    func result(_ root:Wire,for target:DanmakuActionTarget) throws -> Result {
        guard let code = VideoMutation.responseCode(root) else { throw Failure("无法确认弹幕操作结果") }
        if case .like = self {
            if code == 65006 { return .existingLike(true) }
            if code == 65004 { return .existingLike(false) }
        }
        guard code == 0 else {
            let message:String
            switch code {
            case -101: message = "请先登录"
            case -111: message = "鉴权失败，请重新登录"
            case -400: message = "弹幕操作参数错误"
            case -352,-412: message = "请先在哔哩哔哩官方页面完成验证"
            case 36301 where self == .recall: message = "今天的撤回次数已用完"
            case 36302 where self == .recall: message = "弹幕发送已超过 2 分钟，无法撤回"
            case 36303 where self == .recall: message = "该弹幕无法撤回"
            default: message = String(root.first("message","msg").trimmed.prefix(140)).or("弹幕操作未完成")
            }
            throw Failure("\(message)（\(code)）",code)
        }
        switch self {
        case .stats:
            guard let vote = DanmakuVote(data:root["data"],dmid:target.dmid) else { throw Failure("未查到这条弹幕的点赞状态") }
            return .stats(vote)
        case .like(let value): return .liked(value)
        case .report: return .reported
        case .recall:
            let text = String(root["message"].text.trimmed.prefix(140))
            return .recalled(text.isEmpty || text == "0" ? "已撤回弹幕" : text)
        case .blockSender:
            let data = root["data"]
            guard let sender = target.sender,data["type"].text == "2",data["filter"].text == sender,
                  let id = data["id"].actionCount.intValue,id > 0,
                  String(id) == data["id"].text else { throw Failure("无法确认云端屏蔽结果") }
            return .blocked
        }
    }
}
