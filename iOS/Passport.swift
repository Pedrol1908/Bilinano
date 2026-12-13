// GPL-3.0 · BiliPai LoginPhonePolicy, LoginCookieImportPolicy, BilibiliLoginQr,
// SessionRepository and PassportApi.
import Foundation
import CryptoKit
import Security

struct CallingRegion: Hashable, Identifiable, Sendable {
    let id: Int
    let code, name: String
    static let defaults = Pai.regions.map { CallingRegion(id: $0.0, code: $0.1, name: $0.2) }
    func accepts(_ phone: String) -> Bool {
        let range: ClosedRange<Int>
        switch code {
        case "86": range = 11...11
        case "852","853","65": range = 8...8
        case "886": range = 9...10
        case "1": range = 10...10
        case "81","44": range = 10...11
        case "82","60": range = 9...11
        case "61": range = 9...9
        case "33","49","39","7": range = 9...12
        default: range = 6...15
        }
        return range.contains(phone.utf8.count) && phone.utf8.allSatisfy { (48...57).contains($0) }
    }
    static func parse(_ data: Wire) -> [CallingRegion] {
        var ids = Set<Int>()
        let rows = data["common"].list + data["others"].list.sorted { $0["cname"].text < $1["cname"].text }
        return rows.compactMap { item -> CallingRegion? in
            let id = item["id"].int
            let code = item["country_id"].text.trimmingCharacters(in: CharacterSet(charactersIn: "+ "))
            let name = item["cname"].text.trimmed
            guard id > 0, Int(code) != nil, !name.isEmpty, ids.insert(id).inserted else { return nil }
            return CallingRegion(id: id, code: code, name: name)
        }
    }
}

struct LoginCode: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let tv: Bool
    private let requestID:String
    func matches(_ key:String,tv useTV:Bool) -> Bool {
        tv == useTV && requestID == key
    }
    init?(_ raw: String) {
        guard raw.utf8.count <= 4096, var c = URLComponents(string: raw.trimmed),
              c.scheme == "https", c.user == nil, c.password == nil, c.fragment == nil,
              c.port == nil || c.port == 443 else { return nil }
        switch (c.host, c.percentEncodedPath) {
        case ("passport.bilibili.com", "/x/passport-tv-login/h5/qrcode/auth"): tv = true
        case ("passport.bilibili.com", "/h5-app/passport/login/scan"),
             ("account.bilibili.com", "/h5/account-h5/auth/scan-web"): tv = false
        default: return nil
        }
        let field = tv ? "auth_code" : "qrcode_key"
        let matches = c.queryItems?.filter { $0.name == field } ?? []
        guard matches.count == 1, let key = matches[0].value,
              key.utf8.count == 32, key.allSatisfy(\.isHexDigit) else { return nil }
        requestID = key
        c.queryItems = matches
        guard let target = c.url else { return nil }
        url = target
    }
}

enum Passport {
    static let names: Set<String> = ["SESSDATA","DedeUserID","DedeUserID__ckMd5","bili_jct","sid","buvid3","buvid4","buvid_fp"]
    static func clean(_ values: [String:String]) -> [String:String] {
        values.filter { key, value in
            names.contains(key) && !value.isEmpty && value.utf8.count <= 8192
                && value.utf8.allSatisfy { (33...126).contains($0) && $0 != 59 }
        }
    }
    static func parse(_ raw: String) throws -> [String:String] {
        guard raw.utf8.count <= 32768 else { throw Failure("Cookie 内容过长") }
        var fields: [String:String] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            var row = String(line).trimmed
            for prefix in ["cookie:","set-cookie:"] where row.lowercased().hasPrefix(prefix) {
                row = String(row.dropFirst(prefix.count)).trimmed
            }
            for part in row.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if pair.count == 2 {
                    let value = String(pair[1]).trimmed
                    fields[String(pair[0]).trimmed] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
        }
        let result = clean(fields)
        guard result["SESSDATA"] != nil else { throw Failure("请输入本人的有效 Cookie，需含 SESSDATA") }
        return result
    }

    static func validCode(_ value: String) -> Bool {
        value.utf8.count == 6 && value.utf8.allSatisfy { (48...57).contains($0) }
    }
    // LoginPhonePolicy.resolveSmsApiCid uses country_id, not the region
    // picker's row id. Bind both web calls to the same SMS request context.
    static func webSMS(region:CallingRegion,phone:String) -> [String:String] {
        let cid = Int(region.code) ?? region.id
        return ["cid":String(cid),"tel":phone,"source":"main_web"]
    }
    static func sms(region: CallingRegion, phone: String, code: String, key: String) -> [String:String] {
        var fields = webSMS(region:region,phone:phone)
        fields["code"] = code
        fields["captcha_key"] = key
        return fields
    }
    static func hd(_ fields: [String:String]) -> [String:String] {
        var params = fields
        params["appkey"] = Pai.hdApp
        let input = params.keys.sorted().map { component($0) + "=" + component(params[$0] ?? "") }
            .joined(separator:"&") + Pai.hdSalt
        params["sign"] = Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        return params
    }

