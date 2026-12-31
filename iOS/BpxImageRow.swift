// GPL-3.0 · BpxSheetBlocks and BpxNetworkGuard. No script network API.
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import Network
import Security
import Darwin

enum BpxImageAddress {
    private static func bytes(_ pointer:UnsafePointer<sockaddr>?) -> Data? {
        guard let pointer else { return nil }
        let raw = UnsafeRawPointer(pointer)
        switch Int32(pointer.pointee.sa_family) {
        case AF_INET:
            var address = raw.assumingMemoryBound(to:sockaddr_in.self).pointee.sin_addr
            return withUnsafeBytes(of:&address) { Data($0) }
        case AF_INET6:
            var address = raw.assumingMemoryBound(to:sockaddr_in6.self).pointee.sin6_addr
            return withUnsafeBytes(of:&address) { Data($0) }
        default:return nil
        }
    }
    static func local() -> Set<Data>? {
        var first:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0,let head = first else { return nil }
        defer { freeifaddrs(head) }
        var addresses = Set<Data>()
        var current = first
        while let item = current {
            if let address = bytes(item.pointee.ifa_addr) { addresses.insert(address) }
            current = item.pointee.ifa_next
        }
        return addresses.isEmpty ? nil : addresses
    }
    // Resolve an absolute name once. Do not reconnect by hostname after
    // these checks. A second resolver call would invalidate the decision.
    static func resolve(_ host:String) -> Data? {
        var first:UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host + ".",nil,nil,&first) == 0,let head = first else { return nil }
        defer { freeaddrinfo(head) }
        guard let own = local() else { return nil }
        var current = first
        var selected:Data?
        while let item = current {
            guard let address = bytes(item.pointee.ai_addr),BpxImagePolicy.isPublic(address),!own.contains(address)
            else { return nil }
            if selected == nil { selected = address }
            current = item.pointee.ai_next
        }
        return selected
    }
}

