// GPL-3.0 · BiliPai HistoryScreen, HistoryDeletePolicy and PersonalRecapPolicy.
import SwiftUI

struct History: View {
    @Environment(Library.self) private var library
    @State private var online = false
    @State private var page = CursorPage<Media>()
    @State private var filter = ""
    @State private var deleting: Media?
    @State private var message: String?
    private var rows: [Media] {
        (online ? page.items : library.history).filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) || $0.name.localizedCaseInsensitiveContains(filter) }
    }
    var body: some View {
        NavigationStack {
            List {
                Picker("历史记录来源", selection: $online) {
                    Text("本机").tag(false); Text("云端").tag(true)
                }.pickerStyle(.segmented).listRowBackground(Color.clear).listRowSeparator(.hidden)
                if online && library.account == nil { LoginPrompt() }
                else {
                    ForEach(rows, id: \.key) { item in
                        VideoCard(item: item, compact: true)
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
                        guard let me = library.account else { return }
                        Task {
                            do {
                                _ = try await Service.shared.owned(.deleteHistoryItem,["kid":"archive_\(item.aid)"],user:me.id)
                                page.items.removeAll { $0.id == item.id }
                            } catch { message = error.localizedDescription }
                        }
                    }
                }
        }
    }
    private func load(_ reset: Bool) async {
        guard online, library.account != nil else { return }
        await page.fetch(reset) { cursor in
            var params = cursor
            params["ps"] = "30"; params["type"] = "archive"
            return try await VideoReport.page(Service.shared.request(.getHistoryList,params))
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
                guard let me = library.account, let saved = current else { return }
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        _ = try await Service.shared.owned(.setHistoryShadow,["switch":String(!saved)],user:me.id)
                        current = !saved; message = nil
                    } catch { message = error.localizedDescription }
                }
            }
        }
    }
    private func read() async {
        do { current = try await Service.shared.request(.getHistoryShadow).yes; message = nil }
        catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
}
