// GPL-3.0 · VideoshotData, PlayerControlsAutoHide and PortraitPlayerCollapseMode
import Foundation

// PlayerVolumeController. This bit only lives for the app session.
// A pause, sleep fade, or temporary SponsorBlock mute must not change it.
struct PlayerMuteSession {
    private(set) var muted = false
    mutating func record(_ value:Bool,active:Bool) {
        if active { muted = value }
    }
    // The AVPlayer.isMuted switch is independent of this gain, so an
    // explicit unmute during a quiet segment cannot make the segment audible.
    static func gain(_ volume:Float,fade:Float,temporaryMute:Bool) -> Float {
        guard !temporaryMute,volume.isFinite,fade.isFinite else { return 0 }
        return min(1,max(0,volume)) * min(1,max(0,fade))
    }
}

// VideoDetailPlatformPolicy / VideoDetailScreenStateHolder.
// Seconds on the AVPlayer timeline. Only repair an unexpected regression,
// never regular progress or a small discrepancy between adjacent samples.
struct FullscreenProgress:Sendable {
    enum Decision:Equatable { case wait,discard,restore(Double) }
    let position,started:Double
    let seek:UInt
    // A replacement item's initial time may still be zero when rotation
    // starts. A scrub or other user seek always owns the clock instead.
    static func anchor(current:Double,ticket:UUID?,window:PlaybackSeekPolicy?) -> Double? {
        guard let ticket else { return current }
        guard let window,window.ticket == ticket,window.resumingSource,window.wasPlaying,
              window.target.isFinite,window.target > 0 else { return nil }
        return current.isFinite && current > window.target ? current : window.target
    }
    init?(position:Double,duration:Double,playing:Bool,ready:Bool,buffering:Bool,
          ended:Bool,seek:UInt,now:Double) {
        guard playing,!ended,ready || buffering,position.isFinite,position > 0,now.isFinite,
              duration <= 0 || position < duration else { return nil }
        self.position = position
        self.seek = seek
        started = now
    }
    func decide(current:Double,settled:Bool,ready:Bool,playing:Bool,ended:Bool,seek:UInt,now:Double) -> Decision {
        guard playing,!ended,self.seek == seek,now >= started,now-started < 3 else { return .discard }
        guard settled,ready,current.isFinite,current >= 0 else { return .wait }
        return current+0.75 < position ? .restore(position) : .discard
    }
}

struct PlayerShots: Sendable {
    // VideoPlaybackPolicies.shouldApplyVideoshotResult and the load token.
    // Time, orientation and contact are intentionally absent from this key.
    struct Owner:Hashable,Sendable {
        let bv:String
        let cid:Int
        let scope:HistoryScope
        let engine,item:ObjectIdentifier
        let pair:UUID?
        let output:UUID
        let duration:Double

        init?(shown:Media,source:Media,scope:HistoryScope,engine:ObjectIdentifier,
              item:ObjectIdentifier,pair:UUID?,output:UUID,duration:Double) {
            guard source.bv.hasPrefix("BV"),source.cid > 0,source.key == shown.key,
                  source.bv == shown.bv,source.cid == shown.cid,
                  duration.isFinite,duration > 0,duration < Double(Int.max) else { return nil }
            bv = source.bv
            cid = source.cid
            self.scope = scope
            self.engine = engine
            self.item = item
            self.pair = pair
            self.output = output
            self.duration = duration
        }
        var fields:[String:String] { ["bvid":bv,"cid":String(cid),"index":"1"] }
    }

    // SeekPreviewBubble.resolveSeekPreviewBubbleHeightDp. The regular
    // timeline needs 72 points, the portrait pager's compact card needs 120.
    struct Layout:Equatable,Sendable {
        let strip:Bool
        let width,height:Double
        init?(size:CGSize,strip:Bool) {
            let w = Double(size.width),h = Double(size.height)
            guard w.isFinite,h.isFinite,w > 48,h > 0 else { return nil }
            self.strip = strip
            if strip {
                // The precise ruler takes the place of the bottom row.
                guard w >= 128,h >= 154 else { return nil }
                width = min(8192,w-26)
                height = min(h-110,76)
            } else {
                let preferred = w >= 1600 ? (232.0,130.0) : (w >= 840 ? (214.0,120.0) : (188.0,106.0))
                let cap = min(h-140,preferred.1)
                guard cap >= 72 else { return nil }
                width = min(w-32,preferred.0,cap*preferred.0/preferred.1)
                height = cap
            }
        }
    }
    // Anchored previews track the actual thumb. The chapter shortcut takes
    // space only on the leading edge, including the stack's six-point gap.
    static func bubbleOffset(width:Double,button:Double,time:Double,duration:Double,bubble:Double) -> Double {
        guard width.isFinite,button.isFinite,button >= 0,time.isFinite,duration.isFinite,duration > 0,
              bubble.isFinite,bubble > 0,width > bubble+16 else { return 0 }
        let leading = 13 + (button > 0 ? button+6 : 0)
        let track = width-leading-13
        guard track > 0 else { return 0 }
        let thumb = leading+track*min(1,max(0,time/duration))
        let edge = (width-bubble)/2-8
        return min(edge,max(-edge,thumb-width/2))
    }

    struct Frame: Hashable, Sendable {
        let url: URL
        let x, y, width, height: Int
        let columns, rows: Int
        var previous,next:URL?

        // SeekPreviewBubble.resolveSeekPreviewSourceCrop. Locate a single
        // decoded cell first. A downsampled sprite can have fractional cell
        // boundaries, so use the same rounded edge for adjacent cells.
        func sourceRect(sheetWidth:Int,sheetHeight:Int,aspect:Double?) -> CGRect? {
            guard width > 0,height > 0,x >= 0,y >= 0,columns > 0,rows > 0,
                  sheetWidth >= columns,sheetHeight >= rows,
                  sheetWidth <= 65536,sheetHeight <= 65536 else { return nil }
            let column = x / width,row = y / height
            guard column < columns,row < rows else { return nil }
            func edge(_ index:Int,_ extent:Int,_ count:Int) -> Double {
                (Double(index) * Double(extent) / Double(count)).rounded()
            }
            let left = edge(column,sheetWidth,columns),top = edge(row,sheetHeight,rows)
            let w = edge(column+1,sheetWidth,columns) - left
            let h = edge(row+1,sheetHeight,rows) - top
            guard w > 0,h > 0 else { return nil }
            guard let aspect,aspect.isFinite,aspect >= 0.1,aspect < 1 else {
                return CGRect(x:left,y:top,width:w,height:h)
            }
            let cropWidth = max(1,min(w,(h * aspect).rounded()))
            let cropHeight = max(1,min(h,(w / aspect).rounded()))
            return CGRect(x:left+((w-cropWidth)/2).rounded(),y:top+((h-cropHeight)/2).rounded(),
                          width:cropWidth,height:cropHeight)
        }
    }
    let columns, rows, width, height: Int
    let images: [String]
    private let sheets:[URL?]
    let timeline: [Double]
    let duration: Double

