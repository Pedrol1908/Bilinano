// GPL-3.0 · JsonPluginManager and BiliPaiJsPluginInstallStore
import SwiftUI
import UniformTypeIdentifiers

struct BpxStudySettings:View {
    @AppStorage(BpxControl.Study.key) private var enabled = false
    @AppStorage(BpxControl.Study.skipKey) private var intro = 0
    @AppStorage(BpxControl.Study.rateKey) private var speed = 1.0
    @AppStorage("privateMode") private var privateMode = false
    var body:some View {
        Form {
            Section {
                Toggle("智能倍速与学习模式",isOn:$enabled)
                if privateMode { Label("无痕模式下暂停运行",systemImage:"eye.slash") }
            } footer: {
                Text("使用 BiliPai 自带的智能播放示例，在本机处理普通在线视频的播放事件。不会改变记住的常用倍速。")
            }
            Section {
                Stepper("学习倍速 \(speed.formatted())×",value:$speed,in:0.5...2.5,step:0.25)
                Stepper(intro == 0 ? "不跳过片头" : "片头结束于第 \(intro) 秒",value:$intro,in:0...120,step:5)
            } footer: {
                Text("开始或恢复播放时应用学习倍速，设为 1× 保留原速。每 5 秒检查一次进度，尚在片头时跳到指定秒数。")
            }.disabled(!enabled)
        }.navigationTitle("学习模式")
    }
}

