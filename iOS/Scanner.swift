// GPL-3.0 · BiliPaiTransferScanner and OfficialQrAuthorizationContent, iOS platform adapters.
import SwiftUI
import VisionKit
import CoreImage.CIFilterBuiltins
import LocalAuthentication
import AVFoundation

private struct ScanCamera: UIViewControllerRepresentable {
    var found: (String) -> Void
    var failed: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context:Context) -> DataScannerViewController {
        let camera = DataScannerViewController(recognizedDataTypes:[.barcode(symbologies:[.qr])],
                                               qualityLevel:.accurate,recognizesMultipleItems:false,isHighlightingEnabled:true)
        camera.delegate = context.coordinator
        DispatchQueue.main.async { do { try camera.startScanning() } catch { failed() } }
        return camera
    }
    func updateUIViewController(_ camera:DataScannerViewController,context:Context) { context.coordinator.parent = self }
    static func dismantleUIViewController(_ camera:DataScannerViewController,coordinator:Coordinator) {
        camera.stopScanning(); camera.delegate = nil
    }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: ScanCamera
        init(_ parent: ScanCamera) { self.parent = parent }
        func dataScanner(_ dataScanner: DataScannerViewController,didAdd addedItems:[RecognizedItem],allItems:[RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let text = barcode.payloadStringValue { parent.found(text); break }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController,becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.failed()
        }
    }
}
struct ReaderCamera: View {
    let found: (String) -> Void
    @State private var ready = false
    @State private var failed = false
    var body: some View {
        Group {
            if failed { ContentUnavailableView("相机不可用",systemImage:"camera",description:Text("请在系统设置中允许相机权限，或改用手动输入。")) }
            else if ready { ScanCamera(found:found,failed:{ failed = true }) }
            else { ProgressView() }
        }.frame(minHeight:280).task {
            let granted = await AVCaptureDevice.requestAccess(for:.video)
            ready = granted && DataScannerViewController.isSupported && DataScannerViewController.isAvailable
            failed = !ready
        }
    }
}

struct TransferImage: View {
    let code: String
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage:image).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth:360).padding(12).background(.white,in:.rect(cornerRadius:14))
            } else { ProgressView() }
        }.privacySensitive().task(id:code) {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(code.utf8)
            filter.correctionLevel = "L"
            if let result = filter.outputImage?.transformed(by:.init(scaleX:6,y:6)),
               let cg = CIContext().createCGImage(result,from:result.extent) { image = UIImage(cgImage:cg) }
        }
    }
}