    init?(_ data: Wire, duration: Double) {
        guard duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        let row = data.payload
        columns = row["img_x_len"].exists ? row["img_x_len"].int : 10
        rows = row["img_y_len"].exists ? row["img_y_len"].int : 10
        width = row["img_x_size"].exists ? row["img_x_size"].int : 160
        height = row["img_y_size"].exists ? row["img_y_size"].int : 90
        images = row["image"].list.map(\.text)
        guard (1...100).contains(columns), (1...100).contains(rows),
              (1...2048).contains(width), (1...2048).contains(height),
              columns * width <= 8192, rows * height <= 8192,
              !images.isEmpty, images.count <= 4096 else { return nil }
        // Keep missing slots in place. A malformed adjacent URL must not
        // turn a non-adjacent sheet into the next sheet of a video.
        sheets = images.map(Self.spriteURL)
        guard sheets.contains(where:{ $0 != nil }) else { return nil }
        let raw = row["index"].list.map { max(0, $0.real) }
        guard raw.count <= 500_000, raw.allSatisfy(\.isFinite),
              zip(raw, raw.dropFirst()).allSatisfy({ $0.0 <= $0.1 }) else { return nil }
        // Android accepts milliseconds or seconds, using the last sample as the hint.
        let last = raw.last ?? 0
        let seconds = last > 0 && last < floor(duration * 1000 / 2)
        timeline = seconds ? raw : raw.map { $0 / 1000 }
    }

    // VideoProgressScrubbingPolicy keeps each tile proportional and the playhead centered.
    struct Tile: Identifiable {
        let id: Int
        let frame: Frame
        let left, width: Double
    }
    var sampleStep: Double {
        var step = duration / Double(images.count * columns * rows)
        if timeline.count > 1, let first = timeline.first,let last = timeline.last,last > first {
            step = (last - first) / Double(timeline.count - 1)
        }
        return max(1,min(15,floor(step * 1000) / 1000))
    }
    func dimensions(_ width:Double,videoAspect:Double? = nil) -> (width:Double,height:Double) {
        Self.dimensions(width,videoAspect:videoAspect,sourceAspect:Double(self.width)/Double(height))
    }
    static func dimensions(_ width:Double,videoAspect:Double?,sourceAspect:Double = 16.0/9) -> (width:Double,height:Double) {
        let safe = width.isFinite && width > 0 ? width : 360
        if let ratio = videoAspect,ratio.isFinite,ratio >= 0.1,ratio < 1 {
            let h:Double = safe >= 900 ? 76 : (safe >= 600 ? 68 : (safe >= 340 ? 58 : 50))
            let aspect = min(0.85,max(9.0/16,ratio))
            return (min(56,max(30,floor(h * aspect))),h)
        }
        let h:Double = safe >= 900 ? 60 : (safe >= 600 ? 54 : (safe >= 340 ? 46 : 40))
        let aspect = min(1.48,max(1.25,sourceAspect))
        return (min(90,max(50,floor(h * aspect))),h)
    }
    func tiles(at target:Double,width:Double,videoAspect:Double? = nil) -> [Tile] {
        guard width > 0,width <= 8192,width.isFinite,target.isFinite,duration < 1e12 else { return [] }
        let step = sampleStep
        let unit = dimensions(width,videoAspect:videoAspect).width
        let slot = max(0,min(duration,target)) / step
        let radius = width / (2 * unit)
        let lo = max(0,Int(floor(slot - radius - 1)))
        let hi = min(Int(ceil(duration / step)) - 1,Int(ceil(slot + radius + 1)))
        guard hi >= lo else { return [] }
        var result = [Tile]()
        for i in lo...hi {
            let a = Double(i) * step
            let b = min(duration,a + step)
            let size = unit * max(0.05,min(1,(b - a) / step))
            let left = width / 2 + (Double(i) - slot) * unit
            guard left + size > 0,left < width,let frame = frame(at:(a+b)/2) else { continue }
            result.append(Tile(id:i,frame:frame,left:left,width:size))
        }
        return result
    }

    // Preserve the original sheet indices if only some URLs are invalid.
    static func spriteURL(_ value:String) -> URL? {
        guard let url = value.secureURL,let host = url.host?.lowercased(),
              ["hdslb.com","biliimg.com","bilivideo.com","bilibili.com"].contains(where:{
                  host == $0 || host.hasSuffix("." + $0)
              }) else { return nil }
        return url
    }
    func frame(at time: Double) -> Frame? {
        guard time.isFinite else { return nil }
        let perImage = columns * rows
        let last = images.count * perImage - 1
        var index: Int
        if timeline.isEmpty {
            index = Int((min(1, max(0, time / duration)) * Double(last)).rounded())
        } else {
            var lo = 0, hi = timeline.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if timeline[mid] <= time { lo = mid + 1 } else { hi = mid }
            }
            index = min(last, max(0, lo - 1))
        }
        let page = index / perImage
        guard let url = sheets[page] else { return nil }
        let offset = index % perImage
        return Frame(url:url, x:(offset % columns) * width, y:(offset / columns) * height,
                     width:width, height:height, columns:columns, rows:rows,
                     previous:page > 0 ? sheets[page-1] : nil,
                     next:page+1 < sheets.count ? sheets[page+1] : nil)
    }
}

extension PlayerShots {
    // SeekPreviewFilmstrip.FilmstripGlobalProgressTrack. Fractions span
    // the entire video even while tiles scroll past the center playhead.
    struct GlobalTrack:Sendable {
        struct RangeMark:Sendable {
            let start,end:Double
            let category:String
        }
        let target,buffered:Double
        let origin:Double?
        let marks:[Double]
        let segments:[RangeMark]
        let loop:ClosedRange<Double>?
        init?(duration:Double,target:Double,buffered:Double,origin:Double,chapters:[Chapter],
              sponsors:[SponsorSegment],loop:AbLoop) {
            guard duration.isFinite,duration > 0,target.isFinite else { return nil }
            func fraction(_ seconds:Double) -> Double {
                PortraitProgressPolicy.fraction(seconds,duration:duration)
            }
            self.target = fraction(target)
            self.buffered = fraction(buffered)
            self.origin = origin.isFinite && origin >= 0 ? fraction(origin) : nil
            marks = PortraitProgressPolicy.chapterMarks(chapters,duration:duration)
            segments = sponsors.compactMap { segment in
                guard segment.start.isFinite,segment.end.isFinite else { return nil }
                let lower = fraction(segment.start),upper = fraction(segment.end)
                guard upper > lower else { return nil }
                return RangeMark(start:lower,end:upper,category:segment.category)
            }
            self.loop = LoopTrack(loop,duration:duration).span
        }
        func originX(width:Double) -> Double? {
            guard let origin,width.isFinite,width >= 2 else { return nil }
            return min(width-1,max(1,origin*width))
        }
    }

