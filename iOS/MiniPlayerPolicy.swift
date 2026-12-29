// GPL-3.0 · MiniPlayerManager, MiniPlayerOverlayLayout/Position/ChromePolicy.
import Foundation

// MiniPlayerManager keeps a single active output across activities. A SwiftUI
// WindowGroup can have several foreground scenes using the same Library.
// Keep one presentation owner through mini -> detail and temporary inactivity.
struct MiniWindowRouting {
    private struct Window {
        let scene:String
        var foreground:Bool
    }
    private var windows:[UUID:Window] = [:]
    private var order:[UUID] = []
    private var session:UUID?
    private var preferred:String?
    private(set) var owner:UUID?
    var front:UUID? { order.last(where:{ windows[$0]?.foreground == true }) ?? order.last }
    func owns(_ id:UUID,session:UUID) -> Bool { owner == id && self.session == session }
    func scene(_ id:UUID?) -> String? { id.flatMap { windows[$0]?.scene } }
    func belongs(_ id:UUID,scene:String) -> Bool { windows[id]?.scene == scene }
    private mutating func choose() {
        guard session != nil,owner == nil else { return }
        if let preferred {
            owner = order.last(where:{ windows[$0]?.scene == preferred })
        } else {
            owner = front
        }
    }
    mutating func route(_ session:UUID,scene:String?) {
        if self.session != session {
            self.session = session
            preferred = scene
            owner = nil
        }
        choose()
    }
    mutating func attach(_ id:UUID,scene:String,foreground:Bool,key:Bool) {
        guard !scene.isEmpty else { return }
        // A new host can mount before the old host's detach callback.
        if let old = order.first(where:{ $0 != id && windows[$0]?.scene == scene }) {
            if owner == old { owner = id }
            windows[old] = nil
            order.removeAll { $0 == old }
        }
        if let previous = windows[id],previous.scene != scene,owner == id {
            owner = nil
            preferred = nil
        }
        windows[id] = Window(scene:scene,foreground:foreground)
        order.removeAll { $0 == id }
        if key { order.append(id) } else { order.insert(id,at:0) }
        choose()
    }
    mutating func activate(_ id:UUID,foreground:Bool) {
        guard windows[id] != nil else { return }
        windows[id]?.foreground = foreground
        if foreground {
            order.removeAll { $0 == id }
            order.append(id)
        }
        choose()
    }
    mutating func disconnect(_ scene:String) {
        if preferred == scene { preferred = nil }
        let retired = order.filter { windows[$0]?.scene == scene }
        for id in retired {
            if owner == id { owner = nil }
            windows[id] = nil
        }
        order.removeAll { retired.contains($0) }
        choose()
    }
}

// An explicit PiP launch belongs to one host and one pair of AVPlayerItems.
// AVKit may prepare a new layer while a seek or the first frame is pending.
struct PictureLaunch:Equatable,Sendable {
    let session,pair:UUID
    enum Step:Equatable { case wait,start,discard }

    // Startup is deliberately shorter lived than a PiP window. After
    // didStart, seeking or advancing the queue must not close the window.
    struct Startup:Equatable,Sendable {
        let launch:PictureLaunch
        let seek:UInt
        let output,selection:UUID
        enum Stage:Equatable,Sendable {
            case position,tracks,frame,system,submitted
            var label:String {
                switch self {
                case .position:return "正在定位播放位置"
                case .tracks:return "正在等待音视频同步"
                case .frame:return "正在等待画面"
                case .system,.submitted:return "正在开启画中画"
                }
            }
        }
        static func stage(seeking:Bool,tracks:Bool,rendered:Bool) -> Stage {
            if seeking { return .position }
            if tracks { return .tracks }
            return rendered ? .system : .frame
        }
        func step(current:Self?,stage:Stage,rendered:Bool,possible:Bool) -> Step {
            guard self == current else { return .discard }
            return launch.step(current:current?.launch,seeking:stage == .position,ready:stage == .system,
                               rendered:rendered,possible:possible)
        }
    }
    struct Preparation:Identifiable,Equatable,Sendable {
        let id = UUID()
        let startup:Startup
        var stage:Startup.Stage
        func cancellable(by token:UUID) -> Bool { token == id && stage != .submitted }
    }
    func step(current:Self?,seeking:Bool,ready:Bool,rendered:Bool,possible:Bool) -> Step {
        guard current == self else { return .discard }
        return !seeking && ready && rendered && possible ? .start : .wait
    }
    static func automatic(enabled:Bool,active:Bool,playing:Bool,frame:Bool,live:Bool) -> Bool {
        enabled && active && playing && (live || frame)
    }
}

