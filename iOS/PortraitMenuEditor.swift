// GPL-3.0 · BiliPai 710 PlayerMenuEditorPanel (PORTRAIT).
import SwiftUI

struct PortraitMenuEditor:View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PortraitMenu.key) private var stored = ""
    let available:Set<PortraitMenu.Item>
    @State private var draft:PortraitMenu
    @State private var original:PortraitMenu
    @State private var discarding = false
    @State private var changedElsewhere = false
    init(available:Set<PortraitMenu.Item>) {
        self.available = available
        let value = UserDefaults.standard.string(forKey:PortraitMenu.key) ?? ""
        let menu = PortraitMenu.read(value) ?? PortraitMenu()
        _draft = State(initialValue:menu)
        _original = State(initialValue:menu)
    }
    private var dirty:Bool { draft != original }
    private func save(_ overwrite:Bool = false) {
        let current = PortraitMenu.read(stored) ?? PortraitMenu()
        guard overwrite || current == original || current == draft else { changedElsewhere = true; return }
        stored = draft.encoded
        original = draft
        dismiss()
    }
    private func row(_ item:PortraitMenu.Item) -> some View {
        let index = draft.order.firstIndex(of:item) ?? 0
        return Toggle(isOn:Binding(get:{ !draft.hidden.contains(item) },set:{ draft.show(item,$0) })) {
            VStack(alignment:.leading,spacing:3) {
                Text(item.title)
                if !available.contains(item) {
                    Text("当前播放页不可用").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityHint(Text("第 \(index + 1) 项，共 \(draft.order.count) 项"))
        .accessibilityAction(named:Text("上移")) { draft.shift(item,up:true) }
        .accessibilityAction(named:Text("下移")) { draft.shift(item,up:false) }
        .accessibilityIdentifier("portrait-menu-" + item.rawValue)
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draft.order,id:\.self) { row($0) }
                        .onMove { draft.move($0,to:$1) }
                } header: {
                    Text("显示与排序")
                } footer: {
                    Text("拖动调整顺序。播放时只显示当前可用的操作。这里的设置只影响半屏播放器的更多菜单，全屏菜单单独保存。")
                }
                Button("恢复默认菜单") { draft = PortraitMenu() }
                    .disabled(draft == PortraitMenu())
                    .accessibilityIdentifier("portrait-menu-reset")
            }
            .environment(\.editMode,.constant(.active))
            .navigationTitle("竖屏更多菜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { if dirty { discarding = true } else { dismiss() } }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!dirty).accessibilityIdentifier("portrait-menu-save")
                }
            }
            .alert("放弃未保存的修改？",isPresented:$discarding) {
                Button("继续编辑",role:.cancel) {}
                Button("放弃修改",role:.destructive) { dismiss() }
            }
            .alert("竖屏菜单已在其他窗口修改",isPresented:$changedElsewhere) {
                Button("载入最新设置") {
                    let latest = PortraitMenu.read(stored) ?? PortraitMenu()
                    draft = latest
                    original = latest
                }
                Button("保留我的修改",role:.destructive) { save(true) }
                Button("取消",role:.cancel) {}
            }
        }.interactiveDismissDisabled(dirty)
    }
}

enum PortraitMenuPanel:String,Identifiable {
    case editor,settings,sponsor
    var id:String { rawValue }
}
