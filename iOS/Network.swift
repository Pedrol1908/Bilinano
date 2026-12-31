// GPL-3.0 · WbiUtils.kt, ApiClient.kt and LoginViewModel.kt.
// URLSession and the iOS Keychain substitute for the Android network and account stores.
import Foundation
import CryptoKit
import Security
#if canImport(zlib)
import zlib
#endif

enum WBI {
    static func form(_ params: [String: String]) -> String {
        let chars = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-._~")
        return params.sorted { $0.key < $1.key }.map { key, value in
            (key.addingPercentEncoding(withAllowedCharacters: chars) ?? "") + "=" + (value.addingPercentEncoding(withAllowedCharacters: chars) ?? "")
        }.joined(separator: "&")
    }

    static func signed(_ params: [String: String], secret: String, time: Int) -> [String: String] {
        var clean = params.mapValues { value in value.filter { !"!'()*".contains($0) } }
        clean["wts"] = String(time)
        let utf8 = Array(secret.utf8)
        let mix = Pai.mixin.compactMap { $0 < utf8.count ? utf8[$0] : nil }.prefix(32)
        var payload = Data(form(clean).utf8)
        payload.append(contentsOf: mix)
        clean["w_rid"] = Insecure.MD5.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        return clean
    }
}

// ApiClient.kt chooses the page that initiated each type of request.
struct WebContext: Equatable {
    let origin: String
    let referer: String

    init(_ url: URL, owner: String? = nil) {
        let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        func field(_ key:String) -> String? { query.first { $0.name == key }?.value }
        func number(_ value:String?) -> String? {
            guard let value, let n = Int(value), n > 0 else { return nil }
            return String(n)
        }
        let path = url.path
        let www = "https://www.bilibili.com"
        if path.hasPrefix("/x/v3/fav/") || path.hasPrefix("/x/space/fav/") {
            if let id = number(field("media_id")) {
                origin = www
                referer = www + "/list/ml" + id
            } else {
                origin = "https://space.bilibili.com"
                referer = origin + "/" + (number(field("up_mid") ?? owner).map { $0 + "/favlist" } ?? "")
            }
        } else if path.hasPrefix("/x/polymer/web-dynamic/") || path.hasPrefix("/x/dynamic/") {
            origin = "https://t.bilibili.com"
            referer = origin + "/"
        } else if url.host == "api.live.bilibili.com" {
            origin = "https://live.bilibili.com"
            referer = origin + (number(field("room_id") ?? field("id")).map { "/" + $0 } ?? "")
        } else {
            origin = www
            if path.contains("/dm/list.so") || path.hasPrefix("/x/v1/dm/") {
                referer = www + "/video/"
            } else if path.hasPrefix("/x/space/"), let mid = number(field("mid") ?? field("vmid")) {
                referer = "https://space.bilibili.com/" + mid
            } else if let bv = field("bvid"), bv.utf8.count == 12, bv.range(of:"^BV[A-Za-z0-9]{10}$",options:.regularExpression) != nil {
                referer = www + "/video/" + bv
            } else {
                referer = www
            }
        }
    }
}

private struct Profiles: Codable {
    struct Entry: Codable {
        let user: Account
        let values: [String:String]
        // First-party app authorization for device, TV playback, coin, dislike and IM services. Never a cookie.
        var hdAccess: String? = nil
    }
    var active = 0
    var historyOwners:[String:Int]?
    var historySession:UUID?
    var historyEntry:Entry? {
        let id = historyOwners?[String(active)] ?? active
        return entries.first { $0.user.id == id }
    }
    var scope:HistoryScope? {
        guard active > 0,let entry = historyEntry,let historySession else { return nil }
        return HistoryScope(primary:active,history:entry.user.id,session:historySession)
    }
    var entries: [Entry] = []
    var legacy: [String:String] = [:]
    var current: [String:String] { entries.first { $0.user.id == active }?.values ?? legacy }
}

private enum SessionVault {
    static var lookup: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "BiliPai",
         kSecAttrAccount as String: "BiliPai.Web"]
    }
    static func read() throws -> Profiles {
        var keys = lookup
        keys[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(keys as CFDictionary, &result)
        if status == errSecItemNotFound { return Profiles() }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure("请解锁设备后重试") }
        if let current = try? JSONDecoder().decode(Profiles.self, from: data) { return current }
        return Profiles(legacy: try JSONDecoder().decode([String:String].self, from: data))
    }
    static func save(_ values: Profiles) throws {
        if values.entries.isEmpty && values.legacy.isEmpty {
            let status = SecItemDelete(lookup as CFDictionary)
            guard [errSecItemNotFound, errSecSuccess].contains(status) else { throw Failure("无法清除钥匙串中的登录信息") }
            return
        }
        let attrs: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(values),
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(lookup as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(lookup.merging(attrs) { _, v in v } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure("登录信息未能写入钥匙串") }
    }
}

private final class VideoActionSessionDelegate:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// DanmakuContentRepository.fetchDanmakuSegment. HTTP and DmSegMobile
// both carry protobuf data but do not assign weights on the same scale.
struct DanmakuSegmentPayload:Sendable {
    let bytes:Data
    let weighted:Bool
    let cacheable:Bool
}

// Unary DmSegMobile only. Never accept a destination from the content,
// a redirect, or a replacement identity when an existing account is refused.
enum DanmakuGRPC {
    static let limit = 8 * 1024 * 1024
    private static let endpoint = "https://app.bilibili.com/bilibili.community.service.dm.v1.DM/DmSegMobile"
    enum Fault:Error,Equatable { case frame,service }
    enum Retry:Equatable { case stop,web,cooldown }
    struct Backoff {
        private var until:TimeInterval = 0
        func permits(_ now:TimeInterval) -> Bool { now.isFinite && now >= until }
        mutating func record(_ retry:Retry,at now:TimeInterval) {
            if retry == .cooldown,now.isFinite { until = max(until,now + 30) }
        }
    }
    static func retry(_ error:Error) -> Retry {
        if Danmaku.stopRequests(error) { return .stop }
        if let fault = error as? Fault { return fault == .service ? .web : .cooldown }
        if let issue = error as? URLError {
            switch issue.code {
            case .timedOut,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed,
                 .networkConnectionLost,.badServerResponse,.cannotDecodeContentData:
                return .cooldown
            default:return .stop
            }
        }
        return .stop
    }
    // ProtoWire.int64 / int32 / string. All fields here are positive and
    // numbered below 16. The unary request is always shorter than 64 bytes.
    private static func varint(_ number:Int) -> [UInt8] {
        var bytes:[UInt8] = []
        var value = UInt(number)
        while value >= 128 {
            bytes.append(UInt8(value & 127) | 128)
            value >>= 7
        }
        bytes.append(UInt8(value))
        return bytes
    }
    private static func integer(_ field:UInt8,_ value:Int) -> [UInt8] {
        [field << 3] + varint(value)
    }
    private static func string(_ field:UInt8,_ text:String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return [(field << 3) | 2] + varint(bytes.count) + bytes
    }
    static func body(cid:Int,number:Int) -> Data? {
        guard cid > 0,(1...Int(Int32.max)).contains(number) else { return nil }
        let message = integer(2,cid) + integer(3,1) + integer(4,number)
        return Data([0,0,0,0,UInt8(message.count)] + message)
    }
    static func request(cid:Int,number:Int,wifi:Bool,owner:Int,cookies:[String:String],
                        privateMode:Bool) -> URLRequest? {
        guard !privateMode,owner >= 0,let url = URL(string:endpoint),let payload = body(cid:cid,number:number),
              let id = cookies["buvid3"],!id.isEmpty,id.utf8.count <= 256,
              id.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 && $0 != 44 }) else { return nil }
        var header = "buvid3=" + id
        if owner > 0 {
            guard cookies["DedeUserID"] == String(owner),let session = cookies["SESSDATA"],
                  !session.isEmpty,session.utf8.count <= 8192,
                  session.utf8.allSatisfy({ (33...126).contains($0) && $0 != 59 }) else { return nil }
            header += "; DedeUserID=\(owner); SESSDATA=" + session
        } else if cookies["DedeUserID"] != nil || cookies["SESSDATA"] != nil { return nil }
        // BiliGrpcClient's app profile matches the existing HD protocol.
        // Only serialize protocol fields and the session's existing buvid3.
        // No hardware claims, generated identifiers, CSRF, or HD access token.
        let app = "android_hd"
        let build = 2001100
        var metadata = string(2,app) + string(3,"android") + integer(4,build)
        metadata += string(5,"master") + string(6,id) + string(7,"android")
        var device = integer(1,5) + integer(2,build) + string(3,id)
        device += string(4,app) + string(5,"android") + string(7,"master") + string(13,"2.0.1")
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:6)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.httpShouldHandleCookies = false
        request.allowsCellularAccess = !wifi
        request.setValue("application/grpc",forHTTPHeaderField:"Content-Type")
        request.setValue("trailers",forHTTPHeaderField:"TE")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        #if canImport(zlib)
        request.setValue("gzip,identity",forHTTPHeaderField:"grpc-accept-encoding")
        #else
        request.setValue("identity",forHTTPHeaderField:"grpc-accept-encoding")
        #endif
        request.setValue("BiliPai-iOS",forHTTPHeaderField:"User-Agent")
        request.setValue(Data(metadata).base64EncodedString(),forHTTPHeaderField:"x-bili-metadata-bin")
        request.setValue(Data(device).base64EncodedString(),forHTTPHeaderField:"x-bili-device-bin")
        request.setValue(id,forHTTPHeaderField:"buvid")
        request.setValue(header,forHTTPHeaderField:"Cookie")
        return request
    }
    // Gzip is per gRPC message, not HTTP Content-Encoding. Validate ISIZE,
    // CRC, stream end and input consumption, including a valid empty segment.
    private static func gunzip(_ data:Data) throws -> Data {
        #if canImport(zlib)
        guard data.count >= 18,data.prefix(3) == Data([31,139,8]) else { throw Fault.frame }
        let size = data.suffix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard size <= limit else { throw Fault.frame }
        var stream = z_stream()
        guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw Fault.frame }
        defer { inflateEnd(&stream) }
        var output = Data(count:size + 1)
        let status:Int32 = data.withUnsafeBytes { (src:UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dest:UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating:src.bindMemory(to:Bytef.self).baseAddress)
                stream.avail_in = uInt(src.count)
                stream.next_out = dest.bindMemory(to:Bytef.self).baseAddress
                stream.avail_out = uInt(dest.count)
                return inflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END,Int(stream.total_out) == size,stream.avail_in == 0 else { throw Fault.frame }
        output.removeLast()
        return output
        #else
        throw Fault.frame
        #endif
    }
    static func unframe(_ frame:Data,encoding:String?) throws -> Data {
        try Task.checkCancellation()
        guard (5...(limit+5)).contains(frame.count),let flag = frame.first else { throw Fault.frame }
        let size = frame.dropFirst().prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard size == frame.count - 5 else { throw Fault.frame }
        let payload = Data(frame.dropFirst(5))
        if flag == 0 { return payload }
        guard flag == 1,encoding?.lowercased() == "gzip" else { throw Fault.frame }
        return try gunzip(payload)
    }
    // Keep permission, verification and quota responses terminal for the
    // existing Danmaku.stopRequests chain (including XML and nearby segments).
    private static var denied:Failure { Failure("弹幕权重服务未授权或未返回可确认的状态",403) }
    static func checkStatus(http:Int,status:String?,message:String?) throws {
        if http != 200 {
            if [401,403,412,429,451].contains(http) { throw Failure("弹幕请求被拒绝",http) }
            if let status,!["0","4","12","13","14","15"].contains(status) { throw denied }
            if [404,408,500,502,503,504].contains(http) { throw Fault.frame }
            throw denied
        }
        guard let status else { return }
        switch status {
        case "0":return
        case "1":throw CancellationError()
        case "16":throw Failure("请重新确认登录状态",401)
        case "8":throw Failure("弹幕请求过于频繁",429)
        case "2":
            guard let message,message.utf8.count <= 64,let decoded = message.removingPercentEncoding,
                  let code = Int(decoded) else { throw denied }
            let problem = Failure("弹幕服务拒绝请求",code)
            if Danmaku.stopRequests(problem) { throw problem }
            // A known not-found or unavailable segment is local to this CID.
            if [-400,-404,-500,-503,-504].contains(code) { throw Fault.service }
            throw denied
        case "4","12","13","14","15":throw Fault.frame
        default:throw denied
        }
    }
    static func decode(_ data:Data,status:String?,encoding:String?) throws -> Data {
        // URLSession does not always expose HTTP/2 trailers. A trailers-only
        // failure must never look like a successful zero-length protobuf.
        try checkStatus(http:200,status:status,message:nil)
        if status == nil && data.isEmpty { throw denied }
        if let first = data.first,first > 1 { throw denied }
        let bytes = try unframe(data,encoding:encoding)
        if bytes.first(where:{ ![9,10,13,32].contains($0) }) == 123,
           let reply = try? Wire(data:bytes) {
            try checkStatus(http:200,status:"2",message:String(reply["code"].int))
        }
        return bytes
    }
    static func fetch(_ request:URLRequest,using session:URLSession) async throws -> Data {
        try Task.checkCancellation()
        let (bytes,raw) = try await session.bytes(for:request,delegate:VideoActionSessionDelegate())
        let task = bytes.task
        defer { task.cancel() }
        guard let initial = raw as? HTTPURLResponse,initial.url == request.url else { throw denied }
        func validate(_ response:HTTPURLResponse) throws {
            try checkStatus(http:response.statusCode,status:response.value(forHTTPHeaderField:"grpc-status"),
                            message:response.value(forHTTPHeaderField:"grpc-message"))
        }
        try validate(initial)
        guard let mime = initial.mimeType?.lowercased(),
              ["application/grpc","application/grpc+proto"].contains(mime) else { throw denied }
        guard initial.expectedContentLength <= Int64(limit + 5) else { throw Fault.frame }
        return try await withTaskCancellationHandler(operation:{
            var packet = Data()
            for try await byte in bytes {
                if packet.count % 16384 == 0 { try Task.checkCancellation() }
                guard packet.count < limit + 5 else { throw Fault.frame }
                packet.append(byte)
            }
            try Task.checkCancellation()
            let response = (task.response as? HTTPURLResponse) ?? initial
            try validate(response)
            let status = response.value(forHTTPHeaderField:"grpc-status") ?? initial.value(forHTTPHeaderField:"grpc-status")
            let encoding = response.value(forHTTPHeaderField:"grpc-encoding") ?? initial.value(forHTTPHeaderField:"grpc-encoding")
            return try decode(packet,status:status,encoding:encoding)
        },onCancel:{ task.cancel() })
    }
}

