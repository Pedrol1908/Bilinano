// GPL-3.0 · VideoPlaybackPolicies, VideoPlaybackViewModel and PlayerErrorRecoveryPolicy
import Foundation

// VideoPlaybackViewModel.schedulePlaybackStallRecovery binds a wait to the
// playback generation. DASH additionally has two independent clocks on iOS.
// A handoff invalidates the short samples, never the hard media deadline.
struct PlaybackStallPath {
    private(set) var connected:Bool?
    private(set) var revision:UInt = 0
    private var waitingSince:TimeInterval?
    mutating func clearNotice() { waitingSince = nil }
    mutating func observe(connected:Bool,pathChanged:Bool) -> Bool {
        defer { self.connected = connected }
        guard let previous = self.connected,previous != connected || pathChanged else { return false }
        revision &+= 1
        return true
    }
    func accepts(_ observed:UInt,samePath:Bool,outputMissing:Bool) -> Bool {
        // A detached layer or missing output track is a local issue.
        outputMissing || (samePath && observed == revision)
    }
    mutating func notice(now:TimeInterval,mainWaiting:Bool,companionWaiting:Bool,aligning:Bool = false) -> String? {
        guard now.isFinite,mainWaiting || companionWaiting || aligning else { clearNotice(); return nil }
        guard let since = waitingSince,now >= since else { waitingSince = now; return nil }
        guard now-since >= 0.8 else { return nil }
        if connected == false { return "网络已断开，正在等待连接" }
        if aligning && !mainWaiting && !companionWaiting { return "正在同步独立音轨" }
        return companionWaiting && !mainWaiting ? "正在缓冲独立音轨" : nil
    }
    static func companionExpected(mainRunning:Bool,pictureSeeking:Bool,pictureEmpty:Bool,
                                  position:Double,offset:Int) -> Bool {
        guard mainRunning,!pictureSeeking,!pictureEmpty,position.isFinite,position >= 0 else { return false }
        return offset <= 0 || position > Double(SoundCalibration.normalize(offset))/1000
    }
}

// The video and audio players have independent loading clocks. The player
// supplies uptime instead of wall time, and only counts contiguous buffer.
struct StallWatch {
    private var since:TimeInterval?
    private var started = false
    mutating func interrupt() { since = nil }
    mutating func check(now:TimeInterval,waiting:Bool,wantsPlay:Bool,advanced:Bool,
                        forward:Double,hasAlternative:Bool,rendered:Bool? = nil,adaptive:Bool = false) -> Bool {
        // A running video clock alone does not prove that AVKit displayed
        // the first frame. The audio and listener paths use their own clock.
        if rendered ?? advanced { started = true }
        guard waiting,wantsPlay,hasAlternative,!adaptive,now.isFinite,forward.isFinite,forward >= 0 else {
            since = nil
            return false
        }
        guard let began = since,now >= began else { since = now; return false }
        let timeout = Double(started ? Pai.stallTimeoutMS : Pai.startTimeoutMS)
        guard (now-began)*1000 >= timeout else { return false }
        guard stillStalled(waiting:waiting,wantsPlay:wantsPlay,forward:forward,adaptive:adaptive) else { return false }
        since = nil
        return true
    }
    // resolvePlaybackStallRecoveryDecision reads the current buffer after
    // the delay. On iOS the error logs can introduce another suspension.
    func stillStalled(waiting:Bool,wantsPlay:Bool,forward:Double,adaptive:Bool,rendered:Bool = false) -> Bool {
        guard waiting,wantsPlay,!adaptive,forward.isFinite,forward >= 0 else { return false }
        let limit = started || rendered ? 0.0 : Double(Pai.startupBufferMS)
        return forward*1000 <= limit
    }
}

// VideoPlaybackPolicies.mediaFileKey and VideoPlaybackViewModel.missingMediaFiles.
// DASH audio and video have independent mirror lists on iOS. A failing
// audio file must not evict the healthy picture on the very same host.
struct MissingMediaFiles {
    private var part:String?
    private var session:UUID?
    private var missing = Set<String>()
    // VideoPlaybackViewModel tracks attempted CDN indices for the media.
    // AVFoundation has two independent candidate lists and a refresh may
    // change their order. Keep only host + file path, never signed queries.
    private var stalledVideo = Set<String>()
    private var stalledAudio = Set<String>()

    mutating func begin(part:String,session:UUID) {
        if self.part != part || self.session != session {
            missing.removeAll()
            resetStalls()
        }
        self.part = part
        self.session = session
    }

    fileprivate static func key(_ url:URL) -> String? {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              let scheme = parts.scheme?.lowercased(),scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(),!host.isEmpty,
              parts.user == nil,parts.password == nil,!parts.percentEncodedPath.isEmpty else { return nil }
        return host + parts.percentEncodedPath
    }

    mutating func resetStalls() {
        stalledVideo.removeAll()
        stalledAudio.removeAll()
    }
    mutating func stalled(_ url:URL?,audio:Bool) {
        guard let url,let file = Self.key(url) else { return }
        if audio { stalledAudio.insert(file) } else { stalledVideo.insert(file) }
    }
    mutating func userSelected(_ url:URL?,audio:Bool) {
        guard let url,let file = Self.key(url) else { return }
        if audio { stalledAudio.remove(file) } else { stalledVideo.remove(file) }
    }
    func remaining(_ urls:[URL],audio:Bool) -> [URL] {
        let failed = audio ? stalledAudio : stalledVideo
        let valid = alternatives(urls)
        guard !failed.isEmpty else { return valid }
        return valid.filter { url in
            guard let id = Self.key(url) else { return true }
            return !failed.contains(id)
        }
    }
    struct Report:Sendable {
        let code:Int
        fileprivate let file:String?
        private let deadline:Int64?
        init(code:Int,uri:String?) {
            self.code = code
            if code == 403 || code == 404 || code == 567,
               let uri,let url = URL(string:uri) {
                file = MissingMediaFiles.key(url)
                deadline = code == 403 ? Self.signedDeadline(url) : nil
            } else { file = nil; deadline = nil }
        }
        // Do not retain credentials or a signed URL in the error report.
        // A refusal of a redirected file or a different signature lifetime
        // must not be attributed to the current item's expired media.
        private static func signedDeadline(_ url:URL) -> Int64? {
            guard !PlaybackReissue.routes([url],now:0).isEmpty,
                  let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?
                    .filter({ $0.name.lowercased() == "deadline" }),
                  fields.count == 1,fields[0].name == "deadline",let raw = fields[0].value,
                  let value = Int64(raw),value > 0,value <= Int64.max/1000 else { return nil }
            return value
        }
        func expiredMedia(_ url:URL?,at now:TimeInterval) -> Bool {
            guard code == 403,let file,let deadline,let url,now.isFinite,now >= Double(deadline),
                  file == MissingMediaFiles.key(url),deadline == Self.signedDeadline(url),
                  let ms = Int64(exactly:(now * 1000).rounded(.down)) else { return false }
            return SourceRecovery.expired(status:code,video:url,audio:nil,nowMS:ms)
        }
    }

    // An error without a matching request URI could concern a redirected
    // resource or a different track. Keep its status for normal recovery.
    mutating func record(main:Report?,separate:Report?,video:URL?,audio:URL?,listen:Bool) {
        let primary = listen ? (audio ?? video) : video
        if let file = main?.file,primary.flatMap(Self.key) == file { missing.insert(file) }
        if !listen,let file = separate?.file,audio.flatMap(Self.key) == file { missing.insert(file) }
    }

