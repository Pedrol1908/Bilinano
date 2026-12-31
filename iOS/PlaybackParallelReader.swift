// GPL-3.0 · CdnPlaybackDataSource.StreamingRangeSession / CdnTransferRuntime.
// Owned by PlaybackMediaTransfer's serial queue. The ordinary URLSession
// continues to own TLS, cancellation, the primary read and the network meter.
import Foundation

final class PlaybackParallelReader {
    typealias Policy = PlaybackParallelPolicy
    typealias Entity = PlaybackBandwidthPolicy.Entity
    enum Outcome {
        case piece(Int64,Data,last:Bool)
        // Policy changes interrupt a window without reporting a CDN error.
        case serial(Policy.Fallback?)
        case changed
        case refused(Int,URL)
    }
    private final class Piece {
        let range:Range<Int64>
        var completed:Data?
        var tried = Set<URL>()
        var hedged = false
        init(_ range:Range<Int64>) { self.range = range }
    }
    private final class Window {
        let id:ObjectIdentifier
        let urls:[URL]
        let primary:URL
        let entity:Entity
        let pieces:[Piece]
        let request:URLRequest
        let session:URLSession
        let outcome:(Outcome)->Void
        let current:()->Bool
        let meter:(Int)->Void
        let noStore:()->Void
        var head = 0
        var deadline:Double
        var timer:DispatchWorkItem?
        var blocked = Set<URL>()
        init(id:ObjectIdentifier,urls:[URL],primary:URL,entity:Entity,ranges:[Range<Int64>],
             request:URLRequest,session:URLSession,now:Double,current:@escaping ()->Bool,
             meter:@escaping (Int)->Void,noStore:@escaping ()->Void,outcome:@escaping (Outcome)->Void) {
            self.id = id; self.urls = urls; self.primary = primary; self.entity = entity
            pieces = ranges.map(Piece.init)
            self.request = request; self.session = session; deadline = now+25
            self.current = current; self.meter = meter; self.noStore = noStore; self.outcome = outcome
        }
    }
    private final class Attempt {
        let window:Window
        let piece:Piece
        let task:URLSessionDataTask
        let url:URL
        let began:Double
        var last:Double
        var data = Data()
        var accepted = false
        init(_ window:Window,_ piece:Piece,_ task:URLSessionDataTask,_ url:URL,_ time:Double) {
            self.window = window; self.piece = piece; self.task = task
            self.url = url; began = time; last = time
        }
    }
    private let queue:DispatchQueue
    private var windows:[ObjectIdentifier:Window] = [:]
    private var active:[Int:Attempt] = [:]
    private var latencies:[Double] = []
    private var now:Double { ProcessInfo.processInfo.systemUptime }
    private var measurements:[String:Policy.Measurement] = [:]
    private var cooling:[String:Double] = [:]
    private var exploreCursor = 0
    var serialCount:(()->Int)?
    private var space:Int { capacity - count - (serialCount?() ?? 0) }
    private(set) var hedges = 0
    var count:Int { active.count }
    var capacity = 1
    var buffer:Double = 0
    var slowStart = false
    init(_ queue:DispatchQueue) { self.queue = queue }
    func owns(_ task:URLSessionTask) -> Bool { active[task.taskIdentifier]?.task === task }
    func running(_ id:ObjectIdentifier) -> Bool { windows[id] != nil }

