// GPL-3.0 · VideoResponse, VideoQuality, AudioStreamSelectionPolicy and AdaptiveDashTrackPolicy
import Foundation
#if os(iOS)
import VideoToolbox
import AVFoundation
#endif

enum VideoCodec:String,CaseIterable,Sendable {
    case avc = "avc1", hevc = "hev1", av1 = "av01", dolby = "dvh1"
    var title:String {
        switch self { case .avc: return "AVC"; case .hevc: return "HEVC"; case .av1: return "AV1"; case .dolby: return "杜比视界" }
    }
    var rank:Int {
        switch self { case .avc: return 1; case .hevc: return 2; case .av1: return 3; case .dolby: return 4 }
    }
    static func family(_ raw:String) -> Self? {
        let value = raw.trimmed.lowercased()
        if value.hasPrefix("dvh1") || value.hasPrefix("dvhe") { return .dolby }
        if value.hasPrefix("av01") { return .av1 }
        if value.hasPrefix("hev") || value.hasPrefix("hvc") { return .hevc }
        if value.hasPrefix("avc") || value.hasPrefix("h264") { return .avc }
        return nil
    }
    static var available:Set<Self> {
        #if os(iOS)
        var supported:Set<Self> = [.avc]
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC) {
            supported.insert(.hevc)
            if AVPlayer.eligibleForHDRPlayback { supported.insert(.dolby) }
        }
        if VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1) { supported.insert(.av1) }
        return supported
        #else
        return [.avc,.hevc]
        #endif
    }
}

// Keep automatic selection independent of the qn used for discovery.
// In particular 127 and 129 remain explicit, selectable preferences.
struct PlaybackQualityMode:Equatable,Sendable {
    static let autoKey = "autoHighestQuality"
    static let segmentKey = "dash_segment_requests_enabled"
    static let saverKey = "dataSaverMode"
    static let mobileKey = "mobile_default_quality"
    struct Connection:Equatable,Sendable {
        let wifi,cellular:Bool
        var constrained = false
        var expensive = false
        static let unknown = Self(wifi:false,cellular:false)
        var canReusePreheat:Bool { wifi && !cellular && !constrained && !expensive }
        func saving(_ preference:Saver) -> Bool {
            constrained || preference.active(cellular:cellular)
        }
        func initial(_ defaults:UserDefaults,portrait:Bool,video:Bool) -> PlaybackQualityMode {
            let mode = PlaybackQualityMode.read(defaults,portrait:portrait,cellular:cellular,video:video,wifi:wifi)
            return PlaybackQualityMode(preferred:mode.preferred,automatic:mode.automatic,
                                       saving:video && (mode.saving || constrained))
        }
    }
    // NetworkUtils.getDefaultQualityId. An existing low quality preset
    // should not start using more mobile data after a settings upgrade.
    static func mobile(_ saved:Int,previous:Int) -> Int {
        if saved > 0,Pai.quality[saved] != nil { return saved }
        return previous > 0 && previous < 64 && Pai.quality[previous] != nil ? previous : 64
    }
    enum Saver:Int,CaseIterable,Sendable {
        case off,mobile,always
        var title:String {
            switch self {
            case .off:return "关闭"
            case .mobile:return "仅移动数据"
            case .always:return "始终开启"
            }
        }
        func active(cellular:Bool) -> Bool { self == .always || (self == .mobile && cellular) }
    }
    let preferred:Int
    let automatic:Bool
    let saving:Bool
    var continuingPart = false
    // A part transition requests the currently committed quality. A pending
    // switch still owns its old track until the replacement is presented.
    static func part(from source:Media,to target:Media,cid:Int,known:Bool,current:Int,
                     pendingPrevious:Int?) -> Self? {
        let quality = pendingPrevious ?? current
        guard known,source.kind == .video,target.kind == .video,source.episode == 0,target.episode == 0,
              source.interactive != true,target.interactive != true,source.bv.hasPrefix("BV"),
              source.bv == target.bv,source.cid > 0,cid > 0,source.cid != cid,quality > 0 else { return nil }
        return Self(preferred:quality,automatic:false,saving:false,continuingPart:true)
    }
    var discoveryQuality:Int { continuingPart ? request : Streams.initialQuality(request) }
    var limited:Bool { saving && (automatic || preferred > 32) }
    var lockedQuality:Int? {
        if limited { return 32 }
        return automatic ? nil : preferred
    }
    // 0 is an internal preheat key only. No URL request carries it.
    var key:Int { lockedQuality ?? 0 }
    var request:Int { lockedQuality ?? 129 }