    // Within a retry chain never loop through freshly signed aliases.
    func alternatives(_ urls:[URL]) -> [URL] {
        guard !missing.isEmpty else { return urls }
        return urls.filter { url in
            guard let file = Self.key(url) else { return true }
            return !missing.contains(file)
        }
    }

    // A fresh playurl may have no other mirror. Preserve the original order
    // in that case and let SourceRecovery enforce its normal attempt limit.
    func preferred(_ urls:[URL],audio:Bool = false) -> [URL] {
        let candidates = remaining(urls,audio:audio)
        if !candidates.isEmpty { return candidates }
        // A fresh response may still offer the same nodes. Try only its
        // primary once under the SourceRecovery budget, never cycle them.
        let valid = alternatives(urls)
        let fallback = valid.isEmpty ? urls : valid
        if (audio ? stalledAudio : stalledVideo).isEmpty { return fallback }
        return Array(fallback.prefix(1))
    }
}

// CdnTransferRuntime: a failed transfer puts the node on a 30 s cooldown.
// Manual choices do not probe the network, revive retired mirrors, or reset
// the separate MissingMediaFiles and SourceRecovery retry limits.
struct PlaybackCDNHealth {
    private var scope:UUID?
    private var item:String?
    private var until:[String:TimeInterval] = [:]
    mutating func failed(_ url:URL?,item:String,session:UUID,now:TimeInterval) {
        guard let host = url?.host?.lowercased(),!host.isEmpty,now.isFinite else { return }
        if self.item != item || scope != session {
            until.removeAll()
            self.item = item
            scope = session
        }
        until = until.filter { $0.value > now }
        if until.count >= 16,let first = until.min(by:{ $0.value < $1.value }) { until[first.key] = nil }
        until[host] = now+30
    }
    func cooling(_ url:URL,item:String,session:UUID,now:TimeInterval) -> Bool {
        guard item == self.item,session == scope,let host = url.host?.lowercased(),
              let deadline = until[host] else { return false }
        return now < deadline
    }
}

// PiliPlayerMenuSession.applyCdn and CdnRegionPolicy.buildPlaybackCdnCandidates.
// The view carries only indices, fixed labels and the identity of this exact
// pair of player items. Rebuild the plan before committing any selection.
struct PlaybackCDN {
    struct Identity:Equatable,Sendable {
        let item:String
        let session,iteration,response,pair:UUID
    }
    struct Option:Identifiable,Equatable,Sendable {
        let id:Int
        let identity:Identity
        let title:String
        let current:Bool
    }
    // switchCdnTo: an action can be replaced while AVKit reads the two
    // error logs. Even tapping the same line again can be a new request.
    struct Selection:Equatable,Sendable {
        let id = UUID()
        let option:Option
        let output:UUID
        let detail:UUID?
        let seek:UInt
        func current(_ pending:Self?,output:UUID,detail:UUID?,seek:UInt,
                     choices:[Option]) -> Bool {
            pending?.id == id && output == self.output && detail == self.detail &&
                seek == self.seek && !option.current && choices.contains(option)
        }
    }
    // switchCdn(): display order, not arithmetic on the sparse pair id.
    // A second tap can wrap back to the playing line and cancel a pending switch.
    static func next(_ rows:[Option],after pending:Option?) -> Option? {
        guard let first = rows.first,rows.allSatisfy({ $0.identity == first.identity }),
              rows.contains(where:{ !$0.current }) else { return nil }
        if let pending {
            guard let index = rows.firstIndex(of:pending) else { return nil }
            return rows[(index+1) % rows.count]
        }
        guard let index = rows.firstIndex(where:{ $0.current }) else { return first }
        return rows[(index+1) % rows.count]
    }
    struct Receipt:Equatable {
        let pair,output:UUID
        let detail:UUID?
        let seek:UInt
        let message:String
        var recovery:Bool = false
        func belongs(pair:UUID,output:UUID,detail:UUID?,seek:UInt) -> Bool {
            self.pair == pair && self.output == output && self.detail == detail && self.seek == seek
        }
    }
    struct Change {
        let video:[URL]
        let audio:[URL]
        let soundOnly:Bool
    }
    private struct Pair:Equatable {
        let video:URL
        let audio:URL?
    }
    private(set) var options:[Option] = []
    private var candidates:[Int:Pair] = [:]
    private let picture:[URL],sound:[URL]
    private let currentVideo:URL

