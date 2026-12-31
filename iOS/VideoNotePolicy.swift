// GPL-3.0 · VideoNoteContentCodec, VideoNoteTagPolicy, VideoNoteModels, VideoNoteRepository
import Foundation

struct VideoNoteText: Equatable, Sendable {
    var text:String
    var bold = false
    var highlight = false
    var list = false
    var italic = false
    var underline = false
    var strike = false
    // Local inline runs share the source operation until serialization.
    // An empty array denotes a uniform paragraph, as in the cloud model.
    var runs:[Run] = []
    // Only a local split at an inserted timestamp can produce this hint.
    // It is never read from an untrusted server field or sent over the wire.
    var continuedSource:Int? = nil
    struct Run:Equatable,Sendable {
        var text:String
        var formats:Set<VideoNoteStyles.Format>
        func row(_ value:String,bullet:Bool) -> VideoNoteText {
            var result = VideoNoteText(text:value)
            for format in formats { result[keyPath:format.field] = true }
            result.list = bullet && formats.contains(.list)
            return result
        }
    }
    var segments:[Run] {
        if !runs.isEmpty { return runs }
        return [.init(text:text,formats:Set(VideoNoteStyles.Format.allCases.filter { self[keyPath:$0.field] }))]
    }
    mutating func setSegments(_ parts:[Run]) {
        var merged:[Run] = []
        for part in parts where !part.text.isEmpty {
            if let last = merged.last,last.formats == part.formats {
                merged[merged.count-1].text += part.text
            } else { merged.append(part) }
        }
        text = merged.map(\.text).joined()
        runs = merged.count > 1 ? merged : []
        if !merged.isEmpty {
            for format in VideoNoteStyles.Format.allCases {
                self[keyPath:format.field] = merged.allSatisfy { $0.formats.contains(format) }
            }
        }
    }

    // A regular TextField can keep editing a formatted paragraph. Replace
    // only its changed grapheme range and inherit the adjacent typing style.
    mutating func replaceText(_ value:String) {
        guard !runs.isEmpty else { text = value; return }
        guard text.utf8.elementsEqual(value.utf8) == false else { return }
        var a = text.startIndex,b = value.startIndex
        while a < text.endIndex,b < value.endIndex,
              String(text[a]).utf8.elementsEqual(String(value[b]).utf8) {
            text.formIndex(after:&a)
            value.formIndex(after:&b)
        }
        var c = text.endIndex,d = value.endIndex
        while c > a,d > b {
            let left = text.index(before:c),right = value.index(before:d)
            guard String(text[left]).utf8.elementsEqual(String(value[right]).utf8) else { break }
            c = left
            d = right
        }
        let prefix = text[..<a].utf16.count
        let suffix = text[..<c].utf16.count
        var head:[Run] = [],tail:[Run] = []
        var start = 0
        for part in runs {
            let string = part.text as NSString
            let end = start+string.length
            if prefix > start {
                head.append(.init(text:string.substring(to:min(prefix,end)-start),formats:part.formats))
            }
            if suffix < end {
                tail.append(.init(text:string.substring(from:max(start,suffix)-start),formats:part.formats))
            }
            start = end
        }
        if b < d {
            let formats = head.last?.formats ?? runs.first?.formats ?? []
            head.append(.init(text:String(value[b..<d]),formats:formats))
        }
        setSegments(head+tail)
    }

    func split(at offset:Int,origin:Int?) -> (left:VideoNoteText,right:VideoNoteText)? {
        guard offset > 0,offset < text.utf16.count,
              Range(NSRange(location:0,length:offset),in:text) != nil else { return nil }
        var head:[Run] = [],tail:[Run] = []
        var start = 0
        for part in segments {
            let value = part.text as NSString
            let cut = min(value.length,max(0,offset-start))
            if cut > 0 { head.append(.init(text:value.substring(to:cut),formats:part.formats)) }
            if cut < value.length { tail.append(.init(text:value.substring(from:cut),formats:part.formats)) }
            start += value.length
        }
        // The unfinished line continues after the timestamp. Only its
        // terminating run owns the bullet and the corresponding newline.
        var first = head.count
        while first > 0 {
            first -= 1
            let part = head[first]
            if let end = part.text.lastIndex(of:"\n") {
                let after = part.text.index(after:end)
                if after < part.text.endIndex,part.formats.contains(.list) {
                    head[first].text = String(part.text[..<after])
                    head.insert(.init(text:String(part.text[after...]),formats:part.formats.subtracting([.list])),
                                at:first+1)
                }
                break
            }
            head[first].formats.remove(.list)
        }
        var left = self,right = self
        left.setSegments(head)
        right.setSegments(tail)
        right.continuedSource = origin ?? continuedSource
        guard !left.text.isEmpty,!right.text.isEmpty,(left.text+right.text).utf8.elementsEqual(text.utf8)
        else { return nil }
        return (left,right)
    }

