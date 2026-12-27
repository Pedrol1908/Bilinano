// GPL-3.0 · PiliPlaybackOrder, NextWatchSuggestion and PiliCollectionMenuSession.
import Foundation

struct VideoPartOrderPolicy {
    // A BV direction is independent from a collection's display sort.
    private var reversed:[String] = []
    func contains(_ bv:String) -> Bool { !bv.isEmpty && reversed.contains(bv) }
    mutating func flip(_ bv:String) {
        guard !bv.isEmpty else { return }
        if let index = reversed.firstIndex(of:bv) {
            reversed.remove(at:index)
        } else {
            reversed.append(bv)
            if reversed.count > 128 { reversed.removeFirst() }
        }
    }
    static func next(_ index:Int,count:Int,forward:Bool,reversed:Bool) -> Int? {
        guard index >= 0,index < count else { return nil }
        let next = index + (forward != reversed ? 1 : -1)
        return next >= 0 && next < count ? next : nil
    }
}
