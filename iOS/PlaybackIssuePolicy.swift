// GPL-3.0 · PlaybackUserActionTracker, PlayerOverlayModels and SettingsModels.
import Foundation

// VideoPlaybackPolicies.PlaybackRecoveryUpdate. Only fixed event labels and
// relative time can enter diagnostics. No AVFoundation error descriptions,
// server messages, URLs or account and video identifiers are exported.
struct PlaybackRecoveryTrace:Sendable {
    static let reportFields:Set<String> = [
        "状态","阶段","错误码","线路","首帧","音轨检测","画质","画面尺寸","视频标称码率","音频标称码率",
        "倍速","主播放进度","前方缓冲","音轨进度","音轨缓冲","音轨减画面","同步校准"
    ]
    struct Owner:Equatable,Sendable {
        let visit,session:UUID
        let bv:String
        let cid:Int
    }
    enum Step:String,Sendable {
        case check = "正在检查备用线路"
        case timeout = "播放器操作超时，正在重新打开当前音画"
        case video = "正在切换视频线路"
        case audio = "正在切换音频线路"
        case both = "正在切换音视频线路"
        case ordinary = "正在尝试普通音质"
        case decoder = "正在尝试同画质其他编码"
        case lower = "正在尝试较低画质"
        case expired = "播放地址过期，正在重新获取"
        case refresh = "备用线路未能恢复，正在重新获取播放地址"
        case received = "已获取新的播放地址，正在尝试播放"
        case restored = "播放已恢复"
        case paused = "线路已恢复，保持暂停"
        case refused = "平台拒绝播放请求"
        case failed = "播放未能恢复"
        var terminal:Bool {
            switch self {
            case .restored,.paused,.refused,.failed:return true
            default:return false
            }
        }
    }
    private var origin:TimeInterval = 0
    private var last:TimeInterval = 0
    private(set) var owner:Owner?
    private(set) var entries:[String] = []
    private(set) var current:Step?
    mutating func record(_ step:Step,for source:Owner,now:TimeInterval) {
        guard now.isFinite,now >= 0,source.cid > 0,!source.bv.isEmpty else { return }
        if owner != source || now < last {
            self = .init()
            owner = source
            origin = now
        }
        if step == .restored || step == .paused {
            guard current?.terminal == false else { return }
        }
        last = now
        current = step
        if entries.count >= 32 { entries.removeFirst() }
        entries.append(String(format:"+%.2fs  ",now-origin) + step.rawValue)
    }
    func lines(for source:Owner?) -> [String] {
        guard let source,source == owner else { return [] }
        return entries
    }
}

// PlaybackCooldownManager. Local backoff for transient foreground load
// failures only. It has no access to service or quality cooldowns.
struct PlaybackCooldown {
    struct Hold:LocalizedError,Equatable,Sendable {
        let global:Bool
        let until:TimeInterval
        func remaining(_ now:TimeInterval) -> Int {
            guard now.isFinite,until.isFinite else { return 0 }
            return Int(ceil(min(120,max(0,until-now))))
        }
        var errorDescription:String? {
            global ? "多次加载失败，已在本机暂停新的视频请求" : "该视频连续加载失败，已在本机暂停请求"
        }
        func message(_ now:TimeInterval) -> String {
            let left = remaining(now)
            if left == 0 { return "本机等待已结束，可以重试播放" }
            return (errorDescription ?? "") + "，还需 \(left) 秒。请检查网络。"
        }
    }
    private struct Entry {
        let bv:String
        let count:Int
        let hold:Hold?
    }
    private var entries:[Entry] = []
    private var consecutive = 0
    private var global:Hold?
    private mutating func expire(_ now:TimeInterval) {
        if let global,global.remaining(now) == 0 {
            self.global = nil
            consecutive = 0
        }
    }
    mutating func pending(_ bv:String,now:TimeInterval) -> Hold? {
        guard now.isFinite,!bv.isEmpty else { return nil }
        expire(now)
        if let global { return global }
        guard let index = entries.firstIndex(where:{ $0.bv == bv }) else { return nil }
        let row = entries.remove(at:index)
        entries.append(row)
        guard let hold = row.hold,hold.remaining(now) > 0 else { return nil }
        return hold
    }
    mutating func failed(_ bv:String,now:TimeInterval) {
        guard now.isFinite,!bv.isEmpty else { return }
        expire(now)
        var count = 1
        if let index = entries.firstIndex(where:{ $0.bv == bv }) {
            count = min(3,entries.remove(at:index).count + 1)
        }
        if entries.count >= 50 { entries.removeFirst() }
        entries.append(Entry(bv:bv,count:count,hold:count == 3 ? Hold(global:false,until:now+60) : nil))
        consecutive = min(8,consecutive+1)
        if consecutive == 8,global == nil { global = Hold(global:true,until:now+120) }
    }
    mutating func success(_ bv:String) {
        consecutive = 0
        global = nil
        entries.removeAll { $0.bv == bv }
    }
    mutating func retry(_ bv:String,shown:Hold?) {
        // A stale overlay cannot clear a newer hold from another player.
        if let shown,shown.global {
            if shown == global { self = .init() }
        } else {
            entries.removeAll { $0.bv == bv && ($0.hold == nil || $0.hold == shown) }
        }
    }
}

