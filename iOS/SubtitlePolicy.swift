// GPL-3.0 · BiliSubtitlePolicy, SubtitleDocumentCodec and DownloadSubtitleAssetService
import Foundation

// SubtitleToolsStore stores opaque RGB colors. Empty iOS preferences still
// honor the old white/yellow switch until a specific color has been chosen.
struct CaptionPalette:Equatable,Sendable {
    static let textKey = "subtitle_tools_text_color"
    static let strokeKey = "subtitle_tools_stroke_color"
    static let presets:[(label:String,color:Int)] = [
        ("白色",0xFFFFFF),("黑色",0),("黄色",0xFFEB3B),("青色",0x80DEEA),("粉色",0xFB7299)
    ]
    var foreground:Int
    var outline:Int
    init(text:String,stroke:String,yellow:Bool) {
        foreground = Self.parse(text) ?? (yellow ? 0xFFFF00 : 0xFFFFFF)
        outline = Self.parse(stroke) ?? 0
    }
    static func parse(_ raw:String) -> Int? {
        let digits = raw.dropFirst(raw.hasPrefix("#") ? 1 : 0)
        guard digits.utf8.count == 6,digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return Int(digits,radix:16)
    }
    static func hex(_ rgb:Int) -> String { String(format:"#%06X",rgb & 0xFFFFFF) }
    // Keep the active word distinct on both the old and preset yellow.
    var highlight:Int {
        let r = foreground >> 16,g = (foreground >> 8) & 255,b = foreground & 255
        return r > 185 && g > 165 && b < 145 ? 0xFFFFFF : 0xFFFF00
    }
    static func activeWord(_ cue:Subtitle,at seconds:Double,delay:Double = 0) -> NSRange? {
        guard let position = CaptionClockPolicy.position(seconds,offset:delay),position >= 0,
              let words = cue.words else { return nil }
        let text = cue.text
        var next = text.startIndex
        for word in words {
            guard let range = text.range(of:word.text,range:next..<text.endIndex) else { continue }
            if let first = CaptionClockPolicy.boundary(word.start),let end = CaptionClockPolicy.boundary(word.end),
               first <= position,position < end { return NSRange(range,in:text) }
            next = range.upperBound
        }
        return nil
    }
    static func strokePercent(_ points:Double,size:Double) -> Double {
        guard points.isFinite,points > 0,size.isFinite,size > 0 else { return 0 }
        // NSAttributedString specifies a percent of point size. Negative
        // stroke widths keep the fill (including highlighted words).
        return -100 * min(5,points)/size
    }
}

enum CaptionMode: Int, CaseIterable {
    case off, primary, secondary, bilingual
    var label:String { ["关闭","主字幕","副字幕","双语"][rawValue] }
    var first:Bool { self == .primary || self == .bilingual }
    var second:Bool { self == .secondary || self == .bilingual }
    // BiliSubtitlePolicy.normalizeSubtitleDisplayMode
    func available(primary:Bool,secondary:Bool) -> Self {
        guard self != .off,primary || secondary else { return .off }
        if primary && secondary { return self }
        return primary ? .primary : .secondary
    }
}

enum CaptionAuto: Int, CaseIterable {
    case off, on, withoutAI, automatic, chinese
    var label:String { ["关闭","总是开启","仅非 AI 字幕","自动","仅中文"][rawValue] }
    func mode(_ first:CaptionTrack?,_ second:CaptionTrack?,muted:Bool) -> CaptionMode {
        let normal:CaptionMode = first == nil ? (second == nil ? .off : .secondary) : (second == nil ? .primary : .bilingual)
        switch self {
        case .off: return .off
        case .on: return normal
        case .withoutAI: return first?.ai == false ? .primary : second?.ai == false ? .secondary : .off
        case .automatic: return muted || first?.ai == false || second?.ai == false ? normal : .off
        case .chinese: return first?.chinese == true ? .primary : second?.chinese == true ? .secondary : .off
        }
    }
}

struct CaptionTrack: Identifiable, Codable, Equatable, Sendable {
    let id:String
    let language:String
    let label:String
    let ai:Bool
    var url:URL? = nil
    var file:Int? = nil
    static let legacy = CaptionTrack(id:"old",language:"",label:"离线字幕",ai:false,file:0)
    var family:String { Self.languageFamily(language) }
    var chinese:Bool { family.hasPrefix("zh") || ["中文","汉语","简体"].contains(where:label.contains) }

