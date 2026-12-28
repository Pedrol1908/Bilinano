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
        let cdn:String?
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
            cdn = preference.cdn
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

// LyricsParser, LyricsTimelinePolicy and LyricsHighlightPolicy.
// Resolve LRC timestamps once. A backward seek never depends on the last
// highlighted row. Prefix maxima also cover overlapping explicit endings.
struct SongLyricTimeline:Sendable {
    struct Run:Sendable {
        let text:String
        let start,end:Int
        func progress(at ms:Int) -> Double {
            guard end > start else { return ms >= start ? 1 : 0 }
            return max(0,min(1,(Double(ms)-Double(start))/Double(end-start)))
        }
    }
    struct Line:Identifiable,Sendable {
        let id,end:Int
        let text:String
        let runs:[Run]
    }
    private struct Group {
        var texts:[String] = []
        var known = Set<String>()
        var spans:[Run] = []
        var explicitEnd:Int?
        mutating func append(_ raw:Substring,at start:Int) {
            let pieces = raw.split(separator:"<",omittingEmptySubsequences:false)
            var current = start
            var pending = pieces.first.map(String.init) ?? ""
            var runs:[Run] = []
            for piece in pieces.dropFirst() {
                guard let close = piece.firstIndex(of:">"),let tag = SongLyricTimeline.timestamp(piece[..<close]) else {
                    pending += "<" + String(piece)
                    continue
                }
                if !pending.isEmpty { runs.append(Run(text:pending,start:current,end:max(current,tag))) }
                current = max(current,tag)
                pending = String(piece[piece.index(after:close)...])
            }
            if !pending.isEmpty { runs.append(Run(text:pending,start:current,end:0)) }
            else if pieces.count > 1 { explicitEnd = max(explicitEnd ?? current,current) }
            let text = runs.map(\.text).joined()
            guard known.insert(text).inserted else { return }
            texts.append(text)
            spans = texts.count == 1 ? runs : []
        }
    }
    private static func timestamp(_ input:Substring) -> Int? {
        let parts = input.split(separator:":",omittingEmptySubsequences:false)
        guard parts.count == 2 else { return nil }
        let minutes = parts[0].hasPrefix("-") ? parts[0].dropFirst() : parts[0]
        let rest = parts[1].split(separator:".",omittingEmptySubsequences:false)
        guard (1...3).contains(minutes.count),minutes.utf8.allSatisfy({ (48...57).contains($0) }),
              let m = Int(parts[0]),(1...2).contains(rest.count),(1...2).contains(rest[0].count),
              rest[0].utf8.allSatisfy({ (48...57).contains($0) }),let s = Int(rest[0]),s < 60 else { return nil }
        var ms = 0
        if rest.count == 2 {
            guard (1...6).contains(rest[1].count),rest[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            ms = Int((String(rest[1]) + "000").prefix(3)) ?? 0
        }
        return m*60_000 + s*1_000 + ms
    }
    private(set) var lines:[Line] = []
    private var ends:[Int] = []
    private(set) var offset = 0
    init(_ raw:String) {
        guard raw.utf8.count <= 512_000 else { return }
        var groups:[Int:Group] = [:]
        var budget = 1_024_000
        for row in raw.split(whereSeparator:\.isNewline) {
            var head = row.trimmingCharacters(in:.whitespacesAndNewlines)[...]
            if head.hasPrefix("[offset:"),head.hasSuffix("]"),let value = Int(head.dropFirst(8).dropLast()) {
                offset = max(-10_000,min(10_000,value))
                continue
            }
            var starts = Set<Int>()
            while head.first == "[",let close = head.firstIndex(of:"]"),
                  let ms = Self.timestamp(head[head.index(after:head.startIndex)..<close]) {
                starts.insert(ms)
                head = head[head.index(after:close)...]
            }
            // Bound repeated-timestamp expansion independently of raw size.
            budget -= starts.count * max(16,head.utf8.count)
            guard budget >= 0 else { return }
            for start in starts { groups[start,default:Group()].append(head,at:start) }
        }
        let starts = groups.keys.sorted()
        for (index,start) in starts.enumerated() {
            guard let group = groups[start] else { continue }
            let next = index+1 < starts.count ? starts[index+1] : start+10_000
            let end = max(start,group.explicitEnd ?? next)
            let text = group.texts.joined(separator:"\n")
            var runs = group.spans.compactMap { run -> Run? in
                guard run.start < end else { return nil }
                return Run(text:run.text,start:run.start,end:run.end > run.start ? min(run.end,end) : end)
            }
            if runs.map(\.text).joined() != text { runs = [Run(text:text,start:start,end:end)] }
            lines.append(Line(id:start,end:end,text:text,runs:runs))
            ends.append(max(ends.last ?? end,end))
        }
    }
    func active(at ms:Int) -> Int? {
        var low = 0,high = lines.count
        while low < high {
            let middle = (low+high)/2
            if lines[middle].id <= ms { low = middle+1 } else { high = middle }
        }
        while low > 0 && ends[low-1] > ms {
            low -= 1
            if lines[low].end > ms { return lines[low].text.isEmpty ? nil : lines[low].id }
        }
        return nil
    }
    func time(_ seconds:Double) -> Int? {
        guard seconds.isFinite,seconds >= 0,seconds <= Double(Int.max/2000) else { return nil }
        return Int((seconds*1000).rounded())-offset
    }
    func destination(_ line:Line,duration:Double) -> Double {
        let target = max(0,Double(line.id+offset)/1000)
        return duration.isFinite && duration > 0 ? min(duration,target) : target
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
