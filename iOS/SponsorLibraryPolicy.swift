// GPL-3.0 · LocalSponsorStore, SponsorBlockPlaybackSession and SponsorContributionDraftMemory
import Foundation

enum SponsorMode: String, CaseIterable, Codable, Sendable {
    case hybrid = "HYBRID", localOnly = "LOCAL_ONLY", remoteOnly = "REMOTE_ONLY"
    var title: String {
        switch self {
        case .hybrid: return "远程优先"
        case .localOnly: return "仅本地"
        case .remoteOnly: return "仅远程服务器"
        }
    }
}

extension LocalSponsorLibrary {
    func query(_ item: Media, duration: Double) -> [SponsorSegment] {
        guard !item.bv.trimmed.isEmpty else { return [] }
        var rows = segments.filter {
            $0.bvid == item.bv && (item.cid == 0 || $0.cid == 0 || item.cid == $0.cid)
        }.map { $0.toSponsorSegment() }
        if item.mid > 0, let rule = upRules.first(where:{ $0.upMid == item.mid }) {
            rows += LocalSponsorPolicy.upRuleSegments(rule:rule,bvid:item.bv,cid:item.cid,videoDurationSeconds:duration)
        }
        let relevant = suppressed.filter { $0.bvid == item.bv }
        return rows.filter { !LocalSponsorPolicy.isSuppressed(relevant,bvid:item.bv,cid:item.cid,segment:$0) }
    }

    mutating func save(_ drafts: [SponsorSegmentDraft], for item: Media, duration: Double, now: Int,
                       confirm: Bool = false,note:String = "") throws {
        guard !item.bv.trimmed.isEmpty, item.cid > 0, let length = SponsorBlockContribution.ms(duration),
              !drafts.isEmpty, drafts.count <= LocalSponsorPolicy.segmentLimit,
              drafts.allSatisfy({ SponsorBlockContribution.valid($0,durationMs:length) }) else {
            throw Failure("请检查片段的时间、类别和动作")
        }
        var restoring = Set<String>()
        var records = [LocalSponsorSegmentRecord]()
        let source = confirm ? "local_confirmed" : "local_manual"
        for draft in drafts {
            let existing = (records + segments).first { record in
                record.bvid == item.bv && (record.cid == item.cid || (confirm && record.cid == 0)) &&
                    (confirm || record.source == source) && record.category == draft.category &&
                    record.actionType == draft.actionType && abs(record.startMs - draft.startMs) <= 1 &&
                    abs(record.endMs - draft.endMs) <= 1 &&
                    !LocalSponsorPolicy.isSuppressed(suppressed,bvid:item.bv,cid:item.cid,segment:record.toSponsorSegment())
            }
            let row = existing ?? LocalSponsorSegmentRecord(id:"local_" + UUID().uuidString,bvid:item.bv,
                cid:item.cid,videoTitle:item.title,upMid:item.mid,upName:item.name,
                startMs:draft.startMs,endMs:draft.endMs,category:draft.category,actionType:draft.actionType,
                source:source,note:SponsorSegment.excerpt(note,limit:160),createdAtMs:now,updatedAtMs:now)
            records.append(row)
            restoring.insert(LocalSponsorPolicy.fingerprint(category:row.category,startMs:row.startMs,endMs:row.endMs))
        }
        var ids = Set<String>()
        segments = Array((records + segments).filter { ids.insert($0.id).inserted }.prefix(LocalSponsorPolicy.segmentLimit))
        suppressed.removeAll {
            $0.bvid == item.bv && ($0.cid == 0 || $0.cid == item.cid) && restoring.contains($0.fingerprint)
        }
    }

    func visible(_ rows:[SponsorSegment],for item:Media,config:SponsorBlockConfig) -> [SponsorSegment] {
        guard config.localEnabled,!suppressed.isEmpty else { return rows }
        let relevant = suppressed.filter { $0.bvid == item.bv && ($0.cid == 0 || item.cid == 0 || $0.cid == item.cid) }
        guard !relevant.isEmpty else { return rows }
        return rows.filter { !LocalSponsorPolicy.isSuppressed(relevant,bvid:item.bv,cid:item.cid,segment:$0) }
    }

    mutating func suppress(_ row: SponsorSegment, for item: Media, now: Int) {
        guard !row.uuid.trimmed.isEmpty,!item.bv.isEmpty,item.cid > 0 else { return }
        let key = LocalSponsorPolicy.fingerprint(category:row.category,startMs:row.startMs,endMs:row.endMs)
        if row.local && !row.communityBackup {
            segments.removeAll { $0.id == row.uuid && $0.bvid == item.bv && ($0.cid == 0 || $0.cid == item.cid) }
        }
        suppressed.removeAll { $0.bvid == item.bv && $0.cid == item.cid && $0.fingerprint == key }
        let id = row.communityBackup ? row.identity : row.uuid
        suppressed.insert(SuppressedSponsorSegment(bvid:item.bv,cid:item.cid,segmentId:id,localID:row.local,
                                                   fingerprint:key,createdAtMs:now),at:0)
        suppressed = Array(suppressed.prefix(LocalSponsorPolicy.suppressedLimit))
    }

