// GPL-3.0 · NearbyDiscovery, NearbyProtocol and NearbyQrPairing.
import SwiftUI
import Network
import Darwin
import PhotosUI
import CoreImage.CIFilterBuiltins
import ImageIO
import Vision

// Bonjour only supplies a candidate. Identity and consent are checked again
// by the authenticated NearbySession connection, never by the service name.
@MainActor final class NearbyDiscovery:NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private typealias Peer = NearbyPolicy.Peer
    private static let type = "_bilipai._tcp"
    private static let domain = "local."
    private var browser:NetServiceBrowser?
    private var ownPin = ""
    private var services:[String:NetService] = [:]
    private var queue:[NetService] = []
    private var resolving:NetService?
    private var peers:[String:Peer] = [:]
    private var published:[Peer] = []
    var update:([NearbyPolicy.Peer])->Void = { _ in }

    static func service(_ peer:NearbyPolicy.Peer) -> NWListener.Service {
        let txt = NetService.data(fromTXTRecord:[
            "pin":Data(peer.pin.utf8),"name":Data(peer.name.utf8),"type":Data(peer.deviceType.utf8)
        ])
        return NWListener.Service(name:"BiliPai-" + String(peer.pin.prefix(8)),type:type,domain:domain,txtRecord:txt)
    }
    func start(own:NearbyPolicy.Peer) {
        stop()
        guard NearbyPolicy.hex(own.pin,64) else { return }
        ownPin = own.pin
        let source = NetServiceBrowser()
        browser = source
        source.delegate = self
        source.searchForServices(ofType:Self.type + ".",inDomain:Self.domain)
    }
    func stop() {
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        ownPin = ""
        for candidate in services.values { release(candidate) }
        services.removeAll()
        queue.removeAll()
        resolving = nil
        peers.removeAll()
        publish()
    }
    private func release(_ candidate:NetService) {
        candidate.delegate = nil
        candidate.stopMonitoring()
        candidate.stop()
    }
    private func discard(_ name:String) {
        if let old = services.removeValue(forKey:name) {
            if resolving === old { resolving = nil }
            queue.removeAll { $0 === old }
            release(old)
        }
        peers[name] = nil
    }
    private func resolveNext() {
        guard browser != nil,resolving == nil,!queue.isEmpty else { return }
        let next = queue.removeFirst()
        resolving = next
        next.delegate = self
        next.resolve(withTimeout:4)
    }
    private func publish() {
        // A dual-stack or multi-interface peer may have multiple service
        // records. Keep a stable, unique list for SwiftUI and pairing.
        var seen = Set<String>()
        let next = peers.keys.sorted().compactMap { peers[$0] }.filter { seen.insert($0.id).inserted }
        guard next != published else { return }
        published = next
        update(next)
    }
    func netServiceBrowser(_ browser:NetServiceBrowser,didFind service:NetService,moreComing:Bool) {
        guard browser === self.browser,service.domain.lowercased() == Self.domain,
              [Self.type,Self.type + "."].contains(service.type.lowercased()),
              !service.name.isEmpty,service.name.utf8.count <= 63,
              services.count < 32 || services[service.name] != nil else { return }
        discard(service.name)
        // Each announcement owns a distinct object. A callback from an old
        // service with the same name cannot repopulate a replacement.
        let candidate = NetService(domain:Self.domain,type:Self.type + ".",name:service.name)
        services[service.name] = candidate
        queue.append(candidate)
        resolveNext()
        publish()
    }
    func netServiceBrowser(_ browser:NetServiceBrowser,didRemove service:NetService,moreComing:Bool) {
        guard browser === self.browser else { return }
        discard(service.name)
        resolveNext()
        publish()
    }
    func netServiceBrowser(_ browser:NetServiceBrowser,didNotSearch errorDict:[String:NSNumber]) {
        if browser === self.browser { stop() }
    }
    func netService(_ sender:NetService,didNotResolve errorDict:[String:NSNumber]) {
        guard sender === resolving,services[sender.name] === sender else { return }
        discard(sender.name)
        resolveNext()
        publish()
    }
    func netServiceDidResolveAddress(_ sender:NetService) {
        guard sender === resolving,services[sender.name] === sender else { return }
        resolving = nil
        peers[sender.name] = candidate(sender,txt:sender.txtRecordData())
        if peers[sender.name] != nil { sender.startMonitoring() }
        else { discard(sender.name) }
        resolveNext()
        publish()
    }
    func netService(_ sender:NetService,didUpdateTXTRecord data:Data) {
        guard browser != nil,services[sender.name] === sender,sender !== resolving else { return }
        peers[sender.name] = candidate(sender,txt:data)
        publish()
    }
    private func candidate(_ service:NetService,txt:Data?) -> Peer? {
        guard let txt,txt.count <= 4096,(1024...65535).contains(service.port) else { return nil }
        let fields = NetService.dictionary(fromTXTRecord:txt)
        func text(_ key:String) -> String { fields[key].flatMap { String(data:$0,encoding:.utf8) } ?? "" }
        let pin = text("pin")
        guard pin != ownPin,NearbyPolicy.hex(pin,64),let addresses = service.addresses else { return nil }
        let hosts = addresses.prefix(32).compactMap { Self.numeric($0) }.filter { NearbyPolicy.local($0) }
        guard let host = hosts.first(where:{ $0.contains(".") }) ?? hosts.first else { return nil }
        let name = NearbyPolicy.clean(text("name"),40)
        let kind = text("type").lowercased()
        let result = Peer(id:String(pin.prefix(32)),name:name.isEmpty ? "BiliPai 设备" : name,
                          pin:pin,host:host,port:service.port,deviceType:["tablet","tv"].contains(kind) ? kind : "phone")
        return result.valid ? result : nil
    }
    private static func numeric(_ bytes:Data) -> String? {
        guard bytes.count >= 2 else { return nil }
        let family = Int32(bytes[bytes.startIndex+1])
        var buffer = [CChar](repeating:0,count:Int(INET6_ADDRSTRLEN))
        let size = socklen_t(buffer.count)
        if family == AF_INET,bytes.count >= MemoryLayout<sockaddr_in>.size {
            var ip = bytes.withUnsafeBytes { $0.loadUnaligned(as:sockaddr_in.self).sin_addr }
            guard inet_ntop(family,&ip,&buffer,size) != nil else { return nil }
        } else if family == AF_INET6,bytes.count >= MemoryLayout<sockaddr_in6>.size {
            var ip = bytes.withUnsafeBytes { $0.loadUnaligned(as:sockaddr_in6.self).sin6_addr }
            guard inet_ntop(family,&ip,&buffer,size) != nil else { return nil }
        } else { return nil }
        return String(cString:buffer)
    }
}

