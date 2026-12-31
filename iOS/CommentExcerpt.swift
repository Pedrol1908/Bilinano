// GPL-3.0 · CommentContentProjection, ReplyComponents, CommentSearchSheet
// and TabletVideoLayout. The excerpt and its actions share a disclosure.
import SwiftUI

// ReplyPreviewState: only two visible rows may supplement their samples
// concurrently, even if two panes share the player during a transition.
@MainActor final class CommentSampleRequests {
    static let shared = CommentSampleRequests()
    private var active = 0
    private var waiting:[(UUID,CheckedContinuation<Bool,Never>)] = []
    private func cancel(_ id:UUID) {
        guard let index = waiting.firstIndex(where:{ $0.0 == id }) else { return }
        waiting.remove(at:index).1.resume(returning:false)
    }
    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < 2 { active += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((id,$0)) }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }
    func release() {
        if waiting.isEmpty { active -= 1 }
        else { waiting.removeFirst().1.resume(returning:true) }
    }
}

// CommentEmotePreviewText. SwiftUI Text keeps selection, wrapping and line
// truncation together. The existing public-image loader uses no cookies
// and rejects redirects in creator mode. No comment body enters its cache.
private struct CommentEmoteText:View {
    let row:CommentContent
    var prefix = ""
    private var typography = VideoReadingTypography()
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @State private var visible = false
    private struct Input:Equatable {
        let scope:HistoryScope
        let row:CommentContent
    }
    @State private var loaded:Input?
    @State private var images:[URL:UIImage] = [:]
    init(row:CommentContent,prefix:String = "") {
        self.row = row
        self.prefix = prefix
    }
    private var input:Input? {
        guard visible,!row.emoteImages.isEmpty,!privacy,phase == .active,!library.privacy.locked,
              !library.showLogin else { return nil }
        return Input(scope:library.historyScope,row:row)
    }
    private func load(_ request:Input?) async {
        guard !Task.isCancelled else { return }
        if loaded != request { images = [:]; loaded = request }
        guard let request else { return }
        var seen = Set<URL>()
        for part in CommentEmotePolicy.segments(row.body,images:row.emoteImages) {
            guard !Task.isCancelled,request == input,seen.count < 12 else { return }
            guard let url = part.url,seen.insert(url).inserted,images[url] == nil else { continue }
            let image = await CardImages.shared.image(url,pixels:128,creator:true)
            guard !Task.isCancelled,request == input,loaded == request else { return }
            if let image { images[url] = image }
        }
    }
    private func text(_ request:Input?) -> Text {
        let author = Text(verbatim:prefix).font(.footnote)
        guard request != nil,loaded == request,!images.isEmpty else {
            return Text("\(author)\(Text(verbatim:row.body))")
        }
        let size = typography.metrics(.comment).points * 1.4
        var value = author
        for part in CommentEmotePolicy.segments(row.body,images:row.emoteImages) {
            if let url = part.url,let image = images[url]?.cgImage {
                let scale = CGFloat(max(1,image.height,image.width))/max(1,size)
                let picture = Image(decorative:image,scale:scale)
                value = Text("\(value)\(picture)")
            } else {
                value = Text("\(value)\(part.text)")
            }
        }
        return value
    }
    var body:some View {
        let request = input
        text(request)
            .videoReadingText()
            .accessibilityLabel(Text(verbatim:prefix + row.body))
            .onScrollVisibilityChange(threshold:0.01) { visible = $0 }
            .task(id:request) { await load(request) }
    }
}

