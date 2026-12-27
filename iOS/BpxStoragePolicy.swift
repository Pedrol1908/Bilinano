// GPL-3.0 · BpxQuickJsEngine.storageGet/Set/Remove/Clear and safeStorageKey
import Foundation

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
