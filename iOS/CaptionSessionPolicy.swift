// GPL-3.0 · PiliSubtitleSessions / PiliSubtitleTools / SubtitleOverridePolicyTest.
import Foundation

// Only the trusted subtitle file transport can produce this error. Do not
// treat a platform business code or text inside an error as a CDN response.
struct CaptionCDNFailure:LocalizedError,Sendable {
    let status:Int
    var errorDescription:String? { "字幕请求失败（HTTP \(status)）" }
    var mayRefresh:Bool { [401,403,404,410,412].contains(status) }
    var blocksRefresh:Bool { status == 429 || status == 451 }
}

// VideoPlaybackPolicies.shouldApplySubtitleLoadResult and
// resolveSubtitleTrackBindingMismatchReason. A renewed URL may change
// during one load, but its key, language and slot must remain identical.
enum CaptionLoadPolicy {
    struct Binding:Equatable,Sendable {
        struct Track:Equatable,Sendable {
            let key,language:String
            init(_ track:CaptionTrack) { key = track.id; language = track.language }
        }
        let session,token:UUID
        let part:CaptionShelf.Key?
        let primary,secondary:Track?
        init(session:UUID,token:UUID,part:CaptionShelf.Key?,primary:CaptionTrack?,secondary:CaptionTrack?) {
            self.session = session
            self.token = token
            self.part = part
            self.primary = primary.map(Track.init)
            self.secondary = secondary.map(Track.init)
        }
    }

    // A refreshed manifest may list several same-language tracks. Never
    // substitute a neighbour or retry the identical expired URL.
    static func refreshed(_ previous:CaptionTrack,options:[CaptionTrack]) -> CaptionTrack? {
        guard previous.file == nil,let old = previous.url,CaptionTrack.trusted(old),
              !previous.id.isEmpty else { return nil }
        return options.first { track in
            guard track.file == nil,track.id == previous.id,track.language == previous.language,
                  let url = track.url,CaptionTrack.trusted(url),url != old,
                  url.host?.lowercased() == old.host?.lowercased(),url.path == old.path else { return false }
            return url.query?.isEmpty == false && url.query != old.query
        }
    }

    // resolveSubtitleTrackLoadDecision: an empty side can be omitted, but
    // a brief clip with only a few cues on both sides remains bilingual.
    enum Decision:Equatable { case keep,primary,promote }
    static func decision(first:Int,second:Int,manual:Bool) -> Decision {
        guard !manual else { return .keep }
        if second > 0 && (first == 0 || (first <= 2 && second >= 8)) { return .promote }
        if first > 0 && (second == 0 || (second <= 2 && first >= 8)) { return .primary }
        return .keep
    }
}

// Keep the desired mode separate when a requested file fails to load.
struct CaptionRequest {
    private(set) var wanted:CaptionMode = .off
    private(set) var visible:CaptionMode = .off

    mutating func select(_ mode:CaptionMode) {
        wanted = mode
        visible = mode
    }
    mutating func failed(primary:Bool,secondary:Bool) {
        visible = wanted.available(primary:wanted.first && primary,secondary:wanted.second && secondary)
    }
    func missing(_ first:CaptionTrack?,_ second:CaptionTrack?,loaded:Set<String>) -> [CaptionTrack] {
        var seen = loaded
        let selected = [wanted.first ? first : nil,wanted.second ? second : nil]
        return selected.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }
}

struct CaptionShelf {
    struct Key:Hashable,Sendable {
        let scope:HistoryScope
        let bv:String
        let cid:Int
        init?(scope:HistoryScope,bv:String,cid:Int) {
            guard !bv.trimmed.isEmpty,cid > 0 else { return nil }
            self.scope = scope
            self.bv = bv
            self.cid = cid
        }
    }

    struct Document {
        let tracks:[CaptionTrack]
        let cues:[String:[Subtitle]]
        private(set) var offset:Double
        let firstID:String?
        let secondID:String?
        let mode:CaptionMode?
        let local:Bool

        // BiliSubtitlePolicy.buildSubtitleTrackKey already excludes the URL
        // query. Keep only those keys for explicit native choices. Reopen
        // with the current manifest and download the selected cues afresh.
        private struct NativeChoice {
            let first:String?
            let second:String?
            let mode:CaptionMode

            init?(first:CaptionTrack?,second:CaptionTrack?,mode:CaptionMode) {
                func key(_ track:CaptionTrack?) -> String? {
                    guard let track,track.url != nil,track.file == nil else { return nil }
                    return track.id
                }
                self.first = key(first)
                self.second = key(second)
                self.mode = mode
                if self.first == nil && self.second == nil { return nil }
            }

