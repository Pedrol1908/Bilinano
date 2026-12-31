// GPL-3.0 · BpxModels, BpxExternalMediaStore, ExternalMediaPlaybackPolicy.
import Foundation
import CryptoKit

struct ExternalMediaRoute:Sendable,Equatable {
    let title:String
    let url:URL
    var userAgent:String = ""
    var audio:URL? = nil
    var live = false
    var expiresAtMs:Int64? = nil
    // BPX stream metadata is kept in memory only. Generated row titles
    // and array offsets are not stable identities across resolutions.
    var streamID = ""
    var quality = ""
    var sourceTitle = ""
    var endpoints:[URL] { [url,audio].compactMap { $0 } }
    var hosts:[String] {
        var seen = Set<String>()
        return endpoints.compactMap { $0.host?.lowercased() }.filter { seen.insert($0).inserted }
    }
    var valid:Bool {
        endpoints.allSatisfy { BpxMenuPolicy.mediaURL($0.absoluteString) == $0 } &&
            userAgent.utf8.count <= 512 && userAgent.rangeOfCharacter(from:.controlCharacters) == nil
    }
    func expired(_ time:Date = .now) -> Bool {
        guard let expiresAtMs,expiresAtMs > 0 else { return false }
        return Double(expiresAtMs) <= time.timeIntervalSince1970*1000
    }
}

struct ExternalMediaEntry:Sendable {
    let provider,id,title,subtitle:String
    let live:Bool
    let streams:[ExternalMediaRoute]
    var tracks = Wire()
    var preferred = 0
    var resolver:Wire? = nil
    var identity:String { ExternalMediaPolicy.key(provider,id) }
    func initialRoute(now:Date = .now) -> Int? {
        func available(_ index:Int) -> Bool {
            streams.indices.contains(index) && streams[index].valid && !streams[index].expired(now)
        }
        return available(preferred) ? preferred : streams.indices.first(where:available)
    }
    // Legacy BiliPaiPlugin and the BPX resolve result share the same
    // controls. Legacy modules retain their own narrower host permissions.
    static func module(_ raw:Wire,provider:String,legacy:Bool = true) -> Self? {
        let title = raw["title"].text.trimmed
        let identifier = raw.first("id","mediaId").trimmed
        guard !provider.isEmpty,!identifier.isEmpty else { return nil }
        let defaultIndex = raw["defaultStreamIndex"].int
        var lines = [ExternalMediaRoute](),preferred = 0
        func media(_ text:String) -> URL? {
            if legacy,PaiScript.playable(text) == nil { return nil }
            return BpxMenuPolicy.mediaURL(text)
        }
        func append(_ link:String,_ row:Wire,_ name:String,selected:Bool,direct:Bool = false) {
            let sound = row["audioUrl"].text.trimmed
            guard let picture = media(link),sound.isEmpty || media(sound) != nil else { return }
            let quality = direct ? "" : row["quality"].text.trimmed
            let label = direct ? "" : row["title"].text.trimmed
            let title = label.or(quality).or(name)
            let route = ExternalMediaRoute(title:String(title.prefix(100)),url:picture,
                userAgent:row["headers"].first("User-Agent","user-agent","User-agent"),
                audio:sound.isEmpty ? nil : media(sound),live:row["isLive"].yes,expiresAtMs:Int64(row["expiresAtMs"].text),
                streamID:direct ? "" : row["id"].text.trimmed,quality:quality,sourceTitle:label)
            guard route.valid else { return }
            if let index = lines.firstIndex(where:{ old in
                old.url == route.url && old.audio == route.audio && (legacy || old == route)
            }) {
                if selected { preferred = index }
                return
            }
            if selected { preferred = lines.count }
            lines.append(route)
        }
        append(raw["videoUrl"].text,raw,"默认线路",selected:false,direct:true)
        for (index,stream) in raw["streams"].list.enumerated() {
            append(stream["url"].text,stream,stream["title"].text.or("线路 \(index+1)"),
                   selected:index == defaultIndex && (raw["defaultStreamIndex"].exists || lines.isEmpty))
        }
        guard !lines.isEmpty else { return nil }
        return .init(provider:provider,id:identifier,title:title.or("未命名媒体"),
                     subtitle:raw.first("subtitle","description"),live:raw["isLive"].yes ||
                     raw.first("mediaKind","type").lowercased() == "live",
                     streams:lines,tracks:raw,preferred:preferred)
    }
}

