// GPL-3.0 · ReplyComponents, ReplyCommentImageSaver and ShareImageDocument (BiliPai 700)
import Foundation

enum ReplySharePolicy {
    struct Extras:Sendable {
        let allowed:Bool
        let author,note,vote:String
        let pictures,noteImages:[String]
        let emotes:[String:String]
        init(_ raw:Wire) {
            let flag = raw["reply_control"]["support_share"]
            allowed = !flag.exists || flag.yes
            author = raw["member"]["uname"].text.trimmed.or("未知用户")
            let content = raw["content"]
            pictures = content["pictures"].list.map { $0["img_src"].text }
            let detail = content["rich_text"]["note"]
            let summary = detail["summary"].text.trimmed
            note = summary == content["message"].text.trimmed ? "" : summary
            noteImages = detail["images"].list.map { $0.text.or($0.first("url","img_src","src")) }
            vote = content["vote"]["title"].text.trimmed
            var used = [String:String]()
            let message = content["message"].text
            for (key,value) in content["emote"].valueMap ?? [:] {
                guard !key.isEmpty,key.utf8.count <= 256,message.contains(key) else { continue }
                used[key] = Wire(value)["url"].text
                if used.count > 64 { break }
            }
            emotes = used
        }
    }
    struct Source:Equatable,Sendable {
        let aid,cid:Int
        let title,cover:String
        let address:URL?
        init?(_ media:Media,parts:[Part]) {
            guard media.kind == .video,media.episode == 0,media.aid > 0 else { return nil }
            aid = media.aid
            cid = media.cid
            title = media.title.trimmed
            cover = media.cover.trimmed
            address = VideoShareDraft(media,parts:parts,second:0)?.url(precise:false)
        }
    }
    struct Document:Identifiable,Sendable {
        let id = UUID()
        let address:URL
        let author,avatar,metadata,message:String
        let detail:Extras
        let source:Source?
        let generated:String
    }
    static func valid(_ value:String) -> Bool {
        guard let number = Int(value),number > 0 else { return false }
        return value == String(number)
    }
    // Only accept a canonical public player link. Never reuse a streaming,
    // account or redirect URL from the reply payload.
    static func address(subject:Subject,item:Remark,root:String?,source:Source?) -> URL? {
        let aid = subject.id
        guard subject.type == 1,valid(aid),valid(item.id) else { return nil }
        if let source,String(source.aid) != aid { return nil }
        let declared = item.threadRoot
        let hasRoot = !declared.isEmpty && declared != "0"
        let floor = root ?? (hasRoot ? declared : item.id)
        guard valid(floor),!hasRoot || declared == floor else { return nil }
        let base = source?.address?.absoluteString ?? "https://www.bilibili.com/video/av"+aid
        let separator = base.contains("?") ? "&" : "?"
        let secondary = item.id == floor ? "" : "&comment_secondary_id="+item.id
        return URL(string:base+separator+"comment_on=1&comment_root_id="+floor+secondary)
    }
    static func plain(_ item:Remark,address:URL) -> String {
        item.shareExtras.author+": "+item.text.trimmed+"\n"+address.absoluteString
    }
    private static func stamp(_ date:Date,seconds:Bool) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.dateFormat = seconds ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        return fmt.string(from:date)
    }
    static func document(_ item:Remark,address:URL,source:Source?,now:Date = Date()) -> Document {
        var fields = [String]()
        if item.createdAt > 0,item.createdAt <= 253_402_300_799 {
            fields.append(stamp(Date(timeIntervalSince1970:Double(item.createdAt)),seconds:true))
        }
        if item.likes > 0 { fields.append("\(item.likes)赞") }
        return .init(address:address,author:item.shareExtras.author,avatar:item.face.trimmed,
                     metadata:fields.joined(separator:" · "),message:item.text.trimmed.or("（空评论）"),
                     detail:item.shareExtras,source:source,generated:stamp(now,seconds:false))
    }
}