    mutating func upsert(_ input: LocalSponsorUpRule, now: Int) {
        guard input.upMid > 0, input.skipIntroSeconds.isFinite, input.skipOutroSeconds.isFinite else { return }
        var rule = input
        rule.skipIntroSeconds = min(300,max(0,input.skipIntroSeconds))
        rule.skipOutroSeconds = min(300,max(0,input.skipOutroSeconds))
        rule.updatedAtMs = now
        upRules.removeAll { $0.upMid == rule.upMid }
        guard rule.skipIntroSeconds > 0 || rule.skipOutroSeconds > 0 else { return }
        upRules.insert(rule,at:0)
        upRules = Array(upRules.prefix(LocalSponsorPolicy.upRuleLimit))
    }

    mutating func correct(_ row:SponsorSegment,category:String,item:Media,duration:Double,now:Int,
                          preserveNote:Bool = true) throws {
        guard row.local,!row.uuid.isEmpty,category != row.category,
              SponsorBlockContribution.actions(category).contains(row.action),
              !LocalSponsorPolicy.isSuppressed(suppressed,bvid:item.bv,cid:item.cid,segment:row)
        else { throw Failure("本地片段已变化或不支持该类别") }
        if !row.communityBackup,let saved = segments.first(where:{ $0.id == row.uuid }) {
            guard saved.bvid == item.bv,saved.cid == item.cid || saved.cid == 0,
                  saved.category == row.category,saved.actionType == row.action,
                  saved.startMs == row.startMs,saved.endMs == row.endMs else { throw Failure("本地片段已变化") }
            try changeCategory(row.uuid,to:category,now:now)
        } else {
            guard row.communityBackup || row.chapter || row.rule || row.inferred != nil else { throw Failure("该片段已移除") }
            // A generated interval has no persistent record. Override this
            // occurrence without altering the creator's rule for other videos.
            let draft = SponsorSegmentDraft(startMs:row.startMs,endMs:row.endMs,category:category,actionType:row.action)
            try save([draft],for:item,duration:duration,now:now,note:preserveNote ? row.note : "")
            suppress(row,for:item,now:now)
        }
    }

    mutating func changeCategory(_ id: String, to category: String, now: Int) throws {
        guard let index = segments.firstIndex(where:{ $0.id == id }),
              SponsorBlockContribution.actions(category).contains(segments[index].actionType) else {
            throw Failure("该片段不存在或类别不支持原片段动作")
        }
        segments[index].category = category
        segments[index].updatedAtMs = now
    }
}

struct SponsorFile: Sendable {
    let url: URL
    static let maxBytes = 12 * 1024 * 1024
    static func decode(_ data: Data) throws -> LocalSponsorLibrary {
        guard data.count <= maxBytes else { throw Failure("片段库不能大于 12 MB") }
        let library = try JSONDecoder().decode(LocalSponsorLibrary.self,from:data)
        guard library.version == 1,
              library.segments.count <= LocalSponsorPolicy.segmentLimit,
              library.upRules.count <= LocalSponsorPolicy.upRuleLimit,
              library.suppressed.count <= LocalSponsorPolicy.suppressedLimit else { throw Failure("片段库版本或记录数量超出支持范围") }
        return library
    }
    func read() throws -> LocalSponsorLibrary {
        guard FileManager.default.fileExists(atPath:url.path) else { return LocalSponsorLibrary() }
        return try Self.decode(Data(contentsOf:url,options:.mappedIfSafe))
    }
    static func encode(_ library:LocalSponsorLibrary) throws -> Data {
        guard library.whitelistedUps.count <= LocalSponsorPolicy.whitelistLimit else {
            throw Failure("UP 主白名单最多保存 \(LocalSponsorPolicy.whitelistLimit) 人")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        let bytes = try encoder.encode(library)
        guard bytes.count <= maxBytes else { throw Failure("片段库超过 12 MB，无法保存") }
        return bytes
    }
    @discardableResult func edit(_ change:(inout LocalSponsorLibrary,Int) throws -> Void) throws -> LocalSponsorLibrary {
        var value = try read()
        try change(&value,Int(Date().timeIntervalSince1970 * 1000))
        let bytes = try Self.encode(value)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:url,options:.atomic)
        return value
    }
}

actor SponsorStore {
    static let shared = SponsorStore()
    private let file = SponsorFile(url:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("BiliPai/sponsor_block_local_library.json"))
    private var badgeLibrary: LocalSponsorLibrary?
    func read() throws -> LocalSponsorLibrary { try file.read() }
    func hasSponsor(_ bvid:String) async throws -> Bool {
        if badgeLibrary == nil { badgeLibrary = try file.read() }
        if badgeLibrary?.hasSponsor(bvid) == true { return true }
        return try await SponsorCommunityBackup.shared.hasSponsor(bvid,suppressed:badgeLibrary?.suppressed ?? [])
    }
    private func updateBadges(_ library:LocalSponsorLibrary) {
        badgeLibrary = library
        NotificationCenter.default.post(name:.sponsorLocalBadgesChanged,object:nil)
    }
    @discardableResult func edit(_ change:@Sendable (inout LocalSponsorLibrary,Int) throws -> Void) throws -> LocalSponsorLibrary {
        let result = try file.edit(change)
        updateBadges(result)
        return result
    }
    func merge(_ url:URL) throws -> (LocalSponsorLibrary,Int) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size <= SponsorFile.maxBytes
        else { throw Failure("片段库不能大于 12 MB") }
        let imported = try SponsorFile.decode(Data(contentsOf:url,options:.mappedIfSafe))
        var count = 0
        let result = try file.edit { current,_ in
            (current,count) = LocalSponsorPolicy.merge(existing:current,imported:imported)
        }
        updateBadges(result)
        return (result,count)
    }
}

