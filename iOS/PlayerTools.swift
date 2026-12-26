// GPL-3.0 · BiliPai player actions, AI summary and live danmaku.
import SwiftUI

struct BulletPreferences: View {
    var engine:Transport? = nil
    @AppStorage("dmOfficialMask") private var useOfficialMask = false
    @AppStorage("opacity") private var opacity = 0.9
    @AppStorage("dmWords") private var words = ""
    @AppStorage("dmTop") private var top = false
    @AppStorage("dmBottom") private var bottom = false
    @AppStorage("dmScroll") private var scroll = false
    @AppStorage("dmColor") private var color = false
    @AppStorage("dmScale") private var scale = 1.0
    @AppStorage("dmFontWeight") private var typeWeight = DanmakuTypeface.standard
    @AppStorage("dmDuration") private var duration = DanmakuFlow.defaultScroll
    @AppStorage("dmStaticDuration") private var pinnedDuration = DanmakuFlow.defaultPinned
    @AppStorage("dmSpeed") private var speedFactor = 1.0
    @AppStorage("dmFixedVelocity") private var fixedVelocity = false
    @AppStorage("dmStaticToScroll") private var staticToScroll = false
    @AppStorage("dmArea") private var area = 1.0
    @AppStorage("dmMerge") private var merge = true
    @AppStorage("dmWindow") private var window = 15
    @AppStorage("dmCount") private var count = 2
    @AppStorage("dmSuppress") private var suppress = 0
    @AppStorage("dmAdvanced") private var advanced = true
    @AppStorage("dmInteractiveCommands") private var interactivePrompts = true
    @AppStorage("dmWeight") private var weight = 0
    @AppStorage("dmOffset") private var offset = 0.0
    @AppStorage("dmTap") private var tap = true
    @AppStorage("dmHotBar") private var hotBar = true
    @AppStorage("dmRefreshMode") private var refreshMode = 0
    @State private var importing = false
    var body: some View {
        Form {
            Section("播放") {
                Picker("弹幕刷新率",selection:$refreshMode) {
                    Text("自动").tag(0)
                    Text("省电 · 最高 60 FPS").tag(1)
                    Text("流畅 · 最高刷新率").tag(2)
                }
                Toggle("显示互动提示",isOn:$interactivePrompts)
                    .accessibilityIdentifier("danmaku-interactive-commands")
                Toggle("显示高级弹幕",isOn:$advanced)
                if advanced {
                    Text("支持第 7 类高级弹幕、BAS 文字和矢量动画。遇到不支持的脚本或按钮时跳过整条弹幕。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("智能防遮挡",isOn:$useOfficialMask)
                    .accessibilityIdentifier("danmaku-official-mask")
                if useOfficialMask {
                    Text(engine?.maskStatus.or("仅对提供官方蒙版的在线视频生效") ?? "仅对提供官方蒙版的在线视频生效")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("点按弹幕查看、跳转和屏蔽",isOn:$tap)
                Toggle("高赞弹幕悬浮条",isOn:$hotBar)
                    .accessibilityIdentifier("danmaku-hot-bar")
                if hotBar {
                    Text("显示最近 15 秒内至少获 10 赞的弹幕，最多 3 条。点爱心查看点赞状态，点 +1 确认跟发。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Stepper("时间偏移 \(offset, specifier: "%+.1f") 秒",value:$offset,in:-60...60,step:0.1)
                if offset != 0 { Button("恢复同步") { offset = 0 } }
            }
            Section {
                Toggle("合并重复弹幕",isOn:$merge)
                if merge || suppress > 0 {
                    Stepper("统计时长 \(window) 秒",value:$window,in:1...15)
                }
                if merge { Stepper("从 \(count) 条起显示次数",value:$count,in:2...10) }
                Stepper(suppress == 0 ? "刷屏屏蔽已关闭" : "达到 \(suppress) 条时整组隐藏",value:$suppress,in:0...20)
            } header: { Text("重复弹幕") } footer: {
                Text("先应用屏蔽规则，再从第一条相同内容开始计时。关闭合并也可以单独隐藏刷屏弹幕。")
            }
            Section("样式") {
                control("不透明度",$opacity,0.2...1)
                control("文字缩放",$scale,0.6...2)
                Stepper(value:$typeWeight,in:1...9) {
                    Text("弹幕字重 \(typeWeight)").fontWeight(DanmakuTypeface.weight(typeWeight))
                }
                .accessibilityIdentifier("danmaku-font-weight")
                control("显示区域",$area,0.2...1)
            }
            timingControls
            Section("隐藏弹幕") {
                Toggle("滚动",isOn:$scroll)
                Toggle("顶部",isOn:$top)
                Toggle("底部",isOn:$bottom)
                Toggle("彩色",isOn:$color)
                Stepper(weight == 0 ? "智能云屏蔽已关闭" : "智能云屏蔽等级 \(weight)",value:$weight,in:0...11)
                    .accessibilityIdentifier("danmaku-weight")
                    .onChange(of:weight > 0) { engine?.refreshBulletWeights() }
                if weight > 0 {
                    Text("等级越高，隐藏的低权重弹幕越多。仅过滤带云端权重的普通弹幕和 BAS，保留自己发送的弹幕。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let state = engine?.bulletWeightStatus,!state.isEmpty {
                        Text(state).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("danmaku-weight-source")
                    }
                }
                TextField("屏蔽关键词，用逗号或换行分隔",text:$words,axis:.vertical).lineLimit(2...6)
                Button("导入屏蔽规则") { importing = true }
                Text("关键词 \(counts.keyword.count) · 正则 \(counts.regex.count) · 用户 \(counts.userHash.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("恢复默认样式") {
                scale = 1
                typeWeight = DanmakuTypeface.standard
                duration = DanmakuFlow.defaultScroll
                pinnedDuration = DanmakuFlow.defaultPinned
                speedFactor = 1
                fixedVelocity = false
                staticToScroll = false
                area = 1
                opacity = 0.9
            }
        }.navigationTitle("弹幕设置")
            .sheet(isPresented:$importing) { DanmakuRuleImportSheet(words:$words) }
    }
    private var timingControls:some View {
        Section {
            VStack(alignment:.leading) {
                LabeledContent("弹幕流速") {
                    Text("\(DanmakuFlow.label(speedFactor)) · \(speedFactor,specifier:"%.2f")×").monospacedDigit()
                }
                Slider(value:$speedFactor,in:0.5...3,step:0.05)
                    .accessibilityLabel("弹幕流速")
                    .accessibilityValue(Text("\(speedFactor,specifier:"%.2f") 倍"))
                    .accessibilityIdentifier("danmaku-speed")
            }
            Stepper("滚动时长 \(duration,specifier:"%.1f") 秒",value:$duration,in:1...50)
            Toggle("固定滚动速度",isOn:$fixedVelocity)
            Toggle("顶部和底部弹幕改为滚动",isOn:$staticToScroll)
            if !staticToScroll {
                Stepper("静态停留 \(pinnedDuration,specifier:"%.1f") 秒",value:$pinnedDuration,in:1...50)
            }
        } header: { Text("弹幕速度与时长") } footer: {
            Text("流速越高，滚动越快。固定滚动速度会随屏幕宽度调整时长。视频倍速同时影响滚动和静态弹幕。")
        }
    }
    private var counts: DanmakuRuleSections { DanmakuRules.partition(DanmakuRules.parse(words)) }
    private func control(_ title: String,_ value: Binding<Double>,_ range: ClosedRange<Double>) -> some View {
        VStack {
            LabeledContent(title,value:value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
            Slider(value:value,in:range,step:0.05)
        }
    }
}

struct DanmakuRuleImportSheet: View {
    @Binding var words: String
    @Environment(\.dismiss) private var close
    @State private var text = ""
    @State private var message: String?
    private var parsed: DanmakuRuleImport { DanmakuRules.parseImport(text) }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 140).font(.footnote)
                } header: { Text("粘贴规则") } footer: {
                    Text("支持纯文本、JSON 与 XML。每行一条；t= 关键词、r= 正则、u= 用户；正则可用 re: 或 /…/，括号里的逗号不会被切开。")
                }
                if text.trimmed.isEmpty {
                    Section { Text("粘贴后会自动解析。").font(.footnote).foregroundStyle(.secondary) }
                } else if let error = parsed.error {
                    Section { Text(error).font(.footnote).foregroundStyle(.secondary) }
                } else {
                    Section {
                        LabeledContent("可导入", value: String(parsed.rules.count))
                        LabeledContent("关键词", value: String(parsed.sections.keyword.count))
                        LabeledContent("正则", value: String(parsed.sections.regex.count))
                        LabeledContent("用户", value: String(parsed.sections.userHash.count))
                        if parsed.skippedDisabled > 0 {
                            LabeledContent("已跳过禁用", value: String(parsed.skippedDisabled))
                        }
                    }
                    if !parsed.invalid.isEmpty {
                        Section("无法识别") {
                            ForEach(parsed.invalid, id: \.self) { row in
                                Text(row).font(.caption).lineLimit(2)
                            }
                        }
                    }
                }
                if let message {
                    Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("导入屏蔽规则").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { apply() }.disabled(!parsed.canImport)
                }
            }
        }
    }
    private func apply() {
        var merged = words
        for rule in parsed.rules { merged = DanmakuRules.append(merged, rule: rule) }
        words = merged
        message = "已加入 " + String(parsed.rules.count) + " 条规则"
        text = ""
    }
}

struct CoinSheet: View {
    let request:ActionTarget
    let engine:Transport
    var likeStatusKnown:Bool = true
    var permitsAction:()->Bool = { true }
    let didSend:(Int,Int,Bool)->Void
    private var item:Media { request.video }
    private var limit:Int { request.limit }
    private var current:Bool {
        permitsAction() && request.matches(engine.source,owner:library.account?.id,session:library.historyScope.session)
    }
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var count = 1
    @State private var like = false
    @State private var paid: Int?
    @State private var error: String?
    @State private var sending = false
    @State private var confirm = false
    @State private var done = false
    var body: some View {
        NavigationStack {
            Form {
                Text(item.title).lineLimit(2)
                if let paid {
                    LabeledContent("已投硬币",value:String(paid))
                    if limit == 1 { Text("转载视频最多投 1 枚硬币").font(.footnote).foregroundStyle(.secondary) }
                    if paid < limit && !done {
                        Picker("投币数量",selection:$count) {
                            Text("1 枚").tag(1)
                            if paid == 0 && limit == 2 { Text("2 枚").tag(2) }
                        }.pickerStyle(.segmented).disabled(sending)
                        Toggle("同时点赞",isOn:$like).disabled(sending || !likeStatusKnown)
                        if !likeStatusKnown { Text("点赞状态尚未确认，暂不可同时点赞").font(.footnote).foregroundStyle(.secondary) }
                        Button("投币") { confirm = true }.disabled(sending)
                    }
                } else if error == nil { ProgressView() }
                if done { Label("投币成功",systemImage:"checkmark.circle.fill").foregroundStyle(.green) }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("投币支持 UP 主").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { close() }.disabled(sending) }
            .confirmationDialog("确认消耗 \(count) 枚硬币？投币后无法撤回。",isPresented:$confirm) {
                Button("确认投币") { Task { await send() } }
            }
        }.interactiveDismissDisabled(sending).presentationDetents([.medium,.large])
            .task {
                do {
                    guard current else { throw Failure("视频或账号已更换") }
                    let data = try await Service.shared.owned(.getVideoRelation,request.relationFields,user:request.owner)
                    guard !Task.isCancelled,current else { return }
                    guard let amount = VideoResponseState(request,data).coins else { throw Failure("未能确认已投硬币数") }
                    paid = amount
                }
                catch { self.error = error.localizedDescription }
            }
    }
    private func send() async {
        guard library.account != nil,current,!sending,!done,let previous = paid, previous >= 0, (1...limit).contains(count), previous <= limit-count else { return }
        sending = true; error = nil
        defer { sending = false }
        do {
            let quantity = count, alsoLike = like && likeStatusKnown
            let latest = try await Service.shared.playerRelation(request)
            guard !Task.isCancelled,current else { return }
            guard latest.coins == previous else {
                paid = latest.coins
                count = 1
                error = "已投硬币数发生变化或无法核对，本次未提交。"
                return
            }
            try await Service.shared.perform(.coin(quantity,alsoLike:alsoLike),for:request)
            guard !Task.isCancelled,current else { return }
            paid = previous+quantity; done = true
            didSend(previous+quantity,quantity,alsoLike)
        } catch {
            guard !Task.isCancelled,current else { return }
            paid = nil
            self.error = "未能确认投币成功，请核对实际状态后再操作。"
        }
    }
}
struct SendBullet: View {
    let item: Media
    let engine:Transport
    var repeatSelection:BulletSelection? = nil
    @Environment(\.scenePhase) private var scenePhase
    private var validRepeat:Bool {
        guard let repeatSelection else { return true }
        return scenePhase == .active && repeatSelection.hot == .repeatText &&
            engine.danmakuTarget(repeatSelection) != nil && engine.source?.key == item.key
    }
    @State private var time = 0.0
    @State private var target:BulletWindow.Source?
    @State private var owner:Int?
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @State private var text = ""
    @State private var color = 0xFFFFFF
    @State private var size = 25
    @State private var mode = 1
    @State private var sending = false
    @State private var message: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("视频时间 " + Format.clock(Int(time))) {
                    TextField("发一条弹幕",text:$text,axis:.vertical).lineLimit(1...3)
                    Picker("位置",selection:$mode) {
                        Text("滚动").tag(1); Text("顶部").tag(5); Text("底部").tag(4)
                    }
                    Picker("字号",selection:$size) { Text("小").tag(18); Text("标准").tag(25) }
                    Picker("颜色",selection:$color) {
                        Text("白色").tag(0xFFFFFF); Text("红色").tag(0xFF0000); Text("蓝色").tag(0x00A1D6)
                        Text("橙色").tag(0xFF9900); Text("粉色").tag(0xFF6699)
                    }
                }
                if let restriction = engine.bulletSendingRestriction { Text(restriction).foregroundStyle(.red) }
                else if let message { Text(message).foregroundStyle(.red) }
            }.disabled(sending).navigationTitle("发送弹幕").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { close() }.disabled(sending) }
                    ToolbarItem(placement:.confirmationAction) {
                        Button(repeatSelection == nil ? "发送" : "确认跟发") { Task { await send() } }
                            .disabled(!validRepeat || sending || text.trimmed.isEmpty || engine.bulletSendingRestriction != nil)
                    }
                }
        }.interactiveDismissDisabled(sending).presentationDetents([.medium,.large])
        .onAppear {
            guard owner == nil,let me = library.account else { return }
            if let repeatSelection { text = repeatSelection.row.rawText }
            owner = me.id
            target = engine.postingTarget(for:item,user:me.id)
            time = engine.clock
        }
    }
    private func send() async {
        guard !sending else { return }
        guard validRepeat,let me = library.account,me.id == owner,let target,target == engine.postingTarget(for:item,user:me.id),
              let scope = target.scope,scope.accepts(library.historyScope,loggedIn:me.id),
              let progress = Danmaku.postProgress(time) else {
            message = "登录或播放内容已变化，请重新打开发送窗口"
            return
        }
        sending = true; defer { sending = false }
        let params = ["oid":String(item.cid),"aid":String(item.aid),"type":"1","msg":text.trimmed,"progress":String(progress),
                      "color":String(color),"fontsize":String(size),"mode":String(mode),"pool":"0","plat":"1"]
        do {
            let data = try await Service.shared.scopedRequest(.sendDanmaku,params,scope:scope)
            guard !Task.isCancelled,library.account?.id == me.id,target == engine.postingTarget(for:item,user:me.id) else {
                close()
                return
            }
            engine.echoBullet(.confirmed(data,text:text.trimmed,time:Double(progress)/1000,mode:mode,
                size:size,color:color,uid:me.id),target:target)
            close()
        } catch {
            guard !Task.isCancelled,target == engine.postingTarget(for:item,user:me.id) else { return }
            engine.noteBulletRefusal(error,target:target)
            message = engine.bulletSendingRestriction == nil ? error.localizedDescription : nil
        }
    }
}
struct VideoSummary: View {
    let item: Media
    let engine: Transport
    @Environment(\.dismiss) private var close
    @State private var summaryText = ""
    @State private var outline:[VideoNoteOutline] = []
    @State private var savingNote = false
    var body: some View {
        NavigationStack {
            RemoteBlock(api:.getAiConclusion,params:["bvid":item.bv,"cid":String(item.cid),"up_mid":String(item.mid)],signed:true,onData:{ data in
                let result = data["model_result"]
                summaryText = result["summary"].text
                outline = result["outline"].list.map { row in
                    VideoNoteOutline(seconds:row["timestamp"].int,title:row["title"].text,
                        parts:row["part_outline"].list.map { VideoNoteOutlinePart(seconds:$0["timestamp"].int,content:$0["content"].text) })
                }
            }) { data in
                let result = data["model_result"]
                List {
                    if result["summary"].text.isEmpty { Empty("哔哩哔哩暂未提供本视频的总结") }
                    else {
                        Section {
                            Text(result["summary"].text).textSelection(.enabled)
                        } footer: { Text("由哔哩哔哩 AI 生成，内容仅供参考。") }
                    }
                    ForEach(Array(result["outline"].list.enumerated()),id:\.offset) { _, row in
                        Section {
                            jump(row["title"].text,row["timestamp"].int)
                            ForEach(Array(row["part_outline"].list.enumerated()), id:\.offset) { _, part in
                                jump(part["content"].text,part["timestamp"].int)
                            }
                        }
                    }
                }
            }.navigationTitle("AI 视频总结").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("关闭") { close() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button("存为笔记") { savingNote = true }
                            .disabled(summaryText.trimmed.isEmpty && outline.isEmpty)
                    }
                }
                .sheet(isPresented:$savingNote) {
                    VideoNoteSheet(item:item,time:Int(engine.clock),aiSummary:summaryText,aiOutline:outline)
                }
        }
    }
    private func jump(_ text: String,_ second: Int) -> some View {
        Button { engine.seek(Double(second)); close() } label: {
            HStack(alignment:.top) {
                Text(Format.clock(second)).font(.caption.monospacedDigit())
                Text(text).font(.subheadline).foregroundStyle(.primary)
            }
        }
    }
}
