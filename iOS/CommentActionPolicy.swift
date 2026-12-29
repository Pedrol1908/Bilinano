// GPL-3.0 · CommentTranslationPolicy.kt, CommentMention.kt, CommentMentionInsertPolicy.kt,
// ReplyTranslationViewModel.kt and HtmlEntityUtils.kt.
import Foundation

enum CommentMentionPolicy {
    struct User:Equatable,Sendable {
        let name:String
        let uid:Int
    }
    struct Mention:Equatable,Sendable {
        let start:Int
        let user:User
        var end:Int { start + 1 + user.name.utf16.count }
        func matches(_ text:String) -> Bool {
            guard user.uid > 0,!user.name.trimmed.isEmpty,start >= 0,end <= text.utf16.count,
                  let span = Range(NSRange(location:start,length:end-start),in:text),
                  text[span].utf16.elementsEqual(("@"+user.name).utf16) else { return false }
            return span.upperBound == text.endIndex || text[span.upperBound].isWhitespace
        }
    }
    // Only the picker creates identities. Use the end of this edit, not the
    // longest common prefix alone, to disambiguate adjacent identical names.
    static func edited(_ mentions:[Mention],before:String,after:String,cursor:Int,
                       selected:[User] = []) -> [Mention] {
        if selected.isEmpty && (mentions.isEmpty || before.utf16.elementsEqual(after.utf16)) { return mentions }
        let old = Array(before.utf16),new = Array(after.utf16)
        let shared = min(old.count,new.count)
        let limit = min(max(0,cursor),shared)
        var prefix = 0,suffix = 0
        while prefix < limit,old[prefix] == new[prefix] { prefix += 1 }
        while suffix < shared-prefix,old[old.count-1-suffix] == new[new.count-1-suffix] { suffix += 1 }
        var offset = cursor - selected.reduce(0) { $0 + $1.name.utf16.count + 2 }
        var result:[Mention] = []
        for original in mentions {
            let moved:Mention
            if original.end <= prefix { moved = original }
            else if original.start >= old.count-suffix {
                moved = Mention(start:original.start + new.count - old.count,user:original.user)
            } else { continue }
            if !selected.isEmpty,moved.end > offset,moved.start < cursor { continue }
            if moved.matches(after) { result.append(moved) }
        }
        for user in selected {
            let mention = Mention(start:offset,user:user)
            if mention.matches(after) { result.append(mention) }
            offset = mention.end + 1
        }
        return selected.isEmpty ? result : result.sorted { $0.start < $1.start }
    }
    // SwiftUI may replace the text before delivering the new selection.
    // Derive the end of a replacement from the old caret and length delta.
    // If the caret is unavailable, retain only unambiguous identities.
    static func replacing(_ mentions:[Mention],before:String,after:String,oldEnd:Int?) -> [Mention] {
        guard !mentions.isEmpty else { return [] }
        if let oldEnd,oldEnd >= 0,oldEnd <= before.utf16.count,
           after.utf16.count >= before.utf16.count-oldEnd,
           before.utf16.dropFirst(oldEnd).elementsEqual(after.utf16.suffix(before.utf16.count-oldEnd)) {
            return edited(mentions,before:before,after:after,cursor:oldEnd + after.utf16.count - before.utf16.count)
        }
        let suffix = zip(before.utf16.reversed(),after.utf16.reversed()).prefix { $0.0 == $0.1 }.count
        let leading = edited(mentions,before:before,after:after,cursor:after.utf16.count-suffix)
        let trailing = edited(mentions,before:before,after:after,cursor:after.utf16.count)
        return leading.filter { trailing.contains($0) }
    }
    static func ids(_ mentions:[Mention],text:String,message:String) -> [String:Int] {
        guard text.trimmed.utf16.elementsEqual(message.trimmed.utf16) else { return [:] }
        var ids:[String:Int] = [:]
        for item in mentions where item.matches(text) && ids[item.user.name] == nil {
            ids[item.user.name] = item.user.uid
        }
        return ids
    }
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

enum CommentPostPolicy {
    struct Unconfirmed:LocalizedError {
        var errorDescription:String? { "发布结果未知，已保留草稿。请查看评论区，避免重复发送。" }
    }
    static func encoded(_ users:[String:Int]) throws -> String? {
        let valid = users.filter { !$0.key.trimmed.isEmpty && $0.value > 0 }
        guard !valid.isEmpty else { return nil }
        let bytes = try JSONSerialization.data(withJSONObject:valid,options:[.sortedKeys,.withoutEscapingSlashes])
        return String(decoding:bytes,as:UTF8.self)
    }
    static func receipt(_ data:Wire) -> String? {
        for value in [data["reply"]["rpid"],data["rpid"],data["rpid_str"],data["reply"]["rpid_str"]] {
            if let id = value.actionCount.intValue,id > 0 { return String(id) }
        }
        return nil
    }
    static func row(_ data:Wire,id:String,user:Int) -> Remark? {
        guard let fresh = Remark(data["reply"]),fresh.id == id,fresh.mid == user,
              !fresh.text.trimmed.isEmpty || !fresh.pictures.isEmpty else { return nil }
        return fresh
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
