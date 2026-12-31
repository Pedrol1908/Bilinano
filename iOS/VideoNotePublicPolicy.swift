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
           url.user == nil,url.password == nil,url.port == nil,
           VideoNotePublic.matchesArticle(url,cvid:cvid) { return url }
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

    // VideoPlaybackViewModel binds both initial loads and subsequent
    // pages to the video and account that asked for them. Anonymous
    // sessions also have a unique HistoryScope.
    struct Viewer:Equatable,Sendable {
        let scope:HistoryScope
        let aid:Int
        let bv:String
        let cid:Int
        func accepts(_ session:VideoNotePlayback.Session?) -> Bool {
            guard let session else { return false }
            return session.scope == scope && session.aid == aid && session.bv == bv && session.cid == cid
        }
    }
    struct Request:Equatable,Sendable {
        let viewer:Viewer
        let page:Int
    }
    // Keep the public reference separate from private editor row indices.
    // Nothing from a public document is appended to a local draft.
    struct Marker:Equatable,Sendable {
        let viewer:Viewer
        let note:PublicVideoNote
        let index:Int
        let stamp:VideoNoteStamp
        func accepts(_ session:VideoNotePlayback.Session?,viewer current:Viewer?,feed:Feed) -> Bool {
            current == viewer && viewer.accepts(session) && feed.viewer == viewer &&
                feed.notes.contains(note) && index >= 0 && stamp.cid > 0 && stamp.seconds >= 0
        }
    }
    static func matchesArticle(_ url:URL,cvid:Int) -> Bool {
        let path = url.pathComponents.map { $0.lowercased() }
        if let read = path.firstIndex(of:"read"),path.indices.contains(read+1) {
            let article = path[read+1]
            if article.hasPrefix("cv"),article != "cv\(cvid)" { return false }
        }
        let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        return query.filter { $0.name.lowercased() == "cvid" }.allSatisfy { $0.value == String(cvid) }
    }
    private static func belongs(_ row:Wire,aid:Int) -> Bool {
        guard aid > 0 else { return false }
        let ids = [row["oid"],row["aid"],row["arc"]["oid"]]
        let types = [row["oid_type"],row["arc"]["oid_type"]]
        return ids.allSatisfy { !$0.exists || $0.actionCount.intValue == aid } &&
            types.allSatisfy { !$0.exists || $0.actionCount.intValue == 0 }
    }

    // getPublicVideoNoteList: data.list, data.page, show_public_note and data.message.
    static func list(_ wire: Wire) -> VideoNotePublicList {
        // Service.request normally returns the payload. Also accept the
        // repository's complete response, as with private note snapshots.
        let data = wire.payload
        let notes = data["list"].list.map { row -> PublicVideoNote in
            let author = row["author"]
            return PublicVideoNote(cvid: row["cvid"].actionCount.intValue ?? 0, title: row["title"].text, summary: row["summary"].text,
                pubtime: row["pubtime"].text, webURL: row["web_url"].text, likes: row["likes"].int,
                hasLike: row["has_like"].yes,
                author: author.exists ? PublicVideoNoteAuthor(mid: author["mid"].actionCount.intValue ?? 0, name: author["name"].text,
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
        private(set) var viewer:Viewer?
        private(set) var notes:[PublicVideoNote] = []
        private(set) var total = 0
        private(set) var next:Int? = 1

        mutating func append(_ wire:Wire,page:Int,viewer requested:Viewer? = nil) throws {
            let data = wire.payload
            if let requested {
                guard (viewer == nil && next == 1) || viewer == requested,
                      VideoNotePublic.belongs(data,aid:requested.aid),
                      data["list"].list.allSatisfy({ VideoNotePublic.belongs($0,aid:requested.aid) }) else {
                    throw Failure("公开笔记列表与当前视频或账号不符，请重新读取")
                }
            } else if viewer != nil { throw Failure("公开笔记读取会话已变化") }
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
            viewer = requested
            notes.append(contentsOf:added)
            total = max(notes.count,result.page.total)
            next = VideoNotePublic.ended(loaded:notes.count,total:total,received:added.count) ? nil : page + 1
        }
    }

    private static func content(_ wire:Wire,cvid:Int,aid:Int,author:Int?) throws
        -> (document:VideoNoteDocument,rows:[[String:Any]]) {
        let data = wire.payload
        guard cvid > 0,belongs(data,aid:aid),
              (!data["cvid"].exists || data["cvid"].actionCount.intValue == cvid) else {
            throw Failure("返回的公开笔记与当前视频不符")
        }
        if let author,author > 0,data["author"]["mid"].exists,
           data["author"]["mid"].actionCount.intValue != author {
            throw Failure("公开笔记作者已变化，请重新读取列表。")
        }
        if VideoNote.forbid(data) { throw VideoNoteError.forbidden }
        let content = data["content"].text
        let document = VideoNoteCodec.decode(title:data["title"].text,content:content)
        guard let rows = try? JSONSerialization.jsonObject(with:Data(content.utf8)) as? [[String:Any]] else {
            throw Failure("这篇笔记无法完整显示，可在网页查看原文。")
        }
        guard !document.blocks.isEmpty,rows.count == document.blocks.count,!VideoNoteMediaPolicy.hasImage(rows) else {
            let owner = VideoNoteMediaPolicy.Source.article(data,aid:aid,cvid:cvid)
            if let preview = VideoNoteMediaPolicy.ReadOnly(title:document.title,operations:rows,source:owner) { throw preview }
            throw Failure("这篇笔记无法完整显示，可在网页查看原文。")
        }
        return (document,rows)
    }
    static func detail(_ wire:Wire,cvid:Int,aid:Int,author:Int? = nil) throws -> VideoNoteDocument {
        try content(wire,cvid:cvid,aid:aid,author:author).document
    }

    // Read-only rendering tolerates older replies without explicit video
    // metadata. A seek additionally requires the article, video and original
    // Quill operation to agree; a malformed number must never become 0 s.
    static func article(_ wire:Wire,note:PublicVideoNote,viewer:Viewer) throws
        -> (document:VideoNoteDocument,markers:[Marker]) {
        let data = wire.payload
        let (document,rows) = try content(wire,cvid:note.cvid,aid:viewer.aid,author:note.author?.mid)
        guard data["cvid"].actionCount.intValue == note.cvid,
              data["arc"]["oid"].actionCount.intValue == viewer.aid else { return (document,[]) }
        let markers:[Marker] = document.blocks.indices.compactMap { index in
            guard case .stamp(let stamp) = document.blocks[index],stamp.cid > 0,stamp.seconds >= 0 else { return nil }
            let tag = Wire(rows[index])["insert"]["tag"]
            guard tag["cid"].actionCount.intValue == stamp.cid,tag["seconds"].actionCount.intValue == stamp.seconds else { return nil }
            return Marker(viewer:viewer,note:note,index:index,stamp:stamp)
        }
        return (document,markers)
    }

    // Only http(s) note links are opened from the list.
    static func safeWebURL(_ text: String) -> URL? {
        VideoNoteClipboard.web(text)
    }
}
