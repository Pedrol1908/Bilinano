// GPL-3.0 · CommentInputDialog, BpxComposerPanelContent and BpxSandboxRuntime.
import SwiftUI
import UIKit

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

// Manifest spans and accessibility layout are identical for installed scripts
// and data-only sticker packs. The owning panel handles the actual press.
struct BpxInputGrid<Cell:View>:View {
    let tab:BpxComposerPolicy.Tab
    let rows:[[BpxComposerPolicy.Key]]
    let cell:(BpxComposerPolicy.Key) -> Cell
    @Environment(\.dynamicTypeSize) private var typeSize
    var body:some View {
        VStack(spacing:6) {
            ForEach(rows.indices,id:\.self) { index in
                let row = rows[index]
                if typeSize.isAccessibilitySize {
                    ForEach(row.indices,id:\.self) { i in cell(row[i]) }
                } else {
                    GeometryReader { geo in
                        let unit = max(0,(geo.size.width-6*CGFloat(tab.columns-1))/CGFloat(tab.columns))
                        HStack(spacing:6) {
                            ForEach(row.indices,id:\.self) { i in
                                let width = tab.layout == "keyboard" ? row[i].span : 1
                                cell(row[i]).frame(width:unit*CGFloat(width)+6*CGFloat(width-1))
                            }
                        }
                    }.frame(height:68)
                }
            }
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
    let pictures:PictureDraft?
    let attach:(DraftPhoto,[UUID]) -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privateMode = false
    @State private var selected:String?
    @State private var pending:Press?
    @State private var running:UUID?
    @State private var task:Task<Void,Never>?
    @State private var proposed:P.Draft?
    @State private var undoing = false
    @State private var choices:[P.Choice] = []
    @State private var imageAccess = P.ImageAccess()
    @State private var sticker:BpxImageFetch.Sticker?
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
    private var imageContext:P.ImageAccess.Context? {
        guard active,let tool,let pictures,!pictures.loading,pictures.photos.count < PictureUse.comment.limit,
              pictures.owner == nil || pictures.owner == page.scope.primary else { return nil }
        return .init(scope:page.scope,parent:page.parent,cid:page.cid,tool:tool.id,
                     revision:catalog.revision,photos:pictures.photos.map(\.id))
    }
    private func revokeImage() {
        imageAccess.revoke()
        sticker = nil
        task?.cancel()
        task = nil
    }
    private func clear() {
        revokeImage()
        running = nil
        pending = nil
        proposed = nil
        undoing = false
        choices.removeAll()
        notice = ""
        label = ""
    }
    private func askImage(_ url:URL,label:String,source:Tool) {
        guard active,running == nil,pending == nil,task == nil,proposed == nil,
              imageAccess.ticket == nil,tool?.id == source.id else { return }
        guard let context = imageContext else {
            notice = "当前无法添加图片。请等待选图完成，并确保这条评论的图片少于 9 张。"
            return
        }
        guard imageAccess.request(url,label:label,context:context,allowed:source.script.imageDomains) else {
            notice = "此图片地址不在扩展允许的范围内。"
            return
        }
        notice = ""
    }
    private func loadImage(_ ticket:P.ImageAccess.Ticket) {
        guard imageAccess.ticket == ticket,task == nil,let tool,
              BpxImagePolicy.request(ticket.url,allowed:tool.script.imageDomains) != nil,
              imageAccess.allow(ticket,current:imageContext) else { return }
        let domains = tool.script.imageDomains
        task = Task { @MainActor in
            do {
                guard !Task.isCancelled,imageAccess.ticket == ticket else { return }
                guard imageContext == ticket.context else { clear(); return }
                let result = try await BpxImageFetch.sticker(ticket.url,allowed:domains)
                guard !Task.isCancelled,imageAccess.ticket == ticket else { return }
                guard imageAccess.received(ticket,current:imageContext) else { clear(); return }
                sticker = result
                task = nil
            } catch {
                guard !Task.isCancelled,imageAccess.ticket == ticket else { return }
                revokeImage()
                notice = "未能加载贴纸。请检查网络和图片格式，重试时需要再次授权。"
            }
        }
    }
    private func confirmImage(_ ticket:P.ImageAccess.Ticket) {
        guard let sticker,imageAccess.confirm(ticket,current:imageContext) else { return }
        self.sticker = nil
        // Until the user confirms, neither the comment tray nor its temporary
        // files contain any bytes from the preview.
        guard let photo = try? DraftPhoto(jpeg:sticker.jpeg,preview:sticker.preview) else {
            notice = "无法保存这张贴纸，原草稿已保留。"
            return
        }
        if !attach(photo,ticket.context.photos) {
            notice = "图片重复、已达上限或草稿已变化，未添加贴纸。"
        }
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
        guard active,running == nil,pending == nil,imageAccess.ticket == nil,source.id == tool?.id,
              let context = page.context(library) else { return }
        clear()
        if let url = key.imageURL,variant == nil,
           source.tab.layout == "stickers" || (key.action == .insert && key.insert.isEmpty) {
            askImage(url,label:key.label,source:source)
        } else if let variant {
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
        guard active,running == nil,imageAccess.ticket == nil,tool?.id == press.tool.id else { return }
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
                let output = try P.decode(payload,invocation:press.invocation,imageDomains:press.tool.script.imageDomains)
                notice = output.message
                choices = output.choices
                if let edit = output.direct { preview(edit,label:press.invocation.key.label) }
            } catch {
                guard !Task.isCancelled,owns(press) else { return }
                // Never display an arbitrary JavaScript exception containing the input.
                notice = "脚本未返回可用的结果。请检查图片地址、扩展权限和 1000 字上限，原草稿已保留。"
            }
        }
    }
    private func button(_ key:P.Key,tool:Tool) -> some View {
        Button {
            press(key,on:tool)
        } label: {
            VStack(spacing:3) {
                if key.imageURL != nil { Image(systemName:"photo").accessibilityLabel("贴纸") }
                Text(verbatim:key.label).font(.subheadline).lineLimit(3).minimumScaleFactor(0.7)
            }.frame(maxWidth:.infinity,minHeight:40)
        }
        .buttonStyle(.bordered)
        .tint(key.style == "accent" ? Color.accentColor : key.style == "muted" ? Color.secondary : Color.primary)
        .disabled(running != nil || pending != nil || (tool.tab.layout != "stickers" && key.action == .undo && undo == nil))
        .accessibilityHint(Text(verbatim:key.hint))
        .contextMenu {
            if let url = key.imageURL,tool.tab.layout != "stickers" {
                Button("查看按键图片") { askImage(url,label:key.label,source:tool) }
            }
            ForEach(key.variants.indices,id:\.self) { index in
                Button { press(key,on:tool,variant:key.variants[index]) } label: {
                    Text(verbatim:key.variants[index])
                }
            }
        }
    }
    private func keyboard(_ tool:Tool) -> some View {
        BpxInputGrid(tab:tool.tab,rows:tool.rows) { key in button(key,tool:tool) }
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
            Section("选择候选内容") {
                ForEach(choices.indices,id:\.self) { i in
                    let choice = choices[i]
                    Button {
                        guard active,running == nil,imageAccess.ticket == nil,let tool,
                              choices.indices.contains(i),choices[i] == choice else { return }
                        if let url = choice.imageURL {
                            askImage(url,label:choice.label,source:tool)
                            return
                        }
                        preview(choice.draft,label:choice.label)
                    } label: {
                        VStack(alignment:.leading) {
                            HStack {
                                if choice.imageURL != nil { Image(systemName:"photo").accessibilityLabel("图片") }
                                Text(verbatim:choice.label)
                            }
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
    @ViewBuilder private func imagePanel(_ ticket:P.ImageAccess.Ticket,source:Tool) -> some View {
        Section("贴纸来源") {
            Text(verbatim:source.script.title + " · " + ticket.label)
            Text(verbatim:ticket.url.host ?? "").font(.headline)
            Text(verbatim:ticket.url.absoluteString)
                .font(.footnote.monospaced()).fixedSize(horizontal:false,vertical:true)
            Text("只允许本次读取这一张图，不携带账号 Cookie。对方可看到你的 IP、请求路径和参数。请先检查地址是否含草稿或其他私人信息。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Section {
            switch imageAccess.stage {
            case .asking:
                Button("仅本次允许加载") { loadImage(ticket) }
                    .accessibilityIdentifier("composer-sticker-allow")
            case .fetching:
                ProgressView("正在加载贴纸")
            case .preview:
                if let sticker,let image = UIImage(data:sticker.jpeg) {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:320)
                        .accessibilityLabel("即将加入草稿的贴纸")
                    Text("已选 \(ticket.context.photos.count) / 9 张。贴纸以白底静态 JPEG 加入，动图只取首帧。确认不会发布评论。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("确认加入当前草稿") { confirmImage(ticket) }
                        .accessibilityIdentifier("composer-sticker-attach")
                } else {
                    Text("无法预览图片，未加入草稿。")
                }
            case .idle:EmptyView()
            }
            Button(imageAccess.stage == .asking ? "拒绝并返回" : "撤销本次授权并返回",role:.cancel) {
                guard imageAccess.ticket == ticket else { return }
                revokeImage()
            }.accessibilityIdentifier("composer-sticker-revoke")
        } footer: {
            Text("撤销会停止后续加载并丢弃预览，已发出的网络请求无法收回。")
        }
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
            Text("长按按键可查看变体或附带图片。脚本仅在本机运行，网络贴纸需逐张授权加载。确认只会更新草稿，不会发布评论。")
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if active,let tool {
                    if let ticket = imageAccess.ticket {
                        imagePanel(ticket,source:tool)
                    } else if proposed != nil || running != nil || !choices.isEmpty || !notice.isEmpty {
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
                if imageAccess.ticket == nil {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("应用到草稿") {
                            guard active,running == nil,pending == nil,imageAccess.ticket == nil,let proposed else { return }
                            commit(proposed,undoing)
                        }.disabled(!active || proposed == nil || running != nil || pending != nil)
                    }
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
        .onChange(of:imageContext) { _,value in
            if let ticket = imageAccess.ticket,ticket.context != value {
                clear()
                if active { notice = "当前图片列表已变更，贴纸授权已取消。请重新选择贴纸。" }
            }
        }
        .onDisappear { clear() }
    }
}