    // SeekPreviewFilmstrip. The input is ordered nearest to the pointer
    // first. Reserve the six local slots for visible URLs before neighbours.
    struct SheetPlan:Equatable,Sendable {
        static let limit = 6
        static let warmBudget = 48 * 1024 * 1024
        let visible,adjacent:[URL]
        init(_ frames:[Frame]) {
            var used = Set<URL>()
            var direct = [URL]()
            var extra = [URL]()
            for frame in frames {
                if used.insert(frame.url).inserted { direct.append(frame.url) }
                if direct.count == Self.limit { break }
            }
            if direct.count < Self.limit {
                scan: for frame in frames {
                    for case let url? in [frame.previous,frame.next] where used.insert(url).inserted {
                        extra.append(url)
                        if used.count == Self.limit { break scan }
                    }
                }
            }
            visible = direct
            adjacent = extra
        }
        static func canWarm(shots:Bool,preload:Bool,privateMode:Bool,saver:Int,power:Bool,
                            pressure:Bool,buffering:Bool) -> Bool {
            guard let mode = PlaybackQualityMode.Saver(rawValue:saver) else { return false }
            // Every speculative request also prohibits cellular, expensive
            // and constrained paths at the URLSession layer.
            return shots && preload && !privateMode && mode != .always && !power && !pressure && !buffering
        }
        static func fits(used:Int,next:Int) -> Bool {
            used >= 0 && next > 0 && next <= warmBudget && used <= warmBudget-next
        }
    }

    // VideoProgressScrubbingPolicy.resolveFilmstripStepMs and
    // FilmstripPrecisionRulerCanvas. Generate only the visible ticks.
    struct Tick:Sendable {
        let x:Double
        let major:Bool
        let labelSecond:Int?
    }
    static func fallbackStep(duration:Double) -> Double {
        guard duration.isFinite,duration > 0 else { return 2 }
        return min(15,max(2,floor(duration*1000/40)/1000))
    }
    static func ruler(target:Double,duration:Double,width:Double,unit:Double,step:Double) -> [Tick] {
        guard target.isFinite,duration.isFinite,duration > 0,duration < 1e12,
              width.isFinite,width > 0,width <= 8192,unit.isFinite,unit >= 5,
              step.isFinite,step >= 1,step <= 15 else { return [] }
        let interval = max(0.2,floor(step*1000/5)/1000)
        let center = min(duration,max(0,target))/interval
        let distance = unit/5
        let half = width/(2*distance)
        let lo = max(0,Int(floor(center-half-1)))
        let hi = min(Int(floor(duration/interval)),Int(ceil(center+half+1)))
        guard hi >= lo else { return [] }
        return (lo...hi).compactMap { index in
            let x = width/2+(Double(index)-center)*distance
            guard x >= -24,x <= width+24 else { return nil }
            let major = index.isMultiple(of:5)
            let label = major && x >= 20 && x <= width-20 ? Int(min(duration,Double(index)*interval)) : nil
            return Tick(x:x,major:major,labelSecond:label)
        }
    }
}

// SeekTickHapticPolicy and VideoProgressBar. One state per finger.
struct TimelinePulse:Equatable,Sendable {
    private var lastFeedbackMS:Double?
    private var lastTickMS:Double?
    private var second:Double?
    private var fine = false
    private var snapped:Double?

    // AppVelocityAdaptiveTickTracker uses time since the last emitted
    // ordinary tick. The initial light impact and snap are separate effects.
    static func tickScale(milliseconds:Double) -> Double? {
        guard milliseconds.isFinite,milliseconds >= 24 else { return nil }
        if milliseconds >= 150 { return 1 }
        return 0.36 + (milliseconds-24)/126 * 0.64
    }
    mutating func update(target:Double,fine:Bool,snap:Bool,now:Double) -> Double? {
        let ms = floor(now*1000)
        guard target.isFinite,target >= 0,ms.isFinite,ms >= 0,
              ms >= (lastFeedbackMS ?? ms) else { return nil }
        let strong = (fine && !self.fine) || (snap && snapped != target)
        self.fine = fine
        snapped = snap ? target : nil
        let next = floor(target)
        let crossed = second != next
        second = next
        if strong { lastFeedbackMS = ms; return 1 }
        guard let previous = lastFeedbackMS else { lastFeedbackMS = ms; return 0.55 }
        // Consume a skipped crossing even when the finger then stays still.
        guard crossed,ms-previous >= 24 else { return nil }
        let scale:Double
        if let lastTickMS {
            guard let step = Self.tickScale(milliseconds:ms-lastTickMS) else { return nil }
            scale = step
        } else { scale = 1 }
        lastFeedbackMS = ms
        lastTickMS = ms
        return 0.8 * scale
    }
}

// FullscreenTopBarSettings. Keep Android's stable per-item Boolean keys.
enum PlayerHeaderItem:String, CaseIterable, Sendable {
    case home = "show_fs_top_home"
    case status = "show_fs_top_status"
    case audio = "show_fs_top_audio"
    case cast = "show_fs_top_cast"
    case handoff = "show_fs_top_nearby_handoff"
    case sponsor = "show_fs_top_sponsor"
    case send = "show_fs_top_send_danmaku"
    case bullets = "show_fs_top_danmaku_toggle"
    case style = "show_fs_top_danmaku_settings"
    case pip = "show_fs_top_pip"
    case comment = "show_fs_top_comment"
    case related = "show_fs_top_related"
    case summary = "show_fs_top_ai_summary"
    case like = "show_fs_top_like"
    case dislike = "show_fs_top_dislike"
    case coin = "show_fs_top_coin"
    case favorite = "show_fs_top_favorite"
    case share = "show_fs_top_share"
    var presentation:(title:String,icon:String) {
        switch self {
        case .home: return ("返回首页","house")
        case .status: return ("电量与时间","clock")
        case .audio: return ("转到听视频","headphones")
        case .cast: return ("投屏与 AirPlay","airplayvideo")
        case .handoff: return ("设备接力","iphone.radiowaves.left.and.right")
        case .sponsor: return ("空降助手","forward.end")
        case .send: return ("发弹幕","paperplane")
        case .bullets: return ("弹幕开关","text.bubble.fill")
        case .style: return ("弹幕设置","slider.horizontal.3")
        case .pip: return ("画中画或小窗","pip.enter")
        case .comment: return ("评论","text.bubble")
        case .related: return ("相关推荐与播放面板","list.bullet.rectangle")
        case .summary: return ("AI 视频总结","sparkles")
        case .like: return ("点赞","hand.thumbsup")
        case .dislike: return ("点踩","hand.thumbsdown")
        case .coin: return ("投币","centsign.circle")
        case .favorite: return ("收藏","star")
        case .share: return ("分享视频","square.and.arrow.up")
        }
    }
    static let primary:[Self] = [.home,.status,.audio,.cast,.handoff,.sponsor,.send,.bullets,.style,.pip]
    static let interaction:[Self] = [.comment,.related,.summary,.like,.dislike,.coin,.favorite,.share]
    static let priority:[Self] = [.comment,.related,.like,.coin,.favorite,.bullets,.pip,.share,
                                .send,.style,.cast,.audio,.dislike,.sponsor,.summary,.handoff,.home]

    // Full portrait shares switches with landscape. The short feed owns separate chrome.
    func shown(full:Bool,simplified:Bool,visible:Set<Self>) -> Bool {
        !full || simplified || visible.contains(self)
    }

