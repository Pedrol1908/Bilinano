// GPL-3.0 · InteractiveVideoVariablePolicy and InteractiveVideoChoicePolicy.
// Parse only the arithmetic and boolean grammar used by BiliPai stories.
import Foundation

struct StoryExpression {
    private let input:[UInt8]
    private let variables:[String:Double]
    private let arithmeticOnly:Bool
    private var index = 0
    private init(_ value:String, _ variables:[String:Double], arithmeticOnly:Bool) {
        self.input = Array(value.utf8)
        self.variables = variables
        self.arithmeticOnly = arithmeticOnly
    }
    private static let operators:[(String,Int)] = [
        ("||",1),("&&",2),("==",3),("!=",3),(">=",3),("<=",3),(">",3),("<",3),
        ("+",4),("-",4),("*",5),("/",5)
    ]

    private mutating func space() {
        while index < input.count, [9,10,13,32].contains(input[index]) { index += 1 }
    }
    private static func digit(_ b:UInt8) -> Bool { (48...57).contains(b) }
    private static func variable(_ b:UInt8) -> Bool {
        digit(b) || (65...90).contains(b) || (97...122).contains(b) || b == 95
    }

    private mutating func primary(_ depth:Int) -> Double? {
        space()
        guard depth <= 48, index < input.count else { return nil }
        let token = input[index]
        if token == 43 || token == 45 {
            index += 1
            guard let number = primary(depth+1) else { return nil }
            return token == 45 ? -number : number
        }
        if token == 40 {
            index += 1
            guard let value = expression(1,depth+1) else { return nil }
            space()
            guard index < input.count, input[index] == 41 else { return nil }
            index += 1
            return value
        }
        if token == 36 {
            index += 1
            let begin = index
            while index < input.count, Self.variable(input[index]) { index += 1 }
            guard index > begin else { return nil }
            return variables[String(decoding:input[begin..<index],as:UTF8.self)] ?? 0
        }
        let begin = index
        while index < input.count, Self.digit(input[index]) || input[index] == 46 { index += 1 }
        guard index > begin, let n = Double(String(decoding:input[begin..<index],as:UTF8.self)), n.isFinite else { return nil }
        return n
    }

    private mutating func expression(_ rank:Int,_ depth:Int) -> Double? {
        guard var left = primary(depth) else { return nil }
        while true {
            space()
            guard index < input.count, let (op,level) = Self.operators.first(where:{ input[index...].starts(with:$0.0.utf8) }),
                  level >= rank else { return left }
            if arithmeticOnly && level < 4 { return nil }
            index += op.utf8.count
            guard let right = expression(level+1,depth+1) else { return nil }
            switch op {
            case "+": left += right
            case "-": left -= right
            case "*": left *= right
            case "/": left = right == 0 ? 0 : left / right
            case ">=": left = left >= right ? 1 : 0
            case "<=": left = left <= right ? 1 : 0
            case ">": left = left > right ? 1 : 0
            case "<": left = left < right ? 1 : 0
            case "==": left = left == right ? 1 : 0
            case "!=": left = left != right ? 1 : 0
            case "&&": left = left != 0 && right != 0 ? 1 : 0
            case "||": left = left != 0 || right != 0 ? 1 : 0
            default: return nil
            }
            guard left.isFinite else { return nil }
        }
    }

