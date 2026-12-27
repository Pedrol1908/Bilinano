// GPL-3.0 · NearbyPlaybackBridge / NearbyHandoffHost / NearbyPlaybackProgress.
import AVFoundation
import Foundation
import UIKit

@MainActor enum NearbyReceive {
    typealias Video = NearbyPolicy.Video
    struct Token:Equatable {
        let iteration:UUID
        let intent,seek:UInt
        let rate:Float
    }
    private struct Destination:Sendable {
        let media:Media
        let queue:[Media]
    }
    private static var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    // The peer never provides a playable URL or a credential. Transport
    // resolves fresh metadata, exact CID and playable streams locally.
    private static func ordinary(_ bvid:String,cid:Int,title:String,cover:String,owner:String) -> Media? {
        guard NearbyPolicy.bv(bvid),cid >= 0 else { return nil }
        let bv = "BV" + String(bvid.dropFirst(2))
        return Media(Wire(["bvid":bv,"cid":cid,"title":NearbyPolicy.clean(title,200).or(bv),
                           "pic":NearbyPolicy.cover(cover),"author":NearbyPolicy.clean(owner,64)]))
    }
    private static func playlist(_ video:Video,media:Media) -> [Media] {
        guard let queue = video.queue,queue.valid(for:video),queue.items.count > 1 else { return [] }
        var keys = Set<String>()
        var rows:[Media] = []
        for (index,item) in queue.items.enumerated() {
            guard !item.isBangumi else { return [] }
            let row:Media
            if index == queue.currentIndex { row = media }
            else {
                guard let other = ordinary(item.bvid,cid:item.cid,title:item.title,cover:item.cover,
                                           owner:item.owner) else { return [] }
                row = other
            }
            guard keys.insert(row.key).inserted else { return [] }
            rows.append(row)
        }
        // A same-BV list is a window into the local parts. Replacing the
        // entire list with that window would discard the remaining parts.
        return !queue.isExternal && rows.allSatisfy({ $0.id == media.id }) ? [] : rows
    }
    private static func resolve(_ video:Video,scope:HistoryScope) async throws -> Destination {
        let title = NearbyPolicy.clean(video.title,200)
        switch video.mediaType {
        case "video":
            if let media = ordinary(video.bvid,cid:video.cid,title:title,cover:video.cover,owner:video.uname) {
                return Destination(media:media,queue:playlist(video,media:media))
            }
        case "bangumi":
            guard let season = Media(Wire(["season_id":video.seasonId,"title":title]),kind:.season) else { break }
            let catalog = try await Service.shared.seasonCatalog(season,scope:scope)
            try Task.checkCancellation()
            guard let group = catalog.group(for:video.epId),
                  let media = group.playlist.first(where:{ $0.episode == video.epId && $0.season == video.seasonId }),
                  video.cid == 0 || video.cid == media.cid,
                  video.bvid.isEmpty || media.bv.isEmpty || video.bvid.lowercased() == media.bv.lowercased() else { break }
            return Destination(media:media,queue:group.playlist)
        case "live":
            let data = Wire(["roomid":video.roomId,"title":title,"uname":NearbyPolicy.clean(video.uname,64),
                             "cover":NearbyPolicy.cover(video.cover)])
            if let media = Media(data,kind:.live) { return Destination(media:media,queue:[]) }
        default:break
        }
        throw NearbyPolicy.Issue.invalid
    }

    // Both RPC and season lookup can outlive a cancelled connection. The
    // worker hands back data only; it cannot start, seek or pause any player.
    @MainActor private final class Reply<Value> {
        var result:Value?
        var finished = false
    }
    private static func receive<Value:Sendable>(
        while allowed:@escaping @MainActor () -> Bool,
        operation:@escaping @MainActor () async throws -> Value
    ) async -> Value? {
        guard allowed() else { return nil }
        let reply = Reply<Value>()
        let worker = Task { @MainActor [weak reply] in
            guard !Task.isCancelled,allowed() else { reply?.finished = true; return }
            let result = try? await operation()
            guard !Task.isCancelled else { return }
            reply?.result = result
            reply?.finished = true
        }
        defer { worker.cancel() }
        while allowed() {
            if reply.finished { return reply.result }
            do { try await Task.sleep(for:.milliseconds(60)) } catch { return nil }
        }
        return nil
    }

