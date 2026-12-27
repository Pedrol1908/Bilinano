// GPL-3.0 · BiliPai AiSkillEngine / AiSkillStore. Text-only companion.
import Foundation

struct CompanionSkillPolicy:Codable,Equatable,Sendable {
    struct Skill:Identifiable,Codable,Equatable,Sendable {
        let id:String
        let name:String
        let summary:String
        let triggers:[String]
        let instructions:String
        var enabled = true
    }
    static let customLimit = 24
    static let instructionLimit = 4_000
    private(set) var disabled:Set<String> = []
    private(set) var custom:[Skill] = []

    // Retain upstream IDs, matching order and triggers. The companion has no host tools.
    static let builtin:[Skill] = [
        .init(id:"night-comfort",name:"夜间护眼与助眠",summary:"夜间看视频、睡前听视频与定时关闭",
              triggers:["夜间","护眼","纯黑","助眠","睡前","太刺眼","暗黑"],
              instructions:"根据用户的睡前使用习惯，建议深色或纯黑背景、音量均衡、定时结束前渐弱淡出和减少振动。说明如何手动选择适合自己的设置。"),
        .init(id:"battery-data-saver",name:"省电与省流量调优",summary:"应对耗电、发热、掉帧与流量消耗",
              triggers:["省电","省流","发热","烫","省流量","掉帧","续航"],
              instructions:"根据网络和观看需求，解释硬件解码、移动网络下的清晰度、码率、减少动效与模糊对耗电和流畅度的影响，给出具体的取舍建议。"),
        .init(id:"focus-watching",name:"沉浸专注观赏",summary:"减少界面干扰、误触、广告和片头片尾",
              triggers:["专注","纯净","沉浸","隐藏播放量","无数字","跳广告","空降"],
              instructions:"根据用户想减少的干扰，说明隐藏互动数字、相关推荐，防止误触弹幕，跳过片头片尾或广告片段等做法。只讨论用户关心的部分。"),
        .init(id:"tablet-bigscreen",name:"平板与大屏调优",summary:"大屏导航、横屏布局和界面缩放",
              triggers:["平板","折叠屏","大屏","侧边栏","横屏"],
              instructions:"结合用户的设备、方向和视距，介绍侧边栏、自动旋转、界面缩放及底栏布局的取舍。说明哪些建议依赖设备或版本支持。"),
        .init(id:"commute-audio",name:"通勤听视频与后台播放",summary:"通勤时锁屏收听、画中画和弱网播放",
              triggers:["通勤","听视频","后台播放","锁屏听","画中画","小窗","弱网","播客"],
              instructions:"结合通勤场景解释后台播放、离开页面后停止、画中画小窗、弱网缓冲和音量均衡的选择，说明相互冲突的播放选项及系统限制。"),
        .init(id:"visual-deep-dive",name:"多模态与视频深度拆解",summary:"识别截图、公式和图表，提取字幕中的结构化笔记",
              triggers:["拆解","识别图","看图","截帧","画面","思维导图","知识笔记","公式","截图"],
              instructions:"仅根据实际附带的图片、画面或字幕，先识别文字、代码、图表和细节，再给结论。看不清时如实说明。字幕按核心结论、分点拆解与延伸清单整理，尽量标注 MM:SS 时间点。")
    ]
    var skills:[Skill] {
        Self.builtin.map { entry in
            var value = entry
            value.enabled = !disabled.contains(entry.id)
            return value
        } + custom
    }
    func pinned(_ id:String?) -> Skill? {
        guard let id else { return nil }
        return skills.first { $0.enabled && $0.id == id }
    }
    func select(question:String,pin:String?) -> Skill? {
        if let explicit = pinned(pin) { return explicit }
        let text = Self.trim(question).lowercased()
        guard !text.isEmpty else { return nil }
        var best:Skill?
        var score = 0
        for skill in skills where skill.enabled {
            var points = text.contains(skill.name.lowercased()) ? 3 : 0
            for trigger in skill.triggers where trigger.utf16.count >= 2 && text.contains(trigger.lowercased()) {
                points += 1
            }
            if points > score { best = skill; score = points }
        }
        return best
    }
    mutating func setEnabled(_ enabled:Bool,id:String) {
        if Self.builtin.contains(where:{ $0.id == id }) {
            if enabled { disabled.remove(id) } else { disabled.insert(id) }
        } else if let index = custom.firstIndex(where:{ $0.id == id }) {
            custom[index].enabled = enabled
        }
    }
    mutating func remove(_ id:String) { custom.removeAll { $0.id == id } }
    private static func trim(_ text:String) -> String {
        text.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func slug(_ text:String) -> String {
        let value = trim(text).lowercased()
            .replacingOccurrences(of:"[^a-z0-9_-]+",with:"-",options:.regularExpression)
            .trimmingCharacters(in:CharacterSet(charactersIn:"-_"))
        return value.isEmpty ? "custom-" + String(UUID().uuidString.lowercased().prefix(32)) : String(value.prefix(40))
    }

    // Parse only the supplied plain text. No file paths, links, YAML expansion or execution.
    static func parse(_ markdown:String) -> Skill? {
        let text = trim(markdown).replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
        guard !text.isEmpty,!CompanionChatPolicy.containsSensitiveSecret(text) else { return nil }
        var lines = text.components(separatedBy:"\n")
        var id = "", name = "", summary = ""
        var triggers:[String] = []
        let quotes = CharacterSet(charactersIn:"\"'")
        if lines.first == "---" {
            guard let end = lines.dropFirst().firstIndex(where:{ trim($0) == "---" }) else { return nil }
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of:":") else { continue }
                let key = trim(String(line[..<colon])).lowercased()
                let value = trim(String(line[line.index(after:colon)...])).trimmingCharacters(in:quotes)
                switch key {
                case "id":id = value
                case "name","title":name = value
                case "description","desc":summary = value
                case "triggers","keywords","tags":
                    let raw = value.trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
                    for field in raw.components(separatedBy:CharacterSet(charactersIn:",，、;")) {
                        let word = trim(field).trimmingCharacters(in:quotes)
                        if !word.isEmpty,!triggers.contains(word),triggers.count < 12 { triggers.append(word) }
                    }
                default:break
                }
            }
            lines.removeFirst(end+1)
        }
        if trim(name).isEmpty,let heading = lines.first(where:{ trim($0).hasPrefix("#") }) {
            name = trim(String(trim(heading).drop(while:{ $0 == "#" })))
        }
        name = CompanionChatPolicy.limited(trim(name),to:48)
        let body = trim(CompanionChatPolicy.limited(trim(lines.joined(separator:"\n")),to:instructionLimit))
        guard !name.isEmpty,!body.isEmpty else { return nil }
        if trim(summary).isEmpty {
            let first = lines.lazy.map { trim($0) }.first { !$0.isEmpty && !$0.hasPrefix("#") }
            summary = first.map { CompanionChatPolicy.limited($0,to:120) } ?? "自定义技能「\(name)」"
        }
        let identifier = trim(id).isEmpty ? slug("custom-" + slug(name)) : slug(id)
        return Skill(id:identifier,name:name,summary:CompanionChatPolicy.limited(trim(summary),to:140),
                     triggers:triggers,instructions:body)
    }
    mutating func save(_ value:Skill) -> Bool {
        guard !Self.builtin.contains(where:{ $0.id == value.id }),
              !value.id.isEmpty,Self.slug(value.id) == value.id,
              !Self.trim(value.name).isEmpty,value.name.utf16.count <= 48,
              !Self.trim(value.instructions).isEmpty,value.instructions.utf16.count <= Self.instructionLimit,
              value.summary.utf16.count <= 140,value.triggers.count <= 12,
              !([value.id,value.name,value.summary,value.instructions] + value.triggers)
                .contains(where:{ CompanionChatPolicy.containsSensitiveSecret($0) }) else { return false }
        if let index = custom.firstIndex(where:{ $0.id == value.id }) {
            var edited = value
            edited.enabled = custom[index].enabled
            custom[index] = edited
        } else {
            guard custom.count < Self.customLimit else { return false }
            custom.append(value)
        }
        return true
    }
    static func decode(_ data:Data?) -> Self? {
        guard let data else { return Self() }
        guard let stored = try? JSONDecoder().decode(Self.self,from:data),stored.custom.count <= customLimit else { return nil }
        var verified = Self()
        for entry in stored.custom {
            guard verified.save(entry) else { return nil }
        }
        guard verified.custom.count == stored.custom.count else { return nil }
        verified.disabled = stored.disabled.intersection(builtin.map(\.id))
        return verified
    }
}
