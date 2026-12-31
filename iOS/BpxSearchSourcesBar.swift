// GPL-3.0 · SearchScreen / BpxSourceSheets.BpxSearchSourcesEntryBar.
// Listing a mount never executes its handler. Only the selected installation
// receives the submitted text. BpxMediaChannel confirms online searches,
// including subsequent pages and retries, before invoking the script.
import SwiftUI

enum BpxMediaQueryStatus:Equatable {
    case offline,demo,blocked,online([String])
    static let denied = "此入口没有所需的查询授权。请在「插件与规则」的「BPX 视频来源」中检查设置和主机授权，再重新打开来源。"
    init(_ access:BpxMediaAccess,slot:String) {
        let source = access.source
        guard source.usesHTTP else { self = .offline; return }
        guard let domains = try? source.allowedDomains(access.values) else { self = .blocked; return }
        if source.officialIPTV,domains.isEmpty { self = .demo; return }
        let hosts = (access.grants[slot] ?? []).intersection(domains).sorted()
        self = hosts.isEmpty ? .blocked : .online(hosts)
    }
    var notice:String {
        switch self {
        case .offline:return "脚本在本机离线运行。"
        case .demo:return "未设置订阅地址，使用本机演示条目。"
        case .blocked:return Self.denied
        case .online(let hosts):return "允许查询 " + hosts.joined(separator:"、")
        }
    }
    var searchHint:String {
        switch self {
        case .offline,.demo:return "仅在所选来源的本机内容中搜索"
        case .blocked:return Self.denied
        case .online:return "发送搜索词前先确认已授权的查询主机"
        }
    }
}

struct BpxSearchSourcesBar:View {
    let submission:BpxMediaSource.SearchSubmission
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var hidden = false

    private struct Pick:Identifiable {
        let id = UUID()
        let access:BpxMediaAccess
        let mount:BpxMediaSource.Mount
        let revision:String
        let submission:UUID
    }
    @State private var entries:[BpxMediaAccess] = []
    @State private var loaded:String?
    @State private var choice:Pick?
    private var available:Bool {
        library.ready && !library.privacy.locked && !library.showLogin &&
        submission.permits(submission.query,current:library.historyScope,loggedIn:library.account?.id,hidden:hidden)
    }
    private func reload() {
        choice = nil
        entries = []
        loaded = nil
        guard available,let installed = try? BpxMediaStore.installed(submission.scope) else { return }
        entries = installed.filter { $0.scope == submission.scope && $0.enabled && !$0.source.searches.isEmpty }
        loaded = revision
    }
    private func current(_ pick:Pick) -> Bool {
        available && pick.submission == submission.id && loaded == revision && pick.revision == revision &&
        (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") == revision &&
        pick.access.current(library) && pick.access.source.searches.contains(pick.mount)
    }
    private func chip(_ access:BpxMediaAccess,_ mount:BpxMediaSource.Mount) -> some View {
        let label = mount.title.trimmed.or(access.source.title)
        let status = BpxMediaQueryStatus(access,slot:mount.slot)
        return Button {
            let pick = Pick(access:access,mount:mount,revision:revision,submission:submission.id)
            guard phase == .active,choice == nil,current(pick) else { return }
            choice = pick
        } label: {
            Label {
                Text(verbatim:"扩展搜 · " + label).lineLimit(1)
            } icon: {
                switch status {
                case .online:Image(systemName:"network")
                case .blocked:Image(systemName:"lock")
                case .offline,.demo:Image(systemName:"magnifyingglass")
                }
            }
            .font(.footnote.weight(.medium)).padding(.horizontal,12).padding(.vertical,8)
            .background(Color.accentColor.opacity(0.11),in:Capsule())
        }
        .accessibilityLabel(Text(verbatim:access.source.title + "，" + label))
        .accessibilityHint(Text(verbatim:status.searchHint))
        .accessibilityIdentifier("bpx-search-" + access.source.id + "-" + mount.id)
    }
    var body:some View {
        Group {
            if available,loaded == revision,!entries.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing:8) {
                        ForEach(entries) { access in
                            ForEach(access.source.searches) { mount in chip(access,mount) }
                        }
                    }.padding(.horizontal,14)
                }
                .scrollIndicators(.hidden).fixedSize(horizontal:false,vertical:true).padding(.top,8)
                .disabled(phase != .active)
            } else {
                Color.clear.frame(width:0,height:0).accessibilityHidden(true)
            }
        }
        .onChange(of:available,initial:true) { reload() }
        .onChange(of:submission.id) { reload() }
        .onChange(of:revision) { reload() }
        .sheet(item:$choice) { selected in
            NavigationStack {
                PrivacyGate {
                    Group {
                        if choice?.id == selected.id,current(selected) {
                            BpxMediaChannel(access:selected.access,mount:selected.mount,initialQuery:submission.query)
                                .id(selected.id)
                        } else {
                            ContentUnavailableView("视频来源已变化",systemImage:"lock")
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement:.cancellationAction) {
                            Button("关闭") { choice = nil }
                        }
                    }
                }
            }
        }
    }
}
