// GPL-3.0 · translation of danmaku-engine/parser/DanmakuProto.kt and DanmakuParser.kt.
import Foundation

struct Bullet: Sendable, Equatable {
    var start = 0.0
    var mode = 1
    var size = 25
    var color = 0xFFFFFF
    var text = ""
    var bold = false
    var userID = ""
}

private struct Reader {
    var data: Data
    var cursor = 0
    var available: Int { data.count - cursor }
    mutating func integer() throws -> UInt64 {
        var value: UInt64 = 0
        for shift in stride(from: 0, through: 63, by: 7) {
            guard available > 0 else { throw Failure("弹幕数据不完整") }
            let byte = data[data.startIndex + cursor]
            cursor += 1
            if shift == 63 && byte > 1 { throw Failure("弹幕数值过大") }
            value |= UInt64(byte & 127) << shift
            if byte < 128 { return value }
        }
        throw Failure("无效弹幕")
    }
    mutating func block(_ length: Int) throws -> Data {
        guard (0...available).contains(length) else { throw Failure("弹幕长度异常") }
        let begin = data.startIndex + cursor
        cursor += length
        return data[begin..<(begin + length)]
    }
    mutating func field() throws -> (id: Int, value: Int, bytes: Data) {
        let tag = try integer()
        let number = Int(tag >> 3)
        switch tag & 7 {
        case 0: return (number, Int(truncatingIfNeeded: try integer()), Data())
        case 1: _ = try block(8)
        case 2:
            let count = try integer()
            guard count <= UInt64(available) else { throw Failure("弹幕分段超出范围") }
            return (number, 0, try block(Int(count)))
        case 5: _ = try block(4)
        default: throw Failure("未知弹幕字段")
        }
        return (number, 0, Data())
    }
    mutating func entry() throws -> Bullet {
        var b = Bullet()
        while available > 0 {
            let f = try field()
            switch f.id {
            case 2: b.start = Double(f.value) / 1000
            case 3: b.mode = f.value
            case 4: b.size = min(36, max(12, f.value))
            case 5: b.color = f.value & 0xffffff
            case 6: b.userID = String(decoding:f.bytes.prefix(64),as:UTF8.self)
            case 7: b.text = String(decoding: f.bytes.prefix(768), as: UTF8.self)
            default: break
            }
        }
        return b
    }
}

enum Danmaku {
    static func parse(_ bytes: Data) throws -> [Bullet] {
        var reader = Reader(data: bytes)
        var rows: [Bullet] = []
        while reader.available > 0 {
            let f = try reader.field()
            if f.id == 2 && f.value == 1 { return [] }
            if f.id == 1 {
                var nested = Reader(data: f.bytes)
                let item = try nested.entry()
                if (1...5).contains(item.mode), !item.text.isEmpty, item.start >= 0 {
                    rows.append(item)
                }
            }
        }
        return rows.sorted { $0.start < $1.start }
    }
    static func load(cid: Int, segment: Int) async throws -> [Bullet] {
        let bytes = try await Service.shared.segment(cid: cid, number: segment)
        let rules = PaiRules.active(scope:"danmaku")
        return try parse(bytes).compactMap { rules.transform($0) }
    }
}
