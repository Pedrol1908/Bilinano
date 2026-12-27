import Foundation

// Native bookmarks have their own namespace. Neither imported scripts nor
// a secondary history account can read or replace the primary account's notes.
@MainActor enum VideoBookmarkStore {
    typealias P = VideoBookmarkPolicy
    static let changed = Notification.Name("BiliPai.VideoBookmarks.changed")

    struct Snapshot:Sendable {
        let record:P.Record?
        let index:[P.IndexEntry]
        let revision:UUID?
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
    private static let maxValue = BpxStoragePolicy.maxValueBytes
    private static let maxVideos = BpxStoragePolicy.maxKeys - 1 // reserve index_v1
    private static let maxPage = BpxStoragePolicy.maxKeys * (BpxStoragePolicy.maxValueBytes + 512) + 4096
    private static let folder = LibraryFiles.folder.appendingPathComponent("VideoBookmarks",isDirectory:true)
    private static func location(_ scope:HistoryScope) -> URL {
        folder.appendingPathComponent("primary-\(scope.primary).plist",isDirectory:false)
    }
    private static func allowed(_ scope:HistoryScope,_ library:Library) -> Bool {
        library.ready && !library.showLogin && !library.privacy.locked &&
            !UserDefaults.standard.bool(forKey:"privateMode") &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
    private static func requireAccess(_ bvid:String,_ scope:HistoryScope,_ library:Library) throws {
        try Task.checkCancellation()
        guard allowed(scope,library) else { throw CancellationError() }
        guard CacheJob.validBV(bvid) else { throw Failure("无法识别当前视频的 BV 号") }
    }
    private static var unreadable:Failure {
        Failure("无法完整读取本机书签，请解锁设备后重试。原有书签未被覆盖。")
    }
    private static func checkFolder() throws {
        let state = try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard state.isDirectory == true,state.isSymbolicLink != true else { throw unreadable }
    }
    private static func load(_ bvid:String,scope:HistoryScope,library:Library) throws -> Loaded {
        try requireAccess(bvid,scope,library)
        let url = location(scope)
        // Only an absent file means a fresh page. In particular, a locked
        // device, an unsupported schema or a corrupt entry is not a reset.
        let size:Int
        do {
            try checkFolder()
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
            try requireAccess(bvid,scope,library)
            return Loaded(snapshot:Snapshot(record:current,index:index,revision:page.revision),records:page.records)
        } catch is CancellationError { throw CancellationError() }
        catch { throw unreadable }
    }
    static func read(_ bvid:String,scope:HistoryScope,library:Library) throws -> Snapshot {
        try load(bvid,scope:scope,library:library).snapshot
    }

    private static func encode<T:Encodable>(_ value:T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(value) else { throw Failure("无法编码书签内容") }
        guard bytes.count <= maxValue else { throw Failure("单个视频的书签或最近列表超过 64 KiB，请缩短内容") }
        return bytes
    }
    private static func persist(_ page:Page,bvid:String,scope:HistoryScope,library:Library) throws {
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
            try requireAccess(bvid,scope,library)
            try bytes.write(to:location(scope),options:[.atomic,.completeFileProtection])
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure("书签保存失败，请检查设备锁定状态和可用空间") }
    }
    // All callers share the main actor. There is no suspension between
    // re-reading the durable revision and replacing the complete page.
    @discardableResult static func save(_ record:P.Record,expected:UUID?,
                                       scope:HistoryScope,library:Library) throws -> Snapshot {
        let old = try load(record.bvid,scope:scope,library:library)
        guard old.snapshot.revision == expected else {
            throw Failure("书签已在其他页面修改，请重新读取后再保存")
        }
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
        try persist(page,bvid:record.bvid,scope:scope,library:library)
        let result = Snapshot(record:record.items.isEmpty ? nil : record,index:index,revision:revision)
        DispatchQueue.main.async { [weak library] in
            guard let library,allowed(scope,library) else { return }
            NotificationCenter.default.post(name:changed,object:NSNumber(value:scope.primary))
        }
        return result
    }
}
