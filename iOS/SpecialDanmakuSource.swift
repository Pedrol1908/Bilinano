// GPL-3.0 · SpecialDanmakuSource, SpecialDanmakuWindow and DanmakuManager.
import Foundation

struct SpecialDanmakuSource:Sendable {
    typealias Policy = SpecialDanmakuPolicy
    let source:BulletWindow.Source
    let urls:[URL]
    private let saved:[Policy.Asset]
    var loaded:DanmakuPlaybackTime?
    private var files:[File]?
    init(source:BulletWindow.Source,urls:[URL]) {
        self.source = source
        self.urls = source.offline ? [] : Array(urls.filter { !$0.isFileURL }.prefix(Policy.sourceLimit))
        self.saved = []
    }
    init?(source:BulletWindow.Source,copy:SavedVideo) {
        let available = Policy.saved(copy,for:source)
        guard !available.isEmpty else { return nil }
        self.source = source
        self.saved = available
        self.urls = []
    }
    func unloaded() -> Self {
        var result = self
        result.files = nil
        result.loaded = nil
        return result
    }
    private struct Page:Sendable {
        let start,total:Int
        let data:Data
        func slice(_ record:Policy.Entry) -> Data? {
            let i = record.offset-start
            guard i >= 0,i <= data.count,record.length <= data.count-i else { return nil }
            let lo = data.startIndex+i
            return data[lo..<(lo+record.length)]
        }
    }
    private static let session:URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration:config,delegate:NoExternalRedirect(),delegateQueue:nil)
    }()
    private static func fetch(_ url:URL,_ offset:Int,_ count:Int,_ known:Int?) async throws -> Page {
        try Task.checkCancellation()
        guard Policy.resource(Data(url.absoluteString.utf8)) == url,(0..<Policy.fileLimit).contains(offset),
              (1...Policy.envelopeLimit).contains(count) else { throw Policy.Invalid.address }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue("bytes=\(offset)-\(offset+count-1)",forHTTPHeaderField:"Range")
        let (stream,response) = try await session.bytes(for:request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse,http.url == url,
              (http.value(forHTTPHeaderField:"Content-Encoding") ?? "identity").lowercased() == "identity",
              let total = Policy.length(status:http.statusCode,header:http.value(forHTTPHeaderField:"Content-Range"),
                body:http.expectedContentLength,offset:offset,count:count,known:known) else { throw Policy.Invalid.range }
        // A server ignoring Range may be streamed and discarded for small
        // resources only. Never repeat full-body downloads at large offsets.
        var discard = http.statusCode == 200 ? offset : 0
        guard discard <= 512*1024 else { throw Policy.Invalid.limit }
        let wanted = min(count,total-offset)
        var data = Data()
        data.reserveCapacity(wanted)
        for try await byte in stream {
            if discard > 0 {
                if discard % 4096 == 0 { try Task.checkCancellation() }
                discard -= 1
                continue
            }
            if data.count % 4096 == 0 { try Task.checkCancellation() }
            data.append(byte)
            if data.count == wanted { break }
        }
        guard data.count == wanted else { throw Policy.Invalid.truncated }
        return Page(start:offset,total:total,data:data)
    }

    private struct File:Sendable {
        let url:URL
        let total:Int
        let entries:[Policy.Entry]
        var ends:[Int:Double] = [:]
        var current:[Int:Bullet] = [:]
        var failures = 0
        var nextTry = 0.0
        static func open(_ local:Policy.Asset) async throws -> File {
            let url = OfflineSpecialDanmaku.local(local)
            let entries = try await OfflineSpecialDanmaku.index(url,total:local.bytes)
            return File(url:url,total:local.bytes,entries:entries)
        }
        static func open(_ url:URL) async throws -> File {
            let prefix = try await SpecialDanmakuSource.fetch(url,0,Policy.page,nil)
            var reader = Policy.Indexer(total:prefix.total,prefix:prefix.data) { offset,count in
                try await SpecialDanmakuSource.fetch(url,offset,count,prefix.total).data
            }
            let entries = try await reader.entries()
            return File(url:url,total:prefix.total,entries:entries)
        }
        mutating func update(_ clock:DanmakuPlaybackTime) async throws {
            current = current.filter { index,_ in entries[index].eligible(clock,end:ends[index]) }
            guard !entries.isEmpty,ProcessInfo.processInfo.systemUptime >= nextTry,failures < 3 else { return }
            var page:Page?
            var loads = 0
            var remaining = 512*1024
            var budget = BasScene.Budget()
            for key in current.keys {
                let entry = entries[key]
                remaining -= entry.length
                if current[key]?.bas != nil { _ = budget.admit(min(16384,entry.length)) }
            }
            for (index,entry) in entries.enumerated() {
                guard current[index] == nil,entry.eligible(clock,end:ends[index]) else { continue }
                guard remaining >= entry.length,current.count < 512 else { break }
                try Task.checkCancellation()
                if page?.slice(entry) == nil {
                    guard loads < 48 else { break }
                    loads += 1
                    let count = min(total-entry.offset,max(entry.length,Policy.page))
                    do {
                        if url.isFileURL {
                            let bytes = try OfflineSpecialDanmaku.read(url,total:total,offset:entry.offset,count:count)
                            page = Page(start:entry.offset,total:total,data:bytes)
                        } else {
                            page = try await SpecialDanmakuSource.fetch(url,entry.offset,count,total)
                        }
                        failures = 0
                    } catch {
                        try Task.checkCancellation()
                        failures += 1
                        nextTry = ProcessInfo.processInfo.systemUptime + Double(failures)*8
                        break
                    }
                }
                guard let bytes = page?.slice(entry) else { throw Policy.Invalid.truncated }
                remaining -= entry.length
                guard let rows = try? Danmaku.parse(bytes),rows.count == 1,var row = rows.first,
                      row.mode == entry.mode,Int((row.start*1000).rounded()) == entry.ms else {
                    ends[index] = 0
                    continue
                }
                // These public files have no authenticated "self" context.
                row.isSelf = false
                let end = row.bas?.window(row.start).1 ?? row.advanced?.displayWindow.1 ?? row.start+50
                ends[index] = end
                guard entry.eligible(clock,end:end) else { continue }
                if row.bas != nil,!budget.admit(min(16384,entry.length)) { continue }
                current[index] = row
            }
        }
    }
    var rows:[Bullet] {
        (files ?? []).flatMap { file in file.current.keys.sorted().compactMap { file.current[$0] } }
    }
    func refreshed(_ clock:DanmakuPlaybackTime) async throws -> Self {
        var copy = self
        var files:[File]
        if let existing = self.files { files = existing }
        else {
            files = await withTaskGroup(of:File?.self,returning:[File].self) { group in
                // File identity comes from the installed inventory only.
                // An absent, corrupted or evicted offline asset stays absent.
                if source.offline {
                    for asset in saved { group.addTask { try? await File.open(asset) } }
                } else {
                    for url in urls { group.addTask { try? await File.open(url) } }
                }
                var opened:[File] = []
                for await result in group { if let result { opened.append(result) } }
                return opened.sorted { $0.url.absoluteString < $1.url.absoluteString }
            }
        }
        try Task.checkCancellation()
        for index in files.indices {
            var file = files[index]
            try await file.update(clock)
            files[index] = file
        }
        try Task.checkCancellation()
        copy.files = files
        copy.loaded = clock
        return copy
    }
}
