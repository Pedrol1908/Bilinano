// GPL-3.0 · SsdpDiscovery.kt, SsdpLocalNetworkPolicy.kt, SsdpDevicePresentationPolicy.kt,
// DlnaCastPlugin.kt and SsdpCastClient.kt. No background browsing or account session.
import Foundation
import Darwin

private enum PlayerDLNADiscoveryError: LocalizedError {
    case missingUsage, noInterface, denied, multicast, socket, description, invalidAddress
    case oversized, invalidResponse, status(Int)

    var errorDescription: String? {
        switch self {
        case .missingUsage: return "此安装包缺少本地网络用途说明，无法搜索 DLNA 设备。"
        case .noInterface: return "请先连接与电视相同的 Wi-Fi 或有线局域网。搜索需要本地 IPv4 地址。"
        case .denied: return "系统未允许本地网络或多播操作。请检查「设置 → 隐私与安全性 → 本地网络」和安装包的多播签名权限。"
        case .multicast: return "当前网络或应用签名不支持 SSDP 多播。请检查局域网连接及安装包的多播授权。"
        case .socket: return "无法在当前局域网上搜索 DLNA 设备，请检查网络后重试。"
        case .description: return "已收到电视广播，但未能读取可用的设备描述。请检查电视的 DLNA 服务后重试。"
        case .invalidAddress: return "该设备地址不在当前局域网内，或与广播来源不一致。"
        case .oversized: return "DLNA 设备返回的数据过大。"
        case .invalidResponse: return "DLNA 设备响应无效。"
        case .status(let code): return "DLNA 设备请求失败（HTTP \(code)）。"
        }
    }

    static func network(_ code: Int32) -> Self {
        switch code {
        case EACCES, EPERM: return .denied
        case ENOPROTOOPT, EOPNOTSUPP: return .multicast
        case ENETDOWN, ENETUNREACH, ENODEV, EADDRNOTAVAIL: return .noInterface
        default: return .socket
        }
    }
}

// Keep address arithmetic in host byte order. Only the socket boundary uses network order.
struct PlayerDLNALink: Sendable {
    let index: UInt32
    let address: UInt32
    let mask: UInt32

    static func text(_ ip: UInt32) -> String {
        "\(ip >> 24).\((ip >> 16) & 255).\((ip >> 8) & 255).\(ip & 255)"
    }

    static func local(_ ip: UInt32) -> Bool {
        ip >> 24 == 10 || ip >> 20 == 0xac1 || ip >> 16 == 0xc0a8 || ip >> 16 == 0xa9fe
    }

    static func parse(_ value: String) -> UInt32? {
        var address = in_addr()
        guard value.withCString({ inet_pton(AF_INET, $0, &address) }) == 1 else { return nil }
        let ip = UInt32(bigEndian: address.s_addr)
        guard local(ip), text(ip) == value else { return nil }
        return ip
    }

    func contains(_ ip: UInt32) -> Bool {
        guard Self.local(ip), ip != address, mask != 0, (ip & mask) == (address & mask) else { return false }
        return (ip & ~mask) != 0 && (ip & ~mask) != ~mask
    }

    static func interfaces() -> [Self] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return [] }
        defer { freeifaddrs(start) }
        var result: [Self] = []
        var cursor = first
        while let item = cursor?.pointee {
            cursor = item.ifa_next
            guard let name = item.ifa_name, let raw = item.ifa_addr, let netmask = item.ifa_netmask,
                  raw.pointee.sa_family == UInt8(AF_INET), String(cString: name).hasPrefix("en"),
                  item.ifa_flags & UInt32(IFF_UP) != 0, item.ifa_flags & UInt32(IFF_RUNNING) != 0,
                  item.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let index = if_nametoindex(name)
            let ip = raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard index != 0, local(ip), mask != 0 else { continue }
            let link = Self(index: index, address: ip, mask: mask)
            if String(cString: name) == "en0" { result.insert(link, at: 0) }
            else { result.append(link) }
        }
        return result
    }
}

private final class PlayerDLNAHTTPDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

enum PlayerDLNALocalHTTP {
    static func isLocal(_ url: URL, matching host: String? = nil) -> Bool {
        PlayerDLNAProtocol.isLocal(url, matching: host)
    }