// Each fetch has its own serial queue. DNS and trust evaluation do not
// block cancellation or the deadline. Neither can start a second request.
final class BpxImageFetch:@unchecked Sendable {
    private static let resolver:OperationQueue = {
        let work = OperationQueue()
        work.qualityOfService = .utility
        work.maxConcurrentOperationCount = 3
        return work
    }()
    private let queue = DispatchQueue(label:"BiliPai.BPX.Image",qos:.utility)
    private var ticket:CheckedContinuation<Data,Error>?
    private var connection:NWConnection?
    private var lookup:Operation?
    private var finished = false
    private var issued = false
    private var response = Data()
    private var wireLimit = BpxImagePolicy.maxWire
    private func finish(_ data:Data? = nil) {
        guard !finished else { return }
        finished = true
        lookup?.cancel()
        lookup = nil
        connection?.stateUpdateHandler = nil
        connection?.pathUpdateHandler = nil
        connection?.cancel()
        connection = nil
        let pending = ticket
        ticket = nil
        if let data { pending?.resume(returning:data) }
        else { pending?.resume(throwing:Failure("图片不可用")) }
    }
    private func receive(_ session:NWConnection) {
        guard !finished else { return }
        session.receive(minimumIncompleteLength:1,maximumLength:64 * 1024) { [weak self] data,_,done,error in
            guard let self,!self.finished else { return }
            guard error == nil else { self.finish(); return }
            if let data {
                guard data.count <= self.wireLimit-self.response.count else { self.finish(); return }
                self.response.append(data)
            }
            if done { self.finish(self.response) }
            else { self.receive(session) }
        }
    }
    private static func matches(_ path:NWPath?,address:Data,port:NWEndpoint.Port) -> Bool {
        guard case let .hostPort(host,actualPort)? = path?.remoteEndpoint,actualPort == port else { return false }
        switch host {
        case .ipv4(let ip):return ip.rawValue == address
        case .ipv6(let ip):return ip.rawValue == address
        default:return false
        }
    }
    private func connect(_ address:Data,host:String,port:NWEndpoint.Port,request:Data) {
        guard !finished else { return }
        let peer:NWEndpoint.Host
        if let v4 = IPv4Address(address) { peer = .ipv4(v4) }
        else if let v6 = IPv6Address(address) { peer = .ipv6(v6) }
        else { finish(); return }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_tls_server_name(options,host)
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv12)
        sec_protocol_options_add_tls_application_protocol(options,"http/1.1")
        sec_protocol_options_set_verify_block(options,{ _,trust,complete in
            let chain = sec_trust_copy_ref(trust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true,host as CFString)
            guard SecTrustSetPolicies(chain,policy) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(chain,false) == errSecSuccess else { complete(false); return }
            complete(SecTrustEvaluateWithError(chain,nil))
        },DispatchQueue.global(qos:.utility))
        let parameters = NWParameters(tls:tls,tcp:NWProtocolTCP.Options())
        parameters.preferNoProxies = true
        let session = NWConnection(host:peer,port:port,using:parameters)
        connection = session
        session.pathUpdateHandler = { [weak self] path in
            guard let self,!self.finished,let client = self.connection,case .ready = client.state else { return }
            if !Self.matches(path,address:address,port:port) { self.finish() }
        }
        session.stateUpdateHandler = { [weak self] state in
            guard let self,!self.finished,let client = self.connection else { return }
            switch state {
            case .ready:
                guard !self.issued,Self.matches(client.currentPath,address:address,port:port),
                      let local = BpxImageAddress.local(),!local.contains(address)
                else { self.finish(); return }
                self.issued = true
                client.send(content:request,completion:.contentProcessed { [weak self] error in
                    guard let self,!self.finished,let active = self.connection else { return }
                    if error != nil { self.finish() }
                    else { self.receive(active) }
                })
            case .failed,.waiting,.cancelled:self.finish()
            default:break
            }
        }
        session.start(queue:queue)
    }
    private func load(_ url:URL,allowed:Set<String>) async throws -> Data {
        guard let request = BpxImagePolicy.request(url,allowed:allowed) else { throw Failure("图片地址未获授权") }
        return try await load(url,request:request,maxWire:BpxImagePolicy.maxWire)
    }
    // Both image and playlist requests are built by the host application.
    // No script can supply raw HTTP headers or opt out of DNS/TLS checks.
    func load(_ url:URL,request:Data,maxWire:Int) async throws -> Data {
        try Task.checkCancellation()
        guard url.scheme?.lowercased() == "https",url.user == nil,url.password == nil,let host = url.host,
              maxWire > 0,maxWire <= max(BpxImagePolicy.maxWire,10*1024*1024),
              !request.isEmpty,request.count <= 32*1024,
              let raw = UInt16(exactly:url.port ?? 443),let port = NWEndpoint.Port(rawValue:raw)
        else { throw Failure("请求地址或大小无效") }
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (pending:CheckedContinuation<Data,Error>) in
                queue.async {
                    guard !self.finished,self.ticket == nil else { pending.resume(throwing:CancellationError()); return }
                    self.wireLimit = maxWire
                    self.ticket = pending
                    self.queue.asyncAfter(deadline:.now()+12) { [weak self] in self?.finish() }
                    let operation = BlockOperation { [weak self] in
                        guard let self else { return }
                        let address = BpxImageAddress.resolve(host)
                        self.queue.async {
                            guard let address else { self.finish(); return }
                            self.connect(address,host:host,port:port,request:request)
                        }
                    }
                    self.lookup = operation
                    Self.resolver.addOperation(operation)
                }
            }
        },onCancel:{ self.queue.async { self.finish() } })
    }
    private static func decoded(_ url:URL,allowed:Set<String>,pixels:Int) async throws -> CGImage {
        let fetch = BpxImageFetch()
        let wire = try await fetch.load(url,allowed:allowed)
        guard let body = BpxImagePolicy.imageData(wire) else { throw Failure("无法读取图片") }
        return try decode(body,pixels:pixels)
    }
    private static func decode(_ body:Data,pixels:Int) throws -> CGImage {
        try Task.checkCancellation()
        let sourceOptions = [kCGImageSourceShouldCache:false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(body as CFData,sourceOptions),
              CGImageSourceGetCount(source) > 0,let type = CGImageSourceGetType(source),
              ["public.jpeg","public.png","com.compuserve.gif","org.webmproject.webp",
               "public.heic","public.heif","public.avif"].contains(type as String),
              let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width),(1...16384).contains(height),width*height <= 64_000_000
        else { throw Failure("图片格式或尺寸不受支持") }
        try Task.checkCancellation()
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                      kCGImageSourceCreateThumbnailWithTransform:true,
                                      kCGImageSourceShouldCacheImmediately:true,
                                      kCGImageSourceThumbnailMaxPixelSize:pixels]
        guard let result = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        else { throw Failure("无法读取图片") }
        try Task.checkCancellation()
        return result
    }
    static func thumbnail(_ url:URL,allowed:Set<String>) async throws -> CGImage {
        try await decoded(url,allowed:allowed,pixels:384)
    }
    struct Sticker:Sendable {
        let jpeg,preview:Data
    }
    // Reuse the single-origin, byte-limited request. Never fetch a second
    // time for the preview or on attachment. Re-encode only a static first
    // frame, without carrying source paths or metadata into a comment.
    static func sticker(_ url:URL,allowed:Set<String>) async throws -> Sticker {
        let image = try await decoded(url,allowed:allowed,pixels:2048)
        return try sticker(image)
    }
    static func localSticker(_ data:Data,thumbnail:Bool) throws -> Sticker {
        guard BpxStickerPolicy.format(data) != nil else { throw Failure("本地贴纸格式无效") }
        return try sticker(decode(data,pixels:thumbnail ? 220 : 2048))
    }
    private static func sticker(_ image:CGImage) throws -> Sticker {
        func encode(limit:Int) throws -> Data {
            try Task.checkCancellation()
            let factor = min(1.0,Double(limit)/Double(max(image.width,image.height)))
            let w = max(1,Int((Double(image.width)*factor).rounded()))
            let h = max(1,Int((Double(image.height)*factor).rounded()))
            let body = NSMutableData()
            guard let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let canvas = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,space:space,
                                         bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
                  let output = CGImageDestinationCreateWithData(body,UTType.jpeg.identifier as CFString,1,nil)
            else { throw Failure("无法准备贴纸") }
            let bounds = CGRect(x:0,y:0,width:CGFloat(w),height:CGFloat(h))
            canvas.setFillColor(red:1,green:1,blue:1,alpha:1)
            canvas.fill(bounds)
            canvas.interpolationQuality = .high
            canvas.draw(image,in:bounds)
            guard let result = canvas.makeImage() else { throw Failure("无法读取贴纸") }
            CGImageDestinationAddImage(output,result,[kCGImageDestinationLossyCompressionQuality:0.9] as CFDictionary)
            guard CGImageDestinationFinalize(output),body.length > 0,body.length <= PictureUse.maxBytes
            else { throw Failure("贴纸图片无法保存") }
            try Task.checkCancellation()
            return body as Data
        }
        return try Sticker(jpeg:encode(limit:2048),preview:encode(limit:220))
    }
}

