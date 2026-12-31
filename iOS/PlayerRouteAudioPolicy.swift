// GPL-3.0 · BluetoothAudioExperiencePolicy, PlaybackLoadPreferences and PiliPlayerMenuStore
import Foundation
import CryptoKit

struct PlayerRouteAudioPolicy:Equatable,Sendable {
    static let key = "pili_bt_headphone_hires_policy"
    enum Output:String,Sendable { case bluetooth,wired,usb,speaker,call,unknown,other }
    let output:Output
    let profile:String?
    // AirPlay, HDMI and other receivers have no stored sound profile. A
    // process-local identity still prevents a call from moving output to a
    // different receiver. Never include device information in diagnostics.
    private let receiver:Int?
    init(_ output:Output,uid:String = "") {
        self.output = output
        receiver = output == .other && !uid.trimmed.isEmpty ? uid.hashValue : nil
        switch output {
        case .speaker: profile = "speaker"
        case .bluetooth,.wired,.usb:
            let prefix = output.rawValue
            guard !uid.trimmed.isEmpty else { profile = prefix + "_generic"; return }
            // Use the 12-byte, one-way route discriminator used by BiliPai.
            // No product names or port identifiers in settings or diagnostics.
            let bytes = SHA256.hash(data:Data(uid.utf8)).prefix(12)
            profile = prefix + "_" + bytes.map { String(format:"%02x",$0) }.joined()
        case .unknown,.call,.other: profile = nil
        }
    }
    var effectKey:String? { profile.map { "piliDevicePreset." + $0 } }
    var syncKey:String? { profile.map { "piliDeviceOffset." + $0 } }
    var headphone:Bool { output == .bluetooth || output == .wired || output == .usb }

    // BluetoothAudioExperiencePolicy: a hands-free profile switch is not
    // a noisy disconnect. Actual removal to local output must still pause.
    static func callTransition(from previous:BluetoothPlaybackResume.Route,
                               to current:BluetoothPlaybackResume.Route) -> Bool {
        (previous == .media && current == .call) || (previous == .call && current == .media)
    }
    enum Return:Equatable { case wait, cancel, resume, fade }
    func afterCall(on current:Self) -> Return {
        // Zero or multiple outputs are not confirmation of a safe route,
        // even if the interruption also began during a route transition.
        if current.output == .call || current.output == .unknown { return .wait }
        // A generic profile is useful for settings, but is not proof that
        // the same physical device returned. HFP may precede installation.
        if current.headphone && current.profile?.hasSuffix("_generic") == true { return .cancel }
        if output == .call && current.output == .bluetooth { return .fade }
        guard self == current else { return .cancel }
        if output == .other && receiver == nil { return .cancel }
        return current.output == .bluetooth ? .fade : .resume
    }

    func request(_ base:Int,enabled:Bool) -> Int {
        guard enabled else { return base }
        if headphone && base == Pai.autoAudio { return 30251 }
        if output == .speaker && [30251,30250,30255].contains(base) { return Pai.autoAudio }
        return base
    }
    // The device policy never requests an unavailable sound, converts a
    // missing Hi-Res option to Dolby or replaces the only playable track.
    func choose(_ base:Int,enabled:Bool,available:Set<Int>,ordinary:Bool) -> Int {
        let next = request(base,enabled:enabled)
        guard next != base else { return base }
        if next == Pai.autoAudio { return ordinary ? next : base }
        return available.contains(next) ? next : base
    }

