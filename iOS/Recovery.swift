// GPL-3.0 · VideoPlaybackPolicies, VideoPlaybackViewModel and PlayerErrorRecoveryPolicy
import Foundation

// The video and audio players have independent loading clocks. The player
// supplies uptime instead of wall time, and only counts contiguous buffer.
struct StallWatch {
    private var since:TimeInterval?
    private var started = false
    mutating func interrupt() { since = nil }
    mutating func check(now:TimeInterval,waiting:Bool,wantsPlay:Bool,advanced:Bool,
                        forward:Double,hasAlternative:Bool) -> Bool {
        if advanced { started = true }
        guard waiting,wantsPlay,hasAlternative,now.isFinite,forward.isFinite,forward >= 0 else {
            since = nil
            return false
        }
        guard let began = since,now >= began else { since = now; return false }
        let timeout = Double(started ? Pai.stallTimeoutMS : Pai.startTimeoutMS)
        guard (now-began)*1000 >= timeout else { return false }
        let limit = started ? 0.0 : Double(Pai.startupBufferMS)
        guard forward*1000 <= limit else { return false }
        since = nil
        return true
    }
}

struct SourceRecovery {
    enum Action:Equatable { case refresh,lower(Int),stop }
    enum Fault:Equatable { case network,denied,other }
    private var refreshed = false
    private var reduced = false

    // Only media I/O failures may initiate a new playurl request. Authentication
    // and interactive verification are user actions.
    static func classify(status:Int,error:NSError?) -> Fault {
        if [401,412,429,451].contains(status) { return .denied }
        if (400...599).contains(status) { return .network }
        var cause = error
        for _ in 0..<5 {
            guard let current = cause else { break }
            if current.domain == NSURLErrorDomain {
                if current.code == NSURLErrorUserAuthenticationRequired { return .denied }
                if [NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                    NSURLErrorNetworkConnectionLost,NSURLErrorDNSLookupFailed,NSURLErrorBadServerResponse,
                    NSURLErrorNotConnectedToInternet,NSURLErrorResourceUnavailable,NSURLErrorFileDoesNotExist].contains(current.code) {
                    return .network
                }
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .other
    }
    mutating func next(_ fault:Fault,quality:Int,choices:[Int],audioOnly:Bool) -> Action {
        guard fault == .network else { return .stop }
        if !refreshed { refreshed = true; return .refresh }
        if !audioOnly,!reduced,let lower = choices.filter({ $0 > 0 && $0 < quality }).max() {
            reduced = true
            return .lower(lower)
        }
        return .stop
    }
}
