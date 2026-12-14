// GPL-3.0 · MessageManagementRepository, MessageActionDialog
import Foundation

struct MessageReportReason: Identifiable, Equatable, Sendable {
    let id:Int
    let label:String
}

struct MessageReport: Sendable {
    // MessageActionDialog keeps this order and defaults to “广告骚扰”.
    static let reasons:[MessageReportReason] = [
        MessageReportReason(id:1,label:"色情低俗"),MessageReportReason(id:2,label:"政治敏感"),
        MessageReportReason(id:3,label:"违法有害"),MessageReportReason(id:4,label:"广告骚扰"),
        MessageReportReason(id:5,label:"人身攻击"),MessageReportReason(id:6,label:"诈骗"),
        MessageReportReason(id:0,label:"其他问题")
    ]
    static let initial = 4

    let mid:Int
    let messageKey:Int?
    var reason:Int
    var description:String

    static func label(_ reason:Int) -> String {
        for row in reasons where row.id == reason { return row.label }
        return ""
    }

    // Only “其他问题” needs a typed description before submitting.
    var canSubmit:Bool {
        guard mid > 0 else { return false }
        if reason != 0 { return true }
        return !description.trimmed.isEmpty
    }

    // A blank description falls back to the reason's own label.
    func resolvedDescription() -> String {
        let typed = description.trimmed
        return typed.isEmpty ? MessageReport.label(reason) : typed
    }

    // reportPrivateMessage fields, in the upstream order. comment and extra are
    // JSON strings, not nested form values.
    func fields(csrf:String) -> [String:String] {
        var comment:[String:Any] = ["group_id":0]
        if let messageKey { comment["msg_key"] = String(messageKey) }
        return [
            "biz_code":"4","accused_uid":String(mid),"object_id":String(mid),
            "reason_type":String(reason),"reason_desc":resolvedDescription(),
            "module":"604","csrf":csrf,
            "comment":Self.json(comment),"extra":Self.json(["msg_keys":[String]()])
        ]
    }

    private static func json(_ value:[String:Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]) else {
            return "{}"
        }
        return String(decoding:data,as:UTF8.self)
    }
}