    struct Session {
        private(set) var route = PlayerRouteAudioPolicy(.unknown)
        // AVAudioSession can publish HFP or an empty route before the
        // interruption. Never infer speaker consent from a missing route.
        private var lastPrivateRoute:PlayerRouteAudioPolicy?
        var interruptionOrigin:PlayerRouteAudioPolicy { lastPrivateRoute ?? route }
        func beforeChange(_ prior:PlayerRouteAudioPolicy?) -> PlayerRouteAudioPolicy {
            guard let prior,prior.output != .unknown,prior.output != .call else { return interruptionOrigin }
            return prior
        }
        // A delayed DASH result must belong to the same uninterrupted
        // output, even after a move from A to B and back to A. Repeated
        // AVAudioSession notifications for A alone do not retire it.
        struct Choice:Equatable,Sendable {
            let id:UUID
            fileprivate let visit:UUID
            fileprivate let route:PlayerRouteAudioPolicy
        }
        private(set) var visit = UUID()
        // Volume protection and gain previews have their own revision. An
        // already selected track still belongs to this uninterrupted output.
        // With no reliable device identity keep the stricter revision check.
        func trackOutput(revision:UUID) -> UUID {
            switch route.output {
            case .speaker:return visit
            case .wired,.usb,.bluetooth:
                guard let profile = route.profile,!profile.hasSuffix("_generic") else { return revision }
                return visit
            case .unknown,.call,.other:return revision
            }
        }
        func acceptsTrack(_ output:UUID,revision:UUID,observed:PlayerRouteAudioPolicy) -> Bool {
            trackOutput(revision:revision) == output && route == observed && route.output != .call
        }
        func choice(_ id:UUID) -> Choice { .init(id:id,visit:visit,route:route) }
        mutating func interrupted() { visit = UUID() }
        mutating func confirm(_ choice:Choice,id:UUID,value:Int,observed:PlayerRouteAudioPolicy,
                              local:Bool,now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            guard choice.id == id else { return false }
            guard local,choice.visit == visit,choice.route == route,observed == route,
                  route.output != .unknown,route.output != .call else {
                // A replacement may already be installed. Reconcile the
                // last accepted request even for an earlier manual override.
                stableAfter = max(stableAfter,now + 0.15)
                pending = preferred != nil
                return false
            }
            chose(value,at:route)
            return true
        }
        private(set) var preferred:Int?
        private(set) var manual:PlayerRouteAudioPolicy?
        private(set) var pending = false
        private var stableAfter:TimeInterval = 0
        func canApply(now:TimeInterval) -> Bool {
            pending && route.output != .unknown && route.output != .call &&
                now.isFinite && now >= stableAfter
        }
        // A newly issued manifest can gain or lose a representation. Keep a
        // deliberate selection on this device, including Auto. Otherwise run
        // the current route policy again against only the new response.
        func replacement(_ current:Int,enabled:Bool,available:Set<Int>,ordinary:Bool) -> Int {
            guard manual != route,let preferred,route.output != .call,route.output != .unknown else {
                return current
            }
            return route.choose(preferred,enabled:enabled,available:available,ordinary:ordinary)
        }
        mutating func start(_ value:Int) {
            visit = UUID()
            preferred = value
            manual = nil
            pending = false
        }
        mutating func chose(_ value:Int,at output:PlayerRouteAudioPolicy) {
            preferred = value
            manual = output.output == .unknown || route == output ? route : nil
            pending = manual == nil
        }
        mutating func moved(to output:PlayerRouteAudioPolicy,now:TimeInterval = ProcessInfo.processInfo.systemUptime) {
            guard output != route else { return }
            visit = UUID()
            route = output
            // The output can disappear or enter HFP while the media device
            // is unchanged. Retain its manual selection until it is identified.
            guard output.output != .unknown,output.output != .call else { pending = false; return }
            lastPrivateRoute = output.headphone || output.output == .other ? output : nil
            if manual?.output == .unknown || manual?.output == .call { manual = output }
            else if manual != output { manual = nil }
            settingsChanged(now:now)
        }
        mutating func settingsChanged(now:TimeInterval = ProcessInfo.processInfo.systemUptime) {
            stableAfter = now + 0.15
            pending = preferred != nil && manual != route
        }
        mutating func handled() { pending = false }
    }
}
