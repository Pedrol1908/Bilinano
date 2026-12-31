// GPL-3.0 · BiliPai 711 GamepadAxisNormalizer.kt, GamepadControlSettingsScreen.kt.
import Foundation

struct PlayerPadConfig:Equatable,Sendable {
    static let key = "playerPadConfig"
    static let rates:[Double] = [1.5,2,2.5,3]
    enum Profile:String,CaseIterable,Hashable,Sendable {
        case auto,xbox,playStation,nintendo,generic
        var title:String {
            switch self {
            case .auto:return "自动识别"
            case .xbox:return "Xbox"
            case .playStation:return "PlayStation"
            case .nintendo:return "Nintendo Switch"
            case .generic:return "通用手柄"
            }
        }
        static func detect(_ controller:String) -> Self {
            let name = controller.lowercased()
            if ["dualsense","dualshock","playstation","ps5","ps4","ps3","sony"].contains(where:{ name.contains($0) }) {
                return .playStation
            }
            if ["nintendo","joy-con","joycon","switch","pro controller"].contains(where:{ name.contains($0) }) {
                return .nintendo
            }
            if ["xbox","x-box","xinput","microsoft","elite wireless"].contains(where:{ name.contains($0) }) {
                return .xbox
            }
            return .generic
        }
        var triggers:(left:String,right:String) {
            switch self {
            case .playStation:return ("L2","R2")
            case .nintendo:return ("ZL","ZR")
            default:return ("LT","RT")
            }
        }
    }
    // GameController's face buttons represent physical south/east/west/north.
    enum Button:String,CaseIterable,Hashable,Sendable {
        case a,b,x,y,leftShoulder,rightShoulder,leftStick,rightStick,menu,options
        func label(_ profile:Profile) -> String {
            let ps = profile == .playStation,nintendo = profile == .nintendo
            switch self {
            case .a:return ps ? "✕" : nintendo ? "B" : "A"
            case .b:return ps ? "○" : nintendo ? "A" : "B"
            case .x:return ps ? "□" : nintendo ? "Y" : "X"
            case .y:return ps ? "△" : nintendo ? "X" : "Y"
            case .leftShoulder:return ps ? "L1" : nintendo ? "L" : "LB"
            case .rightShoulder:return ps ? "R1" : nintendo ? "R" : "RB"
            case .leftStick:return "L3"
            case .rightStick:return "R3"
            case .menu:return ps ? "Options" : nintendo ? "+" : "Menu"
            case .options:return ps ? "Create" : nintendo ? "−" : "View"
            }
        }
        var position:String {
            switch self {
            case .a:return "下方"
            case .b:return "右侧"
            case .x:return "左侧"
            case .y:return "上方"
            case .leftShoulder:return "左肩键"
            case .rightShoulder:return "右肩键"
            case .leftStick:return "左摇杆按键"
            case .rightStick:return "右摇杆按键"
            case .menu:return "菜单"
            case .options:return "选项"
            }
        }
    }
    enum Slot:String,CaseIterable,Hashable,Sendable,Identifiable {
        case confirm,back,play,danmaku,fullscreen,backward,forward,mute,like,lock,hud
        var id:String { rawValue }
        var required:Bool { self == .confirm || self == .back }
        var title:String {
            switch self {
            case .confirm:return "确认"
            case .back:return "返回"
            case .play:return "播放 / 暂停"
            case .danmaku:return "弹幕开关"
            case .fullscreen:return "全屏切换"
            case .backward:return "快退"
            case .forward:return "快进"
            case .mute:return "静音开关"
            case .like:return "点赞"
            case .lock:return "全屏锁定 / 解锁"
            case .hud:return "显示 / 隐藏按键提示"
            }
        }
    }