    private mutating func value() -> Double? {
        guard let n = expression(1,0),index == input.count,n.isFinite else { return nil }
        return n
    }
    static func allows(_ raw:String, _ variables:[String:Double]) -> Bool {
        guard raw.utf8.count <= 4096 else { return true }
        let value = raw.trimmed
        if value.isEmpty || value.lowercased() == "true" { return true }
        if value.lowercased() == "false" { return false }
        var parser = Self(value, variables, arithmeticOnly:false)
        return (parser.value() ?? 1) != 0
    }
    static func apply(_ action:String,to variables:inout [String:Double]) {
        guard action.utf8.count <= 8192 else { return }
        for line in action.split(separator:";") {
            let pair = line.split(separator:"=",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count == 2 else { continue }
            let target = String(pair[0]).trimmed
            guard target.hasPrefix("$"), (2...129).contains(target.utf8.count),
                  target.utf8.dropFirst().allSatisfy(variable) else { continue }
            let name = String(target.dropFirst())
            guard variables.count < 1024 || variables[name] != nil else { continue }
            var parser = Self(String(pair[1]),variables,arithmeticOnly:true)
            if let result = parser.value() { variables[name] = result }
        }
    }
}

struct StoryChoice: Identifiable, Sendable, Equatable {
    let id:Int
    let edge:Int
    let cid:Int
    let title:String
    let isDefault:Bool
    let nativeAction:String
    let x,y,alignment:Int

    init?(_ row:Wire, index:Int, current:Int, variables:[String:Double]) {
        guard !row["is_hidden"].yes, StoryExpression.allows(row["condition"].text,variables) else { return nil }
        let tokens = row["platform_action"].text.split(whereSeparator:\.isWhitespace)
        var jumpEdge = 0, jumpCID = 0
        if tokens.count >= 3, tokens[0].uppercased() == "JUMP", let e = Int(tokens[1]), let c = Int(tokens[2]) {
            jumpEdge = e
            jumpCID = c
        }
        id = index
        edge = row["id"].int > 0 ? row["id"].int : jumpEdge
        cid = row["cid"].int > 0 ? row["cid"].int : (jumpCID > 0 ? jumpCID : current)
        guard edge > 0, cid > 0 else { return nil }
        title = row["option"].text.trimmed.or("继续")
        isDefault = row["is_default"].yes
        nativeAction = row["native_action"].text
        x = row["x"].int
        y = row["y"].int
        alignment = row["text_align"].int
    }
}

struct StoryQuestion: Identifiable, Sendable {
    let id = UUID()
    let title:String
    // A negative start_time_r is an end event, never an offset of zero.
    let trigger:Double?
    let countdown:Double?
    let pause:Bool
    let width,height:Int
    let coordinates:Bool
    let choices:[StoryChoice]
    var preferred:StoryChoice? { choices.first(where:\.isDefault) ?? choices.first }
    init?(_ data:Wire, dimension:Wire, start:Double, current:Int, variables:[String:Double]) {
        let visible = data["choices"].list.enumerated().compactMap { i,row in
            StoryChoice(row,index:i,current:current,variables:variables)
        }
        guard !visible.isEmpty else { return nil }
        title = data["title"].text.trimmed.or("剧情分支")
        let offset = data["start_time_r"].int
        trigger = offset < 0 ? nil : max(0,(start * 1000).rounded() + Double(offset)) / 1000
        countdown = data["duration"].int > 0 ? Double(data["duration"].int) / 1000 : nil
        pause = data["pause_video"].yes
        width = dimension["width"].int
        height = dimension["height"].int
        coordinates = data["type"].int == 2 && width > 0 && height > 0 && visible.allSatisfy { $0.x > 0 && $0.y > 0 }
        choices = visible
    }
}

// VideoPlaybackViewModel. Retain an actual end event if the graph
// arrives late. Seeking near the end or pausing is not an end event.
struct StoryPresentation:Sendable {
    private(set) var ended = false
    private var shown:UUID?
    mutating func didShow(_ question:StoryQuestion) { shown = question.id }
    mutating func didEnd(visible:UUID?) {
        guard !ended else { return }
        ended = true
        // Dismissing a timed prompt does not discard the pending choice.
        // At completion offer it once more, without restarting an open timer.
        shown = visible
    }
    mutating func replay() {
        if ended { self = Self() }
    }
    func allows(_ question:StoryQuestion,position:Double,automatic:Bool) -> Bool {
        if automatic && shown == question.id { return false }
        if ended { return true }
        guard position.isFinite,let trigger = question.trigger else { return false }
        return position >= trigger
    }
}

// The SwiftUI host measures text at the current Dynamic Type size.
// Apply the same 16-point column and 10-point row spacing as the upstream flow.
struct StoryChoiceRows {
    let size:CGSize
    let frames:[CGRect]
    init(_ sizes:[CGSize],width proposed:CGFloat?) {
        let natural = sizes.reduce(CGFloat.zero) { $0 + $1.width } + CGFloat(max(0,sizes.count - 1)) * 16
        let available = max(0,proposed ?? natural)
        let width = available.isFinite ? available : natural
        var result:[CGRect] = []
        var y:CGFloat = 0
        var first = 0
        while first < sizes.count {
            var end = first
            var used:CGFloat = 0
            var height:CGFloat = 0
            while end < sizes.count {
                let next = used + (end == first ? 0 : 16) + min(width,sizes[end].width)
                if next > width && end > first { break }
                used = next
                height = max(height,sizes[end].height)
                end += 1
            }
            var x = (width - used)/2
            for i in first..<end {
                let item = sizes[i]
                result.append(CGRect(x:x,y:y+(height-item.height)/2,width:min(width,item.width),height:item.height))
                x += min(width,item.width) + 16
            }
            y += height + (end == sizes.count ? 0 : 10)
            first = end
        }
        frames = result
        size = CGSize(width:width,height:y)
    }
}

struct StoryGraph: Sendable {
    let version:Int
    private(set) var edge = 0
    private(set) var start:Double = 0
    private(set) var variables:[String:Double] = [:]
    private var starts:[Int:Double] = [:]
    private(set) var question:StoryQuestion?

