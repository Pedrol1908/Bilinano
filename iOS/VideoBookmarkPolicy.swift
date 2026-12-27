// BiliPai official.cookbook.video_bookmarks 1.0.0 (MIT), adapted for Bilinano.
import Foundation

enum VideoBookmarkPolicy {
    static let tags = ["重点","灵感","待复盘","踩坑"]
    static let maxItems = 50
    static let maxVideos = 60
    static let maxNote = 300
    static var nowMS:Int { Int(Date().timeIntervalSince1970 * 1000) }

    // A queued tap must not survive disable + re-enable. Existing installations
    // have an empty revision until the first deliberate switch of the option.
    struct Authorization:Equatable,Sendable {
        static let revisionKey = "bookmarks.authorizationRevision"
        static let linksKey = "bookmarks.linksRevision"
        let enabled:Bool
        let revision:String
        static var live:Self {
            Self(enabled:UserDefaults.standard.bool(forKey:"bookmarks.enabled"),
                 revision:UserDefaults.standard.string(forKey:revisionKey) ?? "")
        }
        static var linkRevision:String { UserDefaults.standard.string(forKey:linksKey) ?? "" }
        func allows(_ live:Self) -> Bool { enabled && self == live }
    }

    enum Issue:LocalizedError,Equatable {
        case noVideo,emptyNote,invalidTime,full,missing,invalidRecord,stale
        var errorDescription:String? {
            switch self {
            case .noVideo:return "未获取到当前视频信息，无法记书签。"
            case .emptyNote:return "笔记内容不能为空。"
            case .invalidTime:return "时间格式无效，请输入 01:25、1:02:10、1 分 25 秒或纯秒数 85。"
            case .full:return "单个视频最多保存 50 条书签，请先清理旧条目。"
            case .missing:return "该书签已不存在。"
            case .invalidRecord:return "书签数据不完整，请保留原文件并重新读取。"
            case .stale:return "书签已在其他页面更新。请先复制未保存的草稿，重新打开后再修改。"
            }
        }
    }

    // A menu can still be open when another window edits or deletes the
    // target. A new revision must never be paired with an old menu item.
    static func canOpen(_ item:Item?,in record:Record?,presented:UUID?,current:UUID?) -> Bool {
        guard presented == current else { return false }
        guard let item else { return true }
        return record?.items.contains(item) == true
    }

    // buildItemDetailSheet captures the original item when it constructs
    // seekSec and copyText. Unsubmitted form fields are never an action payload.
    enum DetailAction { case jump,copy }
    enum DetailResult:Equatable { case seek(Int),markdown(String) }
    static func detail(_ action:DetailAction,item:Item,record:Record,bvid:String,
                       presented:UUID,current:UUID,links:Bool) throws -> DetailResult {
        guard !bvid.isEmpty,record.bvid == bvid,
              canOpen(item,in:record,presented:presented,current:current) else { throw Issue.stale }
        switch action {
        case .jump:return .seek(item.timeSec)
        case .copy:return .markdown(record.markdown(item,includeURL:links))
        }
    }

    // The cookbook writes "v:" + bvid independently of "index_v1". Only
    // open editors need a per-video generation. Keep it out of both the
    // archive and the webhook, including after the last note is deleted.
    final class Edition:Sendable {
        let id = UUID()
    }
    struct Editors {
        private struct Reader { weak var edition:Edition? }
        private var readers:[String:Reader] = [:]
        private(set) var archive:UUID?

        mutating func open(_ bvid:String,at revision:UUID?) -> Edition {
            // An unknown disk generation cannot be attributed to a specific
            // BV. Invalidate all readers in that case, including empty ones.
            if archive != revision {
                readers.removeAll()
                archive = revision
            }
            if let existing = readers[bvid]?.edition { return existing }
            readers = readers.filter { $0.value.edition != nil }
            let edition = Edition()
            readers[bvid] = Reader(edition:edition)
            return edition
        }
        mutating func committed(_ bvid:String,from old:UUID?,to next:UUID) -> Edition {
            if archive != old { readers.removeAll() }
            readers[bvid] = nil
            archive = next
            return open(bvid,at:next)
        }
        func owns(_ edition:Edition,for bvid:String) -> Bool {
            readers[bvid]?.edition === edition
        }
        func authorize(_ change:Change,editing edition:Edition?) throws -> Change {
            // Clear confirmations retain their exact archive revision. Quick
            // marks are still merged by the archive with its latest record.
            guard let edition else { return change }
            guard case .replace(let record,_) = change,owns(edition,for:record.bvid) else { throw Issue.stale }
            // Other videos may have changed. The archive must still compare
            // its on-disk generation before replacing this video's record.
            return .replace(record,expected:archive)
        }
    }