extension Notification.Name {
    static let sponsorChanged = Notification.Name("BiliPaiSponsorChanged")
}

enum SponsorResolution {
    // SponsorBlockPlugin.resolvePlaybackSponsorSegments ranks the evidence
    // source before comparing confidence. Community rows are accepted first.
    private static func priority(_ row:SponsorSegment) -> Int {
        if row.rule { return 90 }
        if row.communityBackup { return 80 }
        if row.chapter { return 70 }
        switch row.inferred {
        case .summary:return 60
        case .comments:return 55
        case .bullets:return 50
        case .subtitles:return 45
        case nil:return 100
        }
    }
    private static func precedes(_ a:SponsorSegment,_ b:SponsorSegment,minimum:Double) -> Bool {
        let eligibleA = !a.coversRange || a.end-a.start >= minimum
        let eligibleB = !b.coversRange || b.end-b.start >= minimum
        if eligibleA != eligibleB { return eligibleA }
        let sourceA = priority(a),sourceB = priority(b)
        if sourceA != sourceB { return sourceA > sourceB }
        if a.locked != b.locked { return a.locked > b.locked }
        if a.localConfidence != b.localConfidence { return a.localConfidence > b.localConfidence }
        if a.votes != b.votes { return a.votes > b.votes }
        return a.startMs < b.startMs
    }

    static func segments(remote:[SponsorSegment],local:[SponsorSegment],
                         config:SponsorBlockConfig,duration:Double) -> [SponsorSegment] {
        guard config.enabled,duration > 0,duration.isFinite else { return [] }
        func normalized(_ row:SponsorSegment) -> SponsorSegment? {
            guard config.behavior(row.category) != .disabled, row.start.isFinite,row.end.isFinite,
                  row.start >= 0, row.start < duration, row.end >= row.start else { return nil }
            if row.coversRange && row.end <= row.start { return nil }
            var value = row
            value.end = min(duration,row.end)
            return value
        }
        var accepted = [SponsorSegment](), ids = Set<String>(), values = Set<SponsorSegmentDraft>()
        if config.mode != .localOnly {
            let ranked = remote.compactMap(normalized).sorted {
                $0.locked == $1.locked ? $0.votes > $1.votes : $0.locked > $1.locked
            }
            for row in ranked where !row.local {
                let shape = SponsorSegmentDraft(startMs:row.startMs,endMs:row.endMs,category:row.category,actionType:row.action)
                if values.insert(shape).inserted && ids.insert(row.identity).inserted { accepted.append(row) }
            }
        }
        if config.localEnabled {
            let candidates = local.compactMap(normalized).sorted {
                precedes($0,$1,minimum:config.minimum)
            }
            for row in candidates where row.local && !accepted.contains(where:{ overlaps($0,row) }) {
                accepted.append(row)
            }
        }
        return accepted.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
    }
    private static func overlaps(_ a:SponsorSegment,_ b:SponsorSegment) -> Bool {
        if b.action == "poi" { return a.action == "poi" && abs(a.startMs - b.startMs) <= 4000 }
        if b.action == "full" { return a.action == "full" && a.category == b.category }
        guard a.coversRange,b.coversRange else { return false }
        let amount = min(a.endMs,b.endMs) - max(a.startMs,b.startMs)
        let shorter = min(a.endMs-a.startMs,b.endMs-b.startMs)
        return amount >= 3000 || (amount > 0 && shorter > 0 && Double(amount) / Double(shorter) >= 0.4)
    }
}

// PluginPollingPolicy and SponsorBlockPlaybackSession. All times in seconds.
// Use uptime for the retry window and media time for boundaries and rewinds.
struct SponsorPlaybackClock {
    private var lastSample:Double?
    private var lastUpdate:Double?
    private var moving:Bool?
    private var protectedUntil:Double?
    private var anchor:Double?
    private var nextBoundary = Double.infinity
    mutating func relocate(_ position:Double,afterAutomaticSkipAt now:Double? = nil) {
        self = SponsorPlaybackClock()
        anchor = position
        if let now { protectedUntil = now + 3 }
    }
    mutating func invalidateRows() { lastUpdate = nil }
    mutating func observe(_ position:Double,now:Double,moving playing:Bool,
                          polling:Bool = true) -> (dispatch:Bool,rearm:Bool) {
        guard position.isFinite,position >= 0,now.isFinite else { return (false,false) }
        let protected = protectedUntil.map { now < $0 } ?? false
        let expired = protectedUntil != nil && !protected
        if expired { protectedUntil = nil }
        let before = anchor ?? position
        // Unlike the upstream forward-only index, update() scans every row.
        // Ignore a decoder rollback during grace so a stale sample cannot
        // jump into an earlier, previously unvisited segment. seek() clears
        // this protection immediately for an explicit rewind or replay.
        if protected && position < before - 2 { return (false,false) }
        let rewind = !protected && position < before - 2
        if !protected || position > before { anchor = position }
        let backward = lastSample.map { position < $0 } ?? false
        // START_PLUGIN_CHECK applies only to ordinary periodic work. The
        // initial binding, changed rows, seeks and exact boundaries are events.
        let periodic = polling && playing && (lastUpdate.map { now >= $0 + 0.75 } ?? true)
            && (lastSample.map { position >= $0 + 0.4 } ?? true)
        // Leaving a mute or reaching a short segment must not wait for a poll.
        guard lastUpdate == nil || moving != playing || backward || rewind || expired ||
                position >= nextBoundary || periodic || (!playing && lastSample != position)
        else { return (false,false) }
        lastUpdate = now
        lastSample = position
        moving = playing
        return (true,rewind)
    }
    mutating func setNextBoundary(_ value:Double) { nextBoundary = value }
}

