// GPL-3.0 · NearbyPlaybackBridge, NearbyPlaybackProgress and NearbyHandoffHost.
import AVFoundation
import Combine
import Foundation
import Observation
import Synchronization
import UIKit

// One instance per outgoing handoff or incoming pull. No private media URL,
// account information or player reference crosses the protocol boundary.
@MainActor final class NearbyPlayback {
    struct Binding:Equatable {
        let scope:HistoryScope
        let iteration,pair,route:UUID
        let player,item:ObjectIdentifier
        let audio:ObjectIdentifier?
        let key:String
        let seek,intent:UInt
        let command:Int
        let playing:Bool
        let rate:Float
        let audioOnly,portrait:Bool
        let seat:VideoSeat
        let watchLater:Bool
        let quality,completion:Int
        let listenMode:String
        let shuffled:Bool
    }

    private final class Cancellation:Sendable {
        let changed = Mutex<Bool>(false)
    }
    private weak var library:Library?
    private weak var engine:Transport?
    private let original:Binding
    private let first:NearbyPolicy.Video
    private let started:TimeInterval
    private let cancellation = Cancellation()
    private var events = Set<AnyCancellable>()

    private static func current(_ library:Library) -> Transport? {
        guard UIApplication.shared.applicationState == .active,library.ready,
              !library.showLogin,!library.privacy.locked,!library.privacy.busy,
              !UserDefaults.standard.bool(forKey:"privateMode"),
              library.pictureOwner == nil else { return nil }
        if let video = library.activeVideo {
            if let full = library.resumedVideo {
                guard full.session.engine === video,full.id == video.seat.detail else { return nil }
            }
            return video.audioOnly ? nil : video
        }
        guard library.resumedVideo == nil,library.listener.audioOnly,!library.listeningOffline,library.mini == nil,
              !library.listeningNearby || library.nearbyListenConfirmed else { return nil }
        return library.listener
    }

    init?(library:Library) {
        guard let engine = Self.current(library),let binding = engine.nearbyBinding(for:library),
              let item = engine.player.currentItem,
              let first = Self.read(engine,library:library,binding:binding,includeQueue:true) else { return nil }
        self.library = library
        self.engine = engine
        original = binding
        self.first = first
        started = ProcessInfo.processInfo.systemUptime

        // The user can change a speed and restore it before the peer replies.
        // A single such event revokes this request, even if the final value matches.
        let stop = cancellation
        withObservationTracking {
            _ = engine.rate
            _ = engine.audioOnly
            _ = engine.controlsLocked
            _ = engine.dlna.sessionID
            _ = engine.dlna.busy
            _ = library.historyScope
            _ = library.showLogin
            _ = library.privacy.locked
        } onChange: {
            stop.changed.withLock { $0 = true }
        }
        let center = NotificationCenter.default
        center.publisher(for:AVPlayerItem.timeJumpedNotification,object:item)
            .merge(with:center.publisher(for:AVPlayerItem.didPlayToEndTimeNotification,object:item))
            .merge(with:center.publisher(for:UIApplication.willResignActiveNotification))
            .sink { _ in stop.changed.withLock { $0 = true } }
            .store(in:&events)
    }

    static func presence(library:Library) -> NearbyPolicy.Video? {
        guard let engine = current(library),let binding = engine.nearbyBinding(for:library) else { return nil }
        return read(engine,library:library,binding:binding,includeQueue:false)
    }

    func latest() -> NearbyPolicy.Video? {
        guard !Task.isCancelled,!cancellation.changed.withLock({ $0 }),
              let library,let engine,Self.current(library) === engine,
              let binding = engine.nearbyBinding(for:library),binding == original,
              let video = Self.read(engine,library:library,binding:binding,includeQueue:true),
              first.stillPlaying(video,elapsed:ProcessInfo.processInfo.systemUptime - started),
              first.queue?.playMode == video.queue?.playMode,
              first.queue?.externalSource == video.queue?.externalSource,
              !cancellation.changed.withLock({ $0 }) else {
            cancellation.changed.withLock { $0 = true }
            return nil
        }
        return video
    }

