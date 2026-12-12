// GPL-3.0 · WbiUtils.kt, ApiClient.kt and LoginViewModel.kt.
// URLSession and the iOS Keychain substitute for the Android network and account stores.
import Foundation
import CryptoKit
import Security

enum WBI {
    static func form(_ params: [String: String]) -> String {
        let chars = CharacterSet(charactersIn: "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-._~")
        return params.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: chars) ?? "")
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

private enum SessionVault {
    static var lookup: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "BiliPai",
         kSecAttrAccount as String: "BiliPai.Web"]
    }
    static func read() -> [String: String] {
        var keys = lookup
        keys[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(keys as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
    static func save(_ values: [String: String]) throws {
        if values.isEmpty {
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

actor Service {
    static let shared = Service()
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let site = "https://www.bilibili.com/"
    private var cookies = SessionVault.read()
    private var generation = 0
    private var wbi = ""
    private var keyTime = Date.distantPast
    private var pendingKey: Task<String, Error>?
    private let http: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 35
        http = URLSession(configuration: config)
    }

    private func exchange(_ api: Endpoint, _ query: [String: String], override: [String: String]? = nil) async throws -> (Data, HTTPURLResponse) {
        let snapshot = generation
        var fields = query
        let session = override ?? cookies
        if api.post {
            guard let csrf = session["bili_jct"], !csrf.isEmpty else { throw Failure("请先登录", -101) }
            fields["csrf"] = csrf
        }
        let body = WBI.form(fields)
        guard let url = URL(string: api.url + (api.post || body.isEmpty ? "" : "?" + body)),
              url.scheme == "https", let host = url.host, host.hasSuffix(".bilibili.com") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(Self.ua, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.site, forHTTPHeaderField: "Referer")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue(session.map { "\($0.key)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
        if api.post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.utf8)
        }
        let (data, response) = try await http.data(for: request)
        try Task.checkCancellation()
        guard snapshot == generation else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.url?.host == host else { throw URLError(.badServerResponse) }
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

    private func getKey() async throws -> String {
        if !wbi.isEmpty && Date.now.timeIntervalSince(keyTime) < 1800 { return wbi }
        if let pendingKey { return try await pendingKey.value }
        let task = Task {
            if cookies["buvid3"] == nil, let result = try? await exchange(.getSpi, [:]),
               let identifiers = try? decode(result.0) {
                for (name, field) in [("buvid3","b_3"),("buvid4","b_4")] where !identifiers[field].text.isEmpty {
                    cookies[name] = identifiers[field].text
                }
            }
            let response = try await exchange(.getNavInfo, [:])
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

    func request(_ api: Endpoint, _ params: [String: String] = [:], signed: Bool = false) async throws -> Wire {
        let snapshot = generation
        var fields = params
        if signed {
            let key = try await getKey()
            fields = WBI.signed(params, secret: key, time: Int(Date.now.timeIntervalSince1970))
        }
        try Task.checkCancellation()
        guard snapshot == generation else { throw CancellationError() }
        let raw = try await exchange(api, fields)
        do { return try decode(raw.0) }
        catch let e as Failure {
            if signed && e.code == -403 { wbi = "" }
            throw e
        }
    }

    func segment(cid: Int, number: Int) async throws -> Data {
        try await exchange(.getDanmakuSeg, ["type":"1","oid":"\(cid)","segment_index":"\(number)"]).0
    }
    func current() async throws -> Account? {
        guard cookies["SESSDATA"] != nil else { return nil }
        return try await Account(request(.getNavInfo))
    }
    func logout() throws {
        try SessionVault.save([:])
        generation += 1
        cookies.removeAll()
        wbi = ""
    }

    enum Scan { case waiting, confirm, authorized(Account) }
    func poll(_ key: String) async throws -> Scan {
        let (data, response) = try await exchange(.pollQrCode, ["qrcode_key": key])
        let state = try decode(data)
        switch state["code"].int {
        case 86101: return .waiting
        case 86090: return .confirm
        case 86038: throw Failure("二维码已失效，请刷新")
        case 0:
            guard let headers = response.allHeaderFields as? [String:String], let url = response.url else { throw Failure("未取得登录凭据") }
            var fields = cookies.filter { $0.key.hasPrefix("buvid") }
            let names: Set<String> = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid"]
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: headers, for: url) where names.contains(cookie.name) {
                fields[cookie.name] = cookie.value
            }
            if let url = URLComponents(string: state["url"].text), let host = url.host, host.hasSuffix(".bilibili.com") {
                for item in url.queryItems ?? [] where names.contains(item.name) && fields[item.name] == nil {
                    fields[item.name] = item.value
                }
            }
            guard let session = fields["SESSDATA"], !session.isEmpty else { throw Failure("未取得登录凭据，请重新扫码") }
            let verification = try await exchange(.getNavInfo, [:], override: fields)
            guard let account = try Account(decode(verification.0)) else { throw Failure("账号验证未通过") }
            try Task.checkCancellation()
            try SessionVault.save(fields)
            generation += 1
            cookies = fields
            wbi = ""
            return .authorized(account)
        default: throw Failure(state["message"].text.or("登录未完成"))
        }
    }
}
