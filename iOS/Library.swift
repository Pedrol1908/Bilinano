// GPL-3.0 · HistoryPlaybackPolicy, VideoNoteModels, WatchLaterRepository,
// DownloadAssetPolicy, OfflineVideoRoutingPolicy and the BiliPai listen queue.
import SwiftUI
import Observation

struct Memo: Codable, Identifiable {
    let id: UUID
    let item: Media
    let second: Int
    var text: String
}

extension SavedVideo {
    var folder: URL { LibraryFiles.folder.appendingPathComponent(id) }
    var video: URL { folder.appendingPathComponent("video.mp4") }
    var audio: URL? { separateAudio ? folder.appendingPathComponent("audio.m4a") : nil }
    var playableFiles:Bool {
        func readable(_ file:URL,expected:Int64?) -> Bool {
            let manager = FileManager.default
            guard manager.isReadableFile(atPath:file.path),
                  let attrs = try? manager.attributesOfItem(atPath:file.path),
                  (attrs[.type] as? FileAttributeType) == .typeRegular,
                  let bytes = attrs[.size] as? NSNumber else { return false }
            return bytes.int64Value > 0 && (expected == nil || bytes.int64Value == expected)
        }
        return CacheJob.valid(item) && readable(video,expected:resources?.videoTrackBytes) &&
            (audio.map { readable($0,expected:resources?.audioTrackBytes) } ?? true)
    }
}

