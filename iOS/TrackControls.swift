// GPL-3.0 · VideoSettingsPanel, BottomControlBar and DownloadPreferenceControls
import SwiftUI

struct SoundPreference:View {
    @Binding var audio:Int
    var followsLast = true
    var body:some View {
        Picker("优先音质",selection:$audio) {
            if followsLast { Text("跟随上次选择").tag(Pai.followLastAudio) }
            Text("自动").tag(Pai.autoAudio)
            ForEach([30251,30250,30280,30232,30216],id:\.self) { key in
                Text(Pai.audioQuality[key] ?? String(key)).tag(key)
            }
            if audio > 0, ![30251,30250,30280,30232,30216].contains(audio) {
                Text((Pai.audioQuality[audio] ?? "音轨") + " · \(audio)").tag(audio)
            }
        }
    }
}

struct PlaybackCDNPreferenceMenu:View {
    let engine:Transport
    @AppStorage(PlaybackCDNPreference.key) private var stored = "auto"
    var body:some View {
        if engine.canSetPlaybackCDN,let pair = engine.logPair {
            let current = PlaybackCDNPreference.read(stored)
            Menu {
                ForEach(PlaybackCDNPreference.choices) { item in
                    Button { engine.setPlaybackCDN(item,for:pair) } label: {
                        if item == current { Label(item.title,systemImage:"checkmark") }
                        else { Text(item.title) }
                    }
                }
            } label: { Label("下次载入 · " + current.title,systemImage:"slider.horizontal.3") }
            .accessibilityIdentifier("playback-cdn-default")
        }
    }
}

struct TrackSettings:View {
    @AppStorage(PlaybackCDNPreference.key) private var cdn = "auto"
    @AppStorage("defaultAudio") private var audio = Pai.followLastAudio
    @AppStorage("firstCodec") private var first = VideoCodec.hevc.rawValue
    @AppStorage("secondCodec") private var second = VideoCodec.avc.rawValue
    var body:some View {
        Form {
            Section {
                SoundPreference(audio:$audio)
            } footer: {
                Text("自动选择可用的最高码率普通音轨。手动选择杜比或无损后，超过 1.5 倍速时暂用普通音质，降低倍速后恢复。音轨由平台按账号和视频提供，实际输出受设备和音频路由影响。")
            }
            Section {
                codecs("首选编码",value:Binding(get:{ first },set:{ next in
                    if next == second { second = first }
                    first = next
                }))
                codecs("备选编码",value:Binding(get:{ second },set:{ next in
                    if next == first { first = second }
                    second = next
                }))
            } footer: {
                Text("这里的设置对下一次播放和新建的下载生效。播放时也能在播放设置中直接切换当前画质提供的编码，并记为首选。优先使用设备支持的编码，优先级相同时选择码率较低的版本。")
            }
            Section {
                Picker("默认播放线路",selection:Binding(get:{ PlaybackCDNPreference.read(cdn).id },set:{ cdn = $0 })) {
                    ForEach(PlaybackCDNPreference.choices) { option in Text(option.title).tag(option.id) }
                }.accessibilityIdentifier("settings-playback-cdn")
            } footer: {
                Text("下次获取音视频时生效。自动优选与备用 URL 保留正常地址的下发顺序。指定节点只用于可切换的 UPOS 媒体，Akamai 仅使用平台提供的地址。可在播放器内临时切换当前线路。")
            }
        }.navigationTitle("音质与视频编码")
    }
    private func codecs(_ name:String,value:Binding<String>) -> some View {
        Picker(name,selection:value) {
            ForEach(VideoCodec.allCases,id:\.rawValue) { codec in
                Text(codec.title + (VideoCodec.available.contains(codec) ? "" : " · 本机不可用"))
                    .tag(codec.rawValue).disabled(!VideoCodec.available.contains(codec))
            }
        }
    }
}

struct VideoCodecMenu:View {
    let engine:Transport
    var body:some View {
        if let menu = engine.trackMenu,engine.codecOptions.count > 1 {
            Menu {
                ForEach(engine.codecOptions,id:\.rawValue) { option in
                    Button { engine.changeCodec(option,menu:menu) } label: {
                        if option == engine.currentCodec { Label(option.title,systemImage:"checkmark") }
                        else { Text(option.title) }
                    }
                }
            } label: {
                Label("首选视频编码 · " + (engine.codecName ?? "自动"),systemImage:"film.stack")
            }
        }
    }
}

