// GPL-3.0 · CdnMirrorPoolPolicy, CdnTransferPolicy, CdnTransferRuntime
// and CdnAutoConcurrencyController. Time is monotonic seconds. Network
// samples are bytes/s, while video and audio bitrates are measured in bits/s.
import Foundation

enum PlaybackParallelPolicy {
    // CdnTransferRuntime has separate network and delivered byte counters.
    // Events are finite categories. No URL, media key or response text can
    // enter a view, an error message or persistent storage through them.
    enum Fallback:String,Equatable,Sendable {
        case timeout = "分片等待超时"
        case range = "分片范围无效"
        case representation = "备用线路文件不一致"
        case redirect = "备用线路重定向"
        case short = "分片不完整"
        case network = "分片连接中断"
    }
    struct Diagnostics:Equatable,Sendable {
        private(set) var fallbacks = 0
        private(set) var resumed = 0
        private(set) var delivered = 0
        private(set) var recent:Fallback?
        private(set) var refusal:Int?
        var event:String? {
            if let refusal { return "服务器返回 \(refusal)，已停止本次读取" }
            return recent.map { $0.rawValue + "，已切回单连接" }
        }
        mutating func fallback(_ problem:Fallback?) {
            guard let problem else { return }
            fallbacks += 1
            recent = problem
            refusal = nil
        }
        mutating func denied(_ code:Int) {
            if [401,403,412,429,451].contains(code) { refusal = code }
        }
        mutating func deliver(_ count:Int,resuming:Bool,cached:Bool) {
            guard count > 0,!cached else { return }
            delivered = delivered > Int.max-count ? Int.max : delivered+count
            if resuming { resumed += 1 }
        }
    }
    struct Tracks:Equatable,Sendable {
        var picture = Diagnostics()
        var sound = Diagnostics()
        subscript(voice isAudio:Bool) -> Diagnostics {
            get { isAudio ? sound : picture }
            set { if isAudio { sound = newValue } else { picture = newValue } }
        }
    }
    static let modeKey = "cdn_acceleration_mode"
    static let capKey = "cdn_parallel_concurrency"
    static let cellularKey = "cdn_parallel_allow_cellular"
    static let poolKey = "cdn_parallel_mirror_mode"
    static let caps = [4,0,8,16,32]
    enum Mode:String,CaseIterable,Sendable {
        case off, demand = "on_demand", always
        var name:String {
            switch self { case .off:return "关闭"; case .demand:return "按需"; case .always:return "始终" }
        }
    }
    enum Pool:String,CaseIterable,Sendable {
        case adaptive = "auto_adaptive", signed = "safe_signed"
        case mainland = "mainland_upos", overseas = "overseas_upos", hybrid = "hybrid_overseas"
        var name:String {
            switch self {
            case .adaptive:return "智能匹配"
            case .signed:return "原始顺序"
            case .mainland:return "大陆节点优先"
            case .overseas:return "海外节点优先"
            case .hybrid:return "海外混合"
            }
        }
    }
    struct Config:Equatable,Sendable {
        let mode:Mode
        let preset:Int
        let cellular:Bool
        let pool:Pool
        init(mode:Mode,preset:Int,cellular:Bool,pool:Pool) {
            self.mode = mode
            self.preset = PlaybackParallelPolicy.caps.contains(preset) ? preset : 4
            self.cellular = cellular
            self.pool = pool
        }
        static func read(_ defaults:UserDefaults = .standard) -> Self {
            .init(mode:Mode(rawValue:defaults.string(forKey:modeKey) ?? "") ?? .demand,
                  preset:defaults.object(forKey:capKey) as? Int ?? 4,
                  cellular:defaults.bool(forKey:cellularKey),
                  pool:Pool(rawValue:defaults.string(forKey:poolKey) ?? "") ?? .adaptive)
        }
        var enhanced:Bool { pool != .signed || preset != 4 }
        var maximum:Int { min(mode == .demand ? 6 : 32,preset == 0 ? 32 : preset) }
        func permits(_ path:PlaybackQualityMode.Connection,limited:Bool,hidden:Bool) -> Bool {
            guard !limited,!hidden,mode != .off,!path.constrained else { return false }
            if path.cellular || path.expensive { return cellular }
            return path.wifi
        }
    }