    // A native change carries an exact UTF-16 range, even when several
    // identical words have different styles. Splice at that range instead
    // of looking for a matching string in the paragraph.
    func replacing(_ range:NSRange,with replacement:String,
                   typing pending:Set<VideoNoteStyles.Format>? = nil,pasted:[Run]? = nil) -> VideoNoteText? {
        guard range.location >= 0,range.length >= 0,range.location <= text.utf16.count,
              range.length <= text.utf16.count-range.location,Range(range,in:text) != nil else { return nil }
        let lower = range.location,upper = NSMaxRange(range)
        var prefix:[Run] = [],suffix:[Run] = []
        var selected:Set<VideoNoteStyles.Format>?
        var start = 0
        for part in segments {
            let value = part.text as NSString
            let end = start+value.length
            if lower > start {
                prefix.append(.init(text:value.substring(to:min(end,lower)-start),formats:part.formats))
            }
            if lower < end,upper > start,selected == nil { selected = part.formats }
            if upper < end {
                suffix.append(.init(text:value.substring(from:max(start,upper)-start),formats:part.formats))
            }
            start = end
        }
        if let pasted {
            guard !pasted.isEmpty,pasted.map(\.text).joined().utf8.elementsEqual(replacement.utf8) else { return nil }
            prefix.append(contentsOf:pasted)
        } else if !replacement.isEmpty {
            let nearby = prefix.last?.formats ?? suffix.first?.formats
            let inherited:Set<VideoNoteStyles.Format> = selected ?? nearby ?? segments.first?.formats ?? []
            prefix.append(.init(text:replacement,formats:pending ?? inherited))
        }
        var result = self
        result.setSegments(prefix+suffix)
        guard result.text.utf8.elementsEqual((text as NSString).replacingCharacters(in:range,with:replacement).utf8)
        else { return nil }
        return result
    }
}

struct VideoNoteQuote: Equatable, Sendable { var text:String }

struct VideoNoteStamp: Equatable, Sendable {
    var seconds:Int
    var cid:Int
    var index:Int
    var cidCount:Int
    var label:String
    // Moving a marker to another part would silently change the identity
    // of a cloud tag. A retime keeps its owner, custom title and part index.
    func updated(from current:Self) -> Self? {
        guard cid > 0,current.cid == cid,current.seconds >= 0,current.seconds != seconds else { return nil }
        var result = self
        result.seconds = current.seconds
        if label.isEmpty || label == VideoNote.stamp(seconds) { result.label = VideoNote.stamp(current.seconds) }
        return result
    }
}

enum VideoNoteBlock: Equatable, Sendable {
    case text(VideoNoteText)
    case quote(VideoNoteQuote)
    case stamp(VideoNoteStamp)
}

struct VideoNoteDocument: Equatable, Sendable {
    var title:String
    var blocks:[VideoNoteBlock]
    // VideoNoteContentCodec indexes timestamp tags by operation number.
    // Expand first, and keep a separate map to the unsplit source rows.
    var operations:(document:VideoNoteDocument,source:[Int]) {
        var output:[VideoNoteBlock] = [],source:[Int] = []
        for (index,block) in blocks.enumerated() {
            guard case .text(var row) = block else {
                output.append(block)
                source.append(index)
                continue
            }
            if row.runs.isEmpty {
                row.continuedSource = nil
                output.append(.text(row))
                source.append(index)
                continue
            }
            for (part,run) in row.runs.enumerated() {
                let last = part == row.runs.count-1
                // A bullet is a paragraph property. Do not let encodeBlock
                // inject a newline at an interior formatting boundary.
                if !last,run.formats.contains(.list),let newline = run.text.lastIndex(of:"\n") {
                    let split = run.text.index(after:newline)
                    output.append(.text(run.row(String(run.text[..<split]),bullet:true)))
                    source.append(index)
                    if split < run.text.endIndex {
                        output.append(.text(run.row(String(run.text[split...]),bullet:false)))
                        source.append(index)
                    }
                } else {
                    output.append(.text(run.row(run.text,bullet:last)))
                    source.append(index)
                }
            }
        }
        return (VideoNoteDocument(title:title,blocks:output),source)
    }
}