// VideoPlaybackPolicies.resolveSponsorBlockSkipTargetPositionMs. Never
// subtract a second from the end, including for sub-second videos.
struct SponsorSkipTransition {
    let target:Double
    let terminal,resume:Bool
    init?(end:Double,duration:Double,online:Bool,playing:Bool) {
        guard end.isFinite else { return nil }
        let known = duration.isFinite && duration > 0
        target = known ? min(duration,max(0,end)) : max(0,end)
        terminal = known && end >= duration
        resume = online || playing
    }
    // An explicit A/B range is a request to play at least part of that
    // range. Suppress an automatic jump that would consume the entire
    // loop, without marking the segment skipped or spending SKIP_ONCE.
    static func crossesEntireLoop(_ row:SponsorSegment,_ loop:AbLoop) -> Bool {
        guard row.action == "skip",loop.isActive,let a = loop.aMs,let b = loop.bMs else { return false }
        return row.startMs <= a && row.endMs >= b
    }
    // SponsorResolution orders segments by start. Protect the head of a
    // contiguous chain only if all its remaining automatic actions could
    // actually run. Manual prompts and mutes do not advance the playhead.
    static func coversLoopHead(_ row:SponsorSegment,loop:AbLoop,rows:[SponsorSegment],
                               eligible:(SponsorSegment)->Bool) -> Bool {
        guard row.action == "skip",loop.isActive,let a = loop.aMs,let b = loop.bMs,
              row.startMs <= a,row.endMs > a else { return false }
        if crossesEntireLoop(row,loop) { return true }
        var edge = row.endMs
        for tail in rows where tail.action == "skip" {
            if tail.startMs > edge { break }
            guard tail.endMs > edge,eligible(tail) else { continue }
            edge = tail.endMs
            if edge >= b { return true }
        }
        return false
    }
    // A partial tail jump ends this lap at B. Resolve the actual seek to A
    // separately from the interval counted as skipped, without exposing a
    // frame after B or generating an end-of-file notification.
    func lap(_ loop:AbLoop,position:Double) -> (rewind:Double,limit:Double)? {
        guard loop.isActive,let a = loop.aMs,let b = loop.bMs,position.isFinite else { return nil }
        let start = Double(a)/1000,limit = Double(b)/1000
        guard position >= start,position < limit,target >= limit else { return nil }
        return (start,limit)
    }
    // The service may advertise a tail longer than the AVPlayerItem. Use
    // the resolved end for local statistics and keep the original identity
    // for the undo banner, source comparisons and community feedback.
    func recorded(_ row:SponsorSegment,limit:Double? = nil) -> SponsorSegment? {
        let end = min(target,limit ?? target)
        guard row.action == "skip",row.start.isFinite,row.start >= 0,end > row.start else { return nil }
        var record = row
        record.end = end
        return record
    }
    struct Completion {
        private(set) var revision:UInt?
        private(set) var handled = false
        mutating func arm(_ value:UInt) { revision = value; handled = false }
        // The user may undo a jump to the end before either completion
        // arrives. Treat it just like a delayed notification after replay.
        func permitsLaterEnd(_ current:UInt,actual:Double,duration:Double,seeking:Bool) -> Bool {
            guard let revision,revision != current else { return true }
            return !seeking && duration.isFinite && duration > 0 && actual.isFinite &&
                actual >= duration-min(0.05,duration/2)
        }
        mutating func take(_ value:UInt,actual:Double,duration:Double,notification:Bool) -> Bool {
            guard revision == value,!handled else { return false }
            guard notification || (duration.isFinite && duration > 0 && actual.isFinite &&
                actual >= duration-min(0.05,duration/2)) else { return false }
            handled = true
            return true
        }
    }
}

