// GPL-3.0 · BpxComposerPolicy, BpxModels and BpxPermissions.filterContext.
import Foundation

enum BpxComposerPolicy {
    typealias Draft = BpxCommentFormatterPolicy.Draft
    enum Action:String,Decodable,Sendable {
        case insert,backspace,newline,clear = "clear_selection",undo,script
    }
    struct Key:Equatable,Sendable {
        let label:String
        var insert = ""
        var action:Action = .insert
        var span = 1
        var hint = ""
        var style = "normal"
        var variants:[String] = []
        var entry:String?
        var imageURL:URL?
    }
    struct Tab:Identifiable,Sendable {
        let id,title,layout:String
        let columns:Int
        let settingsKey:String?
        let keys:[Key]
        func resolved(_ values:[String:String]) -> [Key] {
            guard let settingsKey,let raw = values[settingsKey] else { return keys }
            var seen = Set<String>()
            var output = [Key]()
            for line in raw.split(whereSeparator:{ $0.isNewline }) {
                let phrase = String(line).trimmed
                guard !phrase.isEmpty,seen.insert(phrase).inserted else { continue }
                let title = BpxComposerPolicy.prefix(phrase,limit:48)
                let insert = BpxComposerPolicy.prefix(phrase,limit:500)
                if !title.isEmpty { output.append(Key(label:title,insert:insert,hint:phrase == title ? "" : insert)) }
                if output.count == 160 { break }
            }
            return Array((output + keys).prefix(160))
        }
        func rows(_ values:[String:String]) -> [[Key]] {
            var output = [[Key]]()
            var used = 0
            for key in resolved(values) {
                let width = layout == "keyboard" ? key.span : 1
                if used == 0 || used+width > columns { output.append([]); used = 0 }
                let last = output.count-1
                output[last].append(key)
                used += width
            }
            return output
        }
    }
    private struct RawSpec:Decodable {
        struct RawTab:Decodable {
            let id,title:String
            let layout,settingsKey:String?
            let columns:Int?
            let keys:[RawKey]?
        }
        struct RawKey:Decodable {
            let label:String
            let insert,hint,style,imageUrl,entry:String?
            let variants:[String]?
            let action:Action?
            let span:Int?
        }
        let tabs:[RawTab]
    }
    private static func prefix(_ input:String,limit:Int) -> String {
        var output = ""
        for ch in input {
            guard output.utf16.count + String(ch).utf16.count <= limit else { break }
            output.append(ch)
        }
        return output
    }
    struct Spec:Sendable {
        let priority:Int
        let tabs:[Tab]
        var hasImages:Bool { tabs.contains { $0.keys.contains { $0.imageURL != nil } } }
        var canOfferImages:Bool { hasImages || tabs.contains { $0.keys.contains { $0.action == .script } } }
        init(_ raw:Any?,priority:Int,entry:String?,version:Int,form:BpxForm,imageDomains:Set<String> = [],
             localPack:String? = nil,dataOnly:Bool = false) throws {
            let invalid = Failure("请检查评论扩展的标签、按键、处理函数和常用语设置。")
            guard let raw,let bytes = try? JSONSerialization.data(withJSONObject:raw,options:.fragmentsAllowed),
                  let parsed = try? JSONDecoder().decode(RawSpec.self,from:bytes),
                  (1...8).contains(parsed.tabs.count) else { throw invalid }
            var names = Set<String>()
            var tabs = [Tab]()
            for item in parsed.tabs {
                let layout = item.layout ?? "keyboard"
                let columns = item.columns ?? 4
                let dynamic = item.settingsKey?.trimmed ?? ""
                let keys = item.keys ?? []
                guard !item.id.trimmed.isEmpty,item.id.utf16.count <= 64,names.insert(item.id).inserted,
                      !item.title.trimmed.isEmpty,item.title.utf16.count <= 24,
                      ["keyboard","kaomoji","stickers"].contains(layout),(2...8).contains(columns),keys.count <= 160,
                      layout != "stickers" || dynamic.isEmpty,
                      (dynamic.isEmpty ? !keys.isEmpty : form.fields.contains(where:{ $0.key == dynamic && $0.type == "stringList" }))
                else { throw invalid }
                let loaded = try keys.map { key -> Key in
                    let action = key.action ?? .insert
                    if dataOnly,action == .script || key.entry != nil {
                        throw Failure("贴纸数据包不能包含脚本按键。脚本请在本地扩展中另行授权。")
                    }
                    let span = key.span ?? 1
                    let style = key.style ?? "normal"
                    let choices = key.variants ?? []
                    let insert = key.insert ?? ""
                    guard !key.label.trimmed.isEmpty,key.label.utf16.count <= 48,(1...columns).contains(span),
                          ["normal","accent","muted"].contains(style),insert.utf16.count <= 500,
                          choices.count <= 12,choices.allSatisfy({ (1...200).contains($0.utf16.count) }) else { throw invalid }
                    let rawImage = key.imageUrl?.trimmed ?? ""
                    var image:URL?
                    if let localPack {
                        guard layout == "stickers",BpxStickerPolicy.file(rawImage,pack:localPack) != nil,
                              let url = URL(string:rawImage),url.absoluteString == rawImage else { throw invalid }
                        image = url
                    } else if !rawImage.isEmpty || layout == "stickers" {
                        guard let url = BpxImagePolicy.url(rawImage,allowed:imageDomains),
                              BpxImagePolicy.request(url,allowed:imageDomains) != nil else {
                            throw Failure("贴纸需要清单已声明的公开 HTTPS 图片地址。")
                        }
                        image = url
                    }
                    var handler:String?
                    if action == .script {
                        let name = (key.entry ?? entry ?? "").trimmed
                        guard version == 2,!["__proto__","constructor","prototype"].contains(name),
                              name.range(of:#"^[A-Za-z_$][A-Za-z0-9_$]{0,63}\z"#,options:.regularExpression) != nil
                        else { throw invalid }
                        handler = name
                    }
                    return Key(label:key.label,insert:insert,action:action,span:span,hint:key.hint ?? "",
                               style:style,variants:choices,entry:handler,imageURL:image)
                }
                tabs.append(Tab(id:item.id,title:item.title,layout:layout,columns:columns,
                                settingsKey:dynamic.isEmpty ? nil : dynamic,keys:loaded))
            }
            self.priority = priority
            self.tabs = tabs
        }
        func handler(tab:String,key:Key) -> String? {
            guard key.action == .script,tabs.contains(where:{ $0.id == tab && $0.keys.contains(key) }) else { return nil }
            return key.entry
        }
    }
    struct Context:Sendable {
        let positionMS:Int
        let date,replyTo,bvid,title,owner:String
        let aid,cid,ownerMID,duration:Int
        let details:String
        var time:String {
            let seconds = max(0,positionMS)/1000
            let tail = String(format:"%02d:%02d",(seconds/60)%60,seconds%60)
            return seconds >= 3600 ? String(format:"%02lld:",Int64(seconds/3600)) + tail : tail
        }
    }
    struct Invocation {
        let tab:String
        let key:Key
        let context:Context
        let draft:Draft
        func fields(for script:BpxLocalTrack) throws -> [String:Any] {
            guard script.composer?.handler(tab:tab,key:key) != nil,
                  let selection = Range(draft.selection,in:draft.text) else { throw CancellationError() }
            var result:[String:Any] = ["keyLabel":key.label]
            if script.draftRead {
                result["draft"] = draft.text
                result["selection"] = String(draft.text[selection])
            }
            if (script.comments || script.draftRead),!context.replyTo.isEmpty { result["replyTo"] = context.replyTo }
            if script.playbackPosition { result["positionMs"] = max(0,context.positionMS) }
            if script.metadata {
                guard context.aid > 0,context.cid > 0,
                      context.bvid.range(of:#"^BV[A-Za-z0-9]{10}\z"#,options:.regularExpression) != nil
                else { throw Failure("当前视频信息不完整") }
                result["aid"] = context.aid
                result["cid"] = context.cid
                result["bvid"] = context.bvid
                result["url"] = "https://www.bilibili.com/video/" + context.bvid
                if context.duration > 0 { result["durationSec"] = context.duration }
                if context.ownerMID > 0 { result["ownerMid"] = context.ownerMID }
                if !context.title.isEmpty { result["title"] = context.title }
                if !context.owner.isEmpty { result["ownerName"] = context.owner }
                if !context.details.isEmpty { result["desc"] = context.details }
            }
            return result
        }
    }
    static func edit(_ key:Key,draft:Draft,context:Context) -> Draft? {
        let raw = draft.text
        guard var range = Range(draft.selection,in:raw) else { return nil }
        var insert = ""
        var offset:Int?
        switch key.action {
        case .undo,.script:return nil
        case .clear:guard !range.isEmpty else { return nil }
        case .backspace:
            if range.isEmpty {
                guard range.lowerBound > raw.startIndex else { return nil }
                // Respect the host text field's composed-character boundaries.
                range = raw.index(before:range.lowerBound)..<range.lowerBound
            }
        case .newline:insert = "\n"
        case .insert:
            insert = key.insert
            let replacements = [("time",context.time),("selection",String(raw[range])),("replyTo",context.replyTo.trimmed),
                                ("date",context.date),("bvid",context.bvid),("title",context.title),("owner",context.owner)]
            for (name,value) in replacements {
                let token = "{{" + name + "}}"
                if !insert.contains(token) { continue }
                guard value.utf16.count <= 1000 else { return nil }
                insert = insert.replacingOccurrences(of:token,with:value)
                guard insert.utf16.count <= 8192 else { return nil }
            }
            if let marker = insert.range(of:"{{cursor}}") {
                offset = marker.lowerBound.utf16Offset(in:insert)
                insert = insert.replacingOccurrences(of:"{{cursor}}",with:"")
            }
        }
        let position = range.lowerBound.utf16Offset(in:raw) + (offset ?? insert.utf16.count)
        return Draft(raw.replacingCharacters(in:range,with:insert),selection:NSRange(location:position,length:0))
    }
    struct Choice:Equatable {
        let label,hint:String
        let draft:Draft
        var imageURL:URL?
    }
    struct Output {
        let message:String
        let choices:[Choice]
        let direct:Draft?
    }
    static func decode(_ payload:[String:Any],invocation:Invocation,imageDomains:Set<String> = []) throws -> Output {
        let invalid = Failure("扩展返回了不支持的草稿操作。")
        let long = Failure("结果超出 1000 字或选区无效，原草稿已保留。")
        func string(_ row:[String:Any],_ key:String) throws -> String? {
            guard let value = row[key],!(value is NSNull) else { return nil }
            guard let text = value as? String else { throw invalid }
            return text
        }
        func candidate(_ row:[String:Any]) throws -> Draft? {
            if let text = try string(row,"replaceText") {
                if invocation.draft.matches(text) { return invocation.draft }
                guard let value = Draft(text) else { throw long }
                return value
            }
            if let insert = try string(row,"insertText") {
                guard insert.utf16.count <= 8192,
                      let value = edit(Key(label:"",insert:insert),draft:invocation.draft,context:invocation.context)
                else { throw long }
                return value
            }
            return nil
        }
        guard Set(payload.keys).isSubset(of:["toast","choices","insertText","replaceText"]),
              let choices = (payload["choices"] ?? []) as? [[String:Any]] else { throw invalid }
        let message = try string(payload,"toast")?.trimmed ?? ""
        let results = try choices.map { item -> Choice in
            let image = try string(item,"imageUrl")?.trimmed ?? ""
            guard Set(item.keys).isSubset(of:["label","hint","insertText","replaceText","imageUrl"]),
                  let label = try string(item,"label"),!label.trimmed.isEmpty else { throw invalid }
            // CommentInputDialog gives an image candidate priority. It is
            // never an implicit replacement of the current draft text.
            if !image.isEmpty {
                guard let url = BpxImagePolicy.url(image,allowed:imageDomains),
                      BpxImagePolicy.request(url,allowed:imageDomains) != nil else { throw invalid }
                return Choice(label:label,hint:try string(item,"hint") ?? "",draft:invocation.draft,imageURL:url)
            }
            guard let draft = try candidate(item) else { throw invalid }
            return Choice(label:label,hint:try string(item,"hint") ?? "",draft:draft)
        }
        let direct:Draft?
        if results.isEmpty { direct = try candidate(payload) }
        else { direct = nil }
        guard direct != nil || !results.isEmpty || !message.isEmpty else { throw invalid }
        return Output(message:message,choices:results,direct:direct)
    }