struct VideoNoteEncoded: Equatable, Sendable {
    let content:String
    let tags:String
    let summary:String
    let contentLength:Int
}

enum VideoNoteError: LocalizedError, Equatable {
    case notLoggedIn
    case missingCsrf
    case forbidden
    case api(code:Int,message:String)

    var errorDescription:String? {
        switch self {
        case .notLoggedIn: return "请先登录"
        case .missingCsrf: return "登录态缺少 CSRF，请重新登录后再试"
        case .forbidden: return "该视频暂不支持笔记"
        case .api(let code,let message): return message.isEmpty ? "笔记接口返回异常：" + String(code) : message
        }
    }

    // classifyApiError: the three documented codes keep their own branch.
    static func classify(code:Int,message:String) -> VideoNoteError {
        if code == -101 { return .notLoggedIn }
        if code == -111 { return .missingCsrf }
        if code == 79513 { return .forbidden }
        return .api(code:code,message:message)
    }
}

struct VideoNotePayload {
    let aid:Int
    let noteID:String?
    let title:String
    let summary:String
    let content:String
    let tags:String
    let contentLength:Int
    var publish = false

    // savePrivateNote sends a linked map; keep the same order and only add
    // note_id when it is already known.
    func fields(csrf:String) -> [(String,String)] {
        var rows:[(String,String)] = [
            ("oid",String(aid)),("oid_type","0"),("title",title),("summary",summary),
            ("content",content),("tags",tags),("cls","1"),("from","save"),
            ("cont_len",String(contentLength)),("platform","web"),
            ("publish",publish ? "1" : "0"),("csrf",csrf)
        ]
        if let noteID,!noteID.isEmpty { rows.append(("note_id",noteID)) }
        return rows
    }

    // An empty document is rejected before any request is made.
    var valid:Bool { contentLength > 0 }
}

enum VideoNote {
    static let highlight = "#fff359"

    // VideoNoteModels: two-digit minutes and seconds, never negative.
    static func stamp(_ seconds:Int) -> String {
        let safe = max(0,seconds)
        return String(format:"%02d:%02d",safe/60,safe%60)
    }

    // loadPrivateNote takes the first non-blank archive id.
    static func firstNoteID(_ ids:[String]) -> String? {
        for id in ids where !id.trimmed.isEmpty { return id }
        return nil
    }

    // getVideoNoteForbidState keeps the entrance when the field is absent.
    static func forbid(_ data:Wire) -> Bool {
        data["forbid_note_entrance"].int != 0 || data["forbid_note_entrance"].text == "true"
    }
}

enum VideoNoteCodec {
    // decode: unknown keys are ignored and a damaged payload yields no blocks.
    static func decode(title:String,content:String) -> VideoNoteDocument {
        guard let data = content.data(using:.utf8),
              let rows = (try? JSONSerialization.jsonObject(with:data)) as? [Any] else {
            return VideoNoteDocument(title:title,blocks:[])
        }
        var blocks = [VideoNoteBlock]()
        for element in rows {
            guard let object = element as? [String:Any],let insert = object["insert"] else { continue }
            let attributes = object["attributes"] as? [String:Any] ?? [:]
            if let text = insert as? String {
                if flag(attributes["blockquote"]) {
                    let value = text.hasSuffix("\n") ? String(text.dropLast()) : text
                    if !value.trimmed.isEmpty { blocks.append(.quote(VideoNoteQuote(text:value))) }
                    continue
                }
                if text.isEmpty { continue }
                blocks.append(.text(styledText(text,attributes:attributes)))
                continue
            }
            guard let payload = insert as? [String:Any],
                  let tag = payload["tag"] as? [String:Any] else { continue }
            blocks.append(.stamp(timestamp(tag)))
        }
        return VideoNoteDocument(title:title,blocks:blocks)
    }

