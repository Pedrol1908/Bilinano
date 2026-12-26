// GPL-3.0 · DownloadDanmakuAssetService and LocalSpecialDanmakuSource.
import Foundation

enum OfflineSpecialDanmaku {
    typealias Policy = SpecialDanmakuPolicy
    typealias Asset = Policy.Asset
    static func local(_ asset:Asset) -> URL {
        LibraryFiles.folder.appendingPathComponent(asset.key,isDirectory:true).appendingPathComponent(asset.name)
    }
    private static func inLibrary(_ folder:URL) -> Bool {
        guard folder.isFileURL,folder.deletingLastPathComponent().standardizedFileURL.path ==
                LibraryFiles.folder.standardizedFileURL.path,
              let values = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
    static func read(_ file:URL,total:Int,offset:Int,count:Int) throws -> Data {
        try Task.checkCancellation()
        guard (1...Policy.fileLimit).contains(total),offset >= 0,offset < total,
              (1...Policy.envelopeLimit).contains(count),count <= total-offset,
              inLibrary(file.deletingLastPathComponent()),
              let values = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              values.isRegularFile == true,values.isSymbolicLink != true else { throw Policy.Invalid.range }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        guard try handle.seekToEnd() == UInt64(total) else { throw Policy.Invalid.truncated }
        try handle.seek(toOffset:UInt64(offset))
        guard let bytes = try handle.read(upToCount:count),bytes.count == count else { throw Policy.Invalid.truncated }
        return bytes
    }
    static func index(_ file:URL,total:Int) async throws -> [Policy.Entry] {
        let prefix = try read(file,total:total,offset:0,count:min(total,Policy.page))
        var reader = Policy.Indexer(total:total,prefix:prefix) { offset,count in
            try read(file,total:total,offset:offset,count:count)
        }
        return try await reader.entries()
    }
    static func download(_ url:URL,job:CacheJob,slot:Int,room:Int64,wifi:Bool) async throws -> Asset {
        try Task.checkCancellation()
        let dir = CacheTransfer.folder(job)
        guard job.resources?.danmaku == true,room > 0,inLibrary(dir),
              Asset(item:job.item,slot:slot,bytes:1) != nil,
              Policy.resource(Data(url.absoluteString.utf8)) == url else { throw Policy.Invalid.address }
        let limit = Int(min(room,Int64(Policy.fileLimit)))
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.allowsCellularAccess = !wifi
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration:config,delegate:NoExternalRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let (stream,response) = try await session.bytes(for:request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse,http.url == url,http.statusCode == 200,
              (http.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased() == "identity",
              http.expectedContentLength <= Int64(limit),http.expectedContentLength != 0 else {
            throw Policy.Invalid.range
        }
        let manager = FileManager.default
        let scratch = dir.appendingPathComponent(".special-\(UUID().uuidString).part")
        guard manager.createFile(atPath:scratch.path,contents:nil) else { throw Policy.Invalid.address }
        defer { try? manager.removeItem(at:scratch) }
        var length = 0
        do {
            let handle = try FileHandle(forWritingTo:scratch)
            defer { try? handle.close() }
            var block = Data()
            block.reserveCapacity(Policy.page)
            for try await byte in stream {
                guard length < limit else { throw Policy.Invalid.limit }
                block.append(byte)
                length += 1
                if block.count == Policy.page {
                    try Task.checkCancellation()
                    try handle.write(contentsOf:block)
                    block.removeAll(keepingCapacity:true)
                }
            }
            try Task.checkCancellation()
            if !block.isEmpty { try handle.write(contentsOf:block) }
            try handle.synchronize()
        }
        guard http.expectedContentLength == -1 || http.expectedContentLength == Int64(length),
              let saved = Asset(item:job.item,slot:slot,bytes:length) else { throw Policy.Invalid.truncated }
        let entries = try await index(scratch,total:length)
        guard !entries.isEmpty else { throw Policy.Invalid.format }
        try Task.checkCancellation()
        let destination = dir.appendingPathComponent(saved.name)
        if manager.fileExists(atPath:destination.path) {
            let values = try destination.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true,values.isSymbolicLink != true else { throw Policy.Invalid.address }
            _ = try manager.replaceItemAt(destination,withItemAt:scratch)
        } else {
            try manager.moveItem(at:scratch,to:destination)
        }
        return saved
    }
}
