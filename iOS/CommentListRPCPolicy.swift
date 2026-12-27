// GPL-3.0 · CommentGrpcRepository.MainList and DetailList (BiliPai 701).
// These methods only handle the protobuf payload. Transport owns framing,
// account isolation, cancellation and the decision to use a legacy route.
import Foundation

extension MessageCardRPC {
    static func listBody(oid:Int,root:Int?,mode:Int,offset:String?) throws -> Writer {
        guard oid > 0,root == nil || (root ?? 0) > 0,mode == 2 || mode == 3 else { throw Fault.invalid }
        var message = Writer()
        message.int(1,oid)
        message.int(2,1) // video
        if let root {
            message.int(3,root)
            // CommentThreadLocation resolves the target separately. A
            // targeted DetailList would lose all preceding ranked replies.
            message.int(6,0)
            message.int(7,mode)
        } else {
            message.int(9,mode)
        }
        if let offset {
            guard offset.utf8.count <= 8192 else { throw Fault.invalid }
            if !offset.trimmed.isEmpty {
                var pagination = Writer()
                pagination.int(1,20)
                pagination.string(2,offset)
                pagination.int(3,0)
                message.bytes(root == nil ? 10 : 8,pagination.data)
            }
        }
        return message
    }

    private typealias CommentObject = [String:Any]

    private static func listControl(_ raw:DialogFields) -> CommentObject {
        ["title":raw.string(17),"bg_text":raw.string(7),
         "empty_background_text_plain":raw.string(21),"empty_background_text_highlight":raw.string(22),
         "input_disable":raw.number(13) != 0,"root_input_text":raw.string(14),
         "child_input_text":raw.string(15),"upload_picture_icon_state":raw.number(26)]
    }

    private static func listVoteCard(_ card:DialogFields) throws -> CommentObject? {
        guard card.number(1) > 0 else { return nil }
        guard card.all(4).count <= 256 else { throw Fault.invalid }
        let options = try card.all(4).map { data -> CommentObject in
            let option = try DialogFields(data)
            return ["idx":option.number(1),"desc":option.string(2),"count":option.number(3)]
        }
        var result:CommentObject = ["vote_id":card.number(1),"title":card.string(2),
                                    "count":card.number(3),"options":options]
        // Absent is distinct from a vote for the first (zero-based) option.
        if let selected = card.optionalNumber(5) { result["my_vote_option"] = selected }
        return result
    }

    private static func listMember(_ member:DialogFields) -> CommentObject {
        let mid = member.number(1)
        var result:CommentObject = [
            "mid":String(mid),"uname":member.string(2).trimmed.or("未知用户"),
            "sex":member.string(3),"avatar":member.string(4),"is_senior_member":member.number(32),
            "level_info":["current_level":member.number(5)],
            "vip":["vipType":member.number(7),"vipStatus":member.number(8)],
            "official_verify":["type":member.optionalNumber(6) ?? -1],
            "garb_card_image":member.string(12),"garb_card_image_with_focus":member.string(13),
            "garb_card_number":member.string(15),"garb_card_fan_color":member.string(16),
            "garb_card_is_fan":member.number(17) == 0 ? 0 : 1
        ]
        if !member.string(11).trimmed.isEmpty { result["pendant"] = ["image":member.string(11)] }
        let medal = member.string(18)
        if !medal.trimmed.isEmpty,member.number(19) > 0 {
            let detail:CommentObject = ["uid":mid,"medal_name":medal,"level":member.number(19),
                                        "medal_color":member.number(20),"medal_color_name":member.number(27)]
            result["fans_detail"] = detail
        }
        return result
    }

