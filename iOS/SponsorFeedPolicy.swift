// GPL-3.0 · SponsorBlockSegmentLoader, SponsorBlockServerCooldown and SponsorFeedBadge.
import Foundation

extension Notification.Name {
    static let sponsorLocalBadgesChanged = Notification.Name("BiliPaiSponsorLocalBadges")
    static let sponsorRemoteBadgesChanged = Notification.Name("BiliPaiSponsorRemoteBadges")
}

extension LocalSponsorLibrary {
    func hasSponsor(_ bvid:String) -> Bool {
        guard !bvid.trimmed.isEmpty else { return false }
        return segments.contains { row in
            row.bvid == bvid && row.category == "sponsor" &&
            !LocalSponsorPolicy.isSuppressed(suppressed,bvid:bvid,cid:row.cid,segment:row.toSponsorSegment())
        }
    }
}

struct SponsorFeedGate: Equatable, Sendable {
    let bvid:String
    let server:String
    let backups:[String]
    let local:Bool
    let remoteRevision:Int
    let localRevision:Int

    init?(_ bvid:String, config:SponsorBlockConfig, offline:Bool,
          remoteRevision:Int = 0, localRevision:Int = 0) {
        guard config.enabled,config.feedBadgeEnabled != false,let videoID = CardVideoID(bvid) else { return nil }
        self.bvid = videoID.bvid
        server = offline ? "" : config.activeServer
        backups = offline ? [] : Array(config.readServers.dropFirst())
        local = config.localEnabled
        guard local || !server.isEmpty else { return nil }
        self.remoteRevision = server.isEmpty ? 0 : remoteRevision
        self.localRevision = local ? localRevision : 0
    }

    static func retrySeconds(_ attempt:Int) -> TimeInterval {
        [5,10,20,40,60][min(5,max(1,attempt)) - 1]
    }
}

struct SponsorCache<Key:Hashable, Value> {
    let limit:Int
    private var order:[Key] = []
    private var entries:[Key:Value] = [:]

    init(limit:Int) { self.limit = limit }

    mutating func get(_ key:Key) -> Value? {
        guard let value = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    mutating func put(_ key:Key,_ value:Value?) {
        order.removeAll { $0 == key }
        entries[key] = value
        if value != nil { order.append(key) }
        if order.count > limit { entries[order.removeFirst()] = nil }
    }

    mutating func clear() {
        order.removeAll()
        entries.removeAll()
    }
}

// SponsorBlockRepository.submitSegments invalidates cached segments. A view
// ping or vote can finish after a part switch and must not cancel other reads.
enum SponsorWriteKind: Equatable, Sendable {
    case submission, feedback, viewed
    var invalidatesSegments:Bool { self == .submission }
}

enum SponsorLoadError: Error {
    case invalid, status(Int)
    var canFailOver:Bool {
        switch self {
        case .invalid: return true
        case .status(let code): return code >= 500
        }
    }
}

struct SponsorBucket: Sendable {
    struct Row:Sendable {
        let cid:Int?
        let segment:SponsorSegment
    }
    var byVideo:[String:[Row]]
    var expires:TimeInterval
    var etag:String?
    let direct:Bool

    func rows(_ bvid:String,cid:Int,categories:[String]) -> [SponsorSegment] {
        let selected = Set(categories)
        return (byVideo[bvid] ?? []).compactMap { row -> SponsorSegment? in
            guard cid == 0 || row.cid == cid || (direct && row.cid == nil),
                  selected.contains(row.segment.category) else { return nil }
            return row.segment
        }.sorted { $0.start < $1.start }
    }

    func badge(_ bvid:String) -> Bool {
        byVideo[bvid]?.contains { $0.segment.category == "sponsor" } == true
    }

    private static func parse(_ data:Data,server:String,directID:String?) throws -> [String:[Row]] {
        guard let entries = (try? JSONSerialization.jsonObject(with:data)) as? [[String:Any]] else {
            throw SponsorLoadError.invalid
        }
        var result:[String:[Row]] = [:]
        func append(_ list:[[String:Any]],to id:String,groupCID:Any?) {
            let parent = groupCID.flatMap { Wire($0).actionCount.intValue }
            if groupCID != nil && parent == nil { return }
            for entry in list {
                let part = entry["cid"].flatMap { Wire($0).actionCount.intValue }
                if entry["cid"] != nil && part == nil { continue }
                if let parent,let part,part != parent { continue }
                guard let segment = SponsorBlockSegments.segment(entry,cid:0,server:server) else { continue }
                result[id,default:[]].append(Row(cid:part ?? parent,segment:segment))
            }
        }
        if let directID {
            guard entries.allSatisfy({ $0["segment"] is [Any] }) else { throw SponsorLoadError.invalid }
            append(entries,to:directID,groupCID:nil)
        } else {
            for entry in entries {
                guard let id = entry["videoID"] as? String, let list = entry["segments"] as? [[String:Any]] else {
                    throw SponsorLoadError.invalid
                }
                append(list,to:id,groupCID:entry["cid"])
            }
        }
        return result
    }

