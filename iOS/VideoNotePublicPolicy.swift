// GPL-3.0 · VideoNoteRepository public list, VideoNoteModels and VideoNoteSection paging
import Foundation

struct PublicVideoNoteAuthor: Equatable, Sendable {
    var mid: Int
    var name: String
    var face: String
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
        let data = wire["data"]
        let notes = data["list"].list.map { row -> PublicVideoNote in
            let author = row["author"]
            return PublicVideoNote(cvid: row["cvid"].int, title: row["title"].text, summary: row["summary"].text,
                pubtime: row["pubtime"].text, webURL: row["web_url"].text, likes: row["likes"].int,
                hasLike: row["has_like"].yes,
                author: author.exists ? PublicVideoNoteAuthor(mid: author["mid"].int, name: author["name"].text,
                                                              face: author["face"].text) : nil)
        }
        let page = data["page"]
        return VideoNotePublicList(notes: notes,
            page: VideoNotePage(total: page["total"].int, size: page["size"].int, num: page["num"].int),
            showPublic: data["show_public_note"].yes, message: data["message"].text)
    }

    // nextPage = loaded / PAGE_SIZE + 1
    static func nextPage(loaded: Int) -> Int { max(0, loaded) / pageSize + 1 }

    // publicNotesEnd = publicNotes.size >= publicNoteTotal
    static func ended(loaded: Int, total: Int) -> Bool { loaded >= total }

    // After merging a page: ended when the page was empty or the total is reached.
    static func ended(loaded: Int, total: Int, received: Int) -> Bool { received <= 0 || loaded >= total }

    // Only http(s) note links are opened from the list.
    static func safeWebURL(_ text: String) -> URL? {
        let trimmed = text.trimmed
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }
}
