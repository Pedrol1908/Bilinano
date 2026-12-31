// GPL-3.0 · VideoPlaybackViewModel.flushPlaybackHeartbeatSnapshot.
// One library serializes reports across detail, mini player and listening.
// A late completion cannot claim a report issued after an account switch.
import Foundation

@MainActor final class PlaybackReports {
    private var ledger = PlaybackReportPolicy()
    private var worker:Task<Void,Never>?

    func clear() {
        worker?.cancel()
        worker = nil
        ledger = .init()
    }
    func forget(aid:Int,library:Library) {
        guard ledger.forget(aid:aid) else { return }
        worker?.cancel()
        worker = nil
        sendNext(library)
    }
    func submit(_ row:PlaybackReportPolicy.Snapshot,library:Library) {
        guard row.visit.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              PlaybackHeartbeat.permitted(.standard) else { return }
        ledger.enqueue(row)
        sendNext(library)
    }
    private func sendNext(_ library:Library) {
        guard worker == nil,let row = ledger.take() else { return }
        let scope = row.visit.scope
        worker = Task { @MainActor [weak self,weak library] in
            guard let self,let library,!Task.isCancelled,self.ledger.sending?.id == row.id else { return }
            guard scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  PlaybackHeartbeat.permitted(.standard) else { self.clear(); return }
            var success = false
            var failed = false
            do {
                _ = try await Service.shared.historyCall(.report,row.fields,scope:scope)
                success = true
            } catch is CancellationError {
                // Never retry a cancelled write on the next account.
            } catch { failed = true }
            guard !Task.isCancelled,self.ledger.finish(row.id,success:success) else { return }
            self.worker = nil
            guard scope.accepts(library.historyScope,loggedIn:library.account?.id),
                  PlaybackHeartbeat.permitted(.standard) else { self.clear(); return }
            if failed { library.syncFailure = "云端观看进度未确认" }
            self.sendNext(library)
        }
    }
}
