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

struct CommentMentionField:View {
    let draft:VideoReplyDraft
    private var text:String { draft.text }
    private var binding:Binding<String> {
        Binding(get:{ text },set:{ next in
            guard enabled,current(),!library.privacy.locked,!library.showLogin,
                  scope == library.historyScope,draft.pending == nil else { return }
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
            TextField(inputHint.or(reply ? "写下回复" : "写下评论"),text:binding,selection:$selection,axis:.vertical)
                .lineLimit(reply ? 3...8 : 1...6)
                .textFieldStyle(.roundedBorder).focused(focus)
                .accessibilityIdentifier(reply ? "comment-reply-field" : "comment-compose")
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
        .onChange(of:parent) { picker = nil; insertedCursor = nil; selection = nil }
        .onChange(of:scope) { picker = nil; insertedCursor = nil; selection = nil }
        .onChange(of:text.isEmpty) { if text.isEmpty { selection = nil } }
    }
}
