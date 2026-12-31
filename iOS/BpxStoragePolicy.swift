// GPL-3.0 · BpxQuickJsEngine.storageGet/Set/Remove/Clear and safeStorageKey
import Foundation
import CryptoKit

enum BpxStoragePolicy {
    static let maxKeys = 128
    static let maxValueBytes = 64 * 1024
    static let maxKeyLength = 96
    static let maxResultBytes = 1_048_576
    // 128 base64 values, 128 removals, ASCII keys and the original 1 MiB result.
    static let envelopeLimit = 12 * 1024 * 1024
    static let maxEncodedBytes = ((maxValueBytes + 2) / 3) * 4

    // Only the durable namespace survives sign-out. A session nonce is always
    // required at commit, even when a person signed into the same account again.
    struct Partition:Hashable,Codable,Sendable {
        let primary:Int
        let installation:UUID
        let scriptID,digest:String
    }
    struct Owner:Equatable,Sendable {
        let partition:Partition
        let scope:HistoryScope
        let revision:String
        let grant:UUID
        let generation:UUID?
        func accepts(_ current:Self,permitted:Bool) -> Bool {
            permitted && scope.primary == partition.primary && current == self
        }
    }

    // iptv-live-template.bpx.js: loadMergedChannels, readStorageCache and
    // writeStorageCache. Share a playlist across mounts only if both have
    // the exact same effective set of subscription hosts.
    struct IPTV:Sendable {
        static let metadata = "iptv_cache_meta_v1"
        static let prefix = "iptv_cache_c_"
        static let chunkSize = 44_000
        static let maxChunks = 32
        let partition:Partition
        private let cacheKey:String
        private let lifetimeMS:Int64

        init?(scope:HistoryScope,installation:UUID,scriptID:String,provider:String,
              domains:Set<String>,settings:[String:Any]) {
            guard let permission = try? BpxHTTPPolicy.Access(declared:domains,authorized:domains),
                  permission.domains == domains,
                  let rawMinutes = (settings["cacheMinutes"] ?? "15") as? String,
                  let minutes = Int(rawMinutes),
                  [15,60,360].contains(minutes),
                  let agent = try? IPTVPolicy.agent(settings["userAgent"] as? String ?? "") else { return nil }
            var urls = [String]()
            for name in ["m3uUrl","backupUrl"] {
                let raw = (settings[name] as? String ?? "").trimmed
                guard !raw.isEmpty else { continue }
                guard (try? permission.target(raw)) != nil else { return nil }
                if !urls.contains(raw) { urls.append(raw) }
            }
            guard !urls.isEmpty else { return nil }
            let exclude = (settings["excludeKeywords"] as? String ?? "")
                .components(separatedBy:CharacterSet(charactersIn:",，\n"))
                .map { $0.trimmed.lowercased() }.filter { !$0.isEmpty }
            cacheKey = urls.joined(separator:"|") + "::" + agent + "::" + exclude.joined(separator:",")
            lifetimeMS = Int64(minutes) * 60_000
            let components = ["iptv-v1",String(scope.history),provider] + domains.sorted()
            let digest = SHA256.hash(data:Data(components.joined(separator:"\n").utf8))
                .map { String(format:"%02x",$0) }.joined()
            partition = Partition(primary:scope.primary,installation:installation,scriptID:scriptID,digest:digest)
        }

