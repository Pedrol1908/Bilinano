// GPL-3.0 · WbiUtils.kt, ApiClient.kt and LoginViewModel.kt.
// URLSession and the iOS Keychain substitute for the Android network and account stores.
import Foundation
import CryptoKit
import Security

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
        // Not a cookie. Only used for first-party device, TV playback, coin and dislike requests.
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

actor Service {
    static let shared = Service()
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let deviceID = UUID().uuidString.lowercased()
    static let site = "https://www.bilibili.com/"
    private var cookies = (try? SessionVault.read().current) ?? [:]
    private var generation = 0
    var playbackRevision:Int { generation }
    private var wbi = ""
    private var details = VideoDetailCache()
    private var fetching: [String: (id:UUID, task:Task<VideoMetadata,Error>)] = [:]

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
    func warmContinuation(_ target:Media,key:NextContinuation.Key) async throws
        -> (detail:VideoMetadata,part:String,streams:Streams,revision:Int) {
        let revision = generation
        try validateSession(key.scope,version:revision)
        guard target.key == key.target,target.episode == 0,target.kind == .video,
              CacheJob.validBV(target.bv),!wbi.isEmpty else { throw CancellationError() }
        let detail:VideoMetadata
        if let cached = details.cached(target.bv) { detail = cached }
        else {
            let response = try await exchange(.getVideoInfo,["bvid":target.bv],wifi:true,preheat:true)
            try validateSession(key.scope,version:revision)
            detail = try VideoMetadata(decode(response.0),expected:target.bv)
        }
        let item = try detail.playbackSelection(target,requireExact:true).item
        guard item.cid > 0,item.interactive != true,item.key != key.source,
              !wbi.isEmpty,Date.now.timeIntervalSince(keyTime) < 1800 else { throw CancellationError() }
        let qn = Streams.initialQuality(key.quality)
        let params = ["bvid":item.bv,"cid":String(item.cid),"qn":String(qn),"fnver":"0","fnval":"4048",
                      "fourk":"1","voice_balance":"1"]
        let fields = WBI.signed(params,secret:wbi,time:Int(Date.now.timeIntervalSince1970))
        let response = try await exchange(.getPlayUrl,fields,wifi:true,preheat:true)
        try validateSession(key.scope,version:revision)
        let payload = try decode(response.0)
        try Streams.requireAccess(payload)
        let preference = TrackPreference(first:key.first,second:key.second,audio:key.audio)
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

    private func exchange(_ api: Endpoint, _ query: [String: String], override: [String: String]? = nil, json: Data? = nil, verification: LoginContinuation? = nil, image:ImageForm? = nil, wifi:Bool = false, videoAction:Bool = false, preheat:Bool = false) async throws -> (Data, HTTPURLResponse) {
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
        request.allowsCellularAccess = !wifi && !preheat
        if preheat {
            try Task.checkCancellation()
            guard !api.post,UserDefaults.standard.bool(forKey:"prefetchVideo"),
                  !UserDefaults.standard.bool(forKey:"privateMode"),!ProcessInfo.processInfo.isLowPowerModeEnabled
            else { throw CancellationError() }
            request.allowsConstrainedNetworkAccess = false
            request.allowsExpensiveNetworkAccess = false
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
        if secureFlow {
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
        let (data, response) = try await http.data(for: request, delegate:videoAction ? VideoActionSessionDelegate() : nil)
        try Task.checkCancellation()
        guard snapshot == generation else { throw CancellationError() }
        guard let response = response as? HTTPURLResponse, response.url?.host == host else { throw URLError(.badServerResponse) }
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
        do { return try decode(raw.0) }
        catch let e as Failure {
            if signed && e.code == -403 { wbi = "" }
            throw e
        }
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

    func owned(_ api: Endpoint, _ fields: [String:String], user: Int) async throws -> Wire {
        guard user > 0, cookies["DedeUserID"] == String(user) else { throw Failure("账号已切换，请重试") }
        return try await request(api, fields)
    }
    // Season metadata includes account-specific progress. A subsequent page
    // or follow action must never use a different login or history binding.
    func seasonRequest(_ api:Endpoint,_ fields:[String:String],scope:HistoryScope) async throws -> Wire {
        try await scopedRequest(api,fields,scope:scope)
    }
    // Story recommendations and their signed HOME fallback are bound to this same login.
    func scopedRequest(_ api:Endpoint,_ fields:[String:String],scope:HistoryScope,signed:Bool = false) async throws -> Wire {
        let requestGeneration = generation
        try validateSession(scope,version:requestGeneration,writing:api.post)
        let response:Wire
        if api.post { response = try await owned(api,fields,user:scope.primary) }
        else { response = try await request(api,fields,signed:signed) }
        try validateSession(scope,version:requestGeneration,writing:api.post)
        return response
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
    func upload(_ photos:[DraftPhoto],for use:PictureUse,user:Int) async throws -> [UploadedPicture] {
        guard photos.count <= use.limit else { throw Failure("选择的图片过多") }
        let snapshot = generation
        var result:[UploadedPicture] = []
        for photo in photos {
            try Task.checkCancellation()
            guard generation == snapshot,user > 0,cookies["DedeUserID"] == String(user),let token = cookies["bili_jct"] else {
                throw Failure("账号已切换，请重新登录")
            }
            let form = try ImageForm(bytes:photo.read(),use:use,csrf:token)
            let response = try await exchange(use.endpoint,[:],image:form)
            try Task.checkCancellation()
            result.append(try UploadedPicture(decode(response.0)))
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
    func danmakuSegmentCount(cid:Int,aid:Int,scope:HistoryScope) async throws -> Int? {
        guard cid > 0,aid > 0 else { return nil }
        let version = generation
        try validateSession(scope,version:version)
        let data = try await exchange(.getDanmakuView,["type":"1","oid":String(cid),"pid":String(aid)]).0
        try validateSession(scope,version:version)
        return try Danmaku.metadataCount(data)
    }
    func segment(cid: Int, number: Int, wifi:Bool = false,scope:HistoryScope? = nil) async throws -> Data {
        let version = generation
        if let scope { try validateSession(scope,version:version) }
        let bytes = try await exchange(.getDanmakuSeg, ["type":"1","oid":"\(cid)","segment_index":"\(number)"],wifi:wifi).0
        if let scope { try validateSession(scope,version:version) }
        return bytes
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
        pendingKey?.cancel()
        for job in fetching.values { job.task.cancel() }
        fetching = [:]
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
        let response = try await request(.getTvPlayUrl,fields)
        try Task.checkCancellation()
        return try Projection(response)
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
