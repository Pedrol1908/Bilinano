// GPL-3.0 · BpxInstaller, BpxSandboxRuntime and BpxMediaNavigation.
import Foundation

// One bounded, in-memory result cache. Coalescing is by activation, mount
// and canonical input. A cancelled page only withdraws its own interest.
@MainActor private enum MediaRequests {
    typealias Key = BpxMediaSessionPolicy.Key
    typealias Owner = @MainActor () -> Bool
    private struct Hit {
        let result:Wire
        let expires:ContinuousClock.Instant
        let created:ContinuousClock.Instant
    }
    @MainActor private final class Loading {
        var owners:[UUID:Owner] = [:]
        var task:Task<Wire,Error>?
        var active:Bool { owners.values.contains { $0() } }
    }
    private static var hits:[Key:Hit] = [:]
    private static var loading:[Key:Loading] = [:]
    private static let clock = ContinuousClock()

    static func invalidate() {
        hits.removeAll()
        for work in loading.values {
            work.owners.removeAll()
            work.task?.cancel()
        }
        loading.removeAll()
    }
    private static func leave(_ key:Key,_ id:UUID,_ work:Loading) {
        work.owners.removeValue(forKey:id)
        if loading[key] === work,!work.active {
            loading[key] = nil
            work.task?.cancel()
        }
    }
    static func read(_ key:Key,lifetime:TimeInterval,owner:@escaping Owner,
                     run:@escaping @MainActor (@escaping Owner) async throws -> Wire) async throws -> Wire {
        try Task.checkCancellation()
        guard owner() else { throw CancellationError() }
        guard lifetime > 0 else { return try await run(owner) }
        let now = clock.now
        hits = hits.filter { $0.value.expires > now && $0.key.scope == key.scope && $0.key.revision == key.revision }
        if let hit = hits[key] { return hit.result }
        let id = UUID()
        let work:Loading
        let task:Task<Wire,Error>
        if let pending = loading[key],pending.active,let ongoing = pending.task {
            work = pending
            task = ongoing
        } else {
            loading[key]?.task?.cancel()
            work = Loading()
            loading[key] = work
            task = Task { @MainActor [weak work] in
                guard let work,work.active,loading[key] === work else { throw CancellationError() }
                defer { if loading[key] === work { loading[key] = nil } }
                let value = try await run { [weak work] in
                    guard let work else { return false }
                    return loading[key] === work && work.active
                }
                try Task.checkCancellation()
                guard loading[key] === work,work.active else { throw CancellationError() }
                if hits.count >= 12,let first = hits.min(by:{ $0.value.created < $1.value.created }) {
                    hits[first.key] = nil
                }
                let instant = clock.now
                hits[key] = Hit(result:value,expires:instant.advanced(by:.seconds(lifetime)),created:instant)
                return value
            }
            work.task = task
        }
        work.owners[id] = owner
        defer { leave(key,id,work) }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor in leave(key,id,work) }
        }
        try Task.checkCancellation()
        guard owner() else { throw CancellationError() }
        return result
    }
}

struct BpxMediaAccess:Identifiable,Sendable {
    let source:BpxMediaSource
    let scope:HistoryScope
    let installation:UUID
    let enabled:Bool
    let values:[String:String]
    let grants:[String:Set<String>]
    let origin:BpxMediaUpgradePolicy.Origin
    let archives:[BpxMediaUpgradePolicy.Archive]
    var id:String { source.id }

    @MainActor func current(_ library:Library) -> Bool {
        guard enabled,!library.privacy.locked,!library.showLogin,
              scope.accepts(library.historyScope,loggedIn:library.account?.id),
              !UserDefaults.standard.bool(forKey:"privateMode"),
              let rows = try? BpxMediaStore.installed(scope) else { return false }
        return rows.contains { $0.enabled && $0.installation == installation && $0.source.provider == source.provider &&
            $0.values == values && $0.grants == grants && $0.origin == origin && $0.archives == archives }
    }

    // The shelf lookup enters the very same authorized detail action as a tap.
    // No stored hash, playback URL or reconstructable playback record is input.
    @MainActor func detail(_ seed:BpxMediaChannelPolicy.Item,library:Library,
                           owner:@escaping @MainActor () -> Bool) async throws -> Wire {
        guard let mount = source.mounts.first(where:{ $0.slot == "media.detail" }),
              let input = seed.detailInput else { throw Failure("当前来源未提供可用的详情入口") }
        return try await call(mount,input:input,library:library,owner:owner)
    }

