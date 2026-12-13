// GPL-3.0 · AicuScreen, AicuConsentPolicy, AicuNavigationPolicy and AicuViewModel
import SwiftUI

struct AicuPage: View {
    @AppStorage("aicuConsent") private var consent = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var close
    @State private var delay = 5
    @State private var draft: AicuQuery
    @State private var selected: AicuQuery?
    @State private var result: AicuResults?
    @State private var page = 1
    @State private var work: Task<Void,Never>?
    @State private var attempt = UUID()
    @State private var error: String?
    @State private var ahead: Int?
    @State private var trending: [Wire] = []
    @State private var cooldown = Date.distantPast
    @State private var blocked = false
    init(initial: Int? = nil) { _draft = State(initialValue:AicuQuery(uid:initial.map(String.init) ?? "")) }

    var body: some View {
        Group {
            if consent == 1 { searchPage } else { notice }
        }
        .navigationTitle("Aicu 公开记录").navigationBarTitleDisplayMode(.inline)
        .onDisappear { stop() }
    }

    private var notice: some View {
        List {
            Section {
                Label("使用前请阅读",systemImage:"hand.raised.fill").font(.headline)
                Text("数据由第三方 Aicu 提供，可能不完整、过时或有误。结果仅供参考。")
                Text("查询时会把目标 UID 和筛选条件发送给 Aicu。不会发送你的哔哩哔哩账号凭据。热搜也由 Aicu 提供。")
                Text("请勿用于骚扰、披露私人信息或其他侵害权益的行为。服务可能排队、限流或暂停。")
            }
            Section {
                Button(delay > 0 ? "阅读后继续（\(delay) 秒）" : "同意并继续") { consent = 1 }.disabled(delay > 0)
                Button("返回",role:.cancel) { close() }
            }
        }.task(id:phase) {
            guard phase == .active else { return }
            while delay > 0 {
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
                guard !Task.isCancelled, phase == .active else { return }
                delay -= 1
            }
        }
    }