    static func loginAddress(_ value:String) -> Bool {
        guard value.utf8.count <= 4096,let url = URLComponents(string:value),
              url.scheme == "https",url.port == nil || url.port == 443,url.fragment == nil,
              url.user == nil,url.password == nil,let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".bilibili.com")
    }
    static func qrFields(key: String? = nil, timestamp: Int = Int(Date.now.timeIntervalSince1970)) -> [String:String] {
        var fields = ["local_id":"0", "ts":String(timestamp)]
        if let key { fields["auth_code"] = key }
        else { fields["platform"] = "android"; fields["mobi_app"] = "android_hd" }
        return hd(fields)
    }
    static func encrypt(_ password: String, publicKey: Wire) throws -> String {
        let salt = publicKey["hash"].text
        guard !password.isEmpty,!salt.isEmpty else { throw Failure("缺少密码或公钥信息") }
        return try rsaValue(salt + password,publicKey:publicKey)
    }
    static func rsaValue(_ text:String,publicKey:Wire) throws -> String {
        let pem = publicKey["key"].text
        let base = pem.components(separatedBy: .newlines).filter { !$0.contains("-----") }.joined()
        guard !text.isEmpty,let bytes = Data(base64Encoded: base),
              let key = Transfer.rsa(bytes),
              let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(text.utf8) as CFData, nil)
        else { throw Failure("密码加密失败，请重新获取公钥") }
        return (cipher as Data).base64EncodedString()
    }

    static func cookies(from response: HTTPURLResponse, data: Wire) -> [String:String] {
        var fields: [String:String] = [:]
        if let url = response.url {
            for (header, value) in response.allHeaderFields where String(describing: header).lowercased() == "set-cookie" {
                for cookie in HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie":String(describing: value)], for: url) {
                    fields[cookie.name] = cookie.value
                }
            }
        }
        for cookie in data["cookie_info"]["cookies"].list { fields[cookie["name"].text] = cookie["value"].text }
        if let url = URLComponents(string: data["url"].text), url.scheme == "https",
           let host = url.host, host.hasSuffix(".bilibili.com") {
            for item in url.queryItems ?? [] where fields[item.name] == nil { fields[item.name] = item.value }
        }
        return clean(fields)
    }
}

struct Puzzle: Identifiable, Sendable {
    let id = UUID()
    let token, challenge, config: String
    static func prepare(_ raw: Wire) async throws -> Puzzle {
        let token = raw["token"].text, gt = raw["geetest"]["gt"].text, challenge = raw["geetest"]["challenge"].text
        guard !token.isEmpty, !gt.isEmpty, !challenge.isEmpty else { throw Failure("此登录验证需要在哔哩哔哩官方页面完成") }
        let url = URL(string: "https://api.geetest.com/gettype.php")!.appending(queryItems: [.init(name: "gt", value: gt)])
        let (bytes, response) = try await URLSession.shared.data(from: url)
        guard response.url?.host == "api.geetest.com" else { throw Failure("验证服务不可用") }
        let text = String(decoding: bytes, as: UTF8.self).trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "();"))
        guard let root = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String:Any],
              root["status"] as? String == "success", var values = root["data"] as? [String:Any] else { throw Failure("无法取得验证配置") }
        values["gt"] = gt
        values["challenge"] = challenge
        values["offline"] = false
        values["new_captcha"] = true
        values["product"] = "bind"
        values["width"] = "100%"
        values["https"] = true
        values["protocol"] = "https://"
        return Puzzle(token: token, challenge: challenge, config: try JSONSerialization.data(withJSONObject: values).base64EncodedString())
    }
}

/// Reject cross-host redirects before URLSession can forward any request body.
final class SameOrigin: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let allowed = request.url?.host == task.originalRequest?.url?.host && request.url?.scheme == "https" &&
            (request.url?.port ?? 443) == 443
        completionHandler(allowed ? request : nil)
    }
}

// LoginRiskPolicy. Never persist a verification URL, challenge or SMS.
struct LoginContinuation:Error,Sendable {
    let id = UUID()
    let url:URL
    let temporary:String
    let requestID:String
    let source:String
    init?(_ data:Wire) {
        let value = data["url"].text.trimmed
        guard data["status"].int == 2, value.utf8.count <= 4096,
              let parts = URLComponents(string:value),parts.scheme == "https",
              let host = parts.host?.lowercased(),["passport.bilibili.com","account.bilibili.com","www.bilibili.com"].contains(host),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let url = parts.url,let query = parts.queryItems else { return nil }
        func field(_ name:String) -> String? {
            let fields = query.filter { $0.name == name }
            guard fields.count == 1, let text = fields[0].value?.trimmed, !text.isEmpty,
                  text.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
            return text
        }
        guard let token = field("tmp_token"), let request = field("request_id"),
              query.filter({ $0.name == "source" }).count <= 1 else { return nil }
        temporary = token
        requestID = request
        source = field("source") ?? "risk"
        self.url = url
    }

