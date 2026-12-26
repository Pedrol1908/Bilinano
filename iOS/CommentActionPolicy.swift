// GPL-3.0 · CommentTranslationPolicy.kt, CommentMentionInsertPolicy.kt,
// ReplyTranslationViewModel.kt and HtmlEntityUtils.kt.
import Foundation

enum CommentMentionPolicy {
    struct Query:Equatable {
        let at:Int
        let text:String
    }
    struct Edit:Equatable {
        let text:String
        let cursor:Int
    }
    static func query(_ text:String,cursor:Int) -> Query? {
        let offset = min(max(0,cursor),text.utf16.count)
        guard offset > 0,let end = Range(NSRange(location:offset,length:0),in:text)?.lowerBound,
              let at = text[..<end].lastIndex(of:"@") else { return nil }
        let fragment = text[text.index(after:at)..<end]
        guard !fragment.contains(where:{ $0.isWhitespace }) else { return nil }
        return Query(at:at.utf16Offset(in:text),text:String(fragment))
    }
    static func inserting(_ names:[String],in text:String,cursor:Int) -> Edit? {
        let offset = min(max(0,cursor),text.utf16.count)
        guard !names.isEmpty else { return Edit(text:text,cursor:offset) }
        let start = query(text,cursor:offset)?.at ?? offset
        guard let range = Range(NSRange(location:start,length:offset-start),in:text) else { return nil }
        var insertion = ""
        for name in names {
            guard !name.trimmed.isEmpty,!name.contains("@"),
                  !name.unicodeScalars.contains(where:{ $0.properties.isBidiControl ||
                    $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0) }) else { return nil }
            insertion += "@"+name+" "
            guard insertion.utf16.count <= 1000 else { return nil }
        }
        let updated = text.replacingCharacters(in:range,with:insertion)
        guard updated.utf16.count <= 1000 else { return nil }
        return Edit(text:updated,cursor:start+insertion.utf16.count)
    }
}

enum CommentTranslationPolicy {
    struct Key:Sendable,Hashable {
        let scope:HistoryScope
        let type,oid,rpid:Int
        init?(subject:Subject,reply:String,scope:HistoryScope) {
            guard subject.type == 1,let oid = Int(subject.id),oid > 0,let id = Int(reply),id > 0 else { return nil }
            self.scope = scope
            self.type = subject.type
            self.oid = oid
            self.rpid = id
        }
    }
    struct Entry:Equatable {
        let text:String
        var visible = true
    }
    struct Cache {
        private(set) var values:[Key:Entry] = [:]
        private var order:[Key] = []
        private var pending = Set<Key>()
        func loading(_ key:Key) -> Bool { pending.contains(key) }
        mutating func begin(_ key:Key) -> Bool {
            guard values[key] == nil else { return false }
            return pending.insert(key).inserted
        }
        private mutating func record(_ value:Entry,for key:Key) {
            values[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > 256 { values[order.removeFirst()] = nil }
        }
        mutating func finish(_ key:Key,message:String?) {
            guard pending.remove(key) != nil,let text = message?.trimmed,!text.isEmpty else { return }
            record(Entry(text:text),for:key)
        }
        mutating func toggle(_ key:Key) {
            guard var value = values[key] else { return }
            value.visible.toggle()
            record(value,for:key)
        }
    }

    private static let ignored = [
        #"^\s*回复\s*(?:@[^\s@:：]+|[^\s:：]+)\s*[:：]"#,
        #"(?i)\b(?:https?://|www\.)\S+"#, #"@[^\s@:：]+"#, #"\[[^\]\n]{1,30}\]"#, #"[^\p{L}]"#
    ].compactMap { try? NSRegularExpression(pattern:$0) }
    private static let groups = try? NSRegularExpression(
        pattern:#"(\p{sc=Han}+)|(\p{sc=Latin}+)|(?:\p{sc=Common}|\p{sc=Inherited})+|(\p{L})"#)
    // A missing or negative server hint can still contain foreign prose.
    static func offer(hint:Int,message:String) -> Bool {
        if hint == 2 { return true }
        guard !message.isEmpty,message.utf16.count <= 32768,let groups else { return false }
        var text = message
        for regex in ignored {
            text = regex.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:" ")
        }
        var han = 0,latin = 0,words = 0
        for match in groups.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            if match.range(at:3).location != NSNotFound { return true }
            guard let range = Range(match.range,in:text) else { continue }
            if match.range(at:1).location != NSNotFound { han += text[range].unicodeScalars.count }
            if match.range(at:2).location != NSNotFound {
                words += 1
                latin += text[range].unicodeScalars.count
            }
        }
        return latin >= 3 && (han == 0 || (words >= 2 && latin >= han))
    }
    private static let entities = try? NSRegularExpression(pattern:#"&(#\d+|#[xX][0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]*);?"#)
    static func unescape(_ text:String) -> String {
        guard text.contains("&"),let entities else { return text }
        let named = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" "]
        var output = ""
        var start = text.startIndex
        for match in entities.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let full = Range(match.range,in:text),let key = Range(match.range(at:1),in:text) else { continue }
            let token = String(text[key])
            var replacement = named[token]
            if token.hasPrefix("#") {
                let hex = token.lowercased().hasPrefix("#x")
                if let n = UInt32(token.dropFirst(hex ? 2 : 1),radix:hex ? 16 : 10),n > 0,
                   let scalar = Unicode.Scalar(n) { replacement = String(scalar) }
            }
            output += text[start..<full.lowerBound]
            output += replacement ?? String(text[full])
            start = full.upperBound
        }
        output += text[start...]
        return output
    }
}
