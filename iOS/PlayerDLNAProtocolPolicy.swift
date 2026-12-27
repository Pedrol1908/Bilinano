// GPL-3.0 · BiliPai SsdpCastClient, SsdpDiscovery, SsdpLocalNetworkPolicy,
// SsdpDevicePresentationPolicy and DlnaCastRoutePolicy.
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

struct PlayerDLNADevice:Identifiable,Hashable,Sendable {
    let name:String
    let model:String?
    let location:URL
    let controlURL:URL
    let serviceType:String
    var googleRoute:String? = nil
    // A renderer may advertise several description and service URLs.
    // Keep the UPnP identifier in memory only, never in the route label.
    var rendererID:UUID? = nil
    var id:String { googleRoute.map { "cast:" + $0 } ?? ("ssdp:" + location.absoluteString) }
    func sameRenderer(as other:Self) -> Bool {
        if googleRoute != nil || other.googleRoute != nil { return googleRoute == other.googleRoute }
        return location == other.location || controlURL == other.controlURL ||
            (rendererID != nil && rendererID == other.rendererID)
    }
    // An alias is useful for hiding the same TV in the picker. It is not
    // permission to send a signed media address to a different endpoint.
    func confirms(_ selected:Self) -> Bool {
        googleRoute == nil && self == selected
    }
}