    static func send(_ request: URLRequest, matching host: String? = nil,
                     maxBytes: Int = 262_144) async throws -> Data {
        try Task.checkCancellation()
        guard let url = request.url, isLocal(url, matching: host),
              let address = url.host, let ip = PlayerDLNALink.parse(address),
              PlayerDLNALink.interfaces().contains(where: { $0.contains(ip) }),
              request.httpMethod == "GET" || request.httpMethod == "POST" else {
            throw PlayerDLNADiscoveryError.invalidAddress
        }
        // Construct a new request so neither account credentials nor a caller's proxy
        // or Host headers can be forwarded to a renderer.
        var local = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                               timeoutInterval: min(8, max(1, request.timeoutInterval)))
        local.httpMethod = request.httpMethod
        local.httpBody = request.httpBody
        local.httpShouldHandleCookies = false
        local.allowsCellularAccess = false
        for key in ["Content-Type", "SOAPAction", "Accept", "User-Agent"] {
            local.setValue(request.value(forHTTPHeaderField: key), forHTTPHeaderField: key)
        }
        local.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let config = URLSessionConfiguration.ephemeral
        config.allowsCellularAccess = false
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = min(6, local.timeoutInterval)
        config.timeoutIntervalForResource = local.timeoutInterval
        let session = URLSession(configuration: config, delegate: PlayerDLNAHTTPDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let limit = min(max(1, maxBytes), 262_144)
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                let (bytes, response) = try await session.bytes(for: local)
                guard let http = response as? HTTPURLResponse, http.url == url else {
                    throw PlayerDLNADiscoveryError.invalidResponse
                }
                let soapFailure = request.httpMethod == "POST" && http.statusCode == 500
                guard soapFailure || (200..<300).contains(http.statusCode) else {
                    throw PlayerDLNADiscoveryError.status(http.statusCode)
                }
                guard http.expectedContentLength <= Int64(limit) else {
                    throw PlayerDLNADiscoveryError.oversized
                }
                var data = Data()
                for try await byte in bytes {
                    if data.count & 1023 == 0 { try Task.checkCancellation() }
                    guard data.count < limit else { throw PlayerDLNADiscoveryError.oversized }
                    data.append(byte)
                }
                try Task.checkCancellation()
                if soapFailure {
                    if let failure = PlayerDLNAProtocol.rejection(data) { throw failure }
                    throw PlayerDLNADiscoveryError.status(http.statusCode)
                }
                return data
            } onCancel: {
                session.invalidateAndCancel()
            }
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }
}

// The client owns a single, short-lived socket. Its multicast membership is released
// by close(2) even when the search is cancelled during a prompt or an HTTP request.
private enum PlayerDLNASSDP {
    private static let group: UInt32 = 0xeffffffa  // 239.255.255.250
    private static let port: UInt16 = 1900

    private static func endpoint(_ address: UInt32, _ port: UInt16) -> sockaddr_in {
        var value = sockaddr_in()
        value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        value.sin_family = UInt8(AF_INET)
        value.sin_addr.s_addr = address.bigEndian
        value.sin_port = port.bigEndian
        return value
    }

    private static func option<T>(_ fd: Int32, _ level: Int32, _ key: Int32, _ value: T) -> Bool {
        withUnsafeBytes(of: value) {
            Darwin.setsockopt(fd, level, key, $0.baseAddress, socklen_t($0.count)) == 0
        }
    }