    // A host download grant is local to one tap, source and draft. A
    // second press on the same URL always requires a new user decision.
    struct ImageAccess {
        struct Context:Equatable {
            let scope:HistoryScope
            let parent:String
            let cid:Int
            let tool,revision:String
            let photos:[UUID]
        }
        struct Ticket:Equatable,Identifiable {
            let id = UUID()
            let url:URL
            let label:String
            let context:Context
        }
        enum Stage { case idle,asking,fetching,preview }
        private(set) var ticket:Ticket?
        private(set) var stage = Stage.idle
        mutating func request(_ url:URL,label:String,context:Context,allowed:Set<String>) -> Bool {
            guard stage == .idle,context.scope.primary > 0,context.cid > 0,!context.parent.isEmpty,
                  context.photos.count < 9,BpxImagePolicy.request(url,allowed:allowed) != nil else { return false }
            ticket = Ticket(url:url,label:label,context:context)
            stage = .asking
            return true
        }
        mutating func allow(_ request:Ticket,current:Context?) -> Bool {
            guard request == ticket,stage == .asking,request.context == current else { return false }
            stage = .fetching
            return true
        }
        mutating func received(_ request:Ticket,current:Context?) -> Bool {
            guard request == ticket,stage == .fetching,request.context == current else { return false }
            stage = .preview
            return true
        }
        mutating func confirm(_ request:Ticket,current:Context?) -> Bool {
            guard request == ticket,stage == .preview,request.context == current else { return false }
            revoke()
            return true
        }
        mutating func revoke() { self = Self() }
    }
}
