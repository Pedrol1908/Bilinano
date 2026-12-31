// GPL-3.0 · BpxInstaller, BpxSandboxRuntime and BpxMediaNavigation.
import Foundation

struct BpxMediaAccess:Identifiable,Sendable {
    let source:BpxMediaSource
    let scope:HistoryScope
    let installation:UUID
    let enabled:Bool
    var id:String { source.id }

    @MainActor func current(_ library:Library) -> Bool {
        guard enabled,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !UserDefaults.standard.bool(forKey:"privateMode"),
              let rows = try? BpxMediaStore.installed(scope) else { return false }
        return rows.contains { $0.enabled && $0.installation == installation && $0.source.provider == source.provider }
    }

    // The shelf lookup enters the very same offline detail action as a tap.
    // No stored hash, playback URL or reconstructable playback record is input.
    @MainActor func detail(_ seed:BpxMediaChannelPolicy.Item,library:Library) async throws -> Wire {
        guard let mount = source.mounts.first(where:{ $0.slot == "media.detail" }),
              let input = seed.detailInput else { throw Failure("当前来源未提供可用的详情入口") }
        return try await call(mount,input:input,library:library)
    }

    @MainActor func call(_ mount:BpxMediaSource.Mount,input:[String:Any],library:Library) async throws -> Wire {
        try Task.checkCancellation()
        guard current(library),source.mounts.contains(mount) else { throw CancellationError() }
        // Only the extension's own media metadata or user-submitted search
        // and filter fields may cross this boundary. Never forward a Wire.
        let keys:Set<String>
        switch mount.slot {
        case "channel.feed":keys = ["channelId","page","pageSize","cursor","filter"]
        case "search.source":keys = ["query","page","pageSize","cursor","filter"]
        case "media.detail":keys = ["detailId","mediaId","itemTitle","mediaKind","isLive","meta"]
        case "media.resolve":keys = ["mediaId","episodeId","itemTitle","mediaKind","isLive","preferredQuality","meta"]
        default:throw Failure("未支持的媒体入口")
        }
        var fields = input.filter { keys.contains($0.key) }
        if mount.slot == "channel.feed" { fields["channelId"] = mount.id }
        if let meta = fields["meta"] {
            guard let pairs = meta as? [String:String],pairs.count <= 48 else { throw Failure("无效的媒体属性") }
        }
        guard JSONSerialization.isValidJSONObject(fields),
              try JSONSerialization.data(withJSONObject:fields).count <= 65536 else {
            throw Failure("媒体请求参数过大")
        }
        let result = try await ScriptRuntime.mediaSource(source,mount:mount,fields:fields)
        try Task.checkCancellation()
        guard current(library) else { throw CancellationError() }
        return result
    }
}

@MainActor enum BpxMediaStore {
    nonisolated static let revisionKey = "bpxMediaRevision"
    private struct Record:Codable {
        let text,provider:String
        let installation:UUID
        let enabled:Bool
    }
    private static var cache:(scope:HistoryScope,revision:String,rows:[BpxMediaAccess])?
    private static func file(_ scope:HistoryScope) -> String {
        "bpx-media-\(scope.primary)-\(scope.history).json"
    }
    static func installed(_ scope:HistoryScope) throws -> [BpxMediaAccess] {
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        let revision = UserDefaults.standard.string(forKey:revisionKey) ?? ""
        if let cache,cache.scope == scope,cache.revision == revision { return cache.rows }
        let file = file(scope)
        guard FileManager.default.fileExists(atPath:LibraryFiles.folder.appendingPathComponent(file).path) else { return [] }
        guard let list = LibraryFiles.read([Record].self,name:file),list.count <= 24 else {
            throw Failure("无法读取本机视频来源，已停止加载。")
        }
        var seen = Set<String>()
        let rows = try list.map { record in
            let source = try BpxMediaSource(record.text)
            guard source.provider == record.provider,seen.insert(source.id).inserted else {
                throw Failure("视频来源与授权内容不一致")
            }
            return BpxMediaAccess(source:source,scope:scope,installation:record.installation,enabled:record.enabled)
        }
        cache = (scope,revision,rows)
        return rows
    }
    private static func save(_ rows:[BpxMediaAccess],scope:HistoryScope) throws {
        guard rows.count <= 24 else { throw Failure("视频来源已达 24 项上限") }
        let records = rows.map { Record(text:$0.source.source,provider:$0.source.provider,
                                        installation:$0.installation,enabled:$0.enabled) }
        try LibraryFiles.write(records,name:file(scope))
        let revision = UUID().uuidString
        cache = (scope,revision,rows)
        UserDefaults.standard.set(revision,forKey:revisionKey)
    }
    static func install(_ source:BpxMediaSource,replacing old:BpxMediaAccess?,scope:HistoryScope) throws {
        var rows = try installed(scope)
        if let old {
            guard old.id == source.id,old.scope == scope,
                  let index = rows.firstIndex(where:{ $0.id == old.id && $0.installation == old.installation }) else {
                throw Failure("原来源已变化，请重新审阅")
            }
            rows[index] = .init(source:source,scope:scope,installation:UUID(),enabled:old.enabled)
        } else {
            guard !rows.contains(where:{ $0.id == source.id }) else { throw Failure("同名标识已安装，请重新审阅") }
            rows.append(.init(source:source,scope:scope,installation:UUID(),enabled:true))
        }
        try save(rows,scope:scope)
        if let old,old.source.provider != source.provider {
            try ExternalMediaLibrary.update(scope) { $0.remove(provider:old.source.provider) }
        }
    }
    static func change(_ item:BpxMediaAccess,enabled:Bool?) throws {
        var rows = try installed(item.scope)
        guard let index = rows.firstIndex(where:{ $0.id == item.id && $0.installation == item.installation }) else {
            throw Failure("来源已变更，请重新打开")
        }
        if let enabled {
            // A disabled worker must not become current again on re-enable.
            rows[index] = .init(source:item.source,scope:item.scope,installation:UUID(),enabled:enabled)
        } else { rows.remove(at:index) }
        try save(rows,scope:item.scope)
        if enabled == nil { try ExternalMediaLibrary.update(item.scope) { $0.remove(provider:item.source.provider) } }
    }
}
