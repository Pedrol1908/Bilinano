// GPL-3.0 · BpxChannelScreen, BpxModels and BpxSandboxRuntime (710).
import Foundation

enum BpxMediaChannelPolicy {
    enum Layout:String,CaseIterable {
        case list,grid,poster
        var title:String {
            switch self {
            case .list: return "列表"
            case .grid: return "网格"
            case .poster: return "竖版"
            }
        }
        var icon:String {
            switch self {
            case .list: return "list.bullet"
            case .grid: return "square.grid.2x2"
            case .poster: return "rectangle.portrait.split.2x1"
            }
        }
    }
    struct Category:Identifiable,Equatable {
        let id,title:String
    }
    struct Item:Identifiable,Hashable {
        let id = UUID()
        let raw:Wire
        let title,detailID:String
        static func == (lhs:Self,rhs:Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher:inout Hasher) { hasher.combine(id) }
        init?(_ item:Wire) {
            guard item.valueMap != nil else { return nil }
            raw = item
            title = item["title"].text.trimmed.or("未命名媒体")
            detailID = item["detailId"].text.trimmed
        }
        var live:Bool { raw["isLive"].yes || raw["mediaKind"].text.lowercased() == "live" }
        var playable:Bool {
            detailID.isEmpty && (raw["playable"].yes || !raw["mediaId"].text.trimmed.isEmpty ||
                raw["streams"].list.contains { !$0["url"].text.trimmed.isEmpty })
        }
        var subtitle:String {
            let now = raw["epgNow"].text.trimmed
            return now.isEmpty ? raw["subtitle"].text.trimmed : "正在播出 · " + now
        }
        var detailInput:[String:Any]? {
            guard !detailID.isEmpty else { return nil }
            var input:[String:Any] = ["detailId":detailID]
            for (key,field) in [("mediaId","mediaId"),("itemTitle","title"),("mediaKind","mediaKind")] {
                let value = raw[field].text.trimmed
                if !value.isEmpty { input[key] = value }
            }
            if let meta = raw["meta"].valueMap as? [String:String],!meta.isEmpty { input["meta"] = meta }
            return input
        }
        fileprivate var stableID:String? {
            for field in ["id","detailId","mediaId","bvid"] {
                let value = raw[field].text.trimmed
                if !value.isEmpty { return field + ":" + value }
            }
            return nil
        }
    }
    struct Program:Identifiable {
        let id:Int
        let title,time:String
        let current:Bool
        static func list(_ detail:Wire) -> [Self] {
            detail["epgList"].list.enumerated().compactMap { index,raw in
                let name = raw["title"].text.trimmed
                guard !name.isEmpty else { return nil }
                let time = ["startTime","endTime"].map { raw[$0].text.trimmed }
                    .filter { !$0.isEmpty }.joined(separator:" – ")
                return Self(id:index,title:name,time:time,current:raw["isCurrent"].yes)
            }
        }
    }
    struct Request:Equatable {
        let channel,query,filter,cursor:String
        let page:Int
        var input:[String:Any] {
            var data:[String:Any] = ["page":page,"pageSize":20]
            if query.isEmpty {
                data["channelId"] = channel
                if !filter.isEmpty { data["filter"] = filter }
                if !cursor.isEmpty { data["cursor"] = cursor }
            } else { data["query"] = query }
            return data
        }
    }
    struct Feed {
        let channel,query:String
        private(set) var filter:String
        private(set) var categories:[Category] = []
        private(set) var layout:Layout = .list
        private(set) var rows:[Item] = []
        private(set) var page = 0
        private(set) var total:Int?
        private(set) var hint = ""
        private var more = true
        private var cursor = ""
        private var seenCursors = Set<String>()
        private var seen = Set<String>()
        init(channel:String,query:String = "",filter:String = "") {
            self.channel = channel
            self.query = query.trimmed
            self.filter = self.query.isEmpty ? filter : ""
        }
        var next:Request? {
            guard more,page < Int.max else { return nil }
            return Request(channel:channel,query:query,filter:filter,cursor:cursor,page:page+1)
        }
        // Replacements are applied only after a successful read. Keep the
        // existing category bar when a later response omits its metadata.
        func refreshing(filter:String? = nil) -> Self {
            var fresh = Self(channel:channel,query:query,filter:filter ?? self.filter)
            fresh.categories = categories
            fresh.layout = layout
            return fresh
        }
        @discardableResult mutating func accept(_ raw:Wire,for request:Request) -> Bool {
            guard next == request,raw["items"].isList else { return false }
            if let style = Layout(rawValue:raw["layout"].text.trimmed.lowercased()) { layout = style }
            if query.isEmpty {
                var ids = Set<String>()
                let choices = raw["categories"].list.compactMap { raw -> Category? in
                    let id = raw["id"].text.trimmed
                    guard !id.isEmpty,ids.insert(id).inserted else { return nil }
                    return Category(id:id,title:raw["title"].text.trimmed.or(id))
                }
                if !choices.isEmpty {
                    categories = choices
                    if filter.isEmpty { filter = choices[0].id }
                }
                hint = raw["emptyHint"].text.trimmed.or("频道暂无内容")
            } else {
                if let count = raw["total"].actionCount.intValue,count >= 0 { total = count }
                hint = "未找到与「" + query + "」匹配的内容"
            }
            let before = rows.count
            for item in raw["items"].list.compactMap(Item.init) {
                if let id = item.stableID,!seen.insert(id).inserted { continue }
                rows.append(item)
            }
            page = request.page
            let token = query.isEmpty ? raw["nextCursor"].text : ""
            cursor = token.trimmed.isEmpty ? "" : token
            // Stop a cyclic cursor without losing new items from this page.
            // Page-number feeds can advance without a cursor.
            more = raw["hasMore"].yes && (cursor.isEmpty ? rows.count > before : seenCursors.insert(cursor).inserted)
            return true
        }
    }
}
