// GPL-3.0 · Native port of comment-formatter.bpx.js and BpxComposerPolicy.
import Foundation

enum BpxCommentFormatterPolicy {
    static let key = "bpxCommentFormatter"
    static let identifier = "demo.composer.comment_formatter"
    static let maxLength = 1000
    static let maxUndo = 16
    static let warning = "【剧透预警】"
    static let tooLong = "排版后的草稿超过 1000 字上限，请缩短后重试。"

    // The four built-in smart_tools keys, in manifest order. No script sees a draft.
    enum Action:String,CaseIterable {
        case formatTimeline,wrapSpoiler,cleanText,undo
        var label:String {
            switch self {
            case .formatTimeline:return "时间轴排版"
            case .wrapSpoiler:return "加剧透预警"
            case .cleanText:return "清理多余标点"
            case .undo:return "撤销"
            }
        }
        var hint:String {
            switch self {
            case .formatTimeline:return "将行内时间点整理为换行目录"
            case .wrapSpoiler:return "为当前草稿加上剧透预警头"
            case .cleanText:return "合并重复空格与感叹号、问号"
            case .undo:return "撤销上一步排版修改"
            }
        }
    }

    // Kotlin TextFieldValue and the mention picker both use UTF-16 offsets.
    // Reject a stale range rather than splitting a surrogate or a grapheme.
    struct Draft:Equatable {
        let text:String
        let selection:NSRange
        init?(_ text:String,selection:NSRange? = nil) {
            let count = text.utf16.count
            guard count <= maxLength else { return nil }
            let range = selection ?? NSRange(location:count,length:0)
            guard range.location >= 0,range.location <= count,range.length >= 0,
                  range.length <= count-range.location,let indices = Range(range,in:text),
                  indices.lowerBound == text.endIndex || text.indices.contains(indices.lowerBound),
                  indices.upperBound == text.endIndex || text.indices.contains(indices.upperBound) else { return nil }
            self.text = text
            self.selection = range
        }
        // Even canonically equivalent Unicode strings can have different offsets.
        func matches(_ other:String) -> Bool { text.utf8.elementsEqual(other.utf8) }
        static func == (lhs:Self,rhs:Self) -> Bool {
            lhs.selection == rhs.selection && lhs.matches(rhs.text)
        }
    }

    struct Preview {
        let replacement:Draft?
        let message:String
        fileprivate init(_ message:String,edit:Draft? = nil) {
            self.message = message
            self.replacement = edit
        }
    }

    // ECMAScript trim and \s include the BOM but exclude U+0085. JS \d in the
    // source only matches ASCII digits. Do not reinterpret or validate timestamps.
    private static let spaces = CharacterSet(charactersIn:
        "\u{9}\u{A}\u{B}\u{C}\u{D}\u{20}\u{A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")
    private static let timeline = #"[\p{Zs}\u0009-\u000D\u2028\u2029\uFEFF]+(?=[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?)"#

    static func preview(_ action:Action,draft:Draft,undo:Draft? = nil) -> Preview {
        let trimmed = draft.text.trimmingCharacters(in:spaces)
        func replace(_ result:String,_ message:String,cursor:Int? = nil) -> Preview {
            let range = cursor.map { NSRange(location:$0,length:0) }
            guard let edit = Draft(result,selection:range) else { return Preview(tooLong) }
            return Preview(message,edit:edit)
        }
        switch action {
        case .formatTimeline:
            guard !trimmed.isEmpty else { return Preview("先输入包含时间点（如 1:20 开头 3:05 反转）的草稿再点排版") }
            let result = trimmed.replacingOccurrences(of:timeline,with:"\n",options:.regularExpression)
                .replacingOccurrences(of:#"\n{3,}"#,with:"\n\n",options:.regularExpression)
            guard result != trimmed else { return Preview("未检测到需要换行整理的时间点") }
            return replace(result,"已整理为时间轴目录")
        case .wrapSpoiler:
            let header = warning + "\n"
            if trimmed.isEmpty {
                guard let range = Range(draft.selection,in:draft.text) else { return Preview("选区已变化，请重新选择。") }
                return replace(draft.text.replacingCharacters(in:range,with:header),"已插入剧透预警头",
                               cursor:draft.selection.location + header.utf16.count)
            }
            guard !trimmed.hasPrefix(warning) else { return Preview("草稿已包含剧透预警") }
            return replace(header + trimmed,"已添加剧透预警头")
        case .cleanText:
            guard !trimmed.isEmpty else { return Preview("草稿为空") }
            let result = trimmed
                .replacingOccurrences(of:#"[ \t]{2,}"#,with:" ",options:.regularExpression)
                .replacingOccurrences(of:"！{3,}",with:"！！",options:.regularExpression)
                .replacingOccurrences(of:"!{3,}",with:"!!",options:.regularExpression)
                .replacingOccurrences(of:"？{3,}",with:"？？",options:.regularExpression)
                .replacingOccurrences(of:#"\?{3,}"#,with:"??",options:.regularExpression)
                .replacingOccurrences(of:#"\n{3,}"#,with:"\n\n",options:.regularExpression)
            guard result != trimmed else { return Preview("未发现多余空格或重复标点") }
            return replace(result,"已清理多余空格与重复标点")
        case .undo:
            guard let undo else { return Preview("没有可以撤销的排版修改") }
            return Preview("已撤销上一步排版修改",edit:undo)
        }
    }

    // Lives only as long as this input field. Never replace manual edits,
    // newly inserted mentions, a published draft or another reply's text.
    struct History {
        typealias Mention = CommentMentionPolicy.Mention
        private struct Step {
            let before,after:Draft
            let previous,current:[Mention]
        }
        private var steps:[Step] = []
        var count:Int { steps.count }
        func undoTarget(_ text:String,mentions:[Mention] = []) -> Draft? {
            guard let last = steps.last,last.after.matches(text),last.current == mentions else { return nil }
            return last.before
        }
        mutating func invalidateIfChanged(_ text:String,mentions:[Mention] = []) {
            if !steps.isEmpty,undoTarget(text,mentions:mentions) == nil { steps.removeAll() }
        }
        mutating func apply(_ action:Action,original:Draft,approved:Draft,current:String) -> Bool {
            guard original.matches(current),
                  preview(action,draft:original,undo:undoTarget(current)).replacement == approved else { return false }
            return applyApproved(original:original,approved:approved,current:current,undo:action == .undo)
        }
        mutating func applyApproved(original:Draft,approved:Draft,current:String,undo:Bool) -> Bool {
            edit(original:original,approved:approved,current:current,mentions:[],undo:undo) != nil
        }
        // CommentInputDialog keeps the picker identities alongside the
        // original TextFieldValue. Extensions only supply text. In particular
        // they cannot turn a typed @name into a notification for that user.
        mutating func edit(original:Draft,approved:Draft,current:String,mentions:[Mention],
                           undo:Bool) -> [Mention]? {
            guard original.matches(current),mentions.allSatisfy({ $0.matches(current) }) else { return nil }
            if undo {
                guard undoTarget(current,mentions:mentions) == approved else { return nil }
                return steps.removeLast().previous
            }
            guard approved != original else { return nil }
            invalidateIfChanged(current,mentions:mentions)
            let updated = CommentMentionPolicy.edited(mentions,before:current,after:approved.text,
                cursor:NSMaxRange(approved.selection))
            steps.append(Step(before:original,after:approved,previous:mentions,current:updated))
            if steps.count > maxUndo { steps.removeFirst(steps.count-maxUndo) }
            return updated
        }
    }
}
