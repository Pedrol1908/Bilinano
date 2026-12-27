// GPL-3.0 · CommentContentProjection, ReplyComponents, CommentSearchSheet
// and TabletVideoLayout. The excerpt and its actions share a disclosure.
import SwiftUI

struct CommentExcerpt<Content:View>:View {
    let row:Remark
    let parent:Remark?
    let filter:LocalCommentFilter
    let current:() -> Bool
    @ViewBuilder let content:() -> Content
    private struct Disclosure:Equatable {
        let row:CommentContent
        let parent:CommentContent?
        let label:String
        let options:CommentProjectionPolicy.Options
    }
    @State private var revealed:Disclosure?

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
            } else { content() }
        }
    }
}

struct TabletCommentPreview<Heading:View>:View {
    let page:VideoCommentPage
    let creator:Int
    let rules:Data
    let current:() -> Bool
    let open:() -> Void
    @ViewBuilder let heading:() -> Heading
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var worker = CommentProjectionPolicy.Worker()

    private struct Input:Equatable {
        let page:ObjectIdentifier
        let scope:HistoryScope
        let viewer,creator:Int
        let rules:Data
        let rows:[CommentContent]
    }
    private struct Published {
        let input:Input
        let filter:LocalCommentFilter
    }
    @State private var published:Published?
    private var input:Input? {
        guard current(),phase == .active,!library.privacy.locked,!library.showLogin,
              page.subject.type == 1,page.session == library.historyScope,!page.page.items.isEmpty else { return nil }
        var rows = [CommentContent]()
        for item in page.page.items {
            rows.append(item.content)
            for child in item.previews { rows.append(child.content.enclosing(item.id)) }
        }
        return Input(page:ObjectIdentifier(page),scope:page.session,viewer:library.account?.id ?? 0,
                     creator:creator,rules:rules,rows:rows)
    }
    private func update(_ request:Input?) async {
        guard !Task.isCancelled else { return }
        guard let request else {
            published = nil
            worker = CommentProjectionPolicy.Worker()
            return
        }
        guard request != published?.input else { return }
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
        VStack(alignment:.leading,spacing:10) {
            if let request,let published,published.input == request {
                let filter = published.filter
                let rows = Array(page.page.items.lazy.filter {
                    !$0.text.trimmed.isEmpty && !filter.blocks($0.content)
                }.prefix(3))
                if !rows.isEmpty {
                    heading()
                    ForEach(rows) { row in
                        CommentExcerpt(row:row,parent:nil,filter:filter,current:{ input == request }) {
                            Button {
                                if input == request { open() }
                            } label: {
                                VStack(alignment:.leading,spacing:5) {
                                    Text(row.name).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                    Text(row.text).lineLimit(3).font(.subheadline)
                                }
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth:.infinity,alignment:.leading).padding(10)
                                .background(.quaternary,in:.rect(cornerRadius:10))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .task(id:request) { await update(request) }
    }
}
