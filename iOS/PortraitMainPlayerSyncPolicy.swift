// GPL-3.0 · PortraitMainPlayerSyncPolicy.kt and PortraitProgressSyncPolicy.kt
import Foundation

enum PortraitMainPlayerSyncPolicy {
    // A route queue has its own order. Never seed the recommendation cache
    // from watch-later or merge distinct parts just because their BV matches.
    struct ShuffleCursor {
        let keys:[String]
        var current:String
        private(set) var path = VideoTraversal()
        init(keys:[String],current:String,previous:ShuffleCursor? = nil) {
            self.keys = keys
            self.current = current
            if let previous {
                path = previous.path
                if previous.current != current,keys.contains(previous.current) {
                    path.back.append(previous.current)
                }
            }
            // Refreshes keep surviving identities, not offsets. A change of
            // route order invalidates forward history from the former order.
            path.reconcile(keys,active:current,
                editing:previous?.keys != keys || previous?.current != current)
        }
        func peek(next:Bool,wrap:Bool) -> String? {
            guard keys.count > 1 else { return nil }
            if next { return path.peek(current:current,wrap:wrap) }
            if let last = path.back.last,last != current { return last }
            return wrap && keys.last != current ? keys.last : nil
        }
        mutating func move(to key:String,previous:Bool) {
            guard key != current,keys.contains(key) else { return }
            let origin = current
            if previous && path.back.last == key {
                path.back.removeLast()
                path.forward.append(origin)
                path.played.insert(key)
            } else if !previous && path.forward.last == key {
                path.forward.removeLast()
                path.back.append(origin)
                path.played.insert(key)
            } else {
                // Traversing recorded history never starts a new random
                // cycle, including after the last unheard entry has played.
                path.forward.removeAll()
                path.advance(from:origin,to:key,all:keys,goingBack:false)
            }
            current = key
            if path.back.count > 256 { path.back.removeFirst(path.back.count - 256) }
            if path.forward.count > 256 { path.forward.removeFirst(path.forward.count - 256) }
        }
    }
    struct SavedShuffle {
        let scope:HistoryScope
        let seat:UUID
        let watchLater:Bool
        let cursor:ShuffleCursor
    }
    // A picker can finish dismissing after a retry, an account switch or a
    // lock-screen pause. Even a same-BV/CID retry is a new playback owner.
    struct QueueAction:Equatable {
        let visit,playback:UUID
        let slot,source:String
        let pause:UInt
    }
    // One cursor per explicit presentation. Previewing or requesting a
    // destination does not record it as played; only an observed load does.
    final class Shuffle {
        private let keys:[String]
        private(set) var confirmed:ShuffleCursor?
        private var pending:ShuffleCursor?
        var enabled:Bool { confirmed != nil }
        init(_ keys:[String]) { self.keys = keys }
        func set(_ enabled:Bool,at current:String,previous:ShuffleCursor? = nil) {
            guard enabled != self.enabled,keys.count > 1,keys.contains(current) else { return }
            pending = nil
            confirmed = enabled ? ShuffleCursor(keys:keys,current:current,previous:previous) : nil
        }
        func stage(_ key:String,previous:Bool) {
            guard var value = confirmed,keys.contains(key) else { return }
            value.move(to:key,previous:previous)
            pending = value
        }
        func confirm() {
            if let pending { confirmed = pending }
            pending = nil
        }
        func peek(from current:String,next:Bool,wrap:Bool) -> String? {
            let value = pending?.current == current ? pending : confirmed
            guard let value,value.current == current else { return nil }
            return value.peek(next:next,wrap:wrap)
        }
    }
    struct External {
        let shuffle:Shuffle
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
            shuffle = Shuffle(items.map(\.key))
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
            if shuffle.enabled {
                guard let target = shuffle.peek(from:key,next:next,wrap:wrap) else { return nil }
                return rows.first { $0.key == target }
            }
            guard let index = PlayerRemoteSession.adjacent(current:rows.firstIndex { $0.key == key },
                count:rows.count,next:next,wrap:wrap) else { return nil }
            return rows[index]
        }
    }
    // PortraitVideoPager.initialStartPositionMs and onExitSnapshot. The
    // route may hold a CID-less feed row, but a cursor always has a real
    // part. Only the specific load receiving it can use its fractional time.
    struct Cursor:Hashable,Sendable {
        let scope:HistoryScope
        let bv:String
        let aid,cid:Int
        let seconds:Double
        var jump:Int { Int(seconds) }
        init?(_ row:Media,part:Int?,seconds:Double?,scope:HistoryScope) {
            guard row.kind == .video,row.episode == 0,!row.bv.trimmed.isEmpty,
                  row.interactive != true,row.episodeRestriction == nil,
                  let part,part > 0,row.cid == 0 || row.cid == part,
                  let seconds,seconds.isFinite,seconds >= 0,seconds < Double(Int.max) else { return nil }
            bv = row.bv
            cid = part
            aid = row.aid
            self.scope = scope
            self.seconds = seconds
        }
        func matches(_ item:Media,part:Int?,scope:HistoryScope) -> Bool {
            self.scope == scope && item.bv == bv && item.kind == .video && item.episode == 0 &&
                item.interactive != true && item.episodeRestriction == nil &&
                (aid <= 0 || item.aid <= 0 || aid == item.aid) &&
                part == cid && (item.cid == 0 || item.cid == cid)
        }
        func position(_ resolved:Media,scope:HistoryScope,duration:Double) -> Double? {
            guard matches(resolved,part:resolved.cid,scope:scope) else { return nil }
            return duration.isFinite && duration > 0 ? min(seconds,duration) : seconds
        }
    }

    // PortraitVideoPager.inactivitySnapshot. A loading slot can acquire
    // its first CID and player pair exactly once. A replacement, route
    // change or different window cannot claim the same automatic resume.
    struct Inactivity:Equatable {
        let scope:HistoryScope
        let playback:UUID
        let loan:UUID?
        let bv:String
        let aid,cid:Int
        let pair:UUID?
        let output:PlayerRouteAudioPolicy
        let window:String?
        let deadline:Date?
        let afterCurrent:Bool
        func permits(_ current:Self?,now:Date) -> Bool {
            guard let current,scope == current.scope,playback == current.playback,loan == current.loan,
                  !bv.isEmpty,bv == current.bv,aid <= 0 || aid == current.aid,
                  cid <= 0 || cid == current.cid,pair == nil || pair == current.pair,
                  output == current.output,output.headphone || output.output == .speaker,
                  window == nil || window == current.window,
                  deadline == current.deadline,afterCurrent == current.afterCurrent,
                  deadline.map({ $0 > now }) ?? true else { return false }
            return true
        }
    }

    // PortraitVideoPager.progressState. AVPlayer can briefly report zero
    // while a previously selected CID is being attached to its new surface.
    // A real seek to the beginning after the first frame remains valid.
    static func progress(sample:Double,previous:Double?,firstFrame:Bool) -> Double? {
        guard sample.isFinite,sample >= 0,sample < Double(Int.max) else { return nil }
        if sample > 0 || firstFrame { return sample }
        guard let previous,previous.isFinite,previous >= 0,previous < Double(Int.max) else { return nil }
        return previous
    }

    struct Snapshot:Equatable,Sendable {
        let item:Media
        let seconds:Double?
        let play:Bool
        var jump:Int? { seconds.map { Int($0) } }
        var part:Int? { item.cid > 0 ? item.cid : nil }
        init?(_ item:Media,position:Double?,play:Bool) {
            guard item.kind == .video,item.episode == 0,!item.bv.trimmed.isEmpty,
                  item.interactive != true,item.episodeRestriction == nil else { return nil }
            self.item = item
            self.play = play
            // Never apply an unrelated episode's position to a CID-less selection.
            if item.cid > 0,let position,position.isFinite,position < Double(Int.max) {
                seconds = max(0,position)
            } else { seconds = nil }
        }
        func accepts(_ source:Media) -> Bool {
            source.kind == .video && source.episode == 0 && item.bv == source.bv &&
                source.interactive != true && source.episodeRestriction == nil &&
                (item.aid <= 0 || source.aid <= 0 || item.aid == source.aid) &&
                source.cid > 0 && (item.cid <= 0 || item.cid == source.cid)
        }
        func shouldCommit(_ next:Snapshot) -> Bool {
            if next.item.key != item.key || next.play != play { return true }
            guard let seconds,let position = next.seconds else { return next.seconds != nil }
            return abs(position-seconds) >= 1
        }

        // Before metadata, the requested row may not have a CID. Its play
        // intent still belongs to that row, but never import another part's
        // position. A known CID cannot fall back to a stale unresolved row.
        func loading(_ source:Media,position:Double,play:Bool) -> Snapshot? {
            guard source.bv == item.bv,item.aid <= 0 || source.aid <= 0 || item.aid == source.aid,
                  position.isFinite,position >= 0,position < Double(Int.max) else { return nil }
            if source.cid == 0,item.cid == 0 {
                guard source.kind == .video,source.episode == 0,source.interactive != true,
                      source.episodeRestriction == nil else { return nil }
                return Snapshot(item,position:nil,play:play)
            }
            guard accepts(source) else { return nil }
            let time = PortraitMainPlayerSyncPolicy.progress(sample:position,previous:seconds,firstFrame:false) ?? 0
            return Snapshot(source,position:time,play:play)
        }
    }

    // A profile or linked video can outlive the old portrait transport.
    // Restoring the screen and starting its sound are separate decisions.
    struct Departure:Equatable {
        enum Action { case yieldToOwner, preparePaused, resume }
        let scope:HistoryScope
        let listener:UUID?
        let output:PlayerRouteAudioPolicy?
        func action(scope current:HistoryScope,listener currentListener:UUID?,audioActive:Bool,
                    occupied:Bool,output currentOutput:PlayerRouteAudioPolicy,play:Bool) -> Action {
            guard scope == current,!occupied,!audioActive,
                  currentListener == nil || currentListener == listener else { return .yieldToOwner }
            guard play,let output,output == currentOutput,
                  output.headphone || output.output == .speaker else { return .preparePaused }
            return .resume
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
            guard let source,source.bv == slot.bv,!slot.bv.isEmpty,source.episode == 0,source.kind == .video,
                  slot.kind == .video,slot.episode == 0,
                  slot.aid <= 0 || source.aid <= 0 || slot.aid == source.aid else { return false }
            let expected = slot.cid > 0 ? slot.cid : (resolved ?? 0)
            if expected > 0 { return source.cid == expected }
            guard let original,original.key == slot.key else { return false }
            return original.aid <= 0 || source.aid <= 0 || original.aid == source.aid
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
        private var pendingSlot:String?
        private var pendingPause:UInt?
        private var fallbackPlay = false
        var savedShuffle:SavedShuffle? {
            guard let external,let cursor = external.shuffle.confirmed else { return nil }
            return .init(scope:scope,seat:seat,watchLater:external.watchLater,cursor:cursor)
        }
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
        func queueAction(slot:String,source:Media,playback:UUID?,pause:UInt,scope current:HistoryScope,
                         user:Int?,rows:[Media],watchLater:Bool) -> QueueAction? {
            guard !finished,let external,let playback,accepts(current,user:user,seat:seat),
                  external.watchLater == watchLater,external.original == rows,
                  let target = external.rows.first(where:{ $0.key == slot }),
                  source.kind == .video,source.episode == 0,source.interactive != true,
                  source.episodeRestriction == nil,source.bv == target.bv,
                  target.aid <= 0 || source.aid <= 0 || source.aid == target.aid,
                  target.cid == 0 || target.cid == source.cid else { return nil }
            return .init(visit:id,playback:playback,slot:slot,source:source.key,pause:pause)
        }
        @discardableResult func setShuffle(_ enabled:Bool,action:QueueAction,current:QueueAction?) -> Bool {
            guard !finished,action.visit == id,action == current,pendingRow == nil,
                  action.source == snapshot.item.key,let external,
                  external.slot(for:snapshot.item)?.key == action.slot else { return false }
            external.shuffle.set(enabled,at:action.slot)
            return external.shuffle.enabled == enabled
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
              playlist:[Media] = [],watchLater:Bool = false,shuffle:SavedShuffle? = nil) {
            guard let initial = Snapshot(item,position:position,play:play),initial.seconds != nil,
                  item.interactive != true else { return nil }
            if playlist.isEmpty {
                guard !watchLater else { return nil }
                external = nil
            } else {
                guard let queue = External(playlist,current:item,watchLater:watchLater) else { return nil }
                if let shuffle,shuffle.scope == scope,shuffle.seat == seat,shuffle.watchLater == watchLater,
                   shuffle.cursor.keys.contains(queue.rows[queue.entry].key) ||
                    queue.rows.contains(where:{ $0.key == shuffle.cursor.current }) {
                    queue.shuffle.set(true,at:queue.rows[queue.entry].key,previous:shuffle.cursor)
                }
                external = queue
            }
            snapshot = initial
            self.scope = scope
            self.seat = seat
        }
        func accepts(_ scope:HistoryScope,user:Int?,seat:UUID) -> Bool {
            self.seat == seat && self.scope.accepts(scope,loggedIn:user)
        }
        // A previous cover can still deliver progress while the same player
        // is moving back to the detail or into another presentation.
        func ownsProgress(loan:Loan?,scope current:HistoryScope,user:Int?) -> Bool {
            guard !finished,accepts(current,user:user,seat:seat) else { return false }
            if !shared { return loan == nil }
            return loan?.owns(self,scope:current,user:user,seat:seat) == true
        }
        // Only settled pages and explicit playback commands own activation.
        // A warmed neighbour never supplies its CID to the detail snapshot.
        func select(_ item:Media,part:Int?,position:Double?,play:Bool,previous:Bool = false,pause:UInt? = nil) {
            guard !finished else { return }
            var selected = item
            if let part,part > 0 {
                guard item.cid <= 0 || item.cid == part else { return }
                selected.cid = part
            }
            guard let next = Snapshot(selected,position:position,play:play) else { return }
            if let external {
                // A queued load can fail, or the sheet can close before its
                // initial frame. Keep the last real playback until confirmed.
                if let row = external.rows.first(where:{ $0.key == item.key }) ?? external.slot(for:selected),
                   row.bv == selected.bv,row.cid == 0 || row.cid == selected.cid {
                    pendingRow = next
                    pendingSlot = row.key
                    pendingPause = pause
                    fallbackPlay = snapshot.play
                    external.shuffle.stage(row.key,previous:previous)
                }
            } else { snapshot = next }
        }
        // A pause is authoritative before the next image arrives. Only veto
        // the last confirmed item's resume; do not transfer the pending CID,
        // its requested start offset or the automatic loading state to it.
        func pendingIntent(slot:String,source:Media,play:Bool,pause:UInt,manual:Bool = false) {
            guard !finished,let pendingRow,pendingSlot == slot,
                  pendingRow.loading(source,position:0,play:play) != nil,
                  manual || (pendingPause != nil && pendingPause != pause) else { return }
            pendingPause = pause
            if let updated = Snapshot(snapshot.item,position:snapshot.seconds,play:fallbackPlay && play) {
                snapshot = updated
            }
        }
        func observeLoading(_ source:Media,position:Double,play:Bool) {
            // Loading alone cannot advance the playlist's confirmed row or
            // the shuffle cursor, even when its BV matches the last row.
            guard !finished,pendingRow == nil,
                  let next = snapshot.loading(source,position:position,play:play) else { return }
            snapshot = next
        }
        func observe(_ source:Media,position:Double,play:Bool,final:Bool = false,
                     firstFrame:Bool = true,outputPlaying:Bool = false) {
            let selected = pendingRow ?? snapshot
            // An unresolved replacement in an explicit queue cannot take
            // ownership of a saved shuffle cursor with a placeholder zero.
            guard !finished,selected.accepts(source),
                  pendingRow == nil || firstFrame || (outputPlaying && position > 0),
                  let time = PortraitMainPlayerSyncPolicy.progress(sample:position,
                      previous:selected.item.cid == source.cid ? selected.seconds : nil,firstFrame:firstFrame),
                  let next = Snapshot(source,position:time,play:play),next.seconds != nil,
                  pendingRow != nil || final || snapshot.shouldCommit(next) else { return }
            if let external,pendingRow != nil {
                guard external.slot(for:source) != nil else { return }
                external.shuffle.confirm()
            }
            pendingRow = nil
            pendingSlot = nil
            pendingPause = nil
            snapshot = next
        }
        private(set) var departure:Departure?
        func finish(author:Media? = nil,bas:(item:Media,seconds:Int)? = nil,linked:Media? = nil,
                    departure:Departure? = nil) {
            guard !finished else { return }
            self.departure = departure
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
