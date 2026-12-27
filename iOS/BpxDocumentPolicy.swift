// GPL-3.0 · BPX detail.companion offline subset
import Foundation

enum BpxDocumentPolicy {
    struct Document:Equatable,Sendable {
        let title:String
        let blocks:[Block]
        var navigation = "replace"
    }
    // A page belongs only to its presenting video, account and installation.
    // Going back restores the displayed result without running another handler.
    struct Pages:Sendable {
        private(set) var visible:Document?
        private(set) var history:[Document] = []
        var canReturn:Bool { !history.isEmpty }
        mutating func show(_ document:Document) {
            switch document.navigation {
            case "push":
                if let current = visible,history.count < 8 { history.append(current) }
            case "pop":
                if back() { return }
            default:break
            }
            visible = document
        }
        @discardableResult mutating func back() -> Bool {
            guard let prior = history.popLast() else { return false }
            visible = prior
            return true
        }
    }
    struct Block:Identifiable,Equatable,Sendable {
        let id:Int
        let type:String
        var title = ""
        var content = ""
        var rows:[Row] = []
        var headers:[String] = []
        var form:BpxSheetFormPolicy?
    }
    struct Row:Identifiable,Equatable,Sendable {
        let id:Int
        var title = ""
        var subtitle = ""
        var badge = ""
        var meta = ""
        var seekSec:Double? = nil
        var back = false
        var callbackAction:String?
        var callbackPayload:String?
        var cells:[String] = []
    }

