// GPL-3.0 · IntroReadingPosition.kt and RelatedReadingPosition.kt.
// TextKit and Compose both describe line starts in UTF-16. Only the character
// and the clipped distance survive a reflow. The old layout never does.
import Foundation
import CoreGraphics

// AppDisplayPolicy and VideoCommentAppearance. The long-form preference
// multiplies the current Dynamic Type size, never replaces it. Author names,
// metadata and action counts continue to use their own text roles.
enum VideoReadingPolicy {
    static let sizeKey = "app_reading_font_size_preset"
    static let spacingKey = "app_line_height_preset"
    enum Size:Int,CaseIterable,Sendable {
        case follow,large,larger,extraLarge
        var multiplier:CGFloat { [1,1.12,1.25,1.40][rawValue] }
        var label:String { ["跟随全局","偏大","更大","超大"][rawValue] }
    }
    enum Spacing:Int,CaseIterable,Sendable {
        case compact,standard,comfortable,relaxed
        var multiplier:CGFloat { [0.92,1,1.15,1.30][rawValue] }
        var label:String { ["紧凑","标准","舒适","宽松"][rawValue] }
    }
    enum Role:Sendable { case comment,introduction }
    struct Metrics:Equatable,Sendable {
        let points,height:CGFloat
        init(base:CGFloat,size:Int,spacing:Int,role:Role) {
            let scale = (Size(rawValue:size) ?? .follow).multiplier
            let leading = (Spacing(rawValue:spacing) ?? .standard).multiplier
            let safe = base.isFinite && base > 0 && base < 10_000 ? base : 15
            points = safe * scale
            // bodyMedium is 15/20 in Type.kt. ReplyMessageText uses 1.5 em.
            height = points * (role == .comment ? 1.5 : 20.0/15.0) * leading
        }
        func extraLeading(natural:CGFloat) -> CGFloat {
            guard natural.isFinite,natural > 0 else { return 0 }
            return max(0,height-natural)
        }
    }
}

struct DetailReadingScope:Hashable,Sendable {
    let video:String
    let session:UUID
}

// A recommendation arriving after the first drag must not start a new layout
// handoff. Only a new host, layout, tab or media identity starts another lease.
struct DetailScrollLease {
    private(set) var owner:UUID?
    private var touched = false
    private var ready = false
    mutating func attach(_ id:UUID) {
        owner = id
        ready = false
        touched = false
    }
    func owns(_ id:UUID?) -> Bool { id != nil && owner == id }
    mutating func touch(_ id:UUID?) {
        if owns(id) { touched = true }
    }
    mutating func mounted(_ id:UUID) {
        if owns(id) { ready = true }
    }
    func canRestore(_ id:UUID?) -> Bool { owns(id) && ready && !touched }
    mutating func detach(_ id:UUID?) {
        if owns(id) { self = Self() }
    }
}

struct IntroExpansion {
    private var scope:DetailReadingScope?
    private var choice:Bool?
    func value(_ current:DetailReadingScope) -> Bool? { scope == current ? choice : nil }
    mutating func select(_ current:DetailReadingScope) {
        if scope != current { scope = current; choice = nil }
    }
    mutating func set(_ next:Bool?,for current:DetailReadingScope) {
        scope = current
        choice = next
    }
}

struct IntroTextLayout:Equatable,Sendable {
    struct Line:Equatable,Sendable {
        let character:Int
        let y:Double
    }
    let text:String
    let width:Double
    let lines:[Line]
    func matches(_ frame:CGRect) -> Bool {
        width.isFinite && width > 0 && abs(width-Double(frame.width)) < 1 && !lines.isEmpty
    }
}

struct DetailReadingFrames:Equatable,Sendable {
    var title:CGRect?
    var body:CGRect?
    var layout:IntroTextLayout?
    var rows:[String:CGRect] = [:]
    var owner:UUID?
    func assigned(to id:UUID) -> Self {
        var copy = self
        copy.owner = id
        return copy
    }
    mutating func merge(_ other:Self) {
        guard owner == nil || other.owner == owner else { return }
        if owner == nil { owner = other.owner }
        if let title = other.title { self.title = title }
        if let body = other.body { self.body = body; layout = other.layout }
        if !other.rows.isEmpty { rows.merge(other.rows) { _,latest in latest } }
    }
}

struct DetailReadingPosition {
    enum Anchor:Equatable {
        case title(Double)
        case line(text:String,character:Int,clipped:Double)
        case related(key:String,clipped:Double)
        case offset(Double)
    }
    enum Move:Equatable {
        case wait, mount(String), place(Double), discard
    }
    private(set) var scope:DetailReadingScope?
    private(set) var anchor:Anchor?

    mutating func select(_ current:DetailReadingScope) {
        if current != scope { scope = current; anchor = nil }
    }
    mutating func collapse(_ current:DetailReadingScope) {
        if scope == current,case .line? = anchor { anchor = nil }
    }
    mutating func selectRow(_ key:String,y:Double,frame:CGRect,current:DetailReadingScope) {
        guard current == scope,!key.isEmpty,y.isFinite,y >= 0,frame.minY.isFinite,frame.height > 0 else { return }
        anchor = .related(key:key,clipped:y-Double(frame.minY))
    }
    mutating func record(_ y:Double,current:DetailReadingScope,frames:DetailReadingFrames,keys:[String]) {
        guard scope == current,y.isFinite,y >= 0 else { return }
        if let frame = frames.body,y >= Double(frame.minY),y < Double(frame.maxY),
           let layout = frames.layout,layout.matches(frame) {
            let depth = y-Double(frame.minY)
            if let line = layout.lines.last(where:{ $0.y <= depth }),line.character >= 0 {
                anchor = .line(text:layout.text,character:line.character,clipped:depth-line.y)
                return
            }
        }
        for key in keys where !key.isEmpty {
            guard let row = frames.rows[key],row.height > 0 else { continue }
            let relative = y-Double(row.minY)
            if relative >= -8 && relative < Double(row.height) {
                anchor = .related(key:key,clipped:relative)
                return
            }
        }
        if let title = frames.title,y >= Double(title.minY),y < Double(frames.body?.minY ?? title.maxY) {
            anchor = .title(y-Double(title.minY))
        } else {
            anchor = .offset(y)
        }
    }
    func target(_ current:DetailReadingScope,frames:DetailReadingFrames,keys:[String],
                expanded:Bool,ready:Bool,failed:Bool) -> Move {
        guard current == scope,let anchor else { return .discard }
        guard ready,!failed else { return .wait }
        switch anchor {
        case .offset(let y): return .place(y)
        case .title(let depth):
            guard let title = frames.title else { return .wait }
            let limit = Double(frames.body?.minY ?? title.maxY)
            return .place(max(0,min(Double(title.minY)+depth,limit-1)))
        case .line(let text,let character,let clipped):
            guard expanded else { return .discard }
            guard let body = frames.body,let layout = frames.layout,layout.matches(body),
                  text == layout.text,let index = layout.lines.lastIndex(where:{ $0.character <= character }) else {
                return .wait
            }
            let top = layout.lines[index].y
            let next = index+1 < layout.lines.count ? layout.lines[index+1].y : Double(body.height)
            return .place(max(0,Double(body.minY)+top+min(clipped,max(0,next-top-1))))
        case .related(let key,let clipped):
            guard keys.contains(key) else { return .wait }
            guard let row = frames.rows[key],row.height > 0 else { return .mount(key) }
            return .place(max(0,Double(row.minY)+min(clipped,Double(row.height)-1)))
        }
    }
}
