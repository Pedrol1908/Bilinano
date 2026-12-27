// GPL-3.0 · BiliPai LocalProxyServer and LocalDashManifestBuilder.
// One listener per confirmed cast. It has no general URL or filesystem endpoint.
import Foundation
import Network

final class PlayerCastRelay:@unchecked Sendable {
    let policy:PlayerCastRelayPolicy
    var mediaURL:URL { policy.mediaURL }
    var contentType:String { policy.contentType }
    private let server:CastRelayServer
    private let device:PlayerDLNADevice

    private init(_ server:CastRelayServer,device:PlayerDLNADevice,policy:PlayerCastRelayPolicy) {
        self.server = server
        self.device = device
        self.policy = policy
    }

    static func open(source:PlayerCastRelayPolicy.Source,for device:PlayerDLNADevice) async throws -> PlayerCastRelay {
        try Task.checkCancellation()
        guard let receiver = device.location.host,
              PlayerDLNAProtocol.isLocal(device.location),
              PlayerDLNAProtocol.isLocal(device.controlURL,matching:receiver),
              let destination = PlayerDLNALink.parse(receiver),
              let link = PlayerDLNALink.interfaces().first(where:{ $0.contains(destination) })
        else { throw Failure("电视和本机需要连接同一局域网。") }
        let sources:[URL]
        switch source {
        case .single(let url): sources = [url]
        case .dash(let pair): sources = [pair.video.url,pair.audio.url]
        }
        let allowed = Set(sources)
        guard !allowed.isEmpty,allowed.allSatisfy(PlayerDLNAProtocol.validMedia) else { throw Failure("当前视频没有可中转的音视频线路。") }
        let server = CastRelayServer(link:link,receiver:receiver,allowed:allowed)
        do {
            let policy = try await server.start(source)
            try Task.checkCancellation()
            return PlayerCastRelay(server,device:device,policy:policy)
        } catch {
            server.stop()
            throw error
        }
    }

    func allows(_ url:URL,for device:PlayerDLNADevice) -> Bool {
        self.device == device && url.absoluteString == mediaURL.absoluteString && server.running
    }
    func observeLoss(_ callback:@escaping @MainActor @Sendable () -> Void) -> Bool {
        server.observeLoss {
            Task { @MainActor in callback() }
        }
    }
    func stop() { server.stop() }
    deinit { server.stop() }
}

// Mutable state for the listener and every accepted peer is confined to this
// dispatch queue. Cancellation revokes access before the caller returns.
private final class CastRelayServer:@unchecked Sendable {
    private let queue = DispatchQueue(label:"BiliPai.cast.relay",qos:.userInitiated)
    private let key = DispatchSpecificKey<Bool>()
    private let monitor = NWPathMonitor()
    private let link:PlayerDLNALink
    private let local:String
    private let receiver:String
    private var allowed:Set<URL>
    private var waiting:CheckedContinuation<PlayerCastRelayPolicy,Error>?
    private var source:PlayerCastRelayPolicy.Source?
    private var listener:NWListener?
    private var policy:PlayerCastRelayPolicy?
    private var clients:[UUID:CastRelayPeer] = [:]
    private var closed = false
    private var lost:(@Sendable () -> Void)?

