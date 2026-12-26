// GPL-3.0 · VideoNoteRepository. The editor owns the sole save action.
import Foundation

@MainActor final class FrameNoteSession {
    static let shared = FrameNoteSession()
    var edits = FrameNotePolicy.Sessions()
}

extension Service {
    func privateNoteSnapshot(_ key:FrameNotePolicy.Key) async throws -> FrameNotePolicy.Baseline {
        let aid = String(key.aid)
        let gate = try await scopedRequest(.getVideoNoteForbidState,["aid":aid],scope:key.scope)
        if VideoNote.forbid(gate.payload) { throw VideoNoteError.forbidden }
        let archive = try await scopedRequest(.getPrivateVideoNoteIds,
            ["oid":aid,"oid_type":"0","csrf":csrf],scope:key.scope)
        guard let id = try FrameNotePolicy.Baseline.archive(archive) else { return .empty }
        let info = try await scopedRequest(.getPrivateVideoNoteInfo,
            ["oid":aid,"oid_type":"0","note_id":id],scope:key.scope)
        return try FrameNotePolicy.Baseline.read(info,id:id,aid:key.aid)
    }

    func commitPrivateNote(_ payload:VideoNotePayload,key:FrameNotePolicy.Key) async throws -> String {
        guard payload.valid,!payload.publish,payload.aid == key.aid else { throw Failure("私有笔记内容无效") }
        guard !csrf.trimmed.isEmpty else { throw VideoNoteError.missingCsrf }
        let fields = Dictionary(payload.fields(csrf:csrf),uniquingKeysWith:{ $1 })
        let result = try await scopedRequest(.saveVideoNote,fields,scope:key.scope)
        let id = result.payload["note_id"].text.trimmed.or(payload.noteID ?? "")
        guard let numeric = Int64(id),numeric > 0,String(numeric) == id,
              payload.noteID == nil || payload.noteID == id else {
            throw Failure("未能确认保存结果，请重新打开笔记后查看")
        }
        return id
    }

    func removePrivateNote(_ id:String,key:FrameNotePolicy.Key) async throws {
        guard !csrf.trimmed.isEmpty else { throw VideoNoteError.missingCsrf }
        _ = try await scopedRequest(.deleteVideoNote,
            ["oid":String(key.aid),"note_id":id,"csrf":csrf],scope:key.scope)
    }
}
