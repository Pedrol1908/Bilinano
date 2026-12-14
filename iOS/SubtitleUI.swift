// GPL-3.0 · PiliSubtitleSession, PiliSubtitleTools and PlayerSubtitleSettingsPanel
import SwiftUI
import UniformTypeIdentifiers
#if DEBUG && targetEnvironment(simulator)
import AVFoundation
#endif

@MainActor @Observable final class CaptionSession {
    private(set) var identity = UUID()
    private(set) var tracks:[CaptionTrack] = []
    private(set) var primary:CaptionTrack?
    private(set) var secondary:CaptionTrack?
    private(set) var mode:CaptionMode = .off
    private(set) var busy = false
    private(set) var initialized = false
    private var lines:[String:[Subtitle]] = [:]
    private var copy:SavedVideo?
    @ObservationIgnored private var work:Task<Void,Never>?
    private var selection = UUID()
    var message:String?
    var offset = 0.0

    func reset() {
        identity = UUID()
        selection = UUID()
        work?.cancel(); work = nil
        copy = nil; tracks = []; lines = [:]; primary = nil; secondary = nil
        mode = .off; busy = false; message = nil; offset = 0; initialized = false
    }

    func prepare(_ options:[CaptionTrack], preferred:String, saved:SavedVideo?, muted:Bool) {
        guard !initialized else { return }
        initialized = true
        copy = saved
        message = nil
        let imports = tracks.filter { $0.file == nil && $0.url == nil }
        tracks = imports + options
        let (first,second) = CaptionTrack.defaults(options,preferred:preferred)
        if !imports.isEmpty {
            if secondary == nil { secondary = first }
            return
        }
        primary = first
        secondary = second
        let auto = CaptionAuto(rawValue:UserDefaults.standard.integer(forKey:"captionAuto")) ?? .off
        display(auto.mode(first,second,muted:muted))
    }

    func rows(_ track:CaptionTrack?) -> [Subtitle] {
        guard let key = track?.id else { return [] }
        return lines[key] ?? []
    }
    func install(_ cues:[Subtitle], name:String) {
        let track = CaptionTrack(id:UUID().uuidString,language:"",label:name,ai:false)
        tracks.insert(track,at:0)
        lines[track.id] = cues
        secondary = primary ?? secondary
        primary = track
        display(.primary)
    }
    func swap(_ track:CaptionTrack, first:Bool) {
        guard tracks.contains(track) else { return }
        if first {
            if track == secondary { secondary = primary }
            primary = track
            display(mode.second && secondary != nil ? .bilingual : .primary)
        } else {
            if track == primary { primary = secondary }
            secondary = track
            display(mode.first && primary != nil ? .bilingual : .secondary)
        }
    }
    func supports(_ value:CaptionMode) -> Bool {
        (!value.first || primary != nil) && (!value.second || secondary != nil)
    }
    func display(_ value:CaptionMode) {
        guard supports(value) else { return }
        work?.cancel()
        selection = UUID()
        let key = selection
        mode = value
        message = nil
        let required = [value.first ? primary : nil,value.second ? secondary : nil].compactMap { $0 }
        let pending = required.filter { lines[$0.id] == nil }
        busy = !pending.isEmpty
        guard busy else { return }
        work = Task { [weak self,copy] in
            for track in pending {
                do {
                    let rows:[Subtitle]
                    if let copy { rows = try await CacheTransfer.captions(copy,track:track) }
                    else { rows = try await Service.shared.captionLines(track) }
                    guard self?.selection == key, !Task.isCancelled else { return }
                    self?.lines[track.id] = rows
                } catch {
                    guard self?.selection == key, !Task.isCancelled else { return }
                    self?.message = track.label + " · " + error.localizedDescription
                }
            }
            if self?.selection == key { self?.busy = false }
        }
    }
}

