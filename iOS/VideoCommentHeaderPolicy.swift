// GPL-3.0 · ReplyPageControl and ReplyVoteCard, VideoCommentVoteCard and DynamicVoteDialog.
import Foundation

struct VideoCommentHeaderPolicy:Equatable,Sendable {
    let notice,empty,mainHint,replyHint:String
    let disabled:Bool
    var card:DynamicVote?
    init(_ page:Wire) {
        let control = page["control"]
        let standard = ["热门评论","最热评论","最新评论"]
        func display(_ key:String) -> String {
            let value = control[key].text.trimmed
            return standard.contains(value) ? "" : value
        }
        var title = display("title")
        if title.isEmpty && control["web_selection"].yes { title = "精选评论" }
        let extra = display("show_text")
        notice = [title,extra == title ? "" : extra].filter { !$0.isEmpty }.joined(separator:" · ")
        let blank = control["empty_background_text_plain"].text + control["empty_background_text_highlight"].text
        empty = blank.trimmed.or(control["bg_text"].text.trimmed)
        mainHint = control["root_input_text"].text.trimmed
        replyHint = control["child_input_text"].text.trimmed
        disabled = control["input_disable"].yes
        let vote = page["vote_card"]
        var seen = Set<Int>()
        let options = vote["options"].list.compactMap { value -> DynamicVoteOption? in
            let text = value["desc"].text.trimmed
            guard let id = value["idx"].actionCount.intValue,id >= 0,!text.isEmpty,
                  seen.insert(id).inserted else { return nil }
            return .init(index:id,text:text,count:max(0,value["count"].int),image:"")
        }
        let picked = vote["my_vote_option"].actionCount.intValue
        let id = vote["vote_id"].int
        guard id > 0,!options.isEmpty else { card = nil; return }
        card = DynamicVote(voteID:id,title:vote["title"].text,desc:"",endTime:0,
            joinCount:max(0,vote["count"].int),choiceCount:1,
            myVotes:picked.map { seen.contains($0) ? [$0] : [] } ?? [],options:options)
    }
    static func percent(_ option:DynamicVoteOption,in vote:DynamicVote) -> Int {
        let total = vote.options.reduce(0.0) { $0 + Double(max(0,$1.count)) }
        guard total > 0 else { return 0 }
        return Int((min(1,Double(max(0,option.count))/total)*100).rounded())
    }
    static func selection(_ vote:DynamicVote,initial:Int) -> Set<Int> {
        if vote.voted { return Set(vote.myVotes) }
        return vote.option(initial) == nil ? [] : [initial]
    }
    static func usable(_ vote:DynamicVote,id:Int) -> Bool {
        let options = Set(vote.options.map(\.index))
        return id > 0 && vote.voteID == id && !options.isEmpty && options.count == vote.options.count &&
            options.allSatisfy { $0 >= 0 } && Set(vote.myVotes).isSubset(of:options)
    }
}
