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
    // ContentFilterProjection.mapLatest and ReplyPreviewState.projectedSeed.
    // A supplement can enter the raw model before its display projection is
    // ready. While waiting, keep only unchanged, previously displayed sources.
    // Parent-page and dialog evidence alone never grants display permission.
    struct Coverage {
        private struct Key:Hashable {
            let root,id:String
            init(_ row:CommentContent) { root = row.rootID; id = row.replyID }
        }
        private var accepted:[Key:CommentContent] = [:]
        init(rows:[CommentContent] = [],visits:[CommentHitPolicy.Visit] = []) {
            for visit in visits where rows.indices.contains(visit.index) {
                let row = rows[visit.index]
                guard (Int(row.replyID) ?? 0) > 0 else { continue }
                let key = Key(row)
                if accepted[key] == nil { accepted[key] = row }
            }
        }
        func includes(_ row:CommentContent) -> Bool { accepted[Key(row)] == row }
    }

    // The comment-rep extension consumes text as well as ids. Replacing a
    // reply in place must invalidate its timestamp label and lottery fold.
    struct SummaryRow:Equatable {
        let id,body:String
        static func source(_ rows:[Remark]) -> [Self] {
            rows.prefix(250).map { Self(id:$0.id,body:String($0.text.prefix(1500))) }
        }
    }

    struct Options:Codable,Equatable,Sendable {
        var ai = true
        var hide = false
        var keywordFilteringEnabled = false
        var repeated = false
        var allowed = Set<Int>()
        var confirmed = Set<Int>()
        // Older saved rules have no engine selection.
        var scoreEachReply:Bool?
        var perReply:Bool {
            get { scoreEachReply == true }
            set { scoreEachReply = newValue ? true : nil }
        }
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

    // DualEngineReplyDetector.toCommentMeta. A change to the original
    // comment, author or protections invalidates this reply's score.
    struct ScoreInput:Equatable,Sendable {
        let name,message:String
        let author,level,likes:Int
        let senior:Bool
        init(_ row:CommentContent) {
            name = row.name
            message = row.body
            author = row.author
            level = row.level
            likes = row.likeCount
            senior = row.senior
        }
    }
    private struct Scored:Sendable {
        let input:ScoreInput
        let blocked:Bool
    }
    struct Result:Equatable,Sendable {
        let options:Options
        let exempt:Set<Int>
        var authors = Set<Int>()
        var repeated = Set<String>()
        var scoredReplies = [String:ScoreInput]()

        func matchesAI(_ row:CommentContent) -> Bool {
            let mid = row.author
            guard mid > 0,!exempt.contains(mid),options.ai,!options.allowed.contains(mid) else { return false }
            if options.confirmed.contains(mid) { return true }
            if options.perReply {
                guard !row.invisible,let hit = scoredReplies[row.replyID] else { return false }
                return hit == ScoreInput(row)
            }
            return authors.contains(mid)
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
        private var scores = [String:Scored]()
        private var scope:UUID?
        func project(_ rows:[CommentContent],options:Options,creator:Int,viewer:Int,session:UUID) -> Result {
            if scope != session { cache.removeAll(); scores.removeAll(); scope = session }
            return CommentProjectionPolicy.analyze(rows,options:options,creator:creator,viewer:viewer,
                                                    cache:&cache,scores:&scores)
        }
        func hits(_ rows:[CommentContent],visits:[CommentHitPolicy.Visit],object:Int,
                  rules:LocalCommentRules,result:Result) -> [CommentHitPolicy.Hit] {
            CommentHitPolicy.hits(rows,visits:visits,object:object,rules:rules,result:result)
        }
    }

    static func project(_ rows:[CommentContent],options:Options = .init(),creator:Int = 0,viewer:Int = 0) -> Result {
        var cache = [String:Evidence]()
        var scores = [String:Scored]()
        return analyze(rows,options:options,creator:creator,viewer:viewer,cache:&cache,scores:&scores)
    }
    private static func analyze(_ rows:[CommentContent],options:Options,creator:Int,viewer:Int,
                                cache:inout [String:Evidence],scores:inout [String:Scored]) -> Result {
        var result = Result(options:options,exempt:[creator,viewer])
        if !options.ai || !options.perReply { scores.removeAll() }
        guard options.active else { cache.removeAll(); return result }
        var seen = Set<String>()
        let data = rows.filter { !$0.invisible && (Int($0.replyID) ?? 0) > 0 && seen.insert($0.replyID).inserted }
        if options.ai && options.perReply {
            cache.removeAll()
            var retained = [String:Scored]()
            for row in data {
                if Task.isCancelled { return result }
                guard row.author > 0,!result.exempt.contains(row.author),!options.allowed.contains(row.author) else { continue }
                let input = ScoreInput(row)
                let scored:Scored
                if let prior = scores[row.replyID],prior.input == input { scored = prior }
                else { scored = Scored(input:input,blocked:HeuristicScorer.score(input) >= 3) }
                retained[row.replyID] = scored
                if scored.blocked { result.scoredReplies[row.replyID] = input }
            }
            scores = retained
        } else if options.ai {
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

    // HeuristicScorer.kt, DualEngineFilterConfig and the high-confidence
    // branch of CommentFilterEngine.evaluateHybrid. The optional ONNX pack
    // and Android JNI runtime are absent. Never turn a gray-zone score into
    // an invented probability or substitute a service for local inference.
    enum HeuristicScorer {
        private static let quotedReply = Pattern(#"^回复\s*@[\s\S]{0,40}?\s*[:：]\s*"#,ignoreCase:false)
        private static let notButEr = Pattern(#"(?:从来)?(?:不是|并非)[^。！？\n]{1,28}[，,、 ]*而是"#,ignoreCase:false)
        private static let notButShort = Pattern(#"(?:从来)?(?:不是|并非)[^。！？\n]{1,24}[，,]\s*是(?![的吗嘛呢吧啊个种样])"#,ignoreCase:false)
        private static let notInButIn = Pattern(#"不在(?:于)?[^。！？\n]{1,22}[，,]\s*在(?:于)?"#,ignoreCase:false)
        private static let notCallCall = Pattern(#"(?:这|那)?不叫[^。！？\n]{1,14}[，, ]+(?:这|那)?叫"#,ignoreCase:false)
        private static let ratherThan = Pattern(#"与其说?[^。！？\n]{1,24}[，, ]*不如"#,ignoreCase:false)
        private static let seemsActually = Pattern(#"看似[^。！？\n]{1,22}[，, ]*(?:实则|其实)"#,ignoreCase:false)
        private static let surfaceEssence = Pattern(#"表面上?[^。！？\n]{1,20}[，, ]*(?:实际|实则|本质|背后)"#,ignoreCase:false)
        private static let notOnlyBut = Pattern(#"不仅[^。！？\n]{1,24}[，, ]*(?:更是|而是|而且)"#,ignoreCase:false)
        private static let elevateEnd = Pattern(#"(?:真正的[^，。！？\n]{1,10}(?:从来不是|在于|永远是)|最好的[^，。！？\n]{1,10}(?:从来不是|永远是|就是)|这(?:或许|大概|也许)?就是[^，。！？\n]{1,14}的(?:意义|魅力|真相|本质|价值|浪漫|底气))"#,ignoreCase:false)
        private static let engageTail = Pattern(#"(?:你觉得呢|你怎么看|大家怎么看|你们怎么看|欢迎(?:在)?评论区(?:聊聊|讨论|交流|留言|分享)|对此你怎么看|你有过类似(?:的)?经历吗)[？?！!。~\s]*$"#,ignoreCase:false)
        private static let dsAckRen = Pattern(#"(?:这(?:条|句|个|点|话|份|评价|段|波|事|单子|理|逻辑)?|半句|前半句|后半句|这点|这句|这条|本[鱼魚鲸鯨])(?:也|都|先|只)?认(?![识为真错人得])|(?:我|咱)认(?:了|一半|它|这个|这句|这条|大半)"#,ignoreCase:false)
        private static let dsNoteDown = Pattern(#"(?:我|本[鱼魚鲸鯨]|先|这句|这条|这(?:个|份|段))?(?:记下|记住|抄走|收下|收着|抄作业)了|先(?:收藏|存着|存了|码住|记着|记个|标上)|(?:来)?(?:交作业|销[个]?账)|给自己(?:定|划|加|补)(?:了|的|死|一)|立的规矩"#,ignoreCase:false)
        private static let dsWatchReact = Pattern(#"^(?:看完了|看过了|刚看完)(?:[。，,！! ]|$)|(?:看完|听完|看到(?:一半|最后|这里|那段)?|刷到这(?:条|里)?|笑完)[^。！？\n]{0,8}(?:后背发凉|后背有点凉|背后一凉|有点心虚|心虚|沉默了|坐不住|笑不太出来|心里发紧|心里有点凉|鼻尖.{0,3}发酸|胸口发闷)|(?:看到|玩到|数到|翻到|听到)(?:最后|一半|第[二三四五]遍)才(?:反应过来|发现|意识到)|(?:看到|看|听|刷|读|数|翻)(?:了一半|到一半|到最后|到第[二三四五]遍)[^。！？\n]{0,10}(?:发现|直接|默默|停了|愣了)|原来[^，。！？\n]{2,26}[，, ]*(?:怪不得|难怪)"#,ignoreCase:false)
        private static let dsSuperlative = Pattern(#"(?:最(?:戳|扎|狠|妙|服|绝|值钱|难得|要命|吓人|瘆人|上头|打动|坐不住|实在|离谱|好笑|该记|损|讽刺|说明问题))(?:我|人|的|之处|一[句条个处环])|(?:整篇|全片|整期|全场|整栋楼)里?最"#,ignoreCase:false)
        private static let dsCompare = Pattern(#"比[^，。！？\n]{1,15}(?:难多了|值钱|高级多了|吓人多了|狠多了|管用|实在|好看|有用|累多了|可怕|有意思多了|还狠|还吓人|还离谱|还扎心|还绝|还吵|还瘆人|还讲究|还自在|还大|更像|更难得|更值得|更要紧|更催人|更耐|高一档)"#,ignoreCase:false)
        private static let dsPointer = Pattern(#"(?:这(?:一)?(?:句|条|段|份|套|波|单子|榜单|片单|思路|设计|设定|反转|排法|比喻|玩法|发现|画面|合集|规矩|分寸|闭环|边界))(?:我|最|太|比|真|直接|确实|反倒|才|挺|够|很|是真|比我想)|那(?:一)?(?:句|段)[「『“]"#,ignoreCase:false)
        private static let dsEvalNouns = Pattern(#"分寸感?|边界感?|违和感|后劲|免死金牌|挡箭牌|护身符|走马灯|两码事|两回事|说得对[，。]|说到点[子]?上|说到我心坎|顺手"#,ignoreCase:false)
        private static let essencePhrases = Pattern(#"本质上是|核心在于|归根结底|换句话说|某种意义上|从某种程度上|恰恰说明|恰恰证明|不得不说|不可否认|令人深思|值得深思|发人深省|引人深思|耐人寻味|细思极恐|醍醐灌顶|一针见血|精准戳中|精准踩中|精准拿捏|戳中了|道出了|映射出|折射出"#,ignoreCase:false)
        private static let abstractCliches = Pattern(#"情绪价值|底层逻辑|双向奔赴|降维打击|形成闭环|精神内耗|松弛感|钝感力|主体性|宏大叙事|消费主义|具象化|同频共振|与自己和解|自我和解|体面退场|人间清醒|共情能力|破局之道|正向反馈|延迟满足|认知差|信息差"#,ignoreCase:false)
        private static let transitionStructure = Pattern(#"首先|其次|再次|最后|一方面|另一方面|总而言之|综上所述|综上"#,ignoreCase:false)
        private static let personaSelf = Pattern(#"本(?:肥|大肥|姬|小)?[鱼魚鲸鯨]|(?:我|咱|人家|本小姐)(?:就是|也是|只是|大概也算|算)(?:一条|一只|这|那)?[^，。！？\n]{0,8}[鱼魚鲸鯨]|作为(?:一条|一只)[^，。！？\n]{0,8}[鱼魚鲸鯨]|^主人[，,！!~～ ]|@[\w\u4e00-\u9fa5-]+\s+主人(?![的说])|主人[，,！!~～](?:快|看|这|咱|我|别|给|帮|你)|[，,。 ]库[。\.…~～]*$|(?<![a-zA-Z])mer(?![a-zA-Z])|(?:尾巴|尾鳍|鱼鳍)[^，。！？\n]{0,8}(?:摇|甩|翘|收|拍|藏|炸毛|打|扇|立|晃)"#)
        private static let cornerQuote = Pattern(#"[「『][^」』\n]{1,24}[」』]"#,ignoreCase:false)
        private static let dash = Pattern(#"——|--|[\u2014\u2015\u2500]{2}"#,ignoreCase:false)
        private static let panguNumUnit = Pattern(#"\d+(?:\.\d+)?%? [\u4e00-\u9fff]"#,ignoreCase:false)
        private static let panguAny = Pattern(#"[\u4e00-\u9fff] [A-Za-z0-9]|[A-Za-z0-9] [\u4e00-\u9fff]"#,ignoreCase:false)
        private static let dunhao = Pattern(#"、"#,ignoreCase:false)
        private static let bulletLine = Pattern(#"(?:^|\n)\s*(?:[1-9][.、)]|[①②③④⑤⑥]|[-•▪]\s|[📌💡✨🔥👉✅❗🌟])"#,ignoreCase:false)
        private static let quotedSpan = Pattern(#"[“「"][^”」"]*[”」"]"#,ignoreCase:false)
        private static let atBody = Pattern(#"(?:^|[^\w.+-])@[\w\u4e00-\u9fa5\u3040-\u30ff\uac00-\ud7af-]+"#,ignoreCase:false)
        private static let atTail = Pattern(#"@[\w\u4e00-\u9fa5\u3040-\u30ff\uac00-\ud7af-]+\s*$"#,ignoreCase:false)
        private static let atSpanForSpace = Pattern(#"\s*@[\w\u4e00-\u9fa5\u3040-\u30ff\uac00-\ud7af-]+\s*"#,ignoreCase:false)
        private static let cjkSpaceCjk = Pattern(#"[\u4e00-\u9fff] [\u4e00-\u9fff]"#,ignoreCase:false)
        private static let kaomoji = Pattern(#"\([￣・｡¬ºωﾟ∀`´^_v=•̀ㅂ•́\s\u00b0\u2267\u2266\u25bd\u25e1\u30fb\uff65\u2565\u25cb]+\)|[ㄟ♪✧]|(?<![a-zA-Z])(?:awa|qwq|ovo|uvu)(?![a-zA-Z])"#)
        private static let defaultBiliName = Pattern(#"^bili_\d{6,}$"#)
        private static let timestamp = Pattern(#"(?<!\d)\d{1,2}[:：]\d{2}(?!\d)|\d+\s*分\s*\d+\s*秒"#,ignoreCase:false)
        private static let biliEmoteAny = Pattern(#"\[[^\[\]\n]{1,22}\]"#,ignoreCase:false)
        private static let biliEmoteDouble = Pattern(#"\]\["#,ignoreCase:false)
        private static let multiPunct = Pattern(#"[？?]{2,}|[！!]{2,}|[。\.]{3,}|[，,]{2,}"#,ignoreCase:false)
        private static let humanSlang = Pattern(#"哈哈哈哈|哈哈哈|卧槽|我草|我靠|我擦|牛逼|牛魔|逆天|抽象|好家伙|救命|真香|整活|乐子|寄了|润了|麻了|神人|南蚌|蚌不住|难绷|闹麻|没招了|这一块|属于是|啥玩意|干嘛|咋|嘛呢|啊？|什么鬼|他妈|气笑|乐死|福寿螺|赛博藤壶|遛狗不[拴牵]绳|ai味|人机味|拉黑|污染评论区|水军|串子|伪人|魔怔|(?<![a-zA-Z])(?:nb|tmd|tm|sb|666|233|yyds|awsl|plq|yysy|bro|wc|be\s*like)(?![a-zA-Z])"#)
        private static let humanDiscourse = Pattern(#"，但是|如果.{2,18}的话|有没有.{1,10}(?:知道|懂|推荐|科普|说说)|请问|问一下|求一下|怎么会|为什么.{2,16}[？?]$"#,ignoreCase:false)
        private static let techSpecific = Pattern(#"\d+(?:\.\d+)?(?:cm|mm|nm|ms|ns|Hz|MHz|GHz|fps|W|度|元|日元|块|斤|克|米|公里|GB|TB|MB|条|转|岁)(?![A-Za-z])"#)

        static func score(_ meta:ScoreInput) -> Float {
            let body = quotedReply.replacing(meta.message).trimmed
            let length = body.utf16.count
            guard length >= 6 else { return 0 }
            var text:Float = 0
            if notButEr.matches(body) || notButShort.matches(body) { text += 2.4 }
            if notInButIn.matches(body) { text += 2.3 }
            if notCallCall.matches(body) { text += 2 }
            if ratherThan.matches(body) { text += 2.4 }
            if seemsActually.matches(body) { text += 2.2 }
            if surfaceEssence.matches(body) { text += 2.2 }
            if notOnlyBut.matches(body) { text += 1.3 }
            if elevateEnd.matches(body) { text += 2.2 }
            if engageTail.matches(body) { text += 1.8 }

            if dsAckRen.matches(body) { text += 2.2 }
            if dsNoteDown.matches(body) { text += 2.1 }
            if dsWatchReact.matches(body) { text += 2 }
            if dsSuperlative.matches(body) { text += 1.8 }
            if dsCompare.matches(body) { text += 1.7 }
            if dsPointer.matches(body) { text += 1.7 }
            text += min(2.6,Float(dsEvalNouns.distinct(body))*1.3)
            text += min(3.6,Float(essencePhrases.distinct(body))*1.3)
            text += min(3.2,Float(abstractCliches.distinct(body))*1.1)
            if transitionStructure.distinct(body) >= 2 { text += 1.8 }
            if personaSelf.matches(body) { text += 1.6 }

            let corners = cornerQuote.count(body)
            if corners > 0 { text += corners == 1 ? 2.6 : 3.8 }
            let dashes = dash.count(body)
            if dashes > 0 { text += dashes == 1 ? 2 : 3 }
            if panguNumUnit.matches(body) { text += 2.2 }
            else if panguAny.matches(body) { text += 1.7 }
            if dunhao.matches(body) { text += 1.2 }
            let mentioned = body.contains("@")
            if mentioned {
                let unquoted = quotedSpan.replacing(body)
                if atBody.matches(unquoted) {
                    text += (unquoted.hasPrefix("@") || atTail.matches(unquoted)) ? 2.4 : 1.8
                }
            }
            if kaomoji.matches(body) { text += 1.8 }
            let bullets = bulletLine.count(body)
            if bullets >= 2 { text += 2 }
            let colon = body.contains("："),semicolon = body.contains("；")
            if colon && semicolon { text += 1.5 }
            else if semicolon { text += 0.9 }
            else if colon && length >= 24 { text += 0.8 }
            let periods = body.utf16.reduce(0) { $0 + ($1 == 0x3002 ? 1 : 0) }
            if body.hasSuffix("。") {
                if body.contains("，") { text += 1.3 }
                else if length >= 14 { text += 1.1 }
            }
            if periods >= 2 && length <= 130 { text += 0.7 }
            let emotes = biliEmoteAny.count(body)
            if periods == 0,emotes == 0,(14...95).contains(length) {
                let clean = mentioned ? atSpanForSpace.replacing(body,with:"，") : body
                let spaces = cjkSpaceCjk.count(clean)
                if spaces > 0 { text += spaces >= 2 ? 1.7 : 1.2 }
            }

            // Account signals depend on the positive text score before the
            // human-language deductions, as in the Android implementation.
            var total = text
            if emotes > 0 { total -= (emotes >= 2 || biliEmoteDouble.matches(body)) ? 2.4 : 1.4 }
            if timestamp.matches(body) { total -= 1.8 }
            if multiPunct.matches(body) { total -= 1.5 }
            let slang = humanSlang.distinct(body,lowercase:true)
            if slang > 0 { total -= slang >= 2 ? 2 : 1.1 }
            if humanDiscourse.matches(body) { total -= 1.2 }
            if length < 12 { total -= 1.2 }
            if length >= 60,bullets < 2,body.contains("\n") { total -= 0.6 }
            if techSpecific.distinct(body,lowercase:true) >= 2 { total -= 1.6 }
            if text >= 1.5,length >= 16 {
                if defaultBiliName.matches(meta.name.trimmed) { total += 1 }
                if (0...2).contains(meta.level) { total += 1.2 }
            }
            if meta.senior { total -= 1 }
            else if meta.level >= 6 { total -= 0.8 }
            if meta.likes >= 200 { total -= 2 }
            return total
        }
    }

    private struct Pattern {
        let expression:NSRegularExpression?
        let weight:Int
        init(_ source:String,_ weight:Int = 0,ignoreCase:Bool = true) {
            expression = try? NSRegularExpression(pattern:source,options:ignoreCase ? .caseInsensitive : [])
            self.weight = weight
        }
        func first(_ text:String) -> NSTextCheckingResult? {
            expression?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text))
        }
        func matches(_ text:String) -> Bool { first(text) != nil }
        func count(_ text:String) -> Int {
            expression?.numberOfMatches(in:text,range:NSRange(text.startIndex...,in:text)) ?? 0
        }
        func distinct(_ text:String,lowercase:Bool = false) -> Int {
            guard let expression else { return 0 }
            let matches = expression.matches(in:text,range:NSRange(text.startIndex...,in:text))
            guard !matches.isEmpty else { return 0 }
            let raw = text as NSString
            return Set(matches.map { match in
                let value = raw.substring(with:match.range)
                return lowercase ? value.lowercased() : value
            }).count
        }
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
