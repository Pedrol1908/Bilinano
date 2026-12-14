// GPL-3.0 · DownloadRetryPolicy, DownloadProgressUpdateGate, OfflinePlaybackErrorPolicy
import AVFoundation
import Foundation

// deferAutomaticRetry: two automatic attempts, then a manual retry.
enum DownloadRetry {
    static let transient = 1
    static let delays: [TimeInterval] = [30, 60]

    static func delay(attempts: Int) -> TimeInterval? {
        guard attempts >= 0, attempts < delays.count else { return nil }
        return delays[attempts]
    }

    static func schedule(attempts: Int, now: Double) -> (attempts: Int, notBefore: Double)? {
        guard let delay = delay(attempts: attempts) else { return nil }
        return (attempts + 1, now + delay)
    }

    // makeRetryReady: a waiting task starts only once its deadline passed.
    static func ready(notBefore: Double, now: Double) -> Bool { notBefore <= now }

    // isRetryableDownloadFailure: transient transport faults only.
    static func retryable(status: Int) -> Bool {
        status == 408 || status == 429 || (500...599).contains(status)
    }

    static let transientCodes: Set<Int> = [
        NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
        NSURLErrorNotConnectedToInternet, NSURLErrorDNSLookupFailed, NSURLErrorCannotFindHost,
        NSURLErrorResourceUnavailable,
    ]

    static func retryable(_ error: Error?) -> Bool {
        if let failure = error as? Failure { return failure.code == transient }
        guard let error = error as NSError? else { return false }
        var node: NSError? = error
        var depth = 0
        while let current = node, depth < 6 {
            if current.domain == NSURLErrorDomain, transientCodes.contains(current.code) { return true }
            node = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}

// DownloadProgressUpdateGate keeps parallel chunk callbacks ordered while limiting UI updates.
struct ProgressGate {
    var interval: TimeInterval
    private var lastUpdate: TimeInterval?
    private var downloaded: Int64 = -1
    private var total: Int64 = -1

    init(interval: TimeInterval = 0.2) { self.interval = interval }

    mutating func emit(_ downloadedBytes: Int64, total totalBytes: Int64, now: TimeInterval) -> (downloaded: Int64, total: Int64)? {
        // Progress never moves backwards and never passes the announced total.
        let clamped = min(max(downloadedBytes, downloaded), totalBytes)
        if clamped == downloaded, totalBytes == total { return nil }
        if let lastUpdate, clamped < totalBytes, now - lastUpdate < interval { return nil }
        self.lastUpdate = now
        self.downloaded = clamped
        self.total = totalBytes
        return (clamped, totalBytes)
    }
}

// OfflinePlaybackErrorPolicy: a local file that cannot be read or decoded.
struct OfflinePlaybackFailure: Equatable {
    let message: String
    let canRetry: Bool

    static let missing = OfflinePlaybackFailure(message: "本地视频文件已丢失，请返回下载列表重新下载。", canRetry: false)
    static let unreadable = OfflinePlaybackFailure(message: "无法读取本地视频文件，请检查文件访问权限，或返回下载列表重新下载。", canRetry: false)
    static let corrupt = OfflinePlaybackFailure(message: "视频文件损坏或格式不受支持，请返回下载列表重新下载。", canRetry: false)
    static let decode = OfflinePlaybackFailure(message: "视频解码失败，可以重新播放；若仍失败，请返回下载列表重新下载。", canRetry: true)
    static let other = OfflinePlaybackFailure(message: "本地视频播放失败，可以重新播放；若仍失败，请检查文件或重新下载。", canRetry: true)

    static func classify(_ error: Error?) -> OfflinePlaybackFailure {
        guard let error = error as NSError? else { return other }
        var node: NSError? = error
        var depth = 0
        while let current = node, depth < 6 {
            if current.domain == NSCocoaErrorDomain {
                switch current.code {
                case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return missing
                case NSFileReadNoPermissionError, NSFileReadUnknownError: return unreadable
                case NSFileReadCorruptFileError: return corrupt
                default: break
                }
            }
            if current.domain == AVFoundationErrorDomain {
                switch current.code {
                case AVError.Code.fileFormatNotRecognized.rawValue, AVError.Code.fileFailedToParse.rawValue: return corrupt
                case AVError.Code.decoderNotFound.rawValue, AVError.Code.decoderTemporarilyUnavailable.rawValue,
                     AVError.Code.decodeFailed.rawValue: return decode
                default: break
                }
            }
            if current.domain == NSURLErrorDomain, current.code == NSURLErrorFileDoesNotExist { return missing }
            node = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return other
    }
}
