// GPL-3.0 · VideoDetailBackPolicy and VideoDetailScreenStateHolder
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
