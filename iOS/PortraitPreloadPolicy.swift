// GPL-3.0 · PortraitVideoLoadPolicy, PortraitPagerPrefetchWindowEffect,
// PortraitPrefetchWindowExecutor and PortraitWifiPreloadQueue (BiliPai 697).
import Foundation

enum PortraitPreloadPolicy {
    // Reference byte budgets on Android. iOS uses AVFoundation's time target.
    static let videoHeadBytes = 1536 * 1024
    static let audioHeadBytes = 256 * 1024
    static let warmSeconds:Double = 3

    static func quality(_ preferred:Int) -> Int { preferred > 0 ? preferred : 64 }

    struct Position:Equatable,Sendable {
        let anchor:Int
        let candidate:Int?
        let early:Int?
    }

    // Input is SwiftUI's inset-adjusted content offset, positive toward later
    // pages. Compose measures the page's displacement in the opposite direction.
    static func position(offset:Double,pageHeight:Double,count:Int,committed:Int,scrolling:Bool) -> Position? {
        guard count > 0,(0..<count).contains(committed),offset.isFinite,
              pageHeight.isFinite,pageHeight > 1 else { return nil }
        let page = offset / pageHeight
        guard page.isFinite,page > -0.5,page < Double(count) - 0.5 else { return nil }
        // At an exact tie keep the last page until the other page is closer.
        let nearest = abs(page - Double(committed)) == 0.5 ? committed : Int(page.rounded())
        guard (0..<count).contains(nearest) else { return nil }
        let fraction = page - Double(nearest)
        var candidate:Int?
        if scrolling {
            if fraction >= 0.25,nearest + 1 < count { candidate = nearest + 1 }
            if fraction <= -0.25,nearest > 0 { candidate = nearest - 1 }
        }
        return Position(anchor:nearest,candidate:candidate,
                        early:scrolling && nearest != committed ? nearest : nil)
    }

    static func count(wifi:Bool,enabled:Bool,available:Int) -> Int {
        let limit = wifi ? (enabled ? 3 : 2) : (enabled ? 1 : 0)
        return min(max(0,available),limit)
    }

    // CID 0 is a real unresolved recommendation. Keep it eligible for detail
    // lookup without merging it with another known part of the same BV.
    private static func target(_ input:Media) -> Media? {
        guard input.kind == .video,input.episode == 0,input.interactive != true,
              input.episodeRestriction == nil,input.excludedFromBatch != true,input.cid >= 0 else { return nil }
        var item = input
        item.bv = input.bv.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !item.bv.isEmpty else { return nil }
        return item
    }

    static func targets(rows:[Media],anchor:Int,candidate:Int? = nil,warmAnchor:Bool = false,
                        wifi:Bool,enabled:Bool,queued:String? = nil) -> [Media] {
        guard wifi || enabled,rows.indices.contains(anchor) else { return [] }
        let limit = count(wifi:wifi,enabled:enabled,available:rows.count - anchor - 1)
        // The candidate and a crossed midpoint have priority. Collect the
        // forward quota separately: duplicates with this prefix or the Wi-Fi
        // queue must not pull extra pages into the window.
        var ordered:[Media] = []
        if let candidate,rows.indices.contains(candidate),let item = target(rows[candidate]) {
            ordered.append(item)
        }
        if warmAnchor,let item = target(rows[anchor]) { ordered.append(item) }
        var forward = Set<String>()
        for index in (anchor + 1)..<rows.count {
            if forward.count == limit { break }
            guard let item = target(rows[index]),forward.insert(item.key).inserted else { continue }
            ordered.append(item)
        }
        var seen = Set<String>()
        if wifi,let queued { seen.insert(queued) }
        return ordered.filter { seen.insert($0.key).inserted }
    }

    struct Delta:Sendable {
        let cancel:Set<String>
        let start:[Media]
    }

    // Callers own the tasks. Keep identical in-flight keys and their order
    // across page changes. An empty window releases every remaining job.
    static func delta(active:Set<String>,targets:[Media]) -> Delta {
        var desired = Set<String>()
        let start = targets.filter { desired.insert($0.key).inserted && !active.contains($0.key) }
        return Delta(cancel:active.subtracting(desired),start:start)
    }
}
