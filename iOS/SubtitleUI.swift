// GPL-3.0 · PiliSubtitleSession, PiliSubtitleTools and PlayerSubtitleSettingsPanel
import SwiftUI
import UniformTypeIdentifiers
import CoreText
#if DEBUG && targetEnvironment(simulator)
import AVFoundation
#endif

// SubtitleFontFile: a font is registered for this process only, so every stored
// file is re-registered at launch before the overlay asks for its PostScript name.
enum SubtitleFontRegistry {
    static func register(_ url:URL) -> String? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        var error:Unmanaged<CFError>?
        _ = CTFontManagerRegisterFontsForURL(url as CFURL,.process,&error)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              let name = CTFontDescriptorCopyAttribute(descriptor,kCTFontNameAttribute) as? String,
              !name.isEmpty else { return nil }
        return name
    }
}

@MainActor @Observable final class SubtitleFontStore {
    private(set) var files:[SubtitleFontFile]
    private(set) var issue:String?
    private static let key = "subtitleFontLibrary"
    static var directory:URL {
        URL.applicationSupportDirectory.appending(path:SubtitleFont.folder,directoryHint:.isDirectory)
    }
    init() {
        files = SubtitleFont.decode(UserDefaults.standard.data(forKey:Self.key) ?? Data())
        for file in files { _ = SubtitleFontRegistry.register(Self.directory.appending(path:file.fileName)) }
    }
    // importSubtitleFont: validate, copy to a temporary file, register, then publish.
    // A failure leaves the previous font untouched.
    func importFont(from url:URL) {
        issue = nil
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let folder = Self.directory
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
            let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
            let ext = try SubtitleFont.validate(displayName:url.lastPathComponent,bytes:size)
            let id = UUID().uuidString
            let name = SubtitleFont.storedName(id,ext)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let temporary = folder.appending(path:"import-" + id + ".tmp")
            let target = folder.appending(path:name)
            try FileManager.default.copyItem(at:url,to:temporary)
            guard let postScript = SubtitleFontRegistry.register(temporary) else {
                try? FileManager.default.removeItem(at:temporary)
                throw Failure("这个字体文件无法解析，已保留原字体")
            }
            try FileManager.default.moveItem(at:temporary,to:target)
            files = SubtitleFont.add(SubtitleFontFile(id:id,displayName:url.lastPathComponent,
                fileName:name,postScript:postScript,bytes:size,
                addedAt:Date().timeIntervalSince1970),to:files)
            save()
        } catch {
            issue = error.localizedDescription
        }
    }
    func remove(_ file:SubtitleFontFile) {
        try? FileManager.default.removeItem(at:Self.directory.appending(path:file.fileName))
        files = SubtitleFont.remove(file.id,from:files)
        save()
    }
    func exists(_ name:String) -> Bool {
        FileManager.default.fileExists(atPath:Self.directory.appending(path:name).path)
    }
    private func save() {
        UserDefaults.standard.set(SubtitleFont.encode(files),forKey:Self.key)
    }
}

@MainActor @Observable final class CaptionSession {
    typealias OfflineReader = @MainActor (SavedVideo,CaptionTrack) async throws -> [Subtitle]
    typealias OnlineReader = @MainActor (CaptionTrack) async throws -> [Subtitle]
    private let readOffline:OfflineReader
    private let readOnline:OnlineReader
    init(readOffline:@escaping OfflineReader = { copy,track in
        try await CacheTransfer.captions(copy,track:track)
    }, readOnline:@escaping OnlineReader = { track in
        try await Service.shared.captionLines(track)
    }) {
        self.readOffline = readOffline
        self.readOnline = readOnline
    }

    private(set) var identity = UUID()
    private(set) var part:CaptionClockPolicy.Part?
    private(set) var dropID:UUID?
    func beginDrop(_ request:CaptionDocument.Drop.Request) -> Bool {
        guard dropID == nil,request.target.session == identity,request.target.part == part,
              !loadingDirectory,accepts(trackMenu) else { return false }
        dropID = request.id
        return true
    }
    func endDrop(_ id:UUID) {
        if dropID == id { dropID = nil }
    }
    private(set) var voiceRevision = UUID()
    private(set) var documentRevisions = CaptionLoadPolicy.DocumentRevisions()
    private(set) var tracks:[CaptionTrack] = [] {
        didSet { documentRevisions.replace(oldValue,with:tracks) }
    }
    var lacksDirectory:Bool { copy == nil && CaptionLoadPolicy.lacksDirectory(tracks) }
    private var directoryLoad:UUID?
    private(set) var offlineProgress:String?
    var offlineCaptionRevision:UUID? { copy?.resources?.captionRevision }
    func reportOfflineProgress(_ id:UUID,index:Int,count:Int) {
        guard ownsDirectory(id),copy != nil else { return }
        offlineProgress = "正在缓存字幕 · \(index+1)/\(count)"
    }
    private(set) var awaitingVoiceDirectory = false
    private(set) var directoryNotice:String?
    var loadingDirectory:Bool { directoryLoad != nil }
    func startDirectoryLoad() -> UUID {
        let token = UUID()
        directoryLoad = token
        return token
    }
    func ownsDirectory(_ token:UUID) -> Bool { directoryLoad == token && !Task.isCancelled }
    func endDirectoryLoad(_ token:UUID) {
        if directoryLoad == token {
            directoryLoad = nil
            offlineProgress = nil
            if !Task.isCancelled { awaitingVoiceDirectory = false }
        }
    }
    private(set) var primary:CaptionTrack?
    private(set) var secondary:CaptionTrack?
    private var request = CaptionRequest()
    var mode:CaptionMode { request.visible }
    var requestedMode:CaptionMode { request.wanted }
    private(set) var waitingForChoice:CaptionLoadPolicy.Choice?
    var trackMenu:CaptionReselectionPolicy.Menu {
        .init(session:identity,voice:voiceRevision,selection:selection,offline:offlineCaptionRevision,
              documents:documentRevisions)
    }
    func accepts(_ menu:CaptionReselectionPolicy.Menu,track:CaptionTrack? = nil) -> Bool {
        guard sourceLibrary?.privacy.locked != true,menu.accepts(trackMenu,track:track),
              track.map({ tracks.contains($0) }) ?? true else { return false }
        if let scope = loadScope {
            guard let library = sourceLibrary else { return false }
            return scope.accepts(library.historyScope,loggedIn:library.account?.id)
        }
        return true
    }
    private(set) var failures:[TrackIssue] = []
    private(set) var readingTracks:[CaptionTrack] = []
    // A private session can still load subtitles. It never enters the shelf.
    @ObservationIgnored private var loadPart:CaptionShelf.Key?
    @ObservationIgnored private var loadScope:HistoryScope?
    @ObservationIgnored private weak var sourceLibrary:Library?
    @ObservationIgnored private var activeDocument:CaptionShelf.Key?
    @ObservationIgnored private var shelfGeneration:UUID?
    @ObservationIgnored private var restoring:CaptionShelf.Document?
    @ObservationIgnored private var explicitSelection = false
    private(set) var busy = false
    private(set) var initialized = false
    private(set) var timingRevision = UUID()
    @ObservationIgnored private var spaceOwner:UUID?
    private var captionSpace:CaptionPlacementPolicy.Space?
    func reserve(_ space:CaptionPlacementPolicy.Space?,for mount:UUID) {
        guard space != nil || spaceOwner == mount else { return }
        spaceOwner = space == nil ? nil : mount
        if captionSpace != space { captionSpace = space }
    }
    func placementTiming(seek:UInt) -> CaptionPlacementPolicy.Timing {
        .init(revision:timingRevision,seek:seek,offset:offset,space:captionSpace)
    }
    // Publish geometry, never cue text or display-clock ticks. The canvas
    // checks the actual window size again when SwiftUI issues a draw.
    private var paintedLines:CaptionPlacementPolicy.Hit?
    func publishLines(_ hit:CaptionPlacementPolicy.Hit?,for mount:UUID) {
        if let hit {
            guard hit.owner.mount == mount,hit.owner.session == identity else { return }
        } else if paintedLines?.owner.mount != mount { return }
        if paintedLines != hit { paintedLines = hit }
    }
    func visibleLines(seek:UInt,full:Bool,portrait:Bool) -> CaptionPlacementPolicy.Hit? {
        guard let hit = paintedLines,
              hit.owner.matches(session:identity,size:hit.owner.size,portrait:portrait,full:full,
                                mode:mode.rawValue,primary:primary?.id,secondary:secondary?.id,
                                timing:placementTiming(seek:seek)) else { return nil }
        return hit
    }
    private var lines:[String:[Subtitle]] = [:] {
        didSet { timingRevision = UUID() }
    }
    private var copy:SavedVideo?
    @ObservationIgnored private var work:Task<Void,Never>?
    private var selection = UUID()
    var message:String?
    private var shift = 0.0
    var textSize:CaptionShelf.TextSize = .preference {
        didSet {
            guard textSize != oldValue else { return }
            timingRevision = UUID()
            paintedLines = nil
        }
    }
    var offset:Double {
        get { shift }
        set { shift = CaptionShelf.offset(newValue) }
    }

    func begin(_ item:Media,library:Library,scope:HistoryScope?) {
        if part != nil || loadScope != nil || initialized { reset(storingIn:library) }
        part = CaptionClockPolicy.Part(item)
        sourceLibrary = library
        guard let scope,scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !library.privacy.locked else { return }
        loadScope = scope
        guard let key = CaptionShelf.Key(scope:scope,bv:item.bv,cid:item.cid) else { return }
        loadPart = key
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        activeDocument = key
        library.captionShelf.switchTo(scope)
        shelfGeneration = library.captionShelf.generation
        guard let saved = library.captionShelf.take(key) else { return }
        tracks = saved.tracks
        lines = saved.cues
        offset = saved.offset
        textSize = saved.textSize
        if let restored = saved.resolve(options:[],offline:false) {
            primary = restored.0
            secondary = restored.1
            request.select(restored.2)
        }
        // Restore imports even if the network never returns a native track list.
        restoring = saved
    }

    func forgetDocument() {
        activeDocument = nil
        shelfGeneration = nil
        restoring = nil
    }

    func reset(storingIn library:Library?) {
        if let library,let key = activeDocument,let shelfGeneration,
           key.scope.accepts(library.historyScope,loggedIn:library.account?.id),
           !library.privacy.locked,!UserDefaults.standard.bool(forKey:"privateMode") {
            let document = restoring?.pending(offset:offset,textSize:textSize) ?? CaptionShelf.Document(
                tracks:tracks,lines:lines,first:primary,second:secondary,
                requested:request.wanted,offset:offset,local:copy != nil,explicit:explicitSelection,textSize:textSize,
                waiting:waitingForChoice)
            library.captionShelf.save(document,for:key,generation:shelfGeneration)
        }
        forgetDocument()
        part = nil
        dropID = nil
        loadPart = nil
        loadScope = nil
        sourceLibrary = nil
        captionSpace = nil
        spaceOwner = nil
        paintedLines = nil
        directoryLoad = nil
        offlineProgress = nil
        awaitingVoiceDirectory = false
        directoryNotice = nil
        identity = UUID()
        selection = UUID()
        work?.cancel(); work = nil
        waitingForChoice = nil; failures = []; readingTracks = []
        copy = nil; tracks = []; lines = [:]; primary = nil; secondary = nil
        explicitSelection = false
        request = CaptionRequest(); busy = false; message = nil; offset = 0; initialized = false
        textSize = .preference
    }

    func prepare(_ options:[CaptionTrack], preferred:String, saved:SavedVideo?, muted:Bool) {
        if initialized,awaitingVoiceDirectory,!lacksDirectory,copy == nil,saved == nil {
            refreshDirectory(options,preferred:preferred,muted:muted)
            return
        }
        // A successful but empty reply is retryable for this same part.
        // Never replace a cached video or an already usable directory.
        guard !initialized || (saved == nil && lacksDirectory && !options.isEmpty) else { return }
        initialized = true
        directoryNotice = nil
        copy = saved
        // Keep both the preview and its unconsumed two-track document.
        // A later retry may still supply the missing native companion.
        if saved == nil,options.isEmpty { return }
        message = nil
        if saved == nil,waitingForChoice != nil {
            refreshDirectory(options,preferred:preferred,muted:muted)
            return
        }
        if saved == nil,!explicitSelection,
           let update = restoring?.onlineDirectory(previous:tracks,options:options,preferred:preferred) {
            installDirectory(update,explicit:true)
            return
        }
        let imports = tracks.filter { $0.file == nil && $0.url == nil && !BpxPlayerTrackPolicy.isExternal($0) }
        let external = tracks.filter(BpxPlayerTrackPolicy.isExternal)
        tracks = imports + options + external
        let (first,second) = CaptionTrack.defaults(options,preferred:preferred)
        // Choosing or hiding an import or extension while player-info is
        // pending takes precedence over a late automatic selection.
        if saved == nil,explicitSelection {
            if primary == nil { primary = options.first { $0.id != secondary?.id } }
            if secondary == nil { secondary = options.first { $0.id != primary?.id } }
            return
        }
        let savedDocument = restoring
        restoring = nil
        if saved != nil,let slots = savedDocument?.offlineSlots(options) {
            reselect(slots)
            return
        }
        if let restored = savedDocument?.resolve(options:options,offline:saved != nil,preferred:preferred) {
            primary = restored.0
            secondary = restored.1 ?? options.first(where:{ $0.id != restored.0.id })
            apply(restored.2,explicit:savedDocument?.explicit == true)
            return
        }
        if primary != nil && !imports.isEmpty {
            if secondary == nil { secondary = first }
            return
        }
        primary = first
        secondary = second
        let auto = CaptionAuto(rawValue:UserDefaults.standard.integer(forKey:"captionAuto")) ?? .off
        apply(auto.mode(first,second,muted:muted),explicit:false)
    }

