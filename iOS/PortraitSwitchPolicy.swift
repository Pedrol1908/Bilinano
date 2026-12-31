// GPL-3.0 · PortraitPagerSwitchPolicy.kt and PortraitVideoPager.kt.
// The recommendation store de-duplicates entire BVs. Its persisted cursor
// must never be populated with temporary pages from an expanded collection.
struct PortraitSeries {
    let source:Media
    let parts:[EpisodeGuide.Row]
    let season:EpisodeGuide
    let episodes:[EpisodeGuide.Row]
    var available:Bool { !parts.isEmpty || !episodes.isEmpty }
    var identity:String { source.key }
    init?(source:Media,guide:EpisodeGuide,inherited:EpisodeGuide? = nil) {
        guard source.kind == .video,!source.bv.isEmpty,source.episode == 0,source.cid > 0,
              source.interactive != true else { return nil }
        self.source = source
        var cids = Set<Int>()
        let pages = (guide.groups.first { $0.id == -1 }?.rows ?? []).filter {
            $0.item.bv == source.bv && $0.item.cid > 0 && cids.insert($0.item.cid).inserted
        }
        parts = pages.count > 1 && pages.contains(where:{ $0.item.cid == source.cid }) ? pages : []
        let resolved:EpisodeGuide
        if guide.published.isEmpty,let inherited,inherited.published.contains(where:{ $0.item.bv == source.bv }) {
            resolved = inherited
        } else { resolved = guide }
        season = resolved
        episodes = resolved.published.contains(where:{ $0.item.bv == source.bv }) ? resolved.published : []
    }
    func groups(_ query:String,reverse:Bool) -> [EpisodeGuide.Group] {
        let filtered = parts.filter { $0.matches(query.trimmed) }
        var groups:[EpisodeGuide.Group] = []
        if !filtered.isEmpty { groups.append(.init(id:-1,name:"分 P",rows:filtered)) }
        if !episodes.isEmpty { groups += season.visible(collection:true,query:query,reversed:reverse) }
        return groups
    }
    func includes(_ item:Media) -> Bool {
        guard item.kind == .video,item.episode == 0,!item.bv.isEmpty,item.interactive != true,
              item.episodeRestriction == nil else { return false }
        if item.key == source.key { return true }
        if parts.contains(where:{ $0.item.key == item.key }) { return true }
        guard !episodes.isEmpty else { return false }
        return season.groups.contains { group in
            group.id >= 0 && group.rows.contains { row in
                row.item.bv == item.bv && (row.item.cid == item.cid || row.item.cid == 0)
            }
        }
    }
    func video(_ row:EpisodeGuide.Row) -> Media {
        var item = row.item
        item.title = row.part ? row.number + " · " + row.title : row.title
        if !row.cover.isEmpty { item.cover = row.cover }
        if item.name.isEmpty { item.name = source.name }
        if item.cover.isEmpty && row.part { item.cover = source.cover }
        return item
    }
    // PortraitCollectionPolicy.resolvePortraitCollectionNeighbors.
    func neighbors(includeSeason:Bool,reverse:Bool) -> (before:[Media],after:[Media]) {
        var before:[Media] = [],after:[Media] = []
        if let i = parts.firstIndex(where:{ $0.item.cid == source.cid }) {
            before = parts.prefix(i).map(video)
            after = parts.dropFirst(i+1).map(video)
        }
        let order = reverse ? Array(episodes.reversed()) : episodes
        if includeSeason,let i = order.firstIndex(where:{ $0.item.bv == source.bv }) {
            before = order.prefix(i).map(video) + before
            after += order.dropFirst(i+1).map(video)
        }
        return (before,after)
    }
    enum End:Equatable { case feed,stop,replay,target(Media) }
    // NextWatchSuggestion.resolveCollectionNextWatch. Display reversal
    // changes swipe neighbors only. Completion follows publication order.
    func end(mode:CompletionChoice,autoParts:Bool,autoList:Bool,includeSeason:Bool = true) -> End {
        if mode == .stop { return .stop }
        if mode == .repeatOne { return .replay }
        if let i = parts.firstIndex(where:{ $0.item.cid == source.cid }),i+1 < parts.count {
            guard mode != .automatic || autoParts else { return .stop }
            return .target(video(parts[i+1]))
        }
        guard includeSeason,let i = episodes.firstIndex(where:{ $0.item.bv == source.bv }) else {
            // Automatic continuation never falls through to a recommendation.
            return mode == .automatic ? .stop : .feed
        }
        guard mode != .automatic || autoList else { return .stop }
        guard i+1 < episodes.count || mode == .loop else { return .stop }
        let next = video(episodes[(i+1) % episodes.count])
        return next.key != source.key ? .target(next) : .replay
    }
}

