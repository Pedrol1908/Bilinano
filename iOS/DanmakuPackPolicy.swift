// GPL-3.0 · DanmakuExportCodec, DanmakuProto and CommunityDanmakuPackPolicy.
import Foundation

enum DanmakuPackPolicy {
    enum Kind:String,Sendable { case xml,ass }
    struct Snapshot:Sendable {
        let source:BulletWindow.Source
        let title,bv:String
        let rows:[Bullet]
        init(source:BulletWindow.Source,title:String,bv:String,rows:[Bullet],extensions:[Bullet] = []) {
            self.source = source
            self.title = title
            self.bv = bv
            // DanmakuManager builds its standard source from the active
            // segments, supplemental standard rows and the complete BPX track.
            // The render window alone excludes out-of-window BPX rows.
            self.rows = source.offline ? rows : rows + extensions.filter { $0.id.hasPrefix("bpx-") }
        }
    }
    struct Document:Sendable {
        let name:String
        let contents:Data
        let count:Int
    }
    static let limit = 8*1024*1024
    static let inputLimit = 512*1024
    static func filename(_ raw:String) -> String {
        var result = ""
        let invalid = CharacterSet(charactersIn:"\\/:*?\"<>|").union(.controlCharacters)
        for char in raw.trimmed.prefix(64) {
            let token = String(char)
            if result.utf8.count+token.utf8.count > 192 { break }
            if token.rangeOfCharacter(from:invalid) != nil {
                if !result.hasSuffix("_") { result.append("_") }
            } else { result.append(char) }
        }
        return result.trimmingCharacters(in:CharacterSet(charactersIn:" .")).or("danmaku")
    }
    private static func clean(_ raw:String) -> String {
        let safe = raw.unicodeScalars.filter {
            $0.value == 9 || $0.value == 10 || $0.value == 13 ||
                ($0.value >= 32 && $0.value != 65534 && $0.value != 65535)
        }
        return String(String.UnicodeScalarView(safe))
    }
    private static func xml(_ raw:String) -> String {
        clean(raw).replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
            .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\"",with:"&quot;")
            .replacingOccurrences(of:"'",with:"&apos;")
    }
    private static func ass(_ raw:String) -> String {
        clean(raw).replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"{",with:"\\{")
            .replacingOccurrences(of:"}",with:"\\}").replacingOccurrences(of:"\r\n",with:"\\N")
            .replacingOccurrences(of:"\n",with:"\\N").replacingOccurrences(of:"\r",with:"\\N")
    }
    private static func timestamp(_ ms:Int) -> String {
        let cs = max(0,ms)/10
        return String(format:"%d:%02d:%02d.%02d",cs/360000,(cs/6000)%60,(cs/100)%60,cs%100)
    }
    private struct Tracks {
        var ends = Array(repeating:0,count:10)
        mutating func take(_ ms:Int,_ until:Int) -> Int {
            var track = 0
            for index in ends.indices {
                if ends[index] <= ms { track = index; break }
                if ends[index] < ends[track] { track = index }
            }
            ends[track] = until
            return track
        }
    }
    static func encode(_ input:Snapshot,as kind:Kind) throws -> Document {
        try Task.checkCancellation()
        let cid = input.source.cid
        guard cid > 0 else { throw Failure("当前分 P 不可用") }
        // Export ordinary loaded source rows, before the player's on-screen
        // merging and filters. Never serialize private local acknowledgements.
        let rows = input.rows.filter {
            !$0.special && (1...6).contains($0.mode) && $0.localMID == nil && !$0.id.hasPrefix("local-") &&
            $0.start.isFinite && $0.start <= Double(Int32.max)/1000 && !$0.rawText.trimmed.isEmpty
        }.sorted { $0.start < $1.start }
        guard !rows.isEmpty else { throw Failure("当前暂无可导出的普通弹幕") }
        guard rows.count <= 100_000 else { throw Failure("当前弹幕过多，请缩小导出范围") }
        var contents = Data()
        func append(_ text:String) throws {
            guard text.utf8.count <= limit-contents.count else { throw Failure("当前导出文件超过 8 MB") }
            contents.append(contentsOf:text.utf8)
        }
        let title = input.title.trimmed.or(input.bv)
        if kind == .xml {
            try append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<i>\n  <chatserver>chat.bilibili.com</chatserver>\n")
            try append("  <chatid>\(cid)</chatid>\n  <mission>0</mission>\n  <maxlimit>\(rows.count)</maxlimit>\n")
            try append("  <state>0</state>\n  <real_name>0</real_name>\n  <source>k-v</source>\n")
        } else {
            let plain = title.components(separatedBy:.newlines).joined(separator:" ")
            try append("[Script Info]\nTitle: \(clean(plain))\nScriptType: v4.00+\nPlayResX: 1920\nPlayResY: 1080\nScaledBorderAndShadow: yes\n\n")
            try append("[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n")
            try append("Style: Default,Sans,46,&H00FFFFFF,&H00FFFFFF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,2,0,2,20,20,20,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n")
        }
        var top = Tracks(),bottom = Tracks(),scroll = Tracks()
        for row in rows {
            try Task.checkCancellation()
            let ms = Int((max(0,row.start)*1000).rounded())
            let mode = row.mode >= 4 ? row.mode : 1
            let color = row.color & 0xFFFFFF
            if kind == .xml {
                let stamp = "\(ms/1000)." + String(format:"%03d",ms%1000)
                let hash = row.userID
                let safe = !hash.isEmpty && hash.utf8.count <= 64 &&
                    !hash.contains(",") && hash.rangeOfCharacter(from:.controlCharacters) == nil
                let body = xml(row.rawText)
                let id = Bullet.validID(row.id).or("0")
                let pool = (0...2).contains(row.exportPool) ? row.exportPool : 0
                let fields = "\(stamp),\(mode),\(min(63,max(13,row.size))),\(color),0,\(pool),\(safe ? xml(hash) : "0"),\(id)"
                try append("  <d p=\"\(fields)\">\(body)</d>\n")
            } else {
                let end = ms + (mode == 4 || mode == 5 ? 4000 : 8000)
                let bgr = color == 0xFFFFFF ? "" :
                    String(format:"\\c&H%02X%02X%02X&",color & 255,(color>>8)&255,(color>>16)&255)
                let tag:String
                if mode == 5 { tag = "\\an8\\pos(960,\(24+top.take(ms,end)*54))" }
                else if mode == 4 { tag = "\\an2\\pos(960,\(1056-bottom.take(ms,end)*54))" }
                else {
                    let y = 24+scroll.take(ms,end)*54
                    let width = max(46,Int((Double(row.rawText.utf16.count)*46*0.65).rounded()))
                    let a = mode == 6 ? -width : 1920
                    let b = mode == 6 ? 1920 : -width
                    tag = "\\an7\\move(\(a),\(y),\(b),\(y))"
                }
                try append("Dialogue: 0,\(timestamp(ms)),\(timestamp(end)),Default,,0,0,0,,{\(tag)\(bgr)}\(ass(row.rawText))\n")
            }
        }
        if kind == .xml { try append("</i>\n") }
        return Document(name:filename(title+"_"+input.bv)+"."+kind.rawValue,contents:contents,count:rows.count)
    }

    struct Pack:Identifiable,Sendable {
        let id,name,detail:String
        let result:DanmakuRuleImport
        func merged(_ existing:String) -> (value:String,added:Int) {
            var rules = DanmakuRules.parse(existing)
            var seen = Set(rules)
            let before = rules.count
            for item in result.rules where seen.insert(item).inserted { rules.append(item) }
            let combined = rules.joined(separator:"\n")
            guard DanmakuRules.parse(combined) == rules else { return (existing,0) }
            return (combined,rules.count-before)
        }
    }
    // CommunityDanmakuPackPolicy.hasNestedQuantifierRisk. Skip escaped
    // punctuation and character classes before looking at nested repeats.
    static func risky(_ raw:String) -> Bool {
        guard raw.utf16.count <= 240 else { return true }
        let bytes = Array(raw.utf8)
        var group:[Bool] = []
        var escaped = false,bracket = false
        func openRepeat(_ index:Int) -> Bool {
            guard index < bytes.count else { return false }
            let ch = bytes[index]
            if ch == 42 || ch == 43 { return true }
            guard ch == 123,let end = bytes[(index+1)...].firstIndex(of:125),
                  let comma = bytes[(index+1)..<end].firstIndex(of:44) else { return false }
            let digits = String(decoding:bytes[(comma+1)..<end],as:UTF8.self).trimmed
            return digits.isEmpty || (Int(digits) ?? 8) >= 8
        }
        for i in bytes.indices {
            let ch = bytes[i]
            if escaped { escaped = false; continue }
            if ch == 92 { escaped = true; continue }
            if bracket { if ch == 93 { bracket = false }; continue }
            if ch == 91 { bracket = true; continue }
            if ch == 40 { group.append(false); continue }
            if ch == 41 {
                let inner = group.popLast() ?? false
                if inner,i+1 < bytes.count,[42,43,63,123].contains(bytes[i+1]) { return true }
                if !group.isEmpty,inner || openRepeat(i+1) { group[group.count-1] = true }
            } else if !group.isEmpty,openRepeat(i) { group[group.count-1] = true }
        }
        return false
    }
    private static func convert(type:Int,body:String) -> String? {
        guard !body.isEmpty,body.rangeOfCharacter(from:.newlines) == nil,!body.contains("\0") else { return nil }
        switch type {
        case 0:
            guard !DanmakuRules.isRegexCandidate(body),!DanmakuRules.isUserCandidate(body),
                  DanmakuRules.splitRule(body) == [body] else { return nil }
            return body
        case 1:
            guard !risky(body),DanmakuRules.expression(body) != nil else { return nil }
            return "regex:"+body
        case 2:
            return (body.utf8.allSatisfy { (48...57).contains($0) } ? "hash:" : "uid:")+body
        default:return nil
        }
    }
    private static func pack(_ object:Wire) -> Pack? {
        let id = object["_id"].text.trimmed
        guard !id.isEmpty,object["filters"].isList else { return nil }
        var result = DanmakuRuleImport()
        var seen = Set<String>()
        for row in object["filters"].list {
            if result.rules.count >= 500 { result.skippedDisabled += 1; continue }
            let body = row["filter"].text.trimmed
            guard !body.isEmpty else { continue }
            guard let type = row["type"].actionCount.intValue,let rule = convert(type:type,body:body) else {
                result.invalid.append(String(body.prefix(100)))
                continue
            }
            if seen.insert(rule).inserted { result.rules.append(rule) }
        }
        return Pack(id:id,name:object["name"].text.trimmed.or(id),
                    detail:String(object["description"].text.prefix(320)),result:result)
    }
    static func read(_ data:Data) throws -> [Pack] {
        guard !data.isEmpty,data.count <= inputLimit,let raw = String(data:data,encoding:.utf8) else {
            throw Failure("请选择不超过 512 KB 的 UTF-8 屏蔽规则文件")
        }
        let text = raw.trimmingCharacters(in:CharacterSet(charactersIn:"\u{FEFF}")).trimmed
        if text.hasPrefix("{") {
            let json = try Wire(data:Data(text.utf8))
            let wrapped = json["data"]
            let objects = wrapped.isList ? wrapped.list : [wrapped.valueMap == nil ? json : wrapped]
            if objects.contains(where:{ $0["filters"].isList }) {
                guard objects.count <= 64 else { throw Failure("单个文件最多可预览 64 个词包") }
                var seen = Set<String>()
                let values = objects.compactMap(pack).filter { seen.insert($0.id).inserted }
                guard !values.isEmpty else { throw Failure("词包缺少标识或规则") }
                return values
            }
        }
        let parsed = DanmakuRules.parseImport(text)
        if let error = parsed.error { throw Failure(error) }
        var safe = DanmakuRuleImport(invalid:parsed.invalid,skippedDisabled:parsed.skippedDisabled)
        for rule in parsed.rules {
            if safe.rules.count >= 500 { safe.skippedDisabled += 1; continue }
            if let body = DanmakuRules.regexBody(rule),risky(body) { safe.invalid.append(rule); continue }
            guard rule.rangeOfCharacter(from:.newlines) == nil else { safe.invalid.append(rule); continue }
            safe.rules.append(rule)
        }
        return [Pack(id:"local",name:"本地屏蔽规则",detail:"",result:safe)]
    }
    static func exportRules(_ raw:String) throws -> Document {
        let rules = DanmakuRules.parse(raw)
        guard !rules.isEmpty else { throw Failure("还没有本地屏蔽规则") }
        guard rules.count <= 500 else { throw Failure("单个词包最多支持 500 条规则") }
        var entries:[[String:Any]] = []
        for rule in rules {
            let type:Int,body:String
            if let pattern = DanmakuRules.regexBody(rule) { type = 1; body = pattern }
            else if let canonical = DanmakuRules.normalizeUserHashRule(rule),let split = canonical.firstIndex(of:":") {
                type = 2; body = String(canonical[canonical.index(after:split)...])
            } else { type = 0; body = rule }
            guard convert(type:type,body:body) != nil else { throw Failure("请先修正无效、过长或高风险的规则") }
            entries.append(["type":type,"filter":body])
        }
        let content:[String:Any] = ["_id":UUID().uuidString,"name":"BiliPai 本地屏蔽规则","filters":entries]
        let bytes = try JSONSerialization.data(withJSONObject:content,options:[.sortedKeys,.prettyPrinted])
        guard bytes.count <= inputLimit else { throw Failure("词包超过 512 KB") }
        return Document(name:"BiliPai-danmaku-rules.json",contents:bytes,count:entries.count)
    }
}