    func refreshedOfflineSelection(_ files:[CaptionTrack],muted:Bool) -> CaptionLoadPolicy.OfflineSelection? {
        guard copy != nil,initialized else { return nil }
        let automatic = CaptionAuto(rawValue:UserDefaults.standard.integer(forKey:"captionAuto")) ?? .off
        return .init(previous:tracks,files:files,primary:primary,secondary:secondary,
                     wanted:requestedMode,explicit:explicitSelection,automatic:automatic,muted:muted,
                     restoring:waitingForChoice)
    }
    func replaceOffline(_ saved:SavedVideo,selection next:CaptionLoadPolicy.OfflineSelection) {
        // Retire the old disk reader before any new file can be requested.
        // Keep imports and per-part style and timing. A matching track ID
        // can now refer to different cue text, so retire all native bodies.
        work?.cancel()
        selection = UUID()
        let imports = Set(next.tracks.filter { $0.file == nil && $0.url == nil }.map(\.id))
        lines = lines.filter { imports.contains($0.key) }
        copy = saved
        tracks = next.tracks
        paintedLines = nil
        failures = []
        if let waiting = next.waiting {
            reselect(.init(waiting,tracks:tracks))
            return
        }
        primary = next.first
        secondary = next.second
        waitingForChoice = nil
        directoryNotice = nil
        apply(next.display,explicit:explicitSelection)
    }
    func refreshDirectory(_ options:[CaptionTrack],preferred:String,muted:Bool) {
        guard initialized,copy == nil else { return }
        let auto = CaptionAuto(rawValue:UserDefaults.standard.integer(forKey:"captionAuto")) ?? .off
        guard let update = CaptionLoadPolicy.Directory(previous:tracks,options:options,first:primary,
            second:secondary,wanted:request.wanted,explicit:explicitSelection,preferred:preferred,
            automatic:auto,muted:muted,restoring:waitingForChoice) else {
            directoryNotice = "没有取得新的可用字幕，已保留当前列表。"
            return
        }
        installDirectory(update,explicit:explicitSelection)
    }
    private func installDirectory(_ update:CaptionLoadPolicy.Directory,explicit:Bool) {
        waitingForChoice = update.waiting
        directoryNotice = nil
        let selected = update.waiting.map { CaptionReselectionPolicy.Slots($0,tracks:update.tracks) }
        let left = selected == nil ? update.first : selected?.primary
        let right = selected == nil ? update.second : selected?.secondary
        let unchanged = left == primary && right == secondary && update.mode == request.wanted
        tracks = update.tracks
        primary = left
        secondary = right
        if !Set(lines.keys).isSubset(of:update.retained) {
            lines = lines.filter { update.retained.contains($0.key) }
        }
        // An unrelated addition to the menu must not restart either reader
        // or flash the current overlay while the same requests are in flight.
        if unchanged,busy { return }
        paintedLines = nil
        apply(update.mode,explicit:explicit)
    }

    func voiceChanged() {
        guard copy == nil else { return }
        // Committed dubbing changes and rollbacks keep the same part and
        // its readable cues. Retire in-flight requests from the old voice.
        voiceRevision = UUID()
        directoryLoad = nil
        awaitingVoiceDirectory = true
        directoryNotice = nil
        if busy { apply(request.wanted,explicit:explicitSelection) }
    }

    func installExtension(_ policy:BpxPlayerTrackPolicy,muted:Bool) {
        guard copy == nil,!policy.cues.isEmpty else { return }
        let track = BpxPlayerTrackPolicy.external
        lines[track.id] = policy.cues
        tracks = policy.tracks(tracks)
        // Do not displace a user choice or trigger any load from an external URL.
        guard primary == nil,secondary == nil,waitingForChoice == nil else { return }
        primary = track
        guard !explicitSelection,restoring?.hasNativeChoice != true else { return }
        let auto = CaptionAuto(rawValue:UserDefaults.standard.integer(forKey:"captionAuto")) ?? .off
        apply(auto.mode(track,nil,muted:muted),explicit:false)
    }

    func rows(_ track:CaptionTrack?) -> [Subtitle] {
        guard let key = track?.id else { return [] }
        return lines[key] ?? []
    }
    // PiliSubtitleTools loads one export independently of the selected
    // tracks. A list preview uses the same path and never changes playback.
    struct DocumentRequest:Equatable,Sendable {
        let session,voice:UUID
        let trackRevision:UUID
        let revision:UUID?
        let track:CaptionTrack
    }
    func acceptsDocument(_ request:DocumentRequest) -> Bool {
        guard identity == request.session,voiceRevision == request.voice,tracks.contains(request.track),
              request.trackRevision == documentRevisions.token(request.track),
              request.revision == offlineCaptionRevision,sourceLibrary?.privacy.locked != true else { return false }
        if let scope = loadScope {
            guard let library = sourceLibrary else { return false }
            return scope.accepts(library.historyScope,loggedIn:library.account?.id)
        }
        return sourceLibrary == nil || copy != nil || (request.track.file == nil && request.track.url == nil)
    }
    func document(_ request:DocumentRequest) async throws -> [Subtitle] {
        try Task.checkCancellation()
        guard acceptsDocument(request) else { throw Failure("字幕轨道已更新，请重新选择") }
        let track = request.track
        let available = rows(track)
        if !available.isEmpty { return available }
        let cues:[Subtitle]
        if let copy,track.file != nil {
            cues = try await readOffline(copy,track)
        } else if copy == nil,track.file == nil,let url = track.url,CaptionTrack.trusted(url) {
            cues = try await readOnline(track)
        } else { throw Failure("这条字幕暂时不可用") }
        try Task.checkCancellation()
        guard acceptsDocument(request) else { throw Failure("字幕轨道已更新，请重新选择") }
        guard !cues.isEmpty else { throw Failure("字幕内容为空") }
        return cues
    }
    // Keep a transcript read independent until the user chooses this exact
    // document for playback. A newer active read always takes precedence.
    func adoptPreview(_ request:DocumentRequest,cues:[Subtitle]) {
        guard acceptsDocument(request),!cues.isEmpty,rows(request.track).isEmpty else { return }
        lines[request.track.id] = cues
    }
    func install(_ cues:[Subtitle],name:String,into destination:CaptionReselectionPolicy.Destination? = nil) {
        guard !cues.isEmpty else { return }
        let track = CaptionTrack(id:UUID().uuidString,language:"",label:name,ai:false)
        tracks.insert(track,at:0)
        lines[track.id] = cues
        if let destination {
            if destination == .list {
                restoring?.updateImports(tracks,lines:lines)
            } else { swap(track,first:destination == .primary) }
            return
        }
        secondary = primary ?? secondary
        primary = track
        display(.primary)
    }
    func moveImport(_ track:CaptionTrack,_ direction:CaptionReselectionPolicy.Move) {
        guard let list = CaptionReselectionPolicy.moving(track,direction,in:tracks) else { return }
        tracks = list
        restoring?.updateImports(tracks,lines:lines)
    }
    private func reselect(_ next:CaptionReselectionPolicy.Slots) {
        waitingForChoice = next.waiting
        directoryNotice = nil
        primary = next.primary
        secondary = next.secondary
        paintedLines = nil
        apply(next.display,explicit:true)
    }
    func exchangeWaiting() {
        guard !busy,let waiting = waitingForChoice else { return }
        reselect(CaptionReselectionPolicy.exchanged(waiting,tracks:tracks))
    }
    func swap(_ track:CaptionTrack, first:Bool) {
        if let pending = waitingForChoice ?? restoring?.pendingChoice {
            guard let next = CaptionReselectionPolicy.replacing(pending,with:track,primary:first,
                                                                 tracks:tracks) else { return }
            reselect(next)
            return
        }
        guard let choice = request.choosing(track,asPrimary:first,first:primary,second:secondary,
                                            options:tracks) else { return }
        directoryNotice = nil
        primary = choice.primary
        secondary = choice.secondary
        display(choice.mode)
    }
    func supports(_ value:CaptionMode) -> Bool {
        (!value.first || primary != nil) && (!value.second || secondary != nil)
    }
    func retry() {
        guard !busy else { return }
        apply(request.wanted,explicit:true)
    }
    func retry(_ issue:TrackIssue) {
        guard !busy,failures.contains(where:{ $0.id == issue.id }) else { return }
        apply(request.wanted,explicit:true,only:issue.track)
    }
    func display(_ value:CaptionMode) {
        guard supports(value) else { return }
        waitingForChoice = nil
        directoryNotice = nil
        apply(value,explicit:true)
    }
    func exchange(first:CaptionTrack,second:CaptionTrack) {
        guard !busy,first == primary,second == secondary,first.id != second.id else { return }
        explicitSelection = true
        selection = UUID()
        restoring = nil
        waitingForChoice = nil
        directoryNotice = nil
        primary = second
        secondary = first
        request.exchange()
        paintedLines = nil
        timingRevision = UUID()
    }
    private var binding:CaptionLoadPolicy.Binding {
        .init(session:identity,token:selection,part:loadPart,primary:primary,secondary:secondary)
    }
    private func owns(_ expected:CaptionLoadPolicy.Binding) -> Bool {
        guard !Task.isCancelled,expected == binding else { return false }
        // Some episode sources have no BV and cannot refresh through
        // player-info. They still own their original, session-bound cues.
        guard let scope = loadScope else { return sourceLibrary == nil || copy != nil }
        guard let library = sourceLibrary,!library.privacy.locked else { return false }
        return scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    struct TrackIssue:Sendable,Identifiable {
        let id = UUID()
        let track:CaptionTrack
        let message:String
        let mayRefresh,blocked:Bool
    }
    private func readTrack(_ track:CaptionTrack,for expected:CaptionLoadPolicy.Binding) async -> TrackIssue? {
        guard owns(expected),tracks.contains(track) else { return nil }
        if !readingTracks.contains(track) { readingTracks.append(track) }
        defer {
            if selection == expected.token { readingTracks.removeAll { $0 == track } }
        }
        do {
            let rows:[Subtitle]
            if let copy { rows = try await readOffline(copy,track) }
            else { rows = try await readOnline(track) }
            guard owns(expected),tracks.contains(track) else { return nil }
            guard !rows.isEmpty else { throw Failure("字幕内容为空") }
            // The primary need not wait for a slow companion or its refresh.
            lines[track.id] = rows
            updateVisibleTracks()
            return nil
        } catch {
            guard owns(expected),tracks.contains(track) else { return nil }
            let file = error as? CaptionCDNFailure
            let denied = (error as? Failure).map { $0.code != 0 } ?? false
            return TrackIssue(track:track,message:track.label + " · " + error.localizedDescription,
                mayRefresh:copy == nil && file?.mayRefresh == true,
                blocked:denied || file?.blocksRefresh == true)
        }
    }
    private func refresh(_ issues:[TrackIssue],for expected:CaptionLoadPolicy.Binding) async -> [TrackIssue] {
        guard owns(expected),let part = expected.part,copy == nil,
              issues.contains(where:\.mayRefresh),!issues.contains(where:\.blocked) else { return issues }
        let info:Wire
        do {
            info = try await Service.shared.scopedRequest(.getPlayerInfo,
                ["bvid":part.bv,"cid":String(part.cid)],scope:part.scope,signed:true)
        } catch { return issues }
        guard owns(expected),CaptionLoadPolicy.belongs(info,bv:part.bv,cid:part.cid) else { return issues }
        let fresh = CaptionTrack.read(info["subtitle"]["subtitles"].list)
        // Both failed sides share one player-info response. Successful,
        // imported and BPX tracks are kept, including all of their cues.
        var remaining:[TrackIssue] = []
        for issue in issues {
            guard owns(expected) else { return issues }
            let old = issue.track
            guard issue.mayRefresh,!remaining.contains(where:\.blocked),
                  let index = tracks.firstIndex(of:old),
                  let revised = CaptionLoadPolicy.refreshed(old,options:fresh) else {
                remaining.append(issue)
                continue
            }
            tracks[index] = revised
            if old == primary { primary = revised }
            if old == secondary { secondary = revised }
            if let failure = await readTrack(revised,for:expected) { remaining.append(failure) }
        }
        return remaining
    }
    private func updateVisibleTracks() {
        request.failed(primary:!rows(primary).isEmpty,secondary:!rows(secondary).isEmpty)
    }
    private func finishLoad(_ issues:[TrackIssue]) {
        failures = issues
        message = issues.isEmpty ? nil : issues.map(\.message).joined(separator:"\n")
        if copy == nil,request.wanted == .bilingual,let first = primary,let second = secondary,
           first.url != nil,second.url != nil,first.file == nil,second.file == nil {
            let decision = CaptionLoadPolicy.decision(first:rows(first).count,second:rows(second).count,
                                                       manual:explicitSelection)
            if decision != .keep {
                if decision == .promote { primary = second; secondary = first }
                // Keep both menu entries and the requested mode. A manual
                // retry can restore the other side without downloading both.
                request.failed(primary:true,secondary:false)
                return
            }
        }
        updateVisibleTracks()
    }
    private func apply(_ value:CaptionMode,explicit:Bool,only:CaptionTrack? = nil) {
        guard supports(value) else { return }
        var desired = request
        desired.select(value)
        guard let plan = desired.recovery(primary,secondary,loaded:Set(lines.keys),
            failures:failures.map(\.track),only:only) else { return }
        let remaining = failures.filter { plan.keepFailures.contains($0.track) }
        explicitSelection = explicit
        work?.cancel()
        work = nil
        selection = UUID()
        let expected = binding
        request = desired
        restoring = nil
        message = nil
        failures = remaining
        readingTracks = []
        let pending = plan.load
        busy = !pending.isEmpty
        guard busy else { finishLoad([]); return }
        updateVisibleTracks()
        work = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.selection == expected.token { self.busy = false; self.work = nil; self.readingTracks = [] }
            }
            guard self.owns(expected) else { return }
            var issues:[TrackIssue] = []
            if self.copy == nil,pending.count == 2 {
                async let companion = self.readTrack(pending[1],for:expected)
                if let issue = await self.readTrack(pending[0],for:expected) { issues.append(issue) }
                if let issue = await companion { issues.append(issue) }
            } else {
                for track in pending {
                    guard self.owns(expected) else { return }
                    if let issue = await self.readTrack(track,for:expected) { issues.append(issue) }
                }
            }
            let retried:[TrackIssue]
            if remaining.contains(where:\.blocked) { retried = issues }
            else { retried = await self.refresh(issues,for:expected) }
            guard self.owns(expected) else { return }
            self.finishLoad(remaining + retried)
        }
    }
}

