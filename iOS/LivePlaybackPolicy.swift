// GPL-3.0 · LivePlaybackPolicy, LivePlaybackPreferencesPolicy, LiveModels
import Foundation

struct LiveQuality: Equatable, Sendable {
    let qn:Int
    let desc:String
    // LivePlaybackPreferencesPolicy: only the names are kept, never room URLs.
    static let options:[(qn:Int,desc:String)] = [
        (30000,"杜比"),(25000,"4K 原画"),(20000,"4K"),(15000,"2K"),(10000,"原画"),
        (400,"蓝光"),(250,"超清"),(150,"高清"),(80,"流畅")
    ]
    static func label(_ qn:Int) -> String {
        for option in options where option.qn == qn { return option.desc }
        return String(qn)
    }
}

struct LiveCandidate: Equatable, Sendable {
    let protocolName:String
    let formatName:String
    let codecName:String
    let urls:[String]
    let currentQuality:Int
    let qualityList:[LiveQuality]
    var reportedQuality = true
    var key:String { protocolName + "|" + formatName + "|" + codecName }
}

struct LiveResolved: Sendable {
    let requestedQuality:Int
    let candidates:[LiveCandidate]
    var isEmpty:Bool { candidates.isEmpty }
    var primaryURL:String? { candidates.first?.urls.first }
    var currentQuality:Int { candidates.first?.currentQuality ?? requestedQuality }
    var qualityList:[LiveQuality] { candidates.first?.qualityList ?? [] }
    // AVPlayer cannot demux FLV. Keep the HLS preference explicit so a room without
    // an HLS route is reported instead of handing back a URL that will never start.
    // All public indices are in AVPlayer's HLS directory, including the
    // recovery path. Android's first representation can instead be FLV.
    func playerDirectory() -> Self {
        .init(requestedQuality:requestedQuality,candidates:candidates.filter {
            $0.protocolName.contains("hls") && !$0.urls.isEmpty
        })
    }
    func choose(preference:String?,exact:Int? = nil) -> (candidate:Int,url:Int,play:String)? {
        let ids = candidates.indices.filter { index in
            let row = candidates[index]
            return row.protocolName.contains("hls") && !row.urls.isEmpty &&
                (exact == nil || (row.reportedQuality && row.currentQuality == exact))
        }
        guard !ids.isEmpty else { return nil }
        let preferred = Live.preferredIndex(ids.map { candidates[$0] },preference:preference)
        let first = ids.indices.contains(preferred) ? ids[preferred] : ids[0]
        for i in [first] + ids.filter({ $0 != first }) {
            let options = candidates[i].urls
            if let j = options.firstIndex(where:{ $0.secureURL != nil }) { return (i,j,options[j]) }
        }
        return nil
    }
    var hlsURL:String? {
        for candidate in candidates where candidate.protocolName.contains("hls") {
            if let first = candidate.urls.first { return first }
        }
        return nil
    }
}

// LivePlayerViewModel.MAX_PLAYBACK_RELOAD_ATTEMPTS. A new response on
// automatic recovery is still the same attempt, not a new room selection.
struct LiveReloadBudget {
    private var used = false
    mutating func take() -> Bool {
        guard !used else { return false }
        used = true
        return true
    }
}

enum LiveAdvance: Equatable {
    case nextSource(candidate:Int,url:Int,play:String)
    case reloadCurrentQuality(qn:Int)
}

// AVFoundation reports the ExoPlayer cases as URL and AVFoundation errors, so the
// caller classifies first and the policy stays a pure table.
enum LiveFailure: Equatable {
    case behindLiveWindow
    case http(Int)
    case connection
    case decoding
    case other
}

enum LiveRecovery: Equatable { case seekToLiveEdge, tryNextSource, none }

struct LiveProbe: Equatable, Sendable {
    let reachable:Bool
    let latencyMS:Double?

    // A short HEAD is enough to rank CDN lines without downloading media.
    static func measure(_ url:String, timeout:TimeInterval = 3) async -> LiveProbe {
        guard let target = URL(string:url) else { return LiveProbe(reachable:false,latencyMS:nil) }
        var request = URLRequest(url:target)
        request.httpMethod = "HEAD"
        request.timeoutInterval = timeout
        request.setValue("BiliPai", forHTTPHeaderField:"User-Agent")
        let start = ProcessInfo.processInfo.systemUptime
        guard let (_,response) = try? await URLSession.shared.data(for:request),
              let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            return LiveProbe(reachable:false,latencyMS:nil)
        }
        let latency = (ProcessInfo.processInfo.systemUptime - start) * 1000
        return LiveProbe(reachable:true,latencyMS:latency)
    }
}

enum Live {
    static let firstFrameTimeoutMS = 7000
    static let restartHTTP:Set<Int> = [403,404,412,500,502,503,504]