struct PortraitDeck {
    private(set) var rows:[Media] = []
    private(set) var resolved:[String:Int] = [:]
    private var activated = Set<Int>()
    private var external = false
    private(set) var inherited:EpisodeGuide?
    private var received = 0
    // Explicit playlists are already filtered and keyed by BV + CID.
    // They do not advance the recommendation cursor.
    mutating func install(_ list:PortraitMainPlayerSyncPolicy.External) {
        self = PortraitDeck()
        external = true
        rows = list.rows
    }
    // Subsequent feed responses are cumulative. A late response cannot
    // remove expanded pages or introduce a second copy of the same BV.
    mutating func append(_ recommendations:[Media]) {
        guard received < recommendations.count else { return }
        var existing = Set(rows.map(\.id))
        for item in recommendations.dropFirst(received) where existing.insert(item.id).inserted {
            rows.append(item)
        }
        if initialBV == nil { initialBV = rows.first?.bv }
        received = recommendations.count
    }
    // Drop only the unread tail. Retain the committed slot and all later
    // slots already visited before a swipe back, including CID aliases.
    mutating func retainHistory(at key:String,pager:PortraitSwitchPolicy) -> Set<String>? {
        guard !external,key == pager.committed,let current = rows.firstIndex(where:{ $0.key == key }) else { return nil }
        let end = max(current,rows.lastIndex(where:{ pager.visited($0.key) }) ?? current)
        rows.removeSubrange((end+1)..<rows.count)
        let remaining = Set(rows.map(\.key))
        resolved = resolved.filter { remaining.contains($0.key) }
        received = 0
        return Set(rows.map(\.bv))
    }
    func cid(_ row:Media) -> Int? {
        row.cid > 0 ? row.cid : resolved[row.key]
    }
    func owns(_ original:Media?,slot:Media) -> Bool {
        guard let original else { return false }
        return original.key == slot.key ||
            (original.bv == slot.bv && original.cid > 0 && original.cid == cid(slot))
    }
    // A CID-less slot gains an alias once. A late callback for another part
    // of this BV must not retarget the slot or inherit the saved position.
    func accepts(_ source:Media,slot:Media) -> Bool {
        guard source.kind == .video,slot.kind == .video,source.episode == 0,slot.episode == 0,
              !slot.bv.isEmpty,source.bv == slot.bv,source.cid > 0,
              source.aid <= 0 || slot.aid <= 0 || source.aid == slot.aid else { return false }
        return cid(slot).map { $0 == source.cid } ?? true
    }
    func acceptsLoading(_ source:Media,slot:Media) -> Bool {
        guard source.interactive != true,source.episodeRestriction == nil else { return false }
        if source.cid > 0 { return accepts(source,slot:slot) }
        return source.cid == 0 && cid(slot) == nil && !slot.bv.isEmpty && source.bv == slot.bv &&
            source.kind == .video && source.episode == 0 && slot.kind == .video && slot.episode == 0 &&
            (slot.aid <= 0 || source.aid <= 0 || source.aid == slot.aid)
    }
    mutating func confirm(_ current:Media,slot:Media) {
        if slot.cid == 0,accepts(current,slot:slot) { resolved[slot.key] = current.cid }
    }
    private mutating func activate(_ series:PortraitSeries) {
        guard !series.episodes.isEmpty else { return }
        if series.season.collectionID > 0 { activated.insert(series.season.collectionID) }
        inherited = series.season
    }
    // PortraitCollectionPolicy.resolvePortraitActiveSeasonPlaybackInfo.
    // A recommendation may have a full episode picker without owning the
    // next page. An explicit playlist keeps its own order for every part.
    func includesSeason(_ series:PortraitSeries,at slot:Media) -> Bool {
        guard !external,!series.episodes.isEmpty,accepts(series.source,slot:slot),
              rows.contains(where:{ $0.key == slot.key }) else { return false }
        return slot.bv == initialBV || (series.season.collectionID > 0 && activated.contains(series.season.collectionID))
    }
    func end(_ series:PortraitSeries,at slot:Media,mode:CompletionChoice,automatic:Bool) -> PortraitSeries.End {
        guard !external,accepts(series.source,slot:slot),rows.contains(where:{ $0.key == slot.key }) else { return .feed }
        return series.end(mode:mode,autoParts:automatic,autoList:automatic,includeSeason:includesSeason(series,at:slot))
    }
    // PortraitVideoPager.NextWatchOverlay is an explicit five-second hint.
    // Resolve again on tap. Never advance the random order while previewing.
    func hint(at slot:Media,source:Media,series:PortraitSeries?,mode:CompletionChoice,
              list:PortraitMainPlayerSyncPolicy.External?) -> NextWatchPolicy.Target? {
        guard mode != .repeatOne,accepts(source,slot:slot),
              let index = rows.firstIndex(where:{ $0.key == slot.key }),external == (list != nil) else { return nil }
        let kind:NextWatchPolicy.Kind
        let item:Media
        if let list {
            guard let candidate = list.adjacent(from:slot.key,next:true,wrap:mode == .loop),
                  let position = rows.firstIndex(where:{ $0.key == candidate.key }) else { return nil }
            kind = .playlist(position)
            item = candidate
        } else if let series,series.identity == source.key,includesSeason(series,at:slot) {
            guard case let .target(candidate) = series.end(mode:mode == .loop ? .loop : .ordered,
                autoParts:true,autoList:true),series.includes(candidate) else { return nil }
            if let i = series.parts.firstIndex(where:{ $0.item.key == candidate.key }) { kind = .part(i) }
            else if let i = series.episodes.firstIndex(where:{ $0.item.key == candidate.key }) { kind = .collection(i) }
            else { return nil }
            item = candidate
        } else {
            guard let next = PlayerRemoteSession.adjacent(current:index,count:rows.count,next:true,wrap:mode == .loop)
                else { return nil }
            item = rows[next]
            kind = item.bv == source.bv ? .part(next) : .related
        }
        guard PortraitDetailPolicy.playable(item),source.bv != item.bv ||
                (cid(item).map { $0 != source.cid } ?? false) else { return nil }
        return .init(kind:kind,item:item)
    }
    // Resolve the original CID-less recommendation as an alias, keeping
    // its existing scroll identity, AVKit host and saved snapshot intact.
    @discardableResult mutating func expand(_ series:PortraitSeries,at slot:Media,enabled:Bool,reverse:Bool) -> Int {
        guard let i = rows.firstIndex(where:{ $0.key == slot.key }),accepts(series.source,slot:slot) else { return 0 }
        confirm(series.source,slot:slot)
        guard !external,series.available else { return 0 }
        let include = includesSeason(series,at:slot)
        if include { activate(series) }
        guard enabled else { return 0 }
        let plan = series.neighbors(includeSeason:include,reverse:reverse)
        var keys = Set(rows.map(\.key))
        var unknown = Set<String>()
        for row in rows where row.cid <= 0 {
            if let part = cid(row) { keys.insert(row.id + "#" + String(part)) }
            else { unknown.insert(row.bv) }
        }
        var videos = Set(rows.map(\.bv))
        func unique(_ video:Media) -> Bool {
            guard video.kind == .video,video.episode == 0,video.interactive != true,
                  !video.bv.isEmpty,video.episodeRestriction == nil,!unknown.contains(video.bv),
                  video.cid > 0 || !videos.contains(video.bv),keys.insert(video.key).inserted else { return false }
            videos.insert(video.bv)
            if video.cid == 0 { unknown.insert(video.bv) }
            return true
        }
        let before = plan.before.filter(unique)
        let after = plan.after.filter(unique)
        if !after.isEmpty { rows.insert(contentsOf:after,at:i+1) }
        if !before.isEmpty { rows.insert(contentsOf:before,at:i) }
        return before.count
    }
    // A preview is not a recommendation page. Do not advance the feed
    // cursor or append a duplicate of a slot already expanded from a series.
    mutating func selectUpload(_ target:Media,from slot:String,owner:Int) -> String? {
        guard owner > 0,target.kind == .video,target.episode == 0,target.mid == owner,
              !target.bv.isEmpty,target.episodeRestriction == nil,target.interactive != true,
              let origin = rows.firstIndex(where:{ $0.key == slot }),rows[origin].bv != target.bv else { return nil }
        if let existing = rows.first(where:{ $0.bv == target.bv && (target.cid == 0 || cid($0) == target.cid) }) {
            return existing.key
        }
        if let unresolved = rows.first(where:{ $0.bv == target.bv && cid($0) == nil }) {
            confirm(target,slot:unresolved)
            return unresolved.key
        }
        guard !rows.contains(where:{ $0.key == target.key }) else { return nil }
        rows.insert(target,at:origin+1)
        return target.key
    }
    // PortraitDetailVideoListPolicy: the server can omit the MID in a
    // watch-later row. Unlike an UP preview, it is not scoped to one owner.
    // Never advance the feed cursor or steal a different known part's slot.
    mutating func selectDetail(_ target:Media,from slot:String) -> String? {
        guard PortraitDetailPolicy.playable(target),
              let origin = rows.firstIndex(where:{ $0.key == slot }),rows[origin].bv != target.bv else { return nil }
        let matches = rows.filter { $0.bv == target.bv && PortraitDetailPolicy.playable($0) }
        if let exact = matches.first(where:{ target.cid == 0 || cid($0) == target.cid }) { return exact.key }
        if let unknown = matches.first(where:{ cid($0) == nil }) {
            confirm(target,slot:unknown)
            return unknown.key
        }
        guard !rows.contains(where:{ $0.key == target.key }) else { return nil }
        rows.insert(target,at:origin+1)
        return target.key
    }
    private var initialBV:String?
    // Tapping an episode activates that season even on a recommendation.
    // Exact BV+CID takes priority. An unresolved slot can take a known CID,
    // but a different known part of the same BV must not steal the tap.
    mutating func select(_ target:Media,from key:String,series:PortraitSeries,explicit:Bool = true) -> String? {
        guard !external,let origin = rows.firstIndex(where:{ $0.key == key }),
              rows[origin].bv == series.source.bv,cid(rows[origin]) == series.source.cid,
              target.key != series.source.key,series.includes(target) else { return nil }
        let include = explicit || includesSeason(series,at:rows[origin])
        guard include || (target.bv == series.source.bv && series.parts.contains(where:{ $0.item.key == target.key })) else { return nil }
        if target.cid > 0,let item = rows.first(where:{ $0.bv == target.bv && cid($0) == target.cid }) {
            guard item.key != key else { return nil }
            if include { activate(series) }
            return item.key
        }
        if let item = rows.first(where:{ $0.bv == target.bv && (target.cid <= 0 || cid($0) == nil) }) {
            guard item.key != key else { return nil }
            confirm(target,slot:item)
            if include { activate(series) }
            return item.key
        }
        guard !rows.contains(where:{ $0.key == target.key }) else { return nil }
        if include { activate(series) }
        rows.insert(target,at:origin+1)
        return target.key
    }
}