    private static func bindSocket(_ fd: Int32, port: UInt16) -> Bool {
        var local = endpoint(0, port)
        return withUnsafePointer(to: &local) { raw in
            raw.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    private static func prepare(_ fd: Int32, link: PlayerDLNALink) throws -> Bool {
        let ip = Int32(IPPROTO_IP)
        let address = in_addr(s_addr: link.address.bigEndian)
        _ = option(fd, SOL_SOCKET, SO_REUSEADDR, Int32(1))
        _ = option(fd, SOL_SOCKET, SO_REUSEPORT, Int32(1))
        guard option(fd, ip, IP_BOUND_IF, link.index),
              option(fd, ip, IP_MULTICAST_IF, address),
              option(fd, ip, IP_MULTICAST_TTL, UInt8(4)) else {
            throw PlayerDLNADiscoveryError.network(errno)
        }
        _ = option(fd, ip, IP_MULTICAST_LOOP, UInt8(0))
        let receivesNotifications = bindSocket(fd, port: port)
        if !receivesNotifications {
            guard errno == EADDRINUSE, bindSocket(fd, port: 0) else {
                throw PlayerDLNADiscoveryError.network(errno)
            }
        }
        var membership = ip_mreq()
        membership.imr_multiaddr.s_addr = group.bigEndian
        membership.imr_interface = address
        let joined = option(fd, ip, IP_ADD_MEMBERSHIP, membership)
        if !joined && (errno == EPERM || errno == EACCES) { throw PlayerDLNADiscoveryError.denied }
        // An occupied receive port or unavailable membership still permits unicast replies.
        return joined
    }

    private static func probe(_ fd: Int32) -> Int32? {
        var destination = endpoint(group, port)
        var sent = false
        var lastError = Int32(EIO)
        for message in PlayerDLNAProtocol.searches {
            let count = withUnsafePointer(to: &destination) { raw in
                raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    message.withUnsafeBytes { bytes in
                        Darwin.sendto(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, address,
                                      socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if count == message.count { sent = true } else { lastError = errno }
        }
        return sent ? nil : lastError
    }

    static func scan(link: PlayerDLNALink, catalog: PlayerDLNACatalog) async throws {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, Int32(IPPROTO_UDP))
        guard fd >= 0 else { throw PlayerDLNADiscoveryError.network(errno) }
        defer { _ = Darwin.close(fd) }
        let joined = try prepare(fd, link: link)
        var buffer = [UInt8](repeating: 0, count: 4097)
        var next = ContinuousClock.now
        let end = next.advanced(by: .seconds(8))
        var sent = false
        var received = false
        var failure: Int32?
        while ContinuousClock.now < end {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            if now >= next {
                if let error = probe(fd) {
                    failure = error
                    if error == EPERM || error == EACCES { throw PlayerDLNADiscoveryError.denied }
                } else { sent = true }
                next = now.advanced(by: .milliseconds(1500))
            }
            // Bound the amount of work per slice even on a noisy LAN.
            for _ in 0..<32 {
                var source = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &source) { raw in
                    raw.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        buffer.withUnsafeMutableBytes { bytes in
                            Darwin.recvfrom(fd, bytes.baseAddress, bytes.count, MSG_DONTWAIT, address, &length)
                        }
                    }
                }
                if count < 0 {
                    let code = errno
                    if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { break }
                    throw PlayerDLNADiscoveryError.network(code)
                }
                guard count > 0, count <= 4096, source.sin_family == UInt8(AF_INET) else { continue }
                let ip = UInt32(bigEndian: source.sin_addr.s_addr)
                guard link.contains(ip) else { continue }
                let host = PlayerDLNALink.text(ip)
                guard let ad = PlayerDLNAProtocol.advertisement(Data(buffer.prefix(count)), source: host),
                      PlayerDLNALocalHTTP.isLocal(ad.location, matching: host) else { continue }
                received = true
                await catalog.add(ad)
            }
            try await Task.sleep(for: .milliseconds(70))
        }
        if !received && !sent, let failure { throw PlayerDLNADiscoveryError.network(failure) }
        if !received && !joined { throw PlayerDLNADiscoveryError.multicast }
    }
}

// A renderer advertisement can reserve a list row. It never supplies a
// playable endpoint. Only PlayerDLNAProtocol.device can provide that.
struct PlayerDLNACandidate: Identifiable, Sendable {
    fileprivate let advertisement: PlayerDLNAProtocol.Advertisement
    fileprivate let link: PlayerDLNALink
    let device: PlayerDLNADevice?
    let loading: Bool
    var id: URL { advertisement.location }
    var host: String { id.host ?? "" }

    // The discovery and retry must belong to the same local interface and
    // subnet. The HTTP client also checks each target against active links.
    var current: Bool {
        guard PlayerDLNAProtocol.isLocal(id, matching: host),
              let ip = PlayerDLNALink.parse(host), link.contains(ip) else { return false }
        return PlayerDLNALink.interfaces().contains {
            $0.index == link.index && $0.address == link.address && $0.mask == link.mask
        }
    }
}

// Preserve first-seen order while upgrading a generic root advertisement to
// a renderer. A received profile without a valid AVTransport is not a target.
@MainActor
private final class PlayerDLNACatalog {
    typealias Advertisement = PlayerDLNAProtocol.Advertisement
    private var advertisements: [URL: Advertisement] = [:]
    private var order: [URL] = []
    private var pending: [URL] = []
    private var profiles: [URL: PlayerDLNADevice] = [:]
    private var excluded = Set<URL>()
    private var failed = Set<URL>()
    private var scanning = true
    private let link: PlayerDLNALink
    private let update: @MainActor @Sendable ([PlayerDLNACandidate]) -> Void

    init(link: PlayerDLNALink, update: @escaping @MainActor @Sendable ([PlayerDLNACandidate]) -> Void) {
        self.link = link
        self.update = update
    }

    func add(_ ad: Advertisement) {
        let old = advertisements[ad.location]
        let preferred = PlayerDLNAProtocol.preferred(old, ad)
        if old == nil {
            guard advertisements.count < 32,
                  advertisements.keys.filter({ $0.host == ad.location.host }).count < 4 else { return }
            order.append(ad.location)
            pending.append(ad.location)
        } else if old?.renderer == preferred.renderer { return }
        advertisements[ad.location] = preferred
        if preferred.renderer { update(rows()) }
    }

    func finishScanning() { scanning = false }

    func next(until deadline: ContinuousClock.Instant) async throws -> Advertisement? {
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if !pending.isEmpty {
                let index = pending.firstIndex(where: { advertisements[$0]?.renderer == true }) ?? 0
                return advertisements[pending.remove(at: index)]
            }
            if !scanning { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func resolved(_ ad: Advertisement, device: PlayerDLNADevice?, unavailable: Bool = false) {
        guard !Task.isCancelled else { return }
        if let device { profiles[ad.location] = device }
        else if unavailable { failed.insert(ad.location) }
        else { excluded.insert(ad.location) }
        update(rows())
    }

    func rows(finished: Bool = false) -> [PlayerDLNACandidate] {
        var result: [PlayerDLNACandidate] = []
        for location in order {
            guard !excluded.contains(location), let ad = advertisements[location] else { continue }
            let device = profiles[location]
            if let device {
                guard !result.contains(where: { $0.device?.sameRenderer(as: device) == true }) else { continue }
            } else if !ad.renderer { continue }
            let loading = device == nil && !failed.contains(location) && !finished
            result.append(PlayerDLNACandidate(advertisement: ad, link: link, device: device, loading: loading))
        }
        return result
    }
}

enum PlayerDLNADiscovery {
    private static func profile(_ ad: PlayerDLNAProtocol.Advertisement, timeout: Double) async throws -> PlayerDLNADevice? {
        try Task.checkCancellation()
        var request = URLRequest(url: ad.location, timeoutInterval: min(8, timeout))
        request.httpMethod = "GET"
        request.setValue("BiliPai/1.0 UPnP/1.0 DLNADOC/1.50", forHTTPHeaderField: "User-Agent")
        request.setValue("text/xml, application/xml, */*", forHTTPHeaderField: "Accept")
        let data = try await PlayerDLNALocalHTTP.send(request, matching: ad.location.host)
        try Task.checkCancellation()
        guard !data.isEmpty else { throw PlayerDLNADiscoveryError.description }
        return PlayerDLNAProtocol.device(data, from: ad)
    }

    // SsdpCastClient.cast loads the description again at submission time.
    // Never follow a new endpoint or rename after the user picked a device.
    static func confirms(_ selected: PlayerDLNADevice) async throws -> Bool {
        guard selected.googleRoute == nil, let host = selected.location.host,
              PlayerDLNAProtocol.isLocal(selected.location),
              PlayerDLNAProtocol.isLocal(selected.controlURL, matching: host) else {
            throw PlayerDLNADiscoveryError.invalidAddress
        }
        let ad = PlayerDLNAProtocol.Advertisement(location: selected.location,
                                                   server: selected.name, renderer: true)
        guard let current = try await profile(ad, timeout: 8) else {
            throw PlayerDLNADiscoveryError.description
        }
        return current.confirms(selected)
    }

    // Retry only the original description address. No service call, media
    // resolution or cast request is made at this stage.
    static func retry(_ row: PlayerDLNACandidate) async throws -> PlayerDLNACandidate? {
        guard row.advertisement.renderer, row.device == nil, row.current else {
            throw PlayerDLNADiscoveryError.invalidAddress
        }
        let value = try await profile(row.advertisement, timeout: 8)
        try Task.checkCancellation()
        guard row.current else { throw PlayerDLNADiscoveryError.invalidAddress }
        guard let device = value, device.location == row.id,
              PlayerDLNAProtocol.isLocal(device.controlURL, matching: row.host) else { return nil }
        return PlayerDLNACandidate(advertisement: row.advertisement, link: row.link, device: device, loading: false)
    }

    // This entry point is invoked only by the user's Search/Refresh action.
    static func discover(
        onUpdate: @escaping @MainActor @Sendable ([PlayerDLNACandidate]) -> Void = { _ in }
    ) async throws -> [PlayerDLNACandidate] {
        try Task.checkCancellation()
        guard let usage = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String,
              !usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PlayerDLNADiscoveryError.missingUsage
        }
        guard let link = PlayerDLNALink.interfaces().first else { throw PlayerDLNADiscoveryError.noInterface }
        let catalog = await PlayerDLNACatalog(link: link, update: onUpdate)
        let deadline = ContinuousClock.now.advanced(by: .seconds(16))
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Keep the four-profile budget and deadline of the initial scan.
            for _ in 0..<4 {
                group.addTask {
                    while let ad = try await catalog.next(until: deadline) {
                        let time = ContinuousClock.now.duration(to: deadline).components
                        let seconds = Double(time.seconds) + Double(time.attoseconds) * 1e-18
                        guard seconds >= 1 else { return }
                        do {
                            let device = try await profile(ad, timeout: seconds)
                            await catalog.resolved(ad, device: device)
                        } catch {
                            try Task.checkCancellation()
                            await catalog.resolved(ad, device: nil, unavailable: true)
                        }
                    }
                }
            }
            try await PlayerDLNASSDP.scan(link: link, catalog: catalog)
            await catalog.finishScanning()
            try await group.waitForAll()
        }
        try Task.checkCancellation()
        // Renderers still waiting when the deadline expires remain retryable.
        return await catalog.rows(finished: true)
    }
}
