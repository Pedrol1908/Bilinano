// GPL-3.0 · SponsorBlockInsightSection and SponsorBlockInsightStore
import SwiftUI

actor SponsorInsightStore {
    static let shared = SponsorInsightStore()
    private func file(_ scope:HistoryScope) -> String { "sponsor-skips-\(scope.history).json" }
    func records(_ scope:HistoryScope) throws -> [SponsorInsight.Record] {
        let name = file(scope)
        guard FileManager.default.fileExists(atPath:LibraryFiles.folder.appendingPathComponent(name).path)
        else { return [] }
        guard let rows = LibraryFiles.read([SponsorInsight.Record].self,name:name) else {
            throw Failure("无法读取跳过记录，已保留原文件。")
        }
        return SponsorInsight.latest(rows)
    }
    func append(_ record:SponsorInsight.Record,to scope:HistoryScope) throws {
        let current = try records(scope)
        try LibraryFiles.write(SponsorInsight.latest([record] + current),name:file(scope))
    }
    func clear(_ scope:HistoryScope) throws {
        try LibraryFiles.write([SponsorInsight.Record](),name:file(scope))
    }
}

struct SponsorInsightView:View {
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privateMode = false
    @State private var data:[SponsorInsight.Record] = []
    @State private var loaded:HistoryScope?
    @State private var confirmation:HistoryScope?
    @State private var expanded = false
    @State private var problemText:String?
    @State private var clearing = false
    @State private var ticket = UUID()
    private var scope:HistoryScope? {
        guard !privateMode,!library.privacy.locked,phase == .active,
              library.historyScope.primary == (library.account?.id ?? 0) else { return nil }
        return library.historyScope
    }
    private func reload() async {
        let key = UUID()
        ticket = key
        guard let context = scope else {
            loaded = nil; data = []; confirmation = nil
            return
        }
        do {
            let rows = try await SponsorInsightStore.shared.records(context)
            guard !Task.isCancelled,ticket == key,scope == context else { return }
            loaded = context
            data = rows
        } catch {
            if scope == context,ticket == key { problemText = error.localizedDescription }
        }
    }
    private func clear(_ context:HistoryScope) {
        guard context == scope,!clearing else { return }
        clearing = true
        ticket = UUID()
        Task { @MainActor in
            defer { clearing = false }
            guard context == scope else { return }
            do {
                try await SponsorInsightStore.shared.clear(context)
                library.didClearSponsorInsights(context)
                if context == scope { data = []; expanded = false }
            } catch { if context == scope { problemText = error.localizedDescription } }
        }
    }
    @ViewBuilder private func record(_ item:SponsorInsight.Record) -> some View {
        DisclosureGroup {
            LabeledContent("UP 主",value:item.displayAuthor)
            LabeledContent("片段",value:item.category)
            LabeledContent("方式",value:item.trigger)
            LabeledContent("跳过区间",value:Format.clock(item.start/1000) + " – " + Format.clock(item.end/1000))
            LabeledContent("节省",value:SponsorInsight.duration(item.saved))
            LabeledContent("时间") { Text(Date(timeIntervalSince1970:Double(item.stamp)/1000),format:.dateTime) }
            if CacheJob.validBV(item.bv),let url = URL(string:"https://www.bilibili.com/video/" + item.bv) {
                Link("查看原视频",destination:url)
            }
        } label: {
            VStack(alignment:.leading,spacing:4) {
                Text(verbatim:item.displayTitle).lineLimit(2)
                Text(item.trigger + " · " + item.category + " · " + SponsorInsight.duration(item.saved))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func sections(_ stats:SponsorInsight.Summary,_ context:HistoryScope) -> some View {
        Section {
            LabeledContent("累计节省",value:SponsorInsight.duration(stats.total.saved))
            LabeledContent("今日节省",value:SponsorInsight.duration(stats.today.saved))
            LabeledContent("跳过片段",value:"\(stats.total.count) 次")
            LabeledContent("涉及 UP 主",value:"\(stats.authors) 位")
        } footer: {
            Text("按当前历史账号最近 100 次在线跳过统计。节省时间按片段长度计算。无痕模式和关闭记忆进度时不新增记录。")
        }
        Section("跳过趋势") {
            let maximum = max(1,stats.periods.map(\.count).max() ?? 0)
            ForEach(stats.periods) { stat in
                VStack(alignment:.leading,spacing:7) {
                    LabeledContent(stat.id,value:SponsorInsight.duration(stat.saved))
                    ProgressView(value:Double(stat.count),total:Double(maximum))
                    Text("\(stat.count) 次 · \(stat.videos) 个视频").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical,3)
            }
        }
        Section("最常跳过") {
            if let best = stats.topVideo {
                LabeledContent(best.row.displayTitle,value:"\(best.stat.count) 次")
            }
            if let best = stats.topAuthor {
                LabeledContent(best.row.displayAuthor,value:"\(best.stat.count) 次 · \(best.stat.videos) 个视频")
            }
        }
        Section {
            DisclosureGroup("最近跳过的片段（\(stats.recent.count)）",isExpanded:$expanded) {
                ForEach(stats.recent) { item in record(item) }
            }
            ShareLink(item:stats.share) { Label("分享统计",systemImage:"square.and.arrow.up") }
            Button("清空跳过记录",role:.destructive) { confirmation = context }.disabled(clearing)
        } footer: {
            Text("分享内容包含最常跳过的视频标题和 UP 主名称。")
        }
    }
    var body:some View {
        List {
            if let context = scope {
                if loaded != context { ProgressView("正在读取记录") }
                else if data.isEmpty { ContentUnavailableView("暂无跳过记录",systemImage:"forward.end") }
                else { sections(SponsorInsight.Summary(data),context) }
            } else { ContentUnavailableView("跳过记录已隐藏",systemImage:"eye.slash") }
        }
        .navigationTitle("跳过统计")
        .task(id:scope) { await reload() }
        .task(id:library.sponsorInsightRevision) { await reload() }
        .refreshable { await reload() }
        .confirmationDialog("清空当前历史账号的空降助手记录？",isPresented:Binding(
            get:{ confirmation != nil && confirmation == scope },set:{ if !$0 { confirmation = nil } }),
            titleVisibility:.visible,presenting:confirmation) { context in
            Button("清空跳过记录",role:.destructive) { clear(context) }
            Button("取消",role:.cancel) {}
        }.problem($problemText)
    }
}
