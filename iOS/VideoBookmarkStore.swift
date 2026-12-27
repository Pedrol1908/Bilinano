import Foundation
import Darwin
import UIKit

// Native bookmarks have their own namespace. Neither imported scripts nor
// a secondary history account can read or replace the primary account's notes.
@MainActor enum VideoBookmarkStore {
    typealias P = VideoBookmarkPolicy
    static let changed = Notification.Name("BiliPai.VideoBookmarks.changed")

    struct Snapshot:Sendable {
        let record:P.Record?
        let index:[P.IndexEntry]
        let revision:UUID?
        var edition = P.Edition()
    }
    // Keep each account's reads and changes in request order even across
    // suspensions. No task waiting for a slot may touch the archive until
    // its original account and presentation are checked again.
    private static var waiting:[Int:[CheckedContinuation<Void,Never>]] = [:]
    private static var editors:[Int:P.Editors] = [:]
    private static let disk = VideoBookmarkArchive()
    static func isCurrent(_ edition:P.Edition,bvid:String,scope:HistoryScope) -> Bool {
        editors[scope.primary]?.owns(edition,for:bvid) == true
    }
    static func isCurrent(_ revision:UUID,scope:HistoryScope) -> Bool {
        editors[scope.primary]?.archive == revision
    }
    private static func enter(_ primary:Int) async throws {
        try Task.checkCancellation()
        guard let queue = waiting[primary] else { waiting[primary] = []; return }
        guard queue.count < 32 else { throw Failure("书签操作较多，请稍后再试") }
        await withCheckedContinuation { (slot:CheckedContinuation<Void,Never>) in
            waiting[primary,default:[]].append(slot)
        }
    }
    private static func leave(_ primary:Int) {
        guard var queue = waiting[primary],!queue.isEmpty else { waiting[primary] = nil; return }
        let next = queue.removeFirst()
        waiting[primary] = queue
        next.resume()
    }
    private static func allowed(_ scope:HistoryScope,_ library:Library) -> Bool {
        UIApplication.shared.applicationState == .active &&
            library.ready && !library.showLogin && !library.privacy.locked &&
            UserDefaults.standard.bool(forKey:"bookmarks.enabled") &&
            !UserDefaults.standard.bool(forKey:"privateMode") &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private static func requireAccess(_ bvid:String,_ scope:HistoryScope,_ library:Library,_ grant:P.Authorization,
                                      _ current:@MainActor () -> Bool) throws {
        try Task.checkCancellation()
        guard grant.allows(.live),allowed(scope,library),current() else { throw CancellationError() }
        guard CacheJob.validBV(bvid) else { throw Failure("无法识别当前视频的 BV 号") }
    }
    static func read(_ bvid:String,scope:HistoryScope,library:Library,
                     current:@MainActor () -> Bool) async throws -> Snapshot {
        let grant = P.Authorization.live
        try await enter(scope.primary)
        defer { leave(scope.primary) }
        try requireAccess(bvid,scope,library,grant,current)
        var snapshot = try await disk.read(bvid,scope:scope)
        try requireAccess(bvid,scope,library,grant,current)
        snapshot.edition = editors[scope.primary,default:P.Editors()].open(bvid,at:snapshot.revision)
        return snapshot
    }
    static func save(_ change:P.Change,editing:P.Edition? = nil,scope:HistoryScope,library:Library,
                     current:@MainActor () -> Bool) async throws -> (snapshot:Snapshot,notice:String?) {
        let grant = P.Authorization.live
        try await enter(scope.primary)
        defer { leave(scope.primary) }
        try requireAccess(change.bvid,scope,library,grant,current)
        let approved = try editors[scope.primary,default:P.Editors()].authorize(change,editing:editing)
        let pending = try await disk.stage(approved,scope:scope)
        // The heavy read, JSON validation, encoding and protected-file write
        // have finished off the main actor. Only the atomic directory entry
        // swap is synchronous with the final privacy and ownership checks.
        do {
            try requireAccess(change.bvid,scope,library,grant,current)
            let result = pending.file.withUnsafeFileSystemRepresentation { from in
                pending.destination.withUnsafeFileSystemRepresentation { to -> Int32 in
                    guard let from,let to else { return -1 }
                    return Darwin.rename(from,to)
                }
            }
            guard result == 0 else { throw Failure("书签保存失败，原有书签未被替换") }
        } catch {
            await disk.discard(pending)
            throw error
        }
        // A cancelled or failed rename must never invalidate a live draft.
        // No other read or save for this primary can pass enter() yet.
        var snapshot = pending.snapshot
        snapshot.edition = editors[scope.primary,default:P.Editors()].committed(
            change.bvid,from:pending.previous,to:pending.revision)
        let revision = pending.revision
        DispatchQueue.main.async { [weak library] in
            guard let library,grant.allows(.live),allowed(scope,library) else { return }
            NotificationCenter.default.post(name:changed,object:NSNumber(value:scope.primary),
                                            userInfo:["revision":revision])
        }
        return (snapshot,pending.notice)
    }
}

private actor VideoBookmarkArchive {
    typealias P = VideoBookmarkPolicy
    typealias Snapshot = VideoBookmarkStore.Snapshot
    struct Pending:Sendable {
        let file,destination:URL
        let snapshot:Snapshot
        let previous:UUID?
        let revision:UUID
        let notice:String?
    }
    // One property list commits the video records and the index together.
    // Individual values retain the cookbook's UTF-8 JSON storage boundaries.
    // Do not rebuild the record dictionary from the capped recent index.
    private struct Page:Codable {
        let schema:Int
        let primary:Int
        let revision:UUID
        let records:[String:Data]
        let recent:Data
    }
    private struct Loaded {
        let snapshot:Snapshot
        let records:[String:Data]
    }
    private let maxValue = BpxStoragePolicy.maxValueBytes
    private let maxVideos = BpxStoragePolicy.maxKeys - 1 // reserve index_v1
    private let maxPage = BpxStoragePolicy.maxKeys * (BpxStoragePolicy.maxValueBytes + 512) + 4096
    private let folder = LibraryFiles.folder.appendingPathComponent("VideoBookmarks",isDirectory:true)
    private func location(_ scope:HistoryScope) -> URL {
        folder.appendingPathComponent("primary-\(scope.primary).plist",isDirectory:false)
    }
    private func staging(_ primary:Int) -> URL {
        folder.appendingPathComponent(".pending-primary-\(primary).tmp",isDirectory:false)
    }
    private var unreadable:Failure {
        Failure("无法完整读取本机书签，请解锁设备后重试。原有书签未被覆盖。")
    }
    private func checkFolder() throws {
        let state = try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard state.isDirectory == true,state.isSymbolicLink != true else { throw unreadable }
    }
    private func load(_ bvid:String,scope:HistoryScope) throws -> Loaded {
        try Task.checkCancellation()
        let url = location(scope)
        // Only an absent file means a fresh page. In particular, a locked
        // device, an unsupported schema or a corrupt entry is not a reset.
        let size:Int
        do {
            try checkFolder()
            // A kill between prepare and rename may leave an unpublished
            // protected file. No other operation for this primary can be in
            // progress here. Never promote a previous session's draft.
            let pending = staging(scope.primary)
            if let info = try? pending.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
               info.isRegularFile == true,info.isSymbolicLink != true {
                try? FileManager.default.removeItem(at:pending)
            }
            let attributes = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attributes.isRegularFile == true,attributes.isSymbolicLink != true,
                  let length = attributes.fileSize,(1...maxPage).contains(length) else { throw unreadable }
            size = length
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Loaded(snapshot:Snapshot(record:nil,index:[],revision:nil),records:[:])
        } catch { throw unreadable }

        do {
            let data = try Data(contentsOf:url,options:.mappedIfSafe)
            guard data.count == size else { throw unreadable }
            let page = try PropertyListDecoder().decode(Page.self,from:data)
            guard page.schema == 1,page.primary == scope.primary,page.records.count <= maxVideos,
                  page.recent.count <= maxValue else { throw unreadable }
            let decoder = JSONDecoder()
            let index = try decoder.decode([P.IndexEntry].self,from:page.recent)
            guard index.count <= 60 else { throw unreadable }
            var indexed:[String:P.IndexEntry] = [:]
            for entry in index {
                guard indexed[entry.bvid] == nil,page.records[entry.bvid] != nil else { throw unreadable }
                indexed[entry.bvid] = entry
            }
            var current:P.Record?
            for (key,bytes) in page.records {
                try Task.checkCancellation()
                guard CacheJob.validBV(key),bytes.count <= maxValue else { throw unreadable }
                let record = try decoder.decode(P.Record.self,from:bytes)
                guard record.bvid == key,(1...50).contains(record.items.count) else { throw unreadable }
                if let entry = indexed[key] {
                    guard entry.count == record.items.count,entry.updatedAt == record.updatedAt else { throw unreadable }
                }
                if key == bvid { current = record }
            }
            try Task.checkCancellation()
            return Loaded(snapshot:Snapshot(record:current,index:index,revision:page.revision),records:page.records)
        } catch is CancellationError { throw CancellationError() }
        catch { throw unreadable }
    }
    func read(_ bvid:String,scope:HistoryScope) throws -> Snapshot {
        try load(bvid,scope:scope).snapshot
    }

    private func encode<T:Encodable>(_ value:T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(value) else { throw Failure("无法编码书签内容") }
        guard bytes.count <= maxValue else { throw Failure("单个视频的书签或最近列表超过 64 KiB，请缩短内容") }
        return bytes
    }
    private func prepare(_ page:Page) throws -> URL {
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let bytes = try encoder.encode(page)
            guard bytes.count <= maxPage else { throw Failure("书签数据超过存储上限") }
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try checkFolder()
            var directory = folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try directory.setResourceValues(flags)
            try Task.checkCancellation()
            let file = staging(page.primary)
            try bytes.write(to:file,options:[.atomic,.completeFileProtection])
            return file
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure("书签保存失败，请检查设备锁定状态和可用空间") }
    }
    func discard(_ pending:Pending) { try? FileManager.default.removeItem(at:pending.file) }
    func stage(_ change:P.Change,scope:HistoryScope) throws -> Pending {
        let old = try load(change.bvid,scope:scope)
        let (record,notice) = try change.apply(to:old.snapshot.record,revision:old.snapshot.revision)
        guard record.items.count <= 50 else { throw Failure("单个视频最多保存 50 条书签") }
        var records = old.records
        if record.items.isEmpty {
            records.removeValue(forKey:record.bvid)
        } else {
            guard records[record.bvid] != nil || records.count < maxVideos else {
                throw Failure("已达到 \(maxVideos) 个视频的书签存储上限，请先清空不需要的视频书签")
            }
            records[record.bvid] = try encode(record)
        }
        let index = Array(P.updatedIndex(old.snapshot.index,saving:record).prefix(60))
        let revision = UUID()
        // Keep a fresh generation even after the very last deletion. A stale
        // editor that opened an empty store must not recreate deleted notes.
        let page = Page(schema:1,primary:scope.primary,revision:revision,records:records,recent:try encode(index))
        let file = try prepare(page)
        let result = Snapshot(record:record.items.isEmpty ? nil : record,index:index,revision:revision)
        return Pending(file:file,destination:location(scope),snapshot:result,
                       previous:old.snapshot.revision,revision:revision,notice:notice)
    }
}