struct SponsorCursor {
    private var playback = SponsorPlaybackClock()
    private var target:SponsorDraftTarget?
    private var pendingMutes = Set<String>()
    // Undo is a request to watch a time interval, not just one UUID. Another
    // overlapping skip, including one fetched later, must not jump over it.
    private var watching:Range<Double>?
    // AVKit can seek independently of Transport's explicit seek ticket.
    private(set) var rewindRevision:UInt = 0
    // A replaceCurrentItem or a reload of this same logical part is not
    // SponsorBlockPlaybackSession.onUserSeek. Carry decisions only. The new
    // item owns its clock, playback prompts and resolved mute intervals.
    func forReload(_ next:SponsorDraftTarget) -> Self {
        guard next == target else { return Self() }
        var result = Self()
        result.target = next
        result.consumed = consumed
        result.once = once
        result.watching = watching
        result.pendingMutes = pendingMutes.union(muted)
        return result
    }
    mutating func installSource(at position:Double,now:Double,rows:[SponsorSegment],config:SponsorBlockConfig) {
        guard position.isFinite,position >= 0 else { return }
        playback.relocate(position,afterAutomaticSkipAt:position > 0 ? now : nil)
        // A short-lived zero from a replacement decoder cannot re-arm a
        // segment. Explicit scrubs still call seek() and bypass that guard.
        if let watching,position >= watching.upperBound { self.watching = nil }
        retainMutes(at:position,rows:rows)
        _ = update(position,rows:rows,config:config,advancing:false)
    }
    // SponsorBlockPlaybackSession.applyResolvedSegments keeps both skip
    // sets until the playback changes, even across an empty refresh.
    mutating func prepareRefresh(for next:SponsorDraftTarget) {
        if target != next {
            self = Self()
            target = next
        }
        pendingMutes.formUnion(muted)
        muted.removeAll()
        playback.invalidateRows()
    }
    mutating func replaceRows(at time:Double,rows:[SponsorSegment],config:SponsorBlockConfig) {
        muted.formUnion(pendingMutes)
        pendingMutes.removeAll()
        retainMutes(at:time,rows:rows)
        muted = muted.filter { id in rows.contains { $0.identity == id && config.behavior($0).skips &&
            $0.end - $0.start >= config.minimum } }
    }
    mutating func relocate(_ position:Double,afterAutomaticSkipAt now:Double? = nil) {
        // A loop can start before the protected span. A different skip
        // wholly before it must not remove the user's request to watch it.
        if let watching,position > watching.lowerBound { self.watching = nil }
        playback.relocate(position,afterAutomaticSkipAt:now)
    }
    mutating func online(_ time:Double,now:Double,rows:[SponsorSegment],config:SponsorBlockConfig,
                         advancing:Bool,polling:Bool = true,loop:AbLoop = .init()) -> (skip:SponsorSegment?,marker:SponsorSegment?)? {
        let sample = playback.observe(time,now:now,moving:advancing,polling:polling)
        guard sample.dispatch else { return nil }
        if sample.rearm { rearm(time,rows:rows) }
        return update(time,rows:rows,config:config,advancing:advancing,loop:loop)
    }
    private var consumed = Set<String>()
    private var once = Set<String>()
    private(set) var muted = Set<String>()
    private var muteAnnounced = false
    mutating func endMute() {
        muted.removeAll()
        pendingMutes.removeAll()
        muteAnnounced = false
    }
    // VideoPlaybackViewModel shows one reason when the original volume
    // is captured. Pre-muting while paused must not spend that announcement.
    mutating func muteNotice(rows:[SponsorSegment],advancing:Bool,enabled:Bool) -> SponsorSegment? {
        guard advancing,!muteAnnounced,!muted.isEmpty,
              let row = rows.first(where:{ $0.action == "mute" && muted.contains($0.identity) }) else { return nil }
        muteAnnounced = true
        return enabled ? row : nil
    }
    var shouldMute:Bool { !muted.isEmpty }
    private mutating func rearm(_ time:Double,rows:[SponsorSegment]) {
        rewindRevision &+= 1
        watching = nil
        pendingMutes.removeAll()
        for row in rows where time <= row.end { consumed.remove(row.identity) }
    }
    mutating func seek(_ time:Double,rows:[SponsorSegment]) {
        playback.relocate(time)
        rearm(time,rows:rows)
        retainMutes(at:time,rows:rows)
    }
    // VideoPlayerSection seeks the player and danmaku directly at A.
    // Unlike notifyPluginsOfExplicitSeek this must not discard an Undo or
    // rearm a consumed skip spanning A (which could jump straight past B
    // on every pass). Later ordinary segments can run on the next lap.
    mutating func loop(to time:Double,rows:[SponsorSegment],config:SponsorBlockConfig) {
        guard time.isFinite,time >= 0 else { return }
        rewindRevision &+= 1
        playback.relocate(time)
        if let watching,time >= watching.upperBound { self.watching = nil }
        pendingMutes.removeAll()
        for row in rows where row.start > time { consumed.remove(row.identity) }
        retainMutes(at:time,rows:rows)
        _ = update(time,rows:rows,config:config,advancing:false)
    }
    // Keep skip-once history. Defer any overlapping automatic jumps until
    // the returned interval ends without marking another row as consumed.
    mutating func jumpBack(_ row:SponsorSegment,rows:[SponsorSegment],config:SponsorBlockConfig) {
        seek(row.start,rows:rows)
        if config.skipUndoBannerEnabled == true { suppressForSession(row) }
        else { consume(row,behavior:config.behavior(row)) }
        if row.coversRange,row.start.isFinite,row.end.isFinite,row.end > row.start {
            watching = row.start..<row.end
        }
    }
    // SponsorBlockPlaybackSession.suppressAutoSkipForSession. Once survives
    // seek, A/B repeat, a new source and a refresh of this logical part.
    mutating func suppressForSession(_ row:SponsorSegment) {
        consume(row,behavior:.skipOnce)
        muted.remove(row.identity)
        pendingMutes.remove(row.identity)
        if muted.isEmpty { muteAnnounced = false }
    }
    mutating func retainMutes(at time:Double,rows:[SponsorSegment]) {
        playback.invalidateRows()
        muted = muted.filter { id in rows.contains { $0.action == "mute" && $0.identity == id && time >= $0.start && time < $0.end } }
        if muted.isEmpty { muteAnnounced = false }
    }
    mutating func consume(_ row:SponsorSegment,behavior:SponsorBehavior) {
        consumed.insert(row.identity)
        if behavior == .skipOnce { once.insert(row.identity) }
        playback.invalidateRows()
    }
    mutating func update(_ time:Double,rows:[SponsorSegment],config:SponsorBlockConfig,advancing:Bool = true,
                         loop:AbLoop = .init()) -> (skip:SponsorSegment?,marker:SponsorSegment?) {
        var active = Set<String>()
        var skip:SponsorSegment?, marker:SponsorSegment?
        var protectedHead:Bool?
        if let watching,time >= watching.upperBound { self.watching = nil }
        // Keep the release boundary even if the original row is removed
        // during a local or community refresh.
        var boundary = watching?.upperBound ?? Double.infinity
        for row in rows where row.coversRange && time < row.end {
            if row.start > time {
                boundary = min(boundary,row.start)
                continue
            }
            boundary = min(boundary,row.end)
            let id = row.identity
            let behavior = config.behavior(row)
            guard behavior != .disabled, behavior != .marker, row.end-row.start >= config.minimum else { continue }
            if row.action == "mute" && muted.contains(id) && behavior.skips {
                active.insert(id)
                if advancing && behavior == .skipOnce { once.insert(id) }
                continue
            }
            // SponsorBlockPlaybackSession.onPositionUpdate leaves a manual
            // candidate at the head until it is skipped, dismissed or ends.
            // Continue scanning for mute tails and the next boundary only.
            guard marker == nil,skip == nil,!consumed.contains(id),!once.contains(id) else { continue }
            if behavior == .manual {
                marker = row
            } else if row.action == "mute" {
                // Pre-mute both tracks before resume without spending a one-time action.
                active.insert(id)
                if advancing && behavior == .skipOnce { once.insert(id) }
            } else if advancing && skip == nil && row.end <= (watching?.lowerBound ?? .infinity) {
                if loop.isActive,let a = loop.aMs,row.startMs <= a,row.endMs > a {
                    if protectedHead == nil {
                        protectedHead = SponsorSkipTransition.coversLoopHead(row,loop:loop,rows:rows) { next in
                            !consumed.contains(next.identity) && !once.contains(next.identity) &&
                            next.end <= (watching?.lowerBound ?? .infinity) &&
                            next.end-next.start >= config.minimum && config.behavior(next).skips
                        }
                    }
                    if protectedHead == true { continue }
                }
                skip = row
                consume(row,behavior:behavior)
            }
        }
        playback.setNextBoundary(boundary)
        if active.isDisjoint(with:muted) { muteAnnounced = false }
        muted = active
        return (skip, skip == nil ? marker : nil)
    }
}

