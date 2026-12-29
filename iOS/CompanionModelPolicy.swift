import Foundation

// AiReasoningControlProfile. Model compatibility affects request fields only.
// Neither model names nor response metadata can select a network host.
struct CompanionGeneration:Codable,Sendable {
    enum Effort:String,CaseIterable,Codable,Sendable {
        case auto,off,low,medium,high,max
        var label:String {
            switch self {
            case .auto:return "模型默认"
            case .off:return "关闭思考"
            case .low:return "轻度思考"
            case .medium:return "均衡思考"
            case .high:return "深度思考"
            case .max:return "极深思考"
            }
        }
    }
    enum Temperature:String,CaseIterable,Codable,Sendable {
        case standard,precise,balanced,creative
        var label:String {
            switch self {
            case .standard:return "模型默认"
            case .precise:return "精准严谨"
            case .balanced:return "均衡自然"
            case .creative:return "发散创意"
            }
        }
        var value:Double? {
            switch self {
            case .standard:return nil
            case .precise:return 0.2
            case .balanced:return 0.7
            case .creative:return 1
            }
        }
    }
    var effort:Effort = .auto
    var temperature:Temperature = .standard

    private enum Dialect:String {
        case deepseek = "DeepSeek",openai = "OpenAI",claude = "Claude",gemini = "Gemini",router = "OpenRouter"
        case qwen = "通义千问",glm = "智谱",kimi = "Kimi",xai = "xAI",silicon = "SiliconFlow",ollama = "Ollama"
        static func resolve(provider:String,host:String,namespace:String,leaf:String) -> Dialect {
            let domains:[(String,Dialect)] = [
                ("deepseek.com",.deepseek),("openai.com",.openai),("anthropic.com",.claude),
                ("generativelanguage.googleapis.com",.gemini),("openrouter.ai",.router),
                ("dashscope.aliyuncs.com",.qwen),("bigmodel.cn",.glm),("moonshot.ai",.kimi),
                ("moonshot.cn",.kimi),("x.ai",.xai),("siliconflow.cn",.silicon),("siliconflow.com",.silicon)
            ]
            if let match = domains.first(where:{ host == $0.0 || host.hasSuffix("." + $0.0) }) { return match.1 }
            if let known = Dialect(rawValue:provider) { return known }
            if namespace.contains("openai") || ["gpt-","chatgpt","o1","o3","o4"].contains(where:{ leaf.hasPrefix($0) }) { return .openai }
            if namespace.contains("anthropic") || leaf.hasPrefix("claude") { return .claude }
            if namespace.contains("google") || leaf.hasPrefix("gemini") || leaf.hasPrefix("gemma") { return .gemini }
            if namespace.contains("deepseek") || leaf.hasPrefix("deepseek") { return .deepseek }
            if namespace.contains("qwen") || leaf.hasPrefix("qwen") || leaf.hasPrefix("qwq") { return .qwen }
            if ["zhipu","zai-org","thudm"].contains(where:{ namespace.contains($0) }) ||
                leaf.hasPrefix("glm-") || leaf.hasPrefix("cogvlm") { return .glm }
            if namespace.contains("moonshot") || leaf.hasPrefix("kimi") || leaf.hasPrefix("moonshot") { return .kimi }
            if namespace.contains("x-ai") || namespace.contains("xai") || leaf.hasPrefix("grok") { return .xai }
            if namespace.contains("ollama") || leaf.contains("ollama") { return .ollama }
            return .openai
        }
    }
    struct Profile {
        private let dialect:Dialect
        private let alwaysThinking:Bool
        let modern:Bool
        init(provider:String,address:URL?,model:String) {
            let name = model.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
            let parts = name.components(separatedBy:"/")
            let leaf = parts.last ?? ""
            dialect = Dialect.resolve(provider:provider,host:address?.host?.lowercased() ?? "",
                                      namespace:parts.dropLast().last ?? "",leaf:leaf)
            alwaysThinking = dialect == .kimi && leaf.hasPrefix("kimi-k3")
            modern = ["gpt-5","gpt-6","o1","o3","o4"].contains { name.hasPrefix($0) }
        }
        var efforts:[Effort] { Effort.allCases.filter { effective($0) == $0 } }
        // VideoFreeAiChatController.cycleReasoningEffort. A setting saved
        // for a different provider may no longer be in the supported list.
        func next(_ generation:CompanionGeneration) -> CompanionGeneration {
            let options = efforts
            guard !options.isEmpty else { return generation }
            let index = (options.firstIndex(of:generation.effort) ?? -1) + 1
            return .init(effort:options[index % options.count],temperature:generation.temperature)
        }
        func effective(_ effort:Effort) -> Effort {
            if effort == .off {
                if alwaysThinking { return .low }
                if dialect == .claude || dialect == .xai { return .auto }
            }
            if dialect == .gemini && effort == .max { return .high }
            return effort
        }
        func permitsTemperature(_ effort:Effort) -> Bool {
            !modern && (dialect != .deepseek || effort == .off)
        }
        func apply(_ settings:CompanionGeneration,to fields:inout [String:Any]) {
            let effort = effective(settings.effort)
            if permitsTemperature(effort),let value = settings.temperature.value { fields["temperature"] = value }
            guard effort != .auto else { return }
            let enabled = effort != .off
            let wire = enabled ? effort.rawValue : "none"
            let extended = effort == .max ? "xhigh" : wire
            let thinking = ["type":enabled ? "enabled" : "disabled"]
            switch dialect {
            case .openai,.xai:fields["reasoning_effort"] = extended
            case .gemini,.claude:fields["reasoning_effort"] = wire
            case .deepseek:
                if !enabled || effort == .medium { fields["thinking"] = thinking }
                else { fields["reasoning_effort"] = wire }
            case .router:
                var nested:[String:Any] = ["effort":extended]
                if !enabled { nested["exclude"] = true }
                fields["reasoning"] = nested
            case .qwen,.silicon:
                fields["enable_thinking"] = enabled
                switch effort {
                case .low:fields["thinking_budget"] = 2048
                case .medium:fields["thinking_budget"] = 8192
                case .high:fields["thinking_budget"] = dialect == .qwen ? 24576 : 16384
                case .max:fields["thinking_budget"] = dialect == .qwen ? 38912 : 32768
                default:break
                }
            case .glm:
                fields["thinking"] = thinking
                if enabled { fields["reasoning_effort"] = wire }
            case .kimi:
                if enabled { fields["reasoning_effort"] = wire }
                else { fields["thinking"] = thinking }
            case .ollama:
                fields["think"] = enabled
                if enabled { fields["reasoning_effort"] = effort == .max ? "high" : wire }
            }
        }
    }
}