struct CaptionOverlay: View {
    let session:CaptionSession
    let clock:Double
    let landscape:Bool
    @AppStorage("captionBig") private var big = false
    @AppStorage("captionScale") private var scale = 1.0
    @AppStorage("captionFullScale") private var full = 1.5
    @AppStorage("captionOpacity") private var opacity = 0.67
    @AppStorage("captionBottom") private var bottom = 24
    @AppStorage("captionPadding") private var padding = 24
    @AppStorage("captionWeight") private var weight = 6
    @AppStorage("captionStroke") private var stroke = 2.0
    @AppStorage("captionTop") private var top = false
    @AppStorage("captionYellow") private var yellow = false
    @AppStorage("captionWords") private var words = true
    private var fontWeight:Font.Weight {
        let weights:[Font.Weight] = [.ultraLight,.thin,.light,.regular,.medium,.semibold,.bold,.heavy,.black]
        return weights[max(1,min(weight,weights.count))-1]
    }
    var body:some View {
        GeometryReader { geo in
            VStack(spacing:3) {
                if session.mode.first { line(session.primary,first:true,width:geo.size.width) }
                if session.mode.second { line(session.secondary,first:false,width:geo.size.width) }
            }
            .padding(.horizontal,min(CGFloat(max(0,padding)),geo.size.width/3))
            .padding(top ? .top : .bottom,min(CGFloat(max(0,bottom)),geo.size.height*0.55))
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:top ? .top : .bottom)
        }.allowsHitTesting(false)
    }
    @ViewBuilder private func line(_ track:CaptionTrack?,first:Bool,width:CGFloat) -> some View {
        if let cue = CaptionDocument.row(session.rows(track),at:clock,delay:session.offset) {
            let base:CGFloat = width >= 840 ? (big ? 26:22) : width >= 600 ? (big ? 24:20) : (big ? 18:16)
            let size = (base - (first ? 0 : (big && width >= 600 ? 3:2))) * CGFloat(min(2.5,max(0.5,landscape ? full:scale)))
            Text(styled(cue)).font(.system(size:size,weight:fontWeight))
                .multilineTextAlignment(.center).foregroundStyle(yellow ? Color.yellow:Color.white)
                .shadow(color:stroke > 0 ? .black:.clear,radius:stroke)
                .padding(.vertical,2).padding(.horizontal,6)
                .background(.black.opacity(min(1,max(0,opacity))),in:.rect(cornerRadius:4))
        }
    }
    private func styled(_ cue:Subtitle) -> AttributedString {
        var text = AttributedString(cue.text)
        let time = clock - session.offset
        if words,let spans = cue.words {
            var start = text.startIndex
            for word in spans {
                guard let range = text[start...].range(of:word.text) else { continue }
                if word.start <= time, time < word.end {
                    text[range].foregroundColor = yellow ? .white : .yellow
                    break
                }
                start = range.upperBound
            }
        }
        return text
    }
}

struct CaptionAppearance: View {
    @AppStorage("captionAuto") private var auto = 0
    @AppStorage("captionBig") private var big = false
    @AppStorage("captionScale") private var scale = 1.0
    @AppStorage("captionFullScale") private var full = 1.5
    @AppStorage("captionOpacity") private var opacity = 0.67
    @AppStorage("captionBottom") private var bottom = 24
    @AppStorage("captionPadding") private var padding = 24
    @AppStorage("captionWeight") private var weight = 6
    @AppStorage("captionStroke") private var stroke = 2.0
    @AppStorage("captionTop") private var top = false
    @AppStorage("captionYellow") private var yellow = false
    @AppStorage("captionWords") private var words = true

    var body:some View {
        Form {
            Section {
                ZStack {
                    Color.black.opacity(0.85)
                    Text("BiliPai · 字幕预览").font(.system(size:(big ? 18:16)*scale,weight:.semibold))
                        .foregroundStyle(yellow ? .yellow:.white).padding(5).background(.black.opacity(opacity))
                }.frame(height:100).clipShape(.rect(cornerRadius:12))
                Picker("自动开启",selection:$auto) {
                    ForEach(CaptionAuto.allCases,id:\.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("逐字高亮",isOn:$words)
                Toggle("大号字幕",isOn:$big)
                Toggle("黄色文字",isOn:$yellow)
                Toggle("放在视频顶部",isOn:$top)
            } footer: { Text("自动开启方式从下一个分集生效。逐字高亮需要字幕提供时间信息。") }
            Section("样式") {
                slider("竖屏字号",value:$scale,range:0.5...2.5)
                slider("全屏字号",value:$full,range:0.5...2.5)
                slider("背景不透明度",value:$opacity,range:0...1)
                slider("阴影半径",value:$stroke,range:0...5)
                Stepper("字重 \(weight)",value:$weight,in:1...9)
                Stepper("左右边距 \(padding)",value:$padding,in:0...100,step:2)
                Stepper("上下边距 \(bottom)",value:$bottom,in:0...200,step:2)
                Button("恢复默认样式") {
                    scale = 1; full = 1.5; opacity = 0.67; bottom = 24; padding = 24
                    stroke = 2; weight = 6; big = false; yellow = false; top = false; words = true
                }
            }
        }.navigationTitle("字幕偏好与样式")
    }

    private func slider(_ name:String,value:Binding<Double>,range:ClosedRange<Double>) -> some View {
        VStack {
            LabeledContent(name,value:String(format:"%.2f",value.wrappedValue))
            Slider(value:value,in:range,step:0.05)
        }
    }
}

private struct CaptionFile:FileDocument {
    static var readableContentTypes:[UTType] { [.data,.json,.plainText] }
    let data:Data
    init(_ data:Data) { self.data = data }
    init(configuration:ReadConfiguration) throws { self.data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents:data) }
}

struct CaptionPanel:View {
    let engine:Transport
    let item:Media
    let retry:() -> Void
    @Environment(\.dismiss) private var close
    @State private var importing = false
    @State private var exporting = false
    @State private var file:CaptionFile?
    @State private var format:CaptionDocument.Format = .srt
    @State private var task:Task<Void,Never>?
    @State private var failure:String?
    @State private var sessionID:UUID?
    @State private var reading = false
    private var session:CaptionSession { engine.subtitles }

