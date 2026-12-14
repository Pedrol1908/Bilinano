// GPL-3.0 · DynamicAuthorUpdatesApi, DynamicModels, DynamicScreenStatePolicy.
import Foundation

struct DynamicPostMark:Equatable,Sendable {
    let id:String
    let date:Int
    func newer(than other:Self) -> Bool {
        guard id != other.id else { return false }
        if date > 0,other.date > 0,date != other.date { return date > other.date }
        guard let a = UInt64(id),let b = UInt64(other.id) else { return false }
        return a > b
    }
}

// Reconcile the selected author, previously read posts and recent author flags.
// A missing author is not equivalent to an explicit server clear.
struct AuthorReadState:Sendable {
    private(set) var latest = [Int:DynamicPostMark]()
    private(set) var seen = [Int:DynamicPostMark]()
    private(set) var dismissed = Set<Int>()
    private(set) var visible = Set<Int>()
    private var flags = [Int:Bool]()
    mutating func collect(_ posts:[Update],selected:Int?) {
        for item in posts where item.mid > 0 && !item.id.trimmed.isEmpty {
            let row = DynamicPostMark(id:item.id,date:item.date)
            if latest[item.mid].map({ row.newer(than:$0) }) ?? true { latest[item.mid] = row }
        }
        reconcile(selected)
    }
    mutating func read(_ id:Int) {
        guard id > 0 else { return }
        dismissed.insert(id)
        if let row = latest[id],seen[id].map({ row.newer(than:$0) }) ?? true { seen[id] = row }
        visible.remove(id)
    }
    mutating func refresh(_ server:[Int:Bool],selected:Int?) {
        flags = server
        dismissed = dismissed.filter { server[$0] != false }
        reconcile(selected)
    }
    private mutating func reconcile(_ selected:Int?) {
        var dots = Set(flags.compactMap { $1 ? $0 : nil }).subtracting(dismissed)
        for (id,old) in seen {
            guard let item = latest[id] else { continue }
            if item.newer(than:old) { dots.insert(id); dismissed.remove(id) }
            else { dots.remove(id) }
        }
        if let selected { dots.remove(selected) }
        visible = dots
    }
}

struct AuthorSnapshot:Sendable {
    private(set) var flags = [Int:Bool]()
    private var offsets = Set<String>()
    private var authors = Set<Int>()
    mutating func add(_ page:Wire) throws -> String? {
        guard page["items"].isList,["0","1"].contains(page["has_more"].text) else {
            throw Failure("动态更新列表不完整")
        }
        let previous = authors.count
        for item in page["items"].list {
            let id = item["mid"].int
            guard id > 0 else { continue }
            authors.insert(id)
            guard ["0","1"].contains(item["has_update"].text) else { continue }
            let flag = item["has_update"].yes
            if let old = flags[id],old != flag { throw Failure("作者更新状态不一致") }
            flags[id] = flag
        }
        guard page["has_more"].yes else { return nil }
        let offset = page["offset"].text.trimmed
        guard authors.count > previous,!offset.isEmpty,offsets.insert(offset).inserted else {
            throw Failure("作者更新列表重复")
        }
        return offset
    }
    static func legacy(_ page:Wire) throws -> [Int:Bool] {
        guard page["items"].isList else { throw Failure("未取得动态更新标记") }
        var values = [Int:Bool]()
        for row in page["items"].list {
            let id = row["user_profile"]["info"]["uid"].int
            if id > 0,["0","1"].contains(row["has_update"].text) { values[id] = row["has_update"].yes }
        }
        return values
    }
}

struct FollowedAuthor:Identifiable,Sendable {
    let id:Int
    let name:String
    let face:String
    enum Order:Int,CaseIterable {
        case updates, recent, unread, name
        var label:String { ["直播和更新优先","最近活跃","新动态优先","名称"][rawValue] }
    }
    static func sorted(_ authors:[Self],me:Account,order:Order,pinned:Set<Int>,hidden:Set<Int>,showHidden:Bool,
                       living:Set<Int>,activity:AuthorReadState) -> [Self] {
        var ids:Set<Int> = [me.id]
        var result = authors.filter { $0.id > 0 && ids.insert($0.id).inserted && (showHidden || !hidden.contains($0.id)) }
        result.sort { left,right in
            let a = left.id,b = right.id
            if pinned.contains(a) != pinned.contains(b) { return pinned.contains(a) }
            if order == .updates || order == .recent,living.contains(a) != living.contains(b) { return living.contains(a) }
            if order == .updates || order == .unread,activity.visible.contains(a) != activity.visible.contains(b) {
                return activity.visible.contains(a)
            }
            let x = activity.latest[a]?.date ?? 0,y = activity.latest[b]?.date ?? 0
            if order != .name,x != y { return x > y }
            let comparison = left.name.localizedStandardCompare(right.name)
            return comparison == .orderedSame ? a < b : comparison == .orderedAscending
        }
        if showHidden || !hidden.contains(me.id) { result.insert(Self(id:me.id,name:"我",face:me.face),at:0) }
        return result
    }
}

extension Service {
    func authorUpdates(user:Int) async throws -> [Int:Bool] {
        do {
            let page = try await owned(.getDynamicAuthorUpdatesPortal,["up_list_more":"1","web_location":"333.1365"],user:user)
            var result = AuthorSnapshot()
            var next = try result.add(page["up_list"])
            while let offset = next {
                try Task.checkCancellation()
                let fields = ["offset":offset,"platform":"web","web_location":"333.1365"]
                let page = try await owned(.getDynamicAuthorUpdatesPage,fields,user:user)
                next = try result.add(page)
            }
            if !result.flags.isEmpty { return result.flags }
        } catch is CancellationError { throw CancellationError() }
        catch let e as Failure where [-101,-352,-403,-412,401,403,412,429,451].contains(e.code) { throw e }
        catch { /* A bad page invalidates the whole snapshot. Try the legacy list once. */ }
        try Task.checkCancellation()
        let fallback = try await owned(.getDynamicUplist,[:],user:user)
        return try AuthorSnapshot.legacy(fallback)
    }
    func authorPage(user:Int,index:Int) async throws -> ([FollowedAuthor],Bool) {
        let fields = ["vmid":String(user),"pn":String(index),"ps":"50","order_type":""]
        let page = try await owned(.getFollowings,fields,user:user)
        let items = page["list"].list
        let authors = items.compactMap { row -> FollowedAuthor? in
            let id = row["mid"].int
            guard id > 0,!row["uname"].text.isEmpty else { return nil }
            return FollowedAuthor(id:id,name:row["uname"].text,face:row["face"].text)
        }
        let more = page["total"].int > 0 ? index*50 < page["total"].int : items.count >= 50
        return (authors,more && !items.isEmpty)
    }
    func activeAuthors(user:Int) async throws -> [FollowedAuthor] {
        let page = try await owned(.getFollowedLive,["page":"1","page_size":"30","ignoreRecord":"1","hit_ab":"true"],user:user)
        return page["list"].list.compactMap { row in
            let id = row["uid"].int
            guard id > 0,row["live_status"].int == 1,!row["uname"].text.isEmpty else { return nil }
            return FollowedAuthor(id:id,name:row["uname"].text,face:row["face"].text)
        }
    }
}