// MiniPlayerManager separates a pending route request from active PiP.
// Only startup depends on the original pair. An active window can keep the
// same player while the playlist advances or the audio item is replaced.
struct PictureHandoff:Equatable,Sendable {
    let id = UUID()
    let launch:PictureLaunch
    let mini:UUID?
    init(launch:PictureLaunch,mini:UUID? = nil) {
        self.launch = launch
        self.mini = mini
    }
    // MainActivity.resolveMainActivityPlaybackOverlayState keeps the same
    // mini player through PiP, even if its view has to be created again.
    func ownsMini(current:UUID?,floating:UUID?,presentingDetail:Bool) -> Bool {
        guard let mini,!presentingDetail else { return false }
        return current == mini && floating == mini
    }
    // A SwiftUI host can be recreated during a split-window resize. AVKit
    // still sends stop/restore to the controller that began this handoff.
    func ownsRemountedDetail(original:UUID?,current:UUID?,samePlayer:Bool,starting:Bool) -> Bool {
        guard !starting,samePlayer,mini == nil,let original else { return false }
        return current == original
    }
    enum Event { case started, failed, stopped, restore }
    enum Action:Equatable { case ignore, discard, activate, finish, restore }
    func action(_ event:Event,claim:UUID,pending:Bool,current:PictureLaunch?) -> Action {
        guard claim == id else { return .ignore }
        if pending {
            guard event != .restore else { return .ignore }
            guard current == launch else { return .discard }
            return event == .started ? .activate : .finish
        }
        switch event {
        case .started,.failed:return .ignore
        case .stopped:return .finish
        case .restore:return .restore
        }
    }

    // A restore is narrower than the active window. It targets the original
    // mini or one detail, never a later track or another account.
    struct Destination:Equatable,Sendable {
        enum Host:Equatable,Sendable { case detail(UUID), mini(UUID) }
        let claim:UUID
        let host:Host
        let output:PictureLaunch
        let media:String
        let scope:HistoryScope
        var detail:UUID? {
            if case .detail(let id) = host { return id }
            return nil
        }
    }
}

// A system restore owns one reply even when SwiftUI has to move its
// destination between windows. Only the presentation token may be replaced.
struct PictureRestoreRequest:Equatable,Sendable {
    let id = UUID()
    private(set) var target:PictureHandoff.Destination
    init(_ target:PictureHandoff.Destination) { self.target = target }

    mutating func move(from old:UUID,to next:UUID,current:PictureHandoff.Destination?) -> Bool {
        guard old != next,target.detail == old,target == current else { return false }
        target = .init(claim:target.claim,detail:next,output:target.output,media:target.media,scope:target.scope)
        return true
    }
    func matches(_ current:PictureHandoff.Destination?,reply:UUID) -> Bool {
        reply == id && current == target
    }
}

extension MiniWindowRouting {
    func presents(_ session:UUID,in scene:String) -> Bool {
        guard let owner else { return false }
        return owns(owner,session:session) && belongs(owner,scene:scene)
    }
}

extension PictureHandoff.Destination {
    init(claim:UUID,detail:UUID,output:PictureLaunch,media:String,scope:HistoryScope) {
        self.init(claim:claim,host:.detail(detail),output:output,media:media,scope:scope)
    }
}