// A remote button is relative to the playing item, even if a later page
// is already being laid out. The picker and remote buttons use the same row
// identities. No traversal of an unrelated recommendation is permitted.
struct PortraitRemoteRoute {
    let slot:Media
    let inherited:EpisodeGuide?
    let foreground:Bool
    let blocked:Bool
    func matches(_ source:Media) -> Bool {
        !blocked && source.kind == .video && source.episode == 0 && source.cid > 0 &&
            !source.bv.isEmpty && source.bv == slot.bv && (slot.cid == 0 || slot.cid == source.cid) &&
            (slot.aid <= 0 || source.aid <= 0 || source.aid == slot.aid) &&
            source.interactive != true && source.episodeRestriction == nil
    }
    func target(_ source:Media,list:PortraitMainPlayerSyncPolicy.External?,series:PortraitSeries?,
                next:Bool,loop:Bool,reverse:Bool) -> Media? {
        guard matches(source) else { return nil }
        let destination:Media
        if let list {
            guard let item = list.adjacent(from:slot.key,next:next,wrap:loop) else { return nil }
            destination = item
        } else {
            guard let series,series.identity == source.key,series.available else { return nil }
            let part = series.parts.firstIndex { $0.item.cid == source.cid }
            let episode = series.episodes.firstIndex { $0.item.bv == source.bv }
            if let index = PlayerRemoteSession.adjacent(current:part,count:series.parts.count,
                next:next,wrap:loop && series.episodes.count < 2) {
                destination = series.video(series.parts[index])
            } else if let index = PlayerRemoteSession.adjacent(current:episode,count:series.episodes.count,
                next:next != reverse,wrap:loop) {
                destination = series.video(series.episodes[index])
            } else { return nil }
            guard series.includes(destination) else { return nil }
        }
        guard destination.bv != source.bv || (destination.cid > 0 && destination.cid != source.cid),
              destination.kind == .video,!destination.bv.isEmpty,destination.episode == 0,
              destination.interactive != true,destination.episodeRestriction == nil else { return nil }
        return destination
    }
    func permits(systemBackground:Bool,currentAudio:Bool,destinationAudio:Bool) -> Bool {
        !blocked && ((foreground && !systemBackground) || (currentAudio && destinationAudio))
    }
}

