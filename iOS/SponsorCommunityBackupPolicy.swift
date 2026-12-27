// GPL-3.0 · LocalSponsorCommunityBackup, LocalSponsorStore and OfflineSponsorPlayback.
import Foundation
#if canImport(SQLite3)
import SQLite3
#endif
#if canImport(zlib)
import zlib
#endif

// Parse only sponsorTimes data. Neither SQL statements nor paths from a ZIP
// are executed. All formats share the same eligibility and default rules.
enum SponsorBackupTable {
    struct Entry:Equatable,Sendable {
        let bv:String
        let cid:Int
        let segment:SponsorSegment
    }
    struct Columns {
        let names:[String:Int]
        init(_ input:[String]) throws {
            var fields:[String:Int] = [:]
            for (index,key) in input.enumerated() {
                let name = key.trimmed.trimmingCharacters(in:CharacterSet(charactersIn:"\"\u{FEFF}")).lowercased()
                if fields[name] == nil { fields[name] = index }
            }
            guard ["videoid","uuid","starttime","endtime","category"].allSatisfy({ fields[$0] != nil }) else {
                throw Failure("备份缺少 sponsorTimes 的必要字段。")
            }
            names = fields
        }
        func parse(_ row:[String]) -> Entry? {
            func get(_ key:String) -> String? {
                guard let i = names[key],row.indices.contains(i) else { return nil }
                let value = row[i].trimmed
                return value.isEmpty ? nil : value
            }
            func visible(_ key:String) -> Bool {
                guard let value = get(key) else { return true }
                return value == "0" || value == "f" || value == "false"
            }
            guard let bv = get("videoid"),bv.utf8.count == 12,bv.hasPrefix("BV"),
                  bv.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
                  let id = get("uuid"),!id.contains("\0"),let cid = Int(get("cid") ?? "0"),cid >= 0,
                  let start = Double(get("starttime") ?? ""),let end = Double(get("endtime") ?? ""),
                  start.isFinite,end.isFinite,start >= 0,end >= 0,let category = get("category"),
                  let info = SponsorBlock.category(category),visible("hidden"),visible("shadowhidden") else { return nil }
            let action = get("actiontype") ?? (category == "exclusive_access" ? "full" :
                                               category == "poi_highlight" ? "poi" : "skip")
            let votes = Int(get("votes") ?? "") ?? 0
            guard votes >= -1,info.actions.contains(action) else { return nil }
            let stop = action == "poi" && start == end ? start + 1 : end
            if action == "full" {
                guard start == 0,end == 0 else { return nil }
            } else if stop <= start { return nil }
            guard SponsorBlockContribution.ms(stop) != nil else { return nil }
            let segment = SponsorSegment(start:start,end:stop,category:category,action:action,uuid:id,
                local:true,locked:Int(get("locked") ?? "") ?? 0,votes:votes,communityBackup:true)
            return Entry(bv:bv,cid:cid,segment:segment)
        }
    }
    static func tableName(_ path:String) -> Bool {
        guard let name = path.lowercased().split(separator:"/").last,let dot = name.lastIndex(of:"."),
              ["db","sqlite","sqlite3","csv","sql","dump"].contains(String(name[name.index(after:dot)...])) else { return false }
        let stem = String(name[..<dot])
        return stem == "database" || stem == "sponsortimes" ||
            (stem.hasPrefix("sponsortimes_") && Int(stem.dropFirst("sponsortimes_".count)) != nil)
    }