enum MiniPlayerMode: Int, CaseIterable {
    case off, inApp, system, both
    var title:String { ["默认","应用内小窗","桌面画中画","小窗和画中画"][rawValue] }
    func allowsMini(active:Bool,navigating:Bool,stop:Bool,background:Bool,explicit:Bool) -> Bool {
        active && !navigating && (explicit || (!stop && background && (self == .inApp || self == .both)))
    }
    func preferSystem(supported:Bool) -> Bool {
        supported && (self == .system || self == .both)
    }
    // PlayerPipEntryAction uses device capability when resolving the
    // button. Temporary loss of readiness must not pop the detail page.
    enum Entry:Equatable {
        case mini,picture,unavailable
        var showsSystem:Bool { self != .mini }
    }
    func entry(supported:Bool,ready:Bool) -> Entry {
        guard preferSystem(supported:supported) else { return .mini }
        return ready ? .picture : .unavailable
    }
    func allowsSystem(active:Bool,stop:Bool,background:Bool) -> Bool {
        active && !stop && background && preferSystem(supported:true)
    }
}

// PlaybackConsolidatedPolicy. Existing installations may have written just
// one of the three AppStorage keys. Reading preferences must never write them.
enum PlaybackExitBehavior:Int,CaseIterable {
    case stop, audio, mini, picture, both

    static let stopKey = "stopPlaybackOnExit"
    static let audioKey = "backgroundPlaybackEnabled"
    static let modeKey = "miniPlayerMode"

    var title:String {
        switch self {
        case .stop:return "停止播放"
        case .audio:return "后台音频播放"
        case .mini:return "应用内小窗"
        case .picture:return "系统画中画"
        case .both:return "小窗和画中画"
        }
    }
    var detail:String {
        switch self {
        case .stop:return "返回时停止播放。切到桌面或锁屏时暂停视频、直播和听视频。回到原播放页时，仅恢复因切入后台而暂停的普通视频。"
        case .audio:return "留在播放页时，切到桌面或锁屏可继续听声音。点返回离开播放页会停止。"
        case .mini:return "点返回后在应用内小窗继续播放。切到桌面可继续听声音。"
        case .picture:return "切到桌面时尝试进入系统画中画。点返回不会创建应用内小窗。"
        case .both:return "点返回后在应用内小窗播放。切到桌面时尝试进入系统画中画。"
        }
    }
    var miniMode:MiniPlayerMode {
        switch self {
        case .stop,.audio:return .off
        case .mini:return .inApp
        case .picture:return .system
        case .both:return .both
        }
    }
    var background:Bool { self != .stop }
    var automaticPicture:Bool {
        miniMode.allowsSystem(active:true,stop:self == .stop,background:background)
    }
    func allowsMini(active:Bool,navigating:Bool,explicit:Bool) -> Bool {
        miniMode.allowsMini(active:active,navigating:navigating,stop:self == .stop,background:background,explicit:explicit)
    }
    // MiniPlayerManager.shouldPausePlaybackOnEnterBackground (700).
    // Disabled background audio covers buffers and an already running player.
    static func shouldPauseOnBackground(buffering:Bool,keep:Bool,active:Bool) -> Bool {
        !keep && (buffering || active)
    }
    func keepAudio(pictureActive:Bool,pictureRequested:Bool) -> Bool {
        background || pictureActive || pictureRequested
    }

    // A temporary opt-in can keep audio or a configured PiP transition
    // alive. It never turns a stop-on-back preference into a mini handoff.
    func applyingBackground(_ selection:Bool?,storedMode:MiniPlayerMode) -> Self {
        guard let selection else { return self }
        guard selection else { return .stop }
        guard self == .stop else { return self }
        return storedMode.preferSystem(supported:true) ? .picture : .audio
    }

