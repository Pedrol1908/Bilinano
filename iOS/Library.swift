// GPL-3.0 · HistoryPlaybackPolicy, VideoNoteModels, WatchLaterRepository,
// DownloadAssetPolicy, OfflineVideoRoutingPolicy and the BiliPai listen queue.
import SwiftUI
import Observation

struct Memo: Codable, Identifiable {
    let id: UUID
    let item: Media
    let second: Int
    var text: String
}

struct SavedVideo: Identifiable, Codable {
    let item: Media
    let separateAudio: Bool
    let bytes: Int64
    var id: String { item.key }
    var folder: URL { LibraryFiles.folder.appendingPathComponent(id) }
    var video: URL { folder.appendingPathComponent("video.mp4") }
    var audio: URL? { separateAudio ? folder.appendingPathComponent("audio.m4a") : nil }
}

enum LibraryFiles {
    static let folder = URL.applicationSupportDirectory.appendingPathComponent("BiliPai", isDirectory: true)
    static func read<T: Decodable>(_ type: T.Type, name: String) -> T? {
        guard let bytes = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }
    static func write<T: Encodable>(_ value: T, name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

private struct Shelf: Codable {
    var history: [Media] = []
    var notes: [Memo] = []
    var queue: [Media] = []
    var terms: [String] = []
}

@MainActor @Observable final class Library {
    let privacy = PrivacySession()
    private(set) var account: Account?
    private(set) var ready = false
    private var shelf = Shelf()
    private var shelfName: String { "library-\(account?.id ?? 0).json" }
    var history: [Media] { shelf.history }
    var notes: [Memo] { shelf.notes }
    var queue: [Media] { shelf.queue }
    var terms: [String] { shelf.terms }
    var tab = 0
    var showLogin = false
    var syncFailure: String?
    var unread = 0
    var posted: [PostReceipt] = []
    func saveReceipt(_ receipt:PostReceipt) {
        guard let me = account, !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        posted = [receipt] + posted.filter { $0.id != receipt.id }.prefix(149)
        try? LibraryFiles.write(posted,name:"comments-\(me.id).json")
    }
    func clearReceipts() {
        guard let me = account else { return }
        posted = []
        try? LibraryFiles.write(posted,name:"comments-\(me.id).json")
    }
    var message: String?
    var stored = LibraryFiles.read([SavedVideo].self, name: "offline.json") ?? []
    private(set) var downloading = Set<String>()
    var later: [Media] = []
    private(set) var changing = Set<String>()
    let listener = Transport()

    func restore() async {
        if ready { return }
        let account = try? await Service.shared.current()
        guard !ready else { return }
        select(account)
    }
    func select(_ user: Account?) {
        privacy.lock()
        listener.stop()
        account = user
        syncFailure = nil
        unread = 0
        posted = user.map { LibraryFiles.read([PostReceipt].self,name:"comments-\($0.id).json") ?? [] } ?? []
        ready = true
        shelf = LibraryFiles.read(Shelf.self, name: shelfName) ?? Shelf()
        later = []
        changing = []
        if user != nil { Task { try? await refreshLater() } }
    }
    func logout() async {
        do { try await Service.shared.logout(); select(nil) }
        catch { message = error.localizedDescription }
    }
    private func save() {
        do { try LibraryFiles.write(shelf, name: shelfName) }
        catch { message = "保存本机记录失败 · \(error.localizedDescription)" }
    }
    func remember(_ term: String) {
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        shelf.terms = [term] + shelf.terms.filter { $0 != term }.prefix(39)
        save()
    }
    func forget(_ term: String? = nil) {
        shelf.terms.removeAll { term == nil || $0 == term }
        save()
    }
    func record(_ item: Media, position: Double, duration: Double) {
        guard item.kind == .video, !item.bv.isEmpty, position.isFinite, position >= 1, duration.isFinite,
              duration > 0, !UserDefaults.standard.bool(forKey: "privateMode") else { return }
        var row = item
        row.progress = Int(min(position,duration))
        row.duration = Int(duration)
        row.viewedAt = Int(Date.now.timeIntervalSince1970)
        shelf.history.removeAll { $0.key == row.key }
        shelf.history.insert(row, at: 0)
        if shelf.history.count > 400 { shelf.history.removeLast() }
        save()
    }
    func savedPosition(_ item: Media) -> Int {
        let local = shelf.history.first { $0.key == item.key || (item.cid == 0 && $0.id == item.id) }
        let duration = local.flatMap { $0.duration > 0 ? $0.duration : nil } ?? item.duration
        return ProgressPolicy.position(server: item.progress, viewedAt: item.viewedAt, local: local?.progress ?? 0, duration: duration)
    }
    func removeHistory(_ item: Media) { shelf.history.removeAll { $0.key == item.key }; save() }
    func clearHistory() { shelf.history = []; save() }
    func addNote(_ text: String, to item: Media, at second: Int) {
        guard !text.trimmed.isEmpty else { return }
        shelf.notes.insert(Memo(id: UUID(), item: item, second: second, text: text.trimmed), at: 0)
        save()
    }
    func deleteNote(_ memo: Memo) { shelf.notes.removeAll { $0.id == memo.id }; save() }
    func enqueue(_ item: Media, play: Bool = false) {
        guard item.kind == .video else { return }
        if !shelf.queue.contains(where: { $0.key == item.key }) { shelf.queue.append(item); save() }
        if play {
            if UserDefaults.standard.object(forKey:"tabListen") as? Bool == false { UserDefaults.standard.set(true,forKey:"tabListen") }
            tab = 3; listen(item)
        }
        else { message = "已加入听视频队列" }
    }
    func removeQueued(_ item: Media) {
        if listener.original?.key == item.key { listener.stop() }
        shelf.queue.removeAll { $0.key == item.key }
        save()
    }
    func listen(_ item: Media) {
        listener.start(item, library: self, audioOnly: true)
    }
    func next(_ offset: Int) {
        guard !queue.isEmpty else { return }
        let i = queue.firstIndex { $0.key == listener.original?.key } ?? -1
        listen(queue[(i + offset + queue.count) % queue.count])
    }
    func refreshLater() async throws {
        guard let id = account?.id else { return }
        let rows = try await Service.shared.later()
        if account?.id == id { later = rows }
    }
    func setLater(_ item: Media, add: Bool) async {
        guard let id = account?.id else { showLogin = true; return }
        guard changing.insert(item.id).inserted else { return }
        defer { changing.remove(item.id) }
        do {
            try await Service.shared.setLater(item, add: add)
            guard account?.id == id else { return }
            later.removeAll { $0.id == item.id }
            if add { later.insert(item, at: 0) }
        } catch is CancellationError {} catch { message = error.localizedDescription }
    }

    func download(_ item: Media) async {
        guard item.cid > 0, item.kind == .video, item.episode == 0,
              !stored.contains(where: { $0.id == item.key }), downloading.insert(item.key).inserted else { return }
        defer { downloading.remove(item.key) }
        let path = LibraryFiles.folder.appendingPathComponent(item.key, isDirectory: true)
        do {
            let quality = UserDefaults.standard.integer(forKey: "quality")
            let media = try await Service.shared.streams(for: item, quality: quality == 0 ? 80 : quality)
            let video = media.select(quality == 0 ? 80 : quality)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            var target = path
            var attrs = URLResourceValues()
            attrs.isExcludedFromBackup = true
            try target.setResourceValues(attrs)
            var count = try await fetch(video.url, to: path.appendingPathComponent("video.mp4"))
            if let audio = media.audio {
                let size = try await fetch(audio, to: path.appendingPathComponent("audio.m4a"))
                count += size
            }
            let saved = SavedVideo(item: item, separateAudio: media.audio != nil, bytes: count)
            try LibraryFiles.write([saved] + stored, name: "offline.json")
            stored.insert(saved, at: 0)
        } catch {
            try? FileManager.default.removeItem(at: path)
            message = "离线缓存失败 · " + error.localizedDescription
        }
    }
    private func fetch(_ url: URL, to target: URL) async throws -> Int64 {
        var request = URLRequest(url: url)
        request.setValue(Service.ua, forHTTPHeaderField: "User-Agent")
        request.setValue(Service.site, forHTTPHeaderField: "Referer")
        let (file, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("text/") != true,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, http.expectedContentLength < 0 || http.expectedContentLength == Int64(size)
        else { throw Failure("资源不完整") }
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: file, to: target)
        return Int64(size)
    }
    func removeDownload(_ entry: SavedVideo) {
        do {
            if FileManager.default.fileExists(atPath: entry.folder.path) { try FileManager.default.removeItem(at: entry.folder) }
            stored.removeAll { $0.id == entry.id }
            try LibraryFiles.write(stored, name: "offline.json")
        } catch { message = error.localizedDescription }
    }
}