// MessageShareGrpcRepository, BiliGrpcClient and ProtoWire. These are
// unary IM calls. The receiver is a user, and the share is a type-7 card.
enum MessageCardRPC {
    enum Fault:Error { case invalid,login,rejected(Int),changed }
    enum Call {
        case suggestions(Int)
        case send(VideoMessageShare.Token)
    }
    private static let limit = 512 * 1024
    struct Writer {
        var data = Data()
        mutating func varint(_ input:Int) {
            var value = UInt(input)
            while value >= 128 {
                data.append(UInt8(value & 127) | 128)
                value >>= 7
            }
            data.append(UInt8(value))
        }
        mutating func int(_ field:Int,_ value:Int) {
            varint(field << 3)
            varint(value)
        }
        mutating func bytes(_ field:Int,_ value:Data) {
            guard !value.isEmpty else { return }
            varint((field << 3) | 2)
            varint(value.count)
            data.append(value)
        }
        mutating func string(_ field:Int,_ text:String) { bytes(field,Data(text.utf8)) }
        var base64:String { data.base64EncodedString() }
    }
    struct Reader {
        let data:Data
        var cursor = 0
        var left:Int { data.count - cursor }
        mutating func integer() throws -> UInt64 {
            var value:UInt64 = 0
            for shift in stride(from:0,through:63,by:7) {
                guard left > 0 else { throw Fault.invalid }
                let byte = data[data.startIndex + cursor]
                cursor += 1
                guard shift != 63 || byte < 2 else { throw Fault.invalid }
                value |= UInt64(byte & 127) << shift
                if byte < 128 { return value }
            }
            throw Fault.invalid
        }
        mutating func block(_ count:Int) throws -> Data {
            guard count >= 0,count <= left else { throw Fault.invalid }
            let start = data.startIndex + cursor
            cursor += count
            return data[start..<(start + count)]
        }
        mutating func next() throws -> (id:Int,number:Int?,bytes:Data?) {
            let tag = try integer()
            let id = Int(tag >> 3)
            guard (1...0x1fffffff).contains(id) else { throw Fault.invalid }
            switch tag & 7 {
            case 0:return (id,Int(exactly:try integer()),nil)
            case 1:_ = try block(8)
            case 2:
                let size = try integer()
                guard size <= UInt64(left) else { throw Fault.invalid }
                return (id,nil,try block(Int(size)))
            case 5:_ = try block(4)
            default:throw Fault.invalid
            }
            return (id,nil,nil)
        }
    }
    // CommentGrpcRepository.TranslateReply is a read-only unary call.
    // Keep its distinct origin, payload and guest headers independent of IM.
    static func commentRequest(_ key:CommentTranslationPolicy.Key,buvid:String?) throws -> URLRequest {
        let endpoint = "https://grpc.biliapi.net/bilibili.main.community.reply.v1.Reply/TranslateReply"
        guard let url = URL(string:endpoint) else { throw Fault.invalid }
        var body = Writer(),packed = Writer()
        body.int(1,key.type)
        body.int(2,key.oid)
        packed.varint(key.rpid)
        body.bytes(3,packed.data)
        return try readComment(url,body:body,buvid:buvid)
    }
    static func listRequest(_ read:MobileCommentPolicy.Read,offset:String?,cookies:[String:String]) throws -> URLRequest {
        let path = read.root == nil ? "MainList" : "DetailList"
        guard let url = URL(string:"https://grpc.biliapi.net/bilibili.main.community.reply.v1.Reply/" + path)
        else { throw Fault.invalid }
        let body = try listBody(oid:read.oid,root:read.root,mode:read.mode,offset:offset)
        let login = Passport.clean(cookies)
        var request = try readComment(url,body:body,buvid:login["buvid3"])
        // Keep login state for likes and votes on the fixed reply endpoint.
        // The dedicated read must not forward a CSRF token, app token or history login.
        var fields:[String] = []
        if let device = request.value(forHTTPHeaderField:"buvid") { fields.append("buvid3=" + device) }
        if read.scope.primary > 0 {
            guard login["DedeUserID"] == String(read.scope.primary),let session = login["SESSDATA"],
                  !session.contains(",") else { throw Fault.changed }
            fields += ["DedeUserID=\(read.scope.primary)","SESSDATA=" + session]
        } else if cookies["SESSDATA"]?.isEmpty == false || cookies["DedeUserID"]?.isEmpty == false {
            throw Fault.changed
        }
        if !fields.isEmpty { request.setValue(fields.joined(separator:"; "),forHTTPHeaderField:"Cookie") }
        return request
    }
    static func dialogRequest(_ key:VideoConversationPolicy.Key,offset:String?,buvid:String?) throws -> URLRequest {
        let endpoint = "https://grpc.biliapi.net/bilibili.main.community.reply.v1.Reply/DialogList"
        guard let url = URL(string:endpoint) else { throw Fault.invalid }
        var body = Writer()
        body.int(1,key.oid)
        body.int(2,1)
        body.int(3,key.root)
        body.int(4,key.dialog)
        if let offset {
            guard !offset.trimmed.isEmpty,offset.utf8.count <= 8192 else { throw Fault.invalid }
            var page = Writer()
            page.int(1,20)
            page.string(2,offset)
            page.int(3,0)
            body.bytes(6,page.data)
        }
        return try readComment(url,body:body,buvid:buvid)
    }
    private static func readComment(_ url:URL,body:Writer,buvid:String?) throws -> URLRequest {
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8)
        request.httpMethod = "POST"
        let framed = try frame(body.data)
        request.httpBody = framed
        if framed.first == 1 { request.setValue("gzip",forHTTPHeaderField:"grpc-encoding") }
        request.httpShouldHandleCookies = false
        request.setValue("application/grpc",forHTTPHeaderField:"Content-Type")
        request.setValue("trailers",forHTTPHeaderField:"TE")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        #if canImport(zlib)
        request.setValue("gzip,identity",forHTTPHeaderField:"grpc-accept-encoding")
        #else
        request.setValue("identity",forHTTPHeaderField:"grpc-accept-encoding")
        #endif
        request.setValue("BiliPai-iOS",forHTTPHeaderField:"User-Agent")
        var metadata = Writer(),device = Writer(),locale = Writer(),language = Writer()
        let app = "android_hd",build = 2001100
        metadata.string(2,app)
        metadata.string(3,"android")
        metadata.int(4,build)
        metadata.string(5,"master")
        device.int(1,5)
        device.int(2,build)
        // No login credentials, auth header, anti-CSRF token, text or draft.
        if let buvid,!buvid.isEmpty,buvid.utf8.count <= 256,
           buvid.utf8.allSatisfy({ (33...126).contains($0) && $0 != 44 && $0 != 59 }) {
            request.setValue(buvid,forHTTPHeaderField:"buvid")
            metadata.string(6,buvid)
            device.string(3,buvid)
        }
        metadata.string(7,"android")
        device.string(4,app)
        device.string(5,"android")
        device.string(7,"master")
        device.string(13,"2.0.1")
        language.string(1,"zh")
        language.string(2,"Hans")
        language.string(3,"CN")
        locale.bytes(1,language.data)
        locale.bytes(2,language.data)
        locale.string(3,"Asia/Shanghai")
        request.setValue(metadata.base64,forHTTPHeaderField:"x-bili-metadata-bin")
        request.setValue(device.base64,forHTTPHeaderField:"x-bili-device-bin")
        request.setValue(locale.base64,forHTTPHeaderField:"x-bili-locale-bin")
        return request
    }
    // Decode only fields consumed by the existing video comment row. Keep
    // nested replies out of the result set and never follow arbitrary links.
    struct DialogFields {
        private var numbers:[Int:Int] = [:]
        private var blobs:[Int:[Data]] = [:]
        private var dimensions:[Int:Double] = [:]
        init(_ data:Data,picture:Bool = false) throws {
            var reader = Reader(data:data)
            var count = 0
            while reader.left > 0 {
                count += 1
                guard count <= 4096 else { throw Fault.invalid }
                if count % 128 == 0 { try Task.checkCancellation() }
                var before = reader
                let field = try reader.next()
                if let bytes = field.bytes { blobs[field.id,default:[]].append(bytes) }
                else if let value = field.number { numbers[field.id] = value }
                else if picture,(2...4).contains(field.id) {
                    guard try before.integer() & 7 == 1 else { continue }
                    let data = try before.block(8)
                    let bits = data.withUnsafeBytes { $0.loadUnaligned(as:UInt64.self) }
                    let value = Double(bitPattern:UInt64(littleEndian:bits))
                    if value.isFinite,value > 0 { dimensions[field.id] = value }
                }
            }
        }
        func number(_ field:Int) -> Int { numbers[field] ?? 0 }
        func optionalNumber(_ field:Int) -> Int? { numbers[field] }
        func dimension(_ field:Int) -> Double { dimensions[field] ?? 0 }
        func all(_ field:Int) -> [Data] { blobs[field] ?? [] }
        func raw(_ field:Int) -> Data { blobs[field]?.last ?? Data() }
        func child(_ field:Int) throws -> DialogFields { try DialogFields(raw(field)) }
        func string(_ field:Int) -> String { VideoConversationPolicy.text(raw(field)) }
    }
    private static func dialogContent(_ content:DialogFields) throws -> [String:Any] {
        var result:[String:Any] = ["message":CommentTranslationPolicy.unescape(content.string(1))]
        var pictures = [[String:Any]]()
        for bytes in content.all(9).prefix(9) {
            let item = try DialogFields(bytes,picture:true)
            pictures.append(["img_src":item.string(1),"img_width":item.dimension(2),"img_height":item.dimension(3)])
        }
        result["pictures"] = pictures
        if !content.all(6).isEmpty { result["vote"] = true }
        var emotes = [String:Bool](),urls = [String:[String:Int]]()
        for bytes in content.all(3) {
            let entry = try DialogFields(bytes)
            let name = entry.string(1)
            if !name.isEmpty { emotes[name] = true }
        }
        for bytes in content.all(5) {
            let entry = try DialogFields(bytes)
            let extra = try entry.child(2).child(10)
            if !extra.all(1).isEmpty || !extra.all(2).isEmpty ||
                extra.number(1) > 0 || extra.number(2) > 0 || extra.number(5) == 1 {
                urls[entry.string(1)] = ["is_goods":1]
            }
        }
        result["emote"] = emotes
        result["urls"] = urls
        return result
    }
    private static func dialogRow(_ bytes:Data,key:VideoConversationPolicy.Key) throws -> Remark {
        let row = try DialogFields(bytes)
        let id = row.number(2)
        guard id > 0,id != key.root,[0,key.oid].contains(row.number(3)),[0,1].contains(row.number(4)),
              [0,key.root].contains(row.number(6)),id == key.dialog || [0,key.dialog].contains(row.number(8)) else {
            throw Fault.invalid
        }
        let member = try row.child(13),control = try row.child(14)
        let author:[String:Any] = ["mid":member.number(1),"uname":member.string(2),"avatar":member.string(4)]
        let flags:[String:Any] = ["location":control.string(25),"translation_switch":control.number(37)]
        let labels = try control.all(19).prefix(32).map { data -> [String:String] in
            let label = try DialogFields(data)
            return ["text_content":label.string(1)]
        }
        let raw:[String:Any] = [
            "rpid":id,"root":key.root,"parent":row.number(7),"dialog":key.dialog,
            "mid":row.number(5),"like":min(row.number(9),Int(Int32.max)),
            "ctime":min(row.number(10),253402300799),"count":row.number(11),
            "member":author,"action":control.number(1),"reply_control":flags,"card_label":labels,
            "content":try dialogContent(row.child(12))
        ]
        guard let reply = Remark(Wire(raw)) else { throw Fault.invalid }
        return reply
    }
    static func dialogResponse(_ bytes:Data,key:VideoConversationPolicy.Key) throws -> VideoConversationPolicy.Page {
        guard !bytes.isEmpty,bytes.count <= limit else { throw Fault.invalid }
        let root = try DialogFields(bytes)
        let cursor = try root.child(1),control = try root.child(2),page = try root.child(5)
        let ended = cursor.number(4) != 0
        let raw = page.raw(1)
        guard root.all(3).count <= 200,raw.count <= 8192,let offset = String(data:raw,encoding:.utf8),
              ended || !offset.trimmed.isEmpty else { throw Fault.invalid }
        var seen = Set<String>(),rows = [Remark]()
        for data in root.all(3) {
            try Task.checkCancellation()
            let item = try dialogRow(data,key:key)
            if seen.insert(item.id).inserted { rows.append(item) }
        }
        let total = control.number(16)
        return .init(items:rows,next:ended ? nil : offset,total:total > 0 ? total : nil,disabled:control.number(13) != 0)
    }
    static func commentResponse(_ bytes:Data,rpid:Int) throws -> String? {
        guard rpid > 0,bytes.count <= limit else { throw Fault.invalid }
        var root = Reader(data:bytes)
        var translated:String?
        var matched = false
        while root.left > 0 {
            try Task.checkCancellation()
            let pair = try root.next()
            guard pair.id == 1,let data = pair.bytes else { continue }
            var entry = Reader(data:data)
            var id:Int?,value:Data?
            while entry.left > 0 {
                let field = try entry.next()
                if field.id == 1 {
                    guard id == nil,let found = field.number else { throw Fault.invalid }
                    id = found
                }
                if field.id == 2 {
                    guard value == nil,let contents = field.bytes else { throw Fault.invalid }
                    value = contents
                }
            }
            guard id == rpid else { continue }
            guard !matched,let value else { throw Fault.invalid }
            matched = true
            var reply = Reader(data:value)
            while reply.left > 0 {
                let field = try reply.next()
                guard field.id == 17,let content = field.bytes else { continue }
                var message = Reader(data:content)
                while message.left > 0 {
                    let part = try message.next()
                    guard part.id == 1 else { continue }
                    guard translated == nil,let raw = part.bytes,raw.count <= 16384,
                          let text = String(data:raw,encoding:.utf8) else { throw Fault.invalid }
                    translated = CommentTranslationPolicy.unescape(text).trimmed
                }
            }
        }
        return translated
    }
    static func receipt(_ data:Data) throws -> Int {
        var reply = Reader(data:data)
        var key:Int?
        while reply.left > 0 {
            let field = try reply.next()
            guard field.id == 1 else { continue }
            guard key == nil,let value = field.number,value > 0 else { throw Fault.invalid }
            key = value
        }
        guard let key else { throw Fault.invalid }
        return key
    }
    static func recipients(_ data:Data,owner:Int,count:Int) throws -> [VideoMessageShare.Recipient] {
        var reply = Reader(data:data)
        var seen:Set<Int> = [owner]
        var rows:[VideoMessageShare.Recipient] = []
        while reply.left > 0 {
            try Task.checkCancellation()
            let field = try reply.next()
            guard field.id == 1 else { continue }
            guard let row = field.bytes,row.count <= 16_384 else { throw Fault.invalid }
            var member = Reader(data:row)
            var mid:Int?
            var name = "",avatar = ""
            while member.left > 0 {
                let part = try member.next()
                switch part.id {
                case 1:
                    guard mid == nil,let value = part.number else { throw Fault.invalid }
                    mid = value
                case 2:
                    if let bytes = part.bytes,bytes.count <= 1024 { name = String(decoding:bytes,as:UTF8.self).trimmed }
                case 3:
                    if let bytes = part.bytes,bytes.count <= 4096,
                       let url = String(data:bytes,encoding:.utf8)?.secureURL,
                       let host = url.host?.lowercased(),host.hasSuffix(".hdslb.com"),
                       url.user == nil,url.password == nil,url.port == nil || url.port == 443 {
                        avatar = url.absoluteString
                    }
                default:break
                }
            }
            guard let mid,mid > 0,seen.insert(mid).inserted,rows.count < count else { continue }
            rows.append(.init(id:mid,name:name.or("UID " + String(mid)),avatar:avatar))
        }
        return rows
    }
    private static func frame(_ message:Data) throws -> Data {
        guard !message.isEmpty,message.count <= limit else { throw Fault.invalid }
        var data = message
        var flag:UInt8 = 0
        #if canImport(zlib)
        if message.count > 64 {
            var stream = z_stream()
            guard deflateInit2_(&stream,Z_DEFAULT_COMPRESSION,Z_DEFLATED,31,8,Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Fault.invalid }
            defer { deflateEnd(&stream) }
            var compressed = Data(count:Int(deflateBound(&stream,uLong(message.count))))
            let status:Int32 = message.withUnsafeBytes { (src:UnsafeRawBufferPointer) in
                compressed.withUnsafeMutableBytes { (dest:UnsafeMutableRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating:src.bindMemory(to:Bytef.self).baseAddress)
                    stream.avail_in = uInt(src.count)
                    stream.next_out = dest.bindMemory(to:Bytef.self).baseAddress
                    stream.avail_out = uInt(dest.count)
                    return deflate(&stream,Z_FINISH)
                }
            }
            guard status == Z_STREAM_END,stream.avail_in == 0 else { throw Fault.invalid }
            data = Data(compressed.prefix(Int(stream.total_out)))
            flag = 1
        }
        #endif
        var header = Data([flag])
        for shift in [24,16,8,0] { header.append(UInt8(truncatingIfNeeded:data.count >> shift)) }
        header.append(data)
        return header
    }
    static func request(_ call:Call,scope:HistoryScope,cookies:[String:String],access:String?) throws -> URLRequest {
        let login = Passport.clean(cookies)
        guard scope.primary > 0,login["DedeUserID"] == String(scope.primary),
              let session = login["SESSDATA"],let csrf = login["bili_jct"],
              let buvid = login["buvid3"],buvid.utf8.count <= 256,!buvid.contains(",") else { throw Fault.login }
        let method:String
        var body = Writer()
        switch call {
        case .suggestions(let count):
            method = "ShareList"
            body.int(1,min(30,max(1,count)))
        case .send(let token):
            guard token.scope == scope,!token.noteOnly,token.receiver > 0,token.receiver != scope.primary,
                  token.content.utf8.count <= 65_536 else { throw Fault.invalid }
            method = "SendMsg"
            var inner = Writer()
            inner.int(1,scope.primary)
            inner.int(2,1)
            inner.int(3,token.receiver)
            inner.int(5,7)
            inner.string(6,token.content)
            inner.int(8,max(0,Int(Date.now.timeIntervalSince1970)))
            inner.int(16,1)
            body.bytes(1,inner.data)
            body.string(5,UUID().uuidString.lowercased())
        }
        let base = "https://app.bilibili.com/bilibili.im.interface.v1.ImInterface/"
        guard let url = URL(string:base + method) else { throw Fault.invalid }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = try frame(body.data)
        request.setValue("application/grpc",forHTTPHeaderField:"Content-Type")
        request.setValue("trailers",forHTTPHeaderField:"TE")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        #if canImport(zlib)
        request.setValue("gzip",forHTTPHeaderField:"grpc-encoding")
        request.setValue("gzip,identity",forHTTPHeaderField:"grpc-accept-encoding")
        #else
        request.setValue("identity",forHTTPHeaderField:"grpc-accept-encoding")
        #endif
        // Keep the current account's credentials on the fixed first-party
        // service. HD authorization is optional and is never a cookie.
        let header = "buvid3=" + buvid + "; SESSDATA=" + session + "; bili_jct=" + csrf + "; DedeUserID=" + String(scope.primary)
        request.setValue(header,forHTTPHeaderField:"Cookie")
        request.setValue(buvid,forHTTPHeaderField:"buvid")
        request.setValue("BiliPai-iOS",forHTTPHeaderField:"User-Agent")
        let app = "android_hd",build = 2001100
        var metadata = Writer()
        if let access,!access.isEmpty {
            guard access.utf8.count <= 1024,access.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Fault.login }
            metadata.string(1,access)
            request.setValue("identify_v1 " + access,forHTTPHeaderField:"authorization")
        }
        metadata.string(2,app)
        metadata.string(3,"android")
        metadata.int(4,build)
        metadata.string(5,"master")
        metadata.string(6,buvid)
        metadata.string(7,"android")
        var device = Writer()
        device.int(1,5)
        device.int(2,build)
        device.string(3,buvid)
        device.string(4,app)
        device.string(5,"android")
        device.string(7,"master")
        device.string(13,"2.0.1")
        var fawkes = Writer()
        fawkes.string(1,app)
        fawkes.string(2,"prod")
        fawkes.string(3,String(UUID().uuidString.lowercased().prefix(8)))
        var locale = Writer(),language = Writer()
        language.string(1,"zh")
        language.string(2,"Hans")
        language.string(3,"CN")
        locale.bytes(1,language.data)
        locale.bytes(2,language.data)
        locale.string(3,"Asia/Shanghai")
        var network = Writer()
        network.int(1,1)
        request.setValue(metadata.base64,forHTTPHeaderField:"x-bili-metadata-bin")
        request.setValue(device.base64,forHTTPHeaderField:"x-bili-device-bin")
        request.setValue(fawkes.base64,forHTTPHeaderField:"x-bili-fawkes-req-bin")
        request.setValue(network.base64,forHTTPHeaderField:"x-bili-network-bin")
        request.setValue(locale.base64,forHTTPHeaderField:"x-bili-locale-bin")
        return request
    }
    static func fetch(_ request:URLRequest,using session:URLSession) async throws -> Data {
        let readingList = request.url?.host == "grpc.biliapi.net" &&
            ["MainList","DetailList"].contains(request.url?.lastPathComponent ?? "")
        let responseLimit = readingList ? 2 * 1024 * 1024 : limit
        try Task.checkCancellation()
        let (bytes,raw) = try await session.bytes(for:request,delegate:VideoActionSessionDelegate())
        let task = bytes.task
        defer { task.cancel() }
        func accept(_ response:HTTPURLResponse) throws {
            guard response.url == request.url else { throw Fault.invalid }
            switch response.statusCode {
            case 200:break
            case 401:throw Fault.login
            case 403,412,429:throw Fault.rejected(response.statusCode)
            default:
                if readingList,![404,408,500,502,503,504].contains(response.statusCode) {
                    throw Fault.rejected(response.statusCode)
                }
                throw Fault.invalid
            }
            if let status = response.value(forHTTPHeaderField:"grpc-status"),status != "0" {
                let message = response.value(forHTTPHeaderField:"grpc-message")?.removingPercentEncoding ?? ""
                let code = Int(message)
                if status == "16" || (status == "2" && code == -101) { throw Fault.login }
                if readingList,status == "1" { throw CancellationError() }
                if readingList,status == "2",let code,code != 0 { throw Fault.rejected(code) }
                if readingList,!["2","3","4","7","8","12","13","14","15"].contains(status) {
                    throw Fault.rejected(403)
                }
                if status == "7" { throw Fault.rejected(403) }
                if status == "8" { throw Fault.rejected(429) }
                if status == "3" { throw Fault.rejected(-400) }
                if status == "2",let code,[-111,-352,-400,-403,-404,-412,-509].contains(code) {
                    throw Fault.rejected(code)
                }
                throw Fault.invalid
            }
            guard let mime = response.mimeType?.lowercased(),
                  ["application/grpc","application/grpc+proto"].contains(mime),
                  response.expectedContentLength <= Int64(responseLimit + 5) else { throw Fault.invalid }
        }
        guard let first = raw as? HTTPURLResponse else { throw Fault.invalid }
        try accept(first)
        return try await withTaskCancellationHandler(operation:{
            var frame = Data()
            for try await byte in bytes {
                if frame.count % 4096 == 0 { try Task.checkCancellation() }
                guard frame.count < responseLimit + 5 else { throw Fault.invalid }
                frame.append(byte)
            }
            try Task.checkCancellation()
            let final = (task.response as? HTTPURLResponse) ?? first
            try accept(final)
            // URLSession may hide HTTP/2 trailers. A missing status alone
            // cannot acknowledge a send. Require a single frame and msg_key.
            let encoding = final.value(forHTTPHeaderField:"grpc-encoding") ?? first.value(forHTTPHeaderField:"grpc-encoding")
            let data = try DanmakuGRPC.unframe(frame,encoding:encoding)
            guard data.count <= responseLimit else { throw Fault.invalid }
            return data
        },onCancel:{ task.cancel() })
    }
}

