// GPL-3.0 · LocalSponsorDetector and SponsorBlockPlaybackSession
import Foundation

struct SponsorInference {
    enum Source:String,Sendable {
        case summary = "AI 总结"
        case subtitles = "字幕识别"
        case comments = "评论指路"
        case bullets = "弹幕指路"
    }
    private struct Point:Hashable {
        let seconds:Int
        let text:String
    }
    var outline:[VideoNoteOutline]?
    var captionHits:[SponsorSegment] = []
    var socialHits:[SponsorSegment] = []

    static func summary(_ outline:[VideoNoteOutline],duration:Double) -> [SponsorSegment] {
        guard duration.isFinite,duration > 0 else { return [] }
        var seen = Set<Point>()
        var points = [Point]()
        func add(_ time:Int,_ title:String) {
            let point = Point(seconds:time,text:title.trimmed)
            if time >= 0,Double(time) < duration,!point.text.isEmpty,seen.insert(point).inserted {
                points.append(point)
            }
        }
        for group in outline {
            if group.parts.isEmpty { add(group.seconds,group.title) }
            for part in group.parts { add(part.seconds,part.content.trimmed.isEmpty ? group.title : part.content) }
        }
        points.sort { $0.seconds < $1.seconds }
        return points.enumerated().compactMap { index,point in
            let start = Double(point.seconds)
            let end = index+1 < points.count ? Double(points[index+1].seconds) : duration
            guard end-start >= 5,let stop = Int(exactly:end.rounded(.down)),
                  let key = OfflineSponsorPolicy.category(point.text,start:start,duration:duration),
                  key == "outro" || end-start <= 210 else { return nil }
            return SponsorSegment(start:start,end:end,category:key,action:"skip",
                uuid:"local_ai_\(index)_\(point.seconds)_\(stop)",local:true,votes:1,
                inferred:.summary,confidence:0.85,note:"AI 总结 · " + SponsorSegment.excerpt(point.text,limit:28))
        }
    }

    func rows(official:[Chapter],duration:Double,config:SponsorBlockConfig) -> [SponsorSegment] {
        guard config.localEnabled,config.localAutoDetectEnabled != false else { return [] }
        var hits = config.localDetectChaptersEnabled == false ? [] :
            OfflineSponsorPolicy.detected(official,duration:duration)
        if config.localDetectAiSummaryEnabled != false,let outline {
            hits += Self.summary(outline,duration:duration)
        }
        if config.localDetectSubtitlesEnabled != false { hits += captionHits }
        hits += socialHits.filter { row in
            row.inferred == .bullets ? config.localDetectDanmakuEnabled != false : config.localDetectCommentsEnabled != false
        }
        let ranges = hits.filter { $0.category == "sponsor" && $0.action == "skip" }
        hits.removeAll { point in
            point.action == "poi" && point.category == "sponsor" &&
                ranges.contains(where:{ point.start >= $0.start && point.start <= $0.end })
        }
        return Self.corroborated(hits)
    }
    static func preferredTrack(_ tracks:[CaptionTrack]) -> CaptionTrack? {
        let official = tracks.filter { $0.url.map(CaptionTrack.trusted) == true }
        return official.first(where:{ $0.language.lowercased().hasPrefix("zh") }) ?? official.first
    }