private struct OutlinedCaption:UIViewRepresentable,Equatable {
    let text:String
    let palette:CaptionPalette
    let stroke:Double
    let size:CGFloat
    let family:String
    let weight:Int
    var active:NSRange? = nil
    var secondary = false
    var glassText = false
    var heightBudget:CGFloat? = nil
    func makeUIView(context:Context) -> UILabel {
        let label = UILabel()
        label.textAlignment = .center
        label.lineBreakMode = .byWordWrapping
        label.backgroundColor = .clear
        label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return label
    }
    func updateUIView(_ label:UILabel,context:Context) {
        let weights:[UIFont.Weight] = [.ultraLight,.thin,.light,.regular,.medium,.semibold,.bold,.heavy,.black]
        let strength = weights[max(1,min(weight,weights.count))-1]
        let face: UIFont
        if !family.isEmpty,let custom = UIFont(name:family,size:size) {
            let descriptor = custom.fontDescriptor.addingAttributes([.traits:[UIFontDescriptor.TraitKey.weight:strength.rawValue]])
            face = UIFont(descriptor:descriptor,size:size)
        } else { face = UIFont.systemFont(ofSize:size,weight:strength) }
        let limit = CaptionPlacementPolicy.Room.lineLimit(budget:heightBudget,lineHeight:face.lineHeight,glass:glassText)
        label.numberOfLines = limit
        label.lineBreakMode = limit < (glassText ? 2 : 4) ? .byTruncatingTail : .byWordWrapping
        let alpha:CGFloat = secondary ? 0.88 : 1
        let rendered = NSMutableAttributedString(string:text,attributes:[
            .font:face, .foregroundColor:UIColor(Color(pai:palette.foreground)).withAlphaComponent(alpha),
            .strokeColor:UIColor(Color(pai:palette.outline)),
            .strokeWidth:CaptionPalette.strokePercent(stroke,size:Double(size))
        ])
        if let active,active.location != NSNotFound,NSMaxRange(active) <= rendered.length {
            rendered.addAttribute(.foregroundColor,value:UIColor(Color(pai:palette.highlight)).withAlphaComponent(alpha),range:active)
        }
        label.attributedText = rendered
        label.textAlignment = .center
        label.accessibilityLabel = text
    }
    func sizeThatFits(_ proposal:ProposedViewSize,uiView:UILabel,context:Context) -> CGSize? {
        guard let width = proposal.width,width.isFinite,width > 0 else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width:width,height:.greatestFiniteMagnitude))
        return CGSize(width:min(width,ceil(measured.width)),height:ceil(measured.height))
    }
}

private struct CaptionColorEditor:View {
    enum Field:String,Identifiable {
        case text = "文字颜色",stroke = "描边颜色"
        var id:String { rawValue }
    }
    let field:Field
    let original:CaptionPalette
    let width:Double
    let save:(Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft:String
    init(field:Field,original:CaptionPalette,width:Double,save:@escaping (Int) -> Void) {
        self.field = field
        self.original = original
        self.width = width
        self.save = save
        _draft = State(initialValue:CaptionPalette.hex(field == .text ? original.foreground : original.outline))
    }
    private var parsed:Int? { CaptionPalette.parse(draft) }
    private var palette:CaptionPalette {
        var value = original
        if let parsed {
            if field == .text { value.foreground = parsed } else { value.outline = parsed }
        }
        return value
    }
    private var chosen:Int { field == .text ? palette.foreground : palette.outline }
    private func pick(_ color:Color) {
        var red:CGFloat = 0,green:CGFloat = 0,blue:CGFloat = 0,alpha:CGFloat = 0
        guard UIColor(color).getRed(&red,green:&green,blue:&blue,alpha:&alpha) else { return }
        func byte(_ channel:CGFloat) -> Int { Int((255 * min(1,max(0,channel))).rounded()) }
        draft = CaptionPalette.hex(byte(red) * 65536 + byte(green) * 256 + byte(blue))
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    OutlinedCaption(text:"BiliPai · 字幕预览",palette:palette,stroke:width,size:24,family:"",weight:6)
                        .padding().frame(maxWidth:.infinity).background(Color(white:0.23),in:.rect(cornerRadius:10))
                    ColorPicker(field.rawValue,selection:Binding(get:{ Color(pai:chosen) },set:pick),supportsOpacity:false)
                    TextField("#RRGGBB",text:$draft)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .accessibilityLabel("六位十六进制颜色值")
                    if parsed == nil { Text("请输入六位十六进制颜色值，例如 #FB7299。").font(.footnote) }
                    else if palette.foreground == palette.outline {
                        Text("文字和描边同色，浅色画面下可能难以辨认。").font(.footnote)
                    }
                }
                Section("预设") {
                    ForEach(CaptionPalette.presets.indices,id:\.self) { index in
                        let preset = CaptionPalette.presets[index]
                        Button {
                            draft = CaptionPalette.hex(preset.color)
                        } label: {
                            HStack {
                                Circle().fill(Color(pai:preset.color)).overlay { Circle().stroke(.secondary) }
                                    .frame(width:24,height:24).accessibilityHidden(true)
                                Text(preset.label)
                                Spacer()
                                if parsed == preset.color { Image(systemName:"checkmark") }
                            }
                        }.accessibilityAddTraits(parsed == preset.color ? .isSelected : [])
                    }
                }
            }.navigationTitle(field.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { if let parsed { save(parsed); dismiss() } }.disabled(parsed == nil)
                }
            }
        }
    }
}

// The custom player and its drawers share one SwiftUI tree. The caption
// renderer is hosted by AVKit in a different tree. Pass measured insets,
// never an assumed device width or a second panel-height estimate.
private struct CaptionPanelBounds:PreferenceKey {
    static let name = "BiliPai-caption-panels"
    static let defaultValue:[CaptionPlacementPolicy.Region] = []
    static func reduce(value:inout [CaptionPlacementPolicy.Region],
                       nextValue:() -> [CaptionPlacementPolicy.Region]) {
        value.append(contentsOf:nextValue())
    }
}

