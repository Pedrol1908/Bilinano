// GPL-3.0 · BpxVideoDetailSlots, BpxSheetBlocks. Local, opt-in handlers only.
import SwiftUI

struct BpxPanelVisit:Identifiable {
    let id = UUID()
    let video:VideoSummaryPolicy.Visit
    let script:BpxLocalTrack
    let revision:String
}

struct BpxDetailPanel:View {
    typealias Policy = BpxDocumentPolicy
    let visit:BpxPanelVisit
    let engine:Transport
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage(BpxLocalTrackStore.revisionKey) private var revision = ""
    @AppStorage("privateMode") private var privacy = false
    @State private var document:Policy.Document?
    @State private var failure:String?
    @State private var retry = 0
    @State private var missingCaptions = false

    private var current:Bool {
        !privacy && !library.privacy.locked && !library.showLogin && revision == visit.revision &&
            library.activeVideo === engine && engine.detailConfirmed && !engine.offline && !engine.live &&
            visit.video.owns(engine.source,seat:engine.seat.detail,scope:library.historyScope,loggedIn:library.account?.id)
    }
    private var title:String {
        if let document,!document.title.isEmpty { return document.title }
        return visit.script.panel?.name ?? visit.script.title
    }
    private func load() async {
        guard current,!Task.isCancelled,let panel = visit.script.panel else { return }
        failure = nil
        document = nil
        missingCaptions = false
        let item = visit.video.item
        let page = VideoSummaryPolicy.Part(item.cid,in:engine.parts.map(\.id))
        let length = Int(exactly:engine.surfaceDuration.rounded(.up)) ?? 0
        var input:[String:Any] = ["bvid":item.bv,"aid":item.aid,"cid":item.cid,"title":item.title,
                                 "desc":item.details,"durationSec":length > 0 ? length : item.duration,
                                 "ownerName":item.name,"ownerMid":item.mid,"page":page.index + 1]
        if panel.subtitles {
            // Exclude imported files, extension subtitles and account data.
            let session = engine.subtitles.identity
            if let track = engine.subtitles.tracks.first(where:{ track in
                guard let url = track.url,track.file == nil else { return false }
                return CaptionTrack.trusted(url)
            }) {
                var rows = engine.subtitles.rows(track)
                if rows.isEmpty { rows = (try? await Service.shared.captionLines(track)) ?? [] }
                guard current,!Task.isCancelled else { return }
                if session == engine.subtitles.identity,!rows.isEmpty { input["subtitles"] = Array(rows.prefix(320)) }
            }
            missingCaptions = input["subtitles"] == nil
        }
        guard current,!Task.isCancelled else { return }
        do {
            let result = try await ScriptRuntime.offlinePlayerTrack(visit.script,mount:.detail,
                                                                    input:input,budget:25)
            guard current,!Task.isCancelled else { return }
            guard let map = result.valueMap else { throw Failure("面板未返回有效内容。") }
            document = try Policy.decode(map)
        } catch {
            guard current,!Task.isCancelled else { return }
            failure = (error as? Failure)?.message ?? "无法打开此扩展的面板。"
        }
    }
    private func canSeek(_ time:Double) -> Bool {
        current && phase == .active && engine.surfaceSeekable && !engine.storySwitching &&
            !engine.controlsLocked && engine.storyPrompt == nil && time.isFinite && time >= 0 &&
            engine.surfaceDuration.isFinite && time < engine.surfaceDuration
    }
    @ViewBuilder private func entry(_ row:Policy.Row) -> some View {
        VStack(alignment:.leading,spacing:4) {
            if !row.title.isEmpty { Text(verbatim:row.title).fontWeight(.medium) }
            if !row.subtitle.isEmpty { Text(verbatim:row.subtitle).foregroundStyle(.secondary) }
            if !row.badge.isEmpty || !row.meta.isEmpty {
                Text(verbatim:[row.badge,row.meta].filter { !$0.isEmpty }.joined(separator:" · ")).font(.caption)
            }
        }
    }
    private func table(_ block:Policy.Block) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:10) {
                if !block.headers.isEmpty {
                    GridRow {
                        ForEach(block.headers.indices,id:\.self) { index in
                            Text(verbatim:block.headers[index]).fontWeight(.semibold).frame(maxWidth:210,alignment:.leading)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ForEach(block.rows) { row in
                    GridRow {
                        ForEach(row.cells.indices,id:\.self) { index in
                            Text(verbatim:row.cells[index]).frame(maxWidth:210,alignment:.leading)
                        }
                    }
                }
            }.font(.subheadline).textSelection(.enabled)
        }
    }
    @ViewBuilder private func blockContent(_ block:Policy.Block) -> some View {
        if !block.content.isEmpty {
            if block.type == "callout" {
                Label { Text(verbatim:block.content) } icon: { Image(systemName:"lightbulb") }
            } else if block.type == "notice" {
                Text(verbatim:block.content).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(verbatim:block.content).textSelection(.enabled)
            }
        }
        if block.type == "table" { table(block) }
        else {
            ForEach(block.rows) { row in
                if let time = row.seekSec,let second = Int(exactly:time.rounded(.down)) {
                    let route = engine.dlna.sessionID
                    Button {
                        guard canSeek(time),route == engine.dlna.sessionID else { return }
                        engine.surfaceSeek(time,session:route)
                        dismiss()
                    } label: {
                        HStack {
                            Label(VideoNote.stamp(second),systemImage:"play.circle")
                                .font(.subheadline.monospacedDigit())
                            entry(row).foregroundStyle(.primary)
                        }
                    }.disabled(!canSeek(time))
                } else { entry(row).textSelection(.enabled) }
            }
        }
    }
    var body:some View {
        NavigationStack {
            List {
                if current {
                    Section {
                        Label(visit.script.title,systemImage:"puzzlepiece.extension")
                        if missingCaptions { Text("没有读取到可用的公开视频字幕。").font(.footnote) }
                    } footer: { Text("此面板来自本机扩展。扩展不能访问网络，点击时间按钮可跳转到视频对应位置。") }
                    if let failure {
                        Text(failure).foregroundStyle(.secondary)
                        Button("重试") { retry += 1 }
                    } else if let document {
                        if document.blocks.isEmpty { Text("扩展没有提供可显示的内容。") }
                        ForEach(document.blocks) { block in
                            Section { blockContent(block) } header: {
                                if !block.title.isEmpty { Text(verbatim:block.title).textCase(nil) }
                            }
                        }
                    } else { ProgressView("读取面板中") }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .task(id:retry) { await load() }
        .onChange(of:current,initial:true) { if !current { document = nil; dismiss() } }
    }
}