    static func boundPhone(_ info:Wire) throws -> String {
        let account = info["account_info"]
        guard account["tel_verify"].yes else { throw Failure("此账号暂不支持手机验证，请使用官方安全中心。") }
        let masked = account["hide_tel"].text.trimmed
        return masked.contains("*") && masked.count <= 32 ? masked : "已绑定手机号"
    }

    static func captcha(_ data:Wire) throws -> Wire {
        let token = data["recaptcha_token"].text.trimmed
        let gt = data["gee_gt"].text.trimmed
        let challenge = data["gee_challenge"].text.trimmed
        guard !token.isEmpty, !gt.isEmpty, !challenge.isEmpty else { throw Failure("请在官方安全中心完成此项验证。") }
        return Wire(["token":token,"geetest":["gt":gt,"challenge":challenge]])
    }

    func sendFields(_ proof:[String:String]) throws -> [String:String] {
        guard let token = proof["token"], let challenge = proof["challenge"],
              let validate = proof["validate"], let seccode = proof["seccode"],
              [token,challenge,validate,seccode].allSatisfy({ !$0.trimmed.isEmpty }) else {
            throw Failure("请重新完成安全验证")
        }
        return Passport.hd(["disable_rcmd":"0","sms_type":"loginTelCheck","tmp_code":temporary,
                            "gee_challenge":challenge,"gee_validate":validate,"gee_seccode":seccode,
                            "recaptcha_token":token])
    }

    func verificationFields(code:String,ticket:String) throws -> [String:String] {
        guard Passport.validCode(code), !ticket.trimmed.isEmpty else { throw Failure("请先获取并输入正确的短信验证码") }
        return Passport.hd(["type":"loginTelCheck","code":code,"tmp_code":temporary,"request_id":requestID,
                            "source":source,"captcha_key":ticket])
    }
}

extension Passport {
    // PiliPlusLoginIdentityStore keeps the app login identity distinct from web cookies.
    static let loginBuvid:String = {
        let storage = UserDefaults.standard
        let key = "passportLoginBuvid"
        if let stored = storage.string(forKey:key), stored.utf8.count == 37,
           stored.range(of:"^XY[0-9a-f]{35}$",options:.regularExpression) != nil { return stored }
        let random = (0..<16).map { _ in UInt8.random(in:0...255) }
        let hash = Insecure.MD5.hash(data:Data(random)).map { String(format:"%02x",$0) }.joined()
        let digits = Array(hash)
        let value = "XY\(digits[2])\(digits[12])\(digits[22])\(hash)"
        storage.set(value,forKey:key)
        return value
    }()

    static func exchangeFields(code:String, buvid:String, timestamp:Int) throws -> [String:String] {
        guard !code.trimmed.isEmpty, !buvid.isEmpty else { throw Failure("验证已失效，请重新登录") }
        return hd(["build":"2001100","buvid":buvid,"code":code,"disable_rcmd":"0",
                   "grant_type":"authorization_code","local_id":buvid,"mobi_app":"android_hd",
                   "platform":"android","ts":String(timestamp)])
    }

    static func hdAccess(_ info:Wire) -> String? {
        let value = info["token_info"]["access_token"].text.or(info["access_token"].text)
        guard !value.isEmpty, value.utf8.count <= 1024, value.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        return value
    }

    static func deviceFields(access:String?, csrf:String, buvid:String, timestamp:Int) throws -> [String:String] {
        guard let access, !access.trimmed.isEmpty else { throw Failure("当前登录方式未提供设备查询凭据。请在添加账号时使用 TV 扫码重新登录。") }
        var fields = ["access_key":access,"csrf":csrf,"device_name":"android","device_platform":"android",
                      "platform":"android","ts":String(timestamp),"mobi_app":"android_hd",
                      "statistics":#"{"appId":5,"platform":3,"version":"2.0.1","abtest":""}"#]
        if !buvid.isEmpty { fields["buvid"] = buvid; fields["local_id"] = buvid }
        return hd(fields)
    }

    static func activityRows(_ data:Wire, devices:Bool) throws -> [Wire] {
        let list = data[devices ? "devices":"list"]
        guard list.isList else { throw Failure(devices ? "登录设备数据不完整，请重试" : "登录记录数据不完整，请重试") }
        return list.list
    }
}
