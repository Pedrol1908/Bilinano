// GPL-3.0 · BiliTvBufferingIndicator.kt, PortraitVideoCoverLayer.kt
import Foundation

enum PlaybackNetworkSpeedPolicy {
    struct Telemetry:Sendable,Equatable {
        let speed,limit:Int
        let network,cached:Int
        var tracks = PlaybackParallelPolicy.Tracks()
        var hitRate:Int? {
            guard network >= 0,cached >= 0,network > 0 || cached > 0 else { return nil }
            return Int(100 * Double(cached) / (Double(cached) + Double(network)))
        }
        var measured:Reading? {
            speed > 0 ? Reading(bytesPerSecond:Int64(speed),estimated:false) : nil
        }
        var speedText:String { format(Int64(speed)) ?? "0 KB/s" }
        var limitText:String? { format(Int64(limit)) }
        func badge(ahead:Double) -> String {
            let value = ahead.isFinite ? max(0,ahead) : 0
            let duration = String(format:"%.1fs",locale:Locale(identifier:"en_US_POSIX"),value)
            return (limitText.map { "限速 " + $0 + " · " } ?? "") + "缓冲 " + duration + " · " + speedText
        }
    }
    struct Reading:Equatable,Sendable {
        let bytesPerSecond:Int64
        let estimated:Bool
    }
    struct Sample:Sendable {
        let eventCount:Int
        let started:Date?
        let bytes:Int64
        let time:TimeInterval
        let observedBitrate:Double
    }
    // Only compare samples from one AVPlayerItem and one access-log event.
    // An unchanged counter means no new bytes. Do not substitute a historical
    // bitrate for a stalled transfer, or the video's encoded/indicated rate.
    static func reading(_ sample:Sample,after previous:Sample?) -> Reading? {
        guard sample.eventCount > 0,sample.time.isFinite else { return nil }
        if let previous {
            guard sample.eventCount == previous.eventCount,sample.started == previous.started,
                  sample.time > previous.time else { return nil }
            if previous.bytes >= 0,sample.bytes >= 0 {
                guard sample.bytes > previous.bytes else { return nil }
                let elapsed = sample.time - previous.time
                guard elapsed <= 3 else { return nil }
                return value(Double(sample.bytes - previous.bytes) / elapsed,estimated:false)
            }
        }
        return value(sample.observedBitrate / 8,estimated:true)
    }
    private static func value(_ bytes:Double,estimated:Bool) -> Reading? {
        guard bytes.isFinite,bytes > 0,bytes < Double(Int64.max) else { return nil }
        return Reading(bytesPerSecond:max(Int64(bytes),1),estimated:estimated)
    }
    static func format(_ bytesPerSecond:Int64?) -> String? {
        guard let bytesPerSecond,bytesPerSecond > 0 else { return nil }
        let kb = Double(bytesPerSecond) / 1024
        let locale = Locale(identifier:"en_US_POSIX")
        if kb >= 1024 { return String(format:"%.1f MB/s",locale:locale,kb / 1024) }
        return String(format:kb < 10 ? "%.1f KB/s" : "%.0f KB/s",locale:locale,kb)
    }
    static func loadingText(_ label:String,bytesPerSecond:Int64?,estimated:Bool = false) -> String {
        var base = label.trimmingCharacters(in:.whitespacesAndNewlines)
        if !base.hasSuffix("...") && !base.hasSuffix("…") { base += "..." }
        guard let speed = format(bytesPerSecond) else { return base + " 0.00 KB/s" }
        return base + (estimated ? " 约 " : " ") + speed
    }
}
