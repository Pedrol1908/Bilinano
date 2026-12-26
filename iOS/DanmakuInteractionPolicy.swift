// GPL-3.0 · DanmakuManager.captureTap, DanmakuClickPolicy, DanmakuClickCapture and DanmakuContextMenu.
import Foundation

// Keep hit testing in canvas coordinates. A tap recognizer may spend several
// frames waiting for a second tap, so only touch-down reads the moving rows.
final class BulletHitMap:@unchecked Sendable {
    struct Hit:Sendable {
        let rect:CGRect
        let row:Bullet
    }
    private struct Capture {
        let id = UUID()
        let hit:Hit
        var confirmed = false
    }
    private let lock = NSLock()
    private var hits:[Hit] = []
    private var visibility:MaskDrawing.Placement?
    private var revision:UUID?
    private var size:CGSize = .zero
    private var time = 0.0
    private var selection:Capture?

    // One canvas owns the map. A late frame or onDisappear from the prior
    // window must neither repopulate nor clear its successor's rectangles.
    private var owner:UUID?
    private var visibleItemCount = 0
    private func resetLocked() {
        hits = []
        visibility = nil
        revision = nil
        selection = nil
        owner = nil
        visibleItemCount = 0
    }
    func replaceWindow(visibleItemCount:Int) -> UUID? {
        lock.withLock {
            resetLocked()
            self.visibleItemCount = visibleItemCount
            guard DanmakuInteractionPolicy.shouldPerformHitTest(visibleItemCount) else { return nil }
            let token = UUID()
            owner = token
            return token
        }
    }
    func clear(owner:UUID? = nil) {
        lock.withLock {
            guard owner == nil || owner == self.owner else { return }
            resetLocked()
        }
    }
    func publish(_ drawn:[Hit],at time:Double,revision:UUID,size:CGSize,owner:UUID? = nil,
                 mask:MaskDrawing.Placement? = nil) {
        lock.withLock {
            guard self.owner == owner,DanmakuInteractionPolicy.shouldPerformHitTest(visibleItemCount) else { return }
            if self.revision != revision || self.size != size { selection = nil }
            visibility = mask
            self.hits = drawn
            self.time = time
            self.revision = revision
            self.size = size
        }
    }
    func capture(_ point:CGPoint,at time:Double,revision:UUID,size:CGSize) -> UUID? {
        lock.withLock {
            guard DanmakuInteractionPolicy.shouldPerformHitTest(visibleItemCount),
                  selection?.confirmed != true else { return nil }
            selection = nil
            guard self.revision == revision,self.size == size,abs(self.time-time) < 0.4,
                  CGRect(origin:.zero,size:size).contains(point),visibility?.allows(point) != false,
                  let hit = hits.last(where:{ $0.rect.contains(point) }) else { return nil }
            let target = Capture(hit:hit)
            selection = target
            return target.id
        }
    }
    func confirm(_ id:UUID,revision:UUID,size:CGSize) -> Bullet? {
        lock.withLock {
            guard let target = selection,target.id == id,!target.confirmed else { return nil }
            guard self.revision == revision,self.size == size else { selection = nil; return nil }
            selection?.confirmed = true
            return target.hit.row
        }
    }
    func frozen(revision:UUID,size:CGSize,owner:UUID? = nil) -> Hit? {
        lock.withLock {
            self.owner == owner && self.revision == revision && self.size == size ? selection?.hit : nil
        }
    }
    func release(_ id:UUID) {
        lock.withLock { if selection?.id == id { selection = nil } }
    }
}

enum DanmakuInteractionPolicy {
    // DanmakuManager counts the entire filtered, merged timeline, including
    // special rows. The few rectangles painted in a frame are not this budget.
    static func shouldPerformHitTest(_ visibleItemCount:Int) -> Bool {
        (0...8_000).contains(visibleItemCount)
    }

    private static let timestamp = try? NSRegularExpression(
        pattern:#"(?<![\d:])(\d{1,2}):(\d{2})(?::(\d{2}))?(?![\d:])"#)

    static func jumpSeconds(_ text:String,duration:Double) -> Int? {
        guard duration.isFinite,duration > 0,
              let match = timestamp?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
        func part(_ index:Int) -> Int? {
            guard let range = Range(match.range(at:index),in:text) else { return nil }
            return Int(text[range])
        }
        guard let first = part(1),let second = part(2),second < 60 else { return nil }
        var seconds = first * 60 + second
        if match.range(at:3).location != NSNotFound {
            guard let third = part(3),third < 60 else { return nil }
            seconds = seconds * 60 + third
        }
        return seconds > 0 && Double(seconds) < duration ? seconds : nil
    }

    // Text came from a public comment. Never interpret it as a regex, a user
    // rule or a comma-delimited list supplied by the viewer. Escape a literal
    // only when it cannot be represented by a single ordinary keyword.
    static func keyword(_ text:String) -> String? {
        let word = text.trimmed
        guard !word.isEmpty else { return nil }
        if !DanmakuRules.isRegexCandidate(word),!DanmakuRules.isUserCandidate(word),
           !word.hasPrefix("["),!word.hasPrefix("{"),DanmakuRules.parse(word) == [word] { return word }
        let escaped = NSRegularExpression.escapedPattern(for:word).unicodeScalars.map { scalar in
            CharacterSet.newlines.contains(scalar) ? "\\x{\(String(scalar.value,radix:16))}" : String(scalar)
        }.joined()
        return DanmakuRules.regexPrefix + escaped
    }

    static func sender(_ row:Bullet,mid:Int) -> String? {
        let hash = row.userID.trimmed
        guard !row.mine(mid),!hash.isEmpty,hash.rangeOfCharacter(from:.newlines) == nil else { return nil }
        let rule = DanmakuRules.appendUserHash("",userHash:hash)
        guard DanmakuRules.matches(content:"",rule:rule,userHash:hash) else { return nil }
        return rule
    }
}