    private var searchPage: some View {
        List {
            Section {
                Picker("记录类型",selection:$draft.category) {
                    ForEach(AicuQuery.Category.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                TextField("目标 UID",text:$draft.uid).keyboardType(.numberPad)
                TextField("筛选关键词（可选）",text:$draft.keyword).autocorrectionDisabled()
                if draft.category == .replies {
                    Picker("层级",selection:$draft.mode) {
                        Text("全部").tag(0); Text("一级评论").tag(1); Text("二级回复").tag(2)
                    }
                }
                Toggle("限定日期",isOn:$draft.dates)
                if draft.dates {
                    DatePicker("起始日期",selection:$draft.start,displayedComponents:.date)
                    DatePicker("结束日期",selection:$draft.end,displayedComponents:.date)
                }
            }.disabled(work != nil)
            Section {
                if work != nil {
                    HStack {
                        ProgressView()
                        Text(ahead.map { "正在排队，前面还有 \($0) 人" } ?? "正在请求 Aicu")
                        Spacer()
                        Button("取消") { stop() }
                    }
                } else {
                    Button("向 Aicu 查询") { run(draft,1) }.disabled(draft.uid.trimmed.isEmpty || blocked)
                    if trending.isEmpty { Button("加载 Aicu 热搜") { run(nil,1) }.disabled(blocked) }
                }
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                if blocked { Text("可在 \(cooldown.formatted(date:.omitted,time:.standard)) 后重试").font(.caption) }
            } footer: { Text("仅主动查询时向第三方发送 UID 与筛选条件。") }
            if !trending.isEmpty && result == nil {
                Section("Aicu 热搜 · 点选填入 UID") {
                    ForEach(trending.indices,id:\.self) { idx in
                        let person = trending[idx]
                        Button { draft.uid = person["uid"].text } label: {
                            LabeledContent(person["display_name"].text, value:person["uid"].text)
                        }
                    }
                }.disabled(work != nil)
            }
            if let result, let selected {
                Section {
                    if result.rows.isEmpty { Text("没有匹配的公开记录").foregroundStyle(.secondary) }
                    ForEach(result.rows.indices,id:\.self) { n in
                        let record = result.rows[n]
                        if record.canOpen {
                            if let anchor = CommentAnchor(aicu:record,category:selected.category) {
                                NavigationLink {
                                    LocatedDiscussion(anchor:anchor)
                                        .toolbar { NavigationLink("原内容") { AicuDestination(entry:record) } }
                                } label: { row(record) }
                            } else {
                                NavigationLink { AicuDestination(entry:record) } label: { row(record) }
                            }
                        } else { row(record) }
                    }
                } header: {
                    Text("UID \(selected.uid) · \(selected.category.rawValue) · " + (result.total.map { "共 \($0) 条" } ?? "第 \(page) 页"))
                }
                Section {
                    HStack {
                        Button("上一页") { run(selected,page-1) }.disabled(page == 1)
                        Spacer(); Text("第 \(page) 页"); Spacer()
                        Button("下一页") { run(selected,page+1) }.disabled(result.ended)
                    }.buttonStyle(.borderless).disabled(blocked || work != nil || selected != draft)
                }
            }
            Section {
                Button("撤回同意并清空本页",role:.destructive) {
                    stop(); draft = AicuQuery(); selected = nil; result = nil; error = nil
                    delay = 5; trending = []; consent = 0
                }
            }
        }.scrollDismissesKeyboard(.interactively)
            .task(id:cooldown) {
                let remaining = cooldown.timeIntervalSinceNow
                if remaining > 0 { do { try await Task.sleep(for:.seconds(remaining)) } catch { return } }
                blocked = false
            }
    }

    private func row(_ record:AicuEntry) -> some View {
        VStack(alignment:.leading,spacing:5) {
            if !record.room.isEmpty { Text(record.room).font(.caption).foregroundStyle(.tint) }
            Text(record.text).font(.body)
            HStack {
                if record.time > 0 {
                    Text(Date(timeIntervalSince1970:Double(record.time)).formatted(date:.abbreviated,time:.shortened))
                }
                if let second = record.progress { Text(Format.clock(second)) }
                if !record.host.isEmpty { Text(record.host) }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func stop() { attempt = UUID(); work?.cancel(); work = nil; ahead = nil }
    private func run(_ query:AicuQuery?, _ number:Int) {
        guard consent == 1, !blocked, work == nil else { return }
        error = nil
        let token = UUID()
        attempt = token
        work = Task {
            defer { if attempt == token { work = nil; ahead = nil } }
            do {
                if let query {
                    let items = try await Aicu.search(query,page:number) { if attempt == token { ahead = $0 } }
                    guard !Task.isCancelled, attempt == token else { return }
                    selected = query; result = items; page = number
                } else {
                    let hot = try await Aicu.trending()
                    guard !Task.isCancelled, attempt == token else { return }
                    trending = hot; result = nil; selected = nil
                    if hot.isEmpty { error = "暂无热搜" }
                }
            } catch {
                guard !Task.isCancelled, attempt == token else { return }
                if let limit = error as? AicuLimit { blocked = true; cooldown = Date.now.addingTimeInterval(Double(limit.seconds)) }
                self.error = error.localizedDescription
            }
        }
    }
}

private struct AicuDestination: View {
    let entry: AicuEntry
    @State private var media: Media?
    @State private var update: Update?
    @State private var problem: String?
    var body: some View {
        Group {
            if let media { Detail(item:media,jump:entry.progress) }
            else if let update { PostDetail(item:update) }
            else if let id = entry.source, entry.type == 12 { ArticlePage(id:id) }
            else if let problem { ContentUnavailableView(problem,systemImage:"exclamationmark.triangle") }
            else { ProgressView("打开原内容") }
        }.task {
            guard let id = entry.source, entry.type != 12, media == nil, update == nil else { return }
            do {
                if entry.type == 17 { update = try await Service.shared.dynamic(String(id)); return }
                if entry.type == -1 {
                    media = Media(Wire(["roomid":id,"title":entry.room,"uname":entry.host]),kind:.live)
                } else if entry.type == 1 {
                    media = Media(try await Service.shared.request(.getVideoInfo,["aid":String(id)]))
                }
                if media == nil { problem = "原内容不可用" }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
