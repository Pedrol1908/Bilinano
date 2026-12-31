// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai 711 · VideoFreeAiChatController, AssistantMarkdownComponents,
// AssistantIntelligentUi. Interpret at most one widget from a model answer.
// All strings are display data. No model-provided URL, setting or command
// is represented by an action. Followups are draft text, never submissions.
import Foundation

enum CompanionCardPolicy {
    enum Block:Equatable,Sendable {
        case text(String),pending,card(Card)
    }
    enum Kind:Equatable,Sendable {
        case timeline,metrics,comparison,checklist,barChart,callout,actionGroup
    }
    enum Tone:Equatable,Sendable {
        case neutral,accent,positive,warning,info
        fileprivate init(_ name:String) {
            switch name.lowercased() {
            case "accent","primary":self = .accent
            case "positive","success","good","ok":self = .positive
            case "warning","warn","caution":self = .warning
            case "info","tip":self = .info
            default:self = .neutral
            }
        }
    }
    enum Action:Equatable,Sendable {
        case seek(label:String,seconds:Int)
        case followup(label:String,prompt:String)
        var label:String {
            switch self {
            case let .seek(label,_),let .followup(label,_):return label
            }
        }
    }
    struct Item:Identifiable,Equatable,Sendable {
        let id:Int
        let title:String
        var detail = "",value = "",badge = "",timeLabel = ""
        var points:[String] = []
        var highlight = false,checked = false
        var tone:Tone = .neutral
        var number:Double?
        var seconds:Int?
        var action:Action?
    }
    struct Card:Equatable,Sendable {
        let kind:Kind
        let title:String
        let raw:String
        var subtitle = "",unit = "",body = ""
        var tone:Tone = .neutral
        var items:[Item] = []
        var action:Action?
    }

    private typealias Chat = CompanionChatPolicy
    private static let tags:Set<String> = ["bili-ui","intelligent-ui","bilipai-ui"]
    private static let maximum = 6000
    static func seekable(_ seconds:Int,duration:Int,watchedMS:Int? = nil) -> Bool {
        duration > 0 && seconds >= 0 && seconds < duration &&
            Chat.allowsTimestamp(seconds,watchedMS:watchedMS)
    }

    // Use whole lines and preserve original indices, including CRLF. A code
    // example in an ordinary or longer Markdown fence cannot open a widget.
    static func blocks(_ answer:String,duration:Int,watchedMS:Int? = nil,streaming:Bool = false) -> [Block] {
        guard !answer.isEmpty else { return [] }
        guard answer.utf16.count <= Chat.answerLimit else { return [.text(answer)] }
        var fence:(mark:Character,size:Int,start:String.Index,body:String.Index,ui:Bool)?
        var offset = answer.startIndex
        while offset < answer.endIndex {
            let start = offset
            let end = answer[offset...].firstIndex(where:{ $0.isNewline }) ?? answer.endIndex
            offset = end == answer.endIndex ? end : answer.index(after:end)
            let line = answer[start..<end].trimmingCharacters(in:.whitespaces)
            if let open = fence {
                guard line.count >= open.size,line.allSatisfy({ $0 == open.mark }) else { continue }
                fence = nil
                guard open.ui else { continue }
                let json = answer[open.body..<start].trimmingCharacters(in:.whitespacesAndNewlines)
                let original = String(answer[open.start..<offset])
                guard let card = decode(json,raw:original,duration:duration,watchedMS:watchedMS) else { continue }
                var result = [Block]()
                if open.start > answer.startIndex { result.append(.text(String(answer[..<open.start]))) }
                result.append(.card(card))
                if offset < answer.endIndex { result.append(.text(String(answer[offset...]))) }
                return result
            }
            guard let mark = line.first,mark == "`" || mark == "~" else { continue }
            let length = line.prefix(while:{ $0 == mark }).count
            guard length >= 3 else { continue }
            let label = line.dropFirst(length).trimmingCharacters(in:.whitespaces).lowercased()
            fence = (mark,length,start,offset,mark == "`" && length == 3 && tags.contains(label))
        }
        if streaming,let open = fence,open.ui,answer[open.body...].utf16.count <= maximum {
            return open.start == answer.startIndex ? [.pending] : [.text(String(answer[..<open.start])),.pending]
        }
        return [.text(answer)]
    }

