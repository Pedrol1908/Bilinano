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
                            votes:max(1,item.likes),inferred:.comments,confidence:confidence))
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
            if early && (best.category == "intro" || best.snippet.contains("正片") || best.snippet.contains("空降")) {
                output.segments.append(SponsorSegment(start:0,end:target,category:best.category ?? "intro",action:"skip",
                    uuid:"local_comment_intro_\(Int(target))",local:true,votes:votes,inferred:.comments,
                    confidence:supported ? 0.85 : 0.72))
            } else {
                // A coordinate with no start cannot describe a skippable mid-roll.
                output.segments.append(SponsorSegment(start:target,end:target,category:"poi_highlight",action:"poi",
                    uuid:"local_comment_poi_\(Int(target))",local:true,votes:votes,inferred:.comments,
                    confidence:supported ? 0.85 : 0.70))
            }
        }
        return output
    }
}