enum PlayerDLNAProtocol {
    struct Advertisement:Sendable {
        let location:URL
        let server:String
        let renderer:Bool
    }
    enum Action:Sendable {
        case setURL(URL,String,String),play,pause,stop,seek(Double),transport,position
        var name:String {
            switch self {
            case .setURL:return "SetAVTransportURI"
            case .play:return "Play"
            case .pause:return "Pause"
            case .stop:return "Stop"
            case .seek:return "Seek"
            case .transport:return "GetTransportInfo"
            case .position:return "GetPositionInfo"
            }
        }
    }
    struct Reply:Sendable {
        var state:String?
        var failed = false
        var duration:Double?
        var position:Double?
        var trackURI:String?
    }
    static let searches:[Data] = ["urn:schemas-upnp-org:device:MediaRenderer:1",
        "urn:schemas-upnp-org:service:AVTransport:1","upnp:rootdevice","ssdp:all"].map { target in
        let lines = ["M-SEARCH * HTTP/1.1","HOST: 239.255.255.250:1900","MAN: \"ssdp:discover\"",
                     "MX: 2","ST: " + target,"",""]
        return Data(lines.joined(separator:"\r\n").utf8)
    }
    static func isLocal(_ url:URL,matching source:String? = nil) -> Bool {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:true),
              let scheme = parts.scheme?.lowercased(),["http","https"].contains(scheme),
              parts.user == nil,parts.password == nil,parts.fragment == nil,
              let host = parts.host,source == nil || source == host,parts.percentEncodedHost == host,
              (1...65535).contains(parts.port ?? 80),url.absoluteString.utf8.count <= 4096 else { return false }
        let fields = host.split(separator:".",omittingEmptySubsequences:false)
        let bytes = fields.compactMap { UInt8($0) }
        guard fields.count == 4,bytes.count == 4,bytes.map({ String($0) }).joined(separator:".") == host else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168) || (bytes[0] == 169 && bytes[1] == 254)
    }
    static func advertisement(_ data:Data,source:String) -> Advertisement? {
        guard data.count <= 4096,let text = String(data:data,encoding:.utf8),!text.contains("\0") else { return nil }
        let lines = text.components(separatedBy:.newlines)
        guard let first = lines.first?.uppercased().split(separator:" "),first.count >= 2 else { return nil }
        var headers = [String:String]()
        for line in lines.dropFirst() {
            guard let split = line.firstIndex(of:":") else { continue }
            let name = line[..<split].trimmingCharacters(in:.whitespaces).lowercased()
            let value = line[line.index(after:split)...].trimmingCharacters(in:.whitespaces)
            if name == "location",headers[name] != nil { return nil }
            headers[name] = value
        }
        let notify = first[0] == "NOTIFY" && ["","ssdp:alive"].contains(headers["nts"]?.lowercased() ?? "")
        guard notify || (first[0].hasPrefix("HTTP/1.") && first[1] == "200"),
              let raw = headers["location"],let location = URL(string:raw),isLocal(location,matching:source) else { return nil }
        let type = (headers["st"] ?? headers["nt"] ?? "").lowercased()
        return Advertisement(location:location,server:String((headers["server"] ?? "").prefix(128)),
            renderer:type.contains(":device:mediarenderer:") || type.contains(":service:avtransport:"))
    }
    static func preferred(_ old:Advertisement?,_ new:Advertisement) -> Advertisement {
        guard let old else { return new }
        return new.renderer && !old.renderer ? new : old
    }

    // Limit device-provided data, disable external entities, and do not use
    // arbitrary descendant text for a renderer's name or its control URL.
    private final class Node {
        var tag:String
        var space:String
        var text = ""
        var children:[Node] = []
        init(_ tag:String,_ space:String) { self.tag = tag.lowercased(); self.space = space }
        func child(_ name:String) -> Node? { children.first { $0.tag == name.lowercased() } }
        func value(_ name:String) -> String? {
            guard let node = child(name),node.children.isEmpty else { return nil }
            let value = node.text.trimmingCharacters(in:.whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        var devices:[Node] {
            let nested = child("devicelist")?.children.filter { $0.tag == "device" } ?? []
            return [self] + nested.flatMap { $0.devices }
        }
    }
    private final class Tree:NSObject,XMLParserDelegate {
        private var stack:[Node] = []
        private var count = 0
        private var root:Node?
        private var length = 0
        func read(_ data:Data) -> Node? {
            guard !data.isEmpty,data.count <= 262144,let xml = String(data:data,encoding:.utf8),
                  !xml.contains("\0"),!xml.uppercased().contains("<!DOCTYPE"),
                  !xml.uppercased().contains("<!ENTITY") else { return nil }
            let parser = XMLParser(data:data)
            parser.delegate = self
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.externalEntityResolvingPolicy = .never
            guard parser.parse(),stack.isEmpty else { return nil }
            return root
        }
        func parser(_ parser:XMLParser,didStartElement name:String,namespaceURI:String?,
                    qualifiedName:String?,attributes:[String:String] = [:]) {
            count += 1
            guard count <= 4096,stack.count < 32 else { parser.abortParsing(); return }
            let node = Node(name,namespaceURI ?? "")
            if let parent = stack.last { parent.children.append(node) }
            else if root == nil { root = node }
            else { parser.abortParsing(); return }
            stack.append(node)
        }
        func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName:String?) {
            guard stack.popLast()?.tag == name.lowercased() else { parser.abortParsing(); return }
        }
        func parser(_ parser:XMLParser,foundCharacters string:String) {
            length += string.utf8.count
            guard length <= 262144 else { parser.abortParsing(); return }
            stack.last?.text.append(string)
        }
        func parser(_ parser:XMLParser,foundCDATA data:Data) {
            self.parser(parser,foundCharacters:String(decoding:data,as:UTF8.self))
        }
    }
    private static func validService(_ raw:String) -> Bool {
        let prefix = "urn:schemas-upnp-org:service:avtransport:"
        guard raw.lowercased().hasPrefix(prefix) else { return false }
        let digits = raw.dropFirst(prefix.count)
        return (1...4).contains(digits.count) && digits.allSatisfy { $0.isASCII && $0.isNumber } && (Int(digits) ?? 0) > 0
    }
    private static func rendererID(_ node:Node) -> UUID? {
        guard let raw = node.value("udn"),raw.prefix(5).lowercased() == "uuid:",
              let id = UUID(uuidString:String(raw.dropFirst(5))),
              id.uuidString != "00000000-0000-0000-0000-000000000000",
              id.uuidString != "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF" else { return nil }
        return id
    }
    static func device(_ data:Data,from ad:Advertisement) -> PlayerDLNADevice? {
        guard isLocal(ad.location),let host = ad.location.host,let doc = Tree().read(data),
              let root = doc.child("device") else { return nil }
        let base:URL
        if let value = doc.value("urlbase") {
            guard let target = URL(string:value,relativeTo:ad.location)?.absoluteURL,isLocal(target,matching:host) else { return nil }
            base = target
        } else { base = ad.location }
        var fallback:PlayerDLNADevice?
        for node in root.devices {
            guard node.children.filter({ $0.tag == "udn" }).count <= 1 else { continue }
            for service in node.child("servicelist")?.children ?? [] where service.tag == "service" {
                guard let type = service.value("servicetype"),validService(type),
                      var raw = service.value("controlurl"),!raw.contains("\\") else { continue }
                if !raw.hasPrefix("/"),!raw.lowercased().hasPrefix("http://"),!raw.lowercased().hasPrefix("https://"),
                   raw.split(separator:"/").first?.contains(":") == true { raw = "./" + raw }
                guard let url = URL(string:raw,relativeTo:base)?.absoluteURL,isLocal(url,matching:host) else { continue }
                let title = node.value("friendlyname") ?? (ad.server.isEmpty ? "DLNA · \(host)" : ad.server)
                let found = PlayerDLNADevice(name:String(title.prefix(128)),model:node.value("modelname").map { String($0.prefix(128)) },
                    location:ad.location,controlURL:url,serviceType:type,rendererID:rendererID(node))
                if node.value("devicetype")?.lowercased().contains("mediarenderer") == true { return found }
                if fallback == nil { fallback = found }
            }
        }
        return fallback
    }

    static func validMedia(_ url:URL) -> Bool {
        guard let parts = URLComponents(url:url,resolvingAgainstBaseURL:false),parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(),parts.user == nil,parts.password == nil,
              parts.fragment == nil,(parts.port ?? 443) == 443,!parts.path.isEmpty,
              url.absoluteString.utf8.count <= 16384,
              ["bilivideo.com","bilivideo.cn","hdslb.com","bilibili.com","akamaized.net"].contains(where:{
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return false }
        let forbidden = ["access_key","mobile_access_key","access_token","sessdata","bili_jct","cookie","refresh_token","authorization"]
        return !(parts.queryItems ?? []).contains { forbidden.contains($0.name.lowercased()) }
    }
    private static func escaped(_ input:String) -> String {
        var value = ""
        for scalar in input.unicodeScalars where scalar.value >= 32 && scalar.value != 0xfffe && scalar.value != 0xffff {
            switch scalar {
            case "&":value += "&amp;"
            case "<":value += "&lt;"
            case ">":value += "&gt;"
            case "\"":value += "&quot;"
            case "'":value += "&apos;"
            default:value.unicodeScalars.append(scalar)
            }
        }
        return value
    }
    static func seconds(_ raw:String?) -> Double? {
        guard let raw,raw.utf8.count < 32 else { return nil }
        let parts = raw.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count == 3,let h = Int(parts[0]),(0...8760).contains(h),
              let m = Int(parts[1]),(0..<60).contains(m),let s = Double(parts[2]),
              s.isFinite,s >= 0,s < 60 else { return nil }
        return Double(h*3600+m*60)+s
    }
    static func request(_ action:Action,device:PlayerDLNADevice,
                        relay:PlayerCastRelayPolicy? = nil) throws -> URLRequest {
        guard isLocal(device.location),isLocal(device.controlURL,matching:device.location.host),
              validService(device.serviceType) else { throw URLError(.badURL) }
        let content:String
        switch action {
        case .setURL(let url,let title,let creator):
            // Local playback accepts exactly the active session's generated
            // manifest/file URL and the selected TV. Never accept arbitrary HTTP URLs.
            let mime:String
            if let relay {
                guard relay.authorizes(url,device:device),["application/dash+xml","video/mp4"].contains(relay.contentType)
                    else { throw URLError(.badURL) }
                mime = relay.contentType
            } else {
                guard validMedia(url) else { throw URLError(.badURL) }
                mime = "video/mp4"
            }
            let uri = escaped(url.absoluteString)
            let metadata = """
            <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">
            <item id="1" parentID="0" restricted="1"><dc:title>\(escaped(String(title.prefix(512))))</dc:title>
            <upnp:class>object.item.videoItem</upnp:class><dc:creator>\(escaped(String(creator.prefix(256))))</dc:creator>
            <res protocolInfo="http-get:*:\(mime):*">\(uri)</res></item></DIDL-Lite>
            """
            content = "<CurrentURI>\(uri)</CurrentURI><CurrentURIMetaData>\(escaped(metadata))</CurrentURIMetaData>"
        case .play:content = "<Speed>1</Speed>"
        case .seek(let time):
            guard time.isFinite,time >= 0,time < 31_539_600 else { throw URLError(.badURL) }
            let whole = Int(time)
            let target = String(format:"%02d:%02d:%02d",whole/3600,whole/60%60,whole%60)
            content = "<Unit>REL_TIME</Unit><Target>\(target)</Target>"
        default:content = ""
        }
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action.name) xmlns:u="\(device.serviceType)"><InstanceID>0</InstanceID>\(content)</u:\(action.name)></s:Body></s:Envelope>
        """
        var request = URLRequest(url:device.controlURL)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"",forHTTPHeaderField:"Content-Type")
        request.setValue("\"\(device.serviceType)#\(action.name)\"",forHTTPHeaderField:"SOAPAction")
        request.httpBody = Data(xml.utf8)
        request.httpShouldHandleCookies = false
        return request
    }
    // SsdpCastClient surfaces a rejected SOAP exchange. Keep only the
    // numeric protocol error, never arbitrary receiver text or the media URI.
    struct Rejection:Error,Equatable,Sendable {
        let code:Int
        func message(for action:Action) -> String {
            let operation:String
            switch action {
            case .setURL:operation = "载入视频"
            case .play:operation = "播放"
            case .pause:operation = "暂停"
            case .stop:operation = "停止"
            case .seek:operation = "定位"
            case .position,.transport:operation = "读取状态"
            }
            return "电视拒绝\(operation)（设备错误 \(code)）"
        }
    }
    static func rejection(_ data:Data) -> Rejection? {
        guard let envelope = Tree().read(data),envelope.tag == "envelope",
              envelope.children.filter({ $0.tag == "body" }).count == 1,
              let body = envelope.child("body"),body.children.count == 1,
              let fault = body.child("fault"),let detail = fault.child("detail"),detail.children.count == 1,
              let error = detail.child("upnperror"),
              error.space.isEmpty || error.space == "urn:schemas-upnp-org:control-1-0",
              error.children.filter({ $0.tag == "errorcode" }).count == 1,
              let raw = error.value("errorCode"),raw.utf8.count == 3,
              raw.utf8.allSatisfy({ (48...57).contains($0) }),let code = Int(raw),code >= 100 else { return nil }
        return Rejection(code:code)
    }
    static func response(_ data:Data,action:Action,device:PlayerDLNADevice) throws -> Reply {
        guard let envelope = Tree().read(data),envelope.tag == "envelope",
              let body = envelope.child("body"),body.children.count == 1,
              let message = body.children.first,message.tag == (action.name + "Response").lowercased(),
              message.space.isEmpty || message.space.caseInsensitiveCompare(device.serviceType) == .orderedSame
              else {
                  if let fault = rejection(data) { throw fault }
                  throw URLError(.cannotParseResponse)
              }
        var reply = Reply()
        switch action {
        case .transport:
            guard message.children.filter({ $0.tag == "currenttransportstate" }).count <= 1,
                  message.children.filter({ $0.tag == "currenttransportstatus" }).count <= 1 else {
                throw URLError(.cannotParseResponse)
            }
            reply.state = message.value("CurrentTransportState")?.uppercased()
            reply.failed = message.value("CurrentTransportStatus")?.uppercased() == "ERROR_OCCURRED"
        case .position:
            // A position and its track must come from one unambiguous reply.
            for field in ["trackuri","trackduration","reltime","abstime"] {
                guard message.children.filter({ $0.tag == field }).count <= 1 else {
                    throw URLError(.cannotParseResponse)
                }
            }
            reply.duration = seconds(message.value("TrackDuration"))
            reply.position = seconds(message.value("RelTime")) ?? seconds(message.value("AbsTime"))
            reply.trackURI = message.value("TrackURI")
        default:break
        }
        return reply
    }
}
