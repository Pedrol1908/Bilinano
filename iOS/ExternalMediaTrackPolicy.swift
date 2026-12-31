// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai BpxMediaResolveResult, ExternalMediaPlaybackPolicy.kt and
// BiliPaiJsDanmuComment. No script execution, network or app account data.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct ExternalMediaTracks:Equatable,Sendable {
    struct CueIndex:Equatable,Sendable {
        private struct Entry:Equatable,Sendable {
            let order:Int
            let cue:Subtitle
            let latestEnd:Double
        }
        private let entries:[Entry]
        var empty:Bool { entries.isEmpty }

        init(_ cues:[Subtitle]) {
            var high = 0.0
            var index = [Entry]()
            let sorted = cues.enumerated().filter { item in
                let cue = item.element
                return cue.start.isFinite && cue.end.isFinite && cue.start >= 0 && cue.end >= cue.start &&
                    cue.end <= Double(Int32.max) && !cue.text.trimmed.isEmpty
            }.sorted { $0.element.start < $1.element.start }
            for (order,cue) in sorted {
                high = max(high,cue.end)
                index.append(.init(order:order,cue:cue,latestEnd:high))
            }
            entries = index
        }

        // Android's findActiveInlineSubtitleText includes both boundaries and
        // joins overlapping cues in the order supplied by the extension.
        func text(at clock:Double) -> String? {
            guard clock.isFinite,clock >= 0,!empty else { return nil }
            let time = (clock*1000).rounded(.down)/1000
            var lo = 0,hi = entries.count
            while lo < hi {
                let mid = lo+(hi-lo)/2
                if entries[mid].cue.start <= time { lo = mid+1 } else { hi = mid }
            }
            var visible = [Entry]()
            while lo > 0,entries[lo-1].latestEnd >= time {
                lo -= 1
                if entries[lo].cue.end >= time { visible.append(entries[lo]) }
            }
            guard !visible.isEmpty else { return nil }
            return visible.sorted { $0.order < $1.order }.map { $0.cue.text.trimmed }.joined(separator:"\n")
        }
    }

    struct Remote:Equatable,Sendable {
        let url:URL
        let mimeType:String
        var host:String { url.host ?? "" }
        var origin:String {
            let port = url.port.map { ":" + String($0) } ?? ""
            return (url.scheme ?? "") + "://" + host + port
        }
        var format:String {
            let value = mimeType.trimmed.lowercased()
            if value.isEmpty {
                switch url.pathExtension.lowercased() {
                case "srt":return "srt"
                case "ass","ssa":return "ass"
                case "xml","ttml":return "ttml"
                default:return "vtt"
                }
            }
            if value.contains("vtt") { return "vtt" }
            if value.contains("srt") || value.contains("subrip") { return "srt" }
            if value.contains("ttml") || value.contains("xml") { return "ttml" }
            if value.contains("ssa") || value.contains("ass") { return "ass" }
            return "vtt"
        }
        func decode(_ data:Data) throws -> CueIndex {
            let rows:[Subtitle]
            if format == "ttml" { rows = try ExternalTTML().decode(data) }
            else { rows = try CaptionDocument.decode(data,name:"subtitle." + format) }
            let result = CueIndex(rows)
            guard !result.empty else { throw Failure("没有可用的字幕内容。") }
            return result
        }
    }
    struct Caption:Identifiable,Equatable,Sendable {
        let id:Int
        let identifier,label,language:String
        let cues:CueIndex
        let remote:Remote?
        let isDefault:Bool
        var title:String { language.isEmpty || label == language ? label : label + " · " + language }
    }
    struct Marker:Identifiable,Equatable,Sendable {
        let id:Int
        let start:Double
        let end:Double?
        let label:String
        let color:Int?
    }
    let captions:[Caption]
    let bullets:[Bullet]
    let chapters:[Marker]
    let validationError:String?
    var empty:Bool { captions.isEmpty && bullets.isEmpty && chapters.isEmpty }
    var defaultCaption:Int? { captions.first(where:\.isDefault)?.id }
    func track(_ id:Int?) -> Caption? {
        guard let id else { return nil }
        return captions.first { $0.id == id }
    }

    private static func number(_ row:[String:Any],_ key:String) -> Double? {
        guard let raw = row[key] else { return 0 }
        guard let value = raw as? NSNumber,CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }
    // The JS adapter accepts hash-prefixed hex, signed and unsigned decimal.
    // Keep alpha; an unrecognised string falls back to the host text color.
    static func color(_ raw:String?) -> Int? {
        guard let value = raw?.trimmed,!value.isEmpty else { return nil }
        if value.hasPrefix("#") {
            let hex = value.dropFirst()
            guard hex.utf8.count == 6 || hex.utf8.count == 8,
                  hex.allSatisfy(\.isHexDigit),let number = UInt32(hex,radix:16) else { return nil }
            return Int(hex.utf8.count == 6 ? number | 0xff000000 : number)
        }
        guard let number = Int64(value) else { return nil }
        return Int(UInt32(truncatingIfNeeded:number))
    }
    private static func bullet(_ raw:Any,index:Int) -> Bullet? {
        guard let row = raw as? [String:Any],let text = (row["text"] as? String)?.trimmed,!text.isEmpty,
              let seconds = number(row,"timeSec") else { return nil }
        let ms:Double
        if seconds > 0 { ms = (seconds*1000).rounded(.down) }
        else if row["timeMs"] != nil,!(row["timeMs"] is NSNull) {
            guard let value = number(row,"timeMs"),value.rounded(.down) == value else { return nil }
            ms = max(0,value)
        } else { ms = 0 }
        guard ms <= Double(Int32.max)*1000 else { return nil }
        let mode = (row["mode"] as? String)?.lowercased()
        return Bullet(start:ms/1000,mode:mode == "top" ? 5 : mode == "bottom" ? 4 : 1,
                      color:color(row["color"] as? String) ?? 0xffffffff,text:text,id:"external-\(index)")
    }
    private static func cue(_ raw:Any) -> Subtitle? {
        guard let row = raw as? [String:Any],let text = (row["content"] as? String)?.trimmed,!text.isEmpty,
              let start = number(row,"fromSec"),let end = number(row,"toSec") else { return nil }
        return Subtitle(start:start,end:end,text:text)
    }
    private static func marker(_ raw:Any,index:Int) -> Marker? {
        guard let row = raw as? [String:Any],let label = (row["label"] as? String)?.trimmed,!label.isEmpty,
              let start = number(row,"startSec"),start >= 0,start < Double(Int32.max) else { return nil }
        let end = number(row,"endSec").flatMap { $0 > start && $0 <= Double(Int32.max) ? $0 : nil }
        return Marker(id:index,start:start,end:end,label:label,color:color(row["color"] as? String))
    }

    init(raw:Wire) {
        let fields = raw.valueMap ?? [:]
        let tracks = fields["subtitles"] as? [Any] ?? []
        var error:String?
        var items = [Caption]()
        if tracks.count > 32 { error = "外挂字幕轨数量不能超过 32。" }
        else {
            for (index,value) in tracks.enumerated() {
                guard let row = value as? [String:Any] else { error = "字幕轨格式错误。"; break }
                let label = (row["label"] as? String ?? "字幕").trimmed
                guard !label.isEmpty else { error = "字幕轨缺少名称。"; break }
                let address = (row["url"] as? String ?? "").trimmed
                let remote:Remote?
                if !address.isEmpty {
                    guard let url = BpxMenuPolicy.mediaURL(address) else { error = "字幕地址不可用。"; break }
                    remote = Remote(url:url,mimeType:row["mimeType"] as? String ?? "")
                } else { remote = nil }
                let cues = CueIndex(remote == nil ? (row["cues"] as? [Any] ?? []).compactMap(Self.cue) : [])
                guard !cues.empty || remote != nil else { continue }
                let track = Caption(id:index,identifier:row["id"] as? String ?? "sub",label:label,
                    language:(row["language"] as? String ?? "").trimmed,cues:cues,remote:remote,
                    isDefault:row["isDefault"] as? Bool ?? false)
                items.append(track)
            }
        }
        validationError = error
        captions = error == nil ? items : []
        let rawBullets = fields["danmaku"] as? [Any] ?? []
        bullets = rawBullets.enumerated().compactMap { Self.bullet($0.element,index:$0.offset) }
            .sorted { $0.start < $1.start }
        let markers = fields["chapters"] as? [Any] ?? fields["markers"] as? [Any] ?? []
        chapters = markers.enumerated().compactMap { Self.marker($0.element,index:$0.offset) }
            .sorted { $0.start < $1.start }
    }

    // Keep fractional seek targets even though the Android timeline draws
    // whole-second intervals. An open chapter ends at the next one or EOF.
    func chapterEnd(at index:Int,duration:Double = 0) -> Double? {
        guard chapters.indices.contains(index) else { return nil }
        let row = chapters[index]
        let from = row.start.rounded(.down)
        let fallback = index+1 < chapters.count ? chapters[index+1].start :
            (duration.isFinite && duration > from ? duration : from+1)
        return max(from+1,(row.end ?? fallback).rounded(.down))
    }
    func activeBullets(at time:Double,lookback:Double) -> ArraySlice<Bullet> {
        guard time.isFinite,time >= 0,lookback.isFinite,lookback > 0 else { return [] }
        func after(_ clock:Double) -> Int {
            var lo = 0,hi = bullets.count
            while lo < hi {
                let mid = lo+(hi-lo)/2
                if bullets[mid].start <= clock { lo = mid+1 } else { hi = mid }
            }
            return lo
        }
        return bullets[after(time-lookback)..<after(time)]
    }
}

