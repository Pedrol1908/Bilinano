// GPL-3.0 · BpxExternalMediaStore and BpxChannelScreen.
// Reconcile records on device. Old metadata is never used as a BPX input.
import SwiftUI

struct BpxMediaRecovery:View {
    private typealias Policy = BpxMediaUpgradePolicy
    let access:BpxMediaAccess
    let candidates:() -> [BpxMediaUpgradePolicy.Candidate]
    let reload:() -> Void
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var hidden = false
    @AppStorage("remember") private var remember = true
    @State private var sheet:Review?
    @State private var problem:String?

    private struct Review:Identifiable {
        let id = UUID()
        let installation:UUID
        let revision:String
        let remember:Bool
        let archives:[Policy.Archive]
        let items:[Policy.Candidate]
        let shelf:Policy.Shelf
    }

    private var allowed:Bool {
        !hidden && phase == .active && access.current(library)
    }
    private func prepare() {
        guard allowed,sheet == nil else { return }
        do {
            let shelf = try ExternalMediaLibrary.current(access.scope)
            let choices = access.archives.filter {
                let count = $0.counts(in:shelf,remember:remember)
                return count.favorites + count.history > 0
            }
            guard !choices.isEmpty else {
                problem = "当前没有可迁移的旧记录。"
                return
            }
            sheet = Review(installation:access.installation,revision:revision,remember:remember,
                           archives:choices,items:candidates(),shelf:shelf)
        } catch { problem = "暂时无法读取旧记录，请稍后再试。" }
    }
    private func owns(_ review:Review) -> Bool {
        allowed && sheet?.id == review.id && review.revision == revision && revision == BpxMediaStore.revision &&
            review.installation == access.installation && review.remember == remember
    }
    private func move(_ review:Review,previous:Policy.Archive,rows:[Policy.Match]) throws {
        guard owns(review),access.archives.contains(previous),!rows.isEmpty else { throw CancellationError() }
        let latest = candidates()
        guard latest == review.items else { throw Failure("页面内容已变化，请重新选择旧记录。") }
        try ExternalMediaLibrary.update(access.scope) { shelf in
            let matches = Policy.matches(latest,previous:previous,current:access.source,shelf:shelf,remember:remember)
            guard rows.allSatisfy({ matches.contains($0) }) else {
                throw Failure("播放进度或收藏已变化，请关闭后重新选择。")
            }
            try shelf.move(rows,remember:remember)
        }
        sheet = nil
        reload()
    }
    var body:some View {
        Button("找回旧版记录",systemImage:"clock.arrow.circlepath") { prepare() }
            .buttonStyle(.bordered)
            .disabled(!allowed)
            .accessibilityIdentifier("bpx-media-recover")
            .sheet(item:$sheet) { review in
                NavigationStack {
                    PrivacyGate {
                        if owns(review) {
                            Browser(review:review,source:access.source) { previous,rows in
                                try move(review,previous:previous,rows:rows)
                            }
                        } else {
                            ContentUnavailableView("来源已变化，请重新选择",systemImage:"lock")
                        }
                    }
                }
            }
            .onChange(of:allowed) { if !allowed { sheet = nil } }
            .onChange(of:revision) { sheet = nil }
            .onChange(of:remember) { sheet = nil }
            .problem($problem)
    }

    private struct Browser:View {
        let review:Review
        let source:BpxMediaSource
        let move:(Policy.Archive,[Policy.Match]) throws -> Void
        @Environment(\.dismiss) private var dismiss
        var body:some View {
            List {
                Section {
                    ForEach(review.archives) { previous in
                        let counts = previous.counts(in:review.shelf,remember:review.remember)
                        NavigationLink {
                            Selection(previous:previous,review:review,source:source) { try move(previous,$0) }
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Text(verbatim:previous.version + " · " + String(previous.provider.dropFirst(4).prefix(12)))
                                    .font(.body.monospaced())
                                Text("收藏 \(counts.favorites) 条" + (review.remember ? " · 进度 \(counts.history) 条" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("选择原脚本版本") } footer: {
                    Text("仅按当前页面已载入的媒体标识在本机查找。需要找回分集进度时，请进入该剧集的详情页。未选中的记录保留在原版本。")
                }
            }
            .navigationTitle("找回旧版记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
            .privacySensitive()
        }
    }

    private struct Selection:View {
        let previous:Policy.Archive
        let review:Review
        let source:BpxMediaSource
        let move:([Policy.Match]) throws -> Void
        @State private var matches:[Policy.Match] = []
        @State private var picked = Set<Policy.Match.ID>()
        @State private var confirmation = false
        @State private var problem:String?
        @State private var saving = false
        @State private var loaded = false
        @Environment(\.scenePhase) private var phase

        private func select(_ row:Policy.Match) {
            guard !saving,!confirmation,phase == .active else { return }
            if !picked.insert(row.id).inserted { picked.remove(row.id) }
        }
        private func save() {
            guard !saving,phase == .active,!picked.isEmpty else { return }
            saving = true
            do { try move(matches.filter { picked.contains($0.id) }) }
            catch {
                saving = false
                problem = (error as? Failure)?.message ?? "无法迁移，请关闭后重新打开。"
            }
        }
        private func label(_ row:Policy.Match) -> String {
            guard row.id.kind == .history else { return "收藏" }
            guard let seconds = Int(exactly:row.old.seconds.rounded(.down)) else { return "播放进度" }
            return "播放进度 · " + Format.clock(seconds)
        }
        var body:some View {
            List {
                Section {
                    Text(verbatim:"原版本 " + previous.version + " → " + source.version)
                    Text("以下名称由当前脚本提供。相同标识可能对应不同内容，请只迁移能确认的条目。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    if !loaded { ProgressView() }
                    else if matches.isEmpty {
                        Text("本页没有可迁移项。可加载其他页面或打开剧集详情后再试。已存在、缺少标识或有歧义的记录会被跳过。")
                    }
                    ForEach(matches) { row in
                        Button { select(row) } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:4) {
                                    Text(verbatim:row.title).foregroundStyle(.primary)
                                    Text(verbatim:label(row)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName:picked.contains(row.id) ? "checkmark.circle.fill" : "circle")
                            }
                        }
                        .accessibilityValue(picked.contains(row.id) ? "已选" : "未选")
                    }
                }
            }
            .safeAreaInset(edge:.bottom) {
                if !matches.isEmpty {
                    Button("迁移选中记录（\(picked.count)）") { confirmation = true }
                        .buttonStyle(.borderedProminent).disabled(picked.isEmpty || saving || phase != .active)
                        .padding().frame(maxWidth:.infinity).background(.regularMaterial)
                }
            }
            .navigationTitle("选择记录").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                guard !loaded else { return }
                matches = Policy.matches(review.items,previous:previous,current:source,
                                         shelf:review.shelf,remember:review.remember)
                loaded = true
            }
            .confirmationDialog("将 \(picked.count) 条记录移到当前版本？",isPresented:$confirmation,titleVisibility:.visible) {
                Button("确认迁移") { save() }
                Button("取消",role:.cancel) {}
            } message: {
                Text("选中的收藏和进度移到当前版本，不覆盖已有记录。不会运行脚本、查询网络或开始播放。")
            }
            .privacySensitive()
            .problem($problem)
        }
    }
}
