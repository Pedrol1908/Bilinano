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
    static func crc(_ previous:UInt32,_ bytes:Data) -> UInt32 {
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

// Clip eligibility never grants playback or changes the source request.
enum PlayerClipPermission {
    private static func denied(_ raw:Wire,keys:[String]) -> Bool {
        keys.contains { key in
            let flag = raw[key]
            return flag.exists && flag.actionCount.intValue != 0 && flag.text != "false" && flag.text != "0"
        }
    }
    static func permits(_ rights:Wire) -> Bool {
        rights["download"].actionCount.intValue == 1 &&
            !denied(rights,keys:["no_share","is_preview","area_limit","pay","ugc_pay","is_stein_gate","no_download"])
    }
    static func restrictedStream(_ data:Wire) -> Bool {
        denied(data,keys:["is_preview","is_drm","drm_tech_type","is_pay_preview","no_download"]) ||
            data["not_playable_reason"].valueMap != nil
    }
    static func eligible(_ media:Media) -> Bool {
        CacheJob.canPlayOnline(media) && media.clipAllowed == true &&
            media.season == 0 && media.episodeRestriction == nil && media.excludedFromBatch != true
    }
}

// VideoClipStudioPolicy. All endpoints use integer milliseconds, including
// slider values, export validation and the name of the final file.
enum PlayerClipMode:String,CaseIterable,Sendable {
    case mp4,m4a
    var label:String { self == .mp4 ? "MP4 视频片段" : "M4A 纯音频" }
    var mimeType:String { self == .mp4 ? "video/mp4" : "audio/mp4" }
}

struct PlayerClipRange:Equatable,Sendable {
    static let minimumMS:Int64 = 1_000
    static let maximumMS:Int64 = 60_000
    static let defaultMS:Int64 = 15_000
    let startMS:Int64
    let endMS:Int64
    var durationMS:Int64 {
        guard startMS >= 0,endMS > startMS else { return 0 }
        return endMS - startMS
    }
    static func milliseconds(_ seconds:Double) -> Int64? {
        guard seconds.isFinite,seconds >= 0 else { return nil }
        return Int64(exactly:(seconds * 1_000).rounded())
    }
    // The sheet omits both sliders for a one-second source, but its export
    // button still accepts a valid one-second selection.
    static func canEdit(totalMS:Int64) -> Bool { totalMS > minimumMS }
    func valid(totalMS:Int64) -> Bool {
        startMS >= 0 && endMS <= totalMS && (Self.minimumMS...Self.maximumMS).contains(durationMS)
    }
    static func initial(currentMS:Int64,totalMS:Int64) -> Self {
        let total = max(0,totalMS),span = min(total,defaultMS)
        let start = min(max(0,currentMS),total-span)
        return Self(startMS:start,endMS:start+span)
    }
    static func normalized(startMS:Int64,endMS:Int64,totalMS:Int64) -> Self {
        guard totalMS > 0 else { return Self(startMS:0,endMS:0) }
        let start = min(totalMS,max(0,startMS))
        let requested = max(start,min(totalMS,endMS)) - start
        // Clamp the span before adding it to avoid overflowing at Int64.max.
        let span = min(totalMS-start,min(maximumMS,max(minimumMS,requested)))
        let end = start + span
        if span < minimumMS,totalMS >= minimumMS { return Self(startMS:end-minimumMS,endMS:end) }
        return Self(startMS:start,endMS:end)
    }
    func movingStart(_ ms:Int64,totalMS:Int64) -> Self {
        Self.normalized(startMS:ms,endMS:endMS,totalMS:totalMS)
    }
    func movingEnd(_ ms:Int64,totalMS:Int64) -> Self {
        let end = min(max(0,totalMS),max(0,ms))
        let start = min(max(0,startMS),max(0,end-Self.minimumMS))
        return Self.normalized(startMS:max(start,end-Self.maximumMS),endMS:end,totalMS:totalMS)
    }
    private static func time(_ ms:Int64,tag:Bool) -> String {
        let seconds = max(0,ms) / 1_000
        // Android displays elapsed minutes, including after the first hour.
        return String(format:tag ? "%02lldm%02llds" : "%02lld:%02lld",seconds/60,seconds%60)
    }
    static func label(_ ms:Int64) -> String { time(ms,tag:false) }
    private static func cleanTitle(_ title:String) -> String {
        let forbidden = CharacterSet(charactersIn:"\\/:*?\"<>|").union(.illegalCharacters)
        var clean = ""
        var replacing = false
        for scalar in title.unicodeScalars {
            let invalid = forbidden.contains(scalar) || scalar.properties.generalCategory == .control ||
                scalar.properties.isBidiControl || scalar.properties.generalCategory == .lineSeparator ||
                scalar.properties.generalCategory == .paragraphSeparator
            if invalid {
                if !replacing { clean.append("_") }
            } else { clean.unicodeScalars.append(scalar) }
            replacing = invalid
        }
        // Kotlin's take(32) counts UTF-16 units. Do not split a grapheme at
        // that boundary or allow a hidden/path-like filename on iOS.
        let edges = CharacterSet(charactersIn:"_.").union(.whitespacesAndNewlines)
        var result = "",remaining = 32
        for character in clean.trimmingCharacters(in:edges) {
            let units = character.utf16.count
            guard units <= remaining else { break }
            result.append(character)
            remaining -= units
        }
        return result.isEmpty ? "BiliPai_Clip" : result
    }
    func filename(title:String,mode:PlayerClipMode) -> String {
        let first = Self.time(startMS,tag:true),last = Self.time(endMS,tag:true)
        return "\(Self.cleanTitle(title))_\(first)-\(last).\(mode.rawValue)"
    }
}