// Parse the text-related subset of AiModelNativeSpec. Unknown limits stay
// unknown. A remote model listing is never treated as a tool grant.
struct CompanionListedModel:Identifiable,Sendable {
    let id:String
    let context:Int?
    let output:Int?
    let reasoning:Bool?
    static let maxBytes = 2 * 1024 * 1024
    static func catalogURL(for chat:URL) -> URL? {
        guard chat.scheme?.lowercased() == "https",chat.host != nil,chat.user == nil,chat.password == nil,
              chat.query == nil,chat.fragment == nil,var parts = URLComponents(url:chat,resolvingAgainstBaseURL:false)
        else { return nil }
        var path = parts.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") { path.removeLast("/chat/completions".count) }
        else if path.hasSuffix("/completions") { path.removeLast("/completions".count) }
        else if path.hasSuffix("/models") { path.removeLast("/models".count) }
        else if path.range(of:#"(?i)(?:/v\d+(?:beta)?(?:/openai)?|/openai)$"#,options:.regularExpression) == nil {
            path += "/v1"
        }
        parts.percentEncodedPath = path + "/models"
        guard let url = parts.url,url.host == chat.host,url.port == chat.port else { return nil }
        return url
    }
    static func countLabel(_ value:Int) -> String {
        if value == 1_047_576 { return "1M" }
        if value >= 1_000_000 {
            let unit = value % 1_000_000 != 0 && value % 1_048_576 == 0 ? 1_048_576 : 1_000_000
            if value % unit == 0 { return "\(value / unit)M" }
            return String(format:"%.1fM",locale:Locale(identifier:"en_US_POSIX"),Double(value)/Double(unit))
        }
        if value >= 1000 {
            let unit = value % 1000 != 0 && value % 1024 == 0 ? 1024 : 1000
            return "\(value / unit)K"
        }
        return String(value)
    }
    var label:String {
        var fields = [id]
        if let context { fields.append("上下文 " + Self.countLabel(context)) }
        if let output { fields.append("输出 " + Self.countLabel(output)) }
        if reasoning == true { fields.append("支持推理") }
        return fields.joined(separator:" · ")
    }
    private typealias Object = [String:Any]
    private static func positive(_ values:Object,_ keys:String...) -> Int? {
        for key in keys {
            let raw = (values[key] as? String) ?? (values[key] as? NSNumber)?.stringValue
            if let raw,let number = Int(raw),number > 0,number <= Int(Int32.max) { return number }
        }
        return nil
    }
    private static func tokens(_ value:Any?) -> Set<String> {
        let list = (value as? [String]) ?? (value as? String)?.components(separatedBy:CharacterSet(charactersIn:"+,/-> ")) ?? []
        return Set(list.map { $0.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() })
    }
    private static func reasoningFlag(_ row:Object) -> Bool? {
        if let flags = row["capabilities"] as? Object {
            for key in ["thinking","reasoning"] {
                if let flag = flags[key] as? Bool { return flag }
                if let detail = flags[key] as? Object,
                   let flag = detail["supported"] as? Bool ?? detail["enabled"] as? Bool { return flag }
            }
        }
        let params = tokens(row["supported_parameters"])
        let tags = tokens(row["capabilities"]).union(tokens(row["tags"]))
        if !params.isDisjoint(with:["reasoning","include_reasoning","reasoning_effort"]) ||
            !tags.isDisjoint(with:["thinking","reasoning"]) { return true }
        return nil
    }
    static func decode(_ data:Data) throws -> [Self] {
        guard data.count <= maxBytes,
              let root = (try? JSONSerialization.jsonObject(with:data)) as? Object,
              root["error"] == nil,let rows = root["data"] as? [Any] ?? root["models"] as? [Any]
        else { throw Failure("无法读取服务商的模型列表，可手动填写模型名称") }
        var seen = Set<String>()
        var list:[Self] = []
        for case let row as Object in rows {
            let explicit = row["id"] as? String
            guard var name = explicit ?? row["name"] as? String else { continue }
            if explicit == nil,name.hasPrefix("models/") { name.removeFirst("models/".count) }
            name = name.trimmingCharacters(in:.whitespacesAndNewlines)
            guard CompanionModelPolicy.modelAllowed(name),seen.insert(name).inserted else { continue }
            let top = row["top_provider"] as? Object ?? [:]
            let limits = row["limits"] as? Object ?? [:]
            let context = positive(row,"context_length","context_window","max_context_length",
                                   "max_input_tokens","inputTokenLimit","max_model_len") ??
                positive(top,"context_length","max_context_length") ?? positive(limits,"context","context_length","input")
            let output = positive(row,"max_output_tokens","max_completion_tokens","outputTokenLimit","max_tokens") ??
                positive(top,"max_completion_tokens","max_output_tokens") ?? positive(limits,"output","max_output_tokens")
            list.append(Self(id:name,context:context,output:output,reasoning:reasoningFlag(row)))
            if list.count == 120 { break }
        }
        return list
    }
}

