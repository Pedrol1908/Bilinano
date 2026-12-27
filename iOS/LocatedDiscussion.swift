// GPL-3.0 · CommentDetailViewModel, AicuNavigationPolicy, MessageFeedCommon
import SwiftUI

struct LocatedDiscussion:View {
    let anchor:CommentAnchor
    var parentComments:VideoCommentPage? = nil
    var duration = 0
    var creator = 0
    var filter:LocalCommentFilter? = nil
    var seek:((Double) -> Void)? = nil
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    @AppStorage("privateMode") private var privacy = false
    @Environment(Library.self) private var library
    @State private var result:LocatedReplies?
    @State private var error:String?
    @State private var attempt = 0
    private struct Request:Hashable {
        let scope:HistoryScope
        let anchor:CommentAnchor
        let attempt:Int
        let privacy,active:Bool
    }
    @State private var loaded:Request?
    private var request:Request {
        let allowed = parentComments.map {
            $0.session == library.historyScope && $0.subject == anchor.subject && !privacy
        } ?? true
        return Request(scope:library.historyScope,anchor:anchor,attempt:attempt,privacy:privacy,
                       active:allowed && !library.privacy.locked && !library.showLogin)
    }
    private func hidden(_ row:Remark?) -> Bool {
        guard let row else { return false }
        return parentComments?.confirmed.deleted(row.id) == true || filter?.blocks(row.content) == true
    }

    var body:some View {
        Group {
            if let result,loaded == request {
                if hidden(result.root) || hidden(result.highlighted) {
                    Label("这条评论已删除或被本机规则屏蔽",systemImage:"eye.slash")
                } else if let root = result.root {
                    LocatedReplyScroll { viewport in
                        Discussion(subject:anchor.subject,root:root,highlighted:result.highlighted,replyViewport:viewport,
                                   threadStart:result.first,seek:seek,duration:duration,commentCreator:creator,
                                   parentComments:parentComments)
                    }.id(request)
                } else if let single = result.highlighted {
                    ScrollView {
                        VStack(alignment:.leading,spacing:12) {
                            Label("仅能读取目标回复",systemImage:"info.circle").foregroundStyle(.secondary)
                            if LocalCommentFilter(LocalCommentRules.read(rules)).blocks(single.content) {
                                NavigationLink("此评论已在本机屏蔽，管理规则") { CommentBlockSettings() }
                            } else {
                                Text(single.name).font(.headline)
                                Text(single.text).textSelection(.enabled)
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
        .task(id:request) {
            let expected = request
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
                } else {
                    thread = try await Service.shared.locate(expected.anchor,user:me)
                }
                try Task.checkCancellation()
                if me == library.account?.id,expected == request { result = thread; loaded = expected }
            } catch {
                if !Task.isCancelled,me == library.account?.id,expected == request {
                    self.error = error.localizedDescription
                    loaded = expected
                }
            }
        }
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
