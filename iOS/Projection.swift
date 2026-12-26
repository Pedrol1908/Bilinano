// GPL-3.0 · VideoCastPolicy, VideoRepository.getTvCastPlayData and AppSignUtils
import Foundation
import CryptoKit

// VideoPlayerOverlay and CastPluginApi. A prepared single-file route is
// not a connected receiver. A new device, even during the same video, ends
// the previous interaction. The identifier is random and never persisted.
struct ProjectionRemote:Equatable,Sendable {
    private(set) var revision = UUID()
    private(set) var pair:UUID?
    private(set) var window:ClosedRange<Double>?
    var active:Bool { pair != nil }
    mutating func observe(pair:UUID?,changedRoute:Bool,window:ClosedRange<Double>?) {
        if self.pair != pair || (pair != nil && changedRoute) { revision = UUID() }
        self.pair = pair
        self.window = pair == nil ? nil : window
    }
    func accepts(_ token:UUID,current:UUID,external:Bool) -> Bool {
        external && revision == token && pair == current
    }
    func systemControls(dedicated:Bool,external:Bool,current:UUID) -> Bool {
        if external { return pair == current }
        return !dedicated && !active
    }
    // Only offer the contiguous range that contains the current playhead.
    // Never invent a seek window for a live stream or bridge an unavailable gap.
    static func bounds(clock:Double,duration:Double,live:Bool,ranges:[(Double,Double)]) -> ClosedRange<Double>? {
        guard !live,clock.isFinite,duration.isFinite,duration > 0,duration < Double(Int.max) else { return nil }
        let position = min(duration,max(0,clock))
        for (start,length) in ranges where start.isFinite && length.isFinite && length > 0 {
            let end = start + length
            guard end.isFinite else { continue }
            // CMTimeRange excludes the end. Quantize inwards at the same
            // timescale as Transport.seek so rounding cannot enter a gap.
            guard position >= start,position < end || (position == duration && end >= duration) else { continue }
            let lower = ceil(max(0,start)*600)/600
            let upper = end >= duration ? floor(duration*600)/600 : (ceil(end*600)-1)/600
            if lower < upper { return lower...upper }
        }
        return nil
    }
    struct Drag {
        let seek:UInt
        let range:ClosedRange<Double>
        func accepts(_ seconds:Double,current:ClosedRange<Double>?,seek:UInt) -> Bool {
            self.seek == seek && seconds.isFinite && range.contains(seconds) && current?.contains(seconds) == true
        }
    }
    func destination(_ value:Double) -> Double? {
        guard value.isFinite,let window else { return nil }
        return min(window.upperBound,max(window.lowerBound,value))
    }
}

struct Projection:Sendable {
    let urls:[URL]
    let quality:Int
    init(_ data:Wire) throws {
        try Streams.requireAccess(data)
        let payload = data["video_info"].exists ? data["video_info"] : data
        let segments = payload["durl"].list
        guard segments.count == 1,let segment = segments.first else {
            throw Failure("当前视频没有适合系统投屏的单文件音视频，请使用屏幕镜像")
        }
        let candidates = [segment["url"]] + segment["backup_url"].list + segment["backupUrl"].list
        var seen = Set<URL>()
        let valid = candidates.compactMap { $0.text.secureURL }.filter { url in
            guard let host = url.host?.lowercased(),url.fragment == nil,url.port == nil || url.port == 443,
                  ["bilivideo.com","bilivideo.cn","hdslb.com","bilibili.com","akamaized.net"].contains(where:{
                      host == $0 || host.hasSuffix("." + $0)
                  }),let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return false }
            let blocked = ["access_key","mobile_access_key","access_token","sessdata","bili_jct","cookie","refresh_token"]
            guard !(parts.queryItems ?? []).contains(where:{ blocked.contains($0.name.lowercased()) }) else { return false }
            return seen.insert(url).inserted
        }
        guard !valid.isEmpty else { throw Failure("投屏地址不可用，已保留原播放线路") }
        urls = Array(MediaRoute.ordered(valid).prefix(3))
        quality = payload["quality"].int
    }

    static func fields(_ item:Media,quality:Int,access:String?,timestamp:Int = Int(Date.now.timeIntervalSince1970)) throws -> [String:String] {
        let episode = item.episode > 0
        let object = episode ? item.episode : item.aid
        guard item.kind == .video,object > 0,item.cid > 0 else { throw Failure("没有可投屏的视频编号") }
        let hd = access?.isEmpty == false
        var values = ["actionKey":"appkey","cid":String(item.cid),"fourk":"1","is_proj":"1",
                      "object_id":String(object),"mobi_app":hd ? "android_hd" : "android_tv_yst",
                      "platform":"android","playurl_type":episode ? "2" : "1","protocol":"0",
                      "qn":String(quality > 0 ? quality : 80),"ts":String(timestamp)]
        if let access,hd {
            values["access_key"] = access
            values["mobile_access_key"] = access
            return Passport.hd(values)
        }
        values["appkey"] = Pai.tvApp
        let canonical = values.keys.sorted().map { $0 + "=" + (values[$0] ?? "") }.joined(separator:"&")
        let checksum = Insecure.MD5.hash(data:Data((canonical + Pai.tvSalt).utf8))
        values["sign"] = checksum.map { String(format:"%02x",$0) }.joined()
        return values
    }
}
