// GPL-3.0 · VideoHistoryReportFields, HistoryPaginationPolicy and PersonalRecapPolicy.
import Foundation

enum VideoReport {
    static func parameters(_ item: Media, position: Double, duration: Double, start: Int,
                           now: Int = Int(Date.now.timeIntervalSince1970)) -> [String:String]? {
        guard item.kind == .video, item.episode == 0, item.aid > 0, item.cid > 0,
              duration >= 1, duration < Double(Int.max), position.isFinite, position >= 1 else { return nil }
        return ["aid":String(item.aid),"cid":String(item.cid),"source":"player-old","duration":String(Int(duration)),
                "progress":position+5 >= duration ? "-1" : String(Int(position)),"type":"3","device_ts":String(now),
                "start_ts":String(start),"scene":"front"]
    }
    static func page(_ data: Wire) -> Batch<Media> {
        let raw = data["list"].list
        let cursor = data["cursor"]
        let next = ["max":cursor["max"].text,"view_at":cursor["view_at"].text,"business":cursor["business"].text]
        let canLoad = !raw.isEmpty && (cursor["view_at"].int > 0 || cursor["max"].int > 0)
        return Batch(items:raw.compactMap { Media($0) }, next:canLoad ? next : nil)
    }
}
struct WatchRecap {
    let count, seconds, completed: Int
    let creators: [(name:String,count:Int)]
    init(_ rows: [Media], days: Int, now: Int = Int(Date.now.timeIntervalSince1970)) {
        let filtered = rows.filter { days <= 0 || $0.viewedAt >= now-days*86400 }
        count = filtered.count
        completed = filtered.filter { $0.progress == -1 || ($0.duration > 0 && Double($0.progress) >= Double($0.duration) * Pai.complete) }.count
        seconds = filtered.reduce(0) { total, row in
            let length = min(864000, max(0,row.duration))
            return total + (row.progress == -1 ? length : min(length, max(0,row.progress)))
        }
        let groups = Dictionary(grouping:filtered.filter { !$0.name.isEmpty },by: \.name)
        creators = groups.map { (name:$0.key,count:$0.value.count) }.sorted { a,b in
            if a.count == b.count { return a.name < b.name }
            return a.count > b.count
        }
    }
}
struct BulletFilter {
    let keywords: [String]
    let hideTop, hideBottom, hideScroll, hideColor: Bool
    init(_ words: String, top: Bool, bottom: Bool, scroll: Bool, color: Bool) {
        keywords = words.components(separatedBy:CharacterSet(charactersIn:"\n,，")).map(\.trimmed).filter { !$0.isEmpty }
        hideTop = top; hideBottom = bottom; hideScroll = scroll; hideColor = color
    }
    func allows(_ row: Bullet) -> Bool {
        if hideTop && row.mode == 5 || hideBottom && row.mode == 4 || hideScroll && row.mode <= 3 { return false }
        if hideColor && row.color != 0xFFFFFF { return false }
        return !keywords.contains { row.text.localizedCaseInsensitiveContains($0) }
    }
}
struct LiveLine: Identifiable {
    let id, username, text: String
    init?(_ row: Wire) {
        username = row["user"]["base"]["name"].text.or(row.first("nickname","uname"))
        text = row.first("text","message")
        guard !text.isEmpty else { return nil }
        id = row.first("id_str","id").or(row["timeline"].text + username + text)
    }
}
