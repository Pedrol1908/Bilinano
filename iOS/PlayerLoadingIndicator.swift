// GPL-3.0 · PlayerLoadingIndicator and PortraitVideoCoverLayer
import SwiftUI
import AVFoundation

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
            ProgressView().tint(.white).accessibilityHidden(true)
            Text(message).font(.subheadline.monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.75).shadow(radius:2)
        }
        .allowsHitTesting(false)
        .task(id:watch) { await observe() }
    }
    // The task lives only while this indicator is visible. No extra network
    // requests, process-wide counters, retained media URLs or background timer.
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
            if let item,let sample = await snapshot(item) {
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
