// GPL-3.0 · VideoNoteRepository public list, VideoNoteModels and VideoNoteSection paging
import Foundation

// VideoNoteVisibilityPolicy and VideoNoteSheetFooter. Explicit imports
// from the summary / frame tools own their own drafts.
enum VideoNoteEntry {
    static let key = "video_note_enabled"
    static func available(aid:Int,enabled:Bool,privateMode:Bool) -> Bool {
        enabled && aid > 0 && !privateMode
    }
    static func official(aid:Int,loggedIn:Bool,privateMode:Bool) -> URL? {
        guard loggedIn,!privateMode,aid > 0 else { return nil }
        return URL(string:"https://www.bilibili.com/h5/note-app?oid=\(aid)&pagefrom=ugcvideo")
    }
}

struct PublicVideoNoteAuthor: Equatable, Sendable {
    var mid: Int
    var name: String
    var face: String
    var level = 0
    var senior = false
    var badge:String? {
        if senior { return "LV6 硬核会员" }
        return level > 0 ? "LV\(min(level,6))" : nil
    }
    var profile:Media? {
        guard mid > 0 else { return nil }
        return Media(Wire(["mid":mid,"name":name.trimmed.or("哔哩哔哩用户"),"face":face]),kind:.user)
    }
}

struct PublicVideoNote: Equatable, Sendable, Identifiable {
    var cvid: Int
    var title: String
    var summary: String
    var pubtime: String
    var webURL: String
    var likes: Int
    var hasLike: Bool
    var author: PublicVideoNoteAuthor?
    var id: Int { cvid }
    // PiliVideoContentActions opens the article when web_url is blank.
    var article:URL? {
        guard cvid > 0 else { return nil }
        if let url = VideoNotePublic.safeWebURL(webURL),url.scheme?.lowercased() == "https",
           let host = url.host?.lowercased(),host == "bilibili.com" || host.hasSuffix(".bilibili.com"),
           url.user == nil,url.password == nil,url.port == nil { return url }
        return URL(string:"https://www.bilibili.com/read/cv\(cvid)")
    }
}

struct VideoNotePage: Equatable, Sendable {
    var total: Int
    var size: Int
    var num: Int
}

struct VideoNotePublicList: Equatable, Sendable {
    var notes: [PublicVideoNote]
    var page: VideoNotePage
    var showPublic: Bool
    var message: String
}

enum VideoNotePublic {
    // PUBLIC_VIDEO_NOTE_PAGE_SIZE, the size the list request already sends.
    static let pageSize = 10

    // getPublicVideoNoteList: data.list, data.page, show_public_note and data.message.
    static func list(_ wire: Wire) -> VideoNotePublicList {
        // Service.request normally returns the payload. Also accept the
        // repository's complete response, as with private note snapshots.
        let data = wire.payload
        let notes = data["list"].list.map { row -> PublicVideoNote in
            let author = row["author"]
            return PublicVideoNote(cvid: row["cvid"].int, title: row["title"].text, summary: row["summary"].text,
                pubtime: row["pubtime"].text, webURL: row["web_url"].text, likes: row["likes"].int,
                hasLike: row["has_like"].yes,
                author: author.exists ? PublicVideoNoteAuthor(mid: author["mid"].int, name: author["name"].text,
                                                              face: author["face"].text,
                                                              level: author["level"].int,
                                                              senior: author["is_senior_member"].int == 1) : nil)
        }
        let page = data["page"]
        return VideoNotePublicList(notes: notes,
            page: VideoNotePage(total: page["total"].exists ? max(0,page["total"].int) : notes.count,
                                size: page["size"].int, num: page["num"].int),
            showPublic: data["show_public_note"].yes, message: data["message"].text)
    }

    // nextPage = loaded / PAGE_SIZE + 1
    static func nextPage(loaded: Int) -> Int { max(0, loaded) / pageSize + 1 }

    // publicNotesEnd = publicNotes.size >= publicNoteTotal
    static func ended(loaded: Int, total: Int) -> Bool { loaded >= total }

    // After merging a page: ended when the page was empty or the total is reached.
    static func ended(loaded: Int, total: Int, received: Int) -> Bool { received <= 0 || loaded >= total }

    // Track requested pages independently of the visible count. Deduplication
    // and partial pages must never cause the same page to be requested again.
    struct Feed:Equatable,Sendable {
        private(set) var notes:[PublicVideoNote] = []
        private(set) var total = 0
        private(set) var next:Int? = 1

        mutating func append(_ wire:Wire,page:Int) throws {
            let data = wire.payload
            guard next == page,page > 0,page < Int.max,
                  data["list"].isList || (!data["list"].exists &&
                    (data["page"]["total"].text == "0" ||
                     (data["show_public_note"].exists && !data["show_public_note"].yes))) else {
                throw Failure("无法读取公开笔记列表，请重试")
            }
            let result = VideoNotePublic.list(data)
            guard result.page.num == 0 || result.page.num == page else {
                throw Failure("公开笔记页码已变化，请重试")
            }
            var known = Set(notes.map(\.cvid))
            let added = result.notes.filter { $0.cvid > 0 && known.insert($0.cvid).inserted }
            notes.append(contentsOf:added)
            total = max(notes.count,result.page.total)
            next = VideoNotePublic.ended(loaded:notes.count,total:total,received:added.count) ? nil : page + 1
        }
    }

    static func detail(_ wire:Wire,cvid:Int,aid:Int) throws -> VideoNoteDocument {
        let data = wire.payload
        guard cvid > 0,aid > 0,(!data["cvid"].exists || data["cvid"].int == cvid),
              (!data["arc"]["oid"].exists || data["arc"]["oid"].int == aid) else {
            throw Failure("返回的公开笔记与当前视频不符")
        }
        let content = data["content"].text
        let document = VideoNoteCodec.decode(title:data["title"].text,content:content)
        guard !document.blocks.isEmpty,
              let rows = try? JSONSerialization.jsonObject(with:Data(content.utf8)) as? [[String:Any]],
              rows.count == document.blocks.count else {
            throw Failure("这篇笔记无法完整显示，可在网页查看原文。")
        }
        return document
    }

    // Only http(s) note links are opened from the list.
    static func safeWebURL(_ text: String) -> URL? {
        let trimmed = text.trimmed
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}