    // Iterate the mapped bytes one record at a time. A quoted CSV field
    // may span lines. PostgreSQL COPY values are tab-separated text only.
    static func readText(_ data:Data,consume:(Entry) throws -> Void) throws {
        let prefix = String(decoding:data.prefix(128),as:UTF8.self)
            .trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{FEFF}")))
        if prefix.hasPrefix("PGDMP") { throw Failure("请使用 PostgreSQL 文本备份或 sponsorTimes CSV。") }
        let postgres = prefix.hasPrefix("--") || prefix.uppercased().hasPrefix("COPY ")
        let header = try NSRegularExpression(pattern:#"^COPY (?:public\.)?"?sponsorTimes"? \((.+)\) FROM stdin;$"#,
                                             options:.caseInsensitive)
        var columns:Columns?,width = 0
        var field = [UInt8](),fields = [String](),quoted = false
        func finishField() throws {
            guard fields.count < 4096,let text = String(bytes:field,encoding:.utf8) else { throw Failure("备份字段过多或不是 UTF-8 文本。") }
            fields.append(text)
            field.removeAll(keepingCapacity:true)
        }
        func finishRow() throws -> Bool {
            try Task.checkCancellation()
            try finishField()
            defer { fields.removeAll(keepingCapacity:true) }
            if postgres {
                if columns == nil {
                    let line = fields[0].trimmed
                    if let match = header.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)),
                       let range = Range(match.range(at:1),in:line) {
                        columns = try Columns(String(line[range]).components(separatedBy:","))
                    }
                    return false
                }
                if fields.count == 1,fields[0] == "\\." { return true }
                for i in fields.indices where fields[i] == "\\N" { fields[i] = "" }
            } else if columns == nil {
                columns = try Columns(fields)
                width = fields.count
                return false
            } else if fields.count != width { throw Failure("CSV 备份的字段数量不一致。") }
            if let row = columns?.parse(fields) { try consume(row) }
            return false
        }
        var i = data.startIndex
        if data.starts(with:[0xef,0xbb,0xbf]) { i += 3 }
        var lineStart = i
        while i < data.endIndex {
            let ch = data[i]
            i += 1
            guard i - lineStart <= 8 * 1024 * 1024 else { throw Failure("备份中的单条记录过大。") }
            if !postgres,ch == 34 {
                if quoted,i < data.endIndex,data[i] == 34 { field.append(34); i += 1 }
                else { quoted.toggle() }
            } else if quoted { field.append(ch) }
            else if ch == 10 {
                if try finishRow() { return }
                lineStart = i
            } else if ch == (postgres ? 9 : 44) { try finishField() }
            else if ch != 13 { field.append(ch) }
        }
        guard !quoted else { throw Failure("CSV 备份中的引号未闭合。") }
        if !fields.isEmpty || !field.isEmpty {
            if try finishRow() { return }
        }
        if postgres { throw Failure(columns == nil ? "找不到 sponsorTimes 的 COPY 数据。" : "PostgreSQL 片段数据不完整。") }
        if columns == nil { throw Failure("备份文件为空。") }
    }
}

