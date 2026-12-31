// GPL-3.0 · RelatedVideoFilter, VideoTagFilter, RelatedVideoPublicationGate,
// VideoCatalogRepository and VideoPlaybackViewModel.loadRelatedVideosForRequest.
import Foundation

struct RelatedLookupKey:Hashable,Sendable {
    let scope:HistoryScope
    let bv:String
    // getVideoInfo and getVideoTags must not share the same value or flight.
    var zone:Bool = false
}

struct RelatedTagBatch:Equatable,Sendable {
    let detail:String
    let scope:HistoryScope
    let words:[String]
    let rules:[String]
    let videos:[String]

    init?(detail:String,published:String,scope:HistoryScope,keywords:String,
          rules:[String],source:[Media],active:Bool,unified:ContentFilterPolicy = .disabled) {
        let words = RelatedTagPolicy.keywords(keywords)
        guard active,!detail.isEmpty,detail == published,!source.isEmpty,
              !words.isEmpty || !unified.tagWords.isEmpty || !unified.zoneWords.isEmpty else { return nil }
        self.detail = detail
        self.scope = scope
        self.words = words
        self.rules = rules
        self.videos = source.map(\.key)
    }
}

// Mirrors VideoTagFilter's cancellable request permits. A queued request
// can disappear while both network calls are slow. Once admitted, only its
// owner can return the slot, even if cancellation races that handoff.
struct RelatedTagSlots<Waiter> {
    enum Admission { case started, queued, rejected }
    private var running = Set<UUID>()
    private var waiting:[(id:UUID,waiter:Waiter)] = []

    mutating func enter(_ id:UUID,_ waiter:Waiter) -> Admission {
        guard !running.contains(id),!waiting.contains(where:{ $0.id == id }),
              running.count + waiting.count < RelatedTagPolicy.pendingLimit else { return .rejected }
        if running.count < RelatedTagPolicy.simultaneous {
            running.insert(id)
            return .started
        }
        waiting.append((id,waiter))
        return .queued
    }

    mutating func cancelWaiting(_ id:UUID) -> Waiter? {
        guard let index = waiting.firstIndex(where:{ $0.id == id }) else { return nil }
        return waiting.remove(at:index).waiter
    }

    mutating func leave(_ id:UUID) -> Waiter? {
        guard running.remove(id) != nil,!waiting.isEmpty else { return nil }
        let next = waiting.removeFirst()
        running.insert(next.id)
        return next.waiter
    }
}

struct RelatedTagPolicy {
    static let pendingLimit = 32
    static let simultaneous = 2
    static let interval = 0.25

