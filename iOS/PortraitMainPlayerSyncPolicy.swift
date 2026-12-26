// GPL-3.0 · PortraitMainPlayerSyncPolicy.kt and PortraitProgressSyncPolicy.kt
import Foundation

enum PortraitMainPlayerSyncPolicy {
    struct Snapshot:Equatable,Sendable {
        let item:Media
        let seconds:Double?
        let play:Bool
        var jump:Int? { seconds.map { Int($0) } }
        var part:Int? { item.cid > 0 ? item.cid : nil }
        init?(_ item:Media,position:Double?,play:Bool) {
            guard item.kind == .video,item.episode == 0,!item.bv.trimmed.isEmpty else { return nil }
            self.item = item
            self.play = play
            // Never apply an unrelated episode's position to a CID-less selection.
            if item.cid > 0,let position,position.isFinite,position < Double(Int.max) {
                seconds = max(0,position)
            } else { seconds = nil }
        }
        func accepts(_ source:Media) -> Bool {
            source.kind == .video && source.episode == 0 && item.bv == source.bv &&
                source.cid > 0 && (item.cid <= 0 || item.cid == source.cid)
        }
        func shouldCommit(_ next:Snapshot) -> Bool {
            if next.item.key != item.key || next.play != play { return true }
            guard let seconds,let position = next.seconds else { return next.seconds != nil }
            return abs(position-seconds) >= 1
        }
    }

    // Standalone pager. The detail player has already relinquished its seat.
    // Keeping this record non-observable avoids invalidating the entire detail
    // hierarchy on every AVPlayer tick. Each presentation owns a fresh record.
    final class Visit:Identifiable {
        let id = UUID()
        let seat:UUID
        let scope:HistoryScope
        private(set) var snapshot:Snapshot
        private(set) var author:Media?
        private(set) var finished = false
        private(set) var dismissed = false
        init?(_ item:Media,position:Double,play:Bool,scope:HistoryScope,seat:UUID) {
            guard let initial = Snapshot(item,position:position,play:play),initial.seconds != nil,
                  item.interactive != true else { return nil }
            snapshot = initial
            self.scope = scope
            self.seat = seat
        }
        func accepts(_ scope:HistoryScope,user:Int?,seat:UUID) -> Bool {
            self.seat == seat && self.scope.accepts(scope,loggedIn:user)
        }
        // Commit the actual activation, including an early midpoint crossing,
        // not a speculative scrollPosition, a warm neighbour or the inline CID.
        func select(_ item:Media,part:Int?,position:Int?,play:Bool) {
            guard !finished else { return }
            var selected = item
            if let part,part > 0 { selected.cid = part }
            guard let next = Snapshot(selected,position:position.map { Double($0) },play:play) else { return }
            snapshot = next
        }
        func observe(_ source:Media,position:Double,play:Bool,final:Bool = false) {
            guard !finished,snapshot.accepts(source),
                  let next = Snapshot(source,position:position,play:play),next.seconds != nil,
                  final || snapshot.shouldCommit(next) else { return }
            snapshot = next
        }
        func finish(author:Media? = nil) {
            guard !finished else { return }
            finished = true
            if let author,author.kind == .user,author.mid > 0 { self.author = author }
        }
        func dismiss() { finish(); dismissed = true }
        func takeAuthor() -> Media? {
            guard dismissed else { return nil }
            defer { author = nil }
            return author
        }
        func canRestore(visible:Bool,active:Bool,external:Bool,locked:Bool) -> Bool {
            dismissed && visible && active && !external && !locked && author == nil
        }
    }
}
