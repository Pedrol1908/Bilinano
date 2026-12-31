// GPL-3.0 · DownloadSponsorSnapshot, OfflineSponsorPlayback and LocalSponsorDetector.
import Foundation
import CryptoKit

enum OfflineSponsorPolicy {
    static let file = "sponsor.json"
    static let limit = 1_048_576
    private struct Snapshot:Codable {
        let version:Int
        let bvid:String
        let cid:Int
        let source:Data
        let rows:[Row]
    }
    private struct Row:Codable {
        let start:Double
        let end:Double
        let category:String
        let action:String
        let uuid:String
        let locked:Int
        let votes:Int

        func segment() -> SponsorSegment? {
            guard uuid.utf8.count <= 512,
                  let info = SponsorBlock.category(category),info.actions.contains(action),
                  SponsorBlockContribution.ms(start) != nil,SponsorBlockContribution.ms(end) != nil,
                  end > start || (action == "poi" && end == start) ||
                  (action == "full" && start == 0 && end == 0) else { return nil }
            return SponsorSegment(start:start,end:end,category:category,action:action,uuid:uuid,
                                  locked:locked,votes:votes)
        }
    }

    static func eligible(_ item:Media,config:SponsorBlockConfig) -> Bool {
        CacheJob.validBV(item.bv) && item.cid > 0 && !config.activeServer.isEmpty
    }

    static func attachment(_ entry:SavedVideo) -> String {
        guard let id = entry.resources?.sponsorRevision else { return file }
        return "sponsor-" + id.uuidString + ".json"
    }

    // Match the original download and attachment, even if the same part was
    // deleted and downloaded again while the request was in flight.
    static func replacing(_ original:SavedVideo,current:SavedVideo,length:Int,revision:UUID) -> SavedVideo? {
        guard original.id == current.id,original.item.bv == current.item.bv,original.item.cid == current.item.cid,
              original.createdAt == current.createdAt,original.bytes == current.bytes,
              original.resources?.sponsorRevision == current.resources?.sponsorRevision,
              original.resources?.hasSponsorSnapshot == current.resources?.hasSponsorSnapshot,
              original.resources?.sponsorBytes == current.resources?.sponsorBytes,
              revision != current.resources?.sponsorRevision,length > 0,length <= limit else { return nil }
        var inventory = current.resources ?? CacheInventory(requested:CacheOptions())
        let prior = inventory.hasSponsorSnapshot == true ? (inventory.sponsorBytes ?? 0) : 0
        let size = Int64(length)
        guard prior >= 0,prior <= inventory.size,inventory.size <= current.bytes,
              current.bytes - prior <= Int64.max - size else { return nil }
        inventory.size = inventory.size - prior + size
        inventory.hasSponsorSnapshot = true
        inventory.sponsorRevision = revision
        inventory.sponsorBytes = size
        return SavedVideo(item:current.item,separateAudio:current.separateAudio,
                          bytes:current.bytes - prior + size,resources:inventory,createdAt:current.createdAt)
    }

    private static func source(_ config:SponsorBlockConfig) -> Data {
        Data(SHA256.hash(data:Data(config.activeServer.utf8)))
    }

    // Keep the attachment separate. A damaged snapshot must not invalidate the movie library.
    static func encode(_ segments:[SponsorSegment],for item:Media,config:SponsorBlockConfig) -> Data? {
        guard eligible(item,config:config),segments.count <= 4096 else { return nil }
        var rows:[Row] = []
        for segment in segments {
            guard !segment.local else { continue }
            let row = Row(start:segment.start,end:segment.end,category:segment.category,action:segment.action,
                          uuid:segment.uuid,locked:segment.locked,votes:segment.votes)
            guard row.segment() != nil else { return nil }
            rows.append(row)
        }
        let snapshot = Snapshot(version:1,bvid:item.bv,cid:item.cid,source:source(config),rows:rows)
        guard let bytes = try? JSONEncoder().encode(snapshot),bytes.count <= limit else { return nil }
        return bytes
    }

    static func decode(_ bytes:Data,for item:Media,config:SponsorBlockConfig) -> [SponsorSegment]? {
        guard eligible(item,config:config),bytes.count <= limit,
              let snapshot = try? JSONDecoder().decode(Snapshot.self,from:bytes),
              snapshot.version == 1,snapshot.bvid == item.bv,snapshot.cid == item.cid,
              snapshot.source == source(config),snapshot.rows.count <= 4096 else { return nil }
        let rows = snapshot.rows.compactMap { $0.segment() }
        return rows.count == snapshot.rows.count ? rows : nil
    }