    static func languageFamily(_ value:String) -> String {
        var normalized = value.lowercased().trimmed
        if normalized.hasPrefix("ai-") { normalized.removeFirst(3) }
        return normalized.split(separator:"-").first.map(String.init) ?? ""
    }
    static func trusted(_ url:URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), url.path.lowercased().contains("subtitle") else { return false }
        return ["bilibili.com","hdslb.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
    static func read(_ rows:[Wire]) -> [Self] {
        var seen = Set<String>()
        var result:[(track:Self,score:Int,number:Int)] = []
        for row in rows {
            guard let url = row["subtitle_url"].text.trimmed.secureURL, trusted(url) else { continue }
            let language = row["lan"].text.trimmed
            let name = row["lan_doc"].text.trimmed.or(language).or("未知字幕")
            let number = row["id"].int
            let code = row["id_str"].text.trimmed.or(number > 0 ? String(number) : "no-id")
            let key = [code,language.or("unknown"),((url.host ?? "")+url.path).lowercased()].joined(separator:"|")
            guard seen.insert(key).inserted else { continue }
            let tagged = ["ai","自动","机翻"].contains { name.lowercased().contains($0) }
            let ai = tagged || name.contains("机器") || row["ai_status"].int > 0 || row["ai_type"].int > 0
            let score = (ai ? 0 : 100) + (name.contains("官方") ? 8 : 0) + (number > 0 ? 1 : 0)
            let track = Self(id:key,language:language,label:name + (ai && !tagged ? " · AI":""),ai:ai,url:url)
            result.append((track,score,number))
        }
        let ordered = result.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.number != $1.number { return $0.number > $1.number }
            if $0.track.label != $1.track.label { return $0.track.label < $1.track.label }
            return $0.track.id < $1.track.id
        }.map { $0.track }
        // Two translations can have identical labels. Use the same order
        // in the menu and the picker, without exposing signed addresses.
        let counts = Dictionary(grouping:ordered,by:\.label)
        var sequence:[String:Int] = [:]
        return ordered.map { track in
            guard (counts[track.label]?.count ?? 0) > 1 else { return track }
            sequence[track.label,default:0] += 1
            let label = track.label + " · " + String(sequence[track.label,default:1])
            return Self(id:track.id,language:track.language,label:label,ai:track.ai,url:track.url)
        }
    }
    static func defaults(_ tracks:[Self], preferred:String = "") -> (Self?,Self?) {
        let code = preferred.lowercased().trimmed
        let family = languageFamily(code)
        let preferredTrack = tracks.first { !code.isEmpty && $0.language.lowercased() == code }
            ?? tracks.first { !family.isEmpty && $0.family == family }
        let first = tracks.first { $0.chinese && !$0.ai } ?? tracks.first(where:\.chinese) ?? preferredTrack ?? tracks.first
        let english = tracks.first { $0.language.lowercased() == "en-us" }
            ?? tracks.first { $0.language.lowercased() == "en-gb" }
            ?? tracks.first { $0.language.lowercased().hasPrefix("en") }
        let second = (english?.language != first?.language ? english : nil)
            ?? tracks.first { $0.language != first?.language && $0.id != first?.id }
            ?? tracks.first { $0.id != first?.id }
        return (first,second)
    }
    func offline(_ index:Int) -> Self {
        Self(id:id,language:language,label:label,ai:ai,file:index)
    }
}

