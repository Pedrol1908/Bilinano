// GPL-3.0 · BpxNetworkGuard and the GET subset of OkHttpBpxHttpExecutor (711).
// A script can propose a URL and two representation headers, never a wire request.
import Foundation

enum BpxHTTPPolicy {
    static let maxBytes = 6 * 1024 * 1024
    static let maxWire = maxBytes + 128 * 1024
    static let maxRedirects = 5
    private static var denied:Failure { Failure("此扩展无权访问该 HTTPS 地址。") }
    private static var invalid:Failure { Failure("扩展收到的 HTTP 响应无效或超过 6 MiB。") }
    private static func sensitive(_ input:String) -> Bool {
        // Also cover common auth parameters not used by the playlist format.
        let pattern = #"(?i)(?:^|[?&;/\s])(?:auth|key|secret|client[_-]?secret|csrf(?:_token)?|dedeuserid|session[_-]?id)\s*[:=]|(?:^|[=:,\s])(?:basic|bearer)\s+\S+"#
        var value = input
        for _ in 0..<3 {
            if value.range(of:pattern,options:.regularExpression) != nil { return true }
            guard let decoded = value.removingPercentEncoding,decoded != value else { return false }
            value = decoded
        }
        return true
    }

    struct Access:Sendable,Equatable {
        let domains:Set<String>
        // Both inputs come from the host. Image permission, a script's own
        // request and an empty authorization are never grants to send data.
        init(declared:Set<String>,authorized:Set<String>) throws {
            guard let manifest = try? BpxImagePolicy.domains(Array(declared)),
                  let approved = try? BpxImagePolicy.domains(Array(authorized)),
                  manifest.union(approved).allSatisfy({ BpxMenuPolicy.externalURL("https://" + $0) != nil })
            else { throw BpxHTTPPolicy.denied }
            domains = manifest.intersection(approved)
            guard !domains.isEmpty else { throw BpxHTTPPolicy.denied }
        }
        func target(_ raw:String) throws -> URL {
            // Reuse the native subscription and image validators: literal
            // authority agrees with URLComponents, no IP/userinfo/credentials,
            // no encoded control characters, absolute HTTPS request path.
            guard raw.utf8.count <= 4096,raw == raw.trimmed,!BpxHTTPPolicy.sensitive(raw),
                  let url = IPTVPolicy.subscriptionURL(raw),let host = url.host,
                  domains.contains(host),(url.port ?? 443) == 443 else { throw BpxHTTPPolicy.denied }
            return url
        }
    }
    struct Response:Sendable,Equatable {
        let status:Int
        let body:String
        let headers:[String:String]
        let finalUrl:String
        var ok:Bool { (200...299).contains(status) }
        var fields:[String:Any] {
            ["status":status,"ok":ok,"body":body,"headers":headers,"finalUrl":finalUrl]
        }
    }
    enum Reply:Sendable,Equatable { case response(Response),redirect(URL) }

