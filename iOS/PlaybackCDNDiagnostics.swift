// GPL-3.0 · PlaybackCdnDiagnostics, CdnRangeRequest and CdnTransferPanel.
import SwiftUI
import Network
import AVFoundation

// A fresh ephemeral session owns one bounded request and a serial delegate
// queue. Only the queue touches mutable fields, and cancellation only asks
// URLSession to invalidate itself. didComplete is the sole continuation owner.
private final class CDNRangeReader:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    typealias Policy = PlaybackCDNSample
    private let reply:CheckedContinuation<Policy.Result,Never>
    private let started = ProcessInfo.processInfo.systemUptime
    private var status:Int?
    private var http:Policy.HTTP?
    private var valid = false
    private var first:TimeInterval?
    private var received = 0
    init(_ reply:CheckedContinuation<Policy.Result,Never>) { self.reply = reply }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition) -> Void) {
        guard let message = response as? HTTPURLResponse,message.url == dataTask.originalRequest?.url else {
            completionHandler(.cancel)
            return
        }
        status = message.statusCode
        valid = Policy.valid(status:message.statusCode,range:message.value(forHTTPHeaderField:"Content-Range"),
                             encoding:message.value(forHTTPHeaderField:"Content-Encoding"),length:message.expectedContentLength)
        completionHandler(valid ? .allow : .cancel)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard valid,data.count <= Policy.bytes-received else {
            valid = false
            dataTask.cancel()
            return
        }
        if first == nil,!data.isEmpty { first = ProcessInfo.processInfo.systemUptime-started }
        received += data.count
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didFinishCollecting metrics:URLSessionTaskMetrics) {
        // A probe and AVPlayer may negotiate different protocols. Never promote
        // this observation to a playback HTTP/3 notice.
        if let event = metrics.transactionMetrics.last,event.resourceFetchType == .networkLoad {
            http = Policy.HTTP.observed(event.networkProtocolName)
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        let result = Policy.finish(status:status,http:http,received:received,first:first,
            elapsed:ProcessInfo.processInfo.systemUptime-started,complete:valid && error == nil)
        session.finishTasksAndInvalidate()
        reply.resume(returning:result)
    }
    private final class Cancellation:@unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var task:URLSessionDataTask?
        func start(_ next:URLSessionDataTask) {
            lock.lock()
            task = next
            let stop = cancelled
            lock.unlock()
            if stop { next.cancel() } else { next.resume() }
        }
        func stop() {
            lock.lock()
            cancelled = true
            let active = task
            lock.unlock()
            active?.cancel()
        }
    }
    static func read(_ url:URL) async -> Policy.Result {
        guard !Task.isCancelled,PlaybackCDN.allowed(url,now:Date.now.timeIntervalSince1970) else { return .init() }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("bytes=0-\(Policy.bytes-1)",forHTTPHeaderField:"Range")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue(Service.ua,forHTTPHeaderField:"User-Agent")
        request.setValue(Service.site,forHTTPHeaderField:"Referer")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 7
        let cancellation = Cancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                let reader = CDNRangeReader(reply)
                let session = URLSession(configuration:config,delegate:reader,delegateQueue:nil)
                cancellation.start(session.dataTask(with:request))
            }
        } onCancel: { cancellation.stop() }
    }
}

@MainActor final class PlaybackCDNMeasurements {
    typealias Policy = PlaybackCDNSample
    private var network:NWPath?
    private var session:UUID?
    private var samples:[String:Policy.Record] = [:]
    private var running = false
    private var preferred:Policy.Recommendation?
    func recommendation(on path:NWPath,scope:UUID,now:TimeInterval) -> Policy.Recommendation? {
        guard path.status == .satisfied,path == network,scope == session,let preferred,
              preferred.current(now:now,automatic:PlaybackCDNPreference.saved().id == "auto",
                                privateMode:UserDefaults.standard.bool(forKey:"privateMode")) else { return nil }
        return preferred
    }
    func rows(_ plan:PlaybackCDN,path:NWPath,now:TimeInterval) -> [Policy.Row] {
        plan.probeTargets.map { target in
            let saved = session == target.option.identity.session && path == network ? samples[target.host] : nil
            let fresh = (saved?.remaining(now) ?? 0) > 0
            return Policy.Row(option:target.option,record:fresh ? saved : nil)
        }
    }
    func measure(_ identity:PlaybackCDN.Identity,path:NWPath,plan:() -> PlaybackCDN?) async {
        guard !running,path.status == .satisfied,let selected = plan(),
              selected.options.first?.identity == identity else { return }
        running = true
        defer { running = false }
        if network != path || session != identity.session {
            network = path
            session = identity.session
            preferred = nil
            samples.removeAll()
        }
        for target in selected.probeTargets {
            guard !Task.isCancelled,let current = plan(),current.options.first?.identity == identity else { return }
            guard current.probeTargets.contains(where:{ $0.option == target.option && $0.video == target.video }) else { continue }
            let now = ProcessInfo.processInfo.systemUptime
            if let record = samples[target.host],record.remaining(now) > 0 { continue }
            let result = await CDNRangeReader.read(target.video)
            guard !Task.isCancelled,let after = plan(),after.options.first?.identity == identity,
                  after.probeTargets.contains(where:{ $0.option == target.option && $0.video == target.video }) else { return }
            samples = samples.filter { $0.value.remaining(now) > 0 }
            if samples.count >= 64,let oldest = samples.min(by:{ $0.value.at < $1.value.at }) { samples[oldest.key] = nil }
            samples[target.host] = Policy.Record(at:ProcessInfo.processInfo.systemUptime,result:result)
        }
        // A cancelled or superseded scan is not a fresh recommendation.
        guard !Task.isCancelled,let last = plan(),last.options.first?.identity == identity,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        let readings = last.probeTargets.compactMap { target -> (host:String,result:Policy.Result,at:TimeInterval)? in
            guard let row = samples[target.host] else { return nil }
            return (target.host,row.result,row.at)
        }
        preferred = Policy.Recommendation.best(readings,now:ProcessInfo.processInfo.systemUptime)
    }
}