    // Maps the app's Wi-Fi/mobile video quality to a live-room tier.
    static func defaultQuality(video:Int) -> Int {
        if video >= 80 { return 400 }
        if video >= 64 { return 250 }
        if video >= 32 { return 150 }
        return 80
    }

    // 65/35 EWMA, clamped to 1...15 seconds like the upstream health store.
    static func ewma(previousMs:Int,sampleMs:Int) -> Int {
        let sample = min(15_000,max(1,sampleMs))
        guard previousMs > 0 else { return sample }
        return (previousMs * 65 + sample * 35) / 100
    }

    // AVFoundation surfaces network and decoder errors as NSError domains.
    static func failure(status:Int,error:NSError?) -> LiveFailure {
        if status > 0 { return .http(status) }
        guard let error else { return .other }
        if error.domain == NSURLErrorDomain { return .connection }
        if error.domain == "AVFoundationErrorDomain" { return .decoding }
        return .connection
    }

    static func recovery(_ failure:LiveFailure) -> LiveRecovery {
        switch failure {
        case .behindLiveWindow: return .seekToLiveEdge
        case .http(let code): return restartHTTP.contains(code) ? .tryNextSource : LiveRecovery.none
        case .connection,.decoding: return .tryNextSource
        case .other: return LiveRecovery.none
        }
    }

    static func read(_ data:Wire,requestedQn:Int) -> LiveResolved? {
        let playurl = data["playurl_info"]["playurl"]
        var qualities = [LiveQuality]()
        for row in playurl["g_qn_desc"].list + data["quality_description"].list {
            let qn = row["qn"].int
            guard qn > 0,!qualities.contains(where:{ $0.qn == qn }) else { continue }
            qualities.append(LiveQuality(qn:qn,desc:row["desc"].text))
        }
        var candidates = [LiveCandidate]()
        for stream in playurl["stream"].list {
            let protocolName = stream["protocol_name"].text
            for format in stream["format"].list {
                let formatName = format["format_name"].text
                for codec in format["codec"].list {
                    let base = codec["base_url"].text
                    var urls = [String]()
                    if !base.isEmpty {
                        for info in codec["url_info"].list {
                            let host = info["host"].text
                            guard !host.isEmpty else { continue }
                            let path = host + base + info["extra"].text
                            if !urls.contains(path) { urls.append(path) }
                        }
                    }
                    guard !urls.isEmpty else { continue }
                    let declared = codec["current_qn"].int
                    let quality = declared > 0 ? declared
                        : (data["current_quality"].int > 0 ? data["current_quality"].int : requestedQn)
                    candidates.append(LiveCandidate(protocolName:protocolName,formatName:formatName,
                        codecName:codec["codec_name"].text,urls:urls,currentQuality:quality,
                        qualityList:qualityList(codec,qualities),
                        reportedQuality:declared > 0 || data["current_quality"].int > 0))
                }
            }
        }
        candidates.sort { precedes($0,$1) }
        if candidates.isEmpty {
            var urls = [String]()
            for row in data["durl"].list {
                let url = row["url"].text
                guard !url.isEmpty,!urls.contains(url) else { continue }
                urls.append(url)
            }
            guard !urls.isEmpty else { return nil }
            let current = data["current_quality"].int > 0 ? data["current_quality"].int : requestedQn
            return LiveResolved(requestedQuality:requestedQn,candidates:[
                LiveCandidate(protocolName:"http_stream",formatName:"flv",codecName:"",urls:urls,
                    currentQuality:current,qualityList:qualities)])
        }
        return LiveResolved(requestedQuality:requestedQn,candidates:candidates)
    }

    // Same candidate first, then the next candidate. A host that just failed is
    // skipped once so the player does not hammer the same broken domain.
    static func advance(_ resolved:LiveResolved,candidate:Int,url:Int,
                        cooling:(String)->Bool = { _ in false }) -> LiveAdvance {
        guard candidate >= 0,candidate < resolved.candidates.count else {
            return .reloadCurrentQuality(qn:resolved.requestedQuality)
        }
        let current = resolved.candidates[candidate]
        if url >= 0,url+1 < current.urls.count {
            let range = (url+1)..<current.urls.count
            let next = range.first { !cooling(current.urls[$0]) } ?? (url+1)
            return .nextSource(candidate:candidate,url:next,play:current.urls[next])
        }
        let following = candidate+1
        if following < resolved.candidates.count {
            let next = resolved.candidates[following]
            let index = next.urls.indices.first { !cooling(next.urls[$0]) } ?? 0
            return .nextSource(candidate:following,url:index,play:next.urls[index])
        }
        return .reloadCurrentQuality(qn:resolved.requestedQuality)
    }

    static func hasAlternative(_ resolved:LiveResolved,candidate:Int,url:Int,fallback:Int) -> Bool {
        guard !resolved.isEmpty else { return url+1 < fallback }
        if case .nextSource = advance(resolved,candidate:candidate,url:url) { return true }
        return false
    }