    enum Change:Sendable {
        case replace(Record,expected:UUID?)
        case quick(Record,positionMS:Int,tag:String)
        var bvid:String {
            switch self {
            case .replace(let next,_),.quick(let next,_,_):return next.bvid
            }
        }
        // Quick marks are relative to the latest durable record, even when
        // two taps queue together. Forms and clear requests are conditional
        // replacements and must never be rebased onto a different revision.
        func apply(to existing:Record?,revision:UUID?,now:Int = VideoBookmarkPolicy.nowMS) throws
            -> (record:Record,notice:String?) {
            guard existing == nil || existing?.bvid == bvid else { throw Issue.invalidRecord }
            switch self {
            case .replace(let next,let expected):
                guard expected == revision else { throw Issue.stale }
                return (next,nil)
            case .quick(let context,let ms,let tag):
                guard ms >= 0 else { throw Issue.invalidTime }
                var record = existing ?? Record(bvid:bvid,now:now)
                record.refresh(title:context.title,ownerName:context.ownerName,url:context.url)
                let text = try record.quick(positionMS:ms,tag:tag,now:now)
                return (record,text)
            }
        }
    }

    // JavaScript slice counts UTF-16 units. Keep grapheme clusters intact.
    static func limited(_ text:String,to limit:Int = maxNote) -> String {
        guard limit > 0 else { return "" }
        guard text.utf16.count > limit else { return text }
        var remaining = limit
        for index in text.indices {
            let length = text[index].utf16.count
            if length > remaining { return String(text[..<index]) }
            remaining -= length
        }
        return text
    }
    private static func trim(_ text:String) -> String {
        text.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}")))
    }
    static func format(_ seconds:Int) -> String {
        let safe = max(0,seconds)
        let h = safe / 3600, m = safe / 60 % 60, s = safe % 60
        func padded(_ n:Int) -> String { (n < 10 ? "0" : "") + String(n) }
        return (h == 0 ? "" : String(h) + ":") + padded(m) + ":" + padded(s)
    }
    static func parseTime(_ raw:String) -> Int? {
        let text = trim(raw)
        if text.isEmpty { return 0 }
        func number(_ input:String,_ width:Int) -> Int? {
            guard (1...width).contains(input.utf8.count),
                  input.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(input)
        }
        // The 86,400 ceiling belongs to the pure-seconds form only.
        let plain = text.hasSuffix("s") || text.hasSuffix("S") ? String(text.dropLast()) : text
        if let seconds = number(plain,5) { return seconds <= 86_400 ? seconds : nil }
        if text.contains("分") {
            let chinese = text.hasSuffix("秒") ? String(text.dropLast()) : text
            let fields = chinese.components(separatedBy:"分")
            guard fields.count == 2,let m = number(trim(fields[0]),3),
                  let s = number(trim(fields[1]),2),s < 60 else { return nil }
            return m * 60 + s
        }
        let fields = text.replacingOccurrences(of:"：",with:":").components(separatedBy:":")
        guard fields.count == 2 || fields.count == 3,let a = number(fields[0],3),
              let b = number(fields[1],3),b < 60 else { return nil }
        if fields.count == 2 { return a * 60 + b }
        guard let c = number(fields[2],3),c < 60 else { return nil }
        return a * 3600 + b * 60 + c
    }

    struct Item:Identifiable,Codable,Equatable,Sendable {
        let id:String
        var timeSec:Int
        var tag:String
        var note:String
        let createdAt:Int
        var updatedAt:Int? = nil
        var label:String {
            (tag.isEmpty ? "" : "[" + tag + "] ") + VideoBookmarkPolicy.limited(note,to:22)
        }
        func hasChanges(time:String,tag:String,note:String) -> Bool {
            time != VideoBookmarkPolicy.format(timeSec) || tag != self.tag || !note.utf8.elementsEqual(self.note.utf8)
        }
    }
    struct IndexEntry:Identifiable,Codable,Equatable,Sendable {
        let bvid,title,ownerName:String
        let count,updatedAt:Int
        var id:String { bvid }
        var subtitle:String { ownerName.isEmpty ? bvid : ownerName + " · " + bvid }
    }
    struct Record:Identifiable,Codable,Equatable,Sendable {
        private typealias Policy = VideoBookmarkPolicy
        let bvid:String
        private(set) var title,ownerName,url:String
        private(set) var updatedAt:Int
        private(set) var items:[Item] = []
        var id:String { bvid }

        init(bvid:String,title:String = "",ownerName:String = "",url:String = "",
             now:Int = VideoBookmarkPolicy.nowMS) {
            let bv = Policy.trim(bvid)
            self.bvid = bv
            self.title = title.isEmpty ? bv : title
            self.ownerName = ownerName
            self.url = url.isEmpty ? "https://www.bilibili.com/video/" + bv : url
            updatedAt = now
        }
        init(from decoder:Decoder) throws {
            let box = try decoder.container(keyedBy:CodingKeys.self)
            bvid = try box.decode(String.self,forKey:.bvid)
            title = try box.decode(String.self,forKey:.title)
            ownerName = try box.decode(String.self,forKey:.ownerName)
            url = try box.decode(String.self,forKey:.url)
            updatedAt = try box.decode(Int.self,forKey:.updatedAt)
            items = try box.decode([Item].self,forKey:.items)
            guard !bvid.isEmpty,bvid == Policy.trim(bvid),items.count <= Policy.maxItems,
                  Set(items.map(\.id)).count == items.count,
                  items.allSatisfy({ !$0.id.isEmpty && $0.timeSec >= 0 && $0.note.utf16.count <= Policy.maxNote })
            else { throw Issue.invalidRecord }
            sort()
        }
        mutating func refresh(title:String,ownerName:String,url:String) {
            if !title.isEmpty { self.title = title }
            if !ownerName.isEmpty { self.ownerName = ownerName }
            if !url.isEmpty { self.url = url }
        }
        private mutating func sort() {
            items.sort { a,b in
                if a.timeSec != b.timeSec { return a.timeSec < b.timeSec }
                return a.createdAt < b.createdAt
            }
        }
        private func newID(_ now:Int) -> String {
            let prefix = "bm_" + String(now,radix:36) + "_"
            let space = 36 * 36 * 36 * 36
            var n = Int.random(in:0..<space)
            while true {
                let code = String(n,radix:36)
                let candidate = prefix + String(repeating:"0",count:4-code.count) + code
                if !items.contains(where:{ $0.id == candidate }) { return candidate }
                n = (n + 1) % space
            }
        }
        private mutating func insert(seconds:Int,tag:String,note:String,now:Int) throws -> Item {
            guard items.count < Policy.maxItems else { throw Issue.full }
            let value = Item(id:newID(now),timeSec:seconds,tag:tag.isEmpty ? Policy.tags[0] : tag,
                             note:note,createdAt:now)
            items.append(value)
            sort()
            updatedAt = now
            return value
        }
        @discardableResult mutating func quick(positionMS:Int,tag:String = "重点",
                                               now:Int = VideoBookmarkPolicy.nowMS) throws -> String {
            guard !bvid.isEmpty else { throw Issue.noVideo }
            let seconds = max(0,positionMS / 1000)
            let label = Policy.format(seconds)
            // Update the first match, even when full. Preserve its original
            // note, creation time and tag, including a previously edited note.
            if let index = items.firstIndex(where:{ ((seconds - 2)...(seconds + 2)).contains($0.timeSec) }) {
                items[index].timeSec = seconds
                items[index].updatedAt = now
                sort()
                updatedAt = now
                return "已更新 \(label) 处的书签（本视频共 \(items.count) 条）"
            }
            _ = try insert(seconds:seconds,tag:tag,note:"播放中快速标记（\(label)）",now:now)
            return "已记书签 \(label)（共 \(items.count) 条，详情页可编辑笔记）"
        }
        private func parse(time:String,note:String) throws -> (Int,String) {
            guard !bvid.isEmpty else { throw Issue.noVideo }
            let clean = Policy.limited(Policy.trim(note))
            guard !clean.isEmpty else { throw Issue.emptyNote }
            guard let seconds = Policy.parseTime(time) else { throw Issue.invalidTime }
            return (seconds,clean)
        }
        @discardableResult mutating func add(time:String,tag:String,note:String,
                                             now:Int = VideoBookmarkPolicy.nowMS) throws -> Item {
            let (seconds,clean) = try parse(time:time,note:note)
            return try insert(seconds:seconds,tag:tag,note:clean,now:now)
        }
        @discardableResult mutating func edit(id:String,time:String,tag:String,note:String,
                                              now:Int = VideoBookmarkPolicy.nowMS) throws -> Item {
            guard let index = items.firstIndex(where:{ $0.id == id }) else { throw Issue.missing }
            let (seconds,clean) = try parse(time:time,note:note)
            var item = items[index]
            item.timeSec = seconds
            if !tag.isEmpty { item.tag = tag }
            if item.tag.isEmpty { item.tag = Policy.tags[0] }
            item.note = clean
            item.updatedAt = now
            items[index] = item
            sort()
            updatedAt = now
            return item
        }
        @discardableResult mutating func remove(id:String,now:Int = VideoBookmarkPolicy.nowMS) -> Bool {
            guard let index = items.firstIndex(where:{ $0.id == id }) else { return false }
            items.remove(at:index)
            updatedAt = now
            return true
        }
        mutating func clear(now:Int = VideoBookmarkPolicy.nowMS) {
            items.removeAll()
            updatedAt = now
        }

        private func line(_ item:Item,links:Bool,single:Bool) -> String {
            let time = Policy.format(item.timeSec)
            let prefix:String
            if links,!url.isEmpty {
                let separator = url.contains("?") ? "&" : "?"
                prefix = "[\(time)](\(url)\(separator)t=\(item.timeSec))"
            } else {
                prefix = "\u{60}\(time)\u{60}"
            }
            let label = item.tag.isEmpty ? (single ? "笔记" : "") : item.tag
            return "- " + prefix + " " + (label.isEmpty ? "" : "【" + label + "】") + item.note
        }
        func markdown(_ item:Item,includeURL:Bool = true) -> String {
            line(item,links:includeURL,single:true)
        }
        func markdown(includeURL:Bool = true) -> String {
            var lines = ["## " + title]
            if !ownerName.isEmpty { lines.append("- UP 主：" + ownerName + "（" + bvid + "）") }
            if includeURL,!url.isEmpty { lines.append("- 链接：" + url) }
            lines.append("")
            if items.isEmpty { lines.append("暂无书签记录。") }
            else { lines += items.map { line($0,links:includeURL,single:false) } }
            return lines.joined(separator:"\n")
        }
        // Match handleWebhookSync. includeURL controls Markdown links only.
        // Never serialize endpoint, credentials, settings or other videos.
        private struct Webhook:Encodable {
            let source = "bilipai.video_bookmarks"
            let bvid,title,ownerName,url,content:String
            let items:[Item]
        }
        func webhook(includeURL:Bool = true) throws -> Data {
            guard !bvid.isEmpty else { throw Issue.noVideo }
            let body = Webhook(bvid:bvid,title:title,ownerName:ownerName,url:url,
                               content:markdown(includeURL:includeURL),items:items)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes,.sortedKeys]
            return try encoder.encode(body)
        }
    }

    // Only the recent-videos index is capped. Eviction does not delete a
    // video record. An empty record is removed from both by the store.
    static func updatedIndex(_ old:[IndexEntry],saving record:Record) -> [IndexEntry] {
        var seen:Set<String> = [record.bvid]
        var result:[IndexEntry] = []
        if !record.bvid.isEmpty,!record.items.isEmpty {
            result.append(IndexEntry(bvid:record.bvid,title:record.title,ownerName:record.ownerName,
                                     count:record.items.count,updatedAt:record.updatedAt))
        }
        for entry in old {
            if result.count >= maxVideos { break }
            guard !entry.bvid.isEmpty,entry.count > 0,seen.insert(entry.bvid).inserted else { continue }
            result.append(entry)
        }
        return result
    }
}
