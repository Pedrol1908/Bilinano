// GPL-3.0 · PortraitDetailPresentationPolicy, LargeScreenVideoLayoutPolicy,
// TabletVideoLayoutPolicy, PlayerCollapseAutoPausePolicy and CollapsedPlayerControls.
// AVKit's presentation size is already oriented. Only a confirmed current
// item can replace the fallback orientation obtained from its media card.
enum InlineTheater {
    static let buttonKey = "show_phone_theater_button"
    static let phoneKey = "phone_theater_mode_enabled"
    static let tabletKey = "tablet_theater_mode_enabled"
    static func button(phone:Bool,landscape:Bool,visible:Bool,full:Bool,picture:Bool) -> Bool {
        !full && !picture && (!phone || landscape || visible)
    }
    static func active(phone:Bool,phoneValue:Bool,tabletValue:Bool,full:Bool,picture:Bool) -> Bool {
        !full && !picture && (phone ? phoneValue : tabletValue)
    }
    static func sidePanel(enabled:Bool,phone:Bool,theater:Bool,opened:Bool) -> Bool {
        enabled && (!theater || (!phone && opened))
    }
}

struct InlinePresentationPolicy:Equatable,Sendable {
    enum Stage:Equatable { case hidden,fading,covered }
    enum Action:Equatable { case pause,start,resume,replay }
    static let wide = 16.0 / 9
    static let bar = 56.0
    let vertical:Bool
    let aspect:Double
    var tall:Bool { vertical || aspect < Self.wide }
    init(aspect:Double?,portrait:Bool) {
        if let aspect,aspect.isFinite,aspect > 0 {
            vertical = aspect < 1
            self.aspect = (1...Self.wide).contains(aspect) ? aspect : Self.wide
        } else {
            vertical = portrait
            self.aspect = Self.wide
        }
    }
    static func paused(playing:Bool,buffering:Bool,autoPaused:Bool) -> Bool {
        !playing && !buffering && !autoPaused
    }
    static func action(willPause:Bool,position:Double,duration:Double) -> Action {
        // Match Transport.play()'s end-of-item replay tolerance.
        if duration.isFinite,duration > 0,position.isFinite,position > 0,position >= duration - 0.2 {
            return .replay
        }
        if willPause { return .pause }
        return position.isFinite && position > 0 ? .resume : .start
    }
    static func stage(progress:Double,compact:Double,blocked:Bool) -> Stage {
        guard !blocked,progress.isFinite,progress > 0,(0...56.5).contains(compact) else { return .hidden }
        return progress >= 0.98 ? .covered : .fading
    }
    static func limit(height:Double) -> Double {
        min(height * 0.58,max(height - 280,height * 0.50))
    }
    func base(width:Double,height:Double) -> Double {
        guard width.isFinite,height.isFinite,width > 0,height > 0 else { return 0 }
        guard vertical else { return min(width / aspect,Self.limit(height:height)) }
        let long = max(width,height)
        let short = min(width,height)
        let full = max(long * 0.65,short)
        if width >= height { return min(full,Self.limit(height:height)) }
        if width >= 600 { return min(max(height * 0.52,width * 9 / 16),width) }
        return full
    }
    func compact(width:Double,height:Double,expanded:Double,paused:Bool,section:Int) -> Double {
        guard expanded.isFinite,expanded > 0,width.isFinite,width > 0,height.isFinite,height > 0 else { return 0 }
        if !tall || (paused && (section == 0 || section == 1)) { return min(expanded,Self.bar) }
        let preview = width * 9 / 16
        return min(expanded,width >= height ? min(preview,height * 0.35) : preview)
    }
    static func theater(base:Double,height:Double) -> Double {
        guard base.isFinite,base > 0,height.isFinite,height > 0 else { return 0 }
        return min(max(base,height * 0.44),base * 1.42)
    }
}