// PlayerOverlayModels.resolveSponsorMarkerAtSeekPosition uses closed
// intervals for previews. Actual playback remains half-open at the end.
enum SponsorSeekPreview {
    static func marker(at position:Double,duration:Double,rows:[SponsorSegment]) -> SponsorSegment? {
        guard !rows.isEmpty,let at = SponsorBlockContribution.ms(position) else { return nil }
        if let range = rows.first(where:{ row in
            row.action != "full" && row.endMs > row.startMs && row.startMs <= at && at <= row.endMs
        }) { return range }
        let tolerance = max(1_500,(SponsorBlockContribution.ms(duration) ?? 0) / 120)
        return rows.first { $0.action == "poi" && abs(at - $0.startMs) <= tolerance }
    }
    static func label(_ row:SponsorSegment) -> String {
        func time(_ ms:Int) -> String {
            let seconds = max(0,ms) / 1000
            let suffix = String(format:"%02d:%02d",seconds / 60 % 60,seconds % 60)
            return seconds >= 3600 ? "\(seconds / 3600):" + suffix : suffix
        }
        let start = row.title + " · " + time(row.startMs)
        return row.action == "poi" || row.endMs <= row.startMs ? start : start + "-" + time(row.endMs)
    }
}

// VideoPlaybackPolicies.buildSponsorUndoSkipUiState uses the resolved end
// of the seek, which may be shorter than the original community interval.
enum SponsorUndoPolicy {
    // A rewind to A can still be outstanding when the user taps Undo.
    // The banner belongs to the undo seek, never the previous lap's seek.
    struct Return {
        let seek:UUID
        let revision:UUID
        let row:SponsorSegment
        func arrival(ticket:UUID,revision:UUID,actual:Double,finished:Bool) -> Bool? {
            guard ticket == seek,self.revision == revision else { return nil }
            guard finished,actual.isFinite,actual >= 0,row.start.isFinite,row.end > row.start,
                  actual < row.end else { return false }
            return abs(actual-row.start) <= 0.5
        }
    }
    static func savedSeconds(_ row:SponsorSegment,target:Double) -> Int? {
        guard !row.uuid.trimmed.isEmpty,row.start.isFinite,
              let start = SponsorBlockContribution.ms(max(0,row.start)),
              let end = SponsorBlockContribution.ms(target),end > start else { return nil }
        return max(1,(end-start)/1000)
    }
}