    static func saver(_ defaults:UserDefaults = .standard) -> Saver {
        Saver(rawValue:defaults.integer(forKey:saverKey)) ?? .off
    }
    static func read(_ defaults:UserDefaults = .standard,portrait:Bool,cellular:Bool,video:Bool = true,
                     wifi:Bool? = nil) -> Self {
        let prior = defaults.integer(forKey:"quality")
        let onWifi = wifi ?? !cellular
        let raw = video && !onWifi ? mobile(defaults.integer(forKey:mobileKey),previous:prior) : prior
        let preferred = portrait ? PortraitPreloadPolicy.quality(raw) : (raw > 0 ? raw : 80)
        return Self(preferred:preferred,automatic:video && defaults.bool(forKey:autoKey),
                    saving:video && saver(defaults).active(cellular:cellular))
    }
    func warningTarget(actual:Int) -> Int? {
        // switchPage accepts a different playable tier without treating
        // the old part's quality as a fresh request from the user.
        guard !continuingPart,actual > 0 else { return nil }
        if limited { return automatic ? 0 : preferred }
        guard !automatic,preferred >= 80,actual < preferred else { return nil }
        return preferred
    }

    // Device filtering for codecs has already happened in Streams.init.
    // Ignore the advertised menu, login and VIP caches when picking a URL.
    static func select(_ streams:Streams,key:Int,saving:Bool,codecs:VideoCodecSession,
                       hdr:Bool,dolby:Bool) -> Streams.Track? {
        if key > 0 || !streams.isDash {
            let chosen = codecs.select(streams,key)
            return chosen
        }
        for choice in streams.choices.sorted(by:{ $0.id > $1.id }) {
            if saving && choice.id > 32 { continue }
            switch choice.id {
            case 125,129:if !hdr { continue }
            case 126:if !dolby { continue }
            default:break
            }
            if let exact = codecs.exact(streams,choice.id) { return exact }
        }
        return nil
    }
}

// CdnRegionPolicy.PlaybackCdnPreference and CdnUrlClassifier. The
// preferences store carries an upstream identifier only, never a URL.
// Keep the input order for BASE_URL and BACKUP_URL when all entries
// are regular, just like CdnRegionPolicyTest's stable-server-order case.
struct PlaybackCDNPreference:Identifiable,Equatable,Sendable {
    static let key = "playback_cdn_preference"
    let id:String
    let title:String
    private let host:String?
    private init(id:String,title:String,host:String?) {
        self.id = id; self.title = title; self.host = host
    }
    static let choices:[Self] = [
        .init(id:"auto",title:"自动优选",host:nil),
        .init(id:"base_url",title:"基础URL",host:nil),
        .init(id:"backup_url",title:"备用URL",host:nil),
        .init(id:"ali",title:"ali（阿里云）",host:"upos-sz-mirrorali.bilivideo.com"),
        .init(id:"alib",title:"alib（阿里云）",host:"upos-sz-mirroralib.bilivideo.com"),
        .init(id:"alio1",title:"alio1（阿里云）",host:"upos-sz-mirroralio1.bilivideo.com"),
        .init(id:"cos",title:"cos（腾讯云）",host:"upos-sz-mirrorcos.bilivideo.com"),
        .init(id:"cosb",title:"cosb（腾讯云，VOD加速类型）",host:"upos-sz-mirrorcosb.bilivideo.com"),
        .init(id:"coso1",title:"coso1（腾讯云）",host:"upos-sz-mirrorcoso1.bilivideo.com"),
        .init(id:"hw",title:"hw（华为云，融合CDN）",host:"upos-sz-mirrorhw.bilivideo.com"),
        .init(id:"hwb",title:"hwb（华为云，融合CDN）",host:"upos-sz-mirrorhwb.bilivideo.com"),
        .init(id:"hwo1",title:"hwo1（华为云，融合CDN）",host:"upos-sz-mirrorhwo1.bilivideo.com"),
        .init(id:"08c",title:"08c（华为云，融合CDN）",host:"upos-sz-mirror08c.bilivideo.com"),
        .init(id:"08h",title:"08h（华为云，融合CDN）",host:"upos-sz-mirror08h.bilivideo.com"),
        .init(id:"08ct",title:"08ct（华为云，融合CDN）",host:"upos-sz-mirror08ct.bilivideo.com"),
        .init(id:"tf_hw",title:"tf_hw（华为云）",host:"upos-tf-all-hw.bilivideo.com"),
        .init(id:"tf_tx",title:"tf_tx（腾讯云）",host:"upos-tf-all-tx.bilivideo.com"),
        .init(id:"akamai",title:"Akamai 海外（原始地址）",host:"upos-hz-mirrorakam.akamaized.net"),
        .init(id:"cf1ov",title:"cf1ov（Cloudflare海外）",host:"upos-sz-mirrorcf1ov.bilivideo.com"),
        .init(id:"aliov",title:"aliov（阿里云海外）",host:"upos-sz-mirroraliov.bilivideo.com"),
        .init(id:"cosov",title:"cosov（腾讯云海外）",host:"upos-sz-mirrorcosov.bilivideo.com"),
        .init(id:"hwov",title:"hwov（华为云海外）",host:"upos-sz-mirrorhwov.bilivideo.com"),
        .init(id:"hk_bcache",title:"hk_bcache（Bilibili海外）",host:"cn-hk-eq-bcache-01.bilivideo.com"),
    ]
    static func read(_ raw:String?) -> Self {
        choices.first { $0.id == raw } ?? choices[0]
    }
    static func saved(_ defaults:UserDefaults = .standard) -> Self { read(defaults.string(forKey:key)) }
    static func akamai(_ url:URL) -> Bool {
        let name = url.host?.lowercased() ?? ""
        return name == "akamaized.net" || name.hasSuffix(".akamaized.net")
    }
    // Do not project an Akamai URL, a resource path, a proxy or an
    // arbitrary URL onto another host. The selected UPOS host is fixed
    // by the catalogue. Keep the exact encoded path and query.
    private func portable(_ url:URL,now:TimeInterval) -> URL? {
        guard let host,id != "akamai",PlaybackCDN.allowed(url,now:now,trackRetry:true),
              !Self.akamai(url),var parts = URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.percentEncodedPath.hasPrefix("/upgcxcode/"),
              !parts.percentEncodedPath.split(separator:"/").contains(where:{
                  let name = String($0).removingPercentEncoding
                  return name == "." || name == ".." || name?.contains("/") == true
              }) else { return nil }
        let original = parts.percentEncodedPath,query = parts.percentEncodedQuery
        parts.host = host
        guard let target = parts.url,parts.percentEncodedPath == original,parts.percentEncodedQuery == query,
              target.host?.lowercased() == host,PlaybackCDN.allowed(target,now:now) else { return nil }
        return target
    }
    func ordered(_ urls:[URL],now:TimeInterval) -> [URL] {
        let original = MediaRoute.ordered(urls)
        guard host != nil else { return original }
        let first:URL?
        if id == "akamai" {
            first = original.first { Self.akamai($0) && PlaybackCDN.allowed($0,now:now) }
        } else {
            first = original.lazy.compactMap { self.portable($0,now:now) }.first
        }
        guard let first else { return original }
        return [first] + original.filter { $0 != first }
    }
}

