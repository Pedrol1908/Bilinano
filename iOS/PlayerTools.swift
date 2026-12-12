// GPL-3.0 · BiliPai player actions, AI summary and live danmaku.
import SwiftUI

struct BulletPreferences: View {
    @AppStorage("opacity") private var opacity = 0.9
    @AppStorage("dmWords") private var words = ""
    @AppStorage("dmTop") private var top = false
    @AppStorage("dmBottom") private var bottom = false
    @AppStorage("dmScroll") private var scroll = false
    @AppStorage("dmColor") private var color = false
    @AppStorage("dmScale") private var scale = 1.0
    @AppStorage("dmDuration") private var duration = 7.0
    @AppStorage("dmArea") private var area = 1.0
    var body: some View {
        Form {
            Section("样式") {
                control("不透明度",$opacity,0.2...1)
                control("文字缩放",$scale,0.6...2)
                control("显示区域",$area,0.2...1)
                Stepper("滚动耗时 \(Int(duration)) 秒",value:$duration,in:3...14)
            }
            Section("隐藏弹幕") {
                Toggle("滚动",isOn:$scroll)
                Toggle("顶部",isOn:$top)
                Toggle("底部",isOn:$bottom)
                Toggle("彩色",isOn:$color)
                TextField("屏蔽关键词，用逗号或换行分隔",text:$words,axis:.vertical).lineLimit(2...6)
            }
            Button("恢复默认样式") { scale = 1; duration = 7; area = 1; opacity = 0.9 }
        }.navigationTitle("弹幕设置")
    }
    private func control(_ title: String,_ value: Binding<Double>,_ range: ClosedRange<Double>) -> some View {
        VStack {
            LabeledContent(title,value:value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
            Slider(value:value,in:range,step:0.05)
        }
    }
}

struct CoinSheet: View {
    let item: Media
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
                    if paid < 2 && !done {
                        Picker("投币数量",selection:$count) {
                            Text("1 枚").tag(1)
                            if paid == 0 { Text("2 枚").tag(2) }
                        }.pickerStyle(.segmented)
                        Toggle("同时点赞",isOn:$like)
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
                do { paid = try await Service.shared.request(.getVideoRelation, ["aid":String(item.aid)])["coin"].int }
                catch { self.error = error.localizedDescription }
            }
    }
    private func send() async {
        guard let me = library.account, !sending, !done, let previous = paid, previous + count <= 2 else { return }
        sending = true; error = nil
        defer { sending = false }
        do {
            _ = try await Service.shared.owned(.coinVideo,["aid":String(item.aid),"multiply":String(count),"select_like":like ? "1" : "0"],user:me.id)
            paid = previous+count; done = true
        } catch { self.error = error.localizedDescription }
    }
}
struct SendBullet: View {
    let item: Media
    let time: Double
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
                if let message { Text(message).foregroundStyle(.red) }
            }.disabled(sending).navigationTitle("发送弹幕").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消") { close() }.disabled(sending) }
                    ToolbarItem(placement:.confirmationAction) { Button("发送") { Task { await send() } }.disabled(sending || text.trimmed.isEmpty) }
                }
        }.interactiveDismissDisabled(sending).presentationDetents([.medium,.large])
    }
    private func send() async {
        guard let me = library.account, !sending else { return }
        sending = true; defer { sending = false }
        let params = ["oid":String(item.cid),"aid":String(item.aid),"type":"1","msg":text.trimmed,"progress":String(Int(time*1000)),
                      "color":String(color),"fontsize":String(size),"mode":String(mode),"pool":"0","plat":"1"]
        do {
            _ = try await Service.shared.owned(.sendDanmaku, params,user:me.id)
            close()
        } catch { message = error.localizedDescription }
    }
}
struct LiveMessages: View {
    let room: Int
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @State private var roomID = 0
    @State private var lines: [LiveLine] = []
    @State private var error: String?
    @State private var draft = ""
    @State private var sending = false
    @State private var refresh = true
    @AppStorage("dmWords") private var words = ""
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Toggle("近期直播弹幕 · 自动刷新",isOn:$refresh).font(.subheadline.bold())
            HStack {
                TextField("发送直播弹幕",text:$draft).textFieldStyle(.roundedBorder)
                Button("发送") { Task { await send() } }.disabled(draft.trimmed.isEmpty || roomID == 0 || sending)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            if lines.isEmpty && error == nil { Text("暂无弹幕").font(.footnote).foregroundStyle(.secondary) }
            ForEach(lines.reversed()) { line in
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text(line.username).font(.footnote.bold()).foregroundStyle(.tint)
                    Text(line.text).font(.subheadline).textSelection(.enabled)
                }
            }
        }.task(id:"\(room)-\(phase)-\(refresh)") {
            guard phase == .active else { return }
            let actual = try? await Service.shared.request(.getLiveRoomInit,["id":String(room)])["room_id"].int
            roomID = (actual ?? 0) > 0 ? (actual ?? room) : room
            repeat {
                await load()
                if !refresh { break }
                do { try await Task.sleep(for:.seconds(10)) } catch { break }
            } while !Task.isCancelled
        }
    }
    private func load() async {
        do {
            let data = try await Service.shared.request(.getLiveDanmakuHistory, ["roomid":String(roomID)])
            let filter = BulletFilter(words,top:false,bottom:false,scroll:false,color:false)
            var ids = Set<String>()
            lines = data["room"].list.compactMap(LiveLine.init).filter { ids.insert($0.id).inserted && filter.allows(Bullet(text:$0.text)) }
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func send() async {
        guard let me = library.account else { library.showLogin = true; return }
        guard !sending, !draft.trimmed.isEmpty else { return }
        let text = draft
        sending = true; defer { sending = false }
        do {
            let fields = ["roomid":String(roomID),"msg":text,"color":"16777215","fontsize":"25","mode":"1","bubble":"0","rnd":String(Int(Date.now.timeIntervalSince1970))]
            _ = try await Service.shared.owned(.sendLiveDanmaku,fields,user:me.id)
            if text == draft { draft = "" }
            await load()
        } catch { self.error = error.localizedDescription }
    }
}
struct VideoSummary: View {
    let item: Media
    let engine: Transport
    @Environment(\.dismiss) private var close
    var body: some View {
        NavigationStack {
            RemoteBlock(api:.getAiConclusion,params:["bvid":item.bv,"cid":String(item.cid),"up_mid":String(item.mid)],signed:true) { data in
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
                .toolbar { Button("关闭") { close() } }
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