    // Mirror the projection allowlist. Never reconstruct a signed URL or
    // expose a query, path, arbitrary host name or account token to the UI.
    static func allowed(_ url:URL,now:TimeInterval,trackRetry:Bool = false) -> Bool {
        let domains = trackRetry ? ["bilivideo.com","bilivideo.cn","bilivideo.net","akamaized.net"] :
            ["bilivideo.com","bilivideo.cn","hdslb.com","bilibili.com","akamaized.net"]
        guard now.isFinite,url.scheme?.lowercased() == "https",url.user == nil,url.password == nil,
              url.fragment == nil,url.port == nil || url.port == 443,!MediaRoute.isPeer(url),
              let host = url.host?.lowercased(),
              domains.contains(where:{
                  host == $0 || host.hasSuffix("." + $0)
              }),let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              !parts.percentEncodedPath.isEmpty,parts.percentEncodedPath != "/" else { return false }
        for field in parts.queryItems ?? [] {
            let name = field.name.lowercased()
            if ["access_key","mobile_access_key","access_token","sessdata","bili_jct","cookie","refresh_token"].contains(name) { return false }
            if name == "os",field.value?.lowercased() == "mcdn" { return false }
            if name == "deadline" {
                guard let raw = field.value,let deadline = Int64(raw),Double(deadline) > now else { return false }
            }
        }
        return true
    }
    private static func label(_ url:URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix(".akamaized.net") { return "Akamai" }
        guard host.hasSuffix(".bilivideo.com") else { return nil }
        if host.hasPrefix("upos-sz-mirrorali") { return "阿里云" }
        if host.hasPrefix("upos-sz-mirrorcos") || host == "upos-tf-all-tx.bilivideo.com" { return "腾讯云" }
        if host.hasPrefix("upos-sz-mirrorhw") || host.hasPrefix("upos-sz-mirror08") ||
            host == "upos-tf-all-hw.bilivideo.com" { return "华为云" }
        if host == "upos-sz-mirrorcf1ov.bilivideo.com" { return "Cloudflare" }
        return nil
    }
    init?(item:Media,scope:HistoryScope,iteration:UUID,pair:UUID,streams:Streams,
          track:Streams.Track,voice:Streams.Sound?,video:[URL],audio:[URL],
          missing:MissingMediaFiles,health:PlaybackCDNHealth,uptime:TimeInterval,now:TimeInterval) {
        guard item.kind == .video,CacheJob.validBV(item.bv),item.cid > 0,item.episode == 0,
              item.episodeRestriction == nil,item.interactive != true,streams.variants.contains(track),
              let playing = video.first,track.urls.contains(playing),uptime.isFinite else { return nil }
        let voices = voice?.track.urls ?? []
        if let voice {
            guard streams.sounds.contains(voice),let first = audio.first,voices.contains(first) else { return nil }
        } else if streams.isDash || !audio.isEmpty { return nil }
        let identity = Identity(item:item.key,session:scope.session,iteration:iteration,response:streams.response,pair:pair)
        let videos = missing.alternatives(video.filter { track.urls.contains($0) })
        let audios = missing.alternatives(audio.filter { voices.contains($0) })
        currentVideo = playing
        func available(_ list:[URL],_ live:[URL]) -> [Int] {
            list.indices.filter { i in
                let url = list[i]
                return live.contains(url) && Self.allowed(url,now:now) &&
                    !health.cooling(url,item:item.key,session:scope.session,now:uptime)
            }
        }
        let v = available(track.urls,videos),a = available(voices,audios)
        guard let defaultVideo = v.first,voice == nil || !a.isEmpty else { return nil }
        // The fallback list is a playback input too. Keep transport order,
        // excluding the same expired and cooling routes as the picker.
        picture = videos.filter { url in v.contains { track.urls[$0] == url } }
        sound = audios.filter { url in a.contains { voices[$0] == url } }
        let active = Pair(video:playing,audio:audio.first)
        // A missing audio mirror uses the first safe sound, never a muted
        // replacement. An extra audio mirror can keep the same picture.
        let indices = v + a.filter { !v.contains($0) }
        var pairs:[(Int,Int?)] = []
        for i in indices {
            let vi = v.contains(i) ? i : defaultVideo
            let ai:Int? = a.contains(i) ? i : a.first
            pairs.append((vi,ai))
        }
        // Voice changes and recovery can leave the active pair on different
        // mirror indices. Display that exact pair once as the checked row.
        if let vi = v.first(where:{ track.urls[$0] == playing }),
           let current = audio.first,let ai = a.first(where:{ voices[$0] == current }) {
            pairs.append((vi,ai))
        }
        for (vi,ai) in pairs {
            let target = Pair(video:track.urls[vi],audio:ai.map { voices[$0] })
            let id = vi*4 + ((ai ?? -1)+1)
            guard candidates[id] == nil else { continue }
            candidates[id] = target
            let videoTitle = vi == 0 ? "基础线路" : "备用线路 \(vi)"
            var title = videoTitle
            if let ai,ai != vi {
                title += ai == 0 ? " · 基础音频" : " · 备用音频 \(ai)"
            }
            if let provider = Self.label(target.video) { title += " · " + provider }
            options.append(Option(id:id,identity:identity,title:title,current:target == active))
        }
        guard options.contains(where:{ !$0.current }) else { return nil }
    }
    // resolveCdnProbeCandidates. Multiple sound variants can share a video node.
    struct ProbeTarget {
        let option:Option
        let video:URL
        let host:String
    }
    var probeTargets:[ProbeTarget] {
        var seen = Set<String>()
        var rows:[ProbeTarget] = []
        for row in options {
            guard let video = candidates[row.id]?.video,let host = video.host?.lowercased(),
                  !host.isEmpty,seen.insert(host).inserted else { continue }
            // Never recommend a sound-only switch using a video speed sample.
            let representative = options.first(where:{ candidate in
                candidate.current && candidates[candidate.id]?.video.host?.lowercased() == host
            }) ?? row
            guard let actual = candidates[representative.id]?.video else { continue }
            rows.append(ProbeTarget(option:representative,video:actual,host:host))
            if rows.count == 3 { break }
        }
        return rows
    }
    func change(_ option:Option) -> Change? {
        guard !option.current,options.contains(option),let target = candidates[option.id] else { return nil }
        func prioritizing(_ selected:URL,_ list:[URL]) -> [URL] {
            [selected]+list.filter { $0 != selected }
        }
        return Change(video:prioritizing(target.video,picture),
                      audio:target.audio.map { prioritizing($0,sound) } ?? [],
                      soundOnly:target.video == currentVideo)
    }
    // The media log for either track may be delivered after playback has
    // recovered. A moving picture is not evidence of an audible track, and
    // an advancing clock alone does not fix a missing surface or track.
    static func recoveredWhileReadingLog(before:Double,after:Double,playing:Bool,bufferEmpty:Bool,
                                         seeking:Bool,outputMissing:Bool,failed:Bool) -> Bool {
        guard !outputMissing,!failed,!seeking,playing,!bufferEmpty,
              before.isFinite,after.isFinite,before >= 0 else { return false }
        return after - before > 0.025
    }
    // Keep the actual attached audio, not an equivalent codec from a
    // reissued manifest. An explicit sound-mirror change must still win.
    static func keepSound(_ current:Streams.Sound?,installed:URL?,active:[URL],replacement:[URL],
                          eligible:[URL],now:TimeInterval) -> Bool {
        guard let current,let installed,replacement.first == installed,
              current.track.urls.contains(installed),active.first == installed,
              eligible.contains(installed) else { return false }
        return allowed(installed,now:now)
    }
    static func resume(paused:Bool,requested:Bool,running:Bool,buffering:Bool) -> Bool {
        !paused && (requested || running || buffering)
    }
}

