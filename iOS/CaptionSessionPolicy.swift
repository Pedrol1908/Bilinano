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
    // PiliSubtitleTools replaces the downloaded part but keeps imported
    // documents, the current language keys and an explicit off choice.
    struct OfflineSelection {
        let tracks:[CaptionTrack]
        let first:CaptionTrack
        let second:CaptionTrack?
        let display:CaptionMode
        let waiting:Choice?
        init?(previous:[CaptionTrack],files:[CaptionTrack],primary:CaptionTrack?,secondary:CaptionTrack?,
              wanted:CaptionMode,explicit:Bool,automatic:CaptionAuto,muted:Bool,restoring:Choice? = nil) {
            guard !files.isEmpty,files.allSatisfy({ $0.file != nil && $0.url == nil }) else { return nil }
            let imports = previous.filter { $0.file == nil && $0.url == nil }
            let available = imports + files
            guard Set(available.map(\.id)).count == available.count else { return nil }
            if explicit {
                let desired = restoring ?? Choice(first:primary,second:secondary,mode:wanted)
                let slots = CaptionReselectionPolicy.Slots(desired,tracks:available)
                if slots.waiting != nil || restoring != nil {
                    tracks = available
                    // Keep a menu candidate for the legacy non-optional
                    // first slot. The live session binds only exact keys.
                    let candidate = slots.primary ?? files.first(where:{ $0.id != slots.secondary?.id }) ?? files[0]
                    first = candidate
                    second = slots.secondary?.id == candidate.id ? nil : slots.secondary
                    display = slots.display
                    waiting = slots.waiting
                    return
                }
            }
            waiting = nil
            func retained(_ track:CaptionTrack?) -> CaptionTrack? {
                guard let track else { return nil }
                return available.first { $0.id == track.id && $0.language == track.language }
            }
            let companion = retained(secondary)
            let choices = CaptionTrack.defaults(files)
            let fallback = [choices.0,choices.1].compactMap { $0 }.first { $0.id != companion?.id }
            guard let selected = retained(primary) ?? fallback ?? companion ?? files.first else { return nil }
            let candidates = [companion,choices.1,choices.0].compactMap { $0 } + files
            let other = candidates.first { $0.id != selected.id }
            tracks = available
            first = selected
            second = other
            if !explicit,previous.isEmpty {
                display = automatic.mode(selected,other,muted:muted)
            } else if wanted == .secondary,companion?.id == selected.id {
                display = .primary
            } else {
                display = wanted.available(primary:true,secondary:other != nil)
            }
        }
    }

    // shouldApplyPlayerInfoResult: a visit can return to the same part or
    // original voice while the first response is still in flight.
    struct InfoRequest:Equatable,Sendable {
        let session,voice:UUID
        let scope:HistoryScope
        let key,bv:String
        let cid,retry:Int
    }

    static func belongs(_ info:Wire,bv:String,cid:Int) -> Bool {
        // Older responses omit the owner. Never read last_play_cid as
        // the owner: it describes the previously watched part.
        guard info.valueMap != nil,!bv.isEmpty,cid > 0 else { return false }
        let video = info["bvid"].text.trimmed
        guard video.isEmpty || video == bv else { return false }
        let part = info["cid"]
        guard part.exists else { return true }
        guard let value = part.actionCount.intValue else { return false }
        return value == 0 || value == cid
    }

    static func lacksDirectory(_ tracks:[CaptionTrack]) -> Bool {
        !tracks.contains { $0.file != nil || ($0.url != nil && !BpxPlayerTrackPolicy.isExternal($0)) }
    }

    // A menu can remove an online translation and later advertise the exact
    // same URL again. A read started before removal cannot own the new slot.
    // Keep a surviving track's token stable across unrelated menu changes.
    struct DocumentRevisions:Equatable {
        private var revisions:[String:UUID] = [:]
        mutating func replace(_ previous:[CaptionTrack],with current:[CaptionTrack]) {
            var next:[String:UUID] = [:]
            let old = Dictionary(previous.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
            for track in current {
                if let token = revisions[track.id],old[track.id] == track { next[track.id] = token }
                else { next[track.id] = UUID() }
            }
            revisions = next
        }
        func token(_ track:CaptionTrack) -> UUID? { revisions[track.id] }
    }

    // Keep the original manual slots through incomplete directory replies.
    // Do not retain native signed URLs or let a provisional menu default
    // replace the missing side on the next refresh.
    struct Choice:Equatable {
        let first,second:Binding.Track?
        let mode:CaptionMode
        init(first:CaptionTrack?,second:CaptionTrack?,mode:CaptionMode) {
            self.first = first.map(Binding.Track.init)
            self.second = second.map(Binding.Track.init)
            self.mode = mode
        }
        init(left:Binding.Track?,right:Binding.Track?,mode:CaptionMode) {
            first = left
            second = right
            self.mode = mode
        }
    }

    // Refresh one online directory in the same part, not the stored shelf.
    // An explicit user selection binds both the track key and the language.
    struct Directory {
        let tracks:[CaptionTrack]
        let first,second:CaptionTrack?
        let mode:CaptionMode
        let retained:Set<String>
        let missingChoice:Bool
        let waiting:Choice?

        init?(previous:[CaptionTrack],options:[CaptionTrack],first:CaptionTrack?,second:CaptionTrack?,
              wanted:CaptionMode,explicit:Bool,preferred:String,automatic:CaptionAuto,muted:Bool,
              restoring:Choice? = nil) {
            let local = previous.filter { $0.url == nil && $0.file == nil }
            var ids = Set(local.map(\.id))
            let native = options.filter { track in
                guard let url = track.url,track.file == nil,!track.id.isEmpty,
                      CaptionTrack.trusted(url),!BpxPlayerTrackPolicy.isExternal(track) else { return false }
                return ids.insert(track.id).inserted
            }
            guard !native.isEmpty else { return nil }
            let imports = local.filter { !BpxPlayerTrackPolicy.isExternal($0) }
            let all = imports + native + local.filter(BpxPlayerTrackPolicy.isExternal)
            tracks = all
            func same(_ old:CaptionTrack?) -> CaptionTrack? {
                guard let old else { return nil }
                return all.first { $0.id == old.id && $0.language == old.language && $0.file == old.file }
            }
            retained = Set(previous.compactMap { same($0)?.id })
            let defaults = CaptionTrack.defaults(native,preferred:preferred)
            let desired = (explicit ? restoring : nil) ?? Choice(first:first,second:second,mode:wanted)
            let a = all.first { Binding.Track($0) == desired.first }
            let b = all.first { Binding.Track($0) == desired.second && $0.id != a?.id }
            let lostFirst = desired.mode.first && a == nil
            let lostSecond = desired.mode.second && b == nil
            missingChoice = explicit && (lostFirst || lostSecond)
            waiting = missingChoice ? desired : nil
            if !explicit && imports.isEmpty && first.map(BpxPlayerTrackPolicy.isExternal) != true &&
                second.map(BpxPlayerTrackPolicy.isExternal) != true {
                self.first = defaults.0
                self.second = defaults.1
                mode = automatic.mode(defaults.0,defaults.1,muted:muted)
                return
            }
            let candidates = [defaults.0,defaults.1].compactMap { $0 } + all
            let primary = a ?? candidates.first { $0.id != b?.id }
            let secondary = b ?? candidates.first { $0.id != primary?.id }
            self.first = primary
            self.second = secondary
            // A new menu option may fill a vacant slot. It must not be
            // displayed or downloaded until the user chooses that language.
            mode = desired.mode.available(primary:desired.mode.first && a != nil,secondary:desired.mode.second && b != nil)
        }
    }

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
    // Keep reading the same language if only one side is visible, including
    // a partial bilingual request. This operation needs no file or CDN read.
    mutating func exchange() {
        func reversed(_ mode:CaptionMode) -> CaptionMode {
            switch mode {
            case .off,.bilingual: return mode
            case .primary: return .secondary
            case .secondary: return .primary
            }
        }
        wanted = reversed(wanted)
        visible = reversed(visible)
    }
    // selectSubtitleTrack / resolveSecondarySubtitleTrack. A failed side
    // can hide one language temporarily, without changing the user's mode.
    func choosing(_ track:CaptionTrack,asPrimary:Bool,first:CaptionTrack?,second:CaptionTrack?,
                  options:[CaptionTrack]) -> (primary:CaptionTrack?,secondary:CaptionTrack?,mode:CaptionMode)? {
        guard options.contains(track) else { return nil }
        let remaining = options.filter { $0.id != track.id }
        let other = asPrimary ? second : first
        let swapped = asPrimary ? first : second
        let prior = other?.id == track.id ? swapped : other
        let retained = remaining.first { $0 == prior }
        if asPrimary {
            let companion = retained ?? remaining.first { $0.language.lowercased().hasPrefix("en") } ?? remaining.first
            return (track,companion,wanted.second && companion != nil ? .bilingual : .primary)
        }
        let companion = retained ?? CaptionTrack.defaults(remaining).0
        return (companion,track,wanted.first && companion != nil ? .bilingual : .secondary)
    }
    func missing(_ first:CaptionTrack?,_ second:CaptionTrack?,loaded:Set<String>) -> [CaptionTrack] {
        var seen = loaded
        let selected = [wanted.first ? first : nil,wanted.second ? second : nil]
        return selected.compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }
    // PiliSubtitleSession.missingSelectedNativeTracks. A one-side retry is
    // bound to the precise file or refreshed URL that raised the error.
    struct Recovery {
        let load:[CaptionTrack]
        let keepFailures:[CaptionTrack]
    }
    func recovery(_ first:CaptionTrack?,_ second:CaptionTrack?,loaded:Set<String>,
                  failures:[CaptionTrack],only:CaptionTrack?) -> Recovery? {
        let pending = missing(first,second,loaded:loaded)
        guard let only else { return Recovery(load:pending,keepFailures:[]) }
        guard pending.contains(only),failures.contains(only) else { return nil }
        let unresolved = pending.filter { $0 != only && failures.contains($0) }
        return Recovery(load:[only],keepFailures:unresolved)
    }
}

