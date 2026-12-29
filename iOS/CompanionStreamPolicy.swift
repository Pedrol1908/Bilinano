import Foundation

// AiModelProtocol.readAiTextResponse. The decoder owns only the current line,
// current event and answer. Ignore reasoning, usage and secondary candidates.
struct CompanionStreamPolicy {
    private typealias Policy = CompanionModelPolicy
    private typealias Object = [String:Any]
    private static var invalid:Failure { Failure("模型没有返回可用的文本回答") }
    private static var oversized:Failure { Failure("模型响应过大，请缩短提问后再试") }
    private static let control = #"(?i)[<＜]\s*/?\s*(?:[|｜]{1,2}\s*(?:DSML|tool[▁_\s]?call)|tool_calls?\b|function_calls?\b|think(?:ing)?\b)"#
    private var line = Data()
    private var event = Data()
    private var formatKnown = false
    private var json = false
    private var afterCR = false
    private var answer = ""
    private var size = 0
    private var reason = ""
    private var lastUpdate:TimeInterval?
    private(set) var count = 0
    private(set) var ended = false
    private(set) var published = ""
    // A host-owned task may have a tighter budget than free conversation.
    var answerBudget:Int? = nil
    private var clipped = false

    static func streamingBody(_ validated:Data) throws -> Data {
        // Retain generation settings and any inline image parts already checked by body().
        guard var body = try JSONSerialization.jsonObject(with:validated) as? Object else {
            throw Failure("无法生成伴读请求")
        }
        body["stream"] = true
        return try JSONSerialization.data(withJSONObject:body)
    }

    // Signal text changes only at event boundaries. A terminal event also ends
    // consumption when a proxy keeps the connection open after finish_reason.
    mutating func feed(_ byte:UInt8) throws -> Bool {
        guard !ended else { return false }
        count += 1
        guard count <= Policy.maxStreamBytes else { throw Self.oversized }
        if json {
            guard count <= Policy.maxEventBytes else { throw Self.oversized }
            event.append(byte)
            return false
        }
        let skip = afterCR && byte == 10
        afterCR = byte == 13
        if skip { return false }
        if byte == 10 || afterCR { return try flushLine() }
        guard line.count < Policy.maxEventBytes else { throw Self.oversized }
        line.append(byte)
        return false
    }

    private mutating func flushLine() throws -> Bool {
        defer { line.removeAll(keepingCapacity:true) }
        guard var field = String(data:line,encoding:.utf8) else { throw Self.invalid }
        if field.first == "\u{FEFF}" { field.removeFirst() }
        if !formatKnown {
            let first = field.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !first.isEmpty else { return false }
            formatKnown = true
            if first.hasPrefix("{") {
                guard count <= Policy.maxEventBytes else { throw Self.oversized }
                json = true
                event = Data(field.utf8)
                event.append(10)
                return false
            }
        }
        if field.isEmpty { return try dispatch() }
        guard field.hasPrefix("data:") else { return false }
        var value = field.dropFirst(5)
        if value.first == " " { value = value.dropFirst() }
        if !event.isEmpty { event.append(10) }
        guard event.count + value.utf8.count <= Policy.maxEventBytes else { throw Self.oversized }
        event.append(contentsOf:value.utf8)
        return false
    }

    private mutating func dispatch() throws -> Bool {
        guard !event.isEmpty else { return false }
        defer { event.removeAll(keepingCapacity:true) }
        guard let raw = String(data:event,encoding:.utf8) else { throw Self.invalid }
        let payload = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if payload.isEmpty { return false }
        if !json,payload == "[DONE]" { ended = true; return false }
        guard let root = (try? JSONSerialization.jsonObject(with:Data(payload.utf8))) as? Object,
              root["error"] == nil || root["error"] is NSNull else { throw Self.invalid }
        if root["choices"] == nil,root["usage"] is Object { return false }
        guard let choices = root["choices"] as? [Object] else { throw Self.invalid }
        guard let choice = choices.first else { return false }
        reason = choice["finish_reason"] as? String ?? ""
        guard !["tool_calls","function_call","error"].contains(reason) else { throw Self.invalid }
        let delta = try Self.content(choice["delta"])
        let message = try Self.content(choice["message"])
        let text = delta.isEmpty ? message : delta
        size += text.utf16.count
        if let limit = answerBudget,limit > 0,limit < Policy.maxAnswer,size > limit {
            // Check the entire last event before clipping, including any
            // credential or control marker crossing the display boundary.
            answer += text
            clipped = true
            ended = true
            return true
        }
        guard size <= Policy.maxAnswer else { throw Self.oversized }
        answer += text
        ended = json || !reason.isEmpty
        return !text.isEmpty
    }

    private static func content(_ value:Any?) throws -> String {
        guard let message = value as? Object else { return "" }
        if let calls = message["tool_calls"],!(calls is NSNull),(calls as? [Any])?.isEmpty != true {
            throw invalid
        }
        if let call = message["function_call"],!(call is NSNull) { throw invalid }
        if let text = message["content"] as? String { return text }
        let parts = message["content"] as? [Object] ?? []
        return parts.compactMap { part -> String? in
            guard let type = part["type"] as? String,type == "text" || type == "output_text" else { return nil }
            return part["text"] as? String
        }.joined()
    }

    private func safeText(key:String) throws -> String {
        let text = answer.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.contains(key),!Policy.sensitive(text),
              text.range(of:Self.control,options:.regularExpression) == nil else { throw Self.invalid }
        return text
    }

    mutating func preview(key:String,at now:TimeInterval) throws -> String? {
        if let lastUpdate,now - lastUpdate < 0.024 { return nil }
        lastUpdate = now
        let text = try safeText(key:key)
        guard !text.isEmpty,text != published else { return nil }
        // Withhold a partial tag or the prefix of the active credential. The next
        // token can disambiguate it without first exposing it in a transient view.
        if let marker = text.last(where:{ "<>＜＞".contains($0) }),marker == "<" || marker == "＜" { return nil }
        if key.utf8.count > 1 {
            let tail = text.utf8.suffix(key.utf8.count - 1)
            if tail.indices.contains(where:{ key.utf8.starts(with:tail[$0...]) }) { return nil }
        }
        published = text
        return text
    }

    mutating func finish(key:String) throws -> String {
        if !ended,!line.isEmpty { _ = try flushLine() }
        if !ended { _ = try dispatch() }
        guard ended else { throw Failure("模型响应中断，请稍后再试") }
        var text = try safeText(key:key)
        guard !text.isEmpty else { throw Self.invalid }
        if clipped,let answerBudget {
            var left = answerBudget
            var bounded = ""
            for ch in text {
                left -= String(ch).utf16.count
                if left < 0 { break }
                bounded.append(ch)
            }
            guard !bounded.isEmpty else { throw Self.invalid }
            return bounded + "\n\n（输出已达上限，以上为截断结果）"
        }
        if reason == "length" { text += "\n\n（回答达到模型长度限制）" }
        if reason == "content_filter" { text += "\n\n（服务商已过滤部分回答）" }
        return text
    }
}
