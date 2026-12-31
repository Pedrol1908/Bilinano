// GPL-3.0 · RuleEngine, JsonRulePlugin and the BiliPai BPX cookbook
import Foundation

struct PaiRules {
    let scope, id, title, description: String
    private var rules: [Wire]
    private var patterns = [String:NSRegularExpression]()
    static let builtins: [Self] = Pai.samples.keys.sorted().filter { $0.hasSuffix(".json") && !$0.contains("skin") }
        .compactMap { key in Pai.samples[key].flatMap { try? Self($0,bundled:true) } }
    static var custom: [String] { UserDefaults.standard.stringArray(forKey:"customFilters") ?? [] }
    static var available: [Self] { builtins + custom.compactMap { try? Self($0) } }
    static func active(scope: String) -> [Self] {
        let enabled = Set((UserDefaults.standard.string(forKey:"activeRules") ?? "").split(separator:",").map(String.init))
        guard !enabled.isEmpty else { return [] }
        return available.filter { enabled.contains($0.id) && $0.scope == scope }
    }

    init(_ text:String, bundled:Bool = false) throws {
        guard text.utf8.count <= 131072 else { throw Failure("规则文件过大") }
        let doc = try Wire(data:Data(text.utf8))
        id = doc["id"].text
        title = doc["name"].text.trimmed
        description = doc["description"].text
        scope = doc["mounts"].list.contains { $0["slot"].text == "feed.pipe" } ? "feed" : doc["type"].text
        rules = doc["rules"].list
        guard id.range(of:"^[A-Za-z0-9_.-]{1,64}$",options:.regularExpression) != nil,
              !title.isEmpty, ["feed","danmaku"].contains(scope), (1...80).contains(rules.count) else { throw Failure("无效的 BiliPai 规则清单") }
        for rule in rules {
            let action = rule["action"].text
            let valid = scope == "feed" ? ["hide","fold","rewriteTitle","badge"] : ["hide","highlight"]
            guard valid.contains(action) else { throw Failure("未知规则动作 \(action)") }
            try validate(rule["condition"].exists ? rule["condition"] : rule,depth:0,bundled:bundled)
            if action == "rewriteTitle" { try compile(rule["pattern"].text,bundled:bundled) }
        }
    }
    private mutating func compile(_ pattern:String,bundled:Bool) throws {
        // Do not run unbounded third-party expressions over whole segments.
        guard !pattern.isEmpty, pattern.utf8.count <= 256 else { throw Failure("正则表达式长度无效") }
        if !bundled && pattern.contains(where: { "(){}+*|\\".contains($0) }) {
            throw Failure("导入的表达式仅支持简单字符、锚点和字符集，复杂匹配请改用组合条件")
        }
        patterns[pattern] = try NSRegularExpression(pattern:pattern)
    }
    private mutating func validate(_ node:Wire, depth:Int, bundled:Bool) throws {
        guard depth <= 8 else { throw Failure("组合条件嵌套过深") }
        for key in ["and","or"] where node[key].exists {
            guard !node[key].list.isEmpty else { throw Failure("组合条件不能为空") }
            for child in node[key].list { try validate(child,depth:depth+1,bundled:bundled) }
            return
        }
        let op = node["op"].text
        guard !node["field"].text.isEmpty, node["value"].exists,
              ["eq","ne","lt","le","gt","ge","contains","startsWith","endsWith","regex","in"].contains(op)
        else { throw Failure("缺少规则字段或运算符无效") }
        if op == "regex" { try compile(node["value"].text,bundled:bundled) }
    }
    private func match(_ node:Wire, fields:[String:String]) -> Bool {
        if node["and"].exists { return node["and"].list.allSatisfy { match($0,fields:fields) } }
        if node["or"].exists { return node["or"].list.contains { match($0,fields:fields) } }
        guard let field = fields[node["field"].text] else { return false }
        let value = node["value"].text
        switch node["op"].text {
        case "eq": return field == value
        case "ne": return field != value
        case "in": return node["value"].list.contains { $0.text == field }
        case "contains": return field.range(of:value,options:.caseInsensitive) != nil
        case "startsWith": return field.lowercased().hasPrefix(value.lowercased())
        case "endsWith": return field.lowercased().hasSuffix(value.lowercased())
        case "regex": return patterns[value]?.firstMatch(in:field,range:NSRange(field.startIndex...,in:field)) != nil
        default:
            guard let a = Double(field), let b = Double(value) else { return false }
            switch node["op"].text {
            case "lt": return a < b
            case "le": return a <= b
            case "gt": return a > b
            case "ge": return a >= b
            default: return false
            }
        }
    }
    func video(_ item:Media) -> Media? {
        guard item.kind == .video && scope == "feed" else { return item }
        var row = item
        var fields = item.pluginFields ?? [:]
        fields.merge(["title":row.title,"duration":String(row.duration),"durationSec":String(row.duration),
                      "bvid":row.bv,"owner.name":row.name,"owner.mid":String(row.mid),
                      "stat.view":String(row.views),"stat.danmaku":String(row.danmaku)]) { _,new in new }
        for rule in rules {
            let condition = rule["condition"].exists ? rule["condition"] : rule
            guard match(condition,fields:fields) else { continue }
            switch rule["action"].text {
            case "hide","fold": return nil
            case "badge":
                let tag = "[" + rule["text"].text + "]"
                if tag.count > 2 && !row.title.hasPrefix(tag) { row.title = tag + " " + row.title }
            case "rewriteTitle":
                if let pattern = patterns[rule["pattern"].text] {
                    let range = NSRange(row.title.startIndex...,in:row.title)
                    let new = pattern.stringByReplacingMatches(in:row.title,range:range,withTemplate:rule["replacement"].text)
                    row.title = new.trimmed.or(row.title)
                }
            default: break
            }
            fields["title"] = row.title
        }
        return row
    }
    func danmaku(_ fields:[String:String]) -> (hidden:Bool,style:DanmakuFilterStyle?) {
        guard scope == "danmaku" else { return (false,nil) }
        var first:DanmakuFilterStyle?
        for rule in rules {
            guard match(rule["condition"].exists ? rule["condition"] : rule,fields:fields) else { continue }
            if rule["action"].text == "hide" { return (true,nil) }
            if first == nil,rule["action"].text == "highlight",rule["style"].valueMap != nil {
                first = DanmakuFilterStyle(json:rule["style"])
            }
        }
        return (false,first)
    }
    func bullet(_ source:Bullet) -> Bullet? {
        let result = danmaku(["content":source.text,"userId":source.userID,"type":String(source.mode)])
        guard !result.hidden else { return nil }
        var row = source
        result.style?.apply(to:&row)
        return row
    }
    static func skin(dark: Bool,key:String) -> Int? {
        guard let body = Pai.samples["three-material-skin.bpx.json"],let source = try? Wire(data:Data(body.utf8)) else { return nil }
        let token = source["skin"]["tokens"][dark ? "dark" : "light"][key].text
        return token.hasPrefix("#") ? Int(token.dropFirst(),radix:16) : nil
    }
}

extension Array where Element == PaiRules {
    func transform(_ row:Bullet) -> Bullet? {
        var item = row
        for plugin in self { guard let next = plugin.bullet(item) else { return nil }; item = next }
        return item
    }
    func transform(_ row:Media) -> Media? {
        var item = row
        for plugin in self { guard let next = plugin.video(item) else { return nil }; item = next }
        return item
    }
}
