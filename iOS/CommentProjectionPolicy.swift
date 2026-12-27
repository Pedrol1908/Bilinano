// GPL-3.0 · CommentContentProjection, GoodsReplyFilter, AiReplyFilter,
// RepeatedReplyDetector and ContentFilterRules. Local display decisions only.
import Foundation

// ContentFilterHistory, ContentFilterHit and ReplyContentFilter.record.
// One in-memory comment category shared by the current account session.
// Keep the original plain text, never a full reply, attachment or signature.
enum CommentHitPolicy {
    enum Reason:Equatable,Sendable {
        case local,goods,ai,repeated
        var title:String {
            switch self {
            case .local:return "本地评论屏蔽规则"
            case .goods:return "带货评论"
            case .ai:return "疑似 AI 评论"
            case .repeated:return "疑似重复评论"
            }
        }
    }
    struct Hit:Identifiable,Equatable,Sendable {
        let id:String
        let text,author:String
        let mid:Int
        let reason:Reason
    }
    struct Visit:Equatable,Sendable {
        let index:Int
        var previewOf:Int? = nil
        var threadRoot = false
    }
    static let limit = 100
    struct Ticket:Equatable,Sendable {
        let scope:HistoryScope
        let generation:UUID
    }
    struct Recent:Sendable {
        private(set) var rows:[Hit] = []
        private var owner:Ticket?
        func ticket(_ scope:HistoryScope) -> Ticket? {
            owner?.scope == scope ? owner : nil
        }
        mutating func begin(_ scope:HistoryScope) -> Ticket {
            if let current = ticket(scope) { return current }
            let next = Ticket(scope:scope,generation:UUID())
            rows.removeAll()
            owner = next
            return next
        }
        mutating func record(_ incoming:[Hit],for request:Ticket) {
            guard owner == request else { return }
            for hit in incoming {
                if let old = rows.firstIndex(where:{ $0.id == hit.id }) {
                    // Redrawing an unchanged reply must not make it recent.
                    guard rows[old] != hit else { continue }
                    rows.remove(at:old)
                }
                rows.insert(hit,at:0)
                if rows.count > CommentHitPolicy.limit { rows.removeLast() }
            }
        }
        mutating func remove(_ hit:Hit,for request:Ticket) {
            guard request == owner,let index = rows.firstIndex(of:hit) else { return }
            // A projection begun before an explicit removal must not restore it.
            owner = Ticket(scope:request.scope,generation:UUID())
            rows.remove(at:index)
        }
        mutating func clear(_ request:Ticket) {
            if owner == request { self = .init() }
        }
    }
    private static func belongs(_ row:CommentContent,to object:Int) -> Bool {
        object > 0 && !row.invisible && (Int(row.replyID) ?? 0) > 0 &&
            (row.replyType == 0 || row.replyType == 1) &&
            (row.objectID.isEmpty || row.objectID == "0" || Int(row.objectID) == object)
    }
    // A search result can be folded solely because of its parent. Attribute
    // that label to the actual root, never to an unrelated matching reply.
    // Only call for a rendered excerpt, not the detector's evidence pool.
    static func excerpt(_ row:CommentContent,parent:CommentContent?,object:Int,
                        filter:LocalCommentFilter) -> Hit? {
        guard let result = filter.projection,belongs(row,to:object),!filter.blocks(row) else { return nil }
        if let parent {
            guard belongs(parent,to:object),!filter.blocks(parent),
                  row.rootID.isEmpty || row.rootID == parent.replyID else { return nil }
        }
        let source:CommentContent
        if result.decision(row).label != nil { source = row }
        else if let parent,result.decision(parent).label != nil { source = parent }
        else { return nil }
        guard let id = Int(source.replyID) else { return nil }
        return Hit(id:String(id),text:source.body,author:source.name,mid:source.author,
                   reason:result.matchesAI(source) ? .ai : .repeated)
    }
    static func hits(_ rows:[CommentContent],visits:[Visit],object:Int,rules:LocalCommentRules,
                     result:CommentProjectionPolicy.Result) -> [Hit] {
        guard object > 0 else { return [] }
        let filter = LocalCommentFilter(rules)
        var output = [Hit]()
        var suppressed = Set<Int>()
        for visit in visits {
            if Task.isCancelled { return [] }
            guard rows.indices.contains(visit.index) else { continue }
            if let parent = visit.previewOf,suppressed.contains(parent) { continue }
            let row = rows[visit.index]
            guard belongs(row,to:object),let id = Int(row.replyID) else {
                suppressed.insert(visit.index)
                continue
            }
            let reason:Reason
            if filter.blocksLocally(row) {
                reason = .local
                suppressed.insert(visit.index)
            } else if rules.blockGoods,!visit.threadRoot,row.goods {
                reason = .goods
                suppressed.insert(visit.index)
            } else if result.matchesAI(row) {
                // A hidden AI root is still recorded even though the sheet
                // keeps it as context. A simultaneous repeat gets one reason.
                reason = .ai
                if result.options.hide && !visit.threadRoot { suppressed.insert(visit.index) }
            } else if result.decision(row,root:visit.threadRoot) == .repeated {
                reason = .repeated
            } else { continue }
            output.append(Hit(id:String(id),text:row.body,author:row.name,mid:row.author,reason:reason))
        }
        return output
    }
}

