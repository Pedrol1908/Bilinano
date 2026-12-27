// GPL-3.0 · RelatedVideoCardLayoutPolicy, RelatedVideoActionPolicy,
// RelatedVideoItem and LocalizedFormatUtils.formatPublishTime.
import Foundation

// VideoPlaybackViewModel.loadFollowingMids and ActionRepository. A bounded
// list supplies positive badges only; absence cannot authorize any mutation.
struct RelatedFollowing:Sendable {
    struct Request:Equatable,Sendable {
        let scope:HistoryScope
        let revision:UUID
        let plan:PlaybackPostLoad
        let detail:String
        func fields(page:Int) -> [String:String]? {
            guard (1...4).contains(page),scope.primary > 0 else { return nil }
            return ["vmid":String(scope.primary),"pn":String(page),"ps":"50","order_type":""]
        }
    }
    private var session:HistoryScope?
    private(set) var revision = UUID()
    private var snapshot = Set<Int>()
    private var loaded:Double?
    private var confirmed:[Int:(value:Bool,time:Double)] = [:]
    private static func fresh(_ time:Double,at now:Double) -> Bool {
        now >= time && now-time < 600
    }
    func valid(_ scope:HistoryScope,at now:Double) -> Bool {
        guard session == scope,scope.primary > 0,let loaded else { return false }
        return Self.fresh(loaded,at:now)
    }
    func badge(_ mid:Int,scope:HistoryScope,now:Double) -> Bool {
        guard scope == session,scope.primary > 0,mid > 0,mid != scope.primary else { return false }
        if let status = confirmed[mid],Self.fresh(status.time,at:now) { return status.value }
        return valid(scope,at:now) && snapshot.contains(mid)
    }
    mutating func change(_ mid:Int,to value:Bool?,scope:HistoryScope,now:Double) {
        guard mid > 0,scope.primary > 0,mid != scope.primary else { return }
        if scope != session { self = Self(); session = scope }
        revision = UUID()
        confirmed = confirmed.filter { Self.fresh($0.value.time,at:now) }
        confirmed[mid] = value.map { ($0,now) }
        snapshot.remove(mid)
        if value == nil { loaded = nil }
    }
    mutating func publish(_ mids:Set<Int>,request:Request,current:HistoryScope,now:Double) {
        guard request.revision == revision,request.scope == current,current.primary > 0 else { return }
        if current != session { confirmed.removeAll() }
        session = current
        snapshot = mids.filter { $0 > 0 && $0 != current.primary }
        confirmed = confirmed.filter { Self.fresh($0.value.time,at:now) }
        for (mid,status) in confirmed {
            if status.value { snapshot.insert(mid) } else { snapshot.remove(mid) }
        }
        loaded = now
    }
}

enum RelatedVideoCardPolicy {
    // The enclosing detail list and the transparent card each apply their
    // own padding. Round each edge independently, including split windows.
    static let cardInset:Double = 8
    static func stacked(width:Double,listInset:Double,cardInset:Double,scale:Double) -> Bool {
        guard width.isFinite,scale.isFinite,width > 0,scale > 0,
              listInset.isFinite,listInset >= 0,cardInset.isFinite,cardInset >= 0 else { return true }
        let pixels = (width * scale).rounded() - 2 * (listInset * scale).rounded()
            - 2 * (cardInset * scale).rounded()
        return !pixels.isFinite || pixels < 320 * scale
    }
    static func published(_ stamp:Int,now:Date = .now,zone:TimeZone = .current) -> String {
        guard stamp > 0 else { return "" }
        let date = Date(timeIntervalSince1970:Double(stamp))
        let elapsed = max(0,now.timeIntervalSince(date))
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3600 { return "\(Int(elapsed/60))分钟前" }
        if elapsed < 86400 { return "\(Int(elapsed/3600))小时前" }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = zone
        let days = calendar.dateComponents([.day],from:calendar.startOfDay(for:date),
                                           to:calendar.startOfDay(for:now)).day ?? 0
        let parts = calendar.dateComponents([.year,.month,.day,.hour,.minute],from:date)
        if days == 1 { return String(format:"昨天 %02d:%02d",parts.hour ?? 0,parts.minute ?? 0) }
        if days < 4 { return "\(days)天前" }
        let short = String(format:"%02d-%02d",parts.month ?? 0,parts.day ?? 0)
        if let year = parts.year,year != calendar.component(.year,from:now) { return "\(year)-" + short }
        return short
    }
    static func owner(_ item:Media) -> String {
        item.name.trimmed.or(item.mid > 0 ? "UP主\(item.mid)" : "UP主")
    }
    static func keywords(_ title:String) -> Set<String> {
        let lower = title.lowercased()
        let stop:Set<String> = ["视频","合集","最新","一个","我们","你们","今天","真的","这个"]
        func words(_ pattern:String,limit:Int) -> Set<String> {
            guard let regex = try? NSRegularExpression(pattern:pattern) else { return [] }
            let matches = regex.matches(in:lower,range:NSRange(lower.startIndex...,in:lower))
            var tokens:[String] = []
            for match in matches {
                guard let range = Range(match.range,in:lower) else { continue }
                let word = String(lower[range])
                guard !stop.contains(word) else { continue }
                tokens.append(word)
                if tokens.count == limit { break }
            }
            return Set(tokens)
        }
        return words("[\u{4e00}-\u{9fa5}]{2,6}",limit:6).union(words("[a-z0-9]{3,}",limit:4))
    }

    // The active Android dropdown has no network feedback submission.
    // Preserve the existing iOS local filters, explicitly showing the scope.
    enum Filter:Equatable {
        case creator(Int),similar(Set<String>),video,partition(String)
        var label:String {
            switch self {
            case .creator:return "这位 UP 主"
            case .similar:return "和当前视频无关"
            case .video:return "不感兴趣"
            case .partition(let name):return "分区「\(name)」"
            }
        }
        func explanation(_ item:Media) -> String {
            switch self {
            case .creator:return "隐藏 \(RelatedVideoCardPolicy.owner(item)) 发布的视频。"
            case .similar(let words):
                return "隐藏这条视频，以及标题或分区包含以下任一关键词的视频。\n" +
                    words.sorted().joined(separator:"、")
            case .video:return "隐藏视频「\(item.title)」。"
            case .partition(let name):return "隐藏标题或分区包含「\(name)」的视频。"
            }
        }
    }
    static func filters(_ item:Media) -> [Filter] {
        var list:[Filter] = []
        if item.mid > 0 { list.append(.creator(item.mid)) }
        let words = keywords(item.title)
        if !words.isEmpty { list.append(.similar(words)) }
        list.append(.video)
        if let name = item.pluginFields?["tname"]?.trimmed,!name.isEmpty,!name.contains(",") {
            list.append(.partition(name))
        }
        return list
    }
    struct Hidden:Equatable {
        var videos,authors,words:String
        func applying(_ rule:Filter,to item:Media,confirmed:Bool) -> Hidden {
            guard confirmed,item.kind == .video,item.episode == 0,!item.bv.trimmed.isEmpty,
                  RelatedVideoCardPolicy.filters(item).contains(rule) else { return self }
            var next = self
            next.videos = HomeNotInterested.add(item.bv,to:videos)
            switch rule {
            case .creator(let mid):next.authors = HomeNotInterested.add(mid:mid,to:authors)
            case .similar(let keys):next.words = HomeNotInterested.add(keywords:keys,to:words)
            case .partition(let name):next.words = HomeNotInterested.add(name,to:words)
            case .video:break
            }
            return next
        }
    }
}