struct PlaybackCDNMenu:View {
    let engine:Transport
    var body:some View {
        let rows = engine.cdnOptions
        if !rows.isEmpty || engine.canSetPlaybackCDN {
            Menu {
                PlaybackCDNPreferenceMenu(engine:engine)
                if let identity = rows.first?.identity {
                    Divider()
                    Button { engine.chooseNextCDN(identity) } label: {
                        Label("切换到下一条线路",systemImage:"arrow.triangle.2.circlepath")
                    }
                    Divider()
                }
                ForEach(rows) { row in
                    Button { engine.chooseCDN(row) } label: {
                        if row.current { Label(row.title,systemImage:"checkmark") }
                        else if row == engine.pendingCDN { Label(row.title,systemImage:"clock") }
                        else { Text(row.title) }
                    }
                }
            } label: { Label("播放线路 · CDN",systemImage:"network") }
        }
    }
}

struct TrackControls:View {
    let engine:Transport
    var body:some View {
        VideoCodecMenu(engine:engine)
        PlaybackCDNMenu(engine:engine)
        if let menu = engine.trackMenu,!engine.audioOptions.isEmpty {
            Menu {
                if engine.ordinaryAudio { selection("自动",id:Pai.autoAudio,menu:menu) }
                ForEach(engine.audioOptions) { option in
                    selection(engine.audioActionLabel(option),id:option.id,menu:menu)
                }
            } label: {
                Label("音质 · " + (engine.audioName ?? "选择音轨"),systemImage:"waveform")
            }.disabled(engine.changingLanguage || engine.confirmingLanguage || engine.storySwitching)
        }
        if let menu = engine.voiceMenu,!engine.languages.isEmpty || !engine.language.isEmpty {
            Menu {
                if let value = engine.requestedLanguage {
                    let pending = engine.languages.first { $0.id == value }?.name ?? value.or("原声")
                    Button("取消切换至" + pending,systemImage:"xmark.circle") {
                        engine.changeLanguage(engine.language,menu:menu)
                    }
                    Divider()
                }
                language("原声",code:"",menu:menu)
                ForEach(engine.languages) { option in language(option.name,code:option.id,menu:menu) }
            } label: {
                let current = engine.languages.first { $0.id == engine.language }?.name ?? engine.language.or("原声")
                let title = engine.confirmingLanguage ? "正在确认配音和画面" : (engine.voiceStage ?? "AI 配音 · " + current)
                Label(title,systemImage:"person.wave.2")
            }.disabled(engine.confirmingLanguage || engine.storySwitching || engine.storyPrompt != nil)
        }
    }
    private func selection(_ name:String,id:Int,menu:AdaptiveVideoPolicy.TrackMenu) -> some View {
        Button {
            engine.selectSound(id,menu:menu)
        } label: {
            if engine.audioRequest == id { Label(name,systemImage:"checkmark") } else { Text(name) }
        }
    }
    private func language(_ name:String,code:String,menu:AdaptiveVideoPolicy.VoiceMenu) -> some View {
        Button { engine.changeLanguage(code,menu:menu) } label: {
            if engine.language == code { Label(name,systemImage:"checkmark") }
            else if engine.requestedLanguage == code { Label(name,systemImage:"clock") }
            else { Text(name) }
        }.disabled(engine.requestedLanguage == code)
    }
}

struct MissingSoundMenu:View {
    let engine:Transport
    var body:some View {
        if engine.missingVideoSound,!engine.audioOptions.isEmpty || engine.canTryMP4 {
            Menu {
                if let menu = engine.trackMenu {
                    ForEach(engine.audioOptions) { option in
                        Button(engine.audioActionLabel(option)) { engine.selectSound(option.id,menu:menu) }
                    }
                }
                if engine.canTryMP4 { Button("检查带声音的 MP4") { engine.switchToMP4() } }
            } label: {
                Label("选择声音",systemImage:"speaker.slash.fill")
                    .font(.footnote.weight(.medium)).padding(10)
                    .foregroundStyle(.white).background(.black.opacity(0.76),in:.capsule)
            }.disabled(engine.checkingMP4 || engine.changingLanguage || engine.confirmingLanguage || engine.storySwitching)
        }
    }
}

struct TrackSummary:View {
    let engine:Transport
    var body:some View {
        let names = [engine.audioOnly ? nil : engine.codecName,engine.audioName].compactMap { $0 }
        if !names.isEmpty {
            Text(names.joined(separator:" · ")).font(.footnote).foregroundStyle(.secondary)
        }
        if let hint = engine.audioHint {
            Text(hint).font(.footnote).foregroundStyle(.secondary)
            if engine.currentAudio == nil && engine.canTryMP4 {
                Button { engine.switchToMP4() } label: { Label("检查并切换到带声音的 MP4",systemImage:"speaker.wave.2") }
            }
        }
    }
}
