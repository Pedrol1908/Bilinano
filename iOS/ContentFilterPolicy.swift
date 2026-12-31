// GPL-3.0 · BiliPaiFeedFilterPlugin, ContentFilterRules, VideoZoneCatalog,
// RecommendationBlockRules, LiveBlockRules. Local display decisions only.
import Foundation

final class ContentFilterPolicy:Sendable {
    enum Surface { case recommend,popular,rank,search,related,other,liveRecommend,live }
    static let storage = "contentFilter711"
    private struct Stored:Codable {
        let enabled:Bool
        let backup:ContentFilterBackup
    }
    // One coherent snapshot per projection. A change in another window must not
    // switch the matcher halfway through a list or a danmaku segment.
    private static let cache:NSCache<NSString,ContentFilterPolicy> = {
        let result = NSCache<NSString,ContentFilterPolicy>()
        result.countLimit = 3
        return result
    }()
    static let disabled = ContentFilterPolicy()
    let enabled:Bool
    let backup:ContentFilterBackup
    private var feed:ContentFilterBackup.Feed { backup.feedFilterConfig }
    private var shared:ContentFilterBackup.Shared { backup.sharedRules }
    private let blocked:Set<Int>
    private let rules:[Keyword]
    private let titles,zones:[NSRegularExpression]
    private let hashes,highlights:[String]
    let tagWords,zoneWords:[String]

    private init() {
        enabled = false
        backup = .init()
        blocked = []
        rules = []
        titles = []
        zones = []
        hashes = []
        highlights = []
        tagWords = []
        zoneWords = []
    }
    init(backup:ContentFilterBackup,enabled:Bool) throws {
        self.backup = backup
        self.enabled = enabled
        let cfg = backup.feedFilterConfig, common = backup.sharedRules
        blocked = Set(backup.blockedUsers.map(\.mid).filter { $0 > 0 })
        hashes = ContentFilterBackup.tokens(cfg.danmakuBlockedUserIds)
        highlights = ContentFilterBackup.tokens(cfg.danmakuHighlightKeywords)
        tagWords = enabled ? RelatedTagPolicy.keywords(cfg.banWordForTag) : []
        zoneWords = enabled && cfg.enableZoneFilter ? RelatedTagPolicy.keywords(cfg.banWordForZone) : []
        titles = try ContentFilterBackup.lines(common.videoTitlePattern).map { try Self.expression($0,"视频标题") }
        let checked = try ContentFilterBackup.lines(cfg.banWordForZone).map { try Self.expression($0,"视频分区") }
        zones = cfg.enableZoneFilter ? checked : []
        rules = try common.keywords.compactMap { try Keyword($0) }
    }
    static func encode(_ backup:ContentFilterBackup,enabled:Bool) throws -> String {
        let clean = try backup.checked()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(Stored(enabled:enabled,backup:clean))
        return String(decoding:data,as:UTF8.self)
    }
    static func decoded(_ raw:String) throws -> ContentFilterPolicy {
        guard !raw.isEmpty else { return .disabled }
        if let current = cache.object(forKey:raw as NSString) { return current }
        let stored = try JSONDecoder().decode(Stored.self,from:Data(raw.utf8))
        let result = try ContentFilterPolicy(backup:stored.backup,enabled:stored.enabled)
        cache.setObject(result,forKey:raw as NSString)
        return result
    }
    static func read(_ raw:String) -> ContentFilterPolicy {
        (try? decoded(raw)) ?? .disabled
    }
    static var current:ContentFilterPolicy { read(UserDefaults.standard.string(forKey:storage) ?? "") }

