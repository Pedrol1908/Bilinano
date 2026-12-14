// GPL-3.0 · WebDavBackupPolicy, WebDavBackupAutoSchedulePolicy, WebDavBackupService
import Foundation

struct WebDavBackupEntry: Equatable, Sendable {
    let fileName: String
    let sizeBytes: Int
    let lastModified: Double
}

enum WebDavDirectoryAction: Equatable { case exists, create, createOrVerify }

enum WebDav {
    static let defaultRemoteDir = "/BiliPai/backups"
    static let defaultMaxRemote = 7
    static let retentionPresets = [5, 7, 15, 30, 0]
    static let autoIntervalHours = 24
    static let autoFlexHours = 2

    // Only these names are treated as snapshots; everything else is ignored.
    static func isSnapshot(_ name: String) -> Bool {
        guard name.hasPrefix("bilipai-backup-"),name.hasSuffix(".zip") else { return false }
        let middle = name.dropFirst("bilipai-backup-".count).dropLast(".zip".count)
        let parts = middle.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,parts[0].count == 8,parts[1].count == 6 else { return false }
        return parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    // ConfigProfile serializes iOS settings as JSON. Never select an Android
    // backup ZIP for automatic pruning, manual deletion, or settings restore.
    static let legacySettings = "BiliPai-iOS-settings.json"
    private static let settingsPrefix = "bilipai-ios-settings-"
    static func settingsName(_ epochMS: Double) -> String {
        settingsPrefix + String(fileName(epochMS).dropFirst("bilipai-backup-".count).dropLast(4)) + ".json"
    }

    static func isSettingsSnapshot(_ name: String) -> Bool {
        guard name.hasPrefix(settingsPrefix), name.hasSuffix(".json") else { return false }
        let time = name.dropFirst(settingsPrefix.count).dropLast(5)
        return isSnapshot("bilipai-backup-" + String(time) + ".zip")
    }

    // The name is always UTC, whatever the device time zone is.
    static func fileName(_ epochMS: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "bilipai-backup-" + formatter.string(from: Date(timeIntervalSince1970: epochMS / 1000)) + ".zip"
    }

    static func normalizeBase(_ raw: String) -> String {
        let trimmed = raw.trimmed
        if trimmed.isEmpty { return "" }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    // Path segments are rebuilt, so traversal and backslashes never reach the URL.
    static func normalizeRemoteDir(_ raw: String) -> String {
        let parts = raw.trimmed.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).trimmed }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        if parts.isEmpty { return defaultRemoteDir }
        return "/" + parts.joined(separator: "/")
    }

    static func validBase(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmed),let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",url.host != nil else { return false }
        return url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }

    static func collectionURL(_ url: String) -> String {
        let trimmed = url.trimmed
        if trimmed.isEmpty { return trimmed }
        return trimmed.hasSuffix("/") ? trimmed : trimmed + "/"
    }

    static func snapshotURL(base: String, remoteDir: String, fileName name: String) throws -> String {
        guard isSnapshot(name) else { throw Failure("备份文件名无效") }
        return normalizeBase(base) + normalizeRemoteDir(remoteDir) + "/" + name
    }

    static func directoryAction(probe: Int?) -> WebDavDirectoryAction {
        switch probe {
        case 200?,207?: return .exists
        case 404?: return .create
        default: return .createOrVerify
        }
    }

    static func directoryProbeError(probe: Int, url: String) -> String {
        if probe == 401 { return "WebDAV 认证失败(401)，请检查用户名/密码：" + url }
        if probe == 403 { return "WebDAV 无权限访问该目录(403)：" + url }
        return "无法访问 WebDAV 目录：HTTP " + String(probe) + "（" + url + "）"
    }

    static let propfindBody = """
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:">
      <d:prop>
        <d:getlastmodified/>
        <d:getcontentlength/>
      </d:prop>
    </d:propfind>
    """

    // parseWebDavBackupEntries: keep only snapshot names, newest first.
    static func parse(_ xml: String, settingsOnly: Bool = false) -> [WebDavBackupEntry] {
        var seen = Set<String>()
        var entries = [WebDavBackupEntry]()
        for block in blocks(xml) {
            guard let href = tag(block, "href"),let name = fileName(from: decodeXML(href)),
                  (settingsOnly ? isSettingsSnapshot(name) : isSnapshot(name)),seen.insert(name).inserted else { continue }
            let size = Int(tag(block, "getcontentlength")?.trimmed ?? "") ?? 0
            entries.append(WebDavBackupEntry(fileName: name, sizeBytes: size,
                                             lastModified: modified(tag(block, "getlastmodified"), name)))
        }
        return entries.sorted(by: newer)
    }

    static func selectLatest(_ entries: [WebDavBackupEntry]) -> WebDavBackupEntry? {
        entries.sorted(by: newer).first
    }

    static func prune(_ entries: [WebDavBackupEntry], maxRetained: Int) -> [WebDavBackupEntry] {
        if maxRetained <= 0 || entries.count <= maxRetained { return [] }
        return Array(entries.sorted(by: newer).dropFirst(maxRetained))
    }

    static func settingsToPrune(_ entries: [WebDavBackupEntry], maxRetained: Int) -> [WebDavBackupEntry] {
        prune(entries.filter { isSettingsSnapshot($0.fileName) }, maxRetained: maxRetained)
    }

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }

    static func isComplete(base: String, username: String, password: String) -> Bool {
        validBase(base) && !username.trimmed.isEmpty && !password.isEmpty
    }

    static func shouldAutoBackup(enabled: Bool, base: String, username: String, password: String) -> Bool {
        enabled && isComplete(base: base, username: username, password: password)
    }

    private static func newer(_ a: WebDavBackupEntry, _ b: WebDavBackupEntry) -> Bool {
        a.lastModified == b.lastModified ? a.fileName > b.fileName : a.lastModified > b.lastModified
    }

    private static func blocks(_ xml: String) -> [String] {
        groups(xml, "<[^>]*:?response[^>]*>(.*?)</[^>]*:?response>")
    }

    private static func tag(_ block: String, _ name: String) -> String? {
        let value = groups(block, "<[^>]*:?" + name + "[^>]*>(.*?)</[^>]*:?" + name + ">").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value,!value.isEmpty else { return nil }
        return value
    }

    private static func groups(_ text: String, _ pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.dotMatchesLineSeparators, .caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard match.numberOfRanges > 1,let slice = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[slice])
        }
    }

    private static func fileName(from href: String) -> String? {
        let normalized = href.trimmed
        if normalized.hasSuffix("/") { return nil }
        guard let segment = normalized.split(separator: "/", omittingEmptySubsequences: false).last,
              !segment.isEmpty else { return nil }
        return String(segment).removingPercentEncoding ?? String(segment)
    }

    // getlastmodified wins; the timestamp inside the name is the fallback.
    private static func modified(_ raw: String?, _ name: String) -> Double {
        if let raw,!raw.trimmed.isEmpty {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: raw.trimmed) { return date.timeIntervalSince1970 * 1000 }
        }
        let part = isSettingsSnapshot(name)
            ? name.dropFirst(settingsPrefix.count).dropLast(5)
            : name.dropFirst("bilipai-backup-".count).dropLast(4)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        guard let date = formatter.date(from: String(part)) else { return 0 }
        return date.timeIntervalSince1970 * 1000
    }

    private static func decodeXML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
