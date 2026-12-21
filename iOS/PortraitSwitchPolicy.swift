// GPL-3.0 · PortraitPagerSwitchPolicy.kt and PortraitVideoPager.kt.
// One value per feed session. Keys are Media.key (BV and CID), not array indices.
struct PortraitSwitchPolicy {
    struct Snapshot:Equatable {
        let position:Int
        let play:Bool
    }

    private(set) var committed:String?
    private var suspended:Bool?
    private var snapshots:[String:Snapshot] = [:]
    private var order:[String] = []
    private var advanceTarget:String?
    private var advancedFrom:String?

    mutating func seed(keys:[String]) -> String? {
        guard committed == nil,let first = keys.first,!first.isEmpty else { return nil }
        committed = first
        return first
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
    mutating func suspend(key:String,play:Bool) {
        guard committed == key,suspended == nil else { return }
        suspended = play
    }

    mutating func resume(key:String) -> Bool? {
        guard committed == key else { return nil }
        defer { suspended = nil }
        return suspended
    }

    private mutating func forget(_ key:String) {
        snapshots[key] = nil
        order.removeAll { $0 == key }
    }

    // Upon a successful settle, remember the departing player before calling
    // restore for the new page. Match the pager's 128-entry insertion order.
    mutating func remember(key:String,position:Double,play:Bool) {
        guard !key.isEmpty,key != advancedFrom,position.isFinite,position < Double(Int.max) else { return }
        if snapshots[key] == nil { order.append(key) }
        snapshots[key] = Snapshot(position:Int(max(0,position)),play:play)
        if order.count > 128 { snapshots[order.removeFirst()] = nil }
    }

    mutating func restore(key:String) -> Snapshot? {
        guard committed == key else { return nil }
        if advancedFrom != nil {
            advancedFrom = nil
            return Snapshot(position:0,play:true)
        }
        return snapshots[key]
    }

    // PortraitCollectionPolicy.shouldPortraitAutoContinueToNextItem: plain
    // recommendations are unrelated. The standalone feed has no season queue.
    private static func nextPart(_ key:String,_ next:String) -> Bool {
        let current = key.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        let target = next.split(separator:"#",maxSplits:1,omittingEmptySubsequences:false)
        guard current.count == 2,!current[0].isEmpty,target.count == 2,current[0] == target[0],
              let previous = Int(current[1]),previous >= 0,let cid = Int(target[1]),cid > 0 else { return false }
        return cid != previous
    }

    // PortraitPlaybackAdvancePolicy.kt and PlaybackCompletionPolicy.kt.
    // A page request does not transfer ownership until the scroll settles.
    mutating func finish(key:String,keys:[String],scrolling:Bool,active:Bool,
                         mode:CompletionChoice,automatic:Bool) -> CompletionChoice.Action {
        guard active,!scrolling,suspended == nil,advanceTarget == nil,key == committed,
              let index = keys.firstIndex(of:key) else { return .stop }
        let related = index + 1 < keys.count && Self.nextPart(key,keys[index + 1])
        let result = mode.next(current:0,parts:[],index:index,count:keys.count,
                               autoParts:false,autoList:automatic && related)
        if case .entry(let next) = result { advanceTarget = keys[next] }
        return result
    }
}
