// GPL-3.0 · BiliPai SettingsShareScreen, WebDavBackupScreen, SpacePrivacySettingsScreen.
import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import Photos

struct SpacePrivacy: View {
    let mid: Int
    @State private var initial: [String:Bool] = [:]
    @State private var draft: [String:Bool] = [:]
    @State private var busy = false
    @State private var confirm = false
    @State private var message: String?
    private var changes: [String:String] { PrivacyFields.changed(draft,original:initial) }
    var body: some View {
        Form {
            if busy { ProgressView() }
            Section("空间公开范围") {
                ForEach(Pai.privacy,id:\.0) { key,title,_ in
                    if initial[key] != nil {
                        Toggle(title,isOn:Binding(get: { draft[key] ?? false },set:{ draft[key] = $0 }))
                    }
                }
                if !busy && initial.isEmpty { Button("重试加载") { Task { await load() } } }
            }
            Button("保存 \(changes.count) 项更改") { confirm = true }.disabled(changes.isEmpty)
        }.navigationTitle("空间隐私").disabled(busy).task { await load() }.problem($message)
            .confirmationDialog("将更改同步到哔哩哔哩账号？",isPresented:$confirm) {
                Button("保存更改") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            _ = try await Service.shared.owned(.updateSpacePrivacy,changes,user:mid)
                            initial = draft; message = "已保存空间隐私"
                        } catch { message = error.localizedDescription }
                    }
                }
            }
    }
    private func load() async {
        busy = true; defer { busy = false }
        do {
            let data = try await Service.shared.request(.getSpacePrivacy,["mid":String(mid)])
            initial = PrivacyFields.read(data["privacy"]); draft = initial
        } catch { message = error.localizedDescription }
    }
}
struct NavigationPreferences: View {
    @AppStorage("tabActivity") private var activity = true
    @AppStorage("tabHistory") private var history = true
    @AppStorage("tabListen") private var listen = true
    @AppStorage("shrinkTab") private var shrink = true
    @AppStorage("reduceMotion") private var reduce = false
    var body: some View {
        Form {
            Section("底部标签") {
                Toggle("动态",isOn:$activity); Toggle("历史",isOn:$history); Toggle("听视频",isOn:$listen)
            }
            Section("动效") {
                Toggle("滚动时收起底栏",isOn:$shrink)
                Toggle("减少应用内动画",isOn:$reduce)
            }
            Text("首页、我的和搜索始终显示。从视频切换至听视频时会重新显示听视频标签。").font(.footnote)
        }.navigationTitle("底栏与动画")
    }
}
struct PermissionPage: View {
    @Environment(\.openURL) private var open
    @Environment(\.scenePhase) private var phase
    @State private var camera = "未请求"
    @State private var addPhotos = "未请求"
    var body: some View {
        Form {
            Section {
                LabeledContent("相机",value:camera)
                LabeledContent("仅添加照片",value:addPhotos)
                Button("打开系统设置") {
                    if let url = URL(string:UIApplication.openSettingsURLString) { open(url) }
                }
            } footer: { Text("相机仅在主动扫码时使用。主动保存本次登录码时会请求添加照片。设备间发送登录前需验证本机身份。文件访问仅限你选择的文件。") }
        }.navigationTitle("系统权限").task(id:phase) {
            switch PHPhotoLibrary.authorizationStatus(for:.addOnly) {
            case .authorized,.limited: addPhotos = "已允许"
            case .denied,.restricted: addPhotos = "不可用"
            default: addPhotos = "未请求"
            }
            switch AVCaptureDevice.authorizationStatus(for:.video) {
            case .authorized: camera = "已允许"
            case .denied,.restricted: camera = "不可用"
            default: camera = "未请求"
            }
        }
    }
}
struct UserGuide: View {
    var body: some View {
        List {
            Section("开始使用") {
                Label("在首页用双指缩放调整每行卡片数。点击方格按钮浏览分区、每周必看和直播。",systemImage:"square.grid.2x2")
                Label("点击首页左上角登录。短信和密码需本人完成安全验证，多账号可在「我的」中切换。",systemImage:"person.crop.circle")
                Label("长按视频卡片可加入听视频队列。播放器菜单可设置画质、弹幕、字幕和定时关闭。",systemImage:"headphones")
                Label("在「历史」里切换本机或云端。播放进度同步需要在隐私设置中开启。",systemImage:"clock")
            }
            Section("数据安全") {
                Text("请勿向他人发送 Cookie、验证码或设备传输码。应用设置备份不包含账号和私信。")
                Text("这是独立的 iOS 移植，部分功能以哔哩哔哩服务端的支持情况为准。")
            }
        }.navigationTitle("使用指南")
    }
}
private struct ProfileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var bytes: Data
    init(_ data:Data) { bytes = data }
    init(configuration:ReadConfiguration) throws { bytes = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:bytes) }
}
private struct ImportPreview: View {
    @Binding var values: [String:Any]
    @Binding var message: String?
    @State private var confirm = false
    var body: some View {
        if !values.isEmpty {
            Section("可导入的 \(values.count) 项设置") {
                ForEach(values.keys.sorted(),id:\.self) { key in
                    LabeledContent(key,value:values[key].map { String(describing:$0) } ?? "")
                }
                Button("应用所列设置") { confirm = true }
                Button("放弃导入",role:.cancel) { values.removeAll() }
            }.confirmationDialog("替换本机对应设置？",isPresented:$confirm) {
                Button("确认导入") { ConfigProfile.apply(values); values.removeAll(); message = "导入完成" }
            }
        }
    }
}
struct SettingsArchive: View {
    @State private var document: ProfileDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var values: [String:Any] = [:]
    @State private var message: String?
    var body: some View {
        Form {
            Section {
                Button("导出 JSON 配置") {
                    do { document = ProfileDocument(try ConfigProfile.make()); exporting = true }
                    catch { message = error.localizedDescription }
                }
                Button("选择配置文件") { importing = true }
            } footer: { Text("仅分享 iOS 外观、播放、导航与弹幕样式设置。不导出账号、历史、屏蔽词和私信。") }
            ImportPreview(values:$values,message:$message)
        }.navigationTitle("配置分享").problem($message)
            .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"BiliPai-iOS-settings") { result in
                if case .failure(let error) = result { message = error.localizedDescription }
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
                values = [:]
                do {
                    let url = try result.get(), access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom:url)
                    defer { try? file.close() }
                    values = try ConfigProfile.inspect(file.read(upToCount:128001) ?? Data())
                } catch { message = error.localizedDescription }
            }
    }
}
struct CloudArchive: View {
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var busy = false
    @State private var message: String?
    @State private var confirm = false
    @State private var values: [String:Any] = [:]
    @State private var versions:[WebDavBackupEntry] = []
    var body: some View {
        Form {
            Section {
                TextField("HTTPS WebDAV 目录",text:$address).keyboardType(.URL)
                TextField("用户名",text:$user)
                SecureField("应用密码",text:$password)
            } footer: { Text("凭据仅用于本页的请求。每次上传都会在 BiliPai/backups 下写入一个时间戳快照，默认保留最近 7 份 iOS 配置（JSON），不会清理 Android 备份。") }
            Section {
                Button("测试连接") { submit("test") }
                Button("上传当前配置") { confirm = true }
                Button("下载并预览") { submit("GET") }
                if busy { ProgressView() }
            }
            Section {
                Button("刷新列表") { Task { await loadVersions() } }
                ForEach(versions,id:\.fileName) { entry in
                    Button { restore(entry) } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(entry.fileName).font(.footnote).lineLimit(1)
                            Text(WebDav.size(entry.sizeBytes) + " · " +
                                 Date(timeIntervalSince1970:entry.lastModified/1000)
                                    .formatted(date:.numeric,time:.shortened))
                                .font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.buttonStyle(.plain)
                     .swipeActions { Button("删除",role:.destructive) { remove(entry) } }
                }
                if versions.isEmpty {
                    Text("还没有可恢复的版本").font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("远端版本") } footer: { Text("点一行预览该版本，左滑删除。预览确认后再应用。") }
            ImportPreview(values:$values,message:$message)
        }.navigationTitle("WebDAV 备份").disabled(busy).problem($message)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .confirmationDialog("上传配置并清理超出最近 7 份的 iOS 配置快照？",isPresented:$confirm) {
                Button("确认上传") { submit("PUT") }
            }.onDisappear { password = "" }
    }
    private func submit(_ action:String) {
        guard !busy else { return }
        values = [:]; busy = true
        Task {
            defer { busy = false }
            do {
                let client = try DAV(address:address,username:user,password:password)
                if action == "PUT" {
                    message = "已上传 " + (try await client.upload(try ConfigProfile.make()))
                } else if action == "GET" {
                    values = try ConfigProfile.inspect(try await client.latestSettings())
                } else {
                    _ = try await client.perform("test")
                    message = "连接成功"
                }
                versions = try await client.list()
            } catch { message = error.localizedDescription }
        }
    }
    private func loadVersions() async {
        do {
            let client = try DAV(address:address,username:user,password:password)
            versions = try await client.list()
        } catch { message = error.localizedDescription }
    }
    private func restore(_ entry:WebDavBackupEntry) {
        guard !busy else { return }
        values = [:]; busy = true
        Task {
            defer { busy = false }
            do {
                let client = try DAV(address:address,username:user,password:password)
                values = try ConfigProfile.inspect(try await client.fetch(entry))
            } catch { message = error.localizedDescription }
        }
    }
    private func remove(_ entry:WebDavBackupEntry) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let client = try DAV(address:address,username:user,password:password)
                try await client.delete(entry)
                versions.removeAll { $0.fileName == entry.fileName }
            } catch { message = error.localizedDescription }
        }
    }
}