enum ExternalMediaPolicy {
    struct Group:Sendable {
        let title:String
        let episodes:[ExternalMediaEntry]
    }

    // One group is one queue. A season's last episode must not switch to a
    // different season or another provider. Some older JS rows omit child IDs.
    static func groups(_ parent:Wire,provider:String,legacy:Bool = true) -> [Group] {
        var result = [Group]()
        if let standalone = ExternalMediaEntry.module(parent,provider:provider,legacy:legacy) {
            result.append(Group(title:"播放",episodes:[standalone]))
        }
        let name = parent["title"].text.trimmed
        let root = parent.first("id","mediaId").or(name)
        let live = parent["isLive"].yes || parent.first("mediaKind","type").lowercased() == "live"
        func group(_ children:[Wire],namespace:String,title:String) {
            let parentID = key(root,namespace)
            var items = [ExternalMediaEntry]()
            var seen = Set<String>()
            for (index,child) in children.enumerated() {
                guard var fields = child.valueMap else { continue }
                let childID = child.first("id","mediaId").trimmed
                let identifier = key(parentID,childID.isEmpty ? "position:\(index)" : "id:" + childID)
                let episode = child["title"].text.trimmed.or("第 \(index+1) 集")
                fields["id"] = identifier
                fields["title"] = name.isEmpty || episode.contains(name) ? episode : "\(name) · \(episode)"
                fields["isLive"] = live || child["isLive"].yes
                if child.first("subtitle","description").isEmpty { fields["subtitle"] = parent["subtitle"].text }
                if let row = ExternalMediaEntry.module(Wire(fields),provider:provider,legacy:legacy),
                   seen.insert(identifier).inserted { items.append(row) }
            }
            if !items.isEmpty { result.append(Group(title:title,episodes:items)) }
        }
        group(parent["childItems"].list,namespace:"children",title:"分集")
        for (index,row) in parent["groups"].list.enumerated() {
            let id = row["id"].text.trimmed
            group(row["episodes"].list,namespace:id.isEmpty ? "group:\(index)" : "group-id:" + id,
                  title:row["title"].text.trimmed.or("选集 \(index+1)"))
        }
        return result
    }