    static func resolve(stop:Bool?,audio:Bool?,mode:Int?) -> Self {
        let known = mode.flatMap { MiniPlayerMode(rawValue:$0) }
        guard stop != nil || audio != nil || known != nil else { return .stop }
        if stop == true || audio == false { return .stop }
        switch known ?? .off {
        case .off:return .audio
        case .inApp:return .mini
        case .system:return .picture
        case .both:return .both
        }
    }
    static func read(_ defaults:UserDefaults = .standard,stop:Bool? = nil,audio:Bool? = nil,mode:Int? = nil) -> Self {
        func flag(_ key:String) -> Bool? {
            switch defaults.string(forKey:key)?.lowercased() {
            case "yes","true","1":return true
            case "no","false","0":return false
            default:return defaults.object(forKey:key) as? Bool
            }
        }
        return resolve(stop:stop ?? flag(stopKey),audio:audio ?? flag(audioKey),
                       mode:mode ?? Int(defaults.string(forKey:modeKey) ?? ""))
    }
    var settings:[String:Any] {
        [Self.stopKey:self == .stop,Self.audioKey:background,Self.modeKey:miniMode.rawValue]
    }
    func write(to defaults:UserDefaults = .standard) {
        // Keep the veto until the requested background and window state agree.
        if self == .stop { defaults.set(true,forKey:Self.stopKey) }
        defaults.set(miniMode.rawValue,forKey:Self.modeKey)
        defaults.set(background,forKey:Self.audioKey)
        if self != .stop { defaults.set(false,forKey:Self.stopKey) }
    }
    static func completeProfile(_ values:inout [String:Any]) {
        let stop = values[stopKey] as? Bool
        let audio = values[audioKey] as? Bool
        let mode = values[modeKey] as? Int
        guard stop != nil || audio != nil || mode != nil else { return }
        values.merge(resolve(stop:stop,audio:audio,mode:mode).settings) { _,fresh in fresh }
    }
}

// PlayerBackgroundPlaybackSession. Each Transport owns its choices.
// Parts of one BV share a choice. A new login or another player cannot.
struct PlayerBackgroundChoices {
    struct Target:Equatable {
        let scope:HistoryScope
        let key:String
        init?(_ media:Media?,scope:HistoryScope?) {
            guard let media,let scope else { return nil }
            self.scope = scope
            switch media.kind {
            case .video where !media.bv.isEmpty:key = "video:" + media.bv
            case .video where media.episode > 0:key = "episode:" + String(media.episode)
            case .live where media.room > 0:key = "live:" + String(media.room)
            default:return nil
            }
        }
    }

    private var entries:[(target:Target,enabled:Bool)] = []
    func selection(for target:Target?) -> Bool? {
        guard let target else { return nil }
        return entries.first { $0.target == target }?.enabled
    }
    mutating func select(_ enabled:Bool?,for target:Target) {
        entries.removeAll { $0.target.scope != target.scope }
        if let index = entries.firstIndex(where:{ $0.target == target }) {
            if let enabled { entries[index].enabled = enabled }
            else { entries.remove(at:index) }
        } else if let enabled {
            if entries.count == 16 { entries.removeFirst() }
            entries.append((target,enabled))
        }
    }
    mutating func clear() { entries.removeAll() }
}

// Only the session that handed off its output can re-open a detached detail.
enum PictureReturn {
    case refuse, keep, rebuild
    static func ownsRestoredDetail(samePlayer:Bool,seat:UUID?,detail:UUID,claim:UUID?) -> Bool {
        samePlayer && seat == detail && claim != nil
    }
    static func retainAfterStop(owned:Bool,pending:Bool,claim:UUID?,activeClaim:UUID?,routed:Bool) -> Bool {
        owned && !pending && claim != nil && claim == activeClaim && routed
    }
    static func pauseAfterFailure(backgrounded:Bool,background:Bool,stop:Bool) -> Bool {
        backgrounded && (!background || stop)
    }
    static func target(current:Bool,authorized:Bool,attached:Bool,restoring:Bool,otherPresentation:Bool) -> Self {
        guard current,authorized,!restoring else { return .refuse }
        if attached { return .keep }
        return otherPresentation ? .refuse : .rebuild
    }
}

// AudioModeMusicPlayer adopts the playing CID, not the first part of a BV.
// A menu can outlive autoplay, a change of route or even another login.
struct MiniListenTarget:Equatable {
    let session:UUID
    let scope:HistoryScope
    let key:String
    let cid:Int
    let cached,online:Bool
    init?(session:UUID,scope:HistoryScope,item:Media?,cached:Bool,online:Bool) {
        guard let item,VideoUpNext.eligible(item),item.cid > 0 else { return nil }
        self.session = session
        self.scope = scope
        key = item.key
        cid = item.cid
        self.cached = cached
        self.online = online
    }
    func accepts(_ transfer:SleepTimer.ListenerTransfer,item:Media,cacheAvailable:Bool) -> Bool {
        transfer.scope == scope && transfer.key == key && item.key == key && item.cid == cid &&
            (transfer.target == nil || transfer.target == SleepTimer.Target(item)) && (!cached || cacheAvailable)
    }
}

