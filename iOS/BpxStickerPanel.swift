// GPL-3.0 · BpxLocalStickerPackImporter, BpxInstaller, BpxComposerPanelContent, CommentInputDialog (703).
import SwiftUI
import UniformTypeIdentifiers

private actor BpxStickerShelf {
    typealias Policy = BpxStickerPolicy
    typealias Pack = Policy.Pack
    static let shared = BpxStickerShelf()
    private let fm = FileManager.default
    struct Candidate:Sendable {
        let pack:Pack
        let manifest:Data
        let images:[Policy.Image]
        let samples:[Data]
    }
    private func bytes(_ file:URL,limit:Int) throws -> Data {
        let values = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,
              let size = values.fileSize,(1...limit).contains(size) else { throw Failure("文件为空、过大或不是普通文件。") }
        let input = try FileHandle(forReadingFrom:file)
        defer { try? input.close() }
        var data = Data()
        while let part = try input.read(upToCount:min(65536,limit+1-data.count)),!part.isEmpty {
            try Task.checkCancellation()
            data.append(part)
            guard data.count <= limit else { throw Failure("文件超过大小限制。") }
        }
        guard data.count == size else { throw Failure("读取期间文件已改变，请重新选择。") }
        return data
    }
    func prepare(_ file:URL) throws -> Candidate {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        guard file.isFileURL,["zip","json"].contains(file.pathExtension.lowercased()) else { throw Failure("请选择 ZIP 或 BPX JSON 文件。") }
        let id = "pack_" + UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"")
        let local = file.pathExtension.lowercased() == "zip"
        let manifest:Data
        var images = [Policy.Image](),samples = [Data]()
        if local {
            let zip = try bytes(file,limit:Policy.zipLimit)
            images = try Policy.images(zip) { data in
                let preview = try? autoreleasepool { try BpxImageFetch.localSticker(data,thumbnail:true).preview }
                try Task.checkCancellation()
                guard let preview else { return false }
                if samples.count < 6 { samples.append(preview) }
                return true
            }
            manifest = try Policy.manifest(images,title:file.deletingPathExtension().lastPathComponent,id:id)
        } else {
            manifest = try bytes(file,limit:Policy.manifestLimit)
        }
        let pack = try Policy.pack(manifest,id:id,offline:local)
        return Candidate(pack:pack,manifest:manifest,images:images,samples:samples)
    }
    private func root() throws -> URL {
        let support = try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
        var dir = support.appendingPathComponent("bpx_local_stickers",isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        guard try dir.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure("本机贴纸目录不可用。") }
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try dir.setResourceValues(flags)
        return dir.resolvingSymlinksInPath()
    }
    private func directory(_ id:String,root:URL) throws -> URL {
        guard Policy.validID(id),id.hasPrefix("pack_") else { throw Failure("贴纸包标识无效。") }
        let url = root.appendingPathComponent(id,isDirectory:true)
        let info = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard info.isSymbolicLink != true,info.isDirectory == true,
              url.resolvingSymlinksInPath().deletingLastPathComponent().path == root.path
        else { throw Failure("无法访问此贴纸包。") }
        return url
    }
    func installed() throws -> [Pack] {
        let root = try root()
        var output = [Pack]()
        for id in try fm.contentsOfDirectory(atPath:root.path) {
            try Task.checkCancellation()
            guard let dir = try? directory(id,root:root) else { continue }
            let local = dir.appendingPathComponent("offline.json")
            let offline = fm.fileExists(atPath:local.path)
            let url = offline ? local : dir.appendingPathComponent("network.json")
            if let data = try? bytes(url,limit:Policy.manifestLimit),
               let pack = try? Policy.pack(data,id:id,offline:offline) { output.append(pack) }
        }
        return output.sorted { $0.title == $1.title ? $0.id < $1.id : $0.title < $1.title }
    }
    func install(_ candidate:Candidate) throws {
        let root = try root(),pack = candidate.pack
        guard Policy.validID(pack.id),pack.id.hasPrefix("pack_"),
              !(try installed()).contains(where:{ $0.extensionID == pack.extensionID }) else {
            throw Failure("已有相同标识的贴纸包。需要替换时，请先移除原包。")
        }
        let temporary = root.appendingPathComponent(".import-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:temporary,withIntermediateDirectories:false)
        do {
            for image in candidate.images {
                try Task.checkCancellation()
                guard Policy.file("bpx-local://" + pack.id + "/" + image.name,pack:pack.id) == image.name else {
                    throw Failure("本地贴纸路径无效。")
                }
                try image.bytes.write(to:temporary.appendingPathComponent(image.name),options:.completeFileProtection)
            }
            try candidate.manifest.write(to:temporary.appendingPathComponent(pack.offline ? "offline.json" : "network.json"),
                                         options:.completeFileProtection)
            try Task.checkCancellation()
            try fm.moveItem(at:temporary,to:root.appendingPathComponent(pack.id,isDirectory:true))
        } catch {
            try? fm.removeItem(at:temporary)
            throw error
        }
    }
    func remove(_ pack:Pack) throws {
        let dir = try directory(pack.id,root:root())
        try Task.checkCancellation()
        try fm.removeItem(at:dir)
    }
    func load(_ url:URL,from pack:Pack,thumbnail:Bool) throws -> BpxImageFetch.Sticker {
        guard pack.offline,pack.contains(url),let name = Policy.file(url.absoluteString,pack:pack.id)
        else { throw Failure("此贴纸不属于当前贴纸包。") }
        let dir = try directory(pack.id,root:root())
        let data = try bytes(dir.appendingPathComponent(name),limit:Policy.single)
        guard let ext = Policy.format(data),name.hasSuffix("." + ext) else { throw Failure("贴纸文件格式不符。") }
        return try BpxImageFetch.localSticker(data,thumbnail:thumbnail)
    }
}