// VideoLoadError + VideoRepository.classifyPlayUrlError. The API's -404
// describes a video. A 404 on an individual media file does not.
enum PlaybackLoadIssue:Equatable,Sendable {
    case removed,privateVideo,review,takenDown,region,vip,charging,restricted,unavailable
    case login,challenge,limited,parameters,timeout,network,missingCID,emptyStream
    case service(Int),api(Int),unknown

    static func response(_ code:Int,message:String = "",refused:Bool = false) -> Self {
        switch code {
        case -404:return .removed
        case -62002:return .privateVideo
        case -62004:return .review
        case -62012:return .takenDown
        case 87008:return .charging
        case -101,-102,-104,401:return .login
        case -351,-352,-412,412:return .challenge
        case -509,429:return .limited
        case -400,400:return .parameters
        case 451:return .restricted
        default:break
        }
        if refused || [-10403,-403,403].contains(code) {
            if message.contains("地区") || message.contains("区域") { return .region }
            if message.contains("会员") || message.lowercased().contains("vip") { return .vip }
            return code == -403 && !refused ? .unavailable : .restricted
        }
        switch code {
        case 408,504,-504:return .timeout
        case -500,-502,500...599:return .service(code)
        default:return .api(code)
        }
    }
    // Keep the platform's text, signed request URLs and underlying errors
    // out of player surfaces. A nil result preserves a local instruction.
    static func load(_ error:Error) -> Self? {
        if error is PlaybackCooldown.Hold { return nil }
        if let failure = error as? Failure {
            switch failure.playback {
            case .refusal:return response(failure.code,message:failure.message,refused:true)
            case .emptyStream:return .emptyStream
            case .missingCID:return .missingCID
            case nil:return failure.code == 0 ? nil : response(failure.code,message:failure.message)
            }
        }
        if error is AdaptiveVideoPolicy.MissingVoice { return nil }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            if ns.code == NSURLErrorTimedOut { return .timeout }
            if [NSURLErrorUserAuthenticationRequired,NSURLErrorUserCancelledAuthentication].contains(ns.code) {
                return .login
            }
            return .network
        }
        return .unknown
    }
    var retryable:Bool {
        switch self {
        case .network,.timeout,.missingCID,.emptyStream,.service,.unknown,.challenge,.limited,.login:return true
        default:return false
        }
    }
    var countsFailure:Bool {
        switch self {
        case .network,.timeout,.missingCID,.emptyStream,.service,.unknown:return true
        default:return false
        }
    }
    var message:String {
        switch self {
        case .removed:return "视频不存在或已删除"
        case .privateVideo:return "视频已设为私密"
        case .review:return "视频正在审核中"
        case .takenDown:return "视频已下架"
        case .region:return "该视频在当前地区不可用"
        case .vip:return "该视频需要大会员，请确认当前账号的权益"
        case .charging:return "该视频可能需要包月充电，请在官方页面查看"
        case .unavailable:return "视频暂不可用，请在官方页面查看"
        case .restricted:return "平台未授权播放，请在官方页面查看权限要求"
        case .login:return "请确认登录状态后重试"
        case .challenge:return "平台要求验证，请在官方页面完成验证后重试"
        case .limited:return "请求过于频繁，请稍后重试"
        case .parameters:return "播放请求参数无效，请重新打开视频"
        case .timeout:return "加载超时，请检查网络后重试"
        case .network:return "网络连接失败，请检查网络后重试"
        case .missingCID:return "未取得分集编号，请重新加载视频信息"
        case .emptyStream:return "平台未返回可用播放地址，请检查网络或稍后重试"
        case .service(let code):return "播放服务暂时不可用（\(code)），请稍后重试"
        case .api(let code):return "平台未完成播放请求（\(code)）"
        case .unknown:return "视频加载失败，请稍后重试"
        }
    }
}

