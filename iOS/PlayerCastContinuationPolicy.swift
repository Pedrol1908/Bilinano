// GPL-3.0 · VideoPlayerOverlay.buildCastMediaSourceSignature,
// shouldReloadActiveCastAfterMediaSourceChange and CastPluginPlaybackState.
import Foundation
import CryptoKit

enum PlayerCastContinuationPolicy {
    // Hash the complete addresses, including signed query fields. A host/path
    // comparison alone would miss a newly authorized URL after expiry. Never
    // store reusable media URLs in the continuation or in user defaults.
    private static func digest(_ fields:[String]) -> Data {
        var hash = SHA256()
        for field in fields {
            // Separate fields even if an input contains delimiters.
            hash.update(data:Data("\(field.utf8.count):".utf8))
            hash.update(data:Data(field.utf8))
        }
        return Data(hash.finalize())
    }

    struct Signature:Hashable,Sendable {
        let aid,cid,episode,quality:Int
        private let tracks:Data
        fileprivate let eligible:Bool

        init(media:Media,quality:Int,video:URL,audio:URL?) {
            aid = media.aid
            cid = media.cid
            episode = media.episode
            self.quality = quality
            eligible = media.kind == .video && media.cid > 0 && (media.aid > 0 || media.episode > 0) &&
                media.episodeRestriction == nil && media.interactive != true
            tracks = PlayerCastContinuationPolicy.digest([video.absoluteString,audio?.absoluteString ?? ""])
        }
    }

    struct Context:Hashable,Sendable {
        let scope:HistoryScope
        let detail:UUID
        let session:UUID
        let device:PlayerDLNADevice
    }

    // SsdpCastClient uses a receiver session, but a TV can also change media
    // without replacing its AVTransport endpoint. Never retain its raw URI.
    struct ReceiverTrack:Sendable {
        enum Proof:Equatable,Sendable { case same,legacy,unavailable,replaced }
        private let identity:Data
        private var requiresURI = false
        private var lastReply:ContinuousClock.Instant?
        private static func fingerprint(_ url:URL) -> Data? {
            guard url.absoluteString.utf8.count <= 16_384,
                  let components = URLComponents(url:url,resolvingAgainstBaseURL:false),
                  let scheme = components.scheme?.lowercased(),scheme == "https" || scheme == "http",
                  let host = components.host?.lowercased(),!host.isEmpty,
                  components.user == nil,components.password == nil,components.fragment == nil,
                  !components.percentEncodedPath.isEmpty else { return nil }
            let port = components.port ?? (scheme == "https" ? 443 : 80)
            guard (1...65535).contains(port) else { return nil }
            // Preserve content and part selectors on a shared endpoint.
            // Short-lived delivery signatures can change on the same media.
            let names:Set<String> = ["aid","avid","bvid","cid","ep_id","episode_id","p"]
            let selectors = (components.queryItems ?? []).compactMap { item -> String? in
                let name = item.name.lowercased()
                guard names.contains(name) else { return nil }
                return name + "=" + (item.value ?? "")
            }.sorted()
            return PlayerCastContinuationPolicy.digest(
                [scheme,host,String(port),components.percentEncodedPath] + selectors)
        }
        init?(_ url:URL) {
            guard let identity = Self.fingerprint(url) else { return nil }
            self.identity = identity
        }
        func matches(_ raw:String?) -> Bool {
            guard let raw,let url = URL(string:raw) else { return false }
            return Self.fingerprint(url) == identity
        }
        // SetAVTransportURI alone does not retire a previous relay. Play
        // can fail with either the old or the new media still on the TV.
        enum Replacement:Equatable,Sendable { case adopt,keepPrevious,unconfirmed,detach }
        func replacement(of previous:Self,uri:String?,acknowledged:Bool) -> Replacement {
            guard let uri,let url = URL(string:uri),let current = Self.fingerprint(url) else {
                return .unconfirmed
            }
            if current == identity && (acknowledged || current != previous.identity) { return .adopt }
            return current == previous.identity ? .keepPrevious : .detach
        }
        mutating func observe(uri:String?,received:Bool,now:ContinuousClock.Instant = ContinuousClock().now) -> Proof {
            guard received else { requiresURI = true; return .unavailable }
            // ContinuousClock includes device sleep. Even if no poll ran
            // during suspension, a 30 s gap breaks legacy continuity.
            if let lastReply,now >= lastReply.advanced(by:.seconds(30)) { requiresURI = true }
            lastReply = now
            let raw = uri?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            if raw.isEmpty || raw.uppercased() == "NOT_IMPLEMENTED" {
                // Legacy renderers may still accept manual controls during
                // an uninterrupted session. They never supply a return time.
                return requiresURI ? .unavailable : .legacy
            }
            requiresURI = true
            guard let url = URL(string:raw),let current = Self.fingerprint(url) else { return .unavailable }
            return current == identity ? .same : .replaced
        }
        static func canReturn(state:String?,failed:Bool) -> Bool {
            !failed && (state == "PLAYING" || state == "PAUSED_PLAYBACK")
        }
        struct Transfer:Equatable,Sendable {
            let position:Double
            let autoplay:Bool
        }
        // The outgoing TV can be paused or scrubbed with its own remote
        // while we resolve the new URL. Never move from a cached snapshot.
        static func transfer(transport:PlayerDLNAProtocol.Reply?,confirmed:Double?,duration:Double) -> Transfer? {
            guard let transport,canReturn(state:transport.state,failed:transport.failed),
                  let position = returnPosition(confirmed,duration:duration) else { return nil }
            return Transfer(position:position,autoplay:transport.state == "PLAYING")
        }
        static func returnPosition(_ value:Double?,duration:Double) -> Double? {
            guard let value,value.isFinite,value >= 0,duration.isFinite,duration > 0,
                  duration <= 31_536_000,value < duration else { return nil }
            return value
        }
    }