    private static func expression(_ raw:String,_ label:String) throws -> NSRegularExpression {
        guard !raw.isEmpty,!DanmakuPackPolicy.risky(raw),
              let value = try? NSRegularExpression(pattern:raw,options:.caseInsensitive) else {
            throw Failure("\(label)中的正则表达式无效、超过 240 字符或含高风险重复匹配")
        }
        return value
    }
    private static func matches(_ pattern:NSRegularExpression,_ text:String) -> Bool {
        pattern.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil
    }
    private static func contains(_ text:String,_ terms:[String]) -> Bool {
        !text.isEmpty && terms.contains { !$0.isEmpty && text.range(of:$0,options:.caseInsensitive) != nil }
    }
    private enum Keyword {
        case all([String])
        case regex(NSRegularExpression)
        init?(_ raw:String) throws {
            let token = raw.trimmed
            if token.lowercased().hasPrefix("regex:") {
                self = .regex(try ContentFilterPolicy.expression(String(token.dropFirst(6)).trimmed,"共享屏蔽词"))
            } else if token.hasPrefix("=") {
                let word = String(token.dropFirst()).trimmed
                guard !word.isEmpty else { return nil }
                let boundary = #"[\s,，。！？!?、/|｜·:：;；()（）\[\]【】《》「」"'“”~～\-—#]"#
                let escaped = NSRegularExpression.escapedPattern(for:word)
                self = .regex(try NSRegularExpression(pattern:"(?:^|\(boundary))\(escaped)(?=$|\(boundary))",
                                                       options:.caseInsensitive))
            } else {
                let parts = token.components(separatedBy:"+").map(\.trimmed).filter { !$0.isEmpty }
                guard !parts.isEmpty else { return nil }
                self = .all(parts)
            }
        }
        func matches(_ text:String) -> Bool {
            switch self {
            case .regex(let pattern):return ContentFilterPolicy.matches(pattern,text)
            case .all(let words):return words.allSatisfy { text.range(of:$0,options:.caseInsensitive) != nil }
            }
        }
    }
    private func hides(_ text:String,in scope:String) -> Bool {
        enabled && shared.scopes.contains(scope) && rules.contains { $0.matches(text) }
    }
    func hidesComment(text:String,mid:Int) -> Bool {
        blocked.contains(mid) || hides(text,in:"COMMENT")
    }
    func hidesDynamic(text:String,mid:Int) -> Bool {
        blocked.contains(mid) || hides(text,in:"DYNAMIC")
    }
    func isBlockedDanmakuUser(_ id:String) -> Bool {
        enabled && feed.enableDanmakuFilter && Self.contains(id.trimmed,hashes)
    }
    func hidesDanmaku(text:String,userID:String) -> Bool {
        guard enabled else { return false }
        if isBlockedDanmakuUser(userID) || hides(text,in:"DANMAKU") { return true }
        return feed.enableDanmakuFilter && Self.contains(text,shared.legacyDanmakuKeywords)
    }
    func highlightsDanmaku(_ text:String) -> Bool {
        enabled && feed.enableDanmakuHighlight && Self.contains(text,highlights)
    }

