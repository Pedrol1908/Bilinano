// GPL-3.0 · VideoFrameOcrPolicy.kt
import Foundation

enum FrameOCRPolicy {
    struct Block:Identifiable,Equatable,Sendable {
        let id:Int
        let text:String
    }
    static func normalize(_ strings:[String]) -> [Block] {
        var result:[Block] = []
        for raw in strings {
            let lines = raw.components(separatedBy:.newlines)
                .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
            if !lines.isEmpty { result.append(.init(id:result.count,text:lines.joined(separator:"\n"))) }
        }
        return result
    }
    static func join(_ blocks:[Block],selected:Set<Int>) -> String {
        blocks.filter { selected.contains($0.id) }.map(\.text).joined(separator:"\n\n")
    }
    static func failure(_ raw:String) -> String {
        let text = raw.lowercased()
        if ["waiting for","download","module"].contains(where:{ text.contains($0) }) {
            return "系统正在首次准备端侧识字模型，请稍后重试。"
        }
        if text.contains("unavailable") || text.contains("unsupported") {
            return "系统文字识别暂不可用，请检查系统语言和设备支持。"
        }
        return "未能识别画面中的文字，请重试或换一帧。"
    }
}