struct TrackPreference:Sendable,Codable {
    var first:VideoCodec = .hevc
    var second:VideoCodec = .avc
    var audio:Int = Pai.autoAudio
    var cdn:String? = nil
    static func playback(_ defaults:UserDefaults = .standard) -> Self {
        var value = saved(defaults)
        value.cdn = PlaybackCDNPreference.saved(defaults).id
        return value
    }
    static func requested(_ preference:Int,last:Int) -> Int {
        let id = preference == Pai.followLastAudio ? last : preference
        return id > 0 ? id : Pai.autoAudio
    }
    static func saved(_ defaults:UserDefaults = .standard) -> Self {
        let first = VideoCodec(rawValue:defaults.string(forKey:"firstCodec") ?? "") ?? .hevc
        let backup = VideoCodec(rawValue:defaults.string(forKey:"secondCodec") ?? "") ?? .avc
        let setting = defaults.object(forKey:"defaultAudio") as? Int ?? Pai.followLastAudio
        let remembered = defaults.integer(forKey:"lastAudio")
        return Self(first:first,second:backup == first ? (first == .avc ? .hevc : .avc) : backup,
                    audio:requested(setting,last:remembered))
    }
    func prioritizing(_ codec:VideoCodec) -> Self {
        var next = self
        if codec == next.second { next.second = first }
        next.first = codec
        return next
    }
    func score(_ codec:VideoCodec) -> Int {
        codec.rank + (first == codec ? 10 : second == codec ? 6 : 0)
    }
}
extension VideoCodec:Codable {}

struct Translation:Sendable,Identifiable,Equatable {
    let id:String
    let name:String
    static func valid(_ code:String) -> Bool {
        code.utf8.count <= 32 && code.range(of:"^[a-zA-Z0-9]+([-_][a-zA-Z0-9]+)*$",options:.regularExpression) != nil
    }
    static func read(_ input:Wire) -> [Self] {
        var seen = Set<String>()
        return input["items"].list.compactMap { item in
            let code = item["lang_code"].text.trimmed
            guard valid(code),seen.insert(code).inserted else { return nil }
            return Self(id:code,name:item["lang_doc"].text.trimmed.or(code))
        }
    }
}