extension VideoConversationPolicy {
    static func request(_ key:Key,offset:String?,buvid:String?) throws -> URLRequest {
        try MessageCardRPC.dialogRequest(key,offset:offset,buvid:buvid)
    }
    static func response(_ bytes:Data,key:Key) throws -> Page {
        try MessageCardRPC.dialogResponse(bytes,key:key)
    }
}

extension CommentTranslationPolicy {
    static func request(_ key:Key,buvid:String?) throws -> URLRequest {
        try MessageCardRPC.commentRequest(key,buvid:buvid)
    }
    static func response(_ bytes:Data,rpid:Int) throws -> String? {
        try MessageCardRPC.commentResponse(bytes,rpid:rpid)
    }
}

// A card and its optional note have separate acknowledgements. Only a
// positive card receipt creates a one-use permit for the matching text.
private struct VideoMessageDelivery {
    private struct Key:Hashable {
        let scope:HistoryScope
        let receiver:Int
        let aid:Int
        init(_ token:VideoMessageShare.Token) {
            scope = token.scope
            receiver = token.receiver
            aid = token.aid
        }
    }
    private struct Permit:Equatable {
        let key:Key
        let card:Data
        let note:Data
        init(_ token:VideoMessageShare.Token) {
            key = Key(token)
            card = Data(SHA256.hash(data:Data(token.content.utf8)))
            note = Data(SHA256.hash(data:Data(token.note.utf8)))
        }
    }
    private var active:[Key:UUID] = [:]
    private var permits:[UUID:Permit] = [:]
    private var claimed = Set<UUID>()

    mutating func begin(_ token:VideoMessageShare.Token,note:Bool) -> Bool {
        let key = Key(token)
        guard token.noteOnly == note,token.id != token.attempt,!claimed.contains(token.attempt),
              active[key] == nil,key.scope.primary > 0,key.receiver > 0,key.receiver != key.scope.primary,
              key.aid > 0,CacheJob.validBV(token.bv),token.url.scheme == "https",
              token.url.host == "www.bilibili.com",token.url.path == "/video/" + token.bv,
              token.url.user == nil,token.url.password == nil,token.url.port == nil,token.url.fragment == nil,
              token.content.utf8.count <= 65_536,token.note.utf16.count <= 100,
              token.note == token.note.trimmed,!token.note.utf8.contains(0),
              let card = try? Wire(data:Data(token.content.utf8)),
              card["source"].actionCount.intValue == 5,card["id"].text == String(key.aid),
              card["url"].text == token.url.absoluteString,!card["title"].text.trimmed.isEmpty else { return false }
        if note {
            guard !token.note.isEmpty,permits[token.id] == Permit(token) else { return false }
            permits[token.id] = nil
        } else {
            guard claimed.insert(token.id).inserted else { return false }
        }
        claimed.insert(token.attempt)
        active[key] = token.attempt
        return true
    }
    mutating func finish(_ token:VideoMessageShare.Token,result:VideoMessageShare.Result) {
        let key = Key(token)
        guard active[key] == token.attempt else { return }
        active[key] = nil
        guard !token.note.isEmpty else { return }
        switch result {
        case .sent(let value) where !token.noteOnly && value > 0:
            permits[token.id] = Permit(token)
        case .rejected where token.noteOnly:
            permits[token.id] = Permit(token)
        default:break
        }
    }
}

// VideoDynamicShareRepository.shareResource + ContentDynamicShareSheet.
// One actor owns this ledger. The form and the dynamic have separate POSTs.
// A retry is a new attempt against the *same* already published draft.
struct VideoShareDelivery:Sendable {
    private struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let aid:Int
        init(_ token:VideoDynamicShare.Token) {
            scope = token.target.scope
            aid = token.target.aid
        }
    }
    private struct Receipt:Equatable,Sendable {
        let target:VideoDynamicShare.Target
        let draft:Data
        let comment:Data
        init(_ token:VideoDynamicShare.Token) {
            target = token.target
            // Retain neither the user's text nor the POST body after a failure.
            draft = Data(SHA256.hash(data:token.dynamic))
            comment = Data(SHA256.hash(data:Data(WBI.form(token.comment ?? [:]).utf8)))
        }
    }
    private var active:[Key:VideoDynamicShare.Token] = [:]
    private var claimed = Set<UUID>()
    private var retry:[UUID:Receipt] = [:]

    mutating func begin(_ token:VideoDynamicShare.Token) -> Bool {
        let key = Key(token)
        guard key.scope.primary > 0,key.aid > 0,CacheJob.validBV(token.target.bv),
              active[key] == nil,token.id != token.attempt,!claimed.contains(token.attempt),
              let body = try? Wire(data:token.dynamic),
              body["dyn_req"]["scene"].actionCount.intValue == 5,
              body["web_repost_src"]["revs_id"]["rid"].actionCount.intValue == key.aid,
              body["web_repost_src"]["revs_id"]["dyn_type"].actionCount.intValue == 8 else { return false }
        if let form = token.comment {
            guard form["oid"] == String(key.aid),form["type"] == "1",form["plat"] == "1",
                  let message = form["message"],!message.trimmed.isEmpty,message.utf16.count <= 2000,
                  form.count == 4 else { return false }
        }
        if token.commentOnly {
            guard token.comment != nil,retry[token.id] == Receipt(token) else { return false }
            retry[token.id] = nil
        } else {
            guard claimed.insert(token.id).inserted else { return false }
        }
        claimed.insert(token.attempt)
        active[key] = token
        return true
    }
    @discardableResult
    mutating func finish(_ token:VideoDynamicShare.Token,result:VideoDynamicShare.Result) -> Bool {
        let key = Key(token)
        guard active[key] == token else { return false }
        active[key] = nil
        if result == .retryComment,token.comment != nil {
            retry[token.id] = Receipt(token)
        }
        return true
    }
    static func matches(_ root:Wire,target:VideoDynamicShare.Target) -> Bool {
        let data = root["data"]
        return VideoMutation.responseCode(root) == 0 && data["redirect_url"].text.trimmed.isEmpty &&
            data["bvid"].text == target.bv && data["aid"].actionCount.intValue == target.aid
    }
    static func outcome(_ root:Wire,comment:Bool) -> VideoDynamicShare.Result {
        guard let code = VideoMutation.responseCode(root) else { return comment ? .commentUncertain : .uncertain }
        if comment,code == 0,CommentPostPolicy.receipt(root.payload) == nil { return .commentUncertain }
        if code == 0 { return .done }
        return comment ? .retryComment : .failed
    }
}