// Extract just the first recognized table to a fresh, app-chosen path.
// The central directory supplies sizes for streams with data descriptors.
extension SponsorBackupTable {
    static func extract(_ data:Data,to file:URL) throws {
        #if canImport(zlib)
        let damaged = Failure("ZIP 备份已损坏，或使用了不支持的压缩方式。")
        func number(_ i:Int,_ n:Int = 2) throws -> Int {
            guard i >= 0,i + n <= data.count else { throw damaged }
            var value = 0
            for j in 0..<n { value |= Int(data[i+j]) << (8*j) }
            return value
        }
        guard data.count >= 22 else { throw damaged }
        var trailer = data.count-22
        while trailer >= max(0,data.count-65557) {
            if try number(trailer,4) == 0x06054b50,try number(trailer+20)+trailer+22 == data.count { break }
            trailer -= 1
        }
        guard trailer >= max(0,data.count-65557),try number(trailer+4,4) == 0 else { throw damaged }
        var offset = try number(trailer+16,4)
        let count = try number(trailer+10)
        for _ in 0..<count {
            try Task.checkCancellation()
            guard try number(offset,4) == 0x02014b50 else { throw damaged }
            let begin = offset+46,end = try begin+number(offset+28)
            let next = try end+number(offset+30)+number(offset+32)
            guard end <= trailer,next <= trailer else { throw damaged }
            let name = String(decoding:data[begin..<end],as:UTF8.self)
            guard !name.hasSuffix("/"),tableName(name) else { offset = next; continue }
            let method = try number(offset+10),checksum = try number(offset+16,4)
            let compressed = try number(offset+20,4),size = try number(offset+24,4)
            let local = try number(offset+42,4)
            guard try number(offset+8) & 1 == 0,try number(local,4) == 0x04034b50,
                  try number(local+8) == method,method == 0 || method == 8,size > 0 else { throw damaged }
            guard size <= 1_073_741_824 else { throw Failure("解压后的片段表超过 1 GiB，请选择未压缩的片段表。") }
            let start = try local+30+number(local+26)+number(local+28)
            guard start+compressed <= offset,FileManager.default.createFile(atPath:file.path,contents:nil) else { throw damaged }
            let output = try FileHandle(forWritingTo:file)
            defer { try? output.close() }
            var written = 0,crc:uLong = 0
            func emit(_ bytes:Data) throws {
                try Task.checkCancellation()
                guard written + bytes.count <= size else { throw damaged }
                crc = bytes.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                    crc32(crc,raw.bindMemory(to:Bytef.self).baseAddress,uInt(raw.count))
                }
                try output.write(contentsOf:bytes)
                written += bytes.count
            }
            if method == 0 {
                guard compressed == size else { throw damaged }
                for i in stride(from:start,to:start+size,by:65536) { try emit(data.subdata(in:i..<min(i+65536,start+size))) }
            } else {
                var stream = z_stream()
                guard inflateInit2_(&stream,-15,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw damaged }
                defer { inflateEnd(&stream) }
                try data.withUnsafeBytes { (raw:UnsafeRawBufferPointer) in
                    stream.next_in = UnsafeMutablePointer(mutating:raw.bindMemory(to:Bytef.self).baseAddress?.advanced(by:start))
                    stream.avail_in = uInt(compressed)
                    var buffer = Data(count:65536)
                    while true {
                        let status = buffer.withUnsafeMutableBytes { (out:UnsafeMutableRawBufferPointer) -> Int32 in
                            stream.next_out = out.bindMemory(to:Bytef.self).baseAddress
                            stream.avail_out = uInt(out.count)
                            return inflate(&stream,Z_NO_FLUSH)
                        }
                        let used = 65536-Int(stream.avail_out)
                        if used > 0 { try emit(buffer.prefix(used)) }
                        if status == Z_STREAM_END { break }
                        guard status == Z_OK,used > 0 else { throw damaged }
                    }
                    guard stream.avail_in == 0 else { throw damaged }
                }
            }
            guard written == size,Int(crc) == checksum else { throw damaged }
            try output.synchronize()
            return
        }
        throw Failure("ZIP 中没有找到 sponsorTimes 片段表。")
        #else
        throw Failure("此系统缺少 ZIP 解压支持，请选择未压缩的片段表。")
        #endif
    }
}

