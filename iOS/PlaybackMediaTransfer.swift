// GPL-3.0 · PlaybackMediaCache, PlaybackBandwidthLimiter, VideoPlayerState.
import Foundation
import AVFoundation
import UniformTypeIdentifiers
import Network

extension AVURLAsset {
    // The custom scheme routes Range reads to AVAssetResourceLoader. All
    // identity, mirror selection and recovery decisions use the original URL.
    var playbackAddress:URL {
        guard url.scheme == PlaybackMediaTransfer.scheme else { return url }
        return URL(string:"https" + url.absoluteString.dropFirst(PlaybackMediaTransfer.scheme.count)) ?? url
    }
}

// A single serial queue owns the two DASH clocks' shared network budget,
// cache and request registry. No disk I/O or bandwidth wait on the main actor.
final class PlaybackMediaTransfer:NSObject,AVAssetResourceLoaderDelegate,URLSessionDataDelegate,@unchecked Sendable {
    static let shared = PlaybackMediaTransfer()
    static let scheme = "bilipai-media"
    private typealias Policy = PlaybackBandwidthPolicy
    struct Snapshot:Sendable {
        let limit,speed,used,capacity,network,cached,ignored:Int
        let parallelWidth,parallelActive,parallelHedges,parallelRaces:Int
        let parallelReason:String
        let tracks:PlaybackParallelPolicy.Tracks
        var hitRate:Int? {
            guard network > 0 || cached > 0 else { return nil }
            return Int(Double(cached)*100/(Double(network)+Double(cached)))
        }
    }
    private final class Source {
        let address:URL
        let account:UUID
        let identity:String
        let wifiOnly:Bool
        let voice:Bool
        let privateMode:Bool
        let assetID = UUID()
        var routes = [URL]()
        var prohibitCache = false
        var invalidated = false
        var direct = false
        var meter = Policy.Meter()
        var network = 0
        var cached = 0
        // Only a representation actually consumed from or written to this
        // generation can evict another asset's spans after a decoder error.
        var cacheGeneration:UInt?
        var entity:Policy.Entity?
        var total:Int64? { entity?.length }
        var type:String
        var failure:MissingMediaFiles.Report?
        init(_ address:URL,account:UUID,identity:String,voice:Bool,hidden:Bool,wifiOnly:Bool) {
            self.address = address
            self.account = account
            self.identity = identity
            self.wifiOnly = wifiOnly
            self.voice = voice
            privateMode = hidden
            type = (voice ? UTType.mpeg4Audio : UTType.mpeg4Movie).identifier
        }
        // Never serve even the first byte of a new asset from an unverified
        // mirror. The first successful 206 establishes its length and entity.
        var key:String? {
            guard !privateMode,!prohibitCache,!invalidated else { return nil }
            return entity?.key(identity:identity,asset:assetID)
        }
    }
    private final class Job {
        let resource:AVAssetResourceLoadingRequest
        let source:Source
        let upper:Int64?
        let infoOnly:Bool
        var position:Int64
        var task:URLSessionDataTask?
        var last:Int64 = 0
        var expected = 0
        var buffer = Data()
        var suspended = false
        var deadline:Double = 0
        var wake:DispatchWorkItem?
        var revision:UInt = 0
        func cancelWake() {
            revision &+= 1
            wake?.cancel()
            wake = nil
        }
        var access:Policy.CacheAccess
        var attempts = 0
        var resumedPrefix = false
        var readClock = Policy.ReadClock(now:0)
        var expiry:DispatchWorkItem?
        func cancelExpiry() {
            expiry?.cancel()
            expiry = nil
        }
        var retryAt:Double?
        var parallelGate = Policy.ParallelGate()
        init?(_ resource:AVAssetResourceLoadingRequest,source:Source,access:Policy.CacheAccess) {
            self.resource = resource
            self.source = source
            self.access = access
            if let request = resource.dataRequest,request.requestsAllDataToEndOfResource || request.requestedLength > 0 {
                guard let window = Policy.window(start:request.requestedOffset,current:request.currentOffset,
                    length:Int64(request.requestedLength),throughEnd:request.requestsAllDataToEndOfResource) else { return nil }
                position = window.lowerBound
                upper = window.upperBound
                infoOnly = false
            } else {
                guard resource.contentInformationRequest != nil else { return nil }
                position = 0
                upper = 2
                infoOnly = true
            }
        }
        var id:ObjectIdentifier { ObjectIdentifier(resource) }
    }
    private let queue = DispatchQueue(label:"BiliPai.media.read",qos:.userInitiated)
    private lazy var parallel = PlaybackParallelReader(queue)
    private var config = PlaybackParallelPolicy.Config.read()
    private var controller = PlaybackParallelPolicy.Controller()
    private var visiblePair:UUID?
    private var installedIDs = Set<UUID>()
    private var trackEvents = PlaybackParallelPolicy.Tracks()
    private var lastSample = -Double.infinity
    private var lastPath:NWPath?
    private var limitedUntil = -Double.infinity
    private let path = NWPathMonitor()
    private var connection = PlaybackQualityMode.Connection.unknown
    private var bitrate = 0
    private var lastLimit = 0
    private var account:UUID?
    private var meter = Policy.Meter()
    private var bucket = Policy.Bucket()
    private var network = 0,cached = 0,ignored = 0
    private var generation:UInt = 0
    private lazy var disk = PlaybackRangeCache()
    private let sources = NSMapTable<AVAssetResourceLoader,Source>.weakToStrongObjects()
    private var jobs:[ObjectIdentifier:Job] = [:]
    private var calls:[Int:Job] = [:]
    private lazy var session:URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.urlCache = nil
        options.httpCookieStorage = nil
        options.httpShouldSetCookies = false
        options.urlCredentialStorage = nil
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        options.timeoutIntervalForRequest = 18
        options.timeoutIntervalForResource = 90
        options.httpMaximumConnectionsPerHost = 32
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        return URLSession(configuration:options,delegate:self,delegateQueue:callbacks)
    }()
    private override init() {
        super.init()
        parallel.serialCount = { [weak self] in self?.calls.count ?? 0 }
        path.pathUpdateHandler = { [weak self] value in
            guard let self else { return }
            let changed = self.lastPath != value
            self.lastPath = value
            self.connection = value.status == .satisfied ?
                .init(wifi:value.usesInterfaceType(.wifi),cellular:value.usesInterfaceType(.cellular),
                      constrained:value.isConstrained,expensive:value.isExpensive) : .unknown
            self.refreshLimit()
            if changed { self.resetParallel(clearStats:true) }
        }
        path.start(queue:queue)
        NotificationCenter.default.addObserver(self,selector:#selector(settingsChanged(_:)),
            name:UserDefaults.didChangeNotification,object:UserDefaults.standard)
    }
    @objc private func settingsChanged(_ note:Notification) {
        let privateRead = hidden
        queue.async { [self] in
            if privateRead { for job in jobs.values { job.access.hide() } }
            refreshLimit()
            let updated = PlaybackParallelPolicy.Config.read()
            if config != updated || privateRead {
                config = updated
                resetParallel(clearStats:privateRead)
            }
        }
    }
    // A setting, path or track change can make scheduled waits obsolete.
    // Wake each suspended task exactly once. A finished task may still be
    // waiting to deliver its final block instead of waiting to resume.
    private func refreshLimit() {
        let current = limit
        guard current != lastLimit else { return }
        lastLimit = current
        bucket = .init()
        if current > 0 { resetParallel(clearStats:false) }
        for job in Array(jobs.values) where job.wake != nil {
            job.cancelWake()
            job.deadline = 0
            if let task = job.task {
                if job.suspended { resumeTransfer(job,task:task) }
            } else if job.retryAt != nil { schedule(job) }
            else { completeChunk(job) }
        }
    }
    private var hidden:Bool { UserDefaults.standard.bool(forKey:"privateMode") }
    private var capacity:Int { Policy.capacity(UserDefaults.standard.integer(forKey:Policy.capacityKey)) }
    private var limit:Int {
        let prefs = UserDefaults.standard
        return Policy.rate(preset:prefs.integer(forKey:Policy.presetKey),scope:prefs.integer(forKey:Policy.scopeKey),
            wifi:connection.wifi,saving:connection.saving(PlaybackQualityMode.saver(prefs)),bitrate:bitrate)
    }
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private var permitsParallel:Bool {
        config.permits(connection,limited:lastLimit > 0,hidden:hidden) &&
            !connection.saving(PlaybackQualityMode.saver(.standard)) && now >= limitedUntil &&
            visiblePair != nil && now-lastSample <= 2.5
    }
    private func resetParallel(clearStats:Bool) {
        if clearStats || visiblePair == nil { trackEvents = .init() }
        controller = .init()
        lastSample = -Double.infinity
        parallel.capacity = 1
        parallel.reset(clearStats:clearStats)
    }
    func retirePair(_ pair:UUID) {
        queue.async { [self] in
            guard visiblePair == pair else { return }
            visiblePair = nil
            installedIDs.removeAll()
            resetParallel(clearStats:false)
        }
    }
    // Only the AVPlayerItems actually installed in this pair are eligible.
    // Preheats and standby requests cannot claim another player's routes.
    func playback(pair:UUID,scope:UUID,main:AVURLAsset,video:[URL],audio:AVURLAsset?,sound:[URL],
                  buffer:Double,stalled:Bool) {
        queue.async { [self] in
            guard !hidden,account == nil || account == scope,
                  let picture = sources.object(forKey:main.resourceLoader),
                  picture.account == scope,!picture.privateMode,!picture.invalidated,!picture.direct else {
                if visiblePair == pair {
                    visiblePair = nil
                    installedIDs.removeAll()
                    resetParallel(clearStats:hidden)
                }
                return
            }
            var ids = Set([picture.assetID])
            var routesChanged = picture.routes != video
            picture.routes = video
            var speed = picture.meter.speed(now:now)
            if let audio,let voice = sources.object(forKey:audio.resourceLoader),
               voice.account == scope,!voice.privateMode,!voice.invalidated,!voice.direct {
                ids.insert(voice.assetID)
                routesChanged = routesChanged || voice.routes != sound
                voice.routes = sound
                speed += voice.meter.speed(now:now)
            }
            if visiblePair != pair || installedIDs != ids || routesChanged {
                if visiblePair != pair || installedIDs != ids { trackEvents = .init() }
                visiblePair = pair; installedIDs = ids
                resetParallel(clearStats:false)
            }
            let stamp = now
            guard stamp-lastSample >= 0.45 else { return }
            lastSample = stamp
            let saturated = parallel.count > 0 && parallel.count+calls.count >= parallel.capacity-1
            controller.update(config,now:stamp,buffer:buffer,bitrate:bitrate,saturated:saturated,
                              stalled:stalled,slowFirstByte:parallel.slowStart,instantSpeed:speed)
            parallel.slowStart = false
            parallel.buffer = controller.buffer
            parallel.capacity = permitsParallel ? controller.width : 1
            if parallel.capacity <= 1,parallel.count > 0 { parallel.reset(clearStats:false) }
        }
    }
    private var parallelReason:String {
        if hidden || config.mode == .off { return "已关闭" }
        if lastLimit > 0 { return "播放限速生效中" }
        if now < limitedUntil { return "服务器限流保护" }
        if connection.saving(PlaybackQualityMode.saver(.standard)) { return "省流量模式" }
        if !config.permits(connection,limited:false,hidden:false) { return "当前网络不参与多线路加速" }
        if visiblePair == nil || now-lastSample > 2.5 { return "等待前台 DASH 播放" }
        return controller.reason
    }
    // Only the installed pair contributes to the on-screen speed. Other
    // players, standby quality changes and part preheats appear in Settings.
    func telemetry(main:AVURLAsset,audio:AVURLAsset?) async -> PlaybackNetworkSpeedPolicy.Telemetry? {
        guard main.url.scheme == Self.scheme else { return nil }
        return await withCheckedContinuation { reply in
            queue.async { [self] in
                guard !hidden,let picture = sources.object(forKey:main.resourceLoader),
                      !picture.direct,!picture.privateMode,account == nil || picture.account == account else {
                    reply.resume(returning:nil)
                    return
                }
                var active = [picture]
                if let audio,audio.url.scheme == Self.scheme,
                   let track = sources.object(forKey:audio.resourceLoader),track !== picture,
                   track.account == picture.account,!track.privateMode,!track.direct { active.append(track) }
                let stamp = now
                let speed = active.reduce(0) { $0 + min(Int.max/2,$1.meter.speed(now:stamp)) }
                let samePair = visiblePair != nil && Set(active.map(\.assetID)) == installedIDs
                reply.resume(returning:.init(speed:speed,limit:limit,network:active.reduce(0){ $0+$1.network },
                    cached:active.reduce(0){ $0+$1.cached },tracks:samePair ? trackEvents : .init()))
            }
        }
    }
    func snapshot() async -> Snapshot {
        await withCheckedContinuation { reply in
            queue.async { [self] in
                let value = Snapshot(limit:limit,speed:meter.speed(now:now),used:disk.used,capacity:capacity,
                                     network:network,cached:cached,ignored:ignored,
                                     parallelWidth:permitsParallel ? controller.width : 1,
                                     parallelActive:parallel.count,parallelHedges:parallel.hedges,
                                     parallelRaces:parallel.startupRaces,
                                     parallelReason:parallelReason,tracks:hidden ? .init() : trackEvents)
                reply.resume(returning:value)
            }
        }
    }
    func resize() async {
        await withCheckedContinuation { reply in
            queue.async { [self] in disk.trim(to:capacity); reply.resume() }
        }
    }
    func clear() async {
        await withCheckedContinuation { reply in
            queue.async { [self] in
                clearStorage()
                reply.resume()
            }
        }
    }
    private func clearStorage() {
        generation &+= 1
        resetParallel(clearStats:true)
        disk.clear()
        cached = 0; network = 0; ignored = 0
        meter = .init()
        for case let source as Source in sources.objectEnumerator()?.allObjects ?? [] {
            source.network = 0
            source.cached = 0
            source.meter = .init()
        }
    }
    func bind(_ session:UUID) {
        queue.async { [self] in
            guard account != session else { return }
            account = session
            visiblePair = nil; installedIDs.removeAll()
            for job in Array(jobs.values) where job.source.account != session {
                finish(job,error:URLError(.cancelled))
            }
            clearStorage()
            bitrate = 0
            bucket = .init()
            refreshLimit()
        }
    }
    func tracks(video:Int,audio:Int) {
        let total = min(1_000_000_000,max(0,video)) + min(1_000_000_000,max(0,audio))
        queue.async { [self] in bitrate = total; refreshLimit() }
    }
    func asset(_ address:URL,account:UUID,voice:Bool,wifiOnly:Bool = false) -> AVURLAsset? {
        guard address.scheme == "https",address.pathExtension.lowercased() == "m4s",
              PlaybackCDN.allowed(address,now:Date.now.timeIntervalSince1970,trackRetry:true),
              let key = Policy.canonical(address),
              let url = URL(string:Self.scheme + address.absoluteString.dropFirst(5)) else { return nil }
        var options:[String:Any] = wifiOnly ? [
            AVURLAssetAllowsCellularAccessKey:false,AVURLAssetAllowsExpensiveNetworkAccessKey:false,
            AVURLAssetAllowsConstrainedNetworkAccessKey:false] : [:]
        options[AVURLAssetHTTPCookiesKey] = [HTTPCookie]()
        let asset = AVURLAsset(url:url,options:options)
        let loader = asset.resourceLoader
        // Outside immutable UPOS paths the query may identify different
        // media even on the same host. Reuse only within this asset.
        let identity = account.uuidString + (voice ? ":a:" : ":v:") +
            (key.hasPrefix("bili-upgcxcode://") ? key : UUID().uuidString)
        let source = Source(address,account:account,identity:identity,voice:voice,hidden:hidden,wifiOnly:wifiOnly)
        queue.async { [self] in sources.setObject(source,forKey:loader) }
        loader.setDelegate(self,queue:queue)
        return asset
    }
    func failure(_ asset:AVURLAsset,failed:Bool) async -> MissingMediaFiles.Report? {
        guard asset.url.scheme == Self.scheme else { return nil }
        return await withCheckedContinuation { reply in
            queue.async { [self] in
                let source = sources.object(forKey:asset.resourceLoader)
                // Both streams are inspected by recovery. Remove only an
                // actually failed item's spans, not its healthy companion.
                if failed,let source,source.cacheGeneration == generation,!hidden,
                   account == nil || account == source.account { discard(source) }
                reply.resume(returning:source?.failure)
            }
        }
    }
    func resourceLoader(_ loader:AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request:AVAssetResourceLoadingRequest) -> Bool {
        guard let source = sources.object(forKey:loader),!source.invalidated,account == nil || account == source.account,
              let address = request.request.url,address.scheme == Self.scheme,
              "https" + address.absoluteString.dropFirst(Self.scheme.count) == source.address.absoluteString,
              !request.isCancelled,!request.isFinished,jobs[ObjectIdentifier(request)] == nil,
              let job = Job(request,source:source,access:.init(generation:generation,hidden:hidden || source.privateMode))
        else { return false }
        jobs[job.id] = job
        advance(job)
        return true
    }
    func resourceLoader(_ loader:AVAssetResourceLoader,didCancel request:AVAssetResourceLoadingRequest) {
        if let job = jobs[ObjectIdentifier(request)] { finish(job,cancelled:true) }
    }
    private func finish(_ job:Job,error:Error? = nil,cancelled:Bool = false) {
        guard jobs[job.id] === job else { return }
        jobs[job.id] = nil
        parallel.cancel(job.id)
        job.cancelWake()
        job.cancelExpiry()
        if let task = job.task {
            calls[task.taskIdentifier] = nil
            task.cancel()
            job.task = nil
        }
        if cancelled || job.resource.isCancelled || job.resource.isFinished { return }
        if let error { job.resource.finishLoading(with:error) }
        else { job.resource.finishLoading() }
    }
    private func discard(_ source:Source) {
        let key = source.key
        source.prohibitCache = true
        guard let key else { return }
        // Cancel publication by an overlapping preheat or mirror read for
        // the same representation, leaving the paired media track alone.
        for other in jobs.values where other.source.key == key { other.access.hide() }
        disk.discard(key:key)
    }
    private func rejectEntity(_ job:Job) {
        let source = job.source
        if job.access.permits(generation,hidden:hidden) { discard(source) }
        source.invalidated = true
        for pending in Array(jobs.values) where pending.source === source {
            finish(pending,error:URLError(.cannotParseResponse))
        }
    }
    private func describe(_ job:Job) {
        guard let info = job.resource.contentInformationRequest,let total = job.source.total else { return }
        info.contentLength = total
        info.contentType = job.source.type
        info.isByteRangeAccessSupported = true
    }
    private func reportable(_ job:Job) -> Bool {
        visiblePair != nil && installedIDs.contains(job.source.assetID) &&
            !job.infoOnly && !job.resource.isCancelled && !job.resource.isFinished &&
            !job.source.invalidated && !job.source.privateMode && job.access.permits(generation,hidden:hidden)
    }
    private func deliver(_ data:Data,to job:Job,moreInWindow:Bool = false,cached:Bool = false) {
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return }
        guard let total = job.source.total else { finish(job,error:URLError(.badServerResponse)); return }
        describe(job)
        let end = min(total,job.upper ?? total)
        let count = min(data.count,Int(max(0,end-job.position)))
        guard count > 0 else { finish(job); return }
        if !job.infoOnly,let request = job.resource.dataRequest {
            let publish = !cached && reportable(job)
            request.respond(with:Data(data.prefix(count)))
            if publish {
                trackEvents[voice:job.source.voice].deliver(count,resuming:job.resumedPrefix,cached:false)
                // Count only the bytes delivered in order, not the slower
                // copy of a hedge, an aborted chunk, or a disk hit.
                controller.record(count,now:now)
            }
            job.resumedPrefix = false
        }
        job.position += Int64(count)
        if job.infoOnly || job.position >= end { finish(job) }
        else if !moreInWindow { queue.async { [weak self,weak job] in if let job { self?.advance(job) } } }
    }
    private func advance(_ job:Job) {
        guard jobs[job.id] === job,job.task == nil,job.wake == nil,!parallel.running(job.id) else { return }
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return }
        if job.source.direct { redirect(job); return }
        let key = job.access.permits(generation,hidden:hidden) ? job.source.key : nil
        if let total = job.source.total {
            describe(job)
            let end = min(total,job.upper ?? total)
            if job.infoOnly || job.position >= end { finish(job); return }
            if let key,let data = disk.read(key:key,offset:job.position),!data.isEmpty {
                let count = min(data.count,Int(end-job.position))
                job.source.cacheGeneration = generation
                cached += count
                job.source.cached += count
                deliver(data,to:job,cached:true)
                return
            }
        }
        // A small header read must not wait for the whole media segment.
        // Bound large open-ended requests, even when the server omits length.
        let start = job.position
        var maxEnd = min(job.source.total ?? CachedMediaBoundary.maximum,job.upper ?? CachedMediaBoundary.maximum)
        if let key { maxEnd = disk.gapEnd(key:key,offset:start,upper:maxEnd) }
        guard start >= 0,start < maxEnd else { finish(job,error:URLError(.badURL)); return }
        refreshLimit()
        if beginParallel(job,window:start..<maxEnd) { return }
        guard let last = Policy.lastByte(window:start..<maxEnd,known:job.source.total != nil,rate:lastLimit)
        else { finish(job,error:URLError(.badURL)); return }
        job.last = last
        job.readClock = .init(now:now)
        job.attempts = 0
        job.resumedPrefix = false
        job.buffer = Data()
        submit(job)
    }
    private func beginParallel(_ job:Job,window:Range<Int64>) -> Bool {
        guard !job.infoOnly,job.task == nil,permitsParallel,controller.width > 1,
              let pair = visiblePair,installedIDs.contains(job.source.assetID),
              !job.source.wifiOnly || connection.canReusePreheat,
              let entity = job.source.entity,account == nil || account == job.source.account,
              !job.source.privateMode,!job.source.invalidated,
              job.parallelGate.allows(offset:window.lowerBound,access:job.access,hidden:hidden),
              !parallel.running(job.id) else { return false }
        let available = controller.width-parallel.count-calls.count
        guard available >= 2 else { return false }
        let urls = PlaybackParallelPolicy.candidates(job.source.routes,primary:job.source.address,entity:entity,
            pool:config.pool,wall:Date.now.timeIntervalSince1970)
        guard !urls.isEmpty else { return false }
        let reserve = available >= 3 && urls.count > 1 ? min(4,max(1,available/8)) : 0
        let pieces = PlaybackParallelPolicy.pieces(window,width:available-reserve,
            startup:controller.buffer < 5,enhanced:config.enhanced)
        guard let end = pieces.last?.upperBound else { return false }
        var request = baseRequest(job.source)
        request.allowsConstrainedNetworkAccess = false
        if !config.cellular {
            request.allowsCellularAccess = false
            request.allowsExpensiveNetworkAccess = false
        }
        let windowGeneration = generation
        return parallel.open(id:job.id,urls:urls,primary:job.source.address,entity:entity,
                             ranges:pieces,request:request,session:session,originalOrder:config.pool == .signed,
                             enhanced:config.enhanced,
                             current:{ [weak self,weak job] in
            guard let self,let job,self.jobs[job.id] === job,!job.resource.isCancelled,!job.resource.isFinished,
                  self.permitsParallel,self.visiblePair == pair,self.installedIDs.contains(job.source.assetID),
                  !job.source.invalidated,job.source.entity == entity,
                  self.generation == windowGeneration,
                  self.account == nil || self.account == job.source.account else { return false }
            return job.access.allowsTransfer(hidden:self.hidden)
        },meter:{ [weak self,weak job] bytes in
            guard let self,let job else { return }
            self.receivedBytes(bytes,job:job,at:self.now)
        },noStore:{ [weak self,weak job] in
            guard let self,let job,self.jobs[job.id] === job else { return }
            if job.access.permits(self.generation,hidden:self.hidden) { self.discard(job.source) }
            else { job.source.prohibitCache = true }
        },outcome:{ [weak self,weak job] result in
            guard let self,let job,self.jobs[job.id] === job else { return }
            guard !job.resource.isCancelled,!job.resource.isFinished else { self.finish(job,cancelled:true); return }
            switch result {
            case .piece(let start,let data,let last,let resumed):
                guard job.position == start,job.source.entity == entity,
                      start + Int64(data.count) <= end else { self.rejectEntity(job); return }
                if job.access.permits(self.generation,hidden:self.hidden),let key = job.source.key {
                    job.source.cacheGeneration = self.generation
                    self.disk.store(data,key:key,offset:start,limit:self.capacity)
                }
                job.resumedPrefix = resumed
                self.deliver(data,to:job,moreInWindow:!last)
            case .serial(let reason):
                if self.visiblePair == pair,self.reportable(job) {
                    self.trackEvents[voice:job.source.voice].fallback(reason)
                }
                // A settings/path yield can recover after this window.
                // An exhausted race stays serial for the rest of this read.
                job.parallelGate.fallBack(until:end,failed:reason != nil)
                self.queue.async { [weak self,weak job] in if let job { self?.advance(job) } }
            case .changed:self.rejectEntity(job)
            case .refused(let code,let url):
                if self.visiblePair == pair,self.reportable(job) {
                    self.trackEvents[voice:job.source.voice].denied(code)
                }
                job.source.failure = .init(code:code,uri:url.absoluteString)
                self.finish(job,error:URLError(code == 401 ? .userAuthenticationRequired : .badServerResponse))
                self.pushback(code)
            }
        })
    }
    private func pushback(_ status:Int) {
        guard status == 412 || status == 429 else { return }
        controller.pushback(now:now)
        limitedUntil = controller.protectedUntil
        parallel.capacity = 1
        parallel.reset(clearStats:false)
    }
    private func receivedBytes(_ count:Int,job:Job,at stamp:Double) {
        guard job.access.permits(generation,hidden:hidden) else { return }
        meter.add(count,now:stamp)
        network += count
        job.source.meter.add(count,now:stamp)
        job.source.network += count
    }
    private func submit(_ job:Job) {
        guard jobs[job.id] === job,job.task == nil else { return }
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return }
        let start = job.position + Int64(job.buffer.count)
        guard start <= job.last else { finish(job,error:URLError(.cannotParseResponse)); return }
        job.retryAt = nil
        job.expected = 0
        job.suspended = false
        job.deadline = 0
        let stamp = now
        job.readClock.begin(now:stamp)
        guard job.readClock.remaining(now:stamp) > 0 else { finish(job,error:URLError(.timedOut)); return }
        var request = baseRequest(job.source)
        request.setValue("bytes=\(start)-\(job.last)",forHTTPHeaderField:"Range")
        request.setValue(job.source.entity?.ifRange,forHTTPHeaderField:"If-Range")
        let task = session.dataTask(with:request)
        job.task = task
        calls[task.taskIdentifier] = job
        armExpiry(job,task:task)
        task.resume()
    }
    private func resumeTransfer(_ job:Job,task:URLSessionDataTask) {
        guard calls[task.taskIdentifier] === job,job.task === task,job.suspended else { return }
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return }
        job.suspended = false
        job.readClock.resume(now:now)
        if job.expiry == nil { armExpiry(job,task:task) }
        task.resume()
    }
    private func armExpiry(_ job:Job,task:URLSessionDataTask) {
        let expiry = DispatchWorkItem { [weak self,weak job,weak task] in
            guard let self,let job,let task,self.jobs[job.id] === job,job.task === task,
                  self.calls[task.taskIdentifier] === job else { return }
            job.expiry = nil
            // A limiter wake-up or a changed limit re-arms the call.
            guard !job.suspended else { return }
            if self.acceptsCallback(job,task:task,at:self.now) { self.armExpiry(job,task:task) }
        }
        job.expiry = expiry
        queue.asyncAfter(deadline:.now()+job.readClock.remaining(now:now),execute:expiry)
    }
    // Timer and delegate events run on the same serial queue. Either may
    // observe expiry first, but only the owner can end this attempt. Remove
    // it before cancel so its late completion cannot affect a retry.
    private func acceptsCallback(_ job:Job,task:URLSessionTask,at stamp:Double) -> Bool {
        guard jobs[job.id] === job,calls[task.taskIdentifier] === job,job.task === task else { return false }
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return false }
        if job.readClock.remaining(now:stamp) > 0 { return true }
        calls[task.taskIdentifier] = nil
        task.cancel()
        endAttempt(job,error:URLError(.timedOut))
        return false
    }
    private func baseRequest(_ source:Source) -> URLRequest {
        var request = URLRequest(url:source.address)
        if source.wifiOnly {
            request.allowsCellularAccess = false
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = false
        }
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue(Service.ua,forHTTPHeaderField:"User-Agent")
        request.setValue(Service.site,forHTTPHeaderField:"Referer")
        return request
    }
    private func redirect(_ job:Job) {
        guard job.source.entity == nil,job.buffer.isEmpty,
              let response = HTTPURLResponse(url:job.resource.request.url ?? job.source.address,
                statusCode:302,httpVersion:"HTTP/1.1",headerFields:["Location":job.source.address.absoluteString])
        else { finish(job,error:URLError(.badServerResponse)); return }
        job.resource.redirect = baseRequest(job.source)
        job.resource.response = response
        finish(job)
    }

    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?) -> Void) {
        // Parallel pieces are eligible only at their exact authorized URLs.
        if parallel.owns(task) { completionHandler(nil); return }
        guard let job = calls[task.taskIdentifier],acceptsCallback(job,task:task,at:now),let url = request.url,
              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970,trackRetry:true) else {
            completionHandler(nil)
            return
        }
        var next = request
        if job.source.wifiOnly {
            next.allowsCellularAccess = false
            next.allowsConstrainedNetworkAccess = false
            next.allowsExpensiveNetworkAccess = false
        }
        for field in ["Range","If-Range","Accept-Encoding","User-Agent","Referer"] {
            next.setValue(task.originalRequest?.value(forHTTPHeaderField:field),forHTTPHeaderField:field)
        }
        completionHandler(next)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition) -> Void) {
        if parallel.owns(dataTask) {
            completionHandler(parallel.accept(dataTask,response:response) ? .allow : .cancel)
            return
        }
        guard let job = calls[dataTask.taskIdentifier],acceptsCallback(job,task:dataTask,at:now),
              let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let code = http.statusCode
        let source = job.source
        if code != 206 {
            completionHandler(.cancel)
            if code == 416 || (code == 200 && source.entity != nil) {
                // A 200 after If-Range may be an entirely different file.
                // No native redirect can safely continue an existing entity.
                rejectEntity(job)
            } else if code >= 400 {
                if reportable(job) { trackEvents[voice:source.voice].denied(code) }
                pushback(code)
                source.failure = .init(code:code,uri:http.url?.absoluteString)
                finish(job,error:URLError(code == 401 ? .userAuthenticationRequired : .badServerResponse))
            } else {
                // Do not buffer a whole file in memory. Let AVFoundation
                // handle a server that only supports native progressive reads.
                if job.access.permits(generation,hidden:hidden) { ignored += 1 }
                guard code == 200,http.value(forHTTPHeaderField:"Content-Range") == nil
                else { finish(job,error:URLError(.badServerResponse)); return }
                source.direct = true
                for pending in Array(jobs.values) where pending.source === source { redirect(pending) }
            }
            return
        }
        let offset = job.position + Int64(job.buffer.count)
        guard let span = Policy.segment(http.value(forHTTPHeaderField:"Content-Range"),offset:offset,last:job.last,
            declared:http.value(forHTTPHeaderField:"Content-Length"),expected:response.expectedContentLength,
            encoding:http.value(forHTTPHeaderField:"Content-Encoding")) else {
            completionHandler(.cancel)
            finish(job,error:URLError(.cannotParseResponse))
            return
        }
        let entity = Policy.Entity(length:span.total,etag:http.value(forHTTPHeaderField:"ETag"),
            modified:http.value(forHTTPHeaderField:"Last-Modified"))
        if let prior = source.entity,prior != entity {
            completionHandler(.cancel)
            rejectEntity(job)
            return
        }
        source.entity = entity
        if http.value(forHTTPHeaderField:"Cache-Control")?.lowercased().contains("no-store") == true {
            if job.access.permits(generation,hidden:hidden) { discard(source) }
            else { source.prohibitCache = true }
        }
        if let mime = http.mimeType,["video/mp4","audio/mp4"].contains(mime.lowercased()),
           let type = UTType(mimeType:mime) {
            source.type = type.identifier
        }
        job.last = span.last
        job.expected = Int(span.last-job.position+1)
        describe(job)
        completionHandler(.allow)
    }

    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        if parallel.owns(dataTask) { parallel.received(data,for:dataTask); return }
        let stamp = now
        guard !data.isEmpty,let job = calls[dataTask.taskIdentifier],acceptsCallback(job,task:dataTask,at:stamp) else { return }
        guard data.count <= job.expected-job.buffer.count else { finish(job,error:URLError(.dataLengthExceedsMaximum)); return }
        job.buffer.append(data)
        receivedBytes(data.count,job:job,at:stamp)
        var remaining = data.count
        refreshLimit()
        let ceiling = lastLimit
        var delay = 0.0
        while remaining > 0 {
            let part = ceiling > 0 ? min(remaining,16*1024) : remaining
            delay = bucket.delay(bytes:part,limit:ceiling,now:stamp)
            remaining -= part
        }
        guard delay > 0 else { return }
        job.deadline = stamp + delay
        if !job.suspended {
            job.readClock.pause(now:stamp)
            dataTask.suspend()
            job.suspended = true
        }
        job.cancelWake()
        let revision = job.revision
        let wake = DispatchWorkItem { [weak self,weak job,weak dataTask] in
            guard let self,let job,let dataTask,job.revision == revision,job.task === dataTask,job.suspended,
                  self.calls[dataTask.taskIdentifier] === job else { return }
            job.wake = nil
            self.resumeTransfer(job,task:dataTask)
        }
        job.wake = wake
        queue.asyncAfter(deadline:.now()+delay,execute:wake)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        if parallel.owns(task) { parallel.completed(task,error:error); return }
        guard let job = calls[task.taskIdentifier],job.task === task else { return }
        calls[task.taskIdentifier] = nil
        // Preserve terminal errors (including cancellation) instead of
        // converting them to retryable timeouts after a delayed callback.
        let expired = job.readClock.remaining(now:now) == 0
        endAttempt(job,error:expired && error == nil ? URLError(.timedOut) : error)
    }
    private func endAttempt(_ job:Job,error:Error?) {
        job.cancelExpiry()
        job.cancelWake()
        job.task = nil
        job.readClock.resume(now:now)
        job.suspended = false
        guard !job.resource.isCancelled,!job.resource.isFinished else { finish(job,cancelled:true); return }
        if error != nil || job.expected == 0 || job.buffer.count != job.expected {
            let failure = (error as? URLError)?.code
            let stamp = now
            guard error == nil || failure != nil,
                  let retry = Policy.Retry(attempt:job.attempts,elapsed:job.readClock.elapsed(now:stamp),
                    received:job.buffer.count,expected:job.expected,entity:job.source.entity,failure:failure) else {
                finish(job,error:error ?? URLError(.networkConnectionLost))
                return
            }
            job.resumedPrefix = retry.prefix > 0
            if retry.prefix == 0 { job.buffer.removeAll(keepingCapacity:true) }
            job.attempts += 1
            job.retryAt = stamp + retry.delay
        }
        schedule(job)
    }
    // The bandwidth reservation and the retry backoff are independent.
    // Changing limits must never release an incomplete buffer to AVKit.
    private func schedule(_ job:Job) {
        job.cancelWake()
        let revision = job.revision
        let deliverBlock = DispatchWorkItem { [weak self,weak job] in
            guard let self,let job,job.revision == revision,self.jobs[job.id] === job else { return }
            job.wake = nil
            if job.retryAt != nil {
                self.submit(job)
            } else { self.completeChunk(job) }
        }
        job.wake = deliverBlock
        let earliest = max(job.deadline,job.retryAt ?? 0)
        queue.asyncAfter(deadline:.now()+max(0,earliest-now),execute:deliverBlock)
    }
    private func completeChunk(_ job:Job) {
        guard jobs[job.id] === job,job.task == nil else { return }
        job.wake = nil
        if job.resource.isCancelled || job.resource.isFinished { finish(job,cancelled:true); return }
        guard job.retryAt == nil,job.expected > 0,job.buffer.count == job.expected else {
            finish(job,error:URLError(.networkConnectionLost))
            return
        }
        if job.access.permits(generation,hidden:hidden),let key = job.source.key,job.buffer.count > 2 {
            job.source.cacheGeneration = generation
            disk.store(job.buffer,key:key,offset:job.position,limit:capacity)
        }
        deliver(job.buffer,to:job)
    }
}