// One value per feed session. Keys are Media.key (BV and CID), not array indices.
struct PortraitSwitchPolicy {
    // Geometry belongs to one layout. Recomputing its page height with a
    // newly appended feed or an expanded collection can select another BV.
    struct Layout:Equatable,Sendable {
        let generation:UInt
        let offset,pageHeight:Double
        let width:Double
        private let count:Int
        private let index:Int?
        private let slot:String?
        init(generation:UInt,height:Double,offset:Double,keys:[String],width:Double = 0) {
            self.generation = generation
            self.offset = offset
            self.width = width
            count = keys.count
            pageHeight = keys.isEmpty ? 0 : height / Double(keys.count)
            guard pageHeight.isFinite,pageHeight > 1,offset.isFinite else {
                index = nil
                slot = nil
                return
            }
            let page = (offset / pageHeight).rounded()
            guard page >= 0,page < Double(keys.count) else {
                index = nil
                slot = nil
                return
            }
            index = Int(page)
            slot = keys[Int(page)]
        }
        func matches(_ keys:[String],generation:UInt) -> Bool {
            guard self.generation == generation,let index,count == keys.count else { return false }
            return keys[index] == slot && !keys[index].isEmpty
        }
        var centered:String? {
            guard let index,abs(offset - Double(index)*pageHeight) <= min(1,pageHeight/4) else { return nil }
            return slot
        }