#if canImport(SQLite3)
// One connection per operation. Only the staging database is writable.
private final class SponsorBackupDB {
    private let db:OpaquePointer
    private let issue = Failure("无法读取或写入片段数据库，请检查备份格式和可用空间。")
    init(_ file:URL,create:Bool = false) throws {
        var handle:OpaquePointer?
        let mode = create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(file.path,&handle,mode,nil) == SQLITE_OK,let handle else {
            sqlite3_close(handle)
            throw Failure("无法打开片段数据库。")
        }
        db = handle
        _ = sqlite3_limit(db,SQLITE_LIMIT_LENGTH,8 * 1024 * 1024)
        try execute("PRAGMA trusted_schema=OFF")
        if !create { try execute("PRAGMA query_only=ON") }
    }
    deinit { sqlite3_close(db) }
    private func execute(_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw issue }
    }
    private func statement<T>(_ sql:String,_ body:(OpaquePointer) throws -> T) throws -> T {
        var result:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&result,nil) == SQLITE_OK,let result else { throw issue }
        defer { sqlite3_finalize(result) }
        return try body(result)
    }
    private func bind(_ value:String,index:Int32,to query:OpaquePointer) throws {
        let copied = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        let status = value.withCString { sqlite3_bind_text(query,index,$0,-1,copied) }
        guard status == SQLITE_OK else { throw issue }
    }
    private func string(_ query:OpaquePointer,_ index:Int32) -> String {
        guard let text = sqlite3_column_text(query,index) else { return "" }
        return String(decoding:UnsafeBufferPointer(start:text,count:Int(sqlite3_column_bytes(query,index))),as:UTF8.self)
    }
    private func advance(_ query:OpaquePointer) throws -> Bool {
        try Task.checkCancellation()
        switch sqlite3_step(query) {
        case SQLITE_ROW:return true
        case SQLITE_DONE:return false
        default:throw issue
        }
    }
    private func sourceRows(_ consume:(SponsorBackupTable.Entry) throws -> Void) throws {
        let table = try statement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='sponsorTimes' COLLATE NOCASE AND upper(ltrim(sql)) NOT LIKE 'CREATE VIRTUAL TABLE%'") {
            try advance($0)
        }
        guard table else { throw Failure("SQLite 备份中没有 sponsorTimes 片段表。") }
        try statement("SELECT * FROM sponsorTimes") { query in
            let columns = 0..<sqlite3_column_count(query)
            let mapping = try SponsorBackupTable.Columns(columns.map { index -> String in
                guard let name = sqlite3_column_name(query,index) else { throw issue }
                return String(cString:name)
            })
            while try advance(query) {
                if let entry = mapping.parse(columns.map { string(query,$0) }) { try consume(entry) }
            }
        }
    }
    private func populate(_ table:URL) throws -> Int {
        try execute("CREATE TABLE segments (bvid TEXT, cid INTEGER, uuid TEXT PRIMARY KEY, start REAL, end REAL, category TEXT, action TEXT, votes INTEGER, locked INTEGER)")
        try execute("BEGIN")
        var total = 0
        try statement("INSERT OR IGNORE INTO segments VALUES (?,?,?,?,?,?,?,?,?)") { query in
            func insert(_ entry:SponsorBackupTable.Entry) throws {
                let row = entry.segment
                guard sqlite3_reset(query) == SQLITE_OK else { throw issue }
                try bind(entry.bv,index:1,to:query)
                try bind(row.uuid,index:3,to:query)
                try bind(row.category,index:6,to:query)
                try bind(row.action,index:7,to:query)
                guard sqlite3_bind_int64(query,2,Int64(entry.cid)) == SQLITE_OK,
                      sqlite3_bind_double(query,4,row.start) == SQLITE_OK,
                      sqlite3_bind_double(query,5,row.end) == SQLITE_OK,
                      sqlite3_bind_int64(query,8,Int64(row.votes)) == SQLITE_OK,
                      sqlite3_bind_int64(query,9,Int64(row.locked)) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_DONE else { throw issue }
                total += Int(sqlite3_changes(db))
            }
            let bytes = try Data(contentsOf:table,options:.alwaysMapped)
            if bytes.starts(with:"SQLite format 3\0".utf8) {
                try SponsorBackupDB(table).sourceRows(insert)
            } else { try SponsorBackupTable.readText(bytes,consume:insert) }
        }
        guard total > 0 else { throw Failure("备份中没有可用的 B 站空降片段。") }
        try Task.checkCancellation()
        try execute("CREATE INDEX segments_video ON segments (bvid,cid,start)")
        try execute("COMMIT")
        return total
    }
    static func prepare(_ source:URL,temporary:URL) throws -> Int {
        guard source.isFileURL else { throw Failure("请选择本机备份文件。") }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let resource = try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard resource.isRegularFile == true,resource.isSymbolicLink != true else { throw Failure("请选择普通备份文件。") }
        let file = temporary.appendingPathComponent("input")
        let data = try Data(contentsOf:source,options:.alwaysMapped)
        if data.starts(with:[0x50,0x4b,0x03,0x04]) { try SponsorBackupTable.extract(data,to:file) }
        else { try data.write(to:file,options:.withoutOverwriting) }
        try Task.checkCancellation()
        let destination = temporary.appendingPathComponent("ready.db")
        return try SponsorBackupDB(destination,create:true).populate(file)
    }
    func count() throws -> Int {
        try statement("SELECT COUNT(*) FROM segments") { query in
            guard try advance(query) else { throw issue }
            return Int(sqlite3_column_int64(query,0))
        }
    }
    func rows(_ bv:String,cid:Int,includeUnscoped:Bool,
              badge:[SuppressedSponsorSegment]? = nil) throws -> [SponsorSegment] {
        guard !bv.isEmpty,!bv.contains("\0"),cid > 0 || badge != nil else { return [] }
        let filter:String
        if badge != nil { filter = "category='sponsor'" }
        else { filter = includeUnscoped ? "cid IN (?,0)" : "cid=? AND cid>0" }
        let sql = "SELECT cid,uuid,start,end,category,action,votes,locked FROM segments WHERE bvid=? AND " + filter + " ORDER BY start"
        return try statement(sql) { query in
            try bind(bv,index:1,to:query)
            if badge == nil,sqlite3_bind_int64(query,2,Int64(cid)) != SQLITE_OK { throw issue }
            var result = [SponsorSegment]()
            while try advance(query) {
                let row = SponsorSegment(start:sqlite3_column_double(query,2),end:sqlite3_column_double(query,3),
                    category:string(query,4),action:string(query,5),uuid:string(query,1),local:true,
                    locked:Int(sqlite3_column_int64(query,7)),votes:Int(sqlite3_column_int64(query,6)),communityBackup:true)
                if let badge {
                    let part = Int(sqlite3_column_int64(query,0))
                    if !LocalSponsorPolicy.isSuppressed(badge,bvid:bv,cid:part,segment:row) { return [row] }
                } else { result.append(row) }
            }
            return result
        }
    }
}
#endif

