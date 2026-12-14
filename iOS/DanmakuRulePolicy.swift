// GPL-3.0 · DanmakuKeywordFilterPolicy: block rules, matchers and rule import.
import Foundation

enum DanmakuRuleGroup: String, Equatable, Sendable { case keyword, regex, userHash }

struct DanmakuRuleSections: Equatable, Sendable {
    var keyword: [String]
    var regex: [String]
    var userHash: [String]
}

struct DanmakuRuleImport: Equatable, Sendable {
    var rules: [String] = []
    var invalid: [String] = []
    var skippedDisabled = 0
    var error: String? = nil

    var canImport: Bool { error == nil && !rules.isEmpty }
    var sections: DanmakuRuleSections { DanmakuRules.partition(rules) }
}

enum DanmakuRules {
    static let regexPrefix = "regex:"
    static let shortRegexPrefix = "re:"
    static let userHashPrefix = "uid:"
    static let userPrefix = "user:"
    static let hashPrefix = "hash:"

    enum Matcher: Equatable, Sendable {
        case keyword(String)
        case regex(String)
        case userHash(String)

        func matches(_ content: String, userHash: String) -> Bool {
            switch self {
            case .keyword(let word):
                return content.range(of: word, options: .caseInsensitive) != nil
            case .regex(let pattern):
                guard let expression = DanmakuRules.expression(pattern) else { return false }
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                return expression.firstMatch(in: content, options: [], range: range) != nil
            case .userHash(let rule):
                guard !userHash.trimmed.isEmpty else { return false }
                return userHash.compare(rule, options: .caseInsensitive) == .orderedSame
            }
        }
    }

    private static var cache: [String: Matcher] = [:]
    private static var rejected = Set<String>()

    static func expression(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    // resolveDanmakuBlockRuleMatcher, with a small compiled-rule cache.
    static func matcher(_ rule: String) -> Matcher? {
        let normalized = rule.trimmed
        if normalized.isEmpty || rejected.contains(normalized) { return nil }
        if let hit = cache[normalized] { return hit }
        if cache.count > 1024 { cache.removeAll(); rejected.removeAll() }
        guard let value = compile(normalized) else {
            rejected.insert(normalized)
            return nil
        }
        cache[normalized] = value
        return value
    }

    private static func compile(_ normalized: String) -> Matcher? {
        if let rule = normalizeUserHashRule(normalized) {
            let body = rule.hasPrefix(hashPrefix)
                ? String(rule.dropFirst(hashPrefix.count)).trimmed
                : String(rule.dropFirst(userHashPrefix.count)).trimmed
            return body.isEmpty ? nil : .userHash(body)
        }
        if let body = regexBody(normalized) {
            guard !body.isEmpty, expression(body) != nil else { return nil }
            return .regex(body)
        }
        return .keyword(normalized)
    }

    // compileDanmakuBlockRuleMatcher: regex prefixes and /slash/ form.
    static func regexBody(_ rule: String) -> String? {
        let lower = rule.lowercased()
        if lower.hasPrefix(regexPrefix) { return String(rule.dropFirst(regexPrefix.count)).trimmed }
        if lower.hasPrefix(shortRegexPrefix) { return String(rule.dropFirst(shortRegexPrefix.count)).trimmed }
        if lower.hasPrefix("r=") { return String(rule.dropFirst(2)).trimmed }
        if rule.count >= 2, rule.hasPrefix("/"), rule.hasSuffix("/") {
            return String(rule.dropFirst().dropLast()).trimmed
        }
        return nil
    }

    // shouldBlockDanmakuByRules
    static func blocks(content: String, rules: [String], userHash: String = "") -> Bool {
        if content.trimmed.isEmpty && userHash.trimmed.isEmpty { return false }
        if rules.isEmpty { return false }
        return rules.contains { matcher($0)?.matches(content, userHash: userHash) == true }
    }

    static func matches(content: String, rule: String, userHash: String = "") -> Bool {
        matcher(rule)?.matches(content, userHash: userHash) ?? false
    }

    // splitLineByCommasRespectingRegex: commas inside {}, [], () or an inline /regex/ stay.
    static func split(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var braces = 0, brackets = 0, parens = 0
        var inSlashRegex = false
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            switch character {
            case "\\":
                escaped = true
                current.append(character)
            case "{":
                braces += 1
                current.append(character)
            case "}":
                if braces > 0 { braces -= 1 }
                current.append(character)
            case "[":
                brackets += 1
                current.append(character)
            case "]":
                if brackets > 0 { brackets -= 1 }
                current.append(character)
            case "(":
                parens += 1
                current.append(character)
            case ")":
                if parens > 0 { parens -= 1 }
                current.append(character)
            case "/":
                let soFar = current.trimmed
                if soFar.isEmpty { inSlashRegex = true } else if inSlashRegex { inSlashRegex = false }
                current.append(character)
            case ",", "，":
                if braces > 0 || brackets > 0 || parens > 0 || inSlashRegex {
                    current.append(character)
                } else {
                    let token = current.trimmed
                    if !token.isEmpty { tokens.append(token) }
                    current = ""
                }
            default:
                current.append(character)
            }
        }
        let last = current.trimmed
        if !last.isEmpty { tokens.append(last) }
        return tokens
    }