        // A second finger-down can interrupt deceleration. Keep the first
        // measurement until idle so a resize mid-fling cannot impersonate
        // a second, valid swipe in a different window.
        func swipeOrigin(previous:Layout?,scrolling:Bool) -> Layout {
            guard scrolling,let previous,previous.generation == generation else { return self }
            return previous
        }
        func canObserve(_ keys:[String],generation:UInt) -> Bool {
            guard self.generation == generation,count == keys.count,count > 0,
                  offset.isFinite,pageHeight.isFinite,pageHeight > 1,width.isFinite,width > 1 else { return false }
            // Rubber-banding or a resize can leave the offset beyond both
            // ends. It can initiate a repair, never commit a different CID.
            return index == nil || matches(keys,generation:generation)
        }

        // PortraitVideoPager commits settledPage only. Rotation can place
        // another page exactly at the old offset without any swipe. Compare
        // page dimensions, not total height, so appending rows is harmless.
        enum Landing:Equatable { case wait,restore,commit }
        func landing(from start:Layout?,owner:String?,target:String?,scrolling:Bool) -> Landing {
            guard !scrolling,let key = centered,let owner else { return .wait }
            if let target { return key == target ? .commit : .wait }
            if key == owner { return .commit }
            guard let start,start.generation == generation,start.pageHeight > 1,
                  abs(start.pageHeight - pageHeight) <= 1,abs(start.width - width) <= 1 else { return .restore }
            return .commit
        }
    }