// VideoDetailQualitySwitchFailureDialog. The preference is global, but an
// individual notice belongs only to the replacement AVPlayer pair. Keep
// addresses, response text, NSError descriptions and IDs out of the report.
struct QualitySwitchFailure:Equatable,Identifiable {
    static let enabledKey = "qualitySwitchFailureDialogEnabled"
    static let onceKey = "qualitySwitchFailureDialogOnceEnabled"
    static let shownKey = "qualitySwitchFailureDialogShown"
    static func allowed(_ defaults:UserDefaults = .standard) -> Bool {
        let enabled = defaults.object(forKey:enabledKey) as? Bool ?? true
        return enabled && !(defaults.bool(forKey:onceKey) && defaults.bool(forKey:shownKey))
    }
    static func setOnce(_ enabled:Bool,in defaults:UserDefaults = .standard) {
        defaults.set(enabled,forKey:onceKey)
        if !enabled { defaults.removeObject(forKey:shownKey) }
    }
    func acknowledge(current:UUID?,in defaults:UserDefaults = .standard) {
        guard current == id,Self.allowed(defaults),defaults.bool(forKey:Self.onceKey) else { return }
        defaults.set(true,forKey:Self.shownKey)
    }
    enum Reason:Equatable {
        case timeout,network,decoder,incomplete
        case initialLogin,initialVIP,initialGuestVIP,initialCodec,initialListed,initialMissing,initialSaver,initialSaverFallback
        var initial:Bool {
            switch self {
            case .timeout,.network,.decoder,.incomplete:return false
            default:return true
            }
        }
        static func resolve(status:Int,error:NSError?,decoder:Bool,network:Bool) -> Self {
            if status == 408 || status == 504 { return .timeout }
            var cause = error
            for _ in 0..<SourceRecovery.causeLimit {
                guard let item = cause else { break }
                if item.domain == NSURLErrorDomain,item.code == NSURLErrorTimedOut { return .timeout }
                cause = item.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            if decoder { return .decoder }
            return network ? .network : .incomplete
        }
        var explanation:String {
            switch self {
            case .timeout:return "请求超时，网络或 CDN 可能暂时不稳定。"
            case .network:return "未能加载新轨道，请检查网络后重试。"
            case .decoder:return "播放器未能解码新轨道，可以尝试其他编码。"
            case .incomplete:return "已找到目标轨道，但播放器未能完成切换。"
            case .initialSaverFallback:return "本次没有 480P 或更低画质，已选择最低可用档位，流量可能增加。"
            case .initialSaver:return "已按省流量模式请求 480P。可以在播放器内手动切换可用画质。"
            case .initialLogin:return "平台标记此画质需要登录，当前未登录。"
            case .initialVIP:return "平台标记此画质需要大会员，当前账号未显示有效大会员权益。"
            case .initialGuestVIP:return "平台标记此画质需要大会员，请先登录后再选择。"
            case .initialCodec:return "已收到目标画质的轨道，当前播放器没有可用的兼容编码。"
            case .initialListed:return "画质列表中有此档位，但本次没有取得对应的可用轨道。"
            case .initialMissing:return "本次取流未提供所选画质的可用轨道。"
            }
        }
    }
    let id:UUID
    let pair:UUID
    let requested,previous:Int
    let targetCodec,previousCodec:VideoCodec?
    let reason:Reason

