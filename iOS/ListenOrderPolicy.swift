// GPL-3.0 · PlaylistManager, PlaylistTransportPreferences, MusicPlayerVisualPolicy,
// NextWatchSuggestion.resolvePageWatchTarget and VideoPlaybackViewModel.stepAudioModeTrack.
import Foundation

struct ListenOrderPolicy:Equatable {
    static let rememberKey = "rememberPlayerAdjustments"
    enum Mode:String {
        case sequential = "SEQUENTIAL",one = "REPEAT_ONE",all = "REPEAT_ALL"
        var next:Self {
            switch self {
            case .sequential:return .one
            case .one:return .all
            case .all:return .sequential
            }
        }
        var label:String {
            switch self {
            case .sequential:return "顺序播放"
            case .one:return "单曲循环"
            case .all:return "列表循环"
            }
        }
    }
    enum Action:Equatable {
        case restart
        case part(Int)
        case track(String)
    }
    private(set) var mode:Mode
    private(set) var shuffled:Bool
    // Queue positions are unstable. Keep the same BV/part identity through
    // insertions, removals and reordering. The traversal is session-local.
    private(set) var history:[String] = []
    private(set) var cursor = -1
    private(set) var played:Set<String> = []

    init(saved:String? = nil,shuffle:Bool = false) {
        mode = saved == "SHUFFLE" ? .all : (Mode(rawValue:saved ?? "") ?? .sequential)
        shuffled = shuffle || saved == "SHUFFLE"
    }
    mutating func cycle() { mode = mode.next }
    mutating func toggleShuffle(current:String?) {
        shuffled.toggle()
        clearTraversal()
        if let current { selected(current) }
    }
    private mutating func clearTraversal() {
        history = []
        cursor = -1
        played = []
    }
    mutating func selected(_ key:String) {
        guard shuffled else { return }
        played.insert(key)
        if history.indices.contains(cursor),history[cursor] == key { return }
        if cursor+1 < history.count { history.removeSubrange((cursor+1)..<history.count) }
        history.append(key)
        cursor = history.count-1
    }
    mutating func edited(_ keys:[String],current:String?) {
        let available = Set(keys)
        guard shuffled,let current,available.contains(current) else { clearTraversal(); return }
        history = history.prefix(cursor+1).filter { available.contains($0) }
        cursor = history.count-1
        played.formIntersection(available)
        selected(current)
    }
    // Preview calls work on a copy with a deterministic choice. Only a real
    // command draws a random track and commits the returned traversal.
    mutating func step(_ direction:Int,ended:Bool,keys:[String],current:String,pending:String?,
                       cid:Int,parts:[Int],choose:([String])->String?) -> Action? {
        guard direction == 1 || direction == -1,!ended || direction == 1,
              let index = keys.firstIndex(of:current) else { return nil }
        selected(current)
        if direction == 1,let pending,pending != current,keys.contains(pending) {
            selected(pending)
            return .track(pending)
        }
        if ended && mode == .one { return .restart }
        if !shuffled && mode != .one,cid > 0,let part = parts.firstIndex(of:cid) {
            let target = part + direction
            if parts.indices.contains(target),parts[target] > 0,parts[target] != cid { return .part(parts[target]) }
        }
        if !shuffled {
            guard let to = WatchPlayback.index(current:index,count:keys.count,direction:direction,
                                                wrap:mode == .all) else { return nil }
            return .track(keys[to])
        }
        if direction < 0 {
            if cursor > 0 {
                cursor -= 1
                return .track(history[cursor])
            }
            guard mode == .all,let last = keys.last,last != current else { return nil }
            selected(last)
            return .track(last)
        }
        if cursor+1 < history.count {
            cursor += 1
            let key = history[cursor]
            played.insert(key)
            return .track(key)
        }
        var candidates = keys.filter { $0 != current && !played.contains($0) }
        if candidates.isEmpty {
            guard mode == .all,keys.count > 1 else { return nil }
            candidates = keys.filter { $0 != current }
            played = [current]
        }
        guard let next = choose(candidates),candidates.contains(next) else { return nil }
        selected(next)
        return .track(next)
    }
}