    static func styledText(_ text:String,attributes:[String:Any]) -> VideoNoteText {
        VideoNoteText(text:text,bold:flag(attributes["bold"]),
            highlight:value(attributes["background"]) == VideoNote.highlight,
            list:value(attributes["list"]) == "bullet",
            italic:flag(attributes["italic"]),underline:flag(attributes["underline"]),
            strike:flag(attributes["strike"]))
    }
    static func timestamp(_ tag:[String:Any]) -> VideoNoteStamp {
        let seconds = number(tag["seconds"])
        let label = value(tag["title"]).trimmed
        return VideoNoteStamp(seconds:seconds,cid:number(tag["cid"]),
            index:number(tag["index"]),cidCount:tag["cidCount"] == nil ? 1 : number(tag["cidCount"]),
            label:label.isEmpty ? VideoNote.stamp(seconds) : label)
    }

    // encode: content is a Quill-style delta array, tags only lists timestamps.
    static func encode(_ source:VideoNoteDocument) -> VideoNoteEncoded {
        let document = source.operations.document
        var rows = [[String:Any]]()
        for (index,block) in document.blocks.enumerated() { rows.append(encodeBlock(index,block)) }
        let text = plainText(document)
        return VideoNoteEncoded(content:json(rows),tags:tags(document.blocks),
            summary:summary(text),contentLength:text.utf16.count)
    }

    static func plainText(_ document:VideoNoteDocument) -> String {
        var text = ""
        for block in document.blocks {
            switch block {
            case .text(let row): text += row.text
            case .quote(let row): text += row.text
            case .stamp(let row): text += "[" + row.label + "]"
            }
        }
        return text.trimmed
    }

    // Summary flattens newlines and keeps the first 80 UTF-16 units, matching
    // Kotlin's String.take(80).
    static func summary(_ text:String) -> String {
        let flat = text.replacingOccurrences(of:"\n",with:" ").trimmed
        return String(decoding:Array(flat.utf16.prefix(80)),as:UTF16.self)
    }

    static func tags(_ blocks:[VideoNoteBlock]) -> String {
        var rows = [[String:Any]]()
        for (index,block) in blocks.enumerated() {
            guard case .stamp(let row) = block else { continue }
            rows.append(["cid":row.cid,"status":0,"index":row.index,"seconds":row.seconds,"pos":index])
        }
        return json(rows)
    }

    private static func encodeBlock(_ index:Int,_ block:VideoNoteBlock) -> [String:Any] {
        switch block {
        case .text(let row):
            var attributes = [String:Any]()
            if row.bold { attributes["bold"] = true }
            if row.highlight { attributes["background"] = VideoNote.highlight }
            if row.list { attributes["list"] = "bullet" }
            if row.italic { attributes["italic"] = true }
            if row.underline { attributes["underline"] = true }
            if row.strike { attributes["strike"] = true }
            let text = row.list && !row.text.hasSuffix("\n") ? row.text + "\n" : row.text
            var object:[String:Any] = ["insert":text]
            if !attributes.isEmpty { object["attributes"] = attributes }
            return object
        case .quote(let row):
            let text = row.text.hasSuffix("\n") ? row.text : row.text + "\n"
            return ["insert":text,"attributes":["blockquote":true]]
        case .stamp(let row):
            let tag:[String:Any] = ["cid":row.cid,"status":0,"index":row.index,"seconds":row.seconds,
                "cidCount":max(1,row.cidCount),"key":String(index),"title":row.label]
            return ["insert":["tag":tag]]
        }
    }

    private static func json(_ rows:[[String:Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject:rows,options:[.sortedKeys]) else {
            return "[]"
        }
        return String(decoding:data,as:UTF8.self)
    }

    private static func flag(_ value:Any?) -> Bool {
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String { return text == "true" }
        return false
    }

    private static func value(_ value:Any?) -> String {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private static func number(_ value:Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text) ?? 0 }
        return 0
    }
}