    // Hold the settledPage and its original order for the entire fling.
    // A temporary split-view resize can otherwise end at the original size
    // with a different row exactly centered. Appending pages is still safe.
    struct Travel:Sendable {
        let origin:Layout
        let owner:String
        private let initial:[String]
        private(set) var interrupted = false
        init?(_ origin:Layout?,owner:String?,keys:[String]) {
            guard let origin,let owner,!owner.isEmpty,keys.contains(owner),
                  origin.canObserve(keys,generation:origin.generation) else { return nil }
            self.origin = origin
            self.owner = owner
            self.initial = keys
        }
        func sameSize(_ sample:Layout) -> Bool {
            origin.generation == sample.generation && abs(sample.pageHeight-origin.pageHeight) <= 1 &&
                abs(sample.width-origin.width) <= 1
        }
        mutating func observe(_ sample:Layout) {
            if !sameSize(sample) { interrupted = true }
        }
        func landing(_ position:Layout,keys:[String],owner:String?,target:String?,scrolling:Bool) -> Layout.Landing {
            let action = position.landing(from:origin,owner:owner,target:target,scrolling:scrolling)
            guard action == .commit,target == nil,position.centered != owner else { return action }
            guard !interrupted,self.owner == owner,sameSize(position),keys.starts(with:initial) else { return .restore }
            return .commit
        }
    }

    struct Recenter:Equatable,Sendable {
        let layout:Layout
        let key:String
        init?(layout:Layout?,keys:[String],generation:UInt,owner:String?,pending:String?,busy:Bool) {
            // UIKit can end an interrupted auto-advance exactly on the old
            // page. Only an outstanding playback slot can overrule that
            // centered geometry. A real swipe has already cleared the slot.
            guard !busy,let layout,layout.canObserve(keys,generation:generation),
                  let owner,!owner.isEmpty,keys.contains(owner),pending == nil || pending == owner,
                  layout.centered == nil || (pending == owner && layout.centered != owner) else { return nil }
            self.layout = layout
            self.key = owner
        }
    }

    // PortraitVideoPager.onPreviewKeyEvent traverses the page order. The
    // system's next/previous command may instead follow shuffle history.
    enum Key:Sendable {
        case previous,next,toggle
        func destination(from owner:String,keys:[String],layout:Layout?,generation:UInt) -> String? {
            guard self != .toggle,let layout,layout.matches(keys,generation:generation),
                  layout.centered == owner,let index = keys.firstIndex(of:owner) else { return nil }
            let target = index + (self == .previous ? -1 : 1)
            guard keys.indices.contains(target),!keys[target].isEmpty,keys[target] != owner else { return nil }
            return keys[target]
        }
    }

    struct Snapshot:Equatable {
        let position:Double
        let play:Bool
    }

    // PortraitVideoPager.requestPortraitPlaybackForPage. Selecting a row
    // scrolls to it; it is not an explicit Play. Only an actual Play button
    // supersedes the pause stored for a previously visited part. A fresh
    // portrait page starts at zero without reading regular video history.
    struct PageStart:Equatable {
        let seconds:Double
        let play:Bool?
        init(saved:Snapshot?,selected:Bool,external:Bool,playButton:Bool) {
            seconds = saved?.position ?? 0
            if playButton { play = true }
            else if let saved { play = saved.play }
            else { play = selected || external ? true : nil }
        }
    }

    // The detail may disappear after a feed reset or a second navigation
    // to the same BV. The original slot and generation must both survive.
    struct DetailOrigin:Hashable,Sendable {
        let key:String
        let generation:UInt
        func matches(slot:String,generation:UInt) -> Bool {
            !key.isEmpty && slot == key && generation == self.generation
        }
    }

    private(set) var committed:String?
    private var suspended:Bool?
    private var suspendedPause:UInt = 0
    private var snapshots:[String:Snapshot] = [:]
    private var order:[String] = []
    private var advanceTarget:String?
    private var advancedFrom:String?
    private(set) var pendingPresentation:String?

    // PortraitVideoPager.shouldAllowPortraitPlayback. A background setting
    // never authorizes a previous tab or an already dismissed presentation.
    static func allowsPlayback(current:Bool,resumed:Bool,background:Bool) -> Bool {
        current && (resumed || background)
    }

