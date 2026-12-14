// GPL-3.0 · VideoNoteEditorStatePolicy, VideoNoteVisibilityPolicy, VideoNoteSharePolicy,
// VideoNoteEmotionPolicy and AiSummaryNoteDraftPolicy
import Foundation

struct VideoNoteOutlinePart: Equatable, Sendable {
    var seconds: Int
    var content: String
}

struct VideoNoteOutline: Equatable, Sendable {
    var seconds: Int
    var title: String
    var parts: [VideoNoteOutlinePart]

    init(seconds: Int, title: String, parts: [VideoNoteOutlinePart] = []) {
        self.seconds = seconds
        self.title = title
        self.parts = parts
    }
}

enum VideoNoteEditor {
    // hasVideoNoteBodyContent: a timestamp alone already counts as content.
    static func hasBody(_ document: VideoNoteDocument) -> Bool {
        document.blocks.contains { block in
            switch block {
            case .text(let row): return !row.text.trimmed.isEmpty
            case .quote(let row): return !row.text.trimmed.isEmpty
            case .stamp: return true
            }
        }
    }

    // hasUnsavedVideoNoteDraft
    static func hasUnsavedDraft(editor: VideoNoteDocument, saved: VideoNoteDocument?) -> Bool {
        hasBody(editor) && editor != saved
    }

    // resolveVideoNotePrimaryActionLabel
    static func primaryActionLabel(editor: VideoNoteDocument, saved: VideoNoteDocument?) -> String {
        if hasUnsavedDraft(editor: editor, saved: saved) { return "继续编辑" }
        if saved != nil { return "编辑" }
        return "新建"
    }

    // resolveVideoNoteEditableDocument
    static func editableDocument(editor: VideoNoteDocument, saved: VideoNoteDocument?, defaultTitle: String) -> VideoNoteDocument {
        if hasUnsavedDraft(editor: editor, saved: saved) {
            var value = editor
            if value.title.trimmed.isEmpty { value.title = defaultTitle }
            return value
        }
        if let saved { return saved }
        return VideoNoteDocument(title: defaultTitle, blocks: [.text(VideoNoteText(text: ""))])
    }

    // VideoNoteVisibilityPolicy
    static func shouldLoad(enabled: Bool, aid: Int) -> Bool { enabled && aid > 0 }
    static func shouldShowCard(enabled: Bool) -> Bool { enabled }
    static func shouldShowBody(defaultCollapsed: Bool, userExpanded: Bool) -> Bool { !defaultCollapsed || userExpanded }

    // buildVideoNoteShareText
    static func shareText(videoTitle: String, bvid: String, document: VideoNoteDocument, isDraft: Bool = false) -> String {
        let name = document.title.trimmed.isEmpty ? videoTitle : document.title.trimmed
        var lines = [name]
        if isDraft { lines.append("AI 整理草稿，分享前还可以继续改。") }
        lines.append("")
        lines.append(VideoNoteCodec.plainText(document))
        lines.append("")
        lines.append("来自视频：" + videoTitle)
        lines.append("https://www.bilibili.com/video/" + bvid)
        return lines.joined(separator: "\n").trimmed
    }

    // VideoNoteEmotionPolicy
    static func emptyMessage(isLoggedIn: Bool, forbid: Bool) -> String {
        if forbid { return "该视频暂不支持笔记。" }
        if !isLoggedIn { return "登录后可以把这条视频的重点留成笔记。" }
        return "还没有笔记，可以边看边记下时间点。"
    }

    static func saveFeedback(fromSummary: Bool) -> String {
        fromSummary ? "AI 草稿已保存为视频笔记。" : "笔记已保存。"
    }

    static func conflictMessage(hasExisting: Bool) -> String {
        hasExisting
            ? "这条视频已有私有笔记，AI 草稿会追加到当前笔记末尾，保存前仍可修改。"
            : "已根据 AI 总结生成草稿，确认后再保存到笔记。"
    }

    // buildVideoNoteDraftFromAiSummary
    static func draft(title: String, summary: String, outline: [VideoNoteOutline], cid: Int, pageIndex: Int,
                      cidCount: Int, existing: VideoNoteDocument?) -> VideoNoteDocument {
        var blocks: [VideoNoteBlock] = [.text(VideoNoteText(text: "AI 总结\n", bold: true))]
        let text = summary.trimmed
        if !text.isEmpty { blocks.append(.text(VideoNoteText(text: text + "\n\n"))) }
        for item in outline {
            blocks.append(.stamp(VideoNoteStamp(seconds: item.seconds, cid: cid, index: pageIndex,
                                                cidCount: cidCount, label: VideoNote.stamp(item.seconds))))
            blocks.append(.text(VideoNoteText(text: " " + item.title + "\n", bold: true)))
            for part in item.parts {
                blocks.append(.stamp(VideoNoteStamp(seconds: part.seconds, cid: cid, index: pageIndex,
                                                    cidCount: cidCount, label: VideoNote.stamp(part.seconds))))
                blocks.append(.text(VideoNoteText(text: " " + part.content + "\n", list: true)))
            }
            blocks.append(.text(VideoNoteText(text: "\n")))
        }
        if blocks.count == 1 {
            blocks.append(.text(VideoNoteText(text: "这条视频暂时没有可写入的 AI 总结内容。\n")))
        }
        if let existing, !existing.blocks.isEmpty {
            var value = existing
            let banner = VideoNoteText(text: "\n\n来自 AI 总结的草稿，尚未保存：\n", bold: true, highlight: true)
            value.blocks += [.text(banner)] + blocks
            return value
        }
        let name = title.trimmed.isEmpty ? "视频笔记" : title
        return VideoNoteDocument(title: name, blocks: blocks)
    }
}
