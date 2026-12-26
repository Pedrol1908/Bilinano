// GPL-3.0 · VideoDetailFavoriteFolderOverlayAdapter and VideoPlaybackViewModel.
import SwiftUI

struct VideoFolderSheet:View {
    let target:ActionTarget
    let engine:Transport
    var permitsAction:()->Bool = { true }
    let saved:(Bool)->Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var value:VideoFolders?
    @State private var error:String?
    @State private var loading = true
    @State private var saving = false
    @State private var creating = false
    @State private var confirm = false
    @State private var refresh = 0
    private var current:Bool { permitsAction() && target.matches(engine.source,owner:library.account?.id,session:library.historyScope.session) }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Text(target.video.title).lineLimit(2)
                    if current {
                        Button { creating = true } label: { Label("新建收藏夹",systemImage:"folder.badge.plus") }
                            .disabled(value?.changed == true || loading || saving)
                    }
                } footer: {
                    if !current { Text("视频或账号已更换，请关闭后重试。") }
                    else if let value,value.changed {
                        Text("将添加到 \(value.additions.count) 个收藏夹，从 \(value.removals.count) 个收藏夹移除。")
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                    Button("重新加载收藏状态") { refresh += 1 }.disabled(loading || saving)
                }
                if loading || saving { ProgressView().frame(maxWidth:.infinity) }
                if let value,current {
                    if value.entries.isEmpty { Empty("暂无收藏夹","star") }
                    ForEach(value.entries) { folder in
                        Button {
                            if value.selected.contains(folder.id) { self.value?.selected.remove(folder.id) }
                            else { self.value?.selected.insert(folder.id) }
                        } label: {
                            HStack {
                                Image(systemName:value.selected.contains(folder.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(value.selected.contains(folder.id) ? Color.accentColor : Color.secondary)
                                Text(folder.name).foregroundStyle(.primary)
                                if folder.hidden { Image(systemName:"lock.fill").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                Text(String(folder.count)).font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(saving || loading)
                            .accessibilityValue(value.selected.contains(folder.id) ? "已选中" : "未选中")
                    }
                }
            }
            .navigationTitle("选择收藏夹").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { close() }.disabled(saving) }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { confirm = true }.disabled(!current || loading || saving || value?.changed != true)
                }
            }
            .sheet(isPresented:$creating) {
                FolderEditor(folder:CollectionFolder(id:0,name:"",count:0,hidden:true)) { refresh += 1 }
            }
            .confirmationDialog("确认更改「\(target.video.title)」的收藏夹？",isPresented:$confirm,titleVisibility:.visible) {
                if let value {
                    Button("添加 \(value.additions.count) 个，移除 \(value.removals.count) 个") {
                        Task { await save(value) }
                    }
                }
            }
            .task(id:refresh) {
                loading = true; value = nil; error = nil
                defer { loading = false }
                guard current else { return }
                do {
                    let state = try await Service.shared.videoFolders(target)
                    guard current,!Task.isCancelled else { return }
                    value = state
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
        }.interactiveDismissDisabled(saving)
    }
    private func save(_ desired:VideoFolders) async {
        guard current,!saving,desired.changed else { return }
        saving = true; error = nil
        defer { saving = false }
        do {
            let before = try await Service.shared.videoFolders(target)
            guard current else { return }
            let fields = try desired.changes(comparedWith:before)
            _ = try await Service.shared.owned(.dealFavorite,fields,user:target.owner)
            if current { saved(!desired.selected.isEmpty) }
            close()
        } catch { self.error = error.localizedDescription }
    }
}