    // The host selects the mount. Plain http.get never follows redirects.
    // Only a media invocation may submit the GET subset of http.request.
    struct ScriptRequest:Sendable {
        let url:String
        let headers:[String:String]
        let followRedirects:Bool
        init?(_ raw:String,media:Bool) {
            guard raw.utf8.count <= 8192,
                  let fields = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],
                  fields.count == 2,let address = fields["url"] as? String,
                  !address.isEmpty,address.utf8.count <= 4096 else { return nil }
            var values:[String:String]
            if let simple = fields["headers"] as? [String:String] {
                values = simple
                followRedirects = false
            } else {
                guard media,let options = fields["init"] as? [String:Any],
                      options.keys.allSatisfy({ ["method","headers","followRedirects"].contains($0) }),
                      let method = (options["method"] ?? "GET") as? String,method.trimmed.uppercased() == "GET",
                      let proposed = (options["headers"] ?? [String:String]()) as? [String:String] else { return nil }
                values = proposed
                if let rawFlag = options["followRedirects"] {
                    guard let flag = rawFlag as? NSNumber,CFGetTypeID(flag) == CFBooleanGetTypeID() else { return nil }
                    followRedirects = flag.boolValue
                } else { followRedirects = false }
            }
            // IPTV sources can return either M3U or a plain text channel list.
            if media,!values.keys.contains(where:{ $0.lowercased() == "accept" }) { values["Accept"] = "*/*" }
            guard (try? BpxHTTPPolicy.representation(values)) != nil else { return nil }
            url = address
            headers = values
        }
    }

    struct ScriptBudget:Sendable {
        private var calls = 3
        private var bytes:Int
        init(media:Bool) { bytes = BpxHTTPPolicy.maxBytes * (media ? 2 : 1) }
        mutating func begin() -> Bool {
            guard calls > 0,bytes > 0 else { return false }
            calls -= 1
            return true
        }
        mutating func deliver(_ count:Int) -> Bool {
            guard count >= 0,count <= BpxHTTPPolicy.maxBytes,count <= bytes else { bytes = 0; return false }
            bytes -= count
            return true
        }
    }

    private static func representation(_ headers:[String:String]) throws -> (agent:String,accept:String) {
        let badHeader = Failure("扩展只允许不含凭据的 Accept 和 User-Agent 请求头。")
        guard headers.count <= 2 else { throw badHeader }
        var agent = "BiliPai-BPX-iOS/2.0"
        var accept = "application/json"
        var names = Set<String>()
        for (key,value) in headers {
            guard key.utf8.count <= 16,key.utf8.allSatisfy({ $0 < 128 }),
                  names.insert(key.lowercased()).inserted else { throw badHeader }
            switch key.lowercased() {
            case "accept":
                guard value.utf8.count <= 64,["application/json","text/plain","*/*"].contains(value.lowercased())
                else { throw badHeader }
                accept = value.lowercased()
            case "user-agent":
                guard let checked = try? IPTVPolicy.agent(value),!checked.isEmpty,!sensitive(checked) else { throw badHeader }
                agent = checked
            default:throw badHeader
            }
        }
        return (agent,accept)
    }
    static func request(_ url:URL,headers:[String:String],access:Access) throws -> Data {
        guard try access.target(url.absoluteString) == url,let host = url.host,
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { throw denied }
        let (agent,accept) = try representation(headers)
        var path = parts.percentEncodedPath
        if path.isEmpty { path = "/" }
        if let query = parts.percentEncodedQuery { path += "?" + query }
        guard path.hasPrefix("/"),!path.hasPrefix("//"),path.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw denied }
        let lines = ["GET \(path) HTTP/1.1","Host: \(host)","Accept: \(accept)","User-Agent: \(agent)",
                     "Accept-Encoding: identity","Cache-Control: no-store","Connection: close","",""]
        return Data(lines.joined(separator:"\r\n").utf8)
    }

    // Never pass a redirect to a URL loader. Revalidate the literal authority
    // before Foundation can canonicalize an absolute or scheme-relative URL.
    private static func redirect(_ value:String,from origin:URL,access:Access) throws -> URL {
        guard !value.isEmpty,value.utf8.count <= 4096,!value.contains("\\"),
              value.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,!IPTVPolicy.credentials(value)
        else { throw denied }
        if value.lowercased().hasPrefix("https://") { return try access.target(value) }
        if value.hasPrefix("//") { return try access.target("https:" + value) }
        guard let parts = URLComponents(string:value),parts.scheme == nil,parts.host == nil,
              let resolved = URL(string:value,relativeTo:origin)?.absoluteURL else { throw denied }
        return try access.target(resolved.absoluteString)
    }

    static func reply(_ data:Data,from origin:URL,access:Access,followRedirects:Bool = false) throws -> Reply {
        guard try access.target(origin.absoluteString) == origin else { throw denied }
        guard data.count <= maxWire,let split = data.prefix(32772).range(of:Data([13,10,13,10])),
              let head = String(data:data[..<split.lowerBound],encoding:.isoLatin1) else { throw invalid }
        let lines = head.components(separatedBy:"\r\n")
        let status = (lines.first ?? "").split(separator:" ")
        guard lines.first?.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) == true,
              status.count >= 2,["HTTP/1.0","HTTP/1.1"].contains(String(status[0])),
              status[1].utf8.count == 3,let code = Int(status[1]),(200...599).contains(code) else { throw invalid }
        var fields = [String:String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of:":"),colon != line.startIndex,
                  line[..<colon].utf8.allSatisfy({ (33...126).contains($0) }),
                  line.utf8.allSatisfy({ $0 == 9 || $0 >= 32 && $0 != 127 }) else { throw invalid }
            let key = line[..<colon].lowercased()
            guard ["location","content-type","content-length","content-encoding","transfer-encoding"].contains(key)
            else { continue }
            guard fields[key] == nil else { throw invalid }
            fields[key] = String(line[line.index(after:colon)...]).trimmed
        }
        let chunked = fields["transfer-encoding"] != nil
        guard !chunked || (fields["transfer-encoding"]?.lowercased() == "chunked" && fields["content-length"] == nil),
              fields["content-encoding"] == nil || fields["content-encoding"]?.lowercased() == "identity"
        else { throw invalid }
        let payload = data[split.upperBound...]
        if let count = fields["content-length"] {
            guard count.utf8.allSatisfy({ (48...57).contains($0) }),let length = Int(count),
                  code == 304 || length == payload.count else { throw invalid }
        }
        guard (code != 204 && code != 304) || (payload.isEmpty && !chunked) else { throw invalid }
        let bytes = chunked ? (try chunks(payload)) : payload
        guard bytes.count <= maxBytes else { throw invalid }
        if followRedirects,[301,302,303,307,308].contains(code),let location = fields["location"],!location.isEmpty {
            return .redirect(try redirect(location,from:origin,access:access))
        }
        guard let body = String(data:bytes,encoding:.utf8) else { throw invalid }
        // Never expose Set-Cookie, authentication challenges or unvalidated
        // Location values to the worker. Non-2xx replies remain HTTP results.
        let safe = fields.filter { ["content-type","content-length"].contains($0.key) }
        return .response(Response(status:code,body:body,headers:safe,finalUrl:origin.absoluteString))
    }

    private static func chunks(_ data:Data) throws -> Data {
        var result = Data()
        var cursor = data.startIndex
        let crlf = Data([13,10])
        while cursor < data.endIndex {
            try Task.checkCancellation()
            guard let marker = data[cursor...].prefix(130).range(of:crlf),
                  let line = String(data:data[cursor..<marker.lowerBound],encoding:.ascii),
                  let hex = line.components(separatedBy:";").first,!hex.isEmpty,
                  hex.allSatisfy({ $0.isHexDigit }),let size = Int(hex,radix:16),
                  size <= maxBytes-result.count,size <= data.endIndex-marker.upperBound-2 else { throw invalid }
            let stop = marker.upperBound+size
            guard data[stop] == 13,data[stop+1] == 10 else { throw invalid }
            if size == 0 {
                guard stop+2 == data.endIndex else { throw invalid }
                return result
            }
            result.append(data[marker.upperBound..<stop])
            cursor = stop+2
        }
        throw invalid
    }
}