    var body:some View {
        @Bindable var state = session
        NavigationStack {
            Form {
                Section("字幕轨道") {
                    if !session.tracks.isEmpty {
                        Picker("显示",selection:Binding(get:{ session.mode },set:{ session.display($0) })) {
                            ForEach(CaptionMode.allCases.filter(session.supports),id:\.rawValue) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented)
                        selector(primary:true)
                        if session.tracks.count > 1 { selector(primary:false) }
                    } else if !session.initialized {
                        Text("还没取得字幕列表").foregroundStyle(.secondary)
                        if !engine.offline { Button("重新加载",action:retry) }
                    } else { Text(engine.offline ? "本集没有缓存字幕" : "本集没有平台字幕").foregroundStyle(.secondary) }
                    if session.busy { ProgressView("加载字幕") }
                    if let issue = session.message {
                        Text(issue).font(.footnote).foregroundStyle(.red)
                        Button("重新加载所选字幕") { session.display(session.mode) }
                    }
                }
                Section {
                    Stepper(String(format:"时间偏移 %+.1f 秒",session.offset),value:$state.offset,in:-120...120,step:0.1)
                    Button("重置时间偏移") { state.offset = 0 }
                    NavigationLink("字幕偏好与样式") { CaptionAppearance() }
                } footer: { Text("正数让字幕延后，负数让字幕提前。时间偏移只作用于本次播放。") }
                Section {
                    Button("从文件导入字幕") { sessionID = session.identity; importing = true }
                    if reading { ProgressView() }
                    exporter(session.primary,title:"导出主字幕")
                    exporter(session.secondary,title:"导出副字幕")
                } footer: { Text("支持 JSON、BCC、SRT、WebVTT、ASS 和 SSA。导入仅对当前分集有效。导出保留原时间轴。") }
                let cues = session.rows(session.mode == .secondary ? session.secondary : session.primary)
                if !cues.isEmpty {
                    Section("点击字幕跳转") {
                        ForEach(cues.indices,id:\.self) { index in
                            let cue = cues[index]
                            Button {
                                engine.seek(cue.start + session.offset)
                                close()
                            } label: {
                                HStack(alignment:.firstTextBaseline) {
                                    Text(Format.clock(Int(min(1e10,cue.start)))).font(.caption.monospacedDigit())
                                    Text(cue.text).foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }
            }.navigationTitle("字幕").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { close() } }
            .problem($failure)
            .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
                guard let url = try? result.get(), sessionID == session.identity else { return }
                open(url)
            }
            .fileExporter(isPresented:$exporting,document:file,contentType:format == .json ? .json : .data,
                          defaultFilename:"\(item.bv)-\(item.cid).\(format.rawValue)") { result in
                if case .failure(let error) = result { failure = error.localizedDescription }
                file = nil
            }
        }
        .onChange(of:session.identity) { task?.cancel(); close() }
        .onDisappear { task?.cancel() }
    }

    private func selector(primary:Bool) -> some View {
        let chosen = primary ? session.primary:session.secondary
        return Menu {
            ForEach(session.tracks) { track in
                Button { session.swap(track,first:primary) } label: {
                    if track == chosen { Label(track.label,systemImage:"checkmark") }
                    else { Text(track.label) }
                }
            }
        } label: {
            LabeledContent(primary ? "主字幕" : "副字幕",value:chosen?.label ?? "未选择")
        }
    }
    @ViewBuilder private func exporter(_ track:CaptionTrack?,title:String) -> some View {
        let cues = session.rows(track)
        if !cues.isEmpty {
            Menu(title) {
                ForEach(CaptionDocument.Format.allCases,id:\.rawValue) { style in
                    Button(style.rawValue.uppercased()) {
                        do {
                            file = CaptionFile(try CaptionDocument.encode(cues,format:style))
                            format = style
                            exporting = true
                        } catch { failure = error.localizedDescription }
                    }
                }
            }
        }
    }
    private func open(_ url:URL) {
        let identity = session.identity
        task?.cancel()
        reading = true
        task = Task {
            defer { if !Task.isCancelled { reading = false } }
            do {
                let cues = try await Self.read(url)
                try Task.checkCancellation()
                guard identity == session.identity, engine.source?.key == item.key else { return }
                session.install(cues,name:url.lastPathComponent)
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
    nonisolated private static func read(_ url:URL) async throws -> [Subtitle] {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        let data = try file.read(upToCount:CaptionDocument.limit+1) ?? Data()
        return try CaptionDocument.decode(data,name:url.lastPathComponent)
    }
}

#if DEBUG && targetEnvironment(simulator)
// A second process reopens the actual manifest and files saved by --fixture.
struct SubtitlePreview:View {
    @Environment(Library.self) private var library
    @State private var engine = Transport()
    @State private var launched = false
    @State private var prepared = false
    var body:some View {
        VStack {
            NativePlayer(engine:engine,landscape:false).aspectRatio(16/9,contentMode:.fit)
            if prepared { Text("离线双语字幕测试").font(.headline).accessibilityIdentifier("subtitle-probe") }
            else { ProgressView() }
            Spacer()
        }.onAppear {
            guard !launched else { return }
            launched = true
            // A full-screen transition can suspend the inline view's .task.
            Task { await run() }
        }
    }
    private func run() async {
        do {
            try await Task.sleep(for:.seconds(1))
            guard let entry = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }),
                  let saved = entry.resources?.availableCaptions, saved.count == 2,
                  saved.allSatisfy({ $0.url == nil && $0.file != nil }) else { throw Failure("字幕缓存清单异常") }
            engine.start(entry.item,library:library,jump:3)
            let session = engine.subtitles
            for _ in 0..<90 {
                if engine.ready || engine.error != nil { break }
                try await Task.sleep(for:.milliseconds(150))
            }
            guard engine.chapters.map(\.seek) == [0,8,20] else { throw Failure("离线章节重载失败") }
            guard engine.offline, engine.ready, let zh = session.primary, zh.chinese,
                  let en = session.secondary, en.language == "en-US" else { throw Failure("默认语言错误") }
            session.display(.bilingual)
            session.display(.off)
            session.display(.bilingual)
            for _ in 0..<90 {
                if !session.busy { break }
                try await Task.sleep(for:.milliseconds(140))
            }
            guard session.message == nil, session.rows(zh).first?.words?.first?.text == "双语字幕",
                  session.rows(en).first?.text == "Bilingual subtitles" else { throw Failure("离线字幕内容错误") }
            session.swap(en,first:true)
            guard session.primary == en,session.secondary == zh,session.mode == .bilingual else { throw Failure("交换失败") }
            session.swap(zh,first:true)
            session.offset = 0.5
            for _ in 0..<80 {
                if engine.hasAdvancingTracks,engine.clock >= 3.5 { break }
                try await Task.sleep(for:.milliseconds(150))
            }
            guard engine.hasAdvancingTracks else { throw Failure("双轨启动失败") }
            engine.pause()
            prepared = true
            for _ in 0..<200 {
                try await Task.sleep(for:.milliseconds(150))
                if engine.inFullScreen,engine.player.rate == 0 { engine.play() }
                if engine.inFullScreen,engine.hasAdvancingTracks,engine.clock >= 5,session.mode == .bilingual,
                   CaptionDocument.row(session.rows(zh),at:engine.clock,delay:session.offset) != nil,
                   CaptionDocument.row(session.rows(en),at:engine.clock,delay:session.offset) != nil {
                    try await Task.sleep(for:.seconds(1))
                    guard engine.inFullScreen,engine.hasAdvancingTracks else { continue }
                    PlaybackCheck.report("Subtitles passed: reopened 3 chapters, cached zh/en, word spans, cancellation, swap, offset, full screen. " + engine.playbackDiagnostics,name:"subtitles")
                    return
                }
            }
            throw Failure("未能确认双轨全屏播放")
        } catch {
            PlaybackCheck.report("Subtitles failed: \(error.localizedDescription) full=\(engine.inFullScreen) " + engine.playbackDiagnostics,name:"subtitles")
        }
    }
}
#endif