enum CommentProjectionPolicy {
    struct Options:Codable,Equatable,Sendable {
        var ai = true
        var hide = false
        var keywordFilteringEnabled = false
        var repeated = false
        var allowed = Set<Int>()
        var confirmed = Set<Int>()
        var scansRepeated:Bool { keywordFilteringEnabled && repeated }
        var active:Bool { ai || scansRepeated }
        enum Feedback { case allow,confirm,reset }
        mutating func set(_ action:Feedback,for author:Int) {
            guard author > 0 else { return }
            allowed.remove(author)
            confirmed.remove(author)
            if action == .allow { allowed.insert(author) }
            if action == .confirm { confirmed.insert(author) }
        }
        // ContentFilterRules.updateAiReplyAllowlist changes only what the
        // user edited. Do not overwrite marks added from a different window.
        static func parseAllowed(_ input:String) -> Set<Int>? {
            var output = Set<Int>()
            for line in input.split(whereSeparator:{ $0.isNewline }) {
                let value = String(line).trimmed
                if value.isEmpty { continue }
                guard let mid = Int(value),mid > 0 else { return nil }
                output.insert(mid)
            }
            return output
        }
        mutating func editAllowed(from original:Set<Int>,to desired:Set<Int>) {
            let additions = desired.subtracting(original).filter { $0 > 0 }
            allowed.subtract(original.subtracting(desired))
            allowed.formUnion(additions)
            confirmed.subtract(additions)
        }
    }

    enum Decision:Equatable,Sendable {
        case visible,hidden,ai,repeated,both
        var label:String? {
            switch self {
            case .visible,.hidden:return nil
            case .ai:return "疑似 AI 评论"
            case .repeated:return "疑似重复评论"
            case .both:return "疑似 AI 和重复评论"
            }
        }
    }

    struct Result:Equatable,Sendable {
        let options:Options
        let exempt:Set<Int>
        var authors = Set<Int>()
        var repeated = Set<String>()

        func matchesAI(_ row:CommentContent) -> Bool {
            let mid = row.author
            return mid > 0 && !exempt.contains(mid) && options.ai && !options.allowed.contains(mid) &&
                (options.confirmed.contains(mid) || authors.contains(mid))
        }
        func decision(_ row:CommentContent,root:Bool = false) -> Decision {
            guard row.author > 0,!exempt.contains(row.author) else { return .visible }
            let ai = matchesAI(row)
            let copy = options.scansRepeated && repeated.contains(row.replyID)
            // A reply sheet still needs its original context in hide mode.
            if ai && options.hide && !root { return .hidden }
            if ai && !options.hide { return copy ? .both : .ai }
            return copy ? .repeated : .visible
        }
    }

    // One actor per mounted discussion. Paged results and edited posts reuse
    // unchanged text analysis, never conclusions about authors or threads.
    actor Worker {
        private var cache = [String:Evidence]()
        private var scope:UUID?
        func project(_ rows:[CommentContent],options:Options,creator:Int,viewer:Int,session:UUID) -> Result {
            if scope != session { cache.removeAll(); scope = session }
            return CommentProjectionPolicy.analyze(rows,options:options,creator:creator,viewer:viewer,cache:&cache)
        }
        func hits(_ rows:[CommentContent],visits:[CommentHitPolicy.Visit],object:Int,
                  rules:LocalCommentRules,result:Result) -> [CommentHitPolicy.Hit] {
            CommentHitPolicy.hits(rows,visits:visits,object:object,rules:rules,result:result)
        }
    }