    init(link:PlayerDLNALink,receiver:String,allowed:Set<URL>) {
        self.link = link
        self.local = PlayerDLNALink.text(link.address)
        self.receiver = receiver
        self.allowed = allowed
        queue.setSpecific(key:key,value:true)
    }
    private func serialized<T>(_ body:() -> T) -> T {
        if DispatchQueue.getSpecific(key:key) == true { return body() }
        return queue.sync(execute:body)
    }
    var running:Bool {
        serialized { !closed && policy != nil && sameLink() }
    }
    func observeLoss(_ callback:@escaping @Sendable () -> Void) -> Bool {
        serialized {
            guard !closed,policy != nil,sameLink() else { return false }
            lost = callback
            return true
        }
    }
    private func sameLink() -> Bool {
        PlayerDLNALink.interfaces().contains {
            $0.index == link.index && $0.address == link.address && $0.mask == link.mask
        }
    }
    func start(_ source:PlayerCastRelayPolicy.Source) async throws -> PlayerCastRelayPolicy {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    guard !closed else { continuation.resume(throwing:CancellationError()); return }
                    self.waiting = continuation
                    self.source = source
                    monitor.pathUpdateHandler = { [weak self] path in self?.update(path) }
                    monitor.start(queue:queue)
                    queue.asyncAfter(deadline:.now()+8) { [weak self] in
                        guard let self,self.waiting != nil else { return }
                        self.close(Failure("启动电视中转超时，请检查本地网络权限。"))
                    }
                }
            }
        } onCancel: { self.stop() }
    }
    private func update(_ path:NWPath) {
        guard !closed else { return }
        guard path.status != .unsatisfied,sameLink(),let address = IPv4Address(local),
              let interface = path.availableInterfaces.first(where:{
                  Int($0.index) == Int(link.index) && ($0.type == .wifi || $0.type == .wiredEthernet)
              }) else {
            close(Failure("局域网连接已变化，请重新选择电视。"))
            return
        }
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        parameters.requiredInterface = interface
        parameters.requiredLocalEndpoint = .hostPort(host:.ipv4(address),port:.any)
        do {
            let service = try NWListener(using:parameters)
            listener = service
            service.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
            service.stateUpdateHandler = { [weak self] state in
                guard let self,!self.closed else { return }
                switch state {
                case .ready: self.ready()
                case .failed,.cancelled:
                    self.close(Failure("无法开启局域网中转，请检查本地网络权限。"))
                case .waiting:
                    if self.policy != nil { self.close(Failure("局域网中转连接已中断。")) }
                default: break
                }
            }
            service.start(queue:queue)
        } catch { close(Failure("无法在当前网络启动电视中转。")) }
    }
    private func ready() {
        guard let waiting else { return }
        guard let port = listener?.port,port.rawValue > 0,let source,sameLink(),
              let policy = PlayerCastRelayPolicy(local:local,receiver:receiver,port:port.rawValue,source:source)
        else { close(Failure("无法生成电视播放清单。")); return }
        self.policy = policy
        self.source = nil
        self.waiting = nil
        waiting.resume(returning:policy)
    }
    private func accept(_ connection:NWConnection) {
        guard !closed,let policy,clients.count < 8,
              CastRelayPeer.matches(connection.endpoint,address:receiver),
              sameLink() else { connection.cancel(); return }
        let id = UUID()
        let client = CastRelayPeer(connection,queue:queue,local:local,policy:policy,allowed:allowed,
            valid:{ [weak self] in self?.running == true },
            release:{ [weak self] in self?.clients.removeValue(forKey:id) })
        clients[id] = client
        client.start()
    }
    func stop() { serialized { close(CancellationError()) } }
    private func close(_ error:Error) {
        guard !closed else { return }
        closed = true
        monitor.pathUpdateHandler = nil
        monitor.cancel()
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        policy = nil
        source = nil
        allowed.removeAll()
        let peers = Array(clients.values)
        clients.removeAll()
        for peer in peers { peer.close() }
        waiting?.resume(throwing:error)
        waiting = nil
        let signal = lost
        lost = nil
        // Never synchronously enter the controller from this queue. Its
        // disconnect path can be waiting for all peer requests to close.
        if !(error is CancellationError) { signal?() }
    }
}