    struct Layout {
        let clock:Bool
        let row,menu:[PlayerHeaderItem]
        let shortcut:FullscreenMenu.Item?
    }
    static func layout(width:Double,portrait:Bool,offline:Bool,ugc:Bool,available:Set<Self>,
                       visible:Set<Self>,preferred:FullscreenMenu.Item? = nil) -> Layout {
        let width = width.isFinite ? max(0,min(width,16384)) : 0
        let clock = !portrait && width >= 380 && visible.contains(.status)
        // Two 40pt permanent controls, margins, flexible title and optional 88pt clock.
        let room = max(0,Int(width) - 166 - (clock ? 88 : 0))
        let actions = priority.filter { item in
            guard available.contains(item),item.shown(full:true,simplified:false,visible:visible) else { return false }
            switch item {
            case .audio: return !portrait && ugc
            case .cast: return !portrait && !offline
            case .summary,.dislike: return !offline && ugc
            case .send,.like,.coin,.favorite,.handoff: return !offline
            default: return true
            }
        }
        let shortcut = room >= 40 ? preferred : nil
        let slots = room/40 - (shortcut == nil ? 0 : 1)
        return Layout(clock:clock,row:Array(actions.prefix(slots)),menu:Array(actions.dropFirst(slots)),shortcut:shortcut)
    }

    // Send only a timestamped public link through the native iOS share sheet.
    static func positionURL(_ media:Media,parts:[Part],second:Double) -> URL? {
        guard media.kind == .video,media.interactive != true,second.isFinite,(0...31_536_000).contains(second),
              media.episode > 0 || (media.bv.hasPrefix("BV") && media.bv.utf8.count == 12 &&
                  media.bv.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })),
              let link = media.link,var result = URLComponents(url:link,resolvingAgainstBaseURL:false) else { return nil }
        var query = [URLQueryItem]()
        if media.episode == 0,parts.count > 1 {
            guard let index = parts.firstIndex(where:{ $0.id == media.cid }) else { return nil }
            let part = parts[index]
            query.append(URLQueryItem(name:"p",value:String(part.number > 0 ? part.number : index+1)))
        }
        query.append(URLQueryItem(name:"t",value:String(Int(second))))
        result.queryItems = query
        return result.url
    }
}

// VideoPlayerMenuEntries, PlayerMenuEditor and PlayerMenuStore. Keep
// order and both placements in one preference so a draft commits together.
struct FullscreenMenu:Equatable,Sendable {
    static let key = "fullscreen_more_menu"
    enum Item:String,CaseIterable,Sendable {
        case overflow,chapters,volume,captions = "subtitle_settings",info = "playback_info"
        case loop = "ab_loop",clip = "video_clip",enhancement = "video_enhancement"
        case pool = "danmaku_list",download,cover = "save_cover"
        case timer = "sleep_timer",transform
        case finishOrder = "playback_order"
        case watchLater = "watch_later",notes,reload,report
        case cdn,audioQuality = "audio_quality",codec,danmakuSettings = "danmaku_settings"
        case chrome = "center_playback",header = "top_bar_items"
        case quality,speed
        var title:String {
            switch self {
            case .overflow:return "顶栏放不下的按钮"
            case .chapters:return "章节和待播队列"
            case .volume:return "静音开关"
            case .captions:return "字幕与语言"
            case .loop:return "AB 区间循环"
            case .clip:return "剪辑片段"
            case .enhancement:return "画质增强"
            case .pool:return "弹幕列表"
            case .download:return "离线缓存"
            case .cover:return "保存封面"
            case .info:return "播放信息与同步"
            case .timer:return "定时关闭"
            case .transform:return "画面翻转"
            case .chrome:return "中央播放按钮与细进度条"
            case .header:return "全屏顶部按钮"
            case .quality:return "选择清晰度"
            case .speed:return "播放倍速"
            case .finishOrder:return "播完后行为"
            case .watchLater:return "稍后再看（添加 / 移出）"
            case .notes:return "视频笔记"
            case .reload:return "重载视频"
            case .report:return "举报视频"
            case .cdn:return "播放线路 · CDN"
            case .audioQuality:return "选择音质"
            case .codec:return "首选视频编码"
            case .danmakuSettings:return "弹幕设置"
            }
        }
    }
    // A menu may outlive a part swap, ownership transfer or account change.
    // The pair also changes when the same video gets a new set of tracks.
    struct Visit:Equatable,Sendable {
        let key:String
        let aid:Int
        let scope:HistoryScope
        let seat,pair:UUID
        let regular:Bool
        let reloadable:Bool
        init?(_ item:Media,scope:HistoryScope,seat:UUID?,pair:UUID?) {
            guard item.kind == .video,item.cid > 0,let seat,let pair else { return nil }
            key = item.key
            aid = item.aid
            self.scope = scope
            self.seat = seat
            self.pair = pair
            let ugc = item.episode == 0 && item.aid > 0
            regular = ugc
            reloadable = ugc && item.interactive != true && item.episodeRestriction == nil
        }
        var reportURL:URL? {
            regular ? URL(string:"https://www.bilibili.com/appeal/?avid=\(aid)") : nil
        }
    }
    // AVKit supplies its own fixed controls. The additional action menu
    // may remain open while a same-track request gets replaced. Capture
    // individual request IDs too, including selection retry and confirmation.
    struct Selection:Equatable,Sendable {
        let visit:Visit?
        let tracks:AdaptiveVideoPolicy.TrackMenu?
        let voice:AdaptiveVideoPolicy.VoiceMenu?
        let output:UUID
        let tier,part,retry:UUID?
        let confirming:Bool
    }
    // The native additional action menu
    // uses the same order, hidden entries, media rights and local-only rules.
    func nativeItems(_ media:Media,visit:Visit,offline:Bool,privateMode:Bool,
                     pool:Bool,clip:Bool,canReload:Bool) -> [Item] {
        guard visit.key == media.key,visit.aid == media.aid,media.kind == .video else { return [] }
        var allowed = Self.supported(media,ready:true,offline:offline,pool:pool)
        allowed.formUnion([.timer,.volume,.danmakuSettings])
        if clip && !privateMode && !offline { allowed.insert(.clip) }
        if !offline {
            if visit.reloadable && canReload { allowed.insert(.reload) }
            if !privateMode {
                if visit.aid > 0 { allowed.insert(.notes) }
                if visit.regular { allowed.formUnion([.watchLater,.report]) }
            }
        }
        return order.filter { allowed.contains($0) && !hidden.contains($0) }
    }
    static let shortcuts:[Item] = [.pool,.download,.cover,.info]
    static func supported(_ media:Media,ready:Bool,offline:Bool,pool:Bool = true) -> Set<Item> {
        var result:Set<Item> = [.info]
        guard ready,media.kind == .video else { return result }
        if pool,media.cid > 0,media.episodeHidesBullets != true { result.insert(.pool) }
        if !offline,CacheJob.valid(media) { result.insert(.download) }
        if !offline,CreatorAppearance.image(media.cover) != nil { result.insert(.cover) }
        return result
    }
    private(set) var shortcut:Item? = nil
    private(set) var hidden:Set<Item> = []
    mutating func pin(_ item:Item?) {
        guard let item else { shortcut = nil; return }
        guard Self.shortcuts.contains(item) else { return }
        hidden.remove(item)
        shortcut = item
    }
    func canHide(_ item:Item) -> Bool {
        item != .overflow && item != .quality && item != .speed && item != shortcut
    }
    mutating func show(_ item:Item,_ enabled:Bool) {
        if enabled { hidden.remove(item) }
        else if canHide(item) { hidden.insert(item) }
    }
    enum Position:String,Sendable { case both,bottom,more }
    private(set) var order = Item.allCases
    var quality:Position = .both
    var speed:Position = .bottom
    var encoded:String {
        let sorted = order.filter { hidden.contains($0) }.map(\.rawValue)
        return [order.map(\.rawValue).joined(separator:","),quality.rawValue,speed.rawValue,
                shortcut?.rawValue ?? "",sorted.joined(separator:",")].joined(separator:"|")
    }
    static func read(_ raw:String) -> Self? {
        guard raw.utf8.count <= 2048 else { return nil }
        let fields = raw.components(separatedBy:"|")
        // v0.8.49 profiles stop after the two placement fields.
        guard fields.count == 3 || fields.count == 5,let quality = Position(rawValue:fields[1]),
              let speed = Position(rawValue:fields[2]),speed != .both else { return nil }
        let known = fields[0].split(separator:",").compactMap { Item(rawValue:String($0)) }
        guard !known.isEmpty else { return nil }
        var result = Self()
        var seen = Set<Item>()
        result.order = (known + Item.allCases).filter { seen.insert($0).inserted }
        result.quality = quality
        if fields.count == 5 {
            result.pin(Item(rawValue:fields[3]))
            for raw in fields[4].split(separator:",") {
                if let item = Item(rawValue:String(raw)) { result.show(item,false) }
            }
        }
        result.speed = speed
        return result
    }
    mutating func move(_ source:IndexSet,to destination:Int) {
        guard let end = source.last,end < order.count,(0...order.count).contains(destination) else { return }
        let picked = source.map { order[$0] }
        let target = destination - source.filter { $0 < destination }.count
        for index in source.reversed() { order.remove(at:index) }
        order.insert(contentsOf:picked,at:target)
    }
    mutating func shift(_ item:Item,up:Bool) {
        guard let index = order.firstIndex(of:item) else { return }
        let target = index + (up ? -1 : 1)
        guard order.indices.contains(target) else { return }
        order.swapAt(index,target)
    }
    struct Layout {
        let bottomQuality,bottomSpeed:Bool
        let menu:[Item]
        let preferred:Item?
        func remaining(_ header:PlayerHeaderItem.Layout) -> [Item] {
            menu.filter { $0 != header.shortcut }
        }
    }
    func layout(_ bar:PlayerSurfacePolicy.BottomBar,available:Bool,
                supported:Set<Item> = Set(FullscreenMenu.shortcuts)) -> Layout {
        // BottomBar uses the same thresholds for the top and bottom views.
        // Overflow always wins over a bottom-only preference.
        let q = available && quality != .more && !bar.menuActions
        let s = speed != .more && !bar.menuRate
        let menu = order.filter { item in
            switch item {
            case .quality: return available && (quality == .both || !q)
            case .speed: return !s
            case .overflow: return true
            default: return !hidden.contains(item) && (!Self.shortcuts.contains(item) || supported.contains(item))
            }
        }
        let preferred = shortcut.flatMap { menu.contains($0) ? $0 : nil }
        return Layout(bottomQuality:q,bottomSpeed:s,menu:menu,preferred:preferred)
    }
}

