// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai 710 · BpxChannelScreen / BpxMediaDetailSheet. The image button
// is separate from the card's navigation and playback actions.
import SwiftUI
import UIKit

struct BpxMediaCover:View {
    private typealias Policy = BpxMediaCoverPolicy
    private let access:BpxMediaAccess
    private let card:UUID
    private let hasAddress:Bool
    private let target:Policy.Target?
    private let size:Policy.Size
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var hidden = false
    @AppStorage(BpxMediaStore.revisionKey) private var revision = ""
    @State private var visit:UUID?
    @State private var permission = Policy.Permission.idle
    @State private var confirmation:Policy.Request?
    @State private var fetch:Task<Void,Never>?
    @State private var thumbnail:CGImage?

    init(access:BpxMediaAccess,card:UUID,raw:Wire,layout:BpxMediaChannelPolicy.Layout,
         detail:Bool = false,related:Bool = false) {
        self.access = access
        self.card = card
        let address = Policy.address(raw,detail:detail)
        hasAddress = !address.isEmpty
        target = Policy.Target(address)
        size = .init(list:layout == .list,poster:layout == .poster,detail:detail,
                     series:raw["mediaKind"].text == "series",related:related)
    }

    private var owner:Policy.Owner? {
        guard let visit,let target,phase == .active,!hidden,access.current(library) else { return nil }
        return .init(scope:access.scope,provider:access.source.provider,installation:access.installation,
                     revision:revision,card:card,visit:visit,target:target)
    }
    private var live:Policy.Owner? {
        guard UIApplication.shared.applicationState == .active,UIApplication.shared.isProtectedDataAvailable,
              revision == (UserDefaults.standard.string(forKey:BpxMediaStore.revisionKey) ?? "") else { return nil }
        return owner
    }
    private func clear() {
        permission = .idle
        confirmation = nil
        fetch?.cancel()
        fetch = nil
        thumbnail = nil
    }
    private func load(_ request:Policy.Request) {
        guard permission.confirm(request,current:live) else { return }
        // This is deliberately not a view task. Reappearing, rotating or
        // resuming cannot repeat an already confirmed network operation.
        fetch = Task { @MainActor in
            guard !Task.isCancelled,permission == .reading(request) else { return }
            guard live == request.owner else { clear(); return }
            let target = request.owner.target
            let image = try? await BpxImageFetch.thumbnail(target.url,allowed:[target.host])
            guard !Task.isCancelled,permission == .reading(request) else { return }
            fetch = nil
            guard permission.finish(request,current:live,success:image != nil) else { return }
            thumbnail = image
        }
    }
    private func tap(_ displayed:Policy.Owner?) {
        guard let displayed,displayed == live else { clear(); return }
        switch permission {
        case .reading,.shown:clear()
        case .idle,.failed:
            if let request = permission.ask(displayed) { confirmation = request }
        case .asking:break
        }
    }
    private func label(_ displayed:Policy.Owner?) -> String {
        guard let displayed else { return "封面不可用" }
        switch permission {
        case .reading(let request) where request.owner == displayed:return "取消加载"
        case .shown(let request) where request.owner == displayed:return "隐藏封面"
        case .failed(let request) where request.owner == displayed:return "重新授权"
        default:return "加载封面"
        }
    }
    @ViewBuilder private func artwork(_ displayed:Policy.Owner?) -> some View {
        if case .shown(let request) = permission,request.owner == displayed,let thumbnail {
            Image(decorative:thumbnail,scale:1).resizable().scaledToFill()
        } else {
            VStack(spacing:4) {
                if case .reading(let request) = permission,request.owner == displayed {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName:displayed == nil ? "photo" : "photo.badge.arrow.down")
                }
                Text(verbatim:label(displayed)).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(.secondary)
            .padding(4)
        }
    }
    var body:some View {
        if hasAddress {
            let displayed = owner
            Button { tap(displayed) } label: {
                Rectangle().fill(.quaternary)
                    .aspectRatio(CGFloat(size.ratio),contentMode:.fit)
                    .frame(width:size.width.map { CGFloat($0) })
                    .overlay { artwork(displayed) }
                    .clipShape(.rect(cornerRadius:10))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(displayed == nil)
            .accessibilityLabel(Text(verbatim:label(displayed)))
            .accessibilityIdentifier("bpx-media-cover")
            .alert(item:$confirmation) { request in
                Alert(title:Text("仅加载这张封面？"),
                      message:Text(verbatim:request.owner.target.origin +
                        "\n\n此站点会收到图片请求并看到你的网络地址。不会发送登录信息或保存图片。"),
                      primaryButton:.default(Text("仅加载一次")) { load(request) },
                      secondaryButton:.cancel(Text("取消")) { permission.decline(request) })
            }
            .onAppear { if visit == nil { visit = UUID() } }
            .onChange(of:displayed) { _,_ in clear() }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in clear() }
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in clear() }
            .onDisappear { visit = nil; clear() }
        }
    }
}
