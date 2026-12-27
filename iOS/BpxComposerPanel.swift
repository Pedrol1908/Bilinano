// GPL-3.0 · CommentInputDialog, BpxComposerPanelContent and BpxSandboxRuntime.
import SwiftUI

struct BpxComposerPage:Equatable {
    let scope:HistoryScope
    let parent,replyTo,bvid:String
    let aid,cid:Int
    let player:ObjectIdentifier
    let session:UUID
    let portrait:Bool

    @MainActor init?(library:Library,scope:HistoryScope,parent:String,replyTo:String) {
        guard !library.privacy.locked,!library.showLogin,!UserDefaults.standard.bool(forKey:"privateMode"),
              scope.primary > 0,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              let owner = library.activeVideo,owner.ownsVideoEnhancement,!owner.live,!owner.offline,
              !owner.inPictureInPicture,!owner.requestingPicture,!owner.storySwitching,
              let media = owner.source,media.kind == .video,media.episode == 0,media.aid > 0,media.cid > 0,
              !media.bv.isEmpty,parent.hasPrefix(String(media.aid)+"/") else { return nil }
        self.scope = scope
        self.parent = parent
        self.replyTo = replyTo
        bvid = media.bv
        aid = media.aid
        cid = media.cid
        player = ObjectIdentifier(owner)
        session = owner.subtitles.identity
        portrait = owner.portraitPager
    }
    // Only capture changing playback data on a key press, not on every tick
    // while an extension panel is visible.
    @MainActor func context(_ library:Library) -> BpxComposerPolicy.Context? {
        guard self == Self(library:library,scope:scope,parent:parent,replyTo:replyTo),
              let engine = library.activeVideo,let media = engine.source else { return nil }
        let time = engine.surfaceClock
        let ms = time.isFinite && time >= 0 ? Int(exactly:(time*1000).rounded(.down)) ?? 0 : 0
        let duration = Int(exactly:engine.surfaceDuration.rounded(.down)) ?? 0
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.calendar = Calendar(identifier:.gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return .init(positionMS:ms,date:formatter.string(from:Date()),replyTo:replyTo,bvid:bvid,title:media.title,
                     owner:media.name,aid:aid,cid:cid,ownerMID:media.mid,duration:max(0,duration),details:media.details)
    }
}

struct BpxComposerCatalog {
    struct Tool:Identifiable {
        let script:BpxLocalTrack
        let tab:BpxComposerPolicy.Tab
        let rows:[[BpxComposerPolicy.Key]]
        let priority:Int
        var id:String { script.id + "/" + tab.id }
    }
    let revision:String
    let tools:[Tool]
    @MainActor init?() {
        guard !UserDefaults.standard.bool(forKey:"privateMode"),
              let installed = try? BpxLocalTrackStore.installed() else { return nil }
        revision = BpxLocalTrackStore.revision
        var result = [Tool]()
        for item in installed where item.enabled {
            guard let spec = item.script.composer else { continue }
            for tab in spec.tabs {
                result.append(.init(script:item.script,tab:tab,rows:tab.rows(item.values),priority:spec.priority))
            }
        }
        guard !result.isEmpty else { return nil }
        tools = result.sorted { lhs,rhs in
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.script.id != rhs.script.id { return lhs.script.id < rhs.script.id }
            return lhs.tab.id < rhs.tab.id
        }
    }
}

struct BpxComposerPanel:View {
    private typealias P = BpxComposerPolicy
    private typealias Tool = BpxComposerCatalog.Tool
    let catalog:BpxComposerCatalog
    let page:BpxComposerPage
    let original:BpxCommentFormatterPolicy.Draft
    let undo:BpxCommentFormatterPolicy.Draft?
    let current:() -> Bool
    let commit:(BpxCommentFormatterPolicy.Draft,Bool) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var selected:String?
    @State private var pending:Press?
    @State private var running:UUID?
    @State private var task:Task<Void,Never>?
    @State private var proposed:P.Draft?
    @State private var undoing = false
    @State private var choices:[P.Choice] = []
    @State private var notice = ""
    @State private var label = ""
    private struct Press:Identifiable {
        let id = UUID()
        let tool:Tool
        let invocation:P.Invocation
    }
    private var active:Bool {
        phase == .active && !privateMode && revision == catalog.revision &&
            catalog.revision == BpxLocalTrackStore.revision && current() &&
            page == BpxComposerPage(library:library,scope:page.scope,parent:page.parent,replyTo:page.replyTo)
    }
    private var tool:Tool? {
        if let selected { return catalog.tools.first { $0.id == selected } }
        return catalog.tools.first
    }
    private func clear() {
        task?.cancel()
        task = nil
        running = nil
        pending = nil
        proposed = nil
        undoing = false
        choices.removeAll()
        notice = ""
        label = ""
    }
    private func preview(_ value:P.Draft?,label:String,undoing:Bool = false) {
        self.label = label
        self.undoing = undoing
        guard let value else {
            notice = "无法修改当前选区，或结果超过 1000 字。"
            proposed = nil
            return
        }
        guard value != original else {
            if notice.isEmpty { notice = "草稿无需改动" }
            proposed = nil
            return
        }
        proposed = value
    }
    private func press(_ key:P.Key,on source:Tool,variant:String? = nil) {
        guard active,running == nil,pending == nil,source.id == tool?.id,
              let context = page.context(library) else { return }
        clear()
        if let variant {
            guard key.variants.contains(variant) else { return }
            preview(P.edit(.init(label:variant,insert:variant),draft:original,context:context),label:variant)
        } else if key.action == .script {
            let press = Press(tool:source,invocation:.init(tab:source.tab.id,key:key,context:context,draft:original))
            if source.script.draftRead { pending = press }
            else { run(press) }
        } else if key.action == .undo {
            preview(undo,label:key.label,undoing:true)
        } else {
            preview(P.edit(key,draft:original,context:context),label:key.label)
        }
    }
    private func owns(_ press:Press) -> Bool {
        active && running == press.id && tool?.id == press.tool.id &&
            BpxLocalTrackStore.enabled.contains { $0.id == press.tool.script.id && $0.digest == press.tool.script.digest }
    }
    private func run(_ press:Press) {
        guard active,running == nil,tool?.id == press.tool.id else { return }
        pending = nil
        label = press.invocation.key.label
        running = press.id
        task = Task { @MainActor in
            defer { if running == press.id { running = nil; task = nil } }
            do {
                guard owns(press),!Task.isCancelled else { return }
                let result = try await ScriptRuntime.offlinePlayerTrack(press.tool.script,mount:.composer,
                    input:[:],budget:10,composer:press.invocation,owner:{
                        owns(press) && !Task.isCancelled ? page.scope : nil
                    })
                guard owns(press),!Task.isCancelled,let payload = result.valueMap else { return }
                let output = try P.decode(payload,invocation:press.invocation)
                notice = output.message
                choices = output.choices
                if let edit = output.direct { preview(edit,label:press.invocation.key.label) }
            } catch {
                guard !Task.isCancelled,owns(press) else { return }
                // Never display an arbitrary JavaScript exception containing the input.
                notice = "脚本未返回可用的文字结果。请确认脚本与 1000 字上限，原草稿已保留。"
            }
        }
    }
    private func button(_ key:P.Key,tool:Tool) -> some View {
        Button {
            press(key,on:tool)
        } label: {
            Text(verbatim:key.label).font(.subheadline).lineLimit(3).minimumScaleFactor(0.7)
                .frame(maxWidth:.infinity,minHeight:40)
        }
        .buttonStyle(.bordered)
        .tint(key.style == "accent" ? Color.accentColor : key.style == "muted" ? Color.secondary : Color.primary)
        .disabled(running != nil || pending != nil || (key.action == .undo && undo == nil))
        .accessibilityHint(Text(verbatim:key.hint))
        .contextMenu {
            ForEach(key.variants.indices,id:\.self) { index in
                Button { press(key,on:tool,variant:key.variants[index]) } label: {
                    Text(verbatim:key.variants[index])
                }
            }
        }
    }
    private func keyboard(_ tool:Tool) -> some View {
        let columns = tool.tab.columns
        return VStack(spacing:6) {
            ForEach(tool.rows.indices,id:\.self) { index in
                let row = tool.rows[index]
                if typeSize.isAccessibilitySize {
                    ForEach(row.indices,id:\.self) { i in button(row[i],tool:tool) }
                } else {
                    GeometryReader { geo in
                        let unit = max(0,(geo.size.width-6*CGFloat(columns-1))/CGFloat(columns))
                        HStack(spacing:6) {
                            ForEach(row.indices,id:\.self) { i in
                                let width = tool.tab.layout == "kaomoji" ? 1 : row[i].span
                                button(row[i],tool:tool).frame(width:unit*CGFloat(width)+6*CGFloat(width-1))
                            }
                        }
                    }.frame(height:68)
                }
            }
        }
    }
    @ViewBuilder private var suggestions:some View {
        if running != nil {
            HStack {
                ProgressView("正在运行「" + label + "」")
                Spacer()
                Button("停止") { clear() }.buttonStyle(.borderless)
            }
        }
        if !notice.isEmpty { Text(verbatim:notice).font(.footnote).foregroundStyle(.secondary) }
        if !choices.isEmpty,proposed == nil {
            Section("选择候选文字") {
                ForEach(choices.indices,id:\.self) { i in
                    let choice = choices[i]
                    Button {
                        guard active,running == nil,choices.indices.contains(i),choices[i] == choice else { return }
                        preview(choice.draft,label:choice.label)
                    } label: {
                        VStack(alignment:.leading) {
                            Text(verbatim:choice.label)
                            if !choice.hint.isEmpty { Text(verbatim:choice.hint).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        if let proposed {
            Section(label + " · 预览") {
                Text(verbatim:proposed.text.isEmpty ? "空草稿" : proposed.text)
                Text("光标位置 \(proposed.selection.location) · 共 \(proposed.text.utf16.count) / 1000")
                    .font(.caption).foregroundStyle(.secondary)
                if !choices.isEmpty { Button("重新选择") { self.proposed = nil } }
            }
        }
        if running == nil { Button("返回扩展键盘") { clear() } }
    }
    @ViewBuilder private func controls(_ tool:Tool) -> some View {
        Section {
            if catalog.tools.count > 1 {
                Picker("扩展标签",selection:Binding(get:{ selected ?? tool.id },set:{ value in
                    guard active,catalog.tools.contains(where:{ $0.id == value }) else { return }
                    clear()
                    selected = value
                })) {
                    ForEach(catalog.tools) { row in
                        Text(verbatim:row.script.title + " · " + row.tab.title).tag(row.id)
                    }
                }
            } else { Text(verbatim:tool.script.title + " · " + tool.tab.title).font(.headline) }
            if let undo {
                Button("撤销上次修改") {
                    guard active,running == nil else { return }
                    clear()
                    preview(undo,label:"撤销",undoing:true)
                }.disabled(running != nil)
            }
            if tool.rows.isEmpty { Text("请先在扩展设置中添加常用语。").foregroundStyle(.secondary) }
            else { keyboard(tool).id(tool.id) }
        } footer: {
            Text("长按带变体的按键可选择其他文字。脚本仅在本机运行，确认后只修改文字，不会发布评论。")
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if active,let tool {
                    if proposed != nil || running != nil || !choices.isEmpty || !notice.isEmpty {
                        suggestions
                    } else {
                        controls(tool)
                    }
                    Section("原草稿") { Text(verbatim:original.text.isEmpty ? "空草稿" : original.text) }
                }
            }
            .privacySensitive()
            .navigationTitle("评论输入扩展")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { clear(); dismiss() }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用到草稿") {
                        guard active,running == nil,pending == nil,let proposed else { return }
                        commit(proposed,undoing)
                    }.disabled(!active || proposed == nil || running != nil || pending != nil)
                }
            }
        }
        .presentationDetents([.medium,.large])
        .confirmationDialog("允许本次读取评论草稿？",isPresented:Binding(get:{ pending != nil },set:{
            if !$0 { pending = nil }
        }),titleVisibility:.visible,presenting:pending) { press in
            Button("仅本次允许") { run(press) }
            Button("取消",role:.cancel) { pending = nil }
        } message: { press in
            Text(verbatim:"「" + press.tool.script.title + "」将读取当前完整草稿、选中文字和回复对象昵称。只在本机运行，不会发送评论。")
        }
        .onChange(of:active,initial:true) { _,value in
            if !value { clear(); dismiss() }
        }
        .onDisappear { clear() }
    }
}
