// GPL-3.0 · NearbyPlaybackBridge.restoreQueueContext, PlaylistManager
// and VideoPlaybackViewModel.stepAudioModeTrack.
import Foundation

// Deliberately not Codable. The receive window is local to one transfer.
// A WATCH_LATER origin is a label, never authorization to edit an account.
struct NearbyListenPolicy {
    let id = UUID()
    let scope:HistoryScope
    let entry:String
    let previousOrder:ListenOrderPolicy
    let previousTab:Int
    let external:String
    let initialOrder:ListenOrderPolicy
    private let explicitParts:Set<String>
    private(set) var rows:[Media]
    private(set) var pending:String?
    private(set) var confirmed = false

    init?(rows:[Media],index:Int,active:Media,mode:String,external:String,
          scope:HistoryScope,order:ListenOrderPolicy,tab:Int) {
        guard (1...24).contains(rows.count),rows.indices.contains(index),
              active.kind == .video,active.episode == 0,active.cid > 0,
              active.interactive != true,active.episodeRestriction == nil,
              rows[index].key == active.key,Set(rows.map(\.key)).count == rows.count,
              rows.allSatisfy({ row in
                  row.kind == .video && row.episode == 0 && row.cid >= 0 &&
                  row.bv.hasPrefix("BV") && row.bv.utf8.count == 12 &&
                  row.interactive != true && row.episodeRestriction == nil
              }) else { return nil }
        let groups = Dictionary(grouping:rows,by:\.bv)
        // A CID-less entry is allowed only if that BV is unambiguous.
        // Otherwise it could resolve to a page already present elsewhere.
        let parts = groups.filter { $0.value.count > 1 }
        guard !parts.values.contains(where:{ rows in rows.contains { $0.cid <= 0 } }) else { return nil }
        explicitParts = Set(parts.keys)
        self.scope = scope
        self.entry = active.key
        self.previousOrder = order
        self.previousTab = tab
        self.rows = rows
        switch external {
        case "","WATCH_LATER","SPACE","FAVORITE":self.external = external
        default:self.external = "UNKNOWN"
        }
        // Older peers omit playMode. Never leak a local saved shuffle or
        // repeat choice into that queue, even if it shares the active BV.
        initialOrder = ListenOrderPolicy(saved:mode)
    }

    var title:String {
        switch external {
        case "WATCH_LATER":return "设备接力 · 稍后再看"
        case "SPACE":return "设备接力 · UP 主投稿"
        case "FAVORITE":return "设备接力 · 收藏夹"
        default:return "设备接力"
        }
    }

    mutating func confirm(_ id:UUID,scope:HistoryScope,current:String?) -> Bool {
        guard self.id == id,self.scope == scope,!confirmed,current == entry else { return false }
        confirmed = true
        return true
    }

    mutating func apply(_ result:ListenQueuePolicy.Result,visit:ListenQueuePolicy.Visit) -> Bool {
        guard confirmed,visit.scope == scope,visit.source == .nearby(id),
              visit.keys == rows.map(\.key),visit.pending == pending,let current = visit.current,
              result.rows.contains(where:{ $0.key == current }),result.rows.count <= rows.count,
              Set(result.rows.map(\.key)).count == result.rows.count,
              result.rows.allSatisfy({ rows.contains($0) }),
              result.pending.map({ $0 != current && result.rows.map(\.key).contains($0) }) ?? true
        else { return false }
        rows = result.rows
        pending = result.pending
        return true
    }

    mutating func consume(_ key:String) {
        if pending == key { pending = nil }
    }
    // Reordered pages have explicit queue identities. Expanding the same
    // BV again from the catalog would reinsert deleted pages or skip edits.
    func allowsParts(_ bv:String) -> Bool { !explicitParts.contains(bv) }
}