    private static func listContent(_ content:DialogFields) throws -> CommentObject {
        guard content.raw(1).count <= 128 * 1024,
              [3,4,5,7].allSatisfy({ content.all($0).count <= 256 }) else { throw Fault.invalid }
        var result:CommentObject = ["message":CommentTranslationPolicy.unescape(content.string(1))]
        var emotes = [String:CommentObject](),topics = [String:CommentObject]()
        var links = [String:CommentObject](),mentions = [String:Int]()
        for raw in content.all(3) {
            let entry = try DialogFields(raw),emote = try entry.child(2)
            let token = entry.string(1)
            let text = emote.string(8).trimmed.or(token)
            let key = token.trimmed.or(text)
            guard !key.isEmpty else { continue }
            let url = emote.string(9).trimmed.or(emote.string(7).trimmed).or(emote.string(2))
            emotes[key] = ["id":emote.number(5),"text":text,"url":url]
        }
        for raw in content.all(4) {
            let token = try DialogFields(raw).string(1)
            if !token.trimmed.isEmpty { topics[token] = [:] }
        }
        for raw in content.all(5) {
            let entry = try DialogFields(raw),link = try entry.child(2)
            let token = entry.string(1)
            let extra = try link.child(10)
            let goods = !extra.all(1).isEmpty || !extra.all(2).isEmpty ||
                extra.optionalNumber(1) != nil || extra.optionalNumber(2) != nil || extra.number(5) == 1
            links[token] = ["title":link.string(1),"url":link.string(13).trimmed.or(token),
                            "prefix_icon":link.string(3),"app_url_schema":link.string(4),"is_goods":goods]
        }
        for raw in content.all(7) {
            let entry = try DialogFields(raw)
            let token = entry.string(1)
            if !token.trimmed.isEmpty,entry.number(2) > 0 { mentions[token] = entry.number(2) }
        }
        result["emote"] = emotes
        result["topics"] = topics
        result["urls"] = links
        result["at_name_to_mid"] = mentions
        if !content.all(6).isEmpty {
            let vote = try content.child(6)
            let fields:CommentObject = ["id":vote.number(1),"title":vote.string(2),"count":vote.number(3)]
            result["vote"] = fields
        }
        let rich = try content.child(8)
        var parts:CommentObject = [:]
        if !rich.all(1).isEmpty {
            let note = try rich.child(1)
            parts["note"] = ["summary":note.string(1),"click_url":note.string(3),"last_mtime_text":note.string(4)]
        }
        if !rich.all(2).isEmpty {
            let opus = try rich.child(2)
            parts["opus"] = ["opus_id":opus.number(1),"oid":opus.number(3)]
        }
        result["rich_text"] = parts
        result["pictures"] = try content.all(9).prefix(9).map { raw -> CommentObject in
            let picture = try DialogFields(raw,picture:true)
            return ["img_src":picture.string(1),"img_width":picture.dimension(2),"img_height":picture.dimension(3),
                    "img_size":picture.dimension(4),"top_right_icon":picture.string(5),
                    "play_gif_thumbnail":picture.number(6) != 0]
        }
        return result
    }

    private static func listRow(_ bytes:Data,oid:Int,floor:Int? = nil,
                                remaining:inout Int) throws -> CommentObject {
        try Task.checkCancellation()
        guard remaining > 0 else { throw Fault.invalid }
        remaining -= 1
        let row = try DialogFields(bytes)
        let id = row.number(2)
        guard id > 0,id != floor,[0,oid].contains(row.number(3)),[0,1].contains(row.number(4)),
              [0,floor ?? id].contains(row.number(6)) else { throw Fault.invalid }
        let control = try row.child(14)
        let flags:CommentObject = [
            "location":control.string(25),"up_reply":control.number(3) != 0,
            "is_up_top":control.number(12) != 0,"charged_desc":control.string(31),
            "translation_switch":control.number(37)
        ]
        let labels = try control.all(19).prefix(32).map { data -> CommentObject in
            let label = try DialogFields(data)
            return ["text_content":label.string(1),"label_color":label.string(4),"jump_url":label.string(11)]
        }
        let count = min(row.number(11),Int(Int32.max))
        let member = try listMember(row.child(13))
        let content = try listContent(row.child(12))
        var result:CommentObject = [
            "rpid":id,"rpid_str":String(id),"oid":oid,"type":1,"mid":row.number(5),
            "root":floor ?? row.number(6),"parent":row.number(7),"dialog":row.number(8),
            "like":min(row.number(9),Int(Int32.max)),"ctime":min(row.number(10),253_402_300_799),
            "count":count,"rcount":count,"action":control.number(1),"reply_control":flags,
            "card_label":labels,"member":member,"content":content
        ]
        // Keep one level, as consumed by Remark. Descendant branches are
        // obtained via DetailList and DialogList, never recursively expanded.
        if floor == nil {
            guard row.all(1).count <= 200 else { throw Fault.invalid }
            result["replies"] = try row.all(1).map { try listRow($0,oid:oid,floor:id,remaining:&remaining) }
        }
        return result
    }