    private static func available(_ library:Library,scope:HistoryScope) -> Bool {
        UIApplication.shared.applicationState == .active && library.ready &&
        scope.accepts(library.historyScope,loggedIn:library.account?.id) &&
        !library.privacy.locked && !library.privacy.busy && !library.showLogin &&
        !UserDefaults.standard.bool(forKey:"privateMode") &&
        library.pictureOwner == nil && library.sleepFinished == nil
    }

    @MainActor private final class Receiver {
        let library:Library
        let scope:HistoryScope
        let engine:Transport
        let seat:UUID?
        let key:String
        var token:Token
        var item:AVPlayerItem?
        var pair:UUID?
        var started = false

        init(_ destination:Destination,library:Library,listen:Bool) {
            let media = destination.media
            self.library = library
            scope = library.historyScope
            key = media.key
            if listen {
                engine = library.listener
                seat = nil
                library.prepareNearbyListener(media)
            } else {
                let transport = Transport()
                let session = MiniSession(engine:transport,scope:library.historyScope)
                let route = MiniResume(session:session,media:media,expanded:false)
                seat = route.id
                engine = transport
                transport.seat.enter(route.id)
                transport.playlist = destination.queue
                let cid = media.episode == 0 && media.cid > 0 ? media.cid : nil
                transport.start(media,library:library,jump:0,part:cid,forcedPlay:false,
                                online:true,selectedEpisode:cid != nil)
                // Reuse the normal player restoration route. DetailPlayer
                // attaches its output without starting a second transport.
                library.resumedVideo = route
            }
            token = engine.nearbyReceiveToken
        }
        var owns:Bool {
            guard library.historyScope == scope,engine.nearbyReceiveToken == token,
                  engine.source?.key == key,engine.original?.key == key,
                  engine.nearbyReceiverFree,library.mini == nil,
                  item == nil || engine.player.currentItem === item,
                  pair == nil || engine.logPair == pair else { return false }
            if let seat {
                return library.resumedVideo?.id == seat && engine.seat.detail == seat &&
                    library.activeVideo === engine && !engine.audioOnly && !engine.portraitPager
            }
            return library.listener === engine && engine.audioOnly && library.activeVideo == nil &&
                library.resumedVideo == nil && !library.temporaryListening && library.tab == 3
        }
        var preparing:Bool {
            owns && !engine.tapPlaybackIntent && engine.player.rate == 0 && engine.error == nil &&
                engine.player.status != .failed && engine.player.currentItem?.status != .failed
        }
        func bind() -> NearbyPlayback.Binding? {
            guard engine.nearbyOutputAttached,let current = engine.nearbyBinding(for:library),
                  !current.playing,let asset = engine.player.currentItem else { return nil }
            pair = current.pair
            item = asset
            return current
        }
        func commit(_ video:Video,binding:NearbyPlayback.Binding) -> Bool {
            guard preparing,engine.commitNearbyPlayback(video,expected:binding,app:library) else { return false }
            started = true
            token = engine.nearbyReceiveToken
            return true
        }
        func abandon() {
            // An unrelated replacement, local play command, manual seek or
            // navigation takes ownership immediately, even on the same CID.
            guard owns else { return }
            if started {
                if engine.tapPlaybackIntent { engine.pause() }
            } else if preparing && !engine.ready {
                if let seat {
                    _ = engine.seat.leave(seat,to:nil)
                    library.resumedVideo = nil
                }
                engine.stop()
            }
        }
    }