struct NearbyQR:View {
    let code:String
    @Environment(\.scenePhase) private var phase
    @State private var generated:(code:String,image:UIImage)?
    @State private var copied = false
    @State private var failed = false
    private nonisolated static func bitmap(_ raw:String) -> CGImage? {
        let encoder = CIFilter.qrCodeGenerator()
        encoder.message = Data(raw.utf8)
        encoder.correctionLevel = "M"
        guard let image = encoder.outputImage,image.extent.width > 0 else { return nil }
        let scale = max(1,(520/image.extent.width).rounded(.down))
        let output = image.transformed(by:.init(scaleX:scale,y:scale))
        return CIContext().createCGImage(output,from:output.extent)
    }
    var body:some View {
        VStack(spacing:12) {
            if phase == .active,NearbyPolicy.Code(code) != nil {
                if let generated,generated.code == code {
                    Image(uiImage:generated.image).interpolation(.none).resizable().scaledToFit()
                        .padding(14).frame(maxWidth:236).background(.white,in:.rect(cornerRadius:16))
                        .accessibilityLabel("设备接力配对二维码")
                } else if failed { Text("无法绘制二维码，请改用文字配对码。") }
                else { ProgressView("正在准备配对码") }
                Text("请用另一台设备的 BiliPai 扫描，仅与自己的设备配对。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(copied ? "已复制配对码" : "复制配对码",systemImage:copied ? "checkmark" : "doc.on.doc") {
                    guard phase == .active,NearbyPolicy.Code(code) != nil else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text":code]],
                        options:[.localOnly:true,.expirationDate:Date(timeIntervalSinceNow:60)])
                    copied = true
                }.buttonStyle(.borderless)
            }
        }
        .frame(maxWidth:.infinity)
        .privacySensitive()
        .task(id:code) {
            generated = nil
            copied = false
            failed = false
            guard NearbyPolicy.Code(code) != nil else { return }
            let raw = code
            let image = await Task.detached(priority:.userInitiated) { Self.bitmap(raw) }.value
            guard !Task.isCancelled else { return }
            if let image { generated = (raw,UIImage(cgImage:image)) }
            else { failed = true }
        }
    }
}