struct TransferScreen: View {
    let sending: Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var close
    @Environment(\.scenePhase) private var phase
    @State private var exchange:Task<Void,Never>?
    @State private var rotating = true
    @State private var local: Transfer?
    @State private var peer: TransferRequest?
    @State private var incoming: TransferAccount?
    @State private var chunks = ChunkBuffer()
    @State private var codes: [String] = []
    @State private var index = 0
    @State private var scanning = false
    @State private var message: String?
    @State private var busy = false
    @State private var confirmed = false
    @State private var expires = 0
    @State private var expired = false
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                if expired { Empty("本次传输已过期") { reset() } }
                else if !codes.isEmpty {
                    Text("请用接收设备依次扫描全部分块。").font(.headline)
                    if let code = codes.indices.contains(index) ? codes[index] : nil {
                        TransferImage(code:code).id(index)
                    }
                    HStack {
                        Button("上一张") { rotating = false; index = max(0,index-1) }.disabled(index == 0)
                        Spacer()
                        Text("\(index+1) / \(codes.count)").monospacedDigit()
                        Spacer()
                        Button("下一张") { rotating = false; index = min(index+1,max(0,codes.count-1)) }.disabled(index+1 >= codes.count)
                    }.buttonStyle(.bordered)
                    if codes.count > 1 {
                        Button { rotating.toggle() } label: {
                            Label(rotating ? "暂停轮换":"继续轮换",systemImage:rotating ? "pause.circle":"play.circle")
                        }
                        Text("可连续扫码。漏扫的分块会在下一轮再次显示。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("完成并清除传输码") { reset(); close() }
                } else if let account = incoming {
                    Label("传输已解密",systemImage:"lock.open").font(.headline)
                    Text("账号 UID \(String(account.mid))")
                    Button("验证账号并登录") { exchange = Task { await accept(account) } }.buttonStyle(.borderedProminent)
                    Button("取消并清除",role:.destructive) { reset() }
                } else if let request = peer {
                    Text("将 \(library.account?.name ?? "") 的登录状态交给另一台设备").font(.headline)
                    Text(request.code).font(.title.monospaced().bold())
                    Text("核对本人另一台设备上的指纹。接收方将能以你的身份使用账号。不要扫描他人发来的图片。")
                    Toggle("我已核对设备指纹一致",isOn:$confirmed)
                    Button("验证本机身份并生成传输码") { exchange = Task { await authorize(request) } }
                        .buttonStyle(.borderedProminent).disabled(!confirmed)
                    Button("重新扫描") { reset() }
                } else if scanning {
                    ReaderCamera(found:acceptCode).frame(height:360).clipShape(.rect(cornerRadius:18))
                    if chunks.total > 0 { Text("已接收 \(chunks.count) / \(chunks.total) 张") }
                    Button("停止扫描") { scanning = false }
                    if chunks.total > 0 {
                        Button("清空已扫分块并重新开始") { chunks = ChunkBuffer(); message = nil }
                    }
                } else if sending {
                    Text("先在本人另一台设备打开「登录 → 从另一台 BiliPai 接收登录」。")
                    Button("扫描接收请求") { scanning = true }.buttonStyle(.borderedProminent)
                } else if let local {
                    Text("请用已登录的 BiliPai 扫描请求码").font(.headline)
                    TransferImage(code:local.request.qr)
                    Text(local.request.code).font(.title3.monospaced().bold())
                    Button("扫描发送方的加密传输码") { scanning = true }.buttonStyle(.borderedProminent)
                }
                if busy { ProgressView() }
                if let message { Text(message).font(.callout).foregroundStyle(.red) }
                Text("仅传输本人登录会话。请求有效期 10 分钟。两台设备请当面操作，请勿截图或转发。不同系统的加密实现可能不兼容。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(20).disabled(busy)
        }
        .navigationTitle(sending ? "发送登录" : "接收登录").navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .opacity(phase == .active ? 1 : 0)
        .task { reset() }
        .task(id:"\(phase)-\(rotating)-\(codes.count)-\(expires)") {
            guard phase == .active,rotating,codes.count > 1 else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(Pai.qrDelayMS)) } catch { return }
                guard !Task.isCancelled,phase == .active,rotating,codes.count > 1,expires > Transfer.now else { return }
                index = (index+1) % codes.count
            }
        }
        .onChange(of:library.account?.id) {
            if sending { clear(); close() }
        }
        .task(id:expires) {
            guard expires > 0 else { return }
            let delay = max(0,expires - Transfer.now)
            do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
            if !Task.isCancelled { clear(); expired = true }
        }.onDisappear { clear() }
    }
    private func clear() {
        exchange?.cancel(); exchange = nil; rotating = true
        incoming = nil; local = nil; peer = nil; chunks = ChunkBuffer(); codes = []; index = 0
        scanning = false; confirmed = false; expires = 0
    }
    private func reset() {
        clear(); expired = false; message = nil
        if !sending {
            do { let key = try Transfer(); local = key; expires = key.request.expiresAt }
            catch { message = error.localizedDescription }
        }
    }
    private func acceptCode(_ text: String) {
        guard scanning else { return }
        message = nil
        do {
            if sending {
                let request = try TransferRequest.parse(text)
                peer = request; expires = request.expiresAt; scanning = false
            } else if let local, let full = try chunks.offer(text,request:local.request) {
                incoming = try local.open(full)
                self.local = nil; scanning = false
            }
        } catch { message = (error as? Failure)?.message ?? "无法校验加密传输码，请重新开始" }
    }
    private func authorize(_ request: TransferRequest) async {
        guard confirmed, let me = library.account, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let approved = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason:"允许把当前账号加密传输到已核对的本人设备")
            guard approved,!Task.isCancelled,request.expiresAt > Transfer.now,peer?.transferId == request.transferId,library.account?.id == me.id else { return }
            let encrypted = try await Service.shared.encryptedTransfer(request,owner:me.id)
            if !Task.isCancelled,request.expiresAt > Transfer.now,peer?.transferId == request.transferId,library.account?.id == me.id { codes = encrypted }
        } catch { message = error.localizedDescription }
    }
    private func accept(_ account: TransferAccount) async {
        guard !busy, expires > Transfer.now else { return }
        busy = true; defer { busy = false }
        do {
            let user = try await Service.shared.accept(account.cookies,expected:account.mid,transferExpiry:expires)
            clear(); library.select(user); library.showLogin = false
        } catch { message = error.localizedDescription }
    }
}

struct AuthorizeScanner: View {
    @State private var code: LoginCode?
    @State private var message: String?
    var body: some View {
        VStack(spacing:18) {
            if let code {
                Label(code.tv ? "TV 设备登录" : "网页设备登录",systemImage:code.tv ? "tv" : "desktopcomputer").font(.title2)
                Text("只为你本人正在使用的设备授权。请在哔哩哔哩官方页面核对账号、地点和设备后再决定是否确认。")
                Link("前往哔哩哔哩确认",destination:code.url).buttonStyle(.borderedProminent)
                Button("重新扫描") { self.code = nil }
            } else {
                ReaderCamera { value in
                    code = LoginCode(value)
                    message = code == nil ? "无法识别为官方登录二维码" : nil
                }.clipShape(.rect(cornerRadius:18))
                Text("扫描本人电脑网页或电视上的哔哩哔哩登录二维码。")
                if let message { Text(message).foregroundStyle(.red) }
            }
        }.padding().navigationTitle("扫码授权").navigationBarTitleDisplayMode(.inline)
    }
}