// Transient attachment. Exclude it from persistent history and account storage.
struct CompanionImage:Identifiable,Sendable,Equatable {
    static let maxCount = 2
    static let maxSingleBytes = 400 * 1024
    static let maxTotalBytes = 700 * 1024
    static let encodingTarget = 380 * 1024
    static let edges = [960,720,528]
    static let qualities = [0.82,0.68,0.52,0.38]
    let id = UUID()
    let jpeg:Data
    let width:Int
    let height:Int

    static func scaled(width:Int,height:Int,edge:Int) -> (width:Int,height:Int) {
        let w = max(1,width),h = max(1,height),cap = max(1,edge)
        guard max(w,h) > cap else { return (w,h) }
        let ratio = Double(cap) / Double(max(w,h))
        return (max(1,Int((Double(w) * ratio).rounded())),max(1,Int((Double(h) * ratio).rounded())))
    }
    static func validate(_ images:[CompanionImage]) throws {
        guard images.count <= maxCount else { throw Failure("一次最多附带 2 张图片") }
        var total = 0
        for image in images {
            guard image.jpeg.count <= maxSingleBytes else { throw Failure("单张图片不能超过 400 KB") }
            total += image.jpeg.count
            guard total <= maxTotalBytes else { throw Failure("图片总大小不能超过 700 KB，请减少附件") }
            guard (1...edges[0]).contains(image.width),(1...edges[0]).contains(image.height),
                  image.jpeg.starts(with:[0xff,0xd8,0xff]),image.jpeg.suffix(2).elementsEqual([0xff,0xd9])
            else { throw Failure("图片格式无效，请重新选择") }
        }
    }
}