enum FullscreenBulletPool {
    // DanmakuPoolSheet compares the source progress with the playhead in
    // milliseconds, independently of the user's visual danmaku delay.
    static func near(_ start:Double,position:Double) -> Bool {
        guard start.isFinite,position.isFinite,start >= 0,position >= 0,
              start <= Double(Int32.max),position <= Double(Int32.max) else { return false }
        return abs((start*1000).rounded() - (position*1000).rounded()) < 3000
    }
    // DanmakuManager.bindUpOwnerMid. Only compare the public creator's MID
    // with a wire label. This display badge never grants a recall or block.
    static func ownerHash(_ mid:Int) -> String? {
        guard mid > 0 else { return nil }
        return String(DownloadArchive.crc(0,Data(String(mid).utf8)),radix:16)
    }
    // AVKit can move the overlay or replace the item while a single tap
    // waits for the system double-tap timeout. Never hit-test a second row.
    struct CanvasPress:Equatable,Sendable {
        let visit:FullscreenMenu.Visit
        let page:Page
        let seek:UInt
        let size:CGSize
        let point:CGPoint

        init?(visit:FullscreenMenu.Visit?,page:Page?,seek:UInt,size:CGSize,point:CGPoint) {
            guard let visit,let page,page.source.scope == visit.scope,page.source.key == visit.key,
                  page.source.aid == visit.aid,size.width.isFinite,size.height.isFinite,
                  size.width > 0,size.height > 0,CGRect(origin:.zero,size:size).contains(point) else { return nil }
            self.visit = visit
            self.page = page
            self.seek = seek
            self.size = size
            self.point = point
        }
        func current(visit:FullscreenMenu.Visit?,page:Page?,seek:UInt,size:CGSize) -> Bool {
            self.visit == visit && self.page == page && self.seek == seek && self.size == size
        }
        func accepts(_ position:CGPoint) -> Bool {
            CGRect(origin:.zero,size:size).contains(position) &&
                abs(point.x-position.x) <= 8 && abs(point.y-position.y) <= 8
        }
    }
    static func isCreator(_ row:Bullet,hash:String?,ownerID:Int = 0) -> Bool {
        if row.localMID != nil { return row.mine(ownerID) }
        guard let hash,!hash.isEmpty else { return false }
        return row.userID == hash
    }
    // A displayed snapshot can intentionally lag while an adjacent segment
    // loads. Bind pool interactions to BOTH the real window and publication.
    struct Page:Equatable,Sendable {
        let source:BulletWindow.Source
        let generation:UUID
        let revision:UUID
        let segments:[Int]
        func contains(_ row:Bullet,in snapshot:BulletSnapshot) -> Bool {
            guard snapshot.revision == revision,Self.includes(row,segments:segments) else { return false }
            // Merges can change the label and aggregate votes but never the
            // representative's sender, dmid, original content or timestamp.
            return snapshot.rows.contains {
                $0.id == row.id && $0.start == row.start && $0.rawText == row.rawText &&
                $0.userID == row.userID && $0.isSelf == row.isSelf && $0.localMID == row.localMID
            }
        }
        static func includes(_ row:Bullet,segments:[Int]?) -> Bool {
            guard row.start.isFinite,row.start >= 0,row.start <= Double(Int32.max),!row.text.isEmpty else { return false }
            guard let segments else { return true }
            return segments.contains(DanmakuSegmentWindow.index(positionMs:(row.start*1000).rounded()))
        }
    }
    static func rows(_ snapshot:BulletSnapshot,options:BulletOptions,query:String,hot:Bool,
                     page:Page? = nil,votes:[String:DanmakuVote] = [:]) -> [Bullet] {
        guard page == nil || page?.revision == snapshot.revision else { return [] }
        var rows:[Bullet] = []
        rows.reserveCapacity(snapshot.rows.count)
        for var row in snapshot.rows {
            if Task.isCancelled { return [] }
            guard Page.includes(row,segments:page?.segments) else { continue }
            // Confirmed totals already include our vote. Apply them to the
            // original rows before filtering and folding duplicate messages.
            if !row.id.isEmpty,let vote = votes[row.id] { row.likes = vote.count }
            rows.append(row)
        }
        let term = query.trimmed
        let visible = options.visible(rows).filter { row in
            !Task.isCancelled && (term.isEmpty || row.text.localizedCaseInsensitiveContains(term))
        }
        guard !Task.isCancelled else { return [] }
        return visible.sorted { lhs,rhs in
            if hot && lhs.likes != rhs.likes { return lhs.likes > rhs.likes }
            return lhs.start < rhs.start
        }
    }
}