        private static func integer(_ value:Any?) -> Int64? {
            guard let number = value as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return Int64(number.stringValue)
        }
        // Only return a complete snapshot. JS slices use UTF-16 code units,
        // while the host's separate 64 KiB storage bound counts UTF-8 bytes.
        func snapshot(_ records:[String:String],now:Int64,old:[String:String] = [:]) -> [String:String]? {
            guard records.count <= Self.maxChunks+1,(try? BpxStoragePolicy.validate(records)) != nil,
                  let text = records[Self.metadata],
                  let meta = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any],
                  meta.count == 3,let key = meta["key"] as? String,key.utf8.elementsEqual(cacheKey.utf8),
                  let timestamp = Self.integer(meta["ts"]),timestamp > 0,timestamp <= now,now-timestamp <= lifetimeMS,
                  let count = Self.integer(meta["chunks"]),count > 0,count <= Int64(Self.maxChunks)
            else { return nil }
            var accepted = [Self.metadata:text]
            var data = Data()
            for index in 0..<Int(count) {
                let name = Self.prefix + String(index)
                guard let part = records[name],!part.isEmpty,part.utf16.count <= Self.chunkSize,
                      index == Int(count)-1 || part.utf16.count == Self.chunkSize else { return nil }
                data.append(contentsOf:part.utf8)
                accepted[name] = part
            }
            // The template leaves old tail chunks untouched when a refreshed
            // list becomes shorter. Drop only these, never accept extra writes.
            for (name,value) in records where accepted[name] == nil {
                guard old[name] == value else { return nil }
            }
            guard let channels = try? JSONSerialization.jsonObject(with:data) as? [[String:Any]],!channels.isEmpty,
                  channels.allSatisfy({ channel in
                      guard let id = channel["i"] as? String,!id.isEmpty,
                            let name = channel["n"] as? String,!name.isEmpty,
                            let routes = channel["u"] as? [[String:Any]],(1...12).contains(routes.count)
                      else { return false }
                      return routes.allSatisfy { ($0["u"] as? String)?.isEmpty == false }
                  }) else { return nil }
            return accepted
        }
        func updated(_ changes:Any?,seed:[String:String],now:Int64) throws -> [String:String]? {
            guard let rows = changes as? [[String]],rows.count <= Self.maxChunks+1,
                  rows.allSatisfy({ row in
                      guard row.count == 2 else { return false }
                      if row[0] == Self.metadata { return true }
                      guard row[0].hasPrefix(Self.prefix),
                            let index = Int(row[0].dropFirst(Self.prefix.count)) else { return false }
                      return (0..<Self.maxChunks).contains(index) && row[0] == Self.prefix + String(index)
                  }) else { throw Failure("直播源缓存包含无效分片。") }
            // A failed storage.set can leave only the first few changes.
            // No new metadata means no published cache, even for a valid prefix.
            guard rows.contains(where:{ $0[0] == Self.metadata }) else { return nil }
            let next = try BpxStoragePolicy.applying(rows,to:seed)
            return snapshot(next,now:now,old:seed)
        }
    }

    static func key(_ raw:String) throws -> String? {
        guard !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        var bytes:[UInt8] = []
        for scalar in raw.unicodeScalars.prefix(maxKeyLength) {
            switch scalar.value {
            case 65...90,97...122,48...57,95,46,45:bytes.append(UInt8(scalar.value))
            default:bytes.append(95)
            }
        }
        let result = String(decoding:bytes,as:UTF8.self)
        guard result != ".",result != ".." else { throw Failure("扩展存储键无效。") }
        return result
    }
    static func validate(_ records:[String:String]) throws {
        guard records.count <= maxKeys else { throw Failure("扩展存储最多允许 128 个键。") }
        for (name,value) in records {
            guard try key(name) == name,value.utf8.count <= maxValueBytes else {
                throw Failure("扩展存储键无效或单条内容超过 64 KiB。")
            }
        }
    }

    // The wire format is an array of [canonicalKey] (delete) or
    // [canonicalKey, base64(UTF8(value))] (set). Values are never executable.
    // A whole transaction is checked before it can replace the existing page.
    static func applying(_ changes:Any?,to records:[String:String]) throws -> [String:String] {
        let invalid = Failure("扩展存储返回了无效变更。")
        try validate(records)
        guard let rows = changes as? [[String]],rows.count <= maxKeys * 2 else { throw invalid }
        var next = records
        var seen = Set<String>()
        for row in rows {
            guard (1...2).contains(row.count),let name = row.first,name.utf8.count <= maxKeyLength,
                  try key(name) == name,seen.insert(name).inserted else { throw invalid }
            if row.count == 1 {
                next.removeValue(forKey:name)
            } else {
                let encoded = row[1]
                guard encoded.utf8.count <= maxEncodedBytes,let data = Data(base64Encoded:encoded),
                      data.count <= maxValueBytes,data.base64EncodedString() == encoded,
                      let text = String(data:data,encoding:.utf8) else { throw invalid }
                next[name] = text
            }
        }
        try validate(next)
        return next
    }
}