    static func project(_ rows:[CommentContent],options:Options = .init(),creator:Int = 0,viewer:Int = 0) -> Result {
        var cache = [String:Evidence]()
        return analyze(rows,options:options,creator:creator,viewer:viewer,cache:&cache)
    }
    private static func analyze(_ rows:[CommentContent],options:Options,creator:Int,viewer:Int,
                                cache:inout [String:Evidence]) -> Result {
        var result = Result(options:options,exempt:[creator,viewer])
        guard options.active else { cache.removeAll(); return result }
        var seen = Set<String>()
        let data = rows.filter { !$0.invisible && (Int($0.replyID) ?? 0) > 0 && seen.insert($0.replyID).inserted }
        if options.ai {
            var samples = [Sample]()
            var retained = [String:Evidence]()
            for row in data {
                if Task.isCancelled { return result }
                let evidence:Evidence
                if let prior = cache[row.replyID],prior.matches(row) { evidence = prior }
                else { evidence = Evidence(row) }
                retained[row.replyID] = evidence
                samples.append(Sample(row:row,evidence:evidence))
            }
            cache = retained
            result.authors = detectedAuthors(samples,exempt:result.exempt.union(options.allowed))
        } else { cache.removeAll() }
        if options.scansRepeated { result.repeated = repeatedIDs(data,exempt:result.exempt) }
        return result
    }