    private struct Cue {
        let start,end:Double
        let opener,promo,resume,interaction,outro:Bool
        let snippet:String
    }
    static func subtitles(_ input:[Subtitle],duration:Double) -> [SponsorSegment] {
        guard duration.isFinite,duration > 0,duration < Double(Int32.max),!input.isEmpty else { return [] }
        let opening = try? NSRegularExpression(pattern:#"(本期视频由|本视频由|感谢.{0,12}(赞助|支持|金主|爸爸)|本[期集].{0,5}(商业合作|品牌合作)|本[期集]的赞助商|本[期集].{0,8}(由|为).{0,12}(赞助|冠名)|插播一条|先给大家安利|先向大家推荐|分享一个好物|来聊聊.{0,8}这款)"#)
        let body = try? NSRegularExpression(pattern:#"(评论区置顶|置顶链接|下方链接|点击链接|小程序|领券|优惠券|专属优惠|优惠码|专属链接|活动链接|折扣|限时|下单|旗舰店|补贴|好物|性价比|官网|京东|淘宝|天猫|拼多多)"#)
        let returning = try? NSRegularExpression(pattern:#"(言归正传|回到正题|回归正题|回到(视频|本期|这期)主题|话不多说|下面正式开始|进入正题|继续正片|我们继续|接着说|接着往下)"#)
        let interaction = try? NSRegularExpression(pattern:#"(一键三连|点赞投币收藏|点赞收藏|关注.{0,6}不迷路|记得点个关注|长按点赞)"#)
        let outro = try? NSRegularExpression(pattern:#"(下期再见|我们下期|感谢大家.{0,4}观看|谢谢观看|拜拜|下期见)"#)
        var cues = [Cue]()
        for line in input {
            if Task.isCancelled { return [] }
            guard line.start.isFinite,line.end.isFinite,line.start >= 0,line.start < duration,line.end > line.start else { continue }
            let text = line.text
            let range = NSRange(location:0,length:text.utf16.count)
            func matches(_ regex:NSRegularExpression?) -> Bool {
                regex?.firstMatch(in:text,range:range) != nil
            }
            let opener = matches(opening),promotion = matches(body)
            let interact = matches(interaction),farewell = matches(outro)
            let snippet = opener || promotion || interact || farewell ? SponsorSegment.excerpt(text,limit:24) : ""
            cues.append(Cue(start:line.start,end:min(duration,line.end),opener:opener,promo:promotion,
                            resume:matches(returning),interaction:interact,outro:farewell,snippet:snippet))
        }
        cues.sort { $0.start < $1.start }
        var hits = [SponsorSegment]()
        var i = 0
        while i < cues.count {
            if Task.isCancelled { return [] }
            let first = cues[i]
            guard first.opener || first.promo else { i += 1; continue }
            var j = i+1, count = 1, gap = 0
            var end = first.end,explicit = first.opener,returned = false,followup = false
            while j < cues.count {
                let next = cues[j]
                if next.start-first.start > 165 { break }
                if next.resume {
                    end = next.start
                    returned = true
                    break
                }
                if next.opener || next.promo {
                    explicit = explicit || next.opener
                    followup = followup || next.promo
                    count += 1
                    gap = 0
                    end = next.end
                } else {
                    gap += 1
                    if next.start-end >= 12 || gap >= 4 { break }
                }
                j += 1
            }
            let minimum = first.opener && followup && returned ? 4.0 : 8.0
            if end-first.start >= minimum,end-first.start <= 165,explicit || count >= 2 {
                let id = "local_subtitle_sponsor_\(Int(first.start))_\(Int(end))"
                hits.append(SponsorSegment(start:first.start,end:end,category:"sponsor",action:"skip",
                    uuid:id,local:true,votes:count,inferred:.subtitles,confidence:explicit && count >= 2 ? 0.78 : 0.65,
                    note:"字幕识别 · " + first.snippet))
                i = j
            } else { i += 1 }
        }
        if duration > 30 {
            let tail = cues.drop(while:{ $0.start < duration * 0.75 })
            let request = tail.first(where:{ $0.interaction })
            let farewell = tail.first(where:{ $0.outro })
            if let anchor = request ?? farewell,(4.0...60.0).contains(duration-anchor.start) {
                let start = anchor.start
                let key = request != nil && farewell == nil ? "interaction" : "outro"
                hits.append(SponsorSegment(start:start,end:duration,category:key,action:"skip",
                    uuid:"local_subtitle_tail_\(Int(start))",local:true,votes:1,inferred:.subtitles,confidence:0.68,
                    note:"字幕结尾识别 · " + anchor.snippet))
            }
        }
        return hits
    }

    static func corroborated(_ rows:[SponsorSegment]) -> [SponsorSegment] {
        rows.map { row in
            guard row.coversRange else { return row }
            var labels:[String] = []
            for other in rows where (row.inferred != other.inferred || row.chapter != other.chapter) &&
                row.category == other.category && row.action == other.action &&
                min(row.end,other.end) - max(row.start,other.start) >= 5 {
                let source = other.sourceLabel(offline:false)
                if !labels.contains(source) { labels.append(source) }
            }
            guard !labels.isEmpty else { return row }
            var result = row
            result.confidence = min(0.95,row.localConfidence + 0.12)
            result.note = SponsorSegment.excerpt(row.note.or(row.sourceLabel(offline:false)) + " · " +
                labels.joined(separator:" + ") + "印证",limit:160)
            return result
        }
    }
}

extension SponsorSegment {
    var localConfidence:Double { confidence ?? (chapter ? 0.72 : 1) }
}