struct NearbyScan:View {
    let receive:(String)->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var selected:PhotosPickerItem?
    @State private var hint:String?
    @State private var finished = false
    @State private var live = false
    private func accept(_ raw:String) {
        guard live,!finished,phase == .active else { return }
        guard NearbyPolicy.Code(raw) != nil else {
            hint = "请扫描另一台设备生成的 BiliPai 接力配对码。"
            return
        }
        finished = true
        receive(raw)
    }
    private nonisolated static func recognize(_ bytes:Data) -> String? {
        guard !Task.isCancelled,(1...20*1024*1024).contains(bytes.count),
              let source = CGImageSourceCreateWithData(bytes as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:2048]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { return nil }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do { try VNImageRequestHandler(cgImage:image,options:[:]).perform([request]) }
        catch { return nil }
        let matches = Set((request.results ?? []).compactMap(\.payloadStringValue).filter { NearbyPolicy.Code($0) != nil })
        return matches.count == 1 ? matches.first : nil
    }
    private func inspect(_ item:PhotosPickerItem) async {
        defer { if !Task.isCancelled,selected == item { selected = nil } }
        guard let bytes = try? await item.loadTransferable(type:Data.self),!Task.isCancelled else {
            if !Task.isCancelled { hint = "无法读取图片，请重新选择。" }
            return
        }
        let raw = await Task.detached(priority:.userInitiated) { Self.recognize(bytes) }.value
        guard !Task.isCancelled,live,!finished,selected == item else { return }
        if let raw { accept(raw) }
        else { hint = "请选择只含一个有效接力配对码的清晰图片。" }
    }
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(spacing:16) {
                    Text("扫描另一台设备在「设备接力」中生成的配对二维码。")
                    if let hint { Text(verbatim:hint).foregroundStyle(.red).font(.callout) }
                    // ReaderCamera asks only on this user-presented scan page.
                    if live,!finished,selected == nil,phase != .background {
                        ReaderCamera { raw in
                            guard selected == nil else { return }
                            accept(raw)
                        }.frame(height:330).clipShape(.rect(cornerRadius:18))
                    } else if selected != nil { ProgressView("正在识别图片") }
                    PhotosPicker(selection:$selected,matching:.images) {
                        Label("从照片识别配对码",systemImage:"photo")
                    }.buttonStyle(.bordered).disabled(finished || selected != nil)
                }.frame(maxWidth:540).padding()
            }
            .navigationTitle("扫码配对").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { live = false; dismiss() }
                }
            }
        }
        .privacySensitive()
        .onAppear { live = true }
        .onDisappear { live = false }
        .task(id:selected) { if let selected { await inspect(selected) } }
    }
}
