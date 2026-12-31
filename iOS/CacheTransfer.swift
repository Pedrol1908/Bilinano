// GPL-3.0 · ResumableAssetDownloader and DownloadTrackIntegrity
import Foundation
import AVFoundation

enum CacheTransfer {
    static func folder(_ job: CacheJob) -> URL {
        LibraryFiles.folder.appendingPathComponent(job.folderName,isDirectory:true)
    }
    static func size(_ file: URL) -> Int64 {
        // URL resource values may still report the pre-append size after a resumed transfer.
        let attributes = try? FileManager.default.attributesOfItem(atPath:file.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
    static func run(_ job: CacheJob, wifi:Bool, scope:HistoryScope, update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> SavedVideo {
        guard CacheJob.valid(job.item) else { throw Failure("视频编号无效") }
        let streams:Streams
        let preference = job.resources?.preference ?? TrackPreference()
        #if DEBUG && targetEnvironment(simulator)
        if SampleTransfer.enabled { streams = try SampleTransfer.sources() }
        else { streams = try await Service.shared.streams(for:job.item,quality:job.quality,preference:preference) }
        #else
        streams = try await Service.shared.streams(for:job.item,quality:job.quality,preference:preference)
        #endif
        try Task.checkCancellation()
        let video = streams.select(job.quality)
        var dir = folder(job)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        var props = URLResourceValues(); props.isExcludedFromBackup = true
        try dir.setResourceValues(props)
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false
        config.urlCache = nil; config.allowsCellularAccess = !wifi
        config.timeoutIntervalForRequest = 35; config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var count = try await transfer(video.urls,dir.appendingPathComponent("video.mp4"),session:session,kind:.video,update:update)
        let videoBytes = count
        var audio = streams.selection(preference.audio).sound
        if let track = audio {
            let target = dir.appendingPathComponent("audio.m4a")
            do {
                count += try await transfer(track.track.urls,target,session:session,kind:.audio,update:update)
            } catch {
                try Task.checkCancellation()
                guard let regular = streams.ordinary,regular.id != track.id,(error as NSError).domain != NSCocoaErrorDomain else { throw error }
                audio = regular
                count += try await transfer(regular.track.urls,target,session:session,kind:.audio,update:update)
            }
        } else if !streams.sounds.isEmpty {
            throw Failure("没有可缓存的普通音轨，请重新选择可用音质")
        }
        try Task.checkCancellation()
        var resources = try await extras(job,dir:dir,duration:streams.duration,wifi:wifi,scope:scope,update:update)
        resources.audioLabel = audio?.label
        resources.codecLabel = VideoCodec.family(video.codec)?.title
        resources.videoQuality = video.id
        resources.videoTrackBytes = videoBytes
        resources.audioTrackBytes = audio == nil ? nil : count - videoBytes
        guard size(dir.appendingPathComponent("video.mp4")) == videoBytes,
              audio == nil || size(dir.appendingPathComponent("audio.m4a")) == count - videoBytes else {
            throw Failure("缓存轨道长度已变化，稍后将重新核对",DownloadRetry.transient)
        }
        let saved = streams.cacheMetadata(job.item)
        return SavedVideo(item:saved,separateAudio:audio != nil,bytes:count + resources.size,resources:resources)
    }

    // DownloadDanmakuAssetService always asks for cloud ranks, including
    // when the playback filter is off. Keep ordinary and weighted PB files
    // distinct across interrupted jobs and legacy downloads.
    private static func downloadSegment(_ cid:Int,_ n:Int,dir:URL,wifi:Bool,scope:HistoryScope) async throws
        -> (size:Int,weighted:Bool) {
        func location(_ trusted:Bool) -> URL {
            dir.appendingPathComponent(CacheInventory.file(n,weighted:trusted))
        }
        func existing(_ trusted:Bool) -> Int? {
            let url = location(trusted)
            guard (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
                  size(url) <= ChunkRange.size,let previous = try? Data(contentsOf:url),
                  (try? Danmaku.parseOnline(previous,weighted:trusted)) != nil else { return nil }
            return previous.count
        }
        // A zero-byte protobuf is an authoritative empty segment.
        if let count = existing(true) { return (count,true) }
        try Task.checkCancellation()
        do {
            let payload = try await Service.shared.segmentPayload(cid:cid,number:n,wifi:wifi,
                                                                  scope:scope,requireWeights:true)
            let data = payload.bytes
            let trusted = payload.weighted && payload.cacheable
            guard data.count <= ChunkRange.size else { throw Failure("弹幕分段过大") }
            _ = try Danmaku.parseOnline(data,weighted:trusted)
            try Task.checkCancellation()
            // HTTP may be saved as a normal offline attachment only. It
            // can never validate or overwrite an existing weighted file.
            try data.write(to:location(trusted),options:.atomic)
            return (data.count,trusted)
        } catch {
            try Task.checkCancellation()
            guard !Danmaku.stopRequests(error),let count = existing(false) else { throw error }
            return (count,false)
        }
    }

    private static func extras(_ job:CacheJob,dir:URL,duration:Int,wifi:Bool,scope:HistoryScope,
                               update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> CacheInventory {
        let options = job.resources ?? CacheOptions()
        var output = CacheInventory(requested:options)
        // DownloadManager shares playerInfo between the chapter and subtitle reads.
        await update("章节",0,0)
        let length = duration > 0 ? duration : job.item.duration
        let details = try? await Service.shared.cacheDetails(for:job.item,duration:length,wifi:wifi)
        try Task.checkCancellation()
        output.chapters = details?.chapters.map(\.offline)
        if options.captions,let tracks = details?.tracks {
            await update("字幕",0,0)
            do {
                output.expectedCaptions = tracks.count
                var saved:[CaptionTrack] = []
                for (i,track) in tracks.enumerated() {
                    try Task.checkCancellation()
                    await update("字幕 \(i+1)/\(tracks.count) · \(track.label)",0,0)
                    do {
                        let lines = try await Service.shared.captionLines(track,wifi:wifi)
                        let data = try JSONEncoder().encode(lines)
                        guard !lines.isEmpty, data.count <= CaptionDocument.limit else { continue }
                        try Task.checkCancellation()
                        let file = dir.appendingPathComponent(CacheInventory.subtitleFile(saved.count))
                        try data.write(to:file,options:.atomic)
                        saved.append(track.offline(saved.count))
                        output.captionBytes = (output.captionBytes ?? 0) + Int64(data.count)
                        output.size += Int64(data.count)
                    } catch { try Task.checkCancellation() }
                }
                output.captions = !saved.isEmpty
                output.captionTracks = saved
            } catch { try Task.checkCancellation() }
        }
        if options.danmaku {
            guard job.owner == scope.primary else { throw Failure("账号变化，任务已暂停") }
            var metadata:Danmaku.Metadata?
            var blocked = false
            if job.item.aid > 0 {
                await update("弹幕目录",0,0)
                do {
                    metadata = try await Service.shared.danmakuMetadata(cid:job.item.cid,aid:job.item.aid,scope:scope,wifi:wifi)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    blocked = Danmaku.stopRequests(error)
                }
            }
            let urls = metadata?.special ?? []
            output.expectedSpecial = urls.count
            output.expected = SpecialDanmakuPolicy.standardCount(metadata?.count,duration:length)
            var failures = 0
            for n in 1...output.expected {
                if blocked { break }
                try Task.checkCancellation()
                if failures >= 3 || output.size >= 256 * 1024 * 1024 { break }
                await update("弹幕 \(n)/\(output.expected)",0,0)
                do {
                    let stored = try await downloadSegment(job.item.cid,n,dir:dir,wifi:wifi,scope:scope)
                    output.size += Int64(stored.size)
                    output.segments.insert(n)
                    if stored.weighted {
                        var trustedSegments = output.cloudSegments ?? []
                        trustedSegments.insert(n)
                        output.cloudSegments = trustedSegments
                    }
                    failures = 0
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    if Danmaku.stopRequests(error) { blocked = true; break }
                    failures += 1
                }
            }
            var special:[SpecialDanmakuPolicy.Asset] = []
            for (index,url) in urls.enumerated() {
                try Task.checkCancellation()
                let room = Int64(256*1024*1024)-output.size
                guard !blocked,room > 0 else { break }
                await update("高级弹幕 \(index+1)/\(urls.count)",0,0)
                do {
                    let asset = try await Service.shared.offlineSpecial(url,job:job,slot:index+1,
                        room:room,wifi:wifi,scope:scope)
                    special.append(asset)
                    output.size += Int64(asset.bytes)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError { throw error }
                    if Danmaku.stopRequests(error) { break }
                    // A missing optional attachment must not discard other files.
                }
            }
            if !special.isEmpty { output.specialDanmaku = special }
        }
        try Task.checkCancellation()
        let config = SponsorBlock.config()
        if OfflineSponsorPolicy.eligible(job.item,config:config) {
            await update("空降助手",0,0)
            let url = dir.appendingPathComponent(OfflineSponsorPolicy.file)
            if snapshot(dir,for:job.item,config:config) != nil {
                output.hasSponsorSnapshot = true
                output.sponsorBytes = size(url)
                output.size += size(url)
            } else if !UserDefaults.standard.bool(forKey:"privateMode"),
                      let bytes = try? await SponsorSegmentLoader.shared.download(job.item,config:config,wifi:wifi) {
                try Task.checkCancellation()
                if !UserDefaults.standard.bool(forKey:"privateMode"),
                   config.activeServer == SponsorBlock.config().activeServer {
                    do {
                        try bytes.write(to:url,options:.atomic)
                        output.hasSponsorSnapshot = true
                        output.sponsorBytes = Int64(bytes.count)
                        output.size += Int64(bytes.count)
                    } catch {
                        // The video is valid without this optional attachment.
                        try Task.checkCancellation()
                    }
                }
            }
        }
        try Task.checkCancellation()
        return output
    }

    private static func snapshot(_ folder:URL,for item:Media,config:SponsorBlockConfig,
                                 name:String = OfflineSponsorPolicy.file) -> [SponsorSegment]? {
        let file = folder.appendingPathComponent(name)
        guard (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
              size(file) > 0,size(file) <= Int64(OfflineSponsorPolicy.limit),
              let bytes = try? Data(contentsOf:file) else { return nil }
        return OfflineSponsorPolicy.decode(bytes,for:item,config:config)
    }

    // An explicit supplement is the only network path for an existing
    // download. Offline playback itself always uses the local reader below.
    static func supplement(_ entry:SavedVideo,config:SponsorBlockConfig,wifi:Bool,
                           loader:SponsorSegmentLoader = .shared) async throws -> Data? {
        guard CacheJob.valid(entry.item),OfflineSponsorPolicy.eligible(entry.item,config:config) else {
            throw Failure("当前缓存不支持补齐空降片段")
        }
        let name = OfflineSponsorPolicy.attachment(entry)
        if entry.resources?.hasSponsorSnapshot == true,
           snapshot(entry.folder,for:entry.item,config:config,name:name) != nil { return nil }
        try Task.checkCancellation()
        guard let data = try await loader.download(entry.item,config:config,wifi:wifi) else {
            throw Failure("服务器未提供可保存的片段，已保留原缓存")
        }
        return data
    }

    // Publish the new index only after the new immutable file exists. On
    // index failure the previous file is still valid and no video is touched.
    @MainActor static func installSponsor(_ data:Data,for entry:SavedVideo,current:SavedVideo,
                                          config:SponsorBlockConfig,commit:(SavedVideo) throws -> Void) throws -> SavedVideo {
        try Task.checkCancellation()
        guard CacheJob.valid(current.item),OfflineSponsorPolicy.decode(data,for:current.item,config:config) != nil,
              let next = OfflineSponsorPolicy.replacing(entry,current:current,length:data.count,revision:UUID()),
              FileManager.default.fileExists(atPath:current.video.path) else {
            throw Failure("缓存已经改变，未写入空降片段")
        }
        let destination = next.folder.appendingPathComponent(OfflineSponsorPolicy.attachment(next))
        try data.write(to:destination,options:[.withoutOverwriting,.completeFileProtectionUntilFirstUserAuthentication])
        do {
            try Task.checkCancellation()
            try commit(next)
        } catch {
            try? FileManager.default.removeItem(at:destination)
            throw error
        }
        if current.resources?.hasSponsorSnapshot == true {
            let previous = current.folder.appendingPathComponent(OfflineSponsorPolicy.attachment(current))
            if previous != destination { try? FileManager.default.removeItem(at:previous) }
        }
        return next
    }

    static func offlineSponsor(_ copy:SavedVideo,config:SponsorBlockConfig,
                               library:LocalSponsorLibrary,duration:Double) async -> [SponsorSegment] {
        guard !Task.isCancelled else { return [] }
        var remote:[SponsorSegment] = []
        if copy.resources?.hasSponsorSnapshot == true,OfflineSponsorPolicy.eligible(copy.item,config:config) {
            remote = snapshot(copy.folder,for:copy.item,config:config,name:OfflineSponsorPolicy.attachment(copy)) ?? []
        }
        // OfflineSponsorPlayback requires an exact CID, even for P1.
        let backup = (try? await SponsorCommunityBackup.shared.playback(copy.item,
            remote:remote,library:library,config:config,firstPart:false)) ?? []
        guard !Task.isCancelled else { return [] }
        return OfflineSponsorPolicy.playback(copy.item,remote:remote,library:library,
                      chapters:copy.resources?.chapters ?? [],duration:duration,config:config,backup:backup)
    }
    private static func captionRoot(_ copy:SavedVideo) -> URL {
        guard let revision = copy.resources?.captionRevision else { return copy.folder }
        return copy.folder.appendingPathComponent(OfflineCaptionPolicy.directory(revision),isDirectory:true)
    }
    // Match both the metadata and the actual files. In particular, a legacy
    // cache may have no creation date and be re-downloaded under the same key.
    struct CaptionOwner:Sendable,Equatable {
        let folder,video:UInt64
        let audio:UInt64?
        init?(_ entry:SavedVideo) {
            func inode(_ file:URL,_ type:FileAttributeType) -> UInt64? {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath:file.path),
                      attrs[.type] as? FileAttributeType == type else { return nil }
                return (attrs[.systemFileNumber] as? NSNumber)?.uint64Value
            }
            guard OfflineCaptionPolicy.eligible(entry.item),entry.playableFiles,
                  let folder = inode(entry.folder,.typeDirectory),
                  let video = inode(entry.video,.typeRegular) else { return nil }
            self.folder = folder
            self.video = video
            audio = entry.audio.flatMap { inode($0,.typeRegular) }
            if entry.separateAudio && audio == nil { return nil }
        }
    }

    struct CaptionBatch:Sendable {
        let folder:URL
        let revision:UUID
        let tracks:[CaptionTrack]
        let lengths:[Int64]
        let bytes:Int64
        func discard() {
            guard folder.lastPathComponent == OfflineCaptionPolicy.directory(revision) else { return }
            try? FileManager.default.removeItem(at:folder)
        }
    }

    // DownloadSubtitleAssetService.download(forceDownload = true). A failed
    // track aborts this version. Never mix earlier files with a new manifest.
    static func stageCaptions(_ tracks:[CaptionTrack],for entry:SavedVideo,owner:CaptionOwner,wifi:Bool,
                              check:@MainActor @Sendable (Int) throws -> Void) async throws -> CaptionBatch {
        try Task.checkCancellation()
        guard !tracks.isEmpty,CaptionOwner(entry) == owner else { throw Failure("缓存文件已变化") }
        let revision = UUID()
        let folder = entry.folder.appendingPathComponent(OfflineCaptionPolicy.directory(revision),isDirectory:true)
        let manager = FileManager.default
        // Do not recreate the cache if it was removed during the request.
        try manager.createDirectory(at:folder,withIntermediateDirectories:false)
        var staged = false
        defer { if !staged { try? manager.removeItem(at:folder) } }
        var saved = [CaptionTrack]()
        var lengths = [Int64]()
        var bytes:Int64 = 0
        for (index,track) in tracks.enumerated() {
            try Task.checkCancellation()
            try await check(index)
            guard let url = track.url,CaptionTrack.trusted(url),track.file == nil,
                  CaptionOwner(entry) == owner else { throw Failure("字幕轨道已失效") }
            let rows = try await Service.shared.captionLines(track,wifi:wifi)
            try Task.checkCancellation()
            try await check(index)
            let cues = CacheInventory.filter(rows)
            guard !cues.isEmpty else { throw Failure("未取得有效字幕正文") }
            let data = try JSONEncoder().encode(cues)
            guard data.count <= CaptionDocument.limit,bytes <= Int64.max-Int64(data.count),
                  CaptionOwner(entry) == owner else { throw Failure("字幕无法写入当前缓存") }
            let file = folder.appendingPathComponent(CacheInventory.subtitleFile(index))
            try Task.checkCancellation()
            try data.write(to:file,options:[.withoutOverwriting,.completeFileProtectionUntilFirstUserAuthentication])
            guard size(file) == Int64(data.count) else { throw Failure("字幕文件写入不完整") }
            saved.append(track.offline(index))
            lengths.append(Int64(data.count))
            bytes += Int64(data.count)
        }
        try Task.checkCancellation()
        staged = true
        return CaptionBatch(folder:folder,revision:revision,tracks:saved,lengths:lengths,bytes:bytes)
    }

    @MainActor static func installCaptions(_ batch:CaptionBatch,for original:SavedVideo,current:SavedVideo,
        owner:CaptionOwner,expected:Int,commit:(SavedVideo) throws -> Void) throws -> SavedVideo {
        try Task.checkCancellation()
        guard OfflineCaptionPolicy.matches(original,current),CaptionOwner(current) == owner,
              batch.folder == current.folder.appendingPathComponent(OfflineCaptionPolicy.directory(batch.revision),isDirectory:true)
        else { throw Failure("缓存已删除或替换，未更新字幕") }
        let manager = FileManager.default
        let old = captionRoot(current)
        let oldDirectory = try? manager.attributesOfItem(atPath:old.path)
        let safe = oldDirectory?[.type] as? FileAttributeType == .typeDirectory
        var previous:Int64 = 0
        var obsolete:[URL] = []
        if safe {
            for index in (current.resources?.availableCaptions ?? []).indices {
                let file = old.appendingPathComponent(CacheInventory.subtitleFile(index))
                guard let attrs = try? manager.attributesOfItem(atPath:file.path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      let size = (attrs[.size] as? NSNumber)?.int64Value,size >= 0,size <= Int64.max-previous else { continue }
                previous += size
                obsolete.append(file)
            }
        }
        guard let next = OfflineCaptionPolicy.replacing(original,current:current,tracks:batch.tracks,
                    expected:expected,length:batch.bytes,previous:previous,revision:batch.revision),
              batch.tracks.count == batch.lengths.count,
              batch.tracks.indices.allSatisfy({ index in
                  batch.lengths[index] > 0 &&
                  size(batch.folder.appendingPathComponent(CacheInventory.subtitleFile(index))) == batch.lengths[index]
              }) else { throw Failure("字幕文件不完整，已保留原缓存") }
        try Task.checkCancellation()
        // Atomic index publication is the commit point. The caller discards
        // only this new directory on any error before publication.
        try commit(next)
        for file in obsolete { try? manager.removeItem(at:file) }
        if safe,current.resources?.captionRevision != nil,
           (try? manager.contentsOfDirectory(atPath:old.path).isEmpty) == true {
            try? manager.removeItem(at:old)
        }
        return next
    }
    static func captions(_ copy:SavedVideo,track:CaptionTrack? = nil) async throws -> [Subtitle] {
        let tracks = copy.resources?.availableCaptions ?? []
        guard let value = track ?? CaptionTrack.defaults(tracks).0, let index = value.file,
              tracks.indices.contains(index), tracks[index] == value else { throw Failure("本集没有对应的离线字幕") }
        let url = captionRoot(copy).appendingPathComponent(CacheInventory.subtitleFile(index))
        guard size(url) > 0, size(url) <= CaptionDocument.limit else { throw Failure("离线字幕异常") }
        let cues = CacheInventory.filter(try JSONDecoder().decode([Subtitle].self,from:Data(contentsOf:url)))
        guard !cues.isEmpty else { throw Failure("离线字幕内容为空") }
        return cues
    }
    static func bullets(_ copy:SavedVideo,segment:Int) async throws -> [Bullet] {
        try await bulletBatch(copy,segment:segment).rows
    }
    static func bulletBatch(_ copy:SavedVideo,segment:Int) async throws -> Danmaku.BatchResult {
        guard copy.resources?.segments.contains(segment) == true else {
            return .init(rows:[],whole:false,weighted:false)
        }
        let weighted = copy.resources?.cloudSegments?.contains(segment) == true
        let file = copy.folder.appendingPathComponent(CacheInventory.file(segment,weighted:weighted))
        guard size(file) <= ChunkRange.size else { throw Failure("离线弹幕异常") }
        var result = try Danmaku.parseSegment(Data(contentsOf:file),weighted:weighted)
        result.applyRules()
        return result
    }
    private static func truncated(_ file:URL,bytes:Int64) -> Bool {
        guard let reader = try? FileHandle(forReadingFrom:file) else { return false }
        defer { try? reader.close() }
        return (try? CachedMediaBoundary.truncated(total:bytes) { offset,count in
            try reader.seek(toOffset:offset)
            return try reader.read(upToCount:count) ?? Data()
        }) ?? false
    }
    // Legacy installed copies are read-only. Revalidate the selected part
    // off the render path, never remove files or silently fetch online.
    static func completeLegacyTracks(_ copy:SavedVideo) -> Bool {
        func complete(_ file:URL,_ verified:Int64?) -> Bool {
            let actual = size(file)
            guard actual > 0 else { return false }
            if let verified { return actual == verified }
            let sidecar = file.appendingPathExtension("json")
            if (1...65536).contains(size(sidecar)),let data = try? Data(contentsOf:sidecar),
               let identity = try? JSONDecoder().decode(CacheIdentity.self,from:data),
               identity.length <= CachedMediaBoundary.maximum,actual < identity.length { return false }
            return !truncated(file,bytes:actual)
        }
        guard complete(copy.video,copy.resources?.videoTrackBytes) else { return false }
        return copy.audio.map { complete($0,copy.resources?.audioTrackBytes) } ?? true
    }
    private static func transfer(_ candidates:[URL],_ target:URL,session:URLSession,kind:AVMediaType,
                                 update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> Int64 {
        var lastError:Error = Failure("未取得可用媒体地址")
        for url in candidates {
            try Task.checkCancellation()
            do { return try await track(url,target,session:session,kind:kind,update:update) }
            catch {
                try Task.checkCancellation()
                if (error as NSError).domain == NSCocoaErrorDomain { throw error }
                lastError = error
            }
        }
        throw lastError
    }
    private static func track(_ url:URL,_ target:URL,session:URLSession,kind:AVMediaType,
                              update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> Int64 {
        let title = kind == .video ? "视频" : "音频"
        let manager = FileManager.default
        let meta = target.appendingPathExtension("json")
        var identity = (try? Data(contentsOf:meta)).flatMap { try? JSONDecoder().decode(CacheIdentity.self,from:$0) }
        var offset = size(target)
        // The pending file and its metadata can agree on a shortened EOF.
        // Forget both in memory and stage the new response before replacing
        // the partial file. Never re-download a valid completed track.
        if identity?.resume(url,bytes:offset) != true ||
            (identity?.length == offset && truncated(target,bytes:offset)) {
            offset = 0
            identity = nil
        }
        var restarted = false
        await update(title,offset,identity?.length ?? 0)
        while offset == 0 || offset < (identity?.length ?? 0) {
            try Task.checkCancellation()
            let upper = min(offset + ChunkRange.size,identity?.length ?? Int64.max)-1
            var request = URLRequest(url:url)
            request.setValue(Service.ua,forHTTPHeaderField:"User-Agent")
            request.setValue(Service.site,forHTTPHeaderField:"Referer")
            request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
            request.setValue("bytes=\(offset)-\(upper)",forHTTPHeaderField:"Range")
            if let tag = identity?.entity,!tag.isEmpty { request.setValue(tag,forHTTPHeaderField:"If-Range") }
            let (temp,reply):(URL,URLResponse)
            #if DEBUG && targetEnvironment(simulator)
            if SampleTransfer.enabled { (temp,reply) = try SampleTransfer.reply(request) }
            else { (temp,reply) = try await session.download(for:request) }
            #else
            (temp,reply) = try await session.download(for:request)
            #endif
            defer { try? manager.removeItem(at:temp) }
            try Task.checkCancellation()
            let received = size(temp)
            guard let http = reply as? HTTPURLResponse, http.url?.scheme == "https",
                  [200,206].contains(http.statusCode), http.mimeType?.hasPrefix("text/") != true,
                  http.mimeType?.contains("json") != true
            else { throw Failure(title + "分段响应无效，请检查网络或重试") }
            let etag = http.value(forHTTPHeaderField:"ETag") ?? ""
            let entity = (!etag.hasPrefix("W/") && !etag.isEmpty) ? etag : (http.value(forHTTPHeaderField:"Last-Modified") ?? "")
            let total:Int64
            do {
                total = try CachedMediaBoundary.total(status:http.statusCode,
                    declared:http.value(forHTTPHeaderField:"Content-Length"),expected:http.expectedContentLength,
                    received:received,range:http.value(forHTTPHeaderField:"Content-Range"),
                    encoding:http.value(forHTTPHeaderField:"Content-Encoding"),
                    offset:offset,upper:upper,previous:identity,entity:entity)
            } catch CachedMediaBoundary.Problem.changed where !restarted {
                // One bounded restart for a real entity change. Never mix
                // representations or erase the old prefix on a failed request.
                restarted = true
                offset = 0
                identity = nil
                continue
            } catch {
                throw Failure(title + "响应提前结束或分段长度不符，已保留原断点",DownloadRetry.transient)
            }
            if http.statusCode == 200 { offset = 0 }
            if offset == 0 {
                if total == received,truncated(temp,bytes:received) {
                    throw Failure(title + "文件未接收完整，已保留原断点",DownloadRetry.transient)
                }
                try Task.checkCancellation()
                let fresh = CacheIdentity(path:url.path,entity:entity,length:total)
                let record = try JSONEncoder().encode(fresh)
                // Only pending-<media> paths reach this writer. Drop stale
                // metadata before replacing bytes so an interrupted commit
                // can never attach old validators to the new representation.
                if manager.fileExists(atPath:meta.path) { try manager.removeItem(at:meta) }
                if manager.fileExists(atPath:target.path) {
                    _ = try manager.replaceItemAt(target,withItemAt:temp)
                } else { try manager.moveItem(at:temp,to:target) }
                try record.write(to:meta,options:.atomic)
                identity = fresh
            } else {
                let chunk = try Data(contentsOf:temp,options:.mappedIfSafe)
                let output = try FileHandle(forWritingTo:target)
                defer { try? output.close() }
                guard try output.seekToEnd() == UInt64(offset) else { throw Failure("本机分段长度变化") }
                try output.write(contentsOf:chunk)
                try output.synchronize()
            }
            offset += received
            let actual = size(target)
            guard actual == offset,offset <= total else { throw Failure("\(title)写入不完整，预期 \(offset) 字节，实际 \(actual) 字节",DownloadRetry.transient) }
            await update(title,offset,total)
        }
        try Task.checkCancellation()
        guard identity?.length == offset,size(target) == offset,!truncated(target,bytes:offset) else {
            throw Failure(title + "分段未到媒体索引末尾，重试将重新获取该轨道",DownloadRetry.transient)
        }
        do {
            let media = AVURLAsset(url:target)
            let tracks = try await media.loadTracks(withMediaType:kind)
            let duration = try await media.load(.duration)
            guard !tracks.isEmpty,duration.seconds.isFinite,duration.seconds > 0 else {
                throw Failure(title + "轨道无法解码")
            }
        } catch {
            try Task.checkCancellation()
            try? manager.removeItem(at:meta)
            throw Failure(title + "轨道未通过检查，重试将重建文件",DownloadRetry.transient)
        }
        return offset
    }
}

#if DEBUG && targetEnvironment(simulator)
// Supply only transport responses in this test. Range checks, appending, asset validation and
// queue persistence run through the same code paths as the device.
enum SampleTransfer {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--fixture")
    static let sample = Media(Wire(["bvid":"BV0000000001","cid":1,"aid":1,"title":"BiliPai · 离线双轨回放测试","duration":30]))!
    static let video = "player_speed_video.mp4"
    static let audio = "player_speed_standard.m4a"
    static let lossless = "player_speed_hires.flac"
    static let muxed = "player_parity_en.mp4"
    static let origin = "https://fixture.invalid/"
    static let tag = "\"sample-v1\""

    static func sources() throws -> Streams {
        try Streams(Wire(["dash":["duration":30,
            "video":[["id":16,"baseUrl":origin + "unavailable","backupUrl":[origin + video],"codecs":"avc1"]],
            "audio":[["id":30232,"baseUrl":origin + audio,"bandwidth":96000]]]]))
    }
    static func file(_ name:String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }
    static func seed() throws {
        let job = CacheJob(item:sample,owner:0,quality:16)
        let dir = CacheTransfer.folder(job)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let target = dir.appendingPathComponent("audio.m4a")
        let data = try Data(contentsOf:file(audio))
        let meta = CacheIdentity(path:"/" + audio,entity:tag,length:Int64(data.count))
        try data.prefix(65536).write(to:target)
        try JSONEncoder().encode(meta).write(to:target.appendingPathExtension("json"))
    }
    static func reply(_ request:URLRequest) throws -> (URL,URLResponse) {
        guard let url = request.url, url.host == "fixture.invalid",
              !Task.isCancelled else { throw URLError(.badURL) }
        let name = url.lastPathComponent
        guard name == video || name == audio else { throw URLError(.resourceUnavailable) }
        let offset = name == audio ? 65536 : 0
        guard request.value(forHTTPHeaderField:"Range")?.hasPrefix("bytes=\(offset)-") == true,
              offset == 0 || request.value(forHTTPHeaderField:"If-Range") == tag else { throw Failure("错误的断点位置") }
        let contents = try Data(contentsOf:file(name))
        let target = file(UUID().uuidString)
        let fields = ["Content-Range":"bytes \(offset)-\(contents.count-1)/\(contents.count)",
                      "Content-Length":String(contents.count-offset),"ETag":tag,
                      "Content-Type":name == audio ? "audio/mp4":"video/mp4"]
        guard let response = HTTPURLResponse(url:url,statusCode:206,httpVersion:"HTTP/1.1",headerFields:fields)
        else { throw Failure("模拟响应无效") }
        try contents.dropFirst(offset).write(to:target)
        return (target,response)
    }
}
#endif