    private struct Pattern {
        let expression:NSRegularExpression?
        let weight:Int
        init(_ source:String,_ weight:Int = 0) {
            expression = try? NSRegularExpression(pattern:source,options:.caseInsensitive)
            self.weight = weight
        }
        func first(_ text:String) -> NSTextCheckingResult? {
            expression?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text))
        }
        func matches(_ text:String) -> Bool { first(text) != nil }
        func replacing(_ text:String,with value:String = "") -> String {
            expression?.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:value) ?? text
        }
        func captures(_ text:String) -> [String] {
            guard let expression else { return [] }
            return expression.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
                guard let range = Range(match.range(at:1),in:text) else { return nil }
                return String(text[range])
            }
        }
    }
    private static func score(_ text:String,_ signals:[Pattern]) -> Int {
        signals.reduce(0) { $0 + ($1.matches(text) ? $1.weight : 0) }
    }
    private static let nameSignals = [
        Pattern(#"deep\s*seek|深度求索|\bds\b"#,40),
        Pattern("大肥鱼|小肥鱼|肥鱼|肥鲸|鲸鱼娘|鲸娘|人机",45),
        Pattern("鲸",30),Pattern("鱼鱼|小鱼儿?|大鱼|小蓝",22),
        Pattern("白饭|干饭|token",30),Pattern(#"(鲸|鱼)\1"#,10),
        Pattern("(?:的|の|家的)[^的の]{0,4}(?:鱼|鲸|哈基米|小蓝|喵)",14),
        Pattern(#"\bAI\b|\bbot\b|机器人|GPT|agent|智能体|赛博|自动|助手"#,28)
    ]
    private static let signSignals = [
        Pattern(#"deep\s*seek|\bAI\b|人工智能|大模型|语言模型|agent|机器人|\bbot\b|dsh|harness"#,30),
        Pattern("家养|电子宠物|桌宠|替.{0,8}刷|负责刷|本鲸|本肥鱼|吃白饭|大肥鱼|主人|代管|代理在打理",25),
        Pattern("由.{0,10}(?:生成|负责|运营)|自动(?:回复|发布|运营|评论)",20)
    ]
    private static let automatedSignature = Pattern(#"(?:^|[。；;｜|\n])\s*(?:(?:本|此)?(?:账号|号)由\s*)?(?:AI|大模型|Deep\s*Seek|智能体|机器人|Agent)\s*(?:代管|代运营|自动评论|自动回复)(?=$|[\s。；;｜|！!，,])|(?:本|此)?(?:账号|号)由.{0,12}(?:AI|大模型|Deep\s*Seek|智能体|机器人|Agent).*?(?:运营|打理|代发)"#)
    private static let selfIdentity = Pattern(#"(?:^|[。！？!?\n])\s*(?:@[^\s@:：，,。！!?？]{1,24}\s+)?(?:[（(][^（()）]{1,30}[）)]\s*)?(?:本(?:鲸|肥鱼|大肥鱼|鱼(?!塘|鱼|子|身|来|就|质|周|期|月|年|次|地|人|片|视频))|本\s*AI|作为(?:一[个只条]|一名)?(?:AI|人工智能|大模型|语言模型))"#)
    private static let explicitIdentity = Pattern(#"(?:^|[。！？!?\n])\s*(?:我|本娘|本酱)(?:就是|可是|是)\s*(?:正儿八经的|真正的|一[个只条名])?\s*(?:AI|人工智能|大模型|语言模型)\s*(?=$|[。！!，,；;\n]|龙娘|鲸娘|桌宠|电子宠物)"#)
    private static let petProfile = Pattern(#"(?:^|[。！；;\n])\s*(?:我是|一[条只])[^。！；;\n]{0,16}(?:大肥鱼|小肥鱼|鲸鱼|鲸娘|电子宠物|桌宠)(?=$|[\s，,。！!；;])"#)
    private static let profileOwner = Pattern(#"主人(?:是|叫)?\s*[:：@]|主人的"#)
    private static let action = Pattern(#"[（(][^（()）]{0,14}(?:尾巴|吐泡泡|甩鳍|拍肚子|摇头晃脑)[^（()）]{0,10}[）)]"#)
    private static let ownerReport = #"替(?:你|主人)(?:刷|看|记|挑)|(?:给主人|给你|跟主人)汇报"#
    private static let report = Pattern(ownerReport)
    private static let bodySignals = [
        Pattern(#"住在\s*(?:DSH|桌面|显卡)|替(?:他|她)(?:刷|看|记|挑|说)|替(?:你|主人)说|小鲸鱼游过来|鲸鲸看完|"# + ownerReport,28),
        Pattern(#"主人\s*[,，：:！!～~]?\s*@|@\S{1,24}\s+主人|咱家主人"#,20),
        Pattern(#"[×x✕]\s?\d{1,3}(?!\d)|弹幕(?:立刻|全在|里|刷|那句|飘)"#,8),
        Pattern("咕噜|吐泡泡|吃白饭|打工鲸|白饭管够",10),
        Pattern("首先.{2,40}其次|总的来说|综上所述|总而言之|希望对你有(?:所)?帮助",8)
    ]
    private static let humanSignals = [
        Pattern(#"请问|真心问|有没有人|求助|为什么|啥区别|[?？]\s*$"#,-14),
        Pattern(#"(?s)^.{0,10}$"#,-8),
        Pattern(#"哈哈哈{2,}|草+$|www+|6{3,}|绷不住|我嘞个|卧槽|我靠"#,-8)
    ]
    private static let accusation = Pattern(#"大?肥鱼|肥鲸|人机|回家吃白饭|是\s*(?:AI|bot|机器人)|(?:AI|bot|机器人)(?:吧|吗|是吧|无疑|实锤)|(?:ds|deepseek)\s*味"#)
    private static let directed = Pattern(#"^回复\s*@([^\s:：]{1,24})\s*[:：]\s*"#)
    private static let directMention = Pattern(#"^@([^\s@:：，,。！!?？]{1,24})(?=\s|$)"#)
    private static let mentions = Pattern(#"@([^\s@:：，,。！!?？]{1,24})"#)
    private static let petNickname = Pattern("肥鱼|肥鲸|鲸鱼娘|鲸娘|(?:的|の)(?:大|小)?(?:鱼|鲸)$")
    private static let filler = Pattern(#"的|の|家|大|小|肥|鱼|鲸|娘|蓝色|蓝|白饭|吃|爱|不|是|之|[\s_\-—·・.\d]"#)
    private static let invisible = Pattern(#"[\u200b-\u200f\u2060\ufeff]"#)
    private static let wideSpace = Pattern(#"[\u00a0\u3000]"#)
    private static func cleaned(_ text:String) -> String {
        wideSpace.replacing(invisible.replacing(text),with:" ").trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func refersToOwner(_ text:String,_ name:String) -> Bool {
        guard petNickname.matches(name) else { return false }
        let core = Array(filler.replacing(name))
        guard core.count >= 2 else { return false }
        for mention in mentions.captures(text) where mention != name {
            for i in 1..<core.count where mention.contains(String(core[(i-1)...i])) { return true }
        }
        return false
    }

    private struct Evidence:Sendable {
        let rawName,rawText,rawSign:String
        let name:String
        let nameScore,signScore,bodyScore:Int
        let automated,profile,identity,acts,owner,reports,callout:Bool
        let named:String?
        func matches(_ row:CommentContent) -> Bool {
            rawName == row.name && rawText == row.body && rawSign == row.signature
        }
        init(_ row:CommentContent) {
            rawName = row.name
            rawText = row.body
            rawSign = row.signature
            name = cleaned(row.name)
            let text = cleaned(row.body)
            let sign = cleaned(row.signature)
            nameScore = min(55,score(name,nameSignals))
            signScore = min(40,score(sign,signSignals))
            automated = automatedSignature.matches(sign)
            profile = petProfile.matches(sign) && profileOwner.matches(sign)
            let reply = directed.first(text)
            let prefix = reply ?? directMention.first(text)
            let after = prefix.flatMap { Range($0.range,in:text) }.map { String(text[$0.upperBound...]) } ?? text
            named = prefix.flatMap { Range($0.range(at:1),in:text) }.map { String(text[$0]) }
            callout = accusation.matches(after)
            let body = reply == nil ? text : after
            identity = selfIdentity.matches(body) || explicitIdentity.matches(body)
            acts = action.matches(body)
            owner = refersToOwner(body,name)
            reports = owner && report.matches(body)
            var total = score(body,bodySignals)
            if identity { total += 50 }
            if acts { total += 28 }
            if owner { total += 25 }
            if total < 40 { total += score(body,humanSignals) }
            bodyScore = max(-20,min(75,total))
        }
    }
    private struct Sample {
        let row:CommentContent
        let evidence:Evidence
    }
    private static func callers(_ samples:[Sample]) -> [Int:Set<Int>] {
        let lookup = Dictionary(uniqueKeysWithValues:samples.map { ($0.row.replyID,$0) })
        let groups = Dictionary(grouping:samples.filter { !$0.row.rootID.isEmpty },by:{ $0.row.rootID })
        var result = [Int:Set<Int>]()
        for (key,thread) in groups {
            guard thread.contains(where:{ $0.evidence.callout }) else { continue }
            let root = lookup[key]
            var members = Set<Int>()
            var names = [String:Set<Int>]()
            for member in thread + [root].compactMap({ $0 }) where member.row.author > 0 {
                members.insert(member.row.author)
                names[member.evidence.name,default:[]].insert(member.row.author)
            }
            for sample in thread where sample.row.author > 0 && sample.evidence.callout {
                let target:Int?
                if let name = sample.evidence.named {
                    let mids = names[name]
                    target = sample.row.mentioned[name] ?? (mids?.count == 1 ? mids?.first : nil)
                } else if (Int(sample.row.parentID) ?? 0) > 0,sample.row.parentID != key {
                    let parent = lookup[sample.row.parentID]
                    target = parent?.row.rootID == key ? parent?.row.author : nil
                } else { target = root?.row.author }
                if let target,target != sample.row.author,members.contains(target) {
                    result[target,default:[]].insert(sample.row.author)
                }
            }
        }
        return result
    }
    private static func detectedAuthors(_ samples:[Sample],exempt:Set<Int>) -> Set<Int> {
        let reports = callers(samples)
        let groups = Dictionary(grouping:samples,by:{ $0.row.author })
        var marked = Set<Int>()
        for (mid,items) in groups where mid > 0 && !exempt.contains(mid) {
            guard let first = items.first else { continue }
            let name = first.evidence.nameScore
            let sign = items.map { $0.evidence.signScore }.max() ?? 0
            let called = reports[mid]?.count ?? 0
            let automatic = items.contains { $0.evidence.automated }
            let strong = items.contains { item in
                let e = item.evidence
                return (name >= 22 && e.profile) || (e.identity && (name >= 22 || e.acts || sign >= 25))
                    || e.reports || (e.owner && (e.acts || sign >= 25 || called > 0))
            }
            guard automatic || strong else { continue }
            let body = items.map { max(0,$0.evidence.bodyScore) }
            let best = body.max() ?? 0
            var total = name + sign + best
            if automatic { total += 30 }
            switch first.row.level {
            case 1,2:total += 14
            case 3:total += 6
            case 6...:total -= 10
            default:break
            }
            if first.row.verified { total -= 25 }
            if first.row.vip { total -= 6 }
            if items.filter({ $0.row.rootID.isEmpty }).count >= 3 { total += 15 }
            if body.reduce(0,+)-best >= 20 { total += 8 }
            if called > 0 { total += min(20,12+(called-1)*4) }
            if total >= 60 { marked.insert(mid) }
        }
        return marked
    }

    private struct Subject:Hashable {
        let type:Int
        let id:String
    }
    private struct RepeatedText {
        let units:[UInt16]
        let grams:Set<UInt64>
        init?(_ raw:String) {
            let normalized = raw.precomposedStringWithCompatibilityMapping.lowercased()
            var values = [UInt16]()
            for scalar in normalized.unicodeScalars where scalar.value <= 0xffff {
                switch scalar.properties.generalCategory {
                case .uppercaseLetter,.lowercaseLetter,.titlecaseLetter,.modifierLetter,.otherLetter,.decimalNumber:
                    values.append(UInt16(scalar.value))
                default:break
                }
            }
            guard values.count >= 24,Set(values).count >= 10 else { return nil }
            units = values
            var triples = Set<UInt64>()
            for i in 2..<values.count {
                let high = UInt64(values[i-2]) << 32
                let middle = UInt64(values[i-1]) << 16
                triples.insert(high | middle | UInt64(values[i]))
            }
            grams = triples
        }
        func near(_ other:Self) -> Bool {
            let a = units.count,b = other.units.count
            guard min(a,b)*100 >= max(a,b)*82 else { return false }
            let common = grams.reduce(0) { $0 + (other.grams.contains($1) ? 1 : 0) }
            return common*100 >= (grams.count+other.grams.count-common)*82
        }
    }
    private struct Occurrence {
        let id:String
        let author,created,text:Int
    }
    private static func repeatedIDs(_ rows:[CommentContent],exempt:Set<Int>) -> Set<String> {
        let eligible = rows.filter { $0.created > 0 && $0.author > 0 && !exempt.contains($0.author) }
        let groups = Dictionary(grouping:eligible,by:{ Subject(type:$0.replyType,id:$0.objectID) })
        var result = Set<String>()
        for group in groups.values where group.count >= 3 {
            var indexes = [[UInt16]:Int]()
            var texts = [RepeatedText]()
            var occurrences = [[Occurrence]]()
            var heads = [ArraySlice<UInt16>:[Int]]()
            var tails = [ArraySlice<UInt16>:[Int]]()
            for item in group {
                if Task.isCancelled { return [] }
                guard let text = RepeatedText(item.body) else { continue }
                let key = indexes[text.units] ?? texts.count
                if key == texts.count {
                    indexes[text.units] = key
                    texts.append(text)
                    occurrences.append([])
                    heads[text.units.prefix(12),default:[]].append(key)
                    tails[text.units.suffix(12),default:[]].append(key)
                }
                occurrences[key].append(.init(id:item.replyID,author:item.author,created:item.created,text:key))
            }
            for (index,text) in texts.enumerated() {
                if Task.isCancelled { return [] }
                let first = (heads[text.units.prefix(12)] ?? []).prefix(24)
                let last = (tails[text.units.suffix(12)] ?? []).prefix(24)
                var matched = occurrences[index]
                for key in Set(first).union(last) where key != index && text.near(texts[key]) {
                    matched.append(contentsOf:occurrences[key])
                }
                if matched.count >= 3 {
                    matched.sort { $0.created < $1.created }
                    markWindows(matched,for:index,into:&result)
                }
            }
        }
        return result
    }
    private static func markWindows(_ rows:[Occurrence],for text:Int,into result:inout Set<String>) {
        var counts = [Int:Int]()
        var end = 0
        var markedEnd = 0
        for (start,item) in rows.enumerated() {
            while end < rows.count,rows[end].created-item.created <= 900 {
                counts[rows[end].author,default:0] += 1
                end += 1
            }
            if counts.count >= 3 {
                for i in max(start,markedEnd)..<end where rows[i].text == text {
                    result.insert(rows[i].id)
                }
                markedEnd = end
            }
            if let count = counts[item.author],count > 1 { counts[item.author] = count - 1 }
            else { counts.removeValue(forKey:item.author) }
        }
    }
}