    private typealias Object = [String:Any]
    private static var invalid:Failure { Failure("伴侣面板返回的文档格式不正确。") }
    private enum Notice:String,CaseIterable {
        case image = "离线面板不加载图片卡片。"
        case ai = "离线面板不调用托管 AI。"
        case action = "已停用外链、复制、混合操作或其他不支持的操作。"
        case markup = "已略过 HTML、链接地址或图片。"
        case unknown = "已略过无法识别的文档块。"
        case clipped = "列表最多显示 60 条，表格最多显示 50 行、6 列。"
    }
    private static func string(_ object:Object,_ name:String) throws -> String {
        guard let value = object[name],!(value is NSNull) else { return "" }
        guard let result = value as? String else { throw invalid }
        return result
    }
    private static func text(_ object:Object,_ name:String) throws -> String {
        try string(object,name).trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func array<T>(_ object:Object,_ name:String) throws -> [T] {
        guard let value = object[name] else { return [] }
        guard let rows = value as? [T] else { throw invalid }
        return rows
    }
    private static func time(_ object:Object,_ name:String) throws -> Double? {
        guard let value = object[name],!(value is NSNull) else { return nil }
        guard let number = value as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,number.doubleValue >= 0,
              number.doubleValue * 1000 < Double(Int64.max) else { throw invalid }
        return number.doubleValue
    }
    private static func checkCallback(_ object:Object) throws {
        let name = try string(object,"callbackAction")
        let payload = try string(object,"callbackPayload")
        guard BpxCallbackPolicy.valid(action:name,payload:payload) else {
            throw Failure("伴侣面板的回调名称或参数过长。")
        }
        let navigation = try string(object,"navigate")
        guard ["","push","pop","replace"].contains(navigation) else { throw invalid }
    }
    private static func hasExtra(_ object:Object,allowing fields:Set<String>) -> Bool {
        object.contains { key,value in
            if fields.contains(key) || value is NSNull { return false }
            if let text = value as? String { return !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
            if let list = value as? [Any] { return !list.isEmpty }
            return true
        }
    }

    // Match formatBpxMarkdown's headings, bullets, emphasis and code as plain
    // text. Do not hand extension text to an HTML, URL or attributed-text loader.
    private static func markdown(_ raw:String,notices:inout Set<Notice>) -> String {
        var text = raw.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        if text.range(of:#"(?i)<(?:[a-z][a-z0-9:-]*(?:\s[^<>\n]*)?/?|/[a-z][a-z0-9:-]*|![^<>\n]*)>"#,
                      options:.regularExpression) != nil {
            notices.insert(.markup)
            return ""
        }
        let labels = text.replacingOccurrences(of:#"!?\[([^\[\]\n]*)\]\([^()\n]*\)"#,with:"$1",options:.regularExpression)
        let plain = labels.replacingOccurrences(of:#"(?i)https?://[^\s<>"'()\]，。；！）】]+"#,with:"（链接已隐藏）",
                                               options:.regularExpression)
        if plain != text { notices.insert(.markup) }
        text = plain.replacingOccurrences(of:#"(?m)^[ \t]*#{1,3} "#,with:"",options:.regularExpression)
        text = text.replacingOccurrences(of:#"(?m)^[ \t]*[-*] "#,with:"• ",options:.regularExpression)
        text = text.replacingOccurrences(of:#"\*\*([^*\n]+)\*\*"#,with:"$1",options:.regularExpression)
        return text.replacingOccurrences(of:#"\x60([^\x60\n]+)\x60"#,with:"$1",options:.regularExpression)
    }
    private static func table(_ object:Object,block:inout Block,notices:inout Set<Notice>) throws {
        let headers:[String] = try array(object,"headers")
        let values:[[String]] = try array(object,"tableRows")
        let rows = values.prefix(50)
        let width = max(headers.count,rows.map(\.count).max() ?? 0)
        if values.count > 50 || width > 6 { notices.insert(.clipped) }
        let columns = min(6,max(1,width))
        func pad(_ cells:[String]) -> [String] {
            (0..<columns).map { $0 < cells.count ? cells[$0] : "" }
        }
        if !headers.isEmpty { block.headers = pad(headers) }
        block.rows = rows.enumerated().map { Row(id:$0.offset,cells:pad($0.element)) }
    }
    private static func entries(_ object:Object,block:inout Block,notices:inout Set<Notice>) throws {
        let key:String
        let fields:Set<String>
        switch block.type {
        case "kv":key = "rows"; fields = ["label","value"]
        case "timestamps":key = "items"; fields = ["timeSec","label","summary"]
        case "list":key = "listItems"; fields = ["id","title","subtitle","badge","meta","seekSec"]
        default:key = "buttons"; fields = ["id","label","seekSec"]
        }
        let items:[Object] = try array(object,key)
        if block.type == "list",items.count > 60 { notices.insert(.clipped) }
        for (index,item) in items.enumerated() {
            try checkCallback(item)
            if block.type == "list",index >= 60 { continue }
            // In particular a callback + seek is NOT a local seek. A new action
            // from a later schema must never redirect the user's playback.
            let action = try string(item,"callbackAction")
            let payload = item["callbackPayload"] as? String
            let callback = (block.type == "list" || block.type == "actions") &&
                !action.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                (item["seekSec"] == nil || item["seekSec"] is NSNull) &&
                !hasExtra(item,allowing:fields.union(["callbackAction","callbackPayload"]))
            let back = (block.type == "list" || block.type == "actions") &&
                (item["navigate"] as? String) == "pop" && (item["seekSec"] == nil || item["seekSec"] is NSNull) &&
                !hasExtra(item,allowing:fields.union(["navigate"]))
            let limited = !callback && !back && hasExtra(item,allowing:fields)
            if limited { notices.insert(.action) }
            var row = Row(id:index)
            row.back = back
            if callback {
                row.callbackAction = action
                row.callbackPayload = payload
            }
            switch block.type {
            case "kv":
                row.title = try text(item,"label")
                row.subtitle = try text(item,"value")
            case "timestamps":
                row.title = try text(item,"label")
                row.subtitle = try text(item,"summary")
                guard let seconds = try time(item,"timeSec") else { throw invalid }
                if !limited { row.seekSec = seconds }
            case "list":
                row.title = try text(item,"title")
                row.subtitle = try text(item,"subtitle")
                row.badge = try text(item,"badge")
                row.meta = try text(item,"meta")
                if !limited { row.seekSec = try time(item,"seekSec") }
            default:
                row.title = try text(item,"label")
                if !callback && !back {
                    guard !limited,let target = try time(item,"seekSec") else { notices.insert(.action); continue }
                    row.seekSec = target
                }
            }
            if !row.title.isEmpty || !row.subtitle.isEmpty || row.seekSec != nil { block.rows.append(row) }
        }
    }
    static func decode(_ payload:[String:Any]) throws -> Document {
        // Same output budget as the isolated iOS worker, including ignored fields.
        guard JSONSerialization.isValidJSONObject(payload) else { throw invalid }
        let bytes = try JSONSerialization.data(withJSONObject:payload,options:[.withoutEscapingSlashes])
        guard bytes.count <= 1_048_576 else { throw Failure("伴侣面板的文档超过 1 MiB。") }
        let title = try text(payload,"title")
        let navigation = try string(payload,"navigation")
        guard ["","replace","push","pop"].contains(navigation) else { throw invalid }
        guard let blocks = payload["blocks"] as? [Object] else { throw invalid }
        var notices = Set<Notice>()
        if hasExtra(payload,allowing:["title","blocks","navigation","pageId"]) { notices.insert(.unknown) }
        var output:[Block] = []
        for (index,object) in blocks.enumerated() {
            let kind = try string(object,"type")
            guard !kind.isEmpty else { throw invalid }
            try checkCallback(object)
            var block = Block(id:index,type:kind,title:try text(object,"title"))
            switch kind {
            case "markdown":
                block.content = try markdown(text(object,"content"),notices:&notices)
            case "callout":
                block.content = try text(object,"content")
            case "kv","timestamps","list","actions":
                try entries(object,block:&block,notices:&notices)
            case "table":
                try table(object,block:&block,notices:&notices)
            case "form":
                let form = try BpxSheetFormPolicy(object)
                // Submit user input only. Reject mixed directives and any
                // extension-provided replacement for the generated payload.
                guard !hasExtra(object,allowing:["type","title","formFields","submitLabel","callbackAction"]) else {
                    notices.insert(.action)
                    continue
                }
                block.form = form
                output.append(block)
                continue
            case "imageCard":
                let cards:[Object] = try array(object,"cards")
                for card in cards { try checkCallback(card) }
                notices.insert(.image)
                continue
            case "managedAi":notices.insert(.ai); continue
            default:notices.insert(.unknown); continue
            }
            if hasExtra(object,allowing:["type","title","content","headers","tableRows","rows","items","listItems","buttons"]) {
                notices.insert(.action)
                for index in block.rows.indices {
                    block.rows[index].back = false
                    block.rows[index].seekSec = nil
                    block.rows[index].callbackAction = nil
                    block.rows[index].callbackPayload = nil
                }
            }
            if !block.title.isEmpty || !block.content.isEmpty || !block.rows.isEmpty || !block.headers.isEmpty {
                output.append(block)
            }
        }
        let info = Notice.allCases.filter { notices.contains($0) }.map(\.rawValue)
        if !info.isEmpty || output.isEmpty {
            let content = info.isEmpty ? "扩展没有返回可显示的内容。" : info.joined(separator:"\n")
            output.append(Block(id:blocks.count,type:"notice",content:content))
        }
        return Document(title:title,blocks:output,navigation:navigation.isEmpty ? "replace" : navigation)
    }
}