    static func listData(_ bytes:Data,oid:Int,root:Int?,locating:Bool = false) throws -> Wire {
        guard oid > 0,root == nil || (root ?? 0) > 0,
              !bytes.isEmpty,bytes.count <= 2 * 1024 * 1024 else { throw Fault.invalid }
        try Task.checkCancellation()
        let page = try DialogFields(bytes)
        let cursor = try page.child(1),subject = try page.child(root == nil ? 3 : 2)
        let rawOffset = try page.child(root == nil ? 20 : 8).raw(1)
        // Pagination tokens are opaque UTF-8. Display text repairs such as
        // CESU-8 recovery and HTML unescaping must not alter a cursor.
        guard rawOffset.count <= 8192,let offset = String(data:rawOffset,encoding:.utf8) else { throw Fault.invalid }
        var remaining = 512
        var total = subject.number(16)
        var response:CommentObject = ["control":listControl(subject),
                                     "config":["show_up_flag":subject.number(11) != 0]]
        var upper:CommentObject = ["mid":subject.number(1)]
        if let root {
            guard page.all(3).count == 1 else { throw Fault.invalid }
            let identity = try page.child(3)
            guard identity.number(2) > 0,[0,oid].contains(identity.number(3)),
                  [0,1].contains(identity.number(4)) else { throw Fault.invalid }
            if locating,identity.number(2) != root {
                // A child-addressed request can return an auto-resolved
                // floor and a seek window. Discard the rows AND cursor.
                return Wire(["resolve_requested_reply":true])
            }
            if locating,identity.number(6) > 0 {
                guard identity.number(3) == oid else { throw Fault.invalid }
                let child = try listRow(page.raw(3),oid:oid,floor:identity.number(6),remaining:&remaining)
                return Wire(["root":child])
            }
            guard identity.number(6) == 0 else { throw Fault.invalid }
            let main = try listRow(page.raw(3),oid:oid,remaining:&remaining)
            guard main["rpid"] as? Int == root else { throw Fault.invalid }
            let count = main["rcount"] as? Int ?? 0
            if count > 0 { total = count }
            response["root"] = main
            response["replies"] = main["replies"]
            if subject.number(1) > 0 { response["upper"] = upper }
        } else {
            guard page.all(2).count <= 200,page.all(14).count <= 64,
                  [1,2,3,4,5,6,14,20,23].contains(where:{ !page.all($0).isEmpty }) else { throw Fault.invalid }
            var top:CommentObject = [:]
            for (field,name) in [(4,"upper"),(5,"admin"),(6,"vote")] where !page.raw(field).isEmpty {
                let row = try listRow(page.raw(field),oid:oid,remaining:&remaining)
                top[name] = row
                if field == 4 { upper["top"] = row }
            }
            response["top"] = top
            response["upper"] = upper
            response["top_replies"] = try page.all(14).map { try listRow($0,oid:oid,remaining:&remaining) }
            response["replies"] = try page.all(2).map { try listRow($0,oid:oid,remaining:&remaining) }
            if let card = try listVoteCard(page.child(23)) { response["vote_card"] = card }
        }
        let paging:CommentObject = ["is_end":cursor.number(4) != 0,"next":cursor.number(1),
                                    "all_count":total,"pagination_reply":["next_offset":offset]]
        response["cursor"] = paging
        response["page"] = ["count":total,"size":20]
        return Wire(response)
    }
}
