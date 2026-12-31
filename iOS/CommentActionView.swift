// GPL-3.0 · ReplyTranslationViewModel, CommentInputDialog and VideoPlaybackViewModel.
import SwiftUI

@MainActor @Observable final class VideoCommentTranslations {
    private(set) var cache = CommentTranslationPolicy.Cache()
    func toggle(_ key:CommentTranslationPolicy.Key) { cache.toggle(key) }
    func fetch(_ key:CommentTranslationPolicy.Key) async throws {
        guard cache.begin(key) else { return }
        do {
            let text = try await Service.shared.translateReply(key)
            try Task.checkCancellation()
            cache.finish(key,message:text)
        } catch {
            cache.finish(key,message:nil)
            throw error
        }
    }
}

struct CommentTranslateButton:View {
    let key:CommentTranslationPolicy.Key
    let session:VideoCommentTranslations
    let current:()->Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var question = false
    @State private var failure:String?
    private var available:Bool {
        current() && !library.privacy.locked && phase == .active && !privateMode &&
            key.scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private func request() {
        guard available else { return }
        failure = nil
        if session.cache.values[key] != nil { session.toggle(key) }
        else { question = true }
    }
    private func confirm() {
        guard available else { return }
        Task {
            guard available else { return }
            do { try await session.fetch(key) }
            catch is CancellationError { return }
            catch {
                guard available else { return }
                failure = (error as? Failure)?.localizedDescription ?? "暂时无法解析译文，请稍后重试"
            }
        }
    }
    var body:some View {
        let state = session.cache.values[key]
        let busy = session.cache.loading(key)
        if !privateMode {
            HStack(spacing:6) {
                if busy { ProgressView().controlSize(.mini) }
                Button(busy ? "翻译中…" : (state?.visible == true ? "查看原文" : "翻译")) { request() }
                    .disabled(!available || busy)
                    .accessibilityIdentifier("comment-translate-"+String(key.rpid))
                if let failure,state == nil { Text(verbatim:failure).foregroundStyle(.secondary) }
            }
            .font(.caption)
            .alert("使用哔哩哔哩评论翻译？",isPresented:$question) {
                Button("取消",role:.cancel) {}
                Button("请求翻译") { confirm() }
            } message: {
                Text("将向 grpc.biliapi.net 发送视频编号、评论类型和评论编号，以及已有的设备标识（如有）。不会发送正文、草稿或登录凭据。")
            }
            .onChange(of:available) { if !available { question = false } }
        }
    }
}

private struct ReplyControlRows:Layout {
    var footer = false
    var borrow = false
    private func layout(_ views:Subviews,width:CGFloat?) -> ReplyThreadPolicy.Flow {
        let sizes = views.map { view in
            let ideal = view.sizeThatFits(.unspecified)
            guard let width,width.isFinite,ideal.width > width else { return ideal }
            return view.sizeThatFits(.init(width:max(0,width),height:nil))
        }
        return ReplyThreadPolicy.Flow(sizes,width:width,footer:footer,borrow:borrow)
    }
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize {
        layout(subviews,width:proposal.width).size
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) {
        for (child,frame) in zip(subviews,layout(subviews,width:bounds.width).frames) {
            child.place(at:CGPoint(x:bounds.minX+frame.midX,y:bounds.minY+frame.midY),
                        anchor:.center,proposal:ProposedViewSize(frame.size))
        }
    }
}

private struct ReplySpecialBadge:View {
    let value:String
    var body:some View {
        Text(verbatim:value).font(.caption2).foregroundStyle(.pink)
            .padding(.horizontal,5).padding(.vertical,2)
            .background(.pink.opacity(0.1),in:.rect(cornerRadius:4))
    }
}

struct CommentMetadataLine:View {
    let item:Remark
    @AppStorage("commentIpLocationEnabled") private var showIP = true
    @AppStorage("commentSexEnabled") private var showSex = false
    private func badge(_ text:String) -> some View {
        Text(verbatim:text).font(.caption2).padding(.horizontal,5).padding(.vertical,2)
            .background(.secondary.opacity(0.1),in:.rect(cornerRadius:4))
    }
    var body:some View {
        let time = Format.age(item.createdAt)
        if !time.isEmpty || item.creatorLiked || (showIP && item.locationBadge != nil) || (showSex && item.sexBadge != nil) {
            ReplyControlRows {
                if !time.isEmpty { Text(time) }
                if showIP,let region = item.locationBadge {
                    badge(region).accessibilityLabel("IP 归属地，"+region)
                }
                if showSex,let sex = item.sexBadge { badge(sex) }
                if item.creatorLiked {
                    ReplySpecialBadge(value:Remark.creatorLike)
                        .accessibilityIdentifier("comment-creator-liked-"+item.id)
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

// Keep delete and both reactions together when the footer wraps.
struct CommentReactionBar:View {
    let id:String
    let reaction:CommentWritePolicy.Reaction
    let busy,replyDisabled,owned:Bool
    let like,dislike,reply,remove:()->Void
    let label:String?
    let conversation:(() -> Void)?
    let conversationDisabled,borrow:Bool
    private func reactions(compact:Bool) -> some View {
        let slot:CGFloat = compact ? 36 : 44
        return HStack(spacing:0) {
            if owned {
                Button(role:.destructive,action:remove) {
                    Image(systemName:"trash").frame(width:slot,height:44).contentShape(.rect)
                }.accessibilityLabel("删除")
            }
            Button(action:like) {
                let layout = compact ? AnyLayout(VStackLayout(spacing:1)) : AnyLayout(HStackLayout(spacing:4))
                layout {
                    Image(systemName:reaction.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    ZStack {
                        ForEach(CommentLocationPolicy.reservedLikes(reaction.likes,liked:reaction.liked),id:\.self) { value in
                            Text(value).hidden().accessibilityHidden(true)
                        }
                        Text(Format.count(reaction.likes))
                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }.frame(minWidth:slot,minHeight:44).contentShape(.rect)
            }.accessibilityLabel(reaction.liked ? "取消点赞" : "点赞")
                .accessibilityValue(String(reaction.likes)).accessibilityIdentifier("comment-like-"+id)
            Button(action:dislike) {
                Image(systemName:reaction.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .frame(width:slot,height:44).contentShape(.rect)
            }.accessibilityLabel(reaction.disliked ? "取消踩" : "踩").accessibilityIdentifier("comment-dislike-"+id)
        }.disabled(busy)
    }
    var body:some View {
        ReplyControlRows(footer:true,borrow:borrow && conversation != nil) {
            Button(action:reply) { Text("回复").frame(minWidth:44,minHeight:44).contentShape(.rect) }
                .accessibilityIdentifier("reply-button-"+id).disabled(replyDisabled)
            if let label { ReplySpecialBadge(value:label) }
            if let conversation {
                Button(action:conversation) {
                    Text("查看对话").frame(minWidth:44,minHeight:44).contentShape(.rect)
                }.disabled(conversationDisabled).accessibilityIdentifier("comment-dialog-"+id)
            }
            ViewThatFits(in:.horizontal) {
                reactions(compact:false).fixedSize(horizontal:true,vertical:false)
                reactions(compact:true)
            }
        }.font(.caption).buttonStyle(.borderless)
    }
}

struct CommentVisibilitySheet:View {
    let key:CommentVisibilityPolicy.Target
    let current:()->Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("logComments") private var logging = false
    @State private var result:CommentVisibilityPolicy.Status?
    @State private var attempt = UUID()
    private var valid:Bool {
        !privateMode && !library.privacy.locked && !library.showLogin &&
            key.scope.accepts(library.historyScope,loggedIn:library.account?.id) && current()
    }
    private func lookup(_ token:UUID) async {
        guard valid else { return }
        result = nil
        let status:CommentVisibilityPolicy.Status
        do { status = try await Service.shared.commentVisibility(key) }
        catch { status = .unknown }
        guard valid,token == attempt,!Task.isCancelled else { return }
        result = status
        if logging { library.recordVisibility(status,for:key) }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:16) {
                    if valid,let result {
                        Image(systemName:result == .visible ? "eye" : "info.circle")
                            .font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
                        Text(result.title).font(.headline)
                        Text(result.detail).font(.callout).foregroundStyle(.secondary)
                        Button("重新查询") { resultRetry() }.buttonStyle(.bordered)
                    } else if valid {
                        ProgressView("正在查询评论可见性")
                        Text("先以访客身份查看，必要时再用发布账号查询。").font(.footnote).foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.center).frame(maxWidth:.infinity).padding()
            }
            .navigationTitle("评论可见性").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("关闭") { dismiss() } } }
        }
        .presentationDetents([.medium,.large])
        .task(id:attempt) { await lookup(attempt) }
        .onChange(of:valid,initial:true) { if !valid { dismiss() } }
    }
    private func resultRetry() { result = nil; attempt = UUID() }
}

// VideoCommentViewModel.sendComment and CommentRepository's read routes.
// Inspect only the current account's server rows. This view cannot publish,
// acknowledge, change the discussion cursor, or clear a draft.
struct CommentPostLookupButton:View {
    let lookup:ReplyThreadPolicy.Posts.Lookup
    let current:()->Bool
    @State private var presented = false
    var body:some View {
        Button(lookup.reply == nil ? "查询我的评论" : "按编号定位",systemImage:"scope") {
            if current() { presented = true }
        }
        .accessibilityIdentifier("comment-post-lookup")
        .sheet(isPresented:$presented) {
            CommentPostLookup(lookup:lookup,current:{ presented && current() })
                .id(lookup.token)
        }
    }
}

private struct CommentPostLookup:View {
    let lookup:ReplyThreadPolicy.Posts.Lookup
    let current:()->Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @State private var rows:[Remark] = []
    @State private var trail = VideoCommentPolicy.PageTrail()
    @State private var cursor:[String:String]?
    @State private var request = UUID()
    @State private var loading = true
    @State private var error:String?
    private var valid:Bool {
        lookup.scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
            !library.privacy.locked && !library.showLogin && phase != .background &&
            privacy == lookup.privacy && current()
    }
    private func start(reset:Bool) {
        guard valid,!loading,phase == .active else { return }
        if reset {
            trail = .init()
            cursor = nil
            rows = []
        }
        error = nil
        loading = true
        request = UUID()
    }
    private func read(_ id:UUID) async {
        func active() -> Bool {
            !Task.isCancelled && request == id && valid &&
                UserDefaults.standard.bool(forKey:"privateMode") == lookup.privacy
        }
        guard active(),loading else { return }
        defer { if request == id { loading = false } }
        do {
            if let reply = lookup.reply {
                guard let anchor = lookup.anchor,let number = Int(reply) else { throw Failure("评论编号无效") }
                let data = try await Service.shared.scopedRequest(.getReplyDetail,anchor.fields(number),scope:lookup.scope)
                guard active() else { return }
                let result = try anchor.verify(data,id:number)
                guard result.root == anchor.root,lookup.accepts(result.entry) else { throw Failure("评论来源不符") }
                rows = [result.entry]
            } else {
                let page = cursor ?? [:]
                let batch = try await Service.shared.commentPage(lookup.subject,root:lookup.root,sort:0,cursor:page,
                    scope:lookup.scope,followGoods:false,locations:false)
                guard active() else { return }
                guard batch.header?.disabled != true else { throw Failure("评论区已关闭",12002) }
                var seen = Set(rows.map(\.id))
                let found = batch.items.filter { row in
                    batch.replyIDs?.contains(row.id) != false && lookup.accepts(row) && seen.insert(row.id).inserted
                }
                rows.append(contentsOf:found)
                switch trail.advance(from:page,to:batch.next,grew:!found.isEmpty,requests:1) {
                case .more,.probe:cursor = batch.next
                case .end:cursor = nil
                case .stalled:cursor = nil; error = "评论分页没有前进，已停止查询。"
                }
            }
        } catch {
            guard active() else { return }
            let code = (error as? Failure)?.code ?? 0
            self.error = VideoCommentPolicy.readBlock(code) ?? (lookup.reply == nil ?
                "暂时无法读取评论。请稍后再查，避免重复发布。" :
                "暂未读到与这个编号和楼层相符的评论，可能还在同步。")
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if valid {
                    Section {
                        if let reply = lookup.reply {
                            LabeledContent("发布回执",value:reply).textSelection(.enabled)
                        } else {
                            Text("仅列出当前账号在这里发布的评论。相同内容也可能是以前发的，没找到也可能还在同步。")
                        }
                        if let root = lookup.root { LabeledContent("所在楼层",value:root) }
                        if let parent = lookup.parent,parent != lookup.root { LabeledContent("回复对象编号",value:parent) }
                        if lookup.sync { Text("这次也选择了同步到动态，请单独查看动态是否已发布。") }
                    } footer: {
                        Text("查询不会重新发送、解除发送限制或改变草稿。")
                    }
                    ForEach(rows) { row in
                        VStack(alignment:.leading,spacing:8) {
                            Text("评论编号 \(row.id)").font(.caption.monospacedDigit()).textSelection(.enabled)
                            if row.createdAt > 0 {
                                Text(Date(timeIntervalSince1970:Double(row.createdAt)),format:.dateTime.year().month().day().hour().minute().second())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if !row.text.isEmpty { Text(verbatim:row.text).textSelection(.enabled) }
                            PictureStrip(images:row.pictures,replyAspect:row.singleAspect)
                        }
                    }
                    if loading { ProgressView("正在查询评论") }
                    else {
                        if let error { Text(error).foregroundStyle(.secondary) }
                        else if rows.isEmpty { Text("已读取的页面中没有找到对应评论。").foregroundStyle(.secondary) }
                        if cursor != nil {
                            Button(error == nil ? "继续查下一页" : "重试当前页") { start(reset:false) }
                        }
                        Button("重新查询") { start(reset:true) }
                    }
                }
            }
            .privacySensitive()
            .navigationTitle(lookup.reply == nil ? "查询我的评论" : "已发布的评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("返回草稿") { dismiss() } } }
        }
        .task(id:request) { [request] in await read(request) }
        .onChange(of:valid,initial:true) { if !valid { dismiss() } }
    }
}

struct CommentMentionField:View {
    let draft:VideoReplyDraft
    private var text:String { draft.text }
    private var binding:Binding<String> {
        let session = draft.session
        return Binding(get:{ text },set:{ next in
            guard enabled,current(),!library.privacy.locked,!library.showLogin,
                  scope == library.historyScope,draft.session == session,draft.pending == nil else { return }
            guard ReplyThreadPolicy.DraftVersion.acceptsText(next) else {
                overLimit = true
                return
            }
            overLimit = false
            draft.replace(next,oldEnd:selection != nil ? cursor : nil)
        })
    }
    let focus:FocusState<Bool>.Binding
    let reply:Bool
    let enabled:Bool
    let scope:HistoryScope
    let parent:String
    let current:()->Bool
    var replyToName = ""
    var inputHint = ""
    var pictures:PictureDraft? = nil
    @Environment(Library.self) private var library
    @AppStorage("privateMode") private var privateMode = false
    @State private var selection:TextSelection?
    @State private var picker:Draft?
    @State private var insertedCursor:Int?
    @State private var overLimit = false
    private struct Editor:Equatable {
        let scope:HistoryScope
        let parent:String
        let session:UUID
    }
    private struct Draft:Identifiable {
        let id = UUID()
        let scope:HistoryScope
        let parent:String
        let version:ReplyThreadPolicy.DraftVersion
        let cursor:Int
        let query:String
    }
    private var cursor:Int {
        if let selection,case .selection(let range) = selection.indices,
           range.upperBound >= text.startIndex,range.upperBound <= text.endIndex {
            return range.upperBound.utf16Offset(in:text)
        }
        return text.utf16.count
    }
    private var permitted:Bool {
        enabled && current() && !privateMode && !library.privacy.locked && !library.showLogin &&
            scope.primary > 0 && scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private func open() {
        guard permitted else { return }
        let caret = cursor
        let fragment = CommentMentionPolicy.query(text,cursor:caret)?.text ?? ""
        insertedCursor = nil
        picker = Draft(scope:scope,parent:parent,version:draft.version,cursor:caret,query:fragment)
        focus.wrappedValue = false
    }
    private func valid(_ input:Draft) -> Bool {
        permitted && picker?.id == input.id && input.scope == scope && input.parent == parent && draft.version == input.version
    }
    private func insert(_ users:[CommentMentionPolicy.User],input:Draft) -> Bool {
        guard valid(input),let offset = draft.insert(users,cursor:input.cursor,expected:input.version) else { return false }
        insertedCursor = offset
        return true
    }
    private func refocus() {
        defer { insertedCursor = nil }
        guard permitted,let offset = insertedCursor,offset <= text.utf16.count,
              let range = Range(NSRange(location:offset,length:0),in:text) else { return }
        focus.wrappedValue = true
        selection = TextSelection(insertionPoint:range.lowerBound)
    }
    var body:some View {
        HStack(alignment:.bottom,spacing:5) {
            VStack(alignment:.leading,spacing:4) {
                TextField(inputHint.or(reply ? "写下回复" : "写下评论"),text:binding,selection:$selection,axis:.vertical)
                    .lineLimit(reply ? 3...8 : 1...6)
                    .textFieldStyle(.roundedBorder).focused(focus)
                    .accessibilityIdentifier(reply ? "comment-reply-field" : "comment-compose")
                if overLimit {
                    Text("超过 1000 字上限，已保留原文。").font(.caption).foregroundStyle(.red)
                }
            }
            if enabled,scope.primary > 0,!privateMode {
                BpxCommentFormatter(editor:draft,selection:$selection,focus:focus,scope:scope,
                                    parent:parent,reply:reply,replyToName:replyToName,current:{ permitted && picker == nil },
                                    pictures:pictures)
                Button(action:open) {
                    Image(systemName:"at").frame(width:36,height:40)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("提及用户")
                .disabled(!permitted)
                .accessibilityIdentifier(reply ? "reply-mention" : "comment-mention")
            }
        }
        .sheet(item:$picker,onDismiss:refocus) { input in
            VideoDynamicPicker(kind:.mention,scope:input.scope,valid:{ valid(input) },
                seed:input.query,commitMentions:{ insert($0,input:input) },choose:{ _,_ in })
        }
        .onChange(of:Editor(scope:scope,parent:parent,session:draft.session),initial:true) {
            picker = nil
            insertedCursor = nil
            overLimit = false
            // CommentInputDialog.commentDraftTextFieldValue restores the
            // insertion point exactly once, not on each image or text edit.
            selection = text.isEmpty ? nil : TextSelection(insertionPoint:text.endIndex)
        }
        .onChange(of:text) {
            overLimit = false
            if text.isEmpty { selection = nil }
        }
    }
}
