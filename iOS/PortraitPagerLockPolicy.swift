// GPL-3.0 · PortraitPagerSwitchPolicy.kt, PortraitVideoPager.kt
import Foundation

enum PortraitPagerLockPolicy {
    struct Owner:Equatable,Sendable {
        let bv:String
        let cid:Int
        init?(bv:String,cid:Int?) {
            guard !bv.isEmpty,let cid,cid > 0 else { return nil }
            self.bv = bv
            self.cid = cid
        }
    }
    // A missing page during reconstruction is different from another page.
    // Retain the owner, but only block touches on a positively matched page.
    static func retained(_ owner:Owner?,current:Owner?,inPip:Bool) -> Owner? {
        guard !inPip,current == nil || owner == current else { return nil }
        return owner
    }
    static func locked(_ owner:Owner?,current:Owner?,inPip:Bool) -> Bool {
        owner != nil && owner == current && !inPip
    }
    static func userScroll(blocked:Bool,manipulating:Bool,scrubbing:Bool,locked:Bool) -> Bool {
        !blocked && !manipulating && !scrubbing && !locked
    }
}
