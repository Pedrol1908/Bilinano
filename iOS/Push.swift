// GPL-3.0 · PushCrypto, PushPayloadParser, PushConfigTransfer and PushConfigStore
import Foundation
import CryptoKit
import Security

struct PushConfig: Codable, Equatable, Sendable {
    var secretKey: String
    var relayUrl = ""
    var mode = "disabled"
    static let cipher = "aes-256-gcm"
    static let aad = "bilipai-push-v1"
    static let modes = ["disabled","unified_push","fcm_relay"]
    static func generate() -> Self {
        PushConfig(secretKey:SymmetricKey(size:.bits256).withUnsafeBytes { Data($0).base64EncodedString() })
    }
    func key() throws -> SymmetricKey {
        guard let data = Data(base64Encoded:secretKey), data.count == 32 else { throw Failure("共享密钥必须是 32 字节的 Base64") }
        return SymmetricKey(data:data)
    }
    static func parse(_ raw:String, current:PushConfig? = nil) throws -> Self {
        guard raw.utf8.count <= 8192, let data = try? Wire(data:Data(raw.utf8)), data.valueMap != nil,
              !data["v"].exists || data["v"].text == "1",
              !data["cipher"].exists || data["cipher"].text == cipher,
              !data["aad"].exists || data["aad"].text == aad else { throw Failure("不支持的推送配置或加密协议") }
        let secret = data["secretKey"].text.trimmed, relay = data["relayUrl"].text.trimmed
        guard !secret.isEmpty || !relay.isEmpty else { throw Failure("未提供共享密钥或中转网关") }
        if !relay.isEmpty {
            guard relay.utf8.count <= 1024, let url = URL(string:relay), url.scheme == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil, url.fragment == nil else { throw Failure("网关地址必须为有效的 HTTPS 地址") }
        }
        let mode = data["mode"].text.trimmed.or(current?.mode ?? "disabled")
        guard modes.contains(mode) else { throw Failure("未知推送通道") }
        let config = PushConfig(secretKey:secret.or(current?.secretKey ?? ""),relayUrl:relay.or(current?.relayUrl ?? ""),mode:mode)
        _ = try config.key()
        return config
    }
    func transfer() throws -> String {
        _ = try key()
        var fields: [String:Any] = ["v":1,"cipher":Self.cipher,"aad":Self.aad,"mode":mode,"secretKey":secretKey]
        if !relayUrl.isEmpty { fields["relayUrl"] = relayUrl }
        return String(decoding:try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes]),as:UTF8.self)
    }
    func encrypt(_ data:Data) throws -> Data {
        let sealed = try AES.GCM.seal(data,using:key(),authenticating:Data(Self.aad.utf8))
        let values:[String:Any] = ["v":1,"enc":Self.cipher,"iv":Data(sealed.nonce).base64EncodedString(),
                                   "ct":(sealed.ciphertext + sealed.tag).base64EncodedString()]
        return try JSONSerialization.data(withJSONObject:values)
    }

    private static var lookup: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:Bundle.main.bundleIdentifier ?? "BiliPai",
         kSecAttrAccount as String:"BiliPai.Push.v1"]
    }
    static func read() throws -> Self? {
        var q = lookup
        q[kSecReturnData as String] = true
        var object: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary,&object)
        if result == errSecItemNotFound { return nil }
        if result == errSecInteractionNotAllowed { throw Failure("请先解锁设备再读取推送密钥") }
        guard result == errSecSuccess, let data = object as? Data else { throw Failure("推送密钥不可用，请检查签名和钥匙串权限（\(result)）") }
        return try JSONDecoder().decode(Self.self,from:data)
    }
    static func save(_ config: Self?) throws {
        if let config {
            _ = try config.key()
            let fields: [String:Any] = [kSecValueData as String:try JSONEncoder().encode(config),
                                       kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            var status = SecItemUpdate(lookup as CFDictionary,fields as CFDictionary)
            if status == errSecItemNotFound { status = SecItemAdd(lookup.merging(fields){ _,v in v } as CFDictionary,nil) }
            guard status == errSecSuccess else { throw Failure("无法将配置写入钥匙串") }
        } else {
            let result = SecItemDelete(lookup as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw Failure("清除推送密钥失败") }
        }
    }
}

struct PushMessage: Sendable {
    let id, title, body, type, group: String
    let url: URL?
    static func safeURL(_ text:String) -> URL? {
        guard text.utf8.count <= 1024, let url = text.secureURL, let host = url.host?.lowercased(),
              url.port == nil || url.port == 443, ["www.bilibili.com","bilibili.com","m.bilibili.com","live.bilibili.com",
                "space.bilibili.com","t.bilibili.com","search.bilibili.com","music.bilibili.com","b23.tv"].contains(host) else { return nil }
        return url
    }
    init(_ envelope:Data, config:PushConfig, now:Int = Int(Date.now.timeIntervalSince1970)) throws {
        guard !envelope.isEmpty, envelope.count <= 16384 else { throw Failure("消息大小无效") }
        let outer = try Wire(data:envelope)
        guard outer["v"].text == "1", outer["enc"].text == PushConfig.cipher,
              let iv = Data(base64Encoded:outer["iv"].text), iv.count == 12,
              let bytes = Data(base64Encoded:outer["ct"].text), bytes.count > 16 else { throw Failure("只接受加密的 BiliPai v1 消息") }
        let box = try AES.GCM.SealedBox(nonce:AES.GCM.Nonce(data:iv),ciphertext:bytes.dropLast(16),tag:bytes.suffix(16))
        let data = try AES.GCM.open(box,using:config.key(),authenticating:Data(PushConfig.aad.utf8))
        let inner = try Wire(data:data)
        id = String(inner["id"].text.trimmed.prefix(128))
        title = String(inner["title"].text.trimmed.prefix(120))
        body = String(inner["body"].text.trimmed.prefix(500))
        let kind = inner["type"].text.lowercased()
        type = ["live","message","test","dynamic","video"].contains(kind) ? kind : "video"
        group = String(inner["group"].text.trimmed.prefix(64))
        url = Self.safeURL(inner["url"].text)
        guard !id.isEmpty, !title.isEmpty, !inner["v"].exists || inner["v"].text == "1",
              let time = Int(inner["ts"].text), time > 0, abs(Double(time) - Double(now)) <= 600
        else { throw Failure("缺少消息标识、标题或时间戳，或消息已过期") }
    }
    var digest: String { SHA256.hash(data:Data(id.utf8)).map { String(format:"%02x",$0) }.joined() }
    static func sample(_ config:PushConfig) throws -> Data {
        let fields: [String:Any] = ["v":1,"id":UUID().uuidString,"type":"test","title":"BiliPai 推送测试",
                                    "body":"已在本机完成加密、解密和通知投递。","ts":Int(Date.now.timeIntervalSince1970)]
        return try config.encrypt(JSONSerialization.data(withJSONObject:fields))
    }
}