actor Service {
    static let shared = Service()
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let deviceID = UUID().uuidString.lowercased()
    static let site = "https://www.bilibili.com/"
    private var cookies = (try? SessionVault.read().current) ?? [:]
    private var generation = 0
    private var segmentBackoff = DanmakuGRPC.Backoff()
    private var commentRoutes = MobileCommentPolicy.Memo()
    var playbackRevision:Int { generation }
    private var qualityCooldown = Streams.QualityCooldown()
    private var wbi = ""
    private var broadcasts = CreatorBroadcastCache()
    func clearCreatorBroadcasts() { broadcasts.clear() }
    private func detachBroadcast(_ lease:CreatorBroadcastCache.Lease) { broadcasts.release(lease) }
    func creatorBroadcast(_ owner:CreatorBroadcast.Owner) async throws -> CreatorBroadcast {
        let version = generation
        guard owner.mid > 0,!UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        try validateSession(owner.scope,version:version)
        if let value = broadcasts.cached(owner,now:ProcessInfo.processInfo.systemUptime) { return value }
        let lease = broadcasts.acquire(owner) {
            Task { [self] in
                try self.validateSession(owner.scope,version:version)
                guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
                let fields = try CreatorBroadcast.fields(mid:owner.mid,time:Int(Date.now.timeIntervalSince1970))
                let result = try await self.exchange(.getSpaceAggregate,fields,override:[:])
                try self.validateSession(owner.scope,version:version)
                return try CreatorBroadcast.read(Wire(data:result.0),mid:owner.mid)
            }
        }
        return try await withTaskCancellationHandler {
            defer { broadcasts.release(lease) }
            let value = try await lease.job.value
            try validateSession(owner.scope,version:version)
            guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            try broadcasts.commit(value,lease:lease,now:ProcessInfo.processInfo.systemUptime)
            return value
        } onCancel: {
            Task { await self.detachBroadcast(lease) }
        }
    }
    private var details = VideoDetailCache()
    private var fetching: [String: (id:UUID, task:Task<VideoMetadata,Error>)] = [:]

    // SharedContentRepository.collectionEpisodeAccessLabel. Visible
    // collection rows share the ordinary metadata cache and in-flight task.
    private var collectionBadgeSlots = 0
    private var collectionBadgeWaiters:[CheckedContinuation<Void,Never>] = []
    func collectionBadge(_ bv:String,aid:Int,scope:HistoryScope) async throws -> Bool {
        guard CacheJob.validBV(bv),!UserDefaults.standard.bool(forKey:"privateMode") else { return false }
        let version = generation
        try validateSession(scope,version:version)
        if collectionBadgeSlots < 3 { collectionBadgeSlots += 1 }
        else {
            await withCheckedContinuation { waiter in collectionBadgeWaiters.append(waiter) }
        }
        defer {
            if collectionBadgeWaiters.isEmpty { collectionBadgeSlots -= 1 }
            else { collectionBadgeWaiters.removeFirst().resume() }
        }
        // A row may have scrolled away or the user may have signed out
        // while queued. Cancelled rows release their permit without fetching.
        try validateSession(scope,version:version)
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { return false }
        let detail = try await videoDetail(bv)
        try validateSession(scope,version:version)
        return detail.guide.collectionExclusive && EpisodeSheetPolicy.matches(bv:bv,aid:aid,
                    detailBV:detail.media.bv,detailAid:detail.media.aid)
    }

    // Both portrait and detail resolve only after the user accepts the typed
    // BAS target. A queued lookup cannot silently adopt a new login.
    func basMedia(_ request:BasNavigation.Request) async throws -> Media? {
        let version = generation
        let scope = request.origin.scope
        try validateSession(scope,version:version)
        let target = request.target
        let result:Media?
        switch target.destination {
        case .video,.bvid:
            guard let code = target.videoCode else { return nil }
            let info = try await videoDetail(code)
            result = target.video(info)
        case .bangumi(let season,let episode):
            let fields:[String:String]
            if let episode { fields = ["ep_id":String(episode)] }
            else if let season { fields = ["season_id":String(season)] }
            else { return nil }
            let info = try await seasonRequest(.getSeasonDetail,fields,scope:scope)
            result = target.bangumi(info)
        }
        try validateSession(scope,version:version)
        return result
    }
    func videoDetail(_ bv:String) async throws -> VideoMetadata {
        try Task.checkCancellation()
        let version = generation
        if let result = details.cached(bv) { return result }
        if let job = fetching[bv] {
            let result = try await job.task.value
            guard generation == version else { throw CancellationError() }
            try Task.checkCancellation()
            return result
        }
        let id = UUID()
        let task = Task {
            let data = try await request(.getVideoInfo, ["bvid":bv])
            try Task.checkCancellation()
            return try VideoMetadata(data, expected:bv)
        }
        fetching[bv] = (id,task)
        defer { if fetching[bv]?.id == id { fetching[bv] = nil } }
        let result = try await task.value
        guard generation == version else { throw CancellationError() }
        details.insert(result)
        try Task.checkCancellation()
        return result
    }
    // Only warm an ordinary video with an existing playback session. Do not
    // join a foreground metadata task or start a separate credentials refresh.
    func warmContinuation(_ target:Media,key:NextContinuation.Key,portrait:Bool = false,cellular:Bool = false) async throws
        -> (detail:VideoMetadata,part:String,streams:Streams,revision:Int) {
        let revision = generation
        try validateSession(key.scope,version:revision)
        guard target.key == key.target,target.episode == 0,target.kind == .video,
              CacheJob.validBV(target.bv),!wbi.isEmpty else { throw CancellationError() }
        let detail:VideoMetadata
        if let cached = details.cached(target.bv) { detail = cached }
        else {
            let response = try await exchange(.getVideoInfo,["bvid":target.bv],wifi:!cellular,preheat:true,portraitWarm:portrait)
            try validateSession(key.scope,version:revision)
            detail = try VideoMetadata(decode(response.0),expected:target.bv)
        }
        let item = try detail.playbackSelection(target,requireExact:true).item
        guard item.cid > 0,item.interactive != true,item.key != key.source,
              !wbi.isEmpty,Date.now.timeIntervalSince(keyTime) < 1800 else { throw CancellationError() }
        let qn = key.discoveryQuality
        let params = ["bvid":item.bv,"cid":String(item.cid),"qn":String(qn),"fnver":"0","fnval":"4048",
                      "fourk":"1","voice_balance":"1"]
        let fields = WBI.signed(params,secret:wbi,time:Int(Date.now.timeIntervalSince1970))
        let response = try await exchange(.getPlayUrl,fields,wifi:!cellular,preheat:true,portraitWarm:portrait)
        try validateSession(key.scope,version:revision)
        let payload = try decode(response.0)
        try Streams.requireAccess(payload)
        let preference = TrackPreference(first:key.first,second:key.second,audio:key.audio,cdn:key.cdn)
        let streams = try Streams(payload,preference:preference)
        let audio = streams.selection(key.audio,rate:key.speed)
        guard !streams.needsSound(audio,listen:false) else { throw CancellationError() }
        return (detail,item.key,streams,revision)
    }

    func probeCache(_ item:Media,owner:Int) async throws -> FeedCacheRequest.Probe {
        let version = generation
        guard owner > 0,cookies["DedeUserID"] == String(owner) else { throw CancellationError() }
        do {
            let info = try await videoDetail(item.bv)
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            let parts = CacheJob.candidates(info.resolve(info.media),parts:info.parts)
            guard let first = parts.first else { throw Failure("无法取得分集") }
            let streams = try await streams(for:first,quality:80)
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            return FeedCacheRequest.Probe(bv:item.bv,parts:parts,qualities:Set(streams.choices.map(\.id)))
        } catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard generation == version else { throw CancellationError() }
            let code = (error as? Failure)?.code ?? 0
            return FeedCacheRequest.Probe(bv:item.bv,issue:error.localizedDescription,
                restricted:[-101,-352,-412,401,412,429,451].contains(code))
        }
    }
    private var keyTime = Date.distantPast
    private var pendingKey: Task<String, Error>?
    private let http: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 35
        http = URLSession(configuration: config, delegate: SameOrigin(), delegateQueue: nil)
    }

    private func exchange(_ api: Endpoint, _ query: [String: String], override: [String: String]? = nil, json: Data? = nil, verification: LoginContinuation? = nil, image:ImageForm? = nil, wifi:Bool = false, videoAction:Bool = false, preheat:Bool = false, portraitWarm:Bool = false, videoShare:Bool = false, commentProbe:Bool = false) async throws -> (Data, HTTPURLResponse) {
        let snapshot = generation
        var fields = query
        let login = api.url.hasPrefix("https://passport.bilibili.com/")
        let asQuery = json != nil || (login && api.url.contains("/passport-tv-login/"))
        let session = override ?? (login ? [:] : cookies)
        if api.post && !login {
            guard let csrf = session["bili_jct"], !csrf.isEmpty else { throw Failure("请先登录", -101) }
            if api.url != Endpoint.coinVideoApp.url { fields["csrf"] = csrf }
            if api.url.contains("api.vc.bilibili.com/") ||
                [Endpoint.likeDynamic.url,Endpoint.sendLiveDanmaku.url,Endpoint.deleteFeedItem.url,Endpoint.setFeedNotice.url].contains(api.url) {
                fields["csrf_token"] = csrf
            }
            if let uid = fields["msg[sender_uid]"], uid != session["DedeUserID"] { throw Failure("账号已切换") }
        }
        let body = WBI.form(fields)
        guard let url = URL(string: api.url + ((api.post && !asQuery) || body.isEmpty ? "" : "?" + body)),
              url.scheme == "https", let host = url.host, host.hasSuffix(".bilibili.com") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        if commentProbe {
            guard !api.post,[Endpoint.getReplyListMain.url,Endpoint.getReplyReply.url,Endpoint.getReplyDetail.url].contains(api.url)
            else { throw URLError(.badURL) }
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-cache, no-store",forHTTPHeaderField:"Cache-Control")
        }
        request.allowsCellularAccess = !wifi && !preheat
        if preheat {
            try Task.checkCancellation()
            let defaults = UserDefaults.standard
            let dataAllowed = portraitWarm && !wifi && defaults.bool(forKey:"portraitMobileMetadata")
            let enabled = portraitWarm ? (wifi || dataAllowed) : defaults.bool(forKey:"prefetchVideo")
            guard !api.post,enabled,!defaults.bool(forKey:"privateMode"),!ProcessInfo.processInfo.isLowPowerModeEnabled,
                  !portraitWarm || api.url == Endpoint.getVideoInfo.url || api.url == Endpoint.getPlayUrl.url
            else { throw CancellationError() }
            request.allowsCellularAccess = dataAllowed
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = dataAllowed
            request.timeoutInterval = 5
        }
        if api.url == Endpoint.getSearchSuggest.url { request.timeoutInterval = 1.8 }
        if api.url == Endpoint.getDanmakuView.url { request.timeoutInterval = 3 }
        if api.url == Endpoint.getPlayerInfo.url,override != nil { request.timeoutInterval = 3 }
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        let page = WebContext(url,owner:session["DedeUserID"])
        let secureFlow = [Endpoint.sendSmsCodeByApp.url, Endpoint.loginBySmsApp.url, Endpoint.loginByPasswordApp.url,
                          Endpoint.safeCenterGetInfo.url, Endpoint.safeCenterPreCapture.url,
                          Endpoint.safeCenterSendSms.url, Endpoint.safeCenterVerifySms.url,
                          Endpoint.oauth2AccessToken.url].contains(api.url)
        let publicSpace = api.url == Endpoint.getSpaceAggregate.url
        if publicSpace {
            guard !api.post,override?.isEmpty == true,session.isEmpty,host == "app.bilibili.com",
                  url.path == "/x/v2/space",!UserDefaults.standard.bool(forKey:"privateMode"),
                  Set(fields.keys) == ["appkey","sign","vmid","ts","build","version","c_locale","channel",
                                       "mobi_app","platform","s_locale","statistics"] else { throw CancellationError() }
            request.timeoutInterval = 5
            request.httpShouldHandleCookies = false
            request.setValue("Mozilla/5.0 BiliDroid/8.43.0 (bbcallen@gmail.com) os/android model/android mobi_app/android build/8430300 channel/master innerVer/8430300 osVer/15 network/2",forHTTPHeaderField:"User-Agent")
            request.setValue("cronet",forHTTPHeaderField:"bili-http-engine")
            request.setValue("prod",forHTTPHeaderField:"env")
            request.setValue("android64",forHTTPHeaderField:"app-key")
            request.setValue("sh001",forHTTPHeaderField:"x-bili-aurora-zone")
        } else if secureFlow {
            request.setValue("android_hd",forHTTPHeaderField:"app-key")
            request.setValue(Passport.loginBuvid,forHTTPHeaderField:"buvid")
            if let verification, api.url == Endpoint.safeCenterSendSms.url || api.url == Endpoint.safeCenterVerifySms.url {
                request.setValue(verification.url.absoluteString,forHTTPHeaderField:"Referer")
            }
        } else {
            request.setValue(page.referer, forHTTPHeaderField: "Referer")
            request.setValue(page.origin, forHTTPHeaderField: "Origin")
        }
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if !session.isEmpty {
            request.setValue(session.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        if api.post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            if let image {
                guard api.url == Endpoint.uploadCommentImage.url || api.url == Endpoint.uploadPrivateMessageImage.url else {
                    throw Failure("图片上传位置异常")
                }
                request.setValue("multipart/form-data; boundary=" + image.boundary,forHTTPHeaderField:"Content-Type")
                request.httpBody = image.body
            } else if let json {
                request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.httpBody = json
            } else if !asQuery { request.httpBody = Data(body.utf8) }
        }
        #if DEBUG && targetEnvironment(simulator)
        // This isolated UI fixture never connects to Passport or returns a login session.
        if ProcessInfo.processInfo.arguments.contains("--sms-input-check") {
            guard request.httpMethod == "POST",url.query == nil,
                  request.value(forHTTPHeaderField:"Cookie") == nil,
                  let body = request.httpBody.flatMap({ String(data:$0,encoding:.utf8) }),
                  let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)
            else { throw CancellationError() }
            let fields = body.split(separator:"&").map(String.init)
            guard fields.contains("cid=86"),fields.contains("tel=17300000000"),
                  Set(fields.map { String($0.prefix { $0 != "=" }) }).count == fields.count else { throw CancellationError() }
            if ProcessInfo.processInfo.arguments.contains("--sms-web-error") {
                guard fields.contains("source=main_web") else { throw CancellationError() }
                if api.url == Endpoint.loginBySms.url {
                    guard fields.contains("code=000012"),fields.contains("captcha_key=offline-unit-test"),
                          !fields.contains(where:{ $0.hasPrefix("validate=") }) else { throw CancellationError() }
                    return (Data(#"{"code":86005,"message":"fixture"}"#.utf8),response)
                }
                guard api.url == Endpoint.sendSmsCode.url,fields.contains("validate=offline-proof"),
                      !fields.contains(where:{ $0.hasPrefix("code=") }) else { throw CancellationError() }
            } else if api.url != Endpoint.sendSmsCodeByApp.url { throw CancellationError() }
            return (Data(#"{"code":0,"data":{"captcha_key":"offline-unit-test"}}"#.utf8),response)
        }
        #endif
        if videoAction {
            guard !login, !asQuery, api.post, request.url?.query == nil, request.httpBody != nil,
                  override == nil, json == nil, image == nil else { throw URLError(.badURL) }
        }
        if videoShare {
            // ApiClient.createFeedDynamic requires csrf in the query and the
            // draft in JSON. Do not loosen the form-only videoAction contract.
            guard api.post,api.url == Endpoint.createFeedDynamic.url,!login,asQuery,
                  !videoAction,!preheat,override == nil,image == nil,verification == nil,
                  query == VideoDynamicShare.query,query["csrf"] == nil,
                  let csrf = session["bili_jct"],!csrf.trimmed.isEmpty,fields["csrf"] == csrf,
                  let json,!json.isEmpty,request.httpBody == json else { throw URLError(.badURL) }
        }
        let sensitive = [Endpoint.getPlayUrlApp.url,Endpoint.getStoryFeed.url].contains(api.url) && query["access_key"] != nil
        if sensitive {
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        }
        let (data, response) = try await http.data(for: request, delegate:(sensitive || videoAction || publicSpace || videoShare || api.url == Endpoint.doVote.url) ? VideoActionSessionDelegate() : nil)
        try Task.checkCancellation()
        guard snapshot == generation else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.url?.host == host else { throw URLError(.badServerResponse) }
        if api.url == Endpoint.getAiConclusion.url,!(200..<300).contains(response.statusCode) {
            throw VideoSummaryPolicy.HTTPFailure(status:response.statusCode)
        }
        if response.statusCode == 412 { throw Failure("哔哩哔哩暂时限制了请求（HTTP 412），请稍后再试或在官方页面验证",412) }
        guard (200..<300).contains(response.statusCode) else { throw Failure("请求失败，HTTP \(response.statusCode)", response.statusCode) }
        return (data, response)
    }

    private func decode(_ data: Data, guest: Bool = false) throws -> Wire {
        let root = try Wire(data: data)
        guard root["code"].exists else { throw Failure("服务器没有返回有效数据") }
        let code = root["code"].int
        guard code == 0 || (guest && code == -101) else {
            if code == -101 { throw Failure("请先登录", code) }
            if code == -352 || code == -412 { throw Failure("请先在哔哩哔哩官方页面完成验证", code) }
            throw Failure(root.first("message","msg").or("请求未完成") + "（\(code)）", code)
        }
        if root["list"].exists || root["top_list"].exists { return root }
        return root.payload
    }

    // SearchRepository.fetchWebSuggestions uses result.tag without a numeric API code.
    func suggestions(_ word: String) async throws -> [String] {
        guard !word.trimmed.isEmpty else { return [] }
        let (data, _) = try await exchange(.getSearchSuggest, ["term":word, "main_ver":"v1","highlight":word], override:[:])
        return try Wire(data:data).suggestions
    }

    private func getKey(wifi:Bool = false) async throws -> String {
        if !wbi.isEmpty && Date.now.timeIntervalSince(keyTime) < 1800 { return wbi }
        if let pendingKey { return try await pendingKey.value }
        let task = Task {
            if cookies["buvid3"] == nil, let result = try? await exchange(.getSpi, [:],wifi:wifi),
               let identifiers = try? decode(result.0) {
                for (name, field) in [("buvid3","b_3"),("buvid4","b_4")] where !identifiers[field].text.isEmpty {
                    cookies[name] = identifiers[field].text
                }
            }
            let response = try await exchange(.getNavInfo, [:],wifi:wifi)
            let item = try decode(response.0, guest: true)["wbi_img"]
            let keys = ["img_url", "sub_url"].compactMap { item[$0].text.secureURL?.deletingPathExtension().lastPathComponent }
            guard keys.count == 2, keys.joined().utf8.count >= 64 else { throw Failure("未取得 WBI 参数，请刷新重试") }
            return keys.joined()
        }
        pendingKey = task
        defer { pendingKey = nil }
        let key = try await task.value
        wbi = key
        keyTime = .now
        return key
    }

    func request(_ api: Endpoint, _ params: [String: String] = [:], signed: Bool = false, wifi:Bool = false) async throws -> Wire {
        let snapshot = generation
        var fields = params
        if signed {
            let key = try await getKey(wifi:wifi)
            fields = WBI.signed(params, secret: key, time: Int(Date.now.timeIntervalSince1970))
        }
        try Task.checkCancellation()
        guard snapshot == generation else { throw CancellationError() }
        let raw = try await exchange(api, fields,wifi:wifi)
        if api.url == Endpoint.getVideoRelation.url {
            return try CollectionSubscription.relation(Wire(data:raw.0))
        }
        do {
            let payload = try decode(raw.0)
            if api.url == Endpoint.getPlayUrl.url,snapshot == generation,
               !payload["v_voucher"].text.trimmed.isEmpty || !payload["video_info"]["v_voucher"].text.trimmed.isEmpty {
                qualityCooldown.record(0,voucher:true,revision:snapshot,now:ProcessInfo.processInfo.systemUptime)
            }
            return payload
        } catch let e as Failure {
            if signed && e.code == -403 { wbi = "" }
            if api.url == Endpoint.getPlayUrl.url,snapshot == generation {
                qualityCooldown.record(e.code,voucher:false,revision:snapshot,now:ProcessInfo.processInfo.systemUptime)
            }
            throw e
        }
    }

    // Bind part and voice changes to the original playback account across
    // signed reads, including the one permitted missing-language fallback.
    func replacementStreams(for item:Media,quality:Int,language:String,preference:TrackPreference,
                            discovering:Bool,scope:HistoryScope,revision:Int) async throws -> Streams {
        try validateSession(scope,version:revision)
        let result = try await streams(for:item,quality:quality,language:language,
                                       preference:preference,discovering:discovering)
        try validateSession(scope,version:revision)
        return result
    }

    private func hdPlaybackToken(scope:HistoryScope,revision:Int) throws -> String {
        guard scope.primary > 0,generation == revision,!Task.isCancelled else { throw CancellationError() }
        let vault = try SessionVault.read()
        guard vault.active == scope.primary,vault.scope == scope,
              cookies["DedeUserID"] == String(scope.primary),
              let session = cookies["SESSDATA"],!session.isEmpty,
              let profile = vault.entries.first(where:{ $0.user.id == scope.primary }),
              profile.values["SESSDATA"] == session else { throw CancellationError() }
        guard profile.user.activeVIP == true,let token = profile.hdAccess,!token.isEmpty else {
            throw Failure("该画质需要已授权的 Bili HD 大会员账号")
        }
        return token
    }
    func hasHDPlaybackAccess(scope:HistoryScope,revision:Int) -> Bool {
        (try? hdPlaybackToken(scope:scope,revision:revision)) != nil
    }
    private func vividResponse(_ media:Media,language:String,scope:HistoryScope,revision:Int) async throws -> Wire {
        let access = try hdPlaybackToken(scope:scope,revision:revision)
        guard let fields = Streams.vividFields(media,language:language,access:access,
                                                timestamp:Int(Date.now.timeIntervalSince1970)) else {
            throw Failure("无法为当前分 P 获取 HDR Vivid")
        }
        let raw:Data
        do {
            // An App-authorized GET has its own identity. Do not send Web
            // cookies, follow a redirect or expose a failing URL in the UI.
            raw = try await exchange(.getPlayUrlApp,fields,override:[:]).0
        } catch is CancellationError { throw CancellationError() }
        catch {
            guard generation == revision,!Task.isCancelled else { throw CancellationError() }
            if (error as? Failure)?.code == 412 {
                qualityCooldown.record(-412,voucher:false,revision:revision,now:ProcessInfo.processInfo.systemUptime)
                throw Failure("平台要求先完成验证",-412)
            }
            throw Failure("无法获取 HDR Vivid，请稍后重试")
        }
        guard try hdPlaybackToken(scope:scope,revision:revision) == access else { throw CancellationError() }
        let root = try Wire(data:raw)
        guard root["code"].exists,let code = Int(root["code"].text) else {
            throw Failure("未收到有效的 HDR Vivid 响应")
        }
        let payload = root.payload
        let voucher = !payload["v_voucher"].text.trimmed.isEmpty ||
            !payload["video_info"]["v_voucher"].text.trimmed.isEmpty || !root["v_voucher"].text.trimmed.isEmpty
        if voucher || [-351,-352,-412].contains(code) {
            qualityCooldown.record(code,voucher:voucher,revision:revision,now:ProcessInfo.processInfo.systemUptime)
            throw Failure("平台要求先完成验证",-352)
        }
        guard code == 0 else {
            throw Failure(code == -101 ? "Bili HD 授权已失效" : "平台未提供 HDR Vivid（\(code)）",code)
        }
        try Streams.requireAccess(payload)
        return payload
    }

    // Each exact tier lookup is a single account-bound, signed read.
    // A denial, different part or challenge can never trigger a guest retry.
    func fetchVideoTier(_ media:Media,quality:Int,language:String,scope:HistoryScope,
                        revision:Int,preference:TrackPreference,automaticHDR:Bool = false) async throws -> Streams {
        guard scope.primary > 0 else { throw CancellationError() }
        if automaticHDR {
            guard [129,126,125].contains(quality),hasHDPlaybackAccess(scope:scope,revision:revision)
            else { throw CancellationError() }
        }
        try validateSession(scope,version:revision)
        let wait = qualityCooldown.remaining(for:quality,revision:revision,now:ProcessInfo.processInfo.systemUptime)
        guard wait == 0 else { throw Failure("平台要求验证，请在 \(wait) 秒后再尝试获取该画质") }
        let data:Wire
        if quality == 129 {
            data = try await vividResponse(media,language:language,scope:scope,revision:revision)
        } else {
            guard let fields = Streams.explicitQualityFields(media,quality:quality,language:language)
            else { throw CancellationError() }
            data = try await scopedRequest(.getPlayUrl,fields,scope:scope,signed:true)
        }
        try validateSession(scope,version:revision)
        try Streams.requireAccess(data)
        let payload = data["video_info"].exists ? data["video_info"] : data
        guard AdaptiveVideoPolicy.VoiceDirectory.matches(data,item:media,language:language) else {
            throw Failure("返回的播放分 P 或配音已变化")
        }
        // A valid DASH response with only lower tracks can advance the
        // automatic candidate list. Login, rights and verification errors
        // have already thrown and must never be retried as another tier.
        if automaticHDR {
            guard hasHDPlaybackAccess(scope:scope,revision:revision) else { throw CancellationError() }
        } else if quality == 129,!payload["dash"]["video"].list.contains(where:{ Streams.Track($0)?.id == 129 }) {
            throw Failure("平台本次没有提供 HDR Vivid")
        }
        let result = try Streams(data,preference:preference,requestedLanguage:language)
        guard result.isDash,result.language == language else { throw Failure("未取得相同配音的 DASH 线路") }
        return result
    }

    // JSON body POST: query fields stay in the URL, the object becomes the body.
    // exchange() already switches Content-Type and skips the form encoding.
    func requestJSON(_ api: Endpoint, _ params: [String: String] = [:], body: [String: Any],
                     signed: Bool = false) async throws -> Wire {
        var fields = params
        if signed {
            let key = try await getKey(wifi: false)
            fields = WBI.signed(params, secret: key, time: Int(Date.now.timeIntervalSince1970))
        }
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let raw = try await exchange(api, fields, json: data)
        return try decode(raw.0)
    }

    func publicMP4(_ item:Media,quality:Int) async throws -> Streams {
        let fields = try CompatiblePlayback.fields(item,quality:quality)
        let response = try await exchange(.getPlayUrlLegacy,fields,override:[:])
        return try CompatiblePlayback.read(decode(response.0))
    }

    func guestComment(_ fields:[String:String]) async throws -> Wire {
        let data = try await exchange(.getReplyDetail,fields,override:[:])
        return try decode(data.0)
    }

    private func visibilityRead(_ api:Endpoint,_ fields:[String:String],guest:Bool,scope:HistoryScope,version:Int) async throws -> Wire {
        func valid() throws {
            try validateSession(scope,version:version)
            guard scope.primary > 0,!UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        }
        try valid()
        let bytes = try await exchange(api,fields,override:guest ? [:] : nil,commentProbe:true).0
        try valid()
        return try Wire(data:bytes)
    }
    private func visibilityProbe(_ key:CommentVisibilityPolicy.Target,guest:Bool,version:Int) async throws -> CommentVisibilityPolicy.Probe {
        var page = 1
        while true {
            let response = try await visibilityRead(.getReplyReply,key.thread(page),guest:guest,scope:key.scope,version:version)
            switch key.step(response,page:page) {
            case .result(let result):return result
            case .next(let next):page = next
            case .detail:
                let target = try await visibilityRead(.getReplyDetail,key.detail,guest:guest,scope:key.scope,version:version)
                return key.direct(target)
            }
        }
    }
    func commentVisibility(_ key:CommentVisibilityPolicy.Target) async throws -> CommentVisibilityPolicy.Status {
        let version = generation
        if key.isRoot {
            do {
                let latest = try await visibilityRead(.getReplyListMain,key.latest,guest:true,scope:key.scope,version:version)
                if let hit = key.listed(latest) { return CommentVisibilityPolicy.status(hit) }
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() } // Latest can be unavailable even when the thread is public.
        }
        let guest = try await visibilityProbe(key,guest:true,version:version)
        guard guest.needsAuthor else { return CommentVisibilityPolicy.status(guest) }
        let author = try await visibilityProbe(key,guest:false,version:version)
        return CommentVisibilityPolicy.status(guest,author)
    }

    // ActionRepository and VideoInteractionUseCase. Pass credentials only to the
    // selected user's first-party endpoint, without redirects or resubmission.
    func perform(_ step:VideoMutation,for target:ActionTarget) async throws {
        try Task.checkCancellation()
        let profiles = try SessionVault.read()
        guard target.owner == profiles.active,let session = target.session,
              profiles.scope?.session == session,cookies["DedeUserID"] == String(target.owner),
              let current = profiles.entries.first(where:{ $0.user.id == target.owner }),
              let stored = current.values["SESSDATA"],!stored.isEmpty,cookies["SESSDATA"] == stored else {
            throw CancellationError()
        }
        guard let csrf = current.values["bili_jct"],!csrf.isEmpty,csrf == cookies["bili_jct"] else {
            throw Failure("请重新登录",-101)
        }
        let (endpoint,fields) = try step.request(target:target,access:current.hdAccess,
                                                 timestamp:Int(Date.now.timeIntervalSince1970))
        let result = try await exchange(endpoint,fields,videoAction:true)
        try Task.checkCancellation()
        guard try SessionVault.read().scope?.session == session else { throw CancellationError() }
        let root = try Wire(data:result.0)
        guard let code = VideoMutation.responseCode(root) else { throw Failure("无法确认操作结果") }
        guard !step.accepts(code) else { return }
        if case .dislike = step,code == -101 {
            throw Failure("点踩需要 App 鉴权，请通过 HD 或 TV 方式重新登录",-101)
        }
        throw Failure(step.title + "未完成（\(code)）",code)
    }

    // All ordinary video danmaku operations use the primary login, including
    // when watch history has been assigned to a different account.
    private var pendingDanmakuWrites = Set<String>()
    func danmakuAction(_ action:DanmakuAction,for target:DanmakuActionTarget) async throws -> DanmakuAction.Result {
        let revision = generation
        let (endpoint,fields) = try action.request(target)
        func validate() throws {
            try Task.checkCancellation()
            let vault = try SessionVault.read()
            guard generation == revision,vault.scope == target.scope,
                  vault.active == target.scope.primary,cookies["DedeUserID"] == String(target.scope.primary),
                  let token = cookies["SESSDATA"],!token.isEmpty,vault.current["SESSDATA"] == token else {
                throw CancellationError()
            }
            if endpoint.post {
                guard let csrf = cookies["bili_jct"],!csrf.isEmpty,vault.current["bili_jct"] == csrf else {
                    throw Failure("请重新登录",-101)
                }
            }
        }
        try validate()
        if endpoint.post,!pendingDanmakuWrites.insert(target.lockKey).inserted {
            throw Failure("这条弹幕的操作正在处理，请稍后再试")
        }
        defer { if endpoint.post { pendingDanmakuWrites.remove(target.lockKey) } }
        // exchange injects CSRF into the form and rejects redirects on writes.
        let (data,_) = try await exchange(endpoint,fields,videoAction:endpoint.post)
        try validate()
        return try action.result(Wire(data:data),for:target)
    }

    // UserActionRepository.relation / follow. Only the mutation uses POST.
    // The authenticated request and its readback must belong to one session.
    private var memberWrites = Set<MemberFollow.Key>()
    func memberFollow(_ token:MemberFollow.Token) async throws -> MemberFollow.State {
        let target = token.target
        guard target.mid != target.owner else { throw CancellationError() }
        return try await creatorRelation(target.key,form:token.form)
    }
    func followVideoOwner(_ request:ActionTarget,scope:HistoryScope,follow:Bool) async throws {
        guard let key = MemberFollow.ownerKey(request,scope:scope) else { throw CancellationError() }
        let state = try await creatorRelation(key,form:["fid":String(key.mid),"act":follow ? "1" : "2"])
        guard follow ? (state == .following || state == .mutual) : state == .notFollowing
        else { throw Failure("无法确认主 UP 的关注状态，请重新查询") }
    }
    private func creatorRelation(_ key:MemberFollow.Key,form:[String:String]?) async throws -> MemberFollow.State {
        let version = generation
        func verify() throws {
            try validateSession(key.scope,version:version,writing:form != nil)
            guard key.scope.primary > 0,key.mid > 0,key.mid != key.scope.primary,
                  !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        }
        try verify()
        guard !memberWrites.contains(key) else { throw Failure("正在更新这位创作成员的关注状态") }
        if form != nil { memberWrites.insert(key) }
        defer { if form != nil { memberWrites.remove(key) } }
        if let form {
            let profile = try SessionVault.read()
            guard profile.scope == key.scope,let csrf = cookies["bili_jct"],!csrf.isEmpty,
                  csrf == profile.current["bili_jct"],form["fid"] == String(key.mid)
            else { throw Failure("请重新登录",-101) }
            // exchange adds CSRF to the form and disallows redirected writes.
            let (data,_) = try await exchange(.modifyRelation,form,videoAction:true)
            try verify()
            try MemberFollow.checkResponse(Wire(data:data))
        }
        let (data,_) = try await exchange(.getRelation,["fid":String(key.mid)])
        try verify()
        return try MemberFollow.relation(Wire(data:data),mid:key.mid)
    }

    private var videoMessages = VideoMessageDelivery()

    // Save no credentials in a draft. Re-read the selected primary profile
    // before and after each await, even if history is assigned to someone else.
    private func messageAccess(_ scope:HistoryScope,version:Int) throws -> String? {
        try Task.checkCancellation()
        guard generation == version,!UserDefaults.standard.bool(forKey:"privateMode") else {
            throw MessageCardRPC.Fault.changed
        }
        let vault = try SessionVault.read()
        guard scope.primary > 0,vault.active == scope.primary,vault.scope == scope,
              let profile = vault.entries.first(where:{ $0.user.id == scope.primary }),
              cookies["DedeUserID"] == String(scope.primary) else { throw MessageCardRPC.Fault.changed }
        guard let session = cookies["SESSDATA"],!session.isEmpty,session == profile.values["SESSDATA"],
              let csrf = cookies["bili_jct"],!csrf.isEmpty,csrf == profile.values["bili_jct"]
        else { throw MessageCardRPC.Fault.login }
        return profile.hdAccess
    }

    func videoShareTargets(_ scope:HistoryScope,size:Int = 5) async throws -> [VideoMessageShare.Recipient] {
        let version = generation
        let count = min(30,max(1,size))
        do {
            let access = try messageAccess(scope,version:version)
            let request = try MessageCardRPC.request(.suggestions(count),scope:scope,cookies:cookies,access:access)
            let data = try await MessageCardRPC.fetch(request,using:http)
            _ = try messageAccess(scope,version:version)
            return try MessageCardRPC.recipients(data,owner:scope.primary,count:count)
        } catch is CancellationError { throw CancellationError() }
        catch MessageCardRPC.Fault.changed { throw CancellationError() }
        catch MessageCardRPC.Fault.login { throw Failure("请重新登录后读取分享联系人",-101) }
        catch MessageCardRPC.Fault.rejected(let code) { throw Failure("推荐联系人请求未获批准",code) }
        catch {
            if Task.isCancelled || generation != version || UserDefaults.standard.bool(forKey:"privateMode") {
                throw CancellationError()
            }
            throw Failure("暂时无法读取推荐联系人")
        }
    }

    func sendVideoCard(_ token:VideoMessageShare.Token) async -> VideoMessageShare.Result {
        await sendVideoPart(token,note:false)
    }
    func sendVideoNote(_ token:VideoMessageShare.Token) async -> VideoMessageShare.Result {
        await sendVideoPart(token,note:true)
    }
    private func sendVideoPart(_ token:VideoMessageShare.Token,note:Bool) async -> VideoMessageShare.Result {
        guard videoMessages.begin(token,note:note) else { return .stale }
        let version = generation
        var result:VideoMessageShare.Result = .stale
        defer { videoMessages.finish(token,result:result) }
        do {
            let access = try messageAccess(token.scope,version:version)
            if note {
                // MessageRepository.sendTextMessage sends only the user's
                // optional note. It can never stand in for the video card.
                let form = ["msg[sender_uid]":String(token.scope.primary),
                            "msg[receiver_id]":String(token.receiver),"msg[receiver_type]":"1",
                            "msg[msg_type]":"1","msg[content]":try Letter.payload(token.note),
                            "msg[dev_id]":Self.deviceID,"msg[new_face_version]":"1",
                            "msg[timestamp]":String(Int(Date.now.timeIntervalSince1970))]
                try Task.checkCancellation()
                result = .uncertain
                let reply = try await exchange(.sendMsg,form,videoAction:true)
                _ = try messageAccess(token.scope,version:version)
                let root = try Wire(data:reply.0)
                let data = root["data"]
                guard let code = VideoMutation.responseCode(root) else { return result }
                if code == -101 || code == -111 { result = .loginRequired; return result }
                if code != 0 {
                    if !data["msg_key"].exists { result = .rejected }
                } else if let key = data["msg_key"].actionCount.intValue,key > 0,
                          data["key_hit_infos"]["toast"].text.trimmed.isEmpty {
                    result = .sent(key)
                }
            } else {
                let request = try MessageCardRPC.request(.send(token),scope:token.scope,cookies:cookies,access:access)
                try Task.checkCancellation()
                result = .uncertain
                let reply = try await MessageCardRPC.fetch(request,using:http)
                _ = try messageAccess(token.scope,version:version)
                result = .sent(try MessageCardRPC.receipt(reply))
            }
        } catch MessageCardRPC.Fault.login { result = .loginRequired }
        catch MessageCardRPC.Fault.rejected(_) { result = .rejected }
        catch MessageCardRPC.Fault.changed { result = .stale }
        catch {
            // Connection loss, cancellation or a malformed acknowledgement
            // after POST never grants another attempt at the same message.
        }
        if generation != version { result = .stale }
        return result
    }

    private var videoShares = VideoShareDelivery()
    func shareVideoDynamic(_ token:VideoDynamicShare.Token) async -> VideoDynamicShare.Result {
        let scope = token.target.scope
        let version = generation
        func authorized() -> Bool {
            do {
                try validateSession(scope,version:version,writing:true)
                let vault = try SessionVault.read()
                guard scope.primary > 0,vault.scope == scope,vault.active == scope.primary,
                      !UserDefaults.standard.bool(forKey:"privateMode"),
                      let csrf = cookies["bili_jct"],!csrf.trimmed.isEmpty,csrf == vault.current["bili_jct"]
                else { return false }
                return true
            } catch { return false }
        }
        guard authorized(),videoShares.begin(token) else { return .stale }
        var result:VideoDynamicShare.Result = .failed
        defer { videoShares.finish(token,result:result) }
        do {
            if !token.commentOnly {
                // Verify the view response instead of trusting an aid from a feed.
                let view = try await exchange(.getVideoInfo,["bvid":token.target.bv])
                guard authorized() else { result = .stale; return result }
                guard VideoShareDelivery.matches(try Wire(data:view.0),target:token.target) else { return result }
                // From this point even cancellation can mean the server committed.
                result = .uncertain
                let post = try await exchange(.createFeedDynamic,VideoDynamicShare.query,
                                              json:token.dynamic,videoShare:true)
                guard authorized() else { result = .stale; return result }
                result = VideoShareDelivery.outcome(try Wire(data:post.0),comment:false)
                guard result == .done,token.comment != nil else { return result }
            }
            // The only route here is a successful dynamic or its bound receipt.
            guard let form = token.comment,authorized() else { result = .stale; return result }
            result = .commentUncertain
            #if canImport(SwiftUI) && os(iOS)
            let ticket = await MainActor.run {
                VideoCommentPreviewCache.shared.beginWrite(Subject(id:String(token.target.aid),type:1))
            }
            defer { Task { @MainActor in VideoCommentPreviewCache.shared.endWrite(ticket) } }
            guard authorized() else { result = .stale; return result }
            #endif
            let reply = try await exchange(.addReply,form,videoAction:true)
            guard authorized() else { result = .stale; return result }
            result = VideoShareDelivery.outcome(try Wire(data:reply.0),comment:true)
        } catch {
            if version != generation { result = .stale }
            // No automatic retry. In particular, a malformed body, failed HTTP
            // transfer or timeout after either POST is not a negative response.
        }
        return result
    }

    // ActionRepository.setCollectionSubscription. Read once on explicit
    // retry. A failed POST is never automatically repeated.
    private var activeCollections = Set<String>()
    func collectionSubscription(_ token:CollectionSubscription.Token) async throws -> Bool {
        let target = token.target
        let version = generation
        func verify() throws {
            try validateSession(target.scope,version:version,writing:token.expected != nil)
            guard target.scope.primary > 0,!UserDefaults.standard.bool(forKey:"privateMode") else {
                throw CancellationError()
            }
        }
        try verify()
        guard activeCollections.insert(target.storageKey).inserted else { throw Failure("正在更新合集状态") }
        defer { activeCollections.remove(target.storageKey) }
        if let previous = token.expected {
            let profile = try SessionVault.read()
            guard let csrf = cookies["bili_jct"],!csrf.isEmpty,csrf == profile.current["bili_jct"],
                  profile.scope == target.scope else { throw Failure("请重新登录",-101) }
            let (api,fields) = target.command(subscribe:!previous)
            let (data,_) = try await exchange(api,fields,videoAction:true)
            try verify()
            guard VideoMutation.responseCode(try Wire(data:data)) == 0 else { throw Failure("合集订阅操作未确认") }
            // Read back the authoritative state exactly once. If the server
            // still reports the previous state, never re-send the write.
        }
        let data = try await owned(.getVideoRelation,target.relationFields,user:target.scope.primary)
        try verify()
        return try CollectionSubscription.confirm(data,previous:token.expected)
    }

    func owned(_ api: Endpoint, _ fields: [String:String], user: Int) async throws -> Wire {
        guard user > 0, cookies["DedeUserID"] == String(user) else { throw Failure("账号已切换，请重试") }
        return try await request(api, fields)
    }
    // Season metadata includes account-specific progress. A subsequent page
    // or follow action must never use a different login or history binding.
    func seasonRequest(_ api:Endpoint,_ fields:[String:String],scope:HistoryScope) async throws -> Wire {
        try await scopedRequest(api,fields,scope:scope)
    }
    // These checks cover every individual leg, the 350 ms recovery delay
    // and both the success and error exits of an in-flight page request.
    func requireCommentRead(_ read:MobileCommentPolicy.Read) throws {
        try validateSession(read.scope,version:read.version)
        guard read.privacy == UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
    }
    func preferCommentRPC(_ read:MobileCommentPolicy.Read) -> Bool {
        read.root != nil || !commentRoutes.skip(read.version,at:ProcessInfo.processInfo.systemUptime)
    }
    func readCommentRPC(_ read:MobileCommentPolicy.Read,offset:String?,locating:Bool = false) async throws -> Wire {
        try requireCommentRead(read)
        guard !locating || (read.root != nil && offset == nil) else { throw Failure("只能在楼层首屏定位回复") }
        do {
            let request = try MessageCardRPC.listRequest(read,offset:offset,cookies:cookies)
            let bytes = try await MessageCardRPC.fetch(request,using:http)
            try requireCommentRead(read)
            let wire = try MessageCardRPC.listData(bytes,oid:read.oid,root:read.root,locating:locating)
            if read.root == nil { commentRoutes.succeeded() }
            return wire
        } catch {
            try requireCommentRead(read)
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let fault = error as? MessageCardRPC.Fault {
                switch fault {
                case .changed:throw CancellationError()
                case .login:throw Failure("请重新确认登录状态",-101)
                case .rejected(let code):
                    if let reason = VideoCommentPolicy.readBlock(code) { throw Failure(reason,code) }
                    if code == 12006 || code == 12009 { throw Failure("该评论不存在或暂不可见",code) }
                    if code == 429 || code == -509 { throw Failure("评论请求过于频繁，请稍后再试",code) }
                    throw Failure("评论服务拒绝了本次请求（\(code)）",code)
                case .invalid:break
                }
            }
            if read.root == nil { commentRoutes.failed(read.version,at:ProcessInfo.processInfo.systemUptime) }
            throw Failure(read.root == nil ? "主评论暂时无法读取，请重试" : "暂时无法读取排序后的回复，请重试")
        }
    }
    func videoConversation(_ key:VideoConversationPolicy.Key,offset:String?) async throws -> VideoConversationPolicy.Page {
        let version = generation
        try validateSession(key.scope,version:version)
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        do {
            let request = try VideoConversationPolicy.request(key,offset:offset,buvid:cookies["buvid3"])
            let bytes = try await MessageCardRPC.fetch(request,using:http)
            try validateSession(key.scope,version:version)
            guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            return try VideoConversationPolicy.response(bytes,key:key)
        } catch is CancellationError { throw CancellationError() }
        catch { throw Failure("对话加载失败，请重试") }
    }
    func translateReply(_ key:CommentTranslationPolicy.Key) async throws -> String {
        let version = generation
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        try validateSession(key.scope,version:version)
        let request = try CommentTranslationPolicy.request(key,buvid:cookies["buvid3"])
        let data:Data
        do { data = try await MessageCardRPC.fetch(request,using:http) }
        catch is CancellationError { throw CancellationError() }
        catch { throw Failure("哔哩哔哩评论翻译暂不可用，请稍后重试") }
        try validateSession(key.scope,version:version)
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        guard let result = try CommentTranslationPolicy.response(data,rpid:key.rpid),!result.isEmpty else {
            throw Failure("此评论没有可用译文")
        }
        return result
    }
    // CommentRepository.addCommentForSubject. A new login to the same UID
    // must not inherit an older draft's upload or authorization to publish.
    private func requireCommentWriter(_ scope:HistoryScope,version:Int,privacy:Bool) throws {
        try validateSession(scope,version:version,writing:true)
        let profile = try SessionVault.read()
        guard scope.primary > 0,profile.active == scope.primary,profile.scope == scope,
              let csrf = cookies["bili_jct"],!csrf.trimmed.isEmpty,csrf == profile.current["bili_jct"],
              privacy == UserDefaults.standard.bool(forKey:"privateMode") else {
            throw Failure("登录状态或隐私设置已变化，请重新打开评论区")
        }
    }
    func prepareComment(_ photos:[DraftPhoto],scope:HistoryScope,privacy:Bool,
                        progress:(@Sendable (Int) async -> Void)? = nil) async throws -> (pictures:String?,version:Int) {
        let version = generation
        try requireCommentWriter(scope,version:version,privacy:privacy)
        let images = try await upload(photos,for:.comment,user:scope.primary,progress:progress,
                                      commentOwner:(scope,privacy))
        try requireCommentWriter(scope,version:version,privacy:privacy)
        return (try UploadedPicture.comments(images),version)
    }
    func postComment(_ fields:[String:String],scope:HistoryScope,version:Int,privacy:Bool) async throws -> (id:String,data:Wire) {
        try requireCommentWriter(scope,version:version,privacy:privacy)
        let bytes:Data
        do {
            bytes = try await exchange(.addReply,fields,videoAction:true).0
            try requireCommentWriter(scope,version:version,privacy:privacy)
        } catch let failure as Failure where (400...499).contains(failure.code) && failure.code != 408 {
            throw failure
        } catch { throw CommentPostPolicy.Unconfirmed() }
        guard let root = try? Wire(data:bytes),let code = VideoMutation.responseCode(root) else {
            throw CommentPostPolicy.Unconfirmed()
        }
        if code != 0 { throw Failure(root.first("message","msg").or("评论发布失败") + "（\(code)）",code) }
        let data = root.payload
        guard let id = CommentPostPolicy.receipt(data) else { throw CommentPostPolicy.Unconfirmed() }
        return (id,data)
    }
    // StoryRepository: an unseeded, web-only login should use that user's
    // home feed. Never borrow a history account's credentials for Story.
    func scopedStory(_ fields:[String:String],scope:HistoryScope) async throws -> Wire {
        let revision = generation
        let hidden = UserDefaults.standard.bool(forKey:"privateMode")
        try validateSession(scope,version:revision)
        var access:String?
        if scope.primary > 0,!hidden {
            let vault = try SessionVault.read()
            guard vault.scope == scope,vault.active == scope.primary,
                  let profile = vault.entries.first(where:{ $0.user.id == scope.primary }),
                  profile.values["SESSDATA"] == cookies["SESSDATA"] else { throw CancellationError() }
            access = profile.hdAccess?.trimmed
        }
        let allowed:Set<String> = ["display_id","fnval","fnver","force_host","fourk","qn","ps","pull",
                                   "disable_rcmd","channel","c_locale","s_locale","platform","aid","bvid"]
        var query = fields.filter { allowed.contains($0.key) }
        query["ts"] = String(Int(Date.now.timeIntervalSince1970))
        let response:Wire
        if let access,!access.isEmpty {
            query["build"] = "2001100"
            query["mobi_app"] = "android_hd"
            query["access_key"] = access
            do {
                let (data,_) = try await exchange(.getStoryFeed,Passport.hd(query),override:[:])
                response = try decode(data)
            } catch {
                // Never include the request URL, a server echo, or URLSession
                // userInfo in UI diagnostics or a retry payload.
                try validateSession(scope,version:revision)
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                if let failure = error as? Failure { throw Failure("竖屏推荐请求未完成",failure.code) }
                if let failure = error as? URLError { throw URLError(failure.code) }
                throw Failure("无法读取竖屏推荐")
            }
        } else {
            if scope.primary > 0,(query["bvid"] ?? "").trimmed.isEmpty,(Int(query["aid"] ?? "") ?? 0) <= 0 {
                throw StoryFeedPolicy.StoryUnavailable()
            }
            query["build"] = "8430300"
            query["mobi_app"] = "android"
            response = try await scopedRequest(.getStoryFeed,query,scope:scope)
        }
        try validateSession(scope,version:revision)
        guard hidden == UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        return response
    }

    // An offline subtitle update is a user-initiated cache operation. Both
    // the WBI key lookup and the directory request inherit the download rule.
    func offlineCaptionInfo(bv:String,cid:Int,scope:HistoryScope,wifi:Bool) async throws -> Wire {
        let revision = generation
        try validateSession(scope,version:revision)
        let info = try await request(.getPlayerInfo,["bvid":bv,"cid":String(cid)],signed:true,wifi:wifi)
        try validateSession(scope,version:revision)
        return info
    }
    func scopedRequest(_ api:Endpoint,_ fields:[String:String],scope:HistoryScope,signed:Bool = false) async throws -> Wire {
        let requestGeneration = generation
        try validateSession(scope,version:requestGeneration,writing:api.post)
        let response:Wire
        if api.post { response = try await owned(api,fields,user:scope.primary) }
        else { response = try await request(api,fields,signed:signed) }
        try validateSession(scope,version:requestGeneration,writing:api.post)
        return response
    }
    // Bind the entire picker load, including optional profile lookups,
    // to the original account. scopedRequest also checks each individual GET.
    func requireVideoRecipientSession(_ scope:HistoryScope,version:Int) throws {
        guard scope.primary > 0,!UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        try validateSession(scope,version:version)
    }
    // The UI can still be showing the outgoing profile. Confirm the same
    // primary, login and history binding before retrying a cancelled read.
    func refreshedPlaybackRevision(_ scope:HistoryScope,after previous:Int) -> Int? {
        guard scope.primary > 0,generation != previous else { return nil }
        do {
            try validateSession(scope,version:generation)
            return generation
        } catch { return nil }
    }
    private func validateSession(_ scope:HistoryScope,version:Int,writing:Bool = false) throws {
        try Task.checkCancellation()
        guard generation == version else { throw CancellationError() }
        if scope.primary > 0 {
            let profile = try SessionVault.read()
            guard profile.scope == scope,cookies["DedeUserID"] == String(scope.primary),
                  let session = cookies["SESSDATA"],!session.isEmpty,profile.current["SESSDATA"] == session else {
                throw CancellationError()
            }
        } else if writing || cookies["DedeUserID"]?.isEmpty == false || cookies["SESSDATA"]?.isEmpty == false {
            throw CancellationError()
        }
    }
    // The account, CSRF and the fields covered by WBI must belong to one session.
    func likeRoom(_ target:LiveLikeTarget,count:Int) async throws {
        let snapshot = generation
        guard target.scope.primary > 0,cookies["DedeUserID"] == String(target.scope.primary),
              try SessionVault.read().scope == target.scope,let csrf = cookies["bili_jct"],
              let form = target.fields(count:count,csrf:csrf) else { throw Failure("登录状态已变化，请重新打开直播间") }
        let key = try await getKey()
        try Task.checkCancellation()
        guard generation == snapshot,try SessionVault.read().scope == target.scope,
              cookies["bili_jct"] == csrf,cookies["DedeUserID"] == form["uid"] else { throw CancellationError() }
        let fields = WBI.signed(form,secret:key,time:Int(Date.now.timeIntervalSince1970))
        guard fields["csrf"] == csrf,fields["w_rid"]?.isEmpty == false else { throw Failure("无法验证直播点赞请求") }
        let response = try await exchange(.clickLikeLiveRoom,fields)
        _ = try decode(response.0)
    }
    func readNotices(to cursor:Int,user:Int) async throws {
        guard let token = cookies["bili_jct"], !token.isEmpty else { throw Failure("请先登录") }
        _ = try await owned(.updateSystemNoticeCursor,Notice.readFields(cursor,token:token),user:user)
    }
    func deleteNotice(_ notice:Notice,user:Int) async throws {
        if notice.box == .system {
            guard let token = cookies["bili_jct"], !token.isEmpty else { throw Failure("请先登录") }
            let body = try notice.systemDeletion(token:token)
            _ = try await sendJSON(.deleteSystemNotice,params:["mobi_app":"android"],json:body,user:user)
        } else {
            _ = try await owned(.deleteFeedItem,notice.deletion(),user:user)
        }
    }
    func upload(_ photos:[DraftPhoto],for use:PictureUse,user:Int,
                progress:(@Sendable (Int) async -> Void)? = nil,
                commentOwner:(scope:HistoryScope,privacy:Bool)? = nil) async throws -> [UploadedPicture] {
        guard photos.count <= use.limit else { throw Failure("选择的图片过多") }
        let snapshot = generation
        var result:[UploadedPicture] = []
        for photo in photos {
            try Task.checkCancellation()
            if let commentOwner {
                try requireCommentWriter(commentOwner.scope,version:snapshot,privacy:commentOwner.privacy)
            }
            guard generation == snapshot,user > 0,cookies["DedeUserID"] == String(user),let token = cookies["bili_jct"] else {
                throw Failure("账号已切换，请重新登录")
            }
            let form = try ImageForm(bytes:photo.read(),use:use,csrf:token)
            let response = try await exchange(use.endpoint,[:],image:form)
            try Task.checkCancellation()
            result.append(try UploadedPicture(decode(response.0)))
            if let commentOwner {
                try requireCommentWriter(commentOwner.scope,version:snapshot,privacy:commentOwner.privacy)
            }
            await progress?(result.count)
            try Task.checkCancellation()
        }
        return result
    }
    func sendJSON(_ api: Endpoint, params: [String:String], json: Data, user: Int) async throws -> Wire {
        guard user > 0, cookies["DedeUserID"] == String(user) else { throw Failure("账号已切换，请重试") }
        let raw = try await exchange(api, params, json: json)
        return try decode(raw.0)
    }

    // This endpoint belongs to the public media CDN, outside exchange's signed-in
    // API allowlist. Never include account headers, access keys or session cookies.
    func progressHeat(_ media:Media,duration:Double) async throws -> ProgressHeat? {
        guard media.cid > 0,
              var components = URLComponents(string:Endpoint.getPbpData.url),
              components.scheme == "https",components.host == "bvc.bilivideo.com",
              components.path == "/pbp/data" else { return nil }
        var fields = [URLQueryItem(name:"cid",value:String(media.cid))]
        if !media.bv.isEmpty { fields.append(URLQueryItem(name:"bvid",value:media.bv)) }
        if media.aid > 0 { fields.append(URLQueryItem(name:"aid",value:String(media.aid))) }
        components.queryItems = fields
        guard let url = components.url else { return nil }
        var request = URLRequest(url:url,timeoutInterval:4)
        request.httpShouldHandleCookies = false
        let (data,response) = try await http.data(for:request)
        guard let httpResponse = response as? HTTPURLResponse,httpResponse.statusCode == 200,
              data.count <= 2_000_000 else { return nil }
        return try ProgressHeat(data:Wire(data:data),duration:duration)
    }
    func offlineSpecial(_ url:URL,job:CacheJob,slot:Int,room:Int64,wifi:Bool,scope:HistoryScope) async throws
        -> SpecialDanmakuPolicy.Asset {
        guard scope.primary == job.owner else { throw CancellationError() }
        let version = generation
        let privacy = UserDefaults.standard.bool(forKey:"privateMode")
        try checkSegmentSession(scope,version:version,privateMode:privacy)
        let asset = try await OfflineSpecialDanmaku.download(url,job:job,slot:slot,room:room,wifi:wifi)
        try checkSegmentSession(scope,version:version,privateMode:privacy)
        return asset
    }
    func danmakuMetadata(cid:Int,aid:Int,scope:HistoryScope,wifi:Bool = false) async throws -> Danmaku.Metadata {
        guard cid > 0,aid > 0 else { return .init() }
        let version = generation
        try validateSession(scope,version:version)
        let data = try await exchange(.getDanmakuView,["type":"1","oid":String(cid),"pid":String(aid)],wifi:wifi).0
        try validateSession(scope,version:version)
        return try Danmaku.metadata(data)
    }
    // A comment poll has a shared dynamic vote id. Only the explicit
    // confirmation posts. Never replay an ambiguous response or a stale user.
    private func postBallot(_ api:Endpoint,fields:[String:String],body:Data?,scope:HistoryScope,
                            version:Int) async throws -> Wire {
        guard api.post,(body == nil && api.url == "https://api.bilibili.com/x/v2/dm/command/grade/post") ||
            (body != nil && api.url == "https://api.bilibili.com/x/vote/do_vote") else { throw CancellationError() }
        try requireVideoRecipientSession(scope,version:version)
        let bytes:Data
        do {
            bytes = try await exchange(api,fields,json:body,videoAction:body == nil).0
        } catch let failure as Failure where (400...499).contains(failure.code) && failure.code != 408 {
            throw failure
        } catch { throw CommandBallots.Unconfirmed() }
        do { try requireVideoRecipientSession(scope,version:version) }
        catch { throw CommandBallots.Unconfirmed() }
        guard let response = try? Wire(data:bytes),let code = VideoMutation.responseCode(response) else {
            throw CommandBallots.Unconfirmed()
        }
        guard code == 0 else { throw Failure("互动提交未完成（\(code)）",code) }
        return response.payload
    }
    func submitCommentVote(_ vote:DynamicVote,options:Set<Int>,scope:HistoryScope) async throws -> DynamicVote {
        let version = generation
        try requireVideoRecipientSession(scope,version:version)
        let profile = try SessionVault.read()
        guard let token = cookies["bili_jct"],profile.current["bili_jct"] == token,
              profile.scope == scope,VideoCommentHeaderPolicy.usable(vote,id:vote.voteID),
              options.allSatisfy({ vote.option($0) != nil }),
              DynamicVoteRules.canSubmit(vote,selected:options,now:Date.now.timeIntervalSince1970,csrf:token)
        else { throw Failure("投票状态已变化，请重新查看") }
        let lock = "command-\(scope.primary)-vote-\(vote.voteID)"
        guard pendingDanmakuWrites.insert(lock).inserted else { throw Failure("该投票正在提交") }
        defer { pendingDanmakuWrites.remove(lock) }
        let request = DynamicVoteRequest.make(voteID:vote.voteID,options:options.sorted(),voter:scope.primary,
                                              dynamicID:"",anonymous:false,csrf:token)
        let body = try JSONSerialization.data(withJSONObject:request.body(),options:[.sortedKeys])
        let payload = try await postBallot(.doVote,fields:["csrf":token],body:body,scope:scope,version:version)
        guard let result = DynamicVoteRules.payload(payload).resolved,
              VideoCommentHeaderPolicy.usable(result,id:vote.voteID),Set(result.myVotes) == options
        else { throw CommandBallots.Unconfirmed() }
        return result
    }
    // DynamicVoteRepository.submitVote and DanmakuRepository.submitGradeDanmaku.
    // The only call site is the player's explicit confirmation. Authorize the
    // primary login, not a secondary account assigned to watch history.
    func submitCommand(_ item:CommandDanmaku,option:CommandDanmaku.Option,
                       source:BulletWindow.Source) async throws {
        let version = generation
        guard let scope = source.scope,scope.primary > 0,source.aid > 0,source.cid > 0,
              !source.offline,item.accepts(option),!UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        try validateSession(scope,version:version,writing:true)
        let profile = try SessionVault.read()
        guard let csrf = cookies["bili_jct"],!csrf.isEmpty,profile.current["bili_jct"] == csrf,
              profile.scope == scope else { throw Failure("请重新登录",-101) }
        let lock = "command-\(scope.primary)-\(item.ballotKey)"
        guard pendingDanmakuWrites.insert(lock).inserted else { throw Failure("正在提交，请勿重复操作") }
        defer { pendingDanmakuWrites.remove(lock) }
        if item.kind == .grade {
            let api = Endpoint.gradeDanmaku
            guard api.post,api.url == "https://api.bilibili.com/x/v2/dm/command/grade/post" else { throw CancellationError() }
            let fields = ["aid":String(source.aid),"cid":String(source.cid),"progress":String(item.start),
                          "grade_id":String(item.ballotID),"grade_score":String(option.id)]
            _ = try await postBallot(api,fields:fields,body:nil,scope:scope,version:version)
        } else {
            let api = Endpoint.doVote
            guard api.post,api.url == "https://api.bilibili.com/x/vote/do_vote" else { throw CancellationError() }
            let request = DynamicVoteRequest.make(voteID:item.ballotID,options:[option.id],voter:scope.primary,
                                                   dynamicID:"",anonymous:false,csrf:csrf)
            let body = try JSONSerialization.data(withJSONObject:request.body(),options:[.sortedKeys])
            let payload = try await postBallot(api,fields:[:],body:body,scope:scope,version:version)
            guard let result = DynamicVoteRules.payload(payload).resolved,result.voteID == item.ballotID,
                  result.myVotes == [option.id] else { throw CommandBallots.Unconfirmed() }
        }
    }
    func segment(cid:Int,number:Int,wifi:Bool = false,scope:HistoryScope? = nil,
                 requireWeights:Bool = false) async throws -> Data {
        let result = try await segmentPayload(cid:cid,number:number,wifi:wifi,scope:scope,requireWeights:requireWeights)
        return result.bytes
    }
    private func checkSegmentSession(_ scope:HistoryScope?,version:Int,privateMode:Bool) throws {
        try Task.checkCancellation()
        guard version == generation,privateMode == UserDefaults.standard.bool(forKey:"privateMode")
        else { throw CancellationError() }
        if let scope { try validateSession(scope,version:version) }
    }
    func segmentPayload(cid:Int,number:Int,wifi:Bool = false,scope:HistoryScope? = nil,
                        requireWeights:Bool) async throws -> DanmakuSegmentPayload {
        try Task.checkCancellation()
        guard cid > 0,(1...Int(Int32.max)).contains(number) else { throw Failure("无效的弹幕分段") }
        let version = generation
        let privateMode = UserDefaults.standard.bool(forKey:"privateMode")
        var current = scope
        // The offline downloader does not have a playback HistoryScope.
        // Bind an existing login to its active primary, never the history owner.
        if current == nil,requireWeights,!privateMode,cookies["DedeUserID"] != nil {
            current = try SessionVault.read().scope
        }
        try checkSegmentSession(current,version:version,privateMode:privateMode)
        if requireWeights,segmentBackoff.permits(ProcessInfo.processInfo.systemUptime),
           let request = DanmakuGRPC.request(cid:cid,number:number,wifi:wifi,owner:current?.primary ?? 0,
                                             cookies:cookies,privateMode:privateMode) {
            let payload:Data?
            do { payload = try await DanmakuGRPC.fetch(request,using:http) }
            catch {
                try checkSegmentSession(current,version:version,privateMode:privateMode)
                let action = DanmakuGRPC.retry(error)
                if action == .stop {
                    if Danmaku.stopRequests(error) || (error as? URLError)?.code == .notConnectedToInternet { throw error }
                    throw Failure("无法确认弹幕权重服务连接",403)
                }
                segmentBackoff.record(action,at:ProcessInfo.processInfo.systemUptime)
                payload = nil
            }
            try checkSegmentSession(current,version:version,privateMode:privateMode)
            if let payload { return .init(bytes:payload,weighted:true,cacheable:true) }
        }
        let bytes = try await exchange(.getDanmakuSeg,["type":"1","oid":"\(cid)","segment_index":"\(number)"],wifi:wifi).0
        try checkSegmentSession(current,version:version,privateMode:privateMode)
        return .init(bytes:bytes,weighted:false,cacheable:!requireWeights)
    }
    func fallbackBullets(cid:Int) async throws -> Data {
        guard cid > 0 else { throw Failure("无效的弹幕分段") }
        let url = Endpoint.getDanmakuXml.url.replacingOccurrences(of:"{cid}",with:String(cid))
        return try await exchange(Endpoint(url:url,post:false),[:],override:[:]).0
    }
    func current() async throws -> Account? {
        let saved = try SessionVault.read()
        guard saved.current["SESSDATA"] != nil else { return nil }
        cookies = saved.current
        let access = saved.entries.first { $0.user.id == saved.active }?.hdAccess
        return try await accept(cookies, expected:saved.active, hdAccess:access)
    }
    func encryptedTransfer(_ request: TransferRequest, owner: Int) throws -> [String] {
        guard let session = cookies["SESSDATA"], cookies["DedeUserID"] == String(owner) else {
            throw Failure("不是当前登录账号")
        }
        let account = TransferAccount(mid: owner,sessData:session,csrf:cookies["bili_jct"] ?? "",buvid3:cookies["buvid3"] ?? "")
        return try Transfer().send(account,to:request)
    }
    nonisolated static func historyBinding(for user:Account) -> (HistoryScope,Account)? {
        guard let profiles = try? SessionVault.read(),let scope = profiles.scope,scope.primary == user.id,
              let saved = profiles.historyEntry else { return nil }
        return (scope,saved.user)
    }
    func assignHistory(to user:Int,scope:HistoryScope) throws -> (HistoryScope,Account) {
        var profiles = try SessionVault.read()
        guard profiles.scope == scope,cookies["DedeUserID"] == String(scope.primary),
              let target = profiles.entries.first(where:{ $0.user.id == user }),
              target.values["DedeUserID"] == String(user),target.values["SESSDATA"]?.isEmpty == false else {
            throw Failure("账号状态已改变，请重新打开设置")
        }
        if user == scope.history { return (scope,target.user) }
        var bindings = profiles.historyOwners ?? [:]
        bindings[String(scope.primary)] = user == scope.primary ? nil : user
        profiles.historyOwners = bindings
        profiles.historySession = UUID()
        guard let next = profiles.scope else { throw Failure("无法设置观看历史账号") }
        try Task.checkCancellation()
        try SessionVault.save(profiles)
        return (next,target.user)
    }
    private func historyCookies(_ scope:HistoryScope) throws -> [String:String] {
        let vault = try SessionVault.read()
        guard scope.primary > 0,cookies["DedeUserID"] == String(scope.primary),scope == vault.scope,
              let target = vault.historyEntry,target.values["DedeUserID"] == String(scope.history),
              target.values["SESSDATA"]?.isEmpty == false else { throw CancellationError() }
        return scope.separate ? target.values : cookies
    }
    // HistoryRepository.reportPlayback signs the mobile form only after selecting
    // the account. This does not replace the separate video progress report.
    func playbackHeartbeat(_ input:[String:String],scope:HistoryScope) async throws {
        try Task.checkCancellation()
        let session = try historyCookies(scope)
        let endpoint = Endpoint.reportHeartbeat
        guard endpoint.post,endpoint.url == "https://api.bilibili.com/x/report/heartbeat/mobile",
              input["mid"] == String(scope.history),let token = session["bili_jct"],!token.isEmpty,
              PlaybackHeartbeat.permitted(UserDefaults.standard) else { throw CancellationError() }
        var fields = input
        fields["csrf"] = token
        fields["appkey"] = Pai.mobileApp
        fields["ts"] = String(Int(Date.now.timeIntervalSince1970))
        let plain = fields.keys.sorted().map { $0 + "=" + (fields[$0] ?? "") }.joined(separator:"&")
        fields["sign"] = Insecure.MD5.hash(data:Data((plain + Pai.mobileSalt).utf8))
            .map { String(format:"%02x",$0) }.joined()
        let response = try await exchange(endpoint,fields,override:session)
        try Task.checkCancellation()
        _ = try historyCookies(scope)
        let reply = try Wire(data:response.0)
        guard VideoMutation.responseCode(reply) == 0 else { throw Failure("云端播放心跳未确认") }
    }

    func historyCall(_ call:HistoryCall,_ fields:[String:String] = [:],scope:HistoryScope) async throws -> Wire {
        var params = fields
        if call == .progress {
            let key = try await getKey()
            params = WBI.signed(fields,secret:key,time:Int(Date.now.timeIntervalSince1970))
        }
        try Task.checkCancellation()
        let session = try historyCookies(scope)
        let response = try await exchange(call.endpoint,params,override:session)
        try Task.checkCancellation()
        _ = try historyCookies(scope)
        return try decode(response.0)
    }
    func accounts() throws -> [Account] {
        try SessionVault.read().entries.map(\.user)
    }
    func activate(_ user: Account) async throws -> Account {
        let profiles = try SessionVault.read()
        guard let entry = profiles.entries.first(where: { $0.user.id == user.id }) else { throw Failure("请重新添加此账号") }
        return try await accept(entry.values, expected:user.id, hdAccess:entry.hdAccess)
    }
    func remove(_ id: Int) throws {
        var profiles = try SessionVault.read()
        if profiles.scope?.history == id || profiles.active == id { profiles.historySession = UUID() }
        profiles.historyOwners = profiles.historyOwners?.filter { $0.key != String(id) && $0.value != id }
        profiles.entries.removeAll { $0.user.id == id }
        if profiles.active == id { profiles.active = 0; profiles.legacy = [:] }
        try SessionVault.save(profiles)
        change(to: profiles.current)
    }
    func logout() throws { try remove(SessionVault.read().active) }

    private func change(to values: [String:String]) {
        generation += 1
        segmentBackoff = DanmakuGRPC.Backoff()
        pendingKey?.cancel()
        for job in fetching.values { job.task.cancel() }
        fetching = [:]
        broadcasts.clear()
        details = VideoDetailCache()
        cookies = values
        wbi = ""
    }
    func accept(_ input: [String:String], expected: Int = 0, hdAccess:String? = nil, transferExpiry:Int? = nil) async throws -> Account {
        var values = Passport.clean(input)
        guard values["SESSDATA"] != nil else { throw Failure("没有取得登录凭据，请完成哔哩哔哩的验证后重试") }
        let result = try await exchange(.getNavInfo, [:], override: values)
        guard let account = try Account(decode(result.0)),
              expected == 0 || expected == account.id,
              values["DedeUserID"] == nil || values["DedeUserID"] == String(account.id)
        else { throw Failure("账号验证未通过") }
        values["DedeUserID"] = String(account.id)
        var saved = try SessionVault.read()
        saved.entries.removeAll { $0.user.id == account.id }
        saved.entries.insert(.init(user: account, values: values, hdAccess:hdAccess), at: 0)
        saved.active = account.id
        saved.historySession = UUID()
        saved.legacy = [:]
        try Task.checkCancellation()
        if let transferExpiry,transferExpiry <= Transfer.now { throw Failure("传输已过期，请重新扫码") }
        try SessionVault.save(saved)
        change(to: values)
        return account
    }

    // VideoRepository.getTvCastPlayData. Only resolve the currently selected
    // account. Never forward the API request or its credentials to a receiver.
    func projection(for item:Media,quality:Int,owner:Int?) async throws -> Projection {
        let response = try await televisionResponse(for:item,quality:quality,owner:owner)
        return try Projection(response)
    }
    // Keep the original DASH description until the receiver-specific choice.
    // The AirPlay path above still needs a single playable asset.
    func televisionResponse(for item:Media,quality:Int,owner:Int?) async throws -> Wire {
        let access:String?
        if let owner {
            let saved = try SessionVault.read()
            guard owner > 0,saved.active == owner,cookies["DedeUserID"] == String(owner),
                  let profile = saved.entries.first(where:{ $0.user.id == owner }),
                  let session = cookies["SESSDATA"],session == profile.values["SESSDATA"] else {
                throw Failure("账号已切换，请重新播放后再试")
            }
            access = profile.hdAccess
        } else {
            guard cookies["SESSDATA"] == nil else { throw Failure("请重新打开视频并确认账号") }
            access = nil
        }
        let fields = try Projection.fields(item,quality:quality,access:access)
        let identity = generation
        let response = try await request(.getTvPlayUrl,fields)
        try Task.checkCancellation()
        guard generation == identity else { throw CancellationError() }
        try Streams.requireAccess(response)
        guard !PlayerCastRoutePolicy.restricted(response) else { throw Failure("当前视频不允许投屏") }
        return response
    }

    // The vote panel needs the same csrf the form channel injects.
    var csrf:String { cookies["bili_jct"] ?? "" }

    func loginActivity(devices:Bool, owner:Int) async throws -> [Wire] {
        let profiles = try SessionVault.read()
        guard owner > 0, profiles.active == owner, cookies["DedeUserID"] == String(owner),
              let profile = profiles.entries.first(where: { $0.user.id == owner }),
              let session = cookies["SESSDATA"], session == profile.values["SESSDATA"] else {
            throw Failure("请重新登录后查看")
        }
        let csrf = cookies["bili_jct"] ?? ""
        let fields = devices
            ? try Passport.deviceFields(access:profile.hdAccess,csrf:csrf,buvid:cookies["buvid3"] ?? "",
                                        timestamp:Int(Date.now.timeIntervalSince1970))
            : ["jsonp":"jsonp","web_location":"333.33"]
        let raw = try await exchange(devices ? .getAccountLoginDevices : .getAccountLoginRecords,fields,
                                     override:["SESSDATA":session,"DedeUserID":String(owner),"bili_jct":csrf])
        return try Passport.activityRows(decode(raw.0),devices:devices)
    }

    func sendVerification(_ verification:LoginContinuation, proof:[String:String]) async throws -> String {
        let form = try verification.sendFields(proof)
        let result = try await exchange(.safeCenterSendSms,form,verification:verification)
        let key = try decode(result.0)["captcha_key"].text
        guard !key.trimmed.isEmpty else { throw Failure("未能发送验证短信，请重新获取") }
        return key
    }

    func confirmVerification(_ verification:LoginContinuation,code:String,ticket:String) async throws -> Account {
        let form = try verification.verificationFields(code:code,ticket:ticket)
        let result = try await exchange(.safeCenterVerifySms,form,verification:verification)
        let token = try decode(result.0)["code"].text
        try Task.checkCancellation()
        let values = try Passport.exchangeFields(code:token,buvid:Passport.loginBuvid,timestamp:Int(Date.now.timeIntervalSince1970))
        let (raw,response) = try await exchange(.oauth2AccessToken,values)
        let data = try decode(raw)
        guard data["status"].int == 0 else { throw Failure("安全中心未完成授权，请在官方页面继续") }
        return try await accept(Passport.cookies(from:response,data:data),expected:data["token_info"]["mid"].int,
                                hdAccess:Passport.hdAccess(data))
    }

    enum Scan { case waiting, confirm, authorized(Account) }
    func qr(tv: Bool) async throws -> (String, String) {
        let ticket = try await request(tv ? .generateHdQrCode : .generateQrCode, tv ? Passport.qrFields() : [:])
        let key = ticket[tv ? "auth_code" : "qrcode_key"].text
        let url = ticket["url"].text
        guard !key.isEmpty,Passport.loginAddress(url) else {
            throw Failure("生成二维码失败，请刷新或更换扫码类型")
        }
        return (key, url)
    }
    func poll(_ key: String, tv: Bool) async throws -> Scan {
        let (data, response) = try await exchange(tv ? .pollHdQrCode : .pollQrCode,
            tv ? Passport.qrFields(key: key) : ["qrcode_key":key])
        let state = try tv ? Wire(data: data) : decode(data)
        guard state["code"].exists else { throw Failure("扫码状态异常") }
        switch state["code"].int {
        case 86039, 86101: return .waiting
        case 86090: return .confirm
        case 86038: throw Failure("二维码已失效，请刷新")
        case 0:
            let fields = Passport.cookies(from: response, data: tv ? state.payload : state)
            let info = state.payload
            return .authorized(try await accept(fields, expected:tv ? info["mid"].int : 0,
                                                hdAccess:tv ? Passport.hdAccess(info) : nil))
        default: throw Failure(state["message"].text.or("登录未完成"))
        }
    }
    func sendHDCode(_ login:HDLogin,region:CallingRegion,phone:String,proof:[String:String]?) async throws -> String {
        let form = try login.send(region:region,phone:phone,proof:proof)
        let (body,_) = try await exchange(.sendSmsCodeByApp,form)
        try HDChallenge.check(Wire(data:body),sending:true,proved:proof != nil)
        let ticket = try decode(body)["captcha_key"].text
        guard !ticket.trimmed.isEmpty else { throw Failure("未能取得短信会话，请重新操作") }
        return ticket
    }

    func signInHD(_ login:HDLogin,region:CallingRegion,phone:String,code:String,ticket:String) async throws -> Account {
        let key = try await request(.getWebKey)
        let device = try Passport.encryptedDeviceValue(key)
        let form = try login.sms(region:region,phone:phone,code:code,ticket:ticket,encrypted:device)
        return try await acceptHD(.loginBySmsApp,form:form,permitChallenge:false)
    }

    func signInHD(_ login:HDLogin,password:String,username:String,proof:[String:String]?) async throws -> Account {
        let key = try await request(.getWebKey)
        let cipher = try Passport.encrypt(password,publicKey:key)
        let device = try Passport.encryptedDeviceValue(key)
        let form = try login.password(username:username,cipher:cipher,encrypted:device,proof:proof)
        return try await acceptHD(.loginByPasswordApp,form:form,permitChallenge:proof == nil)
    }

    private func acceptHD(_ method:Endpoint,form:[String:String],permitChallenge:Bool) async throws -> Account {
        let (body,response) = try await exchange(method,form)
        try HDChallenge.check(Wire(data:body),sending:false,proved:!permitChallenge)
        let info = try decode(body)
        if let verification = LoginContinuation(info) { throw verification }
        guard info["status"].int == 0 else { throw Failure("账号需要其他验证，请在官方页面完成登录") }
        return try await accept(Passport.cookies(from:response,data:info),expected:info["token_info"]["mid"].int,
                                hdAccess:Passport.hdAccess(info))
    }

    func signIn(password: String, username: String, proof: [String:String]) async throws -> Account {
        let result = try await request(.getWebKey)
        var form = proof
        form["username"] = username.trimmed
        form["password"] = try Passport.encrypt(password, publicKey: result)
        form["source"] = "main-fe-header"
        return try await signIn(.loginByPassword, form)
    }
    func signIn(_ method: Endpoint, _ fields: [String:String]) async throws -> Account {
        var form = fields
        form["keep"] = "0"
        form["go_url"] = "https://www.bilibili.com"
        let (data, response) = try await exchange(method, form)
        let info = try decode(data)
        if let security = LoginContinuation(info) { throw security }
        guard info["status"].int == 0 else { throw Failure("账号需额外验证，请用官方网页登录或扫码登录") }
        return try await accept(Passport.cookies(from: response, data: info))
    }
}
