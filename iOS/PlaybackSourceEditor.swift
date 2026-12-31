// GPL-3.0 · BiliPai PiliPlayerMenuSession.editUrls.
import SwiftUI

struct PlaybackSourceEditor:View {
    let engine:Transport
    let form:PlaybackSourceEdit.Form
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var close
    @State private var picture:String
    @State private var sound:String
    @State private var message:String?
    @State private var loading = false
    @State private var operation:Task<Void,Never>?

    init(engine:Transport,form:PlaybackSourceEdit.Form) {
        self.engine = engine
        self.form = form
        _picture = State(initialValue:form.current.video.absoluteString)
        _sound = State(initialValue:form.current.audio?.absoluteString ?? "")
    }
    private var proposed:PlaybackSourceEdit.Links? { .init(picture:picture,sound:sound) }
    private func input(_ title:String,_ value:Binding<String>,id:String) -> some View {
        TextField(title,text:value,axis:.vertical)
            .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
            .font(.callout.monospaced()).lineLimit(2...5).privacySensitive().disabled(loading)
            .accessibilityLabel(title).accessibilityIdentifier(id)
    }
    private func apply(_ links:PlaybackSourceEdit.Links) {
        guard !loading,phase == .active else { return }
        loading = true
        message = nil
        operation = Task { @MainActor in
            let result = await engine.applySourceEdit(links,form:form)
            guard !Task.isCancelled else { return }
            operation = nil
            loading = false
            if let result { message = result } else { close() }
        }
    }
    private func cancel() {
        operation?.cancel()
        operation = nil
        loading = false
    }
    var body:some View {
        NavigationStack {
            Form {
                if phase == .active {
                    Section {
                        Text(form.title).font(.headline).lineLimit(2)
                    } footer: {
                        Text("地址可能含有临时签名，请勿分享。只对当前分 P 生效，换片或重载后恢复原线路。")
                    }
                    Section("视频地址") {
                        input("视频地址",$picture,id:"player-edit-video-url")
                    }
                    Section {
                        input("音频地址（可选）",$sound,id:"player-edit-audio-url")
                    } header: {
                        Text("音频地址（可选）")
                    } footer: {
                        Text("单文件视频可留空。纯画面轨道需提供独立音频。请使用可直接播放的 HTTP 或 HTTPS 地址，系统可能阻止不安全的连接。")
                    }
                    if loading { ProgressView("正在读取媒体轨道") }
                    else if let message { Text(message).foregroundStyle(.red) }
                    else if proposed == nil { Text("请检查地址格式，移除账号凭据或登录参数。").foregroundStyle(.secondary) }
                    if engine.usesEditedSource {
                        Button("恢复原播放线路") { apply(form.original) }.disabled(loading)
                    }
                }
            }
            .navigationTitle("编辑播放地址").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { cancel(); close() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用") { if let proposed { apply(proposed) } }
                        .disabled(loading || proposed == nil || proposed == form.current || phase != .active)
                }
            }
        }
        .onChange(of:phase) { if phase != .active { cancel() } }
        .onChange(of:engine.logPair) { _,pair in if pair != form.owner.pair { cancel(); close() } }
        .onChange(of:engine.outputRevision) { _,output in if output != form.owner.output { cancel(); close() } }
        .onDisappear { cancel() }
    }
}