actor SponsorCommunityBackup {
    static let shared = SponsorCommunityBackup()
    private let location:URL
    private var importing = false
    init(location:URL = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("BiliPai/sponsor_block_community.db")) {
        self.location = location
    }
    private var exists:Bool { FileManager.default.fileExists(atPath:location.path) }
    private func notify() {
        NotificationCenter.default.post(name:.sponsorLocalBadgesChanged,object:nil)
        NotificationCenter.default.post(name:.sponsorChanged,object:nil)
    }
    func count() throws -> Int {
        #if canImport(SQLite3)
        return exists ? try SponsorBackupDB(location).count() : 0
        #else
        return 0
        #endif
    }
    func query(_ bv:String,cid:Int,includeUnscoped:Bool) throws -> [SponsorSegment] {
        #if canImport(SQLite3)
        guard exists else { return [] }
        return try SponsorBackupDB(location).rows(bv,cid:cid,includeUnscoped:includeUnscoped)
        #else
        return []
        #endif
    }
    // The backup supplements absent community results, independently of
    // automatic detection. Only the online view response establishes P1.
    func playback(_ item:Media,remote:[SponsorSegment],library:LocalSponsorLibrary,
                  config:SponsorBlockConfig,firstPart:Bool = false) throws -> [SponsorSegment] {
        guard config.localEnabled,item.cid > 0,!item.bv.isEmpty,
              config.mode == .localOnly || library.visible(remote,for:item,config:config).isEmpty else { return [] }
        let matches = try query(item.bv,cid:item.cid,includeUnscoped:firstPart)
        return library.visible(matches,for:item,config:config)
    }
    func hasSponsor(_ bv:String,suppressed:[SuppressedSponsorSegment]) throws -> Bool {
        #if canImport(SQLite3)
        guard exists else { return false }
        let rows = try SponsorBackupDB(location).rows(bv,cid:0,includeUnscoped:false,badge:suppressed.filter { $0.bvid == bv })
        return !rows.isEmpty
        #else
        return false
        #endif
    }
    func remove() throws {
        try Task.checkCancellation()
        guard !importing else { throw Failure("请等待本次导入结束。") }
        if exists { try FileManager.default.removeItem(at:location); notify() }
    }
    func install(_ source:URL) async throws -> Int {
        #if canImport(SQLite3)
        guard !importing else { throw Failure("正在导入另一份社区备份。") }
        importing = true
        defer { importing = false }
        let temporary = location.deletingLastPathComponent().appendingPathComponent("sponsor-import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temporary) }
        // Keep serving the previous database until all candidate rows,
        // their index and the transaction have been completed.
        let task = Task.detached(priority:.utility) { try SponsorBackupDB.prepare(source,temporary:temporary) }
        let count = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        try Task.checkCancellation()
        let staged = temporary.appendingPathComponent("ready.db")
        if exists { _ = try FileManager.default.replaceItemAt(location,withItemAt:staged) }
        else { try FileManager.default.moveItem(at:staged,to:location) }
        notify()
        return count
        #else
        throw Failure("此系统未提供 SQLite 支持，无法导入社区备份。")
        #endif
    }
}