struct Streams: Sendable {
    struct Track: Identifiable, Sendable, Equatable {
        let id: Int
        fileprivate(set) var urls: [URL]
        var url: URL { urls[0] }
        func routed(_ preference:PlaybackCDNPreference,now:TimeInterval) -> Self {
            var copy = self
            copy.urls = preference.ordered(urls,now:now)
            return copy
        }
        let bandwidth: Int
        let codecID: Int
        let codec: String
        // VideoResponse.SegmentBase. Invalid or missing ranges only disable
        // adaptation. They must not remove a playable progressive source.
        struct ByteRanges:Sendable,Equatable {
            let initialization,index:ClosedRange<Int64>
            private static func parse(_ raw:String) -> ClosedRange<Int64>? {
                guard (3...39).contains(raw.utf8.count),
                      raw.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else { return nil }
                let parts = raw.split(separator:"-",omittingEmptySubsequences:false)
                guard parts.count == 2,let from = Int64(parts[0]),let to = Int64(parts[1]),
                      from <= to,to < Int64.max else { return nil }
                return from...to
            }
            init?(_ row:Wire) {
                let segment = row["segmentBase"].exists ? row["segmentBase"] : row["segment_base"]
                guard let header = Self.parse(segment["initialization"].text),
                      let table = Self.parse(segment.first("indexRange","index_range")),
                      header.upperBound < table.lowerBound else { return nil }
                initialization = header
                index = table
            }
        }
        let dashByteRanges:ByteRanges?
        var hasDashByteRanges:Bool { dashByteRanges != nil }
        init?(_ raw: Wire) {
            let primary = [raw["baseUrl"],raw["base_url"],raw["url"]]
            let candidates = primary + raw["backupUrl"].list + raw["backup_url"].list
            var seen = Set<URL>()
            let valid = candidates.compactMap { $0.text.secureURL }.filter { seen.insert($0).inserted }
            guard !valid.isEmpty else { return nil }
            urls = Array(MediaRoute.ordered(valid).prefix(3))
            id = raw["id"].int
            bandwidth = raw["bandwidth"].int
            codecID = raw["codecid"].int
            codec = raw["codecs"].text.trimmed.lowercased()
            dashByteRanges = ByteRanges(raw)
        }
    }
    struct Sound:Identifiable,Sendable,Equatable {
        enum Kind:Int,Sendable { case lossless,dolby,standard }
        fileprivate(set) var track:Track
        let kind:Kind
        var id:Int { track.id }
        var label:String {
            switch kind {
            case .lossless: return Pai.audioQuality[30251] ?? "Hi-Res 无损"
            case .dolby: return Pai.audioQuality[30250] ?? "杜比全景声"
            case .standard:
                if [30216,30232,30280].contains(id), let label = Pai.audioQuality[id] { return label }
                return track.bandwidth > 0 ? "\(track.bandwidth/1000)K" : String(id)
            }
        }
        init?(_ row:Wire,lossless:Bool = false) {
            guard let track = Track(row),track.id > 0 else { return nil }
            self.track = track
            let codec = track.codec.replacingOccurrences(of:"_",with:"-").replacingOccurrences(of:" ",with:"")
            if codec == "ec3" || codec.contains("ec-3") || codec.contains("e-ac-3") || codec.contains("eac3") ||
                (codec.isEmpty && [30250,30255].contains(track.id)) { kind = .dolby }
            else if lossless || codec == "flac" || (codec.isEmpty && track.id == 30251) { kind = .lossless }
            else { kind = .standard }
        }
        static func read(_ dash:Wire) -> [Self] {
            var items:[Self] = []
            if let item = Self(dash["flac"]["audio"],lossless:true) { items.append(item) }
            if dash["dolby"]["type"].int > 0 {
                items += dash["dolby"]["audio"].list.compactMap { Self($0) }
            }
            items += dash["audio"].list.compactMap { Self($0) }
            var seen = Set<Int>()
            let unique = items.sorted { $0.track.bandwidth > $1.track.bandwidth }.filter { seen.insert($0.id).inserted }
            return unique.sorted {
                if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
                return $0.track.bandwidth > $1.track.bandwidth
            }
        }
    }

    struct AudioChoice:Sendable {
        enum Reason:Sendable { case speed, unavailable, noTrack }
        let sound:Sound?
        let reason:Reason?
    }

    let response = UUID()
    private(set) var vibrationFile:URL?
    private(set) var choices:[Track]
    private(set) var variants:[Track]
    private let supported:Set<Int>
    private var discoveryFinished = false
    private(set) var vipQualities:Set<Int>
    private(set) var loginQualities:Set<Int>
    // Valid DASH URLs before device filtering. Retain tier numbers only.
    private(set) var receivedQualities:Set<Int>
    private(set) var advertised:Set<Int>
    let isDash:Bool
    let sounds:[Sound]
    let duration:Int
    let languages:[Translation]
    let language:String
    var audioURLs:[URL] { selection(Pai.autoAudio).sound?.track.urls ?? [] }
    var audio:URL? { audioURLs.first }
    var ordinary:Sound? { sounds.first { $0.kind == .standard } }

