// GPL-3.0 · NearbyIdentity, NearbyTlsKeyManager and NearbySession.
// This installation has a distinct P-256 key. It never uses a login token.
import Foundation
import Network
import Security

struct NearbyIdentity {
    let pin:String
    let local:SecIdentity
    private static let label = "BiliPai Nearby v3"
    private static let tag = Data("io.github.pedrol1908.bilipai.nearby.v3".utf8)
    private static let unavailable = NearbyPolicy.Issue.unavailable
    private static let queue = DispatchQueue(label:"BiliPai.Nearby.Trust",qos:.userInitiated)
    // id-ecPublicKey with named curve prime256v1. Android pins SubjectPublicKeyInfo,
    // whereas Security.framework exports only the uncompressed public point.
    private static func publicInfo(_ key:SecKey) throws -> Data {
        let attributes = SecKeyCopyAttributes(key) as? [String:Any]
        guard attributes?[kSecAttrKeyType as String] as? String == (kSecAttrKeyTypeECSECPrimeRandom as String),
              let bytes = SecKeyCopyExternalRepresentation(key,nil) as Data?,bytes.count == 65,bytes.first == 4
        else { throw unavailable }
        return Data([0x30,0x59,0x30,0x13,0x06,0x07,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,
                     0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07,0x03,0x42,0x00]) + bytes
    }
    private static func key() throws -> SecKey {
        let query:[CFString:Any] = [kSecClass:kSecClassKey,kSecAttrApplicationTag:tag,
            kSecAttrKeyType:kSecAttrKeyTypeECSECPrimeRandom,kSecAttrKeyClass:kSecAttrKeyClassPrivate,
            kSecReturnRef:true,kSecMatchLimit:kSecMatchLimitOne]
        var ref:CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&ref)
        if status == errSecSuccess,let ref,CFGetTypeID(ref) == SecKeyGetTypeID() { return ref as! SecKey }
        guard status == errSecItemNotFound,
              let access = SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           .privateKeyUsage,nil) else { throw unavailable }
        let storage:[CFString:Any] = [kSecAttrApplicationTag:tag,kSecAttrIsPermanent:true,kSecAttrAccessControl:access]
        let params:[CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeECSECPrimeRandom,kSecAttrKeySizeInBits:256,
            kSecAttrTokenID:kSecAttrTokenIDSecureEnclave,kSecPrivateKeyAttrs:storage]
        guard let key = SecKeyCreateRandomKey(params as CFDictionary,nil) else { throw unavailable }
        return key
    }
    private static func certificate(_ key:SecKey,info:Data) throws -> SecCertificate {
        // Only a locally generated, fixed-template X.509 certificate is encoded
        // here. All signing and all TLS operations go through the system.
        func field(_ tag:UInt8,_ payload:Data) -> Data {
            let n = payload.count
            let size:[UInt8] = n < 128 ? [UInt8(n)] :
                (n < 256 ? [0x81,UInt8(n)] : [0x82,UInt8(n >> 8),UInt8(n & 255)])
            return Data([tag] + size) + payload
        }
        let algorithm = Data([0x30,0x0a,0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x04,0x03,0x02])
        let common = field(0x0c,Data("BiliPai Nearby".utf8))
        let name = field(0x30,field(0x31,field(0x30,Data([6,3,0x55,4,3]) + common)))
        let dates = field(0x30,field(0x17,Data("200101000000Z".utf8)) + field(0x18,Data("20500101000000Z".utf8)))
        let serial = field(2,Data([1]) + Data(NearbyPolicy.token().utf8.prefix(16)))
        var fields = Data([0xa0,3,2,1,2]) + serial + algorithm
        fields.append(name)
        fields.append(dates)
        fields.append(name)
        fields.append(info)
        let body = field(0x30,fields)
        guard let signature = SecKeyCreateSignature(key,.ecdsaSignatureMessageX962SHA256,body as CFData,nil) as Data?,
              let certificate = SecCertificateCreateWithData(nil,
                  field(0x30,body + algorithm + field(3,Data([0]) + signature)) as CFData) else { throw unavailable }
        return certificate
    }
    private static func existing(_ info:Data) throws -> SecIdentity? {
        let query:[CFString:Any] = [kSecClass:kSecClassIdentity,kSecReturnRef:true,kSecMatchLimit:kSecMatchLimitAll]
        var ref:CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&ref)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,let results = ref as? [SecIdentity] else { throw unavailable }
        for identity in results {
            var cert:SecCertificate?
            guard SecIdentityCopyCertificate(identity,&cert) == errSecSuccess,let cert,
                  let key = SecCertificateCopyKey(cert),(try? publicInfo(key)) == info else { continue }
            return identity
        }
        return nil
    }
    static func load() throws -> Self {
        let privateKey = try key()
        guard let pub = SecKeyCopyPublicKey(privateKey) else { throw unavailable }
        let info = try publicInfo(pub)
        let pin = NearbyPolicy.pin(info)
        if let local = try existing(info) { return Self(pin:pin,local:local) }
        let cert = try certificate(privateKey,info:info)
        let record:[CFString:Any] = [kSecClass:kSecClassCertificate,kSecValueRef:cert,
            kSecAttrLabel:label,kSecAttrAccessible:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemAdd(record as CFDictionary,nil)
        guard status == errSecSuccess || status == errSecDuplicateItem,let local = try existing(info)
        else { throw unavailable }
        return Self(pin:pin,local:local)
    }
    private static func validSelfSignature(_ cert:SecCertificate,key:SecKey) -> Bool {
        // The Android Keystore issues the leaf as its own trust anchor.
        // SecTrust alone may skip an anchor's signature and validity dates.
        let bytes = [UInt8](SecCertificateCopyData(cert) as Data)
        var i = 0
        func take(_ tag:UInt8) -> Range<Int>? {
            guard i+2 <= bytes.count,bytes[i] == tag else { return nil }
            var n = Int(bytes[i+1])
            i += 2
            if n >= 128 {
                let count = n - 128
                guard (1...2).contains(count),i+count <= bytes.count,bytes[i] != 0 else { return nil }
                n = 0
                for _ in 0..<count { n = (n << 8) + Int(bytes[i]); i += 1 }
                if n < 128 { return nil }
            }
            guard n <= bytes.count-i else { return nil }
            defer { i += n }
            return i..<(i+n)
        }
        guard bytes.count <= 8192,let wrapper = take(0x30),wrapper.upperBound == bytes.count else { return false }
        i = wrapper.lowerBound
        let start = i
        guard let tbs = take(0x30),let alg = take(0x30),let signature = take(3),i == bytes.count,
              signature.count > 1,bytes[signature.lowerBound] == 0 else { return false }
        var algorithm:SecKeyAlgorithm
        let oid = Array(bytes[alg])
        switch oid {
        case [6,8,42,134,72,206,61,4,3,2]: algorithm = .ecdsaSignatureMessageX962SHA256
        case [6,8,42,134,72,206,61,4,3,3]: algorithm = .ecdsaSignatureMessageX962SHA384
        case [6,8,42,134,72,206,61,4,3,4]: algorithm = .ecdsaSignatureMessageX962SHA512
        default:return false
        }
        guard SecKeyVerifySignature(key,algorithm,Data(bytes[start..<tbs.upperBound]) as CFData,
                    Data(bytes[signature].dropFirst()) as CFData,nil) else { return false }
        i = tbs.lowerBound
        if i < bytes.count,bytes[i] == 0xa0, take(0xa0) == nil { return false }
        guard take(2) != nil,let inner = take(0x30),Array(bytes[inner]) == oid,
              let issuer = take(0x30),let dates = take(0x30),let subject = take(0x30),
              bytes[issuer].elementsEqual(bytes[subject]),i < tbs.upperBound else { return false }
        i = dates.lowerBound
        func date() -> Date? {
            guard i < dates.upperBound else { return nil }
            let tag = bytes[i]
            guard tag == 0x17 || tag == 0x18,let span = take(tag),i <= dates.upperBound,
                  span.count == (tag == 0x17 ? 13 : 15),var text = String(bytes:bytes[span],encoding:.ascii),
                  text.last == "Z" else { return nil }
            if tag == 0x17 { text = (text.prefix(2) >= "50" ? "19" : "20") + text }
            let format = DateFormatter()
            format.locale = Locale(identifier:"en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT:0)
            format.dateFormat = "yyyyMMddHHmmss'Z'"
            return format.date(from:text)
        }
        guard let begin = date(),let end = date(),i == dates.upperBound else { return false }
        let now = Date()
        return begin <= now && now <= end
    }
    private static func fingerprint(_ certificate:SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),let bytes = try? publicInfo(key),
              validSelfSignature(certificate,key:key) else { return nil }
        return NearbyPolicy.pin(bytes)
    }
    static func remotePin(_ connection:NWConnection) -> String? {
        guard let tls = connection.metadata(definition:NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var certificates = [SecCertificate]()
        guard sec_protocol_metadata_access_peer_certificate_chain(tls.securityProtocolMetadata,{ item in
            certificates.append(sec_certificate_copy_ref(item).takeRetainedValue())
        }),certificates.count == 1 else { return nil }
        return fingerprint(certificates[0])
    }
    func parameters(expected:String?,allowed:@escaping @Sendable (String) -> Bool) throws -> NWParameters {
        guard let identity = sec_identity_create(local) else { throw Self.unavailable }
        let tls = NWProtocolTLS.Options(), own = pin
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options,identity)
        sec_protocol_options_set_min_tls_protocol_version(options,.TLSv12)
        sec_protocol_options_set_peer_authentication_required(options,true)
        sec_protocol_options_set_tls_resumption_enabled(options,false)
        sec_protocol_options_set_verify_block(options,{ _,trust,complete in
            let value = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(value) as? [SecCertificate],chain.count == 1,
                  let remote = Self.fingerprint(chain[0]),remote != own,
                  (expected.map { remote == $0 } ?? allowed(remote)) else { complete(false); return }
            complete(true)
        },Self.queue)
        let params = NWParameters(tls:tls,tcp:NWProtocolTCP.Options())
        params.prohibitedInterfaceTypes = [.cellular,.loopback]
        params.preferNoProxies = true
        params.allowLocalEndpointReuse = true
        return params
    }
}
