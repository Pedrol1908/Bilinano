// GPL-3.0 · SponsorBlockInsightPolicy, SponsorBlockInsightStore
import Foundation

enum SponsorInsight {
    struct Record:Codable,Identifiable,Equatable,Sendable {
        let segment,title,bv,cover,author,avatar,category:String
        let cid,mid,start,end,stamp:Int
        let automatic:Bool
        var id:String { "\(stamp):" + segment }
        var videoKey:String { bv.trimmed.or("cid:\(cid)") }
        var authorKey:String { mid > 0 ? "mid:\(mid)" : "name:" + author }
        var saved:Int { max(0,end-max(0,start)) }
        var displayTitle:String { title.trimmed.or(videoKey) }
        var displayAuthor:String { author.trimmed.or("未知 UP 主") }
        var trigger:String { automatic ? "自动跳过" : "手动跳过" }
        init(item:Media,row:SponsorSegment,automatic:Bool,stamp:Int) {
            self.stamp = stamp
            self.automatic = automatic
            segment = row.identity
            title = item.title
            bv = item.bv
            cover = item.cover
            author = item.name
            avatar = item.avatar
            category = row.title.trimmed.or("可跳过片段")
            cid = item.cid
            mid = item.mid
            start = max(0,row.startMs)
            end = max(0,row.endMs)
        }
    }
    static func latest(_ records:[Record]) -> [Record] {
        var seen = Set<String>()
        return Array(records.filter { $0.start >= 0 && $0.end >= 0 && $0.end <= Int.max/100 &&
            $0.stamp >= 0 && seen.insert($0.id).inserted }.sorted { $0.stamp > $1.stamp }.prefix(100))
    }
    static func duration(_ ms:Int) -> String {
        let seconds = max(0,ms)/1000
        if seconds < 60 { return "\(seconds) 秒" }
        return "\(seconds/60) 分" + (seconds%60 == 0 ? "" : String(format:" %02d 秒",seconds%60))
    }
    struct Daily:Equatable,Sendable {
        static let defaultPrefix = "今日空降助手已帮你节省"
        let title,body:String
        static func text(_ prefix:String?,count:Int,saved:Int) -> String {
            let head = (prefix ?? "").trimmed.or(defaultPrefix)
            return String(head.prefix(80)) + " \(count) 次，累计 " + duration(saved)
        }
        static func example(_ prefix:String?) -> Self {
            Self(title:"空降助手测试通知",body:text(prefix,count:1,saved:30_000))
        }
        static func notification(config:SponsorBlockConfig,summary:Summary) -> Self? {
            guard config.dailySummaryNotificationEnabled == true,summary.today.count > 0 else { return nil }
            return Self(title:"空降助手今日汇总",body:text(config.dailySummaryNotificationPrefix,
                                                  count:summary.today.count,saved:summary.today.saved))
        }
        static func minute(_ value:Int?) -> Int { min(1439,max(0,value ?? 21*60)) }
        static func date(_ value:Int?,now:Date,calendar:Calendar = .current) -> Date? {
            let time = minute(value)
            guard let target = calendar.date(bySettingHour:time/60,minute:time%60,second:0,of:now),
                  target > now,calendar.isDate(target,inSameDayAs:now) else { return nil }
            return target
        }
    }
    struct Stat:Identifiable {
        let id:String
        let count,videos,saved:Int
        init(_ name:String,_ rows:[Record]) {
            id = name
            count = rows.count
            videos = Set(rows.map(\.videoKey)).count
            saved = rows.reduce(0) { $0+$1.saved }
        }
        var line:String { "\(id)  \(count) 次 · \(videos) 个视频 · \(duration(saved))" }
    }
    struct Summary {
        let total,today:Stat
        let periods:[Stat]
        let authors:Int
        let topVideo,topAuthor:(row:Record,stat:Stat)?
        let recent:[Record]
        init(_ records:[Record],now:Date = Date(),calendar:Calendar = .current) {
            let rows = latest(records)
            let upper = Int(now.timeIntervalSince1970*1000)
            let todayStart = calendar.startOfDay(for:now)
            let lower = Int(todayStart.timeIntervalSince1970*1000)
            let previous = Int((calendar.date(byAdding:.day,value:-1,to:todayStart) ?? todayStart).timeIntervalSince1970*1000)
            total = Stat("累计",rows)
            today = Stat("今天",rows.filter { $0.stamp >= lower && $0.stamp <= upper })
            recent = Array(rows.prefix(5))
            authors = Set(rows.map(\.authorKey)).count
            var list = [Stat("昨天",rows.filter { $0.stamp >= previous && $0.stamp < lower })]
            for (label,days) in [("近一周",7),("近一月",30),("近一年",365)] {
                let start = upper-days*86_400_000
                list.append(Stat(label,rows.filter { (start...upper).contains($0.stamp) }))
            }
            periods = list
            func top(_ key:KeyPath<Record,String>) -> (Record,Stat)? {
                let groups = Dictionary(grouping:rows,by:{ $0[keyPath:key] })
                let best = groups.values.max { a,b in
                    if a.count == b.count { return (a.first?.stamp ?? 0) < (b.first?.stamp ?? 0) }
                    return a.count < b.count
                }
                guard let best,let first = best.first else { return nil }
                return (first,Stat("",best))
            }
            topVideo = top(\.videoKey)
            topAuthor = top(\.authorKey)
        }
        var share:String {
            var lines = ["BiliPai 空降助手统计","累计跳过 \(total.count) 次，节省 \(duration(total.saved))"]
            lines += periods.map(\.line)
            if let topVideo { lines.append("最常跳过的视频  \(topVideo.row.displayTitle)（\(topVideo.stat.count) 次）") }
            if let topAuthor { lines.append("最常命中的 UP 主  \(topAuthor.row.displayAuthor)（\(topAuthor.stat.count) 次，\(topAuthor.stat.videos) 个视频）") }
            return lines.joined(separator:"\n")
        }
    }
}
