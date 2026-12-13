// GPL-3.0 · BiliPaiTransferCrypto, BiliPaiTransferChunks and QrTransferModels.
// Each iOS transfer has a fresh RSA identity. Never persist a session outside the account Keychain.
import Foundation
import Security
import CryptoKit
import Compression

private extension Data {
    var b64url: String {
        base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
    }
    init(url64 text: String) throws {
        guard let data = Data(base64Encoded:text.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")) else {
            throw Failure("无效的传输数据")
        }
        self = data
    }
    static func der(_ type: UInt8,_ data: Data) -> Data {
        let n = data.count
        let length: [UInt8] = n < 128 ? [UInt8(n)] : n <= 255 ? [0x81,UInt8(n)] : [0x82,UInt8(n >> 8),UInt8(n & 255)]
        return Data([type]+length) + data
    }
    var spki: Data {
        let rsa = Data([0x30,0x0d,0x06,0x09,0x2a,0x86,0x48,0x86,0xf7,0x0d,0x01,0x01,0x01,0x05,0x00])
        return Self.der(0x30,rsa + Self.der(3,Data([0]) + self))
    }
}

// Android's GZIPOutputStream writes a ten-byte header, raw DEFLATE and little-endian CRC32/size.
enum TransferPayload {
    static func encode(_ raw:Data) throws -> Data {
        guard raw.count <= Pai.transferRawLimit else { throw Failure("传输内容过大") }
        guard raw.count >= Pai.transferMinSize else { return raw }
        let capacity = min(raw.count-1,Pai.transferLimit) - 18
        var bytes = [UInt8](repeating:0,count:capacity)
        let input = Array(raw)
        let size = compression_encode_buffer(&bytes,capacity,input,input.count,nil,COMPRESSION_ZLIB)
        guard size > 0 else {
            guard raw.count <= Pai.transferLimit else { throw Failure("传输内容过大") }
            return raw
        }
        var compressed = Data([0x1f,0x8b,8,0,0,0,0,0,0,255])
        compressed.append(contentsOf:bytes.prefix(size))
        for number in [DownloadArchive.crc(0,raw),UInt32(raw.count)] {
            withUnsafeBytes(of:number.littleEndian) { compressed.append(contentsOf:$0) }
        }
        return compressed
    }
    static func decode(_ encoded:Data) throws -> Data {
        guard encoded.count <= Pai.transferLimit else { throw Failure("传输内容过大") }
        guard encoded.starts(with:[0x1f,0x8b]) else { return encoded }
        guard encoded.count > 18,encoded.prefix(4).elementsEqual([0x1f,0x8b,8,0]) else {
            throw Failure("不支持此压缩格式")
        }
        let footer = Array(encoded.suffix(8))
        func little(_ index:Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | (UInt32(footer[index+$1]) << (8*$1)) }
        }
        let length = Int(little(4))
        guard length > 0,length <= Pai.transferRawLimit else { throw Failure("解压后的内容过大或为空") }
        let input = Array(encoded.dropFirst(10).dropLast(8))
        var output = [UInt8](repeating:0,count:length+1)
        let n = compression_decode_buffer(&output,length+1,input,input.count,nil,COMPRESSION_ZLIB)
        guard n == length else { throw Failure("压缩内容长度异常") }
        let raw = Data(output.prefix(n))
        guard DownloadArchive.crc(0,raw) == little(0) else { throw Failure("传输压缩校验失败") }
        return raw
    }
}
struct TransferRequest: Codable {
    let version: Int
    let transferId, receiverDeviceId, receiverPublicKey: String
    let expiresAt: Int
    var code: String { String(receiverDeviceId.prefix(12)) }
    var qr: String {
        guard let bytes = try? JSONEncoder().encode(self) else { return "" }
        return Transfer.requestPrefix + bytes.b64url
    }
    static func parse(_ text: String, now: Int = Transfer.now) throws -> Self {
        guard text.hasPrefix(Transfer.requestPrefix), text.utf8.count < 4096 else { throw Failure("请扫描接收设备上的 BiliPai 请求码") }
        let result = try JSONDecoder().decode(Self.self,from: Data(url64:String(text.dropFirst(Transfer.requestPrefix.count))))
        guard result.version == 1, UUID(uuidString:result.transferId) != nil,
              result.expiresAt > now, result.expiresAt <= now + 660000 else { throw Failure("传输请求无效或已过期") }
        _ = try Transfer.validatedKey(result.receiverPublicKey, id:result.receiverDeviceId)
        return result
    }
}
private struct Envelope: Codable {
    let version: Int
    let transferId, senderDeviceId, senderPublicKey, wrappedKey, iv, ciphertext: String
    var signature: String
    let expiresAt: Int
    var signedBytes: Data {
        Data([transferId,senderDeviceId,senderPublicKey,wrappedKey,iv,ciphertext,String(expiresAt)].joined(separator:".").utf8)
    }
}
struct TransferAccount: Codable {
    let mid: Int
    let sessData, csrf, buvid3: String
    var cookies: [String:String] { ["DedeUserID":String(mid),"SESSDATA":sessData,"bili_jct":csrf,"buvid3":buvid3] }
}
private struct TransferContents: Codable {
    var version = 2
    var contentOnly = false
    let session: TransferAccount
}
struct Transfer {
    static var now: Int { Int(Date.now.timeIntervalSince1970*1000) }
    static let requestPrefix = "bilipai://transfer/request?payload="
    static let envelopePrefix = "bilipai://transfer/envelope?payload="
    static let chunkPrefix = "bilipai://transfer/chunk?"
    let request: TransferRequest
    private let privateKey: SecKey
    init() throws {
        let options: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeySizeInBits:2048]
        guard let key = SecKeyCreateRandomKey(options as CFDictionary,nil),
              let pub = SecKeyCopyPublicKey(key), let raw = SecKeyCopyExternalRepresentation(pub,nil) as Data? else {
            throw Failure("无法创建设备密钥")
        }
        privateKey = key
        let publicKey = raw.spki
        request = TransferRequest(version:1,transferId:UUID().uuidString.lowercased(),
                                  receiverDeviceId:Data(SHA256.hash(data:publicKey)).b64url,
                                  receiverPublicKey:publicKey.b64url,expiresAt:Self.now+600000)
    }
    static func rsa(_ data: Data) -> SecKey? {
        let attrs: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic]
        if let key = SecKeyCreateWithData(data as CFData,attrs as CFDictionary,nil) { return key }
        // SPKI carries a DER BIT STRING containing a PKCS#1 key.
        for skip in [22,24,29,32,38] where data.count > skip && data[skip] == 0x30 {
            let der = Data(data.dropFirst(skip))
            if der.spki == data { return SecKeyCreateWithData(der as CFData,attrs as CFDictionary,nil) }
        }
        return nil
    }
    static func validatedKey(_ text: String,id: String) throws -> SecKey {
        let data = try Data(url64:text)
        guard data.count <= 1024, Data(SHA256.hash(data:data)).b64url == id,
              let key = rsa(data), (256...512).contains(SecKeyGetBlockSize(key)) else { throw Failure("设备公钥校验失败") }
        return key
    }
    func send(_ account: TransferAccount, to recipient: TransferRequest) throws -> [String] {
        guard recipient.expiresAt > Self.now, account.mid > 0, !account.sessData.isEmpty else { throw Failure("请求已过期或未登录") }
        let target = try Self.validatedKey(recipient.receiverPublicKey,id:recipient.receiverDeviceId)
        let raw = try TransferPayload.encode(JSONEncoder().encode(TransferContents(session:account)))
        let secret = SymmetricKey(size:.bits256)
        let aes = secret.withUnsafeBytes { Data($0) }
        let sealed = try AES.GCM.seal(raw,using:secret)
        guard let wrapped = SecKeyCreateEncryptedData(target,.rsaEncryptionOAEPSHA256,aes as CFData,nil) else { throw Failure("加密失败") }
        var envelope = Envelope(version:1,transferId:recipient.transferId,senderDeviceId:request.receiverDeviceId,
                                senderPublicKey:request.receiverPublicKey,wrappedKey:(wrapped as Data).b64url,
                                iv:Data(sealed.nonce).b64url,ciphertext:(sealed.ciphertext + sealed.tag).b64url,
                                signature:"",expiresAt:recipient.expiresAt)
        guard let sign = SecKeyCreateSignature(privateKey,.rsaSignatureMessagePKCS1v15SHA256,envelope.signedBytes as CFData,nil)
        else { throw Failure("签名失败") }
        envelope.signature = (sign as Data).b64url
        let text = Self.envelopePrefix + (try JSONEncoder().encode(envelope)).b64url
        if text.count <= 1100 { return [text] }
        let encoded = Data(text.utf8).b64url
        let size = max(760,(encoded.count+127)/128)
        guard size <= 1500 else { throw Failure("加密数据过长") }
        let total = (encoded.count+size-1)/size
        return (0..<total).map { index in
            Self.chunkPrefix + "id=\(recipient.transferId)&i=\(index)&n=\(total)&d=" + String(encoded.dropFirst(index*size).prefix(size))
        }
    }
    func open(_ text: String, now: Int = Transfer.now) throws -> TransferAccount {
        guard text.hasPrefix(Self.envelopePrefix),text.utf8.count <= 144000 else { throw Failure("无效传输码") }
        let envelope = try JSONDecoder().decode(Envelope.self,from:Data(url64:String(text.dropFirst(Self.envelopePrefix.count))))
        guard envelope.version == 1, envelope.transferId == request.transferId, envelope.expiresAt == request.expiresAt,
              envelope.expiresAt > now else { throw Failure("传输已过期或请求不匹配") }
        let sender = try Self.validatedKey(envelope.senderPublicKey,id:envelope.senderDeviceId)
        let signature = try Data(url64:envelope.signature)
        guard SecKeyVerifySignature(sender,.rsaSignatureMessagePKCS1v15SHA256,envelope.signedBytes as CFData,signature as CFData,nil)
        else { throw Failure("传输签名校验失败") }
        let wrapped = try Data(url64:envelope.wrappedKey)
        guard let rawKey = SecKeyCreateDecryptedData(privateKey,.rsaEncryptionOAEPSHA256,wrapped as CFData,nil),
              (rawKey as Data).count == 32 else { throw Failure("设备加密参数不兼容，请改用官方登录方式") }
        let iv = try Data(url64:envelope.iv)
        let encrypted = try Data(url64:envelope.ciphertext)
        guard iv.count == 12,encrypted.count > 16,encrypted.count <= Pai.transferLimit + 16 else { throw Failure("传输内容长度异常") }
        let bytes = iv + encrypted
        let sealed = try AES.GCM.SealedBox(combined:bytes)
        let clear = try AES.GCM.open(sealed,using:SymmetricKey(data:rawKey as Data))
        let contents = try JSONDecoder().decode(TransferContents.self,from:TransferPayload.decode(clear))
        guard contents.version == 2, !contents.contentOnly, contents.session.mid > 0, !contents.session.sessData.isEmpty else {
            throw Failure("此传输不含可用的登录信息")
        }
        return contents.session
    }
}

