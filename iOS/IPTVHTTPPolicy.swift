// GPL-3.0 · BpxNetworkGuard and BpxIptvPlaylistImporter.loadMergedChannels.
import Foundation

extension IPTVPolicy {
    static let wireLimit = limit + 128 * 1024
    enum Reply { case data(Data),redirect(URL) }

    static func request(_ url:URL,agent:String) throws -> Data {
        guard subscriptionURL(url.absoluteString) == url,let host = url.host,
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false)
        else { throw Failure("订阅地址无效。") }
        var path = parts.percentEncodedPath
        if path.isEmpty { path = "/" }
        if let query = parts.percentEncodedQuery { path += "?" + query }
        let authority = host + (url.port.map { ":" + String($0) } ?? "")
        var lines = ["GET \(path) HTTP/1.1","Host: \(authority)","Accept: */*","Accept-Encoding: identity",
                     "Cache-Control: no-store","Connection: close"]
        let ua = try self.agent(agent)
        if !ua.isEmpty { lines.append("User-Agent: " + ua) }
        return Data((lines + ["",""]).joined(separator:"\r\n").utf8)
    }
    static func reply(_ data:Data,from origin:URL) throws -> Reply {
        let invalid = Failure("订阅响应格式无效或超过 6 MiB。")
        guard data.count <= wireLimit,let end = data.range(of:Data([13,10,13,10])),
              end.lowerBound-data.startIndex <= 32768,
              let header = String(data:data[..<end.lowerBound],encoding:.isoLatin1) else { throw invalid }
        let lines = header.components(separatedBy:"\r\n")
        let status = (lines.first ?? "").split(separator:" ")
        guard status.count >= 2,["HTTP/1.1","HTTP/1.0"].contains(String(status[0])),
              let code = Int(status[1]),(100...599).contains(code) else { throw invalid }
        var fields:[String:String] = [:]
        for line in lines.dropFirst() {
            guard !line.hasPrefix(" "),!line.hasPrefix("\t"),let colon = line.firstIndex(of:":") else { throw invalid }
            let name = line[..<colon].lowercased()
            guard ["location","content-length","transfer-encoding","content-encoding"].contains(name) else { continue }
            guard fields[name] == nil else { throw invalid }
            fields[name] = String(line[line.index(after:colon)...]).trimmed
        }
        if [301,302,303,307,308].contains(code) {
            guard let target = fields["location"],!target.isEmpty,
                  let next = URL(string:target,relativeTo:origin)?.absoluteURL,
                  let safe = subscriptionURL(next.absoluteString),safe.host == origin.host,
                  (safe.port ?? 443) == (origin.port ?? 443),safe != origin
            else { throw Failure("已拦截跨域或不安全的订阅跳转。") }
            return .redirect(safe)
        }
        guard code == 200 else { throw Failure("订阅返回 HTTP \(code)。") }
        guard fields["content-encoding"] == nil || fields["content-encoding"]?.lowercased() == "identity"
        else { throw invalid }
        let body = data[end.upperBound...]
        if let transfer = fields["transfer-encoding"] {
            guard transfer.lowercased() == "chunked",fields["content-length"] == nil else { throw invalid }
            var parsed = Data()
            var cursor = body.startIndex
            while cursor < body.endIndex {
                guard let marker = body[cursor...].prefix(130).range(of:Data([13,10])),
                      let text = String(data:body[cursor..<marker.lowerBound],encoding:.ascii),
                      let hex = text.components(separatedBy:";").first,!hex.isEmpty,
                      hex.allSatisfy({ $0.isHexDigit }),let size = Int(hex,radix:16),
                      size <= limit-parsed.count,size <= body.endIndex-marker.upperBound-2 else { throw invalid }
                let stop = marker.upperBound+size
                guard body[stop] == 13,body[stop+1] == 10 else { throw invalid }
                if size == 0 {
                    guard !parsed.isEmpty,stop+2 == body.endIndex else { throw invalid }
                    return .data(parsed)
                }
                parsed.append(body[marker.upperBound..<stop])
                cursor = stop+2
            }
            throw invalid
        }
        guard !body.isEmpty,body.count <= limit else { throw invalid }
        if let count = fields["content-length"] {
            guard count.allSatisfy({ $0.isNumber }),Int(count) == body.count else { throw invalid }
        }
        return .data(Data(body))
    }
}
