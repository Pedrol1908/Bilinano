// GPL-3.0 · BiliPai BpxVideoDetailSlots and BpxPolicy.
import Foundation

// One instance per presentation. The host issues a new owner for each
// account, item, plugin revision and offline mount. Handler selection and
// permissions stay with that host, never with the callback strings.
struct BpxCallbackPolicy:Sendable {
    static let maxTurns = 12
    static let maxAction = 64
    static let maxPayload = 4 * 1024

    enum Issue:LocalizedError,Equatable,Sendable {
        case inactive,busy,limit,action,payload
        var errorDescription:String? {
            switch self {
            case .inactive:return "当前面板已失效，请重新打开。"
            case .busy:return "正在处理上一轮操作，请稍候。"
            case .limit:return "已达到本次面板的 \(BpxCallbackPolicy.maxTurns) 轮交互上限，请重新打开。"
            case .action:return "回调动作不能为空或超过 64 个 UTF-16 单元。"
            case .payload:return "回调参数超过 4 KiB，请精简后重试。"
            }
        }
    }

    struct Ticket:Equatable,Sendable {
        fileprivate let nonce = UUID()
        let action:String
        let payload:String?
        let turn:Int

        // Keep a JSON-looking payload as an opaque string. A missing value
        // omits the key, while the empty string is an explicit value.
        var callback:[String:Any] {
            var fields:[String:Any] = ["action":action,"turn":turn]
            if let payload { fields["payload"] = payload }
            return fields
        }
        var context:[String:Any] { ["callback":callback] }
        // Always use the original, permission-filtered context. Do not pass
        // the prior response or use a callback to select a different mount.
        func merging(into base:[String:Any]) -> [String:Any] {
            var result = base
            result["callback"] = callback
            return result
        }
    }

    private var owner:UUID?
    private var pending:UUID?
    private(set) var turn = 0
    var busy:Bool { pending != nil }
    var exhausted:Bool { turn >= Self.maxTurns }

    init() {}
    init(owner:UUID) { self.owner = owner }

    // validateCallbackPair also applies to ordinary controls without a
    // callback. A nonblank action is required only at invocation time.
    static func valid(action:String?,payload:String?) -> Bool {
        (action?.utf16.count ?? 0) <= maxAction && (payload?.utf8.count ?? 0) <= maxPayload
    }

    mutating func reset(owner:UUID) {
        self = Self(owner:owner)
    }
    mutating func cancel() {
        self = Self()
    }
    mutating func begin(owner:UUID,action:String,payload:String? = nil) throws -> Ticket {
        guard self.owner == owner else { throw Issue.inactive }
        guard !busy else { throw Issue.busy }
        guard !exhausted else { throw Issue.limit }
        guard action.utf16.count <= Self.maxAction,
              !action.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw Issue.action }
        guard (payload?.utf8.count ?? 0) <= Self.maxPayload else { throw Issue.payload }
        // Count accepted invocations, including handler failures and
        // cancellations. Neither can be used to regain a spent turn.
        turn += 1
        let ticket = Ticket(action:action,payload:payload,turn:turn)
        pending = ticket.nonce
        return ticket
    }
    func isCurrent(_ ticket:Ticket,owner:UUID) -> Bool {
        self.owner == owner && pending == ticket.nonce && turn == ticket.turn
    }
    // Retire both successful and failed executions exactly once. A stale
    // completion cannot clear a newer pending callback or publish its result.
    @discardableResult mutating func finish(_ ticket:Ticket,owner:UUID) -> Bool {
        guard isCurrent(ticket,owner:owner) else { return false }
        pending = nil
        return true
    }
    @discardableResult mutating func cancel(_ ticket:Ticket) -> Bool {
        guard pending == ticket.nonce else { return false }
        pending = nil
        return true
    }
}