enum LibraryFiles {
    static let folder = URL.applicationSupportDirectory.appendingPathComponent("BiliPai", isDirectory: true)
    static func read<T: Decodable>(_ type: T.Type, name: String) -> T? {
        guard let bytes = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }
    static func write<T: Encodable>(_ value: T, name: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

private struct Shelf: Codable {
    var history: [Media] = []
    var notes: [Memo] = []
    var queue: [Media] = []
    var lastListen:ListenBookmark?
    var listenNext:String?
    var listenRepeat:String?
    var listenShuffle:Bool?
    var listenVideoBlacklistV1:ListenBlacklistPolicy.Store?
    var recentSeasons:[Int]?
    var descendingSeasons:[Int]?
    var terms: [String] = []
}

@MainActor @Observable final class Library {
    let privacy = PrivacySession()
    let playbackRelease = PlaybackRelease()
    @ObservationIgnored var pictureOwner:Transport.PictureSession?
    var sleepFinished:SleepTimer.Finished?
    @ObservationIgnored var playbackMute = PlayerMuteSession()
    @ObservationIgnored weak var activeVideo:Transport?
    @ObservationIgnored weak var remoteOwner:Transport?
    var miniWindows = MiniWindowRouting()
    var mini:MiniSession? {
        didSet {
            if let mini { miniWindows.route(mini.id,scene:mini.origin) }
        }
    }
    var resumedVideo:MiniResume? {
        didSet {
            if let session = resumedVideo?.session { miniWindows.route(session.id,scene:session.origin) }
        }
    }
    func miniHost(_ id:UUID,controls engine:Transport?) -> Bool {
        guard let engine else { return miniWindows.front == id }
        if let mini,mini.engine === engine { return miniWindows.owns(id,session:mini.id) }
        if let session = resumedVideo?.session,session.engine === engine {
            return miniWindows.owns(id,session:session.id)
        }
        if let scene = engine.miniSceneID { return miniWindows.belongs(id,scene:scene) }
        return miniWindows.front == id
    }
    func attachMiniWindow(_ id:UUID,scene:String,foreground:Bool,key:Bool) {
        let previous = miniWindows.owner
        miniWindows.attach(id,scene:scene,foreground:foreground,key:key)
        // A new root in the same scene can mount before the old one disappears.
        if previous != nil,previous != miniWindows.owner { moveResumedWindow() }
    }
    func disconnectMiniWindow(_ scene:String) {
        let previous = miniWindows.owner
        let retired = miniWindows.scene(previous) == scene
        miniWindows.disconnect(scene)
        if retired,previous != miniWindows.owner { moveResumedWindow() }
    }
    private func moveResumedWindow() {
        guard let current = resumedVideo else { return }
        let engine = current.session.engine
        guard engine.seat.detail == current.id,activeVideo === engine,let media = engine.source,
              current.session.scope == historyScope,!privacy.locked else {
            if current.pictureClaim != nil || pictureOwner == nil { resumedVideo = nil }
            return
        }
        let next = MiniResume(session:current.session,media:media,expanded:current.expanded,
                              pictureClaim:current.pictureClaim)
        if engine.inPictureInPicture || engine.requestingPicture || pictureOwner != nil {
            // Even with no replacement window yet, revoke the retiring
            // detail's seat now. The existing AVKit timeout still applies.
            guard engine.movePictureRestore(current,to:next) else { return }
        } else {
            guard let host = miniWindows.owner,miniWindows.owns(host,session:current.session.id) else { return }
        }
        engine.seat.enter(next.id)
        resumedVideo = next
    }
    // The listener has no video window. Use App's aggregate phase, not
    // the phase of a scene unrelated to the currently playing queue.
    @ObservationIgnored private var miniAppInBackground = false
    func miniApplicationChanged(_ phase:ScenePhase) {
        guard phase == .active || phase == .background else { return }
        let background = phase == .background
        guard miniAppInBackground != background else { return }
        miniAppInBackground = background
        guard activeVideo == nil,listener.audioOnly else { return }
        if background { listener.applyExitBehavior(.read(),backgrounded:true) }
        else { listener.refreshSleepTimerAfterWake() }
    }
    private(set) var audioBarSession:AudioBarPolicy.Session?
    private var audioEntryOrigin:AudioBarPolicy.Origin?
    private var priorListenTab = 0
    private var audioBarAllowed:Bool {
        ready && !privacy.locked && !temporaryListening &&
            !UserDefaults.standard.bool(forKey:"privateMode") &&
            UserDefaults.standard.object(forKey:AudioBarPolicy.enabledKey) as? Bool != false
    }
    func clearAudioBar() { audioBarSession = nil }
    func startAudioBar(listenerID:UUID?) {
        guard let listenerID,audioBarAllowed else { clearAudioBar(); return }
        let origin = AudioBarPolicy.listenerOrigin(previous:audioBarSession,scope:historyScope,entry:audioEntryOrigin)
        audioBarSession = .init(id:listenerID,scope:historyScope,bookmark:nil,origin:origin)
    }
    func retainAudioBar(_ entry:AudioBarPolicy.Session) {
        guard audioBarAllowed,let bookmark = entry.bookmark,!bookmark.playing,
              entry.scope.accepts(historyScope,loggedIn:account?.id),activeVideo == nil,
              mini == nil,pictureOwner == nil,!listener.playing,
              audioBarSession == nil || audioBarSession?.bookmark != nil else { return }
        audioBarSession = entry
    }
    var listenReturnVisit:AudioBarPolicy.ListenerVisit? {
        guard ready,tab == 3,!temporaryListening,!privacy.locked,!privacy.busy,!showLogin,
              !queueIsPrivate,historyScope.primary == (account?.id ?? 0),activeVideo == nil,
              mini == nil,resumedVideo == nil,pictureOwner == nil,sleepFinished == nil,
              let id = listener.audioBarID,let current = listener.audioBarMedia else { return nil }
        return .init(id:id,scope:historyScope,key:current.key)
    }
    private func leaveListenTab() {
        let prefs = UserDefaults.standard
        tab = AudioBarPolicy.returnTab(priorListenTab,
            activity:prefs.object(forKey:"tabActivity") as? Bool != false,
            history:prefs.object(forKey:"tabHistory") as? Bool != false)
    }
    func minimizeListener(_ visit:AudioBarPolicy.ListenerVisit) {
        guard visit == listenReturnVisit else { return }
        // Only the explicit minimize action can turn a disabled bar back on.
        let prefs = UserDefaults.standard
        if prefs.object(forKey:AudioBarPolicy.enabledKey) as? Bool == false {
            prefs.set(true,forKey:AudioBarPolicy.enabledKey)
        }
        startAudioBar(listenerID:visit.id)
        guard audioBarSession?.id == visit.id else { return }
        leaveListenTab()
    }
    func takeListenVideo(_ visit:AudioBarPolicy.ListenerVisit) -> AudioBarPolicy.Moment? {
        guard visit == listenReturnVisit,let point = listener.audioBarPoint,point.item.key == visit.key,
              !point.item.bv.hasPrefix("local_audio_") else { return nil }
        // Freeze the current part and play intent before pausing. Never use
        // the original handoff BV after the queue or selected page changed.
        listener.pause()
        clearAudioBar()
        leaveListenTab()
        return point
    }
    func canShowAudioBar(_ entry:AudioBarPolicy.Session) -> Bool {
        guard audioBarAllowed,!showLogin,activeVideo == nil,mini == nil,pictureOwner == nil,
              resumedVideo == nil,sleepFinished == nil,let current = audioBarSession,
              current.accepts(id:entry.id,scope:historyScope,user:account?.id,locked:privacy.locked)
        else { return false }
        return current.bookmark != nil || (listener.audioBarID == current.id && listener.audioBarMedia != nil)
    }
    func canUseAudioBar(_ entry:AudioBarPolicy.Session) -> Bool {
        guard canShowAudioBar(entry) else { return false }
        return audioBarSession?.bookmark != nil || listener.audioBarPoint != nil
    }
    func dismissAudioBar(_ entry:AudioBarPolicy.Session) {
        guard canUseAudioBar(entry) else { return }
        if entry.bookmark == nil { listener.pause() }
        clearAudioBar()
    }
    func enterAudioBar(_ entry:AudioBarPolicy.Session,play:Bool) {
        guard canUseAudioBar(entry) else { return }
        if let point = entry.bookmark {
            // Adopt on explicit activation. Leaving a video must not write
            // every watched BV into the persistent listening queue.
            if !listenBlocked(point.item),!shelf.queue.contains(where:{ $0.key == point.item.key }) {
                shelf.queue.append(point.item)
                save()
            }
            listener.watchLater = false
            listener.start(point.item,library:self,audioOnly:true,jump:point.position,part:point.item.cid,
                           forcedPlay:play,online:point.online,selectedEpisode:true)
        }
        openListenTab()
    }
    func closeMini(_ session:MiniSession) {
        guard mini?.id == session.id,session.engine.seat.take(session.id,detail:nil) else { return }
        mini = nil
        session.engine.stop()
    }
    func listenFromMini(_ session:MiniSession,host:UUID,expected:MiniListenTarget) {
        let engine = session.engine
        guard ready,!privacy.locked,!showLogin,sleepFinished == nil,session.current(self),
              miniWindows.owns(host,session:session.id),resumedVideo == nil,pictureOwner == nil,
              engine.supportsMini,let item = engine.source,
              MiniListenTarget(session:session.id,scope:historyScope,item:item,cached:engine.offline,
                               online:engine.onlineRequested) == expected else { return }
        let available = !expected.cached || stored.contains { $0.id == expected.key && $0.playableFiles }
        guard available else { message = "当前分 P 的缓存已移除或缺少音轨"; return }
        guard let seconds = engine.listeningPosition(item),let timer = engine.sleepForListening(item),
              expected.accepts(timer,item:item,cacheAvailable:available) else {
            if sleepFinished == nil { message = "当前播放状态暂时无法切换到听视频" }
            return
        }
        closeMini(session)
        startVideoListening(item,jump:seconds,cached:expected.cached,online:expected.online,timer:timer)
    }
    // Share the same path with the ordinary detail's explicit audio action.
    // Pass intent at start, before the resolver can apply its own autoplay
    // preference. A paused handoff must never leak a transient play intent.
    func startVideoListening(_ item:Media,jump:Int,cached:Bool,online:Bool,timer:SleepTimer.ListenerTransfer) {
        guard activeVideo == nil,mini == nil,!privacy.locked,!showLogin,item.kind == .video,item.cid > 0,
              timer.scope.accepts(historyScope,loggedIn:account?.id),timer.key == item.key else { return }
        if cached {
            endWatchQueue()
            offlineQueue = [item]
        } else {
            if temporaryListening { endWatchQueue() }
            if !UserDefaults.standard.bool(forKey:"privateMode"),!listenBlocked(item),
               !shelf.queue.contains(where:{ $0.key == item.key }) {
                shelf.queue.append(item)
                save()
                listener.listenOrderChanged()
            }
        }
        listener.watchLater = false
        openListenTab()
        audioEntryOrigin = .videoToListener
        defer { audioEntryOrigin = nil }
        listener.start(item,library:self,audioOnly:true,jump:jump,part:item.cid,forcedPlay:timer.play,
                       online:!cached && online,cacheOnly:cached,selectedEpisode:true)
        listener.acceptListeningTimer(timer)
    }
    private(set) var account: Account?
    private(set) var ready = false
    private var shelf = Shelf()
    private var shelfName: String { "library-\(account?.id ?? 0).json" }
    private(set) var historyScope = HistoryScope()
    let playbackReports = PlaybackReports()
    @ObservationIgnored var playbackCooldown = PlaybackCooldown()
    var videoPosts = ReplyThreadPolicy.Posts()
    var commandBallots = CommandBallots()
    private(set) var sponsorInsightRevision:UInt = 0
    func didClearSponsorInsights(_ context:HistoryScope) {
        if context == historyScope { sponsorInsightRevision &+= 1 }
    }
    func recordSponsorSkip(_ item:Media,row:SponsorSegment,automatic:Bool,scope:HistoryScope) {
        let prefs = UserDefaults.standard
        guard scope.accepts(historyScope,loggedIn:account?.id),!privacy.locked,
              !prefs.bool(forKey:"privateMode"),prefs.object(forKey:"remember") as? Bool != false,
              item.cid > 0,row.action == "skip",row.endMs > row.startMs else { return }
        let record = SponsorInsight.Record(item:item,row:row,automatic:automatic,
                                          stamp:Int(Date.now.timeIntervalSince1970*1000))
        Task { @MainActor [weak self] in
            guard let self,scope == self.historyScope,!self.privacy.locked,
                  !prefs.bool(forKey:"privateMode"),prefs.object(forKey:"remember") as? Bool != false else { return }
            do {
                try await SponsorInsightStore.shared.append(record,to:scope)
                if self.historyScope == scope { self.sponsorInsightRevision &+= 1 }
            } catch {
                // A damaged file remains untouched. The statistics page
                // reports read errors without interrupting media playback.
            }
        }
    }
    // Independent from watch later, history and the listening queue. The main
    // actor serializes edits and atomic writes, including the final selection.
    private var savedVideoQueue = VideoUpNext()
    private var temporaryVideoQueue = VideoUpNext()
    private(set) var memberFollows = MemberFollow()
    private(set) var lastCreatorChange:(mid:Int,id:UUID)?
    private(set) var relatedFollowing = RelatedFollowing()
    func publishRelatedFollowing(_ mids:Set<Int>,request:RelatedFollowing.Request) {
        guard request.scope.accepts(historyScope,loggedIn:account?.id),!privacy.locked,!queueIsPrivate else { return }
        relatedFollowing.publish(mids,request:request,current:historyScope,now:ProcessInfo.processInfo.systemUptime)
    }
    func rememberPlaybackFollow(_ mid:Int,following:Bool?,scope:HistoryScope) {
        guard scope.accepts(historyScope,loggedIn:account?.id),!queueIsPrivate else { return }
        relatedFollowing.change(mid,to:following,scope:scope,now:ProcessInfo.processInfo.systemUptime)
    }
    func invalidateCreator(_ mid:Int,scope:HistoryScope,following:Bool? = nil) {
        guard mid > 0,scope.primary > 0,scope.accepts(historyScope,loggedIn:account?.id) else { return }
        memberFollows.invalidate(.init(scope:scope,mid:mid))
        rememberPlaybackFollow(mid,following:following,scope:scope)
        lastCreatorChange = (mid,UUID())
    }
    private func allowsMemberFollow(_ target:MemberFollow.Target,engine:Transport) -> Bool {
        guard ready,activeVideo === engine,engine.detailConfirmed,engine.regularEpisodes,
              engine.ready,!engine.busy,engine.error == nil,!engine.storySwitching,engine.storyPrompt == nil,
              !engine.controlsLocked,!engine.inFullScreen,!engine.inPictureInPicture,!engine.requestingPicture,
              target.allowed(historyScope,account:account?.id,locked:privacy.locked,privateMode:queueIsPrivate),
              let item = engine.source else { return false }
        return MemberFollow.Target(engine.episodeGuide,source:item,mid:target.mid,scope:historyScope,
                                   offline:engine.offline) == target
    }
    func loadMemberFollow(_ target:MemberFollow.Target) async {
        guard !Task.isCancelled,let engine = activeVideo,allowsMemberFollow(target,engine:engine),
              let token = memberFollows.beginRead(target) else { return }
        _ = await runMemberFollow(token,engine:engine)
    }
    @discardableResult
    func changeMemberFollow(_ action:MemberFollow.Action,confirmed:Bool = false) async -> Bool {
        guard !Task.isCancelled,let engine = activeVideo,allowsMemberFollow(action.target,engine:engine),
              let token = memberFollows.beginWrite(action,confirmed:confirmed) else { return false }
        return await runMemberFollow(token,engine:engine)
    }
    private func runMemberFollow(_ token:MemberFollow.Token,engine:Transport) async -> Bool {
        let result:MemberFollow.State?
        let expired:Bool
        do {
            result = try await Service.shared.memberFollow(token)
            expired = false
        } catch {
            result = nil
            expired = (error as? Failure)?.code == -101
        }
        let active = !Task.isCancelled && allowsMemberFollow(token.target,engine:engine)
        guard memberFollows.finish(token,result:active ? result : nil),active else { return false }
        guard let action = token.action else { return result != nil }
        guard memberFollows.state(token.target) != .failed else {
            message = expired ? "请重新登录后查询关注状态" : "无法确认操作结果，请重新查询成员关注状态"
            return false
        }
        rememberPlaybackFollow(token.target.mid,following:!action.unfollow,scope:token.target.scope)
        message = action.unfollow ? "已取消关注" : "已关注"
        return true
    }
    private(set) var subscriptions = CollectionSubscription()
    private var subscriptionHints:[String:Bool] = [:]
    private var subscriptionFile:String { "collection-status-\(historyScope.primary).json" }
    func subscriptionHint(_ target:CollectionSubscription.Target) -> Bool? {
        guard allowsSubscription(target) else { return nil }
        return subscriptionHints[target.storageKey]
    }
    private func allowsSubscription(_ target:CollectionSubscription.Target) -> Bool {
        target.allowed(historyScope,account:account?.id,locked:privacy.locked,privateMode:queueIsPrivate)
    }
    private func rememberSubscription(_ value:Bool,for target:CollectionSubscription.Target) {
        guard subscriptionHints[target.storageKey] != value else { return }
        var updated = subscriptionHints
        updated[target.storageKey] = value
        do {
            try LibraryFiles.write(updated,name:subscriptionFile)
            subscriptionHints = updated
        }
        catch { message = "已获取云端订阅状态，无法更新本机缓存" }
    }
    func receiveSubscription(_ value:Bool?,for target:CollectionSubscription.Target,since revision:UUID?) {
        guard let value,allowsSubscription(target),subscriptions.receive(value,for:target,since:revision) else { return }
        rememberSubscription(value,for:target)
    }
    @discardableResult
    func updateSubscription(_ target:CollectionSubscription.Target,expected:Bool?) async -> Bool {
        guard allowsSubscription(target),let token = subscriptions.begin(target,expected:expected) else { return false }
        do {
            let value = try await Service.shared.collectionSubscription(token)
            guard allowsSubscription(target) else { subscriptions.finish(token,result:nil); return false }
            guard subscriptions.finish(token,result:value) else { return false }
            if expected != nil { message = value ? "已订阅合集" : "已取消合集订阅" }
            rememberSubscription(value,for:target)
            return expected != nil
        } catch {
            guard subscriptions.finish(token,result:nil),allowsSubscription(target) else { return false }
            message = expected == nil ? "合集订阅状态暂不可用，请重试" : "无法确认操作结果，请重新查询合集订阅状态"
            return false
        }
    }
    private var privateRecent:[Int] = []
    func recentSeason(_ id:Int) -> Bool {
        guard id > 0,!privacy.locked else { return false }
        return (queueIsPrivate ? privateRecent : shelf.recentSeasons ?? []).contains(id)
    }
    func setSeasonOrder(_ order:EpisodeGuide.Order,id:Int) {
        guard id > 0,!privacy.locked else { return }
        var recent = queueIsPrivate ? privateRecent : shelf.recentSeasons ?? []
        var reversed = queueIsPrivate ? privateDescending : shelf.descendingSeasons ?? []
        if (order == .recent) != recent.contains(id) { recent = EpisodeGuide.toggling(id,in:recent) }
        if order != .recent,(order == .descending) != reversed.contains(id) {
            reversed = EpisodeGuide.toggling(id,in:reversed)
        }
        if queueIsPrivate {
            privateRecent = recent
            privateDescending = reversed
        } else {
            var next = shelf
            next.recentSeasons = recent
            next.descendingSeasons = reversed
            do { try LibraryFiles.write(next,name:shelfName); shelf = next }
            catch { message = "保存选集顺序失败，已保留原顺序" }
        }
    }
    private var privateDescending:[Int] = []
    func descending(_ id:Int) -> Bool {
        guard id > 0,!privacy.locked else { return false }
        return (queueIsPrivate ? privateDescending : shelf.descendingSeasons ?? []).contains(id)
    }
    func reverseCollection(_ id:Int) {
        guard id > 0,!privacy.locked else { return }
        if queueIsPrivate {
            privateDescending = EpisodeGuide.toggling(id,in:privateDescending)
        } else {
            shelf.descendingSeasons = EpisodeGuide.toggling(id,in:shelf.descendingSeasons ?? [])
            save()
        }
    }
    private var queueIsPrivate:Bool { UserDefaults.standard.bool(forKey:"privateMode") }
    private var queueFile:String {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--queue-check") { return "ui-test-video-queue.json" }
        #endif
        return "video-queue-\(historyScope.primary)-\(historyScope.history).json"
    }
    var videoQueue:VideoUpNext {
        if privacy.locked { return VideoUpNext() }
        return queueIsPrivate ? temporaryVideoQueue : savedVideoQueue
    }
    func resetTemporaryQueue() {
        temporaryVideoQueue = VideoUpNext()
        privateRecent = []
        privateDescending = []
        seasonPlayback = nil
    }
    func editVideoQueue(scope:HistoryScope,revision:UUID,_ change:(inout VideoUpNext)->Void) {
        guard !privacy.locked,scope.accepts(historyScope,loggedIn:account?.id) else { return }
        var queue = videoQueue
        guard queue.revision == revision else { return }
        change(&queue)
        guard queue.revision != revision else { return }
        if queueIsPrivate { temporaryVideoQueue = queue; return }
        do {
            try LibraryFiles.write(queue.snapshot,name:queueFile)
            savedVideoQueue = queue
        } catch { message = "保存待播队列失败 · \(error.localizedDescription)" }
    }
    private(set) var seasonPlayback:SeasonPlayback?
    func didRenderEpisode(_ item:Media,scope:HistoryScope) {
        guard scope.accepts(historyScope,loggedIn:account?.id),let current = SeasonPlayback(item),
              current != seasonPlayback,!UserDefaults.standard.bool(forKey:"privateMode") else { return }
        seasonPlayback = current
    }
    private(set) var historyUser:Account?
    private var alternateShelf:Shelf?
    private(set) var history:[Media] {
        get { alternateShelf?.history ?? shelf.history }
        set {
            if alternateShelf != nil { alternateShelf?.history = newValue }
            else { shelf.history = newValue }
        }
    }
    @ObservationIgnored var captionShelf = CaptionShelf()
    func discardCaptionShelf() {
        captionShelf.switchTo(nil)
        activeVideo?.subtitles.forgetDocument()
        mini?.engine.subtitles.forgetDocument()
        pictureOwner?.delegate.engine.subtitles.forgetDocument()
    }
    private func bindHistory(_ scope:HistoryScope,user:Account?) {
        playbackRelease.flush()
        if scope != historyScope {
            playbackReports.clear()
            PlaybackMediaTransfer.shared.bind(scope.session)
            FrameNoteSession.shared.edits.invalidate(historyScope)
            playbackCooldown = .init()
            videoPosts = .init()
            commandBallots = .init()
            clearAudioBar()
            if let active = activeVideo,active.inPictureInPicture || active.requestingPicture { active.stop() }
            if let mini { closeMini(mini) }
            captionShelf.switchTo(nil)
            resetTemporaryQueue()
        }
        historyScope = scope
        memberFollows = MemberFollow()
        relatedFollowing = RelatedFollowing()
        lastCreatorChange = nil
        subscriptions = CollectionSubscription()
        subscriptionHints = scope.primary > 0 ? (LibraryFiles.read([String:Bool].self,name:subscriptionFile) ?? [:]) : [:]
        savedVideoQueue = VideoUpNext(stored:LibraryFiles.read(PlaylistSnapshot.self,name:queueFile))
        historyUser = user
        syncFailure = nil
        alternateShelf = scope.separate ? (LibraryFiles.read(Shelf.self,name:"library-\(scope.history).json") ?? Shelf()) : nil
    }
    func chooseHistory(_ target:Account) async throws {
        guard let account,account.id == historyScope.primary else { throw Failure("请先登录") }
        let before = historyScope
        guard target.id != before.history else { return }
        let (scope,user) = try await Service.shared.assignHistory(to:target.id,scope:before)
        guard before == historyScope,scope.primary == self.account?.id else { throw CancellationError() }
        endWatchQueue()
        bindHistory(scope,user:user)
    }
    func historyUserRemoved(_ removed:Int) {
        guard removed == historyScope.history,let account else { return }
        endWatchQueue()
        if let (scope,user) = Service.historyBinding(for:account) { bindHistory(scope,user:user) }
        else { bindHistory(HistoryScope(primary:account.id),user:account) }
    }
    private func saveHistory() {
        guard let alternateShelf else { save(); return }
        do { try LibraryFiles.write(alternateShelf,name:"library-\(historyScope.history).json") }
        catch { message = "保存观看历史失败 · \(error.localizedDescription)" }
    }
    var notes: [Memo] { shelf.notes }
    private var watchQueue:[Media]?
    private var watchNext:String?
    private(set) var listenOrder = ListenOrderPolicy()
    var listeningLater:Bool { watchQueue != nil }
    private var offlineQueue:[Media]?
    var listeningOffline:Bool { offlineQueue != nil }
    private var nearbyQueue:NearbyListenPolicy?
    var listeningNearby:Bool { nearbyQueue != nil }
    var nearbyListenID:UUID? { nearbyQueue?.id }
    var nearbyListenConfirmed:Bool { nearbyQueue?.confirmed == true }
    var nearbyListenExternal:String? { nearbyQueue?.external }
    var nearbyListenTitle:String { nearbyQueue?.title ?? "设备接力" }
    var temporaryListening:Bool { listeningOffline || listeningLater || listeningNearby }
    private(set) var listenBlacklistRevision = UUID()
    private(set) var blockedListenBvids = Set<String>()
    private var explicitListenKey:String?
    var listenBlacklist:[ListenBlacklistPolicy.Entry] { shelf.listenVideoBlacklistV1?.entries ?? [] }
    var queue:[Media] {
        if let temporary = nearbyQueue?.rows ?? offlineQueue ?? watchQueue { return temporary }
        var rows = listenFiltered(shelf.queue)
        // A deliberate handoff from video remains playable once. Never put
        // a blocked BV in the persisted queue or the startup bookmark.
        if let current = listener.original,current.key == explicitListenKey,
           !rows.contains(where:{ $0.key == current.key }) {
            rows.insert(current,at:0)
        }
        return rows
    }
    var terms: [String] { shelf.terms }
    var tab = 0 {
        didSet {
            if tab == 3 && oldValue != 3 { priorListenTab = oldValue }
        }
    }
    private(set) var homeReturn = UUID()
    func returnToHome() {
        homeReturn = UUID()
        tab = 0
    }
    var showLogin = false
    var syncFailure: String?
    var unread = 0
    var posted: [PostReceipt] = []
    func saveReceipt(_ receipt:PostReceipt) {
        guard let me = account, !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        posted = [receipt] + posted.filter { $0.id != receipt.id }.prefix(149)
        try? LibraryFiles.write(posted,name:"comments-\(me.id).json")
    }
    func recordVisibility(_ status:CommentVisibilityPolicy.Status,for key:CommentVisibilityPolicy.Target) {
        guard key.scope.accepts(historyScope,loggedIn:account?.id),!privacy.locked,
              UserDefaults.standard.bool(forKey:"logComments"),!UserDefaults.standard.bool(forKey:"privateMode"),
              let index = posted.firstIndex(where:{ $0.id == String(key.reply) && $0.oid == String(key.oid) &&
                  $0.type == key.type && $0.root == String(key.isRoot ? key.reply : key.root) }) else { return }
        posted[index].visibility = status
        posted[index].checkedAt = Int(Date.now.timeIntervalSince1970)
        try? LibraryFiles.write(posted,name:"comments-\(key.scope.primary).json")
    }
    func clearReceipts() {
        guard let me = account else { return }
        posted = []
        try? LibraryFiles.write(posted,name:"comments-\(me.id).json")
    }
    var message: String?
    @ObservationIgnored private(set) var storedRevision = UUID()
    var stored = LibraryFiles.read([SavedVideo].self, name: "offline.json") ?? [] {
        didSet { storedRevision = UUID() }
    }
    private(set) var cacheJobs:[CacheJob] = {
        let jobs = LibraryFiles.read([CacheJob].self,name:"cache-queue.json") ?? []
        var seen = Set<String>()
        return jobs.compactMap { job in
            guard CacheJob.valid(job.item),seen.insert(job.id).inserted else { return nil }
            var interrupted = job
            if job.state == .active || job.state == .queued { interrupted.state = .paused }
            return interrupted
        }
    }()
    @ObservationIgnored private var running = [String:Task<Void,Never>]()
    @ObservationIgnored private var gates = [String:ProgressGate]()
    @ObservationIgnored private var wakes = [String:Task<Void,Never>]()
    private(set) var discarding = Set<String>()
    var downloading:Set<String> { Set(cacheJobs.map(\.id)) }
    private func saveQueue() {
        do { try LibraryFiles.write(cacheJobs,name:"cache-queue.json") }
        catch { message = "未能保存缓存队列" }
    }
    func enqueueCache(_ items:[Media], quality:Int, resources:CacheOptions = CacheOptions()) {
        let owner = account?.id ?? 0
        var known = Set(stored.map(\.id)).union(downloading)
        let batch = items.filter { CacheJob.valid($0) && known.insert($0.key).inserted }
        guard !batch.isEmpty else { message = "所选内容已缓存或已在队列中"; return }
        let now = Date().timeIntervalSince1970
        cacheJobs += batch.map { item in
            var job = CacheJob(item:item,owner:owner,quality:Pai.quality[quality] == nil ? 80 : quality,resources:resources)
            job.createdAt = now
            return job
        }
        saveQueue(); schedule()
    }
    func pauseCache(_ id:String) {
        guard let i = cacheJobs.firstIndex(where:{ $0.id == id }) else { return }
        cacheJobs[i].state = .paused
        cacheJobs[i].notBefore = nil
        running[id]?.cancel()
        wakes[id]?.cancel(); wakes[id] = nil
        saveQueue()
    }
    func pauseAllCache() {
        for i in cacheJobs.indices where [.active,.queued].contains(cacheJobs[i].state) {
            cacheJobs[i].state = .paused
        }
        for task in running.values { task.cancel() }
        saveQueue()
    }
    func resumeCache(_ id:String,first:Bool = false) {
        guard let i = cacheJobs.firstIndex(where:{ $0.id == id }),!discarding.contains(id),cacheJobs[i].state != .active else { return }
        guard cacheJobs[i].owner == (account?.id ?? 0) else { message = "请切换到添加该任务的账号"; return }
        cacheJobs[i].state = .queued; cacheJobs[i].issue = ""
        cacheJobs[i].attempts = nil; cacheJobs[i].notBefore = nil
        if first {
            let job = cacheJobs.remove(at:i)
            cacheJobs.insert(job,at:0)
        }
        saveQueue(); schedule()
    }
    func discardCache(_ id:String) {
        guard let job = cacheJobs.first(where:{ $0.id == id }),CacheJob.valid(job.item),discarding.insert(id).inserted else { return }
        pauseCache(id)
        let task = running[id]
        Task {
            await task?.value
            defer { discarding.remove(id) }
            do {
                let folder = CacheTransfer.folder(job)
                if FileManager.default.fileExists(atPath:folder.path) { try FileManager.default.removeItem(at:folder) }
                cacheJobs.removeAll { $0.id == id }; saveQueue()
            } catch { message = "无法清理未完成的缓存" }
        }
    }
    private func schedule() {
        let prefs = UserDefaults.standard
        let limit = prefs.object(forKey:"cacheParallel") as? Int ?? 2
        let wifi = prefs.bool(forKey:"cacheWifi")
        let jobs = CacheJob.next(cacheJobs,owner:account?.id ?? 0,running:Set(running.keys),limit:limit,now:Date().timeIntervalSince1970)
        for job in jobs {
            guard let i = cacheJobs.firstIndex(where:{ $0.id == job.id }) else { continue }
            cacheJobs[i].state = .active
            gates[job.id] = ProgressGate()
            running[job.id] = Task { [weak self] in
                guard let self else { return }
                defer {
                    self.running[job.id] = nil
                    self.gates[job.id] = nil
                    self.saveQueue()
                    self.schedule()
                }
                do {
                    let result = try await CacheTransfer.run(job,wifi:wifi,scope:self.historyScope) { [weak self] title,position,total in
                        guard let self,let idx = self.cacheJobs.firstIndex(where:{ $0.id == job.id }),
                              self.cacheJobs[idx].state == .active else { return }
                        self.cacheJobs[idx].track = title
                        guard let update = self.gates[job.id,default:ProgressGate()].emit(position,total:total,now:ProcessInfo.processInfo.systemUptime) else { return }
                        self.cacheJobs[idx].offset = update.downloaded
                        self.cacheJobs[idx].total = update.total
                    }
                    try Task.checkCancellation()
                    guard job.owner == (self.account?.id ?? 0) else { throw Failure("账号变化，任务已暂停") }
                    try self.installCache(job,result)
                } catch {
                    if !Task.isCancelled,let index = self.cacheJobs.firstIndex(where:{ $0.id == job.id }) {
                        self.cacheJobs[index].issue = error.localizedDescription
                        var retry: (attempts: Int, notBefore: Double)? = nil
                        if DownloadRetry.retryable(error) {
                            retry = DownloadRetry.schedule(attempts:self.cacheJobs[index].attempts ?? 0,now:Date().timeIntervalSince1970)
                        }
                        if let retry {
                            self.cacheJobs[index].state = .queued
                            self.cacheJobs[index].attempts = retry.attempts
                            self.cacheJobs[index].notBefore = retry.notBefore
                            self.wake(retry.notBefore,id:job.id)
                        } else {
                            self.cacheJobs[index].state = .failed
                            self.cacheJobs[index].notBefore = nil
                        }
                    }
                }
            }
        }
    }
    private func wake(_ deadline: Double,id: String) {
        wakes[id]?.cancel()
        wakes[id] = Task { [weak self] in
            let wait = deadline - Date().timeIntervalSince1970
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled,let self else { return }
            self.wakes[id] = nil
            self.saveQueue()
            self.schedule()
        }
    }
    private func installCache(_ job:CacheJob,_ entry:SavedVideo) throws {
        let storage = FileManager.default, folder = CacheTransfer.folder(job)
        var saved = entry
        saved.createdAt = Date().timeIntervalSince1970
        guard !stored.contains(where:{ $0.id == job.id }) else {
            cacheJobs.removeAll { $0.id == job.id }
            return
        }
        if storage.fileExists(atPath:entry.folder.path) {
            throw Failure("发现同名离线目录，已保留原文件")
        }
        try storage.moveItem(at:folder,to:saved.folder)
        do { try LibraryFiles.write([saved] + stored,name:"offline.json") }
        catch { try? storage.moveItem(at:saved.folder,to:folder); throw error }
        stored.insert(saved,at:0)
        cacheJobs.removeAll { $0.id == job.id }
    }
    var later: [Media] = []
    private(set) var laterRevision = UUID()
    private(set) var changing = Set<String>()
    let listener = Transport()
    private var listenStartup = ListenStartup()

    func restore() async {
        if ready { return }
        let account = try? await Service.shared.current()
        guard !ready else { return }
        select(account)
    }
    func select(_ user: Account?) {
        clearAudioBar()
        priorListenTab = 0
        audioEntryOrigin = nil
        if let mini { closeMini(mini) }
        if account?.id != user?.id {
            pictureOwner?.delegate.engine.stop()
            pauseAllCache()
        }
        privacy.lock()
        endWatchQueue()
        account = user
        syncFailure = nil
        unread = 0
        posted = user.map { LibraryFiles.read([PostReceipt].self,name:"comments-\($0.id).json") ?? [] } ?? []
        ready = true
        cacheJobs.removeAll { job in stored.contains { $0.id == job.id } }
        shelf = LibraryFiles.read(Shelf.self, name: shelfName) ?? Shelf()
        syncListenBlacklist()
        explicitListenKey = nil
        resetListenOrder()
        if let user,let (scope,profile) = Service.historyBinding(for:user) { bindHistory(scope,user:profile) }
        else { bindHistory(HistoryScope(primary:user?.id ?? 0),user:user) }
        later = []
        changing = []
        if user != nil { Task { try? await refreshLater() } }
    }
    func logout() async {
        do { try await Service.shared.logout(); select(nil) }
        catch { message = error.localizedDescription }
    }
    private func save() {
        do { try LibraryFiles.write(shelf, name: shelfName) }
        catch { message = "保存本机记录失败 · \(error.localizedDescription)" }
    }
    func remember(_ term: String) {
        guard !UserDefaults.standard.bool(forKey:"privateMode") else { return }
        shelf.terms = [term] + shelf.terms.filter { $0 != term }.prefix(39)
        save()
    }
    func forget(_ term: String? = nil) {
        shelf.terms.removeAll { term == nil || $0 == term }
        save()
    }
    func record(_ item: Media, position: Double, duration: Double,scope:HistoryScope,listenID:String? = nil) {
        guard scope.accepts(historyScope,loggedIn:account?.id),item.kind == .video,
              !item.bv.isEmpty || SeasonPlayback(item) != nil, position.isFinite, position >= 1, duration.isFinite,
              duration > 0, !UserDefaults.standard.bool(forKey: "privateMode") else { return }
        var row = item
        row.progress = Int(min(position,duration))
        row.duration = Int(duration)
        row.viewedAt = Int(Date.now.timeIntervalSince1970)
        var entries = history
        entries.removeAll { $0.key == row.key }
        entries.insert(row, at:0)
        history = Array(entries.prefix(400))
        if let listenID,!temporaryListening,!listenBlocked(item),
           let queued = shelf.queue.first(where:{ $0.key == listenID }),
           queued.bv == item.bv,queued.episode == item.episode {
            shelf.lastListen = ListenBookmark(scope:scope,queueID:listenID,itemID:item.key)
            if alternateShelf != nil { save() }
        }
        saveHistory()
    }
    func savedPosition(_ item: Media) -> Int {
        let local = history.first { $0.key == item.key || (item.cid == 0 && $0.id == item.id) }
        let duration = local.flatMap { $0.duration > 0 ? $0.duration : nil } ?? item.duration
        return ProgressPolicy.position(server:historyScope.separate ? 0 : item.progress,
                                       viewedAt:historyScope.separate ? 0 : item.viewedAt,
                                       local:local?.progress ?? 0,duration:duration)
    }
    func removeHistory(_ item: Media) {
        playbackReports.forget(aid:item.aid,library:self)
        history.removeAll { $0.key == item.key }
        if shelf.lastListen?.itemID == item.key,shelf.lastListen?.history == historyScope.history {
            shelf.lastListen = nil
            if alternateShelf != nil { save() }
        }
        saveHistory()
    }
    func clearHistory() {
        playbackReports.clear()
        history = []
        if shelf.lastListen?.history == historyScope.history {
            shelf.lastListen = nil
            if alternateShelf != nil { save() }
        }
        saveHistory()
    }
    func addNote(_ text: String, to item: Media, at second: Int) {
        guard !text.trimmed.isEmpty else { return }
        shelf.notes.insert(Memo(id: UUID(), item: item, second: second, text: text.trimmed), at: 0)
        save()
    }
    func deleteNote(_ memo: Memo) { shelf.notes.removeAll { $0.id == memo.id }; save() }
    private func openListenTab() {
        if UserDefaults.standard.object(forKey:"tabListen") as? Bool == false { UserDefaults.standard.set(true,forKey:"tabListen") }
        tab = 3
    }
    // An incoming handoff is provisional until the peer supplies its last
    // position. Never replace a temporary queue or save a peer's playlist.
    func prepareNearbyListener(_ item:Media,video:NearbyPolicy.Video) -> UUID? {
        guard ready,!temporaryListening,!privacy.locked,!privacy.busy,!showLogin,
              !UserDefaults.standard.bool(forKey:"privateMode"),
              historyScope.primary == (account?.id ?? 0),
              video.valid,video.mediaType == "video",item.kind == .video,item.episode == 0,
              item.bv == "BV" + String(video.bvid.dropFirst(2)),item.cid == video.cid else { return nil }
        // Rebuild from the original transfer, not the collapsed video route:
        // a same-BV queue can contain multiple ordered, distinct parts.
        var rows:[Media] = []
        var external = ""
        if let context = video.queue {
            if context.isExternal { external = context.externalSource.or("UNKNOWN") }
            for (index,entry) in context.items.enumerated() {
                guard !entry.isBangumi else {
                    message = "接力队列含有番剧或不支持的条目，本机听视频队列已保留"
                    return nil
                }
                let bv = "BV" + String(entry.bvid.dropFirst(2))
                let current = index == context.currentIndex
                let cid = current ? item.cid : entry.cid
                let raw = Wire(["bvid":bv,"cid":cid,
                    "title":NearbyPolicy.clean(entry.title,120).or(current ? item.title : bv),
                    "pic":NearbyPolicy.cover(entry.cover).or(current ? item.cover : ""),
                    "author":NearbyPolicy.clean(entry.owner,48)])
                guard var row = Media(raw) else { return nil }
                row.duration = min(entry.duration,604800)
                rows.append(row)
            }
        } else { rows = [item] }
        guard let original = NearbyListenPolicy(rows:rows,index:video.queue?.currentIndex ?? 0,
            active:item,mode:video.queue?.playMode ?? "",external:external,
            scope:historyScope,order:listenOrder,tab:tab) else {
            message = "接力队列重复或分 P 与当前视频不符，本机听视频队列已保留"
            return nil
        }
        let visible = rows.filter { $0.key == item.key || !listenBlocked($0) }
        let session:NearbyListenPolicy
        if visible.count == rows.count { session = original }
        else {
            guard let index = visible.firstIndex(where:{ $0.key == item.key }),
                  let filtered = NearbyListenPolicy(rows:visible,index:index,active:item,
                      mode:video.queue?.playMode ?? "",external:external,scope:historyScope,order:listenOrder,tab:tab)
            else { return nil }
            session = filtered
        }
        nearbyQueue = session
        listenOrder = session.initialOrder
        listener.watchLater = false
        listener.start(item,library:self,audioOnly:true,jump:0,part:item.cid,forcedPlay:false,
                       online:true,selectedEpisode:true)
        tab = 3
        return session.id
    }
    func confirmNearbyListener(_ id:UUID) -> Bool {
        guard ready,!privacy.locked,!showLogin,activeVideo == nil,listener.audioOnly,
              listener.ready,listener.error == nil,listener.onlineRequested,
              listener.source?.key == listener.original?.key,
              nearbyQueue?.confirm(id,scope:historyScope,current:listener.original?.key) == true else { return false }
        listener.listenOrderChanged()
        return true
    }
    func cancelNearbyListener(_ id:UUID,keepingPlayback:Bool = false) {
        guard let session = nearbyQueue,session.id == id,!session.confirmed else { return }
        if keepingPlayback {
            // A manual pause, seek or play supersedes automatic handoff.
            // Leave its temporary controls usable without acknowledging the peer.
            if listener.audioOnly,listener.original?.key == session.entry,
               nearbyQueue?.confirm(id,scope:historyScope,current:session.entry) == true {
                listener.listenOrderChanged()
            } else { leaveNearbyQueue(session) }
            return
        }
        endWatchQueue()
    }
    func endNearbyListener(_ id:UUID) {
        guard nearbyListenID == id else { return }
        endWatchQueue()
    }
    private func leaveNearbyQueue(_ session:NearbyListenPolicy) {
        guard nearbyListenID == session.id else { return }
        nearbyQueue = nil
        listenOrder = session.previousOrder
        let prefs = UserDefaults.standard
        guard tab == 3,prefs.object(forKey:"tabListen") as? Bool == false else { return }
        switch session.previousTab {
        case 1 where prefs.object(forKey:"tabActivity") as? Bool != false:tab = 1
        case 2 where prefs.object(forKey:"tabHistory") as? Bool != false:tab = 2
        case 4,5:tab = session.previousTab
        default:tab = 0
        }
    }
    func listenLater(_ displayed:[Media]) {
        guard account != nil,!privacy.locked else { return }
        let videos = displayed.filter { $0.kind == .video }.distinct()
        let items = listenFiltered(videos)
        guard let first = items.first else {
            if !videos.isEmpty { message = "该列表中的视频均已加入听视频黑名单" }
            return
        }
        if listeningOffline || listeningNearby { endWatchQueue() }
        resetListenOrder()
        watchNext = nil
        watchQueue = items
        openListenTab()
        listen(first)
    }
    func endWatchQueue() {
        listener.stop()
        watchQueue = nil
        watchNext = nil
        offlineQueue = nil
        listener.watchLater = false
        if let session = nearbyQueue { leaveNearbyQueue(session) }
        else { resetListenOrder() }
    }
    // A cache handoff is transient. Never put the user's existing online
    // queue, bookmarks or Watch Later entries into the offline rotation.
    func listenFromCache(_ item:Media,jump:Int) {
        guard !privacy.locked,stored.contains(where:{ $0.id == item.key }) else { return }
        endWatchQueue()
        offlineQueue = [item]
        openListenTab()
        listen(item,jump:jump)
    }
    func refreshOfflineQueue(_ rows:[Media],current:Media) {
        guard listeningOffline,listener.source?.key == current.key,!privacy.locked,
              rows.contains(where:{ $0.key == current.key }) else { return }
        offlineQueue = rows
    }
    func enqueue(_ item: Media, play: Bool = false, jump:Int? = nil, online:Bool = false) {
        guard item.kind == .video else { return }
        let blocked = listenBlocked(item)
        if blocked && !play { message = "已在听视频黑名单中"; return }
        if !blocked && !shelf.queue.contains(where: { $0.key == item.key }) {
            shelf.queue.append(item)
            save()
            if !temporaryListening { listener.listenOrderChanged() }
        }
        if play {
            if temporaryListening { endWatchQueue() }
            openListenTab()
            listen(item,jump:jump,online:online)
        } else { message = temporaryListening ? "已加入原听视频队列，结束临时播放后可见" : "已加入听视频队列" }
    }
    private var listenSource:ListenQueuePolicy.Source {
        if let session = nearbyQueue { return .nearby(session.id) }
        return listeningOffline ? .offline : (listeningLater ? .watchLater : .library)
    }
    private var nextListenKey:String? {
        if let session = nearbyQueue { return session.pending }
        if listeningOffline { return nil }
        if listeningLater { return watchNext }
        guard let key = shelf.listenNext,!blockedListenBvids.isEmpty else { return shelf.listenNext }
        return shelf.queue.contains { $0.key == key && !listenBlocked($0) } ? key : nil
    }
    var listenVisit:ListenQueuePolicy.Visit {
        .init(scope:historyScope,source:listenSource,keys:queue.map(\.key),
              current:listener.original?.key,pending:nextListenKey,blacklistRevision:listenBlacklistRevision)
    }
    private func acceptsListen(_ visit:ListenQueuePolicy.Visit) -> Bool {
        ready && visit.scope.accepts(historyScope,loggedIn:account?.id) &&
            (!temporaryListening || !privacy.locked) && (!listeningNearby || nearbyListenConfirmed) && visit == listenVisit
    }
    private func syncListenBlacklist() {
        blockedListenBvids = Set(listenBlacklist.map(\.bvid))
        listenBlacklistRevision = UUID()
    }
    func listenBlocked(_ item:Media) -> Bool {
        ListenBlacklistPolicy.blocked(item,ids:blockedListenBvids)
    }
    func listenFiltered(_ rows:[Media],preserving current:String? = nil) -> [Media] {
        ListenBlacklistPolicy.filtered(rows,ids:blockedListenBvids,preserving:current)
    }
    // Display-only projection for the audio episode sheet. Keep the original
    // guide intact for video, subscriptions and restoring an unblocked row.
    func listenGuide(_ guide:EpisodeGuide,preserving current:String?) -> EpisodeGuide {
        guard !blockedListenBvids.isEmpty else { return guide }
        var visible = guide
        visible.groups = guide.groups.compactMap { group in
            guard group.id >= 0 else { return group }
            var projected = group
            projected.rows = group.rows.filter {
                !ListenBlacklistPolicy.blocked($0.item,ids:blockedListenBvids,preserving:current)
            }
            return projected.rows.isEmpty ? nil : projected
        }
        return visible
    }
    func canManageListenBlacklist(_ scope:HistoryScope) -> Bool {
        ready && scope.accepts(historyScope,loggedIn:account?.id) && !privacy.locked &&
            !privacy.busy && !showLogin && !queueIsPrivate
    }
    // Keep the per-account preference and its persistent queue edit atomic.
    // A failed disk write must not advance playback or alter a temporary queue.
    private func persistListenBlacklist(_ entries:[ListenBlacklistPolicy.Entry],shelf copy:Shelf) -> Bool {
        var updated = copy
        updated.listenVideoBlacklistV1 = ListenBlacklistPolicy.Store(entries)
        do { try LibraryFiles.write(updated,name:shelfName) }
        catch { message = "未能保存听视频黑名单，已保留原队列"; return false }
        shelf = updated
        syncListenBlacklist()
        return true
    }
    func restoreListenBlacklist(_ entry:ListenBlacklistPolicy.Entry?,scope:HistoryScope,revision:UUID) {
        guard canManageListenBlacklist(scope),listenBlacklistRevision == revision,!listenBlacklist.isEmpty else { return }
        let entries:[ListenBlacklistPolicy.Entry]
        if let entry {
            guard listenBlacklist.contains(entry) else { return }
            entries = ListenBlacklistPolicy.removing(entry.bvid,from:listenBlacklist)
        } else { entries = [] }
        guard persistListenBlacklist(entries,shelf:shelf) else { return }
        listenOrder.edited(queue.map(\.key),current:listener.original?.key)
        listener.listenOrderChanged()
        message = entry == nil ? "已清空听视频黑名单" : "已从听视频黑名单移出"
    }
    private func listenEntry(_ item:Media) -> ListenBlacklistPolicy.Entry {
        let cover = CreatorAppearance.image(item.cover)?.absoluteString.components(separatedBy:"?").first ?? ""
        return .init(bvid:item.bv.trimmed,title:item.title,coverUrl:cover,owner:item.name,
                     addedAtMs:Int64(Date.now.timeIntervalSince1970 * 1000))
    }
    func blacklistListenEpisode(_ key:String,source:String,visit:ListenQueuePolicy.Visit) {
        guard acceptsListen(visit),canManageListenBlacklist(visit.scope),!temporaryListening,
              listener.audioOnly,listener.ready,listener.source?.key == source,
              let item = listener.episodeGuide.groups.lazy.filter({ $0.id >= 0 }).flatMap(\.rows)
                .first(where:{ $0.item.key == key })?.item,
              item.kind == .video,CacheJob.validBV(item.bv.trimmed),
              item.bv.trimmed != listener.source?.bv.trimmed,!listenBlocked(item) else { return }
        if let queued = queue.first(where:{ $0.bv.trimmed == item.bv.trimmed }) {
            blacklistListenRow(queued.key,visit:visit)
            return
        }
        let entries = ListenBlacklistPolicy.adding(listenEntry(item),to:listenBlacklist)
        guard persistListenBlacklist(entries,shelf:shelf) else { return }
        listener.listenOrderChanged()
        message = "已加入听视频黑名单"
    }
    func blacklistListenRow(_ key:String,visit:ListenQueuePolicy.Visit) {
        guard acceptsListen(visit),canManageListenBlacklist(visit.scope),visit.editable,
              let target = queue.first(where:{ $0.key == key }),target.kind == .video,
              CacheJob.validBV(target.bv.trimmed) else { return }
        let isCurrent = key == visit.current
        // A received handoff must keep its validated entry while active.
        if isCurrent && (listeningNearby || activeVideo != nil || !listener.audioOnly) { return }
        guard let removal = ListenBlacklistPolicy.remove(target.bv,rows:queue,current:visit.current,
            pending:visit.pending,includingCurrent:isCurrent) else { return }
        let bv = target.bv.trimmed
        let duplicate = blockedListenBvids.contains(bv)
        let item = isCurrent && listener.source?.bv == target.bv ? (listener.source ?? target) : target
        let entries = duplicate ? listenBlacklist : ListenBlacklistPolicy.adding(listenEntry(item),to:listenBlacklist)
        var copy = shelf
        var nearby = nearbyQueue
        switch visit.source {
        case .offline:return
        case .nearby:
            let result = ListenQueuePolicy.Result(rows:removal.rows,pending:removal.pending)
            guard nearby?.apply(result,visit:visit) == true else { return }
        case .watchLater:break
        case .library:
            copy.queue.removeAll { $0.bv.trimmed == bv }
            copy.listenNext = removal.pending
            if let bookmark = copy.lastListen,!copy.queue.contains(where:{ $0.key == bookmark.queueID }) {
                copy.lastListen = nil
            }
        }
        guard persistListenBlacklist(entries,shelf:copy) else { return }
        switch visit.source {
        case .library:
            if isCurrent { explicitListenKey = nil }
            else if listener.original?.bv.trimmed == bv { explicitListenKey = visit.current }
        case .watchLater:
            watchQueue = removal.rows
            watchNext = removal.pending
        case .nearby:nearbyQueue = nearby
        case .offline:return
        }
        let current = isCurrent ? removal.next?.key : visit.current
        listenOrder.edited(removal.rows.map(\.key),current:current)
        if isCurrent {
            if let next = removal.next { listen(next) }
            else { listener.pause() }
        }
        listener.listenOrderChanged()
        message = duplicate ? "已在听视频黑名单中" : "已加入听视频黑名单"
    }
    func selectListenRow(_ key:String,visit:ListenQueuePolicy.Visit) {
        guard acceptsListen(visit),let item = queue.first(where:{ $0.key == key }) else { return }
        if visit.current == key,listener.error == nil,activeVideo == nil {
            // Keep the current AVPlayer, selected part and clock. Transport
            // rewinds an ended item in play() and respects interruptions.
            if listener.ready && !listener.toggleWillPause { listener.play() }
            if listener.ready || listener.busy { return }
        }
        listen(item)
    }
    func editListenQueue(_ edit:ListenQueuePolicy.Edit,visit:ListenQueuePolicy.Visit) {
        if case .insertNext(let item) = edit,listenBlocked(item) { return }
        guard acceptsListen(visit),
              let result = ListenQueuePolicy.edit(edit,rows:queue,visit:visit) else { return }
        switch visit.source {
        case .offline:return
        case .nearby:
            guard nearbyQueue?.apply(result,visit:visit) == true else { return }
        case .watchLater:
            // Only edit the local snapshot. Never mutate the remote list,
            // the persisted queue or its resume bookmark.
            if result.rows.isEmpty { endWatchQueue(); return }
            watchQueue = result.rows
            watchNext = result.pending
        case .library:
            var copy = shelf
            copy.queue = listenFiltered(result.rows)
            // Entries suppressed while editing a *temporary* queue belong
            // to the original library and can return after unblocking.
            switch edit {
            case .keepCurrent:break
            default:copy.queue += shelf.queue.filter { listenBlocked($0) }
            }
            copy.listenNext = result.pending
            if let id = copy.lastListen?.queueID,!result.rows.contains(where:{ $0.key == id }) {
                copy.lastListen = nil
            }
            do {
                try LibraryFiles.write(copy,name:shelfName)
                shelf = copy
            } catch {
                message = "无法保存听视频队列，已保留原顺序"
                return
            }
        }
        listenOrder.edited(result.rows.map(\.key),current:visit.current)
        listener.listenOrderChanged()
        if case .insertNext = edit { message = "已设为听视频下一首" }
    }
    func resetListenOrder() {
        listenOrder = ListenOrderPolicy(saved:shelf.listenRepeat,shuffle:shelf.listenShuffle == true)
    }
    func changeListenOrder(shuffle:Bool,visit:ListenQueuePolicy.Visit) {
        guard acceptsListen(visit),visit.source != .offline else { return }
        if shuffle { listenOrder.toggleShuffle(current:visit.current) }
        else { listenOrder.cycle() }
        // Keep temporary selections out of every later queue and history
        // write. The saved pair changes only on an explicit remembered edit.
        if !listeningNearby,UserDefaults.standard.object(forKey:ListenOrderPolicy.rememberKey) as? Bool != false {
            var updated = shelf
            updated.listenRepeat = listenOrder.mode.rawValue
            updated.listenShuffle = listenOrder.shuffled
            do {
                try LibraryFiles.write(updated,name:shelfName)
                shelf = updated
            } catch { message = "播放顺序已更改，本次未能保存" }
        }
        listener.listenOrderChanged()
    }
    func consumeListenNext(_ key:String) {
        let prior = explicitListenKey
        if !temporaryListening,let current = listener.original,current.key == key,listenBlocked(current) {
            explicitListenKey = key
        } else { explicitListenKey = nil }
        if !temporaryListening,listenOrder.shuffled,prior != nil || !blockedListenBvids.isEmpty {
            let keys = queue.map(\.key)
            if prior != explicitListenKey || !listenOrder.played.isSubset(of:Set(keys)) {
                listenOrder.edited(keys,current:key)
            }
        }
        if !listeningOffline { listenOrder.selected(key) }
        guard nextListenKey == key else { return }
        if listeningNearby { nearbyQueue?.consume(key) }
        else if listeningLater { watchNext = nil }
        else if !listeningOffline { shelf.listenNext = nil; save() }
    }
    private func listenStep(_ direction:Int,ended:Bool,preview:Bool)
        -> (ListenOrderPolicy.Action,ListenOrderPolicy)? {
        guard ready,(!listeningNearby || nearbyListenConfirmed),listener.canStepListening,let original = listener.original,
              let source = listener.source,!temporaryListening || !privacy.locked else { return nil }
        var proposed = listenOrder
        if listeningOffline {
            // Offline autoplay belongs to CompletionChoice and checked cached
            // parts. Hardware skips stay inside the existing offline group.
            guard !ended,let item = ListenQueuePolicy.destination(direction,rows:queue,current:original.key,
                pending:nil,source:.offline) else { return nil }
            return (.track(item.key),proposed)
        }
        let allowParts = !listener.offline && listener.error == nil && source.episode == 0 &&
            source.interactive != true && source.bv == original.bv && nearbyQueue?.allowsParts(source.bv) != false
        let parts = allowParts ? listener.parts.map(\.id) : []
        guard let action = proposed.step(direction,ended:ended,keys:queue.map(\.key),current:original.key,
            pending:nextListenKey,cid:source.cid,parts:parts,
            choose:{ options in preview ? options.first : options.randomElement() }) else { return nil }
        return (action,proposed)
    }
    func canStepListen(_ direction:Int) -> Bool {
        listenStep(direction,ended:false,preview:true) != nil
    }
    func resumeListenerOnEntry() {
        guard ready,tab == 3 else { return }
        if let pending = audioBarSession,let mark = pending.bookmark,!listenBlocked(mark.item),canUseAudioBar(pending) {
            enterAudioBar(pending,play:false)
            return
        }
        let prefs = UserDefaults.standard
        guard let (saved,position) = listenStartup.begin(
            enabled:prefs.bool(forKey:"listenVideoAutoResume"),
            active:temporaryListening || listener.original != nil || listener.busy || privacy.locked,
            privateMode:prefs.bool(forKey:"privateMode"),
            remember:prefs.object(forKey:"remember") as? Bool != false,
            bookmark:shelf.lastListen,scope:historyScope,queue:listenFiltered(shelf.queue),history:history),
            let entry = shelf.queue.first(where:{ $0.key == shelf.lastListen?.queueID }),!listenBlocked(entry) else { return }
        listener.watchLater = false
        listener.start(entry,library:self,audioOnly:true,jump:position,part:saved.cid,forcedPlay:true)
    }
    func listen(_ item: Media,jump:Int? = nil,online:Bool = false) {
        guard !temporaryListening || (!privacy.locked && queue.contains(where:{ $0.key == item.key })) else { return }
        if let session = nearbyQueue {
            guard session.confirmed,session.scope.accepts(historyScope,loggedIn:account?.id),
                  let entry = session.rows.first(where:{ $0.key == item.key }) else { return }
            // Never silently repair a deleted CID to the first page or
            // substitute an offline file belonging to a different queue.
            let cid = entry.cid > 0 ? entry.cid : nil
            listener.start(entry,library:self,audioOnly:true,jump:jump ?? 0,part:cid,
                           forcedPlay:true,online:true,selectedEpisode:cid != nil)
            return
        }
        if listeningOffline,!stored.contains(where:{ $0.id == item.key && $0.playableFiles }) {
            message = "所选缓存已被移除或缺少音轨，请重新选集"
            return
        }
        listener.watchLater = listeningLater
        listener.start(item,library:self,audioOnly:true,jump:jump,online:online,cacheOnly:listeningOffline)
    }
    @discardableResult func next(_ offset:Int,ended:Bool = false) -> Bool {
        guard let (action,proposed) = listenStep(offset,ended:ended,preview:false),
              let original = listener.original,let source = listener.source else { return false }
        switch action {
        case .restart:
            listener.repeatListenItem()
        case .part(let cid):
            // A part explicitly listed as a track must also advance the queue
            // cursor. Unlisted parts belong to their original queue entry.
            let row = queue.first { $0.bv == source.bv && $0.cid == cid && $0.episode == 0 } ?? original
            listener.start(row,library:self,audioOnly:true,jump:0,part:cid,continuing:true,forcedPlay:true,
                           online:listener.onlineRequested,selectedEpisode:true)
        case .track(let key):
            guard let row = queue.first(where:{ $0.key == key }) else { return false }
            if listeningOffline {
                guard stored.contains(where:{ $0.id == key && $0.playableFiles }) else {
                    message = "所选缓存已被移除或缺少音轨，请重新选集"
                    return false
                }
            } else { listenOrder = proposed }
            if row.key == original.key && row.cid == source.cid && listener.ready {
                listener.repeatListenItem()
            } else {
                listen(row,jump:ended || row.key == original.key ? 0 : nil)
            }
        }
        return true
    }
    func refreshLater() async throws {
        guard let id = account?.id else { return }
        let rows = try await Service.shared.later()
        if account?.id == id { later = rows }
    }
    func setLater(_ item: Media, add: Bool) async {
        guard let id = account?.id else { showLogin = true; return }
        guard changing.insert(item.id).inserted else { return }
        defer { changing.remove(item.id) }
        do {
            try await Service.shared.setLater(item, add: add, owner:id)
            guard account?.id == id else { return }
            later.removeAll { $0.id == item.id }
            if add { later.insert(item, at: 0) }
            laterRevision = UUID()
        } catch is CancellationError {} catch { message = error.localizedDescription }
    }

    func removeDownload(_ entry: SavedVideo) {
        guard CacheJob.valid(entry.item) else { message = "无效的缓存路径"; return }
        do {
            if FileManager.default.fileExists(atPath: entry.folder.path) { try FileManager.default.removeItem(at: entry.folder) }
            stored.removeAll { $0.id == entry.id }
            if listeningOffline {
                offlineQueue?.removeAll { $0.key == entry.id }
                if listener.original?.key == entry.id || offlineQueue?.isEmpty == true { endWatchQueue() }
            }
            try LibraryFiles.write(stored, name: "offline.json")
        } catch { message = error.localizedDescription }
    }
}
