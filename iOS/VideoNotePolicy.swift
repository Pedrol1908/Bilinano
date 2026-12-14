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
}

struct VideoNoteQuote: Equatable, Sendable { var text:String }

struct VideoNoteStamp: Equatable, Sendable {
    var seconds:Int
    var cid:Int
    var index:Int
    var cidCount:Int
    var label:String
}

enum VideoNoteBlock: Equatable, Sendable {
    case text(VideoNoteText)
    case quote(VideoNoteQuote)
    case stamp(VideoNoteStamp)
}

struct VideoNoteDocument: Equatable, Sendable {
    var title:String
    var blocks:[VideoNoteBlock]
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
                blocks.append(.text(VideoNoteText(text:text,bold:flag(attributes["bold"]),
                    highlight:value(attributes["background"]) == VideoNote.highlight,
                    list:value(attributes["list"]) == "bullet",
                    italic:flag(attributes["italic"]),underline:flag(attributes["underline"]),
                    strike:flag(attributes["strike"]))))
                continue
            }
            guard let payload = insert as? [String:Any],
                  let tag = payload["tag"] as? [String:Any] else { continue }
            let seconds = number(tag["seconds"])
            let label = value(tag["title"]).trimmed
            blocks.append(.stamp(VideoNoteStamp(seconds:seconds,cid:number(tag["cid"]),
                index:number(tag["index"]),
                cidCount:tag["cidCount"] == nil ? 1 : number(tag["cidCount"]),
                label:label.isEmpty ? VideoNote.stamp(seconds) : label)))
        }
        return VideoNoteDocument(title:title,blocks:blocks)
    }

    // encode: content is a Quill-style delta array, tags only lists timestamps.
    static func encode(_ document:VideoNoteDocument) -> VideoNoteEncoded {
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
