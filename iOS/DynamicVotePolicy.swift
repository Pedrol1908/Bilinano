// GPL-3.0 · DynamicVoteModels, DynamicVoteRepository, DynamicVoteDialog
import Foundation

struct DynamicVoteOption: Equatable, Sendable {
    let index:Int
    let text:String
    let count:Int
    let image:String
}

struct DynamicVote: Equatable, Sendable {
    let voteID:Int
    let title:String
    let desc:String
    let endTime:Int
    let joinCount:Int
    let choiceCount:Int
    var myVotes:[Int]
    var options:[DynamicVoteOption]

    // The dialog falls back from the title to the description, then to “投票”.
    var heading:String {
        let name = title.trimmed
        if !name.isEmpty { return name }
        let detail = desc.trimmed
        return detail.isEmpty ? "投票" : detail
    }
    var maxChoices:Int { max(1,choiceCount) }
    var multi:Bool { maxChoices > 1 }
    var voted:Bool { !myVotes.isEmpty }

    // end_time is in seconds; a zero end time means the vote never closes.
    func ended(now:Double) -> Bool {
        endTime > 0 && Double(endTime) <= now
    }
    func option(_ index:Int) -> DynamicVoteOption? {
        options.first { $0.index == index }
    }
}

struct DynamicVotePayload: Equatable, Sendable {
    var vote:DynamicVote?
    var myVotes:[Int]

    // toResolvedVoteInfo: reject a missing or zero vote id, then prefer the
    // vote's own my_votes and fall back to the payload copy.
    var resolved:DynamicVote? {
        guard var vote,vote.voteID > 0 else { return nil }
        if vote.myVotes.isEmpty,!myVotes.isEmpty { vote.myVotes = myVotes }
        return vote
    }
}

struct DynamicVoteRequest: Equatable, Sendable {
    let voteID:Int
    let votes:[Int]
    let voterUID:Int
    var status = 0
    var opBit = 0
    var dynamicID:Int = 0
    var csrf = ""
    var csrfToken = ""

    // DynamicDoVoteRequest: anonymous voting only flips status to 1.
    static func make(voteID:Int,options:[Int],voter:Int,dynamicID:String,
                     anonymous:Bool,csrf:String) -> DynamicVoteRequest {
        DynamicVoteRequest(voteID:voteID,votes:options,voterUID:voter,
            status:anonymous ? 1 : 0,opBit:0,
            dynamicID:Int(dynamicID.trimmed) ?? 0,csrf:csrf,csrfToken:csrf)
    }

    func body() -> [String:Any] {
        ["vote_id":voteID,"votes":votes,"voter_uid":voterUID,"status":status,"op_bit":opBit,
         "dynamic_id":dynamicID,"csrf":csrf,"csrf_token":csrfToken]
    }
}

struct DynamicCreateVoteOption: Equatable, Sendable {
    let text:String
    let image:String
}

struct DynamicCreateVote: Equatable, Sendable {
    var title:String
    var desc = ""
    var type = 0
    var choiceCount = 1
    var duration:Int
    var options:[DynamicCreateVoteOption]
    var onlyFansLevel = 0
    var publisher = 0
    var voteID:Int?

    // DynamicCreateVoteRequest wraps everything under vote_info; vote_id only
    // appears when an existing poll is being edited.
    func body() -> [String:Any] {
        var info:[String:Any] = ["title":title,"desc":desc,"type":type,"choice_cnt":choiceCount,
            "duration":duration,"only_fans_level":onlyFansLevel,"vote_publisher":publisher,
            "options":options.map { ["opt_desc":$0.text,"img_url":$0.image] }]
        if let voteID { info["vote_id"] = voteID }
        return ["vote_info":info]
    }

    // DynamicCreateVoteDialog: a title, 2...20 filled options, choices within the
    // option count, and a duration between one minute and ninety days.
    var valid:Bool {
        guard !title.trimmed.isEmpty,(2...20).contains(options.count) else { return false }
        guard options.allSatisfy({ !$0.text.trimmed.isEmpty }) else { return false }
        guard (1...options.count).contains(choiceCount) else { return false }
        return (60...(90*24*60*60)).contains(duration)
    }
}

enum DynamicVoteRules {
    // getVoteInfo wraps the payload under data; a missing vote_info resolves to nil.
    static func payload(_ data:Wire) -> DynamicVotePayload {
        let row = data["vote_info"]
        var options = [DynamicVoteOption]()
        for option in row["options"].list {
            options.append(DynamicVoteOption(index:option["opt_idx"].int,text:option["opt_desc"].text,
                count:option["cnt"].int,image:option["img_url"].text))
        }
        let vote = DynamicVote(voteID:row["vote_id"].int,title:row["title"].text,desc:row["desc"].text,
            endTime:row["end_time"].int,joinCount:row["join_num"].int,choiceCount:row["choice_cnt"].int,
            myVotes:row["my_votes"].list.map(\.int),options:options)
        return DynamicVotePayload(vote:vote,myVotes:data["my_votes"].list.map(\.int))
    }

    // A single-choice vote replaces the selection; a multi-choice vote caps at
    // choice_cnt and ignores an extra tap once the limit is reached.
    static func toggle(_ selected:Set<Int>,index:Int,limit:Int) -> Set<Int> {
        let cap = max(1,limit)
        if cap == 1 { return selected.contains(index) ? [] : [index] }
        if selected.contains(index) {
            var next = selected
            next.remove(index)
            return next
        }
        guard selected.count < cap else { return selected }
        return selected.union([index])
    }

    static func canSubmit(_ vote:DynamicVote,selected:Set<Int>,now:Double,csrf:String) -> Bool {
        guard !csrf.trimmed.isEmpty,!vote.ended(now:now),!vote.voted else { return false }
        let known = selected.filter { index in vote.options.contains { $0.index == index } }
        return !known.isEmpty && known.count <= vote.maxChoices
    }

    static func initialSelection(_ vote:DynamicVote) -> Set<Int> { Set(vote.myVotes) }

    // DynamicAdditional.vote holds the poll; older link cards keep it under
    // major.vote, so both are checked before the card is dropped.
    static func voteID(_ raw:Wire) -> Int {
        let module = raw["modules"]["module_dynamic"]
        let additional = module["additional"]["vote"]["vote_id"].int
        if additional > 0 { return additional }
        return module["major"]["vote"]["vote_id"].int
    }

    // DynamicVoteDialog picks one of four lines: ended, already voted, the
    // multi-choice hint, or the plain participant count.
    static func statusLine(_ vote:DynamicVote,now:Double) -> String {
        let joined = String(vote.joinCount) + " 人参与"
        if vote.ended(now:now) { return "投票已结束 · " + joined }
        if vote.voted { return "已投票 · " + joined }
        if vote.multi { return "最多选 " + String(vote.maxChoices) + " 项 · " + joined }
        return joined
    }
}
