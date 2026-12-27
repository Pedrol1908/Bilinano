// GPL-3.0 · LocalSponsorStore management and per-UP fixed intro / outro
import SwiftUI
import UniformTypeIdentifiers

// SponsorSkipUI.SponsorSkipButton and VideoPlaybackViewModel.dismissSponsorSkipButton.
struct SponsorPlaybackBanner:View {
    let engine:Transport
    let custom:Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    private func button(_ symbol:String,_ title:String,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Image(systemName:symbol).frame(width:36,height:40).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(Text(verbatim:title))
    }
    private func offer(_ prompt:SponsorPlaybackPrompt) -> some View {
        let row = prompt.row
        return HStack(spacing:4) {
            Text(verbatim:row.chapter ? "章节 · " + row.title : row.title)
                .font(.caption.weight(.medium)).lineLimit(2).minimumScaleFactor(0.85)
            Button("跳过") { engine.performSponsor(.skip,prompt:prompt) }
                .buttonStyle(.borderedProminent).fixedSize()
                .accessibilityIdentifier("sponsor-offer-skip")
            if row.allowsFeedback(offline:engine.offline) {
                button("hand.thumbsup","片段有帮助") { engine.performSponsor(.vote(true),prompt:prompt) }
                button("hand.thumbsdown","片段没有帮助") { engine.performSponsor(.vote(false),prompt:prompt) }
            }
            button("xmark","关闭提示，继续观看此片段") { engine.performSponsor(.watch,prompt:prompt) }
                .accessibilityIdentifier("sponsor-offer-dismiss")
        }
        .padding(.leading,10).padding(.trailing,3).padding(.vertical,3)
        .foregroundStyle(.white).background(.black.opacity(0.76),in:.rect(cornerRadius:12))
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
        .padding(.trailing,12).padding(.top,custom ? 44 : 10)
    }
    var body:some View {
        let prompt = engine.sponsorPlaybackPrompt
        Group {
            if phase == .active,let prompt {
                switch prompt.kind {
                case .undo:
                    Button { engine.performSponsor(.undo,prompt:prompt) } label: {
                        Label("已跳过\(prompt.row.title) · 撤销",systemImage:"arrow.uturn.backward")
                            .font(.caption.weight(.medium)).padding(.horizontal,12).frame(height:36)
                            .foregroundStyle(.white).background(.black.opacity(0.72),in:.capsule)
                    }.buttonStyle(.plain).accessibilityIdentifier("sponsor-skip-undo")
                        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomLeading)
                        .padding(.leading,12).padding(.bottom,62)
                case .offer:
                    offer(prompt)
                        .transition(reduced ? .opacity : .move(edge:.trailing).combined(with:.opacity))
                }
            }
        }.animation(reduced ? nil : .easeInOut(duration:0.2),value:prompt)
    }
}

struct SponsorLibraryView: View {
    var current: Media? = nil
    @State private var library = LocalSponsorLibrary()
    @State private var confirm = false
    @State private var importing = false
    @State private var exporting = false
    @State private var document: ProfileDocument?
    @State private var message: String?
    @State private var query = ""
    @State private var busy = false
    @State private var loaded = false

