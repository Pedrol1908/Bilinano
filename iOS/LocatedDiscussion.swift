// GPL-3.0 · CommentDetailViewModel, AicuNavigationPolicy, MessageFeedCommon
import SwiftUI

struct LocatedDiscussion:View {
    let anchor:CommentAnchor
    var parentComments:VideoCommentPage? = nil
    var duration = 0
    var creator = 0
    var filter:LocalCommentFilter? = nil
    var seek:((Double) -> Void)? = nil
    var threadMemory:ReplyThreadVisitMemory? = nil
    var knownRoot:Remark? = nil
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    @AppStorage("privateMode") private var privacy = false
    @Environment(Library.self) private var library
    @State private var result:LocatedReplies?
    @State private var error:String?
    @State private var attempt = 0
    private struct Request:Hashable {
        let scope:HistoryScope
        let anchor:CommentAnchor
        let page,order:ObjectIdentifier?
        let attempt:Int
        let privacy,active:Bool
    }
    @State private var loaded:Request?
    private var request:Request {
        let allowed = parentComments.map {
            $0.session == library.historyScope && $0.subject == anchor.subject && !privacy
        } ?? true
        return Request(scope:library.historyScope,anchor:anchor,
                       page:parentComments.map { ObjectIdentifier($0) },
                       order:parentComments.map { ObjectIdentifier($0.current) },attempt:attempt,privacy:privacy,
                       active:allowed && !library.privacy.locked && !library.showLogin)
    }
    private func hidden(_ row:Remark?) -> Bool {
        guard let row else { return false }
        return parentComments?.confirmed.deleted(row.id) == true ||
            parentComments?.confirmed.deleted(row.threadRoot) == true || filter?.blocks(row.content) == true
    }
    private var removed:Bool {
        guard let parentComments,parentComments.subject == anchor.subject,
              parentComments.session == library.historyScope else { return false }
        let writes = parentComments.confirmed
        return writes.deleted(String(anchor.root)) || writes.deleted(String(anchor.target))
    }
    private var lookup:Request? { removed ? nil : request }
    private var surviving:Remark? {
        // Leave a resolved list mounted. Its own cursor, folds and drafts
        // already handle removal of the highlighted reply.
        guard request.active,loaded != request || result?.root == nil,let parentComments else { return nil }
        return VideoCommentPolicy.Preview.survivingRoot(knownRoot,anchor:anchor,scope:request.scope,
                                                       writes:parentComments.confirmed)
    }

    var body:some View {
        Group {
            if let root = surviving,!hidden(root) {
                LocatedReplyScroll { viewport in
                    Discussion(subject:anchor.subject,root:root,replyViewport:viewport,seek:seek,
                               duration:duration,commentCreator:creator,parentComments:parentComments,
                               threadMemory:threadMemory)
                }.id(request)
            } else if removed && (loaded != request || result?.root == nil) {
                Label("这条评论已删除或被本机规则屏蔽",systemImage:"eye.slash")
            } else if let result,loaded == request {
                // Deleting the located child must not discard its readable
                // siblings. Discussion observes the confirmed tombstone and
                // retires the highlight without re-opening the floor.
                let removedChild = result.root != nil &&
                    result.highlighted.map { parentComments?.confirmed.deleted($0.id) == true } == true
                if hidden(result.root) || (!removedChild && hidden(result.highlighted)) {
                    Label("这条评论已删除或被本机规则屏蔽",systemImage:"eye.slash")
                } else if let root = result.root {
                    LocatedReplyScroll { viewport in
                        Discussion(subject:anchor.subject,root:root,highlighted:result.highlighted,replyViewport:viewport,
                                   threadStart:result.first,seek:seek,duration:duration,commentCreator:creator,
                                   parentComments:parentComments,threadMemory:threadMemory)
                    }.id(request)
                } else if let single = result.highlighted,let parentComments,let seek,
                          let partial = VideoConversationPolicy.Partial(route:anchor,scope:request.scope,target:single) {
                    LocatedPartialConversation(context:partial,parent:parentComments,creator:creator,duration:duration,
                        current:{ loaded == request && request.active && !hidden(single) },
                        refresh:{ attempt += 1 },seek:seek)
                    .id(request)
                } else if let single = result.highlighted {
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            Label("仅能读取目标回复",systemImage:"info.circle").foregroundStyle(.secondary)
                            if LocalCommentFilter(LocalCommentRules.read(rules)).blocks(single.content) {
                                NavigationLink("此评论已在本机屏蔽，管理规则") { CommentBlockSettings() }
                            } else {
                                Text(single.name).font(.headline)
                                Text(single.text).videoReadingText(enabled:anchor.subject.type == 1).textSelection(.enabled)
                                PictureStrip(images:single.pictures,replyAspect:single.singleAspect)
                                Text(single.date).font(.caption).foregroundStyle(.secondary)
                            }
                            Button("重新载入楼层") { attempt += 1 }
                        }.frame(maxWidth:.infinity,alignment:.leading).padding()
                    }
                }
            } else if let error,loaded == request { Empty(error) { attempt += 1 } }
            else { ProgressView("正在定位评论") }
        }
        .navigationTitle("评论详情").navigationBarTitleDisplayMode(.inline)
        .task(id:lookup) {
            guard let expected = lookup else { return }
            let me = library.account?.id
            guard loaded != expected else { return }
            loaded = nil; error = nil; result = nil
            guard expected.active else { return }
            do {
                let thread:LocatedReplies
                if expected.anchor.subject.type == 1 {
                    let local = parentComments?.confirmed.sentTarget(String(expected.anchor.target),
                                                                    root:String(expected.anchor.root))
                    thread = try await Service.shared.locateVideo(expected.anchor,scope:expected.scope,
                                                                 privacy:expected.privacy,local:local)
                    if expected.page != nil,expected.anchor.target > 0,expected.anchor.root > 0,
                       !VideoCommentPolicy.Preview.matches(expected.anchor,root:thread.root,target:thread.highlighted) {
                        throw Failure("这条回复与当前楼层不匹配，请返回评论区刷新")
                    }
                } else {
                    thread = try await Service.shared.locate(expected.anchor,user:me)
                }
                try Task.checkCancellation()
                if me == library.account?.id,expected == lookup { result = thread; loaded = expected }
            } catch {
                if !Task.isCancelled,me == library.account?.id,expected == lookup {
                    self.error = error.localizedDescription
                    loaded = expected
                }
            }
        }
    }
}

