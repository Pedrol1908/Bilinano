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
    private var active:Bool {
        !hidden && current() && page.session == library.historyScope && !library.privacy.locked &&
            !library.showLogin && phase == .active && selection == nil
    }
    private struct Work:Equatable {
        let enabled:Bool
        let retry:Int
    }
    private func load() async {
        guard active,!failed else { return }
        let tag = UUID()
        generation = tag
        defer { if generation == tag { generation = nil } }
        while active,!Task.isCancelled,generation == tag,let request = data.next {
            do {
                let raw = try await Service.shared.searchCommentPage(page.subject,scope:page.session,request:request)
                guard generation == tag,active,!Task.isCancelled else { return }
                data.accept(raw,for:request)
                await Task.yield()
            } catch {
                if !Task.isCancelled,active,generation == tag { failed = true }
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
    private func result(_ hit:Search.Match) -> some View {
        BpxReplyMenuHost(item:hit.row,allowed:active) { choice in
            resultButton(hit,choice:choice)
        }
    }
    private func resultButton(_ hit:Search.Match,choice:Binding<BpxRowChoice?>?) -> some View {
        let row = hit.row
        return Button {
            guard active else { return }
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
            Button("复制正文") { UIPasteboard.general.string = row.text }
            if let choice {
                BpxRowMenu(options:.comment(id:row.id,author:row.name,content:row.text),selection:choice)
            }
        }
    }
    private var results:some View {
        let hits = data.results(query,scope:scope,sort:sort,mid:creator,
                                filter:LocalCommentFilter(LocalCommentRules.read(rules)))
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
            } else {
                List {
                    Section("匹配 \(hits.count) 条") {
                        ForEach(hits) { hit in result(hit) }
                    }
                }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
                .overlay { if hits.isEmpty { Text("当前范围暂无匹配结果").foregroundStyle(.secondary) } }
            }
        }.padding(.horizontal,14)
    }
    private func detail(_ hit:Search.Match) -> some View {
        NavigationStack {
            ScrollView {
                Discussion(subject:page.subject,root:hit.root,highlighted:hit.child,seek:{ seconds in
                    guard current(),selection?.id == hit.id,!hidden,page.session == library.historyScope else { return }
                    selection = nil
                    seek(seconds)
                },duration:duration,parentComments:page)
            }
            .navigationTitle(hit.child == nil ? "评论详情" : "定位到的回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("返回搜索") { selection = nil } }
            .destinations()
        }
    }
    var body:some View {
        NavigationStack {
            Group {
                if current() && !hidden && page.session == library.historyScope { results }
            }
            .navigationTitle("搜索本视频评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"搜索正文或作者")
            .sheet(item:$selection) { hit in detail(hit) }
            .task(id:Work(enabled:active,retry:retry)) { await load() }
        }
        .presentationDetents([.large])
        .onChange(of:rules) { selection = nil }
        .onChange(of:library.historyScope) { dismiss() }
        .onChange(of:hidden) { if hidden { dismiss() } }
    }
}
