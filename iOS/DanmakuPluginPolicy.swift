// GPL-3.0 · 711 BiliPaiFeedFilterPlugin, DanmakuManager and RuleEngine.
import Foundation

struct DanmakuFilterStyle:Equatable,Sendable {
    let textColor:Int?
    let backgroundColor:Int?
    let bold:Bool
    let scale:Double

    static let translator = Self(textColor:0xFFFFD700,backgroundColor:0x80000000,bold:true,scale:1.05)

    init(textColor:Int?,backgroundColor:Int?,bold:Bool,scale:Double) {
        self.textColor = textColor
        self.backgroundColor = backgroundColor
        self.bold = bold
        self.scale = scale.isFinite && scale > 0 ? scale : 1
    }

    private static let names:[String:Int] = [
        "black":0x000000,"darkgray":0x444444,"darkgrey":0x444444,
        "gray":0x888888,"grey":0x888888,"lightgray":0xCCCCCC,"lightgrey":0xCCCCCC,
        "white":0xFFFFFF,"red":0xFF0000,"green":0x00FF00,"blue":0x0000FF,
        "yellow":0xFFFF00,"cyan":0x00FFFF,"aqua":0x00FFFF,"magenta":0xFF00FF,
        "fuchsia":0xFF00FF,"lime":0x00FF00,"maroon":0x800000,"navy":0x000080,
        "olive":0x808000,"purple":0x800080,"silver":0xC0C0C0,"teal":0x008080
    ]

    // Color.parseColor accepts #RRGGBB or #AARRGGBB. A zero alpha is a
    // specified color, not the absence of a JSON override.
    static func argb(_ text:String) -> Int? {
        guard text.hasPrefix("#") else { return names[text.lowercased()].map { 0xFF000000 | $0 } }
        let hex = text.dropFirst()
        guard hex.utf8.count == 6 || hex.utf8.count == 8,hex.allSatisfy({ $0.isHexDigit }),
              let value = Int(hex,radix:16) else { return nil }
        return hex.utf8.count == 6 ? value | 0xFF000000 : value
    }

    init(json:Wire) {
        self.init(textColor:Self.argb(json["color"].text),backgroundColor:nil,
                  bold:json["bold"].yes,scale:Double(json["scale"].text) ?? 1)
    }

    func merging(_ incoming:Self) -> Self {
        Self(textColor:incoming.textColor ?? textColor,backgroundColor:incoming.backgroundColor ?? backgroundColor,
             bold:bold || incoming.bold,scale:abs(incoming.scale-1) > 0.01 ? incoming.scale : scale)
    }

    // DanmakuManager applies only a tint and scale to BAS and mode 7.
    // The optional background lives on the plugin style, not the text item.
    func apply(to row:inout Bullet) {
        if let textColor {
            if row.mode == 9 { row.basOverride = textColor & 0xFFFFFF }
            else { row.color = textColor & 0xFFFFFF }
            if !row.special { row.pluginOpacity = Double((textColor >> 24) & 255)/255 }
        }
        if !row.special { row.bold = row.bold || bold }
        if abs(scale-1) > 0.01 {
            row.pluginScale = row.advanced != nil ? AdvancedDanmaku.styledBase(scale)/25 : min(4,max(0.3,scale))
        }
    }
}

struct DanmakuPluginPolicy:Equatable,Sendable {
    let contentFilter:String
    let activeRules:String
    static let disabled = Self(contentFilter:"",activeRules:"")
    static let hintKey = "effect_match_hints_enabled"
    static var current:Self {
        let settings = UserDefaults.standard
        return Self(contentFilter:settings.string(forKey:ContentFilterPolicy.storage) ?? "",
                    activeRules:settings.string(forKey:"activeRules") ?? "")
    }

    struct Pipeline {
        private let unified:ContentFilterPolicy?
        private let json:[PaiRules]

        init(_ settings:DanmakuPluginPolicy,available:[PaiRules]? = nil) {
            let filter = ContentFilterPolicy.read(settings.contentFilter)
            unified = filter.enabled ? filter : nil
            let ids = Set(settings.activeRules.split(separator:",").map(String.init))
            json = ids.isEmpty ? [] : (available ?? PaiRules.available).filter { $0.scope == "danmaku" && ids.contains($0.id) }
        }