struct BpxImageRow:View {
    let row:BpxDocumentPolicy.Row
    let allowed:Set<String>
    let active:Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private struct Request:Hashable {
        let url:URL
        let allowed:Set<String>
    }
    @State private var loaded:(request:Request,image:CGImage?)?
    private func artwork(_ url:URL) -> some View {
        let request = Request(url:url,allowed:allowed)
        return ZStack {
            RoundedRectangle(cornerRadius:8).fill(.quaternary)
            if active,let loaded,loaded.request == request {
                if let image = loaded.image {
                    Image(decorative:image,scale:1).resizable().scaledToFill()
                } else { Image(systemName:"photo").foregroundStyle(.secondary) }
            } else if active { ProgressView().controlSize(.small) }
        }
        .frame(width:104,height:65)
        .clipShape(.rect(cornerRadius:8))
        .accessibilityLabel(row.title.isEmpty ? "卡片图片" : row.title)
        .task(id:active ? request : nil) {
            guard active,!Task.isCancelled else { return }
            if loaded?.request == request,loaded?.image != nil { return }
            let image = try? await BpxImageFetch.thumbnail(url,allowed:allowed)
            guard !Task.isCancelled else { return }
            loaded = (request,image)
        }
        .onDisappear { loaded = nil }
    }
    var body:some View {
        let stack = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) :
            AnyLayout(HStackLayout(alignment:.center,spacing:10))
        stack {
            if let url = row.imageURL { artwork(url) }
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:6) {
                    if !row.title.isEmpty {
                        Text(verbatim:row.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    }
                    if !row.badge.isEmpty {
                        Text(verbatim:row.badge).font(.caption2.weight(.medium)).lineLimit(1)
                            .padding(.horizontal,6).padding(.vertical,2)
                            .background(.tint.opacity(0.14),in:.capsule)
                    }
                }
                if !row.subtitle.isEmpty { Text(verbatim:row.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                if !row.meta.isEmpty { Text(verbatim:row.meta).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
        .contentShape(Rectangle())
    }
}