struct PluginSettings: View {
    @Environment(Library.self) private var aiLibrary
    @AppStorage(CompanionChatPolicy.enabledKey) private var aiEnabled = false
    @AppStorage(BpxSummaryWindow.enabledKey) private var managedSummary = false
    @AppStorage("activeRules") private var enabled = ""
    @AppStorage(DanmakuPluginPolicy.hintKey) private var pluginHits = false
    @AppStorage("sakura") private var skin = false
    @AppStorage("hiddenGems") private var gems = false
    @AppStorage("gemsLimit") private var cap = 200000
    @AppStorage("commentRep") private var rep = false
    @AppStorage("bpxDescChapters") private var automaticChapters = false
    @AppStorage("bpxDescGap") private var chapterGap = 10
    @AppStorage("bpxDescCount") private var chapterMinimum = 2
    @AppStorage("bpxDescLabel") private var labelLimit = 22
    @State private var custom = PaiRules.custom
    @State private var scripts = LibraryFiles.read([PaiScript].self,name:"plugins.json") ?? []
    @State private var importing = false
    @State private var working = false
    @State private var preview:PaiScript?
    @State private var error:String?
    @State private var deleting:PaiScript?
    @State private var selectedSource:String?
    private var ids: Set<String> { Set(enabled.split(separator:",").map(String.init)) }
    private func toggle(_ key:String) -> Binding<Bool> {
        Binding(get:{ ids.contains(key) },set:{ active in
            var keys = ids
            if active { keys.insert(key) } else { keys.remove(key) }
            enabled = keys.sorted().joined(separator:",")
        })
    }
    private func rule(_ item:PaiRules) -> some View {
        Toggle(isOn:toggle(item.id)) {
            VStack(alignment:.leading,spacing:4) {
                Text(item.title)
                Text(item.description).foregroundStyle(.secondary).font(.caption)
            }
        }
    }
    var body: some View {
        Form {
            Section("内容过滤") {
                NavigationLink("内容过滤与规则备份") { ContentFilterSettings() }
                    .disabled(aiLibrary.privacy.locked)
                Toggle("显示弹幕过滤命中提示",isOn:$pluginHits)
            }
            Section {
                ForEach(PaiRules.builtins,id:\.id) { rule($0) }
            } header: { Text("上游规则") } footer: { Text("推荐流变化会立即生效。当前视频的弹幕会按新规则重新显示。") }
            Section {
                Toggle("BiliPai AI",isOn:$aiEnabled)
                Toggle("允许 BPX 提出字幕摘要请求",isOn:$managedSummary).disabled(!aiEnabled)
                NavigationLink("伴读模型") {
                    CompanionModelSettings(scope:aiLibrary.historyScope).id(aiLibrary.historyScope)
                }.disabled(aiLibrary.privacy.locked)
            } header: { Text("视频伴读") } footer: {
                Text("使用你配置的模型服务，可能产生费用。密钥保存在本机钥匙串，不随设置导出。只有手动获取模型、发送问题或确认单次字幕摘要时才联系服务商。关闭 BPX 摘要会取消正在生成的结果。")
            }
            Section("上游 BPX 食谱") {
                Toggle("霜樱光学主题",isOn:$skin)
                Toggle("冷门宝藏挖掘透镜",isOn:$gems)
                if gems {
                    Stepper("偏好播放量上限 \(Format.count(cap))",value:$cap,in:20000...1000000,step:20000)
                }
                Toggle("评论指路课代表置顶",isOn:$rep)
                Toggle("简介时间轴自动章节",isOn:$automaticChapters)
                if automaticChapters {
                    Stepper("最小章节间隔 \(chapterGap) 秒",value:$chapterGap,in:5...60,step:5)
                    Stepper("最少触发章节数 \(chapterMinimum) 段",value:$chapterMinimum,in:1...5)
                    Stepper("章节标题上限 \(labelLimit) 字",value:$labelLimit,in:10...40,step:2)
                    Text("下次播放时在本机识别简介中的时间点。与官方章节重叠的起点保留官方标题。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                NavigationLink("智能倍速与学习模式") { BpxStudySettings() }
                NavigationLink("视频书签与笔记") { VideoBookmarkSettings() }
                BpxCommentFormatterSetting()
                NavigationLink {
                    BpxLocalTrackSettings()
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text("本机播放器扩展")
                        Text("随手摘录、番剧资料百科与 BPX 查询授权")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    BpxMediaSettings().id(aiLibrary.historyScope)
                } label: {
                    VStack(alignment:.leading,spacing:4) {
                        Text("BPX 视频来源")
                        Text("离线点播示例、IPTV 直播模板与各入口的主机授权")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.disabled(aiLibrary.privacy.locked)
                NavigationLink("IPTV 播单与频道") {
                    IPTVLibraryView().id(aiLibrary.historyScope)
                }.disabled(aiLibrary.privacy.locked)
                NavigationLink("查看来源和许可") {
                    List(Pai.samples.keys.sorted(),id:\.self) { name in
                        NavigationLink(name) {
                            ScrollView { Text(Pai.samples[name] ?? "").font(.caption.monospaced()).textSelection(.enabled).padding() }
                                .navigationTitle(name)
                        }
                    }.navigationTitle("内置示例")
                }
            }
            installed
        }.navigationTitle("插件与规则")
            .onAppear { DanmakuPluginPolicy.migrateLegacy() }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json,.javaScript,.plainText]) { result in
                do {
                    let url = try result.get(), access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom:url)
                    defer { try? file.close() }
                    let bytes = try file.read(upToCount:524289) ?? Data()
                    guard bytes.count <= 524288,let text = String(data:bytes,encoding:.utf8) else { throw Failure("仅支持 512 KB 内的 UTF-8 插件") }
                    if url.pathExtension.lowercased() == "json" {
                        let item = try PaiRules(text)
                        guard !PaiRules.available.contains(where:{ $0.id == item.id }),custom.count < 32 else { throw Failure("规则重复或已达导入上限") }
                        custom.append(text); UserDefaults.standard.set(custom,forKey:"customFilters")
                    } else { selectedSource = text }
                } catch { self.error = error.localizedDescription }
            }
            .confirmationDialog("预览本机脚本？",isPresented:Binding(get:{ selectedSource != nil },set:{ if !$0 { selectedSource = nil } }),titleVisibility:.visible,presenting:selectedSource) { source in
                Button("在隔离环境读取清单") {
                    working = true
                    Task {
                        defer { working = false }
                        do { preview = try await ScriptRuntime.preview(source) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            } message: { _ in Text("预览会运行这份脚本。请只导入可信来源的 BiliPaiPlugin 脚本。") }
            .sheet(item:$preview) { item in
                NavigationStack {
                    Form {
                        Section {
                            Text(item.title).font(.title2)
                            Text(item.manifest["description"].text)
                            LabeledContent("标识",value:item.id)
                            LabeledContent("版本",value:item.manifest["version"].text)
                            LabeledContent("请求权限",value:item.permissions.joined(separator:"、").or("无"))
                        }
                        Section("模块") {
                            ForEach(item.options.indices,id:\.self) { Text(item.options[$0]["title"].text) }
                        }
                        Button("同意权限并安装") {
                            preview = nil
                            guard !scripts.contains(where:{ $0.id == item.id }),scripts.count < 24 else { error = "插件重复或已达上限"; return }
                            save(scripts + [item])
                        }
                    }.navigationTitle("确认安装").toolbar { Button("取消") { preview = nil } }
                }
            }
            .confirmationDialog("移除插件及其本地存储？",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),presenting:deleting) { item in
                Button("移除",role:.destructive) {
                    save(scripts.filter { $0.id != item.id })
                    if !scripts.contains(where: { $0.id == item.id }) {
                        UserDefaults.standard.removeObject(forKey:item.storeKey)
                        do { try ExternalMediaLibrary.update(aiLibrary.historyScope) { $0.remove(provider:item.storeKey) } }
                        catch { self.error = "已移除插件，未能清除当前账号的媒体记录" }
                    }
                }
            }
            .problem($error)
    }
    private var installed: some View {
        Section {
            if working { ProgressView("读取插件清单") }
            Button("从文件导入 JSON 规则或 JS 模块") { importing = true }.disabled(working)
            ForEach(custom.indices,id:\.self) { idx in
                if let item = try? PaiRules(custom[idx]) {
                    rule(item).swipeActions {
                        Button("删除",role:.destructive) {
                            toggle(item.id).wrappedValue = false
                            custom.remove(at:idx); UserDefaults.standard.set(custom,forKey:"customFilters")
                        }
                    }
                }
            }
            ForEach(scripts) { item in
                NavigationLink(item.title) {
                    List {
                        ForEach(item.options.indices,id:\.self) { idx in
                            NavigationLink(item.options[idx]["title"].text) { ScriptPage(script:item,module:item.options[idx]) }
                        }
                        Section("权限") { Text(item.permissions.joined(separator:"、").or("无")) }
                        NavigationLink("查看脚本") { ScrollView { Text(item.source).font(.caption.monospaced()).textSelection(.enabled).padding() } }
                    }.navigationTitle(item.title)
                }.swipeActions(allowsFullSwipe:false) { Button("移除",role:.destructive) { deleting = item } }
            }
        } header: { Text("本地安装") } footer: {
            Text("此处导入本地规则和 BiliPaiPlugin 内容模块。内容模块不能直接联网或读取登录信息，可按清单授权独立存储、弹幕和外部媒体播放。请在「本机播放器扩展」中安装 BPX 脚本，并单独管理详情面板的 HTTPS 查询授权。")
        }
    }
    private func save(_ next:[PaiScript]) {
        do { try LibraryFiles.write(next,name:"plugins.json"); scripts = next }
        catch { self.error = error.localizedDescription }
    }
}

struct GemsLens: View {
    let items:[Media]
    @Environment(Library.self) private var library
    @AppStorage("gemsLimit") private var cap = 200000
    @AppStorage("privateMode") private var hidden = false
    @State private var ranked:[Media] = []
    @State private var error:String?
    @State private var busy = true

    var body: some View {
        ScrollView {
            LazyVStack {
                if busy { ProgressView() }
                else if let error { Empty(error) }
                else if ranked.isEmpty { Empty("当前推荐暂无符合条件的内容") }
                ForEach(ranked) { item in VideoCard(item:item,compact:true) }
            }.padding(12)
        }.navigationTitle("冷门宝藏")
            .task {
                defer { busy = false }
                let rows = items.filter { $0.kind == .video }
                let input:[[String:Any]] = rows.map { row in
                    ["bvid":row.bv,"durationSec":row.duration,"playCount":row.views,"likeCount":Int(row.pluginFields?["stat.like"] ?? "") ?? 0]
                }
                let viewed = hidden ? [] : library.history.map(\.bv)
                do {
                    let response = try await ScriptRuntime.cookbook("hidden-gems-lens",handler:"rerankCandidates",
                        input:["candidates":input,"consumedBvids":viewed],settings:["maxPlayCount":cap])
                    ranked = response.list.compactMap { record in
                        guard var video = rows.first(where:{ $0.bv == record["bvid"].text }) else { return nil }
                        video.title = "[" + record["reasonBadge"].text + "] " + video.title
                        return video
                    }.distinct()
                } catch { self.error = error.localizedDescription }
            }
    }
}