    static func keywords(_ text:String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy:.newlines).compactMap { line in
            let value = line.trimmed
            return !value.isEmpty && seen.insert(value.lowercased()).inserted ? value : nil
        }
    }

    // Plugin projections may drop or reorder items. Author, dimensions, title and CID
    // must come from the original row. Keep the two parts of the same BV distinct.
    static func originals(_ source:[Media],after transform:([Media]) -> [Media]) -> [Media] {
        let originals = Dictionary(source.map { ($0.key,$0) },uniquingKeysWith:{ first,_ in first })
        return transform(source).compactMap { item in
            guard let row = originals[item.key],row.aid == item.aid else { return nil }
            return row
        }
    }

    static func restricted(_ code:Int) -> Bool {
        [401,403,412,429,-101,-352,-401,-403,-412,-429].contains(code)
    }

    static func retry(_ error:Error) -> Bool {
        if let failure = error as? Failure {
            return !restricted(failure.code) && (failure.code == 0 || (500...599).contains(failure.code))
        }
        guard let code = (error as? URLError)?.code else { return false }
        return [.timedOut,.networkConnectionLost,.cannotConnectToHost,.cannotFindHost,.dnsLookupFailed].contains(code)
    }

    static func tags(_ data:Wire) throws -> [String] {
        guard data.isList else { throw Failure("标签响应格式错误") }
        return data.list.map { $0["tag_name"].text.trimmed }.filter { !$0.isEmpty }
    }
    static func zones(_ data:Wire,bv:String) throws -> [String] {
        guard data.valueMap != nil,data["bvid"].text.isEmpty || data["bvid"].text == bv else {
            throw Failure("视频分区与请求不符")
        }
        return ContentFilterPolicy.zoneNames(tid:data["tid"].int,name:data["tname"].text)
    }

    struct Projection {
        var visible:[Media] = []
        var missing:[RelatedLookupKey] = []
    }

    private struct FailureState {
        let attempts:Int
        let retryAt:TimeInterval
    }
    private var cache = RelatedMemory<[String]>(limit:512,ttl:1800)
    private var failures = RelatedMemory<FailureState>(limit:256,ttl:1200)
    private(set) var blockedUntil:TimeInterval = 0
    private var rateLimits = 0

    mutating func loaded(_ tags:[String],for key:RelatedLookupKey,now:TimeInterval) {
        cache.set(tags,for:key,now:now)
        failures.remove(key)
        if now >= blockedUntil { rateLimits = 0; blockedUntil = 0 }
    }

    mutating func failed(_ key:RelatedLookupKey,code:Int,now:TimeInterval) {
        let count = min(6,(failures.get(key,now:now)?.attempts ?? 0) + 1)
        let wait = min(600,30 * (1 << (count - 1)))
        failures.set(.init(attempts:count,retryAt:now + Double(wait)),for:key,now:now)
        if Self.restricted(code) || (500...599).contains(code) {
            rateLimits = min(4,rateLimits + 1)
            let slow = min(600,120 * (1 << (rateLimits - 1)))
            blockedUntil = max(blockedUntil,now + Double(slow))
        }
    }

    mutating func mayRequest(_ key:RelatedLookupKey,now:TimeInterval) -> Bool {
        guard now >= blockedUntil,key.bv.hasPrefix("BV"),key.bv.utf8.count == 12,
              key.bv.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              cache.get(key,now:now) == nil else { return false }
        return (failures.get(key,now:now)?.retryAt ?? 0) <= now
    }

    // Cache-only reads never enqueue work. Unresolved and failed lookups stay visible.
    mutating func project(_ rows:[Media],scope:HistoryScope,words:[String],
                          now:TimeInterval,prefetch:Bool,unified:ContentFilterPolicy = .disabled) -> Projection {
        guard !words.isEmpty || !unified.tagWords.isEmpty || !unified.zoneWords.isEmpty else {
            return Projection(visible:rows)
        }
        let combined = words + unified.tagWords
        var result = Projection()
        var seen = Set<RelatedLookupKey>()
        for row in rows {
            // The inline related-tag editor has always been independent of
            // the plugin, including user choices for already-followed authors.
            let exempt = unified.exemptFromTags(row)
            let applicable = exempt ? words : combined
            let tagKey = RelatedLookupKey(scope:scope,bv:row.bv)
            let zoneKey = RelatedLookupKey(scope:scope,bv:row.bv,zone:true)
            let requireZone = !exempt && !unified.zoneWords.isEmpty && ContentFilterPolicy.zoneNames(row).isEmpty
            let tags = applicable.isEmpty ? nil : cache.get(tagKey,now:now)
            if let tags,applicable.contains(where:{ word in tags.contains { $0.localizedCaseInsensitiveContains(word) } }) {
                continue
            }
            let zones = requireZone ? cache.get(zoneKey,now:now) : nil
            if let zones,unified.blocksZone(zones) { continue }
            if prefetch {
                if !applicable.isEmpty,tags == nil,result.missing.count < Self.pendingLimit,
                   seen.insert(tagKey).inserted,mayRequest(tagKey,now:now) {
                    result.missing.append(tagKey)
                }
                if requireZone,zones == nil,result.missing.count < Self.pendingLimit,
                   seen.insert(zoneKey).inserted,mayRequest(zoneKey,now:now) {
                    result.missing.append(zoneKey)
                }
            }
            result.visible.append(row)
        }
        return result
    }
}

struct RelatedMemory<Value> {
    let limit:Int
    let ttl:TimeInterval
    private var order:[RelatedLookupKey] = []
    private var values:[RelatedLookupKey:(Value,TimeInterval)] = [:]

    init(limit:Int,ttl:TimeInterval) {
        self.limit = max(1,limit)
        self.ttl = ttl
    }
    mutating func get(_ key:RelatedLookupKey,now:TimeInterval) -> Value? {
        guard let (value,expires) = values[key] else { return nil }
        guard expires > now else { remove(key); return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }
    mutating func remove(_ key:RelatedLookupKey) {
        order.removeAll { $0 == key }
        values[key] = nil
    }
    mutating func set(_ value:Value,for key:RelatedLookupKey,now:TimeInterval) {
        remove(key)
        order.append(key)
        values[key] = (value,now + ttl)
        if order.count > limit { values[order.removeFirst()] = nil }
    }
}
