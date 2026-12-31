// GPL-3.0 · BpxChannelScreen / BpxMediaDetailSheet / BpxMediaNavigation (710).
import SwiftUI

private typealias Channel = BpxMediaChannelPolicy

// The source validates provider output. Only validated media queues and a
// declared detail mount or a native BV are navigable here. A feed cannot
// open an arbitrary URI or issue a second provider's search.
private struct ChannelNavigation {
    struct Queue:Identifiable {
        let id = UUID()
        let items:[ExternalMediaEntry]
        let start:Int
    }
    var detail:Channel.Item?
    var video:Media?
    var queue:Queue?
    var issue:String?

    @MainActor static func direct(_ item:Channel.Item,access:BpxMediaAccess) -> ExternalMediaEntry? {
        guard item.playable else { return nil }
        return BpxMediaRoutePolicy.groups(item.raw,source:access.source).first?.episodes.first
    }
    @MainActor mutating func open(_ target:Channel.Item,among siblings:[Channel.Item],access:BpxMediaAccess) {
        guard siblings.contains(target) else { return }
        if let video = target.nativeVideo {
            self.video = video
            return
        }
        if !target.detailID.isEmpty {
            guard access.source.mounts.contains(where:{ $0.slot == "media.detail" }) else {
                issue = "此来源没有提供详情入口"
                return
            }
            detail = target
            return
        }
        var start:Int?
        var entries = [ExternalMediaEntry]()
        for row in siblings {
            guard let entry = Self.direct(row,access:access) else { continue }
            if row.id == target.id { start = entries.count }
            entries.append(entry)
        }
        guard let start else {
            issue = "该条目没有获准使用的播放线路或解析器"
            return
        }
        queue = Queue(items:entries,start:start)
    }
}

private struct ChannelDestinations:ViewModifier {
    let access:BpxMediaAccess
    @Binding var route:ChannelNavigation
    let allowed:Bool
    let returned:() -> Void
    func body(content:Content) -> some View {
        content
            .navigationDestination(item:$route.video) { video in
                if allowed { PrivacyGate { Detail(item:video) } }
            }
            .navigationDestination(item:$route.detail) { seed in
                if allowed { BpxChannelDetail(access:access,seed:seed) }
            }
            .fullScreenCover(item:$route.queue,onDismiss:returned) { queue in
                NavigationStack {
                    Group {
                        if allowed { ExternalMediaScene(items:queue.items,start:queue.start,access:access) }
                        else { ContentUnavailableView("来源已停用或授权已变化",systemImage:"lock") }
                    }
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction) {
                            Button("关闭") { route.queue = nil }.accessibilityIdentifier("bpx-channel-close-player")
                        }
                    }
                }
            }
            .problem($route.issue)
    }
}