// VideoPlayerOverlayVisualPolicy: dimensions are logical points on iOS.
// Use the actual video viewport after a side panel takes its share of the width.
struct PlayerOverlayMetrics:Equatable,Sendable {
    let top,bottom,diameter:Double
    let landscape:Bool
    init(width:Double,height:Double,full:Bool,compact:Bool,videoPortrait:Bool) {
        let w = width.isFinite ? max(0,width) : 0
        let h = height.isFinite ? max(0,height) : 0
        let isWide = w > h
        landscape = isWide
        let bars:(Double,Double)
        switch w {
        case 1600...: bars = compact ? (150,210) : (200,280)
        case 840...: bars = compact ? (126,180) : (168,240)
        case 600...: bars = compact ? (114,165) : (152,220)
        default: bars = compact ? (105,150) : (140,200)
        }
        let portrait = full && !isWide && videoPortrait && h >= 600
        // Shrink both gradients on short embeds instead of covering the whole picture.
        top = min(bars.0,h*0.54)
        bottom = min(portrait ? 360 : bars.1,h*0.60)
        diameter = h < 214 ? 50 : full ? 72 : 56
    }
    static func authorY(width:Double,height:Double,topTimeline:Bool,blocked:Bool) -> Double? {
        guard !blocked,width.isFinite,height.isFinite,width > height,width >= 480,
              height >= (topTimeline ? 280 : 240) else { return nil }
        return topTimeline ? 80 : 48
    }
    static func titleTravel(elapsed:Double,textWidth:Double) -> Double {
        guard elapsed.isFinite,elapsed > 0,textWidth.isFinite,textWidth > 0 else { return 0 }
        // basicMarquee: 30 points of separation, 30 points per second.
        let distance = textWidth + 30
        let cycle = distance/30 + 1.2
        let time = elapsed.truncatingRemainder(dividingBy:cycle)
        return min(distance,max(0,time-1.2)*30)
    }
}

enum PlayerSurfacePolicy {
    // A single placement owns the transport button. Leave loading feedback
    // in the middle and keep the bottom row usable during rebuffering.
    enum PlayButton:Equatable { case none,center,bottom }
    static func playButton(ready:Bool,loading:Bool,preview:Bool,feedback:Bool,
                           expanded:Bool,hideCenter:Bool,width:Double,height:Double,
                           nextCard:Bool = false,largeType:Bool = false) -> PlayButton {
        guard ready,!preview,width.isFinite,height.isFinite,width > 0,height > 0 else { return .none }
        // 194 pt transport row. The expanded end card can occupy 348 pt on
        // the right or 134 pt from the bottom, before the center row offset.
        guard !hideCenter,!loading,width >= 220,height > 164,
              !expanded || width > height,!feedback || height > 250,
              !nextCard || (!largeType && (width >= 900 || height >= 360)) else { return .bottom }
        return .center
    }
    struct BottomBar {
        let inlineSkips,menuSkips,menuActions,menuRate,shortClock:Bool
        init(_ placement:PlayButton,width:CGFloat,largeType:Bool) {
            // Keep the same overflow items during scrubbing and buffering.
            // Only the skip buttons follow the current transport placement.
            let skips = placement == .bottom && width >= 560 && !largeType
            inlineSkips = skips
            menuSkips = placement == .bottom && !skips
            menuActions = width < 430 || largeType
            menuRate = width < 300 || largeType
            shortClock = width < 300 || largeType
        }
        func menu(hasActions:Bool) -> Bool {
            menuSkips || menuRate || (menuActions && hasActions)
        }
    }
    static func canAdjustTimeline(visible:Bool,ready:Bool,duration:Double) -> Bool {
        visible && ready && duration.isFinite && duration > 0
    }
    // VideoProgressBar.pointerInput(duration), ProgressScrubSession and
    // BottomControlBar.shouldCancelSeekDragOnPointerInputCompletion.
    // A SwiftUI DragGesture can outlive the window geometry used for its
    // anchors. Do not feed points from a new coordinate system into it.
    struct TimelineViewport:Equatable {
        let window:CGRect
        let left,width,scale:CGFloat
        let milliseconds:Double
        init?(window:CGRect,rail:CGRect,scale:CGFloat,duration:Double) {
            let ms = (duration*1000).rounded()
            guard scale.isFinite,scale > 0,ms.isFinite,ms > 0,
                  window.minX.isFinite,window.minY.isFinite,window.width.isFinite,window.height.isFinite,
                  window.width > 1,window.height > 1,rail.minX.isFinite,rail.width.isFinite,
                  rail.width > 1,rail.height.isFinite,rail.height > 0,rail.intersects(window) else { return nil }
            self.window = window
            self.scale = scale
            left = rail.minX
            width = rail.width
            milliseconds = ms
        }
        func accepts(_ current:Self?,duration:Double) -> Bool {
            guard let current,current.scale == scale,current.milliseconds == milliseconds,
                  (duration*1000).rounded() == milliseconds else { return false }
            // Compare with touch-down, never the preceding animation
            // frame. The precision filmstrip may move the bar vertically
            // inside an unchanged player without changing its time axis.
            let pixel = 1 / scale
            return abs(window.minX-current.window.minX) <= pixel &&
                abs(window.minY-current.window.minY) <= pixel &&
                abs(window.width-current.window.width) <= pixel &&
                abs(window.height-current.window.height) <= pixel &&
                abs(left-current.left) <= pixel && abs(width-current.width) <= pixel
        }
    }
    static func loadingMessage(recovery:String?,busy:Bool,buffering:Bool,requestingPicture:Bool,
                               checkingMP4:Bool,waitingForFrame:Bool,playing:Bool) -> String? {
        if let recovery { return recovery }
        if requestingPicture { return "正在进入画中画" }
        if checkingMP4 { return "正在检查兼容播放" }
        if busy { return "正在准备播放" }
        if buffering { return "正在缓冲" }
        return waitingForFrame && playing ? "正在等待首帧" : nil
    }
    enum BottomProgress:Int,CaseIterable {
        case always = 0,hidden = 1,fullscreen = 2,inline = 3
        var title:String {
            switch self {
            case .always:return "始终显示"
            case .hidden:return "始终隐藏"
            case .fullscreen:return "仅全屏显示"
            case .inline:return "仅非全屏显示"
            }
        }
        static func visible(_ code:Int,expanded:Bool,controls:Bool) -> Bool {
            guard !controls else { return false }
            switch BottomProgress(rawValue:code) ?? .hidden {
            case .always:return true
            case .hidden:return false
            case .fullscreen:return expanded
            case .inline:return !expanded
            }
        }
    }
    // Native full-screen tools and the lock shield have different defaults,
    // but must both respect the timeout selected in the player settings.
    static func controlDelay(_ selection:Int,defaultSeconds:Int) -> Int? {
        guard selection != -1 else { return nil }
        return [8,15,30].contains(selection) ? selection : defaultSeconds
    }
    static func hideDelay(_ selection: Int, playing: Bool, accessible: Bool, active: Bool) -> Int? {
        guard active, playing, !accessible else { return nil }
        return controlDelay(selection,defaultSeconds:4)
    }
    enum Rule: Int, CaseIterable {
        case off, paused, always
        var title: String { ["关闭","仅暂停时","始终允许"][rawValue] }
    }
    static let modes: [(Rule,Rule)] = [(.off,.off),(.always,.off),(.off,.always),(.always,.always),
        (.paused,.paused),(.paused,.off),(.off,.paused),(.always,.paused),(.paused,.always)]
    static func rule(_ code: Int, tall: Bool) -> Rule {
        let pair = modes[modes.indices.contains(code) ? code : 0]
        return tall ? pair.0 : pair.1
    }
    static func changing(_ code:Int, tall: Bool, to rule: Rule) -> Int {
        let other = self.rule(code,tall:!tall)
        return modes.firstIndex { tall ? $0.0 == rule && $0.1 == other : $0.1 == rule && $0.0 == other } ?? 0
    }
    static func allowCollapse(_ code:Int, tall:Bool, paused:Bool) -> Bool {
        switch rule(code,tall:tall) {
        case .off: return false
        case .paused: return paused
        case .always: return true
        }
    }
    static func position(x:Double, width:Double, duration:Double) -> Double? {
        guard x.isFinite, width.isFinite, width > 0, duration.isFinite, duration > 0 else { return nil }
        return min(1,max(0,x / width)) * duration
    }
}

