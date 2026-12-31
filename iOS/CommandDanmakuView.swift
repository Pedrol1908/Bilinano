// GPL-3.0 · CommandDanmakuOverlay and VideoPlayerSectionHosts (BiliPai 711).
import SwiftUI

private struct CommandCardPosition:LayoutValueKey {
    struct Slot:Equatable,Sendable {
        let card:CommandDanmaku
        let viewport:CGRect
    }
    static let defaultValue:Slot? = nil
}

// Measure once before placement. A newly appearing vote must not briefly
// occupy the top-left of the video, then move underneath a different tap.
private struct CommandCardLayer:Layout {
    let surface:CGSize
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize { surface }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        var above:[CGRect] = []
        for child in subviews.reversed() {
            guard let slot = child[CommandCardPosition.self] else { continue }
            let available = ProposedViewSize(slot.viewport.size)
            let size = child.sizeThatFits(available)
            let frame = slot.card.frame(in:slot.viewport,card:size,above:above)
            child.place(at:CGPoint(x:bounds.minX+frame.minX,y:bounds.minY+frame.minY),
                        anchor:.topLeading,proposal:available)
            above.append(frame)
        }
    }
}

struct CommandDanmakuOverlay:View {
    enum Action {
        case link,like,coin,favorite,follow,select(CommandDanmaku.Option)
        var title:String {
            switch self {
            case .link: return "打开关联视频"
            case .like: return "点赞当前视频"
            case .coin: return "选择投币数量"
            case .favorite: return "选择收藏夹"
            case .follow: return "关注当前视频的 UP 主"
            case .select: return "提交"
            }
        }
    }
    struct Prompt:Identifiable {
        let id = UUID()
        let buttons:UUID
        let visit:CommandDanmaku.Visit
        var source:BulletWindow.Source { visit.source }
        let card:CommandDanmaku
        let action:Action
        var question:String {
            if case .select = action { return card.kind == .grade ? "确认提交评分？" : "确认提交投票？" }
            return action.title+"？"
        }
        var detail:String {
            switch action {
            case .link: return card.title+"\n"+card.bvid
            case .select(let option):
                let choice = card.kind == .grade ? "\(option.id) 分（满分 10 分）" : option.label
                return card.displayTitle+"\n你选择了 "+choice
            default: return ""
            }
        }
    }

