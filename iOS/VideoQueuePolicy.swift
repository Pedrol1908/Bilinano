// GPL-3.0 · PlaylistManager, EndScreenNextPromptPolicy and PlayerUpNextAndDrawerOverlays
import Foundation

// Use BV + CID identities rather than offsets while editing the order.
// A fixed permutation also makes the countdown and the actual next title agree.
struct VideoTraversal:Codable,Equatable,Sendable {
    var order:[String] = []
    var played:Set<String> = []
    var back:[String] = []
    var forward:[String] = []

    mutating func replace(_ old:String,with key:String) {
        order = order.map { $0 == old ? key : $0 }
        if played.remove(old) != nil { played.insert(key) }
        back = back.map { $0 == old ? key : $0 }
        forward = forward.map { $0 == old ? key : $0 }
    }
    mutating func reconcile(_ keys:[String],active:String?,editing:Bool) {
        var available = Set(keys)
        played.formIntersection(available)
        if let active { played.insert(active) }
        back = Array(back.filter(available.contains).suffix(256))
        forward = editing ? [] : Array(forward.filter(available.contains).suffix(256))
        if let active {
            while back.last == active { back.removeLast() }
            while forward.last == active { forward.removeLast() }
        }
        order = order.filter { available.remove($0) != nil }
        order += available.shuffled()
    }
    mutating func advance(from:String,to:String,all:[String],goingBack:Bool) {
        if goingBack && back.last == to {
            back.removeLast()
            forward.append(from)
        } else {
            if forward.last == to { forward.removeLast() }
            else { forward.removeAll() }
            back.append(from)
            if back.count > 256 { back.removeFirst(back.count - 256) }
        }
        if played.isSuperset(of:all) { played = [from]; order = all.shuffled() }
        played.insert(to)
    }
    func peek(current:String,wrap:Bool) -> String? {
        if let key = forward.last,key != current { return key }
        if let key = order.first(where:{ $0 != current && !played.contains($0) }) { return key }
        return wrap ? order.first(where:{ $0 != current }) : nil
    }
}