// Plain-text TTML with media-time intervals. Ignore styling and layout and
// never resolve images, fonts, external entities or document types.
private final class ExternalTTML:NSObject,XMLParserDelegate {
    private struct Span {
        let start,end:Double
    }
    private var intervals = [Span]()
    private var rows = [Subtitle]()
    private var paragraph:String?
    private var nodes = 0
    private var frames = 30.0
    private var ticks = 1.0
    private func seconds(_ value:String?) -> Double? {
        guard let raw = value?.trimmed,!raw.isEmpty else { return nil }
        let parts = raw.split(separator:":",omittingEmptySubsequences:false)
        if parts.count == 3 || parts.count == 4 {
            guard let hours = Double(parts[0]),let minutes = Double(parts[1]),let seconds = Double(parts[2]),
                  hours >= 0,minutes >= 0,minutes < 60,seconds >= 0,seconds < 60 else { return nil }
            let base = hours*3600+minutes*60+seconds
            if parts.count == 3 { return base }
            guard let frame = Double(parts[3]),frame >= 0,frame < frames else { return nil }
            return base+frame/frames
        }
        let units:[(String,Double)] = [("ms",0.001),("h",3600),("m",60),("s",1),("f",1/frames),("t",1/ticks)]
        for (suffix,scale) in units where raw.hasSuffix(suffix) {
            guard let value = Double(raw.dropLast(suffix.count)),value >= 0,value.isFinite else { return nil }
            return value*scale
        }
        return nil
    }
    func decode(_ data:Data) throws -> [Subtitle] {
        let invalid = Failure("未能读取 TTML 字幕。")
        guard !data.isEmpty,data.count <= CaptionDocument.limit,let xml = String(data:data,encoding:.utf8),
              !xml.contains("\0"),!xml.uppercased().contains("<!DOCTYPE"),
              !xml.uppercased().contains("<!ENTITY") else { throw invalid }
        let parser = XMLParser(data:data)
        parser.delegate = self
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(),intervals.isEmpty,!rows.isEmpty else { throw invalid }
        return rows
    }
    func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,
                qualifiedName:String?,attributes:[String:String] = [:]) {
        nodes += 1
        guard nodes <= 150_000,intervals.count < 32 else { parser.abortParsing();return }
        if intervals.isEmpty {
            guard name == "tt" else { parser.abortParsing();return }
            if let rate = Double(attributes["ttp:frameRate"] ?? ""),rate.isFinite,rate > 0 { frames = rate }
            if let rate = Double(attributes["ttp:tickRate"] ?? ""),rate.isFinite,rate > 0 { ticks = rate }
        }
        let parent = intervals.last ?? Span(start:0,end:.infinity)
        let offset = attributes["begin"] == nil ? 0 : seconds(attributes["begin"]) ?? .infinity
        let start = parent.start+offset
        var end = parent.end
        if let raw = attributes["end"] { end = min(end,parent.start+(seconds(raw) ?? 0)) }
        if let raw = attributes["dur"] { end = min(end,start+(seconds(raw) ?? 0)) }
        intervals.append(.init(start:start,end:end))
        if name == "p" {
            guard paragraph == nil else { parser.abortParsing();return }
            paragraph = ""
        } else if name == "br" { paragraph?.append("\n") }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) { paragraph?.append(string) }
    func parser(_ parser:XMLParser,foundCDATA data:Data) {
        paragraph?.append(String(decoding:data,as:UTF8.self))
    }
    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
        guard let span = intervals.popLast() else { parser.abortParsing();return }
        if name == "p" {
            defer { paragraph = nil }
            guard span.start.isFinite,span.end.isFinite,span.end > span.start,
                  let text = paragraph?.trimmed,!text.isEmpty else { return }
            rows.append(.init(start:span.start,end:span.end,text:text))
        }
    }
}