// SubReplyDetailComponents: when a verified child is the only surviving
// entry, show a partial conversation. Keep the real floor retry separate
// from a failed dialog cursor. Never fabricate a root for a reply action.
private struct LocatedPartialConversation:View {
    let context:VideoConversationPolicy.Partial
    let parent:VideoCommentPage
    let creator,duration:Int
    let current:() -> Bool
    let refresh:() -> Void
    let seek:(Double) -> Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    @State private var pages = VideoConversationPolicy.Partial.Pages()
    @State private var requested = UUID()
    @State private var finished:UUID?
    @State private var failure:String?
    @State private var handled = false
    @State private var flash:UUID?
    @State private var worker = CommentProjectionPolicy.Worker()
    @State private var result:Publication?

    private struct Source:Equatable {
        let key:VideoConversationPolicy.Key
        let target:String
        let page:ObjectIdentifier
        let revision:UInt
        let rules:Data
        let creator,viewer:Int
    }
    private struct Input:Equatable {
        let source:Source
        let count:Int
    }
    private struct Publication {
        let input:Input
        let filter:LocalCommentFilter
        let rows:[Remark]
    }
    private var available:Bool {
        current() && phase == .active && !privacy && !library.privacy.locked && !library.showLogin &&
            library.historyScope == context.key.scope && context.available(parent.confirmed)
    }
    private var demand:UUID? { available && requested != finished ? requested : nil }
    private var input:Input? {
        guard available else { return nil }
        let source = Source(key:context.key,target:context.target.id,page:ObjectIdentifier(parent),
            revision:parent.confirmed.revision,rules:rules,creator:creator,viewer:library.account?.id ?? 0)
        return Input(source:source,count:pages.count)
    }
    private func load(_ ticket:UUID?) async {
        guard let ticket,ticket == demand,!Task.isCancelled else { return }
        let cursor = pages.next
        do {
            let page = try await Service.shared.videoConversation(context.key,offset:cursor)
            guard !Task.isCancelled,demand == ticket else { return }
            try pages.append(page,after:cursor)
            failure = nil
        } catch {
            guard !Task.isCancelled,demand == ticket else { return }
            failure = "暂时无法读取关联对话"
        }
        finished = ticket
    }
    private func project(_ expected:Input?) async {
        guard let expected,expected == input,!Task.isCancelled,expected != result?.input else { return }
        let rows = context.rows(pages.items,confirmed:parent.confirmed)
        var filter = LocalCommentFilter(LocalCommentRules.read(expected.source.rules))
        let options = filter.rules.detection
        if options.active {
            filter.projection = await worker.project(rows.map(\.content),options:options,creator:creator,
                viewer:expected.source.viewer,session:expected.source.key.scope.session)
        }
        guard !Task.isCancelled,expected == input else { return }
        result = Publication(input:expected,filter:filter,rows:rows.filter { !filter.blocks($0.content) })
    }
    private func row(_ item:Remark,in snapshot:Publication) -> some View {
        let target = item.id == context.target.id
        let valid = {
            input?.source == snapshot.input.source && result?.input == snapshot.input &&
                !parent.confirmed.deleted(item.id)
        }
        return CommentExcerpt(row:item,parent:nil,filter:snapshot.filter,subject:context.subject,
                              scope:context.key.scope,recordable:true,current:valid) {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(item.name).font(.subheadline.bold())
                    if target { Text("目标回复").font(.caption).foregroundStyle(.tint) }
                }
                ReplyMessage(content:item.text,duration:duration,seek:{ seconds in
                    if valid() { seek(seconds) }
                }).videoReadingText()
                PictureStrip(images:item.pictures,replyAspect:item.singleAspect)
                Text(item.date).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .padding(10)
        .background(target && flash != nil ? Color.accentColor.opacity(0.14) : Color.clear,in:.rect(cornerRadius:12))
        .accessibilityIdentifier("subreply-partial-"+item.id)
    }
    @ViewBuilder private var footer:some View {
        if demand != nil {
            ProgressView("正在加载关联对话")
        } else if let failure {
            Label(failure,systemImage:"info.circle").font(.footnote).foregroundStyle(.secondary)
            Button("重试对话") { if available { requested = UUID() } }
        } else if pages.next != nil {
            Button("加载更多对话") { if available { requested = UUID() } }
        }
    }
    var body:some View {
        let ticket = demand
        let expected = input
        let snapshot = result?.input.source == expected?.source ? result : nil
        let arrived = expected != nil && snapshot?.input == expected && pages.count > 0 && !handled &&
            demand == nil && failure == nil
        LocatedReplyScroll { viewport in
            LazyVStack(alignment:.leading,spacing:12) {
                if available {
                    Label("主评论暂不可用，以下为部分对话",systemImage:"info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("subreply_detail_partial")
                    Button("重新载入楼层") { if available { refresh() } }
                    if let snapshot {
                        if !snapshot.rows.contains(where:{ $0.id == context.target.id }) {
                            NavigationLink("目标回复已被本机规则屏蔽，管理规则") { CommentBlockSettings() }
                        } else if handled {
                            Button("定位目标回复",systemImage:"scope") {
                                guard input == snapshot.input,result?.input == snapshot.input,
                                      !viewport.moving.wrappedValue,available else { return }
                                viewport.reader.scrollTo(context.target.id,anchor:.center)
                                flash = UUID()
                            }
                            .disabled(expected != snapshot.input || viewport.moving.wrappedValue)
                            .accessibilityIdentifier("subreply-partial-locate")
                        }
                        ForEach(snapshot.rows) { item in row(item,in:snapshot).id(item.id) }
                    } else { ProgressView("正在更新评论显示") }
                    footer
                }
            }
            .scrollTargetLayout()
            .padding()
            .onChange(of:viewport.motion.wrappedValue) { handled = true; flash = nil }
            .onChange(of:rules) { handled = true; flash = nil }
            .task(id:arrived) {
                guard arrived,let snapshot else { return }
                await Task.yield()
                guard !Task.isCancelled,!handled,viewport.motion.wrappedValue == 0,!viewport.moving.wrappedValue,
                      demand == nil,failure == nil,input == snapshot.input,result?.input == snapshot.input else { return }
                handled = true
                guard snapshot.rows.contains(where:{ $0.id == context.target.id }) else { return }
                viewport.reader.scrollTo(context.target.id,anchor:.center)
                flash = UUID()
            }
            .task(id:flash) {
                guard let id = flash else { return }
                do { try await Task.sleep(for:.milliseconds(1400)) } catch { return }
                if !Task.isCancelled,flash == id { flash = nil }
            }
        }
        .task(id:ticket) { await load(ticket) }
        .task(id:expected) { await project(expected) }
    }
}

struct NoticeVideo:View {
    let destination:NoticeDestination
    @State private var media:Media?
    @State private var failure:String?
    @State private var attempt = 0
    var body:some View {
        Group {
            if let media { Detail(item:media,jump:destination.second) }
            else if let failure {
                VStack {
                    Empty(failure) { attempt += 1 }
                    if let url = destination.url { Link("查看原文",destination:url) }
                }
            } else { ProgressView("正在打开视频") }
        }.task(id:attempt) {
            guard media == nil,destination.canPlay else { return }
            failure = nil
            do {
                let data = try await Service.shared.request(.getVideoInfo,destination.videoFields)
                guard let item = Media(data),destination.bv.map({ $0 == item.bv }) ?? (destination.aid == item.aid) else {
                    throw Failure("视频与通知内容不匹配")
                }
                try Task.checkCancellation()
                media = item
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
