// GPL-3.0 · SettingsAssistantHistoryStore and VideoFreeAiChatController.selectSession
import Foundation

enum CompanionHistoryPolicy {
    static let sessionLimit = 30
    static let turnLimit = 24
    static let answerLimit = 12_000

    // HistoryScope.history can be a different account. Only the actual signed-in
    // account owns this archive. A model effort change retains its conversation ID.
    struct Scope:Codable,Hashable,Sendable {
        let primary:Int
        let bvid:String
        let cid:Int
        let conversation:UUID
        var valid:Bool { primary > 0 && cid > 0 && CacheJob.validBV(bvid) }
    }
    struct Turn:Codable,Equatable,Sendable {
        let question,answer:String
        let position:Int
        var safe:Bool {
            guard position >= 0,question.utf16.count <= CompanionChatPolicy.questionLimit,
                  answer.utf16.count <= answerLimit else { return false }
            return [question,answer].allSatisfy { text in
                !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                !CompanionChatPolicy.containsSensitiveSecret(text) &&
                !text.localizedCaseInsensitiveContains("data:image/")
            }
        }
        // Never serialize a model request, prompt, sample or attachment. Omit
        // an oversize answer instead of restoring an incomplete reply as final.
        static func capture(question:String,answer:String,position:Int,complete:Bool,privateTurn:Bool,
                            spoilerSafe:Bool,hasImages:Bool,hasSample:Bool) -> Self? {
            guard complete,!privateTurn,!spoilerSafe,!hasImages,!hasSample else { return nil }
            let turn = Self(question:question,answer:answer,position:position)
            return turn.safe ? turn : nil
        }
    }
    struct Session:Identifiable,Codable,Equatable,Sendable {
        let id:UUID
        let scope:Scope
        let saved:Date
        let turns:[Turn]
        var title:String {
            let first = turns.first?.question ?? ""
            let line = first.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
            return String(line.prefix(28)) + (line.count > 28 ? "…" : "")
        }
    }
    // VideoFreeAiChatController.selectSession. Bind the user's selection to
    // the exact displayed record and live turn IDs, never to the input draft.
    struct Selection:Sendable {
        let record:Session
        let replacing:[UUID]
        var requiresConfirmation:Bool { !replacing.isEmpty }
        func matches(_ scope:Scope,live:[UUID]) -> Bool {
            scope.valid && record.scope == scope && live == replacing &&
                (1...turnLimit).contains(record.turns.count) && record.turns.allSatisfy(\.safe)
        }
    }
    // Runtime-only watermark. Ineligible turns can occur anywhere in a
    // conversation, so the length of the saved array is not a live offset.
    struct Active:Sendable,Equatable {
        let record:Session
        let through:UUID
        func nextIndex(in live:[UUID]) -> Int? {
            guard let index = live.lastIndex(of:through) else { return nil }
            return index + 1
        }
    }
    enum Change:Sendable {
        case save([Turn])
        case append(Session,[Turn])
        case delete(Session)
    }
    struct Archive:Codable,Sendable {
        let version:Int
        let primary:Int
        private(set) var sessions:[Session]
        init(primary:Int) {
            version = 1
            self.primary = primary
            sessions = []
        }
        func valid(for owner:Int) -> Bool {
            version == 1 && primary > 0 && primary == owner && sessions.count <= sessionLimit &&
                Set(sessions.map(\.id)).count == sessions.count && sessions.allSatisfy {
                    $0.scope.valid && $0.scope.primary == primary && $0.saved.timeIntervalSince1970.isFinite &&
                        (1...turnLimit).contains($0.turns.count) && $0.turns.allSatisfy(\.safe)
                }
        }
        func visible(in scope:Scope) -> [Session] {
            guard scope.valid,scope.primary == primary else { return [] }
            return sessions.filter { $0.scope == scope }
        }
        mutating func apply(_ change:Change,in scope:Scope,now:Date = Date()) -> Bool {
            guard scope.valid,scope.primary == primary else { return false }
            switch change {
            case .save(let entries):
                let turns = Array(entries.suffix(turnLimit))
                guard !turns.isEmpty,turns.allSatisfy(\.safe) else { return false }
                // An explicit save is a snapshot. Re-saving identical content
                // must not evict another conversation.
                if let index = sessions.firstIndex(where:{ $0.scope == scope && $0.turns == turns }) {
                    sessions.remove(at:index)
                }
                sessions.insert(Session(id:UUID(),scope:scope,saved:now,turns:turns),at:0)
                sessions = Array(sessions.prefix(sessionLimit))
            case .append(let expected,let extra):
                // SettingsAssistantHistoryStore.upsertPersistedSession. A
                // stale view must not revive a deleted or replaced record.
                guard expected.scope == scope,let index = sessions.firstIndex(of:expected),
                      (1...turnLimit).contains(extra.count),extra.allSatisfy(\.safe) else { return false }
                let turns = Array((expected.turns + extra).suffix(turnLimit))
                guard !sessions.contains(where:{ $0.scope == scope && $0.turns == turns }) else { return false }
                sessions.remove(at:index)
                sessions.insert(Session(id:expected.id,scope:scope,saved:now,turns:turns),at:0)
            case .delete(let expected):
                guard expected.scope == scope,let index = sessions.firstIndex(of:expected) else { return false }
                sessions.remove(at:index)
            }
            return true
        }
    }
}
