// GPL-3.0 · LocalSponsorDetector, comment ranges and single-coordinate hints.
import Foundation

struct SponsorSocial:Sendable {
    struct Reply:Sendable {
        let id:String
        let text:String
        let likes:Int
        let top:Bool
    }
    struct Hint:Sendable {
        let target:Double
        let likes:Int
        let top:Bool
        let category:String?
        let snippet:String
        var weight:Int { (top ? 10_000 : 0) + likes }
    }
    var segments:[SponsorSegment] = []
    var hints:[Hint] = []
    var pinned:Reply?

    static func field(_ match:NSTextCheckingResult,_ index:Int,in line:String) -> String {
        guard index < match.numberOfRanges,let range = Range(match.range(at:index),in:line) else { return "" }
        return String(line[range])
    }
    static func seconds(_ match:NSTextCheckingResult,at index:Int,in line:String) -> Double? {
        guard let a = Int(field(match,index,in:line)),let b = Int(field(match,index+1,in:line)),b < 60 else { return nil }
        let last = field(match,index+2,in:line)
        if last.isEmpty { return Double(a*60+b) }
        guard let c = Int(last),c < 60 else { return nil }
        return Double(a*3600+b*60+c)
    }
    static func groups<T>(_ items:[T],within tolerance:Double,by time:(T)->Double) -> [[T]] {
        var result = [[T]]()
        for item in items.sorted(by:{ time($0) < time($1) }) {
            if let first = result.last?.first,time(item) - time(first) <= tolerance {
                let last = result.count-1
                result[last].append(item)
            } else { result.append([item]) }
        }
        return result
    }
    static func comments(_ data:Wire,duration:Double) -> Self {
        guard duration.isFinite,duration > 0,duration < Double(Int32.max) else { return Self() }
        let pin = data["top"]["upper"].exists ? data["top"]["upper"] : data["upper"]["top"]
        let top = [data["top"]["upper"],data["upper"]["top"]] + data["top_replies"].list
        func reply(_ row:Wire,top:Bool) -> Reply? {
            let text = row["content"]["message"].text.trimmed
            guard !text.isEmpty else { return nil }
            let id = row.first("rpid_str","rpid")
            return Reply(id:id,text:text,likes:min(Int(Int32.max),max(0,row["like"].int)),
                         top:top || row["up_action"]["like"].yes)
        }
        var output = Self()
        output.pinned = reply(pin,top:true)
        let standard = data["hots"].list + data["replies"].list
        let replies = top.compactMap { reply($0,top:true) } + standard.compactMap { reply($0,top:false) }
        let single = try? NSRegularExpression(pattern:#"(?<![\d:])(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?(?![\d:])"#)
        let range = try? NSRegularExpression(pattern:#"(?<![\d:])(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?\s*(?:-|~|～|—|–|至|到|->|→)\s*(\d{1,3})[：:](\d{2})(?:[：:](\d{2}))?(?![\d:])"#)
        let keyword = try? NSRegularExpression(pattern:#"(空降|指路|正片|跳过|恰饭|广告|商单|片头|片尾|回来)"#)
        let intro = try? NSRegularExpression(pattern:#"(?i)(片头|op|开场|前戏|正片|废话|片头曲)"#)
        let promo = try? NSRegularExpression(pattern:#"(?i)(恰饭|广告|商单|推广|赞助|金主|硬广|软广)"#)
        let outro = try? NSRegularExpression(pattern:#"(?i)(片尾|ed|鸣谢|三连|结尾)"#)
        var ids = Set<String>()
        for (index,item) in replies.enumerated() {
            if Task.isCancelled { return Self() }
            let missingID = item.id.isEmpty || item.id == "0"
            guard ids.insert(missingID ? "text:"+item.text : "id:"+item.id).inserted else { continue }
            let id = missingID ? "missing_\(index)" : item.id
            for body in item.text.split(whereSeparator:{ $0.isNewline }) {
                let line = String(body).trimmed
                let span = NSRange(location:0,length:line.utf16.count)
                func has(_ pattern:NSRegularExpression?) -> Bool {
                    pattern?.firstMatch(in:line,range:span) != nil
                }
                let ranges = range?.matches(in:line,range:span) ?? []
                if !ranges.isEmpty {
                    for match in ranges {
                        guard let a = seconds(match,at:1,in:line),let b = seconds(match,at:4,in:line),
                              b > a+3,b <= duration+2,a < duration else { continue }
                        let end = min(duration,b)
                        let key:String
                        if line.contains("广告") || line.contains("推广") { key = "sponsor" }
                        else if let label = OfflineSponsorPolicy.category(line,start:a,duration:duration) { key = label }
                        else if a <= 30,has(intro) { key = "intro" }
                        else if has(promo) || line.contains("跳过") { key = "sponsor" }
                        else { continue }
                        let confidence = item.top ? 0.92 : (item.likes >= 50 ? 0.89 : 0.84)
                        output.segments.append(SponsorSegment(start:a,end:end,category:key,action:"skip",
                            uuid:"local_comment_range_\(id)_\(Int(a))_\(Int(end))",local:true,
                            votes:max(1,item.likes),inferred:.comments,confidence:confidence,
                            note:"评论指路 · " + SponsorSegment.excerpt(line,limit:28)))
                    }
                    continue
                }
                guard has(keyword),let matches = single?.matches(in:line,range:span),matches.count == 1,
                      let target = seconds(matches[0],at:1,in:line),target >= 5,target < duration-2 else { continue }
                let category:String? = has(promo) ? "sponsor" : (has(intro) ? "intro" : (has(outro) ? "outro" : nil))
                output.hints.append(Hint(target:target,likes:item.likes,top:item.top,category:category,
                                         snippet:String(line.prefix(28))))
            }
        }
        for group in groups(output.hints,within:4,by:{ $0.target }) {
            guard let best = group.max(by:{ $0.weight < $1.weight }) else { continue }
            let target = group.reduce(0.0) { $0+$1.target } / Double(group.count)
            let supported = group.count >= 2 || best.top || best.likes >= 50
            let votes = group.reduce(0) { min(Int(Int32.max),$0+max(1,$1.likes)) }
            let early = target <= 150 && target <= duration*0.35
            let preview = SponsorSegment.excerpt(best.snippet,limit:28)
            if early && (best.category == "intro" || best.snippet.contains("正片") || best.snippet.contains("空降")) {
                output.segments.append(SponsorSegment(start:0,end:target,category:best.category ?? "intro",action:"skip",
                    uuid:"local_comment_intro_\(Int(target))",local:true,votes:votes,inferred:.comments,
                    confidence:supported ? 0.85 : 0.72,note:"评论空降（\(group.count) 条）· " + preview))
            } else {
                // A coordinate with no start cannot describe a skippable mid-roll.
                output.segments.append(SponsorSegment(start:target,end:target,category:"poi_highlight",action:"poi",
                    uuid:"local_comment_poi_\(Int(target))",local:true,votes:votes,inferred:.comments,
                    confidence:supported ? 0.85 : 0.70,note:"评论空降坐标 · " + preview))
            }
        }
        return output
    }
}

extension SponsorSocial {
    struct Cue:Sendable {
        let time:Double
        let text:String
    }
    private struct Jump {
        let time,target:Double
        let intro:Bool
        let snippet:String
    }
    static func indices(_ duration:Double) -> [Int] {
        guard duration.isFinite,duration > 0,duration < Double(Int32.max) else { return [1] }
        let count = max(1,Int(ceil(duration / 360)))
        if count <= 6 { return Array(1...count) }
        return [1] + (0..<5).map { 2 + $0 * (count-2) / 4 }
    }

    func bullets(_ rows:[Cue],duration:Double) -> [SponsorSegment] {
        guard !rows.isEmpty,duration.isFinite,duration > 0,duration < Double(Int32.max) else { return [] }
        let opening = try? NSRegularExpression(pattern:#"(恰饭|硬广|软广|商单|金主|广告时间|防不胜防|猝不及防|来了来了|开始恰饭)"#)
        let ending = try? NSRegularExpression(pattern:#"(欢迎回来|空降成功|感谢指路|恰完了|正片开始|广告结束)"#)
        let jump = try? NSRegularExpression(pattern:#"(空降|指路|正片|回来|跳过|恰完)"#)
        let coordinate = try? NSRegularExpression(pattern:#"(?<![\d:])(\d{1,2}):(\d{2})(?::(\d{2}))?(?![\d:])"#)
        let sorted = rows.filter { $0.time >= 0 && $0.time < duration && !$0.text.isEmpty }.sorted { $0.time < $1.time }
        var jumps = [Jump](),starts = [Double](),ends = [Double]()
        for row in sorted {
            if Task.isCancelled { return [] }
            let text = row.text
            let range = NSRange(location:0,length:text.utf16.count)
            if opening?.firstMatch(in:text,range:range) != nil { starts.append(row.time) }
            if ending?.firstMatch(in:text,range:range) != nil { ends.append(row.time) }
            guard jump?.firstMatch(in:text,range:range) != nil,
                  let match = coordinate?.firstMatch(in:text,range:range),
                  let target = Self.seconds(match,at:1,in:text),target > row.time+5,
                  target-row.time <= 180,target <= duration+1 else { continue }
            jumps.append(Jump(time:row.time,target:target,intro:text.contains("片头") || text.lowercased().contains("op"),
                              snippet:SponsorSegment.excerpt(text,limit:24)))
        }
        var hits = [SponsorSegment]()
        for group in Self.groups(jumps,within:4,by:{ $0.target }) {
            let target = group.reduce(0.0) { $0+$1.target } / Double(group.count)
            guard let earliest = group.map(\.time).min() else { continue }
            let ad = starts.first { $0 >= target-165 && $0 <= earliest+4 }
            let start = min(earliest,ad ?? earliest)
            guard group.count >= 2 || ad != nil,target-start >= 6 else { continue }
            let intro = start <= 8 && target <= 150 && group.contains { $0.intro }
            let score = group.count >= 3 ? 0.88 : (group.count >= 2 && ad != nil ? 0.86 : 0.76)
            hits.append(SponsorSegment(start:start,end:min(duration,target),category:intro ? "intro" : "sponsor",
                action:"skip",uuid:"local_danmaku_jump_\(Int(start))_\(Int(target))",local:true,votes:group.count,
                inferred:.bullets,confidence:score,note:"弹幕空降（\(group.count) 条）· " + (group.first?.snippet ?? "")))
        }
        for group in Self.groups(starts,within:10,by:{ $0 }) where group.count >= 2 {
            guard let start = group.first else { continue }
            let endCue = ends.first { $0 >= start+8 && $0 <= start+160 }
            let hint = hints.first { $0.target >= start+8 && $0.target <= start+160 }
            guard let end = endCue ?? hint?.target,
                  !hits.contains(where:{ abs($0.start-start) <= 6 && abs($0.end-end) <= 6 }) else { continue }
            hits.append(SponsorSegment(start:start,end:end,category:"sponsor",action:"skip",
                uuid:"local_danmaku_cluster_\(Int(start))_\(Int(end))",local:true,votes:group.count,
                inferred:.bullets,confidence:hint == nil ? 0.74 : 0.86,
                note:hint == nil ? "弹幕中出现恰饭和欢迎回来提示" : "弹幕恰饭提示与评论指路吻合"))
        }
        if let pinned,let point = Self.campaign(pinned,sorted) { hits.append(point) }
        return hits
    }

    private static func campaign(_ pinned:Reply,_ sorted:[Cue]) -> SponsorSegment? {
        let line = pinned.text
        guard line.range(of:#"https?://b23\.tv/cm-[A-Za-z0-9_-]+(?=[\s，。]|$)"#,options:.regularExpression) != nil,
              let name = try? NSRegularExpression(pattern:#"(?:打开|下载|使用|试试)\s*[「『“]?([\p{L}\p{N}]{2,12})(?=[\s，。！？、,」』”]|$)"#),
              let match = name.firstMatch(in:line,range:NSRange(location:0,length:line.utf16.count)) else { return nil }
        let product = field(match,1,in:line)
        guard !product.isEmpty else { return nil }
        var previous:Cue?
        for cue in sorted where cue.text.range(of:product,options:.caseInsensitive) != nil {
            defer { previous = cue }
            guard let first = previous,(1.0...20.0).contains(cue.time-first.time),
                  first.text.filter({ !$0.isWhitespace }).lowercased() != cue.text.filter({ !$0.isWhitespace }).lowercased()
            else { continue }
            return SponsorSegment(start:first.time,end:first.time,category:"sponsor",action:"poi",
                uuid:"local_campaign_\(pinned.id)_\(Int(first.time))",local:true,votes:2,inferred:.bullets,confidence:0.78,
                note:"推广提示 · \(product)（置顶评论与弹幕，结束时间未知）")
        }
        return nil
    }
}