    static func decode(_ data:Data,status:Int,server:String,directID:String? = nil,
                       etag:String? = nil,control:String? = nil,stale:SponsorBucket? = nil,
                       now:TimeInterval) throws -> SponsorBucket {
        let rows:[String:[Row]]
        switch status {
        case 200: rows = try parse(data,server:server,directID:directID)
        case 304:
            guard let stale else { throw SponsorLoadError.invalid }
            rows = stale.byVideo
        case 404: rows = [:]
        default: throw SponsorLoadError.status(status)
        }
        let noStore = control?.lowercased().split(separator:",").contains { String($0).trimmed == "no-store" } == true
        let ttl:TimeInterval = rows.values.allSatisfy { $0.isEmpty } ? 120 : 300
        return SponsorBucket(byVideo:rows,expires:noStore ? 0 : now + ttl,
                             etag:status == 304 ? (etag ?? stale?.etag) : etag,direct:directID != nil)
    }

    static func probe(_ data:Data,status:Int,server:String) throws -> Bool {
        switch status {
        case 200:
            _ = try parse(data,server:server,directID:nil)
            return true
        case 404,405,501: return false
        default: throw SponsorLoadError.status(status)
        }
    }

    static func cooldown(_ header:String?,now:Date = Date()) -> TimeInterval {
        guard let raw = header?.trimmed else { return 30 }
        if let seconds = Int(raw),seconds >= 0 { return TimeInterval(seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let deadline = formatter.date(from:raw) else { return 30 }
        return max(0,deadline.timeIntervalSince(now))
    }
}

actor SponsorSegmentLoader {
    static let shared = SponsorSegmentLoader()

    private struct Key:Hashable {
        let servers:[String]
        let bvid:String
        init(server:String,bvid:String,backups:[String]) {
            servers = SponsorBlockConfig.readPool(primary:server,backups:backups)
            self.bvid = bvid
        }
    }
    struct Badge:Sendable {
        let present:Bool
        let expires:TimeInterval
    }
    private struct Probe {
        let supported:Bool
        let expires:TimeInterval
    }
    private struct Node {
        var failures = 0
        var retryAt:TimeInterval = 0
    }

    // Avoid persisting sponsor responses in the shared HTTP cache or sending account cookies.
    typealias Sender = @Sendable (URLRequest) async throws -> (Data,URLResponse)
    private let transmit:Sender

    init(sender:Sender? = nil) {
        if let sender {
            transmit = sender
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            let session = URLSession(configuration:config)
            transmit = { try await session.data(for:$0) }
        }
    }
    private var generation = 0
    private var buckets = SponsorCache<URL,SponsorBucket>(limit:64)
    private var badges = SponsorCache<Key,Badge>(limit:256)
    private var probes = SponsorCache<String,Probe>(limit:64)
    // Wi-Fi-only downloads cannot join an in-flight request that allows cellular data.
    private struct RequestKey: Hashable {
        let url:URL
        let wifi:Bool
    }
    private var requests:[RequestKey:Task<SponsorBucket,Error>] = [:]
    private var probing:[RequestKey:Task<Bool,Error>] = [:]
    private var cooldowns:[String:TimeInterval] = [:]
    private var nodes:[String:Node] = [:]
    private var active:[[String]:String] = [:]
    private struct BadgeJob {
        let task:Task<Badge,Error>
        let id:UUID
        var consumers:Set<UUID>
    }
    private var jobs:[Key:BadgeJob] = [:]
    private var occupied = 0
    private var waiting:[CheckedContinuation<Void,Never>] = []
    private var now:TimeInterval { Date().timeIntervalSince1970 }

    func clear() {
        generation &+= 1
        for task in requests.values { task.cancel() }
        for task in probing.values { task.cancel() }
        for job in jobs.values { job.task.cancel() }
        jobs.removeAll()
        requests.removeAll()
        probing.removeAll()
        buckets.clear()
        badges.clear()
        probes.clear()
        nodes.removeAll()
        active.removeAll()
        NotificationCenter.default.post(name:.sponsorRemoteBadgesChanged,object:nil)
    }

    private func check(_ stamp:Int) throws {
        guard stamp == generation else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func node(_ url:URL?) -> String {
        let scheme = url?.scheme?.lowercased() ?? ""
        let host = url?.host?.lowercased() ?? ""
        let port = url?.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    private func send(_ request:URLRequest) async throws -> (Data,HTTPURLResponse) {
        cooldowns = cooldowns.filter { $0.value > now }
        let key = node(request.url)
        guard cooldowns[key] == nil else { throw SponsorLoadError.status(429) }
        try Task.checkCancellation()
        let (data,response) = try await transmit(request)
        guard let http = response as? HTTPURLResponse else { throw SponsorLoadError.invalid }
        if http.statusCode == 429 {
            let deadline = now + SponsorBucket.cooldown(http.value(forHTTPHeaderField:"Retry-After"))
            for origin in [key,node(http.url)] { cooldowns[origin] = max(deadline,cooldowns[origin] ?? 0) }
        }
        return (data,http)
    }

    func write(_ request:URLRequest,kind:SponsorWriteKind) async throws -> Data {
        let (data,http) = try await send(request)
        guard (200..<300).contains(http.statusCode) else { throw SponsorLoadError.status(http.statusCode) }
        if kind.invalidatesSegments { clear() }
        return data
    }

    private func read(_ url:URL,wifi:Bool,etag:String? = nil) async throws -> (Data,HTTPURLResponse) {
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8)
        request.allowsCellularAccess = !wifi
        SponsorBlockClient.headers(&request)
        if let etag { request.setValue(etag,forHTTPHeaderField:"If-None-Match") }
        return try await send(request)
    }

    private func supportsHash(_ server:String,stamp:Int,wifi:Bool) async throws -> Bool {
        if server == SponsorBlock.defaultBase || server == SponsorBlock.backupBase { return true }
        if let probe = probes.get(server),probe.expires > now { return probe.supported }
        guard let url = SponsorBlockClient.hashURL(base:server,prefix:"0000") else { throw SponsorLoadError.invalid }
        let key = RequestKey(url:url,wifi:wifi)
        if let task = probing[key] { return try await task.value }
        let task = Task<Bool,Error> {
            defer { if stamp == generation { probing[key] = nil } }
            let (data,http) = try await read(url,wifi:wifi)
            try check(stamp)
            let supported = try SponsorBucket.probe(data,status:http.statusCode,server:server)
            probes.put(server,Probe(supported:supported,expires:now + 300))
            return supported
        }
        probing[key] = task
        return try await task.value
    }

    private func query(_ url:URL,server:String,directID:String?,stamp:Int,wifi:Bool) async throws -> SponsorBucket {
        try check(stamp)
        let stale = buckets.get(url)
        if let stale,stale.expires > now { return stale }
        let key = RequestKey(url:url,wifi:wifi)
        if let task = requests[key] { return try await task.value }
        let task = Task<SponsorBucket,Error> {
            defer { if stamp == generation { requests[key] = nil } }
            let (data,http) = try await read(url,wifi:wifi,etag:stale?.etag)
            try check(stamp)
            let value = try SponsorBucket.decode(data,status:http.statusCode,server:server,directID:directID,
                etag:http.value(forHTTPHeaderField:"ETag"),control:http.value(forHTTPHeaderField:"Cache-Control"),
                stale:stale,now:now)
            buckets.put(url,value.expires > now ? value : nil)
            return value
        }
        requests[key] = task
        return try await task.value
    }

    private func hashed(_ bvid:String,primary:String,bases:[String],stamp:Int,wifi:Bool) async throws -> SponsorBucket {
        let prefix = SponsorBlockClient.hashPrefix(bvid)
        let configured = bases.isEmpty ? [primary] : bases
        var pool = configured
        if let preferred = active[configured],let index = pool.firstIndex(of:preferred) {
            pool.remove(at:index)
            pool.insert(preferred,at:0)
        }
        let available = pool.filter { (nodes[$0]?.retryAt ?? 0) <= now }
        if !available.isEmpty { pool = available }
        else { pool.sort { (nodes[$0]?.retryAt ?? 0) < (nodes[$1]?.retryAt ?? 0) } }
        for server in pool {
            guard let url = SponsorBlockClient.hashURL(base:server,prefix:prefix) else { continue }
            do {
                let value = try await query(url,server:server,directID:nil,stamp:stamp,wifi:wifi)
                try check(stamp)
                nodes[server] = nil
                active[configured] = server
                return value
            } catch {
                try check(stamp)
                if let failure = error as? SponsorLoadError,!failure.canFailOver { throw error }
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                var node = nodes[server] ?? Node()
                let delays:[TimeInterval] = [300,900,3600,21600]
                if node.retryAt <= now {
                    node.retryAt = now + delays[node.failures]
                    node.failures = min(delays.count - 1,node.failures + 1)
                    nodes[server] = node
                }
                active = active.filter { $0.value != server }
            }
        }
        throw SponsorLoadError.invalid
    }

    func load(bases:[String],bvid:String,cid:Int,categories:[String]) async throws -> [SponsorSegment] {
        try await resolve(bases:bases,bvid:bvid,cid:cid,categories:categories,wifi:false)?.rows ?? []
    }

    func download(_ item:Media,config:SponsorBlockConfig,wifi:Bool) async throws -> Data? {
        guard OfflineSponsorPolicy.eligible(item,config:config),
              let value = try await resolve(bases:config.readServers,bvid:item.bv,cid:item.cid,
                                            categories:SponsorBlock.categories.map(\.key),wifi:wifi),
              value.storable else { return nil }
        return OfflineSponsorPolicy.encode(value.rows,for:item,config:config)
    }

    private func resolve(bases:[String],bvid:String,cid:Int,categories:[String],wifi:Bool) async throws
        -> (rows:[SponsorSegment],storable:Bool)? {
        guard !bvid.trimmed.isEmpty,cid >= 0,!categories.isEmpty,let base = bases.first,
              let server = SponsorBlock.normalizeServerURL(base) else { return nil }
        let stamp = generation
        try check(stamp)
        let pool = SponsorBlockConfig.readPool(primary:server,backups:bases)
        var grouped = false
        let value:SponsorBucket
        do {
            grouped = try await supportsHash(server,stamp:stamp,wifi:wifi)
            try check(stamp)
            if grouped {
                value = try await hashed(bvid,primary:server,bases:pool,stamp:stamp,wifi:wifi)
            } else {
                guard let url = SponsorBlockClient.directURL(base:server,bvid:bvid,cid:cid,categories:categories) else { return nil }
                value = try await query(url,server:server,directID:bvid,stamp:stamp,wifi:wifi)
            }
        } catch {
            try check(stamp)
            // A legacy address is the only endpoint that received a direct
            // BV query. A fallback never receives the BV or CID in the clear.
            guard !grouped,pool.count > 1,!(error is CancellationError),
                  (error as? URLError)?.code != .cancelled,
                  (error as? SponsorLoadError)?.canFailOver != false else { throw error }
            let rest = Array(pool.dropFirst())
            value = try await hashed(bvid,primary:rest[0],bases:rest,stamp:stamp,wifi:wifi)
            grouped = true
        }
        try check(stamp)
        if grouped || (cid == 0 && categories.contains("sponsor")) {
            let badge = Badge(present:value.badge(bvid),expires:value.expires)
            badges.put(Key(server:server,bvid:bvid,backups:bases),badge.expires > now ? badge : nil)
        }
        return (value.rows(bvid,cid:cid,categories:categories),value.expires > now)
    }

    func peek(_ bvid:String,server:String,backups:[String] = []) -> Badge? {
        guard let base = SponsorBlock.normalizeServerURL(server),
              let badge = badges.get(Key(server:base,bvid:bvid,backups:backups)),badge.expires > now else { return nil }
        return badge
    }

    private func leave(_ key:Key,consumer:UUID) {
        guard var job = jobs[key],job.consumers.remove(consumer) != nil else { return }
        if job.consumers.isEmpty {
            jobs[key] = nil
            job.task.cancel()
        } else { jobs[key] = job }
    }

    func badge(_ bvid:String,server:String,backups:[String] = []) async throws -> Badge {
        try Task.checkCancellation()
        if let cached = peek(bvid,server:server,backups:backups) { return cached }
        guard let base = SponsorBlock.normalizeServerURL(server) else { throw SponsorLoadError.invalid }
        let key = Key(server:base,bvid:bvid,backups:backups)
        let consumer = UUID()
        let task:Task<Badge,Error>
        if var current = jobs[key] {
            current.consumers.insert(consumer)
            jobs[key] = current
            task = current.task
        } else {
            let stamp = generation
            let id = UUID()
            task = Task {
                defer { if jobs[key]?.id == id { jobs[key] = nil } }
                return try await loadBadge(bvid,server:base,backups:backups,stamp:stamp)
            }
            jobs[key] = BadgeJob(task:task,id:id,consumers:[consumer])
        }
        return try await withTaskCancellationHandler {
            let badge = try await task.value
            try Task.checkCancellation()
            return badge
        } onCancel: {
            Task { await self.leave(key,consumer:consumer) }
        }
    }

    // The player never waits behind the three background badge permits.
    private func loadBadge(_ bvid:String,server:String,backups:[String],stamp:Int) async throws -> Badge {
        try check(stamp)
        if occupied < 3 { occupied += 1 }
        else { await withCheckedContinuation { waiting.append($0) } }
        defer {
            if waiting.isEmpty { occupied -= 1 }
            else { waiting.removeFirst().resume() }
        }
        try check(stamp)
        if let cached = peek(bvid,server:server,backups:backups) { return cached }
        let rows = try await load(bases:[server] + backups,bvid:bvid,cid:0,categories:["sponsor"])
        try check(stamp)
        return peek(bvid,server:server,backups:backups) ?? Badge(present:!rows.isEmpty,expires:0)
    }
}
