// GPL-3.0 · PlayerKeyboardPolicy, FullscreenKeyboardPolicy and CustomShortcutPolicy.
import Foundation

// PlayerKeyboardPolicy.resolvePlayerKeyboardFocusSettleStep. One budget
// per presentation. Losing focus during the hold resets only the hold.
struct PlayerKeyboardFocus:Sendable {
    static let holdMS = 350
    static let budgetMS = 1500
    static let retryMS = 80
    static let maxAttempts = 12
    enum Step:Equatable,Sendable {
        case request,wait,settled
    }
    private let started:Int
    private var heldSince:Int?
    private var previous:Int
    private(set) var attempts = 0
    private(set) var delayMS = 0
    private(set) var finished = false
    init(nowMS:Int) {
        started = nowMS
        previous = nowMS
    }
    mutating func step(hasFocus:Bool,nowMS:Int) -> Step {
        guard !finished,started >= 0,nowMS >= previous,nowMS-started < Self.budgetMS,
              attempts < Self.maxAttempts else { return settle() }
        previous = nowMS
        let remaining = Self.budgetMS-(nowMS-started)
        if hasFocus {
            let since = heldSince ?? nowMS
            heldSince = since
            let hold = Self.holdMS-(nowMS-since)
            guard hold > 0 else { return settle() }
            delayMS = min(remaining,hold)
            return .wait
        }
        heldSince = nil
        attempts += 1
        delayMS = min(remaining,Self.retryMS)
        return .request
    }
    private mutating func settle() -> Step {
        finished = true
        delayMS = 0
        return .settled
    }
}

enum PlayerShortcut:String,CaseIterable,Identifiable,Sendable {
    case play, theater, fullscreen, mute, danmaku, like, coin, favorite, triple, screenshot, lock, previous, next
    var id:String { rawValue }
    var label:String {
        switch self {
        case .play: return "播放或暂停"
        case .theater: return "影院模式"
        case .fullscreen: return "切换全屏"
        case .mute: return "静音或取消静音"
        case .danmaku: return "切换弹幕"
        case .like: return "点赞或取消点赞"
        case .coin: return "投币面板"
        case .favorite: return "收藏夹"
        case .triple: return "一键三连面板"
        case .screenshot: return "截取当前画面"
        case .lock: return "锁定或解锁全屏"
        case .previous: return "上一分 P"
        case .next: return "下一分 P"
        }
    }
    var defaultKey:String {
        switch self {
        case .play: return "space"
        case .theater: return "t"
        case .fullscreen: return "f"
        case .mute: return "m"
        case .danmaku: return "d"
        case .like: return "q"
        case .coin: return "w"
        case .favorite: return "e"
        case .triple: return "r"
        case .screenshot: return "s"
        case .lock: return "l"
        case .previous: return "["
        case .next: return "]"
        }
    }
}

struct PlayerKey:Hashable,Codable,Sendable {
    let name:String
    let shift:Bool
    init(_ name:String,shift:Bool = false) { self.name = name; self.shift = shift }
    static let choices = ["space","enter","left","right","up","down"] +
        "abcdefghijklmnopqrstuvwxyz0123456789[]".map { String($0) }
    var title:String {
        let printable = ["space":"空格","enter":"回车","left":"←","right":"→","up":"↑","down":"↓","esc":"Esc"]
        return (shift ? "⇧ " : "") + (printable[name] ?? name.uppercased())
    }
}

enum PlayerKeyAction:Equatable,Sendable {
    case slot(PlayerShortcut), step(Int), digit(Int), rate(Int), volume(Int), exit
    var title:String {
        switch self {
        case .slot(let slot): return slot.label
        case .step(let delta): return (delta < 0 ? "快退" : "快进") + "\(abs(delta)) 秒"
        case .digit(let value): return "跳至 \(value * 10)%"
        case .rate(let n): return "\(n) 倍速"
        case .volume(let n): return n > 0 ? "增大音量" : "减小音量"
        case .exit: return "退出全屏"
        }
    }
    func destination(clock:Double,duration:Double) -> Double? {
        guard duration.isFinite,duration > 0,clock.isFinite else { return nil }
        switch self {
        case .step(let offset): return min(duration,max(0,max(0,clock)+Double(offset)))
        case .digit(let n) where (0...9).contains(n): return duration*(Double(n)/10)
        default: return nil
        }
    }
}

