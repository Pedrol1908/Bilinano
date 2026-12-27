// GPL-3.0 · NearbySession and NearbyHandoffRuntime.
import Foundation
import Network
import Observation
import Security
import Synchronization
import UIKit

// The TLS callback runs off the main actor. Peers still need a confirmed
// pairing before they can exchange any playback information.
private final class NearbyAdmission:Sendable {
    let state = Mutex<(Set<String>,Bool)>(([],false))
    func accepts(_ pin:String) -> Bool { state.withLock { $0.0.contains(pin) || $0.1 } }
}

@MainActor @Observable final class NearbySession {
    typealias Peer = NearbyPolicy.Peer
    typealias Video = NearbyPolicy.Video
    typealias Message = NearbyPolicy.Message
    private typealias Issue = NearbyPolicy.Issue
    static let shared = NearbySession()
    private static let enabledKey = "deviceHandoffEnabled.v3"
    private static let autoKey = "deviceHandoffAutoAccept.v3"
    private static let nameKey = "deviceHandoffName.v3"
    private(set) var enabled = UserDefaults.standard.bool(forKey:NearbySession.enabledKey)
    private(set) var autoAccept = UserDefaults.standard.bool(forKey:NearbySession.autoKey)
    private(set) var name = UserDefaults.standard.string(forKey:NearbySession.nameKey) ??
        (UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")
    private(set) var status = ""
    private(set) var code:String?
    private(set) var peers:[Peer] = []
    private(set) var found:[Peer] = []
    private(set) var online = Set<String>()
    private(set) var remote = [String:Video]()
    private(set) var receiving = false
    private(set) var current:Video?
    private(set) var panel = false
    private(set) var working:UUID?
    var busy:Bool { working != nil || decision != nil || receiving || transfer != nil }
    struct Decision:Identifiable {
        let id = UUID()
        let peer:Peer
        let verification:String?
        let video:Video?
    }
    private(set) var decision:Decision?
    struct Choice {
        var accepted = false,listen = false,sync = false
    }
    @ObservationIgnored private var choice:Choice?
    @ObservationIgnored private weak var library:Library?
    @ObservationIgnored private var activeScope:HistoryScope?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var listener:NWListener?
    @ObservationIgnored private var identity:NearbyIdentity?
    @ObservationIgnored private var own:Peer?
    @ObservationIgnored private var discovery = NearbyDiscovery()
    @ObservationIgnored private var admission = NearbyAdmission()
    @ObservationIgnored private var links = [UUID:NearbyLink]()
    @ObservationIgnored private var heartbeat:Task<Void,Never>?
    @ObservationIgnored private var worker:Task<Void,Never>?
    @ObservationIgnored private var expiry:Task<Void,Never>?
    @ObservationIgnored private var workingPin:String?
    @ObservationIgnored private var network:NWPathMonitor?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var codeDeadline:TimeInterval = 0
    @ObservationIgnored private var reconnect = [String:TimeInterval]()
    @ObservationIgnored private var sendingPresence = Set<UUID>()
    @ObservationIgnored private var announced = [UUID:Video]()
    private var transfer:Transfer?
    @ObservationIgnored private var incomingID:UUID?
    @ObservationIgnored private var decisionOwner:UUID?
    @ObservationIgnored private var pendingPins = Set<String>()
    private struct Transfer {
        let id:String
        let link:UUID
        let source:NearbyPlayback
        let pull:Bool
        let start:TimeInterval
        var sampled = false
    }
    private var now:TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var allowed:Bool {
        guard foreground,enabled,let library,library.ready,library.historyScope == activeScope,
              !library.privacy.locked,!library.showLogin,!UserDefaults.standard.bool(forKey:"privateMode") else { return false }
        return true
    }
    private var form:String { UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone" }
    private var record:[CFString:Any] {
        [kSecClass:kSecClassGenericPassword,kSecAttrService:"BiliPai.Nearby.Peers.v3",
         kSecAttrAccount:identity?.pin ?? "-",kSecAttrSynchronizable:false]
    }
    private func restore() throws {
        var query = record
        query[kSecReturnData] = true
        var data:CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary,&data)
        if result == errSecItemNotFound { peers = []; return }
        guard result == errSecSuccess,let bytes = data as? Data else { throw Issue.unavailable }
        let saved = try JSONDecoder().decode([Peer].self,from:bytes)
        guard saved.allSatisfy({ $0.valid && $0.pin != identity?.pin }) else { throw Issue.invalid }
        peers = saved
    }
    private func save(_ list:[Peer]) throws {
        guard identity != nil,list.count <= 64,list.allSatisfy(\.valid) else { throw Issue.invalid }
        let attrs:[CFString:Any] = [kSecValueData:try JSONEncoder().encode(list),
                                  kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(record as CFDictionary,attrs as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(record.merging(attrs) { _,new in new } as CFDictionary,nil)
        }
        guard result == errSecSuccess else { throw Issue.unavailable }
        peers = list
        updateAdmission()
    }
    private func updateAdmission() {
        let pins = Set(peers.map(\.pin)),enroll = panel || (code != nil && now < codeDeadline)
        admission.state.withLock { $0 = (pins,enroll) }
    }
    func attach(_ app:Library,visible:Bool) {
        if activeScope != app.historyScope || library !== app {
            if let scope = activeScope,scope != app.historyScope { setAutoAccept(false) }
            stop()
        }
        library = app
        activeScope = app.historyScope
        foreground = visible
        refresh()
    }
    func setEnabled(_ flag:Bool) {
        UserDefaults.standard.set(flag,forKey:Self.enabledKey)
        enabled = flag
        if !flag { setAutoAccept(false) }
        refresh()
    }
    func setAutoAccept(_ flag:Bool) {
        autoAccept = enabled && flag
        UserDefaults.standard.set(autoAccept,forKey:Self.autoKey)
    }
    func rename(_ raw:String) {
        let clean = NearbyPolicy.clean(raw,24)
        guard !clean.isEmpty,!busy else { return }
        name = clean
        UserDefaults.standard.set(clean,forKey:Self.nameKey)
        revokeCode()
        guard var peer = own else { return }
        peer.name = name
        own = peer
        listener?.service = NearbyDiscovery.service(peer)
        for link in Array(links.values) where trusted(link) {
            Task { [weak self] in
                guard let self,self.trusted(link) else { return }
                _ = try? await link.request(self.message("hello"))
            }
        }
    }
    func showPanel(_ visible:Bool) {
        panel = visible
        if visible {
            refresh()
            if allowed,let library { current = NearbyPlayback.presence(library:library) }
        }
        else {
            revokeCode()
            if decision?.verification != nil { answer(false) }
        }
        updateAdmission()
    }
    func makeCode() {
        guard allowed,panel,let own,case .ready? = listener?.state,!busy else { status = "请先连接可用的局域网"; return }
        revokeCode()
        code = NearbyPolicy.Code(peer:own,token:NearbyPolicy.token())?.string
        codeDeadline = now + 300
        updateAdmission()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(300)) } catch { return }
            self?.revokeCode()
        }
    }
    func revokeCode() {
        expiry?.cancel()
        expiry = nil
        code = nil
        codeDeadline = 0
        updateAdmission()
    }
    private func refresh() {
        guard allowed else {
            stop()
            status = enabled ? "解锁并返回普通浏览后可使用设备接力" : ""
            return
        }
        guard network == nil else { return }
        do {
            identity = try NearbyIdentity.load()
            try restore()
        } catch {
            status = "无法读取本机设备身份，请检查设备钥匙串和安全隔区。"
            return
        }
        let monitor = NWPathMonitor()
        network = monitor
        status = "正在等待局域网"
        monitor.pathUpdateHandler = { [weak self,weak monitor] path in
            Task { @MainActor in
                guard let self,let monitor,self.network === monitor,self.allowed else { return }
                guard path.status == .satisfied,path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet),
                      let local = PlayerDLNALink.interfaces().first else {
                    self.shutdown()
                    self.status = "请连接同一局域网后重试"
                    return
                }
                let host = PlayerDLNALink.text(local.address)
                if self.own?.host == host,self.listener != nil { return }
                self.shutdown()
                self.start(host)
            }
        }
        monitor.start(queue:.main)
    }
    private func stop() {
        network?.cancel()
        network = nil
        shutdown()
    }
    private func shutdown() {
        generation = UUID()
        revokeCode()
        cancel()
        heartbeat?.cancel()
        heartbeat = nil
        discovery.stop()
        listener?.cancel()
        listener = nil
        for channel in Array(links.values) { channel.close() }
        links.removeAll()
        online.removeAll()
        pendingPins.removeAll()
        reconnect.removeAll()
        sendingPresence.removeAll()
        announced.removeAll()
        remote.removeAll()
        found = []
        current = nil
        own = nil
        admission.state.withLock { $0 = ([],false) }
        admission = NearbyAdmission()
    }
    private func start(_ host:String) {
        guard let identity,allowed,let port = NWEndpoint.Port(rawValue:UInt16(NearbyPolicy.port)) else { return }
        let gate = admission
        let peer = Peer(id:String(identity.pin.prefix(32)),name:name,pin:identity.pin,host:host,
                        port:NearbyPolicy.port,deviceType:form)
        own = peer
        updateAdmission()
        do {
            let params = try identity.parameters(expected:nil,allowed:{ gate.accepts($0) })
            params.requiredLocalEndpoint = .hostPort(host:NWEndpoint.Host(host),port:port)
            let server = try NWListener(using:params)
            listener = server
            let epoch = generation
            server.service = NearbyDiscovery.service(peer)
            server.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    guard let self,self.generation == epoch,self.allowed,self.links.count < 10,
                          case .hostPort(let address,_) = conn.endpoint,
                          NearbyPolicy.local(String(describing:address).components(separatedBy:"%")[0])
                    else { conn.cancel(); return }
                    let link = self.makeLink(conn,local:peer.pin)
                    do { try await link.open(expected:nil) } catch { link.close() }
                }
            }
            server.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self,self.generation == epoch,self.allowed else { return }
                    switch state {
                    case .ready:
                        self.status = "已开启设备接力"
                        self.discovery.update = { [weak self] list in
                            guard let self,self.generation == epoch else { return }
                            self.found = list.filter { $0.valid && $0.pin != peer.pin }
                        }
                        self.discovery.start(own:peer)
                        self.beginHeartbeat()
                    case .failed:
                        self.stop()
                        self.status = "局域网监听失败，请检查网络权限和端口占用后重新开启。"
                    case .waiting:self.status = "等待局域网权限或连接"
                    default:break
                    }
                }
            }
            server.start(queue:.main)
        } catch { stop(); status = "暂时无法开启设备接力" }
    }
    private func makeLink(_ conn:NWConnection,local:String) -> NearbyLink {
        let link = NearbyLink(conn,local:local)
        links[link.id] = link
        link.onOpen = { [weak self] channel in
            guard let self,self.allowed,self.links[channel.id] === channel else { return false }
            let pin = channel.pin
            channel.authorized = self.peers.contains { $0.pin == pin }
            guard channel.authorized || self.panel || self.code != nil else { return false }
            // Discovery staggers reconnects. A duplicate socket must never
            // displace an active transfer or take over an enrollment.
            if self.links.values.contains(where:{ $0 !== channel && $0.pin == pin && !$0.closed }) { return false }
            if !channel.authorized {
                Task { @MainActor [weak channel] in
                    try? await Task.sleep(for:.seconds(65))
                    if let channel,!channel.authorized { channel.close() }
                }
            }
            return true
        }
        link.onRequest = { [weak self] channel,request in
            guard let self else { throw Issue.unavailable }
            return try await self.handle(channel,request)
        }
        link.onClose = { [weak self] channel in
            guard let self else { return }
            self.links[channel.id] = nil
            self.announced[channel.id] = nil
            self.sendingPresence.remove(channel.id)
            if !self.links.values.contains(where:{ $0.pin == channel.pin && $0.authorized }) {
                self.online.remove(channel.pin)
                self.remote[channel.pin] = nil
            }
            if self.transfer?.link == channel.id { self.transfer = nil }
            if self.decisionOwner == channel.id { self.answer(false) }
        }
        return link
    }
    private func trusted(_ link:NearbyLink) -> Bool {
        allowed && !link.closed && links[link.id] === link && link.authorized &&
            peers.contains(where:{ $0.pin == link.pin })
    }
    private func channel(_ peer:Peer,enroll:Bool = false) async throws -> NearbyLink {
        guard allowed,let identity,own != nil,peer.valid,peer.pin != identity.pin,
              enroll ? panel : peers.contains(where:{ $0.pin == peer.pin }) else { throw Issue.unavailable }
        if !enroll,let link = links.values.first(where:{ $0.pin == peer.pin && trusted($0) }) { return link }
        let address = enroll ? peer : found.first(where:{ $0.pin == peer.pin }) ?? peer
        guard let port = NWEndpoint.Port(rawValue:UInt16(address.port)),links.count < 10,
              !pendingPins.contains(peer.pin) else { throw Issue.unavailable }
        pendingPins.insert(peer.pin)
        defer { pendingPins.remove(peer.pin) }
        let params = try identity.parameters(expected:peer.pin,allowed:{ _ in false })
        let conn = NWConnection(host:NWEndpoint.Host(address.host),port:port,using:params)
        let link = makeLink(conn,local:identity.pin)
        do {
            try await link.open(expected:peer.pin)
            guard allowed,!link.closed,!Task.isCancelled,links[link.id] === link else { throw Issue.unavailable }
            return link
        } catch { link.close(); throw error }
    }
    private func message(_ kind:String,transfer:String = "",accepted:Bool = false,video:Video? = nil) -> Message {
        Message(transferId:transfer,kind:kind,id:own?.id ?? "",name:name,deviceType:form,video:video,accepted:accepted)
    }
    private func execute(_ peer:Peer,_ operation:@escaping @MainActor () async throws -> Void) {
        guard allowed,!busy,peer.valid else { return }
        let id = UUID()
        working = id
        workingPin = peer.pin
        worker = Task { @MainActor [weak self] in
            guard let self,self.working == id else { return }
            do { try await operation() }
            catch {
                if self.working == id {
                    self.status = (error as? Issue) == .expired ? "配对码已过期，请重新生成" : "接力未完成，请检查两端设备和网络后重试。"
                }
            }
            if self.working == id { self.working = nil; self.workingPin = nil; self.worker = nil }
        }
    }
    private func beginHeartbeat() {
        heartbeat?.cancel()
        let epoch = generation
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled,let self,self.allowed,self.generation == epoch {
                self.tick()
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
            }
        }
    }
    private func tick() {
        guard let own,let library,allowed else { return }
        let state = NearbyPlayback.presence(library:library)
        current = state
        if let transfer,now-transfer.start >= 65 { self.transfer = nil }
        for peer in peers {
            if let link = links.values.first(where:{ $0.pin == peer.pin && trusted($0) }) {
                guard online.contains(peer.pin),!sendingPresence.contains(link.id),
                      state != nil || announced[link.id] != nil else { continue }
                sendingPresence.insert(link.id)
                Task { [weak self] in
                    guard let self else { return }
                    defer { self.sendingPresence.remove(link.id) }
                    guard self.trusted(link) else { return }
                    do {
                        let response = try await link.request(self.message("presence",video:state?.presence))
                        guard response.kind == "presence_ack",response.accepted else { link.close(); return }
                        if self.trusted(link) { self.announced[link.id] = state }
                    } catch { link.close() }
                }
            } else if !busy,!pendingPins.contains(peer.pin),found.contains(where:{ $0.pin == peer.pin }),
                      now >= (reconnect[peer.pin] ?? 0) {
                let delay = own.pin < peer.pin ? 0.0 : 2.0
                if reconnect[peer.pin] == nil,delay > 0 { reconnect[peer.pin] = now + delay; continue }
                reconnect[peer.pin] = now + 20
                Task { [weak self] in try? await self?.hello(peer) }
            }
        }
    }
    private func hello(_ peer:Peer) async throws {
        let link = try await channel(peer)
        let reply = try await link.request(message("hello"))
        guard trusted(link),reply.kind == "hello",reply.accepted else { link.close(); throw Issue.invalid }
        updateName(peer,from:reply)
        online.insert(peer.pin)
    }
    func connect(_ peer:Peer) {
        execute(peer) { [weak self] in
            try await self?.hello(peer)
            self?.status = "已连接 " + peer.name
        }
    }
    private func updateName(_ peer:Peer,from message:Message) {
        var updated = peer
        updated.name = NearbyPolicy.clean(message.name,40)
        updated.deviceType = message.deviceType
        guard updated.valid,updated != peer,let i = peers.firstIndex(where:{ $0.pin == peer.pin }) else { return }
        var list = peers
        list[i] = updated
        try? save(list)
    }
    func forget(_ peer:Peer) {
        guard peers.contains(where:{ $0.pin == peer.pin }) else { return }
        do { try save(peers.filter { $0.pin != peer.pin }) }
        catch { status = "无法删除钥匙串记录，请解锁后重试"; return }
        if workingPin == peer.pin { cancel() }
        for link in Array(links.values) where link.pin == peer.pin { link.close() }
        online.remove(peer.pin)
        remote[peer.pin] = nil
        status = "已在本机解除配对"
    }
    func cancel() {
        let peer = workingPin
        worker?.cancel()
        worker = nil
        working = nil
        workingPin = nil
        let rejected = [decisionOwner,transfer?.link,incomingID].compactMap { $0 }
        answer(false)
        incomingID = nil
        receiving = false
        transfer = nil
        for link in Array(links.values) where rejected.contains(link.id) || link.pin == peer || !link.authorized {
            link.close()
        }
        status = "已取消"
    }
    func answer(_ accept:Bool,listen:Bool = false,sync:Bool = false) {
        guard decision != nil,choice == nil else { return }
        choice = Choice(accepted:accept,listen:listen,sync:sync)
    }
    private func ask(_ peer:Peer,link:NearbyLink,video:Video? = nil) async -> Choice {
        guard decision == nil,allowed,let own,!link.closed,video != nil || panel else { return Choice() }
        let question = Decision(peer:peer,verification:video == nil ? NearbyPolicy.verification(own.pin,peer.pin) : nil,
                                video:video)
        decisionOwner = link.id
        choice = nil
        decision = question
        defer {
            if decision?.id == question.id { decision = nil; decisionOwner = nil; choice = nil }
        }
        let until = now + (video == nil ? 55 : 40)
        while !Task.isCancelled,now < until,allowed,!link.closed,decision?.id == question.id {
            if let choice { return choice }
            do { try await Task.sleep(for:.milliseconds(100)) } catch { break }
        }
        return Choice()
    }
    func pairCode(_ raw:String) {
        guard let parsed = NearbyPolicy.Code(raw) else { status = "请使用完整有效的 BiliPai 局域网配对码"; return }
        pair(parsed.peer,token:parsed.token)
    }
    func pair(_ peer:Peer) { pair(peer,token:"") }
    private func pair(_ peer:Peer,token:String) {
        if let saved = peers.first(where:{ $0.pin == peer.pin }) { connect(saved); return }
        execute(peer) { [weak self] in
            guard let self,let own = self.own else { throw Issue.unavailable }
            let link = try await self.channel(peer,enroll:true)
            var confirmed = false
            defer { if !confirmed { link.close() } }
            var request = self.message("pair")
            request.peer = own
            request.token = token
            let outgoing = request
            async let response = link.request(outgoing)
            let local = await self.ask(peer,link:link)
            guard local.accepted,!Task.isCancelled,!link.closed,self.panel else { self.status = "已取消配对"; return }
            let ready = try await response
            if ready.kind == "pair_expired" { throw Issue.expired }
            guard ready.kind == "pair_ready",ready.accepted,!Task.isCancelled,self.allowed,self.panel else { throw Issue.invalid }
            let result = try await link.request(self.message("pair_commit"))
            guard result.kind == "paired",result.accepted,self.allowed,!Task.isCancelled,!link.closed else { throw Issue.invalid }
            var actual = peer
            if !result.name.isEmpty { actual.name = NearbyPolicy.clean(result.name,40) }
            actual.deviceType = result.deviceType
            try self.enroll(actual,link:link)
            confirmed = true
        }
    }
    private func enroll(_ peer:Peer,link:NearbyLink) throws {
        guard allowed,!link.closed,link.pin == peer.pin,peer.valid else { throw Issue.invalid }
        try save(peers.filter { $0.pin != peer.pin } + [peer])
        link.authorized = true
        online.insert(peer.pin)
        status = "已与 \(peer.name) 配对"
    }
    func send(_ peer:Peer,expected:Video) {
        execute(peer) { [weak self] in
            guard let self,let library = self.library,let sender = NearbyPlayback(library:library) else { throw Issue.unavailable }
            let channel = try await self.channel(peer)
            guard self.trusted(channel),let video = sender.latest(),!Task.isCancelled,
                  video.key == expected.key,video.audioOnly == expected.audioOnly,
                  video.playing == expected.playing,video.speed == expected.speed else { throw Issue.unavailable }
            let key = NearbyPolicy.token()
            self.transfer = Transfer(id:key,link:channel.id,source:sender,pull:false,start:self.now)
            defer { if self.transfer?.id == key { self.transfer = nil } }
            self.status = "等待 \(peer.name) 开始播放"
            let reply = try await channel.request(self.message("video",transfer:key,video:video))
            guard self.trusted(channel),reply.kind == "playing",reply.transferId == key,
                  self.transfer?.id == key,!Task.isCancelled else { throw Issue.invalid }
            guard reply.accepted else { self.status = "对方没有接收，保留本机播放"; return }
            guard video.mediaType == "live" || self.transfer?.sampled == true else { throw Issue.invalid }
            let paused = sender.pauseIfCurrent()
            self.status = paused ? "已在 \(peer.name) 续播" : "对方已接收，本机播放状态未改变"
        }
    }
    func pull(_ peer:Peer) {
        execute(peer) { [weak self] in
            guard let self else { return }
            let link = try await self.channel(peer)
            let key = NearbyPolicy.token()
            guard self.trusted(link),!Task.isCancelled else { throw Issue.unavailable }
            let result = try await link.request(self.message("pull",transfer:key))
            guard self.trusted(link),result.transferId == key,result.kind == "pull_ready",
                  result.accepted,let video = result.video,!Task.isCancelled else { throw Issue.unavailable }
            let ok = await self.receive(video,from:peer,on:link,key:key,pulled:true)
            guard self.trusted(link),!Task.isCancelled else { return }
            let ack = try await link.request(self.message("pull_commit",transfer:key,accepted:ok))
            guard ack.kind == "pull_committed",ack.transferId == key else { throw Issue.invalid }
            if ok && !ack.accepted { self.status = "本机已起播，原设备未确认交接" }
        }
    }
    private func receive(_ video:Video,from peer:Peer,on link:NearbyLink,key:String,pulled:Bool) async -> Bool {
        guard incomingID == nil,let library,trusted(link),video.valid,!Task.isCancelled else { return false }
        incomingID = link.id
        defer { if incomingID == link.id { incomingID = nil; receiving = false } }
        let start = now,epoch = generation
        let accept:Choice
        if autoAccept && !pulled { accept = Choice(accepted:true,listen:video.audioOnly) }
        else { accept = await ask(peer,link:link,video:video) }
        let valid:@MainActor () -> Bool = { [weak self,weak link] in
            guard let self,let link,self.incomingID == link.id,self.generation == epoch,
                  self.now-start < 53,UIApplication.shared.applicationState == .active else { return false }
            return self.trusted(link) && !Task.isCancelled
        }
        guard accept.accepted,valid() else { return false }
        receiving = true
        status = "正在准备 \(peer.name) 的接力"
        do { try await Task.sleep(for:.milliseconds(400)) } catch { return false }
        guard valid() else { return false }
        let result = await NearbyReceive.open(video,library:library,listen:accept.listen,syncDanmaku:accept.sync,
            latest:{ [weak self] in
                guard let self,valid() else { throw Issue.unavailable }
                let snapshot = try await link.request(self.message("snapshot",transfer:key))
                guard valid(),snapshot.kind == "snapshot",snapshot.transferId == key,snapshot.accepted,
                      let value = snapshot.video,value.key == video.key else { throw Issue.invalid }
                return value
            },valid:valid)
        guard valid() else { return false }
        if result { NearbyPreferenceHint.shared.received(video,peer:peer,library:library) }
        status = result ? "已从 \(peer.name) 接续播放" : "没有确认本机起播，原设备继续播放"
        return result
    }
    private func handle(_ link:NearbyLink,_ msg:Message) async throws -> Message {
        guard allowed,!link.closed,links[link.id] === link else { throw Issue.unavailable }
        let key = msg.transferId
        if msg.kind == "pair" {
            guard !busy,!link.authorized,link.enrollment == nil,panel || code != nil,
                  let peer = msg.peer,peer.pin == link.pin,peer.valid else { throw Issue.invalid }
            if !msg.token.isEmpty {
                guard now < codeDeadline,let code,NearbyPolicy.Code(code)?.token == msg.token else { return message("pair_expired") }
                revokeCode()
            }
            let approved = await ask(peer,link:link)
            if approved.accepted && !link.closed && panel { link.enrollment = peer }
            return message("pair_ready",accepted:link.enrollment != nil)
        }
        if msg.kind == "pair_commit" {
            guard let peer = link.enrollment,!link.authorized,panel else { throw Issue.invalid }
            link.enrollment = nil
            try enroll(peer,link:link)
            return message("paired",accepted:true)
        }
        guard trusted(link),let peer = peers.first(where:{ $0.pin == link.pin }) else {
            // The counterpart may publish presence just before its pair
            // acknowledgement arrives. Ignore the payload until both agree.
            if msg.kind == "presence",workingPin == link.pin { return message("presence_ack",accepted:true) }
            throw Issue.invalid
        }
        online.insert(peer.pin)
        switch msg.kind {
        case "hello":
            updateName(peer,from:msg)
            return message("hello",accepted:true)
        case "presence":
            remote[peer.pin] = msg.video?.presence
            return message("presence_ack",accepted:true)
        case "video":
            guard !key.isEmpty,let video = msg.video else { throw Issue.invalid }
            guard !busy,incomingID == nil else { return message("playing",transfer:key) }
            let ok = await receive(video,from:peer,on:link,key:key,pulled:false)
            return message("playing",transfer:key,accepted:ok && trusted(link))
        case "snapshot":
            guard !key.isEmpty,let tx = transfer,tx.link == link.id,tx.id == key,
                  tx.pull || !tx.sampled,now-tx.start < 65,let video = tx.source.latest()
            else { return message("snapshot",transfer:key) }
            transfer?.sampled = true
            return message("snapshot",transfer:key,accepted:true,video:video)
        case "pull":
            guard !key.isEmpty,!busy,incomingID == nil,let library,
                  let source = NearbyPlayback(library:library),let video = source.latest()
            else { return message("pull_ready",transfer:key) }
            transfer = Transfer(id:key,link:link.id,source:source,pull:true,start:now)
            status = "\(peer.name) 正在拉取本机播放进度"
            return message("pull_ready",transfer:key,accepted:true,video:video)
        case "pull_commit":
            guard let tx = transfer,tx.pull,tx.link == link.id,tx.id == key else { return message("pull_committed",transfer:key) }
            transfer = nil
            guard msg.accepted,now-tx.start < 65,let current = tx.source.latest(),
                  tx.sampled || current.mediaType == "live" else {
                status = "接力未完成，保留本机播放"
                return message("pull_committed",transfer:key)
            }
            let ok = !current.playing || tx.source.pauseIfCurrent()
            status = ok ? "已由 \(peer.name) 接续播放" : "本机播放状态已变化，未自动暂停"
            return message("pull_committed",transfer:key,accepted:ok)
        default:throw Issue.invalid
        }
    }
}
