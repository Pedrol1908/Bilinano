// GPL-3.0 · LoginAppAuthPolicy, LoginCaptchaRetryPolicy and PiliPlusLoginIdentityPolicy
import Foundation
import CryptoKit

extension Passport {
    // Form component encoding in AppSignUtils, distinct from WBI.
    static func component(_ text:String) -> String {
        let allowed = CharacterSet(charactersIn:"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-_.*")
        return text.addingPercentEncoding(withAllowedCharacters:allowed) ?? ""
    }

    static func digest(_ data:Data) -> String {
        Insecure.MD5.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }

    static let loginDeviceID:String = {
        let store = UserDefaults.standard
        let key = "passportLoginDeviceID"
        if let value = store.string(forKey:key),value.utf8.count == 34,
           value.range(of:"^[0-9a-f]{34}$",options:.regularExpression) != nil { return value }
        let date = Calendar(identifier:.gregorian).dateComponents(in:.current,from:.now)
        let year = date.year ?? 0
        let values = [year/100,year%100,date.month ?? 0,date.day ?? 0,date.hour ?? 0,date.minute ?? 0,date.second ?? 0]
        var bytes = (0..<16).map { _ in UInt8.random(in:0...255) }
        for number in values { bytes.append(UInt8(truncatingIfNeeded:(number / 10) << 4 | (number % 10))) }
        bytes += (0..<8).map { _ in UInt8.random(in:0...255) }
        let value = digest(Data(bytes)) + String(format:"%02x",bytes.reduce(UInt8(0),&+))
        store.set(value,forKey:key)
        return value
    }()

    static func encryptedDeviceValue(_ key:Wire) throws -> String {
        let symbols = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        let value = String((0..<16).map { _ in symbols[Int.random(in:symbols.indices)] })
        return try rsaValue(value,publicKey:key)
    }
}

struct HDChallenge:Error,Sendable {
    let data:Wire?
    // Extract only challenge parameters. Never navigate to a server-supplied URL.
    static func read(_ raw:String) -> Wire? {
        guard raw.utf8.count <= 4096, let url = URLComponents(string:raw.trimmed),
              url.scheme == "https",let host = url.host?.lowercased(),
              ["passport.bilibili.com","www.bilibili.com","account.bilibili.com"].contains(host),
              url.user == nil,url.password == nil,url.port == nil || url.port == 443,
              let query = url.queryItems else { return nil }
        var fields:[String:String] = [:]
        for name in ["recaptcha_token","gee_gt","gee_challenge"] {
            let values = query.filter { $0.name == name }
            guard values.count == 1,let value = values.first?.value?.trimmed,
                  !value.isEmpty,value.rangeOfCharacter(from:.controlCharacters) == nil else { return nil }
            fields[name] = value
        }
        return try? LoginContinuation.captcha(Wire(fields))
    }

    static func check(_ root:Wire,sending:Bool,proved:Bool) throws {
        guard root["code"].exists,let code = Int(root["code"].text) else { throw Failure("无法读取登录响应") }
        let result = root.payload
        let link = result.first("recaptcha_url","url")
        let incomplete = sending && code == 0 && (!result["recaptcha_url"].text.isEmpty || result["captcha_key"].text.trimmed.isEmpty)
        guard code == -105 || incomplete else { return }
        guard !proved else { throw Failure("验证未通过，请重新操作或在官方页面完成登录") }
        if let data = read(link) { throw HDChallenge(data:data) }
        if sending { throw HDChallenge(data:nil) }
        throw Failure("此安全验证需要在官方页面完成")
    }
}

struct HDLogin:Sendable {
    let buvid:String
    let identifier:String
    let model:String
    let system:String
    let millis:Int64
    init(model:String,system:String,buvid:String = Passport.loginBuvid,identifier:String = Passport.loginDeviceID,
         millis:Int64 = Int64(Date.now.timeIntervalSince1970 * 1000)) {
        self.buvid = buvid; self.identifier = identifier
        self.model = model; self.system = system; self.millis = millis
    }

    private var base:[String:String] {
        ["build":"2001100","c_locale":"zh_CN","channel":"master","disable_rcmd":"0",
         "mobi_app":"android_hd","platform":"android","s_locale":"zh_CN","buvid":buvid,"local_id":buvid,
         "statistics":#"{"appId":5,"platform":3,"version":"2.0.1","abtest":""}"#,"ts":String(millis/1000)]
    }
    private func device(_ encrypted:String) throws -> [String:String] {
        guard !encrypted.isEmpty,!identifier.isEmpty,!buvid.isEmpty else { throw Failure("设备凭据不可用") }
        var fields = base
        fields["bili_local_id"] = identifier
        fields["device_id"] = identifier
        fields["device"] = "phone"
        // The HD protocol is shared with BiliPai. Describe the actual Apple device.
        fields["device_name"] = model
        fields["device_platform"] = system
        fields["dt"] = Passport.component(encrypted)
        return fields
    }
    private func verified(_ fields:[String:String],proof:[String:String]?) throws -> [String:String] {
        var result = fields
        if let proof {
            for (input,output) in [("token","recaptcha_token"),("challenge","gee_challenge"),
                                   ("validate","gee_validate"),("seccode","gee_seccode")] {
                guard let value = proof[input],!value.trimmed.isEmpty,value.utf8.count <= 4096,
                      value.rangeOfCharacter(from:.controlCharacters) == nil else { throw Failure("请重新完成安全验证") }
                result[output] = value
            }
        }
        return Passport.hd(result)
    }
    func send(region:CallingRegion,phone:String,proof:[String:String]?) throws -> [String:String] {
        guard region.accepts(phone) else { throw Failure("请检查手机号码与地区") }
        var result = base
        result["login_session_id"] = Passport.digest(Data((buvid+String(millis)).utf8))
        result["cid"] = region.code
        result["tel"] = phone
        return try verified(result,proof:proof)
    }
    func sms(region:CallingRegion,phone:String,code:String,ticket:String,encrypted:String) throws -> [String:String] {
        guard !ticket.trimmed.isEmpty,region.accepts(phone),Passport.validCode(code) else { throw Failure("请检查短信验证码或重新获取") }
        var result = try device(encrypted)
        result["cid"] = region.code
        result["tel"] = phone
        result["code"] = code
        result["captcha_key"] = ticket
        result["from_pv"] = "main.my-information.my-login.0.click"
        result["from_url"] = Passport.component("bilibili://user_center/mine")
        return Passport.hd(result)
    }
    func password(username:String,cipher:String,encrypted:String,proof:[String:String]?) throws -> [String:String] {
        guard !username.trimmed.isEmpty,!cipher.isEmpty else { throw Failure("请填写账号和密码") }
        var result = try device(encrypted)
        result["username"] = username.trimmed
        result["password"] = cipher
        result["permission"] = "ALL"
        result["from_pv"] = "main.homepage.avatar-nologin.all.click"
        result["from_url"] = Passport.component("bilibili://pegasus/promo")
        return try verified(result,proof:proof)
    }
}
