// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai CompanionInsightLoader.kt, CompanionInsights.kt. The live sheet
// owns these reduced values. They are neither persisted nor model messages.
import Foundation

extension CompanionInsightPolicy {
    enum ReadIssue:String,CaseIterable,Sendable {
        case offline = "网络不可用"
        case interrupted = "连接中断"
        case timeout = "请求超时"
        case unavailable = "暂时无法取得数据"
        case malformed = "数据格式异常"
        static func classify(_ error:Error,parsing:Bool = false) -> Self {
            switch (error as? URLError)?.code {
            case .timedOut:return .timeout
            case .notConnectedToInternet,.dataNotAllowed,.internationalRoamingOff:return .offline
            case .networkConnectionLost,.cannotFindHost,.cannotConnectToHost,.dnsLookupFailed:return .interrupted
            case .cannotDecodeContentData,.cannotDecodeRawData,.cannotParseResponse:return .malformed
            default:return parsing || error is DecodingError ? .malformed : .unavailable
            }
        }
    }
    enum Portion:Sendable {
        case comments(empty:Bool,lines:[String])
        case segment(coveredMS:Int,counts:[Int:Int],lines:[String])
        case failed(ReadIssue)
        var issue:ReadIssue? {
            if case .failed(let value) = self { return value }
            return nil
        }
    }
    struct Batch:Sendable {
        let key:ReadKey
        let numbers:[Int]
        let end,total:Int
        private(set) var portions:[Int:Portion] = [:]
        init(_ key:ReadKey) {
            self.key = key
            switch key.kind {
            case .comments,.compare:
                end = 0
                total = key.kind == .compare ? 2 : 1
                numbers = key.aid > 0 ? Array(1...total) : []
            case .memes:
                end = max(0,key.anchorMS ?? 0)
                numbers = memeIndices(end)
                total = numbers.count
            case .peaks:
                end = max(0,min(key.durationMS,key.anchorMS ?? key.durationMS))
                total = end > 0 ? (end-1)/segmentMS+1 : 0
                numbers = indices(total)
            }
        }
        var done:Int { portions.count }
        var failed:[Int] { numbers.filter { portions[$0]?.issue != nil } }
        var loaded:Int { done - failed.count }
        var outstanding:[Int] { numbers.filter { portions[$0] == nil || portions[$0]?.issue != nil } }
        var unit:String { key.kind.needsDanmaku ? "段" : "页" }
        var scope:String {
            switch key.kind {
            case .comments:return "热门评论首页"
            case .compare:return "热门与最新评论首页"
            case .memes:return VideoNote.stamp(max(0,end-30_000)/1000) + " 至 " + VideoNote.stamp(end/1000)
            case .peaks:
                let range = key.anchorMS == nil ? "当前分 P" : "截至 " + VideoNote.stamp(end/1000)
                return range + (total > numbers.count ? " · 共 \(total) 段，均匀抽取 \(numbers.count) 段" : "")
            }
        }
        var issues:[String] {
            ReadIssue.allCases.compactMap { issue in
                let failures = numbers.filter { portions[$0]?.issue == issue }
                guard !failures.isEmpty else { return nil }
                let label = key.kind.needsDanmaku
                    ? "第 " + failures.map(String.init).joined(separator:"、") + " 段"
                    : failures.map { $0 == 1 ? "热评" : "最新" }.joined(separator:"、")
                return label + " · " + issue.rawValue
            }
        }
        mutating func record(_ value:Portion,number:Int) {
            guard numbers.contains(number),portions[number] == nil else { return }
            switch value {
            case .comments:guard !key.kind.needsDanmaku else { return }
            case .segment:guard key.kind.needsDanmaku else { return }
            case .failed:break
            }
            portions[number] = value
        }
        func continuing(_ current:ReadKey) -> Self? {
            guard key == current,!outstanding.isEmpty else { return nil }
            var next = self
            for number in failed { next.portions[number] = nil }
            return next
        }
        // No progress callback can authorize a send. Only a completed batch
        // can produce a preview, bound to its reader after fan-out.
        func sample() -> Sample {
            var result = Sample(kind:key.kind,anchorMS:key.anchorMS)
            guard !numbers.isEmpty else {
                if !key.kind.needsDanmaku { result.notice = "当前视频没有可用的评论区。" }
                else if key.kind == .memes { result.notice = "请先播放一段，再解读当前片段的弹幕梗。" }
                else if key.durationMS <= 0 { result.notice = "尚未获取当前分 P 时长，请在播放就绪后重试。" }
                else { result.notice = "请先播放一段，再分析已看部分的弹幕。" }
                return result
            }
            guard done == numbers.count else { result.notice = "样本仍在读取。"; return result }
            if !key.kind.needsDanmaku {
                guard case .comments(let empty,let hot)? = portions[1] else {
                    result.notice = "未能读取热评，请重试。"
                    return result
                }
                var latestEmpty = true
                if key.kind == .compare {
                    if case .comments(let isEmpty,let latest)? = portions[2] {
                        latestEmpty = isEmpty
                        result = comparison(hot,recent:latest)
                    } else { result = comparison(hot,recent:nil) }
                } else { result.comments = hot }
                if !result.ready,result.notice == nil {
                    result.notice = empty && latestEmpty ? "暂时没有可读取的评论。" : "过滤后没有可供总结的文字评论。"
                }
                return result
            }
            result.total = total
            result.loaded = loaded
            result.missingSegments = failed
            guard loaded > 0 else {
                result.notice = "弹幕分段读取失败，请稍后重试。"
                return result
            }
            var covered = 0,counts = [Int:Int](),lines = [String]()
            for number in numbers {
                guard case .segment(let length,let values,let text)? = portions[number] else { continue }
                covered += length
                counts.merge(values,uniquingKeysWith:+)
                lines.append(contentsOf:text)
            }
            if key.kind == .memes {
                result.sayings = sayings(lines)
                if result.sayings.isEmpty { result.notice = "这段时间没有可用弹幕。可播放到出现弹幕的位置再试。" }
            } else {
                result.peaks = peaks(counts,coveredSeconds:(covered+999)/1000)
                if counts.isEmpty { result.notice = "未发现普通弹幕。" }
                else if result.peaks.isEmpty { result.notice = "未发现明显的弹幕高峰。" }
            }
            return result
        }
    }
}