    // PortraitVideoPager.handlePlaybackEnd uses pendingAutoAdvanceSlot as
    // the playing page while the visible pager is still catching up. A user
    // swipe clears pendingPresentation before its first scrolling frame.
    func acceptsEnd(slot:String,scrolling:Bool,focus:String?) -> Bool {
        guard committed == slot,suspended == nil,advanceTarget == nil else { return false }
        if let pendingPresentation {
            return pendingPresentation == slot && (focus == nil || focus == slot)
        }
        return !scrolling && focus == nil
    }
    // Automatic playback owns the next source immediately. Only manual
    // page requests wait for the scroll to settle before changing ownership.
    mutating func commitPlaybackEnd(from old:String,to key:String,keys:[String],
                                    background:Bool,allowsBackground:Bool) -> Bool {
        guard !background || allowsBackground,committed == old,suspended == nil,advanceTarget == key,
              key != old,!key.isEmpty,keys.contains(old),keys.contains(key) else { return false }
        forget(old)
        forget(key)
        advancedFrom = nil
        advanceTarget = nil
        committed = key
        pendingPresentation = key
        return true
    }
    mutating func commitBackground(from old:String,to key:String,keys:[String]) -> Bool {
        commitPlaybackEnd(from:old,to:key,keys:keys,background:true,allowsBackground:true)
    }
    mutating func userBeganScrolling() {
        pendingPresentation = nil
        cancelHandoff()
    }

    mutating func seed(keys:[String],at key:String? = nil) -> String? {
        guard committed == nil,let first = key ?? keys.first,!first.isEmpty,keys.contains(first) else { return nil }
        committed = first
        return first
    }
    mutating func alignEntry(_ key:String) {
        guard committed == key,advanceTarget == nil else { return }
        pendingPresentation = key
    }

    // Explicit ownership transfer only. The live drag path warms neighbours
    // without passing through this method, then commits via settle.
    mutating func cross(_ page:Int,keys:[String]) -> String? {
        guard pendingPresentation == nil,advanceTarget == nil,keys.indices.contains(page),!keys[page].isEmpty,
              keys[page] != committed else { return nil }
        committed = keys[page]
        suspended = nil
        advancedFrom = nil
        return committed
    }

    // ScrollPosition may still report the prior page, or nil, when the idle
    // event arrives. In that case trust only geometry aligned to a whole page.
    // offset is relative to the content origin, height is one full page.
    mutating func settle(candidate:String?,keys:[String],scrolling:Bool,offset:Double,height:Double) -> String? {
        guard !scrolling,height.isFinite,height > 0,offset.isFinite else { return nil }
        let page = offset / height
        let nearest = page.rounded()
        guard nearest >= 0,nearest < Double(keys.count),abs(page - nearest) < 0.5 else { return nil }
        let key = keys[Int(nearest)]
        guard !key.isEmpty,candidate == key || abs(offset - nearest * height) <= min(1,height / 4) else { return nil }
        if let pendingPresentation {
            guard key == pendingPresentation,key == committed,
                  abs(offset - nearest * height) <= min(1,height / 4) else { return nil }
            self.pendingPresentation = nil
        }
        guard key != committed else {
            if candidate == committed { advanceTarget = nil }
            return nil
        }
        advancedFrom = key == advanceTarget ? committed : nil
        if let advancedFrom {
            // Re-entering the completed page must not seek back to its end.
            forget(advancedFrom)
            forget(key)
        }
        advanceTarget = nil
        suspended = nil
        committed = key
        return key
    }

    // Capture once, before pausing the player. A subsequent background
    // notification must not replace the user's intent with the system pause.
    mutating func suspend(key:String,play:Bool,pause:UInt = 0) {
        guard committed == key,suspended == nil else { return }
        suspendedPause = pause
        suspended = play
    }
    func suspendedIntent(key:String,pause:UInt) -> Bool? {
        guard committed == key,let suspended else { return nil }
        return suspended && suspendedPause == pause
    }
    mutating func resume(key:String,pause:UInt = 0) -> Bool? {
        guard committed == key else { return nil }
        defer { suspended = nil }
        return suspendedIntent(key:key,pause:pause)
    }

