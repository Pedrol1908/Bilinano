// GPL-3.0 · BiliPai DlnaCastPlugin, VideoPlayerOverlay and SsdpCastClient.
import SwiftUI

struct PlayerDLNAPanel:View {
    let engine:Transport
    @Binding var pending:Bool
    let otherBusy:Bool
    @Environment(\.scenePhase) private var phase
    @Environment(Library.self) private var library
    @State private var devices:[PlayerDLNACandidate] = []
    @State private var googleSearch = false
    @State private var receivers:[PlayerDLNADevice] = []
    @State private var retryID:UUID?
    @State private var retryLocation:URL?
    @State private var retryTask:Task<Void,Never>?
    @State private var search:UUID?
    private typealias Selection = PlayerCastContinuationPolicy.Selection
    private struct Choice {
        let device:PlayerDLNADevice
        let selection:Selection
        let label:String
        var button:String {
            switch selection.purpose {
            case .connect:return "投送并播放"
            case .move:return "切换电视"
            case .reload:return "重新投送"
            }
        }
        var message:String {
            var text = "将《\(label)》的临时播放地址、标题和作者发给 \(device.name)（\(device.location.host ?? "")）。"
            switch selection.purpose {
            case .connect:text += "在本页切换清晰度或分集时，电视会跟随切换。"
            case .move:text += "切换前会读取原电视的最新进度和播放状态。新电视确认后，会尝试暂停原电视并关闭原中转。"
            case .reload:text += "将用本页视频替换电视上的内容。暂停时保留暂停状态，电视报错时会重试播放。"
            }
            return text + "如需手机中转，将临时开放仅限这台电视的播放地址。局域网传输可能未加密，请只选择可信电视。"
        }
    }
    @State private var selected:Choice?
    @State private var switching:Selection?
    @State private var issue:String?
    @State private var submission:Task<Void,Never>?
    @State private var requestID:UUID?
    private var cast:PlayerDLNAController { engine.dlna }
    private var visibleDevices:[PlayerDLNACandidate] {
        guard let switching else { return devices }
        return devices.filter { row in
            row.id != switching.previous?.device.location && row.device.map { switching.accepts($0) } != false
        }
    }
    private var available:Bool {
        guard phase == .active,!library.privacy.locked,!pending,!otherBusy else { return false }
        if let switching { return engine.televisionSelection(.move) == switching }
        return engine.televisionSelection(.connect) != nil
    }
    private func offer(_ device:PlayerDLNADevice,reload:Bool = false) {
        let purpose:Selection.Purpose = reload ? .reload : switching == nil ? .connect : .move
        guard selected == nil,!pending,!otherBusy,phase == .active,!library.privacy.locked,
              let selection = engine.televisionSelection(purpose),selection.accepts(device),
              purpose != .move || selection == switching else { return }
        selected = Choice(device:device,selection:selection,label:engine.label)
    }
    private func cancelSearch(clear:Bool) {
        retryID = nil
        retryLocation = nil
        retryTask?.cancel()
        retryTask = nil
        search = nil
        if clear { selected = nil; devices = []; receivers = []; googleSearch = false; issue = nil }
    }
    private func cancelRequest() {
        switching = nil
        requestID = nil
        submission?.cancel()
        submission = nil
        pending = false
    }
    private func discover(_ ticket:UUID) async {
        guard available,search == ticket else { if search == ticket { search = nil }; return }
        defer { if search == ticket { search = nil } }
        do {
            if googleSearch {
                try await PlayerGoogleCast.discover { batch in
                    guard available,search == ticket else { return }
                    receivers = batch
                }
                guard !Task.isCancelled,available,search == ticket else { return }
                if receivers.isEmpty { issue = "未找到 Google Cast 设备。请检查本地网络权限和 Wi-Fi 连接。" }
                return
            }
            let results = try await PlayerDLNADiscovery.discover { batch in
                guard available,search == ticket else { return }
                devices = batch
            }
            guard !Task.isCancelled,available,search == ticket else { return }
            devices = results
            if results.isEmpty { issue = "未找到可用的电视。请检查同一局域网、电视上的 DLNA 功能及本地网络和多播权限。" }
            else if switching != nil,visibleDevices.isEmpty { issue = "仅找到正在使用的电视，请开启另一台电视的 DLNA 后重新搜索。" }
        } catch {
            guard !Task.isCancelled,available,search == ticket else { return }
            devices = []
            issue = error.localizedDescription
        }
    }
    private func send(_ choice:Choice) {
        let device = choice.device
        guard phase == .active,!library.privacy.locked,retryID == nil,!pending,!otherBusy,
              choice.selection == engine.televisionSelection(choice.selection.purpose),
              choice.selection.accepts(device) else {
            issue = "投屏设备或播放内容已变化，请重新选择"
            return
        }
        let valid:Bool
        if choice.selection.purpose == .reload {
            valid = cast.device == device
        } else if device.googleRoute != nil {
            valid = googleSearch && receivers.contains(device)
        } else {
            valid = devices.first(where:{ $0.device == device })?.current == true
        }
        guard valid else {
            cancelSearch(clear:true)
            issue = "局域网连接已变化，请重新搜索电视。"
            return
        }
        let id = UUID()
        requestID = id
        pending = true
        issue = nil
        search = nil
        submission = Task { @MainActor in
            defer {
                if requestID == id { switching = nil; pending = false; submission = nil; requestID = nil }
            }
            do {
                try await engine.sendDLNA(device,selection:choice.selection)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled,requestID == id else { return }
                issue = (error as? Failure)?.localizedDescription ?? "无法取得适合电视的音视频地址，已保留本机播放。"
            }
        }
    }
    private func select(_ row:PlayerDLNACandidate) {
        guard available,retryID == nil,selected == nil,
              let active = devices.first(where:{ $0.id == row.id }),active.device == row.device else { return }
        guard active.current else {
            cancelSearch(clear:true)
            issue = "局域网连接已变化，请重新搜索电视。"
            return
        }
        guard active.device != nil || !active.loading || search == nil else { return }
        // Freeze this snapshot. A late result from the old scan cannot
        // change the target shown in the confirmation dialog.
        search = nil
        issue = nil
        if let device = active.device { offer(device); return }
        guard let key = engine.source?.key else { return }
        let ticket = UUID(),scope = library.historyScope
        retryID = ticket
        retryLocation = active.id
        retryTask = Task { @MainActor in
            defer {
                if retryID == ticket { retryID = nil; retryLocation = nil; retryTask = nil }
            }
            do {
                let resolved = try await PlayerDLNADiscovery.retry(active)
                guard !Task.isCancelled,retryID == ticket,available,scope == library.historyScope,
                      key == engine.source?.key,selected == nil,
                      let index = devices.firstIndex(where:{ $0.id == active.id && $0.device == nil }) else { return }
                guard let resolved,let device = resolved.device else {
                    devices.remove(at:index)
                    issue = "该设备未提供可用的 DLNA 播放服务，请检查电视设置。"
                    return
                }
                guard resolved.current else {
                    issue = "局域网连接已变化，请重新搜索电视。"
                    return
                }
                if let switching,!switching.accepts(device) {
                    devices.remove(at:index)
                    issue = "此设备就是当前电视，请选择其他电视。"
                    return
                }
                if devices.contains(where:{ $0.device?.sameRenderer(as:device) == true }) {
                    devices.remove(at:index)
                    issue = "该电视已在设备列表中，请选择已显示名称的电视。"
                    return
                }
                devices[index] = resolved
                // A retry is a profile lookup, never implicit consent to cast.
                // Only the existing confirmation dialog can invoke send(to:).
                offer(device)
            } catch {
                guard !Task.isCancelled,retryID == ticket,available,scope == library.historyScope,
                      key == engine.source?.key else { return }
                issue = "仍无法读取设备信息。请检查电视的 DLNA 服务，再点击设备重试。"
            }
        }
    }
    private func candidate(_ row:PlayerDLNACandidate) -> some View {
        let reading = row.device == nil && ((row.loading && search != nil) || retryLocation == row.id)
        return Button { select(row) } label: {
            HStack {
                VStack(alignment:.leading,spacing:3) {
                    if let device = row.device {
                        Text(verbatim:device.name).lineLimit(1)
                        let detail = [device.model,device.location.host].compactMap { $0 }.joined(separator:" · ")
                        Text(verbatim:detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("DLNA 设备 · \(row.host)").lineLimit(1)
                        Text(reading ? "正在读取设备信息…" : "设备信息暂不可用，点击重试")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if reading { ProgressView().controlSize(.small) }
                else if row.device == nil { Image(systemName:"arrow.clockwise") }
            }
        }
        .disabled(!available || reading || retryID != nil)
        .accessibilityIdentifier(row.device == nil ? "pai-dlna-candidate" : "pai-dlna-device")
    }
    @ViewBuilder private var cancelSubmission:some View {
        if let ticket = requestID {
            Button("取消等待",role:.cancel) {
                guard pending,requestID == ticket,phase == .active else { return }
                cancelRequest()
            }.accessibilityIdentifier("pai-dlna-cancel-submission")
            Text("取消后会关闭尚未确认的中转。电视已收到的操作无法撤回。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var targets:some View {
        if engine.offline {
            Text("离线视频请使用 AirPlay。局域网投屏不会上传本机缓存。")
        } else if pending {
            ProgressView(cast.checkingReceiver ? "正在读取目标电视的设备信息…" : "正在取得线路并等待电视确认…")
            cancelSubmission
        } else {
            if search != nil {
                HStack {
                    ProgressView("正在搜索局域网设备")
                    Spacer()
                    Button("取消") { cancelSearch(clear:true) }
                }
            } else {
                Button {
                    guard available else { return }
                    cancelSearch(clear:true)
                    search = UUID()
                } label: {
                    Label(devices.isEmpty ? "搜索 DLNA 电视" : "重新搜索 DLNA 电视",systemImage:"tv.and.mediabox")
                }.disabled(!available).accessibilityIdentifier("pai-dlna-search")
                if switching == nil,PlayerGoogleCast.linked {
                    Button {
                        guard available else { return }
                        cancelSearch(clear:true)
                        googleSearch = true
                        search = UUID()
                    } label: {
                        Label("搜索 Google Cast 设备",systemImage:"tv")
                    }.disabled(!available).accessibilityIdentifier("pai-google-cast-search")
                }
            }
            if !available && switching == nil {
                Text("请在普通视频或番剧播放就绪后使用。请先关闭 AirPlay、画中画或其他专用线路。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(visibleDevices) { row in candidate(row) }
            ForEach(receivers) { row in
                Button {
                    guard available,selected == nil,receivers.contains(row) else { return }
                    search = nil
                    issue = nil
                    offer(row)
                } label: {
                    VStack(alignment:.leading,spacing:3) {
                        Text(verbatim:row.name).lineLimit(1)
                        Text(verbatim:["Google Cast",row.model,row.location.host].compactMap { $0 }.joined(separator:" · "))
                            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.disabled(!available).accessibilityIdentifier("pai-google-cast-device")
            }
            if let message = issue ?? cast.issue {
                Text(verbatim:message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    var body:some View {
        Section {
            if let id = cast.sessionID,let device = cast.device {
                if switching != nil {
                    Button("返回原电视控制") { switching = nil; cancelSearch(clear:true) }
                        .disabled(pending)
                    targets
                } else {
                    PlayerDLNAControls(engine:engine,id:id,device:device,submitting:pending) {
                        cancelRequest()
                        cast.disconnect()
                    }.id(id).disabled(otherBusy)
                    if pending {
                        ProgressView("正在取得投屏线路…")
                        cancelSubmission
                    } else {
                        if let selection = engine.televisionSelection(.move) {
                            Button("切换到其他 DLNA 电视",systemImage:"tv.and.mediabox") {
                                guard phase == .active,!otherBusy,selection == engine.televisionSelection(.move) else { return }
                                cancelSearch(clear:true)
                                switching = selection
                                search = UUID()
                            }.accessibilityIdentifier("pai-dlna-switch")
                        }
                        if engine.televisionSelection(.reload) != nil {
                            Button("将本页视频重新投送到电视",systemImage:"arrow.clockwise") { offer(device,reload:true) }
                                .accessibilityIdentifier("pai-dlna-reload")
                        }
                        if let issue { Text(verbatim:issue).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            } else { targets }
        } header: {
            Label(PlayerGoogleCast.linked ? "DLNA 与 Google Cast" : "DLNA",systemImage:"tv")
        } footer: {
            if cast.relaying {
                Text("正在通过本机中转。请保持应用前台及网络连接。断开控制、退出播放或切换账号会关闭中转。")
            } else if cast.active {
                Text("关闭此面板后仍能从播放页操作电视。退出视频或切换账号会断开控制，电视可能继续播放。")
            } else if !engine.offline {
                Text("仅搜索同一局域网中的设备，需要本地网络和多播权限。优先使用电视直链。分离音视频可能需要手机中转和电视支持 DASH。")
            }
        }
        .task(id:search) { if let search { await discover(search) } }
        .confirmationDialog("确认投屏",isPresented:Binding(get:{ selected != nil },set:{ if !$0 { selected = nil } }),
                            titleVisibility:.visible,presenting:selected) { choice in
            Button(choice.button) { send(choice) }
            Button("取消",role:.cancel) {}
        } message: { choice in
            Text(verbatim:choice.message)
        }
        .onChange(of:cast.sessionID) { switching = nil; cancelSearch(clear:true) }
        .onChange(of:engine.televisionSelection(.move)) { _,next in
            if !pending,let switching,switching != next { self.switching = nil; cancelSearch(clear:true) }
        }
        .onChange(of:engine.source?.key) { cancelSearch(clear:true); cancelRequest() }
        .onChange(of:otherBusy) { if otherBusy { cancelSearch(clear:true) } }
        .onChange(of:phase) {
            if phase != .active { switching = nil; cancelSearch(clear:true) }
            if phase == .background { cancelRequest() }
        }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { cancelSearch(clear:true); cancelRequest() } }
        .onChange(of:library.historyScope) { cancelSearch(clear:true); cancelRequest() }
        .onDisappear { cancelSearch(clear:true); cancelRequest() }
    }
}

private struct PlayerDLNAControls:View {
    let engine:Transport
    let id:UUID
    let device:PlayerDLNADevice
    let submitting:Bool
    let disconnect:() -> Void
    @State private var preview:Double?
    @State private var dragging = false
    @State private var askDisconnect = false
    @Environment(\.scenePhase) private var phase
    @Environment(Library.self) private var library
    private var cast:PlayerDLNAController { engine.dlna }
    private var attached:Bool {
        phase == .active && !library.privacy.locked && engine.seat.ownsDetail &&
        cast.sessionID == id && cast.device == device
    }
    private var current:Bool { attached && !submitting && !cast.busy && !cast.contact.suspended }
    private func jump(_ time:Double) {
        guard current,cast.canSeek,time.isFinite else { return }
        Task { @MainActor in
            guard current else { return }
            await cast.seek(time,session:id)
        }
    }
    private func button(_ title:String,_ symbol:String,action:@escaping () -> Void) -> some View {
        Button(action:action) {
            Label(title,systemImage:symbol).labelStyle(.iconOnly).font(.title2).frame(minWidth:48,minHeight:48)
        }.buttonStyle(.borderless).disabled(!current)
    }
    private func toggle() {
        guard current else { return }
        let pause = cast.isPlaying || cast.isBuffering
        Task { @MainActor in
            guard current else { return }
            if pause { await cast.pause(id) }
            else if await cast.play(id),cast.sessionID == id,engine.seat.ownsDetail { engine.pause() }
        }
    }
    private var progress:some View {
        let seconds = preview ?? cast.position
        return VStack(spacing:4) {
            if cast.canSeek,cast.duration > 0 {
                Slider(value:Binding(get:{ min(cast.duration,max(0,seconds)) },set:{ next in
                    if dragging { preview = next } else { jump(next) }
                }),in:0...cast.duration,onEditingChanged:{ active in
                    if active { dragging = true; preview = nil }
                    else {
                        dragging = false
                        if let preview { jump(preview) }
                        preview = nil
                    }
                })
                .disabled(!current).accessibilityLabel("电视播放进度")
            }
            HStack {
                Text(Format.clock(Int(seconds)))
                Spacer()
                if cast.duration > 0 { Text(Format.clock(Int(cast.duration))) }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text(verbatim:device.name).font(.headline)
            Text(verbatim:cast.title).lineLimit(2)
            if cast.checkingReceiver { ProgressView("正在确认电视的设备信息…") }
            else if cast.busy { ProgressView("等待电视响应") }
            else if cast.contact == .unreachable {
                Label("暂时联系不上电视，正在重试",systemImage:"wifi.exclamationmark")
                    .accessibilityIdentifier("pai-dlna-unreachable")
                Text("已暂停遥控。连续 30 秒收不到状态和进度时，将断开本机控制。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if cast.contact == .unconfirmed {
                Label("电视在线，无法确认当前视频",systemImage:"questionmark.video")
                    .accessibilityIdentifier("pai-dlna-unconfirmed")
                Text("正在等待电视返回原视频地址。若电视不提供地址，请断开控制后重新选择设备。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            else if cast.failedAtReceiver { Label("电视报告播放错误",systemImage:"exclamationmark.triangle") }
            else if cast.isBuffering { Text("电视正在缓冲") }
            else { Text(cast.isPlaying ? "电视正在播放" : "电视未在播放") }
            if cast.contact == .legacy {
                Label("此电视不返回视频地址",systemImage:"info.circle")
                    .font(.subheadline).accessibilityIdentifier("pai-dlna-legacy")
                Text("可以手动遥控。为避免操作其他视频，切换电视、重新投送和回到本机续播暂不可用。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !cast.contact.suspended {
                progress
                HStack {
                    if cast.canSeek { button("快退 15 秒","gobackward.15") { jump(cast.position-15) } }
                    Spacer()
                    let pause = cast.isPlaying || cast.isBuffering
                    button(pause ? "暂停电视" : "播放电视",pause ? "pause.fill" : "play.fill",action:toggle)
                    Spacer()
                    if cast.canSeek { button("快进 15 秒","goforward.15") { jump(cast.position+15) } }
                }
            }
            if let issue = cast.issue { Text(verbatim:issue).font(.footnote).foregroundStyle(.secondary) }
        }
        if cast.contact.identified,let selection = engine.televisionQualitySelection,selection.previous?.session == id {
            Menu {
                ForEach(engine.qualityMenu.filter { $0.id > 0 }) { row in
                    Button {
                        guard current,!dragging else { return }
                        engine.selectTelevisionQuality(row,selection:selection)
                    } label: {
                        if row.id == selection.owner.quality { Label(row.title,systemImage:"checkmark") }
                        else { Text(verbatim:row.title) }
                    }.disabled(!row.available || row.id == selection.owner.quality)
                }
            } label: {
                HStack {
                    Text("投屏清晰度")
                    Spacer()
                    Text(verbatim:engine.qualityTitle(selection.owner.quality))
                }
            }.disabled(!current || dragging).accessibilityIdentifier("pai-dlna-quality")
        }
        if let q = engine.televisionQuality {
            Text(verbatim:"电视线路 · " + (Pai.quality[q] ?? String(q)))
                .font(.footnote).foregroundStyle(.secondary)
        }
        if let position = cast.pendingPosition,cast.canSeek,position < cast.duration {
            Button("重试定位到 \(Format.clock(Int(position)))") {
                guard current,cast.pendingPosition == position else { return }
                jump(position)
            }.disabled(!current).accessibilityIdentifier("pai-dlna-retry-seek")
        }
        if cast.contact.identified,engine.canReturnFromTelevision {
            Button("停止电视并在本机继续播放",systemImage:"iphone") {
                Task { @MainActor in
                    guard current else { return }
                    await engine.stopTelevision(id,resume:true)
                }
            }.disabled(!current).accessibilityIdentifier("pai-dlna-return")
        }
        Button("停止电视播放",role:.destructive) {
            Task { @MainActor in
                guard current else { return }
                await engine.stopTelevision(id)
            }
        }.disabled(!current)
        let command = cast.commandID
        Button(cast.hasLocalRelay ? "断开控制并关闭中转" : "仅断开控制") {
            if attached,command == cast.commandID { askDisconnect = true }
        }.disabled(!attached)
            .confirmationDialog(cast.hasLocalRelay ? "断开后将关闭当前和准备中的中转，电视无法继续读取中转视频。" : "断开后电视可能继续播放。",isPresented:$askDisconnect,titleVisibility:.visible) {
                Button("断开控制",role:.destructive) {
                    if attached,command == cast.commandID { disconnect() }
                }
                Button("取消",role:.cancel) {}
            }
            .onChange(of:cast.commandID) { askDisconnect = false }
            .onChange(of:phase) { if phase != .active { dragging = false; preview = nil; askDisconnect = false } }
            .onChange(of:cast.canSeek) { if !cast.canSeek { dragging = false; preview = nil } }
    }
}