    private(set) var castRestricted = false
    private(set) var clipRestricted = false
    static func requireAccess(_ root:Wire) throws {
        // A successful envelope can still contain a rights refusal. Check it
        // before parsing tracks so a denial never triggers the legacy endpoint.
        let reason = root["not_playable_reason"]
        if root["video_info"].valueMap == nil,reason.valueMap != nil {
            let code = Int(reason["code"].text) ?? -1
            throw Failure(reason["message"].text.plain.or("平台暂未授权播放") + "（\(code)）",code,playback:.refusal)
        }
        guard root["v_voucher"].text.trimmed.isEmpty, root["video_info"]["v_voucher"].text.trimmed.isEmpty else {
            throw Failure("平台要求安全验证，请在哔哩哔哩官方页面完成验证后重试",-352)
        }
    }
    init(_ root:Wire,preference:TrackPreference = TrackPreference(),available:Set<VideoCodec> = VideoCodec.available,
         requestedLanguage:String = "") throws {
        try Self.requireAccess(root)
        let info = root["video_info"].exists ? root["video_info"] : root
        castRestricted = PlayerCastRoutePolicy.restricted(root)
        clipRestricted = PlayerClipPermission.restrictedStream(root) || PlayerClipPermission.restrictedStream(info)
        vibrationFile = OfficialVibration.Source.file(info["event"]["shake"]["file"].text)
        let dash = info["dash"]
        let formats = info["support_formats"].list
        supported = Set(formats.map { $0["quality"].int }.filter { $0 > 0 })
        vipQualities = Set(formats.filter { $0["need_vip"].yes }.map { $0["quality"].int }.filter { $0 > 0 })
        loginQualities = Set(formats.filter { $0["need_login"].yes }.map { $0["quality"].int }.filter { $0 > 0 })
        advertised = supported.union(info["accept_quality"].list.compactMap { $0.actionCount.intValue }.filter { $0 > 0 })
        languages = Translation.read(info["ai_audio"])
        language = info["cur_language"].exists ? info["cur_language"].text.trimmed : requestedLanguage
        let cdn = PlaybackCDNPreference.read(preference.cdn)
        let now = Date.now.timeIntervalSince1970
        let candidates = dash["video"].list.compactMap(Track.init).filter { $0.id > 0 }
            .map { $0.routed(cdn,now:now) }
        receivedQualities = Set(candidates.map(\.id))
        let video = candidates.filter { track in
            guard let family = VideoCodec.family(track.codec) else { return track.codec.isEmpty }
            return available.contains(family)
        }.sorted { a,b in
            if a.id != b.id { return a.id > b.id }
            let left = VideoCodec.family(a.codec).map(preference.score) ?? 0
            let right = VideoCodec.family(b.codec).map(preference.score) ?? 0
            if left != right { return left > right }
            return (a.bandwidth > 0 ? a.bandwidth:Int.max) < (b.bandwidth > 0 ? b.bandwidth:Int.max)
        }
        if !video.isEmpty {
            isDash = true
            var seen = Set<Int>()
            variants = video
            choices = video.filter { seen.insert($0.id).inserted }
            sounds = Sound.read(dash).map { sound in
                var choice = sound
                choice.track = sound.track.routed(cdn,now:now)
                return choice
            }
            duration = dash["duration"].int
        } else if let raw = info["durl"].list.first, let single = Track(raw) {
            guard info["durl"].list.count == 1 else { throw Failure("暂不支持多段 FLV，请在官方页面打开") }
            isDash = false
            choices = [single]; variants = [single]; sounds = []
            duration = raw["length"].int / 1000
        } else if candidates.isEmpty {
            throw Failure("未取得可用视频流，请检查账号权限或使用官方页面",playback:.emptyStream)
        } else { throw Failure("设备不支持提供的视频编码") }
    }
    // PlaybackQualityDiscovery.kt (685). Use the highest missing tier BELOW
    // the actual maximum. Marketing labels and cached VIP status grant nothing.
    enum Supplement:Equatable,Sendable {
        case none, beforeStart(Int), background(Int)
    }
    static func initialQuality(_ target:Int) -> Int { (1...32).contains(target) ? target : 129 }
    static func matchesInitial(_ request:Media,_ resolved:Media) -> Bool {
        request.episode == 0 && resolved.episode == 0 && request.bv.hasPrefix("BV") &&
            request.bv == resolved.bv && request.cid > 0 && request.cid == resolved.cid
    }
    private var missingTier:Int? {
        guard isDash,!discoveryFinished else { return nil }
        let delivered = Set(variants.map(\.id))
        guard let highest = delivered.max() else { return nil }
        return supported.filter { $0 < highest && !delivered.contains($0) }.max()
    }
    func supplement(target:Int) -> Supplement {
        guard Self.initialQuality(target) > 32,let missing = missingTier else { return .none }
        let playable = Set(variants.map(\.id))
        if playable.isSubset(of:[125,126,129]) || (target > 0 && target <= missing && !playable.contains(target)) {
            return .beforeStart(missing)
        }
        return .background(missing)
    }
    private struct VariantKey:Hashable {
        let tier,code,bandwidth:Int
        let codec:String
        init(_ track:Track) {
            tier = track.id
            code = track.codecID
            codec = track.codec
            // A directory supplement must not collapse two representations
            // of the same quality and codec into a single bitrate.
            bandwidth = max(0,track.bandwidth)
        }
    }
    func cacheMetadata(_ media:Media) -> Media {
        var saved = media
        if duration > 0 { saved.duration = duration }
        // A fresh playback response can revoke the older detail permission.
        if clipRestricted { saved.clipAllowed = nil }
        return saved
    }
    func addingVideos(_ extra:Self) -> Self {
        guard isDash,extra.isDash else { return self }
        var seen = Set<VariantKey>()
        let merged = (variants + extra.variants).filter { $0.id > 0 && seen.insert(VariantKey($0)).inserted }
        guard !merged.isEmpty else { return self }
        var result = self
        // A merged directory can select either response's CDN tracks.
        // Carry the strictest export permission through the entire ladder.
        result.castRestricted = castRestricted || extra.castRestricted
        result.clipRestricted = clipRestricted || extra.clipRestricted
        result.advertised.formUnion(extra.advertised)
        result.vipQualities.formUnion(extra.vipQualities)
        result.loginQualities.formUnion(extra.loginQualities)
        result.receivedQualities.formUnion(extra.receivedQualities)
        result.discoveryFinished = true
        result.vibrationFile = vibrationFile ?? extra.vibrationFile
        result.variants = merged.sorted { $0.id > $1.id }
        var tiers = Set<Int>()
        result.choices = result.variants.filter { tiers.insert($0.id).inserted }
        return result
    }
    func compatible(with allowed:Set<VideoCodec>) -> Self? {
        var playable = self
        playable.variants = variants.filter { track in
            if let family = VideoCodec.family(track.codec) { return allowed.contains(family) }
            return track.codec.isEmpty
        }
        guard !playable.variants.isEmpty else { return nil }
        var tiers = Set<Int>()
        playable.choices = playable.variants.filter { tiers.insert($0.id).inserted }
        return playable
    }
    // A valid URL may carry a codec unavailable on this device. If no
    // compatible video remains we need the lower tier even for non-HDR AV1.
    func resolvingCodec(_ allowed:Set<VideoCodec>,
                        fetch:@escaping @Sendable (Int) async throws -> Self) async throws -> Self? {
        if let current = compatible(with:allowed) { return current }
        guard let quality = missingTier else { return nil }
        let merged = try await enriched(at:quality,initialPlayable:false,fetch:fetch)
        return merged.compatible(with:allowed)
    }
    func enriched(at quality:Int,initialPlayable:Bool = true,
                  fetch:@escaping @Sendable (Int) async throws -> Self) async throws -> Self {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of:Self?.self) { group in
            group.addTask {
                do { return try await fetch(quality) }
                catch is CancellationError { throw CancellationError() }
                // Optional menu lookup may fail without disturbing playback.
                // A refused required lookup must never cause a legacy retry.
                catch let failure as Failure where !initialPlayable { throw failure }
                catch { return nil }
            }
            group.addTask {
                try await Task.sleep(for:.milliseconds(1500))
                return nil
            }
            defer { group.cancelAll() }
            let value = try await group.next()
            try Task.checkCancellation()
            guard let result = value ?? nil else { return self }
            return addingVideos(result)
        }
    }
    // BackgroundAudioService never hands video-only DASH to an audio player.
    func needsSound(_ choice:AudioChoice,listen:Bool) -> Bool {
        listen && isDash && choice.sound == nil
    }
    // VideoPlaybackUseCase.mergeQualityOptions and QualitySelectionPolicy.
    // Keep the advertised menu separate from the ladder used by recovery,
    // network adaptation, downloads and initial selection.
    struct QualityOption:Identifiable,Equatable,Sendable {
        let id:Int
        let response:UUID
        let name:String
        let reason:String?
        var requestable = false
        var title:String { reason.map { name + " · " + $0 } ?? name }
        var available:Bool { reason == nil }
        var selectable:Bool { available || requestable }
    }
    // VideoRepository records the risk-control response against the active
    // account. Service.generation retires the cooldown with that session.
    struct QualityCooldown:Sendable {
        private var revision:Int?
        private var until:TimeInterval = 0
        mutating func record(_ code:Int,voucher:Bool,revision:Int,now:TimeInterval) {
            guard now.isFinite,now >= 0,voucher || [-351,-352,-412].contains(code) else { return }
            self.revision = revision
            until = now + 120
        }
        func remaining(for quality:Int,revision:Int,now:TimeInterval) -> Int {
            guard quality >= 112,self.revision == revision,now.isFinite,now >= 0,now < until else { return 0 }
            return Int(min(120,ceil(until-now)))
        }
    }
    // PlaybackStreamDataSource.buildSignedAppPlayUrlParams, HD credentials only.
    // Reserved for an exact HD-authorized 129 selection after user opt-in or a manual tap.
    static func vividFields(_ media:Media,language:String,access:String?,timestamp:Int) -> [String:String]? {
        guard media.kind == .video,media.episode == 0,media.interactive != true,media.episodeRestriction == nil,
              media.bv.hasPrefix("BV"),media.bv.utf8.count == 12,
              media.bv.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
              media.cid > 0,timestamp > 0,language.isEmpty || Translation.valid(language),
              let access,!access.isEmpty,access.utf8.count <= 1024,
              access.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        var fields = ["bvid":media.bv,"cid":String(media.cid),"qn":"129","fnval":"20432","fnver":"0",
                      "fourk":"1","access_key":access,"ts":String(timestamp),"platform":"android",
                      "mobi_app":"android_hd","device":"android"]
        if !language.isEmpty { fields["cur_language"] = language; fields["lang"] = language }
        return Passport.hd(fields)
    }
    static func explicitQualityFields(_ media:Media,quality:Int,language:String) -> [String:String]? {
        // Upstream uses an App-specific source for a requested 129. Do not
        // turn that selection into an unrelated Web discovery request.
        guard media.kind == .video,media.episode == 0,media.interactive != true,
              media.bv.hasPrefix("BV"),media.cid > 0,media.episodeRestriction == nil,
              (80..<129).contains(quality),Pai.quality[quality] != nil || quality == 100,
              language.isEmpty || Translation.valid(language) else { return nil }
        var fields = ["bvid":media.bv,"cid":String(media.cid),"qn":String(quality),
                      "fnver":"0","fnval":"4048","fourk":"1","voice_balance":"1"]
        if !language.isEmpty { fields["cur_language"] = language }
        return fields
    }
    func qualityMenu(codecs:VideoCodecSession,loggedIn:Bool,vip:Bool?,
                     allowPremiumAPIOnly:Bool = true,offerLookup:Bool = false,
                     hdAccess:Bool = false,hdrOutput:Bool = false) -> [QualityOption] {
        guard isDash else { return [] }
        let ids = advertised.union(choices.map(\.id))
        return ids.filter { $0 > 0 }.sorted(by:>).compactMap { id -> QualityOption? in
            let playable = codecs.exact(self,id) != nil
            if !playable && !allowPremiumAPIOnly && id >= 112 { return nil }
            let needsVIP = vipQualities.contains(id)
            let paid = needsVIP || id == 100 || id >= 112
            let canFetch = (80..<129).contains(id) || (id == 129 && hdAccess && hdrOutput)
            let lookup = offerLookup && loggedIn && !playable && canFetch &&
                (Pai.quality[id] != nil || id == 100) && advertised.contains(id) &&
                !receivedQualities.contains(id) && (!paid || vip == true)
            let reason:String?
            if playable { reason = nil }
            else if paid && (!loggedIn || vip == false) {
                reason = "需要大会员"
            } else if (id >= 80 || loginQualities.contains(id)) && !loggedIn { reason = "登录后可用" }
            else if lookup { reason = id == 129 ? "通过 Bili HD 获取" : "按需获取" }
            else if id == 129,offerLookup,vip == true,!receivedQualities.contains(id),!hdrOutput { reason = "当前设备未启用 HDR" }
            else if id == 129,offerLookup,vip == true,!receivedQualities.contains(id),!hdAccess { reason = "需要 Bili HD 登录" }
            else { reason = "当前视频不可切换" }
            let label = (Pai.quality[id] ?? String(id)) + (playable && needsVIP ? " · 大会员" : "")
            return QualityOption(id:id,response:response,name:label,reason:reason,requestable:lookup)
        }
    }
    func select(_ quality:Int) -> Track {
        choices.first { $0.id <= quality } ?? choices[choices.count-1]
    }
    func alternatives(for track:Track) -> [Track] {
        var seen = Set(track.urls)
        return variants.filter { candidate in
            guard candidate.id == track.id, seen.isDisjoint(with:candidate.urls) else { return false }
            seen.formUnion(candidate.urls)
            return true
        }
    }
    func selection(_ preference:Int,rate:Float = 1) -> AudioChoice {
        let request = preference > 0 ? preference : Pai.autoAudio
        let exact = sounds.first { $0.id == request }
        let premium = [30250,30255,30251].contains(request) || (exact?.kind ?? .standard) != .standard
        let fast = rate > Pai.premiumAudioSpeed && premium
        if fast || request == Pai.autoAudio {
            return AudioChoice(sound:ordinary,reason:ordinary == nil ? .noTrack : fast ? .speed : nil)
        }
        if let exact { return AudioChoice(sound:exact,reason:nil) }
        if [30250,30255,30251].contains(request),let dolby = sounds.first(where:{ $0.kind == .dolby }) {
            return AudioChoice(sound:dolby,reason:request == 30251 ? .unavailable : nil)
        }
        return AudioChoice(sound:ordinary,reason:ordinary == nil ? .noTrack : .unavailable)
    }
}

