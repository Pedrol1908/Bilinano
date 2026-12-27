// GPL-3.0 · NearbyReceiveStageOverlay, NearbyFlightMotion and NearbyHandoffRuntime.
import Foundation

enum NearbyStagePolicy {
    static let incomingMS = 520
    static let acceptMS = 210
    static let rejectMS = 220
    enum Exit:Equatable { case accept,reject }
    struct Choice:Equatable {
        var listen:Bool
        var sync = false
        init(_ video:NearbyPolicy.Video) { listen = video.mediaType == "video" && video.audioOnly }
        func canSync(_ video:NearbyPolicy.Video,local:Bool) -> Bool {
            guard let preference = video.danmakuEnabled else { return false }
            return !(video.mediaType == "video" && listen) && preference != local
        }
        func answer(_ video:NearbyPolicy.Video,local:Bool) -> Self {
            var result = self
            result.listen = video.mediaType == "video" && listen
            result.sync = sync && canSync(video,local:local)
            return result
        }
    }
    struct Reply:Equatable {
        let id:UUID
        let exit:Exit
        let replaces:Bool
        let choice:Choice
        func allows(current:UUID?,replaces:Bool) -> Bool {
            current == id && (exit == .reject || self.replaces || !replaces)
        }
    }
    struct Layout:Equatable {
        let compact:Bool
        let cardWidth,travel:Double
        init(width:Double,height:Double,largeType:Bool = false) {
            let w = width.isFinite ? max(0,width) : 0
            let h = height.isFinite ? max(0,height) : 0
            compact = h < 520 || w < 340 || largeType
            cardWidth = max(0,min(compact ? 360 : 430,w-40))
            travel = max(220,h*0.46)
        }
    }
    static func drag(_ dy:Double) -> Double {
        guard dy.isFinite else { return 0 }
        let limit = 84.0*1.65,soft = limit*0.62
        guard abs(dy) > soft else { return dy }
        let remaining = limit-soft
        let eased = soft+remaining*(1-1/(1+(abs(dy)-soft)/remaining))
        return dy < 0 ? -eased : eased
    }
    // Both vertical directions return the offer, matching the original
    // detectVerticalDragGestures. A horizontal scroll never answers it.
    static func reject(dx:Double,dy:Double,velocity:Double) -> Bool {
        guard dx.isFinite,dy.isFinite,velocity.isFinite,abs(dy) > abs(dx) else { return false }
        let distance = abs(drag(dy))
        return distance >= 84 || (distance >= 28 && abs(velocity) >= 750)
    }
    static func closeBanner(dx:Double,dy:Double) -> Bool {
        dx.isFinite && dy.isFinite && dy <= -36 && abs(dx) < -dy
    }
    struct Pose:Equatable {
        var y = 0.0,scale = 1.0,alpha = 1.0,tilt = 0.0,blur = 0.0,ring = 0.0
    }
    // A pending request stays at the clear central hold until it is answered.
    // Only an actual accept can start the expansion and disappearance.
    static func pose(progress:Double,travel:Double,dragY:Double,exit:Exit?,out:Double,reduced:Bool) -> Pose {
        guard !reduced,progress.isFinite,travel.isFinite,dragY.isFinite,out.isFinite else { return Pose() }
        let p = max(0,min(1,progress)),e = max(0,min(1,out))
        if exit == .accept { return Pose(scale:1+0.08*e,alpha:1-e) }
        if exit == .reject {
            let square = e*e
            return Pose(y:dragY+(-travel-dragY)*square,scale:1-0.52*square,alpha:1-e,tilt:10*square)
        }
        let t = min(1,p/0.6),x = t-1
        let falling = (1-t)*(1-t)*(1-t)
        let settled = 1+1.85*x*x*x+0.85*x*x
        let ratio = min(1,abs(dragY)/(84*2.2))
        let reveal = 1-min(1,t*1.7)
        return Pose(y:-travel*falling+dragY*0.72,
                    scale:(0.36+0.64*settled)*(1-ratio*0.12),
                    alpha:(1-0.82*reveal*reveal*reveal)*(1-ratio*0.35),
                    tilt:-14*falling+(dragY < 0 ? ratio*6 : 0),
                    blur:falling*0.82,ring:max(0,sin(Double.pi*falling))*0.8)
    }
    struct Offer:Identifiable,Equatable {
        let peer:NearbyPolicy.Peer
        let video:NearbyPolicy.Video
        var id:String { peer.pin + ":" + video.key }
    }
    static func offer(peers:[NearbyPolicy.Peer],online:Set<String>,remote:[String:NearbyPolicy.Video],
                      received:[String:TimeInterval],local:NearbyPolicy.Video?,dismissed:Set<String>) -> Offer? {
        var best:Offer?
        for peer in peers {
            guard online.contains(peer.pin),peer.valid,let video = remote[peer.pin],video.valid,
                  video.key != local?.key else { continue }
            let candidate = Offer(peer:peer,video:video)
            guard !dismissed.contains(candidate.id) else { continue }
            if let best {
                if video.playing != best.video.playing {
                    if !video.playing { continue }
                } else if (received[peer.pin] ?? 0) <= (received[best.peer.pin] ?? 0) { continue }
            }
            best = candidate
        }
        return best
    }
}
