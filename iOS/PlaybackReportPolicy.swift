// GPL-3.0 · PlaybackHistorySession, VideoHistoryReportFields and
// VideoPlaybackViewModel.reportVideoWatchProgress. Times are in seconds.
import Foundation

struct PlaybackReportPolicy {
    struct Visit:Hashable,Sendable {
        let scope:HistoryScope
        let token:UUID
        let aid,cid:Int
    }
    struct Snapshot:Sendable {
        let id = UUID()
        let visit:Visit
        let position:Double
        let fields:[String:String]
        var finished:Bool { fields["progress"] == "-1" }
        init?(item:Media,scope:HistoryScope,token:UUID,position:Double,duration:Double,start:Int,
              played:Bool,background:Bool,ended:Bool = false) {
            guard played,scope.primary > 0,!item.bv.isEmpty else { return nil }
            let time = ended ? duration : position
            guard let form = VideoReport.parameters(item,position:time,duration:duration,start:start,
                                                    background:background) else { return nil }
            visit = Visit(scope:scope,token:token,aid:item.aid,cid:item.cid)
            self.position = time
            fields = form
        }
    }
    private var acknowledged = [Snapshot]()
    private var pending = [Snapshot]()
    private(set) var sending:Snapshot?
    private func eligible(_ next:Snapshot) -> Bool {
        guard let previous = acknowledged.first(where:{ $0.visit == next.visit }) else { return true }
        return !previous.finished && (next.finished || abs(previous.position-next.position) > 1)
    }
    mutating func enqueue(_ next:Snapshot) {
        // Do not collapse two visits to the same CID. A rewind after a
        // previously dispatched seek must wait for that write to settle.
        if let i = pending.firstIndex(where:{ $0.visit == next.visit }) {
            guard !pending[i].finished else { return }
            pending.remove(at:i)
        }
        guard sending?.visit == next.visit || eligible(next) else { return }
        pending.append(next)
    }
    mutating func take() -> Snapshot? {
        guard sending == nil else { return nil }
        while !pending.isEmpty {
            let row = pending.removeFirst()
            if eligible(row) { sending = row; return row }
        }
        return nil
    }
    @discardableResult mutating func finish(_ ticket:UUID,success:Bool) -> Bool {
        guard let row = sending,row.id == ticket else { return false }
        sending = nil
        if success {
            acknowledged.removeAll { $0.visit == row.visit }
            acknowledged.insert(row,at:0)
            if acknowledged.count > 64 { acknowledged.removeLast() }
        }
        return true
    }
    mutating func forget(aid:Int) -> Bool {
        pending.removeAll { $0.visit.aid == aid }
        acknowledged.removeAll { $0.visit.aid == aid }
        guard sending?.visit.aid == aid else { return false }
        sending = nil
        return true
    }
}