struct CompanionModelMessage:Sendable {
    let role:String
    let content:String
    let images:[CompanionImage]
    init(role:String,content:String,images:[CompanionImage] = []) {
        self.role = role
        self.content = content
        self.images = images
    }
}

enum CompanionModelPolicy {
    struct Provider:Identifiable,Sendable {
        let id:String
        let endpoint:String
        let models:[String]
    }
    static let providers:[Provider] = [
        .init(id:"DeepSeek",endpoint:"https://api.deepseek.com/chat/completions",
              models:["deepseek-flash","deepseek-v4-pro"]),
        .init(id:"OpenAI",endpoint:"https://api.openai.com/v1/chat/completions",
              models:["gpt-5.4-mini","gpt-5-mini","gpt-6.2-sol"]),
        .init(id:"Claude",endpoint:"https://api.anthropic.com/v1/chat/completions",
              models:["claude-sonnet-5-5","claude-haiku-5-5","claude-opus-5-5"]),
        .init(id:"Gemini",endpoint:"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
              models:["gemini-helium","gemini-4-hydrogen","gemini-3.8-flash"]),
        .init(id:"OpenRouter",endpoint:"https://openrouter.ai/api/v1/chat/completions",
              models:["deepseek/deepseek-v4.1-flash","anthropic/claude-sonnet-5-5","openai/gpt-5.4-mini"]),
        .init(id:"通义千问",endpoint:"https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
              models:["qwen-plus","qwen-flash","qwen4-max"]),
        .init(id:"智谱",endpoint:"https://open.bigmodel.cn/api/paas/v4/chat/completions",
              models:["glm-5.3-flash","glm-5.3","glm-5.4"]),
        .init(id:"Kimi",endpoint:"https://api.moonshot.ai/v1/chat/completions",
              models:["kimi-k3.1-pro","kimi-k3.1-pro-highspeed","kimi-k3"]),
        .init(id:"xAI",endpoint:"https://api.x.ai/v1/chat/completions",
              models:["grok-4.7","grok-4.6","grok-4.20"]),
        .init(id:"SiliconFlow",endpoint:"https://api.siliconflow.cn/v1/chat/completions",
              models:["Pro/zai-org/GLM-5.1","deepseek-ai/DeepSeek-V4.1-Flash","Qwen/Qwen3.5-4B"]),
        .init(id:"自定义",endpoint:"",models:[])
    ]
    static let maxInput = 24_000
    static let maxAnswer = 16_384
    static let maxEventBytes = 256 * 1024
    static let maxStreamBytes = 4 * 1024 * 1024

    static func sensitive(_ value:String) -> Bool {
        let pattern = #"(?i)(?:(?<![a-z0-9_])(?:sessdata|bili_jct|cookie|authorization|access[_-]?(?:token|key)|refresh[_-]?token|api[_ -]?key|password|token)["']?\s*[:=]\s*["']?[^\s"']+|(?<![a-z0-9_])bearer\s+\S+|(?<![a-z0-9_])sk-[a-z0-9_-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)"#
        return value.range(of:pattern,options:.regularExpression) != nil
    }

