// GPL-3.0 · AicuModels, AicuRepository and AicuResponsePolicy
import Foundation

struct AicuQuery: Equatable, Sendable {
    enum Category: String, CaseIterable, Sendable {
        case replies = "评论", video = "视频弹幕", live = "直播弹幕"
        var path: String { switch self { case .replies: "getreply"; case .video: "getvideodm"; case .live: "getlivedm" } }
        var key: String { switch self { case .replies: "replies"; case .video: "videodmlist"; case .live: "list" } }
    }
    var uid = ""
    var category: Category = .replies
    var keyword = ""
    var mode = 0
    var dates = false
    var start = Date.now
    var end = Date.now

    static func positive(_ raw: String) -> Int? {
        guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(raw), n > 0 else { return nil }
        return n
    }

    func parameters(page: Int, calendar: Calendar = .current) throws -> [String:String] {
        guard let user = Self.positive(uid.trimmed), (1...Int.max/100).contains(page),
              (0...2).contains(mode) else { throw Failure("请填写有效的数字 UID 和页码") }
        var fields = ["uid":String(user),"pn":String(page),"ps":"100","keyword":keyword.trimmed,"need_count":"true"]
        if category == .replies { fields["mode"] = String(mode) }
        if dates {
            let first = calendar.startOfDay(for:start)
            guard let limit = calendar.date(byAdding:.day, value:1, to:calendar.startOfDay(for:end)), first < limit
            else { throw Failure("结束日期不能早于起始日期") }
            fields["stime"] = String(Int(first.timeIntervalSince1970))
            fields["etime"] = String(Int(limit.timeIntervalSince1970) - 1)
        }
        return fields
    }
}

struct AicuEntry: Identifiable, Sendable {
    let id: String
    let text: String
    let time: Int
    var object = ""
    var type = 0
    var root = ""
    var progress: Int?
    var room = ""
    var host = ""
    var source: Int? { AicuQuery.positive(object) }
    var canOpen: Bool { source != nil && [1,12,17, -1].contains(type) }
}

struct AicuResults: Sendable {
    var rows: [AicuEntry] = []
    let total: Int?
    let ended: Bool
    init(_ data: Wire, category: AicuQuery.Category, page: Int) throws {
        let items = data[category.key]
        guard items.isList else { throw Failure("查询结果格式已变更") }
        let cursor = data["cursor"]
        total = Int(cursor["all_count"].text).flatMap { $0 >= 0 ? $0 : nil }
        let fallback = items.list.isEmpty || total.map { $0 <= page * 100 } == true
        ended = Bool(cursor["is_end"].text) ?? (cursor["is_end"].exists ? cursor["is_end"].yes : fallback)
        for item in items.list where item.valueMap != nil {
            switch category {
            case .replies:
                let id = item["rpid"].text
                rows.append(AicuEntry(id:id, text:item["message"].text, time:item["time"].int,
                                      object:item["dyn"]["oid"].text, type:item["dyn"]["type"].int,
                                      root:item["rank"].int == 1 ? id : item["parent"]["rootid"].text))
            case .video:
                rows.append(AicuEntry(id:item["id"].text, text:item["content"].text, time:item["ctime"].int,
                                      object:item["oid"].text, type:1, progress:Int(item["progress"].text).map { max(0,$0/1000) }))
            case .live:
                let room = item["roominfo"]
                for m in item["danmu"].list where m.valueMap != nil {
                    rows.append(AicuEntry(id:m["id"].text, text:m["text"].text, time:m["ts"].int,
                                          object:room["roomid"].text, type: -1, room:room["roomname"].text, host:room["upname"].text))
                }
            }
        }
    }
}

struct AicuQueue {
    var event = "message"
    var data = ""
    mutating func accept(_ line: String) throws -> (String,String)? {
        if line.isEmpty {
            defer { self = AicuQueue() }
            return (event,data)
        }
        let pair = line.split(separator:":", maxSplits:1, omittingEmptySubsequences:false)
        guard pair.count == 2 else { return nil }
        let value = String(pair[1].dropFirst(pair[1].first == " " ? 1 : 0))
        if pair[0] == "event" { event = value }
        if pair[0] == "data" {
            guard data.utf8.count + value.utf8.count < 65536 else { throw Failure("排队响应过大") }
            data += (data.isEmpty ? "" : "\n") + value
        }
        return nil
    }
}

final class NoExternalRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct AicuLimit: LocalizedError {
    let seconds: Int
    var errorDescription: String? { "查询太频繁，请稍后再试" }
    init(_ header: String?) {
        let value = header?.trimmed ?? ""
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        let delay = Int(value) ?? formatter.date(from:value).map { Int(ceil($0.timeIntervalSinceNow)) } ?? 1
        seconds = min(86400, max(1,delay))
    }
}

