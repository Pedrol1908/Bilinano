import Foundation

enum BpxImagePolicy {
    static let limit = 30
    static let maxBytes = 2 * 1024 * 1024
    static let maxWire = maxBytes + 128 * 1024

    private static func domain(_ raw:String) -> String? {
        guard !raw.isEmpty,raw.utf8.count <= 253,raw.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        var name = raw.lowercased()
        if name.last == "." { name.removeLast() }
        let labels = name.split(separator:".",omittingEmptySubsequences:false)
        guard labels.count > 1,let suffix = labels.last,suffix.contains(where:{ $0.isLetter }),
              labels.allSatisfy({ part in
                  (1...63).contains(part.count) && part.first != "-" && part.last != "-" &&
                  part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else { return nil }
        let restricted = ["local","localhost","internal","home.arpa","lan"]
        guard !restricted.contains(where:{ name == $0 || name.hasSuffix("." + $0) }) else { return nil }
        return name
    }
    static func domains(_ raw:[String]) throws -> Set<String> {
        guard raw.count <= 64 else { throw Failure("图片域名不能超过 64 个") }
        var names = Set<String>()
        for item in raw {
            guard let name = domain(item) else { throw Failure("图片仅允许精确的公网域名，不能使用通配符、IP 或本地域名") }
            names.insert(name)
        }
        return names
    }
    static func url(_ raw:String,allowed:Set<String>) -> URL? {
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !allowed.isEmpty,text.utf8.count <= 4096,text.lowercased().hasPrefix("https://"),
              text.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              text.rangeOfCharacter(from:.controlCharacters) == nil,
              !text.contains("\\"),!text.contains("#"),
              let decoded = text.removingPercentEncoding,
              decoded.rangeOfCharacter(from:.controlCharacters) == nil,!decoded.contains("\\"),
              var parts = URLComponents(string:text),parts.scheme?.lowercased() == "https",
              parts.user == nil,parts.password == nil,parts.fragment == nil,
              let host = parts.host.flatMap(domain),allowed.contains(host) else { return nil }
        // Compare the literal authority with Foundation's parsed authority.
        // Do not allow encoded delimiters, escaped labels or alternate IP forms.
        let authority = text.dropFirst(8).prefix { $0 != "/" && $0 != "?" }
        let fields = authority.split(separator:":",omittingEmptySubsequences:false)
        guard (1...2).contains(fields.count),domain(String(fields[0])) == host else { return nil }
        if fields.count == 2 {
            guard let port = parts.port,(1...65535).contains(port),String(fields[1]) == String(port) else { return nil }
        } else if parts.port != nil { return nil }
        let credentials = #"(?i)(?:[?&;/]|^)(?:cookie|authorization|sessdata|bili_jct|password|passwd|access[_-]?key|api[_-]?key|(?:refresh[_-]?|access[_-]?)?token)\s*[:=]|(?:^|\s)bearer\s+\S+"#
        guard decoded.range(of:credentials,options:.regularExpression) == nil else { return nil }
        parts.host = host
        parts.scheme = "https"
        guard let result = parts.url,result.host == host,result.user == nil,result.password == nil else { return nil }
        return result
    }

    // Only accept globally routable unicast addresses. Callers reject the
    // entire DNS answer if any entry fails or matches a local interface.
    static func isPublic(_ address:Data) -> Bool {
        let b = Array(address)
        if b.count == 4 {
            let a = b[0],c = b[1]
            if a == 0 || a == 10 || a == 127 || a >= 224 { return false }
            if a == 100 && (64...127).contains(c) || a == 169 && c == 254 ||
                a == 172 && (16...31).contains(c) || a == 192 && c == 168 { return false }
            if a == 192 && ((c == 0 && (b[2] == 0 || b[2] == 2)) || (c == 88 && b[2] == 99)) { return false }
            if a == 198 && (c == 18 || c == 19 || (c == 51 && b[2] == 100)) { return false }
            if a == 203 && c == 0 && b[2] == 113 { return false }
            return true
        }
        // Reject embedded/mapped IPv4, ULA, link-local and transition prefixes.
        guard b.count == 16,(b[0] & 0xe0) == 0x20 else { return false }
        if b[0] == 0x20 && b[1] == 0x02 { return false }
        if b[0] == 0x20 && b[1] == 0x01 &&
            (b[2] < 2 || (b[2] == 0x0d && b[3] == 0xb8)) { return false }
        if b[0] == 0x3f && (b[1] & 0xf0) == 0xf0 { return false }
        return true
    }

    static func request(_ url:URL,allowed:Set<String>) -> Data? {
        guard let target = self.url(url.absoluteString,allowed:allowed),target == url,
              let host = target.host,let components = URLComponents(url:target,resolvingAgainstBaseURL:false)
        else { return nil }
        var path = components.percentEncodedPath
        if path.isEmpty { path = "/" }
        if let query = components.percentEncodedQuery { path += "?" + query }
        guard path.hasPrefix("/"),!path.hasPrefix("//"),
              path.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        let authority = host + (target.port.map { ":" + String($0) } ?? "")
        let lines = ["GET \(path) HTTP/1.1","Host: \(authority)","Accept: image/*","Accept-Encoding: identity",
                     "Cache-Control: no-store","Connection: close","",""]
        return Data(lines.joined(separator:"\r\n").utf8)
    }

    // A single connection, a single final HTTP/1 response and no redirect,
    // challenge, HTTP cache, referer, cookie jar or shared credential store.
    static func imageData(_ response:Data) -> Data? {
        guard response.count <= maxWire,let split = response.range(of:Data([13,10,13,10])),
              split.lowerBound - response.startIndex <= 32768,
              let header = String(data:response[..<split.lowerBound],encoding:.isoLatin1) else { return nil }
        let lines = header.components(separatedBy:"\r\n")
        let status = (lines.first ?? "").split(separator:" ")
        guard status.count >= 2,["HTTP/1.1","HTTP/1.0"].contains(String(status[0])),status[1] == "200" else { return nil }
        var headers:[String:String] = [:]
        for line in lines.dropFirst() {
            guard !line.hasPrefix(" "),!line.hasPrefix("\t"),let colon = line.firstIndex(of:":") else { return nil }
            let name = line[..<colon].lowercased()
            guard ["content-type","content-length","content-encoding","transfer-encoding"].contains(name) else { continue }
            guard headers[name] == nil else { return nil }
            headers[name] = String(line[line.index(after:colon)...]).trimmingCharacters(in:.whitespaces).lowercased()
        }
        let mime = headers["content-type"]?.components(separatedBy:";").first?.trimmingCharacters(in:.whitespaces) ?? ""
        guard ["image/jpeg","image/png","image/webp","image/gif","image/avif","image/heic","image/heif"].contains(mime),
              headers["content-encoding"] == nil || headers["content-encoding"] == "identity" else { return nil }
        let body = response[split.upperBound...]
        if let transfer = headers["transfer-encoding"] {
            guard transfer == "chunked",headers["content-length"] == nil else { return nil }
            var result = Data()
            var cursor = body.startIndex
            let separator = Data([13,10])
            while cursor < body.endIndex {
                guard let end = body[cursor...].range(of:separator),end.lowerBound-cursor <= 128,
                      let line = String(data:body[cursor..<end.lowerBound],encoding:.ascii),
                      let hex = line.components(separatedBy:";").first,!hex.isEmpty,
                      hex.allSatisfy({ $0.isHexDigit }),let length = Int(hex,radix:16),
                      length <= maxBytes-result.count else { return nil }
                cursor = end.upperBound
                guard length <= body.endIndex-cursor-2 else { return nil }
                let next = cursor+length
                guard body[next] == 13,body[next+1] == 10 else { return nil }
                if length == 0 { return next+2 == body.endIndex && !result.isEmpty ? result : nil }
                result.append(body[cursor..<next])
                cursor = next+2
            }
            return nil
        }
        guard !body.isEmpty,body.count <= maxBytes else { return nil }
        if let length = headers["content-length"] {
            guard length.allSatisfy({ $0.isNumber }),Int(length) == body.count else { return nil }
        }
        return Data(body)
    }
}
