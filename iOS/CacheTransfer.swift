// GPL-3.0 · ResumableAssetDownloader and DownloadTrackIntegrity
import Foundation
import AVFoundation

enum CacheTransfer {
    static func folder(_ job: CacheJob) -> URL {
        LibraryFiles.folder.appendingPathComponent(job.folderName,isDirectory:true)
    }
    static func size(_ file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)
    }
    static func run(_ job: CacheJob, wifi:Bool, update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> SavedVideo {
        guard CacheJob.valid(job.item) else { throw Failure("视频编号无效") }
        let streams = try await Service.shared.streams(for:job.item,quality:job.quality)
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
        if !streams.audioURLs.isEmpty {
            let bytes = try await transfer(streams.audioURLs,dir.appendingPathComponent("audio.m4a"),session:session,kind:.audio,update:update)
            count += bytes
        }
        try Task.checkCancellation()
        let resources = try await extras(job,dir:dir,duration:streams.duration,update:update)
        return SavedVideo(item:job.item,separateAudio:streams.audio != nil,bytes:count + resources.size,resources:resources)
    }

    private static func extras(_ job:CacheJob,dir:URL,duration:Int,
                               update:@escaping @MainActor @Sendable (String,Int64,Int64) -> Void) async throws -> CacheInventory {
        let options = job.resources ?? CacheOptions()
        var output = CacheInventory(requested:options)
        if options.captions {
            await update("字幕",0,0)
            do {
                let rows = try await Service.shared.subtitles(job.item)
                let valid = CacheInventory.filter(rows)
                if !valid.isEmpty {
                    let data = try JSONEncoder().encode(valid)
                    if data.count <= 8 * 1024 * 1024 {
                        try data.write(to:dir.appendingPathComponent(CacheInventory.subtitleFile),options:.atomic)
                        output.captions = true
                        output.size += Int64(data.count)
                    }
                }
            } catch { try Task.checkCancellation() }
        }
        if options.danmaku {
            output.expected = CacheInventory.count(duration:duration > 0 ? duration : job.item.duration)
            var failures = 0
            for n in 1...output.expected {
                try Task.checkCancellation()
                if failures >= 3 || output.size >= 256 * 1024 * 1024 { break }
                await update("弹幕 \(n)/\(output.expected)",0,0)
                let url = dir.appendingPathComponent(CacheInventory.file(n))
                do {
                    let data:Data
                    if size(url) > 0 && size(url) <= ChunkRange.size,let previous = try? Data(contentsOf:url),
                       (try? Danmaku.parse(previous)) != nil {
                        data = previous
                    } else {
                        data = try await Service.shared.segment(cid:job.item.cid,number:n)
                        guard !data.isEmpty,data.count <= ChunkRange.size else { throw Failure("无可用弹幕分段") }
                        _ = try Danmaku.parse(data)
                        try data.write(to:url,options:.atomic)
                    }
                    output.size += Int64(data.count)
                    output.segments.insert(n)
                    failures = 0
                } catch { try Task.checkCancellation(); failures += 1 }
            }
        }
        try Task.checkCancellation()
        return output
    }
    static func captions(_ copy:SavedVideo) async throws -> [Subtitle] {
        guard copy.resources?.captions == true else { throw Failure("本集没有离线字幕") }
        let url = copy.folder.appendingPathComponent(CacheInventory.subtitleFile)
        guard size(url) <= ChunkRange.size else { throw Failure("离线字幕异常") }
        return try JSONDecoder().decode([Subtitle].self,from:Data(contentsOf:url))
    }
    static func bullets(_ copy:SavedVideo,segment:Int) async throws -> [Bullet] {
        guard copy.resources?.segments.contains(segment) == true else { return [] }
        let file = copy.folder.appendingPathComponent(CacheInventory.file(segment))
        guard size(file) <= ChunkRange.size else { throw Failure("离线弹幕异常") }
        let rules = PaiRules.active(scope:"danmaku")
        return try Danmaku.parse(Data(contentsOf:file)).compactMap { rules.transform($0) }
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
        if identity?.resume(url,bytes:offset) != true {
            offset = 0; identity = nil
            if manager.fileExists(atPath:target.path) { try manager.removeItem(at:target) }
        }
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
            let (temp,reply) = try await session.download(for:request)
            defer { try? manager.removeItem(at:temp) }
            try Task.checkCancellation()
            let received = size(temp)
            guard let http = reply as? HTTPURLResponse, http.url?.scheme == "https", received > 0,
                  [200,206].contains(http.statusCode), http.mimeType?.hasPrefix("text/") != true,
                  http.mimeType?.contains("json") != true,
                  http.expectedContentLength < 0 || received == http.expectedContentLength
            else { throw Failure(title + "分段响应无效，请检查网络或重试") }
            let etag = http.value(forHTTPHeaderField:"ETag") ?? ""
            let entity = (!etag.hasPrefix("W/") && !etag.isEmpty) ? etag : (http.value(forHTTPHeaderField:"Last-Modified") ?? "")
            let total:Int64
            if http.statusCode == 200 {
                offset = 0; identity = nil; total = received
            } else {
                let bytes = try ChunkRange.parse(http.value(forHTTPHeaderField:"Content-Range"),offset:offset,bytes:received)
                total = bytes.total
                if let active = identity,active.length != total || active.entity != entity {
                    try? manager.removeItem(at:meta)
                    throw Failure("媒体版本已变化，请重试以重新下载")
                }
            }
            if offset == 0 {
                if manager.fileExists(atPath:target.path) { try manager.removeItem(at:target) }
                identity = CacheIdentity(path:url.path,entity:entity,length:total)
                try JSONEncoder().encode(identity).write(to:meta,options:.atomic)
                try manager.moveItem(at:temp,to:target)
            } else {
                let chunk = try Data(contentsOf:temp,options:.mappedIfSafe)
                let output = try FileHandle(forWritingTo:target)
                defer { try? output.close() }
                guard try output.seekToEnd() == UInt64(offset) else { throw Failure("本机分段长度变化") }
                try output.write(contentsOf:chunk)
                try output.synchronize()
            }
            offset += received
            guard size(target) == offset,offset <= total else { throw Failure("写入缓存不完整") }
            await update(title,offset,total)
        }
        try Task.checkCancellation()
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
            throw Failure(title + "轨道未通过检查，重试将重建文件")
        }
        return offset
    }
}
