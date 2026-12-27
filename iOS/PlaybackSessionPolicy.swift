// GPL-3.0 · PlaybackHeartbeatPolicy, BackgroundAudioService, ListenVideoScreen
// and AudioPlaybackProgressStore. Playback seconds and media position differ.
import Foundation

// NextContinuationPreheater. Never derive a preload from a recommendation.
enum NextContinuation {
    struct Key:Equatable,Sendable {
        let scope:HistoryScope
        let source,target:String
        let quality:Int
        let saving:Bool
        let continuingPart:Bool
        var discoveryQuality:Int { continuingPart && quality > 0 ? quality : Streams.initialQuality(quality) }
        let audio:Int
        let first,second:VideoCodec
        let speed:Float
        init(scope:HistoryScope,source:String,target:String,quality:Int,preference:TrackPreference,speed:Float,
             saving:Bool = false,continuingPart:Bool = false) {
            self.saving = saving
            self.continuingPart = continuingPart
            self.scope = scope
            self.source = source
            self.target = target
            self.quality = quality
            audio = preference.audio
            first = preference.first
            second = preference.second
            self.speed = speed
        }
        func reusable(for current:Key,revision:Int,currentRevision:Int,created:TimeInterval,now:TimeInterval) -> Bool {
            self == current && revision == currentRevision && now >= created && now - created < 45
        }
    }
    static func delay(duration:Double,position:Double,speed:Float) -> TimeInterval? {
        guard duration.isFinite,duration >= 10,position.isFinite,position >= 0,duration-position > 1 else { return nil }
        let rate = speed.isFinite && speed > 0 ? Double(speed) : 1
        return max(0,duration-position-25)/rate
    }
    static func allowsNetwork(connected:Bool,wifi:Bool,cellular:Bool,expensive:Bool,constrained:Bool) -> Bool {
        connected && wifi && !cellular && !expensive && !constrained
    }
    static func allowed(enabled:Bool,privateMode:Bool,lowPower:Bool,audioOnly:Bool,portrait:Bool,slow:Bool) -> Bool {
        enabled && !privateMode && !lowPower && !audioOnly && !portrait && !slow
    }
    // Match completeAfterStory: the explicit queue wins at the last P
    // even when list looping would otherwise select the first P.
    static func planned(_ action:CompletionChoice.Action,queued:Media?) -> CompletionChoice.Action {
        queued == nil ? action : .stop
    }
    static func retryDelay(failures:Int,remaining:Double) -> TimeInterval? {
        failures == 1 && remaining.isFinite && remaining > 4 ? 2 : nil
    }
    static func reopenRestricted(restricted:Bool,status:Int,network:Bool,denied:Bool) -> Bool {
        restricted && !denied && network && status <= 0
    }
    static func target(source:Media,action:CompletionChoice.Action,entries:[Media],queued:Media?) -> Media? {
        guard source.kind == .video,source.episode == 0,source.cid > 0,source.interactive != true else { return nil }
        let result:Media
        switch action {
        case .repeatCurrent: return nil
        case .part(let cid):
            guard cid > 0 else { return nil }
            var part = source
            part.cid = cid
            result = part
        case .entry(let index):
            guard entries.indices.contains(index) else { return nil }
            result = entries[index]
        case .stop:
            guard let queued else { return nil }
            result = queued
        }
        guard result.kind == .video,result.episode == 0,result.interactive != true,result.episodeRestriction == nil,
              result.key != source.key,result.cid >= 0,CacheJob.validBV(result.bv),
              result.bv != source.bv || result.cid > 0 else { return nil }
        return result
    }
}

// PlaybackPostLoadPlan measures every delay from the same media activation.
// A prepared history response or a user-initiated operation need not wait.
struct PlaybackPostLoad:Equatable,Sendable {
    enum Work:Sendable {
        case tags,relation,playerInfo,owner,following,heartbeat,extensions,polling,audience
        var milliseconds:Int {
            switch self {
            case .tags,.relation:return 0
            case .playerInfo:return 150
            case .owner,.following:return 450
            case .heartbeat,.extensions:return 900
            case .polling:return 1200
            case .audience:return 1500
            }
        }
    }
    let id = UUID()
    let start:TimeInterval
    init(now:TimeInterval = ProcessInfo.processInfo.systemUptime) { start = now }
    func remaining(_ work:Work,now:TimeInterval = ProcessInfo.processInfo.systemUptime) -> TimeInterval {
        let elapsed = max(0,now-start)
        return max(0,Double(work.milliseconds)/1000-elapsed)
    }
    func wait(_ work:Work) async throws {
        let left = remaining(work)
        if left > 0 { try await Task.sleep(for:.seconds(left)) }
        try Task.checkCancellation()
    }
}

struct PlaybackHeartbeat:Sendable {
    static func permitted(_ settings:UserDefaults) -> Bool {
        settings.bool(forKey:"syncHistory") && !settings.bool(forKey:"privateMode") &&
            settings.object(forKey:"remember") as? Bool != false
    }

