// GPL-3.0 · CommentSearchSheet and VideoCommentViewModel.
import SwiftUI

struct VideoCommentSearch:View {
    private typealias Search = VideoCommentSearchPolicy
    let page:VideoCommentPage
    let creator:Int
    let duration:Int
    let current:() -> Bool
    let seek:(Double) -> Void
    @State private var data:VideoCommentSearchPolicy
    @State private var query = ""
    @State private var scope = Search.Scope.all
    @State private var sort = Search.Sort.likes
    @State private var selection:Search.Match?
    @State private var failed = false
    @State private var retry = 0
    @State private var generation:UUID?
    @State private var worker = CommentProjectionPolicy.Worker()
    @State private var publication:Publication?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(LocalCommentRules.storage) private var rules = Data()
    @AppStorage("privateMode") private var hidden = false
    init(page:VideoCommentPage,creator:Int,duration:Int,current:@escaping () -> Bool,seek:@escaping (Double) -> Void) {
        self.page = page
        self.creator = creator
        self.duration = duration
        self.current = current
        self.seek = seek
        _data = State(initialValue:VideoCommentSearchPolicy(seed:page.selected.items))
    }
    private var available:Bool {
        !hidden && current() && page.session == library.historyScope && !library.privacy.locked &&
            !library.showLogin && phase == .active
    }
    private var active:Bool { available && selection == nil }
    private struct Owner:Equatable {
        let page:ObjectIdentifier
        let scope:HistoryScope
        let creator,viewer:Int
        let rules:Data
    }
    private var owner:Owner {
        Owner(page:ObjectIdentifier(page),scope:library.historyScope,creator:creator,
              viewer:library.account?.id ?? 0,rules:rules)
    }
    private struct Publication {
        let id = UUID()
        let owner:Owner
        let requests:Int
        let filter:LocalCommentFilter
    }
    private var published:Publication? {
        guard available,let publication,publication.owner == owner,publication.requests == data.requests else { return nil }
        return publication
    }
    private struct Work:Equatable {
        let enabled:Bool
        let retry:Int
        let owner:Owner
    }
    // Keep the previous, fully filtered snapshot on screen while the next
    // page is analyzed. Never expose an unclassified row to copy or BPX.
    private func publish(_ candidate:Search,for expected:Owner,tag:UUID) async -> Bool {
        guard !Task.isCancelled,generation == tag,active,expected == owner else { return false }
        var filter = LocalCommentFilter(LocalCommentRules.read(expected.rules))
        let options = filter.rules.detection
        if options.active {
            filter.projection = await worker.project(candidate.detectionRows,options:options,creator:expected.creator,
                                                     viewer:expected.viewer,session:expected.scope.session)
        }
        guard !Task.isCancelled,generation == tag,active,expected == owner else { return false }
        data = candidate
        publication = Publication(owner:expected,requests:candidate.requests,filter:filter)
        return true
    }
    private func load() async {
        guard active,!Task.isCancelled else { return }
        let tag = UUID()
        let expected = owner
        generation = tag
        defer { if generation == tag { generation = nil } }
        if published == nil {
            guard await publish(data,for:expected,tag:tag) else { return }
        }
        while !failed,active,!Task.isCancelled,generation == tag,expected == owner,let request = data.next {
            do {
                let raw = try await Service.shared.searchCommentPage(page.subject,scope:page.session,request:request)
                guard generation == tag,active,!Task.isCancelled,expected == owner else { return }
                var candidate = data
                candidate.accept(raw,for:request)
                guard await publish(candidate,for:expected,tag:tag) else { return }
                await Task.yield()
            } catch {
                if !Task.isCancelled,active,generation == tag,expected == owner { failed = true }
                return
            }
        }
    }
    private var progress:String {
        let count = data.total > 0 ? "已载入 \(data.count) 条，接口报告 \(data.total) 条" : "已载入 \(data.count) 条"
        if failed { return "加载失败，保留部分结果 · " + count }
        switch data.end {
        case .budget: return "已达 300 页上限，部分结果 · " + count
        case .stalled: return "分页重复，部分结果 · " + count
        case .incomplete: return "有评论未返回，部分结果 · " + count
        case .finished: return "可用分页已读完 · " + count
        case nil: return (data.next?.loadingRoot == true ? "正在读取主楼 · " : "正在读取楼中楼 · ") + count
        }
    }
    private func highlighted(_ value:String) -> Text {
        let key = query.trimmed
        var text = AttributedString(value)
        if !key.isEmpty {
            var rest = text.startIndex..<text.endIndex
            while let range = text[rest].range(of:key,options:.caseInsensitive),!range.isEmpty {
                text[range].foregroundColor = Color.accentColor
                text[range].inlinePresentationIntent = .stronglyEmphasized
                rest = range.upperBound..<text.endIndex
            }
        }
        return Text(text)
    }
    private func result(_ hit:Search.Match,snapshot:Publication) -> some View {
        let text = query
        let range = scope
        let order = sort
        let valid = {
            active && published?.id == snapshot.id && query == text && scope == range && sort == order &&
                !page.confirmed.deleted(hit.root.id) && !page.confirmed.deleted(hit.id)
        }
        return CommentExcerpt(row:hit.row,parent:hit.child == nil ? nil : hit.root,
                              filter:snapshot.filter,subject:page.subject,scope:snapshot.owner.scope,
                              recordable:!text.trimmed.isEmpty,current:valid) {
            BpxReplyMenuHost(item:hit.row,allowed:valid()) { choice in
                resultButton(hit,choice:choice,valid:valid)
            }
        }
    }
    private func resultButton(_ hit:Search.Match,choice:Binding<BpxRowChoice?>?,valid:@escaping () -> Bool) -> some View {
        let row = hit.row
        return Button {
            guard valid() else { return }
            selection = hit
        } label: {
            HStack(alignment:.top,spacing:10) {
                Cover(row.face,symbol:"person.fill").frame(width:34,height:34).clipShape(Circle())
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        highlighted(row.name).lineLimit(1).font(.subheadline.bold())
                        if row.mid == creator && creator > 0 { Text("UP").foregroundStyle(.tint) }
                        if row.charged { Text("充电").foregroundStyle(.orange) }
                    }.font(.caption.bold())
                    highlighted(row.text).font(.body).multilineTextAlignment(.leading).lineLimit(5)
                    if hit.child != nil { Text("回复于 " + hit.root.name + " 的评论").lineLimit(1).font(.caption) }
                    HStack {
                        Text(row.date)
                        Spacer()
                        Label(Format.count(row.likes),systemImage:"hand.thumbsup")
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(.plain).contextMenu {
            Button("复制正文") { if valid() { UIPasteboard.general.string = row.text } }
            if let choice {
                BpxRowMenu(options:.comment(id:row.id,author:row.name,content:row.text),
                           selection:Binding(get:{ choice.wrappedValue },set:{ value in
                               if value == nil || valid() { choice.wrappedValue = value }
                           }))
            }
        }
    }
    private var results:some View {
        return VStack(spacing:8) {
            HStack {
                Picker("搜索范围",selection:$scope) {
                    ForEach(Search.Scope.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
                Spacer()
                Picker("排序",selection:$sort) {
                    ForEach(Search.Sort.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width:125)
            }
            HStack {
                if data.end == nil && !failed { ProgressView().controlSize(.small) }
                Text(progress).foregroundStyle(.secondary)
                Spacer()
                if failed { Button("重试") { failed = false; retry += 1 } }
            }.font(.footnote)
            if query.trimmed.isEmpty {
                ContentUnavailableView("输入正文或作者昵称",systemImage:"text.magnifyingglass")
            } else if let snapshot = published {
                let hits = data.results(query,scope:scope,sort:sort,mid:creator,filter:snapshot.filter,
                                        confirmed:page.confirmed)
                List {
                    Section("匹配 \(hits.count) 条") {
                        ForEach(hits) { hit in result(hit,snapshot:snapshot) }
                    }
                }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
                .overlay { if hits.isEmpty { Text("当前范围暂无匹配结果").foregroundStyle(.secondary) } }
            } else { ProgressView("正在整理评论") }
        }.padding(.horizontal,14)
    }
    private func detail(_ hit:Search.Match) -> some View {
        NavigationStack {
            Group {
                if let snapshot = published,selection?.id == hit.id,
                   !snapshot.filter.blocks(hit.root.content),!snapshot.filter.blocks(hit.row.content) {
                    let jump:(Double) -> Void = { seconds in
                        guard published?.id == snapshot.id,selection?.id == hit.id else { return }
                        selection = nil
                        seek(seconds)
                    }
                    if let child = hit.child,let oid = Int(page.subject.id),let root = Int(hit.root.id),
                       let target = Int(child.id),let anchor = CommentAnchor(type:page.subject.type,oid:oid,root:root,target:target) {
                        LocatedDiscussion(anchor:anchor,parentComments:page,duration:duration,
                                          creator:creator,filter:snapshot.filter,seek:jump)
                    } else {
                        LocatedReplyScroll { viewport in
                            Discussion(subject:page.subject,root:hit.root,replyViewport:viewport,seek:jump,
                                       duration:duration,commentCreator:creator,parentComments:page)
                        }
                    }
                }
            }
            .id(hit.id)
            .navigationTitle(hit.child == nil ? "评论详情" : "定位到的回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("返回搜索") { selection = nil } }
            .destinations()
        }
    }
    var body:some View {
        NavigationStack {
            Group {
                if available { results }
            }
            .navigationTitle("搜索本视频评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"搜索正文或作者")
            .sheet(item:$selection) { hit in detail(hit) }
            .task(id:Work(enabled:active,retry:retry,owner:owner)) { await load() }
        }
        .presentationDetents([.large])
        .onChange(of:rules) { selection = nil }
        .onChange(of:page.confirmed.revision) {
            if let selection,page.confirmed.deleted(selection.id) || page.confirmed.deleted(selection.root.id) {
                self.selection = nil
            }
        }
        .onChange(of:library.historyScope) { dismiss() }
        .onChange(of:hidden) { if hidden { dismiss() } }
        .onChange(of:library.privacy.locked || library.showLogin) {
            if library.privacy.locked || library.showLogin {
                generation = nil
                selection = nil
                publication = nil
                dismiss()
            }
        }
    }
}