private struct BpxStickerCell:View {
    let pack:BpxStickerPolicy.Pack
    let url:URL
    let label:String
    @State private var image:UIImage?
    var body:some View {
        VStack(spacing:4) {
            Group {
                if let image {
                    Image(uiImage:image).resizable().scaledToFit()
                } else {
                    Image(systemName:pack.offline ? "photo" : "network").foregroundStyle(.secondary)
                }
            }.frame(height:50)
            Text(verbatim:label).font(.caption).lineLimit(2)
        }.frame(maxWidth:.infinity,minHeight:80).contentShape(Rectangle())
        .task(id:url) {
            image = nil
            guard pack.offline,let value = try? await BpxStickerShelf.shared.load(url,from:pack,thumbnail:true),
                  !Task.isCancelled else { return }
            image = UIImage(data:value.preview)
        }
    }
}

struct BpxStickerPanel:View {
    private typealias Pack = BpxStickerPolicy.Pack
    private typealias P = BpxComposerPolicy
    private typealias Access = BpxComposerPolicy.ImageAccess
    var page:BpxComposerPage? = nil
    var pictures:PictureDraft? = nil
    var current:() -> Bool = { true }
    var attach:((DraftPhoto,[UUID]) -> Bool)? = nil
    var original:BpxComposerPolicy.Draft? = nil
    var undo:BpxComposerPolicy.Draft? = nil
    var commit:((BpxComposerPolicy.Draft,Bool) -> Void)? = nil
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("bpxStickerShelfVersion") private var version = ""
    @State private var seen = ""
    @State private var packs:[Pack] = []
    @State private var selected:String?
    @State private var tabID:String?
    @State private var candidate:BpxStickerShelf.Candidate?
    @State private var removal:Pack?
    @State private var importing = false
    @State private var pickedFile:URL?
    @State private var work:Task<Void,Never>?
    @State private var operation:UUID?
    @State private var issue:String?
    @State private var choice:Choice?
    @State private var proposal:Proposal?
    @State private var image:BpxImageFetch.Sticker?
    private struct Proposal {
        let id = UUID()
        let context:Access.Context
        let original,result:P.Draft
        let key,resolved:P.Key
        let variant:String?
    }
    private struct Choice {
        let id = UUID()
        let pack:Pack
        let label:String
        let url:URL
        let context:Access.Context?
    }
    private var permitted:Bool {
        !privateMode && !library.privacy.locked && !library.showLogin && current()
    }
    private var active:Bool { permitted && phase == .active && seen == version }
    private var pack:Pack? { packs.first { $0.id == selected } ?? packs.first }
    private var tab:BpxComposerPolicy.Tab? { pack?.tabs.first { $0.id == tabID } ?? pack?.tabs.first }
    private var editing:Access.Context? {
        guard let page,let pictures,let pack,let tab,permitted,!pictures.loading,
              pictures.owner == nil || pictures.owner == page.scope.primary else { return nil }
        return Access.Context(scope:page.scope,parent:page.parent,cid:page.cid,
                              tool:pack.id + "/" + tab.id,revision:seen,photos:pictures.photos.map(\.id))
    }
    private var context:Access.Context? {
        guard let editing,editing.photos.count < PictureUse.comment.limit else { return nil }
        return editing
    }
    private func cancel() {
        work?.cancel()
        work = nil
        operation = nil
        candidate = nil
        choice = nil
        proposal = nil
        image = nil
        removal = nil
    }
    private func perform(_ action:@escaping @MainActor () async throws -> Void) {
        guard active,operation == nil else { return }
        let id = UUID()
        operation = id
        issue = nil
        work = Task { @MainActor in
            defer { if operation == id { work = nil; operation = nil } }
            guard !Task.isCancelled,operation == id,active else { return }
            do { try await action() }
            catch {
                guard !Task.isCancelled,operation == id else { return }
                issue = (error as? Failure)?.message ?? "无法读取或保存贴纸包，请检查文件和可用空间。"
            }
        }
    }
    private func refresh() async {
        cancel()
        packs.removeAll()
        guard permitted else { return }
        let token = version
        do {
            let result = try await BpxStickerShelf.shared.installed()
            guard !Task.isCancelled,permitted,token == version else { return }
            packs = result
            seen = token
        } catch {
            if !Task.isCancelled { issue = "无法打开本机贴纸目录。" }
        }
    }
    private func select(_ url:URL) {
        perform {
            let result = try await BpxStickerShelf.shared.prepare(url)
            guard !Task.isCancelled,active else { return }
            candidate = result
        }
    }
    private func install(_ input:BpxStickerShelf.Candidate) {
        guard input.pack.id == candidate?.pack.id else { return }
        perform {
            try await BpxStickerShelf.shared.install(input)
            selected = input.pack.id
            tabID = nil
            candidate = nil
            version = UUID().uuidString
        }
    }
    private func delete(_ pack:Pack) {
        guard self.pack?.id == pack.id else { return }
        perform {
            try await BpxStickerShelf.shared.remove(pack)
            selected = nil
            tabID = nil
            version = UUID().uuidString
        }
    }
    private func choose(_ pack:Pack,url:URL,label:String) {
        guard active,operation == nil,choice == nil,proposal == nil,self.pack?.id == pack.id,
              tab?.keys.contains(where:{ $0.imageURL == url }) == true else { return }
        guard page == nil || context != nil else {
            issue = "请等待选图完成，确认当前评论的图片少于 9 张。"
            return
        }
        let item = Choice(pack:pack,label:label,url:url,context:context)
        choice = item
        if pack.offline { load(item) }
    }
    private func matches(_ item:Choice) -> Bool {
        active && item.id == choice?.id && item.pack.id == pack?.id && item.context == context &&
            tab?.keys.contains(where:{ $0.imageURL == item.url }) == true
    }
    private func load(_ item:Choice) {
        guard matches(item),image == nil else { return }
        perform {
            guard matches(item) else { return }
            let result:BpxImageFetch.Sticker
            if item.pack.offline {
                result = try await BpxStickerShelf.shared.load(item.url,from:item.pack,thumbnail:false)
            } else {
                guard BpxImagePolicy.request(item.url,allowed:item.pack.domains) != nil else {
                    throw Failure("图片地址不属于已声明的域名。")
                }
                result = try await BpxImageFetch.sticker(item.url,allowed:item.pack.domains)
            }
            guard !Task.isCancelled,matches(item) else { return }
            image = result
        }
    }
    private func confirm(_ item:Choice) {
        guard matches(item),operation == nil,let image,let attach,let context = item.context else { return }
        guard let photo = try? DraftPhoto(jpeg:image.jpeg,preview:image.preview),
              attach(photo,context.photos) else {
            issue = "贴纸重复、图片已满或草稿已变化，未添加图片。"
            return
        }
        cancel()
    }
    private func press(_ key:P.Key,pack:Pack,tab:P.Tab,variant:String? = nil) {
        guard active,operation == nil,choice == nil,proposal == nil,candidate == nil,
              pack.id == self.pack?.id,tab.id == self.tab?.id else { return }
        if let url = key.imageURL,variant == nil,key.action == .insert,key.insert.isEmpty {
            choose(pack,url:url,label:key.label)
            return
        }
        guard let resolved = pack.input(tab:tab.id,key:key,variant:variant) else { return }
        guard let page,let original,let editing,let snapshot = page.context(library),commit != nil else {
            issue = page == nil ? "请从视频评论或回复框使用这个按键。" : "请等待图片处理完成或重新打开评论框。"
            return
        }
        let value = resolved.action == .undo ? undo : P.edit(resolved,draft:original,context:snapshot)
        guard let value,value != original else {
            issue = "草稿无需改动、选区无效或结果超过 1000 字。"
            return
        }
        proposal = Proposal(context:editing,original:original,result:value,key:key,resolved:resolved,variant:variant)
    }
    private func owns(_ item:Proposal) -> Bool {
        guard active,operation == nil,proposal?.id == item.id,editing == item.context,
              let tab,let pack,original == item.original,
              pack.input(tab:tab.id,key:item.key,variant:item.variant) == item.resolved else { return false }
        return item.resolved.action != .undo || undo == item.result
    }
    @ViewBuilder private func editPreview(_ item:Proposal) -> some View {
        Section("当前草稿") {
            Text(verbatim:item.original.text.isEmpty ? "（空）" : item.original.text)
        }
        Section("应用「\(item.resolved.label)」后") {
            Text(verbatim:item.result.text.isEmpty ? "（空）" : item.result.text)
            Text("只修改这次评论草稿，保留已选的 \(item.context.photos.count) 张图片。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("确认修改草稿") {
                guard owns(item),let commit else { cancel(); return }
                proposal = nil
                commit(item.result,item.resolved.action == .undo)
            }.disabled(!owns(item)).accessibilityIdentifier("sticker-pack-edit")
            Button("返回贴纸包",role:.cancel) { cancel() }
        }
    }
    private func inputButton(_ key:P.Key,pack:Pack,tab:P.Tab) -> some View {
        Button { press(key,pack:pack,tab:tab) } label: {
            VStack(spacing:3) {
                if key.imageURL != nil { Image(systemName:"photo").accessibilityLabel("按键附图") }
                Text(verbatim:key.label).font(.subheadline).lineLimit(3).minimumScaleFactor(0.7)
            }.frame(maxWidth:.infinity,minHeight:40)
        }
        .buttonStyle(.bordered)
        .tint(key.style == "accent" ? Color.accentColor : key.style == "muted" ? Color.secondary : Color.primary)
        .accessibilityHint(Text(verbatim:key.hint))
        .contextMenu {
            if let url = key.imageURL {
                Button("查看按键图片") {
                    guard self.tab?.id == tab.id else { return }
                    choose(pack,url:url,label:key.label)
                }
            }
            ForEach(key.variants.indices,id:\.self) { index in
                let variant = key.variants[index]
                Button { press(key,pack:pack,tab:tab,variant:variant) } label: { Text(verbatim:variant) }
            }
        }
    }
    @ViewBuilder private func info(_ pack:Pack) -> some View {
        Text(verbatim:pack.title).font(.headline)
        Text(verbatim:pack.author + " · \(pack.count) 张图片 · \(pack.inputCount) 个文字页按键").font(.subheadline)
        if pack.inputCount > 0 {
            Text("含键盘或颜文字。由应用在本机处理选区、时间点和文字替换，确认后才会修改评论。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if pack.offline {
            Label("本地图片，预览无需联网",systemImage:"internaldrive")
        } else {
            Text("允许申请图片的域名").font(.caption).foregroundStyle(.secondary)
            ForEach(pack.domains.sorted(),id:\.self) { domain in Text(verbatim:domain).font(.callout.monospaced()) }
        }
    }
    @ViewBuilder private func review(_ input:BpxStickerShelf.Candidate) -> some View {
        Section("待安装 · 来源未经验证") {
            info(input.pack)
            if !input.samples.isEmpty {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:72))]) {
                    ForEach(input.samples.indices,id:\.self) { i in
                        if let picture = UIImage(data:input.samples[i]) {
                            Image(uiImage:picture).resizable().scaledToFit().frame(height:64)
                        }
                    }
                }
            }
            Text("只从信任的来源安装。包会保存在这台设备上，切换账号后仍可使用。不会执行脚本，也不会读取评论内容或自动发布。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("确认安装到本机") { install(input) }
                .disabled(operation != nil).accessibilityIdentifier("sticker-pack-install")
            Button("取消导入",role:.cancel) { cancel() }.disabled(operation != nil)
        }
    }
    @ViewBuilder private func preview(_ item:Choice) -> some View {
        Section("贴纸预览") {
            Text(verbatim:item.pack.title + " · " + item.label)
            if !item.pack.offline {
                Text(verbatim:item.url.absoluteString).font(.callout.monospaced())
                Text("加载时对方可见你的 IP 和完整请求路径。不会携带账号 Cookie，已发出的请求无法收回。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let image,let preview = UIImage(data:image.jpeg) {
                Image(uiImage:preview).resizable().scaledToFit().frame(maxHeight:300)
                if let context = item.context {
                    Text("已选 \(context.photos.count) / 9 张。贴纸以白底静态 JPEG 加入，动图取首帧。仍需在评论框手动发送。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("确认加入当前草稿") { confirm(item) }.disabled(!matches(item))
                        .accessibilityIdentifier("sticker-pack-attach")
                }
            } else if operation == nil {
                Button(item.pack.offline ? "重新读取本地贴纸" : "仅本次允许加载这张图") { load(item) }
                    .disabled(!matches(item)).accessibilityIdentifier("sticker-pack-allow")
            }
            Button("取消并返回贴纸包",role:.cancel) { cancel() }
        }
    }
    @ViewBuilder private func browse(_ pack:Pack) -> some View {
        Section {
            Picker("贴纸包",selection:Binding(get:{ self.pack?.id ?? "" },set:{
                selected = $0
                tabID = nil
            })) {
                ForEach(packs) { row in Text(verbatim:row.title).tag(row.id) }
            }
            if pack.tabs.count > 1 {
                Picker("标签",selection:Binding(get:{ tab?.id ?? "" },set:{ tabID = $0 })) {
                    ForEach(pack.tabs) { tab in Text(verbatim:tab.title).tag(tab.id) }
                }
            }
            if let tab {
                if tab.layout == "stickers" {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(minimum:1),spacing:6),count:tab.columns)) {
                        ForEach(tab.keys.indices,id:\.self) { i in
                            let key = tab.keys[i]
                            if let url = key.imageURL {
                                Button { choose(pack,url:url,label:key.label) } label: {
                                    BpxStickerCell(pack:pack,url:url,label:key.label)
                                }.buttonStyle(.borderless).accessibilityLabel(Text(verbatim:key.label))
                            }
                        }
                    }.id(pack.id + "/" + tab.id)
                } else {
                    BpxInputGrid(tab:tab,rows:tab.rows([:])) { key in
                        inputButton(key,pack:pack,tab:tab)
                    }.id(pack.id + "/" + tab.id)
                    Text(page == nil ? "文字按键仅供预览，请从评论框使用。" : "点按预览文字，长按查看可选文字或附图。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Button("移除此贴纸包",role:.destructive) { removal = pack }
                .accessibilityIdentifier("sticker-pack-remove")
        } footer: {
            Text(pack.offline ? "本地贴纸 · 仅取第一帧" : "网络贴纸 · 选中并授权后才会加载图片")
        }
    }
    private func importIfReady() {
        guard active,operation == nil,let pickedFile else { return }
        self.pickedFile = nil
        select(pickedFile)
    }
    var body:some View {
        List {
            if !permitted {
                Text("当前无法使用贴纸包。请退出隐私模式或返回原评论框。")
            } else if phase == .active {
                if operation != nil { ProgressView("正在处理贴纸") }
                if let candidate { review(candidate) }
                else if let choice { preview(choice) }
                else if let proposal { editPreview(proposal) }
                else {
                    Group {
                        if let pack { browse(pack) }
                        Section {
                            Button { importing = true } label: {
                                Label("导入贴纸包",systemImage:"folder.badge.plus")
                            }.accessibilityIdentifier("sticker-pack-import")
                        } footer: {
                            Text("可导入本地图片 ZIP 或含图片页的 BPX JSON。JSON 可附带固定键盘和颜文字页。ZIP 最多取 60 张，支持 PNG、JPEG、GIF、WebP。每张不超过 4 MiB，总解压量不超过 32 MiB。")
                        }
                    }.disabled(!active || operation != nil)
                }
            }
        }
        .privacySensitive()
        .navigationTitle("评论贴纸包")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if page != nil {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { cancel(); dismiss() }
                }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.zip,.json]) { result in
            if case .success(let url) = result { pickedFile = url; importIfReady() }
            else if case .failure(let error) = result,(error as NSError).code != NSUserCancelledError {
                issue = "无法打开所选文件。"
            }
        }
        .confirmationDialog("确认移除贴纸包？",isPresented:Binding(get:{ removal != nil },set:{ if !$0 { removal = nil } }),
                            presenting:removal) { item in
            Button("移除",role:.destructive) { delete(item) }
            Button("取消",role:.cancel) {}
        } message: { item in
            Text("将从本机移除「\(item.title)」和包内图片，已加入评论草稿的副本会保留。")
        }
        .problem($issue)
        .task(id:permitted ? "open-" + version : "hidden") { await refresh() }
        .onChange(of:permitted) { if !permitted { cancel(); packs = []; pickedFile = nil } }
        .onChange(of:context) { if let choice,choice.context != context { cancel() } }
        .onChange(of:editing) { if let proposal,proposal.context != editing { cancel() } }
        .onChange(of:phase) {
            if phase != .active,proposal != nil || choice != nil { cancel() }
            if phase == .active { importIfReady() }
            if phase == .background { cancel(); pickedFile = nil }
        }
        .onDisappear { cancel(); pickedFile = nil }
    }
}