    // splitDanmakuBlockRuleLine: a regex or user rule is never split on commas.
    static func splitRule(_ line: String) -> [String] {
        let trimmed = line.trimmed
        if trimmed.isEmpty { return [] }
        if isRegexCandidate(trimmed) || isUserCandidate(trimmed) { return [trimmed] }
        if !trimmed.contains(",") && !trimmed.contains("，") { return [trimmed] }
        return split(trimmed)
    }

    // parseDanmakuBlockRules: JSON first, then one rule per line, order kept.
    static func parse(_ raw: String) -> [String] {
        if let rules = parseJSON(raw) { return rules }
        var rules: [String] = []
        var seen = Set<String>()
        for line in raw.components(separatedBy: .newlines) {
            for token in splitRule(line) where seen.insert(token).inserted {
                rules.append(token)
            }
        }
        return rules
    }

    static func parseJSON(_ raw: String) -> [String]? {
        let trimmed = raw.trimmed
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else { return nil }
        var rules: [String] = []
        for rule in ruleStrings(value) where !rules.contains(rule) { rules.append(rule) }
        return rules.isEmpty ? nil : rules
    }

    private static func ruleStrings(_ value: Any) -> [String] {
        if let rows = value as? [Any] {
            return rows.compactMap { row in
                if let text = row as? String {
                    let trimmed = text.trimmed
                    return trimmed.isEmpty ? nil : trimmed
                }
                if let object = row as? [String: Any], let text = object["value"] as? String {
                    let trimmed = text.trimmed
                    return trimmed.isEmpty ? nil : trimmed
                }
                return nil
            }
        }
        guard let object = value as? [String: Any] else { return [] }
        var rules: [String] = []
        if let list = firstList(object, ["keywords", "keywordRules", "keyword", "words"]) {
            rules += list.map(\.trimmed).filter { !$0.isEmpty }
        }
        if let list = firstList(object, ["regex", "regexRules", "regexp"]) {
            rules += list.compactMap(normalizeRegexInput)
        }
        if let list = firstList(object, ["userHashes", "userHashRules", "uids", "users"]) {
            rules += list.compactMap(normalizeUserHashInput)
        }
        if let list = firstList(object, ["rules", "items", "blockRules"]) {
            rules += list.compactMap(normalizeForAppend)
        }
        return rules
    }

    private static func firstList(_ object: [String: Any], _ keys: [String]) -> [String]? {
        for key in keys {
            guard let value = object[key] else { continue }
            if let rows = value as? [Any] { return ruleStrings(rows) }
            if let text = value as? String { return parse(text) }
            return []
        }
        return nil
    }

