// GPL-3.0 · LoginViewModel QR polling, history, watch later and offline lists.
import SwiftUI
import CoreImage.CIFilterBuiltins

struct QRLogin: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var qr: UIImage?
    @State private var state = "正在生成二维码"
    @State private var retry = 0
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("使用哔哩哔哩 App 扫码").font(.headline)
                Group {
                    if let qr { Image(uiImage: qr).interpolation(.none).resizable().scaledToFit() }
                    else if state == "正在生成二维码" { ProgressView() }
                    else { Image(systemName: "qrcode").font(.largeTitle).foregroundStyle(.gray) }
                }.frame(width: 212,height: 212).padding(18).background(.white, in: .rect(cornerRadius: 20))
                Text(state).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("刷新二维码") { retry += 1 }.buttonStyle(.bordered)
                Text("请在另一台设备上确认登录。会话凭据保存在本机钥匙串中。")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(24)
            .navigationTitle("扫码登录").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { close() } }
        }.task(id: retry) {
            qr = nil
            state = "正在生成二维码"
            do {
                let ticket = try await Service.shared.request(.generateQrCode)
                let key = ticket["qrcode_key"].text
                let url = ticket["url"].text
                guard !key.isEmpty, !url.isEmpty else { throw Failure("生成二维码失败") }
                let generator = CIFilter.qrCodeGenerator()
                generator.message = Data(url.utf8)
                guard let output = generator.outputImage?.transformed(by: .init(scaleX: 9, y: 9)),
                      let image = CIContext().createCGImage(output, from: output.extent) else { throw Failure("生成二维码失败") }
                qr = UIImage(cgImage: image)
                state = "等待扫码"
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(2))
                    let scan = try await Service.shared.poll(key)
                    switch scan {
                    case .waiting: state = "等待扫码"
                    case .confirm: state = "已扫码，请在哔哩哔哩 App 确认"
                    case .authorized(let user):
                        library.select(user)
                        close()
                        return
                    }
                }
            } catch { if !Task.isCancelled { qr = nil; state = error.localizedDescription } }
        }
    }
}

struct History: View {
    @Environment(Library.self) private var library
    @State private var online = false
    @State private var items: [Media] = []
    @State private var message: String?
    @State private var loading = false
    @State private var filter = ""
    private var rows: [Media] {
        (online ? items : library.history).filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.name.localizedCaseInsensitiveContains(filter) }
    }
    var body: some View {
        NavigationStack {
            List {
                Picker("历史记录来源", selection: $online) {
                    Text("本机").tag(false)
                    Text("云端").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowSeparator(.hidden)
                if online && library.account == nil { LoginPrompt() }
                else if loading { ProgressView().frame(maxWidth: .infinity) }
                else if online, let message { Empty(message) { Task { await refresh() } } }
                else if rows.isEmpty { Empty("暂无观看记录", "clock") }
                else {
                    ForEach(rows, id: \.key) { item in
                        VideoCard(item: item, compact: true)
                            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .swipeActions {
                                if !online { Button("移除", role: .destructive) { library.removeHistory(item) } }
                            }
                    }
                }
            }
            .listStyle(.plain).background(Color.canvas)
            .navigationTitle("历史").destinations()
            .searchable(text: $filter, prompt: "搜索标题和 UP 主")
            .refreshable { await refresh() }
            .task(id: "\(online)-\(library.account?.id ?? 0)") { items = []; await refresh() }
        }
    }
    private func refresh() async {
        guard online, library.account != nil else { return }
        loading = true
        defer { loading = false }
        do {
            let rows = try await Service.shared.history()
            try Task.checkCancellation()
            items = rows
            message = nil
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}

struct Profile: View {
    @Environment(Library.self) private var library
    @State private var settings = false
    @State private var signOut = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Cover(library.account?.face ?? "", symbol: "person.fill").frame(width: 62, height: 62).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 6) {
                            Text(library.account?.name ?? "未登录").font(.title3.bold())
                            if let user = library.account {
                                Text("LV\(user.level)  ·  UID \(String(user.id))").font(.caption).foregroundStyle(.secondary)
                            } else { Button("扫码登录") { library.showLogin = true } }
                        }
                    }.padding(.vertical, 8)
                }
                Section {
                    NavigationLink { SavedList(mode: .later) } label: { Label("稍后再看", systemImage: "clock") }
                    NavigationLink { SavedList(mode: .favorites) } label: { Label("我的收藏", systemImage: "star") }
                    NavigationLink { AnimationIndex() } label: { Label("番剧", systemImage: "tv") }
                    NavigationLink { SavedList(mode: .offline) } label: { Label("离线缓存", systemImage: "arrow.down.circle") }
                    NavigationLink { SavedList(mode: .notes) } label: { Label("本机笔记", systemImage: "note.text") }
                }
                Section {
                    Button { settings = true } label: { Label("设置", systemImage: "gearshape") }
                    if library.account != nil {
                        Button("退出登录", role: .destructive) { signOut = true }
                    }
                }
            }
            .navigationTitle("我的")
            .destinations()
            .sheet(isPresented: $settings) { SettingsPage() }
            .confirmationDialog("退出当前账号？", isPresented: $signOut) {
                Button("退出登录", role: .destructive) { Task { await library.logout() } }
            }
        }
    }
}

