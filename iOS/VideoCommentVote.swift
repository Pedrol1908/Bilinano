// GPL-3.0 · VideoCommentVoteCard, DynamicVoteDialog and DynamicVoteRepository.
import SwiftUI

struct VideoCommentVote:View {
    let page:VideoCommentPage
    let card:DynamicVote
    let current:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false
    @State private var selection:Option?
    @State private var vote:DynamicVote?
    @State private var choices = Set<Int>()
    @State private var busy = false
    @State private var message:String?
    @State private var attempt = 0
    private var ballot:CommandBallots.Key? {
        CommandBallots.Key(scope:page.session,vote:card.voteID)
    }
    private var receipt:CommandBallots.State? { library.commandBallots.state(ballot) }
    private struct Option:Identifiable {
        let id = UUID()
        let index:Int
    }
    private var valid:Bool {
        current() && page.session == library.historyScope && page.header?.card?.voteID == card.voteID &&
            !hidden && !library.privacy.locked && !library.showLogin
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            Text(card.heading).font(.headline)
            Text(DynamicVoteRules.statusLine(card,now:Date.now.timeIntervalSince1970))
                .font(.subheadline).foregroundStyle(.secondary)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    ForEach(card.options,id:\.index) { option in
                        Button {
                            guard valid,!busy else { return }
                            vote = nil
                            message = nil
                            choices = []
                            selection = Option(index:option.index)
                        } label: {
                            VStack(alignment:.leading,spacing:5) {
                                let selected = receipt?.choices?.contains(option.index) ?? card.myVotes.contains(option.index)
                                Text((selected ? "✓ " : "") + option.text).font(.subheadline.bold())
                                Text("\(VideoCommentHeaderPolicy.percent(option,in:card))%").monospacedDigit()
                            }.frame(minWidth:120,maxWidth:210,minHeight:52,alignment:.leading)
                                .padding(10).background(Color.accentColor.opacity(0.12),in:.rect(cornerRadius:10))
                        }.buttonStyle(.plain).disabled(!valid || busy)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
        .background(.quaternary,in:.rect(cornerRadius:14))
        .sheet(item:$selection) { selected in
            NavigationStack {
                Form {
                    if let vote {
                        Section {
                            Text(vote.heading).font(.headline)
                            if !vote.desc.isEmpty,vote.desc != vote.title { Text(vote.desc) }
                            Text(DynamicVoteRules.statusLine(vote,now:Date.now.timeIntervalSince1970))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section {
                            ForEach(vote.options,id:\.index) { option in
                                Button {
                                    choices = DynamicVoteRules.toggle(choices,index:option.index,limit:vote.maxChoices)
                                } label: {
                                    HStack {
                                        Image(systemName:choices.contains(option.index) ? "checkmark.circle.fill" : "circle")
                                        Text(option.text)
                                        Spacer()
                                        Text(Format.count(max(0,option.count))).foregroundStyle(.secondary)
                                    }
                                }.disabled(busy || receipt != nil || vote.voted || vote.ended(now:Date.now.timeIntervalSince1970))
                            }
                        }
                        if !vote.voted && !vote.ended(now:Date.now.timeIntervalSince1970) {
                            if page.session.primary == 0 { Text("请登录后参与投票") }
                            else if let receipt {
                                if receipt.busy { Text("正在提交或查询投票…") }
                                else {
                                    Text(receipt.choices == nil ? "提交结果暂未确认" : "本次会话已投票，等待票数更新")
                                    if message == nil {
                                        Button("查询投票结果") { attempt += 1 }.disabled(busy)
                                    }
                                }
                            } else {
                                Button(busy ? "正在提交…" : "确认投票") {
                                    guard ready(selected),!busy,!choices.isEmpty else { return }
                                    busy = true
                                    Task { await submit(vote,for:selected) }
                                }.disabled(choices.isEmpty || busy || !ready(selected))
                            }
                        }
                    } else if message == nil { ProgressView("读取投票信息") }
                    if let message {
                        Text(message)
                        Button("刷新投票信息") { attempt += 1 }.disabled(busy)
                    }
                }
                .navigationTitle("评论区投票").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { selection = nil }.disabled(busy) }
                .task(id:attempt) { await refresh(selected) }
            }.interactiveDismissDisabled(busy).presentationDetents([.medium,.large])
        }
        .onChange(of:valid) { if !valid { selection = nil } }
    }
    private func ready(_ item:Option) -> Bool { valid && selection?.id == item.id && phase == .active }
    private func refresh(_ item:Option) async {
        guard valid,!busy else { return }
        message = nil
        vote = nil
        let key = ballot
        let read = key.flatMap { library.commandBallots.begin($0,reading:true) }
        var results:Set<Int>?
        defer {
            if let key,let read { library.commandBallots.finish(key,token:read,choices:results) }
        }
        do {
            let data = try await Service.shared.scopedRequest(.getVoteInfo,["vote_id":String(card.voteID)],scope:page.session)
            guard !Task.isCancelled,valid,selection?.id == item.id else { return }
            guard let value = DynamicVoteRules.payload(data).resolved,
                  VideoCommentHeaderPolicy.usable(value,id:card.voteID) else { throw Failure("投票信息不可用") }
            if value.voted { results = Set(value.myVotes) }
            else if read != nil { message = "暂未查到本人结果，请稍后再查询" }
            choices = VideoCommentHeaderPolicy.selection(value,initial:item.index)
            vote = value
            page.updateCard(value)
        } catch {
            if !Task.isCancelled,selection?.id == item.id { message = "投票信息加载失败" }
        }
    }
    private func submit(_ value:DynamicVote,for item:Option) async {
        defer { busy = false }
        guard ready(item),!value.voted,!value.ended(now:Date.now.timeIntervalSince1970),
              let key = ballot,key.id == value.voteID,key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
              let token = library.commandBallots.begin(key) else { return }
        do {
            let response = try await Service.shared.submitCommentVote(value,options:choices,scope:page.session)
            guard library.commandBallots.finish(key,token:token,choices:Set(response.myVotes)),
                  valid,selection?.id == item.id else { return }
            vote = response
            choices = Set(response.myVotes)
            page.updateCard(response)
        } catch {
            guard library.commandBallots.finish(key,token:token,rejected:!(error is CommandBallots.Unconfirmed)),
                  valid,selection?.id == item.id else { return }
            message = error is CancellationError ? "会话已变化，请刷新投票信息" : error.localizedDescription
        }
    }
}