struct CaptionRegionProbe:View {
    let kind:CaptionPlacementPolicy.Region.Kind
    init(_ kind:CaptionPlacementPolicy.Region.Kind) { self.kind = kind }
    var body:some View {
        GeometryReader { geo in
            Color.clear.preference(key:CaptionPanelBounds.self,
                value:[.init(kind:kind,rect:geo.frame(in:.named(CaptionPanelBounds.name)))])
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// ExternalSubtitleDropBridge / rememberPiliSubtitleTools. A drop belongs
// to exactly one mounted player or subtitle sheet. A representation from
// Files is read while its temporary access is still valid.
private struct CaptionFileDrop:ViewModifier {
    typealias Drop = CaptionDocument.Drop
    let engine:Transport
    let media:String
    let seat:UUID?
    let suspended:Bool
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var phase
    @AppStorage("privateMode") private var privacy = false
    @State private var mount = UUID()
    @State private var receiving = false
    @State private var pending:Drop.Request?
    @State private var progress:Progress?
    @State private var message:String?
    private var session:CaptionSession { engine.subtitles }
    private var target:Drop.Target? {
        guard !suspended,phase == .active,!library.privacy.locked,!library.showLogin,
              !engine.controlsLocked,!engine.live,!engine.audioOnly,!engine.inPictureInPicture,
              !engine.requestingPicture,!engine.dlna.active,!engine.storySwitching,engine.storyPrompt == nil,
              seat == nil || (engine.seat.detail == seat && !engine.portraitPager),
              let item = engine.source,item.key == media,!item.bv.trimmed.isEmpty,item.cid > 0,
              let part = session.part,part == CaptionClockPolicy.Part(item),!session.loadingDirectory,
              session.accepts(session.trackMenu) else { return nil }
        return .init(mount:mount,session:session.identity,voice:session.voiceRevision,
                     offline:session.offlineCaptionRevision,scope:library.historyScope,part:part,privacy:privacy)
    }
    private func cancel() {
        if let pending { session.endDrop(pending.id) }
        pending = nil
        receiving = false
        progress?.cancel()
        progress = nil
    }
    private func finish(_ request:Drop.Request,_ result:Result<(String,[Subtitle]),Failure>) {
        guard pending == request else { return }
        defer {
            pending = nil
            progress = nil
            session.endDrop(request.id)
        }
        guard session.dropID == request.id,
              let destination = request.destination(target,selection:session.trackMenu.selection) else { return }
        switch result {
        case .failure(let problem):message = problem.message
        case .success(let (name,cues)):
            session.install(cues,name:name,into:destination)
            message = destination == .primary ? "已载入主字幕 · " + name : "选轨已变化，拖入的字幕已加入列表。"
        }
    }
    // Keep provider callbacks away from the UI actor. File representations
    // are ephemeral, so copy the bytes before this callback returns.
    nonisolated private static func receiver(name:String,mime:String?,
        deliver:@escaping @MainActor @Sendable (Result<(String,[Subtitle]),Failure>) -> Void)
        -> @Sendable (URL?,Error?) -> Void {
        { file,error in
            let result:Result<(String,[Subtitle]),Failure>
            do {
                guard error == nil,let file else { throw Failure("无法读取拖入的字幕，请从文件导入。") }
                let (label,data) = try Drop.read(file,displayName:name,mimeType:mime)
                result = .success((label,try CaptionDocument.decode(data,name:label)))
            } catch {
                result = .failure((error as? Failure) ?? Failure("字幕读取失败，请从文件导入。"))
            }
            Task { @MainActor in deliver(result) }
        }
    }
    private func receive(_ items:[NSItemProvider]) -> Bool {
        guard let target,pending == nil,session.dropID == nil,let first = items.first else { return false }
        // Never ask for a file URL or load a dropped link as text. A generic
        // file provider must advertise a supported subtitle filename.
        let types = first.registeredTypeIdentifiers.compactMap { UTType($0) }.filter {
            $0.conforms(to:.data) && !$0.conforms(to:.url)
        }
        let known = types.first { Drop.mime[$0.preferredMIMEType ?? ""] != nil }
        guard let type = known ?? types.first,
              let name = Drop.name(first.suggestedName,mimeType:type.preferredMIMEType) else { return false }
        let request = Drop.Request(target:target,selection:session.trackMenu.selection)
        guard session.beginDrop(request) else { return false }
        pending = request
        message = nil
        let reply = Self.receiver(name:name,mime:type.preferredMIMEType) { result in
            finish(request,result)
        }
        progress = first.loadFileRepresentation(forTypeIdentifier:type.identifier,completionHandler:reply)
        return true
    }
    func body(content:Content) -> some View {
        let active = target
        let types:[UTType] = active != nil && session.dropID == nil ? [.data] : []
        content
            .onDrop(of:types,isTargeted:$receiving,perform:receive)
            .overlay(alignment:.top) {
                if active != nil {
                    if pending != nil {
                        HStack {
                            ProgressView()
                            Text("正在读取字幕")
                            Button("取消",action:cancel).buttonStyle(.borderless)
                        }.padding(12).background(.regularMaterial,in:Capsule()).padding()
                    } else if receiving || message != nil {
                        Label(receiving ? "松开以导入字幕文件" : (message ?? ""),
                              systemImage:"captions.bubble")
                            .font(.callout).lineLimit(2).padding(12)
                            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:14))
                            .padding().privacySensitive().allowsHitTesting(false)
                    }
                }
            }
            .task(id:message) {
                guard let message else { return }
                do { try await Task.sleep(for:.seconds(3)) } catch { return }
                if self.message == message { self.message = nil }
            }
            .onChange(of:active) { _,current in
                if let pending,pending.target != current { cancel() }
                message = nil
            }
            .onDisappear { cancel(); message = nil }
    }
}

struct CaptionViewportReader:ViewModifier {
    let engine:Transport
    let seat:UUID
    let media:String
    @State private var mount = UUID()
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var phase
    private struct Measure:Equatable {
        let session:UUID
        let space:CaptionPlacementPolicy.Space?
    }
    private var active:Bool {
        phase == .active && engine.seat.detail == seat && engine.source?.key == media &&
            !engine.portraitPager && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.live && !engine.audioOnly && !engine.dlna.active &&
            (engine.subtitles.mode != .off || !engine.bullets.isEmpty)
    }
    func body(content:Content) -> some View {
        let session = engine.subtitles.identity
        let enabled = active
        let rtl = direction == .rightToLeft
        content
            .coordinateSpace(name:CaptionPanelBounds.name)
            .overlayPreferenceValue(CaptionPanelBounds.self) { frames in
                let measured = Measure(session:session,
                    space:enabled ? CaptionPlacementPolicy.Space.measure(frames,rtl:rtl) : nil)
                Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    .onChange(of:measured,initial:true) { _,next in
                        guard next.session == engine.subtitles.identity else { return }
                        engine.subtitles.reserve(active ? next.space : nil,for:mount)
                    }
            }
            .onDisappear { engine.subtitles.reserve(nil,for:mount) }
            .modifier(CaptionFileDrop(engine:engine,media:media,seat:seat,suspended:false))
    }
}

private struct CaptionLineBounds:PreferenceKey {
    static let defaultValue:[CaptionPlacementPolicy.Hit] = []
    static func reduce(value:inout [CaptionPlacementPolicy.Hit],nextValue:() -> [CaptionPlacementPolicy.Hit]) {
        value.append(contentsOf:nextValue())
    }
}

// The AVKit content view stays passive. Each painted line publishes its
// own rectangle to this viewport's coordinator. No screen-wide drag layer.
@MainActor @Observable final class CaptionPlacementTouch {
    typealias Policy = CaptionPlacementPolicy
    @ObservationIgnored private(set) var hit:Policy.Hit?
    @ObservationIgnored private var down:Policy.Drag?
    private var preview:Double?
    var dragging:Bool { preview != nil }
    func measure(_ samples:[Policy.Hit],owner:Policy.Owner) {
        guard let sample = Policy.Hit.lines(samples,owner:owner) else {
            detach(owner.mount)
            return
        }
        if sample.owner != hit?.owner { cancel() }
        hit = sample
    }
    func detach(_ mount:UUID) {
        guard hit?.owner.mount == mount else { return }
        hit = nil
        cancel()
    }
    func offset(owner:Policy.Owner,saved:Double) -> Double {
        if let preview,down?.owner == owner { return preview }
        return Policy.normalized(saved)
    }
    func arm(_ owner:Policy.Owner) {
        cancel()
        let value = UserDefaults.standard.double(forKey:Policy.preference(portrait:owner.portrait))
        down = .init(owner:owner,initial:Policy.normalized(value))
    }
    func ready(_ owner:Policy.Owner?) -> Bool {
        guard let owner,let down else { return false }
        return owner == down.owner && hit?.owner == owner && !Policy.locked()
    }
    func move(_ y:CGFloat,owner:Policy.Owner?,commit:Bool) {
        guard ready(owner),let down,let value = down.fraction(translation:y,active:owner) else {
            cancel()
            return
        }
        if commit {
            let key = Policy.preference(portrait:down.owner.portrait)
            UserDefaults.standard.set(value,forKey:key)
            cancel()
        } else { preview = value }
    }
    func cancel() {
        down = nil
        if preview != nil { preview = nil }
    }
}

struct CaptionOverlay: View {
    let session:CaptionSession
    let clock:Double
    let seek:UInt
    let placement:CaptionPlacementTouch
    let fullScreen,portrait,portraitControls,portraitComments:Bool
    let chrome:BulletChrome
    let reservedTop,reservedBottom:CGFloat
    @State private var mounted = UUID()
    @State private var textHeight:CGFloat = 0
    @AppStorage("glass") private var glass = true
    @AppStorage("playerGlass") private var playerGlass = true
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(CaptionPlacementPolicy.lockKey) private var locked = true
    @AppStorage(CaptionPlacementPolicy.normalKey) private var ordinaryOffset = 0.0
    @AppStorage(CaptionPlacementPolicy.portraitKey) private var portraitOffset = 0.0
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
    @AppStorage("captionFont") private var font = ""
    @AppStorage(CaptionPalette.textKey) private var textColor = ""
    @AppStorage(CaptionPalette.strokeKey) private var strokeColor = ""
    private var palette:CaptionPalette { CaptionPalette(text:textColor,stroke:strokeColor,yellow:yellow) }
    private var glassEnabled:Bool { glass && playerGlass && !opaque && contrast != .increased }
    private var external:Bool {
        (session.mode.first && CaptionPlacementPolicy.imported(session.primary)) ||
        (session.mode.second && CaptionPlacementPolicy.imported(session.secondary))
    }
    private var appearance:CaptionPlacementPolicy.Appearance {
        .init(scale:scale,full:full,weight:weight,stroke:stroke,padding:padding,bottom:bottom,
              opacity:opacity,palette:palette,font:font,top:top)
    }
    private var currentLines:CaptionPlacementPolicy.Lines {
        func cue(_ track:CaptionTrack?) -> Subtitle? {
            CaptionDocument.row(session.rows(track),at:clock,delay:session.offset)
        }
        return .init(primary:session.mode.first ? cue(session.primary) : nil,
                     secondary:session.mode.second ? cue(session.secondary) : nil)
    }
    var body:some View {
        GeometryReader { geo in
            let viewport = geo.size
            let style = appearance
            let lines = currentLines
            let timing = session.placementTiming(seek:seek)
            let room = CaptionPlacementPolicy.Room(viewport:viewport,space:timing.space,portrait:portrait,
                safeTop:geo.safeAreaInsets.top,safeBottom:fullScreen ? geo.safeAreaInsets.bottom : 0,
                reservedTop:max(reservedTop,locked ? 0 : CGFloat(chrome.top)),
                reservedBottom:max(reservedBottom,locked ? 0 : CGFloat(chrome.bottom)),
                safeLeading:geo.safeAreaInsets.leading,safeTrailing:geo.safeAreaInsets.trailing)
            let useGlass = glassEnabled && !external
            let insets = style.insets(width:room.width,glass:useGlass,portrait:portrait)
            let count = (lines.primary == nil ? 0 : 1) + (lines.secondary == nil ? 0 : 1)
            let budget = room.lineBudget(count:count,glass:style.glassText(useGlass))
            let owner = CaptionPlacementPolicy.Owner(mount:mounted,session:session.identity,size:viewport,
                portrait:portrait,full:fullScreen,top:top,locked:locked,mode:session.mode.rawValue,
                primary:session.primary?.id,secondary:session.secondary?.id,timing:timing)
            let bottomBase = portrait
                ? CaptionPlacementPolicy.portraitBottom(controls:portraitControls,locked:locked,comments:portraitComments)
                : CaptionPlacementPolicy.bottom(full:fullScreen,controls:chrome.top > 0 || chrome.bottom > 0,
                      locked:locked,safe:geo.safeAreaInsets.bottom,bar:CGFloat(chrome.bottom),persistent:reservedBottom)
            let offset = placement.offset(owner:owner,saved:portrait ? portraitOffset : ordinaryOffset)
            let edge = CaptionPlacementPolicy.edge(top:top,margin:insets.margin,
                base:top ? max(0,geo.safeAreaInsets.top-room.top) : max(0,bottomBase-room.bottom),
                offset:offset,height:room.height,lines:textHeight,offsetHeight:viewport.height)
            VStack(spacing:0) {
                if let budget,let cue = lines.secondary {
                    line(cue,secondary:true,prominent:lines.secondaryAsPrimary && !external,
                         style:style,owner:owner,width:room.width,budget:budget)
                }
                if let budget,let cue = lines.primary {
                    line(cue,secondary:false,prominent:true,style:style,owner:owner,width:room.width,budget:budget)
                }
            }
            .fixedSize(horizontal:false,vertical:true)
            .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { textHeight = $0 }
            .backgroundPreferenceValue(CaptionLineBounds.self) { lines in
                Color.clear.onChange(of:lines,initial:true) { _,samples in
                    placement.measure(samples,owner:owner)
                    session.publishLines(placement.hit,for:mounted)
                }
            }
            .padding(.horizontal,insets.horizontal)
            .offset(y:top ? edge : -edge)
            .frame(width:room.width,height:room.height,alignment:top ? .top : .bottom)
            .clipped()
            .padding(.leading,room.leading).padding(.top,room.top)
            .frame(width:viewport.width,height:viewport.height,alignment:.topLeading)
            .coordinateSpace(name:"caption-viewport")
            .clipped()
        }
        .allowsHitTesting(false)
        .onDisappear {
            placement.detach(mounted)
            session.publishLines(nil,for:mounted)
        }
    }
    private func line(_ cue:Subtitle,secondary:Bool,prominent:Bool,
                      style:CaptionPlacementPolicy.Appearance,owner:CaptionPlacementPolicy.Owner,
                      width:CGFloat,budget:CGFloat) -> some View {
        let shadow = style.glassText(glassEnabled && !external)
        let large = session.textSize.usesLargeText(defaultLarge:big)
        let preferred = style.pointSize(width:width,large:large,prominent:prominent,
                                       glass:glassEnabled,fullscreen:fullScreen && !portrait,external:external)
        let size = min(preferred,max(9,budget/1.3))
        return OutlinedCaption(text:cue.text,palette:style.palette,stroke:shadow ? 0 : style.stroke,size:size,
                               family:style.font,weight:shadow ? (prominent ? 6 : 4) : style.weight,
                               active:activeWord(cue),secondary:secondary,glassText:shadow,heightBudget:budget)
            .equatable()
            .shadow(color:.black.opacity(shadow ? 0.85 : 0),radius:shadow ? 6 : 0,y:shadow ? 1.5 : 0)
            .padding(.vertical,shadow ? 0 : 2).padding(.horizontal,shadow ? 0 : 4)
            .background(.black.opacity(shadow ? 0 : min(1,max(0,style.opacity))))
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key:CaptionLineBounds.self,
                        value:[.init(owner:owner,box:proxy.frame(in:.named("caption-viewport")))])
                }
            }
    }
    private func activeWord(_ cue:Subtitle) -> NSRange? {
        guard words else { return nil }
        return CaptionPalette.activeWord(cue,at:clock,delay:session.offset)
    }
}

