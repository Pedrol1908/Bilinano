// GPL-3.0 · VideoCommentScrollPositionEffects.kt / CommentScrollMemory.kt.
// Each subject, sort and presentation has its own session. Transfer the first
// visible reply and the offset into it, never the previous layout's scroll view.
import Foundation

final class CommentLayoutPolicy {
    // A window resize can briefly report zero width while its scroll view
    // is being moved. Retain the previous measurement until the pane has
    // a usable bounds rectangle. Preserve signed overscroll for refresh.
    struct Sample:Equatable {
        let signed,width:Int
        var y:Int { max(0,signed) }
        init?(signed:Double,width:Double) {
            guard let y = Int(exactly:signed.rounded()),let w = Int(exactly:width.rounded()),w > 0 else { return nil }
            self.signed = y
            self.width = w
        }
    }
    struct Row:Equatable {
        let owner:UUID
        let id:String
        let index:Int
        let top,height:Double
        var usable:Bool {
            !id.isEmpty && index >= 0 && top.isFinite && top >= 0 && height.isFinite && height > 0
        }
    }
    struct Anchor:Equatable {
        let id:String
        let index:Int
        let inset:Double
    }
    enum Action:Equatable {
        case none
        case reveal(String)
        case align(Double)
    }
    private(set) var anchor:Anchor?
    private var owner:UUID?
    private var rows:[Row] = []
    private var pending:Anchor?
    private var requested = false
    private var lastY:Double?

    func owns(_ id:UUID?) -> Bool { id != nil && owner == id }
    func attach() -> UUID {
        let id = UUID()
        owner = id
        rows = []
        pending = anchor
        requested = false
        lastY = nil
        return id
    }
    func detach(_ id:UUID?) {
        guard let id,owner == id else { return }
        owner = nil
        rows = []
        pending = nil
        lastY = nil
    }
    func touch(_ id:UUID?) {
        guard let id,owner == id else { return }
        pending = nil
    }
    // A LazyVStack may not have materialized the saved row yet. Reveal it by
    // identity once, then use its measured top after reflow. Deleted replies
    // keep the ordinary absolute fallback, never another reply at that index.
    func measure(_ visible:[Row],owner id:UUID?,exists:(String) -> Bool) -> Action {
        guard let id,owner == id else { return .none }
        // An outgoing list can still deliver its last geometry after rotation.
        // Only an actual empty snapshot from our owner can retire all rows.
        guard visible.isEmpty || visible.contains(where:{ $0.owner == id }) else { return .none }
        if let target = pending ?? anchor,!exists(target.id) {
            pending = nil
            anchor = nil
            lastY = nil
        }
        // Invalidate the previous frames even when filtering hid every reply.
        // A subsequent save must not capture a reply that no longer exists.
        let measured = visible.filter { $0.owner == id && $0.usable && exists($0.id) }
        rows = measured
        guard !measured.isEmpty else { return .none }
        // A fast fling can deliver the final offset just before its rows.
        // Never reinterpret an already measured anchor on a later resize.
        if let lastY { capture(lastY) }
        guard let target = pending else { return .none }
        guard let item = measured.first(where:{ $0.id == target.id }) else {
            if requested { return .none }
            requested = true
            return .reveal(target.id)
        }
        pending = nil
        let inset = min(target.inset,max(0,item.height - 1))
        let y = item.top + inset
        guard y.isFinite else { return .none }
        anchor = Anchor(id:item.id,index:item.index,inset:inset)
        return .align(y)
    }
    func save(_ y:Double,owner id:UUID?) -> Bool {
        guard let id,owner == id,y.isFinite,y >= 0 else { return false }
        pending = nil
        lastY = y
        capture(y)
        return true
    }
    private func capture(_ y:Double) {
        // The 16-point spacing after each divider belongs to that row.
        let matches = rows.lazy.filter { $0.top <= y && y < $0.top + $0.height + 16 }
        guard let row = matches.max(by:{ $0.top < $1.top }) else {
            anchor = nil
            return
        }
        lastY = nil
        anchor = Anchor(id:row.id,index:row.index,inset:y - row.top)
    }
}
