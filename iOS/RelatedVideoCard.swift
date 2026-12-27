// GPL-3.0 · RelatedVideoItem.kt / RelatedVideoGridRow.
import SwiftUI
import UIKit

struct RelatedVideoCard:View {
    private typealias Policy = RelatedVideoCardPolicy
    let engine:Transport
    let item:Media
    let parent:Media
    let seat:UUID
    let scope:HistoryScope
    let stacked:Bool
    let followsOwner:Bool?
    let open:() -> Void
    let visitOwner:(Media) -> Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("coverRatio") private var ratioID = CardRatio.standard.rawValue
    @AppStorage("homeHiddenBvids") private var hiddenVideos = ""
    @AppStorage("homeHiddenMids") private var hiddenAuthors = ""
    @AppStorage("homeHiddenKeywords") private var hiddenWords = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var pending:Confirmation?
    @State private var summary:VideoSummaryPolicy.Visit?
    @State private var bpxChoice:BpxRowChoice?
    private enum Change {
        case later(Bool),hide(Policy.Filter),remove(UUID)
    }
    private struct Confirmation {
        let scope:HistoryScope
        let parent:String
        let row:Media
        let change:Change
        var text:String {
            switch change {
            case .hide(let filter):
                return filter.explanation(row) + "\n仅影响本机首页和相关推荐，不会向哔哩哔哩提交反馈。可在设置中清除。"
            case .later(let add):
                return (add ? "将「\(row.title)」加入" : "将「\(row.title)」移出") + "当前账号的稍后再看？"
            case .remove:return "将「\(row.title)」移出待播队列？"
            }
        }
        var destructive:Bool {
            if case .later(true) = change { return false }
            return true
        }
    }
    private var current:Bool {
        scope.accepts(library.historyScope,loggedIn:library.account?.id) && !library.privacy.locked &&
        !library.showLogin && library.activeVideo === engine && engine.seat.detail == seat &&
        engine.source?.key == parent.key && engine.detailConfirmed && !engine.offline && !engine.live &&
        !engine.inPictureInPicture && !engine.inFullScreen && engine.recommendations.contains(item)
    }
    private var available:Bool { phase == .active && current && pending == nil && summary == nil && bpxChoice == nil }
    private var followed:Bool {
        guard scope.primary > 0,!privateMode,item.mid > 0 else { return false }
        guard scope == library.historyScope,!library.privacy.locked,item.mid != scope.primary else { return false }
        if item.mid == parent.mid,let followsOwner { return followsOwner }
        if let target = MemberFollow.Target(engine.episodeGuide,source:parent,mid:item.mid,scope:scope,
                                            offline:engine.offline) {
            switch library.memberFollows.state(target) {
            case .following,.mutual:return true
            case .notFollowing,.blocked,.quiet,.writing,.failed:return false
            case .unknown,.loading:break
            }
        }
        return library.relatedFollowing.badge(item.mid,scope:scope,now:ProcessInfo.processInfo.systemUptime)
    }
    private var later:Bool { library.later.contains { $0.id == item.id } }
    private var queued:Bool { engine.upcoming.items.contains { VideoUpNext.matches($0,item) } }
    private func confirm(_ change:Change) {
        guard available else { return }
        pending = Confirmation(scope:scope,parent:parent.key,row:item,change:change)
    }
    private func commit(_ request:Confirmation) {
        pending = nil
        guard current,phase == .active,request.scope == scope,request.parent == parent.key,request.row == item else { return }
        switch request.change {
        case .hide(let filter):
            let old = Policy.Hidden(videos:hiddenVideos,authors:hiddenAuthors,words:hiddenWords)
            let next = old.applying(filter,to:item,confirmed:true)
            if next.authors != old.authors { hiddenAuthors = next.authors }
            if next.words != old.words { hiddenWords = next.words }
            if next.videos != old.videos { hiddenVideos = next.videos }
        case .later(let add):
            Task { @MainActor in
                guard current,phase == .active,later != add,!library.changing.contains(item.id) else { return }
                await library.setLater(item,add:add)
            }
        case .remove(let revision):
            guard engine.canShowDrawer,queued,engine.upcoming.revision == revision else { return }
            engine.editDrawer(revision) { queue in
                if let row = queue.items.first(where:{ VideoUpNext.matches($0,item) }) { queue.remove(row) }
            }
        }
    }
    @ViewBuilder private var queueActions:some View {
        let state = engine.upcoming
        let revision = state.revision
        if engine.canShowDrawer,VideoUpNext.valid(item,current:parent) {
            if state.designated != item.key {
                Button("下一条播放",systemImage:"forward.end") {
                    guard available else { return }
                    engine.putInDrawer(item,first:true,revision:revision)
                }
            }
            if let index = state.items.firstIndex(where:{ VideoUpNext.matches($0,item) }) {
                Menu("编辑待播队列",systemImage:"list.bullet") {
                    if index > 0 {
                        Button("上移") {
                            if available { engine.editDrawer(revision) { $0.move(index,to:index-1) } }
                        }
                    }
                    if index+1 < state.items.count {
                        Button("下移") {
                            if available { engine.editDrawer(revision) { $0.move(index,to:index+1) } }
                        }
                    }
                    Button("移出待播队列",role:.destructive) { confirm(.remove(revision)) }
                }
            } else {
                Button("加入待播队列",systemImage:"text.append") {
                    guard available else { return }
                    engine.putInDrawer(item,first:false,revision:revision)
                }
            }
        }
    }
    @ViewBuilder private var actions:some View {
        if let code = CardVideoID(item.bv)?.bvid {
            Button("复制 " + code,systemImage:"doc.on.doc") {
                guard available else { return }
                UIPasteboard.general.string = code
            }
        }
        if item.episode == 0 {
            let add = !later
            Button(add ? "稍后再看" : "移出稍后再看",systemImage:add ? "clock" : "clock.badge.checkmark") {
                guard available else { return }
                if library.account == nil { library.showLogin = true }
                else if later != add { confirm(.later(add)) }
            }.disabled(library.changing.contains(item.id))
        }
        queueActions
        if available,item.kind == .video,item.episode == 0,!item.bv.isEmpty {
            BpxRowMenu(options:.video(item,target:.related),selection:$bpxChoice)
        }
        if let visit = VideoSummaryPolicy.Visit(item,scope:scope,seat:seat) {
            Button("AI 总结",systemImage:"sparkles") {
                guard available else { return }
                summary = visit
            }
        }
        if let author = Media.author(item.mid,Policy.owner(item),item.avatar) {
            Button("访问 " + author.name,systemImage:"person") {
                guard available else { return }
                visitOwner(author)
            }
        }
        Divider()
        Button("加入听视频",systemImage:"headphones") { if available { library.enqueue(item) } }
        if let url = item.link { ShareLink(item:url) { Label("分享",systemImage:"square.and.arrow.up") } }
        if item.episode == 0 {
            Menu("本机推荐偏好",systemImage:"eye.slash") {
                ForEach(Array(Policy.filters(item).enumerated()),id:\.offset) { _,filter in
                    Button(filter.label) { confirm(.hide(filter)) }
                }
            }
        }
    }
    private var cover:some View {
        let ratio = CardRatio(rawValue:ratioID) ?? .standard
        let progress = ProgressDisplayPolicy.resolve(server:item.progress,duration:item.duration,
                                      localMs:library.savedPosition(item) * 1000,viewedAt:item.viewedAt)
        return CardPoster(sources:ratio.sources(item),fit:ratio == .wide)
            .aspectRatio(ratio.ratio,contentMode:.fit)
            .overlay(alignment:.bottomTrailing) {
                if item.duration > 0 {
                    Text(Format.clock(item.duration)).monospacedDigit().font(.caption2.weight(.medium))
                        .foregroundStyle(.white).padding(.horizontal,5).padding(.vertical,2)
                        .background(.black.opacity(0.64),in:.rect(cornerRadius:4)).padding(6)
                }
            }
            .overlay(alignment:.topLeading) {
                if item.portrait {
                    Text("竖屏").font(.caption2).foregroundStyle(.white).padding(3)
                        .background(.black.opacity(0.55),in:.rect(cornerRadius:4)).padding(6)
                }
            }
            .overlay { SponsorFeedBadge(bvid:item.bv,offline:false,alignment:.topTrailing) }
            .overlay(alignment:.bottomLeading) {
                if progress.showBar {
                    GeometryReader { proxy in
                        Rectangle().fill(.tint).frame(width:proxy.size.width * progress.fraction)
                    }.frame(height:3)
                }
            }
            .clipShape(.rect(cornerRadius:9))
            .frame(width:stacked ? nil : 140)
    }
    private var metadata:some View {
        VStack(alignment:.leading,spacing:5) {
            Text(item.title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                .lineLimit(2,reservesSpace:!stacked).frame(maxWidth:.infinity,alignment:.leading)
            HStack(spacing:4) {
                if !item.avatar.isEmpty {
                    AsyncImage(url:item.avatar.secureURL) { image in image.resizable().scaledToFill() }
                        placeholder:{ Color.secondary.opacity(0.12) }
                        .frame(width:16,height:16).clipShape(Circle()).accessibilityHidden(true)
                }
                if followed { Text("已关注").font(.caption2).foregroundStyle(.tint) }
                Text(Policy.owner(item)).truncationMode(.tail)
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(.trailing,30)
            HStack(spacing:6) {
                Label(Format.stat(item.views),systemImage:"play.rectangle")
                Label(Format.stat(item.danmaku),systemImage:"text.bubble")
                if item.date > 0 { Text(Policy.published(item.date)) }
            }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .minimumScaleFactor(0.78).padding(.trailing,34)
        }
    }
    var body:some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) :
                               AnyLayout(HStackLayout(alignment:.center,spacing:10))
        Button {
            guard available else { return }
            open()
        } label: {
            layout { cover; metadata }
                .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { actions }
        .overlay(alignment:.bottomTrailing) {
            Menu { actions } label: {
                Image(systemName:queued && engine.canShowDrawer ? "checkmark.circle.fill" : "ellipsis")
                    .font(.body.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width:38,height:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("相关推荐操作")
                .accessibilityIdentifier("related-actions-\(item.key)")
        }
        .padding(.horizontal,Policy.cardInset).padding(.vertical,stacked ? 7 : 6)
        .alert("确认操作",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),
               presenting:pending) { request in
            Button("确认",role:request.destructive ? .destructive : nil) { commit(request) }
            Button("取消",role:.cancel) {}
        } message: { request in Text(request.text) }
        .sheet(item:$summary) { visit in
            RelatedSummaryPreview(visit:visit,valid:{
                current && summary?.id == visit.id && visit.item == item && visit.seat == seat && visit.scope == scope
            })
        }
        .bpxRowPanel($bpxChoice,options:.video(item,target:.related))
        .onChange(of:item.key) { bpxChoice = nil }
        .onChange(of:current) {
            if !current { pending = nil; summary = nil; bpxChoice = nil }
        }
    }
}

// Read-only. Never use the parent detail's seek or create-note actions for
// the recommendation; the parent AVPlayer still owns the current timeline.
private struct RelatedSummaryPreview:View {
    let visit:VideoSummaryPolicy.Visit
    let valid:() -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var ticket = UUID()
    @State private var result:VideoSummaryPolicy.State = .loading
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text(visit.item.title).font(.headline)
                    if case .available(let content) = result {
                        Text(content.summary).lineSpacing(4).textSelection(.enabled)
                        Text("由哔哩哔哩 AI 生成，内容仅供参考。").font(.footnote).foregroundStyle(.secondary)
                    } else if let prompt = VideoSummaryPolicy.prompt(result,next:nil) {
                        if result == .loading { ProgressView() }
                        Text(prompt.title).font(.headline)
                        Text(prompt.message).foregroundStyle(.secondary)
                        if let action = prompt.action {
                            Button(action) {
                                guard valid(),phase == .active,result != .loading else { return }
                                result = .loading
                                ticket = UUID()
                            }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding()
            }
            .navigationTitle("AI 总结").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .presentationDetents([.medium,.large]).presentationDragIndicator(.visible)
        .onChange(of:valid(),initial:true) { if !valid() { dismiss() } }
        .task(id:ticket) { [ticket] in
            guard valid(),result == .loading else { return }
            do {
                let data = try await Service.shared.scopedRequest(.getAiConclusion,visit.fields,
                                                                  scope:visit.scope,signed:true)
                guard !Task.isCancelled,valid(),self.ticket == ticket else { return }
                let response = VideoSummaryPolicy.response(data)
                if case .available(let content) = response,content.summary.isEmpty { result = .empty }
                else { result = response }
            } catch {
                guard !Task.isCancelled,valid(),self.ticket == ticket else { return }
                if let failure = VideoSummaryPolicy.failure(error) { result = failure }
                else { dismiss() }
            }
        }
    }
}