    // Only protocol, format and codec are remembered; signed room URLs are not.
    static func preferredIndex(_ candidates:[LiveCandidate],preference:String?) -> Int {
        guard let raw = preference else { return 0 }
        let names = raw.split(separator:"|",omittingEmptySubsequences:false).map(String.init)
        guard names.count == 3 else { return 0 }
        guard let protocolIndex = candidates.firstIndex(where:{ $0.protocolName == names[0] }) else { return 0 }
        guard let formatIndex = candidates.firstIndex(where:{
            $0.protocolName == names[0] && $0.formatName == names[1]
        }) else { return protocolIndex }
        return candidates.firstIndex {
            $0.protocolName == names[0] && $0.formatName == names[1] && $0.codecName == names[2]
        } ?? formatIndex
    }

    // AVPlayer plays HLS only; keep the saved preference when it points at an HLS candidate.
    static func playable(_ candidates:[LiveCandidate], preference:String?) -> (candidate:Int,url:Int,play:String)? {
        guard !candidates.isEmpty else { return nil }
        let preferred = preferredIndex(candidates,preference:preference)
        var order = [preferred]
        order += candidates.indices.filter { $0 != preferred }
        for index in order where index >= 0 && index < candidates.count {
            let candidate = candidates[index]
            guard candidate.protocolName.contains("hls"), !candidate.urls.isEmpty else { continue }
            return (index,0,candidate.urls[0])
        }
        return nil
    }

    static func shouldScheduleFirstFrameTimeout(playURL:String?,playWhenReady:Bool,
                                                ready:Bool,alternative:Bool) -> Bool {
        guard let playURL,!playURL.isEmpty,playWhenReady,!ready else { return false }
        return alternative
    }

    static func shouldRecoverUnexpectedEnd(ended:Bool,playWhenReady:Bool,roomLive:Bool,mini:Bool) -> Bool {
        ended && playWhenReady && roomLive && !mini
    }

    static func shouldAutoExitFullscreenOnEnded(ended:Bool,enabled:Bool,
                                                confirmedEnded:Bool,fullscreen:Bool) -> Bool {
        ended && enabled && confirmedEnded && fullscreen
    }

    static func shouldAutoEnterMiniPlayer(enabled:Bool,active:Bool,matches:Bool,
                                          playWhenReady:Bool,bufferingOrReady:Bool,
                                          stopOnExit:Bool) -> Bool {
        enabled && active && matches && playWhenReady && !stopOnExit && bufferingOrReady
    }

    static func host(_ url:String) -> String {
        URL(string:url)?.host?.lowercased() ?? ""
    }

    // Probe results are matched by host; the active candidate wins ties so a
    // one-tap switch never leaves the current protocol without a reason.
    static func fastest(_ candidates:[LiveCandidate],active:Int,
                        probes:[String:LiveProbe]) -> (candidate:Int,url:Int,latency:Double)? {
        guard !candidates.isEmpty,!probes.isEmpty else { return nil }
        var order = [Int]()
        if active >= 0,active < candidates.count { order.append(active) }
        for index in candidates.indices where index != active { order.append(index) }
        var best:(candidate:Int,url:Int,latency:Double)?
        for index in order {
            for (position,url) in candidates[index].urls.enumerated() {
                guard let probe = probes[host(url)],probe.reachable,let latency = probe.latencyMS else { continue }
                if let current = best,latency >= current.latency { continue }
                best = (index,position,latency)
            }
            if index == active,best != nil { break }
        }
        return best
    }

    static func precedes(_ a:LiveCandidate,_ b:LiveCandidate) -> Bool {
        let pa = rank(a.protocolName,["http_hls","http_stream"],2)
        let pb = rank(b.protocolName,["http_hls","http_stream"],2)
        if pa != pb { return pa < pb }
        let fa = rank(a.formatName,["fmp4","ts","flv"],3)
        let fb = rank(b.formatName,["fmp4","ts","flv"],3)
        if fa != fb { return fa < fb }
        return rank(a.codecName,["avc","hevc"],2) < rank(b.codecName,["avc","hevc"],2)
    }

    private static func rank(_ name:String,_ order:[String],_ fallback:Int) -> Int {
        if let index = order.firstIndex(of:name) { return index }
        return fallback
    }

    // accept_qn wins when the room lists it; otherwise the shared quality table.
    private static func qualityList(_ codec:Wire,_ qualities:[LiveQuality]) -> [LiveQuality] {
        var accept = [Int]()
        for row in codec["accept_qn"].list {
            let qn = row.int
            guard qn > 0,!accept.contains(qn) else { continue }
            accept.append(qn)
        }
        guard !accept.isEmpty else { return qualities }
        return accept.map { qn in
            let known = qualities.first { $0.qn == qn }?.desc ?? ""
            return LiveQuality(qn:qn,desc:known.isEmpty ? LiveQuality.label(qn) : known)
        }
    }
}