    // An explicit remote step starts the destination at zero, but retains
    // the interrupted source for a later manual swipe back to that page.
    mutating func remote(from old:String,to key:String,keys:[String],position:Double,play:Bool) -> Bool {
        guard suspended == nil,advanceTarget == nil,committed == old,key != old,
              !key.isEmpty,keys.contains(old),keys.contains(key) else { return false }
        advancedFrom = nil
        remember(key:old,position:position,play:play)
        forget(key)
        committed = key
        pendingPresentation = key
        return true
    }

    private mutating func forget(_ key:String) {
        snapshots[key] = nil
        order.removeAll { $0 == key }
    }

    // Save at the settled handoff before restoring the new page. Match
    // the pager's 128-entry insertion order.
    mutating func remember(key:String,position:Double,play:Bool,firstFrame:Bool = true) {
        guard !key.isEmpty,key != advancedFrom,position.isFinite,position < Double(Int.max) else { return }
        guard let time = PortraitMainPlayerSyncPolicy.progress(sample:max(0,position),
            previous:snapshots[key]?.position,firstFrame:firstFrame) else { return }
        if snapshots[key] == nil { order.append(key) }
        snapshots[key] = Snapshot(position:time,play:play)
        if order.count > 128 { snapshots[order.removeFirst()] = nil }
    }

    // An in-flight request can be paused and immediately swiped away.
    // Its installed item might still be absent. Keep an existing fractional
    // cursor instead of replacing it with the loading player's zero.
    mutating func rememberLoading(key:String,position:Double,play:Bool) {
        guard position.isFinite,position >= 0 else { return }
        remember(key:key,position:position,play:play,firstFrame:snapshots[key] == nil)
    }

    mutating func restore(key:String) -> Snapshot? {
        guard committed == key else { return nil }
        if advancedFrom != nil {
            advancedFrom = nil
            return Snapshot(position:0,play:true)
        }
        return snapshots[key]
    }
    func visited(_ key:String) -> Bool { snapshots[key] != nil }

    // A same-BV part obeys the parts preference. Only explicit queues
    // consult the independent list preference at a different-BV boundary.
    private static func nextPart(_ key:String,_ next:String) -> Bool {
        let current = key.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        let target = next.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        guard current.count == 2,!current[0].isEmpty,target.count == 2,current[0] == target[0],
              let previous = Int(current[1]),previous >= 0,let cid = Int(target[1]),cid > 0 else { return false }
        return cid != previous
    }

    mutating func handoff(from source:String,to next:String,keys:[String],completed:Bool) -> Bool {
        guard committed == source,next != source,suspended == nil,advanceTarget == nil,
              keys.contains(next) else { return false }
        if completed { advanceTarget = next }
        return true
    }
    mutating func cancelHandoff() { advanceTarget = nil }

    // PortraitPlaybackAdvancePolicy.kt and PlaybackCompletionPolicy.kt.
    // Resolve a candidate first so a disallowed destination cannot change the deck.
    mutating func finish(key:String,keys:[String],scrolling:Bool,active:Bool,
                         mode:CompletionChoice,automatic:Bool,externalAutomatic:Bool = false,
                         list:PortraitMainPlayerSyncPolicy.External? = nil) -> CompletionChoice.Action {
        guard active,!scrolling,suspended == nil,advanceTarget == nil,key == committed,
              let index = keys.firstIndex(of:key) else { return .stop }
        if let list,list.shuffle.enabled {
            guard mode != .stop else { return .stop }
            if mode == .repeatOne { return .repeatCurrent }
            guard let destination = list.adjacent(from:key,next:true,wrap:mode == .loop),
                  let target = keys.firstIndex(of:destination.key),target != index else { return .stop }
            let related = Self.nextPart(key,destination.key)
            guard mode != .automatic || (related ? automatic : externalAutomatic) else { return .stop }
            advanceTarget = destination.key
            return .entry(target)
        }
        let related = index + 1 < keys.count && Self.nextPart(key,keys[index + 1])
        let result = mode.next(current:0,parts:[],index:index,count:keys.count,
                               autoParts:false,autoList:related ? automatic : externalAutomatic)
        if case .entry(let next) = result { advanceTarget = keys[next] }
        return result
    }
}