struct CaptionShelf {
    // VideoPlayerSubtitleControls and PiliSubtitleSession store large text
    // per video part. Keep the existing app preference as the initial value.
    enum TextSize:Int,CaseIterable,Sendable {
        case preference,standard,large
        var label:String {
            switch self {
            case .preference: return "跟随字幕偏好"
            case .standard: return "标准"
            case .large: return "大号"
            }
        }
        func usesLargeText(defaultLarge:Bool) -> Bool {
            self == .preference ? defaultLarge : self == .large
        }
    }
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
        private(set) var tracks:[CaptionTrack]
        private(set) var cues:[String:[Subtitle]]
        private(set) var offset:Double
        private(set) var textSize:TextSize
        let firstID:String?
        let secondID:String?
        let mode:CaptionMode?
        let local:Bool
        let explicit:Bool

        // BiliSubtitlePolicy.buildSubtitleTrackKey already excludes the URL
        // query. Keep only those keys for explicit native choices. Reopen
        // with the current manifest and download the selected cues afresh.
        private struct NativeChoice {
            typealias Key = CaptionLoadPolicy.Binding.Track
            let first:Key?
            let second:Key?
            let mode:CaptionMode

            init?(first:CaptionTrack?,second:CaptionTrack?,mode:CaptionMode) {
                func key(_ track:CaptionTrack?) -> Key? {
                    guard let track,!track.id.isEmpty,track.url != nil,track.file == nil,
                          !BpxPlayerTrackPolicy.isExternal(track) else { return nil }
                    return Key(track)
                }
                self.first = key(first)
                self.second = key(second)
                self.mode = mode
                if self.first == nil && self.second == nil { return nil }
            }

