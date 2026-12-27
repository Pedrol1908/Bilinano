// GPL-3.0 · PlaybackUserActionTracker, PlayerOverlayModels and SettingsModels.
import Foundation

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
    var title:String { "切换到 " + label(requested,targetCodec) + " 失败" }
    var message:String {
        reason.explanation + "已重新选择 " + label(previous,previousCodec) + "。"
    }
    var report:String { title + "\n" + message }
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
        append(failure.title + "  " + failure.message,now:now)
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
