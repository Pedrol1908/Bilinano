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

// VideoFreeAiChatController.appendTurnToNoteDraft passes only note blocks,
// never a conversation, a screenshot, cookies or an endpoint configuration.
struct VideoNoteDraftInput:Identifiable,Equatable,Sendable {
    let id:UUID
    let key:FrameNotePolicy.Key
    let cid:Int
    let blocks:[VideoNoteBlock]
    init?(id:UUID,scope:HistoryScope,aid:Int,cid:Int,blocks:[VideoNoteBlock]) {
        guard let key = FrameNotePolicy.Key(scope:scope,aid:aid),cid > 0,
              VideoNoteEditor.hasBody(.init(title:"",blocks:blocks)) else { return nil }
        for case .stamp(let stamp) in blocks {
            guard stamp.cid == cid,stamp.seconds >= 0,stamp.index >= 0,stamp.index < stamp.cidCount else { return nil }
        }
        self.id = id
        self.key = key
        self.cid = cid
        self.blocks = blocks
    }
}

// VideoNoteEditorStatePolicy. Keep the Quill source row of every original
// block separate from its position in the edited document.
struct VideoNoteDraftState:Sendable {
    struct Undo:Sendable {
        let previous:VideoNoteDocument
        let origins:[Int?]
        let fromSummary:Bool
        let tail:[VideoNoteBlock]
        let merged:VideoNoteDocument
    }
    private(set) var origins:[Int?] = []
    private(set) var tokens = Set<UUID>()
    private(set) var undo:Undo?
    // Only the current in-memory draft carries a caret to the next sheet.
    // Do not retain an undo stack, keyboard or playback request in the draft.
    private(set) var resumeSelection:VideoNoteSelection.Bookmark?
    mutating func rememberSelection(_ history:VideoNoteSelection.History,in editor:VideoNoteDocument) {
        guard let bookmark = history.focus ?? resumeSelection else { return }
        resumeSelection = bookmark.restore(in:VideoNoteSelection(editor)) == nil ? nil : bookmark
    }
    var submitted:VideoNoteDocument?
    var removalID:String?
    var awaitingReceipt:Bool { submitted != nil || removalID != nil }
    init(_ editor:VideoNoteDocument? = nil,savedCount:Int = 0) {
        if let editor { origins = editor.blocks.indices.map { $0 < savedCount ? $0 : nil } }
    }
    mutating func addRow() { origins.append(nil) }
    mutating func insertLocal(at index:Int,count:Int) {
        guard index >= 0,index <= origins.count,count == 1 || count == 2 else { return }
        origins.insert(contentsOf:Array(repeating:nil,count:count),at:index)
    }
    mutating func restoreRows(_ state:Self) { origins = state.origins }
    mutating func splitRow(at index:Int,using split:VideoNotePastePolicy.Split) {
        let saved = origins[index]
        var rows = [Int?](repeating:nil,count:split.blocks.count)
        if let owner = split.owner { rows[owner] = saved }
        origins.replaceSubrange(index...index,with:rows)
    }
    mutating func inheritTokens(_ state:Self) { tokens.formUnion(state.tokens) }
    mutating func removeRow(_ index:Int) {
        if origins.indices.contains(index) { origins.remove(at:index) }
    }
    mutating func append(_ incoming:[VideoNoteBlock],token:UUID,to editor:VideoNoteDocument,
                         title:String,banner:String? = nil,fromSummary:Bool) -> VideoNoteDocument? {
        guard !tokens.contains(token),!incoming.isEmpty,origins.count == editor.blocks.count else { return nil }
        let prior = origins
        var merged = editor
        if merged.title.trimmed.isEmpty { merged.title = title.trimmed.or("视频笔记") }
        var tail = incoming
        if VideoNoteEditor.hasBody(editor) {
            if let banner,!banner.isEmpty { tail.insert(.text(.init(text:banner,bold:true,highlight:true)),at:0) }
        } else {
            // A deliberately cleared body must not revive the cloud text.
            merged.blocks = []
            origins = []
        }
        merged.blocks += tail
        origins += Array(repeating:nil,count:tail.count)
        tokens.insert(token)
        undo = Undo(previous:editor,origins:prior,fromSummary:fromSummary,tail:tail,merged:merged)
        return merged
    }
    mutating func restore(_ editor:VideoNoteDocument) -> (document:VideoNoteDocument,fromSummary:Bool)? {
        guard let record = undo else { return nil }
        undo = nil
        let count = record.tail.count
        guard count > 0,editor.blocks.count == origins.count,origins.count >= count,
              origins.suffix(count).allSatisfy({ $0 == nil }),
              editor.blocks.suffix(count).elementsEqual(record.tail) else { return nil }
        if editor == record.merged {
            origins = record.origins
            return (record.previous,record.fromSummary)
        }
        var current = editor
        current.blocks.removeLast(count)
        origins.removeLast(count)
        return (current,record.fromSummary)
    }
    // VideoPlaybackViewModel.loadVideoNote keeps appliedAppendTokens and
    // pendingAppendUndo while refreshing an editor. A verified request owns
    // the submitted prefix only. The remaining rows are still local edits.
    func afterVerifiedSave(baseline:FrameNotePolicy.Baseline,remote:FrameNotePolicy.Baseline,
                           editor:VideoNoteDocument) -> (document:VideoNoteDocument,state:Self)? {
        guard removalID == nil,let saved = remote.saved,submitted == saved,!saved.blocks.isEmpty,
              remote.id != nil,baseline.id == nil || baseline.id == remote.id,
              let clean = try? normalized(editor) else { return nil }
        // One styled text row can expand to several server operations. Do
        // not split a local row across the receipt boundary or guess which
        // original row owns a link, a timestamp or an unknown attribute.
        let sources = clean.document.operations.source
        let count = saved.blocks.count
        guard sources.count >= count else { return nil }
        let boundary = sources[count-1]+1
        guard count == sources.count || sources[count] == boundary else { return nil }
        let prefix = VideoNoteDocument(title:saved.title,blocks:Array(clean.document.blocks.prefix(boundary)))
        guard let encoded = try? baseline.encode(prefix,origins:Array(clean.origins.prefix(boundary))),
              VideoNoteCodec.decode(title:saved.title,content:encoded.content) == saved,
              clean.origins.dropFirst(boundary).allSatisfy({ $0 == nil }) else { return nil }
        let tail = Array(clean.document.blocks.dropFirst(boundary))
        for case .text(let row) in tail where row.continuedSource != nil { return nil }
        // Keep the *unencoded* tail. Encoding it on refresh would add list
        // and quote newlines, flatten local styles and break exact undo.
        let local = VideoNoteDocument(title:editor.title,blocks:saved.blocks + tail)
        var next = Self(local,savedCount:count)
        next.inheritTokens(self)
        if let undo,!undo.tail.isEmpty,tail.count >= undo.tail.count,
           tail.suffix(undo.tail.count).elementsEqual(undo.tail),
           editor.blocks.suffix(undo.tail.count).elementsEqual(undo.tail) {
            var previous = local
            previous.blocks.removeLast(undo.tail.count)
            if editor == undo.merged { previous.title = undo.previous.title }
            next.undo = Undo(previous:previous,origins:Array(next.origins.prefix(previous.blocks.count)),
                             fromSummary:undo.fromSummary,tail:undo.tail,merged:local)
        }
        return (local,next)
    }
    func normalized(_ source:VideoNoteDocument) throws -> (document:VideoNoteDocument,origins:[Int?]) {
        guard source.blocks.count == origins.count else { throw Failure("笔记段落发生变化，请重新打开草稿") }
        var document = VideoNoteDocument(title:source.title,blocks:[])
        var rows:[Int?] = []
        for (i,block) in source.blocks.enumerated() {
            switch block {
            case .text(let row) where row.text.isEmpty:continue
            case .quote(let row) where row.text.trimmed.isEmpty:continue
            default:break
            }
            document.blocks.append(block)
            rows.append(origins[i])
        }
        return (document,rows)
    }
    // Only a pure tail addition can be rebased without replacing an edit
    // in either version. Other conflicts stay local for manual resolution.
    func additions(editor:VideoNoteDocument,initial:VideoNoteDocument) -> [VideoNoteBlock]? {
        guard editor.title == initial.title,editor.blocks.count == origins.count else { return nil }
        let prefix = VideoNoteEditor.hasBody(initial) ? initial.blocks : []
        guard editor.blocks.starts(with:prefix),editor.blocks.count > prefix.count,
              origins.dropFirst(prefix.count).allSatisfy({ $0 == nil }) else { return nil }
        let tail = Array(editor.blocks.dropFirst(prefix.count))
        return VideoNoteEditor.hasBody(.init(title:"",blocks:tail)) ? tail : nil
    }
    static func timedOut(_ error:Error) -> Bool {
        var node:NSError? = error as NSError
        for _ in 0..<8 {
            guard let cause = node else { break }
            if cause.domain == NSURLErrorDomain,cause.code == NSURLErrorTimedOut { return true }
            node = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
    // Only a transport failure offers a first, session-local draft. Access
    // failures, invalid replies and a cancelled account request stay closed.
    static func mayStartOffline(_ error:Error) -> Bool {
        var node:NSError? = error as NSError
        for _ in 0..<8 {
            guard let cause = node else { return false }
            if cause.domain == NSURLErrorDomain {
                return [NSURLErrorNotConnectedToInternet,NSURLErrorNetworkConnectionLost,
                        NSURLErrorTimedOut,NSURLErrorCannotFindHost,NSURLErrorCannotConnectToHost,
                        NSURLErrorDNSLookupFailed,NSURLErrorDataNotAllowed].contains(cause.code)
            }
            node = cause.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

// VideoPlaybackViewModel.loadVideoNote / VideoNoteEditorStatePolicy.afterPrivateNoteDeleted.
// A delete belongs to the exact saved note the user confirmed. A refresh
// only reads its status and must never issue the write again.
extension VideoNoteDraftState {
    // Only a failed read can arm this policy. A save or delete with a
    // missing receipt always waits for the user to inspect the result.
    struct Reconnect:Equatable,Sendable {
        private(set) var connected:Bool?
        private(set) var waiting = false
        private(set) var ready = false
        mutating func readFailed(_ error:Error) {
            waiting = VideoNoteDraftState.mayStartOffline(error)
            ready = false
        }
        mutating func path(_ available:Bool) {
            if !available { ready = false }
            else if connected == false && waiting { ready = true }
            connected = available
        }
        mutating func clear() { waiting = false; ready = false }
        func canRead(active:Bool,unverified:Bool,awaitingReceipt:Bool,busy:Bool) -> Bool {
            waiting && ready && active && unverified && !awaitingReceipt && !busy
        }
    }

    struct Removal:Equatable,Sendable {
        let key:FrameNotePolicy.Key
        let noteID:String
        let baseline:FrameNotePolicy.Baseline
        let editor:VideoNoteDocument
        let origins:[Int?]
        var keepsDraft:Bool { editor != baseline.saved }

        init?(key:FrameNotePolicy.Key,baseline:FrameNotePolicy.Baseline,editor:VideoNoteDocument,
              edits:VideoNoteDraftState) {
            guard let id = baseline.id,!id.isEmpty,baseline.saved != nil,!edits.awaitingReceipt,
                  editor.blocks.count == edits.origins.count else { return nil }
            self.key = key
            noteID = id
            self.baseline = baseline
            self.editor = editor
            origins = edits.origins
        }
    }

    enum Refresh:Equatable,Sendable {
        case removed,stillPresent,current,adopt,conflict
    }

    // Compare the complete Quill operations, including attributes that
    // the editor does not display. Whitespace and key order can differ
    // between a save payload and the next HTTP response.
    static func sameVersion(_ lhs:FrameNotePolicy.Baseline,_ rhs:FrameNotePolicy.Baseline) -> Bool {
        if lhs == rhs { return true }
        guard lhs.id != nil,lhs.id == rhs.id,let saved = lhs.saved,saved == rhs.saved else { return false }
        func canonical(_ raw:String?) -> Data? {
            guard let raw,let ops = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [[String:Any]],
                  ops.count == saved.blocks.count else { return nil }
            return try? JSONSerialization.data(withJSONObject:ops,options:[.sortedKeys])
        }
        guard let previous = canonical(lhs.raw),let next = canonical(rhs.raw) else { return false }
        return previous == next
    }

    func refresh(baseline:FrameNotePolicy.Baseline,remote:FrameNotePolicy.Baseline,
                 editor:VideoNoteDocument,changed:Bool) -> Refresh {
        if let removalID {
            guard baseline.id == removalID,submitted == nil else { return .conflict }
            if remote == .empty { return .removed }
            if Self.sameVersion(baseline,remote) { return .stillPresent }
        } else if Self.sameVersion(baseline,remote) { return .current }
        // A clean offline editor can display the freshly downloaded
        // document. Preserve a distinct local title or deliberate clear.
        if !changed && submitted == nil { return .adopt }
        if (baseline.id == nil || baseline.id == remote.id),editor == remote.saved { return .adopt }
        return .conflict
    }

    static func afterPrivateNoteDeleted(editor:VideoNoteDocument,saved:VideoNoteDocument?) -> VideoNoteDocument? {
        guard let saved,VideoNoteEditor.hasUnsavedDraft(editor:editor,saved:saved,hasLocalEdit:true) else { return nil }
        var draft = editor
        // A split text fragment cannot inherit an operation from the
        // deleted note when it is next saved as a new private note.
        for index in draft.blocks.indices {
            if case .text(var text) = draft.blocks[index] {
                text.continuedSource = nil
                draft.blocks[index] = .text(text)
            }
        }
        return draft
    }
}

// PiliVideoContentActions.buildPiliVideoNoteTimestamp and VideoNoteTimestampChips.
// A tag's label and page index are presentation data. The CID owns the time,
// including when two parts have the same timestamp or the pages are reordered.
enum VideoNotePlayback {
    struct Session:Equatable,Sendable {
        let scope:HistoryScope
        let playback:UUID
        let detail,receiver:UUID?
        let aid:Int
        let bv:String
        let cid:Int
    }
    enum Destination:Equatable,Sendable {
        case current(seconds:Int)
        case part(cid:Int,number:Int,seconds:Int)
    }
    enum Route:Equatable,Sendable {
        case stream,cache,onlineFallback
        var explanation:String {
            switch self {
            case .stream:return "将在线播放，准备期间可以取消。"
            case .cache:return "将打开本机缓存。"
            case .onlineFallback:return "本机缓存不完整或时长不符。确认后将联网播放，原缓存会保留。"
            }
        }
    }
    // A CID can be selected again before the old editor disappears. Only
    // the exact tap that opened the progress panel may cancel that load.
    struct Transfer:Equatable,Sendable {
        let origin:Session
        let token:UUID
        let number:Int
        enum State:Equatable { case preparing,stay,close }
        func state(_ current:Session?,pending:UUID?) -> State {
            guard current == origin else { return .close }
            return token == pending ? .preparing : .stay
        }
        func canRetry(_ retry:VideoPartSwitchPolicy.Retry,current:Session?,stamp:VideoNoteStamp) -> Bool {
            let source = retry.origin
            return origin == current && source.scope == origin.scope && source.visit == origin.playback &&
                source.detail == origin.detail && source.bv == origin.bv && source.cid == origin.cid &&
                origin.receiver == nil && retry.preparation == token && !retry.afterOpening &&
                retry.target == stamp.cid && retry.number == number && retry.jump == stamp.seconds
        }
    }
    static func stamp(cid:Int,pages:[Int],seconds:Int) -> VideoNoteStamp? {
        guard cid > 0 else { return nil }
        let index = pages.firstIndex(of:cid)
        guard pages.isEmpty || (index != nil && pages.lastIndex(of:cid) == index) else { return nil }
        let time = max(0,seconds)
        return VideoNoteStamp(seconds:time,cid:cid,index:index ?? 0,cidCount:max(1,pages.count),
                              label:VideoNote.stamp(time))
    }
    enum Unavailable:String,Error,Equatable {
        case invalid = "此时间点缺少有效的视频编号或播放秒数。"
        case changed = "播放页、设备或分 P 列表已变化，请重新选取时间点。"
        case missing = "当前选集里找不到此分 P，已保留笔记中的原时间点。"
        case duplicate = "选集中有重复的分 P 编号，无法确定要打开的内容。"
        case unknown = "还没有取得这段视频的时长，请稍后再试。"
        case outside = "此时间点已超出目标分 P 的播放时长。"
        case receiver = "请先停止投屏，再从笔记切换分 P。"
        case busy = "播放器暂时不能跳转。请等待当前操作完成，再点一次时间点。"
    }
    static func resolve(_ stamp:VideoNoteStamp,current:Int,duration:Double,parts:[Part]) -> Result<Destination,Unavailable> {
        guard current > 0,stamp.cid > 0,stamp.seconds >= 0 else { return .failure(.invalid) }
        if stamp.cid == current {
            guard duration.isFinite,duration > 0 else { return .failure(.unknown) }
            guard VideoSummaryPolicy.target(stamp.seconds,duration:duration) != nil else { return .failure(.outside) }
            return .success(.current(seconds:stamp.seconds))
        }
        guard let source = parts.firstIndex(where:{ $0.id == current }) else { return .failure(.changed) }
        guard let index = parts.firstIndex(where:{ $0.id == stamp.cid }) else { return .failure(.missing) }
        guard parts.lastIndex(where:{ $0.id == stamp.cid }) == index,
              parts.lastIndex(where:{ $0.id == current }) == source else { return .failure(.duplicate) }
        let part = parts[index]
        guard part.duration > 0 else { return .failure(.unknown) }
        guard stamp.seconds < part.duration else { return .failure(.outside) }
        return .success(.part(cid:part.id,number:part.number > 0 ? part.number : index + 1,seconds:stamp.seconds))
    }
    static func destination(_ stamp:VideoNoteStamp,current:Int,duration:Double,parts:[Part]) -> Destination? {
        try? resolve(stamp,current:current,duration:duration,parts:parts).get()
    }
}

// VideoNoteSection: both timestamp controls and the preview use the
// current draft, including stamps that have not been saved yet.
extension VideoNoteDocument {
    struct Line:Identifiable {
        let indices:Range<Int>
        var id:Int { indices.lowerBound }
    }
    // A Quill style change can divide one paragraph into many operations.
    // The newline belongs to the text, not to the boundary of an operation.
    func joinsPrevious(_ index:Int) -> Bool {
        guard index > 0,blocks.indices.contains(index) else { return false }
        switch blocks[index] {
        case .quote:return false
        case .text(let row) where row.text.isEmpty:return false
        default:break
        }
        switch blocks[index-1] {
        case .quote:return false
        case .text(let row):return !row.text.isEmpty && !row.text.hasSuffix("\n") && !row.list
        case .stamp:
            if case .stamp = blocks[index] { return false }
            return true
        }
    }
    func lines(cloud:[Int?]? = nil) -> [Line] {
        guard !blocks.isEmpty else { return [] }
        var start = 0,lines:[Line] = []
        for index in blocks.indices.dropFirst() {
            // Keep fresh input fields independent while writing. Existing
            // cloud operations can be unfolded for individual editing.
            let existing = cloud.map { origins in
                origins.indices.contains(index) && origins[index-1] != nil && origins[index] != nil
            } ?? true
            if !existing || !joinsPrevious(index) {
                lines.append(.init(indices:start..<index))
                start = index
            }
        }
        lines.append(.init(indices:start..<blocks.count))
        return lines
    }
}

struct VideoNoteReading {
    struct Row:Identifiable {
        let id:Int
        let block:VideoNoteBlock
        let text:String
    }
    struct Link:Identifiable {
        let id:Int
        let stamp:VideoNoteStamp
    }
    let rows:[Row]
    let links:[Link]
    let count:Int

    init(_ document:VideoNoteDocument) {
        var rows:[Row] = [],links:[Link] = []
        for (index,block) in document.blocks.enumerated() {
            let text:String
            switch block {
            case .text(let row):
                if row.list {
                    text = row.text.split(separator:"\n").filter { !$0.trimmingCharacters(in:.whitespaces).isEmpty }
                        .map { "• " + String($0) }.joined(separator:"\n")
                } else {
                    text = row.text.hasSuffix("\n") ? String(row.text.dropLast()) : row.text
                }
            case .quote(let row):
                text = row.text.hasSuffix("\n") ? String(row.text.dropLast()) : row.text
            case .stamp(let row):
                let prefix = row.cidCount > 1 && row.index >= 0 && row.index < row.cidCount ? "P\(row.index+1) " : ""
                text = "[" + prefix + row.label + "]"
                links.append(.init(id:index,stamp:row))
            }
            if !text.trimmed.isEmpty { rows.append(.init(id:index,block:block,text:text)) }
        }
        self.rows = rows
        self.links = links
        // Report the submitted body count, independent of visual list
        // markers, translated part labels or preview formatting.
        count = VideoNoteCodec.plainText(document).utf16.count
    }
}

// VideoNoteEditorToolbar. Store only style flags in the local undo log.
// Native text editing keeps its own undo history and owns the typed text.
struct VideoNoteStyles {
    enum Format:String,CaseIterable,Hashable,Sendable {
        case bold = "加粗",italic = "斜体",underline = "下划线",strike = "删除线",highlight = "高亮",list = "项目符号"
        var field:WritableKeyPath<VideoNoteText,Bool> {
            switch self {
            case .bold:return \.bold
            case .italic:return \.italic
            case .underline:return \.underline
            case .strike:return \.strike
            case .highlight:return \.highlight
            case .list:return \.list
            }
        }
        var icon:String {
            switch self {
            case .bold:return "bold"
            case .italic:return "italic"
            case .underline:return "underline"
            case .strike:return "strikethrough"
            case .highlight:return "highlighter"
            case .list:return "list.bullet"
            }
        }
    }
    enum Action { case toggle(Format),undo,redo }
    private struct Change {
        let index:Int
        let format:Format
        let enabled:Bool
    }
    private var past:[Change] = []
    private var future:[Change] = []
    func canUndo(_ index:Int) -> Bool { past.last?.index == index }
    func canRedo(_ index:Int) -> Bool { future.last?.index == index }
    mutating func apply(_ action:Action,at index:Int,shown:VideoNoteText,to document:inout VideoNoteDocument) {
        guard document.blocks.indices.contains(index),case .text(var row) = document.blocks[index],
              row == shown,row.runs.isEmpty else { return }
        let change:Change
        switch action {
        case .toggle(let format):
            change = Change(index:index,format:format,enabled:!row[keyPath:format.field])
            past.append(change)
            if past.count > 40 { past.removeFirst() }
            future.removeAll()
        case .undo:
            guard let last = past.last,last.index == index,row[keyPath:last.format.field] == last.enabled else { return }
            change = past.removeLast()
            future.append(change)
        case .redo:
            guard let last = future.last,last.index == index,row[keyPath:last.format.field] != last.enabled else { return }
            change = future.removeLast()
            past.append(change)
        }
        row[keyPath:change.format.field].toggle()
        document.blocks[index] = .text(row)
    }
}

// VideoNoteSection's rich selection. UIKit provides UTF-16 offsets. The
// typed text cannot manufacture a CID. Only a native paste can look up
// complete, unambiguous markers that are already in the current document.
struct VideoNoteSelection {
    typealias Format = VideoNoteStyles.Format
    struct Part {
        let index:Int
        let range:NSRange
    }
    let source:[VideoNoteBlock]
    let string:String
    let parts:[Part]
    init(_ document:VideoNoteDocument) {
        source = document.blocks
        var text = "",length = 0
        var parts:[Part] = []
        for (i,block) in document.blocks.enumerated() {
            let value:String
            switch block {
            case .text(let row):value = row.text
            case .quote(let row):value = "“" + row.text + "”"
            case .stamp(let stamp):
                let part = stamp.cidCount > 1 && (0..<stamp.cidCount).contains(stamp.index)
                    ? "P\(stamp.index+1) " : ""
                value = "[" + part + stamp.label + "]"
            }
            guard !value.isEmpty else { continue }
            if length > 0,!text.hasSuffix("\n"),!document.joinsPrevious(i) { text += "\n"; length += 1 }
            let count = value.utf16.count
            parts.append(.init(index:i,range:NSRange(location:length,length:count)))
            text += value
            length += count
        }
        string = text
        self.parts = parts
    }
    func ranges(_ selection:NSRange,paragraphs:Bool = false) -> [Int:NSRange] {
        guard selection.location >= 0,selection.length >= 0,selection.length > 0 || paragraphs,
              selection.location <= string.utf16.count,
              selection.length <= string.utf16.count-selection.location else { return [:] }
        let body = string as NSString
        let covered = paragraphs ? body.paragraphRange(for:selection) : selection
        guard covered.length > 0 else { return [:] }
        var result:[Int:NSRange] = [:]
        var nextText:Int?
        for part in parts.reversed() {
            guard case .text(let row) = source[part.index] else { continue }
            var hit = NSIntersectionRange(covered,part.range)
            guard hit.length > 0 else { continue }
            if paragraphs {
                // A split Quill line has exactly one terminating operation.
                // Marking every inline fragment as a bullet would insert an
                // extra newline at each style boundary during serialization.
                let lastLine = body.paragraphRange(for:NSRange(location:NSMaxRange(hit)-1,length:1))
                if let nextText,nextText < NSMaxRange(lastLine) {
                    hit.length = max(0,lastLine.location-hit.location)
                }
                nextText = hit.location
                if hit.length == 0 { continue }
            }
            let local = NSRange(location:hit.location-part.range.location,length:hit.length)
            let value = row.text as NSString
            let safe = value.rangeOfComposedCharacterSequences(for:local)
            result[part.index] = safe
        }
        return result
    }
    private func common(_ ranges:[Int:NSRange]) -> Set<Format>? {
        var result:Set<Format>?
        for (index,range) in ranges {
            guard case .text(let row) = source[index] else { continue }
            var start = 0
            for part in row.segments {
                let length = part.text.utf16.count
                if NSIntersectionRange(range,NSRange(location:start,length:length)).length > 0 {
                    result = result.map { $0.intersection(part.formats) } ?? part.formats
                }
                start += length
            }
        }
        return result
    }
    func active(_ selection:NSRange) -> Set<Format>? { common(ranges(selection)) }
    func listed(_ selection:NSRange) -> Bool? {
        common(ranges(selection,paragraphs:true))?.contains(.list)
    }
    private func textHost(at point:Int) -> Part? {
        var trailing:Part?
        for part in parts where point >= part.range.location && point <= NSMaxRange(part.range) {
            guard case .text(let row) = source[part.index] else { continue }
            if point == NSMaxRange(part.range),row.text.hasSuffix("\n") {
                // A caret after the line break belongs to the next row
                // when that row exists, not to the previous row's style.
                trailing = part
            } else { return part }
        }
        return trailing
    }
    // currentSpanStyle follows the caret. A pending typing preference is
    // scoped to this exact caret and document, not the next selection.
    func typing(at range:NSRange) -> Set<Format>? {
        let point = range.location
        guard range.length == 0,point >= 0,point <= string.utf16.count,Range(range,in:string) != nil else { return nil }
        if let part = textHost(at:point),case .text(let row) = source[part.index] {
            let index = max(0,point-part.range.location-1)
            var start = 0
            for run in row.segments {
                start += run.text.utf16.count
                if index < start { return run.formats }
            }
        }
        if parts.contains(where:{ point > $0.range.location && point < NSMaxRange($0.range) }) { return nil }
        if parts.isEmpty {
            for case .text(let row) in source { return row.segments.first?.formats ?? [] }
        }
        return []
    }
    struct Typing {
        private var source:[VideoNoteBlock]?
        private var caret:NSRange?
        private var formats = Set<Format>()
        mutating func retain(_ range:NSRange) {
            if range != caret { self = Self() }
        }
        mutating func paragraphChanged(_ range:NSRange,from old:VideoNoteSelection,to new:VideoNoteSelection) {
            guard caret == range,source == old.source,let current = new.typing(at:range) else { self = Self(); return }
            source = new.source
            if current.contains(.list) { formats.insert(.list) } else { formats.remove(.list) }
        }
        func current(_ range:NSRange,in shown:VideoNoteSelection) -> Set<Format>? {
            if range == caret,source == shown.source { return formats }
            return shown.typing(at:range)
        }
        mutating func toggle(_ format:Format,at range:NSRange,in shown:VideoNoteSelection) {
            guard let prior = current(range,in:shown) else { return }
            caret = range
            source = shown.source
            formats = prior
            if !formats.insert(format).inserted { formats.remove(format) }
        }
        func overrideFor(_ edit:Edit,in shown:VideoNoteSelection) -> Set<Format>? {
            guard !edit.text.isEmpty,edit.range.length == 0,caret == edit.range,
                  source == shown.source else { return nil }
            return formats
        }
    }
    struct Marker:Equatable,Identifiable {
        let id:Int
        let range:NSRange
        let stamp:VideoNoteStamp
    }
    struct Quotation:Equatable,Identifiable {
        let id:Int
        let range:NSRange
        let text:String
    }
    func quotation(at selection:NSRange) -> Quotation? {
        guard selection.location >= 0,selection.length >= 0,selection.location <= string.utf16.count,
              selection.length <= string.utf16.count-selection.location,Range(selection,in:string) != nil else { return nil }
        for part in parts {
            guard case .quote(let value) = source[part.index],selection.location >= part.range.location,
                  NSMaxRange(selection) <= NSMaxRange(part.range) else { continue }
            if selection.length == 0 && (selection.location == part.range.location ||
                selection.location == NSMaxRange(part.range)) { continue }
            return Quotation(id:part.index,range:part.range,text:value.text)
        }
        return nil
    }
    // VideoNoteEditorSheet keeps one rich-text state when switching between
    // editor and preview. UIKit offsets are UTF-16. Canonically equivalent
    // Swift strings need not have the same spelling or valid caret offsets.
    struct Bookmark:Sendable {
        private let blocks:[VideoNoteBlock]
        private let spelling:String
        private let range:NSRange
        init?(_ range:NSRange,in shown:VideoNoteSelection) {
            let count = shown.string.utf16.count
            guard range.location >= 0,range.length >= 0,range.location <= count,
                  range.length <= count-range.location else { return nil }
            blocks = shown.source
            spelling = shown.string
            if Range(range,in:shown.string) != nil {
                self.range = range
            } else if range.length > 0 {
                self.range = (spelling as NSString).rangeOfComposedCharacterSequences(for:range)
            } else {
                guard range.location < count else { return nil }
                let cluster = (spelling as NSString).rangeOfComposedCharacterSequence(at:range.location)
                self.range = NSRange(location:NSMaxRange(cluster),length:0)
            }
        }
        func restore(in shown:VideoNoteSelection) -> NSRange? {
            guard blocks == shown.source,spelling.utf8.elementsEqual(shown.string.utf8),
                  Range(range,in:shown.string) != nil else { return nil }
            return range
        }
        // Only a full, unchanged token can request navigation. A user may
        // have retimed a tag without changing the custom text on screen.
        func marker(in shown:VideoNoteSelection) -> Marker? {
            guard let range = restore(in:shown),let hit = shown.marker(at:range),hit.range == range else { return nil }
            return hit
        }
    }
    var markers:[Marker] {
        parts.compactMap { part in
            guard case .stamp(let stamp) = source[part.index] else { return nil }
            return Marker(id:part.index,range:part.range,stamp:stamp)
        }
    }
    func marker(at selection:NSRange) -> Marker? {
        guard selection.location >= 0,selection.length >= 0,selection.location <= string.utf16.count,
              selection.length <= string.utf16.count-selection.location else { return nil }
        return markers.first { item in
            if selection.length == 0 {
                return selection.location > item.range.location && selection.location < NSMaxRange(item.range)
            }
            return selection.location >= item.range.location && NSMaxRange(selection) <= NSMaxRange(item.range)
        }
    }
    func toggled(_ format:Format,selection:NSRange) -> [VideoNoteBlock]? {
        let selected = ranges(selection,paragraphs:format == .list)
        guard let shared = common(selected) else { return nil }
        let enable = !shared.contains(format)
        var output = source
        for (index,range) in selected {
            guard case .text(var row) = source[index] else { return nil }
            var next:[VideoNoteText.Run] = []
            var start = 0
            for part in row.segments {
                let value = part.text as NSString
                let hit = NSIntersectionRange(range,NSRange(location:start,length:value.length))
                defer { start += value.length }
                guard hit.length > 0 else { next.append(part); continue }
                let first = hit.location-start,last = first+hit.length
                if first > 0 {
                    next.append(.init(text:value.substring(to:first),formats:part.formats))
                }
                var flags = part.formats
                if enable { flags.insert(format) } else { flags.remove(format) }
                next.append(.init(text:value.substring(with:NSRange(location:first,length:hit.length)),formats:flags))
                if last < value.length {
                    next.append(.init(text:value.substring(from:last),formats:part.formats))
                }
            }
            row.setSegments(next)
            output[index] = .text(row)
        }
        return output
    }
    // BasicRichTextEditor/RichTextEditor use the platform text input and
    // clipboard. Only the final committed change enters our document. A
    // marked-text composition may replace a different range on each key.
    struct Edit:Equatable {
        let range:NSRange
        let text:String
        var pasted:[VideoNoteText.Run]? = nil
        var clipboard = false
        func valid(in string:String) -> Bool {
            range.location >= 0 && range.length >= 0 && range.location <= string.utf16.count &&
                range.length <= string.utf16.count-range.location && Range(range,in:string) != nil
        }
        static func committed(from old:String,to new:String,proposed:Self?) -> Self? {
            guard proposed?.pasted != nil || proposed?.clipboard == true || !old.utf8.elementsEqual(new.utf8) else { return nil }
            if let proposed,proposed.valid(in:old),
               (old as NSString).replacingCharacters(in:proposed.range,with:proposed.text).utf8.elementsEqual(new.utf8) {
                return proposed
            }
            guard !old.utf8.elementsEqual(new.utf8) else { return nil }
            // Autocorrect, dictation and the final IME candidate can span
            // more text than UIKit's last shouldChangeTextIn callback.
            var left = old.startIndex,start = new.startIndex
            while left < old.endIndex,start < new.endIndex,
                  String(old[left]).utf8.elementsEqual(String(new[start]).utf8) {
                old.formIndex(after:&left)
                new.formIndex(after:&start)
            }
            var right = old.endIndex,end = new.endIndex
            while right > left,end > start {
                let a = old.index(before:right),b = new.index(before:end)
                guard String(old[a]).utf8.elementsEqual(String(new[b]).utf8) else { break }
                right = a
                end = b
            }
            return Self(range:NSRange(left..<right,in:old),text:String(new[start..<end]))
        }
    }
    struct Replacement {
        let surface:VideoNoteSelection
        let cursor:NSRange
        let protected:Bool
        var copiedMarkers = 0
    }
    // VideoNoteEditorSheet.previewMode and VideoNoteSidePanel.selectedTab
    // are independent. A side preview must never hide the editor on rotation.
    struct Panels {
        var compactPreview = false
        var sidePreview = false
        func hidesEditor(wide:Bool,composing:Bool) -> Bool {
            compactPreview && !wide && !composing
        }
        mutating func edited(wide:Bool) {
            if wide { compactPreview = false }
        }
    }
    struct History {
        private struct Insertion {
            let before,after:VideoNoteDraftState
            let cursor:NSRange
        }
        private struct Change {
            let before,after:[VideoNoteBlock]
            let range:NSRange
            var insertion:Insertion? = nil
        }
        private var past:[Change] = []
        private var future:[Change] = []
        private(set) var focus:Bookmark?
        mutating func remember(_ selection:NSRange,in shown:VideoNoteSelection) {
            focus = Bookmark(selection,in:shown)
        }
        func selection(in shown:VideoNoteSelection) -> NSRange? { focus?.restore(in:shown) }
        func canUndo(_ editor:VideoNoteDocument) -> Bool { past.last?.after == editor.blocks }
        func canRedo(_ editor:VideoNoteDocument) -> Bool { future.last?.before == editor.blocks }
        @discardableResult
        mutating func toggle(_ format:Format,range:NSRange,shown:VideoNoteSelection,
                             editor:inout VideoNoteDocument) -> Bool {
            guard editor.blocks == shown.source,let changed = shown.toggled(format,selection:range),
                  changed != editor.blocks else { return false }
            if !canUndo(editor) { past.removeAll() }
            future.removeAll()
            past.append(Change(before:editor.blocks,after:changed,range:range))
            if past.count > 40 { past.removeFirst() }
            editor.blocks = changed
            return true
        }
        mutating func restore(_ editor:inout VideoNoteDocument,redo:Bool) -> NSRange? {
            guard (redo ? future.last : past.last)?.insertion == nil else { return nil }
            let change:Change
            if redo {
                guard canRedo(editor) else { return nil }
                change = future.removeLast()
                editor.blocks = change.after
                past.append(change)
            } else {
                guard canUndo(editor) else { return nil }
                change = past.removeLast()
                editor.blocks = change.before
                future.append(change)
            }
            return change.range
        }
        // VideoNoteSection.addTextAfterSelection: a selection is retained
        // in the body. Use its upper bound, never replace its characters.
        mutating func insert(_ stamp:VideoNoteStamp,range:NSRange,shown:VideoNoteSelection,
                             editor:inout VideoNoteDocument,draft:inout VideoNoteDraftState) -> NSRange? {
            guard stamp.cid > 0,stamp.seconds >= 0,stamp.index >= 0,stamp.index < stamp.cidCount,
                  !stamp.label.trimmed.isEmpty,shown.source == editor.blocks,
                  draft.origins.count == editor.blocks.count,range.location >= 0,range.length >= 0,
                  range.location <= shown.string.utf16.count,
                  range.length <= shown.string.utf16.count-range.location else { return nil }
            let end = range.location+range.length
            var output = editor
            var state = draft
            var position = output.blocks.count
            var inserted = 1
            if let part = shown.parts.first(where:{ NSMaxRange($0.range) >= end }) {
                let index = part.index
                let offset = end-part.range.location
                if offset <= 0 { position = index }
                else {
                    position = index+1
                    if offset < part.range.length,case .text(let row) = shown.source[index] {
                        let text = row.text as NSString
                        let safe = NSMaxRange(text.rangeOfComposedCharacterSequence(at:offset-1))
                        if safe < text.length {
                            guard let split = row.split(at:safe,origin:draft.origins[index]) else { return nil }
                            output.blocks[index] = .text(split.left)
                            output.blocks.insert(.text(split.right),at:position)
                            inserted = 2
                        }
                    }
                    // Quotes and existing tags are atomic. A cursor in
                    // their display label lands after the original block.
                }
            }
            output.blocks.insert(.stamp(stamp),at:position)
            state.insertLocal(at:position,count:inserted)
            guard state.origins.count == output.blocks.count,
                  let marker = VideoNoteSelection(output).parts.first(where:{ $0.index == position }) else { return nil }
            let cursor = NSRange(location:NSMaxRange(marker.range),length:0)
            if !canUndo(editor) { past.removeAll() }
            future.removeAll()
            past.append(.init(before:editor.blocks,after:output.blocks,range:range,
                insertion:.init(before:draft,after:state,cursor:cursor)))
            if past.count > 40 { past.removeFirst() }
            editor = output
            draft = state
            return cursor
        }
        mutating func restore(_ editor:inout VideoNoteDocument,draft:inout VideoNoteDraftState,
                              redo:Bool) -> NSRange? {
            guard let change = redo ? future.last : past.last,let insertion = change.insertion else {
                return restore(&editor,redo:redo)
            }
            // Change only the row map. A subsequent refresh may have
            // updated the save receipt or append tokens independently.
            let expected = redo ? insertion.before : insertion.after
            guard draft.origins == expected.origins,redo ? canRedo(editor) : canUndo(editor) else { return nil }
            draft.restoreRows(redo ? insertion.after : insertion.before)
            if redo {
                past.append(future.removeLast())
                editor.blocks = change.after
                return insertion.cursor
            }
            future.append(past.removeLast())
            editor.blocks = change.before
            return change.range
        }
        // Keep the quote's Quill operation and its source metadata. The
        // quotation marks surrounding it belong to the editor UI only.
        mutating func editQuote(_ quote:Quotation,text:String,selection:NSRange,shown:VideoNoteSelection,
                                editor:inout VideoNoteDocument,draft:VideoNoteDraftState) -> NSRange? {
            guard editor.blocks == shown.source,draft.origins.count == editor.blocks.count,
                  VideoNoteSelection(editor).string.utf8.elementsEqual(shown.string.utf8),
                  shown.quotation(at:selection) == quote,!text.contains("\u{fffc}"),!text.contains("\0") else { return nil }
            let value = text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            guard !value.trimmed.isEmpty,value != quote.text else { return nil }
            var output = editor
            output.blocks[quote.id] = .quote(.init(text:value))
            guard let part = VideoNoteSelection(output).parts.first(where:{ $0.index == quote.id }) else { return nil }
            if !canUndo(editor) { past.removeAll() }
            future.removeAll()
            past.append(.init(before:editor.blocks,after:output.blocks,range:selection,
                insertion:.init(before:draft,after:draft,cursor:part.range)))
            if past.count > 40 { past.removeFirst() }
            editor = output
            return part.range
        }
        mutating func changeMarker(_ marker:Marker,current:VideoNoteStamp?,shown:VideoNoteSelection,
                                   editor:inout VideoNoteDocument,draft:inout VideoNoteDraftState) -> NSRange? {
            guard shown.source == editor.blocks,draft.origins.count == editor.blocks.count,
                  shown.marker(at:marker.range) == marker else { return nil }
            var output = editor,state = draft
            let cursor:NSRange
            if let current {
                guard let updated = marker.stamp.updated(from:current) else { return nil }
                output.blocks[marker.id] = .stamp(updated)
                guard let item = VideoNoteSelection(output).markers.first(where:{ $0.id == marker.id }) else { return nil }
                cursor = item.range
            } else {
                output.blocks.remove(at:marker.id)
                state.removeRow(marker.id)
                let length = VideoNoteSelection(output).string.utf16.count
                cursor = NSRange(location:min(length,marker.range.location),length:0)
            }
            if !canUndo(editor) { past.removeAll() }
            future.removeAll()
            past.append(.init(before:editor.blocks,after:output.blocks,range:marker.range,
                insertion:.init(before:draft,after:state,cursor:cursor)))
            if past.count > 40 { past.removeFirst() }
            editor = output
            draft = state
            return cursor
        }
        mutating func replace(_ edit:Edit,shown:VideoNoteSelection,editor:inout VideoNoteDocument,
                              draft:inout VideoNoteDraftState,typing:Typing? = nil) -> Replacement? {
            guard editor.blocks == shown.source,draft.origins.count == editor.blocks.count,
                  edit.valid(in:shown.string),!edit.text.contains("\u{fffc}"),!edit.text.contains("\0") else { return nil }
            let text = edit.text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            guard !edit.clipboard || edit.text.utf8.elementsEqual(text.utf8) else { return nil }
            if let pasted = edit.pasted {
                guard !pasted.isEmpty,pasted.allSatisfy({ !$0.text.isEmpty }),
                      pasted.map(\.text).joined().utf8.elementsEqual(text.utf8) else { return nil }
            }
            guard let plan = VideoNotePastePolicy.plan(edit,in:shown) else { return nil }
            var output = editor,state = draft
            var kept = plan.retained > 0
            var cursorRow:Int?
            var cursorOffset = 0,start = edit.range.location
            // The fragments never overlap. Apply them backwards so every
            // original source row and range stays valid until its turn.
            for (index,fragment) in plan.fragments.enumerated().reversed() {
                let count = output.blocks.count
                guard let change = Self.splice(fragment,shown:shown,output:&output,state:&state,typing:typing) else { return nil }
                kept = kept || change.protected
                if index == plan.fragments.count-1 {
                    cursorRow = change.anchor
                    cursorOffset = change.offset
                    start = change.start
                    if cursorRow == nil,plan.retained > 0 {
                        cursorRow = shown.markers.last(where:{ NSMaxRange($0.range) <= fragment.edit.range.location })?.id
                        cursorOffset = Int.max
                    }
                } else if let row = cursorRow {
                    cursorRow = row + (output.blocks.count-count)
                }
            }
            guard state.origins.count == output.blocks.count,output.blocks != editor.blocks else { return nil }
            let result = VideoNoteSelection(output)
            if let cursorRow,let part = result.parts.first(where:{ $0.index == cursorRow }) {
                start = part.range.location+min(cursorOffset,part.range.length)
            }
            let cursor = NSRange(location:min(start,result.string.utf16.count),length:0)
            if !canUndo(editor) { past.removeAll() }
            future.removeAll()
            past.append(.init(before:editor.blocks,after:output.blocks,range:edit.range,
                insertion:.init(before:draft,after:state,cursor:cursor)))
            if past.count > 40 { past.removeFirst() }
            editor = output
            draft = state
            return .init(surface:result,cursor:cursor,protected:kept,copiedMarkers:plan.copied)
        }

        private static func splice(_ fragment:VideoNotePastePolicy.Fragment,shown:VideoNoteSelection,
                                   output:inout VideoNoteDocument,state:inout VideoNoteDraftState,typing:Typing?)
            -> (anchor:Int?,offset:Int,start:Int,protected:Bool)? {
            let edit = fragment.edit
            let text = edit.text.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            var start = edit.range.location
            var anchor:Int?
            var localOffset = 0
            var kept = false
            if edit.range.length > 0 {
                let ranges = shown.ranges(edit.range)
                guard let first = ranges.keys.min(),let firstRange = ranges[first],
                      let part = shown.parts.first(where:{ $0.index == first }) else { return nil }
                anchor = first
                localOffset = firstRange.location+text.utf16.count
                start = part.range.location+firstRange.location
                kept = shown.parts.contains { part in
                    if case .text = shown.source[part.index] { return false }
                    return NSIntersectionRange(edit.range,part.range).length > 0
                }
                // Preserve the untouched suffix's own attributes. Process
                // backwards so deleting an entire middle operation cannot
                // shift the source row used by its neighbours.
                for index in ranges.keys.sorted(by:>) {
                    guard let range = ranges[index],case .text(let row) = shown.source[index],
                          let changed = row.replacing(range,with:index == first ? text : "",
                                                      pasted:index == first ? edit.pasted : nil) else { return nil }
                    if changed.text.isEmpty,output.blocks.count > 1 {
                        output.blocks.remove(at:index)
                        state.removeRow(index)
                        if first == index { anchor = nil }
                    } else {
                        output.blocks[index] = .text(changed)
                    }
                }
            } else {
                guard !text.isEmpty else { return (nil,0,start,false) }
                let point = edit.range.location
                let pending = typing?.overrideFor(edit,in:shown)
                let host = shown.textHost(at:point)
                if let host,case .text(let row) = shown.source[host.index] {
                    let offset = point-host.range.location
                    guard let changed = row.replacing(NSRange(location:offset,length:0),with:text,typing:pending,
                                                      pasted:edit.pasted) else { return nil }
                    output.blocks[host.index] = .text(changed)
                    anchor = host.index
                    localOffset = offset+text.utf16.count
                } else if shown.parts.isEmpty,let index = shown.source.firstIndex(where:{
                    if case .text = $0 { return true }
                    return false
                }),case .text(let row) = shown.source[index] {
                    guard let changed = row.replacing(NSRange(location:0,length:0),with:text,typing:pending,
                                                      pasted:edit.pasted) else { return nil }
                    output.blocks[index] = .text(changed)
                    anchor = index
                    localOffset = text.utf16.count
                } else {
                    guard !shown.parts.contains(where:{
                        point > $0.range.location && point < NSMaxRange($0.range)
                    }) else { return nil }
                    let index = shown.parts.first(where:{ $0.range.location >= point })?.index ?? output.blocks.count
                    let run = VideoNoteText.Run(text:text,formats:pending ?? [])
                    var new = run.row(text,bullet:true)
                    if let pasted = edit.pasted { new.setSegments(pasted) }
                    output.blocks.insert(.text(new),at:index)
                    state.insertLocal(at:index,count:1)
                    anchor = index
                    localOffset = text.utf16.count
                }
            }
            if !fragment.hits.isEmpty {
                guard let index = anchor,state.origins.indices.contains(index),
                      case .text(let row) = output.blocks[index],
                      let split = VideoNotePastePolicy.split(row,origin:state.origins[index],
                          at:localOffset-text.utf16.count,through:localOffset,hits:fragment.hits) else { return nil }
                output.blocks.replaceSubrange(index...index,with:split.blocks)
                state.splitRow(at:index,using:split)
                anchor = index+split.blocks.count-1
                localOffset = split.offset
            }
            return (anchor,localOffset,start,kept)
        }
    }
}

// RichTextClipboardCompatibilityTest requires the platform clipboard. Map
// only the six styles supported by VideoNoteContentCodec. It has no anchor
// field, so a link's destination must remain visible in the saved text.
enum VideoNoteClipboard {
    typealias Format = VideoNoteStyles.Format
    struct Piece:Equatable {
        let text:String
        var styles:Set<Format> = []
        var address:String? = nil
    }
    struct Website:Equatable {
        let range:NSRange
        let url:URL
    }
    static func web(_ input:String) -> URL? {
        let raw = input.trimmed
        guard !raw.isEmpty,!raw.contains("\\"),
              raw.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              raw.rangeOfCharacter(from:.controlCharacters) == nil,
              let parts = URLComponents(string:raw),let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http",let host = parts.host,!host.isEmpty,
              parts.user == nil,parts.password == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return parts.url
    }
    static func websites(_ text:String) -> [Website] {
        guard text.range(of:"http",options:.caseInsensitive) != nil,
              let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let body = text as NSString
        return detector.matches(in:text,range:NSRange(location:0,length:body.length)).compactMap { item in
            guard item.range.length > 0,let url = web(body.substring(with:item.range)) else { return nil }
            return Website(range:item.range,url:url)
        }
    }
    static func paste(_ pieces:[Piece],at range:NSRange) -> VideoNoteSelection.Edit? {
        var segments:[VideoNoteText.Run] = []
        var link:URL?
        var label = ""
        var trailingCR = false
        func add(_ value:String,_ styles:Set<Format>) {
            guard !value.isEmpty else { return }
            if segments.last?.formats == styles { segments[segments.count-1].text += value }
            else { segments.append(.init(text:value,formats:styles)) }
        }
        func finishLink() {
            defer { link = nil; label = "" }
            guard let link,web(label) != link else { return }
            let address = link.absoluteString
            add(label.trimmed.isEmpty ? address : " (\(address))",[])
        }
        for piece in pieces {
            guard !piece.text.contains("\u{fffc}"),!piece.text.contains("\0") else { return nil }
            var raw = piece.text
            if trailingCR,raw.hasPrefix("\n") { raw.removeFirst() }
            trailingCR = raw.hasSuffix("\r")
            let text = raw.replacingOccurrences(of:"\r\n",with:"\n").replacingOccurrences(of:"\r",with:"\n")
            let address = piece.address.flatMap(web)
            if link != address { finishLink(); link = address }
            if link != nil { label += text }
            add(text,piece.styles)
        }
        finishLink()
        let text = segments.map(\.text).joined()
        guard !text.isEmpty else { return nil }
        // A plain paste inherits the selected or pending typing style.
        // An attributed paste includes unstyled regions between styled runs.
        let rich = segments.contains { !$0.formats.isEmpty }
        return .init(range:range,text:text,pasted:rich ? segments : nil,clipboard:true)
    }
    struct LinkRequest {
        let shown:VideoNoteSelection
        let range:NSRange
        func insertion(_ input:String,current:VideoNoteDocument) -> VideoNoteSelection.Edit? {
            guard current.blocks == shown.source,let url = VideoNoteClipboard.web(input),
                  VideoNoteSelection.Edit(range:range,text:"").valid(in:shown.string) else { return nil }
            let point = NSMaxRange(range)
            let target = NSRange(location:point,length:0)
            guard shown.typing(at:target) != nil else { return nil }
            let string = shown.string as NSString
            let left = point > 0 ? string.substring(with:string.rangeOfComposedCharacterSequence(at:point-1)) : ""
            let right = point < string.length ? string.substring(with:string.rangeOfComposedCharacterSequence(at:point)) : ""
            let address = url.absoluteString
            let value = range.length > 0 ? " (\(address))" :
                (left.trimmed.isEmpty ? "" : " ") + address + (right.trimmed.isEmpty ? "" : " ")
            return .init(range:target,text:value)
        }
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
    static func hasUnsavedDraft(editor: VideoNoteDocument, saved: VideoNoteDocument?,hasLocalEdit:Bool = false) -> Bool {
        (hasLocalEdit || hasBody(editor)) && editor != saved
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

    // VideoContentSection.onShareVideoNote takes the subject and body from
    // the same document, including any edits that have not been saved.
    struct Share:Equatable,Sendable {
        let subject:String
        let text:String
    }
    static func share(videoTitle:String,bvid:String,document:VideoNoteDocument,isDraft:Bool = false) -> Share? {
        guard hasBody(document) else { return nil }
        return Share(subject:document.title.trimmed.isEmpty ? videoTitle : document.title.trimmed,
                     text:shareText(videoTitle:videoTitle,bvid:bvid,document:document,isDraft:isDraft))
    }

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
        let resolvedTitle = existing.flatMap { $0.title.trimmed.isEmpty ? nil : $0.title } ??
            (title.trimmed.isEmpty ? "视频笔记" : title)
        if let existing,hasBody(existing) {
            var value = existing
            value.title = resolvedTitle
            let banner = VideoNoteText(text: "\n\n来自 AI 总结的草稿，尚未保存：\n", bold: true, highlight: true)
            value.blocks += [.text(banner)] + blocks
            return value
        }
        return VideoNoteDocument(title:resolvedTitle,blocks:blocks)
    }
}