            func match(_ options:[CaptionTrack],imports:[CaptionTrack],firstID:String?,secondID:String?)
                -> (CaptionTrack,CaptionTrack?,CaptionMode)? {
                let native = options.filter { $0.url != nil && $0.file == nil && !BpxPlayerTrackPolicy.isExternal($0) }
                let a = native.first { Key($0) == first }
                let b = native.first { Key($0) == second && $0.id != a?.id }
                // Re-open a manually chosen mixed pair before consulting
                // defaults. Keep the hidden slot when only one side is on.
                if firstID != nil || secondID != nil {
                    guard let left = a ?? imports.first(where:{ $0.id == firstID }),
                          let right = b ?? imports.first(where:{ $0.id == secondID }),
                          left.id != right.id else { return nil }
                    return (left,right,mode)
                }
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
        private let onlineChoice:CaptionLoadPolicy.Choice?
        private let offlineChoice:CaptionLoadPolicy.Choice?
        var hasNativeChoice:Bool { native != nil || onlineChoice != nil }
        var pendingChoice:CaptionLoadPolicy.Choice? {
            guard let onlineChoice,onlineChoice.mode != .off else { return nil }
            return onlineChoice
        }
        func offlineSlots(_ options:[CaptionTrack]) -> CaptionReselectionPolicy.Slots? {
            guard let offlineChoice else { return nil }
            let files = options.filter { $0.file != nil && $0.url == nil }
            return CaptionReselectionPolicy.Slots(offlineChoice,tracks:tracks+files)
        }
        // Adding a file without selecting it, or moving one in the menu,
        // must survive leaving before a pending native directory arrives.
        mutating func updateImports(_ options:[CaptionTrack],lines:[String:[Subtitle]]) {
            tracks = options.filter { CaptionReselectionPolicy.Source($0) == .local && lines[$0.id] != nil }
            var imported:[String:[Subtitle]] = [:]
            for track in tracks { imported[track.id] = lines[track.id] }
            cues = imported
        }

        // Use the same exact slot/language matching on re-entry as on an
        // in-place directory refresh. A replacement option is only a menu
        // suggestion, never a new remembered selection.
        func onlineDirectory(previous:[CaptionTrack],options:[CaptionTrack],
                             preferred:String) -> CaptionLoadPolicy.Directory? {
            guard let onlineChoice else { return nil }
            return .init(previous:previous,options:options,first:nil,second:nil,
                         wanted:onlineChoice.mode,explicit:true,preferred:preferred,
                         automatic:.off,muted:false,restoring:onlineChoice)
        }

        init(tracks:[CaptionTrack],lines:[String:[Subtitle]],first:CaptionTrack?,second:CaptionTrack?,
             requested:CaptionMode,offset:Double,local:Bool,explicit:Bool = false,textSize:TextSize = .preference,
             waiting:CaptionLoadPolicy.Choice? = nil) {
            // No native cue bodies, remote URLs, file indices or SavedVideo references.
            let imports = tracks.filter { $0.file == nil && $0.url == nil && !BpxPlayerTrackPolicy.isExternal($0) && lines[$0.id] != nil }
            self.tracks = imports
            var imported:[String:[Subtitle]] = [:]
            for track in imports { imported[track.id] = lines[track.id] }
            cues = imported
            self.offset = CaptionShelf.offset(offset)
            self.textSize = textSize
            self.explicit = explicit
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
            let selection = explicit && !local
                ? NativeChoice(first:first,second:second,mode:requested) : nil
            native = selection
            let choice = waiting ?? CaptionLoadPolicy.Choice(first:first,second:second,mode:requested)
            let extensionID = BpxPlayerTrackPolicy.external.id
            let closedEmptySlots = requested == .off && first == nil && second == nil
            if explicit,!local,waiting != nil || selection != nil || closedEmptySlots,
               choice.first?.key != extensionID,choice.second?.key != extensionID {
                onlineChoice = choice
            } else { onlineChoice = nil }
            if explicit,local,waiting != nil || first?.file != nil || second?.file != nil || closedEmptySlots,
               choice.first?.key != extensionID,choice.second?.key != extensionID {
                offlineChoice = choice
            } else { offlineChoice = nil }
        }

        // A user can return and leave before the manifest arrives. A single
        // visible import is only a preview of the previous two-track choice.
        func pending(offset seconds:Double,textSize:TextSize? = nil) -> Self {
            var copy = self
            copy.offset = CaptionShelf.offset(seconds)
            if let textSize { copy.textSize = textSize }
            return copy
        }

        // Rebind offline IDs against the current file list. Imported documents
        // are shared for the same BV/CID even when the playback source changes.
        func resolve(options:[CaptionTrack],offline:Bool,preferred:String = "") -> (CaptionTrack,CaptionTrack?,CaptionMode)? {
            if !offline,let native,
               let exact = native.match(options,imports:tracks,firstID:firstID,secondID:secondID) { return exact }
            guard let mode else { return nil }
            let files = local && offline ? options.filter { $0.file != nil && $0.url == nil } : []
            let available = tracks + files
            let first = available.first { $0.id == firstID }
            let second = available.first { $0.id == secondID && $0.id != first?.id }
            // Ordinary tracks expire with the manifest. Recreate the other
            // slot from the new defaults without swapping an imported second
            // track into the first slot or retaining an old online URL.
            let companion = !offline && mode == .bilingual
                ? CaptionTrack.defaults(options.filter {
                    $0.url != nil && $0.file == nil && !BpxPlayerTrackPolicy.isExternal($0) &&
                    $0.id != native?.first?.key && $0.id != native?.second?.key
                },preferred:preferred).0 : nil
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