// A receiver gets exactly one request per TCP connection. Never relay its
// request target, cookies, authorization, host, or other arbitrary headers.
// URLSession's serial delegate queue uses the listener's queue as its target.
private final class CastRelayPeer:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    private let connection:NWConnection
    private let queue:DispatchQueue
    private let local:String
    private let policy:PlayerCastRelayPolicy
    private let allowed:Set<URL>
    private let valid:() -> Bool
    private let release:() -> Void
    private var timer:DispatchSourceTimer?
    private var session:URLSession?
    private var task:URLSessionDataTask?
    private var route:PlayerCastRelayPolicy.Request?
    private var pending = [Data]()
    private var pendingBytes = 0
    private var paused = false
    private var sending = false
    private var headers = Data()
    private var responded = false
    private var ending = false
    private var closed = false
    private var remaining:Int64?
    private var chunked = false
    private static let terminator = Data("\r\n\r\n".utf8)
    private static let limit = 16_384
    private static let maxPending = 4 * 1024 * 1024

    init(_ connection:NWConnection,queue:DispatchQueue,local:String,policy:PlayerCastRelayPolicy,
         allowed:Set<URL>,valid:@escaping () -> Bool,release:@escaping () -> Void) {
        self.connection = connection
        self.queue = queue
        self.local = local
        self.policy = policy
        self.allowed = allowed
        self.valid = valid
        self.release = release
        super.init()
    }
    static func matches(_ endpoint:NWEndpoint?,address:String) -> Bool {
        guard let endpoint,case .hostPort(host:.ipv4(let ip),port:_) = endpoint,
              let expected = IPv4Address(address) else { return false }
        return ip.rawValue == expected.rawValue
    }
    private func permitted(_ path:NWPath?) -> Bool {
        guard let path else { return false }
        return Self.matches(path.localEndpoint,address:local) &&
            Self.matches(path.remoteEndpoint,address:policy.receiver) && valid()
    }
    func start() {
        let timeout = DispatchSource.makeTimerSource(queue:queue)
        timer = timeout
        timeout.setEventHandler { [weak self] in self?.close() }
        timeout.schedule(deadline:.now()+10)
        timeout.resume()
        connection.stateUpdateHandler = { [weak self] state in
            guard let self,!self.closed else { return }
            switch state {
            case .ready:
                guard self.permitted(self.connection.currentPath) else { self.close(); return }
                self.receive()
            case .failed,.cancelled,.waiting:self.close()
            default:break
            }
        }
        connection.pathUpdateHandler = { [weak self] path in
            guard let self,!self.closed,case .ready = self.connection.state else { return }
            if !self.permitted(path) { self.close() }
        }
        connection.start(queue:queue)
    }
    private func receive() {
        guard headers.count < Self.limit else { reply(PlayerCastRelayPolicy.error(400)); return }
        connection.receive(minimumIncompleteLength:1,maximumLength:Self.limit-headers.count) { [weak self] data,_,done,error in
            guard let self,!self.closed else { return }
            guard error == nil,let data,!data.isEmpty else { self.close(); return }
            self.headers.append(data)
            guard let end = self.headers.range(of:Self.terminator) else {
                if done { self.close() } else { self.receive() }
                return
            }
            guard end.upperBound == self.headers.endIndex,self.permitted(self.connection.currentPath) else {
                self.close()
                return
            }
            self.timer?.schedule(deadline:.now()+35)
            switch self.policy.resolve(self.headers,peer:self.policy.receiver) {
            case .local(let data): self.reply(data)
            case .upstream(let request,let route): self.fetch(request,route:route)
            }
            self.headers.removeAll()
        }
    }

    private func fetch(_ request:URLRequest,route:PlayerCastRelayPolicy.Request) {
        guard !closed,let url = request.url,allowed.contains(url),PlayerDLNAProtocol.validMedia(url),
              let method = request.httpMethod,method == "GET" || method == "HEAD" else {
            reply(PlayerCastRelayPolicy.error(403))
            return
        }
        var remote = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        remote.httpMethod = method
        remote.httpShouldHandleCookies = false
        remote.allowsCellularAccess = false
        for name in ["User-Agent","Referer","Accept","Range"] {
            remote.setValue(request.value(forHTTPHeaderField:name),forHTTPHeaderField:name)
        }
        remote.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.allowsCellularAccess = false
        config.waitsForConnectivity = false
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 30
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration:config,delegate:self,delegateQueue:delegateQueue)
        let task = session.dataTask(with:remote)
        self.route = route
        self.session = session
        self.task = task
        task.resume()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping (URLSession.AuthChallengeDisposition,URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge,nil)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition) -> Void) {
        guard !closed,!responded,dataTask === task else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse,let route,let url = http.url,
              url == dataTask.originalRequest?.url,allowed.contains(url),valid(),
              (http.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased() == "identity",
              !(300...399).contains(http.statusCode),
              let result = policy.response(http,for:route) else {
            completionHandler(.cancel)
            reply(PlayerCastRelayPolicy.error(502))
            return
        }
        if !result.body {
            completionHandler(.cancel)
            reply(result.head)
            return
        }
        responded = true
        remaining = result.length
        chunked = result.chunked
        enqueue(result.head)
        completionHandler(.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard !closed,!ending,responded,dataTask === task,!data.isEmpty else { return }
        if let left = remaining {
            guard Int64(data.count) <= left else { close(); return }
            remaining = left-Int64(data.count)
        }
        guard data.count <= Self.maxPending-pendingBytes else { close(); return }
        if chunked {
            var next = Data((String(data.count,radix:16)+"\r\n").utf8)
            next.append(data)
            next.append(contentsOf:[13,10])
            enqueue(next)
        } else { enqueue(data) }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard !closed,!ending,self.task === task else { return }
        self.task = nil
        session.finishTasksAndInvalidate()
        self.session = nil
        guard responded else { reply(PlayerCastRelayPolicy.error(502)); return }
        // Do not terminate a truncated transfer with a successful chunk marker.
        guard error == nil,(remaining ?? 0) == 0 else { close(); return }
        if chunked { enqueue(Data("0\r\n\r\n".utf8)) }
        ending = true
        drain()
    }

    private func reply(_ data:Data) {
        guard !closed,!responded else { return }
        responded = true
        ending = true
        enqueue(data)
    }
    private func enqueue(_ data:Data) {
        guard !closed else { return }
        guard data.count <= Self.maxPending-pendingBytes else { close(); return }
        pending.append(data)
        pendingBytes += data.count
        // At most one NWConnection.send is in flight. Use separate high
        // and low water marks so a slow receiver throttles the CDN read.
        if !paused,pendingBytes >= 256*1024,let task {
            paused = true
            task.suspend()
        }
        drain()
    }
    private func drain() {
        guard !closed,!sending else { return }
        guard !pending.isEmpty else {
            if ending {
                sending = true
                connection.send(content:nil,contentContext:.finalMessage,isComplete:true,
                                completion:.contentProcessed { [weak self] _ in self?.close() })
            }
            return
        }
        let data = pending.removeFirst()
        let count = data.count
        sending = true
        connection.send(content:data,completion:.contentProcessed { [weak self] error in
            guard let self,!self.closed else { return }
            guard error == nil else { self.close(); return }
            self.timer?.schedule(deadline:.now()+35)
            self.sending = false
            self.pendingBytes -= count
            if self.paused,self.pendingBytes <= 64*1024 {
                self.paused = false
                self.task?.resume()
            }
            self.drain()
        })
    }
    func close() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        timer = nil
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        connection.stateUpdateHandler = nil
        connection.pathUpdateHandler = nil
        connection.cancel()
        route = nil
        remaining = nil
        headers.removeAll()
        pending.removeAll()
        pendingBytes = 0
        release()
    }
}
