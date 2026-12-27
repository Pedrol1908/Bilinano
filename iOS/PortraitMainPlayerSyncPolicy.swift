// GPL-3.0 · PortraitMainPlayerSyncPolicy.kt and PortraitProgressSyncPolicy.kt
import Foundation

enum PortraitMainPlayerSyncPolicy {
    // A route queue has its own order. Never seed the recommendation cache
    // from watch-later or merge distinct parts just because their BV matches.
    struct External {
        let original:[Media]
        let rows:[Media]
        let watchLater:Bool
        let entry:Int
        var title:String { watchLater ? "稍后再看" : "播放列表" }
        init?(_ entries:[Media],current:Media,watchLater:Bool) {
            guard current.cid > 0,PortraitDetailPolicy.playable(current) else { return nil }
            var seen = Set<String>()
            let items = entries.filter { PortraitDetailPolicy.playable($0) && seen.insert($0.key).inserted }
            guard let selected = PlayerRemoteSession.playlistIndex(of:current,in:items),
                  Self.matches(items[selected],current) else { return nil }
            original = entries
            rows = items
            entry = selected
            self.watchLater = watchLater
        }
        private static func matches(_ row:Media,_ source:Media) -> Bool {
            row.bv == source.bv && (row.cid == 0 || row.cid == source.cid) &&
                (row.aid <= 0 || source.aid <= 0 || row.aid == source.aid)
        }
        func slot(for source:Media) -> Media? {
            guard source.kind == .video,source.episode == 0,source.interactive != true,
                  source.episodeRestriction == nil,
                  let index = PlayerRemoteSession.playlistIndex(of:source,in:rows),
                  Self.matches(rows[index],source) else { return nil }
            return rows[index]
        }
        func adjacent(from key:String,next:Bool,wrap:Bool) -> Media? {
            guard let index = PlayerRemoteSession.adjacent(current:rows.firstIndex { $0.key == key },
                count:rows.count,next:next,wrap:wrap) else { return nil }
            return rows[index]
        }
    }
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

    // One presentation at a time may borrow the detail player's transport.
    // The renderer can change and the pager can load another video. On return,
    // compare with the *committed* snapshot, not the original entry route.
    struct Loan:Equatable,Sendable {
        let id:UUID
        let scope:HistoryScope
        let seat:UUID
        init(_ visit:Visit) { id = visit.id; scope = visit.scope; seat = visit.seat }
        func owns(_ visit:Visit,scope current:HistoryScope,user:Int?,seat token:UUID) -> Bool {
            id == visit.id && scope == visit.scope && token == seat &&
                visit.accepts(current,user:user,seat:token)
        }
        func matches(_ snapshot:Snapshot,source:Media?) -> Bool {
            guard let source,snapshot.item.cid > 0,snapshot.accepts(source),
                  source.interactive != true,source.episodeRestriction == nil else { return false }
            return snapshot.item.aid <= 0 || source.aid <= 0 || source.aid == snapshot.item.aid
        }
        // A feed recommendation may have no CID until the metadata arrives.
        // A resolved part always takes precedence over the entry request.
        static func ownsSlot(_ slot:Media,resolved:Int?,source:Media?,original:Media?) -> Bool {
            guard let source,source.bv == slot.bv,!slot.bv.isEmpty,source.episode == 0 else { return false }
            let expected = slot.cid > 0 ? slot.cid : (resolved ?? 0)
            if expected > 0 { return source.cid == expected }
            return original?.key == slot.key
        }
    }

    // The detail player has already relinquished its seat.
    // Keeping this record non-observable avoids invalidating the entire detail
    // hierarchy on every AVPlayer tick. Each presentation owns a fresh record.
    final class Visit:Identifiable {
        let id = UUID()
        let seat:UUID
        let scope:HistoryScope
        private(set) var snapshot:Snapshot
        let external:External?
        private var pendingRow:Snapshot?
        private(set) var linkedVideo:Media?
        func takeLinkedVideo() -> Media? {
            guard dismissed else { return nil }
            defer { linkedVideo = nil }
            return linkedVideo
        }
        func matchesQueue(_ list:[Media],watchLater:Bool) -> Bool {
            guard let external else { return list.isEmpty && !watchLater }
            return external.watchLater == watchLater && external.original == list &&
                external.slot(for:snapshot.item) != nil
        }
        private(set) var author:Media?
        private(set) var basVideo:(item:Media,seconds:Int)?
        func takeBasVideo() -> (item:Media,seconds:Int)? {
            guard dismissed else { return nil }
            defer { basVideo = nil }
            return basVideo
        }
        private(set) var finished = false
        private(set) var dismissed = false
        private(set) var shared = false
        func markShared() { if !finished { shared = true } }
        init?(_ item:Media,position:Double,play:Bool,scope:HistoryScope,seat:UUID,
              playlist:[Media] = [],watchLater:Bool = false) {
            guard let initial = Snapshot(item,position:position,play:play),initial.seconds != nil,
                  item.interactive != true else { return nil }
            if playlist.isEmpty {
                guard !watchLater else { return nil }
                external = nil
            } else {
                guard let queue = External(playlist,current:item,watchLater:watchLater) else { return nil }
                external = queue
            }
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
            if let external {
                // A queued load can fail, or the sheet can close before its
                // initial frame. Keep the last real playback until confirmed.
                if external.slot(for:selected) != nil { pendingRow = next }
            } else { snapshot = next }
        }
        func observe(_ source:Media,position:Double,play:Bool,final:Bool = false) {
            guard !finished,(pendingRow ?? snapshot).accepts(source),
                  let next = Snapshot(source,position:position,play:play),next.seconds != nil,
                  pendingRow != nil || final || snapshot.shouldCommit(next) else { return }
            if let external,pendingRow != nil,external.slot(for:source) == nil { return }
            pendingRow = nil
            snapshot = next
        }
        func finish(author:Media? = nil,bas:(item:Media,seconds:Int)? = nil,linked:Media? = nil) {
            guard !finished else { return }
            finished = true
            if let author,author.kind == .user,author.mid > 0 { self.author = author }
            else if let linked,external != nil,PortraitDetailPolicy.playable(linked) { linkedVideo = linked }
            else if let bas,bas.item.kind == .video,bas.item.cid > 0,bas.item.episodeRestriction == nil,
                    bas.seconds >= 0,bas.seconds == 0 || bas.seconds < bas.item.duration {
                basVideo = bas
            }
        }
        func dismiss() { finish(); dismissed = true }
        func takeAuthor() -> Media? {
            guard dismissed else { return nil }
            defer { author = nil }
            return author
        }
        func canRestore(visible:Bool,active:Bool,external:Bool,locked:Bool) -> Bool {
            dismissed && visible && active && !external && !locked && author == nil && basVideo == nil && linkedVideo == nil
        }
    }
}
