// GPL-3.0 · PlaylistManager, AudioModeMusicPlayer and MusicPlayerContent.
import Foundation

enum ListenQueuePolicy {
    enum Source:Equatable { case library,watchLater,offline,nearby(UUID) }
    struct Visit:Equatable {
        let scope:HistoryScope
        let source:Source
        let keys:[String]
        let current,pending:String?
        var blacklistRevision:UUID? = nil
        var selected:Int? { current.flatMap { keys.firstIndex(of:$0) } }
        var editable:Bool { source != .offline }
        var canClear:Bool { editable && keys.count > 1 && selected != nil }
    }
    enum Edit {
        case move(String,Int)
        case next(String)
        case insertNext(Media)
        case remove(String)
        case keepCurrent
    }
    struct Result {
        let rows:[Media]
        let pending:String?
    }
    // SwiftUI supplies a gap in the unmodified list. PlaylistManager takes
    // the final index after removal. A drag of multiple rows is not a move.
    static func drop(_ offsets:IndexSet,at gap:Int,count:Int) -> (Int,Int)? {
        guard count > 1,offsets.count == 1,let from = offsets.first,from >= 0,from < count,
              gap >= 0,gap <= count else { return nil }
        let to = gap > from ? gap-1 : gap
        return from == to ? nil : (from,to)
    }
    // Index by the entry used to start the listener, not the metadata CID
    // resolved afterwards. Distinct parts of the same video can coexist.
    static func edit(_ edit:Edit,rows:[Media],visit:Visit) -> Result? {
        guard visit.editable,visit.keys == rows.map(\.key),Set(visit.keys).count == rows.count else { return nil }
        var items = rows
        var pending = visit.pending
        switch edit {
        case .move(let key,let to):
            guard let from = visit.keys.firstIndex(of:key),items.indices.contains(to),from != to else { return nil }
            let moved = items.remove(at:from)
            items.insert(moved,at:to)
        case .next(let key):
            guard let current = visit.selected,let index = visit.keys.firstIndex(of:key),current != index else { return nil }
            let item = items.remove(at:index)
            items.insert(item,at:index < current ? current : current+1)
            pending = key
        case .insertNext(let item):
            guard visit.source == .library,let current = visit.selected,item.kind == .video,
                  !item.bv.isEmpty,item.key != visit.current else { return nil }
            if visit.keys.contains(item.key) {
                return self.edit(.next(item.key),rows:rows,visit:visit)
            }
            items.insert(item,at:current+1)
            pending = item.key
        case .remove(let key):
            guard key != visit.current,let index = visit.keys.firstIndex(of:key) else { return nil }
            items.remove(at:index)
        case .keepCurrent:
            guard visit.canClear,let index = visit.selected else { return nil }
            items = [items[index]]
            pending = nil
        }
        if let key = pending,key == visit.current || !items.contains(where:{ $0.key == key }) { pending = nil }
        return Result(rows:items,pending:pending)
    }
    // An explicit request wins once even after a drag has moved it away from
    // the current song. Merely querying the lock screen never consumes it.
    static func destination(_ direction:Int,rows:[Media],current:String?,pending:String?,source:Source) -> Media? {
        let index = rows.firstIndex { $0.key == current }
        if direction == 1,index != nil,source != .offline,let pending,pending != current,
           let item = rows.first(where:{ $0.key == pending }) { return item }
        guard let target = WatchPlayback.index(current:index,count:rows.count,direction:direction,
                                                wrap:source == .library) else { return nil }
        return rows[target]
    }
}