    let engine:Transport
    let visit:CommandDanmaku.Visit
    let reactions:VideoResponseState?
    let busy:Bool
    let allowFollow:Bool
    let landscapeWindow:Bool
    let confirmed:(Prompt) -> Void
    @Environment(Library.self) private var library
    @AppStorage("dmScale") private var scale = 1.0
    @AppStorage("privateMode") private var privateMode = false
    @State private var prompt:Prompt?
    @State private var lastControls:CommandDanmaku.Controls.Sample?
    @State private var mounted = false
    @State private var buttons = UUID()
    private var current:CommandDanmaku.Visit? {
        mounted ? engine.commandVisit(custom:visit.custom) : nil
    }
    private func canTouch(_ card:CommandDanmaku) -> Bool {
        prompt == nil && engine.commandCards.allows(card,from:visit,current:current,touchAt:engine.bulletMediaTime)
    }
    private func request(_ card:CommandDanmaku,_ action:Action) {
        guard canTouch(card) else { return }
        if case .select(let option) = action {
            guard library.commandBallots.state(CommandBallots.Key(card,source:visit.source)) == nil,
                  engine.commandCards.selected(card) == nil,!engine.commandCards.waiting(card) else { return }
            guard card.accepts(option) else {
                if card.poll?.closed(now:Date.now.timeIntervalSince1970) == true { engine.notice = "投票已结束" }
                return
            }
        }
        if case .link = action {
            guard !card.bvid.isEmpty else { return }
        } else {
            guard !privateMode else { engine.notice = "隐私模式下无法提交互动"; return }
            guard library.account != nil else { library.showLogin = true; return }
        }
        prompt = Prompt(buttons:buttons,visit:visit,card:card,action:action)
    }
    private func query(_ card:CommandDanmaku) {
        guard canTouch(card),!privateMode else { return }
        Task {
            guard current == visit,!privateMode else { return }
            await engine.queryCommand(card,visit:visit)
        }
    }
    private func loadPoll(_ card:CommandDanmaku,rendered:UUID) async -> Bool {
        guard rendered == buttons,!privateMode,!library.showLogin,current == visit,
              let scope = visit.source.scope,scope == library.historyScope,
              engine.commandCards.allows(card,from:visit,current:current,touchAt:engine.bulletMediaTime),
              !engine.commandCards.waiting(card),!Endpoint.getVoteInfo.post else { return false }
        let receipt = library.commandBallots.state(CommandBallots.Key(card,source:visit.source))
        let choices = engine.commandCards.choices(card,receipt:receipt)
        guard card.needsVoteInfo(choices:choices,receipt:receipt) else { return false }
        do {
            let data = try await Service.shared.scopedRequest(.getVoteInfo,["vote_id":String(card.ballotID)],scope:scope)
            guard !Task.isCancelled,rendered == buttons,current == visit,!privateMode,
                  library.commandBallots.state(CommandBallots.Key(card,source:visit.source)) == receipt,
                  let value = DynamicVoteRules.payload(data).resolved else { return false }
            return engine.applyCommandVote(value,to:card,visit:visit)
        } catch { return false }
    }
    private func resetInput() {
        buttons = UUID()
        prompt = nil
    }
    var body:some View {
        GeometryReader { geometry in
            let layout = CommandDanmaku.Controls(source:visit.source,surface:geometry.size,full:visit.full,
                                                landscapeWindow:landscapeWindow,chapters:!engine.chapters.isEmpty)
            let controls = CommandDanmaku.Controls.Sample(layout:layout,height:engine.bulletChrome.bottom)
            let reserve = controls.retaining(lastControls)?.height ?? layout.initialHeight
            let rendered = buttons
            // Render the same window on pause; the player clock is never
            // shifted by the user's ordinary danmaku time correction.
            TimelineView(.animation(minimumInterval:0.08,paused:!engine.playing || engine.buffering)) { _ in
                let _ = engine.seekRevision
                let _ = engine.clock
                let media = engine.bulletMediaTime
                let cards = engine.commandCards.active(at:media)
                CommandCardLayer(surface:geometry.size) {
                    ForEach(cards) { row in
                        let box = row.viewport(video:engine.bulletBounds,surface:geometry.size,bottom:reserve)
                        if box.width >= 96 && box.height >= 44 {
                            let receipt = library.commandBallots.state(CommandBallots.Key(row,source:visit.source))
                            CommandDanmakuCard(item:row,box:box,scale:scale.isFinite ? min(2,max(0.3,scale)) : 1,
                                choices:engine.commandCards.choices(row,receipt:receipt),
                                stats:engine.commandCards.summary(row),receipt:receipt,
                                submitting:engine.commandCards.waiting(row) || receipt?.busy == true,reactions:reactions,
                                busy:busy,allowFollow:allowFollow,loggedIn:library.account != nil,
                                canRead:mounted && !privateMode && !library.showLogin,
                                loadPoll:{ await loadPoll(row,rendered:rendered) },
                                choose:{ if rendered == buttons { request(row,$0) } },
                                query:{ if rendered == buttons { query(row) } },close:{
                                    if rendered == buttons,canTouch(row) { engine.dismissCommand(row,source:visit.source) }
                                })
                                .layoutValue(key:CommandCardPosition.self,
                                             value:CommandCardPosition.Slot(card:row,viewport:box))
                        }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }
            .id(buttons)
            .onChange(of:layout) { resetInput() }
            .onChange(of:controls,initial:true) { _,sample in
                let next = sample.retaining(lastControls)
                if next != lastControls { lastControls = next }
            }
        }
        .clipped()
        .alert(item:$prompt) { value in
            let name = engine.source?.name ?? ""
            let label = value.detail.isEmpty ? (name.isEmpty ? "当前视频" : name) : value.detail
            return Alert(title:Text(verbatim:value.question),message:Text(verbatim:label),
                primaryButton:.default(Text(verbatim:value.action.title)) {
                    guard value.buttons == buttons,engine.commandCards.allows(value.card,from:value.visit,current:current) else { return }
                    confirmed(value)
                },secondaryButton:.cancel(Text("取消")))
        }
        .onChange(of:visit) { resetInput() }
        .onChange(of:engine.bulletScrubRevision) { resetInput() }
        .onChange(of:engine.commandCards.items) {
            if let prompt,!engine.commandCards.contains(prompt.card) { resetInput() }
        }
        .onChange(of:privateMode) { resetInput() }
        .onAppear { mounted = true }
        .onDisappear { mounted = false; resetInput() }
    }
}

private struct CommandDanmakuCard:View {
    let item:CommandDanmaku
    let box:CGRect
    let scale:Double
    let choices:Set<Int>
    private var selected:Int? { choices.min() }
    let stats:CommandDanmaku.Stats
    let receipt:CommandBallots.State?
    let submitting:Bool
    let reactions:VideoResponseState?
    let busy:Bool
    let allowFollow:Bool
    let loggedIn:Bool
    let canRead:Bool
    let loadPoll:() async -> Bool
    let choose:(CommandDanmakuOverlay.Action) -> Void
    let query:() -> Void
    let close:() -> Void
    private struct VoteRead:Equatable {
        let card:CommandDanmaku
        let choices:Set<Int>
        let attempt:UInt
    }
    @State private var attempt:UInt = 0
    @State private var failedRead:VoteRead?
    private var read:VoteRead? {
        guard canRead,!submitting,item.needsVoteInfo(choices:choices,receipt:receipt) else { return nil }
        return VoteRead(card:item,choices:choices,attempt:attempt)
    }
    private var width:CGFloat {
        let requested:CGFloat
        switch item.kind {
        case .grade: requested = 194
        case .vote: requested = 144
        case .attention:
            let slots:CGFloat = item.triple ? 132 : (allowFollow ? 44 : 132)
            let follow:CGFloat = item.attention != 1 && allowFollow ? followWidth+8 : 0
            requested = slots+follow+44
        default: requested = 220
        }
        return min(requested,box.width)
    }
    private var ballotHeight:CGFloat {
        let required = item.kind == .vote ? CGFloat(38*max(1,item.options.count)+34) : 102
        return min(max(0,box.height-54),required)
    }
    private func icon(_ symbol:String,_ name:String,_ action:CommandDanmakuOverlay.Action,
                      state:Bool?,blocked:Bool) -> some View {
        let active = state == true
        let value = loggedIn && state == nil ? "正在读取\(name)状态" : (active ? "已\(name)" : "未\(name)")
        return Button { choose(action) } label: {
            Image(systemName:symbol).frame(width:44,height:32).contentShape(Rectangle())
                .foregroundStyle(active ? Color.pink : Color.white)
        }
        .disabled(busy || blocked)
        .accessibilityLabel(Text(verbatim:name))
        .accessibilityValue(Text(verbatim:value))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
    private var followWidth:CGFloat { CGFloat(66+36*max(0,scale-1)) }
    private var attentionButtons:some View {
        HStack(spacing:8) {
            if item.triple {
                HStack(spacing:0) {
                    icon("hand.thumbsup.fill","点赞",.like,
                         state:reactions?.liked,blocked:loggedIn && reactions?.liked != false)
                    icon("c.circle.fill","投币",.coin,state:(reactions?.coins).map { $0 > 0 },blocked:false)
                    icon("star.fill","收藏",.favorite,state:reactions?.favorite,blocked:false)
                }
            } else if !allowFollow {
                Text(verbatim:item.title).lineLimit(2).multilineTextAlignment(.center).frame(width:132)
            } else {
                Group {
                    if item.icon.isEmpty { Image(systemName:"person.crop.circle.fill") }
                    else { Cover(item.icon,symbol:"person.crop.circle.fill").frame(width:24,height:24).clipShape(Circle()) }
                }.frame(width:44,height:32).accessibilityHidden(true)
            }
            if item.attention != 1,allowFollow {
                let followed = reactions?.follows == true
                let waiting = loggedIn && reactions?.follows == nil
                Button { choose(.follow) } label: {
                    HStack(spacing:4) {
                        if !followed && !waiting { Image(systemName:"plus").accessibilityHidden(true) }
                        Text(followed ? "已关注" : "关注").lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .frame(width:followWidth,height:32,alignment:.center).contentShape(.rect)
                    .background(followed ? Color.white.opacity(0.2) : Color.pink.opacity(0.8),in:.capsule)
                }.disabled(busy || waiting || followed)
                    .accessibilityLabel("关注")
                    .accessibilityValue(waiting ? "正在读取关注状态" : (followed ? "已关注" : "未关注"))
                    .accessibilityAddTraits(followed ? .isSelected : [])
            }
        }
    }
    private var attention:some View {
        ViewThatFits(in:.horizontal) {
            attentionButtons.fixedSize(horizontal:true,vertical:false)
            ScrollView(.horizontal,showsIndicators:false) { attentionButtons }
                .scrollBounceBehavior(.basedOnSize,axes:.horizontal)
        }.frame(maxWidth:.infinity,alignment:.center).frame(height:32)
    }
    private var grade:some View {
        VStack(alignment:.leading,spacing:2) {
            HStack(spacing:0) {
                ForEach(CommandDanmaku.scores,id:\.self) { value in
                    let option = item.options.first { $0.id == value }
                    Button { if let option { choose(.select(option)) } } label: {
                        Image(systemName:(selected ?? 0) >= value ? "star.fill" : "star")
                            .frame(maxWidth:.infinity,minHeight:32)
                            .foregroundStyle(option == nil ? Color.gray : Color.yellow)
                    }
                    .disabled(submitting || receipt != nil || selected != nil || item.ballotID <= 0 || option == nil)
                    .accessibilityLabel(option == nil ? "\(value / 2) 星，\(value) 分，不可选" : "\(value / 2) 星，\(value) 分")
                    .accessibilityAddTraits(selected == value ? .isSelected : [])
                }
            }
            if let selected { Text("已评 \(selected) 分") }
            if let count = stats.count { Text("\(count) 人评分") }
            if selected != nil {
                if let average = stats.average { Text("平均 \(average,specifier:"%.1f") 分") }
                else { Text("暂无平均分") }
            }
        }
    }
    private var vote:some View {
        VStack(alignment:.leading,spacing:3) {
            let closed = item.poll?.closed(now:Date.now.timeIntervalSince1970) == true
            ForEach(item.options) { option in
                let picked = choices.contains(option.id)
                let percent:Int? = choices.isEmpty || choices != item.poll?.choices ? nil : item.poll?.percentages[option.id]
                Button { choose(.select(option)) } label: {
                    HStack(spacing:4) {
                        if picked { Image(systemName:"checkmark.circle.fill").accessibilityHidden(true) }
                        Text(verbatim:option.label).lineLimit(3)
                        if let percent {
                            Spacer(minLength:0)
                            Text("\(percent)%").monospacedDigit().fixedSize()
                        }
                    }
                    .frame(maxWidth:.infinity,minHeight:30,alignment:.leading)
                    .padding(.horizontal,5)
                    .background(choices.contains(option.id) ? Color.pink : Color.white.opacity(0.16),in:.rect(cornerRadius:7))
                }.disabled(closed || selected != nil || receipt != nil || submitting || item.ballotID <= 0)
                    .accessibilityLabel(Text(verbatim:option.label))
                    .accessibilityValue(Text(verbatim:percent.map { "\($0)%" } ?? ""))
                    .accessibilityAddTraits(picked ? .isSelected : [])
            }
            if selected != nil { Text("已投票") }
            else if closed { Text("投票已结束") }
            if let read {
                if failedRead == read {
                    Button(item.options.isEmpty ? "重试读取选项" : "刷新票数") { attempt &+= 1 }
                        .frame(maxWidth:.infinity,minHeight:32)
                        .accessibilityHint("只读取投票信息，不会提交投票")
                } else { Text(item.options.isEmpty ? "正在读取选项…" : "正在读取票数…") }
            } else if item.options.isEmpty && receipt == nil { Text("暂无可选项") }
        }
        .task(id:read) { [read] in
            failedRead = nil
            guard let read else { return }
            let updated = await loadPoll()
            if !Task.isCancelled,!updated { failedRead = read }
        }
    }
    @ViewBuilder private var heading:some View {
        if item.kind == .attention { attention }
        else if item.kind == .link,!item.bvid.isEmpty {
            Button { choose(.link) } label: {
                Label { Text(verbatim:item.title).lineLimit(3) } icon: { Image(systemName:"play.rectangle.fill") }
            }.accessibilityHint("确认后打开关联视频")
        } else {
            Text(verbatim:item.displayTitle).lineLimit(3).multilineTextAlignment(.leading)
        }
    }
    private var closeButton:some View {
        Button(action:close) {
            Image(systemName:"xmark").font(.caption.bold()).frame(width:30,height:32).contentShape(Rectangle())
        }.accessibilityLabel("关闭互动弹幕")
    }
    @ViewBuilder private var ballot:some View {
        if receipt == .unknown {
            Button(action:query) {
                Label("查询结果",systemImage:"arrow.clockwise")
                    .frame(maxWidth:.infinity,minHeight:36).contentShape(Rectangle())
            }
            .accessibilityHint("仅读取本人结果，不会重新提交")
            .accessibilityIdentifier("command-result-"+item.id)
            Text("提交结果暂未确认")
        } else if case .some(.reading(_)) = receipt {
            Text("正在查询…")
        } else if submitting {
            Text("正在提交…")
        }
        if item.kind == .grade { grade } else { vote }
    }
    var body:some View {
        let interactive = item.kind == .grade || item.kind == .vote
        VStack(alignment:.leading,spacing:2) {
            if interactive,ballotHeight < 44 {
                // A clipped grade viewport can be just 44pt tall. Scroll
                // its title with the choices, leaving close independently
                // reachable without covering a voting or retry target.
                HStack(alignment:.top,spacing:2) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:4) { heading; ballot }
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height:max(32,box.height-12))
                    closeButton
                }
            } else {
                HStack(spacing:2) {
                    heading.frame(maxWidth:.infinity,alignment:item.kind == .attention ? .center : .leading)
                        .frame(maxHeight:interactive ? 38 : nil)
                    closeButton
                }
                if interactive {
                    ScrollView { ballot }.scrollBounceBehavior(.basedOnSize).frame(height:ballotHeight)
                }
            }
        }
        .font(.system(size:CGFloat(13*scale),weight:.semibold))
        .padding(6).frame(width:width).frame(maxHeight:box.height,alignment:.top)
        .fixedSize(horizontal:false,vertical:true)
        .foregroundStyle(.white).tint(.white).buttonStyle(.plain)
        .background(Color.black.opacity(0.76),in:.rect(cornerRadius:13))
        .contentShape(Rectangle()).clipped()
        .simultaneousGesture(TapGesture().onEnded { })
        .accessibilityIdentifier("command-danmaku-"+item.id)
    }
}
