// GPL-3.0 · IconSettingsScreen. The original artwork is packaged by actool.
import SwiftUI

struct IconSettings: View {
    @State private var current = UIApplication.shared.alternateIconName ?? "AppIcon"
    @State private var busy = false
    @State private var error: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section {
                ForEach(Pai.icons, id: \.0) { icon in
                    Button {
                        change(icon.0)
                    } label: {
                        HStack(spacing: 14) {
                            if let image = preview(icon.0) {
                                Image(uiImage: image).resizable().scaledToFit()
                                    .frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 12))
                            }
                            Text(icon.1).foregroundStyle(.primary)
                            Spacer()
                            if icon.0 == current { Image(systemName: "checkmark.circle.fill").accessibilityLabel("当前图标") }
                        }.padding(.vertical, 3).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(busy || current == icon.0 || !UIApplication.shared.supportsAlternateIcons)
                }
            } footer: {
                Text(UIApplication.shared.supportsAlternateIcons
                     ? "轻点切换主屏幕图标。明暗与着色由系统控制，Monet 使用上游的默认蓝色。"
                     : "当前设备或签名环境不允许更换图标。")
            }
        }.navigationTitle("应用图标")
            .onChange(of: phase) { if phase == .active { current = UIApplication.shared.alternateIconName ?? "AppIcon" } }
            .problem($error)
    }

    private func preview(_ name: String) -> UIImage? {
        if name != "AppIcon" { return UIImage(named:"PaiPreview-" + name) }
        let bundle = Bundle.main
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            let icons = bundle.object(forInfoDictionaryKey: key) as? [String:Any]
            let alt = icons?["CFBundleAlternateIcons"] as? [String:[String:Any]]
            let record = name == "AppIcon" ? icons?["CFBundlePrimaryIcon"] as? [String:Any] : alt?[name]
            if let files = record?["CFBundleIconFiles"] as? [String] {
                for file in files.reversed() { if let image = UIImage(named: file) { return image } }
            }
        }
        return UIImage(named: name + "60x60")
    }

    private func change(_ name: String) {
        guard !busy, current != name else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await UIApplication.shared.setAlternateIconName(name == "AppIcon" ? nil : name)
                current = UIApplication.shared.alternateIconName ?? "AppIcon"
            } catch { self.error = error.localizedDescription }
        }
    }
}
