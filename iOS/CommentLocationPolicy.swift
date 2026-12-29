// GPL-3.0 · CommentReadAccessPolicy, CommentRepository and AiReplyFilter.
// REST supplies missing metadata only. Replies, ranking, vote state and
// continuation always belong to the original mobile response.
import Foundation

struct CommentLocationPolicy:Sendable {
    // ReplyComponents.resolveReplyLocationBadgeLabel and UserSexText.kt.
    static func badge(_ raw:String) -> String? {
        var text = raw.trimmed
        for prefix in ["IP归属地：","IP归属地:","IP归属地","IP属地：","IP属地:","IP属地",
                       "IP屬地：","IP屬地:","IP屬地","IP Location:","IP:"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        let clean = text.trimmed
        return clean.isEmpty ? nil : clean
    }
    static func sex(_ raw:String) -> String? {
        let text = raw.trimmed
        return ["男","女","保密"].contains(text) ? text : nil
    }
    static func reservedLikes(_ count:Int,liked:Bool) -> [String] {
        let base = max(0,count)
        let off = liked ? max(0,base-1) : base
        let on = liked ? base : min(Int.max-1,base)+1
        let first = Format.count(off),second = Format.count(on)
        return first == second ? [first] : [first,second]
    }
    static let timeout:TimeInterval = 4.5
    private(set) var data:Wire
    private(set) var page:Int?
    private let subject:SubjectKey

    init(_ data:Wire,oid:Int,root:Int?) {
        self.data = data
        let key = SubjectKey(oid:oid,root:root)
        subject = key
        page = key.needsSupplement(data) ? 1 : nil
    }

    mutating func accept(_ supplement:Wire) {
        guard let requested = page else { return }
        page = nil
        guard subject.accepts(supplement) else { return }
        let number = supplement["page"]["num"].int
        guard number == 0 || number == requested else { return }
        var fields = Metadata()
        _ = subject.visit(supplement) { row,_ in fields.collect(row) }
        if !fields.locations.isEmpty || !fields.signatures.isEmpty {
            data = subject.visit(data) { row,object in fields.fill(row,in:&object) }
        }
        // MainList only consults page one. A sorted DetailList may need
        // up to three REST pages because the server uses a different order.
        guard subject.root != nil,requested < 3,!supplement["replies"].list.isEmpty,
              requested * 20 < supplement["page"]["count"].int,
              subject.needsSupplement(data) else { return }
        page = requested + 1
    }

    private typealias Object = [String:Any]
    private struct RowKey:Hashable {
        let floor,id:Int
    }
    private struct Row {
        let key:RowKey
        let author:Int
        let location,sign:String
        var isChild:Bool { key.floor != key.id }
    }
    private struct Metadata {
        var locations:[RowKey:(author:Int,text:String)] = [:]
        var signatures:[Int:String] = [:]
        mutating func collect(_ row:Row) {
            if !row.location.trimmed.isEmpty { locations[row.key] = (row.author,row.location) }
            // The author's signature, unlike the IP location of a comment,
            // can also occur on another reply written by the same user.
            if row.author > 0,!row.sign.trimmed.isEmpty { signatures[row.author] = row.sign }
        }
        func fill(_ row:Row,in object:inout Object) {
            if row.location.trimmed.isEmpty,let match = locations[row.key],
               row.author == 0 || match.author == 0 || match.author == row.author {
                var control = object["reply_control"] as? Object ?? [:]
                control["location"] = match.text
                object["reply_control"] = control
            }
            if row.sign.trimmed.isEmpty,let sign = signatures[row.author] {
                var member = object["member"] as? Object ?? [:]
                member["sign"] = sign
                object["member"] = member
            }
        }
    }

    private struct SubjectKey:Sendable {
        let oid:Int
        let root:Int?
        // A missing numeric field can be supplied by its enclosing page.
        // A malformed or contradictory value cannot. Keep 64-bit IDs exact.
        private func number(_ raw:Wire,_ name:String) -> Int? {
            var result = 0
            for key in [name + "_str",name] where raw[key].exists {
                let text = raw[key].text
                guard let value = Int(text),value >= 0,String(value) == text,
                      result == 0 || value == 0 || value == result else { return nil }
                if value != 0 { result = value }
            }
            return result
        }
        private func belongs(_ raw:Wire) -> Bool {
            guard let object = number(raw,"oid"),let type = number(raw,"type") else { return false }
            return (object == 0 || object == oid) && (type == 0 || type == 1)
        }
        func accepts(_ raw:Wire) -> Bool {
            guard oid > 0,(root ?? 1) > 0,raw.valueMap != nil,belongs(raw) else { return false }
            if let root,raw["root"].exists {
                let main = raw["root"]
                guard main.valueMap != nil,number(main,"rpid") == root,belongs(main),
                      let floor = number(main,"root"),floor == 0 || floor == root else { return false }
            }
            return true
        }
        private func row(_ raw:Wire,within floor:Int?) -> Row? {
            guard belongs(raw),let id = number(raw,"rpid"),id > 0,
                  let declared = number(raw,"root"),declared == 0 || declared == (floor ?? id),
                  let author = number(raw,"mid"),let member = number(raw["member"],"mid"),
                  author == 0 || member == 0 || author == member else { return nil }
            return Row(key:RowKey(floor:floor ?? id,id:id),author:author > 0 ? author : member,
                       location:raw["reply_control"]["location"].text,sign:raw["member"]["sign"].text)
        }
        func needsSupplement(_ data:Wire) -> Bool {
            guard accepts(data) else { return false }
            var missing = false,located = false
            _ = visit(data) { entry,_ in
                if root == nil {
                    // Main-list previews never determine whether the visible
                    // top-level set lacks locations.
                    guard !entry.isChild else { return }
                    if entry.location.trimmed.isEmpty { missing = true } else { located = true }
                } else if entry.isChild,entry.location.trimmed.isEmpty { missing = true }
            }
            return missing && !located
        }

        // Traverse the REST and mobile representations identically, keeping
        // nested previews bound to the enclosing floor. No row is inserted,
        // deleted or moved, even when a server sends a partial object.
        func visit(_ data:Wire,_ body:(Row,inout Object) -> Void) -> Wire {
            guard var page = data.valueMap else { return data }
            var remaining = 2048
            func update(_ input:Any,within floor:Int?,depth:Int) -> Any {
                guard remaining > 0,depth <= 3,var object = input as? Object else { return input }
                remaining -= 1
                guard let entry = row(Wire(object),within:floor) else { return input }
                body(entry,&object)
                if depth < 3,let replies = object["replies"] as? [Any],!replies.isEmpty {
                    object["replies"] = replies.map { update($0,within:entry.key.floor,depth:depth + 1) }
                }
                return object
            }
            if let main = page["root"] { page["root"] = update(main,within:root,depth:0) }
            for key in ["replies","hots","top_replies"] {
                if let rows = page[key] as? [Any] {
                    page[key] = rows.map { update($0,within:root,depth:0) }
                }
            }
            for (section,fields) in [("top",["upper","admin","vote"]),("upper",["top"])] {
                guard var group = page[section] as? Object else { continue }
                for field in fields {
                    if let value = group[field] { group[field] = update(value,within:root,depth:0) }
                }
                page[section] = group
            }
            return Wire(page)
        }
    }
}
