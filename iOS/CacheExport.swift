// GPL-3.0 · DownloadManager, DownloadListScreen, DownloadTrackMuxer and DownloadSplitArchive
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct CachedExport:Identifiable,Sendable {
    enum Mode:Int,CaseIterable,Sendable {
        case video,audio,subtitles
        var title:String { ["视频","独立音轨","仅字幕"][rawValue] }
        func permits(_ entry:SavedVideo) -> Bool {
            switch self {
            case .video: return true
            case .audio: return entry.separateAudio
            case .subtitles: return entry.resources?.availableCaptions.isEmpty == false
            }
        }
    }
    let id:UUID
    let files:[URL]
    let errors:[String]
    private static func folder(_ id:UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BiliPai-export-" + id.uuidString,isDirectory:true)
    }
    func discard() {
        try? FileManager.default.removeItem(at:Self.folder(id))
    }

    static func prepare(_ entries:[SavedVideo],mode:Mode,includeCaptions:Bool,
                        progress:@MainActor @Sendable (Int,String) -> Void) async throws -> Self {
        let id = UUID()
        let dir = folder(id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        do {
            var files:[URL] = []
            var errors:[String] = []
            var names = OfflineNames()
            for (index,entry) in entries.enumerated() {
                try Task.checkCancellation()
                await progress(index,entry.item.title)
                guard CacheJob.valid(entry.item),mode.permits(entry) else { throw Failure("不支持所选文件") }
                let quality = entry.resources?.videoQuality.flatMap { Pai.quality[$0] } ?? ""
                let base = names.media(entry.item,quality:mode == .audio ? entry.resources?.audioLabel ?? "" : quality)
                if mode != .subtitles {
                    do { files.append(try await media(entry,base:base,dir:dir,audioOnly:mode == .audio)) }
                    catch {
                        try Task.checkCancellation()
                        errors.append(base + " · " + error.localizedDescription)
                        continue
                    }
                }
                if mode == .subtitles || includeCaptions {
                    let tracks = entry.resources?.availableCaptions ?? []
                    for track in tracks {
                        try Task.checkCancellation()
                        do {
                            let lines = try await CacheTransfer.captions(entry,track:track)
                            let file = dir.appendingPathComponent(names.subtitle(base:base,track:track,count:tracks.count))
                            try CaptionDocument.encode(lines,format:.srt).write(to:file,options:.withoutOverwriting)
                            files.append(file)
                        } catch {
                            try Task.checkCancellation()
                            errors.append(base + " · " + track.label + " · " + error.localizedDescription)
                        }
                    }
                }
            }
            try Task.checkCancellation()
            guard !files.isEmpty else { throw Failure(errors.first ?? "未选中可导出的缓存") }
            return Self(id:id,files:files,errors:errors)
        } catch {
            try? FileManager.default.removeItem(at:dir)
            throw error
        }
    }

    private static func checked(_ asset:AVURLAsset,kind:AVMediaType) async throws -> AVAssetTrack {
        guard asset.url.isFileURL,CacheTransfer.size(asset.url) > 0 else { throw Failure("缓存文件缺失") }
        let (protected,exportable) = try await asset.load(.hasProtectedContent,.isExportable)
        guard !protected,exportable else { throw Failure("此内容不允许导出") }
        guard let track = try await asset.loadTracks(withMediaType:kind).first else { throw Failure("缺少音视频轨道") }
        return track
    }

    private static func codec(_ track:AVAssetTrack) async throws -> String {
        guard let format = try await track.load(.formatDescriptions).first else { throw Failure("无法确定轨道编码") }
        var code = CMFormatDescriptionGetMediaSubType(format).bigEndian
        return withUnsafeBytes(of:&code) { String(decoding:$0,as:UTF8.self).trimmed }
    }

    private static func media(_ entry:SavedVideo,base:String,dir:URL,audioOnly:Bool) async throws -> URL {
        let manager = FileManager.default
        let output = dir.appendingPathComponent(base + (audioOnly ? ".m4a" : ".mp4"))
        if audioOnly {
            guard let sound = entry.audio else { throw Failure("未缓存独立音轨") }
            _ = try await checked(AVURLAsset(url:sound),kind:.audio)
            try Task.checkCancellation()
            try manager.copyItem(at:sound,to:output)
            return output
        }
        let videoAsset = AVURLAsset(url:entry.video)
        let video = try await checked(videoAsset,kind:.video)
        guard let sound = entry.audio else {
            try Task.checkCancellation()
            try manager.copyItem(at:entry.video,to:output)
            return output
        }
        let soundAsset = AVURLAsset(url:sound)
        defer { withExtendedLifetime((videoAsset,soundAsset)) {} }
        let audio = try await checked(soundAsset,kind:.audio)
        let videoType = try await codec(video)
        let audioType = try await codec(audio)
        let special = entry.resources?.codecLabel == VideoCodec.dolby.title ||
            OfflineNames.separate(video:videoType,audio:audioType)
        if special {
            let archive = dir.appendingPathComponent(base + ".zip")
            try DownloadArchive.write(video:entry.video,audio:sound,to:archive)
            return archive
        }
        let mix = AVMutableComposition()
        var duration = 0.0
        for (part,kind) in [(video,AVMediaType.video),(audio,AVMediaType.audio)] {
            try Task.checkCancellation()
            let range = try await part.load(.timeRange)
            guard range.duration.seconds.isFinite, range.duration.seconds > 0,
                  let destination = mix.addMutableTrack(withMediaType:kind,preferredTrackID:kCMPersistentTrackID_Invalid)
            else { throw Failure("无法读取缓存时长") }
            try destination.insertTimeRange(range,of:part,at:.zero)
            if kind == .video { destination.preferredTransform = try await part.load(.preferredTransform) }
            duration = max(duration,range.duration.seconds)
        }
        guard let session = AVAssetExportSession(asset:mix,presetName:AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(.mp4) else { throw Failure("系统不支持无损合并此视频") }
        try await session.export(to:output,as:.mp4)
        try Task.checkCancellation()
        let result = AVURLAsset(url:output)
        let total = try await result.load(.duration)
        let pictures = try await result.loadTracks(withMediaType:.video)
        let sounds = try await result.loadTracks(withMediaType:.audio)
        guard total.seconds.isFinite,abs(total.seconds-duration) < 1,CacheTransfer.size(output) > 0,
              !pictures.isEmpty,!sounds.isEmpty else { throw Failure("合并文件未通过音视频检查") }
        return output
    }
}

extension CachedExport {
    static func danmaku(_ document:DanmakuPackPolicy.Document) throws -> Self {
        let id = UUID()
        let dir = folder(id)
        let target = dir.appendingPathComponent(document.name)
        guard target.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path else {
            throw Failure("导出文件名无效")
        }
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let result = Self(id:id,files:[target],errors:[])
        do {
            try Task.checkCancellation()
            try document.contents.write(to:target,options:.atomic)
            try Task.checkCancellation()
            return result
        } catch { result.discard(); throw error }
    }
}

struct FileDestination:UIViewControllerRepresentable {
    let export:CachedExport
    let done:(Int) -> Void
    func makeCoordinator() -> Delegate { Delegate(done:done) }
    func makeUIViewController(context:Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forExporting:export.files,asCopy:true)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller:UIDocumentPickerViewController,context:Context) {}
    @MainActor final class Delegate:NSObject,UIDocumentPickerDelegate {
        let done:(Int) -> Void
        init(done:@escaping (Int) -> Void) { self.done = done }
        func documentPickerWasCancelled(_ controller:UIDocumentPickerViewController) { done(0) }
        func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) { done(urls.count) }
    }
}


