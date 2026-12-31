// GPL-3.0 · VideoNoteContentCodec / VideoNoteModels keep three writable
// block types. ArticleContentBlockParser.parseOpsBlocks, parseOpsImage and
// normalizeArticleLink describe a richer Quill document for reading only.
import Foundation

enum VideoNoteMediaPolicy {
    static func hasImage(_ rows:[[String:Any]]) -> Bool {
        rows.contains { row in
            guard let insert = row["insert"] as? [String:Any] else { return false }
            return insert["image"] != nil || insert["native-image"] != nil || insert["image-card"] != nil
        }
    }
    struct Reference:Identifiable,Equatable,Sendable {
        let id:Int
        let label:String
        let destination:URL
    }
    static func link(_ raw:String) -> URL? {
        let value = raw.trimmed.replacingOccurrences(of:"&amp;",with:"&")
        if value.hasPrefix("//") { return VideoNoteClipboard.web("https:" + value) }
        if value.hasPrefix("/") { return VideoNoteClipboard.web("https://www.bilibili.com" + value) }
        return VideoNoteClipboard.web(value)
    }
    static func image(_ raw:String) -> URL? {
        var value = raw.trimmed
        if value.hasPrefix("//") { value = "https:" + value }
        else if value.lowercased().hasPrefix("http://") { value = "https://" + String(value.dropFirst(7)) }
        guard let url = VideoNoteClipboard.web(value),url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,let host = url.host?.lowercased(),
              ["hdslb.com","biliimg.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }),
              url.fragment == nil,!url.lastPathComponent.isEmpty,url.path != "/" else { return nil }
        return url
    }
    static func references(_ content:String?) -> [Reference] {
        guard let content,content.contains("link"),
              let rows = try? JSONSerialization.jsonObject(with:Data(content.utf8)) as? [[String:Any]] else { return [] }
        return references(rows)
    }
    private static func references(_ rows:[[String:Any]]) -> [Reference] {
        var result:[Reference] = []
        for (index,op) in rows.enumerated() {
            guard let text = op["insert"] as? String,let attrs = op["attributes"] as? [String:Any],
                  let raw = attrs["link"] as? String,let url = link(raw) else { continue }
            // Formatting may split a single link into consecutive spans.
            if let last = result.last,last.destination == url,index > 0,
               let prior = rows[index-1]["attributes"] as? [String:Any],
               let previous = prior["link"] as? String,link(previous) == url,rows[index-1]["insert"] is String {
                result[result.count-1] = .init(id:last.id,label:last.label+text,destination:url)
            } else { result.append(.init(id:index,label:text,destination:url)) }
        }
        return result
    }

    // Unknown link metadata may be carried through unchanged, but do not
    // silently turn pasted words into anchors pointing at an old URL.
    static func preserveAnchors(_ original:[[String:Any]],saved:VideoNoteDocument,
                                editor:VideoNoteDocument,sources:[Int?]) throws {
        guard saved.blocks.count == original.count,editor.blocks.count == sources.count else {
            throw Failure("笔记链接来源已变化，请重新打开。")
        }
        func label(_ block:VideoNoteBlock) -> String? {
            switch block {
            case .text(let text):return text.text
            case .quote(let quote):return quote.text
            case .stamp:return nil
            }
        }
        var protected:[Int:String] = [:]
        for (index,row) in original.enumerated() {
            guard let fields = row["attributes"] as? [String:Any],fields["link"] != nil,
                  !(fields["link"] is NSNull),let text = label(saved.blocks[index]) else { continue }
            protected[index] = text
        }
        guard !protected.isEmpty else { return }
        var current:[Int:String] = [:]
        for (index,source) in sources.enumerated() {
            guard let source,protected[source] != nil,let value = label(editor.blocks[index]) else { continue }
            current[source,default:""] += value
        }
        for (index,previous) in protected {
            guard let value = current[index],value.utf8.elementsEqual(previous.utf8) else {
                throw Failure("原文含嵌入链接。请保留链接文字或在官方编辑器修改。草稿已保留，未提交。")
            }
        }
    }

    enum Row:Equatable,Sendable {
        case text(VideoNoteText,quote:Bool)
        case image(URL?)
        case stamp(VideoNoteStamp)
    }
    // VideoNoteTagPolicy: an operation offset belongs to the original
    // Quill array, not the line numbers after inline spans are joined.
    enum Source:Equatable,Sendable {
        case mine(aid:Int,noteID:String)
        case published(aid:Int,cvid:Int)
        static func personal(_ data:Wire,aid:Int,noteID:String) -> Self? {
            guard aid > 0,let id = Int(noteID),id > 0,String(id) == noteID,
                  data["note_id"].actionCount.intValue == id,
                  data["oid"].exists || data["arc"]["oid"].exists,
                  [data["oid"],data["aid"],data["arc"]["oid"]].allSatisfy({
                      !$0.exists || $0.actionCount.intValue == aid
                  }),[data["oid_type"],data["arc"]["oid_type"]].allSatisfy({
                      !$0.exists || $0.actionCount.intValue == 0
                  }) else { return nil }
            return .mine(aid:aid,noteID:noteID)
        }
        static func article(_ data:Wire,aid:Int,cvid:Int) -> Self? {
            guard aid > 0,cvid > 0,data["cvid"].actionCount.intValue == cvid,
                  data["arc"]["oid"].actionCount.intValue == aid else { return nil }
            return .published(aid:aid,cvid:cvid)
        }
    }
    struct Anchor:Equatable,Sendable {
        let preview:UUID
        let source:Source
        let row,operation:Int
        let stamp:VideoNoteStamp
    }
    // Deliberately not a VideoNoteDocument: neither the save path nor a
    // conflict merge can consume this preview as an editable cloud copy.
    struct ReadOnly:LocalizedError,Sendable {
        let id:UUID
        let title:String
        let rows:[Row]
        let references:[Reference]
        private let anchors:[Int:Anchor]
        func anchor(at index:Int) -> Anchor? { anchors[index] }
        private func contains(_ anchor:Anchor) -> Bool {
            anchor.preview == id && anchors[anchor.row] == anchor && rows.indices.contains(anchor.row) &&
                rows[anchor.row] == .stamp(anchor.stamp)
        }
        func accepts(_ anchor:Anchor,key:FrameNotePolicy.Key?,session:VideoNotePlayback.Session?) -> Bool {
            guard contains(anchor),case .mine(let aid,_) = anchor.source,let key,let session else { return false }
            return key.scope == session.scope && key.aid == aid && session.aid == aid && session.cid > 0
        }
        func publicMarker(_ anchor:Anchor,note:PublicVideoNote,
                          viewer:VideoNotePublic.Viewer) -> VideoNotePublic.Marker? {
            guard contains(anchor),anchor.source == .published(aid:viewer.aid,cvid:note.cvid) else { return nil }
            return .init(viewer:viewer,note:note,index:anchor.operation,stamp:anchor.stamp)
        }
        var errorDescription:String? { "原文包含内置编辑器不能完整保存的图片或引用，仅可阅读。" }
        init?(title:String,operations:[[String:Any]],source:Source? = nil) {
            let token = UUID()
            var verified:[Int:Anchor] = [:]
            var output:[Row] = []
            var runs:[VideoNoteText.Run] = []
            var hasAttachment = false
            func flush(quote:Bool = false,list:Bool = false) {
                guard !runs.isEmpty else { return }
                var row = VideoNoteText(text:"")
                if list { for index in runs.indices { runs[index].formats.insert(.list) } }
                row.setSegments(runs)
                runs.removeAll(keepingCapacity:true)
                if !row.text.trimmed.isEmpty { output.append(.text(row,quote:quote)) }
            }
            for (operation,op) in operations.enumerated() {
                if let text = op["insert"] as? String {
                    let fields = op["attributes"] as? [String:Any] ?? [:]
                    let quote = (fields["blockquote"] as? Bool) == true || (fields["blockquote"] as? String) == "true"
                    let list = fields["list"] as? String == "bullet"
                    if quote,text == "\n" { hasAttachment = true }
                    let parts = text.components(separatedBy:"\n")
                    for (index,value) in parts.enumerated() {
                        if !value.isEmpty {
                            runs.append(contentsOf:VideoNoteCodec.styledText(value,attributes:fields).segments)
                        }
                        if index < parts.count-1 { flush(quote:quote,list:list) }
                    }
                    if quote,!text.hasSuffix("\n") { flush(quote:true,list:list) }
                    continue
                }
                guard let insert = op["insert"] as? [String:Any],insert.count == 1 else { return nil }
                flush()
                if let tag = insert["tag"] as? [String:Any] {
                    let stamp = VideoNoteCodec.timestamp(tag)
                    let value = Wire(tag)
                    // Decode defaults aid reading older notes. They cannot
                    // turn a missing or malformed value into a zero seek.
                    if let source,stamp.cid > 0,stamp.seconds >= 0,
                       value["cid"].actionCount.intValue == stamp.cid,
                       value["seconds"].actionCount.intValue == stamp.seconds {
                        verified[output.count] = Anchor(preview:token,source:source,row:output.count,
                            operation:operation,stamp:stamp)
                    }
                    output.append(.stamp(stamp))
                    continue
                }
                let card = (insert["native-image"] ?? insert["image-card"]) as? [String:Any]
                guard let raw = (insert["image"] as? String) ?? (card?["url"] as? String),
                      !raw.trimmed.isEmpty else { return nil }
                hasAttachment = true
                output.append(.image(VideoNoteMediaPolicy.image(raw)))
            }
            flush()
            guard hasAttachment,!output.isEmpty else { return nil }
            self.id = token
            self.anchors = verified
            self.title = title
            self.rows = output
            references = VideoNoteMediaPolicy.references(operations)
        }
    }
}