// A later detail or a second trip through the mini player invalidates delayed
// disappear, restore and close callbacks, even for the same BV and CID.
struct VideoSeat: Equatable {
    private(set) var detail:UUID?
    private(set) var floating:UUID?
    var ownsDetail:Bool { detail != nil && floating == nil }
    mutating func enter(_ token:UUID) {
        detail = token
        floating = nil
    }
    mutating func leave(_ token:UUID,to mini:UUID?) -> Bool {
        guard detail == token else { return false }
        detail = nil
        floating = mini
        return true
    }
    mutating func take(_ token:UUID,detail next:UUID?) -> Bool {
        guard floating == token else { return false }
        floating = nil
        detail = next
        return true
    }
}

// MiniPlayerOverlay measures motion in the window, not in the moving card.
// A pinch owns the rest of the contact sequence, including staggered lift-off.
struct MiniMotion:Equatable {
    private(set) var offset = CGSize.zero
    private(set) var zoom = 1.0
    private(set) var resizing = false
    private(set) var active = false
    private var initial:CGPoint?
    private var last:CGPoint?
    private var time:Double?
    // A stream of vertical-only samples must not refresh old X velocity.
    private struct Axis:Equatable {
        var speed = 0.0
        private var changed:Double?
        mutating func update(_ delta:Double,elapsed:Double,at now:Double) {
            guard elapsed > 0 else { return }
            if elapsed > 0.12 || !delta.isFinite {
                self = Axis()
            } else if abs(delta) > 0.01 {
                speed = delta / elapsed
                changed = now
            } else if let changed,now - changed >= 0.12 {
                self = Axis()
            }
        }
    }
    private var horizontal = Axis()
    private var vertical = Axis()
    var velocity:CGSize { CGSize(width:horizontal.speed,height:vertical.speed) }
    private var span:Double?

    mutating func begin(_ point:CGPoint,at now:Double) {
        guard initial == nil,!resizing,point.x.isFinite,point.y.isFinite,now.isFinite else { return }
        initial = point
        last = point
        time = now
    }

    mutating func drag(_ point:CGPoint,at now:Double) {
        guard !resizing,let initial,let last,let time,point.x.isFinite,point.y.isFinite,
              now.isFinite,now >= time else { return }
        let dx = point.x - initial.x, dy = point.y - initial.y
        guard active || dx * dx + dy * dy >= 36 else { return }
        active = true
        offset = CGSize(width:dx,height:dy)
        horizontal.update(Double(point.x-last.x),elapsed:now-time,at:now)
        vertical.update(Double(point.y-last.y),elapsed:now-time,at:now)
        self.last = point
        self.time = now
    }

    mutating func pinch(_ distance:Double,limits:ClosedRange<Double>) {
        active = true
        resizing = true
        horizontal = Axis()
        vertical = Axis()
        guard distance.isFinite,distance > 1 else { span = nil; return }
        if let prior = span {
            zoom = min(limits.upperBound,max(limits.lowerBound,zoom * distance / prior))
        }
        span = distance
    }

    mutating func releasePair() { span = nil }

    func springVelocity(distance:Double) -> Double {
        Self.initialSpeed(horizontal.speed,distance:distance)
    }
    // SwiftUI expects a fraction of the total travel per second.
    static func initialSpeed(_ velocity:Double,distance:Double) -> Double {
        guard distance.isFinite,abs(distance) > 1,velocity.isFinite,velocity * distance > 0 else { return 0 }
        return min(20,velocity / distance)
    }
}