            func match(_ options:[CaptionTrack]) -> (CaptionTrack,CaptionTrack?,CaptionMode)? {
                let native = options.filter { $0.url != nil && $0.file == nil }
                let a = native.first { $0.id == first }
                let b = native.first { $0.id == second && $0.id != a?.id }
                if let a {
                    if mode == .secondary && b == nil { return nil }
                    return (a,b,mode.available(primary:true,secondary:b != nil))
                }
                if mode == .secondary,let b { return (b,nil,.primary) }
                if mode == .off,let track = b ?? native.first { return (track,nil,.off) }
                return nil
            }
        }

        private let native:NativeChoice?
        var hasNativeChoice:Bool { native != nil }

        init(tracks:[CaptionTrack],lines:[String:[Subtitle]],first:CaptionTrack?,second:CaptionTrack?,
             requested:CaptionMode,offset:Double,local:Bool,explicit:Bool = false) {
            // No native cue bodies, remote URLs, file indices or SavedVideo references.
            let imports = tracks.filter { $0.file == nil && $0.url == nil && !BpxPlayerTrackPolicy.isExternal($0) && lines[$0.id] != nil }
            self.tracks = imports
            var imported:[String:[Subtitle]] = [:]
            for track in imports { imported[track.id] = lines[track.id] }
            cues = imported
            self.offset = CaptionShelf.offset(offset)
            self.local = local
            let selected = first.flatMap { imported[$0.id] != nil || (local && $0.file != nil) ? $0.id : nil }
            let companion = second.flatMap { imported[$0.id] != nil || (local && $0.file != nil) ? $0.id : nil }
            firstID = selected
            secondID = companion
            // A hidden import in the other slot must not become visible when
            // the user was watching only an ordinary online track.
            let keepFirst = selected != nil && (requested.first || requested == .off)
            let keepSecond = companion != nil && (requested.second || requested == .off)
            mode = keepFirst || keepSecond ? requested : nil
            native = explicit && !local && !keepFirst && !keepSecond
                ? NativeChoice(first:first,second:second,mode:requested) : nil
        }

        // A user can return and leave before the manifest arrives. A single
        // visible import is only a preview of the previous two-track choice.
        func pending(offset seconds:Double) -> Self {
            var copy = self
            copy.offset = CaptionShelf.offset(seconds)
            return copy
        }

        // Rebind offline IDs against the current file list. Imported documents
        // are shared for the same BV/CID even when the playback source changes.
        func resolve(options:[CaptionTrack],offline:Bool,preferred:String = "") -> (CaptionTrack,CaptionTrack?,CaptionMode)? {
            if let native { return offline ? nil : native.match(options) }
            guard let mode else { return nil }
            let files = local && offline ? options.filter { $0.file != nil && $0.url == nil } : []
            let available = tracks + files
            let first = available.first { $0.id == firstID }
            let second = available.first { $0.id == secondID && $0.id != first?.id }
            // Ordinary tracks expire with the manifest. Recreate the other
            // slot from the new defaults without swapping an imported second
            // track into the first slot or retaining an old online URL.
            let companion = !offline && mode == .bilingual
                ? CaptionTrack.defaults(options.filter { $0.url != nil && $0.file == nil },preferred:preferred).0 : nil
            if let first {
                let partner = second ?? (companion?.id != first.id ? companion : nil)
                if mode == .secondary && partner == nil { return nil }
                return (first,partner,mode.available(primary:true,secondary:partner != nil))
            }
            if let second,mode.second || mode == .off {
                // A file left over from a bilingual pair is not a new primary
                // selection. Let prepare() apply the refreshed offline defaults.
                // Imported text is independent of the missing cache file.
                if mode == .bilingual,second.file != nil { return nil }
                if let companion,companion.id != second.id { return (companion,second,.bilingual) }
                return (second,nil,mode == .off ? .off : .primary)
            }
            if mode == .off,let fallback = CaptionTrack.defaults(files).0 { return (fallback,nil,.off) }
            return nil
        }
    }

    static func offset(_ seconds:Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return (min(60,max(-60,seconds))*1000).rounded()/1000
    }

    private var order:[Key] = []
    private var entries:[Key:Document] = [:]
    private(set) var scope:HistoryScope?
    private(set) var generation = UUID()
    mutating func switchTo(_ current:HistoryScope?) {
        if current == nil || current != scope {
            generation = UUID()
            order.removeAll()
            entries.removeAll()
            scope = current
        }
    }
    // The active document lives in CaptionSession, outside the shelf.
    mutating func take(_ key:Key) -> Document? {
        guard scope == key.scope else { return nil }
        order.removeAll { $0 == key }
        let previous = entries.removeValue(forKey:key)
        if order.count == 24 { entries[order.removeFirst()] = nil }
        return previous
    }
    mutating func save(_ document:Document,for key:Key,generation ticket:UUID) {
        guard scope == key.scope,ticket == generation else { return }
        order.removeAll { $0 == key }
        entries[key] = document
        order.append(key)
        if order.count > 24 { entries[order.removeFirst()] = nil }
    }
}