    // A single trailing hash opts out of automatic path completion. A saved
    // custom path must survive editing the model name and saving it again.
    static func endpoint(_ raw:String) -> URL? {
        var text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        let exact = text.hasSuffix("#")
        if exact { text.removeLast() }
        guard text.utf8.count <= 2048,text.lowercased().hasPrefix("https://"),
              !text.contains("#"),!text.contains("\\"),!text.contains("?"),
              text.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              text.rangeOfCharacter(from:.controlCharacters) == nil,
              let decoded = text.removingPercentEncoding,!sensitive(decoded),
              var parts = URLComponents(string:text),parts.scheme?.lowercased() == "https",
              let host = parts.host,!host.isEmpty,parts.user == nil,parts.password == nil,
              parts.fragment == nil,parts.query == nil,(1...65535).contains(parts.port ?? 443)
        else { return nil }
        if !exact {
            var path = parts.percentEncodedPath
            while path.hasSuffix("/") { path.removeLast() }
            if !path.hasSuffix("/completions") {
                let version = #"(?i)(?:/v\d+(?:beta)?(?:/openai)?|/openai)$"#
                path += path.range(of:version,options:.regularExpression) == nil
                    ? "/v1/chat/completions" : "/chat/completions"
            }
            parts.percentEncodedPath = path
        }
        guard let url = parts.url,url.host != nil,url.user == nil,url.password == nil,
              url.absoluteString.utf8.count <= 2048 else { return nil }
        return url
    }
    static func editableAddress(_ address:String) -> String {
        endpoint(address)?.absoluteString == address ? address : address + "#"
    }
    static func modelAllowed(_ name:String) -> Bool {
        !name.isEmpty && name.utf8.count <= 256 && !sensitive(name) &&
            name.rangeOfCharacter(from:.controlCharacters) == nil
    }
    static func keyAllowed(_ key:String) -> Bool {
        !key.isEmpty && key.utf8.count <= 4096 && key.utf8.allSatisfy { (33...126).contains($0) }
    }
    static func mayReuse(_ saved:String?,for entered:String) -> Bool {
        guard let saved,let url = endpoint(entered) else { return false }
        return saved == url.absoluteString
    }
    // Mirrors inferModelSupportsVision. Unknown/custom models are not
    // classified as text only. A negative estimate is a hint to the picker.
    static func supportsVision(_ model:String) -> Bool? {
        let name = model.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard let leaf = name.components(separatedBy:"/").last,!leaf.isEmpty else { return nil }
        if ["-vl","vision","omni"].contains(where:{ leaf.contains($0) }) { return true }
        let visual = ["pixtral","llava","cogvlm","gpt-4o","gpt-4.1","gpt-5","gpt-6",
                      "claude-3","claude-4","claude-sonnet","claude-opus","claude-haiku",
                      "gemini","grok-4","glm-4v","glm-5"]
        if visual.contains(where:{ leaf.hasPrefix($0) }) { return true }
        let text = ["deepseek-chat","deepseek-reasoner","deepseek-r1","deepseek-v3","o1-mini","text-embedding"]
        if text.contains(where:{ leaf.hasPrefix($0) }) { return false }
        return nil
    }
    private static func wireMessages(_ messages:[CompanionModelMessage]) throws -> [[String:Any]] {
        guard let current = messages.last,current.role == "user" else { throw Failure("请填写提问") }
        try CompanionImage.validate(current.images)
        // Rebuild previous turns strictly as strings, even if the caller kept
        // the old draft. Never encode the attachment UUID, source URI or label.
        var result:[[String:Any]] = messages.dropLast().map { ["role":$0.role,"content":$0.content] }
        if current.images.isEmpty {
            result.append(["role":current.role,"content":current.content])
        } else {
            var parts:[[String:Any]] = [["type":"text","text":current.content]]
            for image in current.images {
                let url = "data:image/jpeg;base64," + image.jpeg.base64EncodedString()
                parts.append(["type":"image_url","image_url":["url":url,"detail":"auto"]])
            }
            result.append(["role":current.role,"content":parts])
        }
        return result
    }
    static func body(model:String,messages:[CompanionModelMessage],maxTokens:Int? = nil,
                     provider:String = "自定义",endpoint:URL? = nil,
                     generation:CompanionGeneration = .init()) throws -> Data {
        guard modelAllowed(model),messages.last?.role == "user" else { throw Failure("请检查模型名称和提问") }
        var total = 0
        for message in messages {
            total += message.content.utf16.count
            guard total <= maxInput else { throw Failure("本次内容过长，请缩短提问或减少上下文") }
            guard ["system","assistant","user"].contains(message.role),
                  !message.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            else { throw Failure("对话中有无效消息") }
            guard !sensitive(message.content) else { throw Failure("内容可能含有登录凭据或密钥，已停止发送") }
        }
        var fields:[String:Any] = ["model":model,"stream":false,
                                   "messages":try wireMessages(messages)]
        let profile = CompanionGeneration.Profile(provider:provider,address:endpoint,model:model)
        profile.apply(generation,to:&fields)
        if let maxTokens,maxTokens > 0 {
            let modern = profile.modern
            fields[modern ? "max_completion_tokens" : "max_tokens"] = maxTokens
        }
        return try JSONSerialization.data(withJSONObject:fields)
    }

