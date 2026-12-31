// GPL-3.0 · CommandDanmakuPolicy, CommandDanmakuOverlayState, SendDanmakuResponse.
import Foundation
import CoreFoundation
import CoreGraphics

struct CommandDanmaku:Identifiable,Equatable,Sendable {
    enum Kind:Equatable,Sendable { case up,link,attention,text,vote,grade }
    struct Option:Identifiable,Equatable,Sendable {
        // The field sent to doVote is idx/opt_idx, never the option object id.
        // For a grade, the corresponding field is the legal even score.
        let id:Int
        let label:String
    }
    struct Stats:Equatable,Sendable {
        var count:Int?
        var average:Double?
    }
    static let scores = [2,4,6,8,10]
    let id:String
    let kind:Kind
    let title:String
    let start:Int
    let duration:Int
    var attention = 0
    var icon = ""
    var triple:Bool { attention == 1 || attention == 2 }
    static func attentionIcon(_ raw:String) -> String {
        guard raw.utf8.count <= 2048,let url = raw.trimmed.secureURL,
              let host = url.host?.lowercased(),url.user == nil,url.password == nil,
              url.port == nil || url.port == 443,url.scheme == "https",!url.path.isEmpty,
              ["hdslb.com","biliimg.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }) else { return "" }
        return url.absoluteString
    }
    var x = 0.0
    var y = 0.0
    var xRatio:Double?
    var yRatio:Double?
    var bvid = ""
    var ballotID = 0
    var options:[Option] = []
    var selection:Int?
    var stats = Stats()
    // VoteCommandCard loads missing options and, after a vote, live counts.
    // Only remember the displayed percentages for the matching selection.
    struct Poll:Equatable,Sendable {
        let title:String?
        let endTime:Int
        let choices:Set<Int>
        let percentages:[Int:Int]
        func closed(now:Double) -> Bool { endTime > 0 && Double(endTime) <= now }
    }
    var poll:Poll?
    var displayTitle:String { poll?.title ?? title }
    func needsVoteInfo(choices:Set<Int>,receipt:CommandBallots.State?) -> Bool {
        guard kind == .vote,ballotID > 0,receipt == nil || receipt?.choices != nil else { return false }
        return options.isEmpty || (!choices.isEmpty && poll?.choices != choices)
    }
    fileprivate func loadedVote(_ vote:DynamicVote,known:Set<Int>) -> Self? {
        guard kind == .vote,vote.options.count <= 64,
              VideoCommentHeaderPolicy.usable(vote,id:ballotID),
              vote.options.allSatisfy({ $0.index > 0 && $0.index <= Int(Int32.max) && $0.count >= 0 }),
              known.isSubset(of:vote.options.map(\.index)) else { return nil }
        let remote = Set(vote.myVotes)
        // A delayed read must not replace an acknowledged selection.
        guard known.isEmpty || remote.isEmpty || remote == known else { return nil }
        let chosen = known.isEmpty ? remote : known
        var next = self
        if options.isEmpty {
            for option in vote.options {
                guard let value = Self.clean(option.text) else { return nil }
                next.options.append(Option(id:option.index,label:String(value.prefix(90))))
            }
        }
        let total = vote.joinCount > 0 ? Double(vote.joinCount) : vote.options.reduce(0.0) { $0 + Double($1.count) }
        var percentages:[Int:Int] = [:]
        if !chosen.isEmpty,total > 0 {
            for option in vote.options {
                percentages[option.index] = Int((min(1,Double(option.count)/total)*100).rounded())
            }
        }
        next.poll = Poll(title:title == "互动投票" ? Self.clean(vote.title) : nil,
                         endTime:vote.endTime,choices:chosen,percentages:percentages)
        return next
    }
    var ballotKey:String { "\(kind == .grade ? "grade" : "vote")-\(ballotID)" }

    func active(_ ms:Int) -> Bool { ms >= start && ms-start < duration }
    static func time(_ seconds:Double) -> Int? {
        guard seconds >= 0,seconds.isFinite else { return nil }
        return Int(exactly:floor(seconds*1000 + 0.000001))
    }
    func accepts(_ option:Option,now:Double = Date.now.timeIntervalSince1970) -> Bool {
        (kind == .vote || kind == .grade) && ballotID > 0 && selection == nil &&
        poll?.choices.isEmpty != false && poll?.closed(now:now) != true &&
        option.id > 0 && options.contains(option) && (kind != .grade || Self.scores.contains(option.id))
    }

    private static func number(_ row:Wire,_ key:String) -> String? {
        guard let raw = row.valueMap?[key] else { return nil }
        if let text = raw as? String { return text.trimmed }
        guard let n = raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.stringValue
    }
    private static func integer(_ row:Wire,_ key:String) -> Int? {
        guard let raw = number(row,key) else { return nil }
        return Int(raw)
    }
    private static func real(_ row:Wire,_ key:String) -> Double? {
        guard let raw = number(row,key),let n = Double(raw),n.isFinite else { return nil }
        return n
    }
    private static func clean(_ raw:String) -> String? {
        let value = raw.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        let lower = value.lowercased()
        guard !value.isEmpty,!lower.contains("upower_state"),!lower.contains("\"type\":"),
              !lower.contains(".png\""),!value.unicodeScalars.contains(where:{
                  (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value)
              }),value.count <= 32 || value.filter({ ":,\"".contains($0) }).count < 4 else { return nil }
        return String(value.prefix(220))
    }
    private static func readable(_ text:String) -> String? {
        let raw = text.trimmed
        guard raw.hasPrefix("{") || raw.hasPrefix("[") else { return clean(raw) }
        guard let root = try? Wire(data:Data(raw.utf8)) else { return nil }
        let rows = [root,root["data"],root["extra"]] + Array(root.list.prefix(8))
        for key in ["text","content","msg","message","title"] {
            for row in rows {
                if let value = clean(row[key].text) { return value }
            }
        }
        return nil
    }
    private static func object(_ raw:String) -> Wire? {
        guard raw.trimmed.hasPrefix("{"),let row = try? Wire(data:Data(raw.utf8)),
              row.valueMap != nil else { return nil }
        return row
    }
    private static func choices(_ row:Wire,grade:Bool,hasID:Bool) -> [Option] {
        let raw = row["options"].exists ? row["options"] : row["choices"]
        var result:[Option] = []
        var seen = Set<Int>()
        func append(_ index:Int?,_ label:String) {
            guard let index,index > 0,index <= Int(Int32.max),!grade || scores.contains(index),
                  let value = clean(label),seen.insert(index).inserted else { return }
            result.append(Option(id:index,label:String(value.prefix(90))))
        }
        let array = raw.list
        for (offset,element) in array.prefix(64).enumerated() {
            let value = element.valueMap != nil
            let score:Int?
            if value { score = integer(element,"score") }
            else if let rawValues = row.valueMap?[row["options"].exists ? "options" : "choices"] as? [Any],
                    offset < rawValues.count,let raw = rawValues[offset] as? NSNumber,
                    CFGetTypeID(raw) != CFBooleanGetTypeID() { score = Int(raw.stringValue) }
            else { score = nil }
            let explicit = [integer(element,"idx"),integer(element,"opt_idx")].compactMap { $0 }.first { $0 > 0 }
            let label = value ? element.first("title","name","text","label","desc","opt_desc") : element.text
            append(grade ? score : (explicit ?? offset+1),label.trimmed.or(score.map { String($0) } ?? ""))
        }
        if let values = raw.valueMap,!grade {
            for key in values.keys.sorted().prefix(64) {
                let n = Int(key) ?? 0
                append(n > 0 ? n : result.count+1,raw[key].text)
            }
        }
        // Only synthesize the upstream five defaults if the server supplied
        // no option set. Missing or illegal slots in a supplied set stay inert.
        if grade,hasID,array.isEmpty,(raw.valueMap?.isEmpty ?? true) {
            for n in scores { append(n,String(n)) }
        }
        return result
    }
    static func parse(id:String,name:String,content:String,extra:String,progress:Int) -> Self? {
        let command = name.trimmed.uppercased()
        let kind:Kind
        switch command {
        case "UPOWER_STATE","UPGRADE_STATE","PANEL_STATE": return nil
        case "#ATTENTION#": kind = .attention
        case "#UP#": kind = .up
        case "#LINK#": kind = .link
        case "#VOTE#","VIDEO_VOTE_MSG": kind = .vote
        case "#GRADE#","GRADE_MSG","VIDEO_GRADE_MSG": kind = .grade
        default: kind = .text
        }
        let start = max(0,progress)
        let ext = object(extra)
        let row = ext ?? object(content) ?? Wire()
        let length = integer(row,"duration") ?? 0
        let plain = readable(content) ?? readable(extra)
        if kind == .vote || kind == .grade {
            let grade = kind == .grade
            let keys = grade ? ["grade_id","id"] : ["vote_id","id","grade_id"]
            let rawID = keys.lazy.compactMap { integer(row,$0) }.first(where:{ $0 > 0 })
            let ballot = rawID ?? object(content).flatMap { integer($0,"grade_id") } ?? 0
            let choices = Self.choices(row,grade:grade,hasID:ballot > 0)
            let label = grade ? (clean(row.first("msg","title","question")) ?? plain) : clean(row.first("title","question"))
            if ballot > 0 || !choices.isEmpty || label != nil {
                var item = Self(id:id,kind:kind,title:label ?? (grade ? "打分" : "互动投票"),
                                start:start,duration:length > 0 ? length : 8000)
                item.ballotID = max(0,ballot)
                item.options = choices
                if grade {
                    if let score = integer(row,"mid_score"),scores.contains(score) { item.selection = score }
                    if let count = integer(row,"count"),count >= 0 { item.stats.count = count }
                    if let average = real(row,"avg_score"),(0...10).contains(average) { item.stats.average = average }
                } else if let prior = integer(row,"my_vote"),prior > 0 { item.selection = prior }
                return item
            }
        }
        let fallback:Kind = (kind == .vote || kind == .grade) ? .text : kind
        let title = kind == .link ? clean(ext?["title"].text ?? "") : nil
        let hint:String? = kind == .up ? "UP 主提示" : (kind == .attention ? "关注 UP" : nil)
        guard let text = title ?? plain ?? hint else { return nil }
        var item = Self(id:id,kind:fallback,title:text,start:start,
                        duration:kind == .attention && length > 0 ? length : 3000)
        if kind == .link,let ext {
            let bv = ext["bvid"].text.trimmed
            if !bv.isEmpty {
                if bv.utf8.count == 12,bv.prefix(2).lowercased() == "bv",let card = CardVideoID(bv) {
                    item.bvid = card.bvid
                }
            } else if let aid = integer(ext,"aid"),let card = CardVideoID("av\(aid)") {
                item.bvid = card.bvid
            }
        }
        if kind == .attention,let ext {
            item.attention = integer(ext,"type") ?? 0
            item.icon = attentionIcon(ext["icon"].text)
            item.x = real(ext,"posX") ?? 0
            item.y = real(ext,"posY") ?? 0
            if let x = real(ext,"posX_2"),let y = real(ext,"posY_2") {
                item.xRatio = min(1,max(0,x/100))
                item.yRatio = min(1,max(0,y/100))
            }
        }
        return item
    }

    func placement(in box:CGRect,card:CGSize) -> CGPoint {
        let dx = max(0,box.width-card.width),dy = max(0,box.height-card.height)
        func fit(_ space:CGFloat,_ ratio:Double) -> CGFloat {
            let inset = min(12,space/2)
            return inset+(space-2*inset)*CGFloat(ratio)
        }
        if kind == .attention,let xRatio,let yRatio {
            return CGPoint(x:box.minX+fit(dx,xRatio),y:box.minY+fit(dy,yRatio))
        }
        if kind == .grade { return CGPoint(x:box.minX+dx/2,y:box.minY+dy/2) }
        let u = kind == .attention ? max(0,min(0.82,(x-118)/431)) : (kind == .vote ? 0.49 : 0.08)
        let v = kind == .attention ? max(0,min(0.78,(y-82)/211)) : (kind == .vote ? 0.12 : (kind == .link ? 0.18 : 0.10))
        return CGPoint(x:box.minX+min(dx,CGFloat(u)*box.width),y:box.minY+min(dy,CGFloat(v)*box.height))
    }
    // Keep the topmost server position. On smaller iOS viewports, place a
    // covered lower card next to the occupied region whenever it still fits
    // inside that card's own letterbox/control reservation.
    func frame(in box:CGRect,card:CGSize,above:[CGRect]) -> CGRect {
        let original = CGRect(origin:placement(in:box,card:card),size:card)
        var overlap = CGRect.null
        for rect in above where !rect.intersection(original).isEmpty { overlap = overlap.union(rect) }
        guard !overlap.isNull,box.contains(original) else { return original }
        let left = overlap.minX-card.width
        let top = overlap.minY-card.height
        let candidates = [
            CGPoint(x:original.minX,y:top),CGPoint(x:original.minX,y:overlap.maxY),
            CGPoint(x:left,y:original.minY),CGPoint(x:overlap.maxX,y:original.minY),
            CGPoint(x:box.minX,y:box.minY),CGPoint(x:box.maxX-card.width,y:box.minY),
            CGPoint(x:box.minX,y:box.maxY-card.height),CGPoint(x:box.maxX-card.width,y:box.maxY-card.height)
        ]
        var best = original
        var distance = CGFloat.infinity
        for origin in candidates {
            let proposed = CGRect(origin:origin,size:card)
            guard box.contains(proposed),!above.contains(where:{
                let shared = proposed.intersection($0)
                return !shared.isNull && !shared.isEmpty
            }) else { continue }
            let delta = hypot(origin.x-original.minX,origin.y-original.minY)
            if delta < distance { best = proposed; distance = delta }
        }
        return best
    }
    // The same CID can move to another host or get a fresh AVPlayerItem.
    // Only the initial touch must fall inside the card's media time window.
    // An explicit confirmation can take longer than the card stays visible.
    struct Visit:Equatable,Sendable {
        let source:BulletWindow.Source
        let detail,output,input:UUID
        let seek:UInt
        let full,custom:Bool
    }
    struct Contacts:Equatable {
        private(set) var revision = UUID()
        private(set) var held = false
        mutating func begin() -> UUID {
            revision = UUID()
            held = true
            return revision
        }
        mutating func end(_ token:UUID) {
            if token == revision { held = false }
        }
    }
    // PlayerControlRows.piliPlayerBottomControlsHeightDp and VideoPlayerSectionHosts (701).
    // The inline video can be wide inside a portrait window. The window
    // orientation, not the video's aspect ratio, determines the progress gap.
    struct Controls:Equatable {
        let source:BulletWindow.Source
        let surface:CGSize
        let full,landscapeWindow,chapters:Bool

        var initialHeight:Double {
            let gap:Double = !full && !landscapeWindow ? 2 : 7
            return 2 * 12 + 34 + gap + (chapters ? 42 : 14)
        }
        struct Sample:Equatable {
            let layout:Controls
            let height:Double

            // SwiftUI removes chrome when it auto-hides. Keep its measured
            // height only for this exact video, window and chapter layout.
            func retaining(_ previous:Self?) -> Self? {
                if height.isFinite && height > 0 { return self }
                return previous?.layout == layout ? previous : nil
            }
        }
    }
    func viewport(video:CGRect,surface:CGSize,bottom:Double) -> CGRect {
        let surfaceRect = CGRect(origin:.zero,size:surface)
        let valid = !video.isEmpty && !video.isInfinite && video.intersects(surfaceRect)
        let rect = valid ? video.intersection(surfaceRect) : surfaceRect
        guard bottom.isFinite else { return rect }
        let overlap = max(0,CGFloat(bottom)-max(0,surface.height-rect.maxY))
        guard overlap < rect.height else { return .zero }
        if kind == .vote { return rect }
        return CGRect(x:rect.minX,y:rect.minY,width:rect.width,height:rect.height-overlap)
    }
}

// VideoPlayerSectionHosts and VideoCommentVoteCard can present the same
// dynamic poll. Keep only in-memory receipts for this login. Grades have
// their own ID space and are scoped to the video part they were posted on.
struct CommandBallots {
    struct Unconfirmed:LocalizedError {
        var errorDescription:String? { "未收到明确回执，请查询结果，暂勿重复提交" }
    }
    struct Key:Hashable {
        let scope:HistoryScope
        let id,aid,cid:Int
        var grade:Bool { cid > 0 }
        init?(scope:HistoryScope,vote:Int) {
            guard scope.primary > 0,vote > 0 else { return nil }
            self.scope = scope
            id = vote
            aid = 0
            cid = 0
        }
        init?(_ card:CommandDanmaku,source:BulletWindow.Source) {
            guard let scope = source.scope,scope.primary > 0,card.ballotID > 0,
                  source.aid > 0,source.cid > 0,!source.offline,
                  card.kind == .vote || card.kind == .grade else { return nil }
            self.scope = scope
            id = card.ballotID
            aid = card.kind == .grade ? source.aid : 0
            cid = card.kind == .grade ? source.cid : 0
        }
    }
    enum State:Equatable {
        case sending(UUID),unknown,reading(UUID),confirmed(Set<Int>)
        var choices:Set<Int>? {
            if case .confirmed(let results) = self { return results }
            return nil
        }
        var busy:Bool {
            switch self {
            case .sending,.reading: return true
            case .unknown,.confirmed: return false
            }
        }
    }
    private var entries:[Key:State] = [:]
    func state(_ key:Key?) -> State? { key.flatMap { entries[$0] } }
    mutating func begin(_ key:Key,reading:Bool = false) -> UUID? {
        if reading {
            guard entries[key] == .unknown else { return nil }
        } else if entries[key] != nil { return nil }
        let token = UUID()
        entries[key] = reading ? .reading(token) : .sending(token)
        return token
    }
    // Only a definitive refusal or a failure before submitting releases a
    // POST. Missing data from a subsequent GET never proves non-delivery.
    @discardableResult mutating func finish(_ key:Key,token:UUID,choices:Set<Int>? = nil,
                                           rejected:Bool = false) -> Bool {
        guard entries[key] == .sending(token) || entries[key] == .reading(token) else { return false }
        if let choices,!choices.isEmpty,choices.allSatisfy({ $0 >= 0 }),
           !key.grade || (choices.count == 1 && choices.isSubset(of:CommandDanmaku.scores)) {
            entries[key] = .confirmed(choices)
        } else if rejected,entries[key] == .sending(token) {
            entries.removeValue(forKey:key)
        } else {
            entries[key] = .unknown
        }
        return true
    }
}

struct CommandDanmakuSession {
    typealias Item = CommandDanmaku
    private(set) var source:BulletWindow.Source?
    private(set) var items:[Item] = []
    private var dismissed = Set<String>()
    private var selections:[String:Int] = [:]
    private var restored:[String:Int] = [:]
    private var readVotes:[String:Set<Int>] = [:]
    private var stats:[String:Item.Stats] = [:]
    private var pending = Set<String>()

