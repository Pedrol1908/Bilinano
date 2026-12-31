// GPL-3.0 · CdnPlaybackDataSource.StreamingRangeSession / CdnTransferRuntime.
// Owned by PlaybackMediaTransfer's serial queue. The ordinary URLSession
// continues to own TLS, cancellation, the primary read and the network meter.
import Foundation

final class PlaybackParallelReader {
    typealias Policy = PlaybackParallelPolicy
    typealias Entity = PlaybackBandwidthPolicy.Entity
    enum Outcome {
        case piece(Int64,Data,last:Bool,resumed:Bool)
        // Policy changes interrupt a window without reporting a CDN error.
        case serial(Policy.Fallback?)
        case changed
        case refused(Int,URL)
    }
    private final class Piece {
        let range:Range<Int64>
        var completed:Data?
        var prefix = Policy.Prefix()
        var resumed = false
        var tried = Set<URL>()
        var hedged = false
        var rounds:Policy.Rounds
        var exhausted:Policy.Fallback?
        init(_ range:Range<Int64>,now:Double) {
            self.range = range
            rounds = .init(started:now)
        }
    }
    private final class Window {
        let id:ObjectIdentifier
        let urls:[URL]
        let primary:URL
        let entity:Entity
        let pieces:[Piece]
        let enhanced:Bool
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
             request:URLRequest,session:URLSession,now:Double,enhanced:Bool,current:@escaping ()->Bool,
             meter:@escaping (Int)->Void,noStore:@escaping ()->Void,outcome:@escaping (Outcome)->Void) {
            self.id = id; self.urls = urls; self.primary = primary; self.entity = entity
            pieces = ranges.map { Piece($0,now:now) }
            self.enhanced = enhanced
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
        let carried:Int
        var last:Double
        var data:Data
        var received:Int { data.count - carried }
        var accepted = false
        func acceptsCallback(at stamp:Double) -> Bool {
            piece.rounds.acceptsCallback(now:stamp,began:began,last:last,accepted:accepted)
        }
        init(_ window:Window,_ piece:Piece,_ task:URLSessionDataTask,_ url:URL,_ time:Double) {
            self.window = window; self.piece = piece; self.task = task
            self.url = url; began = time; last = time
            data = piece.prefix.data
            carried = piece.prefix.data.count
        }
        func preservePrefix() {
            piece.prefix.offer(data,accepted:accepted,length:piece.range.count,entity:window.entity)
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
    private(set) var startupRaces = 0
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
            exploreCursor = 0; hedges = 0; startupRaces = 0; slowStart = false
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
              request:URLRequest,session:URLSession,originalOrder:Bool,enhanced:Bool,current:@escaping ()->Bool,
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
                            session:session,now:stamp,enhanced:enhanced,current:current,
                            meter:meter,noStore:noStore,outcome:outcome)
        windows[id] = window
        for (i,piece) in window.pieces.enumerated() {
            guard launch(window,piece,url:plan.routes[i]) else { cancel(id); return false }
        }
        // First reserve every scheduled piece. A second head read may only
        // use an extra permit, never the next audio/video piece's slot.
        if let first = window.pieces.first,let main = active.values.first(where:{ $0.piece === first }),
           let other = alternate(main),
           Policy.startupRace(enhanced:enhanced,buffer:buffer,spare:space,primary:main.url,
                              other:other,entity:entity),launch(window,first,url:other) {
            first.hedged = true
            startupRaces += 1
        }
        if !originalOrder { exploreCursor = plan.next }
        pulse(window)
        return true
    }
    private func launch(_ window:Window,_ piece:Piece,url:URL) -> Bool {
        guard space > 0,piece.completed == nil,piece.exhausted == nil,piece.rounds.live(now),!piece.tried.contains(url),
              !window.blocked.contains(url),window.urls.contains(url),
              let remaining = piece.prefix.remaining(piece.range),
              PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970,trackRetry:true) else { return false }
        var request = window.request
        request.url = url
        request.httpShouldHandleCookies = false
        request.timeoutInterval = min(15,max(1,piece.rounds.started+25-now))
        request.setValue("bytes=\(remaining.lowerBound)-\(remaining.upperBound-1)",forHTTPHeaderField:"Range")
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
            self.progress(window)
            guard self.windows[window.id] === window else { return }
            self.hedge(window)
            self.pulse(window)
        }
        window.timer = timer
        queue.asyncAfter(deadline:.now()+0.1,execute:timer)
    }
    private func progress(_ window:Window) {
        let stamp = now
        // A slow trickle can postpone URLSession's inactivity timer. Keep
        // the call timeout independent of delivery of earlier pieces.
        for item in Array(active.values) where item.window === window {
            guard windows[window.id] === window else { return }
            guard active[item.task.taskIdentifier] === item else { continue }
            if !item.acceptsCallback(at:stamp) {
                failed(item,avoid:false,reason:.timeout)
            }
        }
        for piece in window.pieces.dropFirst(window.head) where piece.rounds.resumeAt != nil {
            guard windows[window.id] === window else { return }
            guard piece.exhausted == nil else { continue }
            guard piece.rounds.live(stamp) else { exhaust(window,piece,reason:.timeout); continue }
            guard piece.rounds.take(now:stamp,spare:space) else { continue }
            piece.tried.removeAll()
            piece.hedged = false
            let routes = window.urls.filter { !window.blocked.contains($0) &&
                (cooling[$0.host?.lowercased() ?? ""] ?? 0) <= stamp }
            var launched = false
            for url in routes {
                if launch(window,piece,url:url) { launched = true; break }
            }
            if !launched { exhaust(window,piece,reason:.network) }
        }
    }
    private func exhaust(_ window:Window,_ piece:Piece,reason:Policy.Fallback) {
        // A later failure must not throw away in-order head bytes that can
        // still reach AVFoundation before this gap.
        piece.exhausted = reason
        piece.prefix = .init()
        if window.head < window.pieces.count,piece === window.pieces[window.head] {
            end(window,.serial(reason))
        }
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
        guard buffer < 15,
              Policy.hedge(elapsed:elapsed,idle:now-attempt.last,received:attempt.received,
                           length:piece.range.count-attempt.carried,buffer:buffer,typical:typical,
                           alternative:speed(url,at:stamp),firstByte:median) else { return }
        attempt.preservePrefix()
        if launch(window,piece,url:url) {
            piece.hedged = true
            hedges += 1
        }
    }
    // A redirect, malformed range, or changed representation on a *mirror*
    // retires only that URL. A change on the primary retires the whole asset.
    private func failed(_ attempt:Attempt,avoid:Bool,reason:Policy.Fallback) {
        let window = attempt.window
        if !avoid { attempt.preservePrefix() }
        retire(attempt)
        if avoid,let host = attempt.url.host?.lowercased() { cooling[host] = now+30 }
        if avoid { window.blocked.insert(attempt.url) }
        if active.values.contains(where:{ $0.piece === attempt.piece }) { return }
        guard window.current() else { end(window,.serial(nil)); return }
        let piece = attempt.piece
        guard piece.rounds.live(now),now < window.deadline else {
            exhaust(window,piece,reason:.timeout); return
        }
        if let url = alternate(attempt),launch(window,piece,url:url) { return }
        if !avoid,piece.rounds.schedule(enhanced:window.enhanced,now:now) { return }
        if !avoid,let host = attempt.url.host?.lowercased() { cooling[host] = now+30 }
        exhaust(window,piece,reason:reason)
    }
    // A URLSession callback can beat the next 100 ms timer pulse. Check
    // before interpreting a refusal, changing the entity, or extending a
    // verified prefix. A live competing attempt keeps its existing slot.
    private func incoming(_ task:URLSessionTask,at stamp:Double) -> Attempt? {
        guard let item = active[task.taskIdentifier],item.task === task else { return nil }
        let window = item.window
        guard windows[window.id] === window else { retire(item); return nil }
        guard window.current() else { end(window,.serial(nil)); return nil }
        guard stamp < window.deadline else { end(window,.serial(.timeout)); return nil }
        guard item.acceptsCallback(at:stamp) else {
            failed(item,avoid:false,reason:.timeout)
            return nil
        }
        return item
    }
    func accept(_ task:URLSessionDataTask,response:URLResponse) -> Bool {
        let stamp = now
        guard let item = incoming(task,at:stamp) else { return false }
        let window = item.window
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
            http.value(forHTTPHeaderField:"Content-Range"),offset:range.lowerBound+Int64(item.carried),last:range.upperBound-1,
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
        item.last = stamp
        return true
    }
    func received(_ data:Data,for task:URLSessionDataTask) {
        let stamp = now
        guard !data.isEmpty,let item = incoming(task,at:stamp) else { return }
        guard item.accepted,data.count <= item.piece.range.count-item.data.count else {
            failed(item,avoid:true,reason:.range); return
        }
        item.last = stamp
        if item.received == 0 {
            let latency = item.last-item.began
            slowStart = slowStart || latency >= 1.5
            latencies.append(latency)
            if latencies.count > 25 { latencies.removeFirst() }
        }
        item.window.meter(data.count)
        item.data.append(data)
    }
    func completed(_ task:URLSessionTask,error:Error?) {
        let stamp = now
        guard let item = incoming(task,at:stamp) else { return }
        let window = item.window,piece = item.piece
        guard error == nil,item.accepted,item.data.count == piece.range.count else {
            let reason:Policy.Fallback = error == nil ? .short : (error as? URLError)?.code == .timedOut ? .timeout : .network
            let retryable = error == nil || (error as? URLError).map { Policy.transient($0.code) } == true
            failed(item,avoid:!retryable,reason:reason); return
        }
        active[task.taskIdentifier] = nil
        for other in Array(active.values) where other.piece === piece { retire(other) }
        let host = item.url.host?.lowercased() ?? ""
        if item.received >= 48*1024 {
            let rate = Int(Double(item.received)/max(0.001,stamp-item.began))
            let previous = speed(item.url,at:stamp)
            let smoothed = previous > 0 ? (previous*65+rate*35)/100 : rate
            measurements[host] = .init(rate:smoothed,stamp:stamp)
        }
        piece.completed = item.data
        piece.resumed = item.carried > 0
        piece.prefix = .init()
        // Playback must see byte order, including when a later piece finishes
        // first. Never publish a partial piece or the slower duplicate.
        while windows[window.id] === window,window.head < window.pieces.count {
            let head = window.pieces[window.head]
            if let reason = head.exhausted { end(window,.serial(reason)); return }
            guard let data = head.completed else { break }
            head.completed = nil
            window.head += 1
            window.deadline = now+25
            let result = Outcome.piece(head.range.lowerBound,data,last:window.head == window.pieces.count,
                                       resumed:head.resumed)
            if window.head == window.pieces.count { end(window,result); break }
            window.outcome(result)
        }
    }
}