    init(version:Int) { self.version = version }

    // Only same-file edges seek along the old timeline. A new CID
    // starts its own media clock at zero even if the graph caches an offset.
    func playbackPosition(from current:Int,to target:Int) -> Double {
        current == target ? start : 0
    }

    func params(bv:String,edge target:Int?) -> [String:String] {
        var query = ["bvid":bv,"graph_version":String(version)]
        if let target, target > 0 { query["edge_id"] = String(target) }
        return query
    }

    // Work on a copy. A failed edge or media request must not apply a choice twice.
    func reading(_ data:Wire, cid:Int, via choice:StoryChoice? = nil) throws -> StoryGraph {
        guard version > 0, cid > 0, data.valueMap != nil,
              data["edge_id"].int > 0 || data["is_leaf"].yes || data["edges"].exists else {
            throw Failure("互动分支数据不完整")
        }
        var next = self
        if let choice {
            guard choice.cid == cid, question?.choices.contains(choice) == true else { throw Failure("剧情选项已失效") }
            StoryExpression.apply(choice.nativeAction,to:&next.variables)
            next.edge = choice.edge
        }
        if data["edge_id"].int > 0 { next.edge = data["edge_id"].int }
        for field in data["hidden_vars"].list.prefix(1024) {
            let key = field["id_v2"].text.trimmed.or(field["id"].text.trimmed)
            guard !key.isEmpty, key.utf8.count <= 128, field["value"].real.isFinite,
                  next.variables.count < 1024 || next.variables[key] != nil else { continue }
            next.variables[key] = field["value"].real
        }
        let story = data["story_list"].list
        var current:Double?
        for node in story where node["start_pos"].int >= 0 {
            let time = Double(node["start_pos"].int) / 1000
            let key = node["edge_id"].int
            if current == nil, node["is_current"].yes { current = time }
            if key > 0, next.starts.count < 4096 || next.starts[key] != nil { next.starts[key] = time }
        }
        next.start = current ?? next.starts[next.edge] ?? 0
        next.question = nil
        if !data["is_leaf"].yes {
            let edges = data["edges"]
            for row in edges["questions"].list {
                if let panel = StoryQuestion(row,dimension:edges["dimension"],start:next.start,current:cid,variables:next.variables) {
                    next.question = panel
                    break
                }
            }
        }
        return next
    }
}