struct PlayerKeyMap:Equatable,Sendable {
    static let preference = "playerKeyboardOverrides"
    private var overrides:[PlayerShortcut:PlayerKey] = [:]
    init() {}
    init?(_ raw:String) {
        if raw.isEmpty { return }
        guard raw.utf8.count <= 4096,
              let entries = try? JSONDecoder().decode([String:PlayerKey].self,from:Data(raw.utf8)) else { return nil }
        for (id,key) in entries {
            guard let slot = PlayerShortcut(rawValue:id),PlayerKey.choices.contains(key.name) else { return nil }
            if key != PlayerKey(slot.defaultKey) { overrides[slot] = key }
        }
        let slots = PlayerShortcut.allCases
        guard Set(slots.map({ self[$0] })).count == slots.count else { return nil }
    }
    var encoded:String {
        guard !overrides.isEmpty else { return "" }
        let pairs = Dictionary(uniqueKeysWithValues:overrides.map { ($0.key.rawValue,$0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(pairs) else { return "" }
        return String(decoding:data,as:UTF8.self)
    }
    subscript(slot:PlayerShortcut) -> PlayerKey { overrides[slot] ?? PlayerKey(slot.defaultKey) }
    func conflict(_ key:PlayerKey,for slot:PlayerShortcut) -> PlayerShortcut? {
        PlayerShortcut.allCases.first { $0 != slot && self[$0] == key }
    }
    private mutating func assign(_ key:PlayerKey,to slot:PlayerShortcut) {
        overrides[slot] = key == PlayerKey(slot.defaultKey) ? nil : key
    }
    mutating func bind(_ key:PlayerKey,to slot:PlayerShortcut) {
        guard PlayerKey.choices.contains(key.name) else { return }
        let old = self[slot]
        if let other = conflict(key,for:slot) {
            let standard = PlayerKey(other.defaultKey)
            let occupied = conflict(standard,for:other)
            if overrides[other] != nil,occupied == nil || occupied == slot {
                assign(standard,to:other)
            } else {
                // Preserve access when a third action owns the original key.
                assign(old,to:other)
            }
        }
        assign(key,to:slot)
    }
    // SwiftUI owns the bindings only in the active playback window.
    // Never claim Command, Control or Option shortcuts.
    func bindings(enabled:Bool,locked:Bool,expanded:Bool,custom:Bool,exit:Bool) -> [PlayerKey:PlayerKeyAction] {
        if locked { return expanded && custom && enabled ? [self[.lock]:.slot(.lock)] : [:] }
        var actions:[PlayerKey:PlayerKeyAction] = [:]
        if enabled {
            actions[PlayerKey("left")] = .step(-5)
            actions[PlayerKey("right")] = .step(5)
            actions[PlayerKey("left",shift:true)] = .step(-10)
            actions[PlayerKey("right",shift:true)] = .step(10)
            actions[PlayerKey("j")] = .step(-10)
            actions[PlayerKey("up")] = .volume(1)
            actions[PlayerKey("down")] = .volume(-1)
            for i in 0...9 { actions[PlayerKey(String(i))] = .digit(i) }
            for i in 1...2 { actions[PlayerKey(String(i),shift:true)] = .rate(i) }
            if overrides[.play] == nil { actions[PlayerKey("k")] = .slot(.play) }
            if custom,overrides[.fullscreen] == nil { actions[PlayerKey("enter")] = .slot(.fullscreen) }
            for slot in PlayerShortcut.allCases {
                if slot == .lock && !expanded { continue }
                if slot == .theater && expanded { continue }
                if !custom && (slot == .fullscreen || slot == .lock) { continue }
                actions[self[slot]] = .slot(slot)
            }
        }
        if exit && expanded { actions[PlayerKey("esc")] = .exit }
        return actions
    }
}