// The preview has individual destinations. Keep its expand/collapse state
// local to the row, never to the entire LazyVStack.
struct VideoReplySample:View {
    let subject:Subject
    let parent:Remark
    let replies:[CommentPreview]
    let limit,creator:Int
    let filter:LocalCommentFilter
    let likes:Bool
    let state:(CommentPreview) -> (CommentWritePolicy.Reaction,Bool)
    let like:(CommentPreview,CommentWritePolicy.Reaction) -> Void
    let current:(CommentPreview?) -> Bool
    let open:(CommentPreview?) -> Void
    @State private var expanded = false
    @ViewBuilder private func reply(_ item:CommentPreview) -> some View {
        let row = item.content
        let label = filter.projection?.decision(row).label
        HStack(alignment:.firstTextBaseline,spacing:6) {
        Button {
            if current(item) { open(item) }
        } label: {
            Group {
                if let label {
                    Text(label + " · 在楼中楼查看").foregroundStyle(.secondary)
                } else {
                    let badge = creator > 0 && row.author == creator ? " [UP]" : ""
                    CommentEmoteText(row:row,prefix:row.name + badge + "  ")
                        .lineLimit(2).foregroundStyle(.primary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth:.infinity,minHeight:28,alignment:.leading).contentShape(Rectangle())
        }
        .accessibilityIdentifier("comment-preview-"+parent.id+"-"+item.id)
        .contextMenu {
            if label == nil,!row.body.trimmed.isEmpty {
                Button("复制回复正文",systemImage:"doc.on.doc") {
                    if current(item) { UIPasteboard.general.string = row.body }
                }
            }
            Button("查看整个楼层") { if current(nil) { open(nil) } }
        }
        if likes,label == nil,VideoCommentPolicy.Preview.route(item,in:parent,subject:subject) != nil {
            let (reaction,busy) = state(item)
            Button {
                if !busy,current(item) { like(item,reaction) }
            } label: {
                HStack(spacing:3) {
                    Image(systemName:reaction.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                    if reaction.likes > 0 { Text(Format.count(reaction.likes)).monospacedDigit() }
                }
                .font(.caption)
                .foregroundStyle(reaction.liked ? Color.accentColor : Color.secondary)
                .frame(minWidth:38,minHeight:36).contentShape(Rectangle())
            }
            .disabled(busy)
            .accessibilityLabel(reaction.liked ? "取消点赞" : "点赞回复")
            .accessibilityValue("\(reaction.likes) 个赞")
            .accessibilityIdentifier("comment-preview-like-"+item.id)
        }
        }
    }
    var body:some View {
        let policy = VideoCommentPolicy.Preview(reported:max(parent.replies,parent.previews.count),
                                                available:replies.count,limit:limit)
        let visible = policy.shown(expanded:expanded)
        let hasCreator = creator > 0 && replies.contains {
            $0.content.author == creator && filter.projection?.decision($0.content).label == nil
        }
        VStack(alignment:.leading,spacing:6) {
            ForEach(Array(replies.prefix(visible))) { item in reply(item) }
            if policy.canExpand {
                Button(expanded ? "收起回复" : "展开回复") {
                    if current(nil) { expanded.toggle() }
                }.foregroundStyle(.tint)
                    .accessibilityIdentifier("comment-preview-toggle-"+parent.id)
            }
            Button {
                if current(nil) { open(nil) }
            } label: {
                Text(policy.more ? (hasCreator ? "UP 主等人共 " : "共 ") + String(policy.total) + " 条回复 ›" : "查看整个楼层 ›")
                    .frame(maxWidth:.infinity,minHeight:28,alignment:.leading).contentShape(Rectangle())
            }.foregroundStyle(.tint)
                .accessibilityIdentifier("comment-replies-"+parent.id)
                .accessibilityValue("预览 \(visible) 条")
        }
        .buttonStyle(.plain).font(.footnote)
        .padding(10).background(.quaternary,in:.rect(cornerRadius:10))
        .onChange(of:replies.map(\.id)) { expanded = false }
        .onChange(of:filter.rules) { expanded = false }
    }
}

struct CommentSampleVisibility<Key:Equatable>:ViewModifier {
    let key:Key?
    let load:(Key) async -> Void
    @State private var visible = false
    @Environment(\.scenePhase) private var phase
    func body(content:Content) -> some View {
        let request = visible && phase == .active ? key : nil
        content.onScrollVisibilityChange(threshold:0.01) { visible = $0 }
            .task(id:request) {
                if let request,!Task.isCancelled { await load(request) }
            }
    }
}

struct CommentExcerpt<Content:View>:View {
    let row:Remark
    let parent:Remark?
    let filter:LocalCommentFilter
    let subject:Subject
    let scope:HistoryScope
    let recordable:Bool
    let current:() -> Bool
    @ViewBuilder let content:() -> Content
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    private struct Disclosure:Equatable {
        let row:CommentContent
        let parent:CommentContent?
        let label:String
        let options:CommentProjectionPolicy.Options
    }
    @State private var revealed:Disclosure?
    @State private var visible = false

    // The search loader can retrieve hundreds of pages without showing a
    // single result. Never record at publication, prefetch or List creation.
    private var visibleHit:CommentHitPolicy.Hit? {
        guard visible,recordable,!privateMode,phase == .active,current(),
              subject.type == 1,let object = Int(subject.id),
              CommentHitHistory.allowed(scope,library:library) else { return nil }
        return CommentHitPolicy.excerpt(row.content,parent:parent?.content,object:object,filter:filter)
    }
    private func record(_ hit:CommentHitPolicy.Hit?) {
        let history = CommentHitHistory.shared
        guard let hit,visibleHit == hit,let ticket = history.begin(scope,library:library) else { return }
        history.publish([hit],for:ticket,library:library)
    }

    private var disclosure:Disclosure? {
        guard let projection = filter.projection else { return nil }
        let direct = projection.decision(row.content).label
        let inherited = parent.flatMap { projection.decision($0.content).label }
        guard let label = direct ?? inherited.map({ "上级评论为" + $0 }) else { return nil }
        return Disclosure(row:row.content,parent:parent?.content,label:label,options:projection.options)
    }
    var body:some View {
        if !filter.blocks(row.content),parent.map({ !filter.blocks($0.content) }) ?? true {
            if let disclosure {
                let expanded = revealed == disclosure
                VStack(alignment:.leading,spacing:6) {
                    Button {
                        guard current() else { return }
                        revealed = expanded ? nil : disclosure
                    } label: {
                        Label(disclosure.label + (expanded ? " · 收起" : " · 展开"),
                              systemImage:expanded ? "chevron.up" : "chevron.down")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth:.infinity,minHeight:40,alignment:.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("comment-excerpt-fold-"+row.id)
                    if expanded { content() }
                }
                .onScrollVisibilityChange(threshold:0.1) { visible = $0 }
                .onChange(of:visibleHit,initial:true) { _,hit in record(hit) }
                .onDisappear { visible = false }
            } else { content() }
        }
    }
}

struct TabletCommentPreview<Heading:View>:View {
    @AppStorage(ContentFilterPolicy.storage) private var contentFilter = ""
    let page:VideoCommentPage
    let creator:Int
    let rules:Data
    let current:() -> Bool
    let open:() -> Void
    @ViewBuilder let heading:() -> Heading
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var privateIDs = Set<String>()
    @State private var worker = CommentProjectionPolicy.Worker()

    private struct Input:Equatable {
        let page,cursor:ObjectIdentifier
        let unified:String
        let revision:UInt
        let scope:HistoryScope
        let viewer,creator:Int
        let rules:Data
        let rows:[CommentContent]
        let privacy:Bool
    }
    private struct Published {
        let input:Input
        let filter:LocalCommentFilter
    }
    @State private var published:Published?
    private var available:Bool {
        current() && phase == .active && !library.privacy.locked && !library.showLogin &&
            page.subject.type == 1 && page.threadID == nil && page.session == library.historyScope
    }
    private var candidates:[Remark] {
        page.previewCursor.items.filter {
            !page.confirmed.deleted($0.id) && VideoCommentPolicy.Preview.main($0.content,subject:page.subject)
        }
    }
    private var input:Input? {
        guard available else { return nil }
        var rows = [CommentContent]()
        for item in candidates {
            rows.append(item.content)
            for child in item.previews where !page.confirmed.deleted(child.id) &&
                VideoCommentPolicy.Preview.belongs(child.content,to:page.subject,root:item.id) {
                rows.append(child.content.enclosing(item.id))
            }
        }
        guard !rows.isEmpty else { return nil }
        return Input(page:ObjectIdentifier(page),cursor:ObjectIdentifier(page.previewCursor),unified:contentFilter,
                     revision:page.confirmed.revision,
                     scope:page.session,viewer:library.account?.id ?? 0,
                     creator:creator,rules:rules,rows:rows,privacy:privateMode)
    }
    private func update(_ request:Input?) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            published = nil
            worker = CommentProjectionPolicy.Worker()
            return
        }
        guard request != published?.input else { return }
        if request.privacy { privateIDs.formUnion(request.rows.map(\.replyID)) }
        var filter = LocalCommentFilter(LocalCommentRules.read(request.rules))
        let options = filter.rules.detection
        if options.active {
            filter.projection = await worker.project(request.rows,options:options,creator:request.creator,
                                                     viewer:request.viewer,session:request.scope.session)
        }
        guard !Task.isCancelled,input == request else { return }
        published = Published(input:request,filter:filter)
    }
    var body:some View {
        let request = input
        let cursor = ObjectIdentifier(page.previewCursor)
        let filter = published.flatMap { $0.input == request ? $0.filter : nil }
        let rows = filter.map { filter in
            Array(candidates.lazy.filter { !$0.text.trimmed.isEmpty && !filter.blocks($0.content) }.prefix(3))
        } ?? []
        VStack(alignment:.leading,spacing:10) {
            if available {
                heading()
                if let request,let filter,!rows.isEmpty {
                    ForEach(rows) { row in
                        CommentExcerpt(row:row,parent:nil,filter:filter,subject:page.subject,scope:request.scope,
                                       recordable:!request.privacy && !privateIDs.contains(row.id),
                                       current:{ input == request }) {
                            Button {
                                if input == request { open() }
                            } label: {
                                VStack(alignment:.leading,spacing:5) {
                                    HStack(spacing:6) {
                                        Cover(row.face,symbol:"person.fill").frame(width:22,height:22).clipShape(Circle())
                                        Text(row.name).lineLimit(1)
                                        if creator > 0,row.mid == creator { Text("UP").foregroundStyle(.tint) }
                                        Spacer(minLength:4)
                                        if row.likes > 0 { Label(Format.count(row.likes),systemImage:"hand.thumbsup") }
                                    }.font(.caption).foregroundStyle(.secondary)
                                    CommentEmoteText(row:row.content).lineLimit(3).font(.subheadline)
                                }
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth:.infinity,alignment:.leading).padding(10)
                                .background(.quaternary,in:.rect(cornerRadius:10))
                            }.buttonStyle(.plain)
                        }
                    }
                } else {
                    let loading = page.previewCursor.busy || (request != nil && filter == nil)
                    Button {
                        guard available,ObjectIdentifier(page.previewCursor) == cursor else { return }
                        open()
                    } label: {
                        HStack {
                            if loading { ProgressView().controlSize(.small) }
                            Text(loading ? "正在加载" + page.previewTitle : "点击进入评论区")
                            Spacer()
                            Image(systemName:"chevron.right")
                        }
                        .font(.subheadline).padding(12)
                        .background(.quaternary,in:.rect(cornerRadius:10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("tablet-hot-comments-open")
                }
            }
        }
        .task(id:request) { await update(request) }
    }
}