// Freeze the displayed action, including its playback and seek. The same
// community UUID may occur on another part or after a replay.
struct SponsorPlaybackPrompt:Equatable {
    enum Kind:Equatable { case offer,undo,mute }
    enum Action:Equatable { case skip,watch,undo,vote(Bool),dismissUndo,unmute }
    let target:SponsorDraftTarget
    let playback:UUID
    let seek:UInt
    let row:SponsorSegment
    let kind:Kind
    var rewind:UInt = 0
    var feedbackRevision:UUID?
    static func resolve(_ kind:Kind,target:SponsorDraftTarget,playback:UUID,seek:UInt,rewind:UInt,
                        undo:SponsorSegment?,offer:SponsorSegment?,seeking:Bool,
                        rows:[SponsorSegment],config:SponsorBlockConfig,muted:SponsorSegment? = nil) -> Self? {
        let selected:SponsorSegment
        switch kind {
        case .undo:
            guard let undo,rows.contains(undo) else { return nil }
            selected = undo
        case .offer:
            guard !seeking,let offer,rows.contains(offer),offer.identity != undo?.identity,
                  config.behavior(offer) == .manual else { return nil }
            selected = offer
        case .mute:
            guard !seeking,let muted,muted.action == "mute",rows.contains(muted),
                  config.behavior(muted).skips else { return nil }
            selected = muted
        }
        return Self(target:target,playback:playback,seek:seek,row:selected,kind:kind,rewind:rewind)
    }
    func accepts(_ action:Action,current:Self?,position:Double) -> Bool {
        guard self == current else { return false }
        if kind == .undo { return action == .undo || action == .dismissUndo || action == .vote(false) }
        guard row.coversRange,position.isFinite,position >= row.start,position < row.end else { return false }
        if kind == .mute { return action == .unmute }
        switch action {
        case .watch,.skip,.vote: return true
        case .undo,.dismissUndo,.unmute: return false
        }
    }
}

// PlayerSponsorSegmentsPanel resolves each row by action and effective behavior.
struct SponsorSegmentInfo {
    enum Jump:Equatable {
        case locate,skip
        var label:String { self == .skip ? "跳过此片段" : "跳至此片段" }
    }
    let row:SponsorSegment
    let behavior:SponsorBehavior
    var actionName:String {
        switch row.action {
        case "poi":return "时间点"
        case "full":return "整段"
        case "mute":return "静音"
        default:return "跳过"
        }
    }
    func detail(offline:Bool) -> String {
        [source(offline:offline),actionName,label].joined(separator:" · ")
    }
    func source(offline:Bool) -> String {
        guard row.local,let origin = row.storedSource else { return row.sourceLabel(offline:offline) }
        switch origin {
        case "local_manual":return "本地手标"
        case "local_confirmed":return "本地已确认"
        case "local_up_rule":return "UP 固定规则"
        case "local_community_backup":return "社区备份"
        case "local_chapter":return "视频章节"
        case "local_ai_summary":return "AI 总结"
        case "local_comment":return "评论指路"
        case "local_subtitle":return "字幕识别"
        case "local_danmaku":return "弹幕线索"
        default:return "本地识别"
        }
    }
    func explanation(offline:Bool,privateMode:Bool) -> String? {
        guard !privateMode else { return nil }
        let text = SponsorSegment.excerpt(row.note,limit:160)
        return text.isEmpty || text == source(offline:offline) ? nil : text
    }
    // A change of whitelist, threshold or source while a row was visible
    // must not turn a displayed "locate" action into a real skip.
    func acceptsJump(rows:[SponsorSegment],effective:SponsorBlockConfig) -> Bool {
        effective.enabled && jump != nil &&
            effective.behavior(row) == behavior && rows.contains(row)
    }
    var jump:Jump? {
        if row.action == "full" { return nil }
        return row.action == "poi" || row.action == "mute" || behavior == .marker ? .locate : .skip
    }
    var label:String {
        if row.action == "full" { return "整段标记" }
        if row.action == "poi" { return "仅定位" }
        if behavior == .disabled { return "禁用" }
        if row.action == "mute" {
            if behavior == .automatic { return "总是静音" }
            if behavior == .skipOnce { return "静音一次" }
        }
        return behavior.label
    }
    static func time(_ ms:Int) -> String {
        guard ms > 0 else { return "00:00" }
        let hours = ms / 3600000
        let prefix = hours > 0 ? String(format:"%02ld:",hours) : ""
        return prefix + SponsorBlockContribution.formatTime(ms % 3600000)
    }
    var range:String {
        if row.action == "full" { return "整个视频" }
        let start = Self.time(row.startMs)
        return row.action == "poi" ? start : start + " 至 " + Self.time(row.endMs)
    }
    var title:String { Self.categoryTitle(row.category) }
    static func categoryTitle(_ key:String) -> String {
        switch key {
        case "sponsor":return "赞助/恰饭"
        case "selfpromo":return "无偿/自我推广"
        case "exclusive_access":return "独家访问/抢先体验"
        case "interaction":return "三连/互动提醒"
        case "poi_highlight":return "精彩时刻/重点"
        case "intro":return "过场/开场动画"
        case "outro":return "鸣谢/结束画面"
        case "preview":return "回顾/概要"
        case "padding":return "填充内容/前黑/后黑"
        case "filler":return "离题闲聊/玩笑"
        case "music_offtopic":return "音乐：非音乐部分"
        case "jumpscare":return "惊吓片段"
        default:return SponsorBlock.category(key)?.title ?? key
        }
    }
    func categories(offline:Bool) -> [SponsorCategoryInfo] {
        guard row.allowsFeedback(offline:offline),row.local || row.action != "full" else { return [] }
        return SponsorBlock.categories.filter {
            $0.key != row.category && (row.local ? $0.actions.contains(row.action) : !$0.key.hasPrefix("aigc_"))
        }
    }

