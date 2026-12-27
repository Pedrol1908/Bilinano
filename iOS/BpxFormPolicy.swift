// GPL-3.0 · BpxSettingsPolicy, BpxSettingField and BpxSettingsRenderer
import Foundation

struct BpxForm:Sendable {
    struct Choice:Sendable {
        let value,label:String
    }
    struct Field:Sendable {
        let key,type,title,detail,hint,unit,initial:String
        let required,multiline:Bool
        let low,high,step:Double
        let options:[Choice]
        let condition:(key:String,expected:String)?
        var editable:Bool { type != "header" && type != "divider" }
        func visible(_ values:[String:String]) -> Bool {
            guard let condition else { return true }
            return (values[condition.key] ?? "").trimmed.lowercased() == condition.expected.trimmed.lowercased()
        }
        init(_ field:[String:Any]) throws {
            let invalid = Failure("设置声明无效，或使用了本机播放器不支持的字段。")
            guard let type = field["type"] as? String,let key = field["key"] as? String,
                  !key.trimmed.isEmpty,!["__proto__","constructor","prototype"].contains(key) else { throw invalid }
            self.key = key
            self.type = type
            title = ((field["title"] as? String)?.trimmed ?? "").or(key)
            detail = field["description"] as? String ?? ""
            hint = field["placeholder"] as? String ?? ""
            unit = field["unit"] as? String ?? ""
            required = field["required"] as? Bool == true
            multiline = field["multiline"] as? Bool == true || type == "stringList"
            if let raw = field["visibleWhen"] {
                guard let match = raw as? [String:Any],let dependency = match["key"] as? String,
                      let expected = match["equals"] as? String else { throw invalid }
                condition = (dependency,expected)
            } else { condition = nil }
            func number(_ raw:Any?) throws -> Double {
                guard let n = raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite
                else { throw invalid }
                return n.doubleValue
            }
            let minValue = try number(field["min"] ?? 0)
            let maxValue = try number(field["max"] ?? 100)
            low = minValue
            high = maxValue
            let interval = try number(field["step"] ?? 1)
            step = interval > 0 ? interval : 1
            let value = field["default"]
            var choices = [Choice]()
            switch type {
            case "divider","header":initial = ""
            case "switch":
                guard let n = (value ?? false) as? NSNumber,CFGetTypeID(n) == CFBooleanGetTypeID() else { throw invalid }
                initial = n.boolValue ? "true" : "false"
            case "slider":
                let n = try number(value ?? minValue)
                guard maxValue > minValue,(maxValue-minValue).isFinite,
                      (minValue...maxValue).contains(n),((maxValue-minValue)/step).isFinite else { throw invalid }
                initial = BpxForm.format(n)
            case "segment","select":
                guard let items = field["options"] as? [[String:Any]] else { throw invalid }
                var seen = Set<String>()
                for item in items {
                    guard let value = item["value"] as? String,seen.insert(value).inserted else { throw invalid }
                    choices.append(Choice(value:value,label:item["label"] as? String ?? value))
                }
                guard let first = choices.first,let selected = (value ?? first.value) as? String,seen.contains(selected)
                else { throw invalid }
                initial = selected
            case "text":
                guard let text = (value ?? "") as? String else { throw invalid }
                initial = text
            case "stringList":
                guard let list = (value ?? []) as? [String] else { throw invalid }
                initial = list.joined(separator:"\n")
            default:throw invalid
            }
            options = choices
        }
    }
    let fields:[Field]
    init(_ raw:Any?) throws {
        guard let items = (raw ?? []) as? [[String:Any]] else { throw Failure("设置项需要使用列表。") }
        fields = try items.map { try Field($0) }
        let keys = fields.filter(\.editable).map(\.key)
        guard Set(keys).count == keys.count else { throw Failure("扩展设置含重复字段。") }
    }
    static func format(_ n:Double) -> String {
        guard n.isFinite else { return "0" }
        var text = String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),n)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }
    static func list(_ value:String) -> [String] {
        var seen = Set<String>()
        return value.components(separatedBy:CharacterSet(charactersIn:"\n,，")).map(\.trimmed)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    func resolved(_ saved:[String:String] = [:]) -> [String:String] {
        var values = [String:String]()
        for field in fields where field.editable {
            let raw = saved[field.key] ?? field.initial
            switch field.type {
            case "switch":values[field.key] = raw.lowercased() == "true" || raw == "1" ? "true" : "false"
            case "slider":
                let value = Double(raw).flatMap { $0.isFinite ? $0 : nil } ?? Double(field.initial) ?? field.low
                values[field.key] = Self.format(min(field.high,max(field.low,value)))
            default:values[field.key] = raw
            }
        }
        return values
    }
    func issue(_ values:[String:String]) -> String? {
        for field in fields where field.editable && field.visible(values) {
            let raw = (values[field.key] ?? field.initial).trimmed
            if field.required && raw.isEmpty { return "请填写「" + field.title + "」" }
            if field.type == "slider" {
                guard let n = Double(raw),n.isFinite,(field.low...field.high).contains(n) else {
                    return "「" + field.title + "」的数值超出范围"
                }
            }
            if !field.options.isEmpty && !field.options.contains(where:{ $0.value == raw }) {
                return "请重新选择「" + field.title + "」"
            }
        }
        return nil
    }
    func typed(_ saved:[String:String]) -> [String:Any] {
        let values = resolved(saved)
        var result = [String:Any]()
        for field in fields where field.editable && field.visible(values) {
            let raw = values[field.key] ?? field.initial
            switch field.type {
            case "switch":result[field.key] = raw == "true"
            case "slider":result[field.key] = NSNumber(value:Double(raw) ?? field.low)
            case "stringList":result[field.key] = Self.list(raw)
            default:result[field.key] = raw
            }
        }
        return result
    }
}
