// GPL-3.0 · SearchVideoFilterPolicy: order, duration, zone and publish-time filters.
import Foundation

enum SearchPubTime: String, CaseIterable, Hashable, Sendable {
    case all, day, week, halfYear, custom

    var label: String {
        switch self {
        case .all: return "不限"
        case .day: return "最近一天"
        case .week: return "最近一周"
        case .halfYear: return "最近半年"
        case .custom: return "自定义"
        }
    }

    // Days back from today; custom carries its own range.
    var daysBack: Int? {
        switch self {
        case .day: return 0
        case .week: return 6
        case .halfYear: return 179
        case .all, .custom: return nil
        }
    }
}

struct SearchPubTimeRange: Equatable, Sendable {
    var begin: Int?
    var end: Int?
}

enum SearchFilters {
    // resolveSearchVideoZoneOptions, in upstream order with the upstream tids.
    static let zones: [(Int, String)] = [
        (0, "全部"), (1, "动画"), (13, "番剧"), (167, "国创"), (3, "音乐"), (129, "舞蹈"),
        (4, "游戏"), (36, "知识"), (188, "科技"), (234, "运动"), (223, "汽车"), (160, "生活"),
        (221, "美食"), (217, "动物"), (119, "鬼畜"), (115, "时尚"), (202, "资讯"), (5, "娱乐"),
        (181, "影视"), (177, "记录"), (23, "电影"), (11, "电视"),
    ]

    // resolveSearchVideoOrderOptions: totalrank, click, pubdate, dm, stow, scores.
    static let orders: [(String, String)] = [
        ("", "默认排序"), ("click", "播放多"), ("pubdate", "新发布"),
        ("dm", "弹幕多"), ("stow", "收藏多"), ("scores", "评论多"),
    ]

    // SearchDuration: the value is the duration request parameter.
    static let durations: [(Int, String)] = [
        (0, "全部时长"), (1, "0-10分钟"), (2, "10-30分钟"), (3, "30-60分钟"), (4, "60分钟+"),
    ]

    static func zoneLabel(_ tid: Int) -> String {
        if let hit = zones.first(where: { $0.0 == tid }) { return hit.1 }
        return tid == 0 ? "全部" : "分区" + String(tid)
    }

    static func orderLabel(_ order: String) -> String {
        orders.first(where: { $0.0 == order })?.1 ?? "默认排序"
    }

    static func durationLabel(_ value: Int) -> String {
        durations.first(where: { $0.0 == value })?.1 ?? "全部时长"
    }

    // resolveSearchPubTimeRange: end is today 23:59:59, begin is N days back at 00:00.
    static func pubTimeRange(_ type: SearchPubTime, now: Date = Date(),
                             customBegin: Int? = nil, customEnd: Int? = nil) -> SearchPubTimeRange {
        if type == .all { return SearchPubTimeRange(begin: nil, end: nil) }
        if type == .custom { return SearchPubTimeRange(begin: customBegin, end: customEnd) }
        let calendar = Calendar.current
        let endOfDay = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now
        let days = type.daysBack ?? 0
        let startOfDay = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -days, to: now) ?? now)
        return SearchPubTimeRange(begin: Int(startOfDay.timeIntervalSince1970),
                                  end: Int(endOfDay.timeIntervalSince1970))
    }

    // resolveSearchDurationSelection: only one duration is kept; all means none.
    static func durationSelection(_ selected: Int) -> Set<Int> {
        selected == 0 ? [] : [selected]
    }

    static func selectedDuration(_ durations: Set<Int>) -> Int {
        if durations.isEmpty || durations.contains(0) { return 0 }
        return durations.first(where: { $0 != 0 }) ?? 0
    }

    // hasActiveSearchVideoFilters
    static func hasActive(durations: Set<Int>, tid: Int, pubTime: SearchPubTime) -> Bool {
        !durations.isEmpty || tid != 0 || pubTime != .all
    }

    // resolveSearchLandingSectionOrder: trending, history, discover.
    static let landingSections = ["热门", "历史", "发现"]
}
