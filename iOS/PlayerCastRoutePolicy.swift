// GPL-3.0 · BiliPai VideoCastPolicy, VideoRepository, VideoPlayerOverlay,
// VideoResponse and LocalDashManifestBuilder.
import Foundation

enum PlayerCastRoutePolicy {
    // Only the TV endpoint's successful, unrestricted response can produce
    // this error. Service and account errors must propagate as their own type.
    struct NoSingleFile:LocalizedError,Sendable {
        var errorDescription:String? { "电视线路暂未提供可用的单文件音视频。" }
    }
    private static func denied(_ data:Wire) -> Bool {
        guard data.valueMap != nil else { return false }
        if data["not_playable_reason"].exists || !data["v_voucher"].text.trimmed.isEmpty { return true }
        if data["code"].exists && data["code"].text != "0" { return true }
        let flags = ["is_preview","is_pay_preview","is_drm","drm_tech_type","area_limit",
                     "need_pay","pay","ugc_pay","no_cast","no_project"]
        for key in flags where data[key].exists {
            let raw = data[key].text.trimmed.lowercased()
            if raw != "0" && raw != "false" { return true }
        }
        for key in ["can_cast","allow_cast"] where data[key].exists && !data[key].yes { return true }
        return false
    }
    static func restricted(_ data:Wire) -> Bool {
        let info = data["video_info"]
        let payload = info.exists ? info : data
        return denied(data) || denied(data["rights"]) || denied(info) || denied(info["rights"]) ||
            denied(payload["dash"]) || payload["durl"].list.contains(where:denied)
    }
    static func permitsEmptyRoute(_ data:Wire) -> Bool {
        guard data.valueMap != nil,!restricted(data) else { return false }
        let info = data["video_info"].exists ? data["video_info"] : data
        let segments = info["durl"]
        // Do not reinterpret partial multi-segment responses, a refused URL
        // or an unrecognized envelope as "no media returned".
        if segments.exists { return segments.isList && segments.list.isEmpty }
        return info["dash"]["video"].isList
    }
    static func allowsFallback(after error:Error) -> Bool {
        if error is NoSingleFile { return true }
        guard let failure = error as? URLError else { return false }
        switch failure.code {
        case .timedOut,.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed:
            return true
        default:return false
        }
    }

    // canFallbackCastToDirectVideoUrl. Only the URL of the item already on
    // screen can qualify. A missing DASH audio player never implies a mux.
    static func direct(after error:Error,media:Media,streams:Streams?,current:URL?,
                       separateAudio:Bool,authorized:Bool,played:Bool,muxed:Bool) -> URL? {
        guard allowsFallback(after:error),authorized,played,muxed,!separateAudio,
              media.kind == .video,media.cid > 0,(media.aid > 0 || media.episode > 0),
              media.episodeRestriction == nil,media.interactive != true,
              let streams,!streams.isDash,!streams.castRestricted,streams.sounds.isEmpty,
              streams.variants.count == 1,let current,
              streams.variants[0].urls.contains(current),
              PlayerDLNAProtocol.validMedia(current) else { return nil }
        return current
    }

    struct Track:Equatable,Sendable {
        let id:Int
        let codec:String
        let bandwidth:Int
        let urls:[URL]
        var url:URL { urls[0] }
        let mimeType:String
        let width,height:Int
        let frameRate:String
        let indexRange:String?
        let initialization:String?

        fileprivate init?(_ row:Wire,video:Bool) {
            guard !PlayerCastRoutePolicy.restricted(row),let raw = Streams.Track(row) else { return nil }
            let clean = raw.urls.filter { PlayerDLNAProtocol.validMedia($0) }
            guard !clean.isEmpty else { return nil }
            let type = video ? "video/mp4" : "audio/mp4"
            let mime = row.first("mimeType","mime_type").trimmed.lowercased()
            guard mime.isEmpty || mime == type else { return nil }
            let frame = row.first("frameRate","frame_rate").trimmed
            guard raw.codec.utf8.count <= 128,frame.utf8.count <= 48 else { return nil }
            id = raw.id
            codec = raw.codec
            bandwidth = raw.bandwidth
            urls = clean
            mimeType = type
            width = max(0,row["width"].int)
            height = max(0,row["height"].int)
            frameRate = frame
            let segment = row["segmentBase"].exists ? row["segmentBase"] : row["segment_base"]
            indexRange = Self.byteRange(segment.first("indexRange","index_range"))
            initialization = Self.byteRange(segment["initialization"].text)
        }
        private static func byteRange(_ text:String) -> String? {
            guard !text.isEmpty,text.utf8.count <= 39 else { return nil }
            let values = text.split(separator:"-",omittingEmptySubsequences:false)
            guard values.count == 2,text.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
                  let start = Int64(values[0]),let end = Int64(values[1]),start <= end else { return nil }
            return "\(start)-\(end)"
        }
        fileprivate var family:Int {
            if codec.hasPrefix("avc1") { return 0 }
            if codec.hasPrefix("hev1") || codec.hasPrefix("hvc1") { return 1 }
            if codec.hasPrefix("av01") { return 2 }
            return 3
        }
    }
    struct Pair:Equatable,Sendable {
        let video:Track
        let audio:Track
        let durationMS:Int64
        let minBufferTimeMS:Int64
    }
    // The receiver and this phone can have different codec support. Select
    // from the TV response before the usual local VideoToolbox filtering.
    private static func preferred(_ lhs:Track,_ rhs:Track,target:Int) -> Bool {
        if lhs.family != rhs.family { return lhs.family < rhs.family }
        if lhs.id != rhs.id {
            let lower = lhs.id <= target
            if lower != (rhs.id <= target) { return lower }
            return lower ? lhs.id > rhs.id : lhs.id < rhs.id
        }
        return max(1,lhs.bandwidth) < max(1,rhs.bandwidth)
    }
    static func dash(response:Wire,quality:Int) throws -> Pair? {
        try Streams.requireAccess(response)
        guard !restricted(response) else { throw Failure("该视频的播放权限不允许使用投屏线路。") }
        let info = response["video_info"].exists ? response["video_info"] : response
        let dash = info["dash"]
        guard dash.valueMap != nil,!restricted(dash) else { return nil }
        let target = quality > 0 ? quality : 80
        let videos = dash["video"].list.compactMap { Track($0,video:true) }
        // Only the regular AAC list participates. Dolby and FLAC are
        // independent endpoints even if a special track advertises mp4a.
        let audios = dash["audio"].list.compactMap { Track($0,video:false) }
            .filter { $0.codec.hasPrefix("mp4a") }
        guard let video = videos.min(by:{ preferred($0,$1,target:target) }),
              let audio = audios.max(by:{ $0.bandwidth < $1.bandwidth }) else { return nil }
        let length = Int64(info["timelength"].text) ?? 0
        let seconds = max(0,Int64(dash["duration"].text) ?? 0)
        let duration = length > 0 ? length : (seconds <= Int64.max/1000 ? seconds*1000 : 0)
        let minimum = (Double(dash.first("minBufferTime","min_buffer_time")) ?? 0)*1000
        let buffer = minimum.isFinite ? Int64(exactly:minimum.rounded(.towardZero)) ?? 0 : 0
        return Pair(video:video,audio:audio,durationMS:duration,minBufferTimeMS:max(0,buffer))
    }
}