    private func label(_ code:Int,_ codec:VideoCodec?) -> String {
        let quality = code > 0 ? Pai.quality[code] ?? String(code) : "自动"
        return codec.map { quality + " · " + $0.title } ?? quality
    }
    // resolveInitialQualityUnavailableReason. iOS has concrete 8K and
    // HDR Vivid preferences. The high discovery qn is not a user choice.
    static func initial(pair:UUID,target:Int,actual:Streams.Track,streams:Streams,codecs:VideoCodecSession,
                        loggedIn:Bool,vip:Bool?,awaitingTiers:Bool,dataSaverLimited:Bool = false) -> Self? {
        guard !awaitingTiers,streams.isDash,actual.id > 0,streams.variants.contains(actual) else { return nil }
        if dataSaverLimited,(target == 0 || target > 32) {
            return Self(id:UUID(),pair:pair,requested:target,previous:actual.id,targetCodec:nil,
                        previousCodec:VideoCodec.family(actual.codec),reason:actual.id > 32 ? .initialSaverFallback : .initialSaver)
        }
        guard target >= 80,actual.id < target,Pai.quality[target] != nil || streams.advertised.contains(target),
              codecs.exact(streams,target) == nil else { return nil }
        let reason:Reason
        if streams.receivedQualities.contains(target) {
            reason = .initialCodec
        } else if streams.vipQualities.contains(target),!loggedIn {
            reason = .initialGuestVIP
        } else if streams.vipQualities.contains(target),vip == false {
            reason = .initialVIP
        } else if streams.loginQualities.contains(target),!loggedIn {
            reason = .initialLogin
        } else {
            reason = streams.advertised.contains(target) ? .initialListed : .initialMissing
        }
        return Self(id:UUID(),pair:pair,requested:target,previous:actual.id,targetCodec:nil,
                    previousCodec:VideoCodec.family(actual.codec),reason:reason)
    }
    var title:String {
        if reason == .initialSaverFallback { return "省流量模式未取得低画质" }
        if reason == .initialSaver { return "省流量模式已限制起始画质" }
        let target = label(requested,targetCodec)
        return reason.initial ? "未能使用 " + target : "切换到 " + target + " 失败"
    }
    private var selected:String {
        (reason.initial ? "本次使用 " : "已重新选择 ") + label(previous,previousCodec) + "。"
    }
    var message:String { reason.explanation + selected }
    // The export may describe public format requirements, never whether
    // this device has an account or a particular subscription.
    var diagnosticMessage:String {
        switch reason {
        case .initialLogin:return "目标画质标记为需登录，未取得可用轨道。" + selected
        case .initialVIP,.initialGuestVIP:return "目标画质标记为需大会员，未取得可用轨道。" + selected
        default:return message
        }
    }
    var report:String { title + "\n" + diagnosticMessage }
}

struct PlaybackIssuePolicy {
    static let key = "playerDiagnosticLoggingEnabled"
    #if DEBUG
    static let defaultEnabled = false
    #else
    static let defaultEnabled = true
    #endif
    enum Action:String { case play = "播放",pause = "暂停" }
    enum Signal:Equatable {
        case stutter,black,noResponse(Action)
        var title:String {
            switch self {
            case .stutter: return "播放已缓冲 10 秒"
            case .black: return "播放器已就绪，但未显示首帧"
            case .noResponse(let action): return action.rawValue + "操作未及时响应"
            }
        }
        var kind:Int {
            switch self { case .stutter:return 1; case .black:return 2; case .noResponse:return 3 }
        }
    }
    struct Sample {
        let ready,running,waiting,wants,frame:Bool
        let position:Int
        func reached(_ action:Action) -> Bool {
            switch action {
            case .play: return running || (wants && waiting)
            case .pause: return !wants && !running
            }
        }
        func responded(_ action:Action,from before:Self) -> Bool {
            switch action {
            case .play: return running || waiting || wants || ready != before.ready
            case .pause: return !running || !wants || position != before.position
            }
        }
        var label:String {
            if waiting { return "缓冲" }
            if !ready { return "准备中" }
            if !wants && !running { return "暂停" }
            if !frame { return "等待首帧" }
            return running ? "播放中" : "等待播放"
        }
    }
    private var started:Double?
    private var lastTime:Double?
    private var lastState = ""
    private var waitingSince:Double?
    private var blankSince:Double?
    private var pending:(Action,Double,Sample)?
    private var dismissed = Set<Int>()
    private(set) var signal:Signal?
    private(set) var events:[String] = []
    mutating func cancelMonitoring() {
        lastTime = nil
        waitingSince = nil
        blankSince = nil
        pending = nil
        lastState = ""
        signal = nil
    }
    mutating func dismiss() {
        if let signal { dismissed.insert(signal.kind) }
        signal = nil
    }
    private mutating func append(_ value:String,now:Double) {
        if started == nil { started = now }
        let entry = String(format:"+%.2fs  ",max(0,now-(started ?? now))) + value
        if events.count >= 40 { events.removeFirst() }
        events.append(entry)
    }
    mutating func recordFailure(_ failure:QualitySwitchFailure,now:Double) {
        guard now.isFinite else { return }
        append(failure.title + "  " + failure.diagnosticMessage,now:now)
    }
    mutating func record(_ action:Action,sample:Sample,now:Double) {
        pending = nil
        if case .some(.noResponse(_)) = signal { signal = nil }
        guard now.isFinite,!sample.reached(action) else { return }
        pending = (action,now,sample)
        append("请求" + action.rawValue,now:now)
    }
    mutating func sample(_ value:Sample,now:Double) {
        guard now.isFinite else { cancelMonitoring(); return }
        if let lastTime,now < lastTime || now-lastTime > 1.5 { cancelMonitoring() }
        lastTime = now
        if lastState != value.label {
            lastState = value.label
            append(lastState,now:now)
        }
        if let (action,_,before) = pending,value.responded(action,from:before) {
            pending = nil
            append("已响应" + action.rawValue,now:now)
        }
        if value.wants && value.waiting { waitingSince = waitingSince ?? now }
        else { waitingSince = nil }
        if value.wants && value.ready && !value.waiting && !value.frame { blankSince = blankSince ?? now }
        else { blankSince = nil }
        var found:Signal?
        if let (action,when,_) = pending,now-when >= 2 { found = .noResponse(action) }
        else if let since = waitingSince,now-since >= 10 { found = .stutter }
        else if let since = blankSince,now-since >= 5 { found = .black }
        if let found,dismissed.contains(found.kind) { signal = nil; return }
        if found != signal,let found { append(found.title,now:now) }
        signal = found
    }
}
