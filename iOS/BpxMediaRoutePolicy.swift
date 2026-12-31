// GPL-3.0 · BpxMediaNavigation, ExternalMediaLaunchStore and ExternalMediaPlaybackPolicy.
import Foundation

enum BpxMediaRoutePolicy {
    // The upstream resolver supplies a fresh defaultStreamIndex. Only an
    // explicit tap on a stream row establishes a preference for this one
    // playlist item. Never keep old signed audio/video URLs as a fallback.
    struct Selection:Equatable,Sendable {
        let media:String
        let streamID,quality,title:String
        let split,live:Bool
        init?(_ entry:ExternalMediaEntry,index:Int) {
            guard entry.streams.indices.contains(index) else { return nil }
            let route = entry.streams[index]
            media = entry.identity
            streamID = route.streamID == "default" ? "" : route.streamID
            quality = route.quality
            title = route.sourceTitle == "默认线路" ? "" : route.sourceTitle
            split = route.audio != nil
            live = entry.live || route.live
        }
        // A replacement must be unique. Do not guess an index if a
        // provider rotates IDs, drops the sound track or repeats labels.
        func match(_ entry:ExternalMediaEntry,now:Date = .now) -> Int? {
            guard media == entry.identity,!streamID.isEmpty || !quality.isEmpty || !title.isEmpty else { return nil }
            var candidates = entry.streams.indices.filter { index in
                let route = entry.streams[index]
                guard route.valid,!route.expired(now),(route.audio != nil) == split,
                      (entry.live || route.live) == live else { return false }
                if !streamID.isEmpty,route.streamID != streamID { return false }
                if !quality.isEmpty,route.quality != quality { return false }
                if streamID.isEmpty,!title.isEmpty,route.sourceTitle != title { return false }
                return true
            }
            if candidates.count > 1,!title.isEmpty {
                candidates.removeAll { entry.streams[$0].sourceTitle != title }
            }
            return candidates.count == 1 ? candidates.first : nil
        }
    }

    // The in-player switch is temporary. Keep only a position within the
    // current immutable result and the metadata needed to match a new one.
    // The previous signed video/audio addresses must never be replayed.
    struct Previous:Sendable {
        private let selection:Selection
        private let inventory:UUID
        private let index:Int
        init?(_ entry:ExternalMediaEntry,index:Int,inventory:UUID,advanced:Bool) {
            guard advanced,let saved = Selection(entry,index:index) else { return nil }
            selection = saved
            self.inventory = inventory
            self.index = index
        }
        func available(in entry:ExternalMediaEntry,inventory:UUID,now:Date = .now) -> Int? {
            guard selection.media == entry.identity else { return nil }
            guard self.inventory == inventory else { return selection.match(entry,now:now) }
            guard entry.streams.indices.contains(index),entry.streams[index].valid,
                  !entry.streams[index].expired(now) else { return nil }
            return index
        }
    }
    static func alternate(_ entry:ExternalMediaEntry,from index:Int,now:Date = .now) -> Int? {
        let routes = entry.streams
        guard routes.indices.contains(index),routes.count > 1 else { return nil }
        let old = routes[index]
        for offset in 1..<routes.count {
            let next = (index+offset) % routes.count
            let route = routes[next]
            guard route.valid,!route.expired(now),
                  route.url != old.url || route.audio != old.audio || route.userAgent != old.userAgent else { continue }
            return next
        }
        return nil
    }

    static func groups(_ item:Wire,source:BpxMediaSource) -> [ExternalMediaPolicy.Group] {
        let canResolve = source.mounts.contains { $0.slot == "media.resolve" }
        let identifier = item.first("id","detailId","mediaId","title")
        let live = item["isLive"].yes || item["mediaKind"].text == "live"
        func entry(_ row:Wire,group:String?,index:Int) -> ExternalMediaEntry? {
            guard var fields = row.valueMap else { return nil }
            let title = row["title"].text.trimmed
            let parent = item["title"].text.trimmed
            let mediaID = row.first("mediaId","id").trimmed
            let episode = row["id"].text.trimmed
            let id:String
            if let group {
                let key = ExternalMediaPolicy.key(identifier,group)
                id = ExternalMediaPolicy.key(key,row.first("id","mediaId").or("index:\(index)"))
            } else { id = row.first("mediaId","id","title") }
            guard !id.isEmpty,!title.isEmpty else { return nil }
            let name = group != nil && !parent.isEmpty && !title.contains(parent) ? parent + " · " + title : title
            let subtitle = row["epgNow"].text.or(row["subtitle"].text).or(item["subtitle"].text)
            let kind = row["mediaKind"].text.or(item["mediaKind"].text)
            let isLive = live || row["isLive"].yes || kind == "live"
            fields["id"] = id
            fields["title"] = name
            fields["isLive"] = isLive
            fields["subtitle"] = subtitle
            var result = ExternalMediaEntry.module(Wire(fields),provider:source.provider,legacy:false)
            let playable = group != nil || row["playable"].yes ||
                (!row["mediaId"].text.isEmpty && row["detailId"].text.isEmpty) || result != nil
            if canResolve,playable,!mediaID.isEmpty {
                var meta = (item["meta"].valueMap as? [String:String]) ?? [:]
                if let child = row["meta"].valueMap as? [String:String] { meta.merge(child) { _,new in new } }
                var context:[String:Any] = ["mediaId":mediaID,"itemTitle":name,"isLive":isLive,"meta":meta]
                if !kind.isEmpty { context["mediaKind"] = kind }
                if group != nil,!episode.isEmpty { context["episodeId"] = episode }
                if result == nil {
                    result = ExternalMediaEntry(provider:source.provider,id:id,title:name,subtitle:subtitle,
                                                live:isLive,streams:[])
                }
                result?.resolver = Wire(context)
            }
            return result
        }
        var groups:[ExternalMediaPolicy.Group] = []
        if let direct = entry(item,group:nil,index:0) { groups.append(.init(title:"播放",episodes:[direct])) }
        for (i,group) in item["groups"].list.enumerated() {
            let key = group["id"].text.or("group:\(i)")
            let episodes = group["episodes"].list.enumerated().compactMap { entry($1,group:key,index:$0) }
            if !episodes.isEmpty { groups.append(.init(title:group["title"].text.or("选集 \(i+1)"),episodes:episodes)) }
        }
        return groups
    }

    static func resolved(_ payload:Wire,for item:ExternalMediaEntry) throws -> ExternalMediaEntry {
        guard item.resolver != nil,var raw = payload.valueMap else { throw Failure("来源没有提供可用线路") }
        raw["id"] = item.id
        raw["title"] = payload["title"].text.trimmed.or(item.title)
        raw["subtitle"] = payload["subtitle"].text.or(item.subtitle)
        raw["isLive"] = item.live || payload["isLive"].yes
        // The resolver's contract only accepts streams. A legacy videoUrl
        // must not be able to take priority over the validated selection.
        raw.removeValue(forKey:"videoUrl")
        guard var entry = ExternalMediaEntry.module(Wire(raw),provider:item.provider,legacy:false) else {
            throw Failure("解析结果中没有可用线路")
        }
        entry.resolver = item.resolver
        return entry
    }
    static func retry(_ media:ExternalMediaEntry,attempts:Int) -> Bool {
        media.resolver != nil && (0..<2).contains(attempts)
    }
}
