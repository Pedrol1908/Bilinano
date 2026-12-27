// GPL-3.0 · SubReplyDetailComponents, SubReplySortPolicy, VideoCommentViewModel,
// CommentPagingSession and CommentGrpcRepository (BiliPai 700).
import Foundation

enum VideoConversationPolicy {
    struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let oid,root,dialog:Int
        init?(floor:VideoCommentPolicy.Floor?,anchor:Remark) {
            guard let floor,floor.subject.type == 1,
                  let oid = Int(floor.subject.id),oid > 0,
                  let root = Int(floor.root),root > 0,Int(anchor.threadRoot) == root,
                  let dialog = Int(anchor.threadDialog),dialog > 0,
                  let id = Int(anchor.id),id > 0,id != root,Int(anchor.threadParent) != root else { return nil }
            self.scope = floor.scope
            self.oid = oid
            self.root = root
            self.dialog = dialog
        }
        func matches(_ floor:VideoCommentPolicy.Floor?) -> Bool {
            guard let floor else { return false }
            return scope == floor.scope && floor.subject.type == 1 &&
                oid == Int(floor.subject.id) && root == Int(floor.root)
        }
    }
    struct Visit:Identifiable {
        let id = UUID()
        let key:Key
        let local,sent:[Remark]
        init(key:Key,anchor:Remark,rows:[Remark],sent:[Remark]) {
            self.key = key
            let parent = Int(anchor.threadParent) ?? 0
            func belongs(_ item:Remark) -> Bool {
                guard let id = Int(item.id),id > 0,id != key.root else { return false }
                let floor = Int(item.threadRoot) ?? 0
                return floor == 0 || floor == key.root
            }
            func linked(_ item:Remark) -> Bool {
                let id = Int(item.id),replyTo = Int(item.threadParent)
                return item.id == anchor.id || Int(item.threadDialog) == key.dialog ||
                    id == key.dialog || replyTo == key.dialog ||
                    (parent > 0 && (id == parent || replyTo == parent))
            }
            var seen = Set<String>()
            let candidates = rows.filter { belongs($0) && linked($0) && seen.insert($0.id).inserted }
            local = candidates.isEmpty ? [anchor] : candidates
            self.sent = sent.filter {
                belongs($0) && ($0.id == anchor.id || $0.threadParent == anchor.id || Int($0.threadDialog) == key.dialog)
            }
        }
    }
    enum Change {
        case sent(Remark),updated(Remark),deleted(String)
    }
    struct Page:Sendable {
        let items:[Remark]
        let next:String?
        let total:Int?
        let disabled:Bool
    }
    struct Offsets {
        private var used = Set<String>()
        mutating func accept(_ page:Page,after previous:String?) throws {
            if let next = page.next {
                guard next != previous,!used.contains(next),!next.trimmed.isEmpty,next.utf8.count <= 8192 else {
                    throw Failure("对话分页没有前进，请重试")
                }
            }
            if let previous { used.insert(previous) }
        }
    }
    // VideoCommentViewModel.loadSubReplies / loadConversationReplies (701).
    // The verified child can outlive its unavailable floor. A stale route's
    // root hint is never the authority for the DialogList request.
    struct Partial {
        let subject:Subject
        let key:Key
        let target:Remark
        init?(route:CommentAnchor,scope:HistoryScope,target:Remark) {
            let subject = route.subject
            guard subject.type == 1,target.id == String(route.requested),!target.content.invisible,
                  target.content.objectID == subject.id,[0,subject.type].contains(target.content.replyType),
                  let root = Int(target.threadRoot),root > 0,root != route.requested,
                  Int(target.threadParent) != route.requested,
                  let key = Key(floor:.init(subject:subject,root:String(root),scope:scope),anchor:target)
            else { return nil }
            self.subject = subject
            self.key = key
            self.target = target
        }
        func available(_ confirmed:CommentWritePolicy) -> Bool {
            confirmed.matches(subject,key.scope) && !confirmed.deleted(String(key.root)) &&
                !confirmed.deleted(target.id)
        }
        func rows(_ remote:[Remark],confirmed:CommentWritePolicy) -> [Remark] {
            guard available(confirmed) else { return [] }
            let root = String(key.root)
            let known = confirmed.replies([],root:root,includeSends:true)
            var seen = Set<String>()
            var result:[Remark] = []
            // DialogList may omit the verified target on page one. Keep it
            // outside the cursor data so its real page can take precedence.
            for row in remote + [target] + known {
                guard row.canReply,row.id != root,!row.content.invisible,!confirmed.deleted(row.id),
                      row.content.objectID.isEmpty || row.content.objectID == subject.id,
                      row.content.replyType == 0 || row.content.replyType == subject.type,
                      Int(row.threadRoot) == key.root,
                      Int(row.threadDialog) == key.dialog || Int(row.id) == key.dialog ||
                        (row.threadParent == target.id && (Int(row.threadDialog) ?? 0) == 0),
                      seen.insert(row.id).inserted else { continue }
                result.append(confirmed.reaction(row))
            }
            return result
        }
        struct Pages {
            private var offsets = Offsets()
            private var seen = Set<String>()
            private(set) var items:[Remark] = []
            private(set) var next:String?
            private(set) var count = 0
            mutating func append(_ page:Page,after requested:String?) throws {
                guard requested == next,count == 0 || next != nil else { throw CancellationError() }
                try offsets.accept(page,after:requested)
                for row in page.items where seen.insert(row.id).inserted { items.append(row) }
                next = page.next
                count += 1
            }
        }
    }
    static func confirm(_ fresh:inout Remark,root:String,child:Remark?) {
        fresh.threadRoot = root
        fresh.threadParent = child?.id ?? root
        guard (Int(fresh.threadDialog) ?? 0) <= 0,let child,child.threadRoot == root,
              child.threadParent != root,(Int(child.threadDialog) ?? 0) > 0 else { return }
        fresh.threadDialog = child.threadDialog
    }
    // ProtoWire.decodeStringValue accepts paired CESU-8 surrogates mixed
    // with standard UTF-8. Never apply this repair to a pagination token.
    static func text(_ data:Data) -> String {
        if let valid = String(data:data,encoding:.utf8) { return valid }
        let bytes = Array(data)
        var repaired = [UInt8](),i = 0
        while i < bytes.count {
            if i + 5 < bytes.count,bytes[i] == 0xed,bytes[i+3] == 0xed,
               (0xa0...0xaf).contains(bytes[i+1]),(0xb0...0xbf).contains(bytes[i+4]),
               bytes[i+2] & 0xc0 == 0x80,bytes[i+5] & 0xc0 == 0x80 {
                let high = Int(bytes[i+1] & 0x0f) * 64 + Int(bytes[i+2] & 0x3f)
                let low = Int(bytes[i+4] & 0x0f) * 64 + Int(bytes[i+5] & 0x3f)
                if let scalar = Unicode.Scalar(0x10000 + high * 1024 + low) {
                    repaired.append(contentsOf:String(scalar).utf8)
                    i += 6
                    continue
                }
            }
            repaired.append(bytes[i])
            i += 1
        }
        return String(decoding:repaired,as:UTF8.self)
    }
}