    // No speculative request survives a path/policy change. Keep AVKit's
    // original request positioned just after the last delivered byte.
    func reset(clearStats:Bool) {
        let pending = Array(windows.values)
        for window in pending { cancel(window.id) }
        if clearStats {
            latencies.removeAll(); measurements.removeAll(); cooling.removeAll()
            exploreCursor = 0; hedges = 0; slowStart = false
        }
        for window in pending { window.outcome(.serial(nil)) }
    }
    func cancel(_ id:ObjectIdentifier) {
        guard let window = windows.removeValue(forKey:id) else { return }
        window.timer?.cancel()
        for item in Array(active.values) where item.window === window { retire(item) }
    }
    private func retire(_ item:Attempt) {
        active[item.task.taskIdentifier] = nil
        item.task.cancel()
    }
    private func end(_ window:Window,_ result:Outcome) {
        guard windows[window.id] === window else { return }
        cancel(window.id)
        window.outcome(result)
    }
    func open(id:ObjectIdentifier,urls:[URL],primary:URL,entity:Entity,ranges:[Range<Int64>],
              request:URLRequest,session:URLSession,originalOrder:Bool,current:@escaping ()->Bool,
              meter:@escaping (Int)->Void,noStore:@escaping ()->Void,outcome:@escaping (Outcome)->Void) -> Bool {
        guard !urls.isEmpty,windows[id] == nil,ranges.count >= 2,ranges.count <= space,
              (ranges.last?.upperBound ?? Int64.max) <= entity.length,current() else { return false }
        let stamp = now
        measurements = measurements.filter { $0.value.valid(at:stamp) }
        cooling = cooling.filter { $0.value > stamp }
        let eligible = urls.filter { cooling[$0.host?.lowercased() ?? ""] == nil }
        guard !eligible.isEmpty else { return false }
        let plan = Policy.assign(eligible,count:ranges.count,measurements:originalOrder ? [:] : measurements,
                                 now:stamp,cursor:originalOrder ? 0 : exploreCursor)
        guard plan.routes.count == ranges.count else { return false }
        let window = Window(id:id,urls:eligible,primary:primary,entity:entity,ranges:ranges,request:request,
                            session:session,now:stamp,current:current,meter:meter,noStore:noStore,outcome:outcome)
        windows[id] = window
        for (i,piece) in window.pieces.enumerated() {
            guard launch(window,piece,url:plan.routes[i]) else { cancel(id); return false }
        }
        if !originalOrder { exploreCursor = plan.next }
        pulse(window)
        return true
    }
    private func launch(_ window:Window,_ piece:Piece,url:URL) -> Bool {
        guard space > 0,piece.completed == nil,!piece.tried.contains(url),
              !window.blocked.contains(url),window.urls.contains(url),
              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970,trackRetry:true) else { return false }
        var request = window.request
        request.url = url
        request.httpShouldHandleCookies = false
        request.timeoutInterval = min(18,max(1,window.deadline-now))
        request.setValue("bytes=\(piece.range.lowerBound)-\(piece.range.upperBound-1)",forHTTPHeaderField:"Range")
        request.setValue(window.entity.ifRange,forHTTPHeaderField:"If-Range")
        let task = window.session.dataTask(with:request)
        task.priority = piece === window.pieces[window.head] ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
        piece.tried.insert(url)
        active[task.taskIdentifier] = Attempt(window,piece,task,url,now)
        task.resume()
        return true
    }
    private func alternate(_ item:Attempt) -> URL? {
        let window = item.window
        guard window.entity.ifRange != nil else { return nil }
        let stamp = now
        return window.urls.filter {
            !window.blocked.contains($0) && !item.piece.tried.contains($0) &&
            (cooling[$0.host?.lowercased() ?? ""] ?? 0) <= stamp &&
            PlaybackCDN.allowed($0,now:Date.now.timeIntervalSince1970,trackRetry:true)
        }.max { speed($0,at:stamp) < speed($1,at:stamp) }
    }
    private func speed(_ url:URL,at stamp:Double) -> Int {
        guard let value = measurements[url.host?.lowercased() ?? ""],value.valid(at:stamp) else { return 0 }
        return value.rate
    }
    private func pulse(_ window:Window) {
        let timer = DispatchWorkItem { [weak self,weak window] in
            guard let self,let window,self.windows[window.id] === window else { return }
            guard window.current() else { self.end(window,.serial(nil)); return }
            guard self.now < window.deadline else { self.end(window,.serial(.timeout)); return }
            self.hedge(window)
            self.pulse(window)
        }
        window.timer = timer
        queue.asyncAfter(deadline:.now()+0.25,execute:timer)
    }
    private func hedge(_ window:Window) {
        guard space > 0,window.head < window.pieces.count else { return }
        let piece = window.pieces[window.head]
        guard !piece.hedged,let attempt = active.values.first(where:{ $0.piece === piece }),
              let url = alternate(attempt) else { return }
        let elapsed = now-attempt.began
        let median = latencies.isEmpty ? 0 : latencies.sorted()[latencies.count/2]
        let stamp = now
        let rates = window.urls.map { speed($0,at:stamp) }.filter { $0 > 0 }
        let typical = rates.reduce(0,+)/max(1,rates.count)
        if Policy.hedge(elapsed:elapsed,idle:now-attempt.last,received:attempt.data.count,
                        length:piece.range.count,buffer:buffer,typical:typical,
                        alternative:speed(url,at:stamp),firstByte:median),
           launch(window,piece,url:url) {
            piece.hedged = true
            hedges += 1
        }
    }
    // A redirect, malformed range, or changed representation on a *mirror*
    // retires only that URL. A change on the primary retires the whole asset.
    private func failed(_ attempt:Attempt,avoid:Bool,reason:Policy.Fallback) {
        let window = attempt.window
        retire(attempt)
        if let host = attempt.url.host?.lowercased() { cooling[host] = now+30 }
        if avoid { window.blocked.insert(attempt.url) }
        if active.values.contains(where:{ $0.piece === attempt.piece }) { return }
        if attempt.piece.tried.count < 3,window.current(),now < window.deadline,
           let url = alternate(attempt),launch(window,attempt.piece,url:url) { return }
        end(window,.serial(window.current() ? reason : nil))
    }
    func accept(_ task:URLSessionDataTask,response:URLResponse) -> Bool {
        guard let item = active[task.taskIdentifier],item.task === task else { return false }
        let window = item.window
        guard window.current() else { end(window,.serial(nil)); return false }
        guard let http = response as? HTTPURLResponse,http.url == item.url else {
            failed(item,avoid:true,reason:.redirect); return false
        }
        let status = http.statusCode
        if [401,403,412,429,451].contains(status) {
            end(window,.refused(status,item.url))
            return false
        }
        let range = item.piece.range
        guard status == 206,let span = PlaybackBandwidthPolicy.segment(
            http.value(forHTTPHeaderField:"Content-Range"),offset:range.lowerBound,last:range.upperBound-1,
            declared:http.value(forHTTPHeaderField:"Content-Length"),expected:http.expectedContentLength,
            encoding:http.value(forHTTPHeaderField:"Content-Encoding")) else {
            if item.url == window.primary && (status == 200 || status == 416) { end(window,.changed) }
            else { failed(item,avoid:true,reason:(300...399).contains(status) ? .redirect : .range) }
            return false
        }
        let entity = Entity(length:span.total,etag:http.value(forHTTPHeaderField:"ETag"),
                            modified:http.value(forHTTPHeaderField:"Last-Modified"))
        guard entity == window.entity,span.last == range.upperBound-1 else {
            if item.url == window.primary { end(window,.changed) }
            else { failed(item,avoid:true,reason:.representation) }
            return false
        }
        if http.value(forHTTPHeaderField:"Cache-Control")?.lowercased().contains("no-store") == true {
            window.noStore()
        }
        item.accepted = true
        return true
    }
    func received(_ data:Data,for task:URLSessionDataTask) {
        guard !data.isEmpty,let item = active[task.taskIdentifier],item.task === task else { return }
        guard item.window.current() else { end(item.window,.serial(nil)); return }
        guard item.accepted,data.count <= item.piece.range.count-item.data.count else {
            failed(item,avoid:true,reason:.range); return
        }
        item.last = now
        if item.data.isEmpty {
            let latency = item.last-item.began
            slowStart = slowStart || latency >= 1.5
            latencies.append(latency)
            if latencies.count > 25 { latencies.removeFirst() }
        }
        item.window.meter(data.count)
        item.data.append(data)
    }
    func completed(_ task:URLSessionTask,error:Error?) {
        guard let item = active[task.taskIdentifier],item.task === task else { return }
        let window = item.window,piece = item.piece
        guard window.current() else { end(window,.serial(nil)); return }
        guard error == nil,item.accepted,item.data.count == piece.range.count else {
            let reason:Policy.Fallback = error == nil ? .short : (error as? URLError)?.code == .timedOut ? .timeout : .network
            failed(item,avoid:false,reason:reason); return
        }
        active[task.taskIdentifier] = nil
        for other in Array(active.values) where other.piece === piece { retire(other) }
        let host = item.url.host?.lowercased() ?? ""
        let stamp = now
        if item.data.count >= 48*1024 {
            let rate = Int(Double(item.data.count)/max(0.001,stamp-item.began))
            let previous = speed(item.url,at:stamp)
            let smoothed = previous > 0 ? (previous*65+rate*35)/100 : rate
            measurements[host] = .init(rate:smoothed,stamp:stamp)
        }
        piece.completed = item.data
        // Playback must see byte order, including when a later piece finishes
        // first. Never publish a partial piece or the slower duplicate.
        while windows[window.id] === window,window.head < window.pieces.count {
            let head = window.pieces[window.head]
            guard let data = head.completed else { break }
            head.completed = nil
            window.head += 1
            window.deadline = now+25
            let result = Outcome.piece(head.range.lowerBound,data,last:window.head == window.pieces.count)
            if window.head == window.pieces.count { end(window,result); break }
            window.outcome(result)
        }
    }
}