// VideoCodecSessionPolicy. Only use tracks that survived the original
// capability, authorization and quality checks. Never fabricate a media URL.
struct VideoCodecSession:Sendable {
    private(set) var preferred:VideoCodec?
    private(set) var failed = Set<VideoCodec>()
    // VideoCodecSessionPolicy + PlaybackSessionStore. Only AV1 with an
    // available decoder fallback survives a new load in the same session.
    // Mirror failures, manual choices and the other codecs stay per item.
    private(set) var blocksAV1 = false
    func nextLoad() -> Self {
        var next = Self()
        if blocksAV1 {
            next.blocksAV1 = true
            next.failed.insert(.av1)
        }
        return next
    }
    func preference(_ settings:TrackPreference) -> TrackPreference {
        guard blocksAV1,settings.first == .av1 else { return settings }
        var value = settings
        value.first = .avc
        return value
    }
    func directory(_ streams:Streams) -> Streams? {
        guard blocksAV1,streams.isDash else { return streams }
        return streams.compatible(with:Set(VideoCodec.allCases).subtracting([.av1]))
    }
    mutating func choose(_ codec:VideoCodec) {
        guard codec != .av1 || !blocksAV1 else { return }
        preferred = codec
        failed.remove(codec)
    }
    func options(_ streams:Streams,quality:Int) -> [VideoCodec] {
        guard streams.isDash else { return [] }
        var seen = Set<VideoCodec>()
        return streams.variants.compactMap { track in
            guard track.id == quality,let codec = VideoCodec.family(track.codec),
                  !failed.contains(codec),seen.insert(codec).inserted else { return nil }
            return codec
        }
    }
    func select(_ streams:Streams,_ requested:Int) -> Streams.Track {
        let standard = streams.select(requested)
        guard streams.isDash,preferred != nil || !failed.isEmpty else { return standard }
        let choices = streams.variants.filter { track in
            guard track.id == standard.id,let codec = VideoCodec.family(track.codec) else { return false }
            return !failed.contains(codec)
        }
        if let preferred,let selected = choices.first(where:{ VideoCodec.family($0.codec) == preferred }) { return selected }
        return choices.first ?? standard
    }
    func exact(_ streams:Streams,_ id:Int) -> Streams.Track? {
        guard streams.isDash,id > 0,streams.choices.contains(where:{ $0.id == id }) else { return nil }
        let track = select(streams,id)
        guard track.id == id,!track.urls.isEmpty else { return nil }
        if let family = VideoCodec.family(track.codec),failed.contains(family) {
            return streams.variants.first { $0.id == id && $0.codec.isEmpty && !$0.urls.isEmpty }
        }
        return track
    }
    func alternatives(_ streams:Streams,after current:Streams.Track) -> [Streams.Track] {
        streams.alternatives(for:current).filter { track in
            guard let family = VideoCodec.family(track.codec) else { return failed.isEmpty }
            return !failed.contains(family)
        }
    }
    // VideoCodecSessionPolicy.resolveNextVideoCodecFallback. Block the
    // actual failed family before requesting another manifest. An old item
    // cannot consume a second recovery or change the user's saved setting.
    mutating func replacements(_ streams:Streams,after current:Streams.Track,second:VideoCodec,
                               supported:Set<VideoCodec>) -> [VideoCodec] {
        guard streams.isDash,let broken = VideoCodec.family(current.codec),streams.variants.contains(current),
              failed.insert(broken).inserted else { return [] }
        if preferred == broken { preferred = nil }
        var seen = failed
        let options = [second,VideoCodec.avc].filter {
            $0 != .dolby && supported.contains($0) && seen.insert($0).inserted
        }
        if broken == .av1,!options.isEmpty { blocksAV1 = true }
        return options
    }
    mutating func fallback(_ streams:Streams,after current:Streams.Track,second:VideoCodec) -> Streams.Track? {
        let families = replacements(streams,after:current,second:second,supported:Set(VideoCodec.allCases))
        let choices = alternatives(streams,after:current)
        for codec in families {
            if let track = choices.first(where:{ VideoCodec.family($0.codec) == codec }) {
                preferred = codec
                return track
            }
        }
        return nil
    }
}
