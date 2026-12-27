// GPL-3.0 · VideoDetailPlatformPolicy, LandscapeEndDrawerLayoutPolicy,
// LandscapeSidePanel and VideoCommentSheetHost.fullscreenCommentScrollMemory.
import Foundation

enum LandscapeCommentPolicy {
    static func available(expanded:Bool,portrait:Bool,picture:Bool,blocked:Bool) -> Bool {
        expanded && !portrait && !picture && !blocked
    }
    static func width(_ window:Double) -> Double {
        guard window.isFinite,window > 0 else { return 0 }
        let drawer = window >= 1600 ? 420.0 : window >= 1200 ? 380 : window >= 600 ? 348 : 320
        return min(window,drawer)
    }
    static func displacement(left:Bool,width:Double,x:Double,y:Double) -> Double {
        guard width > 0,width.isFinite,x.isFinite,y.isFinite,abs(x) > abs(y) else { return 0 }
        return min(width,max(0,left ? -x : x))
    }
    static func dismiss(left:Bool,width:Double,x:Double,y:Double,vx:Double) -> Bool {
        let offset = displacement(left:left,width:width,x:x,y:y)
        guard offset > 0 else { return false }
        return offset >= width * 0.42 || (vx.isFinite && (left ? -vx : vx) >= 900)
    }
}

// VideoCommentScrollPositionEffects.rememberDetailCommentListState. Moving
// between phone and tablet keeps the first visible comment. Only the
// fullscreen drawer gets an independent cursor on the same video page.
struct PlaybackCommentPositions {
    enum Host:Equatable {
        case phone,tablet,drawer,sheet
        init(wide:Bool,hasPane:Bool) {
            if hasPane { self = wide ? .tablet : .phone }
            else { self = wide ? .drawer : .sheet }
        }
    }
    private let inline = CommentScrollMemory()
    private let wide = CommentScrollMemory()
    private(set) var current:CommentScrollMemory.Session
    private var fullscreen:CommentScrollMemory.Session
    init(aid:Int) {
        current = inline.open(aid:aid,sort:1)
        fullscreen = wide.open(aid:aid,sort:1)
    }
    mutating func select(_ sort:Int) {
        guard current.sort != sort,(0...2).contains(sort) else { return }
        let aid = current.aid
        current = inline.open(aid:aid,sort:sort)
        fullscreen = wide.open(aid:aid,sort:sort)
    }
    func session(wide:Bool) -> CommentScrollMemory.Session { wide ? fullscreen : current }
    func session(_ host:Host) -> CommentScrollMemory.Session { session(wide:host == .drawer) }
    // Reflow can change both the row index and absolute offset without a
    // user drag. Save that new fallback only for the active mounted host.
    @discardableResult
    func record(_ cursor:CommentScrollMemory.Session,host:Host,owner:UUID?,offset:Double) -> Bool {
        guard offset.isFinite,offset >= 0,cursor === session(host),cursor.layout.owns(owner) else { return false }
        let memory = host == .drawer ? wide : inline
        memory.save(cursor,index:cursor.layout.anchor?.index ?? 0,offset:offset)
        return true
    }
    func save(_ session:CommentScrollMemory.Session,wide:Bool,offset:Double) {
        (wide ? self.wide : inline).save(session,index:0,offset:offset)
    }
}
