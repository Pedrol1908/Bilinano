// GPL-3.0 · DownloadStoragePolicy, DownloadTrackMuxer and DownloadSplitArchive
import Foundation
#if canImport(zlib)
import zlib
#endif

struct OfflineNames {
    private var used = Set<String>()
    static func clean(_ name:String,bytes:Int = 160) -> String {
        let invalid = CharacterSet(charactersIn:"\\/:*?\"<>|").union(.controlCharacters).union(.illegalCharacters)
        let raw = name.components(separatedBy:invalid).joined(separator:"_")
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .replacingOccurrences(of:"_+",with:"_",options:.regularExpression)
        let ends = CharacterSet(charactersIn:" ._")
        var value = ""
        var remaining = bytes
        for ch in raw.trimmingCharacters(in:ends) {
            let width = ch.utf8.count
            guard width <= remaining else { break }
            value.append(ch)
            remaining -= width
        }
        return value.trimmingCharacters(in:ends)
    }

    mutating func claim(_ base:String,suffix:String = "") -> String {
        var name = base + suffix
        var n = 1
        while !used.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            n += 1
            name = base + " (\(n))" + suffix
        }
        return name
    }
    mutating func media(_ item:Media,quality:String) -> String {
        let suffix = [Self.clean(item.name,bytes:40),Self.clean(quality,bytes:30)]
            .filter { !$0.isEmpty }.map { "_" + $0 }.joined()
        let title = Self.clean(item.title,bytes:160-suffix.utf8.count).or("video")
        return claim(title+suffix)
    }
    mutating func subtitle(base:String,track:CaptionTrack,count:Int) -> String {
        let language = count > 1 ? Self.clean(track.language,bytes:24) : ""
        return claim(base + (language.isEmpty ? "" : "."+language),suffix:".srt")
    }

    static func separate(video:String,audio:String) -> Bool {
        let video = video.lowercased().trimmed
        let audio = audio.lowercased().trimmed
        return ["dvh1","dvhe","video/dolby-vision"].contains(video) ||
            !["aac","aach","aacp","mp4a","audio/mp4a-latm"].contains(audio)
    }
}

private extension Data {
    mutating func little<T:FixedWidthInteger>(_ value:T) {
        var raw = value.littleEndian
        Swift.withUnsafeBytes(of:&raw) { append(contentsOf:$0) }
    }
}

// The Android archive contains two fixed file names. Write stored records directly
// so multi-GB tracks do not go through Data(contentsOf:) or a second transcode.
enum DownloadArchive {
    private static let sentinel = UInt64(UInt32.max)
    private static func small(_ size:UInt64) -> UInt32 { UInt32(clamping:size) }
    private static func extra(_ numbers:[UInt64]) -> Data {
        var bytes = Data()
        if !numbers.isEmpty {
            bytes.little(UInt16(1)); bytes.little(UInt16(numbers.count*8))
            for number in numbers { bytes.little(number) }
        }
        return bytes
    }
    #if !canImport(zlib)
    private static let table:[UInt32] = (0...255).map { value in
        var n = UInt32(value)
        for _ in 0..<8 { n = (n & 1) == 0 ? n >> 1 : (n >> 1) ^ 0xedb88320 }
        return n
    }
    #endif
    private static func crc(_ previous:UInt32,_ bytes:Data) -> UInt32 {
        #if canImport(zlib)
        return bytes.withUnsafeBytes { raw in
            UInt32(truncatingIfNeeded:crc32(uLong(previous),raw.bindMemory(to:Bytef.self).baseAddress,uInt(raw.count)))
        }
        #else
        var state = ~previous
        for byte in bytes { state = (state >> 8) ^ table[Int((state ^ UInt32(byte)) & 255)] }
        return ~state
        #endif
    }

    private static func add(_ source:URL,as name:String,to output:FileHandle) throws -> Data {
        let input = try FileHandle(forReadingFrom:source)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        guard size > 0 else { throw Failure("不能打包空的轨道") }
        try input.seek(toOffset:0)
        let start = try output.offset()
        let wide = size >= sentinel || start >= sentinel
        let sizes = size >= sentinel ? [size,size] : []
        let local = extra(sizes)
        let central = extra(sizes + (start >= sentinel ? [start] : []))
        let file = Data(name.utf8)
        func header(_ sum:UInt32,field:Data) -> Data {
            var data = Data()
            data.little(UInt16(wide ? 45 : 20))
            data.little(UInt16(0)); data.little(UInt16(0))
            data.little(UInt16(0)); data.little(UInt16(33))
            data.little(sum)
            data.little(small(size)); data.little(small(size))
            data.little(UInt16(file.count)); data.little(UInt16(field.count))
            return data
        }
        var base = Data()
        base.little(UInt32(0x04034b50))
        base.append(header(0,field:local)); base.append(file); base.append(local)
        try output.write(contentsOf:base)
        var sum:UInt32 = 0
        var count:UInt64 = 0
        while let chunk = try input.read(upToCount:1024*1024), !chunk.isEmpty {
            try Task.checkCancellation()
            sum = crc(sum,chunk)
            try output.write(contentsOf:chunk)
            count += UInt64(chunk.count)
        }
        guard count == size else { throw Failure("打包期间源文件有变化") }
        let end = try output.offset()
        try output.seek(toOffset:start+14)
        var patch = Data(); patch.little(sum)
        try output.write(contentsOf:patch)
        try output.seek(toOffset:end)
        var record = Data()
        record.little(UInt32(0x02014b50)); record.little(UInt16(45))
        record.append(header(sum,field:central))
        record.little(UInt16(0)); record.little(UInt16(0)); record.little(UInt16(0))
        record.little(UInt32(0)); record.little(small(start))
        record.append(file); record.append(central)
        return record
    }
    static func write(video:URL,audio:URL,to destination:URL) throws {
        try Task.checkCancellation()
        try Data().write(to:destination,options:.withoutOverwriting)
        do {
            let output = try FileHandle(forWritingTo:destination)
            defer { try? output.close() }
            var records = try add(video,as:"video.mp4",to:output)
            records.append(try add(audio,as:"audio.m4a",to:output))
            let offset = try output.offset()
            let size = UInt64(records.count)
            if offset >= sentinel {
                records.little(UInt32(0x06064b50)); records.little(UInt64(44))
                records.little(UInt16(45)); records.little(UInt16(45))
                records.little(UInt32(0)); records.little(UInt32(0))
                records.little(UInt64(2)); records.little(UInt64(2))
                records.little(size); records.little(offset)
                records.little(UInt32(0x07064b50)); records.little(UInt32(0))
                records.little(offset+size); records.little(UInt32(1))
            }
            records.little(UInt32(0x06054b50))
            records.little(UInt16(0)); records.little(UInt16(0))
            records.little(UInt16(2)); records.little(UInt16(2))
            records.little(small(size)); records.little(small(offset)); records.little(UInt16(0))
            try Task.checkCancellation()
            try output.write(contentsOf:records)
            try output.synchronize()
        } catch {
            try? FileManager.default.removeItem(at:destination)
            throw error
        }
    }
}
