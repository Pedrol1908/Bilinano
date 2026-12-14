// GPL-3.0 · SponsorBlockConfigStore: server, user id and per-category behavior.
import SwiftUI

struct SponsorBlockSettings: View {
    @State private var config = SponsorBlock.config()
    @State private var server = ""
    @State private var userID = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("启用社区片段", isOn: $config.enabled)
            } footer: {
                Text("片段由 SponsorBlock 兼容服务器提供，取段与自动跳过将在后续版本接入；这里先保存服务器、用户 ID 与每类片段的行为。")
            }
            Section("服务器") {
                TextField("服务器地址", text: $server).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("恢复默认") { server = SponsorBlock.defaultBase }
                if let hint = SponsorBlock.normalizeServerURL(server) {
                    Text("实际使用 " + SponsorBlock.resolveServerURL(server)).font(.caption).foregroundStyle(.secondary)
                    if hint != SponsorBlock.resolveServerURL(server) {
                        Text("旧地址会回落到默认服务器").font(.caption2).foregroundStyle(.secondary)
                    }
                } else {
                    Text("需要 http(s) 地址，不能带查询、锚点或账号").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("用户 ID") {
                TextField("至少 30 位字母数字", text: $userID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("随机生成") { userID = SponsorBlock.generateUserID() }
                if let problem = SponsorBlock.validateUserID(userID) {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("格式正确").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(SponsorBlock.categories, id: \.key) { category in
                    Picker(selection: Binding(get: { config.behavior(category.key) }, set: { value in
                        config.behaviors[category.key] = value.rawValue
                    })) {
                        ForEach(SponsorBehavior.allCases, id: \.self) { value in
                            Text(value.label).tag(value)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.title)
                            Text(category.detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("片段类别")
            } footer: {
                Text("“总是跳过”和“跳过一次”会自动跳到片段末尾；“手动跳过”“仅显示”“忽略”只记录或等待操作。")
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                Button("保存设置") { save() }
            }
        }
        .navigationTitle("社区片段")
        .onAppear {
            server = config.serverURL
            userID = config.userID.isEmpty ? SponsorBlock.generateUserID() : config.userID
        }
    }

    private func save() {
        config.serverURL = SponsorBlock.normalizeServerURL(server) ?? SponsorBlock.defaultBase
        config.userID = userID.trimmed
        if config.enabled, SponsorBlock.validateUserID(config.userID) != nil {
            message = "用户 ID 格式不正确，已保存但不会取段"
        } else {
            message = "已保存"
        }
        SponsorBlock.save(config)
    }
}
