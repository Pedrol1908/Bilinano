// GPL-3.0 · BiliSubtitlePolicy, PiliSubtitleTools, SubtitleControlModel,
// VideoPlayerSection.VideoSubtitleOverlayHost and PortraitSubtitleOverlay (BiliPai 701).
import Foundation

enum CaptionPlacementPolicy {
    static let lockKey = "captionPositionLocked"
    static let normalKey = "captionVerticalOffset"
    static let portraitKey = "captionPortraitVerticalOffset"
    static func preference(portrait:Bool) -> String { portrait ? portraitKey : normalKey }
    static func locked(_ store:UserDefaults = .standard) -> Bool {
        store.object(forKey:lockKey) as? Bool ?? true
    }
    static func normalized(_ value:Double) -> Double {
        value.isFinite ? min(0.30,max(-0.30,value)) : 0
    }
    // SwiftUI coordinates are points. The Android dp constants are applied
    // once to this particular player viewport, never to the device screen.
    static func bottom(full:Bool,controls:Bool,locked:Bool,safe:CGFloat,
                       bar:CGFloat,persistent:CGFloat = 0) -> CGFloat {
        let inset = full && safe.isFinite ? max(0,safe) : 0
        let base:CGFloat
        if !full && (!controls || locked) { base = 32 }
        else if controls && !locked { base = max(56,inset+(bar.isFinite ? max(0,bar) : 0)+8) }
        else { base = max(24,inset+16) }
        return persistent.isFinite && persistent > 0 ? max(base,inset+persistent+8) : base
    }
    static func portraitBottom(controls:Bool,locked:Bool,comments:Bool) -> CGFloat {
        if comments { return 36 }
        return controls && !locked ? 88 : 40
    }
    // VideoSubtitleOverlayHost uses the margin defaults independently from
    // PiliDualSubtitleLines' stricter check for the default glass text style.
    struct Appearance:Equatable {
        var scale = 1.0
        var full = 1.5
        var weight = 6
        var stroke = 2.0
        var padding = 24
        var bottom = 24
        var opacity = 0.67
        var palette = CaptionPalette(text:"#FFFFFF",stroke:"#000000",yellow:false)
        var font = ""
        var top = false

        func glassText(_ enabled:Bool) -> Bool { enabled && self == Self() }
        func insets(width:CGFloat,glass:Bool,portrait:Bool) -> (horizontal:CGFloat,margin:Int) {
            let w = width.isFinite ? max(0,width) : 0
            let limit = w / 3
            if portrait && glassText(glass) {
                return (min(limit,w * 0.04 + 12),6)
            }
            if !portrait && !top && glass && padding == Self().padding && bottom == Self().bottom {
                return (min(limit,w * 0.05 + 10 + 12),8)
            }
            return (min(limit,CGFloat(max(0,padding))),bottom)
        }
        func pointSize(width:CGFloat,large:Bool,prominent:Bool,glass:Bool,fullscreen:Bool) -> CGFloat {
            let base:CGFloat
            if width >= 840 { base = large ? 26 : 22 }
            else if width >= 600 { base = large ? 24 : 20 }
            else { base = large ? 18 : 16 }
            let points = prominent ? base : base - (large && width >= 600 ? 3 : 2)
            if glassText(glass) { return points }
            let multiplier = fullscreen ? full : scale
            return points * CGFloat(multiplier.isFinite ? min(2.5,max(0.5,multiplier)) : 1)
        }
    }
    struct Lines {
        let primary,secondary:Subtitle?
        init(primary:Subtitle?,secondary:Subtitle?) {
            func visible(_ cue:Subtitle?) -> Subtitle? {
                guard let cue,cue.text.contains(where:{ !$0.isWhitespace }) else { return nil }
                return cue
            }
            self.primary = visible(primary)
            self.secondary = visible(secondary)
        }
        var secondaryAsPrimary:Bool { secondary != nil && primary == nil }
    }
    static func edge(top:Bool,margin:Int,base:CGFloat,offset:Double,height:CGFloat,lines:CGFloat) -> CGFloat {
        guard height.isFinite,height > 0,base.isFinite,lines.isFinite else { return 0 }
        let shift = height * CGFloat(normalized(offset)) * (top ? 1 : -1)
        let padding = max(0,base) + CGFloat(min(200,max(0,margin))) + shift
        return min(max(0,padding),max(0,height-max(0,lines)))
    }
    // A seek inside one six-minute segment can change the displayed lines
    // without changing the session, track keys, viewport or text dimensions.
    struct Timing:Equatable,Sendable {
        let revision:UUID
        let seek:UInt
        let offset:Double
    }
    struct Owner:Equatable,Sendable {
        let mount,session:UUID
        let size:CGSize
        let portrait,full,top,locked:Bool
        let mode:Int
        let primary,secondary:String?
        var timing:Timing? = nil
        func accepts(session:UUID,size:CGSize,portrait:Bool,full:Bool,mode:Int,
                     primary:String?,secondary:String?,timing:Timing? = nil) -> Bool {
            !locked && matches(session:session,size:size,portrait:portrait,full:full,mode:mode,
                               primary:primary,secondary:secondary,timing:timing)
        }
        // A position lock only disables dragging. A visible line can still
        // hide a danmaku row or a button painted on the video behind it.
        func matches(session:UUID,size:CGSize,portrait:Bool,full:Bool,mode:Int,
                     primary:String?,secondary:String?,timing:Timing? = nil) -> Bool {
            self.session == session && self.timing == timing && self.portrait == portrait && self.full == full &&
                mode != 0 && self.mode == mode && self.primary == primary && self.secondary == secondary &&
                self.size.width.isFinite && self.size.height.isFinite &&
                self.size.width > 1 && self.size.height > 1 &&
                abs(self.size.width-size.width) < 1 && abs(self.size.height-size.height) < 1
        }
    }
    struct Hit:Equatable,Sendable {
        let owner:Owner
        let box:CGRect
        var second:CGRect? = nil
        // Keep the actual backgrounds separate. A narrow translation does
        // not cover the full width of the first line, or the gap between.
        static func lines(_ measured:[Self],owner:Owner) -> Self? {
            let viewport = CGRect(origin:.zero,size:owner.size)
            let boxes = measured.compactMap { sample -> CGRect? in
                let rect = sample.box
                guard sample.owner == owner,rect.origin.x.isFinite,rect.origin.y.isFinite,
                      rect.width.isFinite,rect.height.isFinite,rect.width > 0,rect.height > 0,
                      rect.intersects(viewport) else { return nil }
                return rect.intersection(viewport)
            }
            guard let first = boxes.first else { return nil }
            return Self(owner:owner,box:first,second:boxes.dropFirst().first)
        }
        func contains(_ point:CGPoint) -> Bool {
            !owner.locked && covers(point)
        }
        func covers(_ point:CGPoint) -> Bool {
            guard !box.isEmpty,box.width.isFinite,box.height.isFinite else { return false }
            return CGRect(origin:.zero,size:owner.size).contains(point) &&
                (box.contains(point) || second?.contains(point) == true)
        }
    }
    struct Drag:Equatable,Sendable {
        let owner:Owner
        let initial:Double
        func fraction(translation:CGFloat,active:Owner?) -> Double? {
            guard active == owner,!owner.locked,owner.size.height.isFinite,owner.size.height > 1,
                  initial.isFinite,translation.isFinite else { return nil }
            return CaptionPlacementPolicy.normalized(initial + Double(translation/owner.size.height))
        }
    }
}
