// GPL-3.0 · BiliPai LocalDashManifestBuilder, LocalProxyServer and VideoPlayerOverlay.
import Foundation

// One immutable set of routes per cast. Neither the MPD nor any address seen
// by the receiver contains CDN query strings or user-supplied proxy parameters.
struct PlayerCastRelayPolicy:Sendable {
    enum Source:Sendable {
        case dash(PlayerCastRoutePolicy.Pair)
        case single(URL)
    }
    enum Reply:Sendable {
        case local(Data)
        case upstream(URLRequest,Request)
    }
    struct Request:Sendable {
        fileprivate let path:String
        fileprivate let headOnly:Bool
        fileprivate let http11:Bool
        fileprivate let range:ByteRange?
    }
    struct Response:Sendable {
        let head:Data
        let length:Int64?
        let chunked:Bool
        let body:Bool
    }
    private struct Resource:Sendable {
        let url:URL
        let mime:String
    }
    let mediaURL:URL
    let contentType:String
    let receiver:String
    private let authority:String
    private let manifest:Data?
    private let routes:[String:Resource]

    init?(local:String,receiver:String,port:UInt16,source:Source) {
        guard local != receiver,port > 0,
              let here = URL(string:"http://\(local)/"),PlayerDLNAProtocol.isLocal(here,matching:local),
              let there = URL(string:"http://\(receiver)/"),PlayerDLNAProtocol.isLocal(there,matching:receiver)
        else { return nil }
        self.receiver = receiver
        let host = "\(local):\(port)"
        authority = host
        let root = "http://" + host
        // LocalProxyServer: renew the full 16-byte capability for every
        // listener. Its only targets are the immutable resources below.
        var random = SystemRandomNumberGenerator()
        let key = (0..<16).map { _ in
            String(format:"%02x",Int.random(in:0...255,using:&random))
        }.joined()
        let prefix = "/stream/\(key)/"
        switch source {
        case .single(let url):
            let path = prefix + "movie.mp4"
            guard PlayerDLNAProtocol.validMedia(url),let address = URL(string:root + path) else { return nil }
            mediaURL = address
            contentType = "video/mp4"
            manifest = nil
            routes = [path:Resource(url:url,mime:"video/mp4")]
        case .dash(let pair):
            guard PlayerDLNAProtocol.validMedia(pair.video.url),PlayerDLNAProtocol.validMedia(pair.audio.url),
                  let address = URL(string:root + "/dash/\(key).mpd") else { return nil }
            let video = prefix + "video.m4s",audio = prefix + "audio.m4s"
            mediaURL = address
            contentType = "application/dash+xml"
            routes = [video:Resource(url:pair.video.url,mime:"video/mp4"),
                      audio:Resource(url:pair.audio.url,mime:"audio/mp4")]
            manifest = Self.mpd(pair,video:root + video,audio:root + audio)
        }
    }
    func authorizes(_ url:URL,device:PlayerDLNADevice) -> Bool {
        url.absoluteString == mediaURL.absoluteString &&
            PlayerDLNAProtocol.isLocal(device.location,matching:receiver) &&
            PlayerDLNAProtocol.isLocal(device.controlURL,matching:receiver)
    }

