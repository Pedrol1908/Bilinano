// GPL-3.0 · VideoPlaybackViewModel.selectSubtitleTrack, PiliSubtitleSession,
// PiliSubtitleTools and BiliSubtitlePolicy.buildSubtitleTrackOptions.
import Foundation

enum CaptionReselectionPolicy {
    typealias Choice = CaptionLoadPolicy.Choice
    typealias Key = CaptionLoadPolicy.Binding.Track

    // A provisional directory default must not acquire a checkmark or
    // become the implicit second language when editing the other slot.
    struct Slots {
        let primary,secondary:CaptionTrack?
        let display:CaptionMode
        let waiting:Choice?
        init(_ choice:Choice,tracks:[CaptionTrack]) {
            let a = tracks.first { Key($0) == choice.first }
            let b = tracks.first { Key($0) == choice.second && $0.id != a?.id }
            primary = a
            secondary = b
            display = choice.mode.available(primary:choice.mode.first && a != nil,
                                            secondary:choice.mode.second && b != nil)
            waiting = display == choice.mode ? nil : choice
        }
    }

    static func replacing(_ choice:Choice,with track:CaptionTrack,primary:Bool,
                          tracks:[CaptionTrack]) -> Slots? {
        guard tracks.contains(track) else { return nil }
        let key = Key(track)
        let other = primary ? choice.second : choice.first
        // Moving the surviving track into the missing slot moves the
        // original binding, too. It must neither disappear nor play twice.
        let companion = other == key ? (primary ? choice.first : choice.second) : other
        guard companion != key else { return nil }
        let both = companion != nil && (primary ? choice.mode.second : choice.mode.first)
        let updated = Choice(left:primary ? key : companion,right:primary ? companion : key,
                             mode:both ? .bilingual : (primary ? .primary : .secondary))
        return Slots(updated,tracks:tracks)
    }

    static func exchanged(_ choice:Choice,tracks:[CaptionTrack]) -> Slots {
        let mode:CaptionMode
        switch choice.mode {
        case .off,.bilingual:mode = choice.mode
        case .primary:mode = .secondary
        case .secondary:mode = .primary
        }
        return Slots(Choice(left:choice.second,right:choice.first,mode:mode),tracks:tracks)
    }

    static func description(_ key:Key?) -> String {
        // The key also contains a CDN path. Show only the language code.
        guard let text = key?.language,!text.isEmpty,text.utf8.count <= 32,
              text.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { return "原轨暂不可用" }
        return text + " · 暂不可用"
    }

    enum Destination:String,CaseIterable {
        case primary = "用作主字幕"
        case secondary = "用作副字幕"
        case list = "仅加入列表"
    }
    enum Source:String,CaseIterable {
        case platform = "平台字幕"
        case automatic = "平台 AI 字幕"
        case cache = "缓存字幕"
        case local = "导入文件"
        case plugin = "扩展字幕"
        init(_ track:CaptionTrack) {
            if BpxPlayerTrackPolicy.isExternal(track) { self = .plugin }
            else if track.file != nil { self = .cache }
            else if track.url == nil { self = .local }
            else { self = track.ai ? .automatic : .platform }
        }
    }
    static func title(_ track:CaptionTrack,in tracks:[CaptionTrack]) -> String {
        var name = track.label
        if Source(track) != .local,Source(track) != .plugin,!track.language.isEmpty,
           !name.localizedCaseInsensitiveContains(track.language) {
            name += " · " + track.language
        }
        let same = tracks.filter { $0.label == track.label && $0.language == track.language }
        if same.count > 1,let index = same.firstIndex(of:track) { name += " · " + String(index+1) }
        return name
    }
    enum Move { case up,down }
    static func moving(_ track:CaptionTrack,_ direction:Move,in tracks:[CaptionTrack]) -> [CaptionTrack]? {
        let positions = tracks.indices.filter { Source(tracks[$0]) == .local }
        guard let index = positions.firstIndex(where:{ tracks[$0] == track }) else { return nil }
        let next = index + (direction == .up ? -1 : 1)
        guard positions.indices.contains(next) else { return nil }
        var result = tracks
        result.swapAt(positions[index],positions[next])
        return result
    }

    // Menu callbacks can outlive both a directory refresh and a switch
    // away from (and back to) the same voice. Mere reordering is harmless.
    struct Menu {
        let session,voice,selection:UUID
        let offline:UUID?
        let documents:CaptionLoadPolicy.DocumentRevisions
        func accepts(_ current:Self,track:CaptionTrack? = nil) -> Bool {
            guard session == current.session,voice == current.voice,selection == current.selection,
                  offline == current.offline else { return false }
            guard let track else { return true }
            guard let old = documents.token(track) else { return false }
            return old == current.documents.token(track)
        }
    }
}