    static func category(_ label:String,start:Double,duration:Double) -> String? {
        let text = label.trimmed
        func matches(_ pattern:String) -> Bool {
            text.range(of:pattern,options:[.caseInsensitive,.regularExpression]) != nil
        }
        guard !text.isEmpty else { return nil }
        if matches(#"恰饭|硬广|软广|商单|金主|赞助|商业推广|品牌合作|广告时间|推广时间|好物推荐|带货|sponsor|paid\s*promotion|ad\s*break"#)
            || (text.utf16.count <= 16 && matches("广告|推广")) { return "sponsor" }
        if matches("一键三连|求三连|求关注|求点赞|互动提醒|三连提示") { return "interaction" }
        if matches("下期预告|本集预告|前情回顾|内容回顾|精彩回顾") { return "preview" }
        if start <= max(240,duration * 0.35),
           matches(#"片头|片头动画|开场动画|开场白|前情提要|intro|opening|\bop\b"#) { return "intro" }
        if duration <= 0 || start / duration >= 0.55,
           matches(#"片尾|片尾动画|结束画面|鸣谢|致谢|尾声|outro|ending|\bed\b"#) { return "outro" }
        return nil
    }

    static func detected(_ chapters:[Chapter],duration:Double) -> [SponsorSegment] {
        guard duration.isFinite,duration > 0 else { return [] }
        return chapters.enumerated().compactMap { index,chapter in
            guard chapter.start.isFinite,chapter.end.isFinite else { return nil }
            let start = max(0,chapter.start), end = min(duration,chapter.end)
            guard end > start + 1,let a = SponsorBlockContribution.ms(start),let b = SponsorBlockContribution.ms(end),
                  let key = category(chapter.text,start:start,duration:duration) else { return nil }
            let id = "local_chapter_\(index)_\(a/1000)_\(b/1000)"
            return SponsorSegment(start:start,end:end,category:key,action:"skip",uuid:id,
                                  local:true,chapter:true,votes:1,
                                  note:"章节 · " + SponsorSegment.excerpt(chapter.text,limit:28))
        }
    }

    static func playback(_ item:Media,remote:[SponsorSegment],library:LocalSponsorLibrary,
                         chapters:[Chapter],duration:Double,config:SponsorBlockConfig,
                         backup:[SponsorSegment] = []) -> [SponsorSegment] {
        guard config.enabled else { return [] }
        let rows = eligible(item,config:config) ? library.visible(remote,for:item,config:config) : []
        var local = config.localEnabled ? library.query(item,duration:duration) : []
        if rows.isEmpty,config.localEnabled {
            local += library.visible(backup.filter { $0.local && $0.communityBackup },for:item,config:config)
        }
        if config.localEnabled,rows.isEmpty,config.localAutoDetectEnabled != false,config.localDetectChaptersEnabled != false {
            local += library.visible(detected(chapters,duration:duration),for:item,config:config)
        }
        return SponsorResolution.segments(remote:rows,local:local,config:config,duration:duration)
    }
}

extension SponsorBlockConfig {
    func behavior(_ row:SponsorSegment) -> SponsorBehavior {
        let value = behavior(row.category)
        if row.coversRange,row.end-row.start < minimum,value != .disabled { return .marker }
        if value.skips,row.local,row.localConfidence < 0.85,row.locked == 0,localLowConfidenceManualOnly != false { return .manual }
        return value
    }
}

extension SponsorSegment {
    func sourceLabel(offline:Bool) -> String {
        if communityBackup { return "本地社区备份" }
        if let inferred { return inferred.rawValue }
        if chapter { return "章节识别" }
        if rule { return "UP 规则" }
        if local { return "本地" }
        return offline ? "缓存的社区片段" : "社区"
    }

    func canHideCached(_ config:SponsorBlockConfig,offline:Bool) -> Bool {
        offline && config.localEnabled && config.mode == .hybrid && !local && !uuid.trimmed.isEmpty
    }

    func allowsFeedback(offline:Bool) -> Bool {
        !uuid.isEmpty && (local || !offline)
    }
}
