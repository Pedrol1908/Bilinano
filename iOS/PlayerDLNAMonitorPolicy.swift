// GPL-3.0 · SsdpCastClient.kt / CastTransportMonitor.
import Foundation

// One monitor per accepted receiver session, even when polling is restarted
// for a transport command or a foreground transition.
struct PlayerDLNAMonitorPolicy:Sendable {
    enum Sample:Equatable,Sendable {
        case missing,timeout,finished
        case live(String)
    }
    private var started = false
    private var stoppedSamples = 0
    private var unavailableSince:Int64?

    mutating func observe(_ transport:String?,hasPosition:Bool,nowMS:Int64) -> Sample {
        let state = (transport ?? "").trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        if state.isEmpty && !hasPosition {
            let now = max(0,nowMS)
            let first = min(unavailableSince ?? now,now)
            unavailableSince = first
            return now - first >= 30_000 ? .timeout : .missing
        }
        unavailableSince = nil
        if state == "PLAYING" || state == "PAUSED_PLAYBACK" { started = true }
        if state == "NO_MEDIA_PRESENT" || (started && state == "STOPPED") {
            stoppedSamples = min(2,stoppedSamples + 1)
        } else {
            stoppedSamples = 0
        }
        return stoppedSamples == 2 ? .finished : .live(state)
    }
}
