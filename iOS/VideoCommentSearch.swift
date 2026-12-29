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
    private struct Selection:Identifiable {
        let id = UUID()
        let page:ObjectIdentifier
        let query:Search.Query
        let hit:Search.Match
    }
    @State private var selection:Selection?
    @State private var editingRules = false
    @State private var reading:Search.Reading?
    // Visibility changes should not rerun a full-text search on every scroll.
    private final class Window {
        private var rows = [UUID:String]()
        var ids:Set<String> { Set(rows.values) }
        func set(_ row:String?,for token:UUID) { rows[token] = row }
    }
    private struct Visibility:ViewModifier {
        let window:Window
        let row:String
        @State private var token = UUID()
        func body(content:Content) -> some View {
            content.onScrollVisibilityChange(threshold:0.01) { shown in
                window.set(shown ? row : nil,for:token)
            }
            .onDisappear { window.set(nil,for:token) }
        }
    }
    @State private var window = Window()
    private struct Return:Equatable {
        let bookmark,snapshot:UUID
    }
    private var searchKey:Search.Query {
        .init(subject:page.subject,session:page.session,text:query.trimmed,range:scope,order:sort)
    }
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
        _data = State(initialValue:VideoCommentSearchPolicy(seed:page.selected.items,subject:page.subject))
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
        let input:ProjectionInput
        let rows:Search
        let filter:LocalCommentFilter
    }
    private var published:Publication? {
        guard available,let publication,publication.input.owner == owner,
              publication.input.revision == page.confirmed.revision else { return nil }
        return publication
    }
    private struct Work:Equatable {
        let enabled:Bool
        let retry:Int
        let page:ObjectIdentifier
        let scope:HistoryScope
    }
    private var work:Work {
        Work(enabled:active,retry:retry,page:ObjectIdentifier(page),scope:library.historyScope)
    }
    private struct ProjectionInput:Equatable {
        let owner:Owner
        let requests:Int
        let revision:UInt
    }
    private var projectionInput:ProjectionInput? {
        available ? ProjectionInput(owner:owner,requests:data.requests,revision:page.confirmed.revision) : nil
    }
    // VideoCommentViewModel.fullSearchReplies + contentFiltered(mapLatest).
    // Reading a cursor and reprojecting the accepted rows are independent.
    // A rule edit must not cancel and reissue an in-flight network request.
    // Keep the previous, fully filtered snapshot on screen while the next
    // page is analyzed. Never expose an unclassified row to copy or BPX.
    private func publish(_ input:ProjectionInput?) async {
        guard let input,!Task.isCancelled,input == projectionInput,publication?.input != input else { return }
        let candidate = data
        let expected = input.owner
        var filter = LocalCommentFilter(LocalCommentRules.read(expected.rules))
        let options = filter.rules.detection
        if options.active {
            let evidence = candidate.detectionRows(confirmed:page.confirmed)
            filter.projection = await worker.project(evidence,options:options,creator:expected.creator,
                                                     viewer:expected.viewer,session:expected.scope.session)
        }
        guard !Task.isCancelled,input == projectionInput else { return }
        publication = Publication(input:input,rows:candidate,filter:filter)
    }
    private func load(_ expected:Work) async {
        guard expected.enabled,expected == work,!Task.isCancelled else { return }
        let tag = UUID()
        generation = tag
        defer { if generation == tag { generation = nil } }
        while !Task.isCancelled,generation == tag,expected == work {
            if data.skipRemovedFloors(page.confirmed) { failed = false }
            guard !failed,let request = data.next else { return }
            do {
                let raw = try await Service.shared.searchCommentPage(page.subject,scope:page.session,request:request)
                guard generation == tag,!Task.isCancelled,expected == work else { return }
                if data.skipRemovedFloors(page.confirmed,completed:request) { continue }
                data.accept(raw,for:request)
                await Task.yield()
            } catch {
                guard !Task.isCancelled,generation == tag,expected == work else { return }
                if data.skipRemovedFloors(page.confirmed,completed:request) { continue }
                failed = true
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
            active && !editingRules && published?.id == snapshot.id && query == text && scope == range && sort == order &&
                !page.confirmed.deleted(hit.root.id) && !page.confirmed.deleted(hit.id)
        }
        return CommentExcerpt(row:hit.row,parent:hit.child == nil ? nil : hit.root,
                              filter:snapshot.filter,subject:page.subject,scope:snapshot.input.owner.scope,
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
            saveReading(selected:hit.id)
            selection = Selection(page:ObjectIdentifier(page),query:searchKey,hit:hit)
        } label: {
            HStack(alignment:.top,spacing:10) {
                Cover(row.face,symbol:"person.fill").frame(width:34,height:34).clipShape(Circle())
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        highlighted(row.name).lineLimit(1).font(.subheadline.bold())
                        if row.mid == creator && creator > 0 { Text("UP").foregroundStyle(.tint) }
                        if row.charged { Text("充电").foregroundStyle(.orange) }
                    }.font(.caption.bold())
                    highlighted(row.text).videoReadingText().multilineTextAlignment(.leading).lineLimit(5)
                    if hit.child != nil { Text("回复于 " + hit.root.name + " 的评论").lineLimit(1).font(.caption) }
                    HStack {
                        CommentMetadataLine(item:row)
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
    private func matches(_ snapshot:Publication) -> [Search.Match] {
        snapshot.rows.results(query,scope:scope,sort:sort,mid:creator,filter:snapshot.filter,confirmed:page.confirmed)
    }
    private func saveReading(selected:String? = nil) {
        guard let snapshot = published else { reading = nil; return }
        reading = Search.Reading(searchKey,hits:matches(snapshot),visible:window.ids,selected:selected)
    }
    private func resultList(_ snapshot:Publication) -> some View {
        let hits = matches(snapshot)
        let pending = active && !editingRules ? reading.map { Return(bookmark:$0.id,snapshot:snapshot.id) } : nil
        return ScrollViewReader { proxy in
            List {
                if snapshot.input != projectionInput,active {
                    Label("正在更新匹配结果",systemImage:"arrow.triangle.2.circlepath").font(.caption)
                }
                Section("匹配 \(hits.count) 条") {
                    ForEach(hits) { hit in
                        result(hit,snapshot:snapshot)
                            .id(hit.id)
                            .modifier(Visibility(window:window,row:hit.id))
                    }
                }
            }
            .listStyle(.plain).scrollDismissesKeyboard(.interactively)
            .overlay {
                if hits.isEmpty,snapshot.input == projectionInput {
                    Text("当前范围暂无匹配结果").foregroundStyle(.secondary)
                }
            }
            .onScrollPhaseChange { _,phase in
                if phase == .interacting,active,!editingRules { reading = nil }
            }
            .task(id:pending) {
                guard let pending else { return }
                await Task.yield()
                guard !Task.isCancelled,let saved = reading,saved.id == pending.bookmark,
                      active,!editingRules,published?.id == pending.snapshot else { return }
                reading = nil
                if let destination = saved.destination(searchKey,hits:hits,visible:window.ids) {
                    proxy.scrollTo(destination,anchor:.top)
                }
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
                resultList(snapshot)
            } else { ProgressView("正在整理评论") }
        }.padding(.horizontal,14)
    }
    private func owns(_ visit:Selection) -> Bool {
        selection?.id == visit.id && visit.query == searchKey && ObjectIdentifier(page) == visit.page &&
            page.session == library.historyScope && !page.confirmed.deleted(visit.hit.root.id)
    }
    private func permits(_ visit:Selection) -> Bool {
        guard owns(visit),let snapshot = published else { return false }
        return snapshot.rows.available(visit.hit,filter:snapshot.filter,confirmed:page.confirmed,retainingFloor:true)
    }
    // Preserve the editor, loaded cursor and nested settings while the
    // search evidence is recomputed. The sheet's own Discussion observes
    // current rules. Hide it meanwhile and recheck each timestamp action.
    @ViewBuilder private func thread(_ visit:Selection,filter:LocalCommentFilter?) -> some View {
        let hit = visit.hit
        let retired = page.confirmed.deleted(hit.id)
        let jump:(Double) -> Void = { seconds in
            guard permits(visit),retired == page.confirmed.deleted(hit.id) else { return }
            selection = nil
            seek(seconds)
        }
        if let child = hit.child,let oid = Int(page.subject.id),let root = Int(hit.root.id),
           let target = Int(child.id),let anchor = CommentAnchor(type:page.subject.type,oid:oid,root:root,target:target) {
            LocatedDiscussion(anchor:anchor,parentComments:page,duration:duration,creator:creator,
                              filter:filter,seek:jump,knownRoot:hit.root)
        } else if hit.child == nil {
            LocatedReplyScroll { viewport in
                Discussion(subject:page.subject,root:hit.root,replyViewport:viewport,seek:jump,
                           duration:duration,commentCreator:creator,parentComments:page)
            }
        } else {
            Label("无法定位这条回复",systemImage:"info.circle")
        }
    }
    private func detail(_ visit:Selection) -> some View {
        let show = permits(visit)
        return NavigationStack {
            Group {
                if owns(visit) {
                    thread(visit,filter:show ? published?.filter : nil)
                        .opacity(show ? 1 : 0)
                        .accessibilityHidden(!show)
                        .allowsHitTesting(show)
                        .overlay {
                            if !show {
                                if published == nil {
                                    ProgressView("正在更新评论显示")
                                } else {
                                    VStack(spacing:16) {
                                        Label("这条评论或所在楼层已不在当前搜索结果中",systemImage:"eye.slash")
                                        NavigationLink("管理评论屏蔽") { CommentBlockSettings() }
                                    }
                                    .padding()
                                    .accessibilityIdentifier("video-comment-search-unavailable")
                                }
                            }
                        }
                }
            }
            .id(visit.id)
            .navigationTitle(visit.hit.child == nil || page.confirmed.deleted(visit.hit.id) ? "评论详情" : "定位到的回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("返回搜索") { if selection?.id == visit.id { selection = nil } } }
            .destinations()
        }
    }
    var body:some View {
        let request = work
        let input = projectionInput
        NavigationStack {
            Group {
                if available { results }
            }
            .navigationTitle("搜索本视频评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Button("评论屏蔽",systemImage:"line.3.horizontal.decrease.circle") {
                        if active { saveReading(); editingRules = true }
                    }.disabled(!active).accessibilityIdentifier("video-comment-search-rules")
                }
                ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } }
            }
            .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"搜索正文或作者")
            .sheet(item:$selection) { visit in detail(visit) }
            .sheet(isPresented:$editingRules) {
                NavigationStack {
                    CommentBlockSettings().toolbar {
                        ToolbarItem(placement:.confirmationAction) { Button("完成") { editingRules = false } }
                    }
                }
            }
            .task(id:request) { await load(request) }
            .task(id:input) { await publish(input) }
        }
        .presentationDetents([.large])
        .onChange(of:searchKey) { reading = nil; selection = nil }
        .onChange(of:page.confirmed.revision) {
            if let selection,!owns(selection) {
                self.selection = nil
            }
            // A failed page may have lost its root in another live host.
            // Resume at the next readable floor without retrying the old one.
            if failed,let root = data.next?.root,page.confirmed.deleted(root) {
                failed = false
                retry &+= 1
            }
        }
        .onChange(of:library.historyScope) { editingRules = false; dismiss() }
        .onChange(of:hidden) { if hidden { editingRules = false; dismiss() } }
        .onChange(of:library.privacy.locked || library.showLogin) {
            if library.privacy.locked || library.showLogin {
                generation = nil
                editingRules = false
                selection = nil
                publication = nil
                dismiss()
            }
        }
    }
}