private struct CaptionPositionSettings:View {
    var portrait:Bool? = nil
    @AppStorage(CaptionPlacementPolicy.lockKey) private var locked = true
    @AppStorage(CaptionPlacementPolicy.normalKey) private var ordinary = 0.0
    @AppStorage(CaptionPlacementPolicy.portraitKey) private var vertical = 0.0
    private func adjustment(_ title:String,_ offset:Binding<Double>) -> some View {
        VStack(alignment:.leading,spacing:4) {
            LabeledContent(title,value:String(format:"%+.0f%%",100*offset.wrappedValue))
            Slider(value:offset,in:-0.3...0.3,step:0.01)
                .accessibilityLabel(title)
                .accessibilityValue(String(format:"%+.0f%%",100*offset.wrappedValue))
        }
    }
    var body:some View {
        Section {
            Toggle("锁定字幕位置",isOn:$locked).accessibilityIdentifier("caption-position-lock")
            if !locked {
                if portrait != true { adjustment("普通播放位置",$ordinary) }
                if portrait != false { adjustment("竖屏短视频位置",$vertical) }
            }
            Button("恢复默认位置") {
                if portrait != true { ordinary = 0 }
                if portrait != false { vertical = 0 }
            }
        } footer: {
            Text("解锁后可在画面上按住字幕上下拖动。普通播放和竖屏短视频分别记住位置，向上为负，向下为正。")
        }
    }
}

struct CaptionAppearance: View {
    private let partOffset:Binding<Double>?
    init(partOffset:Binding<Double>? = nil) { self.partOffset = partOffset }
    @AppStorage(CaptionPalette.textKey) private var textColor = ""
    @AppStorage(CaptionPalette.strokeKey) private var strokeColor = ""
    private var palette:CaptionPalette { CaptionPalette(text:textColor,stroke:strokeColor,yellow:yellow) }
    @State private var editing:CaptionColorEditor.Field?
    private func tone(_ field:CaptionColorEditor.Field) -> some View {
        let rgb = field == .text ? palette.foreground : palette.outline
        return Button { editing = field } label: {
            HStack {
                Text(field.rawValue)
                Spacer()
                Text(CaptionPalette.hex(rgb)).font(.caption.monospaced()).foregroundStyle(.secondary)
                Circle().fill(Color(pai:rgb)).overlay { Circle().stroke(.secondary) }
                    .frame(width:24,height:24).accessibilityHidden(true)
            }
        }.accessibilityLabel(Text(field.rawValue)).accessibilityValue(Text(CaptionPalette.hex(rgb)))
            .accessibilityIdentifier(field == .text ? "pai-caption-color" : "pai-caption-outline")
    }
    @State private var fonts = SubtitleFontStore()
    @State private var importing = false
    @AppStorage("captionFont") private var font = ""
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
                    OutlinedCaption(text:"BiliPai · 字幕预览",palette:palette,stroke:stroke,
                                    size:CGFloat((big ? 18.0 : 16.0)*scale),family:font,weight:weight)
                        .padding(5).background(.black.opacity(opacity))
                }.frame(height:100).clipShape(.rect(cornerRadius:12))
                Picker("自动开启",selection:$auto) {
                    ForEach(CaptionAuto.allCases,id:\.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("逐字高亮",isOn:$words)
                Toggle("默认使用大号字幕",isOn:$big)
                if let partOffset { CaptionOffsetControls(offset:partOffset) }
                tone(.text)
                tone(.stroke)
                Toggle("放在视频顶部",isOn:$top)
            } footer: { Text("自动开启方式从下一个分集生效。逐字高亮需要字幕提供时间信息。") }
            CaptionPositionSettings()
            Section("样式") {
                slider("普通字号",.scale,$scale)
                slider("全屏字号",.full,$full)
                slider("字重",.weight,integer($weight))
                slider("描边宽度",.stroke,$stroke)
                slider("左右边距",.padding,integer($padding))
                slider(top ? "顶部边距" : "底部边距",.bottom,integer($bottom))
                slider("背景不透明度",.opacity,$opacity)
                Button("恢复默认样式") {
                    let style = CaptionPlacementPolicy.Appearance()
                    scale = style.scale; full = style.full; opacity = style.opacity
                    bottom = style.bottom; padding = style.padding
                    textColor = "#FFFFFF"; strokeColor = "#000000"
                    stroke = style.stroke; weight = style.weight; big = false; yellow = false; top = false; words = true
                    UserDefaults.standard.set(true,forKey:CaptionPlacementPolicy.lockKey)
                    UserDefaults.standard.set(0.0,forKey:CaptionPlacementPolicy.normalKey)
                    UserDefaults.standard.set(0.0,forKey:CaptionPlacementPolicy.portraitKey)
                }
            }
            Section {
                Picker("字体",selection:$font) {
                    Text("系统字体").tag("")
                    ForEach(fonts.files,id:\.id) { file in Text(file.displayName).tag(file.postScript) }
                }
                Button("导入 TTF、OTF 或 TTC") { importing = true }
                ForEach(fonts.files,id:\.id) { file in
                    LabeledContent(file.displayName,value:SubtitleFont.size(file.bytes))
                }.onDelete { index in
                    for position in index where position < fonts.files.count {
                        fonts.remove(fonts.files[position])
                    }
                }
                if let issue = fonts.issue {
                    Text(issue).font(.footnote).foregroundStyle(.red)
                }
            } header: {
                Text("字幕字体")
            } footer: {
                Text("字体只保存在本机，最多 12 个，单个不超过 32 MiB。导入失败会保留原字体；删除当前字体后回到系统字体。")
            }
            .fileImporter(isPresented:$importing,allowedContentTypes:[.font]) { result in
                if case .success(let url) = result { fonts.importFont(from:url) }
            }
        }.navigationTitle("字幕偏好与样式")
        .sheet(item:$editing) { field in
            CaptionColorEditor(field:field,original:palette,width:stroke) { color in
                if field == .text {
                    textColor = CaptionPalette.hex(color)
                    yellow = color == 0xFFFF00 || color == 0xFFEB3B
                } else { strokeColor = CaptionPalette.hex(color) }
            }
        }
    }

    private func integer(_ binding:Binding<Int>) -> Binding<Double> {
        Binding(get:{ Double(binding.wrappedValue) },set:{ value in
            if let next = Int(exactly:value) { binding.wrappedValue = next }
        })
    }
    private func slider(_ name:String,_ field:CaptionPlacementPolicy.StyleField,_ value:Binding<Double>) -> some View {
        let ticks = Binding<Double>(get:{ field.tick(for:value.wrappedValue) },
                                    set:{ value.wrappedValue = field.value(at:$0) })
        func label(_ value:Double) -> String {
            switch field {
            case .scale,.full,.opacity:return String(format:"%.0f%%",value*100)
            default:return String(format:"%g",value)
            }
        }
        let current = label(value.wrappedValue)
        let normal = label(field.original)
        return VStack(alignment:.leading,spacing:2) {
            HStack {
                LabeledContent(name,value:current).monospacedDigit()
                Button { value.wrappedValue = field.original } label: {
                    Image(systemName:"arrow.counterclockwise").frame(width:44,height:44)
                }
                .buttonStyle(.borderless)
                .disabled(value.wrappedValue == field.original)
                .accessibilityLabel("将\(name)恢复为\(normal)")
                .accessibilityIdentifier("caption-style-reset-" + field.rawValue)
            }
            HStack {
                Slider(value:ticks,in:field.ticks,step:1)
                    .accessibilityLabel(name)
                    .accessibilityValue(current)
                    .accessibilityIdentifier("caption-style-slider-" + field.rawValue)
                Stepper(name,value:ticks,in:field.ticks,step:1)
                    .labelsHidden()
                    .accessibilityLabel("微调\(name)")
                    .accessibilityValue(current)
                    .accessibilityIdentifier("caption-style-step-" + field.rawValue)
            }
        }
    }
}

private struct CaptionOffsetControls:View {
    typealias Shift = CaptionClockPolicy.Adjustment
    @Binding var offset:Double
    private func adjust(_ action:Shift) { offset = action.apply(offset) }
    var body:some View {
        let ms = Shift.milliseconds(offset)
        let signed = ms > 0 ? "+\(ms)" : String(ms)
        VStack(alignment:.leading,spacing:8) {
            LabeledContent("字幕时间偏移") {
                Text(signed + " ms").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value:Binding(get:{ Double(Shift.milliseconds(offset)) },
                                 set:{ offset = Shift.seconds($0) }),in:-60_000...60_000,step:1)
                .accessibilityLabel("字幕时间偏移")
                .accessibilityValue(Text(signed + " 毫秒"))
                .accessibilityIdentifier("caption-offset-slider")
            HStack {
                Button("−100 ms") { adjust(.earlier) }.disabled(ms <= Shift.range.lowerBound)
                    .accessibilityLabel("字幕提前 100 毫秒")
                    .accessibilityIdentifier("caption-offset-earlier")
                Spacer()
                Button("重置") { adjust(.reset) }.disabled(ms == 0)
                    .accessibilityLabel("重置时间偏移")
                    .accessibilityIdentifier("caption-offset-reset")
                Spacer()
                Button("+100 ms") { adjust(.later) }.disabled(ms >= Shift.range.upperBound)
                    .accessibilityLabel("字幕延后 100 毫秒")
                    .accessibilityIdentifier("caption-offset-later")
            }
            .font(.subheadline.monospacedDigit())
            .buttonStyle(.borderless)
        }
        .padding(.vertical,4)
    }
}

private struct CaptionFile:FileDocument {
    static var readableContentTypes:[UTType] { [.data,.json,.plainText] }
    let buffer:CaptionDocument.ExportBuffer
    init(_ data:Data) { buffer = .init(data) }
    init(configuration:ReadConfiguration) throws { self.init(configuration.file.regularFileContents ?? Data()) }
    func fileWrapper(configuration:WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:try buffer.contents())
    }
}

// Keep the playback clock in a leaf, so scrolling a long transcript does
// not rebuild the full settings form on every time observation.
private struct CaptionTranscriptClock:View {
    let engine:Transport
    let cues:[Subtitle]
    let shift:Double
    @Binding var highlighted:Int?
    var body:some View {
        let active = CaptionDocument.index(cues,at:engine.surfaceClock,delay:shift)
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of:active,initial:true) { _,index in highlighted = index }
    }
}

private struct CaptionCueLocator:View {
    let active:Int?
    let count:Int
    let proxy:ScrollViewProxy
    var body:some View {
        Button {
            if let active { proxy.scrollTo("caption-cue-\(active)",anchor:.center) }
        } label: {
            HStack {
                Image(systemName:"scope")
                if let active {
                    Text("定位当前字幕").lineLimit(1)
                    Spacer()
                    Text("\(active+1) / \(count)").monospacedDigit()
                } else {
                    Text("当前没有字幕")
                    Spacer()
                    Text("共 \(count) 条").monospacedDigit()
                }
            }
        }
        .disabled(active == nil)
        .accessibilityIdentifier("caption-transcript-locate")
    }
}

struct CaptionPanel:View {
    private typealias Reselection = CaptionReselectionPolicy
    let engine:Transport
    let item:Media
    let retry:() -> Void
    @Environment(\.dismiss) private var close
    @Environment(\.scenePhase) private var phase
    @AppStorage("cacheWifi") private var cacheWiFi = false
    @State private var cacheNotice:String?
    @State private var importing = false
    @State private var exporting = false
    private struct ExportRun {
        let plan:CaptionDocument.Export
        let request:CaptionSession.DocumentRequest
        var file:CaptionFile?
        var cues:[Subtitle] = []
        var filename:String {
            CaptionDocument.filename(bv:plan.bv,cid:plan.cid,label:request.track.label,format:plan.format)
        }
    }
    @State private var exportRun:ExportRun?
    @State private var retryExport:CaptionDocument.Export?
    @State private var exportNotice:String?
    @State private var task:Task<Void,Never>?
    @State private var directoryTask:Task<Void,Never>?
    @State private var readingDocument:CaptionSession.DocumentRequest?
    @State private var failure:String?
    @State private var importPlan:(menu:Reselection.Menu,destination:Reselection.Destination)?
    @State private var sourceNotice:String?
    @State private var presentedSession:UUID?
    @State private var reading = false
    private struct Preview {
        let request:CaptionSession.DocumentRequest
        let cues:[Subtitle]
    }
    @State private var preview:Preview?
    @State private var highlighted:Int?
    @State private var progress = ""
    private var session:CaptionSession { engine.subtitles }
    private func current(_ token:UUID) -> Bool {
        guard presentedSession == token,token == session.identity,!engine.storySwitching,
              let source = engine.source else { return false }
        return source.key == item.key && source.bv == item.bv && source.cid == item.cid
    }

