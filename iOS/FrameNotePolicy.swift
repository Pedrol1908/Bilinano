// GPL-3.0 · VideoPostcardModels, VideoPlaybackViewModel, VideoNoteRepository.
// Data passed to the editor contains neither image bytes nor an image URL.
import Foundation

enum FrameNotePolicy {
    struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let aid:Int
        init?(scope:HistoryScope,aid:Int) {
            guard scope.primary > 0,aid > 0 else { return nil }
            self.scope = scope
            self.aid = aid
        }
    }

    // Sanitize the two fields independently. Kotlin's limit counts UTF-16
    // units. Never split a surrogate or a grapheme when truncating.
    static func clean(_ text:String) -> String {
        let line = FrameAnnotationPolicy.line(text,limit:Int.max)
        guard line.utf16.count > 160 else { return line }
        var prefix = ""
        var length = 0
        for character in line {
            length += String(character).utf16.count
            if length > 159 { break }
            prefix.append(character)
        }
        return prefix.trimmed + "…"
    }

    struct Draft:Identifiable,Equatable,Sendable {
        let id:UUID
        let key:Key
        let stamp:VideoNoteStamp
        let quote,mood:String
        let shortened:Bool

        init?(id:UUID,scope:HistoryScope,aid:Int,cid:Int,positionMS:Int,parts:[Int],quote:String,mood:String) {
            guard let key = Key(scope:scope,aid:aid),cid > 0 else { return nil }
            self.id = id
            self.key = key
            let seconds = max(0,positionMS/1000)
            stamp = VideoNoteStamp(seconds:seconds,cid:cid,index:parts.firstIndex(of:cid) ?? 0,
                                   cidCount:max(1,parts.count),label:VideoNote.stamp(seconds))
            self.quote = FrameNotePolicy.clean(quote)
            self.mood = FrameNotePolicy.clean(mood)
            shortened = FrameAnnotationPolicy.line(quote,limit:Int.max).utf16.count > 160 ||
                FrameAnnotationPolicy.line(mood,limit:Int.max).utf16.count > 160
        }

        var blocks:[VideoNoteBlock] {
            var result:[VideoNoteBlock] = [.stamp(stamp)]
            if !quote.isEmpty { result.append(.quote(VideoNoteQuote(text:quote))) }
            if !mood.isEmpty { result.append(.text(VideoNoteText(text:mood))) }
            return result
        }
        func appending(to current:VideoNoteDocument,saved:VideoNoteDocument?,title:String) -> VideoNoteDocument {
            var base = current.blocks.isEmpty
                ? VideoNoteEditor.editableDocument(editor:current,saved:saved,defaultTitle:title) : current
            if !current.title.trimmed.isEmpty { base.title = current.title }
            base.blocks += blocks
            return base
        }
    }

    struct Baseline:Equatable,Sendable {
        let id:String?
        let saved:VideoNoteDocument?
        let raw:String?
        static let empty = Baseline(id:nil,saved:nil,raw:nil)

        // Service.request already unwraps data. Also tolerate an unstripped
        // envelope, but never infer an empty archive from a failed parse.
        static func archive(_ wire:Wire) throws -> String? {
            let root = wire.payload
            let list = root["noteIds"].exists ? root["noteIds"] : root["note_ids"]
            guard list.isList else { throw Failure("无法读取私有笔记目录，请重试") }
            guard !list.list.isEmpty else { return nil }
            guard let id = VideoNote.firstNoteID(list.list.map(\.text))?.trimmed,
                  let value = Int64(id),value > 0,String(value) == id else { throw Failure("私有笔记编号无效") }
            return id
        }

        static func read(_ wire:Wire,id:String,aid:Int) throws -> Baseline {
            let data = wire.payload
            if VideoNote.forbid(data) { throw VideoNoteError.forbidden }
            guard !data["arc"]["oid"].exists || data["arc"]["oid"].int == aid,
                  !data["note_id"].exists || data["note_id"].text == id else {
                throw Failure("返回的笔记与当前视频不符")
            }
            let content = data["content"].text
            let document = VideoNoteCodec.decode(title:data["title"].text,content:content)
            guard let rows = try? JSONSerialization.jsonObject(with:Data(content.utf8)) as? [[String:Any]],
                  rows.count == document.blocks.count else {
                throw Failure("原笔记包含暂不支持的内容。为保留原文，本次没有打开编辑。")
            }
            return Baseline(id:id,saved:document,raw:content)
        }

        // Preserve attributes by source row when an earlier timestamp is
        // removed. Repeated labels in different parts are not identifiers.
        func encode(_ editor:VideoNoteDocument,origins:[Int?]? = nil) throws -> VideoNoteEncoded {
            let expanded = editor.operations
            let document = expanded.document
            guard VideoNoteCodec.plainText(document).utf8.elementsEqual(VideoNoteCodec.plainText(editor).utf8) else {
                throw Failure("选区与当前笔记内容不一致，请重新选择")
            }
            let generated = VideoNoteCodec.encode(document)
            guard let saved,let raw else { return generated }
            guard var result = try JSONSerialization.jsonObject(with:Data(generated.content.utf8)) as? [[String:Any]],
                  let original = try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [[String:Any]],
                  original.count == saved.blocks.count,origins != nil || original.count <= editor.blocks.count,
                  result.count == document.blocks.count else { throw Failure("原笔记内容已变化，请重新打开") }
            let indices = origins ?? editor.blocks.indices.map { $0 < original.count ? $0 : nil }
            guard indices.count == editor.blocks.count else { throw Failure("草稿段落无法对应原笔记") }
            var last = -1
            // Validate the caller's unique source order before expanding it.
            // Only slices derived locally from a single text block may
            // inherit the same cloud operation and its unknown metadata.
            var sources = indices
            for index in indices.indices {
                if case .text(let row) = editor.blocks[index],let origin = row.continuedSource {
                    guard indices[index] == nil,origin >= last,original.indices.contains(origin),
                          case .text = saved.blocks[origin] else { throw Failure("原笔记续写位置已变化") }
                    sources[index] = origin
                    last = origin
                } else if let origin = indices[index] {
                    guard origin > last,original.indices.contains(origin) else { throw Failure("原笔记段落次序已变化") }
                    last = origin
                }
            }
            for index in result.indices {
                guard let origin = sources[expanded.source[index]] else { continue }
                let before = saved.blocks[origin],after = document.blocks[index]
                let encodedRow = result[index]
                result[index] = original[origin]
                guard before != after else { continue }
                if case .stamp(let old) = before,case .stamp(let updated) = after {
                    guard old.updated(from:updated) == updated,
                          var insert = original[origin]["insert"] as? [String:Any],
                          var tag = insert["tag"] as? [String:Any] else {
                        throw Failure("时间点来源或分 P 已变化，未覆盖原笔记")
                    }
                    tag["seconds"] = updated.seconds
                    if old.label != updated.label { tag["title"] = updated.label }
                    insert["tag"] = tag
                    result[index]["insert"] = insert
                    continue
                }
                guard original[origin]["insert"] is String,let text = encodedRow["insert"] as? String else {
                    throw Failure("原笔记结构已变化，请重新打开")
                }
                switch (before,after) {
                case (.quote,.quote):
                    result[index]["insert"] = text
                case (.text(let old),.text(let new)):
                    // VideoNoteContentCodec owns the list newline and style
                    // values. Do not normalize a cloud row on an unrelated edit.
                    if old.text != new.text || old.list != new.list { result[index]["insert"] = text }
                    let styles = [
                        ("bold",old.bold != new.bold),("italic",old.italic != new.italic),
                        ("underline",old.underline != new.underline),("strike",old.strike != new.strike),
                        ("list",old.list != new.list),("background",old.highlight != new.highlight)
                    ]
                    guard styles.contains(where:{ $0.1 }) else { continue }
                    let rawStyles = original[origin]["attributes"]
                    guard rawStyles == nil || rawStyles is NSNull || rawStyles is [String:Any] else {
                        throw Failure("原笔记格式无法识别，未覆盖原有样式")
                    }
                    var merged = rawStyles as? [String:Any] ?? [:]
                    let encodedStyles = encodedRow["attributes"] as? [String:Any] ?? [:]
                    for (key,changed) in styles where changed {
                        // A disabled style is absent from the generated delta.
                        merged[key] = encodedStyles[key]
                    }
                    if merged.isEmpty { result[index].removeValue(forKey:"attributes") }
                    else { result[index]["attributes"] = merged }
                default:
                    throw Failure("原笔记结构已变化，请重新打开")
                }
            }
            let encoded = try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys])
            return VideoNoteEncoded(content:String(decoding:encoded,as:UTF8.self),tags:generated.tags,
                                    summary:generated.summary,contentLength:generated.contentLength)
        }
    }

    struct Pending:Sendable {
        let baseline:Baseline
        let editor:VideoNoteDocument
        let last:Draft?
        let fromSummary:Bool
        var state:VideoNoteDraftState? = nil
    }

    // One editor per signed-in session and AV. Different parts share the
    // private note, while each timestamp still remembers its own CID.
    struct Sessions {
        private var active:[Key:UUID] = [:]
        private var pending:[Key:Pending] = [:]
        mutating func acquire(_ key:Key,owner:UUID) -> Bool {
            pending = pending.filter { $0.key.scope == key.scope }
            guard active[key] == nil || active[key] == owner else { return false }
            active[key] = owner
            return true
        }
        func owns(_ key:Key,owner:UUID) -> Bool { active[key] == owner }
        func draft(_ key:Key) -> Pending? { pending[key] }
        mutating func finish(_ key:Key,owner:UUID,draft:Pending?) {
            guard owns(key,owner:owner) else { return }
            active[key] = nil
            pending[key] = draft
        }
        mutating func invalidate(_ scope:HistoryScope) {
            active = active.filter { $0.key.scope != scope }
            pending = pending.filter { $0.key.scope != scope }
        }
    }
}