// CdnRegionPolicy, CdnRangeRequest, CdnLineDiagnostic and PlaybackCdnDiagnostics.
enum PlaybackCDNSample {
    static let bytes = 32 * 1024
    static let cooldown:TimeInterval = 600
    // CdnSpeedTest.RESULT_TTL_MS. Result rows have their own, shorter
    // probe cooldown. A recommendation stores no URL or signed fields.
    struct Recommendation:Equatable,Sendable {
        let host:String
        let at:TimeInterval
        func current(now:TimeInterval,automatic:Bool,privateMode:Bool) -> Bool {
            let age = now-at
            return automatic && !privateMode && age.isFinite && age >= 0 && age < 1800
        }
        // Rank only an original video URL that is still offered. Its
        // companion is the matching audio index, or the base sound if
        // that index was absent in the response. Never restore a retired
        // sound just because the picture was fast in an earlier test.
        func prefer(pictures:[URL],sounds:[URL],eligibleVideo:[URL],eligibleAudio:[URL],
                    wall:TimeInterval,cooling:(URL)->Bool) -> (video:[URL],audio:[URL])? {
            guard !host.isEmpty,wall.isFinite,wall > 0 else { return nil }
            for (index,picture) in pictures.enumerated() {
                guard picture.host?.lowercased() == host,eligibleVideo.contains(picture),
                      PlaybackCDN.allowed(picture,now:wall),!cooling(picture) else { continue }
                let paired = sounds.indices.contains(index) ? sounds[index] : sounds.first
                var audio = eligibleAudio
                if let paired {
                    guard audio.contains(paired),PlaybackCDN.allowed(paired,now:wall),!cooling(paired) else { continue }
                    audio = [paired] + audio.filter { $0 != paired }
                }
                return ([picture] + eligibleVideo.filter { $0 != picture },audio)
            }
            return nil
        }
        static func best(_ rows:[(host:String,result:Result,at:TimeInterval)],now:TimeInterval) -> Self? {
            var best:(host:String,speed:Int,latency:Int,at:TimeInterval)?
            for row in rows {
                guard row.result.status == 206,let speed = row.result.kbps,speed > 0,
                      let latency = row.result.latencyMS,latency >= 0,!row.host.isEmpty,
                      now >= row.at,now-row.at < PlaybackCDNSample.cooldown else { continue }
                if let top = best,top.speed > speed || (top.speed == speed && top.latency <= latency) { continue }
                best = (row.host.lowercased(),speed,latency,row.at)
            }
            return best.map { Self(host:$0.host,at:$0.at) }
        }
    }
    enum HTTP:String,Sendable,Equatable {
        case h1 = "HTTP/1.1",h2 = "HTTP/2",h3 = "HTTP/3"
        static func observed(_ token:String?) -> Self? {
            switch token?.lowercased() {
            case "http/1.1": return .h1
            case "h2": return .h2
            case "h3": return .h3
            default: return nil
            }
        }
    }
    struct Result:Sendable,Equatable {
        var status:Int? = nil
        var http:HTTP? = nil
        var latencyMS:Int? = nil
        var kbps:Int? = nil
        var description:String {
            guard let latencyMS,let kbps else {
                if let status,status != 206 { return "未取得完整分段 · HTTP \(status)" }
                return "未取得完整分段"
            }
            let suffix = http.map { " · 测速协议 "+$0.rawValue } ?? ""
            return "首字节 \(latencyMS) ms · \(kbps) kbps" + suffix
        }
    }
    struct Record {
        let at:TimeInterval
        let result:Result
        func remaining(_ now:TimeInterval) -> Int {
            guard at.isFinite,now.isFinite,now >= at,now-at < cooldown else { return 0 }
            return Int(ceil(cooldown-(now-at)))
        }
    }
    struct Row:Identifiable {
        let option:PlaybackCDN.Option
        let record:Record?
        var requests:Int? = nil
        var id:Int { option.id }
        var speed:Int? {
            guard let result = record?.result,result.status == 206,
                  let latency = result.latencyMS,latency >= 0,let speed = result.kbps,speed > 0 else { return nil }
            return speed
        }
    }
    enum Sort:String,CaseIterable {
        case speed = "从快到慢", usage = "最常用"
    }
    // CdnSpeedTest.rankCdnSpeedResults. Only the presentation uses usage.
    // An unmeasured or failed line must never become the fastest suggestion.
    static func ranked(_ rows:[Row],by order:Sort,live:Progress? = nil) -> [Row] {
        func displaySpeed(_ row:Row) -> Int? {
            guard row.record == nil,let live,live.option == row.option else { return row.speed }
            return live.kbps
        }
        return rows.sorted { a,b in
            if order == .usage,(a.requests ?? 0) != (b.requests ?? 0) {
                return (a.requests ?? 0) > (b.requests ?? 0)
            }
            let left = displaySpeed(a),right = displaySpeed(b)
            if left != right { return (left ?? 0) > (right ?? 0) }
            guard left != nil else { return false }
            let x = a.record?.result.latencyMS ?? Int.max,y = b.record?.result.latencyMS ?? Int.max
            if x != y { return x < y }
            return a.option.current && !b.option.current
        }
    }
    static func fastest(_ rows:[Row]) -> PlaybackCDN.Option? {
        ranked(rows,by:.speed).first { $0.speed != nil }?.option
    }
    static func ratio(_ rows:[Row]) -> Double? {
        guard let best = fastest(rows),!best.current,
              let current = rows.first(where:{ $0.option.current && $0.option.identity == best.identity })?.speed,
              let measured = rows.first(where:{ $0.option == best })?.speed else { return nil }
        let factor = Double(measured)/Double(current)
        return factor >= 1.15 ? factor : nil
    }
    struct Progress:Sendable {
        let option:PlaybackCDN.Option
        let index,total,received:Int
        let elapsed:TimeInterval
        var fraction:Double {
            guard total > 0,index >= 0,index < total else { return 0 }
            let part = Double(min(bytes,max(0,received)))/Double(bytes)
            return (Double(index)+part)/Double(total)
        }
        var kbps:Int? {
            guard received > 0,received <= bytes,elapsed.isFinite,elapsed > 0,elapsed <= 120 else { return nil }
            return max(1,received*8/max(1,Int(elapsed*1000)))
        }
        func advances(_ last:Self?) -> Bool {
            guard let last else { return true }
            return option.identity == last.option.identity && total == last.total &&
                (index > last.index || (index == last.index && option == last.option && received >= last.received))
        }
    }
    static func valid(status:Int,range:String?,encoding:String?,length:Int64) -> Bool {
        guard status == 206,length == -1 || length == Int64(bytes),
              (encoding ?? "identity").lowercased() == "identity" else { return false }
        return (try? ChunkRange.parse(range,offset:0,bytes:Int64(bytes))) != nil
    }
    static func finish(status:Int?,http:HTTP?,received:Int,first:Double?,elapsed:Double,complete:Bool) -> Result {
        var result = Result(status:status,http:http)
        guard complete,status == 206,received == bytes,let first,first.isFinite,first >= 0,
              elapsed.isFinite,elapsed >= first,elapsed <= 120 else { return result }
        result.latencyMS = max(1,Int(first*1000))
        result.kbps = max(1,bytes*8/max(1,Int(elapsed*1000)))
        return result
    }
}

struct SourceRecovery {
    enum Action:Equatable { case refresh,lower(Int),stop }
    enum Fault:Equatable { case network,denied,other }
    // A local decoder failure says nothing about other encodings, or
    // audio representations served by the same CDN. HTTP faults still win.
    static func localDecoder(_ decoder:Bool,status:Int,error:NSError?) -> Bool {
        decoder && (status == 0 || (200...299).contains(status)) &&
            classify(status:status,error:error) == .other
    }
    private var refreshed = false
    private var reduced = false

    // PlayUrlCachePolicy.isPlayUrlDeadlineExpired checks the real expiry,
    // not the earlier safety margin used to evict a cached playurl response.
    static func expired(status:Int,video:URL?,audio:URL?,nowMS:Int64) -> Bool {
        guard status == 403 else { return false }
        for url in [video,audio].compactMap({ $0 }) {
            guard let raw = URLComponents(url:url,resolvingAgainstBaseURL:false)?.percentEncodedQuery else { continue }
            for pair in raw.split(separator:"&") {
                let fields = pair.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
                guard fields.count == 2,fields[0] == "deadline",let value = Int64(fields[1]),
                      value > 0,value <= Int64.max/1000 else { continue }
                if nowMS >= value * 1000 { return true }
                break
            }
        }
        return false
    }
    // The expiry fast path and the ordinary last-resort refresh share one
    // attempt per source. The next 403 can still try mirrors or lower quality.
    mutating func renewExpired() -> Bool {
        guard !refreshed else { return false }
        refreshed = true
        return true
    }

    // Only media I/O failures may initiate a new playurl request. Authentication
    // and interactive verification are user actions.
    static let causeLimit = 8
    static func classify(status:Int,error:NSError?) -> Fault {
        resolve(status:status,error:error).fault
    }

