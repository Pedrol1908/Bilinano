// GPL-3.0 · BpxModels.BpxFormField, BpxSettingOption and BpxPolicy.checkSheet
import Foundation

struct BpxSheetFormPolicy:Equatable,Sendable {
    enum Kind:String,Hashable,Sendable {
        case text,textarea,select,toggle = "switch"
    }
    struct Option:Identifiable,Hashable,Sendable {
        let id:Int
        let label,value:String
    }
    struct Field:Identifiable,Hashable,Sendable {
        let key:String
        let kind:Kind
        let label,placeholder,initial:String
        let required:Bool
        let options:[Option]
        var id:String { key }
    }
    let fields:[Field]
    let callbackAction:String?
    let submitLabel:String
    var initial:[String:String] { Dictionary(uniqueKeysWithValues:fields.map { ($0.key,$0.initial) }) }

    private static var invalid:Failure { Failure("面板表单的字段或选项无效。") }
    private static func string(_ raw:Any?) throws -> String? {
        guard let raw,!(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw invalid }
        return text
    }
    private static func label(_ raw:Any?,fallback:String) throws -> String {
        guard let value = try string(raw),!value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return fallback }
        return value
    }
    init(_ object:[String:Any]) throws {
        guard let definitions = object["formFields"] as? [[String:Any]],(1...16).contains(definitions.count) else {
            throw Failure("每个表单需包含 1 至 16 个字段。")
        }
        let action = try Self.string(object["callbackAction"]) ?? ""
        guard BpxCallbackPolicy.valid(action:action,payload:nil) else { throw Failure("表单回调名称过长。") }
        callbackAction = action.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? nil : action
        submitLabel = try Self.label(object["submitLabel"],fallback:"提交")
        var seen = Set<String>()
        var result:[Field] = []
        for definition in definitions {
            guard let key = definition["key"] as? String,!key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  seen.insert(key).inserted else { throw Failure("表单字段名不能为空或重复。") }
            let name = try Self.string(definition["type"]) ?? "text"
            guard let kind = Kind(rawValue:name) else { throw Self.invalid }
            let label = try Self.label(definition["label"],fallback:key)
            let hint = try Self.string(definition["placeholder"]) ?? ""
            let required:Bool
            if let raw = definition["required"] {
                guard let flag = raw as? NSNumber,CFGetTypeID(flag) == CFBooleanGetTypeID() else { throw Self.invalid }
                required = flag.boolValue
            } else { required = false }
            var options:[Option] = []
            if let raw = definition["options"] {
                guard let choices = raw as? [[String:Any]] else { throw Self.invalid }
                for (index,option) in choices.enumerated() {
                    guard let label = option["label"] as? String,let value = option["value"] as? String else {
                        throw Self.invalid
                    }
                    options.append(Option(id:index,label:label,value:value))
                }
            }
            guard kind != .select || !options.isEmpty else { throw Failure("单选字段没有可用选项。") }
            let initial = try Self.string(definition["default"]) ??
                (kind == .toggle ? "false" : kind == .select ? (options.first?.value ?? "") : "")
            result.append(Field(key:key,kind:kind,label:label,placeholder:hint,initial:initial,
                                required:required,options:options))
        }
        fields = result
    }

    enum Issue:LocalizedError,Equatable,Sendable {
        case missing(Field),choice(Field),oversized,unavailable
        var errorDescription:String? {
            switch self {
            case .missing(let field):return "请填写「\(field.label)」"
            case .choice(let field):return "请为「\(field.label)」选择有效选项。"
            case .oversized:return "表单内容超过 4 KiB，请精简后重试。"
            case .unavailable:return "当前表单无法提交。"
            }
        }
    }

    // Only the declared keys are serialized. Preserve user whitespace after
    // checking required fields, and encode switches as JSON booleans.
    func payload(_ values:[String:String]) throws -> String {
        guard callbackAction != nil else { throw Issue.unavailable }
        var output:[String:Any] = [:]
        for field in fields {
            let raw = values[field.key] ?? ""
            if field.required,raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                throw Issue.missing(field)
            }
            if field.kind == .select,!field.options.contains(where:{ $0.value == raw }) {
                throw Issue.choice(field)
            }
            if field.kind == .toggle { output[field.key] = raw.lowercased() == "true" }
            else {
                guard raw.utf8.count <= BpxCallbackPolicy.maxPayload else { throw Issue.oversized }
                output[field.key] = raw
            }
        }
        let bytes = try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys,.withoutEscapingSlashes])
        guard bytes.count <= BpxCallbackPolicy.maxPayload else { throw Issue.oversized }
        return String(decoding:bytes,as:UTF8.self)
    }
}
