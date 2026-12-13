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
        var count = try await track(video.url,dir.appendingPathComponent("video.mp4"),session:session,kind:.video,update:update)
        if let audio = streams.audio {
            let bytes = try await track(audio,dir.appendingPathComponent("audio.m4a"),session:session,kind:.audio,update:update)
            count += bytes
        }
        try Task.checkCancellation()
        return SavedVideo(item:job.item,separateAudio:streams.audio != nil,bytes:count)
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