// VideoDetailPlatformPolicy.resolvePhoneFullscreenEnterOrientation and SettingsModels.
// The regular expand button requests landscape in AUTO, including on portrait clips.
// The distinct portrait action remains available. iPad windows keep their geometry.
enum PhoneExpansion: Int, CaseIterable {
    case automatic, unchanged, vertical, horizontal
    var label:String { ["自动","不改方向","竖屏","横屏"][rawValue] }
    static func request(_ raw:Int,phone:Bool,portraitAction:Bool) -> PhoneExpansion? {
        guard phone else { return nil }
        if portraitAction { return .vertical }
        switch PhoneExpansion(rawValue:raw) ?? .automatic {
        case .unchanged: return nil
        case .vertical: return .vertical
        case .automatic,.horizontal: return .horizontal
        }
    }
}

// VideoProgressScrubbingPolicy.ProgressScrubSession (675). Times in seconds, coordinates in points.
// FineScrubbingGuide shares one first-guide claim per process; the preference is never written here.
enum FineScrubGuide {
    static let duration: TimeInterval = 1.5
    private static let lock = NSLock()
    private static var shown = false
    static func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if shown { return false }
        shown = true
        return true
    }
    static func markShown() {
        lock.lock()
        shown = true
        lock.unlock()
    }
    static func resetForTesting() {
        lock.lock()
        shown = false
        lock.unlock()
    }
}

struct TimelineDrag {
    let origin:Double
    private(set) var time:Double
    private(set) var fine = false
    private(set) var cancelled = false
    private(set) var chapter:String?
    private var departed:Bool
    private var anchor,anchorX,lastTouchX:Double
    private var reanchoredAfterFineExit = false
    private var disabledFineAttempt = false
    private let relative:Bool
    private let duration:Double
    private let width:Double

    init?(origin:Double,x:Double,width:Double,duration:Double,relative:Bool) {
        guard origin.isFinite,
              let absolute = PlayerSurfacePolicy.position(x:x,width:width,duration:duration) else { return nil }
        let initial = min(duration,max(0,origin))
        self.origin = initial
        self.relative = relative
        self.duration = duration
        self.width = width
        time = relative ? initial : absolute
        anchor = time
        anchorX = x
        lastTouchX = x
        departed = abs(time - initial) >= Self.threshold(duration,0.03,2.5,8)
    }
    private static func threshold(_ d:Double,_ ratio:Double,_ low:Double,_ high:Double) -> Double {
        min(high,max(low,(d*ratio*1000).rounded()/1000))
    }
    private static func resolveFine(currentlyActive:Bool,enabled:Bool,up:Double) -> Bool {
        guard enabled else { return false }
        return currentlyActive ? up > 12 : up >= 36
    }
    var shouldOfferFineScrubbingOnRelease:Bool { disabledFineAttempt && !cancelled }
    var commit:Double? { cancelled ? nil : time }
    func hint(allowFine:Bool,showGuide:Bool = true) -> String? {
        if cancelled { return "松手取消跳转" }
        if let chapter { return "吸附 · " + chapter }
        if fine { return "精准时间轴" }
        if relative {
            if allowFine { return showGuide ? "相对拖动 · 上滑精准" : nil }
            return "相对位移拖动"
        }
        return allowFine && showGuide ? "上滑进入精准时间轴" : nil
    }
    mutating func update(x:Double,up:Double,allowFine:Bool,snap:Bool,chapters:[Chapter],peaks:[Double] = []) {
        guard x.isFinite,up.isFinite else { return }
        defer { lastTouchX = x }
        // 关闭时只观察上滑意图，不改变精度或拖动锚点；下滑退回后不再询问。
        disabledFineAttempt = Self.resolveFine(currentlyActive:disabledFineAttempt,enabled:!allowFine,up:up)
        let next = allowFine && Self.resolveFine(currentlyActive:fine,enabled:true,up:up)
        if next != fine {
            if next {
                fine = true
                anchor = time
                anchorX = lastTouchX
            } else {
                // 退出精准时间轴后，本手势内以退出前的触点为锚点继续相对滑动，避免跳到绝对 X。
                fine = false
                reanchoredAfterFineExit = true
                anchor = time
                anchorX = lastTouchX
            }
        }
        let span = fine ? max(duration*0.25,min(duration,60)) : duration
        let displacement = (((x-anchorX)/width)*span*1000).rounded()/1000
        let raw = fine || relative || reanchoredAfterFineExit ? anchor + displacement : (x/width)*duration
        time = min(duration,max(0,raw))
        if !fine && (relative || reanchoredAfterFineExit) && (raw <= 0 || raw >= duration) {
            anchor = time
            anchorX = x
        }
        let delta = abs(time-origin)
        departed = departed || delta >= Self.threshold(duration,0.03,2.5,8)
        cancelled = snap && departed && delta <= Self.threshold(duration,0.018,1.5,5)
        chapter = nil
        if cancelled { time = origin; return }
        guard snap,!fine else { return }
        let target = time
        let points = chapters.filter { $0.start > 0 && $0.start < duration }
        let tolerance = Self.threshold(duration,0.012,1,4)
        let nearest = points.min(by:{ abs($0.start-target) < abs($1.start-target) })
        if let peak = peaks.min(by:{ abs($0-target) < abs($1-target) }),
           abs(peak-target) <= tolerance,abs(peak-target) < (nearest.map { abs($0.start-target) } ?? .infinity) {
            time = peak
            chapter = "高能时刻"
        } else if let nearest,abs(nearest.start-target) <= tolerance {
            time = nearest.start
            chapter = nearest.text.isEmpty ? "章节" : nearest.text
        }
    }
}