    // parseDanmakuBlockRuleImport: empty, XML, JSON and plain text inputs.
    static func parseImport(_ raw: String) -> DanmakuRuleImport {
        let trimmed = raw.trimmed
        if trimmed.isEmpty { return DanmakuRuleImport(error: "文件内容为空") }
        if trimmed.hasPrefix("<") { return parseXMLImport(trimmed) }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            guard let rules = parseJSON(trimmed) else {
                return DanmakuRuleImport(error: "JSON 屏蔽规则格式无效")
            }
            return buildImport(rules)
        }
        return buildImport(parse(trimmed))
    }

    private static func parseXMLImport(_ raw: String) -> DanmakuRuleImport {
        if raw.range(of: "<!DOCTYPE", options: .caseInsensitive) != nil {
            return DanmakuRuleImport(error: "XML 屏蔽规则不支持 DOCTYPE")
        }
        guard let expression = try? NSRegularExpression(pattern: "<(item|filter)([^>]*)>(.*?)</\\1>",
                                                        options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return DanmakuRuleImport(error: "XML 屏蔽规则格式无效")
        }
        var candidates: [String] = []
        var skipped = 0
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        expression.enumerateMatches(in: raw, options: [], range: range) { match, _, _ in
            guard let match, match.numberOfRanges >= 4,
                  let attributeRange = Range(match.range(at: 2), in: raw),
                  let valueRange = Range(match.range(at: 3), in: raw) else { return }
            let attributes = String(raw[attributeRange])
            let value = decodeXML(String(raw[valueRange])).trimmed
            if let enabled = attributeValue(attributes, "enabled"),
               enabled.lowercased() == "false" || enabled == "0" {
                skipped += 1
            } else if !value.isEmpty {
                candidates.append(value)
            }
        }
        return buildImport(candidates, skipped: skipped)
    }

    private static func attributeValue(_ attributes: String, _ name: String) -> String? {
        let pattern = name + "\\s*=\\s*(\"([^\"]*)\"|'([^']*)')"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let range = NSRange(attributes.startIndex..<attributes.endIndex, in: attributes)
        guard let match = expression.firstMatch(in: attributes, options: [], range: range) else { return nil }
        // Group 1 is the quoted form; groups 2 and 3 hold the unquoted value.
        guard match.numberOfRanges > 2 else { return nil }
        for index in 2..<match.numberOfRanges where match.range(at: index).location != NSNotFound {
            if let slice = Range(match.range(at: index), in: attributes) { return String(attributes[slice]) }
        }
        return nil
    }

    private static func decodeXML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    // buildDanmakuBlockRuleImportResult
    private static func buildImport(_ candidates: [String], skipped: Int = 0) -> DanmakuRuleImport {
        var rules: [String] = []
        var invalid: [String] = []
        for candidate in candidates {
            guard let normalized = normalizeImported(candidate), matcher(normalized) != nil else {
                let trimmed = candidate.trimmed
                if !trimmed.isEmpty && !invalid.contains(trimmed) { invalid.append(trimmed) }
                continue
            }
            if !rules.contains(normalized) { rules.append(normalized) }
        }
        return DanmakuRuleImport(rules: rules, invalid: invalid, skippedDisabled: skipped)
    }

    // normalizeDanmakuImportedRule: t= keyword, r= regex, u= user hash.
    private static func normalizeImported(_ rule: String) -> String? {
        let normalized = rule.trimmed
        if normalized.isEmpty { return nil }
        let prefix = String(normalized.prefix(2)).lowercased()
        let body = String(normalized.dropFirst(2)).trimmed
        switch prefix {
        case "t=": return body.isEmpty ? nil : body
        case "r=": return body.isEmpty ? nil : regexPrefix + body
        case "u=": return body.isEmpty ? nil : userHashPrefix + body
        default: return normalizeForAppend(normalized)
        }
    }

    static func partition(_ rules: [String]) -> DanmakuRuleSections {
        var keyword: [String] = [], regex: [String] = [], userHash: [String] = []
        var seen = Set<String>()
        for rule in rules.map(\.trimmed) where !rule.isEmpty && seen.insert(rule).inserted {
            switch group(rule) {
            case .userHash: userHash.append(rule)
            case .regex: regex.append(rule)
            case .keyword: keyword.append(rule)
            }
        }
        return DanmakuRuleSections(keyword: keyword, regex: regex, userHash: userHash)
    }

    static func merge(keyword: [String], regex: [String], userHash: [String]) -> [String] {
        var rules: [String] = []
        for rule in keyword.map(\.trimmed).filter({ !$0.isEmpty }) + regex.compactMap(normalizeRegexInput)
            + userHash.compactMap(normalizeUserHashInput) where !rules.contains(rule) {
            rules.append(rule)
        }
        return rules
    }

    static func append(_ rawRules: String, rule: String) -> String {
        let existing = parse(rawRules)
        guard let normalized = normalizeForAppend(rule) else { return existing.joined(separator: "\n") }
        var rules = existing
        if !rules.contains(normalized) { rules.append(normalized) }
        return rules.joined(separator: "\n")
    }

    static func appendUserHash(_ rawRules: String, userHash: String) -> String {
        let trimmed = userHash.trimmed
        let input = !trimmed.isEmpty && trimmed.allSatisfy(\.isNumber) ? hashPrefix + trimmed : trimmed
        guard let normalized = normalizeUserHashInput(input) else {
            return parse(rawRules).joined(separator: "\n")
        }
        return append(rawRules, rule: normalized)
    }

    static func group(_ rule: String) -> DanmakuRuleGroup {
        let normalized = rule.trimmed
        if normalizeUserHashRule(normalized) != nil { return .userHash }
        if isRegexRule(normalized) { return .regex }
        return .keyword
    }

    static func normalizeForAppend(_ rule: String) -> String? {
        let normalized = rule.trimmed
        if normalized.isEmpty { return nil }
        return normalizeUserHashRule(normalized) ?? normalized
    }

    static func isRegexRule(_ rule: String) -> Bool {
        let trimmed = rule.trimmed
        let lower = trimmed.lowercased()
        if lower.hasPrefix(regexPrefix) || lower.hasPrefix(shortRegexPrefix) || lower.hasPrefix("r=") { return true }
        return trimmed.count >= 2 && trimmed.hasPrefix("/") && trimmed.hasSuffix("/")
    }

    static func isRegexCandidate(_ rule: String) -> Bool {
        let trimmed = rule.trimmed
        let lower = trimmed.lowercased()
        return lower.hasPrefix(regexPrefix) || lower.hasPrefix(shortRegexPrefix) ||
            lower.hasPrefix("r=") || trimmed.hasPrefix("/")
    }

    static func isUserCandidate(_ rule: String) -> Bool {
        let trimmed = rule.trimmed
        let lower = trimmed.lowercased()
        return lower.hasPrefix(userHashPrefix) || lower.hasPrefix(userPrefix) ||
            lower.hasPrefix(hashPrefix) || lower.hasPrefix("u=") || trimmed.hasPrefix("@")
    }

    static func normalizeRegexInput(_ rule: String) -> String? {
        let normalized = rule.trimmed
        if normalized.isEmpty { return nil }
        return isRegexRule(normalized) || isRegexCandidate(normalized) ? normalized : regexPrefix + normalized
    }

    // normalizeDanmakuUserHashRule: @name, uid:, user:, hash: all become uid:/hash:.
    static func normalizeUserHashRule(_ rule: String) -> String? {
        let normalized = rule.trimmed
        let lower = normalized.lowercased()
        let body: String
        if lower.hasPrefix(userHashPrefix) {
            body = String(normalized.dropFirst(userHashPrefix.count))
        } else if lower.hasPrefix(userPrefix) {
            body = String(normalized.dropFirst(userPrefix.count))
        } else if lower.hasPrefix(hashPrefix) {
            body = String(normalized.dropFirst(hashPrefix.count))
        } else if normalized.hasPrefix("@") {
            body = String(normalized.dropFirst())
        } else {
            return nil
        }
        let trimmed = body.trimmed
        if trimmed.isEmpty { return nil }
        return lower.hasPrefix(hashPrefix) ? hashPrefix + trimmed : userHashPrefix + trimmed
    }

    static func normalizeUserHashInput(_ rule: String) -> String? {
        let normalized = rule.trimmed
        if normalized.isEmpty { return nil }
        return normalizeUserHashRule(normalized) ?? userHashPrefix + normalized
    }
}