// NearbyPlaybackBridge.restoreQueueContext / PlaylistManager. The received
// transport belongs to this playback session only, never the saved drawer.
struct NearbyVideoOrder:Equatable,Sendable {
    let scope:HistoryScope
    let origin:ExternalPlaylistSource
    private(set) var mode:PlaylistMode?
    let partBV:String?
    private let receivedParts:[Int]
    private(set) var reversed = false
    private(set) var resolved = false
    private(set) var keys:[String]
    private(set) var active:String
    private(set) var choice:CompletionChoice?
    private var traversal = VideoTraversal()
    var shuffled:Bool { choice == nil && mode == .shuffle }
    var external:String {
        switch origin {
        case .none:return ""
        case .watchLater:return "WATCH_LATER"
        case .favorite:return "FAVORITE"
        case .space:return "SPACE"
        case .unknown:return "UNKNOWN"
        }
    }
    var completion:CompletionChoice? {
        if let choice { return choice }
        switch mode {
        case .shuffle,.repeatAll:return .loop
        case .repeatOne:return .repeatOne
        case .sequential:return .ordered
        case nil:return nil
        }
    }
    init?(scope:HistoryScope,video:Media,entries:[Media],parts:[Int],index:Int,
          mode:String,external:Bool,origin:String) {
        guard VideoUpNext.eligible(video),video.cid > 0 else { return nil }
        self.scope = scope
        self.mode = PlaylistMode(rawValue:mode)
        if external {
            switch origin {
            case "WATCH_LATER":self.origin = .watchLater
            case "FAVORITE":self.origin = .favorite
            case "SPACE":self.origin = .space
            default:self.origin = .unknown
            }
        } else {
            self.origin = .none
        }
        if entries.isEmpty {
            guard !external,parts.indices.contains(index),parts[index] == video.cid,parts.allSatisfy({ $0 > 0 })
            else { return nil }
            partBV = video.bv
            receivedParts = parts
            keys = parts.map { String($0) }
        } else {
            guard entries.indices.contains(index),entries[index].key == video.key,
                  entries.allSatisfy({ VideoUpNext.eligible($0) }) else { return nil }
            partBV = nil
            receivedParts = []
            keys = entries.map(\.key)
            resolved = true
        }
        guard (2...24).contains(keys.count),Set(keys).count == keys.count else { return nil }
        active = keys[index]
        if shuffled { traversal.reconcile(keys,active:active,editing:false) }
    }
    // A nearby frame may represent only a 24-part window. After the local
    // metadata arrives, walk the real catalogue, including its omitted parts.
    mutating func resolveParts(_ ids:[Int]) -> Bool {
        guard partBV != nil,ids.count > 1,ids.allSatisfy({ $0 > 0 }),Set(ids).count == ids.count,
              let cid = Int(active),ids.contains(cid) else { return false }
        if !resolved {
            let sample = receivedParts.compactMap { ids.firstIndex(of:$0) }
            reversed = sample.count > 1 && zip(sample,sample.dropFirst()).allSatisfy { $0.0 > $0.1 }
        }
        resolved = true
        keys = (reversed ? Array(ids.reversed()) : ids).map { String($0) }
        if shuffled { traversal.reconcile(keys,active:active,editing:false) }
        return true
    }
    mutating func reverseParts() {
        guard partBV != nil,resolved else { return }
        reversed.toggle()
        keys.reverse()
    }
    mutating func choose(_ value:CompletionChoice) {
        choice = value
        traversal = VideoTraversal()
    }
    mutating func shuffle() {
        guard !shuffled else { return }
        choice = nil
        mode = .shuffle
        traversal = VideoTraversal()
        traversal.reconcile(keys,active:active,editing:false)
    }
    private func key(for media:Media) -> String? {
        guard VideoUpNext.eligible(media) else { return nil }
        if let partBV {
            guard media.bv == partBV,media.cid > 0 else { return nil }
            return String(media.cid)
        }
        return keys.contains(media.key) ? media.key : media.id + "#0"
    }
    func owns(_ media:Media,entries:[Media],scope:HistoryScope) -> Bool {
        self.scope == scope && key(for:media) == active &&
            (partBV == nil ? entries.map(\.key) == keys : entries.isEmpty)
    }
    mutating func select(_ media:Media,entries:[Media],scope:HistoryScope,back:Bool = false) -> Bool {
        guard self.scope == scope,let key = key(for:media),keys.contains(key),
              partBV == nil ? entries.map(\.key) == keys : entries.isEmpty else { return false }
        guard active != key else { return true }
        if shuffled {
            if back,traversal.back.last == key {
                traversal.back.removeLast()
                traversal.forward.append(active)
            } else if !back,traversal.forward.last == key {
                traversal.forward.removeLast()
                traversal.back.append(active)
                traversal.played.insert(key)
            } else {
                traversal.forward.removeAll()
                traversal.advance(from:active,to:key,all:keys,goingBack:false)
            }
        }
        active = key
        return true
    }
    func step(next:Bool,automatic:Bool,mode:CompletionChoice,allowAuto:Bool) -> CompletionChoice.Action {
        guard resolved,let index = keys.firstIndex(of:active),keys.count > 1 else { return .stop }
        if automatic {
            if mode == .repeatOne { return .repeatCurrent }
            if mode == .stop || (mode == .automatic && !allowAuto) { return .stop }
        }
        let target:Int
        if shuffled {
            let key = next ? traversal.peek(current:active,wrap:true) : traversal.back.last ?? keys.last
            guard let key,key != active,let position = keys.firstIndex(of:key) else { return .stop }
            target = position
        } else {
            let candidate = index + (next ? 1 : -1)
            guard keys.indices.contains(candidate) || mode == .loop else { return .stop }
            target = (candidate + keys.count) % keys.count
        }
        if partBV != nil,let cid = Int(keys[target]) { return .part(cid) }
        return .entry(target)
    }
}

// DetailRelatedVisibility and FullscreenRelatedVisibility. UserDefaults
// supplies the stored preference synchronously; the upstream default is on.
enum RelatedVisibility {
    static let key = "show_detail_related_videos"
    static func visible(_ preference:Bool?) -> Bool { preference == true }
    static func showQueue(_ preference:Bool?,external:Bool,edited:Bool) -> Bool {
        visible(preference) || external || edited
    }
    static func section(_ preferred:Int,visible:Bool,comments:Bool) -> Int {
        preferred == 3 && !visible ? (comments ? 1 : 2) : preferred
    }
    static func tabs(_ preference:Bool?,available:Bool,queue:Bool,external:Bool,chapters:Bool) -> [Int] {
        var result = [Int]()
        if available,visible(preference) { result.append(0) }
        // VideoUpNext contains only explicitly added items. Automatically
        // selected suggestions stay in recommendations and never enter it.
        if (available || external),showQueue(preference,external:external,edited:queue) { result.append(1) }
        if chapters { result.append(2) }
        return result
    }
}

enum ExternalQueueSelection {
    static func accepts(_ item:Media,at index:Int,in list:[Media],current:Media) -> Bool {
        list.indices.contains(index) && list[index] == item && VideoUpNext.valid(item,current:current)
    }
}

