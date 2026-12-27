// GPL-3.0 · PlaybackResumeNoticePolicy and PartResumeNoticeChip.
import Foundation

struct PlaybackResumeNoticePolicy:Sendable {
    static let key = "showContinuePartNotice"
    struct Origin:Equatable,Sendable {
        let token:UUID
        let scope:HistoryScope
        let bv:String
        let cid:Int
    }
    struct PartNotice:Equatable,Identifiable,Sendable {
        let id = UUID()
        let origin:Origin
        let cid:Int
        let number:Int
    }
    struct Welcome:Equatable,Identifiable,Sendable {
        let id = UUID()
        let origin:Origin
        let seconds:Int
    }
    private(set) var origin:Origin?
    private(set) var welcome:Welcome?
    private(set) var part:PartNotice?
    private(set) var closed = false
    private(set) var target:Int?
    private(set) var partDeadline:Double?
    private(set) var welcomeDeadline:Double?
    private var allowPart = false

    mutating func begin(_ source:Origin,saved:Int,start:Int,requested:Int,
                        maySuggestPart:Bool,enabled:Bool) {
        self = Self()
        guard enabled,!source.bv.isEmpty,source.cid > 0 else { return }
        origin = source
        if saved >= 1,saved == start { target = saved }
        allowPart = maySuggestPart && (requested <= 0 || requested == source.cid)
    }
    // Installing the player's startup position is a seek too. It belongs
    // to this notice. A later user scrub or a different load supersedes it.
    mutating func seek(to seconds:Double,installing:Bool,origin current:Origin?) {
        guard origin != nil else { return }
        guard installing,current == origin,seconds.isFinite else { self = Self(); return }
        if let target,abs(seconds-Double(target)) > 0.001 { self.target = nil }
    }
    mutating func metadata(_ last:Int,parts:[Int],for source:Origin) {
        guard origin == source,allowPart,!closed,last > 0,last != source.cid,parts.count > 1,
              parts.contains(source.cid),let index = parts.firstIndex(of:last),
              parts.lastIndex(of:last) == index,part?.cid != last else { return }
        part = PartNotice(origin:source,cid:last,number:index+1)
        partDeadline = nil
    }
    static func reached(_ seconds:Double,target:Int,ready:Bool) -> Bool {
        ready && target >= 1 && seconds.isFinite &&
            seconds >= max(0,Double(target)-1) && seconds <= Double(target)+5
    }
    mutating func observe(_ seconds:Double,ready:Bool,for source:Origin) {
        guard origin == source,let target else { return }
        if Self.reached(seconds,target:target,ready:ready) {
            self.target = nil
            welcome = .init(origin:source,seconds:target)
        } else if ready,seconds.isFinite,seconds > Double(target)+5 {
            self.target = nil
        }
    }
    mutating func dismiss(_ notice:PartNotice) {
        guard notice == part else { return }
        part = nil
        closed = true
        partDeadline = nil
    }
    mutating func clear(_ notice:Welcome) {
        guard notice == welcome else { return }
        welcome = nil
        welcomeDeadline = nil
    }
    // Start each display budget on its first presentation, not on metadata
    // arrival. A relayout is not a fresh notice.
    mutating func remaining(_ notice:PartNotice,now:Double,voiceOver:Bool) -> Double {
        guard part == notice else { return 0 }
        let end = partDeadline ?? (now + (voiceOver ? 15 : 5))
        partDeadline = end
        return max(0,end-now)
    }
    mutating func remaining(_ notice:Welcome,now:Double) -> Double {
        guard welcome == notice else { return 0 }
        let end = welcomeDeadline ?? (now+2)
        welcomeDeadline = end
        return max(0,end-now)
    }
}
