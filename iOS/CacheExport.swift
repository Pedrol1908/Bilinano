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

private struct FileDestination:UIViewControllerRepresentable {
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
