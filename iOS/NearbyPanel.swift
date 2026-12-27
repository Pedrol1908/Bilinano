// GPL-3.0 · NearbyDevicesPanel, NearbyDeviceTransferCard and NearbyQrPairing.
import SwiftUI
import UIKit

struct NearbyPanel:View {
    private typealias Peer = NearbyPolicy.Peer
    private typealias Video = NearbyPolicy.Video
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.nearbyWindow) private var window
    @AppStorage("privateMode") private var privateMode = false
    private let session = NearbySession.shared
    private let presenters = NearbyPresenters.shared
    @State private var panelID = UUID()
    let preferSend:Bool
    init(preferSend:Bool = true) { self.preferSend = preferSend }
    private struct SendCard {
        let peer:Peer
        let item:Video
    }
    @State private var card:SendCard?
    @State private var presented = false
    @State private var editing = false
    @State private var name = ""
    @State private var manual = false
    @State private var input = ""
    @State private var portInput = ""
    @State private var editPort = false
    @State private var hint:String?
    @State private var scanning = false
    @State private var removing:Peer?
    @FocusState private var focused:Field?
    private enum Field:Hashable { case name,code,port }

    private var available:Bool {
        library.ready && !privateMode && !library.privacy.locked && !library.showLogin &&
            presenters.panel == panelID && presenters.front(window,library)
    }
    private var ready:Bool {
        available && phase == .active && session.enabled && !session.busy
    }
    private var trusted:[Peer] {
        let connected = session.online
        let local = Set(session.found.map(\.pin))
        func rank(_ pin:String) -> Int { connected.contains(pin) ? 0 : local.contains(pin) ? 1 : 2 }
        return session.peers.filter(\.valid).sorted { a,b in
            let first = rank(a.pin),second = rank(b.pin)
            if first != second { return first < second }
            let names = a.name.localizedStandardCompare(b.name)
            return names == .orderedSame ? a.pin < b.pin : names == .orderedAscending
        }
    }
    private var nearby:[Peer] {
        let known = Set(session.peers.map(\.pin))
        return session.found.filter { $0.valid && !known.contains($0.pin) }
    }
    private func resetEntry() {
        focused = nil
        input = ""
        hint = nil
        scanning = false
        manual = false
        portInput = ""
        editPort = false
        name = ""
        editing = false
        removing = nil
    }
    private func submit(_ raw:String) {
        guard ready else { return }
        guard NearbyPolicy.Code(raw) != nil else {
            hint = "配对码无效。请使用另一台设备刚生成的完整接力配对码。"
            return
        }
        resetEntry()
        session.pairCode(raw)
    }
    private func saveName(_ value:String) {
        let next = NearbyPolicy.clean(value,24)
        guard available,phase == .active,!session.busy,!next.isEmpty else { return }
        focused = nil
        editing = false
        name = ""
        if next != session.name { session.rename(next) }
    }
    private func icon(_ peer:Peer) -> String {
        switch peer.deviceType {
        case "tablet":return "ipad"
        case "tv":return "tv"
        default:return "iphone"
        }
    }
    private func device(_ peer:Peer,connected:Bool,found:Bool) -> some View {
        HStack(spacing:12) {
            Image(systemName:icon(peer)).font(.title2)
                .foregroundStyle(connected ? Color.green : Color.accentColor)
                .frame(width:32,height:38)
            VStack(alignment:.leading,spacing:3) {
                Text(verbatim:peer.name).font(.headline).lineLimit(2)
                Text(connected ? "已连接" : found ? "同一局域网" : "未连接")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:4)
            Text(verbatim:String(peer.pin.prefix(8)).uppercased())
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .accessibilityLabel("设备指纹前八位 \(peer.pin.prefix(8))")
        }
    }
    private func details(_ video:Video,same:Bool) -> String {
        var parts = [String]()
        if same { parts.append("同一内容") }
        if video.mediaType == "live" { parts.append("直播") }
        else {
            if video.mediaType == "bangumi" { parts.append("番剧") }
            parts.append(Format.clock(video.positionMs / 1000))
        }
        if !video.playing { parts.append("已暂停") }
        if video.audioOnly { parts.append("仅音频") }
        let preferences = video.preferenceSummary(speed:true)
        if !preferences.isEmpty { parts.append(preferences) }
        return parts.joined(separator:" · ")
    }
    private func preview(_ video:Video,same:Bool = false) -> some View {
        let title = NearbyPolicy.clean(video.title,200)
        let fallback = video.mediaType == "live" ? "直播间 \(video.roomId)" :
            video.mediaType == "bangumi" ? "番剧 \(video.epId)" : video.bvid
        return HStack(spacing:12) {
            if !video.cover.isEmpty,NearbyPolicy.cover(video.cover) == video.cover {
                Cover(video.cover).frame(width:88,height:54).clipShape(.rect(cornerRadius:8))
            } else {
                Image(systemName:video.audioOnly ? "headphones" : "play.rectangle")
                    .font(.title2).frame(width:64,height:48).background(.quaternary,in:.rect(cornerRadius:8))
            }
            VStack(alignment:.leading,spacing:4) {
                Text(verbatim:title.isEmpty ? fallback : title).font(.subheadline.weight(.medium)).lineLimit(2)
                Text(verbatim:details(video,same:same)).font(.caption).foregroundStyle(.secondary)
            }
        }.privacySensitive()
    }
    @ViewBuilder private var localSettings:some View {
        Section {
            Toggle("启用设备接力",isOn:Binding(get:{ session.enabled },set:{ enabled in
                guard phase == .active,available else { return }
                resetEntry()
                session.setEnabled(enabled)
            })).disabled(!available || phase != .active || session.busy)
                .accessibilityIdentifier("nearby-enable")
            if editing {
                TextField("设备名称",text:$name).focused($focused,equals:.name)
                    .autocorrectionDisabled().submitLabel(.done).onSubmit { saveName(name) }
                    .onChange(of:name) {
                        if name.utf16.count > 24 { name = NearbyPolicy.clean(name,24) }
                    }
                HStack {
                    Button("恢复默认") { saveName(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone") }
                    Spacer()
                    Button("取消") { focused = nil; editing = false; name = "" }
                    Button("保存") { saveName(name) }.disabled(NearbyPolicy.clean(name,24).isEmpty)
                }.buttonStyle(.borderless).disabled(session.busy)
            } else {
                Button {
                    name = session.name
                    editing = true
                    focused = .name
                } label: {
                    HStack {
                        Label("本机名称",systemImage:"pencil")
                        Spacer()
                        Text(verbatim:session.name).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.disabled(session.busy || !available)
            }
            if !session.status.isEmpty {
                Text(verbatim:session.status).font(.footnote).foregroundStyle(.secondary)
            }
            if session.busy,session.decision == nil,!session.receiving {
                HStack {
                    ProgressView().controlSize(.small)
                    Spacer()
                    Button("取消本次操作",role:.cancel) { session.cancel() }.buttonStyle(.borderless)
                }
            }
        } footer: {
            Text("两台设备需连接同一局域网。开启后，附近设备可发现本机名称。请只与自己的设备配对。")
        }
    }
    @ViewBuilder private func knownDevice(_ peer:Peer) -> some View {
        let connected = session.online.contains(peer.pin)
        let found = session.found.contains { $0.pin == peer.pin }
        VStack(alignment:.leading,spacing:12) {
            device(peer,connected:connected,found:found)
            if connected,let remote = session.remote[peer.pin],remote.valid {
                preview(remote,same:remote.key == session.current?.key)
                Button("在本机续播",systemImage:"arrow.down.to.line") {
                    guard ready,session.online.contains(peer.pin),session.remote[peer.pin]?.key == remote.key else { return }
                    session.pull(peer)
                }.buttonStyle(.bordered).disabled(!ready)
            }
            HStack(spacing:12) {
                if connected,let local = session.current,local.valid {
                    Button("发送当前播放",systemImage:"arrow.up.to.line") {
                        guard ready,session.online.contains(peer.pin),session.current?.key == local.key else { return }
                        card = SendCard(peer:peer,item:local)
                    }.buttonStyle(.borderedProminent).disabled(!ready)
                } else if !connected {
                    Button("连接",systemImage:"link") {
                        guard ready,session.peers.contains(where:{ $0.pin == peer.pin }) else { return }
                        session.connect(peer)
                    }.buttonStyle(.bordered).disabled(!ready)
                }
                Spacer()
                Button("解除配对",role:.destructive) { removing = peer }
                    .buttonStyle(.borderless).disabled(session.busy)
            }
        }.padding(.vertical,4)
    }
    @ViewBuilder private var devices:some View {
        if let current = session.current,current.valid {
            Section("本机当前播放") { preview(current) }
        }
        let list = trusted
        Section {
            if list.isEmpty { Text("还没有已配对的设备。").foregroundStyle(.secondary) }
            ForEach(list,id:\.pin) { peer in knownDevice(peer) }
            Toggle("自动接收已信任设备的播放",isOn:Binding(get:{ session.autoAccept },set:{ flag in
                guard ready else { return }
                session.setAutoAccept(flag)
            })).disabled(!ready).accessibilityIdentifier("nearby-auto-accept")
        } header: { Text("已配对设备 · \(list.count)") } footer: {
            Text("开启后，空闲时自动接收已配对设备发来的播放。已有播放或主动拉取时仍要确认。")
        }
        let nearby = self.nearby
        Section {
            if nearby.isEmpty {
                Text("尚未发现新设备。请在另一台设备上打开设备接力，或使用配对码。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(nearby,id:\.pin) { peer in
                VStack(alignment:.leading,spacing:8) {
                    device(peer,connected:false,found:true)
                    Button("请求配对",systemImage:"link.badge.plus") {
                        guard ready,self.nearby.contains(peer) else { return }
                        session.pair(peer)
                    }.buttonStyle(.bordered).disabled(!ready)
                }
            }
        } header: { Text("附近设备 · \(nearby.count)") } footer: {
            Text("设备名和短指纹仅供区分设备。配对时请核对两端显示的完整验证码。")
        }
    }
    @ViewBuilder private var pairing:some View {
        Section {
            if session.addresses.count > 1 {
                Picker("本机局域网地址",selection:Binding(get:{ session.localAddress },set:{ value in
                    guard ready,value != session.localAddress,session.addresses.contains(value),
                          NearbyPolicy.local(value) else { return }
                    resetEntry()
                    session.useAddress(value)
                })) {
                    if !session.addresses.contains(session.localAddress) {
                        Text("选择地址").tag(session.localAddress)
                    }
                    ForEach(session.addresses,id:\.self) { value in
                        Text(verbatim:value).font(.body.monospacedDigit()).tag(value)
                    }
                }
                .disabled(!ready).privacySensitive().accessibilityIdentifier("nearby-listen-address")
                Text("切换地址会断开当前连接，旧配对码随即失效。").font(.footnote).foregroundStyle(.secondary)
            }
            if session.addresses.contains(session.localAddress) {
                DisclosureGroup("本机监听端口",isExpanded:$editPort) {
                    Text(verbatim:"当前地址 \(session.localAddress):\(session.localPort)")
                        .font(.caption.monospacedDigit()).privacySensitive()
                    TextField("1024 到 65535",text:$portInput)
                        .keyboardType(.numberPad).focused($focused,equals:.port)
                        .onChange(of:portInput) {
                            if portInput.utf8.count > 5 { portInput = String(portInput.prefix(5)) }
                        }
                    HStack {
                        Button("恢复默认") { portInput = String(NearbyPolicy.port) }
                        Spacer()
                        Button("应用并重新监听") {
                            guard ready,NearbyPolicy.listenPort(portInput) != nil else { return }
                            let value = portInput
                            resetEntry()
                            session.usePort(value)
                        }.disabled(!ready || NearbyPolicy.listenPort(portInput) == nil)
                    }.buttonStyle(.borderless)
                    Text("仅本次开启期间有效。更换端口将断开现有连接，请在监听成功后重新生成配对码。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.disabled(!ready)
                .onChange(of:editPort) { if editPort { portInput = String(session.localPort) } }
            }
            Button("扫描另一台设备的二维码",systemImage:"qrcode.viewfinder") {
                guard ready else { return }
                resetEntry()
                scanning = true
            }.disabled(!ready).accessibilityIdentifier("nearby-scan")
            DisclosureGroup("输入配对码",isExpanded:$manual) {
                SecureField("完整接力配对码",text:$input)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focused,equals:.code).privacySensitive()
                    .onChange(of:input) {
                        if input.utf16.count > 2048 { input = ""; hint = "配对码过长，请重新复制。" }
                        else if !input.isEmpty { hint = nil }
                    }
                if let hint { Text(verbatim:hint).font(.footnote).foregroundStyle(.red) }
                Button("使用配对码连接") { submit(input) }
                    .disabled(!ready || input.isEmpty)
            }.onChange(of:manual) {
                if !manual { input = ""; hint = nil; focused = nil }
            }
            if let code = session.code {
                NearbyQR(code:code)
                Button("撤销本次配对码",role:.destructive) { session.revokeCode() }
            } else {
                Button("生成本机配对码",systemImage:"qrcode") {
                    guard ready else { return }
                    resetEntry()
                    session.makeCode()
                }.disabled(!ready).accessibilityIdentifier("nearby-make-code")
            }
        } header: { Text("扫码或手动配对") } footer: {
            Text("配对码最多有效 5 分钟，关闭面板时失效。请勿将配对码或截图分享给他人。")
        }
    }
    private func close() {
        resetEntry()
        dismiss()
    }
    private var management:some View {
            ScrollViewReader { proxy in
                Form {
                    if available {
                        if session.decision?.verification != nil {
                            NearbyDecision(session:session).id("nearby-decision")
                        }
                        localSettings
                        if session.enabled {
                            devices
                            pairing
                        }
                    } else {
                        ContentUnavailableView("设备接力暂不可用",systemImage:"lock",
                            description:Text("请解锁应用并返回普通浏览模式。"))
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of:session.decision?.id) {
                    if session.decision != nil {
                        resetEntry()
                        if session.decision?.verification != nil { proxy.scrollTo("nearby-decision",anchor:.top) }
                    }
                }
            }
            .navigationTitle("设备接力").navigationBarTitleDisplayMode(.inline)
    }
    var body:some View {
        NavigationStack {
            Group {
                if let card,available,session.decision == nil {
                    NearbySendStage(peer:card.peer,item:card.item) { self.card = nil }
                } else { management }
            }
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { close() } } }
        }
        .overlay {
            if available,let request = session.decision,request.verification == nil,let video = request.video,
               session.peers.contains(where:{ $0.pin == request.peer.pin }) {
                NearbyReceiveStage(question:request,video:video,inPanel:true).id(request.id)
            }
        }
        .interactiveDismissDisabled(session.decision?.video != nil)
        .privacySensitive()
        .sheet(isPresented:$scanning) {
            NearbyScan { raw in
                guard scanning else { return }
                scanning = false
                submit(raw)
            }
        }
        .confirmationDialog("解除此设备的配对？",isPresented:Binding(get:{ removing != nil },set:{
            if !$0 { removing = nil }
        }),titleVisibility:.visible,presenting:removing) { peer in
            Button("解除配对",role:.destructive) {
                guard ready,session.peers.contains(where:{ $0.pin == peer.pin }) else { return }
                session.forget(peer)
            }
            Button("取消",role:.cancel) {}
        } message: { peer in
            Text(verbatim:"将移除对「" + peer.name + "」的信任。再次接力前需要重新配对。")
        }
        .onAppear {
            presenters.openPanel(panelID,window:window,app:library)
            guard available else { close(); return }
            defer { presented = true }
            guard preferSend,!presented,ready,session.online.count == 1,let video = session.current,
                  let peer = trusted.first(where:{ session.online.contains($0.pin) }) else { return }
            card = SendCard(peer:peer,item:video)
        }
        .onChange(of:session.decision?.id) { if session.decision != nil { card = nil } }
        .onChange(of:session.busy) { if !session.busy,card != nil,session.working == nil { card = nil } }
        .onChange(of:session.enabled) { if !session.enabled { card = nil } }
        .onDisappear { resetEntry(); presenters.closePanel(panelID) }
        .onChange(of:session.receiving,initial:true) { _,receiving in if receiving { close() } }
        .onChange(of:session.enabled) { if !session.enabled { resetEntry() } }
        .onChange(of:library.historyScope) { close() }
        .onChange(of:available) { if !available { close() } }
        .onChange(of:phase) { if phase == .background { resetEntry() } }
    }
}
