// GPL-3.0 · BiliSubtitlePolicy, PiliSubtitleTools, SubtitleControlModel,
// VideoPlayerSectionPolicy and PortraitSubtitleOverlay (BiliPai 700).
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
    static func edge(top:Bool,margin:Int,base:CGFloat,offset:Double,height:CGFloat,lines:CGFloat) -> CGFloat {
        guard height.isFinite,height > 0,base.isFinite,lines.isFinite else { return 0 }
        let shift = height * CGFloat(normalized(offset)) * (top ? 1 : -1)
        let padding = max(0,base) + CGFloat(min(200,max(0,margin))) + shift
        return min(max(0,padding),max(0,height-max(0,lines)))
    }
    struct Owner:Equatable,Sendable {
        let mount,session:UUID
        let size:CGSize
        let portrait,full,top,locked:Bool
        let mode:Int
        let primary,secondary:String?
        func accepts(session:UUID,size:CGSize,portrait:Bool,full:Bool,mode:Int,
                     primary:String?,secondary:String?) -> Bool {
            !locked && matches(session:session,size:size,portrait:portrait,full:full,mode:mode,
                               primary:primary,secondary:secondary)
        }
        // A position lock only disables dragging. A visible line can still
        // hide a danmaku row or a button painted on the video behind it.
        func matches(session:UUID,size:CGSize,portrait:Bool,full:Bool,mode:Int,
                     primary:String?,secondary:String?) -> Bool {
            self.session == session && self.portrait == portrait && self.full == full &&
                mode != 0 && self.mode == mode && self.primary == primary && self.secondary == secondary &&
                self.size.width.isFinite && self.size.height.isFinite &&
                self.size.width > 1 && self.size.height > 1 &&
                abs(self.size.width-size.width) < 1 && abs(self.size.height-size.height) < 1
        }
    }
    struct Hit:Equatable,Sendable {
        let owner:Owner
        let box:CGRect
        func contains(_ point:CGPoint) -> Bool {
            !owner.locked && covers(point)
        }
        func covers(_ point:CGPoint) -> Bool {
            guard !box.isEmpty,box.width.isFinite,box.height.isFinite else { return false }
            return CGRect(origin:.zero,size:owner.size).contains(point) && box.contains(point)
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
