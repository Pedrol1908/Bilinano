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

struct CommentMetadataLine:View {
    let item:Remark
    @AppStorage("commentIpLocationEnabled") private var showIP = true
    @AppStorage("commentSexEnabled") private var showSex = false
    private func badge(_ text:String) -> some View {
        Text(verbatim:text).font(.caption2).padding(.horizontal,5).padding(.vertical,2)
            .background(.secondary.opacity(0.1),in:.rect(cornerRadius:4))
    }
    @ViewBuilder private var labels:some View {
        if showIP,let region = item.locationBadge {
            badge(region).accessibilityLabel("IP 归属地，"+region)
        }
        if showSex,let sex = item.sexBadge { badge(sex) }
    }
    var body:some View {
        let time = Format.age(item.createdAt)
        if !time.isEmpty || (showIP && item.locationBadge != nil) || (showSex && item.sexBadge != nil) {
            ViewThatFits(in:.horizontal) {
                HStack(spacing:6) {
                    if !time.isEmpty { Text(time) }
                    labels
                }.fixedSize(horizontal:true,vertical:false)
                VStack(alignment:.leading,spacing:4) {
                    if !time.isEmpty { Text(time) }
                    HStack(spacing:6) { labels }
                }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }
}

// Keep the two independent controls together even when the rest of the
// action row wraps. Reserve both sides of 9999 -> 1万 before a reaction.
struct CommentReactionBar:View {
    let id:String
    let reaction:CommentWritePolicy.Reaction
    let busy,replyDisabled,owned:Bool
    let like,dislike,reply,remove:()->Void
    private var reactions:some View {
        HStack(spacing:0) {
            Button(action:like) {
                HStack(spacing:4) {
                    Image(systemName:reaction.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    ZStack {
                        ForEach(CommentLocationPolicy.reservedLikes(reaction.likes,liked:reaction.liked),id:\.self) { value in
                            Text(value).hidden().accessibilityHidden(true)
                        }
                        Text(Format.count(reaction.likes))
                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }.frame(minWidth:44,minHeight:44).contentShape(.rect)
            }.accessibilityLabel(reaction.liked ? "取消点赞" : "点赞")
                .accessibilityValue(String(reaction.likes)).accessibilityIdentifier("comment-like-"+id)
            Button(action:dislike) {
                Image(systemName:reaction.disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .frame(width:44,height:44).contentShape(.rect)
            }.accessibilityLabel(reaction.disliked ? "取消踩" : "踩").accessibilityIdentifier("comment-dislike-"+id)
        }.disabled(busy)
    }
    private var actions:some View {
        HStack(spacing:4) {
            Button(action:reply) { Text("回复").frame(minWidth:44,minHeight:44).contentShape(.rect) }
                .accessibilityIdentifier("reply-button-"+id).disabled(replyDisabled)
            if owned {
                Button(role:.destructive,action:remove) {
                    Image(systemName:"trash").frame(width:44,height:44).contentShape(.rect)
                }.accessibilityLabel("删除").disabled(busy)
            }
        }
    }
    var body:some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:8) { reactions; actions }.fixedSize(horizontal:true,vertical:false)
            VStack(alignment:.leading,spacing:0) { reactions; actions }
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
    private func binding(useCaret:Bool) -> Binding<String> {
        Binding(get:{ text },set:{ next in
            guard enabled,current(),!library.privacy.locked,!library.showLogin,
                  scope == library.historyScope,draft.pending == nil else { return }
            draft.replace(next,oldEnd:useCaret && selection != nil ? cursor : nil)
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
            TextField(inputHint.or(reply ? "写下回复" : "写下评论"),text:binding(useCaret:true),selection:$selection,axis:.vertical)
                .lineLimit(reply ? 3...8 : 1...6)
                .textFieldStyle(.roundedBorder).focused(focus)
                .accessibilityIdentifier(reply ? "comment-reply-field" : "comment-compose")
            if enabled,scope.primary > 0,!privateMode {
                BpxCommentFormatter(text:binding(useCaret:false),selection:$selection,focus:focus,scope:scope,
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