    // Take only complete URLs already provided for this representation.
    // Host rewriting can accidentally send one CDN's signature to another.
    static func candidates(_ urls:[URL],primary:URL,entity:PlaybackBandwidthPolicy.Entity,
                           pool:Pool,wall:TimeInterval) -> [URL] {
        guard urls.contains(primary),primary.pathExtension.lowercased() == "m4s",
              PlaybackCDN.allowed(primary,now:wall,trackRetry:true),
              let key = PlaybackBandwidthPolicy.canonical(primary),key.hasPrefix("bili-upgcxcode://"),
              let host = primary.host?.lowercased() else { return [] }
        guard entity.ifRange != nil else { return [primary] }
        var hosts = Set([host])
        let eligible = urls.filter { url in
            PlaybackCDN.allowed(url,now:wall,trackRetry:true) &&
            PlaybackBandwidthPolicy.canonical(url) == key && hosts.insert(url.host?.lowercased() ?? "").inserted
        }
        let rows = [primary] + eligible
        if pool == .signed { return rows }
        let foreign = rows.filter(overseas)
        let local = rows.filter { !overseas($0) }
        switch pool {
        case .overseas:return foreign.isEmpty ? rows : foreign
        case .mainland:return local.isEmpty ? rows : local
        case .adaptive,.hybrid:return foreign + local
        case .signed:return rows
        }
    }
    private static func overseas(_ url:URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        if host == "akamaized.net" || host.hasSuffix(".akamaized.net") { return true }
        return ["mirroraliov.","mirrorcosov.","mirrorhwov.","mirrorcf1ov.","ov.bilivideo.","cn-hk-","ov-gotcha"]
            .contains { host.contains($0) }
    }
    struct Measurement:Sendable {
        let rate:Int
        let stamp:Double
        func valid(at now:Double) -> Bool { rate > 0 && now >= stamp && now-stamp <= 90 }
    }
    // CdnMirrorPoolPolicy.selectParallelCandidates / assignPieceUrlsBySpeed.
    // Keep the first piece on a measured node, and rotate the unmeasured
    // nodes that actually received a piece, even for very short windows.
    static func assign(_ urls:[URL],count:Int,measurements:[String:Measurement],
                       now:Double,cursor:Int) -> (routes:[URL],next:Int) {
        guard !urls.isEmpty,(1...32).contains(count) else { return ([],cursor) }
        func speed(_ url:URL) -> Int {
            guard let value = measurements[url.host?.lowercased() ?? ""],value.valid(at:now) else { return 0 }
            return value.rate
        }
        let known = urls.filter { speed($0) > 0 }.sorted { speed($0) > speed($1) }
        let unknown = urls.filter { speed($0) == 0 }
        let width = min(8,urls.count,count)
        let offset = unknown.isEmpty ? 0 : max(0,cursor) % unknown.count
        if known.isEmpty {
            return ((0..<count).map { unknown[(offset + $0 % width) % unknown.count] },
                    (offset+width) % unknown.count)
        }
        let probes = min(unknown.count,max(1,width-known.count),max(1,count/4),count-1)
        let nodes = Array(known.prefix(width-probes))
        let remaining = count-probes
        let sum = nodes.reduce(0.0) { $0 + Double(speed($1)) }
        let quotas = nodes.map { Double(remaining)*Double(speed($0))/sum }
        var loads = quotas.map { Int($0) }
        let fractions = quotas.indices.map { quotas[$0] - Double(loads[$0]) }
        let order = quotas.indices.sorted { fractions[$0] > fractions[$1] }
        for index in order.prefix(max(0,remaining-loads.reduce(0,+))) { loads[index] += 1 }
        var routes:[URL] = []
        for round in 0..<remaining {
            for index in nodes.indices where loads[index] > round { routes.append(nodes[index]) }
            if routes.count >= remaining { break }
        }
        for index in 0..<probes {
            routes.insert(unknown[(offset+index) % unknown.count],at:max(1,routes.count/2))
        }
        return (routes,unknown.isEmpty ? 0 : (offset+probes) % unknown.count)
    }