    // PlayerSponsorSegmentsPanel keeps its selected marker when moving
    // between the vote and category screens. A category or a timestamp
    // alone cannot identify two overlapping submissions.
    struct Feedback {
        let id = UUID()
        let info:SponsorSegmentInfo
        let target:SponsorDraftTarget
        let revision:UUID
        let settings:SponsorBlockConfig
        let offline,privacy:Bool
        init?(_ info:SponsorSegmentInfo,target:SponsorDraftTarget?,revision:UUID,
              settings:SponsorBlockConfig,offline:Bool,privacy:Bool) {
            guard let target,settings.enabled,info.row.allowsFeedback(offline:offline),
                  (info.row.local ? settings.localEnabled : (!privacy && settings.mode != .localOnly)) else { return nil }
            self.info = info
            self.target = target
            self.revision = revision
            self.settings = settings
            self.offline = offline
            self.privacy = privacy
        }
        func valid(target:SponsorDraftTarget?,revision:UUID,settings:SponsorBlockConfig,
                   whitelisted:Bool,offline:Bool,privacy:Bool,rows:[SponsorSegment]) -> Bool {
            self.target == target && self.revision == revision && self.settings == settings &&
                self.privacy == privacy && self.offline == offline &&
                settings.applyingWhitelist(whitelisted).behavior(info.row) == info.behavior &&
                rows.contains(info.row)
        }
        func accepts(_ category:SponsorCategoryInfo) -> Bool {
            info.categories(offline:offline).contains(category)
        }
    }
}

struct SponsorDraftTarget: Equatable {
    let session: UUID
    let bv: String
    let cid: Int
}

struct SponsorFields: Equatable, Identifiable {
    var id = UUID()
    var start: String?
    var end: String?
    var category = "sponsor"
    var action = "skip"

    func draft(defaultEnd:String,duration:Int) -> SponsorSegmentDraft? {
        let a = action == "full" ? 0 : SponsorBlockContribution.parseTime(start ?? "0")
        guard let a else { return nil }
        let b = action == "full" || action == "poi" ? a : SponsorBlockContribution.parseTime(end ?? defaultEnd)
        guard let b else { return nil }
        let row = SponsorSegmentDraft(startMs:a,endMs:b,category:category,actionType:action)
        return SponsorBlockContribution.valid(row,durationMs:duration) ? row : nil
    }
}

// Keep a partial success in this editor only. A retry never re-reads an
// implicit endpoint from a moving clock, or writes a second local copy.
struct SponsorSubmission:Equatable {
    let target:SponsorDraftTarget
    let settings:SponsorBlockConfig
    let duration:Double
    let drafts:[SponsorSegmentDraft]
    let offline:Bool
    var privateMode = false
    var sends:Bool { !privateMode && settings.sends(offline:offline) }
    func accepts(_ current:SponsorDraftTarget?,settings live:SponsorBlockConfig,offline local:Bool,
                 privateMode hidden:Bool = false) -> Bool {
        target == current && live == settings && offline == local && privateMode == hidden
    }
    func operation(after saved:Self?) -> (local:Bool,remote:Bool)? {
        if let saved {
            guard self == saved,settings.localEnabled,sends else { return nil }
            return (false,true)
        }
        guard settings.localEnabled || sends else { return nil }
        return (settings.localEnabled,sends)
    }
}

struct SponsorDraftMemory {
    private var key: SponsorDraftTarget?
    private var entries = [SponsorFields]()
    private var saved: TimeInterval = 0
    mutating func remember(_ rows:[SponsorFields],for target:SponsorDraftTarget,now:TimeInterval) {
        guard target.cid > 0,!target.bv.trimmed.isEmpty,!rows.isEmpty else { return }
        entries = rows
        key = target
        saved = now
    }
    mutating func restore(for target:SponsorDraftTarget,now:TimeInterval) -> [SponsorFields]? {
        guard key == target,now >= saved,now-saved <= 300,!entries.isEmpty else {
            self = SponsorDraftMemory()
            return nil
        }
        return entries
    }
}
