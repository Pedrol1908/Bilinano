// GPL-3.0 · BiliPai player actions, AI summary and live danmaku.
import SwiftUI

// One set of playback preferences for inline, fullscreen and portrait.
// The send composer's own RGB selection and VIP gradient remain independent.
struct BulletContrastControls:View {
    var live = false
    @AppStorage("dmTextColor") private var color = DanmakuContrast.original
    @AppStorage("dmStrokeWidth") private var width = DanmakuContrast.defaultWidth
    @AppStorage("dmDarkBgAdaptiveStroke") private var adaptive = false
    @State private var lastColor = 0xFFFFFF
    private var mode:Binding<Int> {
        Binding(get:{ color == 0 || color == 1 ? color : 2 },set:{ value in
            if color != 0 && color != 1 { lastColor = color & 0xFFFFFF }
            color = value == 2 ? DanmakuContrast.opaque(lastColor) : value
        })
    }
    private var custom:Binding<Int> {
        Binding(get:{ color & 0xFFFFFF },set:{ rgb in
            lastColor = rgb & 0xFFFFFF
            color = DanmakuContrast.opaque(lastColor)
        })
    }
    var body:some View {
        Picker("弹幕文字颜色",selection:mode) {
            Text("原色").tag(0)
            Text("自动对比度").tag(1)
            Text("自定义").tag(2)
        }.accessibilityIdentifier("danmaku-text-palette")
        if color == DanmakuContrast.automatic {
            Text("根据弹幕区域的画面亮度切换深浅文字。画面无法读取时使用白字黑边。")
                .font(.footnote).foregroundStyle(.secondary)
        } else if color != DanmakuContrast.original {
            DanmakuColorView(selection:custom,vip:false)
            Text("统一显示颜色会隐藏渐变，不改变发送颜色。").font(.footnote).foregroundStyle(.secondary)
        }
        VStack(alignment:.leading) {
            LabeledContent("弹幕描边",value:width == 0 ? "关闭" : String(format:"%.1f",DanmakuContrast.width(width)))
            Slider(value:$width,in:0...5,step:0.1)
                .accessibilityLabel("弹幕描边宽度")
                .accessibilityIdentifier("danmaku-stroke-width")
        }
        if live {
            Text("字色和描边宽度与普通视频、竖屏连播共用。只影响画面上的弹幕，不改变聊天列表和发送颜色。")
                .font(.footnote).foregroundStyle(.secondary)
        } else {
            Toggle("深色背景弹幕优化",isOn:$adaptive)
                .accessibilityIdentifier("danmaku-adaptive-stroke")
            Text("为深色文字换用白描边，保留原有字色。描边宽度为零时不生效。普通播放、全屏和竖屏共用字重、字色与描边。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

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
    @AppStorage("dmPortraitArea") private var portraitArea = PortraitDanmakuFrame.Mode.above.rawValue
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
    @State private var showPacks = false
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
                BulletContrastControls()
                control("显示区域",$area,0.2...1)
                Picker("竖屏连播弹幕区域",selection:$portraitArea) {
                    Text("视频画面").tag(PortraitDanmakuFrame.Mode.video.rawValue)
                    Text("视频上方").tag(PortraitDanmakuFrame.Mode.above.rawValue)
                    Text("全屏").tag(PortraitDanmakuFrame.Mode.full.rawValue)
                }
                .accessibilityIdentifier("danmaku-portrait-area")
                if portraitArea == PortraitDanmakuFrame.Mode.above.rawValue {
                    Text("横屏视频优先铺满画面上方的空白，空间不足时回到视频画面。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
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
                Button("弹幕文件与词包",systemImage:"doc.badge.arrow.up") { showPacks = true }
                    .accessibilityIdentifier("danmaku-pack-files")
                Text("关键词 \(counts.keyword.count) · 正则 \(counts.regex.count) · 用户 \(counts.userHash.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("恢复默认样式") {
                scale = 1
                typeWeight = DanmakuTypeface.standard
                UserDefaults.standard.removeObject(forKey:"dmTextColor")
                UserDefaults.standard.removeObject(forKey:"dmStrokeWidth")
                UserDefaults.standard.removeObject(forKey:"dmDarkBgAdaptiveStroke")
                duration = DanmakuFlow.defaultScroll
                pinnedDuration = DanmakuFlow.defaultPinned
                speedFactor = 1
                fixedVelocity = false
                staticToScroll = false
                area = 1
                portraitArea = PortraitDanmakuFrame.Mode.above.rawValue
                opacity = 0.9
            }
        }.navigationTitle("弹幕设置")
            .sheet(isPresented:$importing) { DanmakuRuleImportSheet(words:$words) }
            .sheet(isPresented:$showPacks) { DanmakuPackView(engine:engine,words:$words) }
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
    typealias Composer = DanmakuComposerPolicy
    let item:Media
    let engine:Transport
    var repeatSelection:BulletSelection? = nil
    var visit:Composer.Visit? = nil
    var nativeVisit:FullscreenMenu.Visit? = nil
    var restored:Composer.Draft? = nil
    // A portrait pager can replace the AVPlayerItem without changing CID.
    // Check again before accepting either the response or a posting refusal.
    var ownsEditor:(() -> Bool)? = nil
    var changed:((Composer.Draft) -> Void)? = nil
    var finish:((Bool) -> Void)? = nil
    @Environment(\.scenePhase) private var scenePhase
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("privateMode") private var privateMode = false
    @State private var draft = Composer.Draft()
    @State private var time = 0.0
    @State private var target:BulletWindow.Source?
    @State private var owner:Int?
    @State private var vipTarget:BulletWindow.Source?
    @State private var sending = false
    @State private var pending:Task<Void,Never>?
    @State private var message:String?
    @State private var confirming = false
    @State private var advanced = false
    private var validRepeat:Bool {
        guard let repeatSelection else { return true }
        return repeatSelection.hot == .repeatText && engine.danmakuTarget(repeatSelection) != nil &&
            engine.source?.key == item.key
    }
    private var current:BulletWindow.Source? {
        guard ownsEditor?() != false else { return nil }
        if let nativeVisit {
            guard engine.nativeToolVisit == nativeVisit,!privateMode,engine.nativeToolOwner === library else { return nil }
        }
        guard !library.privacy.locked,validRepeat,let user = library.account?.id,user == owner,
              let target,target == engine.postingTarget(for:item,user:user),
              target.aid == item.aid,target.cid == item.cid,target.key == item.key,
              target.scope?.accepts(library.historyScope,loggedIn:user) == true else { return nil }
        if let visit {
            let presenting = visit.portrait ? engine.portraitPager : engine.inFullScreen
            guard visit.source == target,presenting,library.activeVideo === engine,
                  !engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,
                  !engine.dlna.active,!engine.usingProjection,engine.ready,engine.error == nil else { return nil }
        }
        return target
    }
    private var paletteTarget:BulletWindow.Source? { privateMode ? nil : current }
    private var vip:Bool { vipTarget != nil && vipTarget == paletteTarget }
    private var effectiveDraft:Composer.Draft { draft.effective(vip:vip) }
    private var author:Bool {
        guard let user = library.account?.id,let source = engine.source,current != nil,
              source.aid == item.aid,source.cid == item.cid,source.mid == item.mid else { return false }
        return Composer.author(user:user,creator:source.mid,verified:engine.detailConfirmed,
            ordinaryVideo:source.kind == .video && source.episode == 0,repeatText:repeatSelection != nil)
    }
    private var input:Binding<String> {
        Binding(get:{ draft.text },set:{ value in
            if Composer.accepts(value) || value.utf16.count < draft.text.utf16.count {
                draft.text = value
                message = nil
            } else { message = "弹幕最多 100 个字符，部分表情占两个字符" }
        })
    }
    private var error:String? {
        if let restriction = engine.bulletSendingRestriction { return restriction }
        if library.account == nil { return "请先登录后再发送弹幕" }
        if owner != nil,current == nil { return "登录或播放内容已变化，请重新打开发送窗口" }
        if draft.attention && !author { return "当前账号无法发送关注按钮，请取消此选项" }
        if !Composer.accepts(draft.text) { return "弹幕超过 100 个字符，请缩短后发送" }
        return message
    }
    private var canSubmit:Bool {
        !sending && scenePhase == .active && current != nil && draft.ready &&
            (draft.attention ? author : DanmakuColorPolicy.Post(effectiveDraft.color,vip:vip) != nil)
    }
    private func loadPalette(_ source:BulletWindow.Source?) async {
        guard !Task.isCancelled else { return }
        vipTarget = nil
        guard let source,let scope = source.scope,source == paletteTarget,
              let nav = try? await Service.shared.scopedRequest(.getNavInfo,[:],scope:scope),
              !Task.isCancelled,source == paletteTarget,DanmakuColorPolicy.vip(nav,owner:scope.primary)
        else { return }
        vipTarget = source
    }
    private func close(_ delivered:Bool) {
        if delivered,visit?.portrait == true { changed?(draft.sentInPager) }
        if let finish { finish(delivered) } else { dismiss() }
    }
    @ViewBuilder private var settings:some View {
        if !draft.attention {
            Picker("位置",selection:$draft.mode) {
                Text("滚动").tag(1); Text("顶部").tag(5); Text("底部").tag(4)
            }
            Picker("字号",selection:$draft.size) { Text("小").tag(18); Text("标准").tag(25) }
            DanmakuColorView(selection:Binding(get:{ effectiveDraft.color },set:{ draft.color = $0 }),vip:vip)
        }
        if author || draft.attention {
            Button(advanced ? "收起发送选项" : "更多发送选项") { advanced.toggle() }
                .buttonStyle(.borderless)
            if advanced || draft.attention {
                Toggle("以 UP 主身份发送关注按钮",isOn:$draft.attention)
                    .accessibilityIdentifier("danmaku-attention-command")
                if draft.attention {
                    Text("确认后仅展示关注按钮 6 秒。输入的文字不会发布。").font(.caption)
                }
            }
        }
    }
    private var sheet:some View {
        NavigationStack {
            Form {
                Section("视频时间 " + Format.clock(Int(exactly:(visit != nil ? engine.clock : time).rounded(.down)) ?? 0)) {
                    TextField(library.account == nil ? "登录后发送弹幕" : "发个友善的弹幕见证当下",
                              text:input,axis:.vertical).lineLimit(1...3)
                    settings
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(sending).navigationTitle("发送弹幕").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { close(false) }.disabled(sending) }
                ToolbarItem(placement:.confirmationAction) {
                    Button(draft.attention ? "发送关注按钮" : repeatSelection == nil ? "发送" : "确认跟发",
                           action:request).disabled(!canSubmit)
                }
            }
        }.interactiveDismissDisabled(sending).presentationDetents([.medium,.large])
    }
    var body:some View {
        Group {
            if let visit,!visit.portrait,nativeVisit == nil {
                LandscapeDanmakuComposer(text:input,sending:sending,canSubmit:canSubmit,
                    attention:draft.attention,error:error,cancel:{ close(false) },send:request) { settings }
            } else { sheet }
        }
        .confirmationDialog("在当前分 P 发送关注按钮？",isPresented:$confirming,titleVisibility:.visible) {
            Button("确认发送关注按钮") { begin(attention:true) }
            Button("取消",role:.cancel) {}
        } message: {
            Text("将以 UP 主身份展示 6 秒关注按钮，不会同时发送输入框里的文字。")
        }
        .onAppear {
            guard owner == nil,let me = library.account else { return }
            owner = me.id
            target = visit?.source ?? engine.postingTarget(for:item,user:me.id)
            if visit != nil,let restored { draft = restored; advanced = restored.attention }
            if let repeatSelection { draft.text = repeatSelection.row.rawText }
            time = engine.clock
        }
        .onChange(of:draft) { if current != nil { changed?(draft) } }
        .task(id:paletteTarget) { [source = paletteTarget] in await loadPalette(source) }
        .onDisappear { pending?.cancel(); pending = nil; sending = false }
    }
    private func request() {
        guard canSubmit else { return }
        if draft.attention { confirming = true }
        else { begin(attention:false) }
    }
    private func begin(attention:Bool) {
        guard attention == draft.attention,canSubmit,let source = current,
              let scope = source.scope,let me = library.account,
              let progress = Danmaku.postProgress(visit == nil ? time : engine.clock),
              let post = Composer.Submission(effectiveDraft,aid:source.aid,cid:source.cid,progress:progress,
                                             vip:vip,author:author) else { return }
        let sent = effectiveDraft
        let original = draft
        sending = true
        message = nil
        pending = Task { @MainActor in
            defer { sending = false; pending = nil }
            guard !Task.isCancelled,scenePhase == .active,source == current,
                  original == draft,post.paint?.gradient != true || vip,!post.attention || author else { return }
            do {
                let api = post.attention ? Endpoint.sendCommandDanmaku : Endpoint.sendDanmaku
                let data = try await Service.shared.scopedRequest(api,post.fields,scope:scope)
                guard !Task.isCancelled,source == current,me.id == library.account?.id else { return }
                if let paint = post.paint {
                    var echo = Bullet.confirmed(data,text:sent.text.trimmed,time:Double(progress)/1000,mode:sent.mode,
                                                size:sent.size,color:paint.rgb,uid:me.id)
                    echo.vipGradient = paint.gradient
                    engine.echoBullet(echo,target:source)
                } else {
                    guard author,Composer.receivedCommand(data,user:me.id,cid:source.cid) else {
                        message = "无法确认关注按钮是否发送成功，请核对后再操作"
                        return
                    }
                    engine.showFeedback(.message("已发送关注按钮","checkmark.circle"))
                }
                close(true)
            } catch {
                guard !Task.isCancelled,source == current else { return }
                if !post.attention { engine.noteBulletRefusal(error,target:source) }
                message = engine.bulletSendingRestriction == nil ? error.localizedDescription : nil
            }
        }
    }
}
struct VideoSummary:View {
    typealias Policy = VideoSummaryPolicy
    let visit:Policy.Visit
    let engine:Transport
    // A pager loan has no detail seat. An expired presentation must not
    // regain ownership just because the same video reappeared in Detail.
    var portraitOwner:(() -> UUID?)? = nil
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @Environment(\.scenePhase) private var phase
    @State private var ticket = UUID()
    @State private var result:Policy.State = .loading
    @State private var next:Int?
    @State private var issue:String?
    @State private var draft:Draft?
    private struct Draft:Identifiable {
        let id = UUID()
        let content:Policy.Content
        let time:Int
        let part:Policy.Part
    }
    private var current:Bool {
        let seat = portraitOwner == nil ? engine.seat.detail : portraitOwner?()
        return !library.privacy.locked && library.activeVideo === engine && !engine.offline && !engine.live &&
            visit.owns(engine.source,seat:seat,scope:library.historyScope,loggedIn:library.account?.id)
    }
    var body:some View {
        NavigationStack {
            List {
                if current {
                    if case .available(let content) = result {
                        summary(content)
                    } else if let prompt = Policy.prompt(result,next:next) {
                        status(prompt)
                    }
                }
            }
            .navigationTitle("AI 视频总结").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("关闭") { close() } }
            }
            .sheet(item:$draft) { note in
                VideoNoteSheet(item:visit.item,time:note.time,aiSummary:note.content.summary,
                               aiOutline:note.content.outline,summaryPart:note.part,
                               frameValid:{ current && draft?.id == note.id })
            }
            .alert("AI 视频总结",isPresented:Binding(get:{ issue != nil },set:{ if !$0 { issue = nil } })) {
                Button("知道了") { issue = nil }
            } message: { Text(issue ?? "") }
        }
        .presentationDetents([.medium,.large])
        .presentationDragIndicator(.visible)
        .onChange(of:current,initial:true) {
            if !current { draft = nil; close() }
        }
        .task(id:ticket) { [ticket] in await load(ticket) }
    }
    @ViewBuilder private func status(_ prompt:Policy.Prompt) -> some View {
        Section {
            HStack(alignment:.top,spacing:12) {
                if prompt.tone == .info { ProgressView().accessibilityHidden(true) }
                else {
                    Image(systemName:prompt.tone == .warning ? "exclamationmark.circle" : "info.circle")
                        .foregroundStyle(prompt.tone == .warning ? Color.orange : Color.secondary)
                }
                VStack(alignment:.leading,spacing:7) {
                    Text(prompt.title).font(.headline)
                    Text(prompt.message).font(.subheadline).foregroundStyle(.secondary)
                }
            }.accessibilityElement(children:.combine)
            if let action = prompt.action {
                Button(action) {
                    guard current,phase == .active,next == nil,result != .loading else { return }
                    result = .loading
                    ticket = UUID()
                }.accessibilityIdentifier("summary-retry")
            }
        }
    }
    @ViewBuilder private func summary(_ content:Policy.Content) -> some View {
        if !content.summary.isEmpty {
            Section { Text(content.summary).lineSpacing(3).textSelection(.enabled) }
        }
        ForEach(Array(content.outline.enumerated()),id:\.offset) { _,group in
            Section {
                if group.parts.isEmpty {
                    line(group.title,seconds:group.seconds,section:true)
                } else {
                    if !group.title.isEmpty {
                        Text(group.title).font(.headline).textSelection(.enabled)
                    }
                    ForEach(Array(group.parts.enumerated()),id:\.offset) { _,part in
                        line(part.content,seconds:part.seconds,section:false)
                    }
                }
            }
        }
        Section {
            Button {
                guard current,phase == .active,case .available(let loaded) = result,loaded == content else { return }
                guard library.account != nil else { issue = "请先登录，再生成私有笔记草稿。"; return }
                guard visit.item.aid > 0 else { issue = "视频信息不完整，请重新打开视频后再试。"; return }
                let clock = engine.surfaceClock
                let seconds = clock.isFinite && clock > 0 && clock < Double(Int.max) ? Int(clock) : 0
                draft = Draft(content:loaded,time:seconds,part:Policy.Part(visit.item.cid,in:engine.parts.map(\.id)))
            } label: {
                Label("生成笔记草稿",systemImage:"square.and.pencil")
            }.accessibilityIdentifier("summary-create-draft")
        } footer: {
            Text("由哔哩哔哩 AI 生成，内容仅供参考。草稿可编辑，确认保存后才会写入私有笔记。")
        }
    }
    private func line(_ text:String,seconds:Int,section:Bool) -> some View {
        HStack(alignment:.top,spacing:8) {
            Button { [session = engine.dlna.sessionID] in
                guard current,phase == .active,draft == nil,case .available = result else { return }
                guard session == engine.dlna.sessionID,engine.surfaceSeekable,
                      !engine.storySwitching,!engine.controlsLocked,engine.storyPrompt == nil,
                      let time = Policy.target(seconds,duration:engine.surfaceDuration) else {
                    issue = "当前无法跳转到这个时间点，请检查视频时长和播放状态。"
                    return
                }
                engine.surfaceSeek(time,session:session)
                close()
            } label: {
                HStack(spacing:3) {
                    Image(systemName:"clock").accessibilityHidden(true)
                    Text(Policy.timestamp(seconds)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }.font(.caption).frame(width:76).frame(minHeight:26)
                    .background(Color.accentColor.opacity(0.10),in:Capsule())
                    .frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.borderless)
                .accessibilityLabel("跳转到 " + Policy.timestamp(seconds))
                .accessibilityHint(text)
                .accessibilityIdentifier("summary-seek-\(seconds)")
            Text(text).font(section ? .headline : .body).textSelection(.enabled)
                .padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    @MainActor private func load(_ id:UUID) async {
        guard result == .loading else { return }
        var budget = Policy.Retry()
        while !Task.isCancelled,ticket == id,current {
            let state:Policy.State
            do {
                let data = try await Service.shared.scopedRequest(.getAiConclusion,visit.fields,scope:visit.scope,signed:true)
                guard !Task.isCancelled,ticket == id,current else { return }
                state = Policy.response(data)
                if case .available(let content) = state {
                    engine.acceptSponsorOutline(content.outline,for:visit)
                }
            } catch {
                guard !Task.isCancelled,ticket == id,current else { return }
                guard let diagnosis = Policy.failure(error) else { close(); return }
                state = diagnosis
            }
            let delay = budget.schedule(state,background:phase != .active)
            result = state
            next = delay
            guard let delay else { return }
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
        }
    }
}