    var profile:Profile = .auto
    var swap = false
    var autoSwitch = true
    var showLegend = false
    private var percentage = 15
    var deadzone:Double {
        get { Double(percentage)/100 }
        set {
            guard newValue.isFinite,(0.08...0.35).contains(newValue) else { return }
            percentage = Int((newValue*100).rounded())
        }
    }
    var boost:Double = 2 {
        didSet { if !Self.rates.contains(boost) { boost = oldValue } }
    }
    // Optional slots store their full effective mapping, so removing one
    // means explicitly unbound. Confirm and Back are either both physical
    // overrides or both absent, in which case they follow the current pad.
    private static let defaults:[Slot:Button] = [
        .play:.menu,.danmaku:.x,.fullscreen:.y,.backward:.leftShoulder,.forward:.rightShoulder,.hud:.rightStick
    ]
    private var assigned = PlayerPadConfig.defaults
    var fixedPair:Bool { assigned[.confirm] != nil }
    var customized:Bool { assigned != Self.defaults }
    init() {}
    private struct Storage:Codable {
        let version,percentage:Int
        let boost:Double
        let profile:String
        let swap,autoSwitch,showLegend:Bool
        let slots:[String:String]
    }
    init?(_ raw:String) {
        if raw.isEmpty { return }
        guard raw.utf8.count <= 2048,
              let data = try? JSONDecoder().decode(Storage.self,from:Data(raw.utf8)),
              data.version == 1,(8...35).contains(data.percentage),Self.rates.contains(data.boost),
              let profile = Profile(rawValue:data.profile),data.slots.count == Slot.allCases.count else { return nil }
        self.profile = profile
        percentage = data.percentage
        boost = data.boost
        swap = data.swap
        autoSwitch = data.autoSwitch
        showLegend = data.showLegend
        assigned.removeAll()
        for slot in Slot.allCases {
            guard let name = data.slots[slot.rawValue] else { return nil }
            if name == (slot.required ? "default" : "none") { continue }
            guard let button = Button(rawValue:name) else { return nil }
            assigned[slot] = button
        }
        guard fixedPair == (assigned[.back] != nil),unique(controller:""),
              fixedPair || (!assigned.values.contains(.a) && !assigned.values.contains(.b)),
              encoded == raw else { return nil }
    }
    var encoded:String {
        guard self != Self() else { return "" }
        var slots:[String:String] = [:]
        for slot in Slot.allCases {
            slots[slot.rawValue] = assigned[slot]?.rawValue ?? (slot.required ? "default" : "none")
        }
        let data = Storage(version:1,percentage:percentage,boost:boost,profile:profile.rawValue,
                           swap:swap,autoSwitch:autoSwitch,showLegend:showLegend,slots:slots)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let bytes = try? encoder.encode(data) else { return "" }
        return String(decoding:bytes,as:UTF8.self)
    }
    func effective(_ controller:String) -> Profile { profile == .auto ? .detect(controller) : profile }
    func standard(_ slot:Slot,controller:String) -> Button? {
        let reversed = swap || (autoSwitch && effective(controller) == .nintendo)
        switch slot {
        case .confirm:return reversed ? .b : .a
        case .back:return reversed ? .a : .b
        default:return Self.defaults[slot]
        }
    }
    func button(_ slot:Slot,controller:String) -> Button? {
        if slot.required,!fixedPair { return standard(slot,controller:controller) }
        return assigned[slot]
    }
    func conflict(_ key:Button?,for slot:Slot,controller:String) -> Slot? {
        guard let key else { return nil }
        return Slot.allCases.first { $0 != slot && button($0,controller:controller) == key }
    }
    private func unique(controller:String) -> Bool {
        let keys = Slot.allCases.compactMap { button($0,controller:controller) }
        return Set(keys).count == keys.count
    }
    @discardableResult mutating func bind(_ key:Button?,to slot:Slot,controller:String) -> Bool {
        guard key != nil || !slot.required else { return false }
        let previous = button(slot,controller:controller)
        let other = conflict(key,for:slot,controller:controller)
        guard previous != nil || other?.required != true else { return false }
        var next = self
        if slot.required || other?.required == true {
            next.assigned[.confirm] = button(.confirm,controller:controller)
            next.assigned[.back] = button(.back,controller:controller)
        }
        if let other { next.assigned[other] = previous }
        next.assigned[slot] = key
        if slot.required || other?.required == true,
           next.assigned[.confirm] == standard(.confirm,controller:controller),
           next.assigned[.back] == standard(.back,controller:controller) {
            next.assigned[.confirm] = nil
            next.assigned[.back] = nil
        }
        guard next.unique(controller:controller) else { return false }
        self = next
        return true
    }
    mutating func resetButtons() { assigned = Self.defaults }
    func legend(controller:String) -> String {
        let profile = effective(controller)
        let names:[(Slot,String)] = [(.confirm,"确认"),(.back,"返回"),(.play,"播停"),(.danmaku,"弹幕"),
                                     (.fullscreen,"全屏"),(.backward,"快退"),(.forward,"快进")]
        var text = names.compactMap { slot,title in
            button(slot,controller:controller).map { $0.label(profile) + " " + title }
        }
        text.append(profile.triggers.right + " " + String(format:"%g×",boost))
        return text.joined(separator:" · ")
    }

    // Wait for a neutral observation on entering the editor. A chord or a
    // reserved D-pad/trigger cancels this stroke until all inputs are up.
    struct Recorder:Sendable {
        private(set) var armed = false
        mutating func read(_ held:Set<Button>,reserved:Bool) -> Button? {
            if !reserved,held.isEmpty { armed = true; return nil }
            defer { armed = false }
            guard armed,!reserved,held.count == 1 else { return nil }
            return held.first
        }
    }
}