    static let speeds:[Float] = [0.5,0.75,1,1.25,1.5,2,3]
    static func key(_ provider:String,_ id:String) -> String {
        // A module may use a signed address as its item id. Never persist
        // this value, a title, a provider name or an unredacted address.
        let bytes = Data("\(provider.utf8.count):\(provider)\(id)".utf8)
        return SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
    }
    static func next(count:Int,current:Int,live:Bool) -> Int? {
        guard !live,count > 1,current >= 0,current < count-1 else { return nil }
        return current+1
    }
    // ExternalNativePlayerOverlay. Like the inline list, the full-window
    // menu never offers a second favorite store to IPTV or private playback.
    struct Window:Equatable {
        let visit:UUID
        let identity:String
        let live:Bool
        let count:Int
        let canFavorite:Bool
        init(visit:UUID,entry:ExternalMediaEntry,live:Bool,count:Int,hidden:Bool) {
            self.visit = visit
            identity = entry.identity
            self.live = live
            self.count = count
            canFavorite = !hidden && !entry.provider.hasPrefix("IPTV · ")
        }
        func accepts(_ current:Self?,active:Bool,choosing:Bool) -> Bool {
            self == current && active && !choosing
        }
    }
    static func kept(_ seconds:Double,duration:Double,live:Bool) -> Double? {
        guard !live,seconds.isFinite,seconds >= 5,
              !duration.isFinite || duration <= 0 || seconds/duration < 0.95 else { return nil }
        return seconds
    }
    // ExternalMediaPlayerScreen only consumes saved progress on entry.
    // A fresh route in the same episode resumes the actual playhead,
    // including an intentional seek to zero or an in-flight start seek.
    struct Handoff:Equatable {
        let seconds:Double
        let autoplay:Bool
        init(same:Bool,wasLive:Bool,live:Bool,ended:Bool,position:Double,saved:Double?,playing:Bool) {
            let continuing = same && !ended
            autoplay = !continuing || playing
            let target:Double
            if live || (same && (wasLive || ended)) { target = 0 }
            else if continuing { target = position }
            else { target = saved ?? 0 }
            seconds = Self.valid(target) ? target : 0
        }
        static func valid(_ value:Double) -> Bool {
            value.isFinite && value >= 0 && value < Double(Int64.max)/600
        }
        static func fits(_ target:Double,duration:Double) -> Bool {
            valid(target) && (!duration.isFinite || duration <= 0 || target < duration)
        }
    }
    struct Shelf:Codable,Equatable {
        struct Record:Codable,Equatable {
            let provider,key:String
            let seconds:Double
        }
        private(set) var history:[Record] = []
        private(set) var favorites:[Record] = []
        func resume(_ media:ExternalMediaEntry) -> Double? {
            guard !media.live else { return nil }
            let key = media.identity
            return history.first { $0.key == key && $0.seconds >= 5 && $0.seconds.isFinite }?.seconds
        }
        mutating func remember(_ media:ExternalMediaEntry,seconds:Double,duration:Double) {
            let key = media.identity
            history.removeAll { $0.key == key }
            guard let kept = ExternalMediaPolicy.kept(seconds,duration:duration,live:media.live) else { return }
            history.insert(.init(provider:ExternalMediaPolicy.key(media.provider,""),key:key,seconds:kept),at:0)
            history = Array(history.prefix(200))
        }
        func favorite(_ media:ExternalMediaEntry) -> Bool {
            let key = media.identity
            return favorites.contains { $0.key == key }
        }
        mutating func toggle(_ media:ExternalMediaEntry) {
            let key = media.identity
            if favorite(media) { favorites.removeAll { $0.key == key }; return }
            favorites.insert(.init(provider:ExternalMediaPolicy.key(media.provider,""),key:key,seconds:0),at:0)
            favorites = Array(favorites.prefix(200))
        }
        mutating func remove(provider:String) {
            let key = ExternalMediaPolicy.key(provider,"")
            favorites.removeAll { $0.provider == key }
            history.removeAll { $0.provider == key }
        }
        // Replace in place so an imported resume does not reorder recent
        // playback. Preflight both lists before publishing either one.
        mutating func move(_ selected:[BpxMediaUpgradePolicy.Match],remember:Bool) throws {
            typealias Match = BpxMediaUpgradePolicy.Match
            let stale = Failure("旧记录或当前收藏已变化，请重新选择。")
            guard !selected.isEmpty,selected.count <= 400,
                  Set(selected.map(\.id)).count == selected.count else { throw stale }
            func replacing(_ records:[Record],kind:Match.Kind) throws -> [Record] {
                var updated = records
                for row in selected where row.id.kind == kind {
                    guard kind != .history || remember,row.old.key == row.id.key,
                          row.old.seconds == row.updated.seconds,row.old.provider != row.updated.provider,
                          !updated.contains(where:{ $0.key == row.updated.key }),
                          let index = updated.firstIndex(of:row.old),
                          updated.filter({ $0.key == row.old.key }).count == 1 else { throw stale }
                    updated[index] = row.updated
                }
                return updated
            }
            let saved = try replacing(favorites,kind:.favorite)
            let progress = try replacing(history,kind:.history)
            favorites = saved
            history = progress
        }
    }
}