    // JSONSerialization normally accepts duplicate keys. Reject ambiguous
    // objects (including escaped duplicates) and deep input before decoding.
    private static func bounded(_ json:String) -> Bool {
        guard !json.isEmpty,json.utf16.count <= maximum,!Chat.containsSensitiveSecret(json) else { return false }
        let bytes = Array(json.utf8)
        var levels = [Set<String>]()
        var index = 0
        while index < bytes.count {
            let start = index
            let byte = bytes[index]
            index += 1
            switch byte {
            case 123,91:
                guard levels.count < 8 else { return false }
                levels.append([])
            case 125,93:
                guard !levels.isEmpty else { return false }
                levels.removeLast()
            case 34:
                while index < bytes.count,bytes[index] != 34 {
                    index += bytes[index] == 92 ? 2 : 1
                }
                guard index < bytes.count else { return false }
                index += 1
                let end = index
                while index < bytes.count,[9,10,13,32].contains(bytes[index]) { index += 1 }
                if index < bytes.count,bytes[index] == 58 {
                    guard !levels.isEmpty,
                          let key = try? JSONDecoder().decode(String.self,from:Data(bytes[start..<end])),
                          levels[levels.count-1].insert(key).inserted else { return false }
                }
            default:break
            }
        }
        return levels.isEmpty
    }

