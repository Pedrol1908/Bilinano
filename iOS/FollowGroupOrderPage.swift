// GPL-3.0 · FollowGroupOrderViewModel: drag to reorder the follow groups.
import SwiftUI

struct FollowGroupOrderPage: View {
    @Environment(Library.self) private var library
    @State private var items:[FollowGroup] = []
    @State private var original:[Int] = []
    @State private var loading = true
    @State private var saving = false
    @State private var issue:String?
    private var changed:Bool { items.map(\.tagid) != original }

    var body: some View {
        List {
            if library.account == nil {
                Text("请先登录").foregroundStyle(.secondary)
            } else if loading {
                ProgressView()
            } else if items.isEmpty {
                Text("没有可排序的关注分组").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(items, id:\.tagid) { group in
                        HStack {
                            Text(group.name.isEmpty ? "分组 " + String(group.tagid) : group.name)
                            Spacer()
                            Text(String(group.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.onMove { from,to in items.move(fromOffsets:from,toOffset:to) }
                } footer: {
                    Text("拖动右侧把手调整顺序，默认分组不参与排序。保存前会重新读取一次分组，若已被新增或删除会要求重新读取。")
                }
            }
            if let issue { Section { Text(issue).font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle("关注分组排序")
        .toolbar {
            ToolbarItem(placement:.primaryAction) { EditButton() }
            ToolbarItem(placement:.confirmationAction) {
                Button(saving ? "保存中" : "保存") { Task { await save() } }
                    .disabled(!changed || saving || loading)
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard library.account != nil else {
            loading = false
            return
        }
        loading = true
        defer { loading = false }
        do {
            let groups = try await Service.shared.followGroups()
            items = groups
            original = groups.map(\.tagid)
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            let ordered = items.map(\.tagid)
            try FollowGroupOrder.validate(original: original, ordered: ordered)
            let current = try await Service.shared.followGroups().map(\.tagid)
            try FollowGroupOrder.validate(current: current, original: original)
            try await Service.shared.updateFollowGroupOrder(ordered, csrf: await Service.shared.csrf)
            original = ordered
            issue = "分组顺序已保存"
        } catch { issue = error.localizedDescription }
    }
}