        func project(_ row:Bullet,hint:inout String?) -> Bullet? {
            guard unified != nil || !json.isEmpty else { return row }
            let content = row.bas?.source ?? row.advanced?.content ?? row.text
            let user = row.mode == 7 ? "" : row.userID
            // Shared words precede native user filters. Only the actual
            // user-filter or JSON plugin emits an optional match hint.
            if let unified {
                if unified.hidesDanmaku(text:content,userID:"") { return nil }
                if unified.isBlockedDanmakuUser(user) {
                    if hint == nil { hint = "内容过滤" }
                    return nil
                }
            }
            var style:DanmakuFilterStyle? = unified?.highlightsDanmaku(content) == true ? .translator : nil
            if !json.isEmpty {
                let mode = (1...3).contains(row.mode) ? 1 : row.mode
                let fields = ["content":content,"type":String(mode),"userId":user]
                var styled = false
                for rule in json {
                    let result = rule.danmaku(fields)
                    if result.hidden {
                        if hint == nil { hint = rule.title }
                        return nil
                    }
                    if !styled,let incoming = result.style {
                        style = style?.merging(incoming) ?? incoming
                        styled = true
                    }
                }
            }
            guard let style else { return row }
            var copy = row
            style.apply(to:&copy)
            return copy
        }
    }

    static func canHint(previous:TimeInterval?,now:TimeInterval) -> Bool {
        guard now.isFinite,now >= 0 else { return false }
        guard let previous else { return true }
        return now-previous >= 600
    }
}

extension DanmakuPluginPolicy {
    // Android PluginStore keeps the old identifier solely for this import.
    // Never treat independently configured iOS dmWords as a legacy plugin.
    static let oldEnabled = "plugin_enabled_danmaku_enhance"
    static let oldConfig = "plugin_config_danmaku_enhance"
    static let migrated = "plugin_legacy_danmaku_enhance_migrated"

    struct Legacy:Decodable {
        var enableFilter:Bool?
        var enableHighlight:Bool?
        var blockedKeywords:String?
        var blockedUserIds:String?
        var highlightKeywords:String?

        func merge(into backup:inout ContentFilterBackup,enabled:Bool) {
            var config = backup.feedFilterConfig
            config.danmakuBlockedUserIds = ContentFilterBackup.tokens(
                config.danmakuBlockedUserIds + "," + (blockedUserIds ?? "")
            ).joined(separator:",")
            let highlights = highlightKeywords ?? "【,】,同传,翻译"
            if !highlights.trimmed.isEmpty {
                config.danmakuHighlightKeywords = ContentFilterBackup.tokens(
                    config.danmakuHighlightKeywords + "," + highlights
                ).joined(separator:",")
            }
            if enabled {
                config.enableDanmakuFilter = enableFilter ?? true
                config.enableDanmakuHighlight = config.enableDanmakuHighlight || (enableHighlight ?? true)
            }
            backup.feedFilterConfig = config
            if backup.sharedRules.legacyDanmakuKeywords.isEmpty {
                backup.sharedRules.legacyDanmakuKeywords = ContentFilterBackup.tokens(blockedKeywords ?? "剧透,前方高能")
            }
        }
    }

    @MainActor static func migrateLegacy(_ defaults:UserDefaults = .standard) {
        guard !defaults.bool(forKey:migrated),
              defaults.object(forKey:oldEnabled) != nil || defaults.object(forKey:oldConfig) != nil else { return }
        if defaults.bool(forKey:oldEnabled) {
            let raw = defaults.string(forKey:ContentFilterPolicy.storage) ?? ""
            guard let current = try? ContentFilterPolicy.decoded(raw) else { return }
            let data = defaults.data(forKey:oldConfig) ?? defaults.string(forKey:oldConfig)?.data(using:.utf8)
            let legacy = data.flatMap { try? JSONDecoder().decode(Legacy.self,from:$0) } ?? Legacy()
            var backup = current.backup
            legacy.merge(into:&backup,enabled:true)
            guard let encoded = try? ContentFilterPolicy.encode(backup,enabled:true) else { return }
            defaults.set(encoded,forKey:ContentFilterPolicy.storage)
            defaults.set(false,forKey:oldEnabled)
        }
        defaults.set(true,forKey:migrated)
    }
}
