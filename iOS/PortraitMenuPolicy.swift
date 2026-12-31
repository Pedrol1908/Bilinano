// GPL-3.0 · BiliPai 710 PlayerMenuStore.PORTRAIT, PortraitMoreMenuEntry
// and PlayerMenuEditor. Keep the Android order and IDs across content changes.
import Foundation

struct PortraitMenu:Equatable,Sendable {
    static let key = "portrait_more_menu"
    enum Item:String,CaseIterable,Sendable {
        case clean = "clean_screen",details,settings = "player_settings"
        case danmaku = "danmaku_toggle",send = "send_danmaku",style = "danmaku_settings"
        case notInterested = "not_interested",dislike,coin,like,favorite,share
        case episodes,previous = "previous_episode",next = "next_episode"
        case subtitles,translation,aspect = "aspect_ratio",chapters,heatmap,related
        case summary = "ai_summary",landscape,cast,pip,audio = "audio_only",lock,screenshot
        case contribute = "sponsor_contribute",enable = "sponsor_enable",segments = "sponsor_segments",home
        var header:PlayerHeaderItem? {
            switch self {
            case .danmaku:return .bullets
            case .send:return .send
            case .style:return .style
            case .dislike:return .dislike
            case .coin:return .coin
            case .like:return .like
            case .favorite:return .favorite
            case .related:return .related
            case .summary:return .summary
            case .cast:return .cast
            case .audio:return .audio
            case .home:return .home
            default:return nil
            }
        }
        var title:String {
            switch self {
            case .clean:return "清屏播放"
            case .details:return "视频详情"
            case .settings:return "播放器设置"
            case .danmaku:return "弹幕开关"
            case .send:return "发弹幕"
            case .style:return "弹幕设置"
            case .notInterested:return "不感兴趣"
            case .dislike:return "点踩"
            case .coin:return "投币"
            case .like:return "点赞"
            case .favorite:return "收藏"
            case .share:return "分享"
            case .episodes:return "选集"
            case .previous:return "上一集"
            case .next:return "下一集"
            case .subtitles:return "字幕"
            case .translation:return "翻译"
            case .aspect:return "全屏画面比例"
            case .chapters:return "分段信息"
            case .heatmap:return "高能进度条"
            case .related:return "相关推荐"
            case .summary:return "AI 总结"
            case .landscape:return "横屏播放"
            case .cast:return "投屏"
            case .pip:return "画中画"
            case .audio:return "听视频"
            case .lock:return "锁定屏幕"
            case .screenshot:return "截取当前画面"
            case .contribute:return "标记社区片段"
            case .enable:return "开启空降助手"
            case .segments:return "片段信息"
            case .home:return "返回首页"
            }
        }
    }
    static let defaultHidden:Set<Item> = [.danmaku,.send,.dislike,.coin,.like,.favorite,.previous,.next]
    struct Visit:Equatable,Sendable {
        let key:String
        let session,seat,output:UUID
        let pair,receiver:UUID?
    }
    private(set) var order = Item.allCases
    private(set) var hidden = defaultHidden
    func visible(_ available:Set<Item>) -> [Item] {
        order.filter { available.contains($0) && !hidden.contains($0) }
    }
    mutating func show(_ item:Item,_ enabled:Bool) {
        if enabled { hidden.remove(item) } else { hidden.insert(item) }
    }
    mutating func move(_ source:IndexSet,to destination:Int) {
        guard let first = source.first,let last = source.last,first >= 0,last < order.count,
              (0...order.count).contains(destination) else { return }
        let selected = source.map { order[$0] }
        let target = destination - source.filter { $0 < destination }.count
        for index in source.reversed() { order.remove(at:index) }
        order.insert(contentsOf:selected,at:target)
    }
    mutating func shift(_ item:Item,up:Bool) {
        guard let index = order.firstIndex(of:item) else { return }
        let other = index + (up ? -1 : 1)
        if order.indices.contains(other) { order.swapAt(index,other) }
    }
    var encoded:String {
        let ids = order.map(\.rawValue).joined(separator:",")
        let disabled = order.filter { hidden.contains($0) }.map(\.rawValue).joined(separator:",")
        return ids + "|" + disabled
    }
    static func read(_ raw:String) -> Self? {
        guard raw.utf8.count <= 2048 else { return nil }
        let fields = raw.components(separatedBy:"|")
        guard fields.count == 2 else { return nil }
        let stored = fields[0].split(separator:",").compactMap { Item(rawValue:String($0)) }
        guard !stored.isEmpty else { return nil }
        var menu = Self()
        var seen = Set<Item>()
        menu.order = (stored + Item.allCases).filter { seen.insert($0).inserted }
        // A saved empty set means the user explicitly showed every action.
        menu.hidden = Set(fields[1].split(separator:",").compactMap { Item(rawValue:String($0)) })
        return menu
    }
}