enum Aicu {
    private static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        return URLSession(configuration:config, delegate:NoExternalRedirect(), delegateQueue:nil)
    }
    static func request(_ path:String, fields:[String:String] = [:], post:Bool = false) throws -> URLRequest {
        let host = path == "community/trending" ? "online.aicu.cc" : "api.aicu.cc"
        let base = host == "online.aicu.cc" ? "/api/" : "/api/v4/"
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = base + path
        if !fields.isEmpty { parts.percentEncodedQuery = WBI.form(fields) }
        guard let url = parts.url else { throw Failure("查询地址无效") }
        var request = URLRequest(url:url)
        if post { request.httpMethod = "POST"; request.httpBody = Data() }
        if path == "queue/stream" { request.setValue("text/event-stream",forHTTPHeaderField:"Accept") }
        return request
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw Failure("第三方服务响应无效") }
        switch http.statusCode {
        case 200..<300: break
        case 429: throw AicuLimit(http.value(forHTTPHeaderField:"Retry-After"))
        case 403,468: throw Failure("Aicu 需要安全验证，暂时无法查询")
        default: throw Failure("Aicu 服务暂不可用，HTTP \(http.statusCode)")
        }
    }
    static func envelope(_ data: Data) throws -> Wire {
        guard let root = try? Wire(data:data), let code = Int(root["code"].text) else { throw Failure("第三方服务响应无效") }
        switch code {
        case 0: return root["data"]
        case -419: throw Failure("排队凭据已过期，请重新查询")
        case 403,468: throw Failure("Aicu 需要安全验证，暂时无法查询")
        case 429: throw AicuLimit(nil)
        default: throw Failure(String(root["message"].text.prefix(250)).or("查询失败（\(code)）"))
        }
    }
    private static func json(_ session: URLSession, _ request: URLRequest) async throws -> Wire {
        let (stream,response) = try await session.bytes(for:request)
        defer { stream.task.cancel() }
        try validate(response)
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < 8 * 1024 * 1024 else { throw Failure("数据量过大，请缩小查询范围") }
            bytes.append(byte)
        }
        try Task.checkCancellation()
        return try envelope(bytes)
    }
    static func trending() async throws -> [Wire] {
        let http = session()
        defer { http.invalidateAndCancel() }
        let data = try await json(http, request("community/trending",fields:["limit":"10"]))
        var seen = Set<String>()
        return Array(data["hot_searches"].list.filter { row in
            let id = row["uid"].text
            return AicuQuery.positive(id) != nil && !row["display_name"].text.trimmed.isEmpty &&
                !row["avatar"].text.trimmed.isEmpty && row["search_count"].int >= 0 && row["hot_value"].int >= 0 &&
                ["up","down","stable"].contains(row["trend"].text) && seen.insert(id).inserted
        }.prefix(10))
    }
    private static func wait(_ http: URLSession, ticket: String, position: @MainActor (Int?) -> Void) async throws {
        let (bytes,response) = try await http.bytes(for: request("queue/stream",fields:["ticket":ticket]))
        defer { bytes.task.cancel() }
        try validate(response)
        guard response.mimeType == "text/event-stream" else { throw Failure("排队服务没有返回事件流") }
        var sse = AicuQueue()
        var line = Data()
        for try await byte in bytes {
            if byte != 10 {
                guard line.count < 65536 else { throw Failure("排队响应过大") }
                line.append(byte)
                continue
            }
            try Task.checkCancellation()
            if line.last == 13 { line.removeLast() }
            let event = try sse.accept(String(decoding:line,as:UTF8.self))
            line.removeAll(keepingCapacity:true)
            guard let (kind,data) = event else { continue }
            switch kind {
            case "ready": return
            case "position":
                if let row = try? Wire(data:Data(data.utf8)) {
                    await position(max(0, Int(row["ahead"].text) ?? (max(1,row["position"].int)-1)))
                }
            case "expired","error": throw Failure("排队已结束，请重新查询")
            default: break
            }
        }
        throw Failure("排队连接已中断，请重新查询")
    }
    static func search(_ query: AicuQuery, page:Int, position:@MainActor (Int?) -> Void) async throws -> AicuResults {
        var fields = try query.parameters(page:page)
        let http = session()
        var ticket = ""
        var consumed = false
        defer {
            if !consumed, !ticket.isEmpty, var cancel = try? request("queue/cancel",fields:["ticket":ticket],post:true) {
                cancel.timeoutInterval = 5
                http.dataTask(with:cancel).resume()
            }
            http.finishTasksAndInvalidate()
        }
        let queued = try await json(http,request("queue/enqueue",post:true))
        ticket = queued["ticket"].text
        guard !ticket.trimmed.isEmpty, ticket.utf8.count <= 4096 else { ticket = ""; throw Failure("未取得有效排队凭据") }
        if queued["status"].text != "ready" {
            await position(max(1,queued["position"].int) - 1)
            try await wait(http,ticket:ticket,position:position)
        }
        try Task.checkCancellation()
        await position(nil)
        fields["ticket"] = ticket
        let data = try await json(http,request("search/" + query.category.path,fields:fields))
        let results = try AicuResults(data,category:query.category,page:page)
        consumed = true
        return results
    }
}
