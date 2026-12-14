// GPL-3.0 · FollowGroupOrderRepository, RelationModels
import Foundation

struct FollowGroup: Equatable, Sendable {
    var tagid: Int
    var name: String
    var count: Int
}

enum FollowGroupOrder {
    // followGroupOrderFields: non-empty, all positive, no duplicates, csrf present.
    static func fields(_ ids: [Int], csrf: String) throws -> [String: String] {
        guard !ids.isEmpty,ids.allSatisfy({ $0 > 0 }),Set(ids).count == ids.count else {
            throw Failure("分组顺序无效")
        }
        guard !csrf.trimmed.isEmpty else { throw Failure("请重新登录后操作") }
        return ["tagids": ids.map(String.init).joined(separator: ","), "csrf": csrf]
    }

    // The edited list must be a permutation of what the page loaded.
    static func validate(original: [Int], ordered: [Int]) throws {
        guard original.count == ordered.count,Set(original) == Set(ordered) else {
            throw Failure("分组集合已变化，请重新读取")
        }
    }

    // A group added or removed elsewhere invalidates the order being saved.
    static func validate(current: [Int], original: [Int]) throws {
        guard current.count == original.count,Set(current) == Set(original) else {
            throw Failure("关注分组已新增或删除，请重新读取后排序")
        }
    }

    // fetch: data must exist and carry unique tag ids. Names and counts are optional.
    static func items(_ response: Wire) throws -> [FollowGroup] {
        let node = response["data"]
        guard node.exists else { throw Failure("关注分组数据为空，请重试") }
        let rows = node.list.map { FollowGroup(tagid: $0["tagid"].int, name: $0["name"].text, count: $0["count"].int) }
        guard Set(rows.map(\.tagid)).count == rows.count else { throw Failure("关注分组数据重复，请重新读取") }
        return rows
    }

    static func groups(_ response: Wire) throws -> [Int] { try items(response).map(\.tagid) }

    // The default group has no id and never takes part in ordering.
    static func sortable(_ ids: [Int]) -> [Int] { ids.filter { $0 > 0 } }
}
