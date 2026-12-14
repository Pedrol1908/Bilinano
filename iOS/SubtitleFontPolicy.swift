// GPL-3.0 · SubtitleFontFile
import Foundation

struct SubtitleFontFile: Codable, Equatable, Sendable {
    let id:String
    let displayName:String
    let fileName:String
    let postScript:String
    let bytes:Int
    let addedAt:Double
}

enum SubtitleFont {
    // MAX_SUBTITLE_FONT_BYTES: the copy stops at this budget instead of trusting
    // whatever the picker reports.
    static let byteLimit = 32*1024*1024
    static let extensions:[String] = ["ttf","otf","ttc"]
    static let folder = "subtitle_fonts"
    static let capacity = 12

    // importSubtitleFont validates before anything is published.
    static func validate(displayName:String,bytes:Int) throws -> String {
        let ext = (displayName as NSString).pathExtension.lowercased()
        guard extensions.contains(ext) else { throw Failure("请选择 TTF、OTF 或 TTC 字体文件") }
        guard bytes > 0 else { throw Failure("字体文件是空的") }
        guard bytes <= byteLimit else { throw Failure("字体文件超过 32 MiB") }
        return ext
    }

    // loadSubtitleFontFamily ignores anything that is not a bare file name.
    static func safeStoredName(_ name:String) -> Bool {
        guard !name.isEmpty,name != ".",name != ".." else { return false }
        guard !name.contains("/"),!name.contains("\\"),!name.contains(":") else { return false }
        return (name as NSString).lastPathComponent == name
    }

    static func storedName(_ id:String,_ ext:String) -> String { id + "." + ext }

    static func add(_ file:SubtitleFontFile,to list:[SubtitleFontFile]) -> [SubtitleFontFile] {
        var next = list.filter { $0.fileName != file.fileName && $0.postScript != file.postScript }
        next.append(file)
        if next.count > capacity { next.removeFirst(next.count - capacity) }
        return next
    }

    static func remove(_ id:String,from list:[SubtitleFontFile]) -> [SubtitleFontFile] {
        list.filter { $0.id != id }
    }

    static func current(_ list:[SubtitleFontFile],postScript:String) -> SubtitleFontFile? {
        guard !postScript.isEmpty else { return nil }
        return list.first { $0.postScript == postScript }
    }

    // A deleted or unreadable file falls back to the system font instead of
    // leaving an invisible caption.
    static func resolve(_ list:[SubtitleFontFile],postScript:String,
                        exists:(String)->Bool) -> SubtitleFontFile? {
        guard let file = current(list,postScript:postScript) else { return nil }
        guard safeStoredName(file.fileName),exists(file.fileName) else { return nil }
        return file
    }

    static func encode(_ list:[SubtitleFontFile]) -> Data {
        (try? JSONEncoder().encode(list)) ?? Data()
    }

    static func decode(_ data:Data) -> [SubtitleFontFile] {
        guard !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([SubtitleFontFile].self,from:data)) ?? []
    }

    static func size(_ bytes:Int) -> String {
        ByteCountFormatter.string(fromByteCount:Int64(max(0,bytes)),countStyle:.file)
    }
}
