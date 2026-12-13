// GPL-3.0 · VideoCastPolicy, VideoRepository.getTvCastPlayData and AppSignUtils
import Foundation
import CryptoKit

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