struct AnimationIndex: View {
    @State private var page = Pages()
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148))]) {
                ForEach(page.items) { VideoCard(item: $0, aspect: 0.75) }
            }
            PagerFooter(page: page) { await load(false) }
        }
        .contentMargins(.horizontal, 12).background(Color.canvas).navigationTitle("番剧")
        .task { if page.items.isEmpty { await load(true) } }
        .refreshable { await load(true) }
    }
    private func load(_ reset: Bool) async {
        await page.fetch(reset: reset) { try await Service.shared.channel(.anime, index: $0) }
    }
}

struct SavedList: View {
    enum Mode: String { case later = "稍后再看", favorites = "我的收藏", offline = "离线缓存", notes = "本机笔记" }
    let mode: Mode
    @Environment(Library.self) private var library
    @State private var folders: [CollectionFolder] = []
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        List {
            if (mode == .later || mode == .favorites) && library.account == nil { LoginPrompt() }
            else if busy { ProgressView().frame(maxWidth: .infinity) }
            else if let message { Empty(message) { Task { await load() } } }
            else {
                switch mode {
                case .later:
                    if library.later.isEmpty { Empty("还没有稍后再看的视频", "clock") }
                    ForEach(library.later) { video in
                        VideoCard(item: video, compact: true, later: true)
                            .swipeActions {
                                Button("移除", role: .destructive) { Task { await library.setLater(video, add: false) } }
                            }
                    }
                case .favorites:
                    if folders.isEmpty { Empty("暂无收藏夹", "star") }
                    ForEach(folders) { folder in
                        NavigationLink { CatalogPage(folder: folder) } label: {
                            LabeledContent(folder.name, value: String(folder.count))
                        }
                    }
                case .offline:
                    if !library.downloading.isEmpty { ProgressView("正在缓存 \(library.downloading.count) 个视频") }
                    if library.stored.isEmpty && library.downloading.isEmpty { Empty("暂无离线视频", "arrow.down.circle") }
                    ForEach(library.stored) { video in
                        VStack(alignment: .leading) {
                            VideoCard(item: video.item, compact: true)
                            Text(ByteCountFormatter.string(fromByteCount: video.bytes, countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }.swipeActions { Button("删除", role: .destructive) { library.removeDownload(video) } }
                    }
                case .notes:
                    if library.notes.isEmpty { Empty("可在视频详情中添加时间点笔记", "note.text") }
                    ForEach(library.notes) { note in
                        NavigationLink { Detail(item: note.item, jump: note.second) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(note.item.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Text(Format.clock(note.second)).font(.caption.monospacedDigit()).foregroundStyle(.tint)
                                Text(note.text)
                            }
                        }.swipeActions { Button("删除", role: .destructive) { library.deleteNote(note) } }
                    }
                }
            }
        }
        .navigationTitle(mode.rawValue)
        .task(id: library.account?.id) { await load() }.refreshable { await load() }
    }
    private func load() async {
        guard let mid = library.account?.id else { return }
        busy = true; message = nil
        defer { busy = false }
        do {
            if mode == .later { try await library.refreshLater() }
            if mode == .favorites { folders = try await Service.shared.folders(mid: mid) }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}

struct SettingsPage: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @AppStorage("channels") private var channels = ""
    @AppStorage("glass") private var glass = true
    @AppStorage("style") private var style = 0
    @AppStorage("tint") private var tint = Pai.iOSSystemBlue
    @AppStorage("quality") private var quality = 80
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("remember") private var remember = true
    @AppStorage("danmaku") private var danmaku = true
    @AppStorage("opacity") private var opacity = 0.9
    @AppStorage("privateMode") private var privateMode = false
    @AppStorage("compactColumns") private var compact = 0
    @AppStorage("wideColumns") private var wide = 0
    @AppStorage("tallColumns") private var tall = 0
    @State private var clear = false
    @State private var license = false
    var body: some View {
        NavigationStack {
            Form {
                Section("外观设置") {
                    Toggle("液态玻璃", isOn: $glass)
                    Picker("主题模式", selection: $style) {
                        Text("跟随系统").tag(0); Text("浅色").tag(1); Text("深色").tag(2)
                    }
                    Picker("主题色", selection: $tint) {
                        Text("经典蓝").tag(Pai.iOSSystemBlue); Text("哔哩粉").tag(Pai.BiliPink); Text("紫色").tag(Pai.iOSPurple)
                    }
                    NavigationLink("首页频道") { ChannelSettings(saved: $channels) }
                    NavigationLink("首页列数") {
                        Form {
                            column("窄屏", $compact, 4)
                            column("宽屏竖向", $tall, 6)
                            column("宽屏横向", $wide, 7)
                            Text("也可以在首页双指缩放调整列数。").font(.footnote).foregroundStyle(.secondary)
                        }.navigationTitle("首页列数")
                    }
                }
                Section("播放") {
                    Picker("优先画质", selection: $quality) {
                        ForEach(Pai.quality.keys.sorted(by: >), id: \.self) { Text(Pai.quality[$0] ?? "").tag($0) }
                    }
                    Toggle("自动播放", isOn: $autoplay)
                    Toggle("记忆播放进度", isOn: $remember)
                    Toggle("显示弹幕", isOn: $danmaku)
                    if danmaku { HStack { Text("不透明度"); Slider(value: $opacity, in: 0.2...1) } }
                }
                Section("隐私") {
                    Toggle("暂停记录本机历史和搜索", isOn: $privateMode)
                    Button("清空本机历史和搜索", role: .destructive) { clear = true }
                        .confirmationDialog("清空当前账号的本机历史和搜索？", isPresented: $clear) {
                            Button("清空", role: .destructive) { library.clearHistory(); library.forget() }
                        }
                }
                Section("关于") {
                    LabeledContent("BiliPai for iOS", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    Link("BiliPai 上游源码", destination: URL(string: "https://github.com/jay3-yy/BiliPai/tree/" + Pai.revision)!)
                    Link("iOS 源码与问题反馈", destination: URL(string: "https://github.com/Pedrol1908/Bilinano")!)
                    Button("开源许可 · GPLv3") { license = true }
                    Text("非官方移植，与哔哩哔哩无隶属关系。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .toolbar { Button("完成") { close() } }
            .sheet(isPresented: $license) {
                ScrollView {
                    ForEach(["NOTICE.md", "LICENSE"], id: \.self) { file in
                        if let url = Bundle.main.url(forResource: file, withExtension: nil),
                           let text = try? String(contentsOf: url, encoding: .utf8) {
                            Text(text).font(.caption).textSelection(.enabled).padding()
                        }
                    }
                }.presentationDragIndicator(.visible)
            }
        }
    }
    private func column(_ title: String, _ binding: Binding<Int>, _ max: Int) -> some View {
        Picker(title, selection: binding) {
            Text("自动").tag(0)
            ForEach(1...max, id: \.self) { Text("\($0) 列").tag($0) }
        }
    }
}

private struct ChannelSettings: View {
    @Binding var saved: String
    private var list: [HomeSection] { HomeSection.resolve(saved) }
    var body: some View {
        List {
            Section("首页显示 · 最多 5 项") {
                ForEach(list) { entry in
                    Button {
                        apply(list.filter { $0 != entry })
                    } label: { Label(entry.label, systemImage: "minus.circle") }.disabled(list.count == 1)
                }.onMove { offsets, index in
                    var values = list
                    values.move(fromOffsets: offsets, toOffset: index)
                    apply(values)
                }
            }
            Section("可添加") {
                ForEach(HomeSection.allCases.filter { !list.contains($0) }) { entry in
                    Button { apply(list + [entry]) } label: { Label(entry.label, systemImage: "plus.circle") }.disabled(list.count >= 5)
                }
            }
            Button("恢复默认频道") { saved = "" }
        }.navigationTitle("首页频道").environment(\.editMode, .constant(.active))
    }
    private func apply(_ array: [HomeSection]) { saved = array.map(\.rawValue).joined(separator: ",") }
}
