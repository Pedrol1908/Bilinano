// GPL-3.0 · BpxIptvPlaylistImporter.kt (711). Native data only, never scripts.
import Foundation

enum IPTVPolicy {
    static let limit = 6 * 1024 * 1024
    static let localBudget = 148 * 1024
    static let cacheBudget = 44_000 * 32
    static let lineLimit = 12
    static let durations = [0,15,60,360]
    static let extensions = ["m3u","m3u8","txt"]
    static let defaultGroup = "默认分组"
    static let defaultName = "未命名频道"

    struct Subscription:Codable,Equatable,Sendable {
        let primary:URL
        let backup:URL?
        let minutes:Int
        let excluded:String
        var urls:[URL] { [primary,backup].compactMap { $0 } }
        var blocked:[String] {
            excluded.components(separatedBy:CharacterSet(charactersIn:",，\r\n"))
                .map { $0.trimmed.lowercased() }.filter { !$0.isEmpty }
        }
        init(primary:String,backup:String = "",minutes:Int = 15,excluded:String = "") throws {
            guard let main = IPTVPolicy.subscriptionURL(primary) else {
                throw Failure("主订阅须为不含凭据的公网 HTTPS 地址。")
            }
            self.primary = main
            if backup.trimmed.isEmpty { self.backup = nil }
            else {
                guard let other = IPTVPolicy.subscriptionURL(backup) else {
                    throw Failure("附加订阅须为不含凭据的公网 HTTPS 地址。")
                }
                self.backup = main == other ? nil : other
            }
            guard IPTVPolicy.durations.contains(minutes),excluded.utf8.count <= 1024 else {
                throw Failure("请选择有效缓存时长，并将屏蔽关键词限制在 1 KiB 内。")
            }
            self.minutes = minutes
            self.excluded = excluded.trimmed
        }
        func fresh(_ updated:Date,now:Date = Date()) -> Bool {
            let age = now.timeIntervalSince(updated)
            return permitsFallback(updated,now:now) && age <= Double(minutes * 60)
        }
        // A stale list can be offered after a failed update, never used to skip an update.
        func permitsFallback(_ updated:Date,now:Date = Date()) -> Bool {
            minutes > 0 && IPTVPolicy.durations.contains(minutes) && now >= updated
        }
        var suggestedName:String {
            let stem = primary.deletingPathExtension().lastPathComponent.trimmed
            let title = stem.count >= 2 && !primary.hasDirectoryPath ? stem : (primary.host ?? "在线订阅")
            return IPTVPolicy.display("直播源 · " + title,fallback:"在线订阅",limit:32)
        }
    }
    static func display(_ value:String,fallback:String,limit:Int) -> String {
        let clean = value.components(separatedBy:.controlCharacters).joined(separator:" ").trimmed
        return String((clean.isEmpty ? fallback : clean).prefix(limit))
    }
    static func credentials(_ input:String) -> Bool {
        let pattern = #"(?i)(?:[?&;/\s]|^)(?:user(?:name)?|cookie|authorization|sessdata|bili_jct|password|passwd|access[_-]?key|api[_-]?key|(?:refresh[_-]?|access[_-]?)?token)\s*[:=]|(?:^|\s)bearer\s+\S+"#
        var value = input
        for _ in 0..<3 {
            guard value.rangeOfCharacter(from:.controlCharacters) == nil,
                  value.range(of:pattern,options:.regularExpression) == nil else { return true }
            guard let decoded = value.removingPercentEncoding,decoded != value else { return false }
            value = decoded
        }
        return true
    }
    static func agent(_ input:String) throws -> String {
        guard input.utf8.count <= 256,input.utf8.allSatisfy({ (32...126).contains($0) }),
              !credentials(input) else { throw Failure("User-Agent 仅支持不含凭据的单行英文字符，最多 256 字节。") }
        return input.trimmed
    }
    static func subscriptionURL(_ input:String) -> URL? {
        let raw = input.trimmed
        guard raw.utf8.count <= 4096,!credentials(raw),let url = BpxMenuPolicy.externalURL(raw),
              let domain = url.host,let allowed = try? BpxImagePolicy.domains([domain]),
              let checked = BpxImagePolicy.url(raw,allowed:allowed),
              BpxImagePolicy.request(checked,allowed:allowed) != nil else { return nil }
        return checked
    }
    static func media(_ input:String) -> URL? {
        guard !input.isEmpty,input.utf8.count <= 4096,input.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              !credentials(input),let url = BpxMenuPolicy.mediaURL(input),url.user == nil,url.password == nil else { return nil }
        return url
    }
    struct Route:Codable,Equatable,Sendable {
        let url:URL
        let tag:String
        func title(_ index:Int) -> String { "线路 \(index+1)" + (tag.isEmpty ? "" : " · " + tag) }
        // Neither a mutable label nor a position is a route identifier. Keep
        // addresses out of the catalog, including when list caching is off.
        var fingerprint:String { ExternalMediaPolicy.key("IPTV",url.absoluteString) }
    }
    struct Channel:Codable,Identifiable,Sendable,Equatable {
        let group,name:String
        var logo:URL?
        var streams:[Route]
        // Favorites survive reordering and new routes. Group names may
        // contain punctuation, including the Android "::" separator.
        var id:String { "\(group.utf8.count):" + group + name }
        var subtitle:String { "\(group) · \(streams.count) 条线路" }
        func preferred(_ choices:[String:String]?) -> Int? {
            guard let saved = choices?[id] else { return nil }
            return streams.firstIndex { $0.fingerprint == saved }
        }
        func entry(source:UUID,provider:String,agent:String,choices:[String:String]?) -> ExternalMediaEntry {
            let routes = streams.enumerated().map { offset,stream in
                ExternalMediaRoute(title:stream.title(offset),url:stream.url,userAgent:agent,
                                   live:true,sourceTitle:stream.tag)
            }
            return ExternalMediaEntry(provider:provider,id:source.uuidString + ":" + id,title:name,
                subtitle:subtitle,live:true,streams:routes,preferred:preferred(choices) ?? 0)
        }
        func matches(_ query:String,group:String?,favorites:Set<String>?) -> Bool {
            (group == nil || group == self.group) && (favorites?.contains(id) ?? true) &&
            (query.isEmpty || name.localizedCaseInsensitiveContains(query) || self.group.localizedCaseInsensitiveContains(query))
        }
    }
    struct Playlist:Codable,Sendable {
        var channels:[Channel] = []
        var invalid = 0
        var excess = 0
        var truncated = 0
        var excluded = 0
        var warnings:[String] = []
        var groups:[String] {
            var seen = Set<String>()
            return channels.compactMap { seen.insert($0.group).inserted ? $0.group : nil }
        }
        var count:Int { channels.reduce(0) { $0 + $1.streams.count } }
        func absentFavorites(_ favorites:Set<String>) -> Int {
            guard !favorites.isEmpty else { return 0 }
            return channels.reduce(favorites.count) { $0 - (favorites.contains($1.id) ? 1 : 0) }
        }
        // When one of the feeds failed, the subset is useful for this visit
        // but must not replace the last complete version on disk.
        var canAutoReplace:Bool { !channels.isEmpty && warnings.isEmpty }
        // Android packs each [groupIndex,name,logo,[URL | [URL,tag]]]
        // with one byte for the comma. Stop at the first over-budget row.
        mutating func fitLocalBudget(_ limit:Int = IPTVPolicy.localBudget) throws {
            var indexes:[String:Int] = [:]
            var used = 2
            for (index,row) in channels.enumerated() {
                if index % 128 == 0 { try Task.checkCancellation() }
                let number = indexes[row.group] ?? indexes.count
                indexes[row.group] = number
                let urls:[Any] = row.streams.map { stream -> Any in
                    if stream.tag.isEmpty { return stream.url.absoluteString }
                    return [stream.url.absoluteString,stream.tag]
                }
                let compact:[Any] = [number,row.name,row.logo?.absoluteString ?? "",urls]
                used += try JSONSerialization.data(withJSONObject:compact,options:[.withoutEscapingSlashes]).count + 1
                if used > limit {
                    truncated += channels.count-index
                    channels.removeSubrange(index...)
                    break
                }
            }
        }
    }
    struct Builder {
        private var indexes:[String:Int] = [:]
        private(set) var result = Playlist()
        private(set) var recognized = 0
        private var blocked:[String] = []
        init(blocked:[String] = []) { self.blocked = blocked }
        private static func attribute(_ key:String,in line:String) -> String {
            guard let start = line.range(of:key + "=\"",options:.caseInsensitive)?.upperBound,
                  let end = line[start...].firstIndex(of:"\"") else { return "" }
            return String(line[start..<end]).trimmed
        }
        private mutating func accept(_ candidate:String,name:String,group:String,logo:URL?) {
            let text = candidate.trimmed
            guard !text.isEmpty else { return }
            let parts = text.split(separator:"$",maxSplits:1,omittingEmptySubsequences:false)
            guard let address = parts.first,let url = IPTVPolicy.media(String(address).trimmed) else {
                result.invalid += 1
                return
            }
            let title = IPTVPolicy.display(name,fallback:IPTVPolicy.defaultName,limit:48)
            let category = IPTVPolicy.display(group,fallback:IPTVPolicy.defaultGroup,limit:32)
            let words = (title + " " + category).lowercased()
            if blocked.contains(where:{ words.contains($0) }) { result.excluded += 1; return }
            recognized += 1
            let row = Channel(group:category,name:title,logo:logo,streams:[])
            let index:Int
            if let known = indexes[row.id] { index = known }
            else {
                index = result.channels.count
                indexes[row.id] = index
                result.channels.append(row)
            }
            if result.channels[index].logo == nil { result.channels[index].logo = logo }
            guard !result.channels[index].streams.contains(where:{ $0.url == url }) else { return }
            guard result.channels[index].streams.count < IPTVPolicy.lineLimit else { result.excess += 1; return }
            let tag = parts.count == 2 ? IPTVPolicy.display(String(parts[1]),fallback:"",limit:16) : ""
            result.channels[index].streams.append(.init(url:url,tag:tag))
        }
        mutating func append(_ input:Data) throws {
            guard input.count <= IPTVPolicy.limit else { throw Failure("直播源超过 6 MiB。") }
            guard var text = String(data:input,encoding:.utf8),!text.contains("\0") else {
                throw Failure("请选择 UTF-8 编码的 M3U、M3U8 或 TXT 文件。")
            }
            if text.first == "\u{feff}" { text.removeFirst() }
            let m3u = text.range(of:"#EXTINF:",options:.caseInsensitive) != nil ||
                text.trimmed.uppercased().hasPrefix("#EXTM3U")
            if m3u,["#EXT-X-TARGETDURATION:","#EXT-X-STREAM-INF:","#EXT-X-MEDIA-SEQUENCE:"].contains(where:{
                text.range(of:$0,options:.caseInsensitive) != nil
            }) {
                throw Failure("这是 HLS 播放清单，请导入包含频道名称和播放地址的列表。")
            }
            var pending:String?
            var group = IPTVPolicy.defaultGroup
            var logo:URL?
            var lineNumber = 0
            var remaining = text[...]
            while !remaining.isEmpty {
                let raw = remaining.prefix { !$0.isNewline }
                remaining = remaining[raw.endIndex...].dropFirst()
                lineNumber += 1
                if lineNumber % 128 == 0 { try Task.checkCancellation() }
                guard raw.utf8.count <= 16384 else {
                    result.invalid += 1
                    if m3u { pending = nil; group = IPTVPolicy.defaultGroup; logo = nil }
                    continue
                }
                let line = String(raw).trimmed
                guard !line.isEmpty else { continue }
                if m3u {
                    if line.prefix(8).uppercased() == "#EXTINF:" {
                        let title = line.lastIndex(of:",").map { String(line[line.index(after:$0)...]).trimmed } ?? ""
                        pending = title.isEmpty ? Self.attribute("tvg-name",in:line) : title
                        group = Self.attribute("group-title",in:line)
                        logo = IPTVPolicy.media(Self.attribute("tvg-logo",in:line))
                    } else if !line.hasPrefix("#") {
                        let path = line.prefix { $0 != "?" && $0 != "$" }
                        let fallback = path.split(separator:"/",omittingEmptySubsequences:false).last.map(String.init) ?? ""
                        accept(line,name:pending ?? fallback,group:group,logo:logo)
                        pending = nil
                        group = IPTVPolicy.defaultGroup
                        logo = nil
                    }
                } else {
                    guard !line.hasPrefix("#"),!line.hasPrefix("//"),
                          let comma = line.firstIndex(of:","),comma != line.startIndex else { continue }
                    let left = String(line[..<comma]).trimmed
                    let right = String(line[line.index(after:comma)...]).trimmed
                    if right.lowercased() == "#genre#" { group = left; continue }
                    for candidate in right.split(separator:"#") {
                        accept(String(candidate),name:left,group:group,logo:nil)
                    }
                }
            }
        }
        func finish(local:Bool) throws -> Playlist {
            var parsed = result
            guard !parsed.channels.isEmpty else { throw Failure("没有可用的公网频道，请检查格式、订阅地址和屏蔽关键词。") }
            if local { try parsed.fitLocalBudget() }
            guard !parsed.channels.isEmpty else { throw Failure("单个频道的数据超过本地直播源容量。") }
            return parsed
        }
    }
}
