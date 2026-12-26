// GPL-3.0 · TabletVideoLayout, TabletOwnerUploadsViewModel and SpaceVideoPagingSource.
import Foundation

enum TabletContentPolicy {
    enum Tab:Int,CaseIterable,Identifiable,Sendable {
        case queue = 4,collection,uploads
        var id:Int { rawValue }
        var title:String {
            switch self {
            case .queue: return "队列"
            case .collection: return "合集"
            case .uploads: return "UP 投稿"
            }
        }
    }
    static func tabs(mode:LargeScreenDetailPolicy.Mode,queue:Bool,collection:Bool,mid:Int) -> [Tab] {
        guard mode.side,mode != .legacy else { return [] }
        var result:[Tab] = queue ? [.queue] : []
        // TabletVideoLayout's fixed three-pane mode only appends the queue.
        if mode == .three { return result }
        if collection { result.append(.collection) }
        if mid > 0 { result.append(.uploads) }
        return result
    }
    struct Owner:Equatable,Sendable {
        let mid:Int
        let scope:HistoryScope
    }
    struct Request:Equatable,Sendable {
        let owner:Owner
        let page:Int
        let token = UUID()
        var fields:[String:String] {
            ["mid":String(owner.mid),"order":"pubdate","pn":String(page),"ps":"30"]
        }
    }
    struct Uploads {
        private(set) var owner:Owner?
        private(set) var rows:[Media] = []
        private(set) var next:Int? = 1
        private(set) var total:Int?
        private(set) var pending:Request?
        private(set) var failed = false
        private var seen = Set<String>()
        mutating func start(_ new:Owner,retry:Bool = false) -> Request? {
            guard new.mid > 0 else { return nil }
            if owner != new { self = Self(); owner = new }
            guard pending == nil,let page = next,!failed || retry else { return nil }
            let request = Request(owner:new,page:page)
            pending = request
            failed = false
            return request
        }
        mutating func cancel(_ request:Request) {
            if request == pending { pending = nil }
        }
        mutating func receive(_ data:Wire?,request:Request) {
            guard pending == request,owner == request.owner else { return }
            pending = nil
            guard let data,data["list"]["vlist"].isList,
                  let count = data["page"]["count"].actionCount.intValue,count >= 0,
                  !data["page"]["pn"].exists || data["page"]["pn"].int == request.page else {
                failed = true
                return
            }
            let raw = data["list"]["vlist"].list
            var page:[Media] = []
            for row in raw {
                guard var media = Media(row),media.kind == .video,media.episode == 0,
                      media.mid == 0 || media.mid == request.owner.mid else { continue }
                if media.bv.isEmpty,media.aid > 0,let code = CardVideoID("av\(media.aid)")?.bvid {
                    media.bv = code
                }
                guard CacheJob.validBV(media.bv) else { continue }
                media.mid = request.owner.mid
                page.append(media)
            }
            guard raw.isEmpty || !page.isEmpty else { failed = true; return }
            var added = false
            for video in page where seen.insert(video.bv).inserted { rows.append(video); added = true }
            total = count
            let last = count/30 + (count%30 > 0 ? 1 : 0)
            next = added && request.page < last ? request.page + 1 : nil
        }
    }
}
