// GPL-3.0 · BpxLocalStickerPackImporter, BpxStickerCache, BpxComposerPolicy (703).
import Foundation
import CoreFoundation
#if canImport(zlib)
import zlib
#endif

enum BpxStickerPolicy {
    static let single = 4 * 1024 * 1024
    static let total = 32 * 1024 * 1024
    static let zipLimit = total + 8 * 1024 * 1024
    static let manifestLimit = 192 * 1024
    static let maximum = 60

    static func validID(_ id:String) -> Bool {
        id.range(of:#"^[a-z0-9_]{1,40}\z"#,options:.regularExpression) != nil
    }
    static func file(_ raw:String,pack:String) -> String? {
        let prefix = "bpx-local://" + pack + "/"
        guard validID(pack),raw.hasPrefix(prefix) else { return nil }
        let name = String(raw.dropFirst(prefix.count))
        guard name.range(of:#"^[A-Za-z0-9_-]{1,48}\.(png|jpg|gif|webp)\z"#,
                         options:.regularExpression) != nil else { return nil }
        return name
    }
    static func format(_ data:Data) -> String? {
        guard data.count <= single else { return nil }
        if data.starts(with:[137,80,78,71,13,10,26,10]) { return "png" }
        if data.starts(with:[255,216,255]) { return "jpg" }
        if data.starts(with:"GIF87a".utf8) || data.starts(with:"GIF89a".utf8) { return "gif" }
        if data.starts(with:"RIFF".utf8),data.dropFirst(8).starts(with:"WEBP".utf8) { return "webp" }
        return nil
    }
    static func label(_ name:String,limit:Int) -> String {
        var result = ""
        for ch in name.trimmed {
            guard !ch.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) ||
                (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) }) else { continue }
            if result.utf16.count + String(ch).utf16.count > limit { break }
            result.append(ch)
        }
        return result.trimmed
    }
    static func entryLabel(_ raw:String) -> String? {
        let path = raw.replacingOccurrences(of:"\\",with:"/")
        let components = path.components(separatedBy:"/")
        guard !path.contains(".."),!path.contains(":"),!path.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0 != "__MACOSX" }),
              let last = components.last else { return nil }
        return label((last as NSString).deletingPathExtension,limit:24)
    }

    struct Pack:Identifiable,Sendable {
        let id:String
        let extensionID,title,author:String
        let offline:Bool
        let domains:Set<String>
        let tabs:[BpxComposerPolicy.Tab]
        var count:Int { tabs.reduce(0) { $0 + $1.keys.filter { $0.imageURL != nil }.count } }
        var inputCount:Int { tabs.reduce(0) { $0 + ($1.layout == "stickers" ? 0 : $1.keys.count) } }
        func contains(_ url:URL) -> Bool { tabs.contains { $0.keys.contains { $0.imageURL == url } } }
        func input(tab:String,key:BpxComposerPolicy.Key,variant:String?) -> BpxComposerPolicy.Key? {
            guard !offline,key.action != .script,key.entry == nil,
                  let source = tabs.first(where:{ $0.id == tab }),source.layout != "stickers",
                  source.keys.contains(key) else { return nil }
            if let variant {
                guard key.variants.contains(variant) else { return nil }
                return .init(label:variant,insert:variant)
            }
            // An image-only key must never delete selected text.
            if key.action == .insert && key.insert.isEmpty { return nil }
            return key
        }
    }
    struct Image:Sendable {
        let label,name:String
        let bytes:Data
    }
    static func manifest(_ images:[Image],title:String,id:String) throws -> Data {
        guard validID(id),(1...maximum).contains(images.count) else { throw Failure("压缩包内未找到可用贴纸") }
        let name = label(title,limit:32).or("本地表情包")
        let keys = images.map {
            ["label":$0.label,"hint":$0.label,"imageUrl":"bpx-local://" + id + "/" + $0.name]
        }
        let tab:[String:Any] = ["id":"local_pack","title":label(name,limit:12).or("本地表情包"),
                               "layout":"stickers","columns":4,"keys":keys]
        let mount:[String:Any] = ["slot":"comment.composer","id":"stickers","priority":6]
        let raw:[String:Any] = ["bpxVersion":2,"id":"local.stickers." + id,"name":name,
            "version":"1.0.0","author":["name":"本地导入"],"mounts":[mount],"composer":["tabs":[tab]]]
        return try JSONSerialization.data(withJSONObject:raw)
    }

    // Only a ZIP decoded here may opt in to a generated bpx-local namespace.
    // A selected .json file cannot grant itself access by copying an id.
    private struct Header:Decodable {
        struct Author:Decodable { let name:String }
        struct Mount:Decodable { let slot,id:String; let entry:String? }
        let bpxVersion:Int
        let minAppVersionCode:Int?
        let id,name:String
        let author:Author
        let mounts:[Mount]
    }
    static func pack(_ data:Data,id:String,offline:Bool) throws -> Pack {
        let invalid = Failure("请使用 BPX 1 或 2 的评论贴纸包，至少需要一个图片贴纸标签。")
        guard validID(id),data.count <= manifestLimit,
              let header = try? JSONDecoder().decode(Header.self,from:data),
              (1...2).contains(header.bpxVersion),(1...BpxLocalTrack.hostBuild).contains(header.minAppVersionCode ?? 1),
              header.id.utf8.count <= 64,
              header.id.range(of:#"^[a-z0-9]+(\.[a-z0-9_]+){1,4}\z"#,options:.regularExpression) != nil,
              offline ? header.id == "local.stickers." + id : !header.id.hasPrefix("local.stickers."),
              !header.mounts.isEmpty,header.mounts.allSatisfy({
                  $0.slot == "comment.composer" && !$0.id.trimmed.isEmpty && ($0.entry ?? "").isEmpty
              }),
              let raw = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              raw["script"] == nil,raw["entry"] == nil,raw["code"] == nil,
              let permissions = (raw["permissions"] ?? [String:Any]()) as? [String:Any],
              let names = (permissions["networkDomains"] ?? [String]()) as? [String] else { throw invalid }
        let domains = try BpxImagePolicy.domains(names)
        guard offline == domains.isEmpty else { throw invalid }
        for (key,value) in permissions where key != "networkDomains" {
            if ["events","videoContext"].contains(key),(value as? [String])?.isEmpty == true { continue }
            if ["draftRead","storage","playerControl","clipboardWrite","openExternalLink","externalPlayback"].contains(key),
               let number = value as? NSNumber,CFGetTypeID(number) == CFBooleanGetTypeID(),!number.boolValue { continue }
            throw Failure("贴纸包不能申请草稿、剪贴板、播放器或其他额外权限。")
        }
        let spec = try BpxComposerPolicy.Spec(raw["composer"],priority:6,entry:nil,version:header.bpxVersion,
                                             form:try BpxForm(nil),imageDomains:domains,localPack:offline ? id : nil,
                                             dataOnly:true)
        let title = label(header.name,limit:64),author = label(header.author.name,limit:64)
        guard !title.isEmpty,!author.isEmpty,spec.tabs.contains(where:{ $0.layout == "stickers" }),
              spec.tabs.allSatisfy({ tab in
            if tab.layout != "stickers" {
                // Fixed host operations only. Dynamic settings and executable
                // handlers belong to the separately approved .bpx.js host.
                return !offline && tab.settingsKey == nil && tab.keys.allSatisfy { key in
                    key.action != .script && key.entry == nil &&
                        (key.action != .insert || !key.insert.isEmpty || key.imageURL != nil)
                }
            }
            return tab.keys.allSatisfy {
                $0.imageURL != nil && $0.action == .insert && $0.insert.isEmpty && $0.variants.isEmpty
            }
        }) else { throw invalid }
        let result = Pack(id:id,extensionID:header.id,title:title,author:author,offline:offline,
                        domains:domains,tabs:spec.tabs)
        guard !offline || result.count <= maximum else { throw invalid }
        return result
    }

    private static func unpack(_ source:Data,method:Int,size:Int) -> Data? {
        guard (1...single).contains(size),!source.isEmpty,source.count <= single + 65536 else { return nil }
        if method == 0 { return source.count == size ? source : nil }
        #if canImport(zlib)
        guard method == 8 else { return nil }
        var stream = z_stream()
        guard inflateInit2_(&stream,-15,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        // One extra byte detects an understated central-directory length.
        var bytes = Data(count:size + 1)
        let status:Int32 = source.withUnsafeBytes { (input:UnsafeRawBufferPointer) in
            bytes.withUnsafeMutableBytes { (output:UnsafeMutableRawBufferPointer) in
                stream.next_in = UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = output.bindMemory(to:Bytef.self).baseAddress
                stream.avail_out = uInt(output.count)
                return inflate(&stream,Z_FINISH)
            }
        }
        guard status == Z_STREAM_END,stream.avail_in == 0,Int(stream.total_out) == size else { return nil }
        bytes.removeLast()
        return bytes
        #else
        return nil
        #endif
    }
    // Read bounded ZIP32 records in memory. Neither archive names nor file
    // permissions are used for a filesystem operation. Never extract links.
    static func images(_ zip:Data,accept:(Data) throws -> Bool) throws -> [Image] {
        let invalid = Failure("无法读取 ZIP，请使用未加密的标准 ZIP 压缩包。")
        guard zip.startIndex == 0,(22...zipLimit).contains(zip.count) else { throw invalid }
        func short(_ i:Int) -> Int { Int(zip[i]) | (Int(zip[i+1]) << 8) }
        func long(_ i:Int) -> Int { short(i) | (short(i+2) << 16) }
        let tail = stride(from:zip.count-22,through:max(0,zip.count-65557),by:-1)
        guard let end = tail.first(where:{ long($0) == 0x06054b50 && $0 + 22 + short($0+20) == zip.count }),
              long(end+4) == 0,short(end+8) == short(end+10),(1...4096).contains(short(end+10)),
              long(end+16) + long(end+12) == end else { throw invalid }
        let directory = long(end+16)
        var cursor = directory,used = 0
        var images = [Image]()
        for _ in 0..<short(end+10) {
            try Task.checkCancellation()
            let i = cursor
            guard i+46 <= end,long(i) == 0x02014b50,short(i+34) == 0 else { throw invalid }
            let nameEnd = i + 46 + short(i+28)
            cursor = nameEnd + short(i+30) + short(i+32)
            guard cursor <= end else { throw invalid }
            let mode = short(i+40) & 0xf000
            let size = long(i+24),length = long(i+20),local = long(i+42)
            let method = short(i+10),flags = short(i+8)
            guard mode == 0 || mode == 0x8000,(1...single).contains(size),length > 0,
                  length <= single + 65536,method == 0 || method == 8,(flags & 0x2041) == 0,
                  short(i+28) <= 2048,let label = entryLabel(String(decoding:zip[(i+46)..<nameEnd],as:UTF8.self))
            else { continue }
            guard local + 30 <= directory,long(local) == 0x04034b50,short(local+6) == flags,
                  short(local+8) == method,short(local+26) == short(i+28) else { throw invalid }
            let nameStart = local + 30
            let body = nameStart + short(local+26) + short(local+28)
            guard body + length <= directory,
                  zip[nameStart..<(nameStart+short(local+26))].elementsEqual(zip[(i+46)..<nameEnd]) else { throw invalid }
            guard size <= total - used else { throw Failure("贴纸包解压后超过 32 MiB。") }
            guard let bytes = unpack(zip.subdata(in:body..<(body+length)),method:method,size:size),
                  DownloadArchive.crc(0,bytes) == UInt32(long(i+16)) else { throw invalid }
            used += bytes.count
            guard let ext = format(bytes),try accept(bytes) else { continue }
            let index = images.count + 1
            images.append(.init(label:label.or("表情\(index)"),name:String(format:"s_%02d.",index)+ext,bytes:bytes))
            if images.count == maximum { break }
        }
        guard !images.isEmpty else { throw Failure("没有可用图片。请选择含 PNG、JPEG、GIF 或 WebP 的 ZIP，每张不超过 4 MiB。") }
        return images
    }
}