    struct Destination:Hashable,Sendable {
        private let identity:Data

        init(url:URL) {
            identity = PlayerCastContinuationPolicy.digest(["direct",url.absoluteString])
        }

        // A new relay has a new local port and private route. Compare the
        // selected resources before opening a second listener. Include the
        // same metadata that PlayerCastRelayPolicy writes to the MPD.
        init(source:PlayerCastRelayPolicy.Source) {
            switch source {
            case .single(let url):
                identity = PlayerCastContinuationPolicy.digest(["single",url.absoluteString])
            case .dash(let pair):
                var fields = ["dash",String(pair.durationMS),String(pair.minBufferTimeMS)]
                fields += Self.fields(pair.video,video:true)
                fields += Self.fields(pair.audio,video:false)
                identity = PlayerCastContinuationPolicy.digest(fields)
            }
        }

        private static func fields(_ track:PlayerCastRoutePolicy.Track,video:Bool) -> [String] {
            var values = [track.url.absoluteString,String(track.id),String(track.bandwidth),
                          track.codec,track.mimeType,track.indexRange ?? ""]
            if track.indexRange != nil { values.append(track.initialization ?? "") }
            if video { values += [String(track.width),String(track.height),track.frameRate] }
            return values
        }
    }

    // A local player may still be playing while a TV accepts the URI.
    // Bind the right to pause to the original tracks and output, not the sheet.
    struct Handoff:Equatable,Sendable {
        struct Owner:Equatable,Sendable {
            let scope:HistoryScope
            let detail,iteration,pair,route:UUID
            let player,item:ObjectIdentifier
            let audio:ObjectIdentifier?
            let key:String
            let aid,cid,episode,quality:Int
            let seek:UInt
        }
        enum Decision:Equatable,Sendable { case wait,discard,pauseLocal }
        let request:UUID
        let owner:Owner

        func decision(current:Owner?,accepted:UUID?,active:Bool,busy:Bool,
                      playing:Bool,googleSession:Bool) -> Decision {
            guard current == owner else { return .discard }
            guard active else { return busy && accepted == nil ? .wait : .discard }
            guard accepted == request else { return .discard }
            // Google publishes an active receiver only after Load and its
            // matching snapshot. DLNA publishes earlier, at SetAVTransportURI.
            // A DLNA transition or a URI alone is not proof of Play.
            return playing || googleSession ? .pauseLocal : .wait
        }
    }

    // The selection is captured before the confirmation dialog. A late
    // approval cannot turn an ordinary cast into a swap, or vice versa.
    struct Selection:Equatable,Sendable {
        enum Purpose:Equatable,Sendable { case connect,move,reload }
        let owner:Handoff.Owner
        let previous:Context?
        let command:UUID
        let purpose:Purpose

        func accepts(_ next:PlayerDLNADevice) -> Bool {
            switch purpose {
            case .connect:return previous == nil
            case .reload:return previous?.device == next
            case .move:
                guard let old = previous?.device,old.googleRoute == nil,next.googleRoute == nil else { return false }
                return !old.sameRenderer(as:next)
            }
        }
        func start(local:Double,total:Double,remote:Double?,sameVideo:Bool) -> Double {
            let candidate = previous == nil ? local : (sameVideo ? remote ?? local : local)
            guard candidate.isFinite,candidate >= 0,candidate <= 31_536_000 else { return 0 }
            return total.isFinite && total > 0 && candidate >= total - 0.2 ? 0 : candidate
        }
    }

    struct Stop:Equatable,Sendable {
        let session:UUID
        let position:Double?
    }
    struct Return:Equatable,Sendable {
        let session:UUID
        let owner:Handoff.Owner
        let intent:UInt
        func destination(_ stop:Stop?,current:Handoff.Owner?,intent:UInt,localActive:Bool,
                         receiverActive:Bool,duration:Double) -> Double? {
            guard current == owner,self.intent == intent,!localActive,!receiverActive,
                  let stop,stop.session == session,let value = stop.position,
                  duration.isFinite,duration > 0,value.isFinite,value >= 0,value < duration else { return nil }
            return value
        }
    }
    enum Action:Equatable,Sendable {
        case ignore
        case update
        case recast(start:Double,autoplay:Bool)
    }

    // Install the first state only after a successful, active cast. On a
    // failed replacement the last acknowledged state remains unchanged.
    struct State:Hashable,Sendable {
        let context:Context
        let signature:Signature
        let destination:Destination

        func shouldReload(context next:Context?,signature incoming:Signature?,active:Bool) -> Bool {
            guard active,let next,next == context,signature.eligible,
                  let incoming,incoming.eligible else { return false }
            return incoming != signature
        }

        // Call again with the latest context after asynchronous resolution.
        // The caller must also discard stale tasks if the captured signature
        // or the previously acknowledged state has changed during the await.
        func plan(context next:Context?,signature incoming:Signature?,active:Bool,
                  destination resolved:Destination,position:Double,playing:Bool) -> Action {
            guard shouldReload(context:next,signature:incoming,active:active) else { return .ignore }
            if destination == resolved {
                // Changing only the signed tracks or quality may keep the
                // destination. A shared URL cannot prove a different CID.
                guard let incoming,signature.aid == incoming.aid,signature.cid == incoming.cid,
                      signature.episode == incoming.episode else { return .ignore }
                return .update
            }
            // Match the TV's current clock and pause intent, including when
            // switching parts. The local AVPlayer was paused on connection.
            let start = position.isFinite && position > 0 && position <= 31_536_000 ? position : 0
            return .recast(start:start,autoplay:playing)
        }
    }
}