struct PlaybackCDNDiagnostics:View {
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @State private var network:NWPath?
    @State private var request:UUID?
    @State private var now = ProcessInfo.processInfo.systemUptime
    private var identity:PlaybackCDN.Identity? { engine.cdnOptions.first?.identity }
    private var rows:[PlaybackCDNSample.Row] {
        guard let network,network.status == .satisfied,phase == .active else { return [] }
        return engine.cdnMeasurementsForDisplay(path:network,now:now)
    }
    private func observePath() async {
        let monitor = NWPathMonitor()
        let changes = AsyncStream<NWPath>.makeStream(bufferingPolicy:.bufferingNewest(1))
        monitor.pathUpdateHandler = { path in changes.continuation.yield(path) }
        monitor.start(queue:DispatchQueue(label:"BiliPai.CDN.panel"))
        defer {
            monitor.cancel()
            changes.continuation.finish()
        }
        for await path in changes.stream {
            guard !Task.isCancelled else { return }
            if network != path {
                request = nil
                network = path
            }
        }
    }
    var body:some View {
        let visible = rows
        let best = PlaybackCDNSample.fastest(visible)
        let checking = request != nil
        let remaining = visible.compactMap { $0.record?.remaining(now) }.min()
        VStack(alignment:.leading,spacing:10) {
            if checking {
                HStack {
                    ProgressView()
                    Text("正在逐条测速")
                    Spacer()
                    Button("取消") { request = nil }
                }
            } else {
                let canCheck = visible.contains { $0.record == nil }
                Button {
                    if canCheck { request = UUID() }
                } label: {
                    Label("检测视频节点",systemImage:"speedometer")
                }.disabled(!canCheck || !engine.canMeasureCDN)
                if !canCheck,let remaining {
                    Text("最早可在 \(remaining) 秒后重新检测").font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(visible) { row in
                VStack(alignment:.leading,spacing:3) {
                    Text(row.option.title + (row.option.current ? " · 当前" : "")).font(.subheadline)
                    Text(row.record?.result.description ?? "未检测").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if !checking,let best {
                if best.current {
                    Text("当前线路在已测速节点中最快").font(.caption)
                } else {
                    Button("切换到实测速率最高的线路") {
                        guard let network,phase == .active else { return }
                        let latest = engine.cdnMeasurementsForDisplay(path:network,now:ProcessInfo.processInfo.systemUptime)
                        guard PlaybackCDNSample.fastest(latest) == best else { return }
                        engine.chooseCDN(best)
                    }.disabled(!engine.canMeasureCDN)
                }
            }
            Text("手动检测最多 3 个视频节点，每个请求 32 KiB。检测结果保留 10 分钟。自动优选在同一网络与账号会话内最多参考 30 分钟，只调整新视频已提供的线路。测速结果不代表实际播放速度。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .task { await observePath() }
        .task {
            while !Task.isCancelled {
                now = ProcessInfo.processInfo.systemUptime
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
        .onChange(of:identity) { request = nil }
        .onChange(of:phase) { request = nil }
        .task(id:request) {
            guard let token = request else { return }
            defer { if request == token { request = nil; now = ProcessInfo.processInfo.systemUptime } }
            guard let identity,let network,phase == .active else { return }
            await engine.measureCDN(identity,path:network)
        }
        .onDisappear { request = nil }
    }
}
