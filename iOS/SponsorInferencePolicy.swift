// GPL-3.0 · LocalSponsorDetector and SponsorBlockPlaybackSession
import Foundation

struct SponsorInference {
    enum Source:String,Sendable {
        case summary = "AI 总结"
    }
    private struct Point:Hashable {
        let seconds:Int
        let text:String
    }
    var outline:[VideoNoteOutline]?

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
                inferred:.summary,confidence:0.85)
        }
    }

    func rows(official:[Chapter],duration:Double,config:SponsorBlockConfig) -> [SponsorSegment] {
        guard config.localEnabled,config.localAutoDetectEnabled != false else { return [] }
        var hits = config.localDetectChaptersEnabled == false ? [] :
            OfflineSponsorPolicy.detected(official,duration:duration)
        if config.localDetectAiSummaryEnabled != false,let outline {
            hits += Self.summary(outline,duration:duration)
        }
        return Self.corroborated(hits)
    }
    static func corroborated(_ rows:[SponsorSegment]) -> [SponsorSegment] {
        rows.map { row in
            guard row.coversRange,rows.contains(where:{ other in
                (row.inferred != other.inferred || row.chapter != other.chapter) &&
                row.category == other.category && row.action == other.action &&
                min(row.end,other.end) - max(row.start,other.start) >= 5
            }) else { return row }
            var result = row
            result.confidence = min(0.95,row.localConfidence + 0.12)
            return result
        }
    }
}

extension SponsorSegment {
    var localConfidence:Double { confidence ?? (chapter ? 0.72 : 1) }
}