    // Keep plugin metadata alongside the original response. Do not infer paid
    // access from the title, or turn missing view/like counts into real zeros.
    static func videoFields(_ row:Wire) -> [String:String] {
        let badges = row["badges"].list.map { $0["text"].text.trimmed }
        let type = row.first("contentType","content_type").lowercased()
        let reason = row["rcmd_reason"]["content"].text.or(row.first("recommendationReason","rcmd_reason")).trimmed
        let followed = row["is_followed"].yes || row["isFollowed"].yes || ["已关注","新关注"].contains(reason)
        let course = row["is_lesson_video"].yes || row["is_pugv"].yes || ["ketang","cheese"].contains(type) ||
            badges.contains { $0 == "课堂" || $0 == "课程" }
        let paid = ["is_charging_arc","is_charge_video","is_upower_exclusive","is_upower_exclusive_with_qa"]
            .contains { row[$0].yes } || row["elec_arc_type"].int == 1 || row["charging_pay"]["level"].exists ||
            row["rights"]["ugc_pay"].int > 0 || row["rights"]["ugc_pay_preview"].int > 0 ||
            badges.contains { $0.contains("充电") }
        let count = row["stat"].first("view","play").or(row["play"].text)
        return ["filter.followed":followed ? "1":"0","filter.course":course ? "1":"0","filter.paid":paid ? "1":"0",
                "filter.type":type,"filter.view":Int(count).map { String($0) } ?? ""]
    }
    static func liveFields(_ row:Wire) -> [String:String] {
        ["filter.area":row.first("area_v2_name","area_name","areaName"),
         "filter.parent":row.first("area_v2_parent_name","parent_area_name","parentAreaName")]
    }
    private func follows(_ row:Media) -> Bool {
        feed.exemptFilterForFollowed && row.pluginFields?["filter.followed"] == "1"
    }
    func exemptFromTags(_ row:Media) -> Bool {
        !enabled || row.kind != .video || follows(row) || (row.mid > 0 && feed.whitelistMids[row.mid] != nil)
    }
    private func applies(_ surface:Surface) -> Bool {
        switch surface {
        case .popular:return feed.applyToHotVideos
        case .rank:return feed.applyToRankVideos
        case .search:return feed.applyToSearch
        default:return true
        }
    }
    func allows(_ row:Media,surface:Surface) -> Bool {
        guard row.kind == .video || row.kind == .live else { return true }
        if blocked.contains(row.mid) { return false }
        let fields = row.pluginFields ?? [:]
        if row.kind == .live {
            if Self.contains(row.title,shared.liveTitleBlocks) || Self.contains(row.name,shared.liveUpNameBlocks) { return false }
            if surface != .liveRecommend && surface != .recommend && shared.liveAreaBlocksRecommendOnly { return true }
            return !Self.contains(fields["filter.area"] ?? "",shared.liveAreaBlocks) &&
                !Self.contains(fields["filter.parent"] ?? "",shared.liveAreaBlocks)
        }
        if surface == .recommend && (Self.contains(row.title,shared.recommendationTitleBlocks) ||
                                    Self.contains(row.name,shared.recommendationUpNameBlocks)) { return false }
        guard enabled else { return true }
        if Self.contains(row.title,shared.adVideoKeywords) { return false }
        if row.mid > 0 && feed.whitelistMids[row.mid] != nil { return true }
        if surface == .recommend && follows(row) { return true }
        if hides(row.title,in:"VIDEO") { return false }
        guard applies(surface) else { return true }
        if feed.filterSponsored && Self.contains(row.title,Self.sponsored) { return false }
        if feed.filterClickbait && Self.contains(row.title,Self.clickbait) { return false }
        if feed.blockCourseVideos && fields["filter.course"] == "1" { return false }
        if feed.blockChargingVideos && fields["filter.paid"] == "1" { return false }
        if row.episode <= 0 && !["bangumi","picture"].contains(fields["filter.type"] ?? "") {
            if row.duration > 0 && row.duration < feed.minDurationForRcmd { return false }
            let views = fields["filter.view"].map { Int($0) ?? -1 } ?? row.views
            if views >= 0 {
                if views < feed.minPlayForRcmd { return false }
                if let likes = Int(fields["stat.like"] ?? ""),likes >= 0,feed.minLikeRatioForRecommend > 0 {
                    let actual = likes.multipliedFullWidth(by:100)
                    let target = views.multipliedFullWidth(by:feed.minLikeRatioForRecommend)
                    if actual.high < target.high || (actual.high == target.high && actual.low < target.low) { return false }
                }
            }
        }
        if titles.contains(where:{ Self.matches($0,row.title) }) { return false }
        return zones.isEmpty || !blocksZone(Self.zoneNames(row))
    }
    func blocksZone(_ names:[String]) -> Bool {
        enabled && names.contains { name in !name.isEmpty && zones.contains { Self.matches($0,name) } }
    }
    static func zoneNames(_ row:Media) -> [String] {
        let fields = row.pluginFields ?? [:]
        return zoneNames(tid:Int(fields["tid"] ?? "") ?? 0,name:fields["tname"] ?? "")
    }
    static func zoneNames(tid:Int,name:String) -> [String] {
        var names = catalog[tid] ?? []
        if !name.trimmed.isEmpty,!names.contains(name.trimmed) { names.append(name.trimmed) }
        return names
    }
    private static let sponsored = [
        "商业合作","恰饭","推广","广告","赞助","植入","合作推广","品牌合作","本期合作","本视频由",
        "官方活动","官方推荐","平台活动","创作激励","淘宝","天猫","京东","拼多多","双十一","双11",
        "优惠券","领券","限时优惠","好物推荐","种草","新游推荐","游戏推广","首发","公测","不删档"
    ]
    private static let clickbait = [
        "震惊","惊呆了","太厉害了","绝了","离谱","疯了","价值几万","价值百万","价值千万","一定要看","必看",
        "看哭了","泪目","破防了","DNA动了","YYDS","封神","炸裂","神作","预定年度","史诗级","99%的人不知道",
        "你一定不知道","居然是这样","原来是这样","真相了","曝光","揭秘","独家"
    ]
    private static let catalog:[Int:[String]] = [
        1:["动画"], 13:["番剧"], 167:["国创"],
        3:["音乐"], 129:["舞蹈"], 4:["游戏"],
        36:["知识"], 188:["科技"], 234:["运动"],
        223:["汽车"], 160:["生活"], 211:["美食"],
        217:["动物圈"], 119:["鬼畜"], 155:["时尚"],
        202:["资讯"], 5:["娱乐"], 181:["影视"],
        177:["纪录片"], 23:["电影"], 11:["电视剧"],
        24:["动画","MAD·AMV"], 25:["动画","MMD·3D"], 47:["动画","短片·手书"],
        257:["动画","配音"], 210:["动画","手办·模玩"], 86:["动画","特摄"],
        253:["动画","动漫杂谈"], 27:["动画","综合"], 33:["番剧","连载动画"],
        32:["番剧","完结动画"], 51:["番剧","资讯"], 152:["番剧","官方延伸"],
        153:["国创","国产动画"], 168:["国创","国产原创相关"], 169:["国创","布袋戏"],
        195:["国创","动态漫·广播剧"], 170:["国创","资讯"], 28:["音乐","原创音乐"],
        31:["音乐","翻唱"], 30:["音乐","VOCALOID·UTAU"], 59:["音乐","演奏"],
        193:["音乐","MV"], 29:["音乐","音乐现场"], 130:["音乐","音乐综合"],
        243:["音乐","乐评盘点"], 244:["音乐","音乐教学"], 266:["音乐","AI音乐"],
        265:["音乐","电台"], 20:["舞蹈","宅舞"], 198:["舞蹈","街舞"],
        199:["舞蹈","明星舞蹈"], 200:["舞蹈","国风舞蹈"], 255:["舞蹈","手势·网红舞"],
        154:["舞蹈","舞蹈综合"], 156:["舞蹈","舞蹈教程"], 17:["游戏","单机游戏"],
        171:["游戏","电子竞技"], 172:["游戏","手机游戏"], 65:["游戏","网络游戏"],
        173:["游戏","桌游棋牌"], 121:["游戏","GMV"], 136:["游戏","音游"],
        19:["游戏","Mugen"], 201:["知识","科学科普"], 124:["知识","社科·法律·心理"],
        228:["知识","人文历史"], 207:["知识","财经商业"], 208:["知识","校园学习"],
        209:["知识","职业职场"], 229:["知识","设计·创意"], 122:["知识","野生技能协会"],
        95:["科技","数码"], 230:["科技","软件应用"], 231:["科技","计算机技术"],
        232:["科技","科工机械"], 233:["科技","极客DIY"], 235:["运动","篮球"],
        249:["运动","足球"], 164:["运动","健身"], 236:["运动","竞技体育"],
        237:["运动","运动文化"], 238:["运动","运动综合"], 258:["汽车","汽车知识科普"],
        245:["汽车","赛车"], 246:["汽车","改装玩车"], 247:["汽车","新能源车"],
        248:["汽车","房车"], 240:["汽车","摩托车"], 227:["汽车","购车攻略"],
        176:["汽车","汽车生活"], 138:["生活","搞笑"], 254:["生活","亲子"],
        250:["生活","出行"], 251:["生活","三农"], 239:["生活","家居房产"],
        161:["生活","手工"], 162:["生活","绘画"], 21:["生活","日常"],
        76:["美食","美食制作"], 212:["美食","美食侦探"], 213:["美食","美食测评"],
        214:["美食","田园美食"], 215:["美食","美食记录"], 218:["动物圈","喵星人"],
        219:["动物圈","汪星人"], 222:["动物圈","小宠异宠"], 221:["动物圈","野生动物"],
        220:["动物圈","动物二创"], 75:["动物圈","动物综合"], 22:["鬼畜","鬼畜调教"],
        26:["鬼畜","音MAD"], 126:["鬼畜","人力VOCALOID"], 216:["鬼畜","鬼畜剧场"],
        127:["鬼畜","教程演示"], 157:["时尚","美妆护肤"], 252:["时尚","仿妆cos"],
        158:["时尚","穿搭"], 159:["时尚","时尚潮流"], 203:["资讯","热点"],
        204:["资讯","环球"], 205:["资讯","社会"], 206:["资讯","综合"],
        71:["娱乐","综艺"], 241:["娱乐","娱乐杂谈"], 242:["娱乐","粉丝创作"],
        137:["娱乐","明星综合"], 182:["影视","影视杂谈"], 183:["影视","影视剪辑"],
        260:["影视","影视整活"], 259:["影视","AI影像"], 85:["影视","小剧场"],
        184:["影视","预告·资讯"]
    ]
}
