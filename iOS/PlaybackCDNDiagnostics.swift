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
    private var reported = 0
    private let report:@Sendable (Int,TimeInterval) -> Void
    init(_ reply:CheckedContinuation<Policy.Result,Never>,report:@escaping @Sendable (Int,TimeInterval) -> Void) {
        self.reply = reply
        self.report = report
    }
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
        if received > 0 && (reported == 0 || received-reported >= 2048 || received == Policy.bytes) {
            reported = received
            report(received,ProcessInfo.processInfo.systemUptime-started)
        }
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
    static func read(_ url:URL,report:@escaping @Sendable (Int,TimeInterval) -> Void) async -> Policy.Result {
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
                let reader = CDNRangeReader(reply,report:report)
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
    // The primary player's log is cumulative. Reopening the panel or
    // switching just the audio must not count the same video requests twice.
    private var usageSession:UUID?
    private var usage:[String:Int] = [:]
    private let seen = NSMapTable<AVPlayerItem,NSNumber>.weakToStrongObjects()
    func record(_ count:Int,host:String,item:AVPlayerItem,scope:UUID) {
        guard count > 0,!host.isEmpty,!UserDefaults.standard.bool(forKey:"privateMode") else { return }
        if usageSession != scope {
            seen.removeAllObjects()
            usage.removeAll()
            usageSession = scope
        }
        let previous = seen.object(forKey:item)?.intValue ?? 0
        guard count > previous else { return }
        if usage.count >= 64,usage[host] == nil,let least = usage.min(by:{ $0.value < $1.value }) {
            usage[least.key] = nil
        }
        let prior = usage[host] ?? 0
        usage[host] = prior + min(Int.max-prior,count-previous)
        seen.setObject(NSNumber(value:count),forKey:item)
    }
    func recommendation(on path:NWPath,scope:UUID,now:TimeInterval) -> Policy.Recommendation? {
        guard path.status == .satisfied,path == network,scope == session,let preferred,
              preferred.current(now:now,automatic:PlaybackCDNPreference.saved().id == "auto",
                                privateMode:UserDefaults.standard.bool(forKey:"privateMode")) else { return nil }
        return preferred
    }
    func rows(_ plan:PlaybackCDN,path:NWPath,now:TimeInterval) -> [Policy.Row] {
        let privateMode = UserDefaults.standard.bool(forKey:"privateMode")
        return plan.probeTargets.map { target in
            let saved = session == target.option.identity.session && path == network ? samples[target.host] : nil
            let fresh = (saved?.remaining(now) ?? 0) > 0
            let requests = !privateMode && usageSession == target.option.identity.session ? usage[target.host] : nil
            return Policy.Row(option:target.option,record:fresh ? saved : nil,requests:requests)
        }
    }
    func measure(_ identity:PlaybackCDN.Identity,path:NWPath,
                 update:@escaping @MainActor @Sendable (Policy.Progress) -> Void,plan:() -> PlaybackCDN?) async {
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
        let started = ProcessInfo.processInfo.systemUptime
        let targets = selected.probeTargets.filter { (samples[$0.host]?.remaining(started) ?? 0) == 0 }
        let total = targets.count
        for (index,target) in targets.enumerated() {
            guard !Task.isCancelled,let current = plan(),current.options.first?.identity == identity else { return }
            guard current.probeTargets.contains(where:{ $0.option == target.option && $0.video == target.video }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let option = target.option
            update(.init(option:option,index:index,total:total,received:0,elapsed:0))
            let result = await CDNRangeReader.read(target.video) { received,elapsed in
                Task { @MainActor in
                    update(.init(option:option,index:index,total:total,received:received,elapsed:elapsed))
                }
            }
            guard !Task.isCancelled,let after = plan(),after.options.first?.identity == identity,
                  after.probeTargets.contains(where:{ $0.option == target.option && $0.video == target.video }) else { return }
            samples = samples.filter { $0.value.remaining(now) > 0 }
            if samples.count >= 64,let oldest = samples.min(by:{ $0.value.at < $1.value.at }) { samples[oldest.key] = nil }
            samples[target.host] = Policy.Record(at:ProcessInfo.processInfo.systemUptime,result:result)
        }
        // A cancelled or superseded scan is not a fresh recommendation.
        guard !Task.isCancelled,let last = plan(),last.options.first?.identity == identity,
              !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        let readings = last.probeTargets.sorted { $0.option.current && !$1.option.current }.compactMap { target -> (host:String,result:Policy.Result,at:TimeInterval)? in
            guard let row = samples[target.host] else { return nil }
            return (target.host,row.result,row.at)
        }
        preferred = Policy.Recommendation.best(readings,now:ProcessInfo.processInfo.systemUptime)
    }
}

struct PlaybackCDNDiagnostics:View {
    private typealias Sample = PlaybackCDNSample
    let engine:Transport
    @Environment(\.scenePhase) private var phase
    @State private var network:NWPath?
    @State private var request:UUID?
    @State private var progress:Sample.Progress?
    @State private var sort:Sample.Sort = .speed
    @State private var interrupted = false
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
                if request != nil { interrupted = true }
                request = nil
                progress = nil
                network = path
            }
        }
    }
    @ViewBuilder private func meter(_ reading:Sample.Progress?) -> some View {
        HStack {
            if let reading {
                Text("正在测速 \(reading.index + 1)/\(reading.total) · \(reading.option.title)")
                    .font(.subheadline.monospacedDigit())
            } else {
                ProgressView()
                Text("正在准备测速")
            }
            Spacer()
            Button("取消") { request = nil; progress = nil }
        }
        if let reading {
            ProgressView(value:reading.fraction).accessibilityLabel("测速总进度")
            HStack {
                Text("\(reading.received) / \(Sample.bytes) 字节")
                Spacer()
                if let speed = reading.kbps { Text("\(speed) kbps") }
                else { Text("等待首字节") }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private func details(_ row:Sample.Row,live:Sample.Progress?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(row.option.title + (row.option.current ? " · 当前" : "")).font(.subheadline)
            if let result = row.record?.result {
                Text(result.description)
            } else if let live,live.option == row.option {
                Text(live.kbps.map { "测速中 · \($0) kbps" } ?? "等待首字节")
            } else {
                Text("未检测")
            }
            if sort == .usage {
                Text(row.requests.map { "主轨请求 \($0) 次" } ?? "暂无主轨请求记录")
            }
        }.font(.caption.monospacedDigit())
    }
    @ViewBuilder private func fastest(_ best:PlaybackCDN.Option,among visible:[Sample.Row]) -> some View {
        if best.current {
            Text("当前线路在已测速节点中最快").font(.caption)
        } else {
            Text("实测最快 · \(best.title)").font(.subheadline)
            if let ratio = Sample.ratio(visible) {
                Text("样本速率为当前线路的 \(String(format:"%.1f",ratio)) 倍").font(.caption)
            }
            Button("切换到最快线路") {
                guard let network,phase == .active,request == nil else { return }
                let latest = engine.cdnMeasurementsForDisplay(path:network,now:ProcessInfo.processInfo.systemUptime)
                guard Sample.fastest(latest) == best else { return }
                engine.chooseCDN(best)
            }.disabled(!engine.canMeasureCDN)
        }
    }
    var body:some View {
        let visible = rows
        let best = Sample.fastest(visible)
        let checking = request != nil
        let live = checking && progress?.option.identity == identity ? progress : nil
        let remaining = visible.compactMap { $0.record?.remaining(now) }.min()
        VStack(alignment:.leading,spacing:10) {
            if checking {
                meter(live)
            } else {
                if let network,network.status != .satisfied {
                    Text("未连接网络，恢复连接后可测速").font(.caption)
                } else if interrupted {
                    Text("网络已切换，本次测速已停止").font(.caption)
                }
                let canCheck = visible.contains { $0.record == nil }
                Button {
                    if canCheck { progress = nil; interrupted = false; request = UUID() }
                } label: {
                    Label("检测视频节点",systemImage:"speedometer")
                }.disabled(!canCheck || !engine.canMeasureCDN)
                if !canCheck,let remaining {
                    Text("最早可在 \(remaining) 秒后重新检测").font(.caption).foregroundStyle(.secondary)
                }
            }
            if visible.count > 1 {
                Picker("结果排序",selection:$sort) {
                    ForEach(Sample.Sort.allCases,id:\.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented)
                if sort == .usage {
                    Text("按本次会话打开播放信息时读到的主轨请求数排序。无记录时按测速排序。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Sample.ranked(visible,by:sort,live:live)) { row in
                details(row,live:live)
            }
            if !checking,let best {
                fastest(best,among:visible)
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
        .onChange(of:identity) { request = nil; progress = nil; interrupted = false }
        .onChange(of:phase) { request = nil; progress = nil }
        .task(id:request) {
            guard let token = request else { return }
            defer { if request == token { request = nil; progress = nil; now = ProcessInfo.processInfo.systemUptime } }
            guard let identity,let network,phase == .active else { return }
            await engine.measureCDN(identity,path:network) { reading in
                guard self.request == token,self.network == network,self.phase == .active,
                      self.identity == reading.option.identity,reading.advances(self.progress) else { return }
                self.progress = reading
                self.now = ProcessInfo.processInfo.systemUptime
            }
        }
        .onDisappear { request = nil; progress = nil }
    }
}