// StashedMiniPlayerView consumes incremental drag deltas. Pushing farther
// against the edge never incurs a debt on the next inward pull.
struct MiniHandlePull {
    private var previous = CGSize.zero
    private(set) var inward = 0.0
    private(set) var restored = false
    private(set) var y:Double?

    mutating func update(_ translation:CGSize,side:MiniLayout.Side,box:MiniLayout,origin:Double) {
        guard !restored,translation.width.isFinite,translation.height.isFinite else { return }
        let dx = Double(translation.width - previous.width)
        let dy = Double(translation.height - previous.height)
        previous = translation
        let direction = side == .left ? 1.0 : -1.0
        inward = max(0,inward + direction * dx)
        restored = MiniLayout.pullToRestore(side,dx:direction * inward)
        if !restored { y = box.clampedHandle((y ?? origin) + dy) }
    }
}

struct MiniLayout {
    enum Side { case left, right }
    private let viewport:CGSize
    private let mediaAspect:Double
    let width,height,minWidth,maxWidth,defaultWidth:Double
    let minX,maxX,minY,maxY,radius,handleWidth,handleHeight,maxHandleY:Double

    private static func dimensions(_ ratio:Double,_ width:Double,_ base:Double) -> (w:Double,h:Double) {
        if ratio >= 1 {
            let w = max(120,width)
            return (w,w / ratio)
        }
        let scale = max(width / 220,0.5)
        let h = min(450,max(160,min(320,max(180,base * 1.55)) * scale))
        return (h * ratio,h)
    }
    init(screen:CGSize,aspect:Double,requested:Double?) {
        viewport = screen
        mediaAspect = aspect
        let w = screen.width.isFinite ? max(1,Double(screen.width)) : 1
        let h = screen.height.isFinite ? max(1,Double(screen.height)) : 1
        let defaults:(Double,Double,Double,Double,Double,Double,Double,Double)
        if w >= 1600 { defaults = (320,180,16,60,120,18,44,52) }
        else if w >= 840 { defaults = (300,168,14,56,110,17,42,50) }
        else if w >= 600 { defaults = (280,157,12,50,100,16,40,48) }
        else { defaults = (220,130,12,50,100,16,40,48) }
        let (base,tall,padding,top,bottom,r,handleW,handleH) = defaults
        let ratio = aspect.isFinite && aspect > 0 ? min(2.39,max(0.45,aspect)) : 16.0 / 9
        let spaceW = max(1,w - 2 * padding)
        let spaceH = max(1,h - 2 * padding - top - bottom)
        let reference = Self.dimensions(ratio,base,tall)
        let high = max(1,base * min(1.75,spaceW / reference.w,spaceH / reference.h))
        let low = min(high,max(168,base * 0.75))
        defaultWidth = base
        minWidth = low
        maxWidth = high
        let requestedWidth = requested.flatMap { $0.isFinite ? $0 : nil } ?? base
        let size = Self.dimensions(ratio,min(high,max(low,requestedWidth)),tall)
        let scale = min(1,spaceW / size.w,spaceH / size.h)
        width = size.w * scale
        height = size.h * scale
        minX = min(padding,max(0,w - width))
        minY = min(top + padding,max(0,h - height))
        maxX = max(minX,w - padding - width)
        maxY = max(minY,h - padding - bottom - height)
        radius = r
        handleWidth = handleW
        handleHeight = handleH
        maxHandleY = max(minY,h - padding - bottom - handleH)
    }
    func clamp(_ point:CGPoint?) -> CGPoint {
        let x = point.map { Double($0.x) } ?? maxX,y = point.map { Double($0.y) } ?? maxY
        return CGPoint(x:x.isFinite ? min(maxX,max(minX,x)) : maxX,
                       y:y.isFinite ? min(maxY,max(minY,y)) : maxY)
    }
    func nearest(_ point:CGPoint) -> Side {
        clamp(point).x < (minX + maxX) / 2 ? .left : .right
    }
    func dock(_ point:CGPoint) -> CGPoint {
        CGPoint(x:nearest(point) == .left ? minX : maxX,y:clamp(point).y)
    }
    func clampedHandle(_ y:Double) -> Double {
        y.isFinite ? min(maxHandleY,max(minY,y)) : minY
    }
    func handleOrigin(_ position:CGPoint) -> Double {
        clampedHandle(Double(clamp(position).y) + (height-handleHeight) / 2)
    }
    func restore(_ side:Side,handleY:Double) -> CGPoint {
        clamp(CGPoint(x:side == .left ? minX : maxX,y:clampedHandle(handleY) - (height-handleHeight) / 2))
    }
    // Default width is a request. Recompute the effective width and height
    // in the current safe area, including short or portrait presentations.
    func resetAnchor(_ position:CGPoint?) -> CGPoint {
        let normal = MiniLayout(screen:viewport,aspect:mediaAspect,requested:nil)
        let point = clamp(position)
        return normal.clamp(CGPoint(x:point.x == maxX ? normal.maxX : point.x,y:point.y))
    }