    // An AVFoundation wrapper, a 5xx entry or a timeout on the other track
    // must not obscure an authentication challenge. Keep the real error code.
    static func resolve(status:Int,error:NSError?) -> (fault:Fault,code:Int) {
        if [401,412,429,451].contains(status) { return (.denied,status) }
        var network = (400...599).contains(status)
        var cause = error
        for _ in 0..<causeLimit {
            guard let current = cause else { break }
            if current.domain == NSURLErrorDomain {
                if [NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication].contains(current.code) {
                    return (.denied,current.code)
                }
                if [NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                    NSURLErrorNetworkConnectionLost,NSURLErrorDNSLookupFailed,NSURLErrorBadServerResponse,
                    NSURLErrorNotConnectedToInternet,NSURLErrorResourceUnavailable,NSURLErrorFileDoesNotExist].contains(current.code) {
                    network = true
                }
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return (network ? .network : .other,status)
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

// AVPlayer may still report .playing when the timeline is frozen. Bound that
// wait even after the last URL, using the same startup/stall limits as BiliPai.
struct PlaybackDeadline {
    private var last:Double?
    private var since:TimeInterval?
    private var started = false
    mutating func interrupt() { last = nil; since = nil }
    // A synchronization seek changes the timestamp without rendering any audio.
    // Discard its baseline, but keep counting time towards recovery.
    mutating func repositioned() { last = nil }
    mutating func expired(now:TimeInterval,time:Double,wantsPlay:Bool,rendering:Bool = true) -> Bool {
        guard wantsPlay,now.isFinite else { interrupt(); return false }
        if !rendering { repositioned() }
        let position = rendering && time.isFinite && time >= 0 ? time : nil
        if let old = last,let position,position - old > 0.025 {
            started = true
            since = now
            last = position
            return false
        }
        if last == nil || (position ?? 0) < (last ?? 0) { last = position }
        guard let since,now >= since else { self.since = now; return false }
        // Allow a second window for seek/preroll before renewing the final source.
        let limit = Double(started ? Pai.stallTimeoutMS : Pai.startTimeoutMS) * 2 / 1000
        guard now-since >= limit else { return false }
        interrupt()
        return true
    }
}

// Work through the ordinary audio candidates exposed by AudioStreamSelectionPolicy.
// Leave the saved preference intact and never promote a track to Dolby or Hi-Res.
struct AudioRecovery {
    private(set) var losslessDecoderFallback = false
    mutating func beginLosslessFallback() { losslessDecoderFallback = true }
    static func decoderStop(options:[Streams.Sound]) -> String {
        if options.contains(where:{ $0.kind == .standard }) {
            return "Hi-Res 解码失败，普通音轨也无法播放，请检查音质设置后重试"
        }
        return "当前设备无法解码该 Hi-Res 音轨，视频没有提供可回退的普通音轨"
    }
    // PremiumAudioPlaybackFailurePolicy: changing mirrors cannot repair an
    // unsupported decoder. A video renderer failure must not demote the audio.
    static func skipMirrors(selected:Streams.Sound?,video:Bool,sound:Bool,listen:Bool,
                            decoder:Bool,fault:SourceRecovery.Fault) -> Bool {
        guard selected?.kind == .lossless,decoder,fault == .other else { return false }
        return listen ? video : sound && !video
    }

    private(set) var failed = Set<Int>()
    private var tried = Set<URL>()
    mutating func next(after current:Streams.Sound,options:[Streams.Sound]) -> Streams.Sound? {
        failed.insert(current.id)
        tried.formUnion(current.track.urls)
        return options.first { $0.kind == .standard && !failed.contains($0.id) &&
            tried.isDisjoint(with:$0.track.urls) }
    }
}

// Refresh resolves *new* authorized representations. A CDN signature is
// not a track identity. No old URL may be spliced into this response.
enum PlaybackReissue {
    // A recovery can return after the user moved or paused. Keep the
    // identity independent of the mutable transport intent and cursor.
    struct Control:Equatable,Sendable {
        let visit,session,pair,output:UUID
        let detail:UUID?
        let bv:String
        let cid:Int
        func position(_ seconds:Double,duration:Double,current:Self?) -> Double? {
            guard current == self,cid > 0,!bv.isEmpty,seconds.isFinite,
                  duration.isFinite,duration > 0,duration < Double(Int.max) else { return nil }
            return min(duration,max(0,seconds))
        }
    }
    // PlaybackTransitionPolicy and requestQuality. A replacement item can
    // be audible and advance its clock before a single frame is displayed.
    // Never skip that interval when returning to the previous picture.
    static func position(_ reported:Double,anchor:Double?,displayed:Bool,detached:Bool) -> Double {
        let usable = reported.isFinite && reported >= 0 && reported < Double(Int.max)
        if let anchor,anchor.isFinite,anchor >= 0,anchor < Double(Int.max),
           !usable || (!displayed && !detached) { return anchor }
        return usable ? reported : 0
    }
    static func matching(_ old:Streams.Track,in streams:Streams,codecs:VideoCodecSession) -> Streams.Track? {
        guard let standard = codecs.exact(streams,old.id) else { return nil }
        let family = VideoCodec.family(old.codec)
        if let family,!codecs.failed.contains(family),
           let same = streams.variants.first(where:{ $0.id == old.id && VideoCodec.family($0.codec) == family }) {
            return same
        }
        return standard
    }
    static func routes(_ ordered:[URL],now:TimeInterval) -> [URL] {
        ordered.filter { PlaybackCDN.allowed($0,now:now) || PlaybackCDN.allowed($0,now:now,trackRetry:true) }
    }
    // The old selection can itself have been a fallback. Match its ID and
    // audio kind within this response, never an old signature. A higher
    // rate still takes precedence over Hi-Res.
    static func sound(_ stable:Streams.Sound?,in streams:Streams,request:Int,rate:Float) -> Streams.AudioChoice {
        let normal = streams.selection(request,rate:rate)
        guard let stable,stable.kind == .standard || rate <= Pai.premiumAudioSpeed,
              let current = streams.sounds.first(where:{ $0.id == stable.id && $0.kind == stable.kind }) else {
            return normal
        }
        return .init(sound:current,reason:normal.sound == current ? normal.reason : .unavailable)
    }
    // Check both tracks at the time of rollback. A still-valid alternate is
    // preferable to another playurl request. A malformed address or an absent
    // track alone must never consume the expiry refresh allowance.
    enum ReturnRoutes:Equatable {
        case ready(video:[URL],audio:[URL]),expired,unavailable
        static func resolve(video:[URL],audio:[URL],requiresAudio:Bool,now:TimeInterval) -> Self {
            guard now.isFinite,now > 0 else { return .unavailable }
            let picture = PlaybackReissue.routes(video,now:now)
            let sound = requiresAudio ? PlaybackReissue.routes(audio,now:now) : []
            if !picture.isEmpty && (!requiresAudio || !sound.isEmpty) {
                return .ready(video:picture,audio:sound)
            }
            guard !picture.isEmpty || !PlaybackReissue.routes(video,now:0).isEmpty,
                  !requiresAudio || !sound.isEmpty || !PlaybackReissue.routes(audio,now:0).isEmpty else {
                return .unavailable
            }
            return .expired
        }
    }
    // retryWithCodecFallback keeps the selected part, language, quality
    // and output permissions. A newly signed alias of the undecodable file
    // isn't a new representation, even if the advertised codec changed.
    struct Decoder {
        let failed:Streams.Track
        let families:[VideoCodec]
        let language:String
        let castRestricted,clipRestricted:Bool
        init(failed:Streams.Track,families:[VideoCodec],original:Streams) {
            self.failed = failed
            self.families = families
            language = original.language
            castRestricted = original.castRestricted
            clipRestricted = original.clipRestricted
        }
        func track(in updated:Streams,eligible:(URL) -> Bool) -> Streams.Track? {
            guard updated.isDash,updated.language == language,
                  !castRestricted || updated.castRestricted,!clipRestricted || updated.clipRestricted else { return nil }
            let retired = Set(failed.urls.compactMap(MissingMediaFiles.key))
            for family in families where family != VideoCodec.family(failed.codec) && family != .dolby {
                if let candidate = updated.variants.first(where:{ row in
                    row.id == failed.id && VideoCodec.family(row.codec) == family &&
                        retired.isDisjoint(with:row.urls.compactMap(MissingMediaFiles.key)) &&
                        row.urls.contains(where:eligible)
                }) { return candidate }
            }
            return nil
        }
    }
    // Changing the voice reloads just the active CID. Rolling back must
    // neither pick another voice nor lift restrictions added on this CID.
    struct VoiceFallback {
        let language:String
        let restrictedCast,restrictedClip:Bool
        init(previous:Streams,attempted:Streams) {
            language = previous.language
            restrictedCast = previous.castRestricted || attempted.castRestricted
            restrictedClip = previous.clipRestricted || attempted.clipRestricted
        }
        func accepts(_ candidate:Streams) -> Bool {
            candidate.isDash && candidate.language == language && !candidate.sounds.isEmpty &&
                (!restrictedCast || candidate.castRestricted) && (!restrictedClip || candidate.clipRestricted)
        }
        func resolve(_ candidate:Streams,track:Streams.Track,sound:Streams.Sound,
                     video:[URL],audio:[URL],missing:MissingMediaFiles,now:TimeInterval) -> ReturnRoutes {
            guard accepts(candidate),candidate.variants.contains(track),candidate.sounds.contains(sound) else {
                return .unavailable
            }
            let pictures = missing.remaining(video.filter { track.urls.contains($0) },audio:false)
            let voices = missing.remaining(audio.filter { sound.track.urls.contains($0) },audio:true)
            return .resolve(video:pictures,audio:voices,requiresAudio:true,now:now)
        }
    }
    // A part switch changes the active missing-file list. Capture only
    // still-eligible URLs that were in the outgoing player's own queues.
    // Do not repopulate that queue from the full manifest on return.
    struct PartRoutes {
        private let video,audio:[URL]
        private let separate:Bool
        let retired:MissingMediaFiles
        init?(picture:Streams.Track,sound:Streams.Sound?,activeVideo:[URL],activeAudio:[URL],
              missing:MissingMediaFiles) {
            guard let first = activeVideo.first,picture.urls.contains(first) else { return nil }
            let audioURLs = sound?.track.urls ?? []
            if let current = activeAudio.first {
                guard audioURLs.contains(current) else { return nil }
            } else if sound != nil { return nil }
            separate = sound != nil
            let allowed = Set(picture.urls)
            let voices = Set(audioURLs)
            video = missing.remaining(activeVideo.filter { allowed.contains($0) },audio:false)
            audio = missing.remaining(activeAudio.filter { voices.contains($0) },audio:true)
            // Preserve the active queues across a fresh signature. A mirror
            // that was pruned before the switch is still pruned on return.
            var prior = missing
            let retainedVideo = Set(activeVideo.compactMap(MissingMediaFiles.key))
            let retainedAudio = Set(activeAudio.compactMap(MissingMediaFiles.key))
            for url in picture.urls {
                if let file = MissingMediaFiles.key(url),!retainedVideo.contains(file) { prior.stalled(url,audio:false) }
            }
            for url in audioURLs {
                if let file = MissingMediaFiles.key(url),!retainedAudio.contains(file) { prior.stalled(url,audio:true) }
            }
            retired = prior
        }
        func availability(at now:TimeInterval) -> ReturnRoutes {
            ReturnRoutes.resolve(video:video,audio:audio,requiresAudio:separate,now:now)
        }
        func active(at now:TimeInterval) -> (video:[URL],audio:[URL])? {
            guard case .ready(let pictures,let sounds) = availability(at:now) else { return nil }
            return (pictures,sounds)
        }
    }
}

// VideoPlaybackViewModel.recoverFailedTrack. Compute both sides before
// spending a backup or recording a failed quality. Keep the exact signed
// URL supplied for each representation, even when an alias is skipped.
struct PlaybackTrackRetry {
    let picture:[URL]
    let sound:[URL]
    let variant:Int?
    let ordinary:Streams.Sound?
    let recovery:AudioRecovery

    init?(video:Bool,audio:Bool,picture:[URL],sound:[URL],variants:[Streams.Track],
          current:Streams.Sound?,options:[Streams.Sound],skipAudioMirrors:Bool,
          recovery:AudioRecovery,missing:MissingMediaFiles,eligible:(URL)->Bool) {
        guard video || audio,!picture.isEmpty else { return nil }
        func candidates(_ urls:[URL],audio:Bool) -> [URL] {
            var seen = Set<String>()
            if let failed = (audio ? sound : picture).first.flatMap(MissingMediaFiles.key) {
                seen.insert(failed)
            }
            return missing.remaining(urls,audio:audio).filter {
                guard eligible($0),let file = MissingMediaFiles.key($0) else { return false }
                return seen.insert(file).inserted
            }
        }
        var index:Int?
        var v = picture
        if video {
            v = candidates(Array(picture.dropFirst()),audio:false)
            if v.isEmpty {
                for (i,track) in variants.enumerated() {
                    v = candidates(track.urls,audio:false)
                    if !v.isEmpty { index = i; break }
                }
            }
            guard !v.isEmpty else { return nil }
        }
        var a = sound
        var next = recovery
        var replacement:Streams.Sound?
        if audio {
            a = skipAudioMirrors ? [] : candidates(Array(sound.dropFirst()),audio:true)
            if a.isEmpty {
                let choices = options.filter { !candidates($0.track.urls,audio:true).isEmpty }
                guard let current,let fallback = next.next(after:current,options:choices) else { return nil }
                if skipAudioMirrors,current.kind == .lossless { next.beginLosslessFallback() }
                replacement = fallback
                a = candidates(fallback.track.urls,audio:true)
                guard !a.isEmpty else { return nil }
            }
        }
        self.picture = v
        self.sound = a
        variant = index
        ordinary = replacement
        self.recovery = next
    }
}

enum SoundSync {
    // Media3 seeks the combined timeline. With two AVPlayers the companion
    // can become ready after Pause, or after AVKit moved only the picture.
    struct Anchor:Equatable,Sendable {
        let pair,output:UUID
        let seek:UInt
        let offset:Int
    }
    struct Paused:Sendable {
        private var applied:Anchor?
        private var last:Double = 0
        mutating func reset() { applied = nil }
        mutating func claim(_ anchor:Anchor,target:Double,audio:Double,seeking:Bool) -> Bool {
            guard !seeking,target.isFinite,target >= 0,audio.isFinite,audio >= 0 else { return false }
            if !SoundSync.alignOnPause(target:target,audio:audio,seeking:false) {
                reset()
                return false
            }
            // An imprecise audio timestamp must not trigger repeated seeks
            // on every tick. Native scrubbing can move without a seek token.
            if anchor == applied,abs(target-last) <= SoundSync.resumeTolerance { return false }
            applied = anchor
            last = target
            return true
        }
    }
    enum Output:Equatable { case buffering,aligning,rendering }
    // Count only audio that can confirm the new playback pair. Corrections
    // and a running AVPlayer clock can both move time without usable output.
    static func aligned(_ delta:Double) -> Bool { delta.isFinite && abs(delta) < 0.35 }
    static func output(target:Double,actual:Double,waiting:Bool,seeking:Bool,running:Bool) -> Output {
        if waiting { return .buffering }
        guard running,!seeking,target >= 0,actual >= 0,aligned(actual-target) else { return .aligning }
        return .rendering
    }
    // An immediate seek to a moving clock is already late by the time audio
    // renders. Project the calibrated media time to the next host-clock anchor.
    static let lead = 0.12
    static func anchor(video:Double,rate:Float,offset:Int,duration:Double) -> Double? {
        guard video.isFinite,video >= 0,rate.isFinite,(0.1...8).contains(rate),
              duration.isFinite,duration > 0 else { return nil }
        let projected = video + lead * Double(rate)
        let target = SoundCalibration.position(projected,offset:offset,duration:duration)
        guard projected < duration,target > 0,target < duration else { return nil }
        return target
    }
    private static let resumeTolerance = 0.035
    // Use the same calibrated position for pause and resume. A short drift
    // acceptable during playback must not be carried into the next host.
    static func alignOnPause(target:Double,audio:Double,seeking:Bool) -> Bool {
        !seeking && target.isFinite && audio.isFinite && target >= 0 && audio >= 0 &&
            abs(target-audio) > resumeTolerance
    }
    // Restart in the same turn when both paused clocks are already aligned.
    // A pending seek, route delay or unready track belongs to the normal sync loop.
    static func canResume(video:Double,audio:Double,offset:Int,rate:Float,seeking:Bool) -> Bool {
        guard !seeking,rate.isFinite,rate > 0,video.isFinite,audio.isFinite,video >= 0,audio >= 0,
              video > 0 || offset <= 0 else { return false }
        return abs(video-audio) <= resumeTolerance
    }
    static func correct(video:Double,sound:Double,playing:Bool,rate:Float,elapsed:TimeInterval) -> Bool {
        guard video.isFinite,sound.isFinite,video >= 0,sound >= 0 else { return false }
        let skew = abs(video-sound)
        if skew > max(0.7,0.4 * Double(rate)) { return elapsed >= 0.22 }
        if !playing { return skew > 0.09 && elapsed >= 0.3 }
        return skew > 0.16 && elapsed >= 1
    }
}

// VideoRepository.fetchAsGuestFallback only requests public HTML5 MP4.
// Never use this route for an entitlement, account or verification failure.
enum CompatiblePlayback {
    static func allowed(_ item:Media,code:Int,offline:Bool) -> Bool {
        !offline && item.kind == .video && item.episode == 0 && item.interactive != true &&
            item.bv.hasPrefix("BV") && item.cid > 0 &&
            ![NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication,401,403,412,429,451,
              -101,-102,-104,-351,-352,-403,-412,-404,-509,-10403,-62002,-62004,-62012,87008].contains(code)
    }
    static func fields(_ item:Media,quality:Int) throws -> [String:String] {
        guard allowed(item,code:0,offline:false) else { throw Failure("此内容不支持兼容播放") }
        let qn = [80,64,32,16].first { $0 <= quality } ?? 16
        return ["bvid":item.bv,"cid":String(item.cid),"qn":String(qn),"fnval":"1","fnver":"0",
                "fourk":"1","platform":"html5","high_quality":qn >= 64 ? "1" : "0"]
    }
    static func read(_ data:Wire) throws -> Streams {
        try Streams.requireAccess(data)
        guard data["durl"].list.count == 1,let raw = data["durl"].list.first,
              let route = try? Projection(data),let url = route.urls.first else {
            throw Failure("没有可用的单文件 MP4，请使用原线路")
        }
        let segment:[String:Any] = ["url":url.absoluteString,"backup_url":route.urls.dropFirst().map(\.absoluteString),
                                    "id":route.quality,"length":raw["length"].int]
        // Keep the stream restrictions through the single-file rewrite.
        var payload = data.valueMap ?? [:]
        payload["durl"] = [segment]
        payload.removeValue(forKey:"dash")
        payload.removeValue(forKey:"video_info")
        if PlayerCastRoutePolicy.restricted(data) { payload["no_cast"] = 1 }
        return try Streams(Wire(payload))
    }
}

// BluetoothAudioExperiencePolicy schedules the picture relative to the sound.
// On iOS the video clock stays primary, so apply the inverse to a separate audio track.
enum SoundCalibration {
    static func normalize(_ value:Int) -> Int {
        Int((Double(min(300,max(-300,value)))/25).rounded())*25
    }
    static func position(_ clock:Double,offset:Int,duration:Double) -> Double {
        guard clock.isFinite else { return 0 }
        let adjusted = max(0,clock-Double(normalize(offset))/1000)
        return duration.isFinite && duration > 0 ? min(adjusted,duration) : adjusted
    }
    static func label(_ value:Int) -> String {
        let n = normalize(value)
        guard n != 0 else { return "默认同步" }
        return n < 0 ? "画面延后 \(-n) ms" : "画面提前 \(n) ms"
    }
    static func delta(video:Double,audio:Double) -> Int? {
        guard video.isFinite,audio.isFinite,video >= 0,audio >= 0,abs(audio-video) < 86400 else { return nil }
        return Int(((audio-video)*1000).rounded())
    }
}

// VideoPlaybackPolicies.resolvePageSwitchStartPositionMs. An explicit retry
// can resume the in-memory position without storing it in watch history.
enum PlayerRestart {
    // VideoPlaybackViewModel.retryPlayback. A manual retry of the failed
    // CID is a fresh read, not a cross-part selection or a history resume.
    struct Retry:Sendable {
        let scope:HistoryScope
        let bv:String,cid:Int
        let previous:AdaptiveVideoPolicy.Part
        private(set) var seconds:Double
        var play:Bool
        // A one-off reset is explicit. It keeps the same CID, pause and
        // sub-second position without changing any saved playback setting.
        private(set) var useCurrentSettings = false
        var inherited:AdaptiveVideoPolicy.Part? { useCurrentSettings ? nil : previous }
        func reselecting() -> Self {
            var fresh = self
            fresh.useCurrentSettings = true
            return fresh
        }
        init?(item:Media,scope:HistoryScope,quality:Int,mode:AdaptiveVideoPolicy.Mode,
              language:String,position:Double,play:Bool) {
            guard item.kind == .video,item.bv.hasPrefix("BV"),item.cid > 0,
                  item.episode == 0,item.interactive != true,item.episodeRestriction == nil,
                  quality > 0,position.isFinite,position >= 0,position < Double(Int.max) else { return nil }
            self.scope = scope
            bv = item.bv
            cid = item.cid
            seconds = position
            self.play = play
            let target = mode.locked ?? quality
            previous = .init(request:.init(preferred:target,automatic:false,saving:false,continuingPart:true),
                             mode:mode,language:Translation.valid(language) ? language : "")
        }
        func matches(_ media:Media,scope:HistoryScope) -> Bool {
            self.scope == scope && media.bv == bv && media.cid == cid && media.kind == .video &&
                media.episode == 0 && media.episodeRestriction == nil && media.interactive != true
        }
        mutating func move(_ time:Double) {
            if time.isFinite,time >= 0,time < Double(Int.max) { seconds = time }
        }
        func position(duration:Double) -> Double {
            if duration.isFinite,duration > 0,seconds >= duration { return 0 }
            return seconds
        }
    }
    static func sample(_ value:Double,playable:Bool,seeking:Bool) -> Double? {
        guard playable,!seeking,value.isFinite,value >= 0,value < Double(Int.max) else { return nil }
        return value
    }
    static func position(_ clock:Double,duration:Double) -> Int? {
        guard clock.isFinite,clock >= 1,clock < Double(Int.max) else { return nil }
        if duration.isFinite && duration > 0 && clock >= max(0,duration-5) { return 0 }
        return Int(clock)
    }
    static func part(_ selected:Media,confirmed:Bool) -> Int? {
        guard confirmed,selected.kind == .video,selected.interactive != true,selected.episode == 0,selected.cid > 0 else { return nil }
        return selected.cid
    }
}

// An audio AVPlayer can report .playing for a file with only video. The mute
// and volume controls are deliberately not used as track availability signals.
struct AudioTrackWatch {
    private var since:TimeInterval?
    mutating func missing(now:TimeInterval,expected:Bool,ready:Bool,selected:Bool) -> Bool {
        guard expected,ready,!selected,now.isFinite else { since = nil; return false }
        guard let start = since,now >= start else { since = now; return false }
        return (now-start)*1000 >= Double(Pai.frameTimeoutMS)
    }
}

// VideoPlaybackUseCase and PlayerLifecyclePlaybackPolicy. Only seed intent
// once per new item. A completed request must not restore its initial value.
enum PlaybackStart {
    // PlaybackRequest.retryAfterScopeChange. One budget per start, never
    // one per BV. The load keeps its current intent and seek parameters.
    struct ScopeRefresh {
        let request:UUID
        let scope:HistoryScope
        private(set) var retried = false
        init(request:UUID,scope:HistoryScope) {
            self.request = request
            self.scope = scope
        }
        mutating func consume(request:UUID,scope:HistoryScope,user:Int?,loading:Bool,
                              previous:Int,current:Int?) -> Bool {
            guard !retried,loading,request == self.request,self.scope.primary > 0,
                  self.scope.accepts(scope,loggedIn:user),let current,current != previous else { return false }
            retried = true
            return true
        }
    }
    static func requested(forced:Bool?,live:Bool,continuing:Bool,audio:Bool,autoplay:Bool) -> Bool {
        forced ?? (live || continuing || audio || autoplay)
    }

    enum Resume { case cancel, pending, play }
    static func resume(allowed:Bool,valid:Bool,ready:Bool,waiting:Bool) -> Resume {
        guard allowed,valid else { return .cancel }
        if ready { return .play }
        return waiting ? .pending : .cancel
    }
}

// The focus preference controls mixing only. It is never a system
// resumption recommendation, nor permission to restart a finished item.
enum PlaybackAudioFocus {
    static let key = "audioFocusEnabled"
    static func mixes(_ defaults:UserDefaults = .standard) -> Bool {
        defaults.object(forKey:key) as? Bool == false
    }
    static func mayUpdate(owned:Bool,local:Bool,interrupted:Bool,playing:Bool,mixing:Bool) -> Bool {
        // A paused player can relinquish exclusive output. Do not request
        // exclusive output from a settings screen until playback starts.
        owned && local && !interrupted && (playing || mixing)
    }
    // Some receivers disappear with a configuration change, not a device
    // removal. Never turn a route picker override into an unplug event.
    static func returnedToSpeaker(configurationChanged:Bool,hadReceiver:Bool,
                                  nowLocal:Bool,owned:Bool) -> Bool {
        configurationChanged && hadReceiver && nowLocal && owned
    }
    static func canRestore(owned:Bool,unlocked:Bool,receiver:Bool,background:Bool,
                           keepAudio:Bool,finished:Bool) -> Bool {
        owned && unlocked && !receiver && (!background || keepAudio) && !finished
    }
}

// The OS recommendation and the return from HFP to media output can arrive
// in either order. Keep a bounded, single-use grant for the original player.
struct PlaybackAudioHandoff {
    struct Owner:Equatable {
        let scope:HistoryScope
        let session:UUID
        let listening:Bool
        let media:String?
        let pair:UUID?
        func matches(_ current:Self?) -> Bool {
            guard let current,scope == current.scope,session == current.session,
                  listening == current.listening else { return false }
            // A call during initial load can end after the first pair is
            // installed. A pair already heard must not silently change.
            return (media == nil || media == current.media) && (pair == nil || pair == current.pair)
        }
    }
    // A manual prompt is not a resumption grant. Even after expiry a
    // concrete, current user action can resume on the displayed output.
    struct Manual:Equatable {
        enum Reason:Equatable { case unplugged,changed,interrupted,timeout }
        let id = UUID()
        private(set) var owner:Owner
        let reason:Reason
        init(_ owner:Owner,_ reason:Reason) { self.owner = owner; self.reason = reason }
        mutating func bind(_ installed:Owner?) {
            guard owner.pair == nil,let installed,owner.matches(installed),
                  installed.media != nil,installed.pair != nil else { return }
            owner = installed
        }
        struct Action:Equatable {
            let id:UUID
            let owner:Owner
            let reason:Reason
            let output:PlayerRouteAudioPolicy
            let revision:UUID
            let label:String
            var message:String {
                switch reason {
                case .unplugged:return "音频设备已断开"
                case .changed:return "音频输出已改变"
                case .interrupted:return "中断后已暂停"
                case .timeout:return "未能自动恢复"
                }
            }
        }
        func action(for current:Owner?,output:PlayerRouteAudioPolicy,revision:UUID,label:String) -> Action? {
            guard owner.media != nil,owner.pair != nil,owner == current,
                  output.output != .call,output.output != .unknown,!label.isEmpty else { return nil }
            return .init(id:id,owner:owner,reason:reason,output:output,revision:revision,label:label)
        }
    }
    static let routeWindow:TimeInterval = 2
    let id = UUID()
    private(set) var owner:Owner
    // During initial resolution an interruption can precede both item
    // installation and the OS recommendation. Pin the first pair as soon
    // as it exists. Waiting for the route must not transfer to a retry.
    mutating func bindFirst(_ installed:Owner?) {
        guard owner.pair == nil,owner.matches(installed),let installed,
              installed.media != nil,installed.pair != nil else { return }
        owner = installed
    }
    static func prepared(installed:Bool,main:Bool,separate:Bool?,seeking:Bool) -> Bool {
        installed && main && separate != false && !seeking
    }
    let output:PlayerRouteAudioPolicy
    private(set) var authorizedAt:TimeInterval?
    private(set) var waitingOutput:PlayerRouteAudioPolicy?
    // The recommendation may precede the first player item. Retain the
    // confirmed route, never an unconditional playWhenReady flag.
    mutating func holdForItem(on route:PlayerRouteAudioPolicy) {
        guard authorizedAt != nil,waitingOutput == nil else { return }
        switch output.afterCall(on:route) {
        case .fade,.resume:waitingOutput = route
        case .cancel,.wait:break
        }
    }
    init(owner:Owner,output:PlayerRouteAudioPolicy) {
        self.owner = owner
        self.output = output
    }
    mutating func authorize(now:TimeInterval) {
        if authorizedAt == nil,now.isFinite,now >= 0 { authorizedAt = now }
    }
    func decision(owner current:Owner?,output route:PlayerRouteAudioPolicy,
                  valid:Bool,now:TimeInterval) -> PlayerRouteAudioPolicy.Return {
        guard valid,owner.matches(current),let authorizedAt,now.isFinite,
              (0...Self.routeWindow).contains(now - authorizedAt) else { return .cancel }
        let outcome = output.afterCall(on:route)
        if let waitingOutput,outcome != .wait,waitingOutput != route { return .cancel }
        return outcome
    }
}

// PlayerLifecyclePlaybackPolicy. An interruption may end after a remote pause,
// output disconnect, expired sleep timer or navigation to another video.
struct PlaybackInterruption {
    private(set) var active = false
    private var previousIntent = false
    mutating func begin(playing:Bool,requested:Bool) {
        guard !active else { return }
        previousIntent = playing || requested
        active = true
    }
    // A different item inherits only system suppression. Neither a source
    // change nor the old session's recommendation is a new Play command.
    static func replacement(interrupted:Bool) -> Self {
        var result = Self()
        if interrupted { result.begin(playing:false,requested:false) }
        return result
    }
    mutating func cancelResume() { previousIntent = false }
    mutating func end(allowed:Bool) -> Bool {
        defer { self = PlaybackInterruption() }
        return active && previousIntent && allowed
    }
}