    mutating func install(_ rows:[Item],for identity:BulletWindow.Source) {
        if source != identity { self = Self() }
        source = identity
        items = rows
        // One ballot can be pinned at several times, with the server's
        // personal selection included in just one command. Closing that
        // particular card must not re-enable another copy of the ballot.
        for row in rows where row.ballotID > 0 {
            guard let choice = row.selection,choice > 0,
                  row.kind == .vote || (row.kind == .grade && Item.scores.contains(choice)) else { continue }
            restored[row.ballotKey] = choice
        }
    }
    func active(at seconds:Double) -> [Item] {
        guard let ms = Item.time(seconds) else { return [] }
        return items.filter { !dismissed.contains($0.id) && $0.active(ms) }
    }
    func contains(_ item:Item) -> Bool { !dismissed.contains(item.id) && items.contains(item) }
    func allows(_ item:Item,from visit:Item.Visit,current:Item.Visit?,touchAt seconds:Double? = nil) -> Bool {
        guard visit == current,visit.source == source,contains(item) else { return false }
        guard let seconds else { return true }
        guard let ms = Item.time(seconds) else { return false }
        return item.active(ms)
    }
    mutating func close(_ item:Item) { dismissed.insert(item.id) }
    func selected(_ item:Item) -> Int? {
        selections[item.ballotKey] ?? readVotes[item.ballotKey]?.min() ?? item.selection ?? restored[item.ballotKey]
    }
    func choices(_ item:Item,receipt:CommandBallots.State?) -> Set<Int> {
        if let results = receipt?.choices { return results }
        if let observed = readVotes[item.ballotKey] { return observed }
        if let result = selected(item) { return [result] }
        return []
    }
    mutating func applyVote(_ value:DynamicVote,to item:Item,receipt:CommandBallots.State?) -> Bool {
        let known = choices(item,receipt:receipt)
        guard !waiting(item),!dismissed.contains(item.id),let index = items.firstIndex(of:item),
              item.needsVoteInfo(choices:known,receipt:receipt),
              let updated = item.loadedVote(value,known:known) else { return false }
        items[index] = updated
        if let picked = updated.poll?.choices,!picked.isEmpty { readVotes[item.ballotKey] = picked }
        return true
    }
    func summary(_ item:Item) -> Item.Stats { stats[item.ballotKey] ?? item.stats }
    static func gradeReceipt(_ item:Item,from rows:[Item]) -> Item? {
        guard item.kind == .grade,item.ballotID > 0 else { return nil }
        let matching = rows.filter { $0.kind == .grade && $0.ballotID == item.ballotID && $0.selection != nil }
        guard let first = matching.first,let score = first.selection,Item.scores.contains(score),
              matching.allSatisfy({ $0.selection == score }) else { return nil }
        return first
    }
    mutating func acceptGrade(_ item:Item,from rows:[Item]) {
        guard contains(item),let result = Self.gradeReceipt(item,from:rows),let score = result.selection else { return }
        selections[item.ballotKey] = score
        stats[item.ballotKey] = result.stats
    }
    func waiting(_ item:Item) -> Bool { pending.contains(item.ballotKey) }
    mutating func begin(_ item:Item,_ option:Item.Option) -> Bool {
        guard contains(item),selected(item) == nil,item.accepts(option) else { return false }
        return pending.insert(item.ballotKey).inserted
    }
    mutating func finish(_ item:Item,accepted:Item.Option?) {
        // A ballot accepted just before closing may arrive afterwards.
        guard pending.remove(item.ballotKey) != nil,let option = accepted,item.accepts(option,now:0) else { return }
        selections[item.ballotKey] = option.id
        if item.kind == .grade { stats[item.ballotKey] = Item.Stats() }
    }
    mutating func refresh(_ item:Item,from rows:[Item]) -> Bool {
        guard item.kind == .grade,let score = selections[item.ballotKey],
              let fresh = rows.first(where:{ $0.kind == .grade && $0.ballotID == item.ballotID }),
              fresh.selection == nil || fresh.selection == score else { return false }
        stats[item.ballotKey] = fresh.stats
        return fresh.stats.count != nil || fresh.stats.average != nil
    }
}
