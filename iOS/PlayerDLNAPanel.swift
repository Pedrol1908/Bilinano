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
    @State private var selected:PlayerDLNADevice?
    @State private var issue:String?
    @State private var submission:Task<Void,Never>?
    @State private var requestID:UUID?
    private var cast:PlayerDLNAController { engine.dlna }
    private var available:Bool {
        phase == .active && !library.privacy.locked && engine.canStartDLNA && !pending && !otherBusy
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
        } catch {
            guard !Task.isCancelled,available,search == ticket else { return }
            devices = []
            issue = error.localizedDescription
        }
    }
    private func send(to device:PlayerDLNADevice) {
        guard available,retryID == nil,let key = engine.source?.key else { return }
        let valid:Bool
        if device.googleRoute != nil {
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
                if requestID == id { pending = false; submission = nil; requestID = nil }
            }
            do {
                try await engine.sendDLNA(device,key:key)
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
        if let device = active.device { selected = device; return }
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
                if devices.contains(where:{ $0.device?.controlURL == device.controlURL }) {
                    devices.remove(at:index)
                    issue = "该电视已在设备列表中，请选择已显示名称的电视。"
                    return
                }
                devices[index] = resolved
                // A retry is a profile lookup, never implicit consent to cast.
                // Only the existing confirmation dialog can invoke send(to:).
                selected = device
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
    @ViewBuilder private var targets:some View {
        if engine.offline {
            Text("离线视频请使用 AirPlay。局域网投屏不会上传本机缓存。")
        } else if pending {
            ProgressView("正在取得线路并等待电视确认…")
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
                if PlayerGoogleCast.linked {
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
            if !engine.canStartDLNA {
                Text("请在普通视频或番剧播放就绪后使用。请先关闭 AirPlay、画中画或其他专用线路。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(devices) { row in candidate(row) }
            ForEach(receivers) { row in
                Button {
                    guard available,selected == nil,receivers.contains(row) else { return }
                    search = nil
                    issue = nil
                    selected = row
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
                PlayerDLNAControls(engine:engine,id:id,device:device).id(id)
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
                            titleVisibility:.visible,presenting:selected) { device in
            Button("投送并播放") { send(to:device) }
            Button("取消",role:.cancel) {}
        } message: { device in
            Text("将《\(engine.label)》的临时播放地址、标题和作者发给 \(device.name)（\(device.location.host ?? "")）。投屏期间在本页切换清晰度或分集时，电视会跟随切换。如果需要手机中转，将临时开放仅限这台电视的播放地址。局域网传输可能未加密，请只选择可信电视。")
        }
        .onChange(of:engine.source?.key) { cancelSearch(clear:true); cancelRequest() }
        .onChange(of:otherBusy) { if otherBusy { cancelSearch(clear:true) } }
        .onChange(of:phase) {
            if phase != .active { cancelSearch(clear:true) }
            if phase == .background { cancelRequest() }
        }
        .onChange(of:cast.active) { if cast.active { cancelSearch(clear:true) } }
        .onChange(of:library.privacy.locked) { if library.privacy.locked { cancelSearch(clear:true); cancelRequest() } }
        .onChange(of:library.historyScope) { cancelSearch(clear:true); cancelRequest() }
        .onDisappear { cancelSearch(clear:true); cancelRequest() }
    }
}

private struct PlayerDLNAControls:View {
    let engine:Transport
    let id:UUID
    let device:PlayerDLNADevice
    @State private var preview:Double?
    @State private var dragging = false
    @State private var askDisconnect = false
    @Environment(\.scenePhase) private var phase
    @Environment(Library.self) private var library
    private var cast:PlayerDLNAController { engine.dlna }
    private var current:Bool {
        phase == .active && !library.privacy.locked && engine.seat.ownsDetail &&
        cast.sessionID == id && cast.device == device && !cast.busy
    }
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
            if cast.busy { ProgressView("等待电视响应") }
            else if cast.isBuffering { Text("电视正在缓冲") }
            else { Text(cast.isPlaying ? "电视正在播放" : "电视未在播放") }
            progress
            HStack {
                if cast.canSeek { button("快退 15 秒","gobackward.15") { jump(cast.position-15) } }
                Spacer()
                let pause = cast.isPlaying || cast.isBuffering
                button(pause ? "暂停电视" : "播放电视",pause ? "pause.fill" : "play.fill",action:toggle)
                Spacer()
                if cast.canSeek { button("快进 15 秒","goforward.15") { jump(cast.position+15) } }
            }
            if let issue = cast.issue { Text(verbatim:issue).font(.footnote).foregroundStyle(.secondary) }
        }
        Button("停止电视播放",role:.destructive) {
            Task { @MainActor in
                guard current else { return }
                let time = cast.position,key = engine.source?.key
                if await cast.stop(id),cast.sessionID == nil,key == engine.source?.key,
                   engine.ready,engine.seat.ownsDetail,!engine.playing,time > 0,time < engine.duration {
                    engine.seek(time)
                }
            }
        }.disabled(!current)
        Button(cast.relaying ? "断开控制并关闭中转" : "仅断开控制") { askDisconnect = true }.disabled(!current)
            .confirmationDialog(cast.relaying ? "断开后电视将无法继续读取中转视频。" : "断开后电视可能继续播放。",isPresented:$askDisconnect,titleVisibility:.visible) {
                Button("断开控制",role:.destructive) { if current { cast.disconnect() } }
                Button("取消",role:.cancel) {}
            }
            .onChange(of:phase) { if phase != .active { dragging = false; preview = nil; askDisconnect = false } }
            .onChange(of:cast.canSeek) { if !cast.canSeek { dragging = false; preview = nil } }
    }
}
