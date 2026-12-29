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
        let privateMode:Bool
        var prohibitCache = false
        var direct = false
        var meter = Policy.Meter()
        var network = 0
        var cached = 0
        var total:Int64?
        var validator:String?
        var type:String
        var failure:MissingMediaFiles.Report?
        init(_ address:URL,account:UUID,identity:String,voice:Bool,hidden:Bool,wifiOnly:Bool) {
            self.address = address
            self.account = account
            self.identity = identity
            self.wifiOnly = wifiOnly
            privateMode = hidden
            type = (voice ? UTType.mpeg4Audio : UTType.mpeg4Movie).identifier
        }
        // Never serve even the first byte of a new asset from an unverified
        // mirror. The first successful 206 establishes its length and entity.
        var key:String? {
            guard let total,!privateMode,!prohibitCache else { return nil }
            return identity + "|" + String(total) + "|" + (validator ?? "")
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
        var generation:UInt = 0
        init?(_ resource:AVAssetResourceLoadingRequest,source:Source) {
            self.resource = resource
            self.source = source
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
    private let path = NWPathMonitor()
    private var connection = PlaybackQualityMode.Connection(wifi:true,cellular:false)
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
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        return URLSession(configuration:options,delegate:self,delegateQueue:callbacks)
    }()
    private override init() {
        super.init()
        path.pathUpdateHandler = { [weak self] value in
            guard value.status == .satisfied else { return }
            self?.connection = .init(wifi:value.usesInterfaceType(.wifi),cellular:value.usesInterfaceType(.cellular),
                constrained:value.isConstrained,expensive:value.isExpensive)
            self?.refreshLimit()
        }
        path.start(queue:queue)
        NotificationCenter.default.addObserver(self,selector:#selector(settingsChanged(_:)),
            name:UserDefaults.didChangeNotification,object:UserDefaults.standard)
    }
    @objc private func settingsChanged(_ note:Notification) {
        queue.async { [self] in refreshLimit() }
    }
    // A setting, path or track change can make scheduled waits obsolete.
    // Wake each suspended task exactly once. A finished task may still be
    // waiting to deliver its final block instead of waiting to resume.
    private func refreshLimit() {
        let current = limit
        guard current != lastLimit else { return }
        lastLimit = current
        bucket = .init()
        for job in Array(jobs.values) where job.wake != nil {
            job.cancelWake()
            job.deadline = 0
            if let task = job.task {
                if job.suspended { job.suspended = false; task.resume() }
            } else { completeChunk(job) }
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
                reply.resume(returning:.init(speed:speed,limit:limit,network:active.reduce(0){ $0+$1.network },
                    cached:active.reduce(0){ $0+$1.cached }))
            }
        }
    }
    func snapshot() async -> Snapshot {
        await withCheckedContinuation { reply in
            queue.async { [self] in
                let value = Snapshot(limit:limit,speed:meter.speed(now:now),used:disk.used,capacity:capacity,
                                     network:network,cached:cached,ignored:ignored)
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
        let options:[String:Any] = wifiOnly ? [
            AVURLAssetAllowsCellularAccessKey:false,AVURLAssetAllowsExpensiveNetworkAccessKey:false,
            AVURLAssetAllowsConstrainedNetworkAccessKey:false] : [:]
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
                if failed,let source,let key = source.key {
                    source.prohibitCache = true
                    disk.discard(key:key)
                }
                reply.resume(returning:source?.failure)
            }
        }
    }
    func resourceLoader(_ loader:AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request:AVAssetResourceLoadingRequest) -> Bool {
        guard let source = sources.object(forKey:loader),account == nil || account == source.account,
              let address = request.request.url,address.scheme == Self.scheme,
              "https" + address.absoluteString.dropFirst(Self.scheme.count) == source.address.absoluteString,
              !request.isCancelled,!request.isFinished,jobs[ObjectIdentifier(request)] == nil,
              let job = Job(request,source:source) else { return false }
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
        job.cancelWake()
        if let task = job.task {
            calls[task.taskIdentifier] = nil
            task.cancel()
            job.task = nil
        }
        if cancelled || job.resource.isCancelled || job.resource.isFinished { return }
        if let error { job.resource.finishLoading(with:error) }
        else { job.resource.finishLoading() }
    }
    private func describe(_ job:Job) {
        guard let info = job.resource.contentInformationRequest,let total = job.source.total else { return }
        info.contentLength = total
        info.contentType = job.source.type
        info.isByteRangeAccessSupported = true
    }
    private func deliver(_ data:Data,to job:Job) {
        guard let total = job.source.total else { finish(job,error:URLError(.badServerResponse)); return }
        describe(job)
        let end = min(total,job.upper ?? total)
        let count = min(data.count,Int(max(0,end-job.position)))
        guard count > 0 else { finish(job); return }
        if !job.infoOnly { job.resource.dataRequest?.respond(with:Data(data.prefix(count))) }
        job.position += Int64(count)
        if job.infoOnly || job.position >= end { finish(job) }
        else { queue.async { [weak self,weak job] in if let job { self?.advance(job) } } }
    }
    private func advance(_ job:Job) {
        guard jobs[job.id] === job else { return }
        guard !job.resource.isCancelled else { finish(job,cancelled:true); return }
        if let total = job.source.total {
            describe(job)
            let end = min(total,job.upper ?? total)
            if job.infoOnly || job.position >= end { finish(job); return }
            if !hidden,let key = job.source.key,let data = disk.read(key:key,offset:job.position),!data.isEmpty {
                let count = min(data.count,Int(end-job.position))
                cached += count
                job.source.cached += count
                deliver(data,to:job)
                return
            }
        }
        // A small header read must not wait for the whole media segment.
        // Bound large open-ended requests, even when the server omits length.
        let start = job.position
        let maxEnd = min(job.source.total ?? CachedMediaBoundary.maximum,job.upper ?? CachedMediaBoundary.maximum)
        guard start >= 0,start < maxEnd else { finish(job,error:URLError(.badURL)); return }
        refreshLimit()
        guard let last = Policy.lastByte(window:start..<maxEnd,known:job.source.total != nil,rate:lastLimit)
        else { finish(job,error:URLError(.badURL)); return }
        job.last = last
        job.generation = generation
        job.buffer = Data()
        job.expected = 0
        job.suspended = false
        job.deadline = 0
        var request = URLRequest(url:job.source.address)
        if job.source.wifiOnly {
            request.allowsCellularAccess = false
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = false
        }
        request.setValue("bytes=\(start)-\(job.last)",forHTTPHeaderField:"Range")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue(Service.ua,forHTTPHeaderField:"User-Agent")
        request.setValue(Service.site,forHTTPHeaderField:"Referer")
        let task = session.dataTask(with:request)
        job.task = task
        calls[task.taskIdentifier] = job
        task.resume()
    }

    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?) -> Void) {
        guard calls[task.taskIdentifier] != nil,let url = request.url,
              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970,trackRetry:true) else {
            completionHandler(nil)
            return
        }
        var next = request
        for field in ["Range","Accept-Encoding","User-Agent","Referer"] {
            next.setValue(task.originalRequest?.value(forHTTPHeaderField:field),forHTTPHeaderField:field)
        }
        completionHandler(next)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition) -> Void) {
        guard let job = calls[dataTask.taskIdentifier],let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let code = http.statusCode
        let source = job.source
        if code != 206 {
            completionHandler(.cancel)
            if code >= 400 {
                source.failure = .init(code:code,uri:http.url?.absoluteString)
                finish(job,error:URLError(code == 401 ? .userAuthenticationRequired : .badServerResponse))
            } else {
                // Do not buffer a whole file in memory. Let AVFoundation
                // handle a server that only supports native progressive reads.
                if !hidden,!source.privateMode { ignored += 1 }
                guard code == 200,var target = dataTask.originalRequest,
                      let redirect = HTTPURLResponse(url:job.resource.request.url ?? source.address,
                          statusCode:302,httpVersion:"HTTP/1.1",headerFields:["Location":source.address.absoluteString])
                else { finish(job,error:URLError(.badServerResponse)); return }
                target.setValue(nil,forHTTPHeaderField:"Range")
                source.direct = true
                job.resource.redirect = target
                job.resource.response = redirect
                finish(job)
            }
            return
        }
        let field = http.value(forHTTPHeaderField:"Content-Range")
        let encoding = http.value(forHTTPHeaderField:"Content-Encoding")?.lowercased() ?? "identity"
        let tag = http.value(forHTTPHeaderField:"ETag") ?? http.value(forHTTPHeaderField:"Last-Modified") ?? ""
        guard encoding == "identity",let header = field,
              let endField = header.split(separator:"/").first?.split(separator:"-").last,
              let end = Int64(endField),end >= job.position,end <= job.last,
              let span = try? ChunkRange.parse(field,offset:job.position,bytes:end-job.position+1),
              response.expectedContentLength < 0 || response.expectedContentLength == end-job.position+1,
              source.total == nil || source.total == span.total,
              source.validator == nil || source.validator == tag else {
            completionHandler(.cancel)
            finish(job,error:URLError(.cannotParseResponse))
            return
        }
        if http.value(forHTTPHeaderField:"Cache-Control")?.lowercased().contains("no-store") == true {
            source.prohibitCache = true
        }
        source.total = span.total
        source.validator = tag
        if let mime = http.mimeType,["video/mp4","audio/mp4"].contains(mime.lowercased()),
           let type = UTType(mimeType:mime) {
            source.type = type.identifier
        }
        job.expected = Int(end-job.position+1)
        describe(job)
        completionHandler(.allow)
    }

    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard let job = calls[dataTask.taskIdentifier],!data.isEmpty else { return }
        guard !job.resource.isCancelled else { finish(job,cancelled:true); return }
        guard data.count <= job.expected-job.buffer.count else { finish(job,error:URLError(.dataLengthExceedsMaximum)); return }
        job.buffer.append(data)
        let stamp = now
        if job.generation == generation,!hidden,!job.source.privateMode {
            meter.add(data.count,now:stamp)
            network += data.count
            job.source.meter.add(data.count,now:stamp)
            job.source.network += data.count
        }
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
        if !job.suspended { dataTask.suspend(); job.suspended = true }
        job.cancelWake()
        let revision = job.revision
        let wake = DispatchWorkItem { [weak self,weak job,weak dataTask] in
            guard let self,let job,let dataTask,job.revision == revision,job.task === dataTask,job.suspended,
                  self.calls[dataTask.taskIdentifier] === job else { return }
            job.wake = nil
            job.suspended = false
            dataTask.resume()
        }
        job.wake = wake
        queue.asyncAfter(deadline:.now()+delay,execute:wake)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard let job = calls.removeValue(forKey:task.taskIdentifier) else { return }
        job.cancelWake()
        job.task = nil
        if let error { finish(job,error:error); return }
        guard job.expected > 0,job.buffer.count == job.expected else {
            finish(job,error:URLError(.networkConnectionLost))
            return
        }
        let revision = job.revision
        let deliverBlock = DispatchWorkItem { [weak self,weak job] in
            guard let job,job.revision == revision else { return }
            self?.completeChunk(job)
        }
        job.wake = deliverBlock
        queue.asyncAfter(deadline:.now()+max(0,job.deadline-now),execute:deliverBlock)
    }
    private func completeChunk(_ job:Job) {
        guard jobs[job.id] === job,job.task == nil else { return }
        job.wake = nil
        if job.resource.isCancelled { finish(job,cancelled:true); return }
        if job.generation == generation,!hidden,let key = job.source.key,job.buffer.count > 2 {
            disk.store(job.buffer,key:key,offset:job.position,limit:capacity)
        }
        deliver(job.buffer,to:job)
    }
}
