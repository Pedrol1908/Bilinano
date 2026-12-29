// GPL-3.0 · PlayerLoadingIndicator and PortraitVideoCoverLayer
import SwiftUI
import AVFoundation
import ImageIO

// BiliTvAnimatedBufferingIndicator. Decode the bundled upstream animation
// once. The shared, immutable frames have no display link of their own.
private struct PlayerBufferingTV:View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @AppStorage("reduceMotion") private var reduced = false
    private struct AnimationFrames {
        let frames:[(end:Double,image:CGImage)]
        let duration:Double
        init?() {
            guard let url = Bundle.main.url(forResource:"bili_tv_buffering",withExtension:"webp"),
                  let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
            let count = CGImageSourceGetCount(source)
            guard (2...180).contains(count) else { return nil }
            var decoded:[(Double,CGImage)] = []
            var elapsed = 0.0,bytes = 0
            for index in 0..<count {
                guard let frame = CGImageSourceCreateImageAtIndex(source,index,nil) else { return nil }
                bytes += frame.bytesPerRow * frame.height
                guard bytes <= 16*1024*1024 else { return nil }
                let values = CGImageSourceCopyPropertiesAtIndex(source,index,nil) as? [String:Any]
                let webp = values?[kCGImagePropertyWebPDictionary as String] as? [String:Any]
                let seconds = (webp?[kCGImagePropertyWebPUnclampedDelayTime as String] as? NSNumber)?.doubleValue ??
                    (webp?[kCGImagePropertyWebPDelayTime as String] as? NSNumber)?.doubleValue ?? 0.1
                elapsed += seconds.isFinite && seconds >= 0.01 ? seconds : 0.1
                decoded.append((elapsed,frame))
            }
            frames = decoded
            duration = elapsed
        }
        func frame(at date:Date) -> CGImage {
            let offset = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:duration)
            return (frames.first { $0.end > offset } ?? frames[0]).image
        }
    }
    private static let sequence = AnimationFrames()
    private static let still = UIImage(named:"bili_tv_buffering_static")
    var body:some View {
        Group {
            if phase == .active,!reduceMotion,!reduced,let animation = Self.sequence {
                TimelineView(.animation(minimumInterval:1.0/30.0)) { timeline in
                    Image(decorative:animation.frame(at:timeline.date),scale:1)
                        .renderingMode(.template).resizable().scaledToFit()
                }
            } else if let image = Self.still {
                Image(uiImage:image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName:"tv").resizable().scaledToFit()
            }
        }.frame(width:32,height:32).foregroundStyle(.white).accessibilityHidden(true)
    }
}

struct PlayerLoadingIndicator:View {
    let engine:Transport
    let label:String
    var networkSpeedBytesPerSecond:Int64? = nil
    @Environment(\.scenePhase) private var phase
    @State private var reading:PlaybackNetworkSpeedPolicy.Reading?
    @State private var readingItem:ObjectIdentifier?
    private struct Watch:Equatable {
        let player:ObjectIdentifier
        let item:ObjectIdentifier?
        let active:Bool
    }
    private var watch:Watch {
        Watch(player:ObjectIdentifier(engine.player),item:engine.player.currentItem.map { ObjectIdentifier($0) },
              active:networkSpeedBytesPerSecond == nil && phase == .active && !engine.offline)
    }
    private var message:String {
        guard !engine.offline,!engine.requestingPicture,!engine.checkingMP4 else { return label }
        let current = watch
        let sample = current.active && current.item != nil && current.item == readingItem ? reading : nil
        return PlaybackNetworkSpeedPolicy.loadingText(label,
            bytesPerSecond:networkSpeedBytesPerSecond ?? sample?.bytesPerSecond,
            estimated:sample?.estimated == true)
    }
    var body:some View {
        VStack(spacing:8) {
            PlayerBufferingTV()
            Text(message).font(.subheadline.monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.75).shadow(radius:2)
        }
        .allowsHitTesting(false)
        .task(id:watch) { await observe() }
    }
    // Only poll the visible pair. Direct sources fall back to AVPlayer logs.
    private func snapshot(_ item:AVPlayerItem) async -> PlaybackNetworkSpeedPolicy.Sample? {
        await withCheckedContinuation { result in
            item.fetchAccessLog { log in
                guard let events = log?.events,let event = events.last else {
                    result.resume(returning:nil)
                    return
                }
                result.resume(returning:PlaybackNetworkSpeedPolicy.Sample(eventCount:events.count,
                    started:event.playbackStartDate,bytes:event.numberOfBytesTransferred,
                    time:ProcessInfo.processInfo.systemUptime,observedBitrate:event.observedBitrate))
            }
        }
    }
    @MainActor private func observe() async {
        guard !Task.isCancelled else { return }
        reading = nil
        readingItem = nil
        guard watch.active else { return }
        weak var lastItem:AVPlayerItem?
        var previous:PlaybackNetworkSpeedPolicy.Sample?
        while !Task.isCancelled,watch.active {
            let item = engine.player.currentItem
            if item !== lastItem {
                previous = nil
                lastItem = item
            }
            let next:PlaybackNetworkSpeedPolicy.Reading?
            if let pair = engine.transferPair,let sample = await engine.transferSample(pair) {
                next = sample.measured
                previous = nil
            } else if let item,let sample = await snapshot(item) {
                guard !Task.isCancelled,watch.active,engine.player.currentItem === item else { return }
                next = PlaybackNetworkSpeedPolicy.reading(sample,after:previous)
                previous = sample
            } else {
                previous = nil
                next = nil
            }
            guard !Task.isCancelled,watch.active else { return }
            if item !== engine.player.currentItem { continue }
            let current = item.map { ObjectIdentifier($0) }
            if readingItem != current { readingItem = current }
            if reading != next { reading = next }
            do { try await Task.sleep(for:.milliseconds(850)) } catch { return }
        }
    }
}
