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

    // Capture the exact foreground user action context before showing an
    // incoming offer. A switch of tab, audio owner, queue, item or playback
    // intent while reading the offer must invalidate the old confirmation.
    @MainActor struct Place {
        let host:Transport
        let replacesPlayback:Bool
        let scope:HistoryScope
        let tab:Int
        let route,mini,seat:UUID?
        let token:Token
        let prior:NearbyPlayback.Binding?
        let hasVideo:Bool
        let queue:[String]
        let watchingLater:Bool
        init(_ library:Library) {
            let active = library.activeVideo
            let source = active ?? library.listener
            host = source
            scope = library.historyScope
            tab = library.tab
            route = library.resumedVideo?.id
            mini = library.mini?.id
            seat = source.seat.detail
            token = source.nearbyReceiveToken
            prior = source.nearbyBinding(for:library)
            hasVideo = active != nil
            queue = source.playlist.map(\.key)
            watchingLater = source.watchLater
            replacesPlayback = active != nil || source.tapPlaybackIntent || source.playing ||
                source.busy || library.temporaryListening || (library.tab == 3 && source.source != nil)
        }
        func matches(_ library:Library) -> Bool {
            guard scope == library.historyScope,tab == library.tab,
                  route == library.resumedVideo?.id,mini == library.mini?.id,
                  host === (library.activeVideo ?? library.listener),
                  hasVideo == (library.activeVideo != nil),
                  token == host.nearbyReceiveToken,host.seat.detail == seat,
                  queue == host.playlist.map(\.key),watchingLater == host.watchLater,
                  !host.dlna.active,!host.dlna.busy,!host.inPictureInPicture,!host.requestingPicture,
                  !host.usingProjection,!host.player.isExternalPlaybackActive,
                  !host.portraitPager,!host.controlsLocked else { return false }
            if let route {
                guard let presented = library.resumedVideo,presented.session.engine === host,
                      route == seat,presented.session.scope == scope else { return false }
            }
            if hasVideo {
                guard host.nearbyReceiverFree,prior != nil,prior == host.nearbyBinding(for:library) else { return false }
                if let mini { return library.mini?.engine === host && host.seat.floating == mini }
                return host.seat.ownsDetail && host.nearbyOutputAttached
            }
            guard route == nil,mini == nil,!host.busy else { return false }
            return !host.tapPlaybackIntent || (prior != nil && prior == host.nearbyBinding(for:library))
        }
    }
    @MainActor private struct Previous {
        let media:Media
        let list:[Media]
        let order:NearbyVideoOrder?
        let later:Bool
        let position:Int
        let playing:Bool
        let route:UUID?
        init?(_ host:Transport,library:Library) {
            guard let source = host.source,host.nearbyReceiverFree,let binding = host.nearbyBinding(for:library)
            else { return nil }
            let seconds = host.player.currentTime().seconds
            guard host.live || (seconds.isFinite && seconds >= 0 && seconds < Double(Int.max)) else { return nil }
            media = source
            list = host.playlist
            order = host.nearbyVideoOrder
            later = host.watchLater
            position = host.live ? 0 : Int(seconds)
            playing = binding.playing
            route = library.resumedVideo?.id
        }
        func reopen(_ engine:Transport,in library:Library) {
            // Re-resolve using local permissions. Do not retain or reinstall
            // any of the previous stream URLs supplied by the platform.
            engine.discardNearbyOrder()
            engine.playlist = list
            engine.watchLater = later
            let cid = media.episode == 0 && media.cid > 0 ? media.cid : nil
            engine.start(media,library:library,jump:position,part:cid,forcedPlay:playing,
                         online:true,selectedEpisode:cid != nil)
            engine.reinstateNearbyOrder(order)
            engine.notice = "接力未完成，正在恢复原播放内容"
        }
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

        var nearbyListenID:UUID?
        var previous:Previous?
        init?(_ destination:Destination,library:Library,listen:Bool,video:Video,place:Place) {
            let media = destination.media
            self.library = library
            scope = library.historyScope
            key = media.key
            if listen {
                engine = library.listener
                seat = nil
                guard let id = library.prepareNearbyListener(media,video:video) else { return nil }
                nearbyListenID = id
                if let route = place.route,library.resumedVideo?.id == route { library.resumedVideo = nil }
            } else {
                let transport:Transport
                let route:MiniResume?
                if place.hasVideo,place.mini == nil {
                    guard let detail = place.seat,let saved = Previous(place.host,library:library) else { return nil }
                    transport = place.host
                    previous = saved
                    seat = detail
                    route = nil
                } else {
                    transport = Transport()
                    let session = MiniSession(engine:transport,scope:library.historyScope)
                    let next = MiniResume(session:session,media:media,expanded:false)
                    seat = next.id
                    transport.seat.enter(next.id)
                    route = next
                }
                engine = transport
                transport.discardNearbyOrder()
                transport.playlist = destination.queue
                transport.watchLater = false
                let cid = media.episode == 0 && media.cid > 0 ? media.cid : nil
                transport.start(media,library:library,jump:0,part:cid,forcedPlay:false,
                                online:true,selectedEpisode:cid != nil)
                transport.restoreNearbyOrder(video)
                if let route { library.resumedVideo = route }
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
                let expectedRoute = previous == nil ? seat : previous?.route
                return library.resumedVideo?.id == expectedRoute && engine.seat.detail == seat &&
                    library.activeVideo === engine && !engine.audioOnly && !engine.portraitPager
            }
            return library.listener === engine && engine.audioOnly && library.activeVideo == nil &&
                library.resumedVideo == nil && nearbyListenID != nil &&
                library.nearbyListenID == nearbyListenID && library.tab == 3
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
            if let id = nearbyListenID {
                library.cancelNearbyListener(id,keepingPlayback:engine.nearbyReceiveToken != token || engine.original?.key != key)
                return
            }
            guard owns else { return }
            if let previous {
                if NearbyReceive.available(library,scope:scope),engine.nearbyOutputAttached,
                   !UserDefaults.standard.bool(forKey:"privateMode") {
                    previous.reopen(engine,in:library)
                } else if started,engine.tapPlaybackIntent { engine.pause() }
                return
            }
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

    static func open(_ video:NearbyPolicy.Video,library:Library,listen:Bool,syncDanmaku:Bool,place:Place,
                     progress:@escaping @MainActor (Double) -> Void,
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
        let mayOpen:@MainActor () -> Bool = {
            active() && place.matches(library) && (!audio || !library.temporaryListening)
        }
        progress(0.28)
        guard let destination = await receive(while:mayOpen,operation:{
            try await resolve(video,scope:scope)
        }),mayOpen(),let receiver = Receiver(destination,library:library,listen:audio,video:video,place:place) else { return false }
        progress(0.46)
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
        progress(0.70)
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
        progress(0.92)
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
                        if let id = receiver.nearbyListenID {
                            guard library.confirmNearbyListener(id) else { return false }
                        }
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
