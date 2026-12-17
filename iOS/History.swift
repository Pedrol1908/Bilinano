// GPL-3.0 · BiliPai HistoryScreen, HistoryDeletePolicy and PersonalRecapPolicy.
import SwiftUI

struct History: View {
    @Environment(Library.self) private var library
    @State private var online = false
    @AppStorage("privateMode") private var privateMode = false
    @State private var page = CursorPage<Media>()
    @State private var filter = ""
    @State private var content = HistoryContentFilter.all
    @State private var deleting: Media?
    @State private var message: String?
    private var rows: [Media] {
        let source = (online ? page.items : library.history).filter {
            filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.name.localizedCaseInsensitiveContains(filter)
        }
        return HistoryFilter.apply(source, filter: content)
    }
    var body: some View {
        NavigationStack {
            List {
                Picker("历史记录来源", selection: $online) {
                    Text("本机").tag(false); Text("云端").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowSeparator(.hidden)
                Picker("内容", selection: $content) {
                    ForEach(HistoryContentFilter.allCases, id: \.self) { value in
                        Text(value.label).tag(value)
                    }
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowSeparator(.hidden)
                if online && content != .all && content != .video {
                    Text("云端历史按视频取回，切到“本机”才能按番剧、直播或专栏筛选。")
                        .font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                if !online,!privateMode,filter.isEmpty,content == .all || content == .video,
                   library.videoQueue.lineup.count > 1,let current = library.videoQueue.current {
                    NavigationLink {
                        Detail(item:current)
                    } label: {
                        Label {
                            VStack(alignment:.leading,spacing:4) {
                                Text("继续待播队列").font(.subheadline.weight(.medium))
                                Text(current.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } icon: { Image(systemName:"text.line.first.and.arrowtriangle.forward") }
                    }.accessibilityIdentifier("history-continue-queue")
                }
                if library.historyScope.separate,let profile = library.historyUser {
                    Label("观看历史 · " + profile.name,systemImage:"person.crop.circle").font(.footnote)
                }
                if online && library.account == nil { LoginPrompt() }
                else {
                    ForEach(rows, id: \.key) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            VideoCard(item: item, compact: true)
                            Text(ProgressDisplayPolicy.historyLabel(item.progress, duration: item.duration))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                            .listRowBackground(Color.clear).listRowSeparator(.hidden)
                            .swipeActions {
                                if !online { Button("移除", role: .destructive) { library.removeHistory(item) } }
                                else if item.aid > 0 { Button("从云端删除",role:.destructive) { deleting = item } }
                            }
                    }
                    if online { CursorFooter(page:page, empty:"暂无观看记录", load:load) }
                    else if rows.isEmpty { Empty("暂无观看记录","clock") }
                }
            }.listStyle(.plain).background(Color.canvas)
                .navigationTitle("历史").destinations()
                .searchable(text: $filter,prompt:"在已加载的记录中搜索")
                .toolbar { NavigationLink { Recap() } label: { Label("个人回顾",systemImage:"chart.bar.xaxis") } }
                .refreshable { await load(true) }
                .task(id: online) { await load(true) }
                .problem($message)
                .confirmationDialog("从哔哩哔哩云端删除这条观看记录？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),presenting:deleting) { item in
                    Button("从云端删除",role:.destructive) {
                        let scope = library.historyScope
                        guard scope.primary > 0 else { return }
                        Task {
                            do {
                                _ = try await Service.shared.historyCall(.delete,["kid":"archive_\(item.aid)"],scope:scope)
                                guard scope == library.historyScope else { return }
                                page.items.removeAll { $0.id == item.id }
                            } catch { message = error.localizedDescription }
                        }
                    }
                }
        }
    }
    private func load(_ reset: Bool) async {
        guard online, library.account != nil else { return }
        let scope = library.historyScope
        await page.fetch(reset) { cursor in
            var params = cursor
            params["ps"] = "30"; params["type"] = "archive"
            return try await VideoReport.page(Service.shared.historyCall(.list,params,scope:scope))
        }
    }
}

private struct Recap: View {
    @Environment(Library.self) private var library
    @State private var days = 7
    var body: some View {
        let recap = WatchRecap(library.history,days:days)
        List {
            Picker("时间范围",selection:$days) {
                Text("近 7 天").tag(7); Text("近 30 天").tag(30); Text("全部").tag(0)
            }.pickerStyle(.segmented)
            Section {
                LabeledContent("视频与分集",value:String(recap.count))
                LabeledContent("已看完",value:String(recap.completed))
                LabeledContent("进度时长合计",value:Format.clock(recap.seconds))
            } footer: { Text("按本机最多 400 条视频与分集的最近播放进度估算，重复观看不会累加。") }
            Section("常看的 UP 主") {
                ForEach(recap.creators.prefix(30),id:\.name) { row in
                    VStack(alignment:.leading) {
                        LabeledContent(row.name,value:"\(row.count) 个")
                        ProgressView(value:Double(row.count),total:Double(recap.creators.first?.count ?? 1))
                    }.padding(.vertical,3)
                }
            }
        }.navigationTitle("个人回顾")
    }
}
struct CloudPause: View {
    @Environment(Library.self) private var library
    @State private var current: Bool?
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        Group {
            if let current {
                Toggle("暂停账号云端历史",isOn: Binding(get: { current },set: { _ in confirm = true }))
                    .disabled(busy)
            } else if message != nil { Button("重试查询云端历史开关") { Task { await read() } } }
            if let message { Text(message).foregroundStyle(.secondary).font(.caption) }
        }.task { await read() }
        .confirmationDialog("此项会影响使用该账号的其他设备",isPresented:$confirm) {
            Button(current == true ? "恢复云端记录" : "暂停云端记录") {
                guard library.account != nil,let saved = current else { return }
                let scope = library.historyScope
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        _ = try await Service.shared.historyCall(.pause,["switch":String(!saved)],scope:scope)
                        guard scope == library.historyScope else { return }
                        current = !saved; message = nil
                    } catch { message = error.localizedDescription }
                }
            }
        }
    }
    private func read() async {
        do { current = try await Service.shared.historyCall(.shadow,scope:library.historyScope).yes; message = nil }
        catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}

struct HistoryAccountPicker:View {
    @Environment(Library.self) private var library
    @AppStorage("syncHistory") private var syncing = false
    @AppStorage("privateMode") private var privateMode = false
    @State private var users = [Account]()
    @State private var choosing:Account?
    @State private var message:String?
    @State private var saving = false
    var body:some View {
        List {
            Section {
                ForEach(users,id:\.id) { user in
                    Button {
                        if user.id != library.historyScope.history { choosing = user }
                    } label: {
                        HStack(spacing:12) {
                            Cover(user.face,symbol:"person").frame(width:44,height:44).clipShape(.circle)
                            VStack(alignment:.leading) {
                                Text(user.name).foregroundStyle(.primary)
                                Text(user.id == library.account?.id ? "当前播放账号" : "UID \(user.id)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if user.id == library.historyScope.history {
                                Image(systemName:"checkmark").accessibilityLabel("已选")
                            }
                        }
                    }.disabled(saving)
                }
            } footer: {
                Text("仅影响观看进度、本机与云端历史、个人回顾和云端记录开关。播放权限、评论、收藏、笔记和搜索仍归当前登录账号。选择其他账号前，请先在账号管理中登录。")
            }
            if saving { ProgressView() }
        }.navigationTitle("观看历史账号")
        .task(id:library.account?.id) {
            do { users = try await Service.shared.accounts() }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
        .confirmationDialog("切换观看历史账号？",isPresented:Binding(get:{ choosing != nil },set:{ if !$0 { choosing = nil } }),presenting:choosing) { user in
            Button("使用「\(user.name)」") {
                saving = true
                Task {
                    defer { saving = false }
                    do { try await library.chooseHistory(user) }
                    catch { message = error.localizedDescription }
                }
            }
        } message: { _ in
            Text("切换会停止原播放。不会合并两个账号的历史。" + (syncing && !privateMode ? "已开启云端同步，以后的观看进度将上报到所选账号。" : "开启云端同步后，播放进度将上报到所选账号。"))
        }
        .problem($message)
    }
}