    @MainActor func call(_ mount:BpxMediaSource.Mount,input:[String:Any],library:Library,
                         owner:@escaping @MainActor () -> Bool) async throws -> Wire {
        try Task.checkCancellation()
        let revision = BpxMediaStore.revision
        let currentPage:@MainActor () -> Bool = {
            revision == BpxMediaStore.revision && owner() && self.current(library)
        }
        guard currentPage(),source.mounts.contains(mount) else { throw CancellationError() }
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
              let data = try? JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes]),
              data.count <= 65536 else {
            throw Failure("媒体请求参数过大")
        }
        let plan = try BpxMediaSessionPolicy.plan(source:source,mount:mount,values:values,grants:grants)
        let key = BpxMediaSessionPolicy.Key(scope:scope,installation:installation,provider:source.provider,
                                            revision:revision,mount:mount,fields:data)
        let result = try await MediaRequests.read(key,lifetime:plan.lifetime,owner:currentPage) { valid in
            try await ScriptRuntime.mediaSource(self,mount:mount,fields:fields,plan:plan,revision:revision,owner:valid)
        }
        try Task.checkCancellation()
        guard currentPage() else { throw CancellationError() }
        return result
    }
}

@MainActor enum BpxMediaStore {
    nonisolated static let revisionKey = "bpxMediaRevision"
    static var revision:String { UserDefaults.standard.string(forKey:revisionKey) ?? "" }
    private struct Record:Codable {
        let text,provider:String
        let installation:UUID
        let enabled:Bool
        let values:[String:String]?
        let grants:[String:Set<String>]?
        let origin:BpxMediaUpgradePolicy.Origin?
        let archives:[BpxMediaUpgradePolicy.Archive]?
    }
    private static var cache:(scope:HistoryScope,revision:String,rows:[BpxMediaAccess])?
    private static func file(_ scope:HistoryScope) -> String {
        "bpx-media-\(scope.primary)-\(scope.history).json"
    }
    static func installed(_ scope:HistoryScope) throws -> [BpxMediaAccess] {
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
        let revision = Self.revision
        if let cache,cache.scope == scope,cache.revision == revision { return cache.rows }
        let file = file(scope)
        guard FileManager.default.fileExists(atPath:LibraryFiles.folder.appendingPathComponent(file).path) else { return [] }
        guard let list = LibraryFiles.read([Record].self,name:file),list.count <= 24 else {
            throw Failure("无法读取本机视频来源，已停止加载。")
        }
        var seen = Set<String>()
        var installations = Set<UUID>()
        var providers = Set<String>()
        let rows = try list.map { record in
            let source = try BpxMediaSource(record.text)
            let archives = record.archives ?? []
            guard source.provider == record.provider,seen.insert(source.id).inserted,
                  providers.insert(record.provider).inserted,archives.count <= 400,
                  archives.allSatisfy({ $0.matches(source) && providers.insert($0.provider).inserted }),
                  installations.insert(record.installation).inserted,
                  !source.usesHTTP || (record.values != nil && record.grants != nil) else {
                throw Failure("视频来源与授权内容不一致")
            }
            let values = record.values ?? source.form.resolved()
            let grants = record.grants ?? [:]
            guard values == source.form.resolved(values) else { throw Failure("视频来源设置与清单不一致") }
            if source.usesHTTP && (record.enabled || values != source.form.resolved()) {
                guard try source.validatedValues(values) == values else { throw Failure("视频来源地址已变化，请重新配置") }
            }
            try BpxMediaSessionPolicy.validate(grants,source:source,values:values,enabled:record.enabled)
            return BpxMediaAccess(source:source,scope:scope,installation:record.installation,enabled:record.enabled,
                                  values:values,grants:grants,origin:record.origin ?? .unknown,archives:archives)
        }
        cache = (scope,revision,rows)
        return rows
    }
    private static func save(_ rows:[BpxMediaAccess],scope:HistoryScope) throws {
        guard rows.count <= 24 else { throw Failure("视频来源已达 24 项上限") }
        let records = rows.map { Record(text:$0.source.source,provider:$0.source.provider,
                                        installation:$0.installation,enabled:$0.enabled,values:$0.values,grants:$0.grants,
                                        origin:$0.origin,archives:$0.archives) }
        try LibraryFiles.write(records,name:file(scope))
        MediaRequests.invalidate()
        let revision = UUID().uuidString
        cache = (scope,revision,rows)
        UserDefaults.standard.set(revision,forKey:revisionKey)
    }
    static func install(_ source:BpxMediaSource,replacing old:BpxMediaAccess?,scope:HistoryScope,
                        origin:BpxMediaUpgradePolicy.Origin,keepSettings:Bool) throws {
        var rows = try installed(scope)
        var values = source.form.resolved()
        var archives = [BpxMediaUpgradePolicy.Archive]()
        var position:Int?
        if let old {
            guard old.id == source.id,old.scope == scope,
                  let index = rows.firstIndex(where:{ $0.id == old.id && $0.installation == old.installation }) else {
                throw Failure("原来源已变化，请重新审阅")
            }
            let prior = rows[index]
            if keepSettings {
                guard BpxMediaUpgradePolicy.samePackage(prior.source,origin:prior.origin,source,from:origin)
                else { throw Failure("脚本或来源已改变，不能沿用旧设置。") }
                values = try source.validatedValues(prior.values)
            }
            archives = try BpxMediaUpgradePolicy.archives(replacing:prior.source,with:source,
                earlier:prior.archives,shelf:ExternalMediaLibrary.current(scope))
            position = index
        } else {
            guard !keepSettings,!rows.contains(where:{ $0.id == source.id }) else { throw Failure("同名标识已安装，请重新审阅") }
        }
        let row = BpxMediaAccess(source:source,scope:scope,installation:UUID(),
                                 enabled:!source.usesHTTP && (old?.enabled ?? true),
                                 values:values,grants:[:],origin:origin,archives:archives)
        if let position { rows[position] = row } else { rows.append(row) }
        try save(rows,scope:scope)
        if let old,old.source.officialIPTV { try BpxStorage.revoke(installation:old.installation,erase:true) }
    }
    static func configure(_ row:BpxMediaAccess,values:[String:String],grants:[String:Set<String>],revision:String) throws {
        var rows = try installed(row.scope)
        guard revision == Self.revision,
              let index = rows.firstIndex(where:{ $0.id == row.id && $0.installation == row.installation })
        else { throw Failure("来源已变更，请重新打开设置。") }
        let prior = rows[index]
        let normalized = try prior.source.validatedValues(values)
        guard normalized == prior.values || grants.isEmpty else {
            throw Failure("修改来源设置后，请先保存再重新选择授权主机。")
        }
        try BpxMediaSessionPolicy.validate(grants,source:prior.source,values:normalized,enabled:prior.enabled)
        guard normalized != prior.values || grants != prior.grants else { return }
        rows[index] = .init(source:prior.source,scope:prior.scope,installation:UUID(),enabled:prior.enabled,
                            values:normalized,grants:grants,origin:prior.origin,archives:prior.archives)
        try save(rows,scope:prior.scope)
        if prior.source.officialIPTV { try BpxStorage.revoke(installation:prior.installation,erase:true) }
    }
    static func change(_ item:BpxMediaAccess,enabled:Bool?) throws {
        var rows = try installed(item.scope)
        guard let index = rows.firstIndex(where:{ $0.id == item.id && $0.installation == item.installation }) else {
            throw Failure("来源已变更，请重新打开")
        }
        if let enabled {
            // A disabled worker must not become current again on re-enable.
            let values = enabled ? try item.source.validatedValues(item.values) : item.values
            rows[index] = .init(source:item.source,scope:item.scope,installation:UUID(),enabled:enabled,
                                values:values,grants:[:],origin:item.origin,archives:item.archives)
        } else { rows.remove(at:index) }
        try save(rows,scope:item.scope)
        if item.source.officialIPTV { try BpxStorage.revoke(installation:item.installation,erase:true) }
        if enabled == nil {
            try ExternalMediaLibrary.update(item.scope) { shelf in
                shelf.remove(provider:item.source.provider)
                for archive in item.archives { shelf.remove(provider:archive.provider) }
            }
        }
    }
}
