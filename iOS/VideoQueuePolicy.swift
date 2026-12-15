// GPL-3.0 · PlaylistManager, EndScreenNextPromptPolicy and PlayerUpNextAndDrawerOverlays
import Foundation

struct VideoUpNext:Sendable {
    private(set) var items:[Media] = []
    static func valid(_ item:Media,current:String) -> Bool {
        item.kind == .video && item.episode == 0 && !item.bv.isEmpty && item.bv != current
    }
    @discardableResult mutating func put(_ item:Media,first:Bool,current:String) -> Bool {
        guard Self.valid(item,current:current) else { return false }
        if let index = items.firstIndex(where:{ $0.bv == item.bv }) {
            guard first,index != 0 else { return false }
            items.remove(at:index)
        }
        if first { items.insert(item,at:0) }
        else { items.append(item) }
        return true
    }
    mutating func remove(_ bv:String) { items.removeAll { $0.bv == bv } }
    mutating func move(_ from:Int,to:Int) {
        guard from != to,items.indices.contains(from),items.indices.contains(to) else { return }
        let item = items.remove(at:from)
        items.insert(item,at:to)
    }
    func next(current:String,related:[Media],mode:CompletionChoice,allowRelated:Bool,hasNextPart:Bool) -> Media? {
        guard !hasNextPart,mode != .stop,mode != .repeatOne else { return nil }
        if let item = items.first(where:{ Self.valid($0,current:current) }) { return item }
        guard allowRelated else { return nil }
        return related.first(where:{ Self.valid($0,current:current) })
    }
    static func seconds(position:Double,duration:Double,style:Int) -> Int? {
        guard duration.isFinite,position.isFinite,duration >= 30,style == 1 || style == 2 else { return nil }
        let remaining = duration-position
        guard remaining > 0,remaining <= (style == 1 ? 5 : 8) else { return nil }
        return Int(ceil(remaining))
    }
}
