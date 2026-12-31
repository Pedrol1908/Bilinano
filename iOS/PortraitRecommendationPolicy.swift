// GPL-3.0 · PortraitRecommendationFeedLoader, PortraitPagerSwitchPolicy (710).
import Foundation

enum PortraitRecommendationPolicy {
    typealias Entry = StoryFeedPolicy.Entry
    enum Mode:String,CaseIterable,Sendable {
        case automatic = "自动推荐",story = "短视频优先",home = "首页推荐",related = "当前视频相关"
    }
    struct Cursor:Sendable {
        var story = 2
        var home = 0
        var initial = true
        func sources(_ mode:Mode,personal:Bool) -> [Source] {
            switch mode {
            case .home:return [.home]
            case .related:return [.related]
            case .story:return [.story,.home]
            case .automatic:
                if initial { return [.discover] + (personal ? [.later] : []) + [.story,.related] }
                return [.story,.home,.related]
            }
        }
    }
    enum Source:Sendable { case discover,story,home,related,later }
    struct Tail:Sendable {
        let request,event:UUID
        let slot,key:String
        let generation,pause,seek:UInt
        func current(request:UUID,event:UUID?,slot:String?,generation:UInt,pause:UInt,seek:UInt,mode:Int) -> Bool {
            self.request == request && self.event == event && self.slot == slot &&
                self.generation == generation && self.pause == pause && self.seek == seek &&
                mode == CompletionChoice.ordered.rawValue
        }
    }
    struct Result:Sendable {
        let entries:[Entry]
        let next:Cursor
        let source:Source?
    }
    struct Signature {
        let title,cover:String
        let keywords:Set<String>
        let owner,seconds:Int
        private static let stop:Set<String> = ["视频","合集","最新","一个","我们","你们","今天","真的",
            "这个","竖屏","横屏","官方","完整版","全集","合集版"]
        init(_ item:Media) {
            let normalized = item.title.lowercased()
                .replacingOccurrences(of:#"[\[{（(【].*?[\]})）)】]"#,with:" ",options:.regularExpression)
                .replacingOccurrences(of:"[^一-龥a-z0-9]+",with:" ",options:.regularExpression).trimmed
            title = normalized
            let path = item.cover.trimmed.prefix { $0 != "?" }
            cover = path.split(separator:"/",omittingEmptySubsequences:false).last?.lowercased() ?? ""
            owner = item.mid
            seconds = max(0,item.duration)
            func tokens(_ pattern:String) -> [String] {
                guard let regex = try? NSRegularExpression(pattern:pattern) else { return [] }
                let text = normalized as NSString
                return regex.matches(in:normalized,range:NSRange(location:0,length:text.length)).map { text.substring(with:$0.range) }
            }
            keywords = Set(tokens("[一-龥]{2,6}").filter { !Self.stop.contains($0) }.prefix(6))
                .union(tokens("[a-z0-9]{3,}").prefix(4))
        }
        func similar(_ other:Self) -> Bool {
            if (!title.isEmpty && title == other.title) || (!cover.isEmpty && cover == other.cover) { return true }
            let common = keywords.intersection(other.keywords).count
            let delta = abs(seconds-other.seconds)
            return common >= 3 || (common >= 2 && delta <= 30) ||
                (common >= 1 && owner > 0 && owner == other.owner && delta <= 45)
        }
    }
    // kotlin.random.Random(Int) uses XorWow and a descending Fisher-Yates
    // permutation. Avoid Swift's per-process randomized String.hashValue.
    private struct Generator {
        var x,y,z,w,v,add:UInt32
        init(seed:UInt32) {
            let sign:UInt32 = seed >> 31 == 0 ? 0 : .max
            x = seed
            y = sign
            z = 0
            w = 0
            v = ~seed
            add = (seed << 10) ^ (sign >> 4)
            for _ in 0..<64 { _ = next() }
        }
        mutating func next() -> UInt32 {
            var t = x ^ (x >> 2)
            x = y; y = z; z = w; w = v
            t = t ^ (t << 1) ^ v ^ (v << 4)
            v = t
            add &+= 362437
            return t &+ add
        }
        mutating func index(_ limit:Int) -> Int {
            if limit.nonzeroBitCount == 1 { return Int(next() >> (32-limit.trailingZeroBitCount)) }
            while true {
                let number = Int(next() >> 1)
                let value = number % limit
                if number-value+limit-1 <= Int(Int32.max) { return value }
            }
        }
    }
    static func seed(_ first:Media,current:String) -> UInt32 {
        func hash(_ text:String) -> UInt32 { text.utf16.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) } }
        let aid = UInt64(max(0,first.aid))
        let number = UInt32(truncatingIfNeeded:aid ^ (aid >> 32))
        return ((17 &* UInt32(31) &+ hash(first.bv)) &* 31 &+ number) &* 31 &+ hash(current)
    }
    static func merge(_ fetched:[Entry],existing:[Media],current:Media,first:Media,
                      blocked:Set<String>) -> [Entry] {
        var known = Set(existing.map(\.bv)).union(blocked)
        known.insert(current.bv)
        var batch = fetched.filter { PortraitDetailPolicy.playable($0.media) && known.insert($0.media.bv).inserted }
        var generator = Generator(seed:seed(first,current:current.bv))
        for count in stride(from:batch.count,to:1,by:-1) { batch.swapAt(count-1,generator.index(count)) }
        var signatures = existing.map(Signature.init)
        var pool:[Entry] = []
        for item in batch {
            let mark = Signature(item.media)
            guard !signatures.contains(where:{ mark.similar($0) }) else { continue }
            signatures.append(mark)
            pool.append(item)
        }
        var recent = Array(existing.suffix(12).map(\.mid))
        var result:[Entry] = []
        while !pool.isEmpty {
            let previous = recent.last ?? current.mid
            let index = pool.firstIndex { $0.media.mid <= 0 || $0.media.mid != previous } ?? 0
            let row = pool.remove(at:index)
            let owner = row.media.mid
            guard owner <= 0 || recent.filter({ $0 == owner }).count < 2 else { continue }
            result.append(row)
            recent.append(owner)
            if recent.count > 12 { recent.removeFirst() }
        }
        return result
    }
}