// VideoSharePolicy and ContentSharePayload.buildPositionShareUrl. Snapshot
// the playing part and time once, keeping the QR, link and text in agreement.
// The separate playback handoff uses PlayerHeaderItem.positionURL unchanged.
// VideoShareSheet / ExternalDragSourcePolicy. Local identity is only used
// for validation. Never encode the ticket itself or hand out a file URL.
struct VideoPreviewDrag:Equatable,Sendable {
    static let key = "external_drag_share_enabled"
    static let defaultEnabled = true
    private let scope:HistoryScope
    private let media:String
    private let address:URL
    private let card:UUID?
    private let text:String?
    var typeIdentifier:String { card == nil ? "public.utf8-plain-text" : "public.jpeg" }
    static func permits(_ rights:Wire) -> Bool {
        let denial = rights["no_share"]
        return !denial.exists || denial.text == "0" || denial.text == "false"
    }
    init?(_ draft:VideoShareDraft,current:VideoShareDraft?,scope:HistoryScope,
          precise:Bool,cardMode:Bool,rendered:URL?,image:UUID?,
          enabled:Bool,privateMode:Bool,available:Bool) {
        guard enabled,!privateMode,available,current == draft,!precise || draft.canTime else { return nil }
        let link = draft.url(precise:precise)
        self.scope = scope
        media = draft.key
        address = link
        if cardMode {
            guard rendered == link,let image else { return nil }
            card = image
            text = nil
        } else {
            guard rendered == nil,image == nil else { return nil }
            card = nil
            let caption = Self.caption(draft)
            text = (caption.isEmpty ? "" : caption + " ") + link.absoluteString
        }
    }
    // buildUrlDragShareText. The public title has already passed the share
    // composer's line/control filter. Do not append a second link or credentials.
    private static func caption(_ draft:VideoShareDraft) -> String {
        let title = draft.title.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        let lower = title.lowercased()
        guard title != draft.bv,!["//","www.","sessdata","bili_jct","dedeuserid","access_key=",
                                 "token=","auth_key=","w_rid=","cookie:"].contains(where:{ lower.contains($0) })
        else { return "" }
        var result = ""
        var remaining = 48
        for character in title {
            let length = character.utf16.count
            guard length <= remaining else { break }
            result.append(character)
            remaining -= length
        }
        return result.trimmed
    }
    // Only call with the current renderer's JPEG. No second representation,
    // remote image, playback request or automatic text fallback for a card.
    func bytes(current:Self?,jpeg:Data?) -> Data? {
        guard current == self else { return nil }
        if let text { return jpeg == nil ? Data(text.utf8) : nil }
        guard card != nil,let jpeg,(5...16_777_216).contains(jpeg.count),
              jpeg.starts(with:[0xff,0xd8,0xff]),jpeg.suffix(2).elementsEqual([0xff,0xd9]) else { return nil }
        return jpeg
    }
}

struct VideoShareDraft:Hashable,Sendable {
    let key,bv,title,owner,views:String
    let cover:URL?
    let page:Int
    let milliseconds:Int64
    private let base:URL
    private let positioned:URL?
    private let titleWasBlank:Bool

    init?(_ media:Media,parts:[Part],second:Double) {
        let code = media.bv.trimmed
        guard media.kind == .video,media.episode == 0,CacheJob.validBV(code) else { return nil }
        let current:Int
        if let index = parts.firstIndex(where:{ $0.id == media.cid && media.cid > 0 }) {
            let page = parts[index].number > 0 ? parts[index].number : index+1
            guard !parts.indices.contains(where:{ other in
                other != index && (parts[other].id == media.cid ||
                    (parts[other].number > 0 ? parts[other].number : other+1) == page)
            }) else { return nil }
            current = page
        } else {
            // Never attribute a later part's timestamp to the first part.
            guard parts.count <= 1,parts.isEmpty || media.cid <= 0 else { return nil }
            current = 1
        }
        let path = "https://www.bilibili.com/video/" + code + (current > 1 ? "?p=\(current)" : "")
        guard let link = URL(string:path) else { return nil }
        key = media.key
        bv = code
        page = current
        base = link
        let normalized = Self.singleLine(media.title)
        titleWasBlank = normalized.isEmpty
        title = normalized.or(code)
        owner = Self.singleLine(media.name)
        views = media.views > 0 ? Format.count(media.views) : ""
        cover = CreatorAppearance.image(media.cover)
        if !parts.isEmpty,media.cid > 0,media.interactive != true,second.isFinite,(0...31_536_000).contains(second),
           let ms = PlayerClipRange.milliseconds(second),ms > 0 {
            milliseconds = ms
            let fraction = ms % 1000
            var value = String(ms / 1000)
            if fraction > 0 {
                var digits = String(1000 + fraction).dropFirst()
                while digits.last == "0" { digits = digits.dropLast() }
                value += "." + String(digits)
            }
            positioned = URL(string:path + (current > 1 ? "&t=" : "?t=") + value)
        } else {
            milliseconds = 0
            positioned = nil
        }
    }
    var canTime:Bool { positioned != nil }
    var stamp:String {
        let seconds = milliseconds / 1000
        return String(format:"%lld:%02lld",seconds/60,seconds%60)
    }
    func url(precise:Bool) -> URL { precise ? (positioned ?? base) : base }
    func text(precise:Bool) -> String { "【\(title)】\n" + url(precise:precise).absoluteString }
    // PortraitSharePolicy: only the public URL when there is no title.
    // PortraitVideoPager still preserves the part and optional start time.
    func portraitText(precise:Bool) -> String {
        titleWasBlank ? url(precise:precise).absoluteString : text(precise:precise)
    }
    var meta:String {
        var fields = [String]()
        if !owner.isEmpty { fields.append("UP主：" + owner) }
        if !views.isEmpty { fields.append("播放：" + views) }
        return fields.joined(separator:"  ·  ")
    }
    private static func singleLine(_ input:String) -> String {
        var result = ""
        for scalar in input.unicodeScalars.prefix(1024) {
            if scalar.properties.isBidiControl { continue }
            if scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar) {
                result.append(" ")
            } else { result.unicodeScalars.append(scalar) }
        }
        return result.trimmed
    }
    // resolveVideoShareCardFileName. Match the Android 40 UTF-16 unit
    // limit without splitting graphemes. Never use any URL as a filename.
    var filename:String {
        let allowed = CharacterSet.letters.union(.decimalDigits)
            .union(CharacterSet(charactersIn:"._- 《》【】（）()、，。！？"))
        var safe = ""
        var left = 40
        var spaced = false
        for character in title {
            if character == " " && spaced { continue }
            spaced = character == " "
            let keep = !spaced && character.unicodeScalars.allSatisfy { allowed.contains($0) }
            let next = keep ? String(character) : "_"
            let cost = next.utf16.count
            guard left >= cost else { break }
            safe += next
            left -= cost
        }
        let stem = safe.trimmingCharacters(in:CharacterSet(charactersIn:"_")).or(bv)
        return "BiliPai_share_card_" + stem + ".jpg"
    }
}