    // The protocol calls this only after the peer confirms playback. Never
    // suspend between reacquiring the initial instance and pausing both tracks.
    @discardableResult func pauseIfCurrent() -> Bool {
        guard let engine,let video = latest(),video.playing else { return false }
        guard cancellation.changed.withLock({ changed in
            guard !changed else { return false }
            changed = true
            return true
        }) else { return false }
        events.removeAll()
        engine.pause()
        return true
    }

    private static func image(_ raw:String) -> String {
        let trusted = NearbyPolicy.cover(raw)
        guard !trusted.isEmpty,var url = URLComponents(string:trusted) else { return "" }
        url.query = nil
        url.fragment = nil
        return NearbyPolicy.cover(url.string ?? "")
    }
    private static func quality(_ id:Int) -> Int { (1...100_000).contains(id) ? id : 0 }

    private static func read(_ engine:Transport,library:Library,binding:Binding,
                             includeQueue:Bool) -> NearbyPolicy.Video? {
        guard let media = engine.source,media.kind == .video || media.kind == .live else { return nil }
        var video = NearbyPolicy.Video()
        video.playing = binding.playing
        video.updatedAtMs = Int(Date().timeIntervalSince1970 * 1000)
        video.title = NearbyPolicy.clean(media.title,200)
        video.cover = image(media.cover)
        let preferences = UserDefaults.standard
        if engine.live {
            guard !binding.audioOnly else { return nil }
            video.mediaType = "live"
            video.roomId = media.room
            video.uname = NearbyPolicy.clean(media.name,64)
            video.qualityId = quality(engine.liveQuality)
            if video.qualityId > 0 {
                let label = engine.liveQualities.first { $0.qn == video.qualityId }?.desc ?? LiveQuality.label(video.qualityId)
                video.qualityLabel = NearbyPolicy.clean(label,24)
            }
            video.danmakuEnabled = preferences.object(forKey:"liveDanmaku") as? Bool ?? true
            return video.valid ? video : nil
        }
        // The AVPlayer clock, not the periodically sampled UI counter or
        // pending seek target, owns the position sent in the commit message.
        let time = engine.player.currentTime()
        guard time.isNumeric,time.seconds.isFinite,time.seconds <= 604_800,
              !engine.duration.isFinite || engine.duration <= 0 || time.seconds < engine.duration else { return nil }
        video.positionMs = Int(max(0,time.convertScale(1000,method:.roundTowardZero).value))
        video.speed = min(4,max(0.25,binding.rate))
        video.bvid = NearbyPolicy.bv(media.bv) ? media.bv : ""
        video.cid = max(0,media.cid)
        if media.episode > 0 {
            guard !binding.audioOnly else { return nil }
            video.mediaType = "bangumi"
            video.seasonId = media.season
            video.epId = media.episode
        }
        video.audioOnly = binding.audioOnly
        if !binding.audioOnly {
            video.qualityId = quality(engine.quality)
            if video.qualityId > 0 {
                video.qualityLabel = NearbyPolicy.clean(Pai.quality[video.qualityId] ?? "",24)
            }
            video.danmakuEnabled = media.episodeHidesBullets == true ? false :
                (preferences.object(forKey:"danmaku") as? Bool ?? true)
        }
        if let sound = engine.currentAudio {
            video.audioQualityId = quality(sound.id)
            if video.audioQualityId > 0 { video.audioQualityLabel = NearbyPolicy.clean(sound.label,24) }
        }
        let language = engine.language.trimmed
        if language.utf16.count <= 16,Translation.valid(language) {
            video.audioLang = language
            video.audioLangLabel = NearbyPolicy.clean(engine.languages.first { $0.id == language }?.name ?? "",24)
        }
        guard video.valid else { return nil }
        if includeQueue { video.queue = queue(for:video,source:media,engine:engine,library:library) }
        return video.valid ? video : nil
    }

