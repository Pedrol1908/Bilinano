// GPL-3.0 · BpxPlayerTrackResult and BpxPlayerTrackMergePolicy.kt
import Foundation

struct BpxPlayerTrackPolicy:Sendable {
    // bpx://external-subtitle is an internal Android lookup key, never a
    // network resource. Native iOS captions bind preloaded cues by track ID.
    static let external = CaptionTrack(id:"bpx_external_track",language:"bpx-ext",
                                       label:"BPX 外挂字幕",ai:false)
    static func isExternal(_ track:CaptionTrack) -> Bool {
        track.id == external.id || track.url?.absoluteString == "bpx://external-subtitle"
    }

    private struct Marker:Sendable {
        let startSec:Double
        let endSec:Double?
        let label:String
        init?(_ raw:Any) {
            guard let row = raw as? [String:Any],
                  let start = BpxPlayerTrackPolicy.seconds(row,"startSec"),start >= 0 else { return nil }
            startSec = start
            let end = BpxPlayerTrackPolicy.seconds(row,"endSec")
            endSec = end.flatMap { $0 > start ? $0 : nil }
            label = (row["label"] as? String ?? "").trimmed.or("扩展标记")
        }
    }
    private let markers:[Marker]
    let bullets:[Bullet]
    private static func externalBullets(_ responses:[Wire]) -> [Bullet] {
        var result:[Bullet] = []
        for response in responses {
            guard let values = response.valueMap?["danmaku"] as? [Any] else { continue }
            for raw in values.prefix(2500) {
                guard let row = raw as? [String:Any],let text = (row["text"] as? String)?.trimmed,
                      !text.isEmpty,let time = seconds(row,"timeSec") else { continue }
                let ms = seconds(row,"timeMs") ?? 0
                let when = time > 0 ? time : max(0,ms)/1000
                guard when <= Double(Int32.max)/1000 else { continue }
                let start = (when * 1000).rounded(.down)/1000
                let mode = (row["mode"] as? String)?.lowercased()
                let color = (row["color"] as? String)?.trimmed ?? ""
                let digits = color.hasPrefix("#") ? String(color.dropFirst()) : color
                let rgb = [6,8].contains(digits.count) ? Int(digits,radix:16) : Int(color)
                // A plug-in row never has a server dmid or a sender identity.
                result.append(Bullet(start:start,mode:mode == "top" ? 5 : mode == "bottom" ? 4 : 1,
                    color:(rgb ?? 0xFFFFFF) & 0xFFFFFF,text:text,id:"bpx-\(result.count)"))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    let cues:[Subtitle]
    var markerCount:Int { markers.count }
    var isEmpty:Bool { markers.isEmpty && cues.isEmpty && bullets.isEmpty }

    // The sandbox returns one BpxPlayerTrackResult per enabled mount. Apply
    // take(64) and take(1500) before filtering, separately for every result.
    // No wrapper object or conversion to a synthetic player-info response.
    init(_ responses:[Wire]) {
        bullets = Self.externalBullets(responses)
        var collected:[Marker] = []
        var subtitles:[(from:Double,cue:Subtitle)] = []
        for response in responses {
            guard let object = response.valueMap else { continue }
            if let rows = object["markers"] as? [Any] {
                collected.append(contentsOf:rows.prefix(64).compactMap { Marker($0) })
            }
            if let rows = object["subtitles"] as? [Any] {
                for raw in rows.prefix(1500) {
                    guard let row = raw as? [String:Any],let text = (row["content"] as? String)?.trimmed,
                          !text.isEmpty,let from = Self.seconds(row,"fromSec"),let to = Self.seconds(row,"toSec")
                    else { continue }
                    let start = max(0,(from * 1000).rounded())
                    let end = (to * 1000).rounded()
                    guard end.isFinite,end < Double(Int64.max),end > start else { continue }
                    subtitles.append((from,Subtitle(start:start/1000,end:end/1000,text:text)))
                }
            }
        }
        // Stable sorting preserves extension order when timestamps coincide.
        markers = collected.sorted { $0.startSec < $1.startSec }
        cues = subtitles.sorted { $0.from < $1.from }.map { $0.cue }
    }

    private static func seconds(_ row:[String:Any],_ key:String) -> Double? {
        // Missing numeric fields default to zero in BpxModels. A supplied
        // invalid value must not silently create a marker at the beginning.
        guard let raw = row[key] else { return 0 }
        guard let value = raw as? NSNumber,CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    // Use actual chapter seek origins for upstream ±1 s deduplication.
    // iOS can move a visible segment start forward when official chapters
    // overlap. Check those starts as well because Chapter.id is the start.
    func chapters(official:[Chapter],duration:Double) -> [Chapter] {
        guard !markers.isEmpty else { return official }
        let limit = duration.isFinite ? max(0,duration.rounded(.down)) : 0
        var result = official
        for (index,marker) in markers.enumerated() {
            let from = min(marker.startSec.rounded(),Double(Int32.max))
            guard limit <= 0 || from < limit else { continue }
            if result.contains(where:{ abs($0.seek-from) <= 1 || abs($0.start-from) <= 1 }) { continue }
            let next = index + 1 < markers.count ? markers[index+1].startSec : limit
            let rawEnd = min((marker.endSec ?? next).rounded(),Double(Int32.max))
            let end = max(from,limit > 0 ? min(rawEnd,limit) : rawEnd)
            result.append(Chapter(start:from,end:end,seek:from,text:"✦ " + marker.label,image:""))
        }
        if result.count == official.count { return official }
        return result.sorted { $0.start < $1.start }
    }

    // An extension refresh replaces its own track only. The caller owns the
    // user's choice of primary/secondary, visibility, imports and timing.
    func tracks(_ existing:[CaptionTrack]) -> [CaptionTrack] {
        var result = existing.filter { !Self.isExternal($0) }
        if !cues.isEmpty { result.append(Self.external) }
        return result
    }
}