    private var filtered:[LocalSponsorSegmentRecord] {
        let term = query.trimmed
        return library.segments.filter {
            term.isEmpty || [$0.bvid,$0.videoTitle,$0.upName,$0.note].contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
    var body: some View {
        List {
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Section {
                HStack {
                    Button("导入并合并") { importing = true }
                    Spacer()
                    Button("导出 JSON") {
                        do {
                            document = try ProfileDocument(SponsorFile.encode(library))
                            exporting = true
                        } catch { message = error.localizedDescription }
                    }
                }.buttonStyle(.borderless)
                Button("清空片段库",role:.destructive) { confirm = true }
            } footer: {
                Text("本机共用，包含视频标题、BV、分 P、UP 主和屏蔽记录。导出的文件不包含登录资料。")
            }
            Section("UP 主规则 · \(library.upRules.count)") {
                if let item = current, item.mid > 0 {
                    NavigationLink("当前 UP 主 · " + item.name.or(String(item.mid))) {
                        SponsorRuleEditor(rule: library.upRules.first(where: { $0.upMid == item.mid })
                            ?? LocalSponsorUpRule(upMid:item.mid,upName:item.name))
                    }
                }
                NavigationLink("添加 UP 主规则") { SponsorRuleEditor(rule:LocalSponsorUpRule(upMid:0)) }
                ForEach(library.upRules,id:\.upMid) { rule in
                    NavigationLink { SponsorRuleEditor(rule:rule) } label: {
                        VStack(alignment:.leading) {
                            Text(rule.upName.or(String(rule.upMid)))
                            Text(rule.enabled ? String(format:"片头 %g 秒 · 片尾 %g 秒",rule.skipIntroSeconds,rule.skipOutroSeconds) : "已停用")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("删除",role:.destructive) { edit { value,_ in value.upRules.removeAll { $0.upMid == rule.upMid } } }
                    }
                }
            }
            Section("本地标注 · \(filtered.count)") {
                ForEach(filtered,id:\.id) { record in
                    VStack(alignment:.leading,spacing:5) {
                        Text(record.videoTitle.or(record.bvid)).font(.subheadline.bold()).lineLimit(2)
                        Text(record.bvid + " · CID " + String(record.cid)).font(.caption2).foregroundStyle(.secondary)
                        Text(record.toSponsorSegment().descriptionText).monospacedDigit().font(.footnote)
                        Menu("修改类别") {
                            ForEach(SponsorBlock.categories.filter { $0.actions.contains(record.actionType) },id:\.key) { category in
                                Button(category.title) { edit { try $0.changeCategory(record.id,to:category.key,now:$1) } }
                            }
                        }.font(.caption)
                    }
                    .swipeActions {
                        Button("删除",role:.destructive) { edit { value,_ in value.segments.removeAll { $0.id == record.id } } }
                    }
                }
            }
            Section("已屏蔽 · \(library.suppressed.count)") {
                ForEach(library.suppressed,id:\.key) { row in
                    HStack {
                        Text(row.bvid + " · " + String(row.cid) + "\n" + row.fingerprint).font(.caption)
                        Spacer()
                        Button("恢复") { edit { value,_ in value.suppressed.removeAll { $0.key == row.key } } }
                    }
                }
            }
        }
        .navigationTitle("本地片段库")
        .searchable(text:$query,prompt:"搜索 BV、标题或 UP 主")
        .disabled(busy || !loaded)
        .task {
            do { library = try await SponsorStore.shared.read(); loaded = true }
            catch { message = "无法打开片段库，已保留原文件。" + error.localizedDescription }
        }
        .confirmationDialog("删除全部片段、UP 规则和屏蔽记录？",isPresented:$confirm,titleVisibility:.visible) {
            Button("全部删除",role:.destructive) { edit { value,_ in value = LocalSponsorLibrary() } }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.json]) { result in
            do {
                let url = try result.get()
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        let (next,n) = try await SponsorStore.shared.merge(url)
                        library = next
                        message = "已合并，新增 \(n) 条"
                        NotificationCenter.default.post(name:.sponsorChanged,object:nil)
                    } catch { message = "未导入。" + error.localizedDescription }
                }
            } catch { message = error.localizedDescription }
        }
        .fileExporter(isPresented:$exporting,document:document,contentType:.json,
                      defaultFilename:"sponsor_block_local_library") { result in
            switch result {
            case .success: message = "已导出"
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    private func edit(_ block:@escaping @Sendable (inout LocalSponsorLibrary,Int) throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                library = try await SponsorStore.shared.edit(block)
                NotificationCenter.default.post(name:.sponsorChanged,object:nil)
            } catch { message = error.localizedDescription }
        }
    }
}

private extension SuppressedSponsorSegment {
    var key: String { "\(bvid):\(cid):\(fingerprint)" }
}

extension SponsorSegment {
    var descriptionText: String {
        var value = title + " · " + SponsorBlockContribution.actionTitle(action)
        if action != "full" { value += " " + SponsorBlockContribution.formatTime(startMs) }
        if coversRange { value += " – " + SponsorBlockContribution.formatTime(endMs) }
        return value
    }
}

struct SponsorRuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var rule: LocalSponsorUpRule
    @State private var mid: String
    @State private var message: String?
    @State private var saving = false
    private let locked: Bool
    init(rule:LocalSponsorUpRule) {
        _rule = State(initialValue:rule)
        _mid = State(initialValue:rule.upMid > 0 ? String(rule.upMid) : "")
        locked = rule.upMid > 0
    }
    var body: some View {
        Form {
            Section("UP 主") {
                TextField("UID",text:$mid).keyboardType(.numberPad).disabled(locked)
                TextField("昵称",text:$rule.upName)
                Toggle("启用",isOn:$rule.enabled)
            }
            Section {
                Stepper(String(format:"片头 %g 秒",rule.skipIntroSeconds),value:$rule.skipIntroSeconds,in:0...300,step:1)
                Stepper(String(format:"片尾 %g 秒",rule.skipOutroSeconds),value:$rule.skipOutroSeconds,in:0...300,step:1)
            } footer: {
                Text("片头、片尾分别最多 300 秒。正片剩余不超过 5 秒时忽略本规则。两项都为零将删除规则。")
            }
            if let message { Text(message) }
            Button("保存规则") {
                guard let uid = Int(mid),uid > 0 else { message = "UID 需要是正整数"; return }
                rule.upMid = uid
                let entry = rule
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await SponsorStore.shared.edit { $0.upsert(entry,now:$1) }
                        NotificationCenter.default.post(name:.sponsorChanged,object:nil)
                        dismiss()
                    } catch { message = error.localizedDescription }
                }
            }.disabled(saving)
        }.navigationTitle("固定片头与片尾")
    }
}