    static func open(_ video:NearbyPolicy.Video,library:Library,listen:Bool,syncDanmaku:Bool,
                     latest:@escaping @MainActor () async throws -> NearbyPolicy.Video,
                     valid:@escaping @MainActor () -> Bool) async -> Bool {
        let scope = library.historyScope
        let deadline = now + 45
        let live = video.mediaType == "live"
        let audio = listen && video.mediaType == "video"
        let active:@MainActor () -> Bool = {
            !Task.isCancelled && now < deadline && valid() && available(library,scope:scope)
        }
        guard video.valid,active(),!audio || !library.temporaryListening else { return false }
        let tab = library.tab
        let mini = library.mini?.id
        let prior = library.activeVideo ?? library.listener
        let priorToken = prior.nearbyReceiveToken
        let mayOpen:@MainActor () -> Bool = {
            active() && library.resumedVideo == nil && library.mini?.id == mini && library.tab == tab &&
            (library.activeVideo == nil || library.mini?.engine === library.activeVideo) &&
            (library.activeVideo ?? library.listener) === prior && prior.nearbyReceiveToken == priorToken &&
            !prior.dlna.active && !prior.dlna.busy && !prior.inPictureInPicture &&
            !prior.requestingPicture && !prior.usingProjection && !prior.player.isExternalPlaybackActive &&
            (!audio || !library.temporaryListening)
        }
        guard let destination = await receive(while:mayOpen,operation:{
            try await resolve(video,scope:scope)
        }),mayOpen() else { return false }
        let receiver = Receiver(destination,library:library,listen:audio)
        var confirmed = false
        defer { if !confirmed { receiver.abandon() } }
        let engine = receiver.engine
        let preference = live ? "liveDanmaku" : "danmaku"
        let defaults = UserDefaults.standard
        let initialDM = defaults.object(forKey:preference) as? Bool
        var ready:NearbyPlayback.Binding?
        while active() && receiver.preparing {
            if let binding = receiver.bind() { ready = binding; break }
            do { try await Task.sleep(for:.milliseconds(120)) } catch { return false }
        }
        guard let binding = ready,active(),receiver.preparing else { return false }
        let committed:Video
        if live { committed = video }
        else {
            let unchanged:@MainActor () -> Bool = {
                active() && receiver.preparing && engine.nearbyBinding(for:library) == binding
            }
            guard let sample = await receive(while:unchanged,operation:latest),unchanged(),
                  sample.valid,sample.key == video.key,sample.audioOnly == video.audioOnly,
                  sample.playing == video.playing,sample.speed == video.speed else { return false }
            committed = sample
        }
        guard active(),receiver.commit(committed,binding:binding) else { return false }
        let started = now
        var previous:(binding:NearbyPlayback.Binding,position:Double,time:TimeInterval)?
        while active() && receiver.owns && engine.tapPlaybackIntent && engine.error == nil {
            let time = now
            if engine.nearbyOutputPlaying,let current = engine.nearbyBinding(for:library),current.playing {
                let position = engine.player.currentTime().seconds
                guard position.isFinite,position >= 0 else { return false }
                if !live {
                    let delta = position - Double(committed.positionMs) / 1000
                    guard abs(current.rate - committed.speed) < 0.01,delta >= -3,
                          delta <= (time - started) * Double(committed.speed) + 3 else { return false }
                }
                if let previous {
                    guard previous.binding == current else { return false }
                    let elapsed = time - previous.time
                    let progress = position - previous.position
                    guard progress >= -0.05,progress < elapsed * Double(current.rate) + 0.45 else { return false }
                    if elapsed >= 0.16,progress >= 0.10 * Double(current.rate) {
                        guard active(),receiver.owns else { return false }
                        if syncDanmaku,!audio,engine.source?.episodeHidesBullets != true,
                           let enabled = committed.danmakuEnabled ?? video.danmakuEnabled,
                           (defaults.object(forKey:preference) as? Bool) == initialDM {
                            defaults.set(enabled,forKey:preference)
                        }
                        confirmed = true
                        return true
                    }
                } else { previous = (current,position,time) }
            } else { previous = nil }
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return false }
        }
        return false
    }
}