    private static func row(_ media:Media) -> NearbyPolicy.Item {
        var item = NearbyPolicy.Item()
        guard media.kind == .video,media.interactive != true,media.episodeRestriction == nil else { return item }
        item.bvid = NearbyPolicy.bv(media.bv) ? media.bv : ""
        item.cid = max(0,media.cid)
        item.title = NearbyPolicy.clean(media.title,120)
        item.cover = image(media.cover)
        item.owner = NearbyPolicy.clean(media.name,48)
        item.duration = max(0,media.duration)
        if media.episode > 0 {
            item.isBangumi = true
            item.seasonId = media.season
            item.epId = media.episode
        }
        return item
    }

    private static func queue(for video:NearbyPolicy.Video,source:Media,engine:Transport,
                              library:Library) -> NearbyPolicy.Queue? {
        let mode:String
        if engine.audioOnly {
            let order = library.listenOrder
            mode = order.mode == .one ? order.mode.rawValue : order.shuffled ? "SHUFFLE" : order.mode.rawValue
        } else if engine.nearbyVideoOrder?.shuffled == true {
            mode = "SHUFFLE"
        } else {
            switch engine.playbackCompletion {
            case .repeatOne:mode = "REPEAT_ONE"
            case .loop:mode = "REPEAT_ALL"
            default:mode = "SEQUENTIAL"
            }
        }
        func window(_ entries:[Media],external:String = "",order:String? = nil) -> NearbyPolicy.Queue? {
            guard entries.count > 1,
                  let match = EpisodeGuide.playbackIndex(of:source,in:entries,
                      external:!external.isEmpty || engine.nearbyVideoOrder != nil || engine.audioOnly)
                  else { return nil }
            let end = min(entries.count,max(0,match-6)+24)
            let begin = max(0,end-24)
            // Bound data conversion even for a collection with thousands of entries.
            let rows = entries[begin..<end].map { row($0) }
            return NearbyPolicy.Queue.window(rows,index:match-begin,mode:order ?? mode,external:external,video:video)
        }
        if engine.audioOnly {
            let origin = library.nearbyListenExternal ?? (library.listeningLater ? "WATCH_LATER" : "UNKNOWN")
            if let result = window(library.queue,external:origin) {
                return result
            }
        } else if !engine.playlist.isEmpty {
            let origin = engine.nearbyVideoOrder?.external ?? (engine.watchLater ? "WATCH_LATER" : source.episode > 0 ? "" : "UNKNOWN")
            if let result = window(engine.playlist,external:origin) { return result }
        }
        if source.episode == 0,!engine.watchLater {
            let parts = engine.playbackParts
            if parts.count > 1,let match = parts.firstIndex(where:{ $0.id == source.cid }) {
                let end = min(parts.count,max(0,match-6)+24)
                let begin = max(0,end-24)
                let rows = parts[begin..<end].map { part -> NearbyPolicy.Item in
                    guard part.id > 0 else { return NearbyPolicy.Item() }
                    var entry = source
                    entry.cid = part.id
                    entry.title = part.title.trimmed.or(source.title)
                    entry.duration = part.duration
                    entry.cover = part.cover.trimmed.or(source.cover)
                    return row(entry)
                }
                if let result = NearbyPolicy.Queue.window(rows,index:match-begin,mode:mode,external:"",video:video) {
                    return result
                }
            }
        }
        guard !engine.audioOnly,engine.playlist.isEmpty,!engine.watchLater else { return nil }
        if let result = window(engine.episodeGuide.continuation(source)) { return result }
        guard engine.canShowDrawer else { return nil }
        let queued = engine.upcoming
        guard let selected = queued.current,VideoUpNext.matches(selected,source) else { return nil }
        let order = mode == "REPEAT_ONE" ? mode : queued.shuffled ? "SHUFFLE" : queued.loop ? "REPEAT_ALL" : mode
        return window(queued.lineup,order:order)
    }
}
