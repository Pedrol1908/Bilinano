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

// The two presentations share loaded comments and sort, never scroll offsets.
// Opening a new sort invalidates late geometry callbacks from both presentations.
struct PlaybackCommentPositions {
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
    func save(_ session:CommentScrollMemory.Session,wide:Bool,offset:Double) {
        (wide ? self.wide : inline).save(session,index:0,offset:offset)
    }
}
