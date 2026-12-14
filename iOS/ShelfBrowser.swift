// GPL-3.0 · WatchLaterScreen, FavoriteRepository and FavoriteResourceOrderPolicy
import SwiftUI

// PersonalFavoriteRepository: the four non-video sections share one paged list and
// a swipe-to-remove action; articles post the opus body instead of a form field.
struct FavoriteCategoriesPage: View {
    @Environment(Library.self) private var library
    @State private var section = FavoriteSection.article
    @State private var items:[FavoriteCategoryItem] = []
    @State private var page = 1
    @State private var more = false
    @State private var busy = false
    @State private var failure:String?
    @State private var removing:FavoriteCategoryItem?
    var body: some View {
        List {
            Picker("分类",selection:$section) {
                ForEach(FavoriteSection.allCases,id:\.self) { value in Text(value.title).tag(value) }
            }.pickerStyle(.segmented)
            ForEach(items) { item in
                VStack(alignment:.leading,spacing:4) {
                    Text(item.title).lineLimit(2)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !item.badge.isEmpty {
                        Text(item.badge).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .swipeActions { Button("移除",role:.destructive) { removing = item } }
            }
            if busy { ProgressView().frame(maxWidth:.infinity) }
            else if more { Button("加载更多") { Task { await load(reset:false) } } }
            else if !items.isEmpty { Text("没有更多了").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("非视频收藏")
        .task { await load(reset:true) }
        .onChange(of:section) { _, _ in Task { await load(reset:true) } }
        .confirmationDialog("确定移除这条收藏？",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),presenting:removing) { item in
            Button("移除",role:.destructive) { Task { await remove(item) } }
        }
        .problem($failure)
    }
    private func load(reset:Bool) async {
        guard let user = library.account?.id,!busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        let target = reset ? 1 : page + 1
        do {
            let result:(items:[FavoriteCategoryItem],more:Bool)
            switch section {
            case .article:
                result = try await Service.shared.favoriteArticles(page:target)
            case .note,.published:
                result = try await Service.shared.favoriteNotes(page:target,published:section == .published,
                                                               csrf:await Service.shared.csrf)
            case .topic:
                result = try await Service.shared.favoriteTopics(page:target)
            case .course:
                result = try await Service.shared.favoriteCourses(mid:user,page:target)
            }
            items = reset ? result.items : items + result.items
            page = target
            more = result.more
        } catch { failure = error.localizedDescription }
    }
    private func remove(_ item:FavoriteCategoryItem) async {
        do {
            try await Service.shared.removeFavorite(item,csrf:await Service.shared.csrf)
            items.removeAll { $0.id == item.id && $0.section == item.section }
            removing = nil
        } catch { failure = error.localizedDescription }
    }
}

private struct ShelfConfirmation {
    let owner:Int
    let title:String
    let api:Endpoint
    let fields:[String:String]
    let destructive:Bool
    var removed:Media? = nil
}

struct ShelfBrowser:View {
    var folder:CollectionFolder? = nil
    @Environment(Library.self) private var library
    @State private var result = ShelfPages()
    @State private var loadedOwner:Int?
    @State private var undo:Media?
    @State private var cacheRequest:FeedCacheRequest?
    private var rows:[Media] { result.items }
    @State private var query = ShelfQuery()
    @State private var input = ""
    @State private var editing = false
    @State private var sorting = false
    @State private var original:[Media] = []
    @State private var selected = Set<Int>()
    @State private var folders:[CollectionFolder] = []
    @State private var pending:ShelfConfirmation?
    @State private var failure:String?
    @State private var busy = false
    @State private var loading = false
    @State private var ticket = UUID()
    private var later:Bool { folder == nil }
    private var title:String { folder?.name ?? "稍后再看" }
    private var listed:[Media] { later ? query.order.display(rows) : rows }
    private var chosen:[Int] { rows.map(\.aid).filter { selected.contains($0) } }
    private var targets:[CollectionFolder] { folders.filter { $0.id != folder?.id && $0.id > 0 && !$0.season } }
    private var canSort:Bool {
        !later && result.sortable && query.order == .latest && query.keyword.isEmpty && rows.count > 1 && !loading
    }

    var body:some View {
        Group {
            if library.account == nil { LoginPrompt() }
            else {
                List {
                    if editing { batchControls }
                    else if sorting { Text("拖动右侧把手调整已加载视频的次序。保存后同步到本账号。").font(.footnote) }
                    else { filters }
                    if !later,!editing,!sorting { NavigationLink("非视频收藏") { FavoriteCategoriesPage() } }
                    if sorting {
                        ForEach(rows) { video in Text(video.title).lineLimit(2) }
                            .onMove { indices,offset in result.items.move(fromOffsets:indices,toOffset:offset) }
                    } else {
                        let order = listed
                        ForEach(order) { video in row(video,order:order) }
                        if loading || busy { ProgressView().frame(maxWidth:.infinity) }
                        else if let failure {
                            Text(failure).font(.footnote).foregroundStyle(.secondary)
                            Button("重新加载") { Task { await load(true) } }
                        } else if let next = result.next {
                            Button("加载更多") { Task { await load(false,page:next) } }
                                .id(next)
                                .onAppear {
                                    if later && !result.manual && !editing {
                                        Task { await load(false,page:next) }
                                    }
                                }
                        } else if rows.isEmpty { Empty("没有符合条件的视频") }
                    }
                }
                .environment(\.editMode,.constant(sorting ? .active : .inactive))
                .refreshable { if !editing && !sorting && !busy { await load(true) } }
                .disabled(busy)
            }
        }
        .navigationTitle(later && result.total > 0 ? "\(title) (\(result.total))" : title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge:.bottom) {
            if let item = undo, later, !editing {
                HStack(spacing:12) {
                    Text("已移除「\(item.title)」").lineLimit(1)
                    Spacer()
                    Button("撤销") { restore(item) }.disabled(busy)
                    Button { undo = nil } label: { Image(systemName:"xmark") }.accessibilityLabel("关闭")
                }.padding().background(.regularMaterial)
            }
        }
        .toolbar {
            if library.account != nil {
                if sorting {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { result.items = original; sorting = false }.disabled(busy) }
                    ToolbarItem(placement:.confirmationAction) { Button("保存") { saveOrder() }.disabled(busy) }
                } else {
                    ToolbarItem(placement:.primaryAction) {
                        Button(editing ? "完成" : "批量管理") {
                            editing.toggle()
                            selected = []
                            if editing { Task { await retrieveFolders() } }
                        }.disabled(busy || loading)
                    }
                }
            }
        }
        .task(id:library.account?.id) {
            if loadedOwner != library.account?.id {
                ticket = UUID(); loadedOwner = library.account?.id; loading = false
                result = ShelfPages(); folders = []; selected = []; pending = nil; undo = nil; cacheRequest = nil
                original = []; editing = false; sorting = false
                query = ShelfQuery(folder:folder?.id)
                input = ""
            }
            if library.account != nil && !editing && !sorting && !busy { await load(true) }
        }
        .onChange(of:library.laterRevision) {
            if later && !editing && !busy { Task { await load(true) } }
        }
        .sheet(item:$cacheRequest) { batch in
            PrivacyGate { CachePicker(request:batch) }
        }
        .confirmationDialog(pending?.title ?? "确认操作",isPresented:Binding(get:{ pending != nil },set:{ if !$0 { pending = nil } }),
                            titleVisibility:.visible,presenting:pending) { action in
            Button("确认",role:action.destructive ? .destructive : nil) { commit(action) }
            Button("取消",role:.cancel) {}
        }
    }
    @ViewBuilder private var filters:some View {
        Section {
            HStack {
                TextField("搜索" + title,text:$input).submitLabel(.search).onSubmit { search() }
                if !input.isEmpty || !query.keyword.isEmpty {
                    Button { input = ""; search() } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.borderless).accessibilityLabel("清空搜索")
                }
                Button("搜索") { search() }.buttonStyle(.borderless)
            }
            if later {
                Picker("显示范围",selection:$query.unfinished) {
                    Text("全部").tag(false); Text("未看完").tag(true)
                }.pickerStyle(.segmented).onChange(of:query.unfinished) { Task { await load(true) } }
            }
            Picker("排序",selection:$query.order) {
                ForEach(ShelfOrder.allCases.filter { order in
                    if later { return order != .random }
                    if order == .earliest { return query.keyword.isEmpty }
                    return order != .short && order != .long
                },id:\.self) { order in Text(order.rawValue).tag(order) }
            }.onChange(of:query.order) { previous,current in
                if !later || (previous == .earliest) != (current == .earliest) { Task { await load(true) } }
            }
            if later && !rows.isEmpty {
                Button { library.listenLater(listed) } label: {
                    Label("全部听（已加载 \(rows.count) 项）",systemImage:"headphones")
                }
            }
            if !rows.isEmpty {
                Button { openCache(listed) } label: { Label("批量缓存已加载视频",systemImage:"arrow.down.circle") }
            }
            if canSort {
                Button("调整收藏顺序") { original = rows; sorting = true }
            }
        } footer: {
            if later && [.short,.long,.date,.views].contains(query.order) { Text("按已加载的视频排序") }
            if !later && query.order == .random { Text("每页随机排序") }
        }
    }
    @ViewBuilder private var batchControls:some View {
        Section {
            HStack {
                Button("全选已加载") { selected = Set(rows.map(\.aid).filter { $0 > 0 }) }
                Spacer()
                Button("取消选择") { selected = [] }
            }.buttonStyle(.borderless)
            if !selected.isEmpty {
                Button("缓存所选视频") { openCache(listed.filter { selected.contains($0.aid) }) }
                Menu("复制到收藏夹") { destinations(.copy) }
                Menu("移动到收藏夹") { destinations(.move) }
                Button("移除所选视频",role:.destructive) { prepare(.delete,ids:chosen) }
            } else {
                Button("清理失效视频",role:.destructive) { prepare(.clearInvalid) }
                if later {
                    Button("清理已看完的视频",role:.destructive) { prepare(.clearWatched) }
                    Button("清空稍后再看",role:.destructive) { prepare(.clearAll) }
                }
            }
        } header: { Text("已选 \(selected.count) 项") } footer: {
            if selected.isEmpty { Text("清理操作会影响整个列表，包括尚未加载或被筛选隐藏的视频。") }
        }
    }
    @ViewBuilder private func destinations(_ edit:ShelfEdit) -> some View {
        if targets.isEmpty { Button("重新获取收藏夹") { Task { await retrieveFolders() } } }
        ForEach(targets) { target in
            Button(target.name) { prepare(edit,ids:chosen,target:target) }
        }
    }
    @ViewBuilder private func row(_ item:Media,order:[Media]) -> some View {
        if editing {
            Button {
                if !selected.insert(item.aid).inserted { selected.remove(item.aid) }
            } label: {
                HStack {
                    Image(systemName:selected.contains(item.aid) ? "checkmark.circle.fill" : "circle")
                    Text(item.title).lineLimit(2).foregroundStyle(.primary)
                }
            }.disabled(item.aid <= 0 || busy)
        } else {
            VideoCard(item:item,compact:true,later:later,playlist:order)
                .swipeActions(allowsFullSwipe:false) {
                    Button("移除",role:.destructive) { prepare(.delete,ids:[item.aid]) }
                }
        }
    }

    private func openCache(_ items:[Media]) {
        guard let owner = library.account?.id,owner == loadedOwner,!library.privacy.locked else { return }
        let batch = FeedCacheRequest(owner:owner,items:items)
        guard !batch.videos.isEmpty else { library.message = "请选择可缓存的普通视频"; return }
        cacheRequest = batch
    }
    private func search() {
        query.keyword = input.trimmed
        if !later && !query.keyword.isEmpty && query.order == .earliest { query.order = .latest }
        else { Task { await load(true) } }
    }
    private func load(_ reset:Bool,page:Int = 1,afterMutation:Bool = false) async {
        guard let owner = library.account?.id,owner == loadedOwner,!busy || afterMutation,!sorting else { return }
        if !reset && (loading || result.next != page || !result.matches(query)) { return }
        let key = UUID(), snapshot = query
        ticket = key
        loading = true; failure = nil
        if reset && !result.matches(snapshot) { result = ShelfPages(); selected = [] }
        defer { if key == ticket { loading = false } }
        let limit = reset && later ? max(1,result.page) : 1
        var updated = reset ? ShelfPages() : result
        var number = reset ? updated.firstPage(for:snapshot,folderCount:folder?.count ?? 0) : page
        do {
            for _ in 0..<limit {
                try Task.checkCancellation()
                let data = try await Service.shared.request(later ? .getWatchLaterPage : .getFavoriteList,
                                                           snapshot.fields(page:number),signed:later)
                guard key == ticket, owner == library.account?.id, !Task.isCancelled else { return }
                updated.append(data,query:snapshot,number:number)
                guard updated.matches(query) else { return }
                guard let next = updated.next,!updated.manual else { break }
                number = next
            }
            result = updated
            selected.formIntersection(Set(updated.items.map(\.aid)))
        } catch {
            if key == ticket,owner == library.account?.id,!Task.isCancelled { failure = error.localizedDescription }
        }
    }
    private func restore(_ item:Media) {
        guard !busy,let owner = library.account?.id,owner == loadedOwner,undo?.id == item.id else { return }
        busy = true; ticket = UUID(); loading = false
        Task {
            defer { busy = false }
            do {
                try await Service.shared.setLater(item,add:true,owner:owner)
                guard owner == library.account?.id else { return }
                undo = nil
                try? await library.refreshLater()
                if owner == library.account?.id { await load(true,afterMutation:true) }
            } catch { if owner == library.account?.id { library.message = error.localizedDescription } }
        }
    }
    private func retrieveFolders() async {
        guard let user = library.account else { return }
        do {
            let data = try await Service.shared.folders(mid:user.id)
            if user.id == library.account?.id { folders = data }
        } catch { library.message = error.localizedDescription }
    }
    private func prepare(_ action:ShelfEdit,ids:[Int] = [],target:CollectionFolder? = nil) {
        guard let me = library.account, !busy,Set(ids).isSubset(of:Set(rows.map(\.aid))) else { return }
        do {
            let (api,fields) = try action.request(user:me.id,source:folder?.id,target:target?.id,ids:ids)
            let question:String
            switch action {
            case .delete: question = "从「\(title)」移除这 \(ids.count) 个视频？"
            case .copy: question = "复制 \(ids.count) 个视频到「\(target?.name ?? "")」？"
            case .move: question = "把 \(ids.count) 个视频从「\(title)」移到「\(target?.name ?? "")」？"
            case .clearInvalid: question = "清理整个「\(title)」中的失效视频？"
            case .clearWatched: question = "移除整个稍后再看列表中已看完的视频？"
            case .clearAll: question = "清空稍后再看中的全部视频？包含未加载内容，操作无法撤销。"
            }
            let removed = later && action == .delete && ids.count == 1 ? rows.first(where:{ $0.aid == ids[0] }) : nil
            pending = ShelfConfirmation(owner:me.id,title:question,api:api,fields:fields,destructive:action != .copy,removed:removed)
        } catch { library.message = error.localizedDescription }
    }
    private func saveOrder() {
        guard let folder,let owner = library.account?.id,!busy else { return }
        do {
            let sort = try ShelfEdit.reorder(original.map(\.aid),rows.map(\.aid))
            guard !sort.isEmpty else { sorting = false; return }
            pending = ShelfConfirmation(owner:owner,title:"同步到「\(folder.name)」的收藏顺序？",
                                        api:.sortFavResources,fields:["media_id":String(folder.id),"sort":sort],destructive:false)
        } catch { library.message = error.localizedDescription }
    }
    private func commit(_ action:ShelfConfirmation) {
        guard !busy,library.account?.id == action.owner else { return }
        busy = true; ticket = UUID(); loading = false
        Task {
            defer { busy = false }
            do {
                _ = try await Service.shared.owned(action.api,action.fields,user:action.owner)
                guard library.account?.id == action.owner else { return }
                selected = []; editing = false; sorting = false; original = []
                undo = action.removed
                if let removed = action.removed {
                    result.items.removeAll { $0.id == removed.id }
                    result.total = max(0,result.total-1)
                }
                if later { try? await library.refreshLater() }
                if library.account?.id == action.owner { await load(true,afterMutation:true) }
            } catch { if library.account?.id == action.owner { library.message = error.localizedDescription } }
        }
    }
}