    // Bound allocations to a single streaming window, even for an AVKit
    // request covering the whole file. The caller resumes at the first gap.
    static func pieces(_ window:Range<Int64>,width:Int,startup:Bool,enhanced:Bool) -> [Range<Int64>] {
        guard window.lowerBound >= 0,window.upperBound <= CachedMediaBoundary.maximum,width >= 2 else { return [] }
        let available = window.upperBound-window.lowerBound
        guard available >= 256*1024 else { return [] }
        let width = min(32,width)
        let ceiling = startup ? 512*1024 : enhanced ? max(1024*1024,256*1024*width) : 1024*1024
        let size = min(available,Int64(ceiling))
        let count = enhanced ? min(Int64(width),size/(128*1024)) : min(4,Int64(width))
        guard count > 1 else { return [] }
        let chunk = size/count
        return (0..<Int(count)).map { index in
            let start = window.lowerBound + Int64(index)*chunk
            let end = Int64(index+1) == count ? window.lowerBound+size : start+chunk
            return start..<end
        }
    }

    // CdnPlaybackDataSource.PieceSlot. Hold one contiguous, validated
    // prefix. Never concatenate prefixes from independent attempts.
    struct Prefix:Sendable {
        private(set) var data = Data()
        mutating func offer(_ bytes:Data,accepted:Bool,length:Int,entity:PlaybackBandwidthPolicy.Entity) {
            guard accepted,entity.ifRange != nil,bytes.count > data.count,
                  bytes.count < length,length <= ChunkRange.size else { return }
            data = bytes
        }
        func remaining(_ range:Range<Int64>) -> Range<Int64>? {
            guard range.lowerBound >= 0,range.upperBound <= CachedMediaBoundary.maximum,
                  range.count <= ChunkRange.size,data.count < range.count else { return nil }
            return (range.lowerBound + Int64(data.count))..<range.upperBound
        }
    }
    // The three rounds share the slot's original 25 second budget.
    // A different mirror in the same round consumes no additional round.
    struct Rounds:Sendable {
        let started:Double
        private(set) var index = 0
        private(set) var resumeAt:Double?
        init(started:Double) { self.started = started }
        func live(_ now:Double) -> Bool {
            now.isFinite && started.isFinite && now >= started && now-started < 25
        }
        // CdnPlaybackDataSource: the read timeout starts once the byte
        // range is accepted. Neither a late packet nor a hedge may extend
        // the call timeout or the shared piece deadline.
        func acceptsCallback(now:Double,began:Double,last:Double,accepted:Bool) -> Bool {
            guard live(now),began >= started,last >= began,now >= last,now-began < 15 else { return false }
            return !accepted || now-last < 5
        }
        mutating func schedule(enhanced:Bool,now:Double) -> Bool {
            guard enhanced,index < 2,resumeAt == nil,live(now) else { return false }
            let next = now + (index == 0 ? 0.5 : 1)
            guard live(next) else { return false }
            index += 1
            resumeAt = next
            return true
        }
        mutating func take(now:Double,spare:Int) -> Bool {
            guard let resumeAt,live(now),now >= resumeAt,spare > 0 else { return false }
            self.resumeAt = nil
            return true
        }
    }
    static func transient(_ error:URLError.Code) -> Bool {
        switch error {
        case .networkConnectionLost,.timedOut,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed:return true
        default:return false
        }
    }
    static func startupRace(enhanced:Bool,buffer:Double,spare:Int,primary:URL,other:URL,
                            entity:PlaybackBandwidthPolicy.Entity) -> Bool {
        guard enhanced,buffer.isFinite,buffer >= 0,buffer < 5,spare > 0,entity.ifRange != nil,
              let first = primary.host?.lowercased(),let second = other.host?.lowercased() else { return false }
        return !first.isEmpty && !second.isEmpty && first != second
    }
    static func hedge(elapsed:Double,idle:Double,received:Int,length:Int,buffer:Double,
                      typical:Int,alternative:Int,firstByte:Double) -> Bool {
        guard elapsed.isFinite,elapsed > 0,idle >= 0,received >= 0,received < length else { return false }
        if idle >= max(0.9,min(2.4,firstByte*3)) { return true }
        guard buffer < 15,elapsed >= max(1.2,min(3,firstByte*4)) else { return false }
        let rate = Double(received)/elapsed
        return Double(alternative) > 1.5*rate || Double(typical)*0.6 > rate
    }