    var body:some View {
        let token = session.identity
        let picker = exportRun
        let offset = Binding<Double>(get:{ session.offset },set:{ value in
            if current(token) { session.offset = value }
        })
        NavigationStack {
            ScrollViewReader { proxy in
              Form {
                Section("字幕轨道") {
                    if let waiting = session.waitingForChoice { pending(waiting,token:token) }
                    if !session.tracks.isEmpty {
                        Picker("显示",selection:Binding(get:{ session.requestedMode },set:{
                            if current(token) { session.display($0) }
                        })) {
                            ForEach(CaptionMode.allCases.filter(session.supports),id:\.rawValue) { Text($0.label).tag($0) }
                        }.pickerStyle(.segmented)
                        selector(primary:true)
                        if session.tracks.count > 1 || session.secondary != nil || session.waitingForChoice != nil {
                            selector(primary:false)
                        }
                        if let first = session.primary,let second = session.secondary {
                            Button("交换主副字幕",systemImage:"arrow.up.arrow.down") {
                                if current(token) { session.exchange(first:first,second:second) }
                            }
                            .disabled(session.busy)
                            .accessibilityIdentifier("caption-swap-tracks")
                        }
                        trackStatus(token)
                    } else if !session.initialized && !session.loadingDirectory {
                        Text("还没取得字幕列表").foregroundStyle(.secondary)
                    } else if !session.loadingDirectory {
                        Text(engine.offline ? "本集没有缓存字幕" : "本集没有平台字幕").foregroundStyle(.secondary)
                    }
                    if let sourceNotice { Text(sourceNotice).font(.footnote).foregroundStyle(.secondary) }
                    if engine.offline,!engine.audioOnly,!engine.live {
                        offlineUpdate(token)
                    } else if !engine.offline,!item.bv.isEmpty,item.cid > 0 {
                        if session.loadingDirectory { ProgressView("获取平台字幕列表") }
                        else if session.lacksDirectory {
                            Button("重新获取平台字幕列表") {
                                if current(token),session.lacksDirectory,!session.loadingDirectory { retry() }
                            }
                        } else {
                            Button("刷新平台字幕列表") {
                                guard current(token),!session.loadingDirectory else { return }
                                directoryTask?.cancel()
                                directoryTask = Task {
                                    guard !Task.isCancelled,current(token) else { return }
                                    do { try await engine.refreshCaptionDirectory(for:item,session:token) }
                                    catch { if !Task.isCancelled,current(token) { failure = error.localizedDescription } }
                                }
                            }.accessibilityIdentifier("caption-directory-refresh")
                        }
                        if let notice = session.directoryNotice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                    }
                }
                CaptionPositionSettings(portrait:engine.portraitPager)
                Section {
                    Picker("本集字幕字号",selection:Binding(get:{ session.textSize },set:{ value in
                        if current(token) { session.textSize = value }
                    })) {
                        ForEach(CaptionShelf.TextSize.allCases,id:\.rawValue) { size in
                            Text(size.label).tag(size)
                        }
                    }
                    .accessibilityIdentifier("caption-part-text-size")
                    CaptionOffsetControls(offset:offset)
                    NavigationLink("字幕偏好与样式") { CaptionAppearance(partOffset:offset) }
                } footer: { Text("正数让字幕延后，负数让字幕提前。每个分 P 单独调整，最近的设置仅在本次使用期间保留。") }
                Section {
                    Menu("从文件导入字幕",systemImage:"doc.badge.plus") {
                        ForEach(Reselection.Destination.allCases,id:\.rawValue) { destination in
                            Button(destination.rawValue) {
                                guard current(token),!reading,!engine.offline || !session.loadingDirectory else { return }
                                importPlan = (session.trackMenu,destination)
                                importing = true
                            }
                        }
                    }.disabled(reading || exporting || session.dropID != nil || (engine.offline && session.loadingDirectory))
                    if reading {
                        HStack {
                            ProgressView(progress)
                            if let run = exportRun {
                                Spacer()
                                Button("取消准备",role:.cancel) {
                                    finishExport(run,retry:true,notice:"已取消准备，未打开保存窗口。")
                                }.buttonStyle(.borderless).accessibilityIdentifier("caption-export-cancel")
                            }
                        }
                    }
                    exporter(token)
                } footer: { Text("支持 JSON、BCC、SRT、WebVTT、ASS 和 SSA。可将单个字幕文件拖到播放页或此面板用作主字幕。导入仅对当前分集有效。导出保留原时间轴。") }
                importOrder(token)
                transcript(token,proxy:proxy)
              }
              .background {
                  // Keep tracking the clock when the locator has scrolled
                  // out of a long list and its row has been recycled.
                  let track = transcriptTrack
                  let rows = transcriptRows(track)
                  if !rows.isEmpty {
                      CaptionTranscriptClock(engine:engine,cues:rows,shift:session.offset,highlighted:$highlighted)
                          .id(track?.id)
                  }
              }
              .modifier(CaptionFileDrop(engine:engine,media:item.key,seat:nil,
                                        suspended:reading || importing || exporting || !current(token)))
            }.navigationTitle("字幕").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { close() } }
            .problem($failure)
            .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
                defer { importPlan = nil }
                guard let url = try? result.get(),let plan = importPlan,plan.menu.session == token,current(token) else { return }
                open(url,into:plan.destination,menu:plan.menu)
            }
            .fileExporter(isPresented:$exporting,document:picker?.file,
                          contentTypes:[picker?.plan.format == .json ? UTType.json : UTType.data],
                          defaultFilename:picker?.filename) { result in
                guard let picker,exportRun?.plan.id == picker.plan.id else { return }
                guard validExport(picker) else { withdrawExport(picker); return }
                switch result {
                case .success(let url):
                    finishExport(picker,retry:false,notice:"字幕已保存 · " + url.lastPathComponent)
                case .failure(let error):
                    finishExport(picker,retry:true,notice:"字幕未保存。")
                    if !(error is CancellationError) { failure = error.localizedDescription }
                }
            } onCancellation: {
                if let picker { finishExport(picker,retry:true,notice:"已取消保存。") }
            }
        }
        .onAppear { if presentedSession == nil { presentedSession = token } }
        .onChange(of:session.identity) {
            if let run = exportRun { withdrawExport(run) }
            directoryTask?.cancel(); task?.cancel(); close()
        }
        .onChange(of:exportRun.map { validExport($0) }) { _,valid in
            if valid == false,let run = exportRun { withdrawExport(run) }
        }
        .onChange(of:session.timingRevision) {
            guard let run = exportRun,run.file != nil else { return }
            let latest = session.rows(run.request.track)
            if !latest.isEmpty,latest != run.cues { withdrawExport(run) }
        }
        .onChange(of:phase) { _,next in
            if next == .background,engine.offline { directoryTask?.cancel() }
        }
        .onChange(of:session.documentRevisions) {
            if let preview,!session.acceptsDocument(preview.request) {
                self.preview = nil
                highlighted = nil
                sourceNotice = "浏览的字幕已变化，列表已改为跟随播放器。可在下方重新选择。"
            }
            if let readingDocument,!session.acceptsDocument(readingDocument) {
                task?.cancel()
                self.readingDocument = nil
                reading = false
                sourceNotice = "正在读取的字幕已变化，请重新选择轨道。"
            }
        }
        .onChange(of:session.offlineCaptionRevision) {
            task?.cancel()
            readingDocument = nil
            preview = nil
            reading = false
        }
        .onChange(of:session.voiceRevision) {
            task?.cancel()
            readingDocument = nil
            reading = false
            preview = nil
        }
        .onDisappear {
            if let run = exportRun,!exporting { finishExport(run,retry:true,notice:"字幕导出准备已中断。") }
            directoryTask?.cancel(); task?.cancel()
        }
    }

    @ViewBuilder private func pending(_ waiting:CaptionLoadPolicy.Choice,token:UUID) -> some View {
        let menu = session.trackMenu
        let left = waiting.mode.first && session.primary == nil
        let right = waiting.mode.second && session.secondary == nil
        if left || right {
            VStack(alignment:.leading,spacing:6) {
                if left { Label("主字幕 · " + Reselection.description(waiting.first),systemImage:"clock") }
                if right { Label("副字幕 · " + Reselection.description(waiting.second),systemImage:"clock") }
                Text("更新列表时会按原轨恢复。可以单独改选主字幕或副字幕，另一轨的选择会保留。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("caption-waiting-tracks")
            if waiting.mode == .bilingual,session.primary != nil || session.secondary != nil {
                Button("互换主副位置并继续等待",systemImage:"arrow.up.arrow.down") {
                    guard current(token),session.accepts(menu),session.waitingForChoice == waiting else { return }
                    session.exchangeWaiting()
                }.disabled(session.busy).accessibilityIdentifier("caption-swap-pending")
            }
            let action = session.requestedMode == .off ? "停止等待并关闭字幕" : "只保留当前\(session.requestedMode.label)"
            Button(action) {
                guard current(token),session.accepts(menu),session.waitingForChoice == waiting else { return }
                session.display(session.requestedMode)
            }.accessibilityIdentifier("caption-end-wait")
        }
    }

    @ViewBuilder private func importOrder(_ token:UUID) -> some View {
        let entries = session.tracks.filter { Reselection.Source($0) == .local }
        let menu = session.trackMenu
        if entries.count > 1 {
            Section {
                ForEach(entries) { track in
                    HStack {
                        Text(verbatim:Reselection.title(track,in:session.tracks)).lineLimit(2)
                        Spacer()
                        Button("上移",systemImage:"arrow.up") {
                            if current(token),session.accepts(menu,track:track) { session.moveImport(track,.up) }
                        }.disabled(entries.first == track)
                        Button("下移",systemImage:"arrow.down") {
                            if current(token),session.accepts(menu,track:track) { session.moveImport(track,.down) }
                        }.disabled(entries.last == track)
                    }.buttonStyle(.borderless).labelStyle(.iconOnly)
                }
            } header: { Text("导入文件顺序") } footer: {
                Text("仅调整菜单顺序，不切换字幕或更改时间偏移。")
            }
        }
    }

    // OfflineSubtitleControlSheet. Opening this section is strictly local.
    @ViewBuilder private func offlineUpdate(_ token:UUID) -> some View {
        if OfflineCaptionPolicy.eligible(item) {
            if session.loadingDirectory {
                HStack {
                    ProgressView(session.offlineProgress ?? "获取平台字幕列表")
                    Spacer()
                    Button("取消",role:.cancel) {
                        guard current(token),session.loadingDirectory else { return }
                        directoryTask?.cancel()
                        cacheNotice = "已取消更新，保留原字幕。"
                    }.buttonStyle(.borderless)
                }
                .accessibilityIdentifier("caption-cache-updating")
            } else {
                Button("联网更新字幕",systemImage:"arrow.clockwise") {
                    guard current(token),engine.offline,phase == .active,!session.loadingDirectory,
                          !reading,!importing,!exporting else { return }
                    directoryTask?.cancel()
                    cacheNotice = nil
                    directoryTask = Task {
                        guard !Task.isCancelled,current(token),engine.offline else { return }
                        do {
                            let count = try await engine.refreshCachedCaptions(for:item,session:token)
                            guard !Task.isCancelled,current(token) else { return }
                            cacheNotice = "已缓存 \(count) 条字幕轨道"
                        } catch {
                            guard !Task.isCancelled,current(token),!(error is CancellationError) else { return }
                            failure = error.localizedDescription
                        }
                    }
                }
                .disabled(reading || importing || exporting || phase != .active)
                .accessibilityIdentifier("caption-cache-refresh")
            }
            if let cacheNotice {
                Text(cacheNotice).font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(cacheWiFi ? "仅通过 Wi-Fi 下载本集可用字幕。更新成功后替换缓存中的平台字幕。" :
                        "下载本集可用字幕，可能使用蜂窝数据。更新成功后替换缓存中的平台字幕。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text("缓存缺少视频标识，无法联网更新字幕。").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func trackStatus(_ token:UUID) -> some View {
        let visible = session.mode
        if session.busy {
            let titles = session.readingTracks.map(\.label).joined(separator:"、")
            ProgressView(titles.isEmpty ? "正在获取字幕" : "正在加载 " + titles)
        }
        if visible != session.requestedMode {
            let shown = visible == .primary ? session.primary : visible == .secondary ? session.secondary : nil
            if let shown {
                Text("当前显示\(visible.label) · \(shown.label)").font(.footnote).foregroundStyle(.secondary)
            } else if !session.busy {
                Text("所选字幕暂时不可用").font(.footnote).foregroundStyle(.secondary)
            }
            if !session.busy,session.failures.isEmpty,session.requestedMode == .bilingual,
               !session.rows(session.primary).isEmpty,!session.rows(session.secondary).isEmpty {
                Button("仍然显示两轨字幕") {
                    if current(token) { session.display(.bilingual) }
                }
            }
        }
        ForEach(session.failures) { issue in
            let first = issue.track == session.primary
            VStack(alignment:.leading,spacing:6) {
                Text(verbatim:issue.message).font(.footnote).foregroundStyle(.red)
                Button(first ? "仅重试主字幕" : "仅重试副字幕",systemImage:"arrow.clockwise") {
                    if current(token) { session.retry(issue) }
                }
                .buttonStyle(.borderless).disabled(session.busy)
                .accessibilityIdentifier(first ? "caption-retry-primary" : "caption-retry-secondary")
            }
        }
        if session.failures.count > 1 {
            Button("重试所有失败的字幕") {
                if current(token) { session.retry() }
            }.disabled(session.busy)
        }
    }

    private var transcriptTrack:CaptionTrack? {
        if let preview,session.acceptsDocument(preview.request) { return preview.request.track }
        return session.mode == .secondary ? session.secondary : session.primary ?? session.secondary
    }
    private func transcriptRows(_ track:CaptionTrack?) -> [Subtitle] {
        let active = session.rows(track)
        if !active.isEmpty { return active }
        guard let preview,preview.request.track == track,session.acceptsDocument(preview.request) else { return [] }
        return preview.cues
    }
    private var canJump:Bool {
        engine.surfaceSeekable && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.controlsLocked && engine.storyPrompt == nil && !engine.storySwitching && engine.error == nil
    }
    private func timestamp(_ seconds:Double) -> String {
        guard let ms = CaptionClockPolicy.boundary(seconds),ms >= 0 else { return "超出范围" }
        return Format.clock(ms/1000) + (ms%1000 == 0 ? "" : String(format:".%03d",ms%1000))
    }
    @ViewBuilder private func transcript(_ token:UUID,proxy:ScrollViewProxy) -> some View {
        let track = transcriptTrack
        let menu = session.trackMenu
        let cues = transcriptRows(track)
        let revision = session.timingRevision
        let voice = session.voiceRevision
        let shift = session.offset
        let receiver = engine.dlna.sessionID
        let output = engine.outputRevision
        let duration = engine.surfaceDuration
        if !session.tracks.isEmpty {
            Section {
                Menu {
                    Button("跟随播放器") { preview = nil; sourceNotice = nil }
                    ForEach(session.tracks) { option in
                        let title = Reselection.title(option,in:session.tracks)
                        Button { prepare(option,sessionID:token,voice:voice,menu:menu,style:nil) } label: {
                            if option == track { Label(title,systemImage:"checkmark") }
                            else { Text(verbatim:title) }
                        }
                    }
                } label: {
                    LabeledContent("浏览字幕轨道",value:track.map { Reselection.title($0,in:session.tracks) } ?? "选择轨道")
                }
                .disabled(reading || (engine.offline && session.loadingDirectory))
                .accessibilityIdentifier("caption-transcript-track")
                if let preview,session.acceptsDocument(preview.request),let track {
                    Menu("将浏览轨用于播放",systemImage:"captions.bubble") {
                        Button("设为主字幕") { select(track,primary:true,menu:menu) }
                        Button("设为副字幕") { select(track,primary:false,menu:menu) }
                    }.accessibilityIdentifier("caption-transcript-choose")
                }
                if !cues.isEmpty {
                    CaptionCueLocator(active:highlighted,count:cues.count,proxy:proxy)
                } else if let track {
                    Button("读取本轨字幕") { prepare(track,sessionID:token,voice:voice,menu:menu,style:nil) }
                        .disabled(reading || session.readingTracks.contains(track) || (engine.offline && session.loadingDirectory))
                }
            } header: { Text("字幕列表") } footer: {
                Text("浏览其他轨道不会切换画面上的字幕。列表时间已计入本集偏移。")
            }
        }
        if !cues.isEmpty,let track {
            Section {
                ForEach(cues.indices,id:\.self) { index in
                    let cue = cues[index]
                    let target = CaptionDocument.seek(cues,index:index,offset:shift,duration:duration)
                    Button {
                        guard let target,current(token),canJump,session.timingRevision == revision,
                              session.voiceRevision == voice,session.tracks.contains(track),
                              session.offset == shift,track == transcriptTrack,engine.outputRevision == output,
                              receiver == engine.dlna.sessionID else { return }
                        let currentRows = transcriptRows(track)
                        guard currentRows.indices.contains(index),currentRows[index] == cue,
                              target == CaptionDocument.seek(currentRows,index:index,offset:shift,duration:engine.surfaceDuration)
                        else { return }
                        engine.surfaceSeek(target,session:receiver)
                        close()
                    } label: {
                        HStack(alignment:.firstTextBaseline) {
                            Text(target.map(timestamp) ?? (duration > 0 ? "不可定位" : "等待时长"))
                                .font(.caption.monospacedDigit())
                            Text(verbatim:cue.text)
                                .foregroundStyle(highlighted == index ? Color.accentColor : Color.primary)
                                .fontWeight(highlighted == index ? .semibold : .regular)
                        }
                    }
                    .disabled(!canJump || target == nil)
                    .accessibilityAddTraits(highlighted == index ? .isSelected : [])
                    .id("caption-cue-\(index)")
                }
            } header: {
                Text(receiver == nil ? "点击字幕跳转" : "点击字幕定位电视进度")
            } footer: {
                Text("列表时间包含本集字幕偏移。超出播放范围的字幕无法跳转。")
            }
        }
    }

    private func select(_ track:CaptionTrack,primary:Bool,menu:Reselection.Menu) {
        guard current(menu.session) else { return }
        guard session.accepts(menu,track:track) else {
            failure = "字幕列表或选择已变化，请重新选择。"
            return
        }
        if let preview,preview.request.track == track {
            session.adoptPreview(preview.request,cues:preview.cues)
        }
        session.swap(track,first:primary)
        sourceNotice = nil
    }
    private func selector(primary:Bool) -> some View {
        let chosen = primary ? session.primary:session.secondary
        let companion = primary ? session.secondary:session.primary
        let menu = session.trackMenu
        let unavailable = primary ? session.waitingForChoice?.mode.first : session.waitingForChoice?.mode.second
        let empty = unavailable == true ? "等待原轨 · 点击改选" : "未选择"
        return Menu {
            ForEach(Reselection.Source.allCases,id:\.rawValue) { source in
                let options = session.tracks.filter { Reselection.Source($0) == source }
                if !options.isEmpty {
                    Section(source.rawValue) {
                        ForEach(options) { track in
                            let title = Reselection.title(track,in:session.tracks)
                            Button { select(track,primary:primary,menu:menu) } label: {
                                if track == chosen { Label(title,systemImage:"checkmark") }
                                else if track == companion { Label(title + " · 互换",systemImage:"arrow.up.arrow.down") }
                                else { Text(verbatim:title) }
                            }
                        }
                    }
                }
            }
        } label: {
            LabeledContent(primary ? "主字幕" : "副字幕",
                           value:chosen.map { Reselection.title($0,in:session.tracks) } ?? empty)
        }.accessibilityIdentifier(primary ? "caption-select-primary" : "caption-select-secondary")
    }
    private func validExport(_ run:ExportRun) -> Bool {
        current(run.plan.session) && run.plan.belongs(to:session.identity,bv:item.bv,cid:item.cid) &&
            session.acceptsDocument(run.request)
    }
    private func finishExport(_ run:ExportRun,retry:Bool,notice:String) {
        // A cancelled picker may report back after a new choice of the same
        // track and format. Only its own request can close the active export.
        guard let active = exportRun,active.plan.id == run.plan.id else { return }
        if readingDocument == active.request {
            task?.cancel()
            readingDocument = nil
            reading = false
        }
        active.file?.buffer.withdraw()
        exporting = false
        exportRun = nil
        guard current(active.plan.session),active.plan.belongs(to:session.identity,bv:item.bv,cid:item.cid) else {
            retryExport = nil
            exportNotice = nil
            return
        }
        retryExport = retry ? active.plan : nil
        exportNotice = notice
    }
    private func withdrawExport(_ run:ExportRun) {
        finishExport(run,retry:true,notice:"字幕来源已变化，已停止本次导出。请从最新列表重选。")
    }
    private func formatLabel(_ style:CaptionDocument.Format) -> String {
        style == .vtt ? "WebVTT" : style.rawValue.uppercased()
    }
    @ViewBuilder private func exportOptions(_ token:UUID,retry:CaptionDocument.Export? = nil) -> some View {
        let voice = session.voiceRevision
        let menu = session.trackMenu
        ForEach(Reselection.Source.allCases,id:\.rawValue) { source in
            let options = session.tracks.filter { Reselection.Source($0) == source }
            if !options.isEmpty {
                Section(source.rawValue) {
                    ForEach(options) { track in
                        let prefix = track == session.primary ? "主字幕 · " : track == session.secondary ? "副字幕 · " : ""
                        let name = prefix + Reselection.title(track,in:session.tracks)
                        if let retry {
                            Button {
                                guard retryExport?.id == retry.id,retry.belongs(to:token,bv:item.bv,cid:item.cid) else { return }
                                prepare(track,sessionID:token,voice:voice,menu:menu,style:retry.format)
                            } label: { Text(verbatim:name) }
                        } else {
                            Menu(name) {
                                ForEach(CaptionDocument.Format.allCases,id:\.rawValue) { style in
                                    Button(formatLabel(style)) {
                                        prepare(track,sessionID:token,voice:voice,menu:menu,style:style)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    @ViewBuilder private func exporter(_ token:UUID) -> some View {
        let unavailable = reading || exporting || importing || (engine.offline && session.loadingDirectory)
        if !session.tracks.isEmpty {
            Menu("导出字幕",systemImage:"square.and.arrow.up") { exportOptions(token) }
                .disabled(unavailable)
                .accessibilityIdentifier("caption-export-tracks")
        }
        if let exportNotice { Text(verbatim:exportNotice).font(.footnote).foregroundStyle(.secondary) }
        if let retry = retryExport,retry.belongs(to:token,bv:item.bv,cid:item.cid) {
            if !session.tracks.isEmpty {
                Menu("重选字幕轨道 · \(formatLabel(retry.format))",systemImage:"arrow.clockwise") {
                    exportOptions(token,retry:retry)
                }.disabled(unavailable).accessibilityIdentifier("caption-export-reselect")
            } else {
                Text("暂时没有字幕轨道，可刷新列表或导入文件后再选。").font(.footnote)
            }
            Button("结束本次导出") {
                guard retryExport?.id == retry.id else { return }
                retryExport = nil
                exportNotice = nil
            }.disabled(unavailable).accessibilityIdentifier("caption-export-end")
        }
    }
    private func prepare(_ track:CaptionTrack,sessionID:UUID,voice:UUID,menu:Reselection.Menu,style:CaptionDocument.Format?) {
        guard current(sessionID) else { return }
        guard session.accepts(menu,track:track) else {
            failure = "字幕轨道已失效，请重新选择。"
            return
        }
        guard let trackRevision = session.documentRevisions.token(track) else { return }
        let request = CaptionSession.DocumentRequest(session:sessionID,voice:voice,
            trackRevision:trackRevision,revision:session.offlineCaptionRevision,track:track)
        guard current(sessionID),!reading,!exporting,!importing,exportRun == nil,!engine.offline || !session.loadingDirectory,
              session.acceptsDocument(request) else { return }
        let run:ExportRun?
        if let style {
            guard let plan = CaptionDocument.Export(session:sessionID,bv:item.bv,cid:item.cid,format:style) else {
                failure = "无法确认当前视频和分 P，请重新打开视频后再导出。"
                return
            }
            run = ExportRun(plan:plan,request:request)
            retryExport = nil
            exportNotice = nil
        } else { run = nil }
        task?.cancel()
        exportRun = run
        readingDocument = request
        sourceNotice = nil
        reading = true
        progress = (style == nil ? "读取字幕 · " : "准备导出 · ") + track.label
        task = Task {
            defer {
                if !Task.isCancelled,readingDocument == request { reading = false; readingDocument = nil }
            }
            do {
                let cached = transcriptRows(track)
                let cues:[Subtitle]
                if cached.isEmpty { cues = try await session.document(request) }
                else { cues = cached }
                try Task.checkCancellation()
                guard current(sessionID),session.acceptsDocument(request) else { throw CancellationError() }
                guard let run else {
                    preview = Preview(request:request,cues:cues)
                    return
                }
                let revision = session.timingRevision
                let worker = Task.detached(priority:.userInitiated) {
                    try Task.checkCancellation()
                    return try CaptionDocument.encode(cues,format:run.plan.format)
                }
                let output = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard exportRun?.plan.id == run.plan.id,validExport(run) else { throw CancellationError() }
                // Another reader can finish while the file is being encoded.
                // Only reject a replacement of this particular track.
                if session.timingRevision != revision {
                    let latest = session.rows(track)
                    if !latest.isEmpty,latest != cues { throw Failure("字幕内容已更新，请重新导出") }
                }
                var ready = run
                ready.file = CaptionFile(output)
                ready.cues = cues
                exportRun = ready
                exporting = true
            } catch {
                guard !Task.isCancelled,current(sessionID) else { return }
                if let run {
                    guard exportRun?.plan.id == run.plan.id else { return }
                    if !validExport(run) { withdrawExport(run); return }
                    finishExport(run,retry:true,notice:"导出未完成，可保留格式并重选轨道。")
                }
                if session.acceptsDocument(request),!(error is CancellationError) { failure = error.localizedDescription }
            }
        }
    }
    private func open(_ url:URL,into destination:Reselection.Destination,menu:Reselection.Menu) {
        let identity = session.identity
        task?.cancel()
        readingDocument = nil
        reading = true
        progress = "正在读取字幕文件"
        task = Task {
            defer { if !Task.isCancelled { reading = false } }
            do {
                let cues = try await Self.read(url)
                try Task.checkCancellation()
                guard current(identity),session.accepts(session.trackMenu) else { return }
                let target:Reselection.Destination = session.accepts(menu) ? destination : .list
                if target != .list {
                    preview = nil
                    highlighted = nil
                }
                session.install(cues,name:url.lastPathComponent,into:target)
                sourceNotice = target != destination ? "选轨已变化，导入文件仅加入列表。请手动选用。" : nil
            } catch { if !Task.isCancelled,current(identity) { failure = error.localizedDescription } }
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
    private func verifyRecovery(_ entry:SavedVideo,tracks:[CaptionTrack]) async throws -> String {
        func wait(_ session:CaptionSession) async throws {
            for _ in 0..<80 {
                if !session.busy { return }
                try await Task.sleep(for:.milliseconds(50))
            }
            throw Failure("字幕缺轨重试超时")
        }
        let (zh,en) = CaptionTrack.defaults(tracks)
        guard let zh,let en,zh.chinese,en.language == "en-US" else { throw Failure("字幕清单不符") }
        var counts:[Int] = []
        for missing in [[en.id],[zh.id],[zh.id,en.id]] {
            var unavailable = Set(missing)
            var reads:[String] = []
            let test = CaptionSession(readOffline:{ copy,track in
                reads.append(track.id)
                if unavailable.contains(track.id) { throw Failure("注入字幕读取失败") }
                return try await CacheTransfer.captions(copy,track:track)
            })
            test.prepare(tracks,preferred:"",saved:entry,muted:false)
            test.display(.bilingual)
            try await wait(test)
            let expected:CaptionMode = missing.count == 2 ? .off : missing[0] == en.id ? .primary : .secondary
            guard test.message != nil,test.mode == expected,reads == [zh.id,en.id],
                  test.primary == zh,test.secondary == en else { throw Failure("缺轨时选择或可用字幕丢失") }
            unavailable.removeAll()
            reads.removeAll()
            test.retry()
            try await wait(test)
            guard test.message == nil,test.mode == .bilingual,reads == missing,
                  test.rows(zh).first?.words?.first?.text == "双语字幕",
                  test.rows(en).first?.text == "Bilingual subtitles" else { throw Failure("未只重读缺失的字幕") }
            counts.append(reads.count)
        }

        // The two synthetic part keys live only in this simulator process.
        var a = entry.item,b = entry.item
        a.cid = 2
        b.cid = 3
        let scope = library.historyScope
        let test = CaptionSession()
        test.begin(a,library:library,scope:scope)
        let cues = try await CacheTransfer.captions(entry,track:zh)
        test.install(cues,name:"离线导入样本")
        guard let imported = test.primary else { throw Failure("字幕导入失败") }
        test.offset = 0.625
        test.reset(storingIn:library)
        test.begin(b,library:library,scope:scope)
        guard test.primary == nil,test.tracks.isEmpty,test.offset == 0 else { throw Failure("字幕串到另一分 P") }
        test.reset(storingIn:library)
        test.begin(a,library:library,scope:scope)
        test.prepare([],preferred:"",saved:nil,muted:false)
        guard test.primary == imported,test.mode == .primary,test.rows(imported).count == cues.count,
              test.offset == 0.625 else { throw Failure("返回原分 P 未恢复导入文档和时间偏移") }
        let offset = Int(test.offset*1000)
        test.reset(storingIn:nil)

        // A refreshed manifest supplies a new native URL. Only the injected
        // reader uses the local fixture in place of a server response.
        let before = CaptionTrack(id:"prior",language:"zh-CN",label:"旧主字幕",ai:false,
                                 url:URL(string:"https://fixture.invalid/subtitle/old"))
        let after = CaptionTrack(id:"fresh",language:"en-US",label:"新主字幕",ai:false,
                                url:URL(string:"https://fixture.invalid/subtitle/current"))
        var reads:[String] = []
        let mixed = CaptionSession(readOnline:{ track in
            reads.append(track.id)
            return try await CacheTransfer.captions(entry,track:track.id == before.id ? zh : en)
        })
        mixed.begin(a,library:library,scope:scope)
        mixed.prepare([before],preferred:"",saved:nil,muted:false)
        mixed.install(cues,name:"导入副字幕")
        guard let second = mixed.primary else { throw Failure("缺少导入副字幕") }
        mixed.swap(before,first:true)
        mixed.display(.bilingual)
        try await wait(mixed)
        guard mixed.secondary == second,mixed.mode == .bilingual else { throw Failure("副字幕位置不符") }
        mixed.reset(storingIn:library)
        mixed.begin(b,library:library,scope:scope)
        guard mixed.tracks.isEmpty else { throw Failure("混合字幕串到另一分 P") }
        mixed.reset(storingIn:library)
        mixed.begin(a,library:library,scope:scope)
        guard mixed.primary == second,mixed.mode == .primary else { throw Failure("清单刷新前未显示导入字幕") }
        // Switch away before the manifest returns. The temporary preview
        // must not overwrite the bilingual choice with a single primary.
        mixed.offset = -0.375
        mixed.reset(storingIn:library)
        mixed.begin(b,library:library,scope:scope)
        guard mixed.tracks.isEmpty,mixed.offset == 0 else { throw Failure("快速切换后分 P 状态串用") }
        mixed.reset(storingIn:library)
        mixed.begin(a,library:library,scope:scope)
        guard mixed.primary == second,mixed.offset == -0.375 else { throw Failure("清单返回前丢失字幕调整") }
        mixed.prepare([after],preferred:"en-US",saved:nil,muted:false)
        try await wait(mixed)
        guard reads == [before.id,after.id],mixed.mode == .bilingual,mixed.primary == after,
              mixed.secondary == second,!mixed.tracks.contains(before),
              mixed.rows(after).first?.text == "Bilingual subtitles",mixed.rows(second).count == cues.count
        else { throw Failure("更新清单后未恢复双语字幕的主副顺序") }
        mixed.reset(storingIn:nil)

        // A manual native pair should use the new manifest even after an
        // empty response. No network calls are made by this fixture.
        var nativeReads = [CaptionTrack]()
        let native = CaptionSession(readOnline:{ track in
            nativeReads.append(track)
            return try await CacheTransfer.captions(entry,track:track.id == before.id ? zh : en)
        })
        native.begin(a,library:library,scope:scope)
        native.prepare([before,after],preferred:"zh-CN",saved:nil,muted:false)
        native.swap(after,first:true)
        native.display(.bilingual)
        try await wait(native)
        guard native.primary == after,native.secondary == before,native.mode == .bilingual else {
            throw Failure("手选平台双语字幕失败")
        }
        native.reset(storingIn:library)
        native.begin(b,library:library,scope:scope)
        guard native.primary == nil,native.tracks.isEmpty else { throw Failure("平台选轨串到另一分 P") }
        native.reset(storingIn:library)
        native.begin(a,library:library,scope:scope)
        native.prepare([],preferred:"",saved:nil,muted:false)
        native.reset(storingIn:library)
        nativeReads.removeAll()
        native.begin(a,library:library,scope:scope)
        var freshZH = before,freshEN = after
        freshZH.url = URL(string:"https://fixture.invalid/subtitle/old?revision=2")
        freshEN.url = URL(string:"https://fixture.invalid/subtitle/current?revision=2")
        guard native.primary == nil,native.rows(before).isEmpty,native.rows(after).isEmpty else {
            throw Failure("平台字幕清单更新前不应复用已过期的数据")
        }
        native.prepare([freshZH,freshEN],preferred:"zh-CN",saved:nil,muted:false)
        try await wait(native)
        // The two remote reads can start in either order. Both must be
        // fetched exactly once and published in the original selected slots.
        guard nativeReads.count == 2,nativeReads.contains(freshEN),nativeReads.contains(freshZH),
              native.primary == freshEN,native.secondary == freshZH,
              native.mode == .bilingual,native.rows(freshEN).first?.text == "Bilingual subtitles",
              native.rows(freshZH).first?.words?.first?.text == "双语字幕" else {
            throw Failure("平台选轨没有按手选顺序读取新的双语清单")
        }
        let selected = [native.primary,native.secondary].compactMap { $0 }.count
        let refreshed = nativeReads.count
        native.display(.off)
        native.reset(storingIn:library)
        nativeReads.removeAll()
        native.begin(a,library:library,scope:scope)
        native.prepare([],preferred:"",saved:nil,muted:false)
        guard native.initialized,native.lacksDirectory,native.mode == .off else {
            throw Failure("空清单没有保留同一分 P 的重试入口")
        }
        native.prepare([freshZH,freshEN],preferred:"zh-CN",saved:nil,muted:false)
        try await wait(native)
        guard !native.lacksDirectory,native.mode == .off,native.primary == freshEN,nativeReads.isEmpty else {
            throw Failure("手动关闭平台字幕后重新打开时不应加载字幕")
        }
        let previousVoice = native.voiceRevision
        native.voiceChanged()
        guard native.voiceRevision != previousVoice,native.mode == .off,native.primary == freshEN,
              native.secondary == freshZH,nativeReads.isEmpty else { throw Failure("配音切换覆盖了手选字幕") }
        native.reset(storingIn:nil)
        return "Caption retry=" + counts.map { String($0) }.joined(separator:"/") +
            " cid=\(a.cid)>\(b.cid)>\(a.cid) offset=\(offset) isolated=1 mixed=2." +
            " Native selection=\(selected) refreshed=\(refreshed) off=\(nativeReads.count)."
    }

    private func run() async {
        do {
            try await Task.sleep(for:.seconds(1))
            guard let entry = library.stored.first(where:{ $0.id == SampleTransfer.sample.key }),
                  let saved = entry.resources?.availableCaptions, saved.count == 2,
                  saved.allSatisfy({ $0.url == nil && $0.file != nil }) else { throw Failure("字幕缓存清单异常") }
            let captionTrace = try await verifyRecovery(entry,tracks:saved)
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
            let identity = session.identity
            for (target,visible) in [(29.25,false),(4.0,true),(0.25,false),(4.0,true)] {
                engine.seek(target)
                for _ in 0..<60 {
                    if engine.settledPreviewSeek(at:target) { break }
                    try await Task.sleep(for:.milliseconds(80))
                }
                guard engine.settledPreviewSeek(at:target),session.identity == identity,session.mode == .bilingual,
                      session.primary == zh,session.secondary == en else { throw Failure("字幕跳转时会话或双轨进度不符") }
                for track in [zh,en] {
                    let cue = CaptionDocument.row(session.rows(track),at:engine.clock,delay:session.offset)
                    guard (cue != nil) == visible else { throw Failure("字幕静默段与回退不符") }
                }
            }
            prepared = true
            for _ in 0..<200 {
                try await Task.sleep(for:.milliseconds(150))
                if engine.inFullScreen,engine.player.rate == 0 { engine.play() }
                if engine.inFullScreen,engine.hasAdvancingTracks,engine.clock >= 5,session.mode == .bilingual,
                   CaptionDocument.row(session.rows(zh),at:engine.clock,delay:session.offset) != nil,
                   CaptionDocument.row(session.rows(en),at:engine.clock,delay:session.offset) != nil {
                    try await Task.sleep(for:.seconds(1))
                    guard engine.inFullScreen,engine.hasAdvancingTracks else { continue }
                    PlaybackCheck.report("Subtitles passed: reopened 3 chapters, cached zh/en, word spans, cancellation, swap, offset, silent gaps and backward seeks, full screen. pid=\(ProcessInfo.processInfo.processIdentifier) " + captionTrace + " " + engine.playbackDiagnostics,name:"subtitles")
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