    private typealias Object = [String:Any]
    private static func primitive(_ value:Any?) -> String {
        if let string = value as? String { return string.trimmingCharacters(in:.whitespacesAndNewlines) }
        guard let number = value as? NSNumber else { return "" }
        if String(cString:number.objCType) == "c" { return number.boolValue ? "true" : "false" }
        return number.stringValue
    }
    private static func text(_ row:Object,_ keys:String...,limit:Int) -> String {
        for key in keys {
            let value = primitive(row[key])
            if !value.isEmpty { return Chat.limited(value,to:limit) }
        }
        return ""
    }
    private static func flag(_ row:Object,_ keys:String...) -> Bool {
        for key in keys {
            switch primitive(row[key]).lowercased() {
            case "true":return true
            case "false":return false
            default:continue
            }
        }
        return false
    }
    private static func list(_ row:Object,_ keys:String...,limit:Int = 8) -> ArraySlice<Any> {
        for key in keys {
            if let entries = row[key] as? [Any] { return entries.prefix(limit) }
        }
        return []
    }
    private static func time(_ raw:String) -> Int? {
        guard !raw.isEmpty,raw.utf8.count <= 20 else { return nil }
        let parts = raw.split(separator:":",omittingEmptySubsequences:false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0
        for (index,part) in parts.enumerated() {
            guard !part.isEmpty,part.utf8.allSatisfy({ (48...57).contains($0) }),let n = Int(part),
                  index == 0 || n < 60,seconds <= (Int.max-n)/60 else { return nil }
            seconds = seconds*60+n
        }
        return seconds
    }
    private static func moment(_ row:Object,duration:Int,watchedMS:Int?) -> (String,Int?) {
        var candidates = [Int]()
        var label = ""
        for key in ["time","timestamp","time_label","time_sec","seconds","sec"] where row[key] != nil {
            let raw = primitive(row[key])
            if label.isEmpty,["time","timestamp","time_label"].contains(key) {
                label = Chat.limited(raw,to:20)
            }
            guard let seconds = time(raw),candidates.first == nil || candidates.first == seconds else {
                return (label,nil)
            }
            candidates.append(seconds)
        }
        guard let seconds = candidates.first else { return (label,nil) }
        if label.isEmpty {
            let minutes = seconds/60,remainder = seconds%60
            label = (minutes < 10 ? "0" : "") + String(minutes) + (remainder < 10 ? ":0" : ":") + String(remainder)
        }
        return (label,seekable(seconds,duration:duration,watchedMS:watchedMS) ? seconds : nil)
    }
    private static func plainAction(_ text:String) -> Bool {
        !text.isEmpty && text.rangeOfCharacter(from:.controlCharacters) == nil &&
            text.range(of:#"(?i)(?:[a-z][a-z0-9+.-]*://|www\.|javascript:|data:|mailto:|tel:)"#,
                       options:.regularExpression) == nil
    }
    private static func action(_ value:Any?,duration:Int,watchedMS:Int?) -> Action? {
        guard let row = value as? Object else { return nil }
        let kind = text(row,"kind","type","action",limit:32).lowercased()
        let label = text(row,"label","title","text",limit:40)
        let base:Set<String> = ["kind","type","action","label","title","text"]
        guard plainAction(label),["kind","type","action"].filter({ row[$0] != nil }).count == 1 else { return nil }
        switch kind {
        case "seek_video","seek","jump_time":
            let fields = base.union(["time","timestamp","time_sec","seconds","sec"])
            guard Set(row.keys).isSubset(of:fields),
                  let seconds = moment(row,duration:duration,watchedMS:watchedMS).1 else { return nil }
            return .seek(label:label,seconds:seconds)
        case "ask","ask_followup","followup","prompt":
            guard Set(row.keys).isSubset(of:base.union(["prompt","question"])) else { return nil }
            let question = text(row,"prompt","question",limit:180)
            let draft = question.isEmpty ? label : question
            guard plainAction(draft),!Chat.containsSensitiveSecret(draft) else { return nil }
            return .followup(label:label,prompt:draft)
        default:return nil
        }
    }

    private static func decode(_ json:String,raw:String,duration:Int,watchedMS:Int?) -> Card? {
        guard bounded(json),let row = (try? JSONSerialization.jsonObject(with:Data(json.utf8))) as? Object,
              let normalized = try? JSONSerialization.data(withJSONObject:row,options:[.withoutEscapingSlashes]),
              !Chat.containsSensitiveSecret(String(decoding:normalized,as:UTF8.self)) else { return nil }
        let type = text(row,"type","component","kind",limit:32).lowercased()
        let title = text(row,"title","heading",limit:80)
        let subtitle = text(row,"subtitle","description",limit:120)
        func parseAction(_ value:Any?) -> Action? { action(value,duration:duration,watchedMS:watchedMS) }
        func make(_ kind:Kind,_ fallback:String,_ entries:ArraySlice<Any>,
                  _ build:(Int,Any) -> Item?) -> Card? {
            let items = entries.enumerated().compactMap { build($0.offset,$0.element) }
            guard !items.isEmpty else { return nil }
            var result = Card(kind:kind,title:title.isEmpty ? fallback : title,raw:raw)
            result.items = items
            result.subtitle = subtitle
            return result
        }
        switch type {
        case "timeline","chapters","moments":
            return make(.timeline,"时间轴要点",list(row,"items","chapters","nodes")) { id,entry in
                guard let obj = entry as? Object else { return nil }
                let name = text(obj,"title","label",limit:80)
                guard !name.isEmpty else { return nil }
                var item = Item(id:id,title:name)
                item.detail = text(obj,"detail","summary","description",limit:140)
                (item.timeLabel,item.seconds) = moment(obj,duration:duration,watchedMS:watchedMS)
                return item
            }
        case "metrics","stats","kpi":
            return make(.metrics,"关键参数",list(row,"items","metrics")) { id,entry in
                guard let obj = entry as? Object else { return nil }
                let label = text(obj,"label","name",limit:48)
                let value = text(obj,"value",limit:64)
                guard !label.isEmpty,!value.isEmpty else { return nil }
                var item = Item(id:id,title:label)
                item.value = value
                item.detail = text(obj,"detail","subtitle","note",limit:80)
                item.tone = Tone(text(obj,"tone","status",limit:20))
                return item
            }
        case "comparison","compare","options":
            return make(.comparison,"方案对比",list(row,"options","items",limit:4)) { id,entry in
                guard let obj = entry as? Object else { return nil }
                let name = text(obj,"title","name",limit:56)
                guard !name.isEmpty else { return nil }
                var item = Item(id:id,title:name)
                item.badge = text(obj,"badge","tag",limit:24)
                item.detail = text(obj,"summary","description",limit:120)
                item.points = list(obj,"points","pros","features",limit:6).compactMap {
                    let point = Chat.limited(primitive($0),to:100)
                    return point.isEmpty ? nil : point
                }
                item.highlight = flag(obj,"recommended","highlight")
                item.action = parseAction(obj["action"])
                return item
            }
        case "checklist","steps","todo":
            return make(.checklist,"操作清单",list(row,"items","steps")) { id,entry in
                let obj = entry as? Object
                let name = obj.map { text($0,"title","label","text",limit:100) } ?? Chat.limited(primitive(entry),to:100)
                guard !name.isEmpty else { return nil }
                var item = Item(id:id,title:name)
                if let obj {
                    item.detail = text(obj,"detail","description",limit:140)
                    item.checked = flag(obj,"checked","done")
                }
                return item
            }
        case "bar_chart","chart","bars":
            var chart = make(.barChart,"数据对比",list(row,"items","bars","data")) { id,entry in
                guard let obj = entry as? Object else { return nil }
                let name = text(obj,"label","name",limit:48)
                let number = Double(primitive(obj["value"])) ?? Double(primitive(obj["score"]))
                guard !name.isEmpty,let number,number.isFinite,number >= 0 else { return nil }
                var item = Item(id:id,title:name)
                item.number = number
                item.value = text(obj,"display","display_value","text",limit:32)
                item.highlight = flag(obj,"highlight","recommended")
                return item
            }
            chart?.unit = text(row,"unit",limit:16)
            return chart
        case "callout","tip","notice","card":
            let body = text(row,"body","content","message",limit:320)
            guard !title.isEmpty || !body.isEmpty else { return nil }
            var result = Card(kind:.callout,title:title.isEmpty ? "提示" : title,raw:raw)
            result.body = body
            let level = text(row,"tone","level","variant",limit:20)
            result.tone = Tone(level.isEmpty ? type : level)
            result.action = parseAction(row["action"])
            return result
        case "action_group","actions","quick_actions":
            return make(.actionGroup,"快捷操作",list(row,"actions","items",limit:6)) { id,entry in
                guard let action = parseAction(entry) else { return nil }
                var item = Item(id:id,title:action.label)
                item.action = action
                return item
            }
        default:return nil
        }
    }
}