    struct Collapse {
        let offset:CGSize
        let sx,sy,cardAlpha,gripAlpha:Double
    }
    func collapse(_ progress:Double,side:Side,from point:CGPoint,handleY:Double) -> Collapse {
        let p = progress.isFinite ? min(1,max(0,progress)) : 0
        let edgeX = side == .left ? 0 : max(0,Double(viewport.width) - handleWidth)
        let dx = (edgeX - Double(point.x)) * p
        let dy = (clampedHandle(handleY) - Double(point.y)) * p
        return Collapse(offset:CGSize(width:dx,height:dy),
            sx:1 + (handleWidth / width - 1) * p,sy:1 + (handleHeight / height - 1) * p,
            cardAlpha:max(0,1 - 1.6 * p),gripAlpha:min(1,max(0,(p - 0.35) / 0.65)))
    }
    static func pullToRestore(_ side:Side,dx:Double) -> Bool {
        dx.isFinite && (side == .left ? dx : -dx) >= 28
    }
    func preview(_ rawX:Double) -> (side:Side,progress:Double)? {
        guard rawX.isFinite else { return nil }
        let depth = max(minX-rawX,rawX-maxX)
        guard depth > 2.8 else { return nil }
        return (rawX < minX ? .left : .right,min(1,depth / 28))
    }
    struct Release {
        let target:CGPoint
        var initial = CGSize.zero
        var stash:Side?
    }
    // MiniPlayerOverlayPositionPolicy. Distances are points, only the
    // upstream absolute velocity cap is expressed in physical pixels.
    func release(_ point:CGPoint,velocity:CGSize,scale:Double,armed:Side?) -> Release {
        let current = clamp(point)
        if let armed { return Release(target:current,stash:armed) }
        let limit = 4200 / (scale.isFinite && scale >= 1 ? scale : 1)
        func bounded(_ v:CGFloat) -> Double {
            v.isFinite ? min(limit,max(-limit,Double(v))) : 0
        }
        let vx = bounded(velocity.width),vy = bounded(velocity.height)
        if abs(vx) >= 1.25 * abs(vy) {
            if current.x <= minX + 42,vx <= -1350 { return Release(target:current,stash:.left) }
            if current.x >= maxX - 42,vx >= 1350 { return Release(target:current,stash:.right) }
        }
        let projected = CGPoint(x:Double(current.x) + vx * 0.22,y:Double(current.y) + vy * 0.22)
        let target = dock(projected)
        let dx = Double(target.x-current.x),dy = Double(target.y-current.y)
        return Release(target:target,initial:CGSize(width:MiniMotion.initialSpeed(vx,distance:dx),
                                                    height:MiniMotion.initialSpeed(vy,distance:dy)))
    }
    func stash(_ x:Double,previous:Side?) -> Side? {
        guard x.isFinite else { return nil }
        if minX - x >= 28 * (previous == .left ? 0.65 : 1) { return .left }
        if x - maxX >= 28 * (previous == .right ? 0.65 : 1) { return .right }
        return nil
    }
    var close:Bool { width >= 96 }
    var expand:Bool { width >= (bottom ? 144 : 192) }
    var bottom:Bool { height >= 104 }
    var headerPlay:Bool { !bottom && width >= 144 }
    var seek:Bool { bottom && width >= 184 }
}
