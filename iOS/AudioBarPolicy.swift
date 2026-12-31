// GPL-3.0 · AudioBarReturnPolicy, AudioNowPlayingSession and AudioNowPlayingVisibilityPolicy.
import Foundation

enum AudioBarPolicy {
    static let enabledKey = "audioNowPlayingBarEnabled"
    static let opensAudioKey = "audioNowPlayingBarOpensAudioMode"
    static let closeKey = "audioNowPlayingBarDeleteButton"

    struct Swipe {
        enum Axis { case waiting,horizontal,vertical,ignored }
        enum Action:Equatable { case none,skip(Int),collapse }
        private(set) var axis:Axis = .waiting
        private var distance:CGFloat = 0
        // Use total translation in screen coordinates. Lock the dominant
        // axis once; a diagonal reversal cannot invoke a second action.
        mutating func update(_ movement:CGSize,independent:Bool) {
            let x = movement.width,y = movement.height
            guard x.isFinite,y.isFinite else { axis = .ignored; return }
            if axis == .waiting {
                guard max(abs(x),abs(y)) > 8 else { return }
                if abs(x) >= abs(y) { axis = .horizontal }
                else { axis = independent ? .vertical : .ignored }
            }
            distance = axis == .horizontal ? x : y
        }
        var action:Action {
            switch axis {
            case .horizontal where abs(distance) > 64: return .skip(distance < 0 ? 1 : -1)
            case .vertical where abs(distance) >= 22: return .collapse
            default: return .none
            }
        }
        func offset(width:CGFloat) -> CGSize {
            switch axis {
            case .horizontal:
                let limit = min(24,width/4)
                guard limit.isFinite,limit > 0 else { return .zero }
                return CGSize(width:limit*tanh(distance/limit),height:0)
            case .vertical: return CGSize(width:0,height:28*tanh(distance/28))
            default: return .zero
            }
        }
    }
    // The tab accessory reserves its own height. Only an independent
    // overlay needs the additional SettingsPageScaffold bottom clearance.
    static func clearance(independent:Bool,nativeBar:Bool,base:CGFloat,existing:CGFloat) -> CGFloat {
        max(existing,base + (independent && !nativeBar ? 76 + 16 : 0))
    }
    struct Dock {
        enum Side { case left,right }
        private(set) var side:Side?
        private(set) var lift:CGFloat = 0
        mutating func collapse() { side = .right }
        mutating func restore() { side = nil }
        mutating func place(_ edge:Side,height:CGFloat,in box:Box) {
            guard side != nil,height.isFinite else { return }
            side = edge
            lift = box.clamp(height)
        }
        struct Box:Hashable {
            static let diameter:CGFloat = 48
            let left,right,bottom,maxLift,threshold:CGFloat
            init(size:CGSize,top:CGFloat,bottomInset:CGFloat,leading:CGFloat,trailing:CGFloat,tablet:Bool) {
                let w = max(0,size.width),h = max(0,size.height)
                let usable = max(0,w-leading-trailing)
                let span = tablet ? min(600,usable) : usable
                let center = leading + usable/2
                let half = max(0,span/2 - 12 - Self.diameter/2)
                left = center-half
                right = center+half
                threshold = w*0.25
                // The iPhone tab bar is below the accessory. A regular iPad
                // has its tab strip at the top. Keep both safe areas clear.
                let floor = h-bottomInset-(tablet ? 0 : 76)-16-Self.diameter/2
                let ceiling = top+16+Self.diameter/2
                bottom = max(min(ceiling,h/2),floor)
                maxLift = min(max(160,h*0.55),max(0,bottom-ceiling))
            }
            func clamp(_ height:CGFloat) -> CGFloat {
                min(maxLift,max(0,height.isFinite ? height : 0))
            }
            func point(_ side:Side,lift:CGFloat,x:CGFloat = 0) -> CGPoint {
                let base = side == .right ? right : left
                return CGPoint(x:min(right,max(left,base+x)),y:bottom-clamp(lift))
            }
        }
        struct Drag {
            private var last:CGFloat = 0
            private var dx:CGFloat = 0
            private var lift:CGFloat?
            mutating func update(_ movement:CGSize,origin:CGFloat,in box:Box) {
                guard movement.width.isFinite,movement.height.isFinite else { return }
                // Subtract the incremental movement after clamping so that
                // the very first reverse point moves away from a boundary.
                let from = lift ?? box.clamp(origin)
                lift = box.clamp(from - (movement.height-last))
                last = movement.height
                dx = movement.width
            }
            func point(_ dock:Dock,in box:Box) -> CGPoint {
                box.point(dock.side ?? .right,lift:lift ?? dock.lift,x:dx)
            }
            func finish(_ dock:inout Dock,in box:Box) {
                guard var side = dock.side,let lift else { return }
                if side == .right,dx < -box.threshold { side = .left }
                else if side == .left,dx > box.threshold { side = .right }
                dock.place(side,height:lift,in:box)
            }
        }
    }