    private static func xml(_ string:String) -> String {
        var escaped = ""
        for scalar in string.unicodeScalars where scalar.value >= 32 && scalar.value != 0xfffe && scalar.value != 0xffff {
            switch scalar {
            case "&":escaped += "&amp;"
            case "<":escaped += "&lt;"
            case ">":escaped += "&gt;"
            case "\"":escaped += "&quot;"
            case "'":escaped += "&apos;"
            default:escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
    private static func duration(_ time:Int64) -> String {
        let ms = max(0,time)
        return "PT\(ms/1000)." + String(String(1000 + ms%1000).suffix(3)) + "S"
    }
    private static func adaptation(_ track:PlayerCastRoutePolicy.Track,video:Bool,address:String) -> String {
        let type = video ? "video" : "audio"
        let mime = track.mimeType.isEmpty ? type + "/mp4" : track.mimeType
        var representation = "<Representation id=\"\(track.id)\" bandwidth=\"\(track.bandwidth)\" codecs=\"\(xml(track.codec))\""
        if video {
            if track.width > 0 { representation += " width=\"\(track.width)\"" }
            if track.height > 0 { representation += " height=\"\(track.height)\"" }
            if !track.frameRate.isEmpty { representation += " frameRate=\"\(xml(track.frameRate))\"" }
        }
        representation += ">\n        <BaseURL>\(xml(address))</BaseURL>\n"
        if let index = track.indexRange,!index.isEmpty {
            representation += "        <SegmentBase indexRange=\"\(xml(index))\">\n"
            if let start = track.initialization,!start.isEmpty {
                representation += "          <Initialization range=\"\(xml(start))\"/>\n"
            }
            representation += "        </SegmentBase>\n"
        }
        representation += "      </Representation>"
        return """
            <AdaptationSet contentType="\(type)" mimeType="\(xml(mime))">
              \(representation)
            </AdaptationSet>
        """
    }
    private static func mpd(_ pair:PlayerCastRoutePolicy.Pair,video:String,audio:String) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <MPD xmlns="urn:mpeg:dash:schema:mpd:2011" xmlns:dvb="urn:dvb:dash:dash-extensions:2014-1" type="static" profiles="urn:mpeg:dash:profile:isoff-on-demand:2011" mediaPresentationDuration="\(duration(pair.durationMS))" minBufferTime="\(duration(pair.minBufferTimeMS))">
          <Period>
        \(adaptation(pair.video,video:true,address:video))
        \(adaptation(pair.audio,video:false,address:audio))
          </Period>
        </MPD>

        """
        return Data(xml.utf8)
    }

    private static func decimal<S:StringProtocol>(_ value:S) -> Int64? {
        guard !value.isEmpty,value.utf8.count <= 19,value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int64(value)
    }
    fileprivate enum ByteRange:Sendable {
        case from(Int64,through:Int64?)
        case suffix(Int64)

        init?(_ value:String) {
            guard value.prefix(6).lowercased() == "bytes=" else { return nil }
            let fields = value.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
            guard fields.count == 2 else { return nil }
            if fields[0].isEmpty {
                guard let count = decimal(fields[1]),count > 0 else { return nil }
                self = .suffix(count)
            } else {
                guard let start = decimal(fields[0]) else { return nil }
                if fields[1].isEmpty { self = .from(start,through:nil) }
                else {
                    guard let end = decimal(fields[1]),end >= start else { return nil }
                    self = .from(start,through:end)
                }
            }
        }
        var header:String {
            switch self {
            case .from(let start,let end):return "bytes=\(start)-" + (end.map { String($0) } ?? "")
            case .suffix(let count):return "bytes=-\(count)"
            }
        }
        func bounds(total:Int64) -> ClosedRange<Int64>? {
            guard total > 0 else { return nil }
            switch self {
            case .from(let start,let end):
                guard start < total else { return nil }
                return start...min(total-1,end ?? (total-1))
            case .suffix(let count):return (total-min(total,count))...(total-1)
            }
        }
    }

    // Read one origin-form request. Do not interpret path escapes, absolute
    // URIs, extra messages, request bodies or a receiver's forwarding headers.
    func resolve(_ data:Data,peer:String) -> Reply {
        guard receiver == peer else { return .local(Self.error(403)) }
        guard data.count >= 4,data.count <= 16_384,data.suffix(4) == Data([13,10,13,10]),
              let text = String(data:data.dropLast(4),encoding:.ascii) else { return .local(Self.error(400)) }
        let lines = text.components(separatedBy:"\r\n")
        guard let first = lines.first,lines.count <= 101 else { return .local(Self.error(400)) }
        let fields = first.components(separatedBy:" ")
        guard fields.count == 3,["HTTP/1.0","HTTP/1.1"].contains(fields[2]) else { return .local(Self.error(400)) }
        let method = fields[0],path = fields[1],http11 = fields[2] == "HTTP/1.1"
        guard ["GET","HEAD","OPTIONS"].contains(method) else { return .local(Self.error(405)) }
        var headers:[String:String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of:":"),colon != line.startIndex else { return .local(Self.error(400)) }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after:colon)...]
            guard key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }),
                  value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) }),
                  headers[key] == nil else { return .local(Self.error(400)) }
            headers[key] = value.trimmingCharacters(in:.whitespaces)
        }
        guard (headers["host"] == authority || (!http11 && headers["host"] == nil)),
              headers["transfer-encoding"] == nil,headers["expect"] == nil,
              (headers["content-length"] ?? "0") == "0" else { return .local(Self.error(400)) }
        guard routes[path] != nil || (manifest != nil && path == mediaURL.path) else { return .local(Self.error(404)) }
        if method == "OPTIONS" { return .local(Self.headers(200,length:0)) }
        var range:ByteRange?
        if let raw = headers["range"] {
            guard let valid = ByteRange(raw) else { return .local(Self.error(416)) }
            range = valid
        }
        let request = Request(path:path,headOnly:method == "HEAD",http11:http11,range:range)
        if let manifest,path == mediaURL.path { return .local(serve(manifest,request)) }
        guard let resource = routes[path] else { return .local(Self.error(404)) }
        var get = URLRequest(url:resource.url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        get.httpMethod = method
        get.httpShouldHandleCookies = false
        get.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        get.setValue("https://www.bilibili.com",forHTTPHeaderField:"Referer")
        get.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/91.0.4472.124 Safari/537.36",forHTTPHeaderField:"User-Agent")
        if let range { get.setValue(range.header,forHTTPHeaderField:"Range") }
        return .upstream(get,request)
    }
    private func serve(_ data:Data,_ request:Request) -> Data {
        let total = Int64(data.count)
        if let range = request.range {
            guard let interval = range.bounds(total:total) else {
                return Self.headers(416,length:0,range:"bytes */\(total)")
            }
            let first = interval.lowerBound,last = interval.upperBound
            var result = Self.headers(206,mime:contentType,length:last-first+1,range:"bytes \(first)-\(last)/\(total)",seek:true)
            if !request.headOnly { result.append(data.subdata(in:Int(first)..<Int(last+1))) }
            return result
        }
        var result = Self.headers(200,mime:contentType,length:total,seek:true)
        if !request.headOnly { result.append(data) }
        return result
    }

    // Construct response metadata from typed values. Never pass through
    // redirects, cookies, authentication challenges or diagnostic bodies.
    func response(_ http:HTTPURLResponse,for request:Request) -> Response? {
        guard let resource = routes[request.path],http.url == resource.url else { return nil }
        func field(_ key:String) -> String? {
            http.value(forHTTPHeaderField:key)?.trimmingCharacters(in:.whitespaces)
        }
        let status = http.statusCode
        if status != 200 && status != 206 {
            let code = [400,401,403,404,408,416,429,500,502,503,504].contains(status) ? status : 502
            var range:String?
            if code == 416,let raw = field("Content-Range"),raw.lowercased().hasPrefix("bytes */"),
               let total = Self.decimal(raw.dropFirst(8)) { range = "bytes */\(total)" }
            return Response(head:Self.headers(code,length:0,range:range),length:nil,chunked:false,body:false)
        }
        guard (field("Content-Encoding")?.lowercased() ?? "identity") == "identity" else { return nil }
        var length:Int64?
        if let raw = field("Content-Length") {
            guard let size = Self.decimal(raw) else { return nil }
            length = size
        }
        var range:String?
        if status == 206 {
            guard let asked = request.range,let raw = field("Content-Range"),
                  raw.lowercased().hasPrefix("bytes ") else { return nil }
            let parts = raw.dropFirst(6).split(separator:"/",omittingEmptySubsequences:false)
            guard parts.count == 2,let total = Self.decimal(parts[1]),
                  let allowed = asked.bounds(total:total) else { return nil }
            let numbers = parts[0].split(separator:"-",omittingEmptySubsequences:false)
            guard numbers.count == 2,let first = Self.decimal(numbers[0]),let last = Self.decimal(numbers[1]),
                  first == allowed.lowerBound,last >= first,last <= allowed.upperBound else { return nil }
            let bytes = last-first+1
            guard length == nil || length == bytes else { return nil }
            length = bytes
            range = "bytes \(first)-\(last)/\(total)"
        } else if field("Content-Range") != nil { return nil }
        let received = field("Content-Type")?.components(separatedBy:";").first?.lowercased().trimmingCharacters(in:.whitespaces)
        let mime:String
        switch received {
        case "audio/mp4","video/mp4","application/mp4","audio/iso.segment","video/iso.segment":
            mime = received ?? resource.mime
        case nil,"","binary/octet-stream","application/octet-stream":mime = resource.mime
        default:return nil
        }
        let body = !request.headOnly && length != 0
        let chunked = body && request.http11 && length == nil
        let seek = status == 206 || field("Accept-Ranges")?.lowercased() == "bytes"
        let head = Self.headers(status,mime:mime,length:length,range:range,seek:seek,chunked:chunked)
        return Response(head:head,length:body ? length : nil,chunked:chunked,body:body)
    }
    static func error(_ code:Int) -> Data { headers(code,length:0) }
    private static func headers(_ code:Int,mime:String? = nil,length:Int64?,range:String? = nil,
                                seek:Bool = false,chunked:Bool = false) -> Data {
        let names = [200:"OK",206:"Partial Content",400:"Bad Request",401:"Unauthorized",403:"Forbidden",
                     404:"Not Found",405:"Method Not Allowed",408:"Request Timeout",413:"Content Too Large",
                     416:"Range Not Satisfiable",429:"Too Many Requests",431:"Request Header Fields Too Large",
                     500:"Internal Server Error",502:"Bad Gateway",503:"Service Unavailable",504:"Gateway Timeout"]
        var fields = ["HTTP/1.1 \(code) \(names[code] ?? "Error")","Connection: close","Cache-Control: no-store",
                      "Access-Control-Allow-Origin: *","Access-Control-Allow-Methods: GET, HEAD, OPTIONS",
                      "Access-Control-Allow-Headers: Range, Content-Type, Origin, Accept","Access-Control-Max-Age: 3600"]
        if code == 405 { fields.append("Allow: GET, HEAD, OPTIONS") }
        if let mime { fields.append("Content-Type: \(mime)") }
        if let length { fields.append("Content-Length: \(length)") }
        else if chunked { fields.append("Transfer-Encoding: chunked") }
        if let range { fields.append("Content-Range: \(range)") }
        if seek { fields.append("Accept-Ranges: bytes") }
        return Data((fields.joined(separator:"\r\n") + "\r\n\r\n").utf8)
    }
}
