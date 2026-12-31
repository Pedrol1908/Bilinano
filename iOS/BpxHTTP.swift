// GPL-3.0 · BpxNetworkGuard.restrict and OkHttpBpxHttpExecutor.request (711).
import Foundation

enum BpxHTTP {
    // The caller owns the lifetime of this task. Cancelling a worker must
    // cancel the task as well, which cancels the in-flight DNS/TLS operation.
    @MainActor static func get(_ raw:String,headers:[String:String] = [:],followRedirects:Bool = false,
                               access:BpxHTTPPolicy.Access,current:@MainActor () -> Bool) async throws -> BpxHTTPPolicy.Response {
        var url = try access.target(raw)
        var activeHeaders = headers
        var visited = Set<URL>()
        for _ in 0...BpxHTTPPolicy.maxRedirects {
            try Task.checkCancellation()
            guard current(),!UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            guard visited.insert(url).inserted else { throw Failure("扩展请求出现循环跳转。") }
            let message = try BpxHTTPPolicy.request(url,headers:activeHeaders,access:access)
            let reply = try await send(url,message:message,access:access,followRedirects:followRedirects)
            try Task.checkCancellation()
            guard current(),!UserDefaults.standard.bool(forKey:"privateMode") else { throw CancellationError() }
            switch reply {
            case .response(let result):return result
            case .redirect(let next):
                if next.host != url.host { activeHeaders = [:] }
                url = next
            }
        }
        throw Failure("扩展请求跳转超过 5 次。")
    }

    private nonisolated static func send(_ url:URL,message:Data,access:BpxHTTPPolicy.Access,
                                         followRedirects:Bool) async throws -> BpxHTTPPolicy.Reply {
        // Each hop resolves once, rejects the entire DNS answer on a blocked
        // address, connects by IP and verifies TLS and the actual remote peer.
        let data:Data
        do { data = try await BpxImageFetch().load(url,request:message,maxWire:BpxHTTPPolicy.maxWire) }
        catch {
            try Task.checkCancellation()
            throw Failure("扩展网络请求失败。")
        }
        try Task.checkCancellation()
        return try BpxHTTPPolicy.reply(data,from:url,access:access,followRedirects:followRedirects)
    }
}