// VideoClipStudioSheet. Own the temporary file only while this editor is open.
// Save and share are separate, explicit system actions.
extension CachedExport {
    @MainActor static func clip(_ range:PlayerClipRange,mode:PlayerClipMode,title:String,
                                engine:Transport,session:Transport.ClipSession,
                                progress:@escaping @MainActor (Double) -> Void) async throws -> Self {
        try Task.checkCancellation()
        let id = UUID(),dir = folder(id)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        let output = dir.appendingPathComponent(range.filename(title:title,mode:mode))
        let value = Self(id:id,files:[output],errors:[])
        do {
            guard output.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path
            else { throw Failure("导出文件名无效") }
            try await engine.exportClip(range,mode:mode,session:session,to:output,progress:progress)
            try Task.checkCancellation()
            return value
        } catch {
            value.discard()
            throw error
        }
    }
}

struct PlayerClipStudio:View {
    let engine:Transport
    let session:Transport.ClipSession
    let title:String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var range:PlayerClipRange
    @State private var mode = PlayerClipMode.mp4
    @State private var attempt:UUID?
    @State private var worker:Task<Void,Never>?
    @State private var progress = 0.0
    @State private var message = ""
    @State private var prepared:CachedExport?
    @State private var saving = false

    init(engine:Transport,session:Transport.ClipSession,title:String) {
        self.engine = engine
        self.session = session
        self.title = title
        _range = State(initialValue:.initial(currentMS:PlayerClipRange.milliseconds(engine.clock) ?? 0,
                                             totalMS:session.totalMS))
    }
    private var current:Bool { engine.clipSession == session }
    private var allowed:Bool { phase == .active && current && attempt == nil && !saving }
    private var canEdit:Bool { allowed && prepared == nil }
    private func time(_ ms:Int64) -> String {
        PlayerClipRange.label(ms) + String(format:".%03lld",ms % 1000)
    }
    private func adjust(_ start:Bool,_ value:Int64) {
        guard canEdit else { return }
        message = ""
        range = start ? range.movingStart(value,totalMS:session.totalMS) : range.movingEnd(value,totalMS:session.totalMS)
    }
    private func endpoint(_ start:Bool) -> some View {
        let name = start ? "起点" : "终点"
        let value = start ? range.startMS : range.endMS
        let editable = PlayerClipRange.canEdit(totalMS:session.totalMS)
        return VStack(spacing:6) {
            HStack {
                Text(name)
                Spacer()
                Text(time(value)).monospacedDigit()
            }
            if editable {
                Slider(value:Binding(get:{ Double(start ? range.startMS : range.endMS) },set:{ input in
                    if let ms = Int64(exactly:input.rounded()) { adjust(start,ms) }
                }),in:0...Double(session.totalMS))
                .accessibilityLabel(Text("剪辑" + name))
                .accessibilityValue(Text(time(value)))
                HStack {
                    Button("减一秒",systemImage:"minus.circle") { adjust(start,value-1000) }
                        .labelStyle(.iconOnly).disabled(value <= 0)
                    Spacer()
                    Button("设为当前进度") {
                        if let at = PlayerClipRange.milliseconds(engine.clock) { adjust(start,at) }
                    }
                    Spacer()
                    Button("加一秒",systemImage:"plus.circle") {
                        adjust(start,value + min(1000,session.totalMS-value))
                    }.labelStyle(.iconOnly).disabled(value >= session.totalMS)
                }.buttonStyle(.borderless)
            }
        }.disabled(!canEdit)
    }
    @ViewBuilder private var actions:some View {
        if let prepared,let file = prepared.files.first {
            Text(file.lastPathComponent).font(.footnote).textSelection(.enabled)
            Button("存储到文件",systemImage:"folder") {
                if allowed,self.prepared?.id == prepared.id { saving = true }
            }.disabled(!allowed)
            ShareLink(item:file) { Label("分享片段",systemImage:"square.and.arrow.up") }.disabled(!allowed)
            Button("重新剪辑") { if allowed { discard() } }.disabled(!allowed)
        } else if attempt != nil {
            if progress > 0 {
                ProgressView(value:progress) { Text("正在导出片段") }
            } else { ProgressView("正在准备音视频轨道") }
            Button("取消导出",role:.cancel) { discard() }
        } else {
            Button("导出片段",systemImage:"scissors") { begin() }
                .disabled(!canEdit || !range.valid(totalMS:session.totalMS))
                .accessibilityIdentifier("pai-clip-export")
        }
        if !message.isEmpty { Text(message).font(.footnote) }
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Text(title).lineLimit(2)
                    Picker("格式",selection:$mode) {
                        ForEach(PlayerClipMode.allCases,id:\.self) { Text($0.label).tag($0) }
                    }.disabled(!canEdit)
                }
                Section {
                    endpoint(true)
                    endpoint(false)
                } header: {
                    Text("片段时长 " + time(range.durationMS)).monospacedDigit()
                } footer: {
                    Text("可选 1 至 60 秒。按原始音视频导出，播放器字幕、弹幕和音效不会写入文件。")
                }
                Section {
                    actions
                } footer: {
                    Text("仅剪辑你有权使用的内容。在线剪辑可能消耗流量。关闭后会清除本次临时文件。")
                }
            }
            .navigationTitle("剪辑片段").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("关闭") { discard(); dismiss() }
                }
            }
        }
        .sheet(isPresented:$saving) {
            if current,let prepared {
                FileDestination(export:prepared) { count in
                    saving = false
                    guard current,self.prepared?.id == prepared.id else { return }
                    message = count == 1 ? "片段已存储到所选位置" : "未存储片段"
                }
            }
        }
        .onChange(of:current,initial:true) { _,valid in
            if !valid { discard(); dismiss() }
        }
        .onChange(of:phase) { _,next in
            if next == .background,attempt != nil { discard(); message = "进入后台，已取消导出" }
        }
        .onDisappear { if !saving { discard() } }
    }
    private func begin() {
        guard canEdit,range.valid(totalMS:session.totalMS) else { return }
        let id = UUID(),cut = range,format = mode
        attempt = id
        progress = 0
        message = ""
        worker = Task { @MainActor in
            defer { if attempt == id { worker = nil; attempt = nil } }
            do {
                let value = try await CachedExport.clip(cut,mode:format,title:title,engine:engine,session:session) { fraction in
                    if attempt == id { progress = fraction }
                }
                guard !Task.isCancelled,current,attempt == id,phase != .background,
                      cut == range,mode == format else { value.discard(); return }
                prepared = value
            } catch {
                guard !Task.isCancelled,current,attempt == id else { return }
                message = (error as? Failure)?.localizedDescription ?? "无法创建片段，请检查可用空间和媒体格式"
            }
        }
    }
    private func discard() {
        attempt = nil
        worker?.cancel()
        worker = nil
        saving = false
        prepared?.discard()
        prepared = nil
        progress = 0
        message = ""
    }
}

