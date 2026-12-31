// GPL-3.0 · BpxMediaNavigation, ExternalMediaLaunchStore and ExternalMediaPlaybackPolicy.
import Foundation

enum BpxMediaRoutePolicy {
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