struct VideoUpNext:Sendable {
    private(set) var lineup:[Media] = []
    private(set) var selected:String?
    private(set) var designated:String?
    private(set) var shuffled = false
    private(set) var loop = false
    private(set) var revision = UUID()
    private var traversal = VideoTraversal()

    var current:Media? { lineup.first { $0.key == selected } }
    var items:[Media] { lineup.filter { $0.key != selected } }
    var previous:Media? {
        if shuffled { return lineup.first { $0.key == traversal.back.last && $0.key != selected } }
        guard let i = lineup.firstIndex(where:{ $0.key == selected }),lineup.count > 1 else { return nil }
        if i > 0 { return lineup[i-1] }
        return loop ? lineup.last : nil
    }
    var snapshot:PlaylistSnapshot {
        PlaylistSnapshot(items:lineup,currentIndex:lineup.firstIndex { $0.key == selected } ?? -1,
            savedTransport:PlaylistTransport(playlistMode:loop ? .repeatAll : .sequential,shuffleEnabled:shuffled),
            isExternal:false,source:.none,nextOverrideIndex:lineup.firstIndex { $0.key == designated },
            userEdited:true,traversal:traversal)
    }
    init(stored:PlaylistSnapshot? = nil) {
        guard let stored,!stored.isExternal,stored.source == .none else { return }
        let preference = PlaylistPolicy.resolveRestoredTransport(storedMode:stored.savedTransport.playlistMode,
                                                                 storedShuffle:stored.savedTransport.shuffleEnabled)
        shuffled = preference.shuffleEnabled
        loop = preference.playlistMode == .repeatAll
        let requested = PlaylistPolicy.resolveStartIndex(count:stored.items.count,requested:stored.currentIndex)
        let preferred = PlaylistPolicy.validNextOverride(stored.nextOverrideIndex,current:requested,count:stored.items.count)
        var seen = Set<String>()
        lineup = stored.items.filter { Self.eligible($0) && seen.insert($0.key).inserted }
        if stored.items.indices.contains(requested),seen.contains(stored.items[requested].key) {
            selected = stored.items[requested].key
        } else { selected = lineup.first?.key }
        if let preferred { designated = stored.items[preferred].key }
        traversal = stored.traversal ?? VideoTraversal()
        reconcile(editing:false)
    }
    static func eligible(_ item:Media) -> Bool {
        item.kind == .video && item.episode == 0 && item.cid >= 0 && item.interactive != true &&
            item.episodeRestriction == nil && CacheJob.validBV(item.bv)
    }
    static func matches(_ lhs:Media,_ rhs:Media) -> Bool {
        lhs.bv == rhs.bv && (lhs.cid == rhs.cid || lhs.cid == 0 || rhs.cid == 0)
    }
    static func valid(_ item:Media,current:Media) -> Bool {
        eligible(item) && !matches(item,current)
    }
    private mutating func reconcile(editing:Bool = true) {
        let keys = lineup.map(\.key)
        if let selected,!keys.contains(selected) { self.selected = keys.first }
        if let designated,designated == selected || !keys.contains(designated) { self.designated = nil }
        traversal.reconcile(keys,active:selected,editing:editing)
        revision = UUID()
    }
    private func index(for item:Media) -> Int? {
        lineup.firstIndex { $0.key == item.key } ?? lineup.firstIndex { Self.matches($0,item) }
    }
    // Adopt only after a rendered frame. A stale request or failed resolution
    // must leave the previous selection and the one-shot override intact.
    @discardableResult mutating func confirm(_ item:Media,goingBack:Bool = false,partOrigin:String? = nil,
                                            obsolete:Media? = nil) -> Bool {
        guard Self.eligible(item),item.cid > 0 else { return false }
        if let obsolete {
            guard Self.eligible(obsolete),obsolete.bv == item.bv,obsolete.cid > 0,
                  obsolete.cid != item.cid else { return false }
            if let old = lineup.firstIndex(where:{ $0.key == obsolete.key }) {
                // Collapse into an already queued real part without consuming
                // any other override or starting a fresh shuffle round.
                if lineup.contains(where:{ $0.key == item.key }) { lineup.remove(at:old) }
                else { lineup[old] = item }
                traversal.replace(obsolete.key,with:item.key)
                if designated == obsolete.key { designated = nil }
                if selected == obsolete.key { selected = item.key }
                if selected == item.key {
                    reconcile(editing:false)
                    return true
                }
            }
        }
        // When a multipart video advances to a part outside the queue, retain
        // its position. An explicitly queued CID always owns its own row.
        let index:Int
        if let exact = self.index(for:item) {
            index = exact
        } else {
            guard let partOrigin,partOrigin == selected,
                  let active = lineup.firstIndex(where:{ $0.key == partOrigin && $0.bv == item.bv }) else { return false }
            index = active
        }
        let old = lineup[index].key
        if selected == item.key { return false }
        var resolved = item
        if lineup[index].cid == item.cid,!lineup[index].title.isEmpty {
            resolved.title = lineup[index].title
        }
        lineup[index] = resolved
        if let selected,selected != old {
            traversal.advance(from:selected,to:item.key,all:lineup.map(\.key),goingBack:goingBack)
        }
        if designated == old { designated = nil }
        selected = item.key
        reconcile(editing:false)
        return true
    }
    // Editing on a new detail opts that video into the queue. Merely opening
    // an unrelated video must not replace a restored selection or autoplay it.
    @discardableResult mutating func put(_ item:Media,first:Bool,current:Media) -> Bool {
        guard Self.eligible(current),current.cid > 0,Self.valid(item,current:current) else { return false }
        if index(for:item) != nil && !first { return false }
        if index(for:current) == nil {
            // A cleared queue retains its playing row only until another title opens.
            if lineup.count == 1 { lineup = []; selected = nil; traversal = VideoTraversal() }
            lineup.insert(current,at:0)
        }
        _ = confirm(current)
        var candidate = item
        if let i = index(for:item) {
            guard lineup[i].key != selected else { return false }
            candidate = lineup.remove(at:i)
            if candidate.cid == 0 && item.cid > 0 { candidate = item }
        }
        if first,let position = lineup.firstIndex(where:{ $0.key == selected }) {
            lineup.insert(candidate,at:position+1)
            designated = candidate.key
        } else { lineup.append(candidate) }
        reconcile()
        return true
    }
    mutating func appendPage(_ videos:[Media],current:Media,revision expected:UUID) {
        guard revision == expected else { return }
        for item in videos { put(item,first:false,current:current) }
    }
    mutating func remove(_ item:Media) {
        guard item.key != selected,let index = lineup.firstIndex(where:{ $0.key == item.key }) else { return }
        lineup.remove(at:index)
        reconcile()
    }
    mutating func move(_ from:Int,to:Int) {
        let indices = lineup.indices.filter { lineup[$0].key != selected }
        guard from != to,indices.indices.contains(from),indices.indices.contains(to) else { return }
        var queue = items
        let moved = queue.remove(at:from)
        queue.insert(moved,at:to)
        for (index,value) in zip(indices,queue) { lineup[index] = value }
        reconcile()
    }
    mutating func clear() {
        lineup = current.map { [$0] } ?? []
        designated = nil
        traversal = VideoTraversal()
        reconcile()
    }
    mutating func setShuffle(_ value:Bool) {
        guard value != shuffled else { return }
        shuffled = value
        traversal = VideoTraversal()
        reconcile()
    }
    mutating func setLoop(_ value:Bool) {
        guard value != loop else { return }
        loop = value
        reconcile(editing:false)
    }
    func queued(after item:Media,mode:CompletionChoice) -> Media? {
        guard mode != .stop,mode != .repeatOne,selected == item.key,
              let index = lineup.firstIndex(where:{ $0.key == selected }),lineup.count > 1 else { return nil }
        if let designated,let override = lineup.first(where:{ $0.key == designated }) { return override }
        let wrap = loop || mode == .loop
        if shuffled {
            guard let key = traversal.peek(current:item.key,wrap:wrap) else { return nil }
            return lineup.first { $0.key == key }
        }
        if index+1 < lineup.count { return lineup[index+1] }
        return wrap ? lineup.first : nil
    }
    // NextPlaybackResolver: local video queues never preempt parts or a
    // collection. Direct taps in the drawer remain explicit user choices.
    func next(current:Media,related:[Media],mode:CompletionChoice,allowRelated:Bool,
              hasNextPart:Bool,inCollection:Bool = false) -> Media? {
        guard !hasNextPart,!inCollection,mode != .stop,mode != .repeatOne else { return nil }
        if let queued = queued(after:current,mode:mode) { return queued }
        guard allowRelated else { return nil }
        return related.first(where:{ Self.valid($0,current:current) })
    }
    static func seconds(position:Double,duration:Double,style:Int) -> Int? {
        guard duration.isFinite,position.isFinite,position >= 0,
              (style == 1 && duration > 5) || (style == 2 && duration >= 30) else { return nil }
        let remaining = duration-position
        guard remaining > 0,remaining <= (style == 1 ? 5 : 8) else { return nil }
        return Int(ceil(remaining))
    }
}