extension Service {
    // This pipeline belongs only to detail-origin portrait feeds or an
    // explicitly chosen source. External playlists keep their exact order.
    func portraitBatch(_ initial:PortraitRecommendationPolicy.Cursor,mode:PortraitRecommendationPolicy.Mode,
                       first:Media,current:Media,existing:[Media],seen:Set<String>,blocked:Set<String>,
                       scope:HistoryScope,minimum:Double?,personal:Bool) async throws -> PortraitRecommendationPolicy.Result {
        typealias Policy = PortraitRecommendationPolicy
        var cursor = initial
        var known = seen
        for item in existing { known.formUnion(StoryFeedPolicy.aliases(item.bv,item.aid,0)) }
        var buffer:[StoryFeedPolicy.Entry] = []
        var used:Policy.Source?
        var unavailable:Error?
        for source in initial.sources(mode,personal:personal) {
            if buffer.count >= 8 && source != .later { break }
            let attempts = minimum != nil && (source == .story || source == .home) ? 3 : 1
            for _ in 0..<attempts {
                try Task.checkCancellation()
                do {
                    let page:StoryFeedPolicy.Page
                    switch source {
                    case .story:
                        page = try await storyPage(.init(displayID:cursor.story),scope:scope,
                            seed:current.bv,minimum:minimum,seen:known,aid:current.aid)
                        cursor.story += 1
                    case .discover,.home:
                        page = try await storyPage(.init(source:.home,homePage:cursor.home),scope:scope,
                            seed:"",minimum:minimum,seen:known)
                        cursor.home += 1
                    case .related:
                        let response = try await scopedRequest(.getRelatedVideos,["bvid":current.bv],scope:scope)
                        guard response.isList else { throw Failure("相关推荐格式无效。") }
                        page = try await portraitEntries(response.list,source:.home,scope:scope,minimum:minimum,seen:known)
                    case .later:
                        guard personal,scope.primary > 0,!UserDefaults.standard.bool(forKey:"privateMode") else { continue }
                        let response = try await scopedRequest(.getWatchLaterList,[:],scope:scope)
                        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
                        page = try await portraitEntries(Array(response["list"].list.prefix(60)),source:.home,
                            scope:scope,minimum:minimum,seen:known)
                    }
                    for entry in page.entries where !blocked.contains(entry.media.bv) && known.isDisjoint(with:entry.keys) {
                        known.formUnion(entry.keys)
                        buffer.append(entry)
                        used = source
                    }
                    if page.rawEmpty || buffer.count >= 8 { break }
                } catch {
                    // A refusal, challenge or session change terminates this
                    // operation. Only transient source failures allow fallback.
                    if StoryFeedPolicy.denied(error) { throw error }
                    if error is StoryFeedPolicy.StoryUnavailable { unavailable = Failure("短视频推荐暂时不可用。") }
                    else if StoryFeedPolicy.unavailable(error) { unavailable = error }
                    else { throw error }
                    break
                }
            }
        }
        try Task.checkCancellation()
        if buffer.isEmpty,let unavailable { throw unavailable }
        let appended = Policy.merge(buffer,existing:existing,current:current,first:first,blocked:blocked)
        cursor.initial = false
        return Policy.Result(entries:appended,next:cursor,source:used)
    }
}
