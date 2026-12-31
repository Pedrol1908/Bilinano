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
    // Keep only identities in the last *displayed* order. API indices are
    // different when local filtering, pinned rows or folding are in effect.
    private var order:[String] = []
    private(set) var recoveringRemoval = false

    func owns(_ id:UUID?) -> Bool { id != nil && owner == id }
    func attach() -> UUID {
        let id = UUID()
        owner = id
        rows = []
        pending = anchor
        recoveringRemoval = false
        requested = false
        lastY = nil
        return id
    }
    func detach(_ id:UUID?) {
        guard let id,owner == id else { return }
        owner = nil
        rows = []
        pending = nil
        recoveringRemoval = false
        lastY = nil
    }
    func touch(_ id:UUID?) {
        guard let id,owner == id else { return }
        pending = nil
        recoveringRemoval = false
    }
    // Called after the server confirms a removal, before replacing the rows.
    // The former next reply wins when the reading anchor itself is gone.
    // No newly inserted row or hidden reply can inherit that position.
    func removed(_ id:String,under parent:String?) {
        let changed = parent ?? id
        guard let index = order.firstIndex(of:changed) else { return }
        let previous = anchor
        let leading = previous.flatMap { order.firstIndex(of:$0.id) }
        if parent == nil {
            order.remove(at:index)
            rows.removeAll { $0.id == changed }
        }
        guard let previous,let leading,index <= leading else { return }
        if parent == nil,previous.id == changed {
            let neighbour = min(index,order.count-1)
            anchor = order.indices.contains(neighbour) ? Anchor(id:order[neighbour],index:neighbour,inset:0) : nil
        } else {
            let next = parent == nil ? leading-1 : leading
            anchor = Anchor(id:previous.id,index:next,inset:previous.inset)
        }
        // A hidden drawer keeps its own anchor for the next attach. An
        // attached list may align once after its new frames are delivered.
        pending = owner == nil ? nil : anchor
        recoveringRemoval = pending != nil
        requested = false
        lastY = nil
        rows = []
    }
    // A LazyVStack may not have materialized the saved row yet. Reveal it by
    // identity once, then use its measured top after reflow. Deleted replies
    // keep the ordinary absolute fallback, never another reply at that index.
    func measure(_ visible:[Row],owner id:UUID?,order shown:[String]? = nil,exists:(String) -> Bool) -> Action {
        guard let id,owner == id else { return .none }
        // An outgoing list can still deliver its last geometry after rotation.
        // Only an actual empty snapshot from our owner can retire all rows.
        guard visible.isEmpty || visible.contains(where:{ $0.owner == id }) else { return .none }
        if let shown { order = shown.filter(exists) }
        if let target = pending ?? anchor,!exists(target.id) {
            pending = nil
            recoveringRemoval = false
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
        recoveringRemoval = false
        let inset = min(target.inset,max(0,item.height - 1))
        let y = item.top + inset
        guard y.isFinite else { return .none }
        anchor = Anchor(id:item.id,index:item.index,inset:inset)
        return .align(y)
    }
    func save(_ y:Double,owner id:UUID?) -> Bool {
        guard let id,owner == id,y.isFinite,y >= 0 else { return false }
        pending = nil
        recoveringRemoval = false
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