struct ChunkBuffer {
    private var parts: [Int:String] = [:]
    private(set) var total = 0
    var count: Int { parts.count }
    mutating func offer(_ raw: String, request: TransferRequest) throws -> String? {
        guard request.expiresAt > Transfer.now else { throw Failure("传输请求已过期") }
        guard raw.utf8.count <= 2400 else { throw Failure("二维码内容过长") }
        if raw.hasPrefix(Transfer.envelopePrefix) { return raw }
        guard raw.hasPrefix(Transfer.chunkPrefix), let fields = URLComponents(string:raw)?.queryItems, fields.count == 4 else {
            throw Failure("请扫描发送方的加密传输码")
        }
        func field(_ name: String) -> String { fields.first { $0.name == name }?.value ?? "" }
        let data = field("d")
        guard field("id") == request.transferId, let index = Int(field("i")),let n = Int(field("n")),
              (1...128).contains(n), (0..<n).contains(index), (total == 0 || n == total),
              !data.isEmpty, data.utf8.count <= 1500, (parts[index] ?? data) == data else { throw Failure("传输分块冲突，请核对设备") }
        total = n; parts[index] = data
        if parts.count < total { return nil }
        let encoded = (0..<n).compactMap { parts[$0] }.joined()
        return String(decoding:try Data(url64:encoded),as:UTF8.self)
    }
}