enum CaptionDocument {
    enum Format:String,CaseIterable,Sendable { case json, vtt, srt }
    // ExternalDropTargetPolicy.isSupportedSubtitleDropFileName (711).
    // Only expose the local file's display name. A URI or another app's
    // file path must never become a subtitle track or an export filename.
    enum Drop {
        static let extensions = ["srt","vtt","ass","ssa","json","bcc"]
        static let mime = ["application/x-subrip":"srt","text/vtt":"vtt","text/x-ssa":"ssa",
                           "text/x-ass":"ass","application/json":"json"]
        static func name(_ supplied:String?,mimeType:String?) -> String? {
            let raw = (supplied ?? "").trimmed
            guard raw.utf8.count <= 1024,!raw.contains("://"),raw.rangeOfCharacter(from:.controlCharacters) == nil
            else { return nil }
            let name = (raw.replacingOccurrences(of:"\\",with:"/") as NSString).lastPathComponent.trimmed
            let ext = (name as NSString).pathExtension.trimmed.lowercased()
            if extensions.contains(ext) { return name }
            guard let suffix = mime[(mimeType ?? "").trimmed.lowercased()] else { return nil }
            let stem = name.trimmingCharacters(in:CharacterSet(charactersIn:" ."))
            return stem.or("拖入字幕") + "." + suffix
        }
        // The receiving view is the window-local subscriber. Do not route
        // a provider through a global player when another window is active.
        struct Target:Equatable,Sendable {
            let mount,session,voice:UUID
            let offline:UUID?
            let scope:HistoryScope
            let part:CaptionClockPolicy.Part
            let privacy:Bool
        }
        struct Request:Identifiable,Equatable,Sendable {
            let id = UUID()
            let target:Target
            let selection:UUID
            func destination(_ current:Target?,selection:UUID) -> CaptionReselectionPolicy.Destination? {
                guard current == target else { return nil }
                return self.selection == selection ? .primary : .list
            }
        }
        // loadFileRepresentation invalidates its temporary file when the
        // completion returns. Take only bounded data, never retain the URL.
        static func read(_ file:URL,displayName:String?,mimeType:String?) throws -> (String,Data) {
            guard file.isFileURL,
                  let label = name(displayName ?? file.lastPathComponent,mimeType:mimeType) else {
                throw Failure("请拖入 SRT、WebVTT、ASS、SSA、BCC 或 JSON 字幕文件。")
            }
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            let info = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile == true,info.isSymbolicLink != true,
                  (info.fileSize ?? 0) <= CaptionDocument.limit else { throw Failure("字幕文件无效或超过 8 MB。") }
            let handle = try FileHandle(forReadingFrom:file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount:CaptionDocument.limit+1) ?? Data()
            guard !data.isEmpty,data.count <= CaptionDocument.limit else { throw Failure("字幕为空或超过 8 MB。") }
            return (label,data)
        }
    }
    // PiliSubtitleTools.writeDocument and subtitleDocumentResultBelongsTo.
    // A retry can preserve the format, never a URL, cue list or old write.
    struct Export:Equatable,Sendable {
        let id = UUID()
        let session:UUID
        let bv:String
        let cid:Int
        let format:Format
        init?(session:UUID,bv:String,cid:Int,format:Format) {
            guard !bv.trimmed.isEmpty,cid > 0 else { return nil }
            self.session = session
            self.bv = bv
            self.cid = cid
            self.format = format
        }
        func belongs(to session:UUID,bv:String,cid:Int) -> Bool {
            self.session == session && self.bv == bv && self.cid == cid
        }
    }
    // FileDocument may be copied and serialized away from the main actor.
    // Revoke every still-pending copy when the exact source is withdrawn.
    final class ExportBuffer:@unchecked Sendable {
        private let lock = NSLock()
        private var data:Data?
        init(_ data:Data) { self.data = data }
        func withdraw() {
            lock.lock()
            defer { lock.unlock() }
            data = nil
        }
        func contents() throws -> Data {
            lock.lock()
            defer { lock.unlock() }
            guard let data else { throw CancellationError() }
            return data
        }
    }
    static let limit = 8 * 1024 * 1024
    static func row(_ cues:[Subtitle],at position:Double,delay:Double = 0) -> Subtitle? {
        guard let i = index(cues,at:position,delay:delay) else { return nil }
        return cues[i]
    }
    // The clock and the transcript must agree even when consecutive lines
    // repeat their text or an offset moves several starts before time zero.
    static func index(_ cues:[Subtitle],at position:Double,delay:Double = 0) -> Int? {
        guard let time = CaptionClockPolicy.position(position,offset:delay),time >= 0 else { return nil }
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            guard let start = CaptionClockPolicy.boundary(cues[mid].start) else { return nil }
            if start <= time { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0,let end = CaptionClockPolicy.boundary(cues[lo-1].end),
              time <= end+CaptionClockPolicy.holdMS else { return nil }
        return lo-1
    }
    static func seek(_ cues:[Subtitle],index row:Int,offset:Double,duration:Double) -> Double? {
        guard cues.indices.contains(row),
              let target = CaptionClockPolicy.target(cues[row],offset:offset,duration:duration),
              index(cues,at:target,delay:offset) == row else { return nil }
        return target
    }
    // PiliSubtitleTools accepts the original cue times for all three export
    // formats. Use a language-specific file name without path components.
    static func filename(bv:String,cid:Int,label:String,format:Format) -> String {
        func safe(_ input:String,limit:Int,fallback:String) -> String {
            let blocked = CharacterSet(charactersIn:"/\\:*?\"<>|").union(.controlCharacters)
            var result = ""
            for letter in input.trimmed {
                let text = letter.unicodeScalars.contains(where:blocked.contains) ? "_" : String(letter)
                if result.utf8.count + text.utf8.count > limit { break }
                result += text
            }
            let value = result.trimmingCharacters(in:CharacterSet(charactersIn:" ."))
            return value.isEmpty ? fallback : value
        }
        let video = safe(bv,limit:48,fallback:"BiliPai")
        let language = safe(label,limit:120,fallback:"字幕")
        return "\(video)_\(cid)_\(language).\(format.rawValue)"
    }

    private static func word(_ raw:Wire, from:Double,to:Double) -> Subtitle.Word? {
        let text = raw.first("word","text","content").trimmed
        guard !text.isEmpty, let a = Double(raw.first("start","start_time")), let b = Double(raw.first("end","end_time")),
              a.isFinite,b.isFinite,b > a else { return nil }
        let variants = [(a,b),(a/1000,b/1000)]
        guard let (s,e) = variants.first(where:{ $0.0 >= from && $0.1 <= to }) ?? variants.first(where:{ $0.0 < to && $0.1 > from }) else { return nil }
        return Subtitle.Word(text:text,start:max(s,from),end:min(e,to))
    }
    private static func bili(_ data:Data) throws -> [Subtitle] {
        let input = try Wire(data:data)
        return input["body"].list.compactMap { row -> Subtitle? in
            guard let start = Double(row["from"].text), let end = Double(row["to"].text), start.isFinite, end.isFinite,
                  end > max(0,start), end < 1e10, !row["content"].text.trimmed.isEmpty else { return nil }
            let words = row["words"].list.compactMap { word($0,from:max(0,start),to:end) }
            return Subtitle(start:max(0,start),end:end,text:row["content"].text.trimmed,words:words.isEmpty ? nil : words)
        }
    }

    private static func seconds(_ stamp:String) -> Double? {
        let parts = stamp.trimmed.replacingOccurrences(of:",",with:".").split(separator:":",omittingEmptySubsequences:false)
        guard (2...3).contains(parts.count), let s = Double(parts.last!), s.isFinite, s >= 0, s < 60,
              let m = Int(parts[parts.count-2]), m >= 0, m < 60 else { return nil }
        let h = parts.count == 3 ? (Int(parts[0]) ?? -1) : 0
        guard h >= 0 && h < 100000 else { return nil }
        return Double(h*3600 + m*60) + s
    }

    private static func blocks(_ text:String) -> [Subtitle] {
        let lines = text.components(separatedBy:"\n")
        var entries:[Subtitle] = []
        var index = 0
        while index < lines.count {
            defer { index += 1 }
            let line = lines[index].trimmed
            if line.hasPrefix("NOTE ") || ["NOTE","REGION","STYLE"].contains(line) {
                while index < lines.count && !lines[index].trimmed.isEmpty { index += 1 }
                continue
            }
            guard let arrow = line.range(of:"-->"), let from = seconds(String(line[..<arrow.lowerBound])),
                  let stamp = line[arrow.upperBound...].split(whereSeparator:\.isWhitespace).first,
                  let to = seconds(String(stamp)), to > from else { continue }
            var content:[String] = []
            while index+1 < lines.count {
                let part = lines[index+1].trimmed
                if part.isEmpty || part.contains("-->") { break }
                index += 1
                content.append(part.plain.replacingOccurrences(of:"&nbsp;",with:" "))
            }
            entries.append(Subtitle(start:from,end:to,text:content.joined(separator:"\n").trimmed))
        }
        return entries
    }

    private static func ass(_ text:String) -> [Subtitle] {
        var start = 1, end = 2, body = 9
        var result:[Subtitle] = []
        var events = !text.lowercased().contains("[events]")
        for line in text.components(separatedBy:"\n") {
            let row = line.trimmed
            if row.hasPrefix("[") { events = row.lowercased() == "[events]"; continue }
            guard events, let colon = row.firstIndex(of:":") else { continue }
            let type = row[..<colon].lowercased()
            let fields = row[row.index(after:colon)...]
            if type == "format" {
                let cols = fields.split(separator:",",omittingEmptySubsequences:false).map { String($0).trimmed.lowercased() }
                if let a = cols.firstIndex(of:"start"), let b = cols.firstIndex(of:"end"), let c = cols.firstIndex(of:"text"),
                   c > a && c > b && c < 128 { start = a; end = b; body = c }
                continue
            }
            guard type == "dialogue" else { continue }
            let cols = fields.split(separator:",",maxSplits:body,omittingEmptySubsequences:false)
            guard cols.count > body, let from = seconds(String(cols[start])),let to = seconds(String(cols[end])),to > from else { continue }
            let value = String(cols[body]).replacingOccurrences(of:#"\{[^{}]*\}"#,with:"",options:.regularExpression)
                .replacingOccurrences(of:"\\N",with:"\n").replacingOccurrences(of:"\\n",with:"\n")
                .replacingOccurrences(of:"\\h",with:" ").trimmed
            result.append(Subtitle(start:from,end:to,text:value))
        }
        return result
    }

    static func decode(_ data:Data, name:String) throws -> [Subtitle] {
        guard !data.isEmpty, data.count <= limit else { throw Failure("字幕为空或超过 8 MB") }
        let encoding:String.Encoding = data.starts(with:[0xff,0xfe]) ? .utf16LittleEndian :
            data.starts(with:[0xfe,0xff]) ? .utf16BigEndian : .utf8
        guard var raw = String(data:data,encoding:encoding) else { throw Failure("请使用 UTF-8 或带字节顺序标记的 UTF-16 字幕") }
        if raw.hasPrefix("\u{feff}") { raw.removeFirst() }
        raw = raw.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        let ext = (name as NSString).pathExtension.lowercased()
        let lines:[Subtitle]
        if ["bcc","json"].contains(ext) || raw.trimmed.hasPrefix("{") { lines = try bili(Data(raw.utf8)) }
        else if ["ass","ssa"].contains(ext) || raw.lowercased().contains("[events]") { lines = ass(raw) }
        else { lines = blocks(raw) }
        let cues = CacheInventory.filter(lines)
        guard !cues.isEmpty else { throw Failure("没有有效字幕。支持 JSON、BCC、WebVTT、SRT 和 ASS。") }
        return cues
    }

    static func timestamp(_ time:Double,_ format:Format) -> String {
        let ms = time.isFinite ? Int((min(max(0,time),1e10)*1000).rounded()) : 0
        return String(format:"%02ld:%02ld:%02ld",ms/3600000,ms/60000%60,ms/1000%60) +
            (format == .srt ? "," : ".") + String(format:"%03ld",ms%1000)
    }
    static func encode(_ cues:[Subtitle],format:Format) throws -> Data {
        try Task.checkCancellation()
        let rows = CacheInventory.filter(cues)
        guard !rows.isEmpty else { throw Failure("没有可导出的字幕") }
        if format == .json {
            let values:[[String:Any]] = try rows.map { row in
                try Task.checkCancellation()
                var item:[String:Any] = ["from":row.start,"to":row.end,"content":row.text]
                if let words = row.words, !words.isEmpty {
                    let spans:[[String:Any]] = words.map { ["word":$0.text,"start":$0.start,"end":$0.end] }
                    item["words"] = spans
                }
                return item
            }
            return try JSONSerialization.data(withJSONObject:["body":values],options:[.sortedKeys])
        }
        var output = format == .vtt ? "WEBVTT\n\n" : ""
        for (index, row) in rows.enumerated() {
            if index % 256 == 0 { try Task.checkCancellation() }
            if format == .srt { output += "\(index+1)\n" }
            output += "\(timestamp(row.start,format)) --> \(timestamp(row.end,format))\n"
            let text = format == .vtt ? row.text.replacingOccurrences(of:"&",with:"&amp;")
                .replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;") : row.text
            output += text + "\n\n"
        }
        return Data(output.utf8)
    }
}
