// GPL-3.0 · PlaybackPositionState, PlaybackWindowVisibility, VideoPlayerSection,
// PortraitSubtitleOverlay and PiliSubtitleTools.
import SwiftUI
import AVFoundation
import Combine

struct CaptionPlaybackClock<Content:View>:View {
    let engine:Transport
    let content:(Double)->Content
    @AppStorage("captionWords") private var highlightWords = true
    @Environment(\.scenePhase) private var phase

    private struct Document:Equatable {
        let media:CaptionClockPolicy.Part?
        let session,revision:UUID
        let first,second:String?
        let words:Bool
    }
    private struct Index {
        let document:Document
        let timeline:CaptionClockPolicy
    }
    private struct Drive:Equatable {
        let document:Document
        let player:ObjectIdentifier
        let surface:CaptionClockPolicy.Surface
        let seek:UInt
        let waiting,indexed:Bool
        let shift:Double
    }
    private struct Reading {
        let drive:Drive
        let item:ObjectIdentifier
        let seconds:Double
    }
    @State private var index:Index?
    @State private var reading:Reading?
    private var document:Document {
        let session = engine.subtitles
        return .init(media:engine.source.map(CaptionClockPolicy.Part.init),session:session.identity,revision:session.timingRevision,
                     first:session.mode.first ? session.primary?.id : nil,
                     second:session.mode.second ? session.secondary?.id : nil,words:highlightWords)
    }
    private func buildIndex(_ key:Document) async {
        guard index?.document != key,document == key else { return }
        let session = engine.subtitles
        let first = key.first == nil ? [] : session.rows(session.primary)
        let second = key.second == nil ? [] : session.rows(session.secondary)
        let job = Task.detached(priority:.userInitiated) {
            CaptionClockPolicy(primary:first,secondary:second,words:key.words)
        }
        let timeline = await withTaskCancellationHandler(operation:{ await job.value },onCancel:{ job.cancel() })
        guard !Task.isCancelled,document == key else { return }
        index = Index(document:key,timeline:timeline)
    }
    private func drive(_ key:Document) -> Drive {
        // A paused AVKit transition may emit no rate or time jump. Read
        // the player again on both sides, retaining the cue index.
        let surface = CaptionClockPolicy.Surface(output:engine.outputRevision,full:engine.inFullScreen,
            portrait:engine.portraitPager,active:phase == .active,frame:engine.firstFrame)
        return .init(document:key,player:ObjectIdentifier(engine.player),surface:surface,seek:engine.seekRevision,
              waiting:engine.captionSeekPending,indexed:index?.document == key,shift:engine.subtitles.offset)
    }
    // One conflated wake channel for both subtitle tracks. Notifications
    // never touch UI state or pass AVKit objects between threads. The main
    // actor always samples the latest item and time after the event.
    private func follow(_ key:Drive) async {
        let player = engine.player
        guard ObjectIdentifier(player) == key.player,!Task.isCancelled else { return }
        let timeline = index?.document == key.document ? index?.timeline : nil
        let (events,wake) = AsyncStream<Void>.makeStream(bufferingPolicy:.bufferingNewest(1))
        let listeners:[AnyCancellable] = [
            player.publisher(for:\.currentItem,options:[.new]).sink { _ in wake.yield(()) },
            player.publisher(for:\.rate,options:[.new]).sink { _ in wake.yield(()) },
            player.publisher(for:\.timeControlStatus,options:[.new]).sink { _ in wake.yield(()) },
            NotificationCenter.default.publisher(for:AVPlayerItem.timeJumpedNotification)
                .receive(on:RunLoop.main).sink { note in
                    if let item = note.object as? AVPlayerItem,item === player.currentItem { wake.yield(()) }
                },
            NotificationCenter.default.publisher(for:AVPlayerItem.didPlayToEndTimeNotification)
                .receive(on:RunLoop.main).sink { note in
                    if let item = note.object as? AVPlayerItem,item === player.currentItem { wake.yield(()) }
                }
        ]
        var timer:Task<Void,Never>?
        defer {
            timer?.cancel()
            for listener in listeners { listener.cancel() }
            wake.finish()
        }
        wake.yield(())
        for await _ in events {
            timer?.cancel()
            timer = nil
            guard !Task.isCancelled,phase != .background,drive(document) == key,
                  key.document.media == engine.subtitles.part,engine.ready,engine.error == nil else { return }
            guard let item = player.currentItem else { reading = nil; continue }
            // The existing media-time getter honors a pending scrub and has
            // no danmaku offset. CaptionOverlay applies its own offset once.
            let seconds = engine.bulletMediaTime
            guard seconds.isFinite,seconds >= 0 else { reading = nil; continue }
            reading = Reading(drive:key,item:ObjectIdentifier(item),seconds:seconds)
            guard !key.waiting,player.timeControlStatus == .playing,player.rate > 0 else { continue }
            let delay = timeline?.delay(seconds:seconds,offset:key.shift,speed:Double(player.rate))
                ?? CaptionClockPolicy.intervalMS
            timer = Task {
                do { try await Task.sleep(for:.milliseconds(delay)) } catch { return }
                if !Task.isCancelled { wake.yield(()) }
            }
        }
    }
    private func position(_ key:Drive) -> Double? {
        guard let item = engine.player.currentItem else { return nil }
        guard let reading,reading.drive == key,
              ObjectIdentifier(item) == reading.item else { return engine.bulletMediaTime }
        return reading.seconds
    }
    var body:some View {
        let session = engine.subtitles
        let key = document
        let current = drive(key)
        let available = (session.mode.first && !session.rows(session.primary).isEmpty) ||
            (session.mode.second && !session.rows(session.secondary).isEmpty)
        // A visible split window need not have input focus. No timer or
        // observer remains when its host is detached, covered or backgrounded.
        if phase != .background,available,engine.ready,engine.error == nil,
           key.media != nil,key.media == session.part,!engine.storySwitching {
            ZStack {
                if let seconds = position(current) { content(seconds) }
            }
            .task(id:key) { await buildIndex(key) }
            .task(id:current) { await follow(current) }
            .onDisappear { reading = nil }
        }
    }
}