private struct ChannelCard:View {
    let access:BpxMediaAccess
    let item:Channel.Item
    let layout:Channel.Layout
    var related = false
    let favorite:Bool
    let resume:Double?
    let open:() -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    var body:some View {
        let side = layout == .list && !textSize.isAccessibilitySize
        let arrangement = side ? AnyLayout(HStackLayout(alignment:.top,spacing:10)) :
            AnyLayout(VStackLayout(alignment:.leading,spacing:10))
        return arrangement {
            BpxMediaCover(access:access,card:item.id,raw:item.raw,layout:layout,related:related)
            details
        }
        .padding(12)
        .frame(maxWidth:.infinity,minHeight:layout == .poster ? 170 : 0,alignment:.topLeading)
        .background(.background,in:.rect(cornerRadius:16))
    }
    private var details:some View {
        let raw = item.raw
        let more = !item.detailID.isEmpty
        let subtitle = item.subtitle
        let duration = raw["durationSec"].int
        let meta = [raw["authorName"].text.trimmed,raw["publishedAt"].text.trimmed,
                    !item.live && duration > 0 ? Format.clock(duration) : ""]
            .filter { !$0.isEmpty }.joined(separator:" · ")
        return Button(action:open) {
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:6) {
                    Image(systemName:item.videoID != nil ? "play.rectangle.fill" : item.live ? "dot.radiowaves.left.and.right" :
                            more ? "rectangle.stack" : item.playable ? "play.circle.fill" : "text.alignleft")
                        .foregroundStyle(item.live && item.videoID == nil ? Color.red : Color.accentColor)
                    if let bv = item.videoID { Text(verbatim:"站内视频 · " + bv) }
                    else if item.live { Text("直播").foregroundStyle(.red) }
                    if !raw["badge"].text.isEmpty {
                        Text(verbatim:raw["badge"].text).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:0)
                    if favorite { Image(systemName:"star.fill").foregroundStyle(.orange).accessibilityLabel("已收藏") }
                    if more { Image(systemName:"chevron.right").foregroundStyle(.secondary) }
                }.font(.caption.weight(.medium))
                Text(verbatim:item.title).font(.headline).lineLimit(layout == .poster ? 4 : 2)
                if !subtitle.isEmpty { Text(verbatim:subtitle).font(.subheadline).lineLimit(2) }
                if !meta.isEmpty { Text(verbatim:meta).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                if let resume,let seconds = Int(exactly:resume.rounded(.down)),seconds > 0 {
                    Text("上次看到 " + Format.clock(seconds)).foregroundStyle(Color.accentColor).font(.caption)
                }
                if item.videoID == nil,!more,!item.playable { Text("无站内播放入口").font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth:.infinity,alignment:.topLeading).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(item.videoID == nil && !more && !item.playable)
    }
}

struct BpxMediaChannel:View {
    let access:BpxMediaAccess
    let mount:BpxMediaSource.Mount
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @State private var feed:Channel.Feed
    @State private var results:Channel.Feed?
    @State private var keyword = ""
    @State private var initialSearch:String?
    @State private var route = ChannelNavigation()
    @State private var shelf = ExternalMediaPolicy.Shelf()
    @State private var lookup = Channel.Lookup()
    @State private var otherCategories:Channel.Categories?
    @State private var locating:Locate?
    @State private var lookupMessage:String?
    @State private var pinned:Channel.Layout?
    @State private var active:Load?
    @State private var failed:Load?
    @State private var failureMessage:String?
    @State private var confirming:SearchApproval?
    @State private var showing = false
    @State private var favoritesOnly = false
    @State private var resumeOnly = false
    @FocusState private var typing:Bool
    private struct Load:Identifiable {
        let id = UUID()
        let mount:BpxMediaSource.Mount
        let request:Channel.Request
        let base:Channel.Feed
    }
    private struct SearchApproval:Identifiable {
        let id = UUID()
        let job:Load
        let revision:String
        let hosts:[String]
    }
    private struct Locate:Identifiable {
        let id = UUID()
        let target:Channel.Match?
        let records:Channel.Saved
        var across = false
    }
    init(access:BpxMediaAccess,mount:BpxMediaSource.Mount,initialQuery:String = "") {
        self.access = access
        self.mount = mount
        _feed = State(initialValue:Channel.Feed(channel:mount.id))
        let query = initialQuery.trimmed
        _initialSearch = State(initialValue:mount.slot == "search.source" && !query.isEmpty ? query : nil)
    }
    private var allowed:Bool {
        _ = revision
        return !hidden && !library.privacy.locked && access.current(library) &&
            access.source.mounts.contains(mount) && ["channel.feed","search.source"].contains(mount.slot)
    }
    private var searchMount:BpxMediaSource.Mount? {
        mount.slot == "search.source" ? mount : access.source.mounts.first { $0.slot == "search.source" }
    }
    private var page:Channel.Feed { results ?? feed }
    private var style:Channel.Layout { textSize.isAccessibilitySize ? .list : pinned ?? page.layout }
    private var columns:[GridItem] {
        if style == .list { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum:style == .poster ? 138 : 186),spacing:12,alignment:.top)]
    }
    private func records() {
        guard allowed else { shelf = .init(); lookup = .init(); otherCategories = nil; return }
        shelf = ExternalMediaLibrary.read(library.historyScope)
        syncSaved()
    }
    private func syncSaved() {
        guard mount.slot == "channel.feed" else { return }
        let saved = Channel.Saved(shelf:shelf,provider:access.source.provider,remember:remember)
        if lookup.saved != saved { lookupMessage = nil }
        if otherCategories?.valid(feed,saved:saved) != true { otherCategories = nil }
        lookup.sync(saved,rows:feed.rows,source:access.source)
    }
    private func firstSearch() {
        guard let query = initialSearch,phase == .active,allowed,mount.slot == "search.source" else { return }
        initialSearch = nil
        guard results == nil,keyword.isEmpty,active == nil else { return }
        keyword = query
        submit()
    }
    private func reset() {
        active = nil
        failed = nil
        failureMessage = nil
        confirming = nil
        results = nil
        feed = .init(channel:mount.id)
        keyword = ""
        initialSearch = nil
        locating = nil
        lookupMessage = nil
        lookup = .init()
        otherCategories = nil
        route = .init()
        shelf = .init()
        favoritesOnly = false
        resumeOnly = false
        typing = false
    }
    private func resumeReading() {
        guard showing,phase == .active,allowed else { return }
        records()
        guard active == nil,failed == nil,confirming == nil,results == nil else { return }
        if mount.slot == "channel.feed",feed.page == 0 { begin(feed) }
        else { firstSearch() }
    }
    private func pauseReading() {
        typing = false
        confirming = nil
        if let active {
            failed = active
            failureMessage = "读取已暂停，可从上次请求继续。"
            self.active = nil
        }
        if locating != nil {
            locating = nil
            lookupMessage = "查找已暂停，已保留找到的内容。"
        }
    }
    private func begin(_ base:Channel.Feed) {
        guard showing,phase == .active,allowed,confirming == nil,let request = base.next else { return }
        let source = request.query.isEmpty ? mount : searchMount
        guard let source,source.slot == (request.query.isEmpty ? "channel.feed" : "search.source") else { return }
        let job = Load(mount:source,request:request,base:base)
        if !request.query.isEmpty {
            switch BpxMediaQueryStatus(access,slot:source.slot) {
            case .blocked:
                route.issue = BpxMediaQueryStatus.denied
                return
            case .online(let hosts):
                pauseReading()
                confirming = SearchApproval(job:job,revision:revision,hosts:hosts)
                return
            case .offline,.demo:break
            }
        }
        start(job)
    }
    private func approve(_ approval:SearchApproval) {
        guard confirming?.id == approval.id else { return }
        confirming = nil
        guard showing,phase == .active,allowed,approval.revision == revision,
              (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") == revision,
              approval.job.mount == searchMount,approval.job.mount.slot == "search.source",
              BpxMediaQueryStatus(access,slot:"search.source") == .online(approval.hosts) else { return }
        start(approval.job)
    }
    private func start(_ job:Load) {
        locating = nil
        lookupMessage = nil
        failed = nil
        failureMessage = nil
        if !job.request.query.isEmpty,job.request.page == 1 {
            favoritesOnly = false
            resumeOnly = false
            if results?.query != job.request.query { results = job.base }
        }
        active = job
    }
    private func fail(_ job:Load,message:String? = nil) {
        guard allowed,phase == .active,active?.id == job.id,!Task.isCancelled else { return }
        failureMessage = message
        failed = job
        active = nil
    }
    private func load(_ job:Load) async {
        guard allowed,phase == .active,active?.id == job.id,!Task.isCancelled else { return }
        do {
            let value = try await access.call(job.mount,input:job.request.input,library:library) {
                active?.id == job.id && phase == .active && allowed
            }
            guard allowed,phase == .active,active?.id == job.id,!Task.isCancelled else { return }
            var output = job.base
            guard output.accept(value,for:job.request) else { failed = job; active = nil; return }
            if job.request.query.isEmpty {
                if job.request.page == 1 { otherCategories = nil }
                feed = output
                results = nil
                syncSaved()
            }
            else { results = output }
            active = nil
        } catch is BpxMediaPermissionError { fail(job,message:BpxMediaQueryStatus.denied) }
        catch { fail(job) }
    }
    private func submit() {
        let query = keyword.trimmed
        guard allowed,phase == .active,!query.isEmpty,let searchMount else { return }
        initialSearch = nil
        typing = false
        begin(.init(channel:searchMount.id,query:query))
    }
    private func leaveSearch() {
        typing = false
        initialSearch = nil
        active = nil
        failed = nil
        failureMessage = nil
        confirming = nil
        keyword = ""
        results = nil
        if feed.page == 0,mount.slot == "channel.feed" { begin(feed) }
    }
    private func choose(_ row:Channel.Item) {
        guard allowed,phase == .active,page.rows.contains(row) else { return }
        typing = false
        locating = nil
        route.open(row,among:page.rows,access:access)
    }
    private func favorite(_ row:Channel.Item) {
        guard allowed,phase == .active,page.rows.contains(row),
              let entry = row.favoriteEntry(access.source) else { return }
        locating = nil
        do {
            shelf = try ExternalMediaLibrary.update(library.historyScope) { $0.toggle(entry) }
            syncSaved()
        }
        catch { route.issue = "无法保存本机收藏" }
    }
    private var uncheckedDetail:Channel.Item? {
        guard access.source.mounts.contains(where:{ $0.slot == "media.detail" }) else { return nil }
        return feed.rows.first { !$0.detailID.isEmpty && !lookup.checked.contains($0.id) }
    }
    private func match(_ key:String) -> Channel.Match? {
        lookup.matches[key] ?? otherCategories?.found[key]?.match
    }
    private var remaining:Int {
        lookup.saved?.keys.filter { match($0) == nil }.count ?? 0
    }
    private func locate(_ target:Channel.Match? = nil,across:Bool = false) {
        guard allowed,phase == .active,mount.slot == "channel.feed",results == nil,
              active == nil,failed == nil,locating == nil else { return }
        typing = false
        records()
        guard let saved = lookup.saved,!saved.keys.isEmpty else { return }
        if across || (target != nil && target.flatMap { lookup.matches[$0.id] } == nil) {
            if let target {
                guard otherCategories?.found[target.id]?.match == target else { return }
            } else {
                guard remaining > 0 else { return }
                if otherCategories == nil { otherCategories = .init(feed,saved:saved) }
                otherCategories?.retryPages()
            }
            lookupMessage = nil
            locating = Locate(target:target,records:saved,across:true)
            return
        }
        if let target {
            guard lookup.matches[target.id] == target,let row = feed.rows.first(where:{ $0.id == target.row })
            else { return }
            if !target.episode {
                guard row.favoriteEntry(access.source)?.identity == target.id else { return }
                choose(row)
                return
            }
        } else if uncheckedDetail == nil,feed.next == nil { lookup.retryFailures() }
        lookupMessage = nil
        locating = Locate(target:target,records:saved)
    }
    private func owns(_ work:Locate) -> Bool {
        !Task.isCancelled && locating?.id == work.id && allowed && phase == .active &&
            active == nil && results == nil && lookup.saved == work.records &&
            (!work.across || otherCategories?.valid(feed,saved:work.records) == true)
    }
    private func denied(_ work:Locate) {
        if owns(work) { lookupMessage = BpxMediaQueryStatus.denied }
    }
    private func acrossCategories(_ work:Locate) async {
        var pages = 0,details = 0
        var attempted = [Channel.Request]()
        while owns(work),remaining > 0 {
            if let row = otherCategories?.detail {
                guard details < 12 else { break }
                let result:Wire?
                do { result = try await access.detail(row,library:library) { owns(work) } }
                catch is BpxMediaPermissionError { denied(work); return }
                catch { result = nil }
                guard owns(work),row.id == otherCategories?.detail?.id else { return }
                otherCategories?.resolve(result,seed:row,source:access.source)
                details += 1
            } else if pages < 4,let request = otherCategories?.next,!attempted.contains(request) {
                attempted.append(request)
                pages += 1
                let value:Wire?
                do { value = try await access.call(mount,input:request.input,library:library) { owns(work) } }
                catch is BpxMediaPermissionError { denied(work); return }
                catch { value = nil }
                guard owns(work),otherCategories?.next == request else { return }
                if let value,otherCategories?.receive(value,for:request,source:access.source) == true {
                    await Task.yield()
                } else {
                    otherCategories?.fail(request)
                }
            } else { break }
        }
        guard owns(work) else { return }
        records()
        guard owns(work) else { return }
        if remaining == 0 { lookupMessage = "已找到全部可用记录。" }
        else if otherCategories?.hasFailures == true { lookupMessage = "部分分类或详情读取失败，已保留找到的记录，可继续查找。" }
        else if otherCategories?.hasWork == true { lookupMessage = "还有 \(remaining) 条记录没有找到，可继续查找。" }
        else { lookupMessage = "其他分类已查完。剩余记录可能在当前分类的后续页面、其他频道，或来源已调整。" }
    }
    private func openAcross(_ work:Locate,target:Channel.Match) async {
        guard let ref = otherCategories?.found[target.id],ref.match == target else { return }
        do {
            let raw = try await access.call(mount,input:ref.request.input,library:library) { owns(work) }
            guard owns(work) else { return }
            records()
            guard owns(work),match(target.id) == target else { return }
            guard let (seed,rows) = ref.locate(raw,source:access.source) else {
                otherCategories = nil
                lookupMessage = "分类内容已变化，请重新查找。"
                return
            }
            if !target.episode {
                guard let item = seed.favoriteEntry(access.source),item.identity == target.id,
                      shelf.favorite(item) || (remember && shelf.resume(item) != nil) else { return }
                route.open(seed,among:rows,access:access)
                return
            }
            let detail = try await access.detail(seed,library:library) { owns(work) }
            guard owns(work) else { return }
            records()
            guard owns(work),match(target.id) == target else { return }
            openEpisode(detail,for:target)
        } catch is BpxMediaPermissionError { denied(work) }
        catch {
            if owns(work) { lookupMessage = "无法重新打开该分类的内容，请稍后重试。" }
        }
    }
    private func openEpisode(_ raw:Wire,for target:Channel.Match) {
        let groups = BpxMediaRoutePolicy.groups(raw,source:access.source)
        let positions = Channel.locations(raw,groups:groups,provider:access.source.provider)
        guard let position = positions[target.id] else {
            if lookup.matches[target.id] == target { lookup = .init() }
            else { otherCategories = nil }
            syncSaved()
            lookupMessage = "分集列表已变化，请重新查找。"
            return
        }
        let queue = groups[position.group].episodes
        let item = queue[position.index]
        guard shelf.favorite(item) || (remember && shelf.resume(item) != nil) else { return }
        route.queue = .init(items:queue,start:position.index)
    }
    private func perform(_ work:Locate) async {
        defer { if locating?.id == work.id { locating = nil } }
        guard owns(work) else { return }
        if work.across {
            if let target = work.target { await openAcross(work,target:target) }
            else { await acrossCategories(work) }
            return
        }
        if let target = work.target {
            // A recovered episode is not a saved player item. Re-read its
            // original detail and rebuild exactly one season at tap time.
            guard lookup.matches[target.id] == target,let row = feed.rows.first(where:{ $0.id == target.row }) else { return }
            do {
                let raw = try await access.detail(row,library:library) { owns(work) }
                guard owns(work) else { return }
                records()
                guard owns(work),lookup.matches[target.id] == target else { return }
                openEpisode(raw,for:target)
            } catch is BpxMediaPermissionError { denied(work) }
            catch {
                if owns(work) { lookupMessage = "无法重新打开分集，请稍后重试。" }
            }
            return
        }
        // Each press advances the same category without submitting searches,
        // fetching media URLs or running any other provider. Keep good pages
        // when the user stops, a script throws, or a cursor stops advancing.
        var pages = 0,details = 0
        while owns(work),remaining > 0 {
            if pages < 4,let request = feed.next {
                do {
                    let raw = try await access.call(mount,input:request.input,library:library) { owns(work) }
                    guard owns(work),feed.next == request else { return }
                    guard feed.accept(raw,for:request) else {
                        lookupMessage = "频道页无法读取，已保留找到的条目。"
                        return
                    }
                    pages += 1
                    syncSaved()
                } catch is BpxMediaPermissionError { denied(work); return }
                catch {
                    if owns(work) { lookupMessage = "读取下一页失败，可从当前页继续查找。" }
                    return
                }
            } else if details < 12,let seed = uncheckedDetail {
                do {
                    let raw = try await access.detail(seed,library:library) { owns(work) }
                    guard owns(work),feed.rows.contains(seed) else { return }
                    lookup.include(raw,seed:seed,source:access.source)
                } catch is BpxMediaPermissionError { denied(work); return }
                catch {
                    guard owns(work) else { return }
                    lookup.failed(seed.id)
                }
                details += 1
            } else { break }
            await Task.yield()
        }
        guard owns(work) else { return }
        records()
        guard owns(work) else { return }
        if remaining == 0 {
            lookupMessage = remember ? "已找到本机收藏和最近的观看记录。" : "已找到本机收藏。"
        }
        else if feed.next != nil || uncheckedDetail != nil { lookupMessage = "已读至第 \(feed.page) 页，可继续查找。" }
        else if !lookup.failures.isEmpty { lookupMessage = "有 \(lookup.failures.count) 个详情读取失败，可重试。" }
        else { lookupMessage = "当前分类已查完。其余记录可能位于其他频道、分类，或来源已调整。" }
    }
    @ViewBuilder private func shortcuts(_ keys:[String],resume:Bool) -> some View {
        let rows = keys.compactMap { match($0) }.filter { !resume || $0.canResume }
        if !rows.isEmpty {
            Text(resume ? "继续观看" : "常看收藏").font(.headline)
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(spacing:10) {
                    ForEach(rows) { match in
                        Button { locate(match) } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Text(verbatim:match.title).lineLimit(2)
                                if let scan = otherCategories,let ref = scan.found[match.id],ref.match == match {
                                    Text(verbatim:scan.category(ref.request)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                if resume,let record = shelf.history.first(where:{ $0.key == match.id }),
                                   let seconds = Int(exactly:record.seconds.rounded(.down)) {
                                    Label(Format.clock(seconds),systemImage:"play.circle").font(.caption.monospacedDigit())
                                } else { Label("已收藏",systemImage:"star.fill").font(.caption) }
                            }.padding(12).frame(width:174,alignment:.leading)
                                .background(.background,in:.rect(cornerRadius:14))
                        }.buttonStyle(.plain).disabled(active != nil || failed != nil || locating != nil)
                    }
                }
            }.accessibilityIdentifier(resume ? "bpx-channel-continue" : "bpx-channel-favorites")
        }
    }
    @ViewBuilder private var savedItems:some View {
        if results == nil,let saved = lookup.saved,!saved.keys.isEmpty {
            VStack(alignment:.leading,spacing:10) {
                shortcuts(saved.favorites,resume:false)
                if remember { shortcuts(saved.recent,resume:true) }
                if let locating {
                    HStack {
                        if locating.target != nil { ProgressView("正在重新获取内容") }
                        else if locating.across { ProgressView("正在查找其他分类 · 已读 \(otherCategories?.pages ?? 0) 页") }
                        else { ProgressView("正在查找 · 第 \(feed.page) 页") }
                        Spacer()
                        Button("停止") { self.locating = nil }
                    }
                } else if remaining > 0,active == nil,failed == nil {
                    if feed.next != nil || uncheckedDetail != nil || !lookup.failures.isEmpty {
                        Button(remember ? "跨页查找收藏和进度" : "跨页查找收藏",systemImage:"magnifyingglass") { locate() }
                            .accessibilityIdentifier("bpx-channel-locate")
                    }
                    if feed.categories.contains(where:{ $0.id != feed.filter }),otherCategories?.hasWork != false {
                        Button(otherCategories == nil ? "在其他分类查找" : "继续查找其他分类",
                               systemImage:"rectangle.stack.badge.magnifyingglass") { locate(across:true) }
                            .accessibilityIdentifier("bpx-channel-locate-categories")
                    }
                    Text("仅查找当前来源和频道。每次最多读取 4 页和 12 个详情，不会自动播放。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let lookupMessage { Text(lookupMessage).font(.footnote).foregroundStyle(.secondary) }
                if access.source.mounts.contains(where:{ $0.slot == "channel.feed" && $0 != mount }) {
                    NavigationLink {
                        BpxChannelRecovery(access:access)
                    } label: {
                        Label(remember ? "跨频道查找收藏和进度" : "跨频道查找收藏",systemImage:"rectangle.stack")
                    }
                    .disabled(active != nil || locating != nil)
                    .accessibilityIdentifier("bpx-channel-search-saved")
                }
            }.privacySensitive()
        }
    }
    private var search:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                TextField("在此来源中搜索",text:$keyword)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($typing).submitLabel(.search).onSubmit(submit)
                Button("搜索",action:submit).disabled(keyword.trimmed.isEmpty)
                if results != nil { Button(mount.slot == "channel.feed" ? "返回频道" : "取消",action:leaveSearch) }
            }
            let status = BpxMediaQueryStatus(access,slot:"search.source")
            Text(verbatim:status.searchHint).font(.footnote).foregroundStyle(.secondary)
        }
    }
    private func searchReview(_ request:SearchApproval) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Text("允许此来源查询搜索词？").font(.headline)
            Text(verbatim:access.source.title + " · 第 \(request.job.request.page) 页").lineLimit(2)
            if !request.job.request.query.contains("://") {
                Text(verbatim:"搜索词 · " + request.job.request.query).font(.callout).lineLimit(2)
            }
            Text("脚本可以将本次搜索词和来源设置发送给下列主机。查询不附带 B 站登录信息。")
                .font(.footnote).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:5) {
                    ForEach(request.hosts,id:\.self) { host in
                        Text(verbatim:host).font(.callout.monospaced()).fixedSize(horizontal:false,vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(maxHeight:112)
            HStack {
                Button("取消",role:.cancel) { if confirming?.id == request.id { confirming = nil } }
                Spacer()
                Button("确认查询本页") { approve(request) }.buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("bpx-search-approve")
            }
        }.padding().background(.regularMaterial).privacySensitive()
    }
    @ViewBuilder private var filters:some View {
        if results == nil,!feed.categories.isEmpty {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack {
                    ForEach(feed.categories) { choice in
                        let selected = choice.id == (active?.request.filter ?? feed.filter)
                        Button {
                            guard allowed,phase == .active,!selected else { return }
                            begin(feed.refreshing(filter:choice.id))
                        } label: { Text(verbatim:choice.title).lineLimit(1) }
                            .buttonStyle(.bordered).tint(selected ? Color.accentColor : .secondary)
                            .accessibilityValue(selected ? "已选择" : "")
                    }
                }
            }.accessibilityIdentifier("bpx-channel-categories")
        }
        HStack {
            if let results {
                Text(verbatim:"「" + results.query + "」" + (results.total.map { " · 共 \($0) 项" } ?? ""))
                    .lineLimit(2)
            } else { Text("已载入 \(page.rows.count) 项") }
            Spacer()
            Menu {
                Toggle("只看本机收藏",isOn:$favoritesOnly)
                if remember { Toggle("只看有进度的条目",isOn:$resumeOnly) }
            } label: {
                Label(favoritesOnly || (remember && resumeOnly) ? "已筛选" : "筛选",systemImage:"line.3.horizontal.decrease.circle")
            }
        }.font(.subheadline).foregroundStyle(.secondary)
        if access.source.officialIPTV,let results,!results.query.isEmpty,
           (results.total ?? 0) > results.rows.count {
            Text("仅展示前 50 个匹配项，可缩小搜索范围。").font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var cards:some View {
        let selection = page.rows.filter { item in
            guard favoritesOnly || (remember && resumeOnly) else { return true }
            guard let entry = item.favoriteEntry(access.source) else { return false }
            if !item.detailID.isEmpty {
                let keys = results == nil ? lookup.matches.values.filter { $0.row == item.id && $0.episode } : []
                let favorite = shelf.favorite(entry) || keys.contains { lookup.saved?.favorites.contains($0.id) == true }
                let resumable = keys.contains { $0.canResume && lookup.saved?.recent.contains($0.id) == true }
                return (!favoritesOnly || favorite) && (!remember || !resumeOnly || resumable)
            }
            return (!favoritesOnly || shelf.favorite(entry)) && (!remember || !resumeOnly || shelf.resume(entry) != nil)
        }
        if !selection.isEmpty {
            LazyVGrid(columns:columns,spacing:12) {
                ForEach(selection) { row in
                    let entry = row.favoriteEntry(access.source)
                    ChannelCard(access:access,item:row,layout:style,favorite:entry.map { shelf.favorite($0) } ?? false,
                        resume:remember && row.detailID.isEmpty ? entry.flatMap { shelf.resume($0) } : nil,open:{ choose(row) })
                        .contextMenu {
                            if let entry {
                                let saved = shelf.favorite(entry)
                                Button(saved ? "取消本机收藏" : "本机收藏",systemImage:saved ? "star.fill" : "star") {
                                    favorite(row)
                                }
                            }
                        }
                }
            }
        } else if failed == nil,active == nil {
            if !page.rows.isEmpty {
                Text("已载入的条目中没有符合筛选条件的内容。").foregroundStyle(.secondary)
            } else if mount.slot == "search.source",results == nil {
                Text("提交搜索后，此来源会收到关键词。").foregroundStyle(.secondary)
            } else if access.source.usesHTTP {
                Text(page.query.isEmpty ? "此频道暂无内容。" : "没有匹配的搜索结果。").foregroundStyle(.secondary)
            } else { Text(verbatim:page.hint).foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder private var footer:some View {
        if active != nil {
            HStack {
                ProgressView("正在获取内容")
                Spacer()
                Button("停止",action:pauseReading)
            }
        } else if let failed {
            Text(failureMessage ?? (failed.request.query.isEmpty ? "频道加载失败，请重试。" : "搜索失败，请重试。"))
                .font(.callout).foregroundStyle(.secondary)
            Button("重试") { begin(failed.base) }.buttonStyle(.bordered)
        } else if locating == nil,page.page > 0,page.next != nil {
            Button("加载更多") { begin(page) }.frame(maxWidth:.infinity)
                .buttonStyle(.bordered).accessibilityIdentifier("bpx-channel-more")
        }
    }
    var body:some View {
        let current = allowed
        let job = active
        let work = locating
        return Group {
            if current {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:14) {
                        if mount.slot == "channel.feed" && results == nil {
                            Text(verbatim:BpxMediaQueryStatus(access,slot:mount.slot).notice)
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if searchMount != nil { search }
                        filters
                        if !access.archives.isEmpty,!page.rows.isEmpty,active == nil,locating == nil,failed == nil {
                            BpxMediaRecovery(access:access,candidates:{
                                BpxMediaUpgradePolicy.channel(page.rows,source:access.source)
                            },reload:records)
                        }
                        savedItems
                        cards
                        footer
                    }.padding()
                }.scrollDismissesKeyboard(.interactively)
                    .disabled(confirming != nil || phase != .active)
                    .safeAreaInset(edge:.bottom,spacing:0) {
                        if let confirming { searchReview(confirming) }
                    }
            } else { ContentUnavailableView("来源已停用或授权已变化",systemImage:"lock") }
        }
        .background(Color(uiColor:.systemGroupedBackground))
        .navigationTitle(mount.title.trimmed.or(access.source.title)).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if current,confirming == nil {
                ToolbarItemGroup(placement:.topBarTrailing) {
                    Button("刷新",systemImage:"arrow.clockwise") { begin(page.refreshing()) }
                        .disabled(active != nil || (mount.slot == "search.source" && results == nil))
                    Menu("显示方式",systemImage:style.icon) {
                        Button("跟随来源") { pinned = nil }
                        ForEach(Channel.Layout.allCases,id:\.rawValue) { layout in
                            Button(layout.title,systemImage:layout.icon) { pinned = layout }
                        }
                    }
                }
            }
        }
        .modifier(ChannelDestinations(access:access,route:$route,allowed:current,returned:records))
        .onAppear { showing = true; resumeReading() }
        .onChange(of:current,initial:true) {
            guard allowed else { reset(); return }
            resumeReading()
        }
        .onChange(of:phase) {
            if phase == .active { resumeReading() }
            else { pauseReading() }
        }
        .onChange(of:remember) {
            locating = nil
            if !remember { resumeOnly = false }
            records()
        }
        .onDisappear { showing = false; pauseReading() }
        .task(id:work?.id) { if let work { await perform(work) } }
        .task(id:job?.id) { if let job { await load(job) } }
    }
}

// Opening the picker only reads the local shelf and declared mounts.
// Each page and each detail is requested separately by the user.
private struct BpxChannelRecovery:View {
    private typealias Scan = Channel.Recovery
    private struct Job:Identifiable {
        let id = UUID()
        let scan:Scan
        let detail:Channel.Item?
    }
    let access:BpxMediaAccess
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @State private var shelf = ExternalMediaPolicy.Shelf()
    @State private var scan:Scan?
    @State private var job:Job?
    @State private var paused:Job?
    @State private var confirmed:UUID?
    @State private var route = ChannelNavigation()
    @State private var message:String?

    private var allowed:Bool {
        _ = revision
        return !hidden && access.current(library)
    }
    private var saved:Channel.Saved {
        .init(shelf:shelf,provider:access.source.provider,remember:remember)
    }
    private var channels:[BpxMediaSource.Mount] {
        access.source.mounts.filter { $0.slot == "channel.feed" }
    }
    private func label(_ channel:BpxMediaSource.Mount) -> String {
        let list = channels
        guard let index = list.firstIndex(of:channel) else { return channel.title }
        return "\(index+1) · " + channel.title
    }
    private func reload() {
        guard allowed else {
            shelf = .init()
            route = .init()
            scan = nil
            confirmed = nil
            job = nil
            paused = nil
            message = nil
            return
        }
        shelf = ExternalMediaLibrary.read(library.historyScope)
        if let scan,scan.saved != saved {
            self.scan = nil
            confirmed = nil
            message = "本机记录已有变动，请重新选择频道。"
        }
        if let job,job.scan.saved != saved { self.job = nil }
        if let paused,paused.scan.saved != saved { self.paused = nil }
    }
    private func pause() {
        if let job {
            paused = job
            self.job = nil
            message = "读取已暂停，已保留上一页结果。"
        }
        confirmed = nil
    }
    private func start(_ value:Scan?,detail:Channel.Item? = nil) {
        guard allowed,phase == .active,job == nil,let value,channels.contains(value.mount) else { return }
        reload()
        guard value.saved == saved else { return }
        if let detail {
            guard scan?.mount == value.mount,scan?.details.contains(detail) == true else { return }
        } else if value.feed.next == nil { return }
        confirmed = nil
        paused = nil
        message = nil
        job = Job(scan:value,detail:detail)
    }
    private func current(_ pending:Job) -> Bool {
        !Task.isCancelled && phase == .active && allowed && job?.id == pending.id &&
            saved == pending.scan.saved && channels.contains(pending.scan.mount)
    }
    private func fetch(_ pending:Job) async {
        defer { if job?.id == pending.id { job = nil } }
        guard current(pending) else { return }
        do {
            var next = pending.scan
            let accepted:Bool
            if let seed = pending.detail {
                guard next.details.contains(seed) else { return }
                let raw = try await access.detail(seed,library:library) { current(pending) }
                guard current(pending) else { return }
                reload()
                guard current(pending) else { return }
                accepted = next.receive(raw,detail:seed,source:access.source)
            } else {
                guard let request = next.feed.next else { return }
                let raw = try await access.call(next.mount,input:request.input,library:library) { current(pending) }
                guard current(pending) else { return }
                reload()
                guard current(pending) else { return }
                accepted = next.receive(raw,for:request,source:access.source)
            }
            guard accepted else { message = "内容已变化，请重新读取。"; return }
            scan = next
        } catch is BpxMediaPermissionError {
            if current(pending) { message = BpxMediaQueryStatus.denied }
        } catch {
            if current(pending) { message = "本次读取失败，已保留上次的结果。可以点击原入口重试。" }
        }
    }
    private func open(_ id:UUID) {
        guard allowed,phase == .active,job == nil,confirmed == id else { return }
        reload()
        guard let scan,channels.contains(scan.mount),let result = scan.result(id,saved:saved),
              shelf.favorite(result.entry) || (remember && shelf.resume(result.entry) != nil) else { return }
        confirmed = nil
        if let seed = result.folder {
            guard scan.details.contains(seed),shelf.favorite(result.entry) else { return }
            route.open(seed,among:[seed],access:access)
        } else {
            guard result.queue.indices.contains(result.index),
                  result.queue[result.index].identity == result.entry.identity else { return }
            route.queue = .init(items:result.queue,start:result.index)
        }
    }
    private func choices(_ rows:[Scan.Result]) -> some View {
        ForEach(rows) { row in
            VStack(alignment:.leading,spacing:6) {
                Button {
                    confirmed = confirmed == row.id ? nil : row.id
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:row.entry.title).font(.headline)
                        if !row.entry.subtitle.isEmpty { Text(verbatim:row.entry.subtitle) }
                        Text(verbatim:row.group + (shelf.favorite(row.entry) ? " · 已收藏" : ""))
                        if remember,row.folder == nil,let value = shelf.resume(row.entry),
                           let seconds = Int(exactly:value.rounded(.down)) {
                            Text("上次看到 " + Format.clock(seconds))
                        }
                    }.font(.subheadline).frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.borderless)
                if confirmed == row.id,let scan {
                    Text(verbatim:"来源频道 · " + label(scan.mount) + " · 第 \(scan.feed.page) 页")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(row.folder == nil ? "确认打开播放器" : "确认读取详情") { open(row.id) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }
    @ViewBuilder private func page(_ value:Scan) -> some View {
        Section {
            Button("重新读取本分类首页") { start(value.refreshing()) }
            ForEach(value.feed.categories) { choice in
                Button {
                    start(value.refreshing(filter:choice.id))
                } label: {
                    HStack {
                        Text(verbatim:choice.title)
                        if choice.id == value.feed.filter { Image(systemName:"checkmark") }
                    }
                }
            }
            if value.ambiguous {
                Text("已跳过重复或缺少稳定标识的记录，请到原频道手动选择。").foregroundStyle(.secondary)
            }
        } header: { Text(verbatim:label(value.mount) + " · 第 \(value.feed.page) 页") }
        Section("本页匹配") {
            if value.cards.isEmpty { Text("本页没有匹配的单片或详情收藏。").foregroundStyle(.secondary) }
            choices(value.cards)
        }
        if let seed = value.selected {
            Section {
                if value.episodes.isEmpty { Text("未找到可恢复的分集。").foregroundStyle(.secondary) }
                choices(value.episodes)
            } header: { Text(verbatim:"已读取分集 · " + seed.title) }
        }
        if !value.details.isEmpty {
            Section("选择一条详情查找分集") {
                ForEach(value.details) { item in
                    Button {
                        start(value,detail:item)
                    } label: {
                        VStack(alignment:.leading) {
                            Text(verbatim:item.title)
                            if !item.subtitle.isEmpty { Text(verbatim:item.subtitle).font(.footnote) }
                        }
                    }
                }
            }
        }
        if value.feed.next != nil {
            Button("读取下一页") { start(value) }.accessibilityIdentifier("bpx-channel-recovery-next")
        }
    }
    var body:some View {
        let available = allowed
        let pending = job
        return Group {
            if !available { ContentUnavailableView("来源已停用或授权已变化",systemImage:"lock") }
            else if saved.keys.isEmpty { ContentUnavailableView("没有可查找的本机记录",systemImage:"star") }
            else {
                List {
                    if let pending {
                        HStack {
                            ProgressView(pending.detail == nil ? "正在读取一页内容" : "正在读取详情")
                            Spacer()
                            Button("停止",action:pause)
                        }
                    }
                    if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
                    if let paused,job == nil {
                        Button("继续上次读取") { start(paused.scan,detail:paused.detail) }
                            .disabled(phase != .active)
                    }
                    Group {
                        Section {
                            ForEach(channels) { channel in
                                Button {
                                    start(Scan(mount:channel,source:access.source,saved:saved))
                                } label: { Text(verbatim:"读取首页 · " + label(channel)) }
                            }
                        } header: { Text(verbatim:access.source.title) }
                        footer: {
                            if access.source.usesHTTP {
                                Text(verbatim:"频道列表 · " + BpxMediaQueryStatus(access,slot:"channel.feed").notice)
                                if access.source.mounts.contains(where:{ $0.slot == "media.detail" }) {
                                    Text(verbatim:"剧集详情 · " + BpxMediaQueryStatus(access,slot:"media.detail").notice)
                                }
                            }
                            Text("每次仅读取所选页面或详情。只在本机按媒体标识匹配，切换页面会替换上次结果。请确认频道和分集后再打开。")
                        }
                        if let scan { page(scan) }
                    }.disabled(pending != nil || phase != .active)
                }.privacySensitive()
            }
        }
        .navigationTitle("跨频道查找").navigationBarTitleDisplayMode(.inline)
        .modifier(ChannelDestinations(access:access,route:$route,allowed:available,returned:reload))
        .onAppear(perform:reload)
        .onChange(of:available) { reload() }
        .onChange(of:remember) { job = nil; paused = nil; confirmed = nil; reload() }
        .onChange(of:phase) {
            if phase == .active { reload() }
            else { pause() }
        }
        .onDisappear(perform:pause)
        .task(id:pending?.id) { if let pending { await fetch(pending) } }
    }
}

private struct BpxChannelDetail:View {
    let access:BpxMediaAccess
    let seed:Channel.Item
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @State private var route = ChannelNavigation()
    @State private var shelf = ExternalMediaPolicy.Shelf()
    @State private var selected = 0
    @State private var active:UUID?
    @State private var model:Detail?
    @State private var failed:String?
    @State private var showing = false
    private struct Detail {
        let id = UUID()
        let raw:Wire
        let groups:[ExternalMediaPolicy.Group]
        let related:[Channel.Item]
        let epg:[Channel.Program]
    }
    private var allowed:Bool {
        _ = revision
        return !hidden && !library.privacy.locked && access.current(library)
    }
    private func records() {
        guard allowed else { shelf = .init(); return }
        shelf = ExternalMediaLibrary.read(library.historyScope)
    }
    private func reload() {
        guard showing,allowed,phase == .active,active == nil else { return }
        failed = nil
        active = UUID()
    }
    private func pause() {
        guard active != nil else { return }
        active = nil
        failed = "详情读取已暂停，可重新获取。"
    }
    private func resumeReading() {
        guard showing,allowed,phase == .active else { return }
        records()
        if model == nil,active == nil,failed == nil { reload() }
    }
    private func read(_ token:UUID) async {
        guard allowed,phase == .active,active == token,!Task.isCancelled else { return }
        do {
            let raw = try await access.detail(seed,library:library) {
                active == token && phase == .active && allowed
            }
            guard allowed,phase == .active,active == token,!Task.isCancelled else { return }
            let groups = BpxMediaRoutePolicy.groups(raw,source:access.source).filter { !$0.episodes.isEmpty }
            let related = raw["related"].list.compactMap(Channel.Item.init).filter { $0.detailID != seed.detailID }
            model = Detail(raw:raw,groups:groups,related:related,epg:Channel.Program.list(raw))
            let positions = Channel.locations(raw,groups:groups,provider:access.source.provider)
            selected = remember ? shelf.history.lazy.compactMap { positions[$0.key]?.group }.first ?? 0 : 0
            active = nil
        } catch is BpxMediaPermissionError {
            guard allowed,phase == .active,active == token,!Task.isCancelled else { return }
            failed = BpxMediaQueryStatus.denied
            active = nil
        } catch {
            guard allowed,phase == .active,active == token,!Task.isCancelled else { return }
            failed = "媒体详情加载失败。"
            active = nil
        }
    }
    private func toggle(_ entry:ExternalMediaEntry,for detail:Detail) {
        guard allowed,phase == .active,model?.id == detail.id else { return }
        do { shelf = try ExternalMediaLibrary.update(library.historyScope) { $0.toggle(entry) } }
        catch { route.issue = "无法保存本机收藏" }
    }
    private func play(_ index:Int,in detail:Detail,group:Int) {
        guard allowed,phase == .active,model?.id == detail.id,selected == group,
              detail.groups.indices.contains(group),detail.groups[group].episodes.indices.contains(index) else { return }
        route.queue = .init(items:detail.groups[group].episodes,start:index)
    }
    private func heading(_ detail:Detail) -> some View {
        let info = detail.raw
        let tags = info["tags"].list.map { $0.text.trimmed }.filter { !$0.isEmpty }
        let meta = [info["authorName"].text,info["statusText"].text] + tags
        return Section {
            VStack(alignment:.leading,spacing:8) {
                HStack(alignment:.top,spacing:10) {
                    BpxMediaCover(access:access,card:detail.id,raw:info,layout:.grid,detail:true)
                    Text(verbatim:info["title"].text.trimmed.or(seed.title)).font(.title2.bold())
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
                if let entry = seed.favoriteEntry(access.source) {
                    let saved = shelf.favorite(entry)
                    Button(saved ? "取消本机收藏" : "收藏此详情",systemImage:saved ? "star.fill" : "star") {
                        toggle(entry,for:detail)
                    }.buttonStyle(.bordered).accessibilityIdentifier("bpx-detail-favorite")
                }
                if !access.archives.isEmpty,active == nil {
                    BpxMediaRecovery(access:access,candidates:{
                        guard model?.id == detail.id else { return [] }
                        let folder = BpxMediaUpgradePolicy.channel([seed],source:access.source)
                        let entries = BpxMediaUpgradePolicy.episodes(detail.raw,groups:detail.groups,source:access.source)
                        return folder + entries
                    },reload:records)
                }
                if !info["subtitle"].text.isEmpty { Text(verbatim:info["subtitle"].text).font(.subheadline) }
                Text(verbatim:meta.filter { !$0.isEmpty }.joined(separator:" · "))
                    .foregroundStyle(.secondary).font(.caption)
                if !info["description"].text.isEmpty {
                    Text(verbatim:info["description"].text).font(.callout).textSelection(.enabled)
                }
            }.padding(.vertical,4)
        }
    }
    @ViewBuilder private func schedule(_ programs:[Channel.Program]) -> some View {
        if !programs.isEmpty {
            Section("节目单") {
                ForEach(programs) { item in
                    VStack(alignment:.leading,spacing:4) {
                        if item.current {
                            Label("正在播出",systemImage:"waveform").foregroundStyle(.red).font(.caption.bold())
                        }
                        Text(verbatim:item.title).fontWeight(item.current ? .semibold : .regular)
                        if !item.time.isEmpty {
                            Text(verbatim:item.time).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.accessibilityElement(children:.combine)
                }
            }
        }
    }
    private func episode(_ item:ExternalMediaEntry,index:Int,group:Int,detail:Detail) -> some View {
        let saved = shelf.favorite(item)
        return HStack(spacing:12) {
            Button {
                play(index,in:detail,group:group)
            } label: {
                HStack {
                    Image(systemName:item.live ? "dot.radiowaves.left.and.right" : "play.circle")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:item.title).font(.body.weight(.medium)).lineLimit(3)
                        if !item.subtitle.isEmpty {
                            Text(verbatim:item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if remember,let value = shelf.resume(item),let seconds = Int(exactly:value.rounded(.down)) {
                            Text("继续观看 · " + Format.clock(seconds)).font(.footnote).foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(saved ? "取消收藏" : "收藏",systemImage:saved ? "star.fill" : "star") {
                toggle(item,for:detail)
            }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }
    @ViewBuilder private func episodes(_ detail:Detail) -> some View {
        if detail.groups.indices.contains(selected) {
            let group = selected
            let items = detail.groups[group].episodes
            Section {
                if detail.groups.count > 1 {
                    Picker("分组",selection:$selected) {
                        ForEach(detail.groups.indices,id:\.self) { index in
                            Text(verbatim:detail.groups[index].title).tag(index)
                        }
                    }.accessibilityIdentifier("bpx-episode-group")
                }
                ForEach(items.indices,id:\.self) { index in
                    episode(items[index],index:index,group:group,detail:detail)
                }
            } header: { Text(verbatim:detail.groups[group].title + " · " + String(items.count)) }
        } else { Text("暂无可在站内播放的分集").foregroundStyle(.secondary) }
    }
    @ViewBuilder private func related(_ detail:Detail) -> some View {
        if !detail.related.isEmpty {
            Section("相关内容") {
                ForEach(detail.related) { row in
                    let direct = ChannelNavigation.direct(row,access:access)
                    ChannelCard(access:access,item:row,layout:.list,related:true,favorite:direct.map { shelf.favorite($0) } ?? false,
                        resume:remember ? direct.flatMap { shelf.resume($0) } : nil) {
                            guard allowed,phase == .active,model?.id == detail.id else { return }
                            route.open(row,among:detail.related,access:access)
                        }
                }
            }
        }
    }
    var body:some View {
        let current = allowed
        let token = active
        return List {
            if current {
                if access.source.usesHTTP {
                    Text(verbatim:BpxMediaQueryStatus(access,slot:"media.detail").notice)
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if token != nil {
                    HStack {
                        ProgressView("正在获取详情")
                        Spacer()
                        Button("停止",action:pause)
                    }
                }
                if let failed {
                    Text(failed).foregroundStyle(.secondary)
                    Button("重试",action:reload)
                }
                if let model {
                    heading(model)
                    schedule(model.epg)
                    episodes(model)
                    related(model)
                }
            } else { ContentUnavailableView("来源已停用或授权已变化",systemImage:"lock") }
        }
        .navigationTitle("媒体详情").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if current {
                ToolbarItem(placement:.topBarTrailing) {
                    Button("刷新",systemImage:"arrow.clockwise",action:reload).disabled(token != nil)
                }
            }
        }
        .modifier(ChannelDestinations(access:access,route:$route,allowed:current,returned:records))
        .onAppear { showing = true; resumeReading() }
        .onChange(of:current,initial:true) {
            if !allowed {
                active = nil
                failed = nil
                model = nil
                route = .init()
                shelf = .init()
            } else { resumeReading() }
        }
        .onChange(of:phase) { if phase == .active { resumeReading() } else { pause() } }
        .onDisappear { showing = false; pause() }
        .task(id:token) { if let token { await read(token) } }
    }
}