    private var sent:(position:Int,elapsed:Int)?
    private var lastDispatch:TimeInterval?
    mutating func due(position:Int,now:TimeInterval,flush:Bool) -> Bool {
        guard now.isFinite,now >= 0,position >= 0 else { return false }
        if let lastDispatch,!flush,now-lastDispatch < 30 { return false }
        if let sent,sent.position == position,sent.elapsed == Int(elapsed) { return false }
        sent = (position,Int(elapsed))
        lastDispatch = now
        return true
    }
    private(set) var maximum = 0
    private(set) var elapsed:TimeInterval = 0
    private var runningSince:TimeInterval?
    private(set) var sessionStart:Int?

    mutating func sample(_ position:Double,playing:Bool,now:TimeInterval) {
        guard now.isFinite,now >= 0 else { return }
        if let start = runningSince,now > start {
            let sum = elapsed + now - start
            if sum.isFinite && sum < Double(Int.max) { elapsed = sum }
        }
        if playing && sessionStart == nil { sessionStart = Int(Date.now.timeIntervalSince1970) }
        runningSince = playing ? now : nil
        if position.isFinite,position >= 0,position < Double(Int.max) {
            maximum = max(maximum,Int(position))
        }
    }

    static func fields(aid:Int,cid:Int,mid:Int,position:Int,actual:Int,start:Int,
                       episode:Int = 0,season:Int = 0,videoType:Int = 3,subtype:Int = 0,
                       duration:Int = 0,maximum:Int = 0,session:String = "",csrf:String = "",
                       track:String = "",audio:Bool = false,language:String = Locale.current.language.languageCode?.identifier ?? "zh") -> [String:String] {
        let progress = max(0,position)
        let seconds = String(max(0,actual))
        var result = [
            "start_ts":String(max(0,start)), "sid":String(max(0,season)), "epid":String(max(0,episode)),
            "type":String(videoType), "sub_type":String(max(0,subtype)),
            "video_duration":String(max(0,duration)), "total_time":seconds, "paused_time":"0",
            "played_time":seconds, "actual_played_time":seconds, "last_play_progress_time":String(progress),
            "max_play_progress_time":String(max(maximum,progress)), "play_type":progress == 0 && actual <= 0 ? "1" : "0",
            "from":"6", "spmid":"main.videodetail.0.0", "cur_language":language, "is_audio_play":audio ? "1" : "2"
        ]
        if aid > 0 { result["aid"] = String(aid) }
        if cid > 0 { result["cid"] = String(cid) }
        if mid > 0 { result["mid"] = String(mid) }
        if !session.trimmed.isEmpty { result["session"] = session }
        if !csrf.trimmed.isEmpty { result["csrf"] = csrf }
        if !track.trimmed.isEmpty { result["track_id"] = track }
        return result
    }

    func report(_ item:Media,position:Double,duration:Double,start:Int,mid:Int,audio:Bool) -> [String:String]? {
        guard item.kind == .video,item.cid > 0,mid > 0,
              position.isFinite,position >= 0,position < Double(Int.max),
              duration >= 1,duration < Double(Int.max),start > 0 else { return nil }
        let episode = item.episode > 0
        return Self.fields(aid:item.aid,cid:item.cid,mid:mid,position:Int(min(position,duration)),
                           actual:Int(elapsed),start:start,episode:item.episode,season:episode ? item.season : 0,
                           videoType:episode ? 4 : 3,subtype:episode ? 1 : 0,duration:Int(duration),
                           maximum:min(Int(duration),maximum),session:String(start),audio:audio,
                           language:Locale.preferredLanguages.first ?? "zh-Hans")
    }
}

// Keep an index only. The item must still be in both this account's queue
// and the selected history, so clearing either revokes automatic playback.
struct ListenBookmark:Codable,Equatable,Sendable {
    let primary:Int
    let history:Int
    let queueID:String
    let itemID:String
    init(scope:HistoryScope,queueID:String,itemID:String) {
        primary = scope.primary
        history = scope.history
        self.queueID = queueID
        self.itemID = itemID
    }
}

struct ListenStartup {
    private(set) var handled = false
    mutating func begin(enabled:Bool,active:Bool,privateMode:Bool,remember:Bool,
                        bookmark:ListenBookmark?,scope:HistoryScope,queue:[Media],history:[Media]) -> (Media,Int)? {
        guard enabled,!handled else { return nil }
        handled = true
        guard !active,!privateMode,remember,let bookmark,
              bookmark.primary == scope.primary,bookmark.history == scope.history,
              let original = queue.first(where:{ $0.key == bookmark.queueID }),
              let item = history.first(where:{ $0.key == bookmark.itemID }),
              original.kind == .video,item.kind == .video,!item.bv.isEmpty,item.cid > 0,
              item.bv == original.bv,item.duration > 0,item.progress >= 0,
              item.episode == original.episode,item.interactive != true else { return nil }
        let seconds = PlayerRestart.position(Double(item.progress),duration:Double(item.duration)) ?? 0
        return (item,seconds)
    }
}
