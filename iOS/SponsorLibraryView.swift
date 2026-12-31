// GPL-3.0 · LocalSponsorStore management and per-UP fixed intro / outro
import SwiftUI
import UniformTypeIdentifiers

// SponsorSkipUI.SponsorSkipButton and VideoPlaybackViewModel.dismissSponsorSkipButton.
struct SponsorPlaybackBanner:View {
    let engine:Transport
    let custom:Bool
    @AppStorage("privateMode") private var privateMode = false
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
            if row.allowsFeedback(offline:engine.offline),row.local || !privateMode {
                button("hand.thumbsup","片段有帮助") { engine.performSponsor(.vote(true),prompt:prompt) }
                    .disabled(engine.sponsorFeedback.busy)
                button("hand.thumbsdown","片段没有帮助") { engine.performSponsor(.vote(false),prompt:prompt) }
                    .disabled(engine.sponsorFeedback.busy)
            }
            button("xmark","关闭提示，继续观看此片段") { engine.performSponsor(.watch,prompt:prompt) }
                .accessibilityIdentifier("sponsor-offer-dismiss")
        }
        .padding(.leading,10).padding(.trailing,3).padding(.vertical,3)
        .foregroundStyle(.white).background(.black.opacity(0.76),in:.rect(cornerRadius:12))
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
        .padding(.trailing,12).padding(.top,custom ? 44 : 10)
    }
    private func undoBanner(_ prompt:SponsorPlaybackPrompt) -> some View {
        HStack(spacing:2) {
            Button { engine.performSponsor(.undo,prompt:prompt) } label: {
                HStack(spacing:8) {
                    Text("已跳过\(prompt.row.title) · \(engine.lastSponsorSavedSeconds) 秒")
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Label("撤销",systemImage:"arrow.uturn.backward").fixedSize().foregroundStyle(.yellow)
                }.frame(minHeight:40).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("sponsor-skip-undo")
                .accessibilityHint("返回片段开头，本次播放不会再次自动跳过该片段")
            if prompt.row.allowsFeedback(offline:engine.offline),prompt.row.local || !privateMode {
                button("hand.thumbsdown",prompt.row.local ? "在本机屏蔽此片段" : "片段没有帮助") {
                    engine.performSponsor(.vote(false),prompt:prompt)
                }.disabled(engine.sponsorFeedback.busy)
            }
            button("xmark","关闭撤销提示") { engine.performSponsor(.dismissUndo,prompt:prompt) }
        }
        .font(.caption.weight(.medium)).padding(.leading,12).padding(.trailing,4)
        .foregroundStyle(.white).background(.black.opacity(0.78),in:.capsule)
    }
    private func muteBanner(_ prompt:SponsorPlaybackPrompt) -> some View {
        Button { engine.performSponsor(.unmute,prompt:prompt) } label: {
            HStack(spacing:8) {
                Label("已静音 · \(prompt.row.title)",systemImage:"speaker.slash.fill").lineLimit(1)
                Text("恢复声音").fixedSize().foregroundStyle(.yellow)
            }.font(.caption.weight(.medium)).padding(.horizontal,12).frame(minHeight:40)
                .foregroundStyle(.white).background(.black.opacity(0.78),in:.capsule)
        }.buttonStyle(.plain).accessibilityIdentifier("sponsor-mute-restore")
            .accessibilityHint("只解除当前片段的自动静音，保留播放器的手动静音设置")
    }
    var body:some View {
        let undo = engine.sponsorPrompt(.undo)
        let manual = engine.sponsorPrompt(.offer)
        let mute = engine.sponsorPrompt(.mute)
        // A short manual interval can fit entirely inside the previous
        // skip's undo timeout. Keep the two actions independently available.
        ZStack {
            if phase == .active,undo != nil || mute != nil {
                VStack(spacing:4) {
                    if let undo { undoBanner(undo).frame(maxWidth:.infinity,alignment:.leading) }
                    if let mute { muteBanner(mute).frame(maxWidth:.infinity,alignment:.trailing) }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
                .padding(.horizontal,12).padding(.bottom,62)
            }
            if phase == .active,let manual {
                offer(manual)
                    .transition(reduced ? .opacity : .move(edge:.trailing).combined(with:.opacity))
            }
        }
        .animation(reduced ? nil : .easeInOut(duration:0.2),value:undo)
        .animation(reduced ? nil : .easeInOut(duration:0.2),value:manual)
        .animation(reduced ? nil : .easeInOut(duration:0.2),value:mute)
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
    @State private var whitelistUID = ""
    @State private var whitelistName = ""

    private var whitelist:some View {
        let uid = Int(whitelistUID.trimmed) ?? 0
        let term = query.trimmed
        let rows = library.whitelistedUps.filter {
            term.isEmpty || String($0.upMid).contains(term) || $0.upName.localizedCaseInsensitiveContains(term)
        }
        return Section {
            if let item = current,item.mid > 0 {
                Toggle("当前 UP 主 · " + item.name.or(String(item.mid)),isOn:Binding(
                    get:{ library.isWhitelisted(item.mid) },
                    set:{ enabled in edit { $0.setWhitelisted(enabled,mid:item.mid,name:item.name,now:$1) } }
                ))
            }
            TextField("UID",text:$whitelistUID).keyboardType(.numberPad)
            TextField("昵称（选填）",text:$whitelistName)
            Button("添加到白名单") {
                let name = whitelistName.trimmed
                edit { $0.setWhitelisted(true,mid:uid,name:name,now:$1) }
            }.disabled(uid <= 0 || library.isWhitelisted(uid))
            ForEach(rows,id:\.upMid) { row in
                HStack {
                    VStack(alignment:.leading) {
                        if !row.upName.isEmpty { Text(row.upName) }
                        Text(verbatim:"UID " + String(row.upMid)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("移除",role:.destructive) {
                        edit { $0.setWhitelisted(false,mid:row.upMid,name:"",now:$1) }
                    }.buttonStyle(.borderless)
                }
            }
        } header: {
            Text("UP 主白名单 · \(library.whitelistedUps.count)")
        } footer: {
            Text("白名单内的 UP 主只提示手动跳过，不会自动跳过或静音。仅远程模式也生效。最多保存 500 人，超出后移除最早添加的记录。")
        }
    }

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
                Text("本机共用，包含视频标题、BV、分 P、UP 主、白名单和屏蔽记录。导出的文件不包含登录资料。")
            }
            Section {
                NavigationLink("社区片段备份") { SponsorBackupManager() }
            } footer: {
                Text("社区备份单独保存，不随本地 JSON 导出或清空。")
            }
            whitelist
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
        .confirmationDialog("删除全部片段、UP 规则、白名单和屏蔽记录？",isPresented:$confirm,titleVisibility:.visible) {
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
                if let uid = Int(whitelistUID.trimmed),library.isWhitelisted(uid) {
                    whitelistUID = ""
                    whitelistName = ""
                }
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

private struct SponsorBackupManager:View {
    @State private var total:Int?
    @State private var picker = false
    @State private var confirm = false
    @State private var operation:Task<Void,Never>?
    @State private var message:String?

    private func change(_ url:URL?) {
        guard operation == nil else { return }
        message = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                if let url {
                    let count = try await SponsorCommunityBackup.shared.install(url)
                    total = count
                    message = "已导入 \(count) 个片段。"
                } else {
                    try await SponsorCommunityBackup.shared.remove()
                    total = 0
                    message = "已移除社区备份。"
                }
            } catch is CancellationError { message = "操作已取消。" }
            catch { message = error.localizedDescription }
        }
    }
    var body:some View {
        Form {
            Section {
                if let total { LabeledContent("已导入片段",value:String(total)) }
                if operation != nil {
                    ProgressView("正在处理备份")
                    Button("取消操作") { operation?.cancel() }
                } else {
                    Button("选择备份文件",systemImage:"square.and.arrow.down") { picker = true }
                    if total != 0 { Button("移除社区备份",role:.destructive) { confirm = true } }
                }
                if let message { Text(message).font(.footnote) }
            } footer: {
                Text("支持 sponsorTimes CSV、SQLite、PostgreSQL 文本和包含片段表的 ZIP。新备份导入成功后才会替换旧备份。")
            }
            Section("怎样使用备份") {
                Text("选择“仅本地”或“远程优先”。没有可用社区片段时，会按 BV 和分 P 读取本机备份。")
                Text("未标注分 P 的旧记录只用于在线播放的第一分 P。离线播放要求 CID 完全一致。")
                Text("反馈只修改本机标注或屏蔽记录，不会改写原始文件，也不会上传备份。")
            }
        }
        .navigationTitle("社区片段备份")
        .task {
            do {
                let count = try await SponsorCommunityBackup.shared.count()
                if operation == nil,!Task.isCancelled { total = count }
            } catch { message = error.localizedDescription }
        }
        .fileImporter(isPresented:$picker,allowedContentTypes:[.data]) { result in
            do { change(try result.get()) }
            catch { if (error as? CocoaError)?.code != .userCancelled { message = error.localizedDescription } }
        }
        .confirmationDialog("移除本机的社区片段备份？",isPresented:$confirm,titleVisibility:.visible) {
            Button("移除备份",role:.destructive) { change(nil) }
        }
        .onDisappear { operation?.cancel() }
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
