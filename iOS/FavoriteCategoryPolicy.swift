// GPL-3.0 · PersonalFavoriteRepository, FavoriteModels
import Foundation

enum FavoriteSection: String, CaseIterable, Sendable {
    case article, note, published, topic, course

    var title: String {
        switch self {
        case .article: return "收藏文章"
        case .note: return "视频笔记"
        case .published: return "已发布笔记"
        case .topic: return "话题收藏"
        case .course: return "课程收藏"
        }
    }
    var pageSize: Int {
        switch self {
        case .article: return 20
        case .note,.published: return 10
        case .topic: return 24
        case .course: return 20
        }
    }
    // Article removal runs through favoriteOpusAction with a request body that is
    // not ported yet, so only the four form-based sections expose a removal.
    var removal: (endpoint: Endpoint, field: String)? {
        switch self {
        case .note: return (.deleteFavoriteNote, "note_ids")
        case .published: return (.deletePublishedFavoriteNote, "note_ids")
        case .topic: return (.deleteFavoriteTopic, "topic_id")
        case .course: return (.deleteFavoriteCourse, "season_id")
        case .article: return nil
        }
    }
}

struct FavoriteCategoryItem: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    var subtitle = ""
    var cover = ""
    var url = ""
    var badge = ""
    let section: FavoriteSection
}

enum FavoriteCategory {
    // The article feed reports has_more; the other three stop at a short page.
    static func articles(_ data: Wire) -> (items: [FavoriteCategoryItem], more: Bool) {
        var items = [FavoriteCategoryItem]()
        for row in data["items"].list {
            let id = Int(row["opus_id"].text.trimmed) ?? 0
            guard id > 0 else { continue }
            let content = row["content"].text
            let first = String(content.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
            var item = FavoriteCategoryItem(id: id, title: first.trimmed.isEmpty ? "收藏文章" : first,
                                            section: .article)
            item.subtitle = [row["author"]["name"].text, row["publish_time"].text,
                             row["stat"]["like"].text.isEmpty ? "" : row["stat"]["like"].text + "赞"]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            item.cover = row["cover"]["url"].text
            items.append(item)
        }
        return (items, flag(data["has_more"]))
    }

    // Notes carry note_id or cvid; the badge says whether the note is public.
    static func notes(_ data: Wire, published: Bool) -> (items: [FavoriteCategoryItem], more: Bool) {
        var items = [FavoriteCategoryItem]()
        for row in data["list"].list {
            let id = row["note_id"].int > 0 ? row["note_id"].int : row["cvid"].int
            guard id > 0 else { continue }
            let title = row["title"].text.trimmed
            let summary = row["summary"].text
            var item = FavoriteCategoryItem(id: id, title: title.isEmpty ? "视频笔记" : title,
                                            section: published ? .published : .note)
            item.subtitle = summary.isEmpty ? row["message"].text : summary
            item.cover = row["pic"].text.isEmpty ? row["arc"]["pic"].text : row["pic"].text
            item.url = row["web_url"].text
            item.badge = published ? "公开" : "未发布"
            items.append(item)
        }
        return (items, items.count >= FavoriteSection.note.pageSize)
    }

    static func topics(_ data: Wire) -> (items: [FavoriteCategoryItem], more: Bool) {
        var items = [FavoriteCategoryItem]()
        for row in data["topic_list"]["items"].list {
            let id = row["id"].int
            guard id > 0 else { continue }
            let name = row["name"].text.trimmed
            items.append(FavoriteCategoryItem(id: id, title: name.isEmpty ? "话题" + String(id) : name,
                                              section: .topic))
        }
        return (items, items.count >= FavoriteSection.topic.pageSize)
    }

    static func courses(_ data: Wire) -> (items: [FavoriteCategoryItem], more: Bool) {
        var items = [FavoriteCategoryItem]()
        for row in data["items"].list {
            let id = row["season_id"].int
            guard id > 0 else { continue }
            let title = row["title"].text.trimmed
            var item = FavoriteCategoryItem(id: id, title: title.isEmpty ? "课程" + String(id) : title,
                                            section: .course)
            item.subtitle = [row["status"].text, row["ctime"].text]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            item.cover = row["cover"].text
            item.url = "https://www.bilibili.com/cheese/play/ss" + String(id)
            item.badge = row["marks"].list.first?.text ?? ""
            items.append(item)
        }
        return (items, items.count >= FavoriteSection.course.pageSize)
    }

    private static func flag(_ value: Wire) -> Bool {
        value.int != 0 || value.text == "true"
    }
}