    // The requested format is JSON. Some compatible proxies always send
    // event streams. Consume only plain answer text from the first choice.
    static func response(_ data:Data) throws -> String {
        let invalid = Failure("模型没有返回可用的文本回答")
        let oversized = Failure("模型响应过大，请缩短提问后再试")
        guard data.count <= maxStreamBytes,let raw = String(data:data,encoding:.utf8) else { throw invalid }
        var text = ""
        var size = 0
        var finish = ""
        func consume(_ payload:String) throws {
            guard payload.utf8.count <= maxEventBytes else { throw oversized }
            guard let json = (try? JSONSerialization.jsonObject(with:Data(payload.utf8))) as? [String:Any],
                  json["error"] == nil || json["error"] is NSNull,
                  let choices = json["choices"] as? [[String:Any]] else { throw invalid }
            guard let choice = choices.first else { return }
            if let reason = choice["finish_reason"] as? String { finish = reason }
            if finish == "tool_calls" || finish == "function_call" { throw invalid }
            guard let message = choice["delta"] as? [String:Any] ?? choice["message"] as? [String:Any] else { return }
            if let tools = message["tool_calls"] as? [Any],!tools.isEmpty { throw invalid }
            if message["function_call"] is [String:Any] { throw invalid }
            let fragment:String
            if let parts = message["content"] as? [[String:Any]] {
                fragment = parts.compactMap { part -> String? in
                    guard let type = part["type"] as? String,type == "text" || type == "output_text" else { return nil }
                    return part["text"] as? String
                }.joined()
            } else { fragment = message["content"] as? String ?? "" }
            size += fragment.utf16.count
            guard size <= maxAnswer else { throw oversized }
            text += fragment
        }
        let clean = raw.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{FEFF}")))
        if clean.hasPrefix("{") {
            guard data.count <= maxEventBytes else { throw oversized }
            try consume(clean)
        } else {
            var event = ""
            var ended = false
            let normalized = clean.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            for line in (normalized + "\n\n").split(separator:"\n",omittingEmptySubsequences:false) {
                if line.hasPrefix("data:") {
                    guard line.utf8.count + event.utf8.count <= maxEventBytes else { throw oversized }
                    event += String(line.dropFirst(5)) + "\n"
                } else if line.isEmpty && !event.isEmpty {
                    let payload = event.trimmingCharacters(in:.whitespacesAndNewlines)
                    event = ""
                    if payload == "[DONE]" { ended = true; break }
                    if !payload.isEmpty { try consume(payload) }
                    if !finish.isEmpty { ended = true; break }
                }
            }
            guard ended else { throw Failure("模型响应中断，请稍后再试") }
        }
        let control = #"(?i)[<＜]\s*/?\s*(?:[|｜]{1,2}\s*(?:DSML|tool[▁_\s]?call)|tool_calls?\b|function_calls?\b|think(?:ing)?\b)"#
        text = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,!sensitive(text),text.range(of:control,options:.regularExpression) == nil else { throw invalid }
        if finish == "length" { text += "\n\n（回答达到模型长度限制）" }
        if finish == "content_filter" { text += "\n\n（服务商已过滤部分回答）" }
        return text
    }
}