struct CacheExportView:View {
    @Environment(Library.self) private var library
    @State private var mode = CachedExport.Mode.video
    @State private var captions = true
    @State private var keys = Set<String>()
    @State private var work:Task<Void,Never>?
    @State private var prepared:CachedExport?
    @State private var showFiles = false
    @State private var stage = ""
    @State private var current = 0
    @State private var total = 0
    @State private var result:String?
    private var entries:[SavedVideo] { library.stored.filter { mode.permits($0) } }
    private var selected:[SavedVideo] { entries.filter { keys.contains($0.id) } }

    var body:some View {
        List {
            if work != nil {
                Section {
                    ProgressView(value:Double(current),total:Double(max(1,total))) { Text("准备 \(current+1)/\(total)") }
                    Text(stage).font(.caption).lineLimit(2)
                    Button("取消准备",role:.cancel) { work?.cancel() }
                }
            } else if let prepared {
                Section {
                    Button("存储到文件 · \(prepared.files.count) 个文件") { showFiles = true }
                    Button("放弃并重新选择",role:.cancel) { discard() }
                }
                if !prepared.errors.isEmpty {
                    Section("未能导出") {
                        ForEach(prepared.errors.indices,id:\.self) { index in
                            Text(prepared.errors[index]).font(.footnote)
                        }
                    }
                }
                Section("待保存文件") {
                    ForEach(prepared.files,id:\.self) { url in
                        Label(url.lastPathComponent,systemImage:"doc").font(.subheadline)
                    }
                }
            } else {
                if let result { Text(result).font(.callout) }
                Section {
                    Picker("导出内容",selection:$mode) {
                        ForEach(CachedExport.Mode.allCases,id:\.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    if mode != .subtitles { Toggle("附带已缓存的 SRT 字幕",isOn:$captions) }
                    Button("准备导出 \(selected.count) 项") { prepare() }
                        .disabled(selected.isEmpty)
                } footer: {
                    Text("仅导出有权保存的个人内容。普通视频合并为 MP4，杜比视界或非 AAC 音轨以 ZIP 保存分轨。准备文件需要额外空间，导出后由你管理文件。")
                }
                Section {
                    if entries.isEmpty { Text("暂无这种缓存").foregroundStyle(.secondary) }
                    else {
                        Button(keys.count == entries.count ? "清空选择" : "全选") {
                            keys = keys.count == entries.count ? [] : Set(entries.map(\.id))
                        }
                    }
                    ForEach(entries) { entry in
                        Button {
                            if !keys.insert(entry.id).inserted { keys.remove(entry.id) }
                        } label: {
                            Label(entry.item.title,systemImage:keys.contains(entry.id) ? "checkmark.circle.fill":"circle")
                                .lineLimit(3).multilineTextAlignment(.leading)
                        }
                    }
                }
            }
        }.navigationTitle("导出缓存")
        .onChange(of:mode) { keys.removeAll(); result = nil }
        .onDisappear { work?.cancel(); if !showFiles { discard() } }
        .sheet(isPresented:$showFiles,onDismiss:{ discard() }) {
            if let prepared {
                FileDestination(export:prepared) { count in
                    result = count > 0 ? "已交给系统保存 \(count) 个文件" : "已取消保存"
                    showFiles = false
                }
            }
        }
    }
    private func discard() {
        prepared?.discard()
        prepared = nil
    }
    private func prepare() {
        let batch = selected
        guard work == nil, !batch.isEmpty else { return }
        current = 0; total = batch.count; result = nil
        work = Task {
            defer { work = nil }
            do {
                let value = try await CachedExport.prepare(batch,mode:mode,includeCaptions:captions) { index,title in
                    current = index; stage = title
                }
                guard !Task.isCancelled else { value.discard(); return }
                prepared = value
            } catch {
                if !Task.isCancelled { result = error.localizedDescription }
            }
        }
    }
}

// VideoClipTransformerEngine. The caller supplies the current playback assets,
// including their resource loaders, and owns the final file after publication.
@MainActor enum PlayerClipExporter {
    static func export(video:AVAsset,audio:AVAsset?,clip:PlayerClipRange,
                       audioOnly:Bool,destination:URL,progress:@escaping @MainActor (Double) -> Void) async throws {
        do {
            try Task.checkCancellation()
            guard clip.startMS >= 0,clip.endMS > clip.startMS,
                  clip.durationMS <= PlayerClipRange.maximumMS else { throw Failure("剪辑范围无效") }
            let manager = FileManager.default
            let suffix = audioOnly ? "m4a" : "mp4"
            guard destination.isFileURL,!destination.hasDirectoryPath,
                  destination.pathExtension.lowercased() == suffix,
                  !manager.fileExists(atPath:destination.path) else { throw Failure("请为片段选择新的保存位置") }
            let source = CMTimeRange(start:CMTime(value:clip.startMS,timescale:1000),
                                     duration:CMTime(value:clip.endMS-clip.startMS,timescale:1000))
            // The player's duration is rounded to milliseconds. Only the
            // separate sound track may be shorter by a small encoder tail.
            guard clip.durationMS >= PlayerClipRange.minimumMS else { throw Failure("片段至少需要一秒") }
            _ = try await checkAsset(video,source:source,tolerance:0.0011)
            let sound = audio ?? video
            let separate = sound !== video
            if separate {
                _ = try await checkAsset(sound,source:source,tolerance:edgeTolerance(source.duration.seconds))
            }
            defer { withExtendedLifetime((video,sound)) {} }

            let mix = AVMutableComposition()
            if !audioOnly {
                let pictures = try await video.loadTracks(withMediaType:.video)
                guard pictures.count == 1,let picture = pictures.first else { throw Failure("无法确定剪辑的视频轨道") }
                try await insert(picture,kind:.video,source:source,into:mix)
            }
            try Task.checkCancellation()
            // A separate DASH audio selection replaces the main file's sound.
            // Only a genuinely silent single-source MP4 may have no audio.
            let sounds = try await sound.loadTracks(withMediaType:.audio)
            guard sounds.count <= 1,(!audioOnly && !separate) || !sounds.isEmpty
            else { throw Failure("无法确定剪辑的音频轨道") }
            if let track = sounds.first { try await insert(track,kind:.audio,source:source,into:mix) }
            try Task.checkCancellation()
            let type:AVFileType = audioOnly ? .m4a : .mp4
            // Re-encode to allow cuts between keyframes. Avoid copying the
            // source asset's metadata or embedding its signed address.
            let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
            guard let session = AVAssetExportSession(asset:mix,presetName:preset),
                  session.supportedFileTypes.contains(type) else { throw Failure("系统无法导出此格式的片段") }
            session.metadata = []
            let scratch = destination.deletingLastPathComponent().appendingPathComponent(
                ".BiliPai-clip-" + UUID().uuidString,isDirectory:true)
            try manager.createDirectory(at:scratch,withIntermediateDirectories:false)
            defer { try? manager.removeItem(at:scratch) }
            session.directoryForTemporaryFiles = scratch
            let staged = scratch.appendingPathComponent("clip." + suffix)
            // The async AVFoundation API observes cancellation of this task.
            // Do not cancel the player's shared AVAsset loading or resource loader.
            try Task.checkCancellation()
            let monitor = Task { @MainActor in
                for await state in session.states(updateInterval:0.25) {
                    guard !Task.isCancelled else { break }
                    if case .exporting(let value) = state,value.fractionCompleted.isFinite {
                        progress(max(0,min(0.99,value.fractionCompleted)))
                    }
                }
            }
            defer { monitor.cancel() }
            try await session.export(to:staged,as:type)
            try Task.checkCancellation()
            try await verify(staged,expected:source.duration.seconds,video:!audioOnly,audio:!sounds.isEmpty)
            try Task.checkCancellation()
            // Publish only complete output on the same volume. Never replace a
            // file supplied by the user or clean up another export's destination.
            try manager.moveItem(at:staged,to:destination)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let reason = error as? Failure { throw reason }
            // System errors can include a URL, authorization query or file path.
            throw Failure("片段导出失败，请检查源文件、网络和可用存储空间")
        }
    }

    private static func valid(_ time:CMTime) -> Bool {
        time.isNumeric && time.epoch == 0 && time.seconds.isFinite
    }
    private static func checkAsset(_ asset:AVAsset,source:CMTimeRange,tolerance:Double) async throws -> Double {
        try Task.checkCancellation()
        let (protected,exportable) = try await asset.load(.hasProtectedContent,.isExportable)
        guard !protected,exportable else { throw Failure("当前内容不允许导出") }
        try Task.checkCancellation()
        let total = try await asset.load(.duration)
        let end = CMTimeRangeGetEnd(source)
        guard valid(total),valid(end),total.seconds > 0,CMTimeCompare(source.start,total) < 0,
              end.seconds-total.seconds <= tolerance
        else { throw Failure("剪辑超出了可用媒体时长") }
        return total.seconds
    }
    // AAC priming, edit lists and the last partial video frame can differ
    // slightly between tracks. Do not silently shorten a missing section.
    private static func edgeTolerance(_ seconds:Double) -> Double {
        min(0.12,seconds*0.1)
    }
    private static func insert(_ input:AVAssetTrack,kind:AVMediaType,source:CMTimeRange,
                               into mix:AVMutableComposition) async throws {
        try Task.checkCancellation()
        let range = try await input.load(.timeRange)
        let last = CMTimeRangeGetEnd(range)
        guard valid(range.start),valid(range.duration),valid(last),range.duration.seconds > 0
        else { throw Failure("当前轨道时长不可用") }
        let limit = CMTimeRangeGetEnd(source)
        let first = CMTimeCompare(range.start,source.start) > 0 ? range.start : source.start
        let end = CMTimeCompare(last,limit) < 0 ? last : limit
        let offset = CMTimeSubtract(first,source.start)
        let span = CMTimeSubtract(end,first)
        guard valid(offset),valid(span),offset.seconds >= 0,span.seconds > 0,
              abs(source.duration.seconds-span.seconds) <= edgeTolerance(source.duration.seconds),
              let track = mix.addMutableTrack(withMediaType:kind,preferredTrackID:kCMPersistentTrackID_Invalid)
        else { throw Failure("音视频轨道没有覆盖所选片段") }
        if kind == .video {
            let transform = try await input.load(.preferredTransform)
            guard [transform.a,transform.b,transform.c,transform.d,transform.tx,transform.ty].allSatisfy({ $0.isFinite })
            else { throw Failure("视频方向信息无效") }
            track.preferredTransform = transform
        }
        try Task.checkCancellation()
        // Clip against the same clock for both assets. Preserve any genuine
        // delay at the start instead of independently sliding each track to 0.
        try track.insertTimeRange(CMTimeRange(start:first,duration:span),of:input,at:offset)
    }
    private static func verify(_ url:URL,expected:Double,video:Bool,audio:Bool) async throws {
        guard CacheTransfer.size(url) > 0 else { throw Failure("没有生成可用的剪辑文件") }
        let result = AVURLAsset(url:url)
        let (duration,playable) = try await result.load(.duration,.isPlayable)
        let margin = min(0.25,expected*0.2)
        guard playable,valid(duration),duration.seconds > 0,abs(duration.seconds-expected) <= margin
        else { throw Failure("导出片段的时长校验失败") }
        for (kind,required) in [(AVMediaType.video,video),(AVMediaType.audio,audio)] {
            try Task.checkCancellation()
            let tracks = try await result.loadTracks(withMediaType:kind)
            guard tracks.count == (required ? 1 : 0) else { throw Failure("导出轨道数量不符") }
            if let track = tracks.first {
                let range = try await track.load(.timeRange)
                let end = CMTimeRangeGetEnd(range)
                guard valid(range.start),valid(range.duration),valid(end),range.duration.seconds > 0,
                      abs(range.start.seconds) <= margin,abs(end.seconds-expected) <= margin,
                      abs(range.duration.seconds-expected) <= margin
                else { throw Failure("导出轨道未覆盖所选片段") }
            }
        }
    }
}
