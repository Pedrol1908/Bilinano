// GPL-3.0 · BpxIptvPlaylistImporter, BpxNetworkGuard and BpxStorage.
import Foundation
import Observation

struct IPTVSource:Identifiable,Codable,Sendable {
    let id:UUID
    var revision:UUID
    var name,agent:String
    var subscription:IPTVPolicy.Subscription?
    var updated:Date
    var channels,groups:Int
    var favorites:Set<String>
    var preferredRoutes:[String:String]?
    var summary:String { "\(subscription == nil ? "本地" : "订阅") · \(channels) 个频道 · \(groups) 个分组" }
    var fresh:Bool { subscription?.fresh(updated) ?? true }
}

struct IPTVPreview:Sendable {
    var source:IPTVSource
    let list:IPTVPolicy.Playlist
    let encoded:Data?
    let streams:Int

    static func make(_ list:IPTVPolicy.Playlist,name:String,agent:String,subscription:IPTVPolicy.Subscription?,
                     old:IPTVSource?) throws -> Self {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = try encoder.encode(list)
        guard data.count <= IPTVPolicy.limit || subscription != nil else { throw Failure("本地直播源过大。") }
        let persist = subscription == nil || (subscription?.minutes != 0 && data.count <= IPTVPolicy.cacheBudget)
        let source = IPTVSource(id:old?.id ?? UUID(),revision:UUID(),name:name,agent:agent,
            subscription:subscription,updated:Date(),channels:list.channels.count,groups:list.groups.count,
            favorites:old?.favorites ?? [])
        return Self(source:source,list:list,encoded:persist ? data : nil,streams:list.count)
    }
    static func local(_ url:URL,name:String,agent:String,old:IPTVSource?) async throws -> Self {
        guard url.isFileURL,IPTVPolicy.extensions.contains(url.pathExtension.lowercased()) else {
            throw Failure("请选择 .m3u、.m3u8 或 .txt 文件。")
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let metadata = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard metadata.isRegularFile == true,metadata.isSymbolicLink != true,
              (metadata.fileSize ?? 0) <= IPTVPolicy.limit else { throw Failure("请选择不超过 6 MiB 的普通文件。") }
        let stream = try FileHandle(forReadingFrom:url)
        defer { try? stream.close() }
        var data = Data()
        while let chunk = try stream.read(upToCount:65536),!chunk.isEmpty {
            try Task.checkCancellation()
            guard chunk.count <= IPTVPolicy.limit-data.count else { throw Failure("本地直播源超过 6 MiB。") }
            data.append(chunk)
        }
        var builder = IPTVPolicy.Builder()
        try builder.append(data)
        let stem = url.deletingPathExtension().lastPathComponent
        let title = IPTVPolicy.display(name.trimmed.isEmpty ? stem : name,fallback:"本地直播源",limit:32)
        return try make(builder.finish(local:true),name:title,agent:IPTVPolicy.agent(agent),subscription:nil,old:old)
    }
    private static func fetch(_ origin:URL,agent:String) async throws -> Data {
        var url = origin
        for _ in 0..<4 {
            try Task.checkCancellation()
            let message = try IPTVPolicy.request(url,agent:agent)
            // Each hop resolves once with BpxImageAddress.resolve. TLS and
            // the connected peer are checked against that same public IP.
            let data = try await BpxImageFetch().load(url,request:message,maxWire:IPTVPolicy.wireLimit)
            try Task.checkCancellation()
            switch try IPTVPolicy.reply(data,from:url) {
            case .data(let body):return body
            case .redirect(let target):url = target
            }
        }
        throw Failure("订阅跳转次数过多。")
    }
    static func online(_ subscription:IPTVPolicy.Subscription,name:String,agent:String,old:IPTVSource?) async throws -> Self {
        let safe = try IPTVPolicy.agent(agent)
        let plan = try IPTVPolicy.Subscription(primary:subscription.primary.absoluteString,
            backup:subscription.backup?.absoluteString ?? "",minutes:subscription.minutes,excluded:subscription.excluded)
        var builder = IPTVPolicy.Builder(blocked:plan.blocked)
        var warnings:[String] = []
        for (index,url) in plan.urls.enumerated() {
            let label = index == 0 ? "主订阅" : "附加订阅"
            do {
                let body = try await fetch(url,agent:safe)
                let previous = builder.recognized
                try builder.append(body)
                if previous == builder.recognized { warnings.append(label + " · 未找到符合条件的公网频道。") }
            } catch {
                try Task.checkCancellation()
                let message = (error as? Failure)?.message ?? ""
                warnings.append(label + " · " + (message.isEmpty || message.contains("图片") ? "连接失败，请检查地址。" : message))
            }
        }
        if builder.result.channels.isEmpty,let first = warnings.first { throw Failure(first) }
        var list = try builder.finish(local:false)
        list.warnings = warnings
        return try make(list,name:IPTVPolicy.display(name,fallback:plan.suggestedName,limit:32),
                        agent:safe,subscription:plan,old:old)
    }
}

// Only UUIDs and numeric account IDs become paths. The catalog commits
// last. An interrupted replacement cannot overwrite the last good payload.
@MainActor @Observable final class IPTVStore {
    let scope:HistoryScope
    private let library:Library
    private(set) var sources:[IPTVSource] = []
    private var memory:[UUID:IPTVPolicy.Playlist] = [:]
    private var active = true
    init(library:Library) {
        self.library = library
        scope = library.historyScope
    }
    var current:Bool {
        active && !library.privacy.locked && !library.showLogin && library.ready &&
            !UserDefaults.standard.bool(forKey:"privateMode") &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    func end() { active = false; memory.removeAll(); sources = [] }
    private var folder:URL {
        LibraryFiles.folder.appendingPathComponent("IPTV/\(scope.primary)-\(scope.history)",isDirectory:true)
    }
    private var catalog:URL { folder.appendingPathComponent("index.json") }
    private func file(_ row:IPTVSource) -> URL { folder.appendingPathComponent(row.revision.uuidString + ".json") }
    private func allow() throws {
        guard current,!Task.isCancelled else { throw CancellationError() }
    }
    private static func bytes(_ url:URL) throws -> Data {
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attrs.isRegularFile == true,attrs.isSymbolicLink != true,let size = attrs.fileSize,
              (1...IPTVPolicy.limit).contains(size) else { throw Failure("直播源文件已损坏。") }
        return try Data(contentsOf:url)
    }
    func reload() throws {
        try allow()
        guard FileManager.default.fileExists(atPath:catalog.path) else { sources = []; return }
        let rows = try JSONDecoder().decode([IPTVSource].self,from:Self.bytes(catalog))
        guard Set(rows.map(\.id)).count == rows.count,Set(rows.map(\.revision)).count == rows.count else {
            throw Failure("直播源目录存在重复记录。")
        }
        sources = rows
    }
    private func write(_ rows:[IPTVSource]) throws {
        try allow()
        let bytes = try JSONEncoder().encode(rows)
        guard bytes.count <= IPTVPolicy.limit else { throw Failure("直播源目录已满，请删除不需要的直播源。") }
        try bytes.write(to:catalog,options:[.atomic,.completeFileProtection])
        sources = rows
    }
    func source(_ id:UUID) -> IPTVSource? { sources.first { $0.id == id } }
    private func matching(_ old:IPTVSource) throws -> Int {
        try reload()
        guard let index = sources.firstIndex(where:{ $0.id == old.id && $0.revision == old.revision }),
              sources[index].subscription == old.subscription,sources[index].agent == old.agent
        else { throw Failure("直播源已变更，请重新打开。") }
        return index
    }
    func install(_ draft:IPTVPreview,replacing old:IPTVSource?) throws {
        var row = draft.source
        try reload()
        var rows = sources
        if let old {
            guard row.id == old.id,let i = rows.firstIndex(where:{ $0.id == old.id && $0.revision == old.revision })
            else { throw Failure("原直播源已变更，请重新预览。") }
            row.favorites = rows[i].favorites
            row.preferredRoutes = rows[i].preferredRoutes
            rows[i] = row
        } else {
            guard source(row.id) == nil else { throw Failure("这次预览已保存。") }
            rows.append(row)
        }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let destination = file(row)
        if let bytes = draft.encoded {
            try bytes.write(to:destination,options:[.withoutOverwriting,.completeFileProtection])
        }
        do { try write(rows) }
        catch { try? FileManager.default.removeItem(at:destination); throw error }
        if let old { try? FileManager.default.removeItem(at:file(old)) }
        memory = row.fresh ? [row.revision:draft.list] : [:]
    }
    func remove(_ old:IPTVSource) throws {
        let index = try matching(old)
        var rows = sources
        rows.remove(at:index)
        try write(rows)
        memory.removeValue(forKey:old.revision)
        try? FileManager.default.removeItem(at:file(old))
    }
    func favorite(_ key:String,source old:IPTVSource,enabled:Bool) throws {
        let index = try matching(old)
        var rows = sources
        if enabled { rows[index].favorites.insert(key) } else { rows[index].favorites.remove(key) }
        try write(rows)
    }
    func prefer(_ route:IPTVPolicy.Route?,channel:IPTVPolicy.Channel,source old:IPTVSource) throws {
        let index = try matching(old)
        var rows = sources
        var choices = rows[index].preferredRoutes ?? [:]
        if let route {
            guard channel.streams.contains(route),IPTVPolicy.media(route.url.absoluteString) == route.url else {
                throw Failure("所选线路已失效，请刷新频道列表。")
            }
            choices[channel.id] = route.fingerprint
        } else { choices.removeValue(forKey:channel.id) }
        rows[index].preferredRoutes = choices.isEmpty ? nil : choices
        try write(rows)
    }
    struct Opened {
        let revision:UUID
        let list:IPTVPolicy.Playlist
        var warning:String?
        var partial:IPTVPolicy.Playlist?
        var usingSaved = false
    }
    private func cached(_ old:IPTVSource) async throws -> IPTVPolicy.Playlist? {
        guard old.subscription?.permitsFallback(old.updated) ?? true else { return nil }
        if let cached = memory[old.revision] { return cached }
        guard let data = try? Self.bytes(file(old)),
              let list = try? await Self.decode(data),list.channels.count == old.channels,
              !list.channels.isEmpty else { return nil }
        _ = try matching(old)
        memory = [old.revision:list]
        return list
    }
    func playlist(_ old:IPTVSource,refresh:Bool = false) async throws -> Opened {
        _ = try matching(old)
        if (!refresh || old.subscription == nil) && old.fresh,let saved = try await cached(old) {
            return Opened(revision:old.revision,list:saved)
        }
        try allow()
        guard let plan = old.subscription else { throw Failure("本地直播源无法读取，请重新选择文件导入。") }
        do {
            let draft = try await IPTVPreview.online(plan,name:old.name,agent:old.agent,old:old)
            _ = try matching(old)
            if !draft.list.canAutoReplace {
                let saved = try await cached(old)
                try allow()
                guard let saved else {
                    return Opened(revision:old.revision,list:draft.list,warning:"本次仅部分订阅可用，未替换已保存的版本。")
                }
                return Opened(revision:old.revision,list:saved,warning:draft.list.warnings.joined(separator:"\n"),
                              partial:draft.list,usingSaved:true)
            }
            try install(draft,replacing:old)
            return Opened(revision:draft.source.revision,list:draft.list)
        } catch {
            if error is CancellationError { throw error }
            _ = try matching(old)
            guard let saved = try await cached(old) else { throw error }
            try allow()
            return Opened(revision:old.revision,list:saved,
                warning:(error as? Failure)?.message ?? "更新订阅失败，稍后可重试。",usingSaved:true)
        }
    }
    private nonisolated static func decode(_ data:Data) async throws -> IPTVPolicy.Playlist {
        let list = try JSONDecoder().decode(IPTVPolicy.Playlist.self,from:data)
        var known = Set<String>()
        for row in list.channels {
            try Task.checkCancellation()
            guard known.insert(row.id).inserted,(1...IPTVPolicy.lineLimit).contains(row.streams.count),
                  row.streams.allSatisfy({ IPTVPolicy.media($0.url.absoluteString) == $0.url })
            else { throw Failure("直播源中的线路地址已失效。") }
        }
        return list
    }
}