    // The bar can survive a stop. It must not own a player, stream, cookies,
    // activation token or detached display. Keep idle bookmarks in memory.
    struct Moment {
        let item:Media
        let position:Int
        let online:Bool
        let playing:Bool
        init?(_ item:Media,clock:Double,duration:Double,online:Bool,playing:Bool) {
            guard VideoUpNext.eligible(item),item.cid > 0,clock.isFinite,clock >= 0,
                  duration.isFinite,duration >= 0 else { return nil }
            self.item = item
            position = OfflineParts.listenPosition(from:item,to:item,seconds:clock,duration:duration)
            self.online = online
            self.playing = playing
        }
    }
    // AudioNowPlayingSession.preferAudioModeReturn belongs to the active
    // listening session, never to a BV, account preference or saved queue.
    enum Origin:Equatable {
        case videoExit,listener,videoToListener
        var preferAudioModeReturn:Bool { self != .videoExit }
    }
    enum Destination:Equatable { case audio,video }
    static func destination(setting:Bool,origin:Origin,bvid:String) -> Destination {
        setting || origin.preferAudioModeReturn || bvid.hasPrefix("local_audio_") ? .audio : .video
    }
    static func listenerOrigin(previous:Session?,scope:HistoryScope,entry:Origin? = nil) -> Origin {
        if let entry,entry.preferAudioModeReturn { return entry }
        if let previous,previous.scope == scope,previous.bookmark == nil,
           previous.origin.preferAudioModeReturn { return previous.origin }
        return .listener
    }
    static func returnTab(_ previous:Int,activity:Bool,history:Bool) -> Int {
        switch previous {
        case 1 where activity:return 1
        case 2 where history:return 2
        case 4,5:return previous
        default:return 0
        }
    }
    struct ListenerVisit:Equatable {
        let id:UUID
        let scope:HistoryScope
        let key:String
    }
    struct Session:Identifiable {
        let id:UUID
        let scope:HistoryScope
        // A nil bookmark follows the current listener's clock, even after
        // resolution changes an entry's CID. A stopped video freezes its CID.
        let bookmark:Moment?
        let origin:Origin
        init(id:UUID,scope:HistoryScope,bookmark:Moment?,origin:Origin? = nil) {
            self.id = id
            self.scope = scope
            self.bookmark = bookmark
            self.origin = origin ?? (bookmark == nil ? .listener : .videoExit)
        }
        func accepts(id expected:UUID,scope current:HistoryScope,user:Int?,locked:Bool) -> Bool {
            !locked && id == expected && scope.accepts(current,loggedIn:user)
        }
    }
    static func activate(enabled:Bool,valid:Bool,live:Bool,miniOrPicture:Bool,navigating:Bool,
                         inAppMini:Bool,stop:Bool) -> Bool {
        enabled && valid && !live && !miniOrPicture && !navigating && (!inAppMini || stop)
    }
    static func visible(enabled:Bool,active:Bool,listenerPage:Bool,window:Bool,otherPlayer:Bool,
                        landscape:Bool,tablet:Bool,conflict:Bool) -> Bool {
        enabled && active && !listenerPage && !window && !otherPlayer &&
            (!landscape || tablet) && !conflict
    }
}
