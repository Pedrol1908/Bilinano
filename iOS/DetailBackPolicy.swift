// GPL-3.0 · VideoDetailBackPolicy and VideoDetailScreenStateHolder
import Foundation

// VideoDetailPredictiveBackFreeze. UIKit's interaction can end before its
// navigation transition does. Retain the scroll freeze up to completion and
// leave the playback session only if the detail really disappeared.
struct DetailBackFreeze:Equatable {
    enum Event { case began(UUID), completed(UUID,cancelled:Bool) }
    enum Completion:Equatable { case ignore,cancelled,committed,leave }
    private(set) var transition:UUID?
    private var pendingExit = false
    var frozen:Bool { transition != nil }
    mutating func begin(_ id:UUID,interactive:Bool) {
        guard interactive,transition != id else { return }
        transition = id
        pendingExit = false
    }
    mutating func deferExit() -> Bool {
        guard frozen else { return false }
        pendingExit = true
        return true
    }
    mutating func complete(_ id:UUID,cancelled:Bool) -> Completion {
        guard transition == id else { return .ignore }
        defer { self = Self() }
        return cancelled ? .cancelled : pendingExit ? .leave : .committed
    }
}

enum DetailBackPolicy:Equatable {
    case exitFull,exitTheater,comments,back,keepLandscape

    static func target(expanded:Bool,landscape:Bool,stable:Bool,enabled:Bool,
                       canComment:Bool,showing:Bool,theater:Bool) -> Self {
        guard expanded else { return theater ? .exitTheater : .back }
        guard landscape,stable,enabled,canComment else { return .exitFull }
        return showing ? .keepLandscape : .comments
    }

    var title:String {
        switch self {
        case .exitFull:return "退出全屏"
        case .exitTheater:return "退出影院模式"
        case .comments:return "显示横屏评论"
        case .back:return "返回"
        case .keepLandscape:return "横屏返回上一页"
        }
    }
}