    struct Controller:Sendable {
        private static let ladder = [4,6,8,12,16,24,32]
        private var level = 2
        private var startup:Double?
        private var trial:(from:Int,baseline:Int,until:Double)?
        private var rest:[Int:Double] = [:]
        private var changed = -Double.infinity
        private var slow = 0
        private var demand = false
        private(set) var protectedUntil = -Double.infinity
        private(set) var width = 1
        private(set) var buffer = 0.0
        private(set) var reason = "单连接"
        private var samples:[(stamp:Double,count:Int)] = []
        mutating func record(_ bytes:Int,now:Double) {
            guard bytes > 0,now.isFinite else { return }
            if let last = samples.last,now-last.stamp < 0.25 {
                samples[samples.count-1].count += bytes
            } else { samples.append((now,bytes)) }
            samples.removeAll { now-$0.stamp > 5 }
        }
        func speed(_ now:Double) -> Int {
            let rows = samples.filter { now-$0.stamp <= 5 }
            guard let first = rows.first else { return 0 }
            return Int(Double(rows.reduce(0){ $0+$1.count })/max(0.25,now-first.stamp))
        }
        mutating func pushback(now:Double) {
            protectedUntil = now + 180
            startup = nil; trial = nil
            level = max(0,level-2)
            width = 1; changed = now; reason = "服务器限流保护"
        }
        mutating func update(_ config:Config,now:Double,buffer:Double,bitrate:Int,
                             saturated:Bool,stalled:Bool,slowFirstByte:Bool = false,instantSpeed:Int = 0) {
            guard now.isFinite,buffer.isFinite else { return }
            self.buffer = max(0,buffer)
            let recent = speed(now)
            let rate = recent > 0 ? recent : max(0,instantSpeed)
            if config.mode == .off { width = 1; reason = "已关闭"; return }
            if now < protectedUntil { width = 1; reason = "服务器限流保护"; return }
            if config.mode == .demand {
                if buffer >= 20 { slow = 0; demand = false }
                else if stalled { demand = true }
                else if !demand {
                    let low = buffer < 6 && bitrate > 0 && rate > 0 && Double(rate)*80 < Double(bitrate)*13
                    slow = low ? slow+1 : 0
                    if slow >= 2 { demand = true }
                }
                guard demand else { width = 1; reason = buffer >= 20 ? "缓冲充足" : "按需待命"; return }
            }
            if !config.enhanced {
                width = buffer >= 30 ? 1 : (buffer < 5 || Double(rate)*8 < Double(bitrate) ? 3 : 2)
                reason = "按缓冲调节"
                return
            }
            if config.preset != 0 {
                width = buffer >= 30 ? 2 : config.maximum
                reason = buffer >= 30 ? "缓冲充足" : config.mode == .demand ? "按需加速" : "固定上限"
                return
            }
            let cap = Self.ladder.lastIndex(where:{ $0 <= config.maximum }) ?? 0
            level = min(level,cap)
            if changed == -Double.infinity {
                changed = now
                startup = now+25
                level = min(cap,config.maximum >= 16 ? 4 : 3)
                reason = "起播加速"
            }
            if let deadline = startup,buffer >= 15 || now >= deadline {
                startup = nil; level = min(cap,2); changed = now; reason = "起播结束"
            }
            if let trial,now >= trial.until {
                self.trial = nil
                if trial.baseline > 0,Double(rate) < 1.12*Double(trial.baseline) {
                    rest[level] = now+90; level = trial.from; changed = now; reason = "提速不足，已回退"
                } else { reason = "稳定播放" }
            } else if trial == nil,now-changed >= 2.5,level < cap,(rest[level+1] ?? 0) <= now,
                      buffer < 6 || (saturated && (slowFirstByte || (rate > 0 && Double(rate)*8 < Double(bitrate)))) {
                trial = (level,rate,now+10)
                level += 1; startup = nil; changed = now
                reason = slowFirstByte ? "首包较慢" : "可用缓冲偏低"
            }
            width = buffer >= 30 ? min(4,Self.ladder[level]) : Self.ladder[level]
        }
    }
}
