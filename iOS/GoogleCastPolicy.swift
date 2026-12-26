// GPL-3.0 · GoogleCastRouteManager, GoogleCastRoutePolicy,
// Media3CastPlaybackController and CastPluginApi (BiliPai 697).
import Foundation

enum GoogleCastPolicy {
    static let scanMS = 8_000
    static let timeoutMS = 10_000
    static let pollMS = 100
    static let syncMS = 1_000

    struct Route:Identifiable,Hashable,Sendable {
        let id:String
        let name:String
        let description:String?

        init(id:String,name:String,description:String? = nil) {
            self.id = id
            self.name = name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? "Unknown Device" : name
            self.description = description
        }
    }

    static func route(id:String,name:String,description:String? = nil,
                      isDefaultOrBluetooth:Bool,supportsCast:Bool) -> Route? {
        guard supportsCast,!isDefaultOrBluetooth,
              !id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        return Route(id:id,name:name,description:description)
    }

    // Discovery callbacks can repeat a receiver. Keep the first occurrence
    // in discovery order. Permission loss must empty even the cached list.
    static func routes(_ input:[Route],permitted:Bool = true) -> [Route] {
        guard permitted else { return [] }
        var seen = Set<String>()
        return input.filter {
            !$0.id.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && seen.insert($0.id).inserted
        }
    }

    // The player resolves the authorized TV URL or local manifest through
    // PlayerCastRoutePolicy and PlayerCastRelay before constructing a request.
    // Preserve the complete URL, including the relay's private path.
    struct Request:Equatable,Sendable {
        let url:URL
        let title:String
        let creator:String
        let contentType:String
        let startMS:Int
        let autoplay:Bool
        var subtitle:String? { creator.isEmpty ? nil : creator }

        init(url:URL,title:String,creator:String = "",contentType:String = "video/mp4",
             startMS:Int = 0,autoplay:Bool = true) {
            self.url = url
            let label = title.trimmingCharacters(in:.whitespacesAndNewlines)
            self.title = label.isEmpty ? "BiliPai Video" : label
            self.creator = creator.trimmingCharacters(in:.whitespacesAndNewlines)
            let mime = contentType.trimmingCharacters(in:.whitespacesAndNewlines)
            self.contentType = mime.isEmpty ? "video/mp4" : mime
            self.startMS = max(0,startMS)
            self.autoplay = autoplay
        }
    }

    static func waiting(ready:Bool,elapsedMS:Int) -> Bool {
        !ready && elapsedMS < timeoutMS
    }

    // Every successful load receives a fresh local control ID, including
    // reloads on the same receiver. The SDK session and device IDs must
    // both belong to the current receiver at the point of use.
    struct Session:Hashable,Sendable {
        let id:UUID
        let routeID:String
        let remoteID:String

        init(id:UUID = UUID(),routeID:String,remoteID:String) {
            self.id = id
            self.routeID = routeID
            self.remoteID = remoteID
        }

        func matches(routeID:String,remoteID:String,connected:Bool) -> Bool {
            connected && self.routeID == routeID && self.remoteID == remoteID &&
                !routeID.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                !remoteID.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
    }

    enum Command:Equatable,Sendable {
        case play,pause,seek(Int),stop
    }

    static func command(_ action:Command,session:Session,expected:UUID,routeID:String,
                        remoteID:String,connected:Bool) -> Command? {
        guard session.id == expected,
              session.matches(routeID:routeID,remoteID:remoteID,connected:connected) else { return nil }
        if case .seek(let position) = action { return .seek(max(0,position)) }
        return action
    }

    enum Phase:Equatable,Sendable { case idle,buffering,ready,ended }

    struct State:Equatable,Sendable {
        var active = false
        var playing = false
        var buffering = false
        var canSeek = true
        var positionMS = 0
        var durationMS = 0
        var bufferedMS = 0
        var deviceLabel = ""
        var title = ""
        var sessionID:UUID?
    }

    static func state(session:Session,routeID:String,remoteID:String,connected:Bool,hasItem:Bool,
                      phase:Phase,playing:Bool,positionMS:Int,durationMS:Int,bufferedMS:Int,
                      seekable:Bool,deviceLabel:String,title:String) -> State {
        // A receiver can retain stale now-playing information after disconnect.
        // Never switch the local player to remote controls on that basis.
        guard session.matches(routeID:routeID,remoteID:remoteID,connected:connected) else { return State() }
        let duration = max(0,durationMS)
        return State(active:hasItem || phase != .idle,playing:playing,buffering:phase == .buffering,
                     canSeek:seekable || duration > 0,positionMS:max(0,positionMS),
                     durationMS:duration,bufferedMS:max(0,bufferedMS),
                     deviceLabel:deviceLabel,title:title,sessionID:session.id)
    }
}
