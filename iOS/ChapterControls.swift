// GPL-3.0 · ViewPointSegmentBar, TwoFingerSpeedFeedbackOverlay and player gesture policy
import SwiftUI
import AVKit
import UIKit.UIGestureRecognizerSubclass

extension LoopTrack {
    func paint(_ context:inout GraphicsContext,width:CGFloat,mid:CGFloat,thickness:CGFloat,thin:Bool = false) {
        let tint = Color(pai:0x4FC3F7)
        if let span {
            let rect = CGRect(x:width * span.lowerBound,y:mid-thickness/2,
                              width:width * (span.upperBound-span.lowerBound),height:thickness)
            context.fill(Path(rect),with:.color(tint.opacity(0.85)))
        }
        for (fraction,first) in [(a,true),(b,false)] {
            guard let fraction else { continue }
            let x = min(max(1,width * fraction),max(1,width-1))
            let h:CGFloat = thin ? thickness : 17
            let tick = CGRect(x:x-1,y:mid-h/2,width:2,height:h)
            context.fill(Path(tick.insetBy(dx:-0.65,dy:0)),with:.color(.black.opacity(0.8)))
            context.fill(Path(tick),with:.color(tint))
            if !thin {
                let y = first ? tick.minY : tick.maxY
                context.fill(Path(ellipseIn:CGRect(x:x-2.5,y:y-2.5,width:5,height:5)),with:.color(tint))
            }
        }
    }
}

struct ChapterPlacementMenu:View {
    @AppStorage("chapterPosition") private var position = 1
    @AppStorage(ChapterBar.persistentKey) private var persistentChapters = false
    var body:some View {
        Menu {
            Picker("章节进度条",selection:$position) {
                Text("顶部").tag(2)
                Text("底部").tag(1)
                Text("隐藏章节标记").tag(0)
            }
            Toggle("收起控件后常驻",isOn:$persistentChapters).disabled(position == 0)
        } label: {
            Label("章节进度条",systemImage:"rectangle.arrowtriangle.2.outward")
                .labelStyle(.iconOnly).frame(width:40,height:40).contentShape(Rectangle())
        }
        .accessibilityLabel("章节进度条位置")
        .accessibilityValue(Text(position == 2 ? "顶部" : position == 1 ? "底部" : "隐藏章节标记"))
        .accessibilityIdentifier("pai-chapter-placement")
    }
}

// A fullscreen transition can replace the host while retaining the same
// BVID, and a quality change can replace the item on that same host.
@MainActor struct PlayerGestureVisit:Equatable {
    let host:ObjectIdentifier
    let window:ObjectIdentifier
    let size:CGSize
    let key:String
    let item:ObjectIdentifier?
    let output:UUID
    let session:UUID?
    let full:Bool
    init?(_ view:UIView?,engine:Transport) {
        guard let view,let surface = view.window,surface.windowScene?.activationState == .foregroundActive,
              let key = engine.source?.key,!key.isEmpty,view.bounds.width > 0,view.bounds.height > 0 else { return nil }
        self.key = key
        host = ObjectIdentifier(view)
        window = ObjectIdentifier(surface)
        size = view.bounds.size
        item = engine.player.currentItem.map { ObjectIdentifier($0) }
        output = engine.outputRevision
        session = engine.dlna.sessionID
        full = engine.inFullScreen
    }
    func current(_ view:UIView?,engine:Transport) -> Bool {
        self == Self(view,engine:engine)
    }
}

// A released gesture can outlive the part or receiver on which it started.
// Keep local (session == nil) distinct from a gesture with no captured visit.
@MainActor private struct ChapterSurfaceVisit:Hashable {
    let key:String?
    let session:UUID?
    let timeline:ChapterTap.Timeline
    init(_ engine:Transport) {
        key = engine.source?.key
        session = engine.dlna.sessionID
        timeline = .init(output:engine.outputRevision,seek:engine.seekRevision,scrub:engine.bulletScrubRevision)
    }
    func current(_ engine:Transport) -> Bool {
        key != nil && key == engine.source?.key && session == engine.dlna.sessionID &&
            !engine.dlna.busy && !engine.storySwitching && engine.storyPrompt == nil
    }
    // Check the seek generation on chapter actions only. Other drags may
    // themselves open a scrub session between touch-down and release.
    func canJump(_ engine:Transport) -> Bool {
        current(engine) && timeline == Self(engine).timeline && !engine.bulletScrubbing &&
            engine.dragPreview == nil && !engine.controlsLocked && !engine.inPictureInPicture &&
            !engine.requestingPicture && engine.surfaceSeekable
    }
    func jump(_ chapter:Chapter,engine:Transport) {
        guard canJump(engine),engine.chapters.contains(chapter) else { return }
        if let session {
            guard engine.surfaceSeekable,chapter.seek.isFinite,chapter.seek >= 0,
                  chapter.seek < engine.surfaceDuration else { return }
            engine.surfaceSeek(chapter.seek,session:session)
        } else { engine.jumpChapter(chapter) }
    }
}

// ViewPointSegmentBar. Draw the duration-proportional text strip with
// independent fills so rewinding recomputes every chapter immediately.
struct ChapterStripe:View {
    let engine:Transport
    let segments:[Chapter]
    var persistent:ChapterBar.Edge? = nil
    var nativePlacement:ChapterBar.NativePlacement? = nil
    var open:(() -> Void)? = nil
    @State private var mount = UUID()
    @AppStorage("sakura") private var skin = false
    @AppStorage(OfficialVibration.master) private var haptics = true
    @Environment(\.scenePhase) private var phase
    private func strip(_ time:Double,total:Double) -> some View {
        let accent:Color = skin ? .sakura("seekbarAccent") : .accentColor
        let current = Chapter.at(time,in:segments)?.id
        return Canvas { context,size in
            let width = size.width,h = size.height
            guard width > 0,h > 0,total.isFinite,total > 0 else { return }
            let bounds = CGRect(origin:.zero,size:size)
            context.fill(Path(bounds),with:.color(Color(white:0.46).opacity(0.45)))
            var previous:CGFloat = 0
            for row in segments {
                guard row.start.isFinite,row.end.isFinite,row.end > row.start else { continue }
                let left = max(previous,width*CGFloat(max(0,row.start/total)))
                let right = min(width,width*CGFloat(row.end/total))
                guard right > left else { continue }
                previous = right + 2
                let length = right-left
                let active = row.id == current
                let filled = length * CGFloat(row.fraction(time))
                if active {
                    context.fill(Path(CGRect(x:left,y:0,width:length,height:h)),with:.color(accent.opacity(0.22)))
                }
                if filled > 0 {
                    context.fill(Path(CGRect(x:left,y:0,width:filled,height:h)),with:.color(accent.opacity(active ? 0.74 : 0.48)))
                    if active,filled < length {
                        let x = min(max(left,left+filled-0.75),max(left,right-1.5))
                        context.fill(Path(CGRect(x:x,y:0,width:min(1.5,length),height:h)),with:.color(.white.opacity(0.92)))
                    }
                }
                if right < width {
                    context.fill(Path(CGRect(x:right+0.5,y:0,width:1,height:h)),with:.color(.white.opacity(0.60)))
                }
                let label = context.resolve(Text(verbatim:row.text).font(.system(size:10))
                    .foregroundColor(.white.opacity(active || filled >= length ? 1 : 0.8)))
                let measured = label.measure(in:CGSize(width:CGFloat.greatestFiniteMagnitude,height:h))
                guard measured.width > 0,measured.height > 0 else { continue }
                let scale = min(1,length/measured.width,h/measured.height)
                var text = context
                text.translateBy(x:left+length/2,y:h/2)
                text.scaleBy(x:scale,y:scale)
                text.draw(label,at:.zero,anchor:.center)
            }
        }
        .frame(height:15)
    }
    private func release() {
        if engine.chapterReservation?.mount == mount { engine.chapterReservation = nil }
    }
    private func reserve(_ value:ChapterBar.Reservation) {
        guard engine.source?.key == value.media,engine.inFullScreen == value.full else { release(); return }
        engine.chapterReservation = value
    }
    var body:some View {
        let visit = ChapterSurfaceVisit(engine)
        let time = engine.surfaceClock
        let total = engine.surfaceDuration
        let label = Chapter.at(time,in:segments)?.text ?? "章节间隙"
        let full = engine.inFullScreen
        let owner = mount
        let native = nativePlacement
        if let persistent,let key = visit.key {
            Button {
                guard phase == .active,visit.current(engine),engine.inFullScreen == full,
                      engine.ready,!engine.controlsLocked,!engine.requestingPicture,!engine.inPictureInPicture,
                      segments == engine.chapters else { return }
                open?()
            } label: {
                strip(time,total:total)
                    .frame(height:36,alignment:persistent == .top ? .top : .bottom)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开章节列表")
            .accessibilityValue(Text(label))
            .accessibilityIdentifier("pai-persistent-chapters")
            .allowsHitTesting(open != nil && !engine.controlsLocked)
            .accessibilityHidden(open == nil || engine.controlsLocked)
            .onGeometryChange(for:ChapterBar.Reservation.self) { proxy in
                ChapterBar.Reservation(mount:owner,media:key,edge:persistent,full:full,
                                       height:native?.clearance ?? proxy.size.height,native:native)
            } action: { value in reserve(value) }
            .onDisappear { release() }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:persistent == .top ? .top : .bottom)
        } else {
            GeometryReader { proxy in
                let width = proxy.size.width
                strip(time,total:total).contentShape(Rectangle())
                    .onTapGesture { point in
                        guard phase == .active,visit.canJump(engine),engine.inFullScreen == full,
                              engine.ready,!engine.controlsLocked,!engine.requestingPicture,!engine.inPictureInPicture,
                              segments == engine.chapters,total == engine.surfaceDuration,
                              let target = ChapterBar.target(x:point.x,width:width,duration:total,chapters:segments)
                        else { return }
                        if haptics,target != Chapter.at(engine.surfaceClock,in:segments) {
                            UIImpactFeedbackGenerator(style:.light).impactOccurred()
                        }
                        visit.jump(target,engine:engine)
                    }
            }
            .frame(height:15)
            .id(visit)
            .accessibilityElement()
            .accessibilityLabel("分段章节")
            .accessibilityValue(Text(label))
            .accessibilityAdjustableAction { direction in
                guard visit.current(engine),engine.ready,!engine.controlsLocked,segments == engine.chapters,
                      let target = Chapter.adjacent(engine.surfaceClock,in:segments,forward:direction == .increment) else { return }
                visit.jump(target,engine:engine)
            }
        }
    }
}

struct ChapterRibbon: View {
    let engine: Transport
    let segments:[Chapter]
    @AppStorage("sakura") private var skin = false
    private var highlight:Color { skin ? .sakura("seekbarAccent") : .accentColor }
    var body: some View {
        let visit = ChapterSurfaceVisit(engine)
        let total = engine.surfaceDuration.isFinite && engine.surfaceDuration > 0 ? engine.surfaceDuration : 1
        let position = engine.surfaceClock
        let loop = visit.session == nil ? engine.abLoop : AbLoop()
        let colors = engine.sponsorColors
        let sponsors = SponsorBlockSegments.tracks(engine.sponsorTracks,duration:total,behaviors:engine.sponsorBehaviors)
        GeometryReader { proxy in
            let width = max(1,proxy.size.width)
            Canvas { context, bounds in
                if segments.isEmpty {
                    let track = CGRect(x:0,y:9,width:width,height:5)
                    context.fill(Path(roundedRect:track,cornerRadius:2),with:.color(.gray.opacity(0.35)))
                    let played = CGRect(x:0,y:9,width:width*min(1,max(0,position/total)),height:5)
                    context.fill(Path(roundedRect:played,cornerRadius:2),with:.color(highlight))
                }
                for segment in segments {
                    let x = width * segment.start/total
                    let length = max(1,width * (segment.end-segment.start)/total - 2)
                    let rect = CGRect(x:x,y:9,width:length,height:5)
                    let fill = segment.fraction(position)
                    context.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(.gray.opacity(0.35)))
                    if fill > 0 {
                        let played = CGRect(x:x,y:9,width:length*fill,height:5)
                        context.fill(Path(roundedRect:played,cornerRadius:2),with:.color(highlight))
                    }
                }
                for sponsor in sponsors {
                    let x = width * sponsor.start/total
                    let length = max(2,width * (sponsor.end-sponsor.start)/total)
                    let rect = CGRect(x:x,y:9,width:length,height:5)
                    context.fill(Path(roundedRect:rect,cornerRadius:2),with:.color(SponsorMarkerPaint.color(sponsor.category,colors)))
                }
                LoopTrack(loop,duration:total).paint(&context,width:width,mid:11.5,thickness:5)
                let cx = min(width-5,max(5,width*position/total))
                context.fill(Path(ellipseIn:CGRect(x:cx-5,y:6.5,width:10,height:10)),with:.color(highlight))
            }.contentShape(Rectangle())
                .onTapGesture { point in
                    guard visit.canJump(engine),segments == engine.chapters,total == engine.surfaceDuration,
                          width.isFinite,width > 0,total.isFinite,total > 0 else { return }
                    if let chapter = ChapterBar.current(at:point.x/width*total,chapters:segments) { visit.jump(chapter,engine:engine) }
                    else if segments.isEmpty { engine.surfaceSeek(point.x/width*total,session:visit.session) }
                }
        }.frame(height:23).padding(.horizontal,14)
            .accessibilityElement()
            .accessibilityLabel(segments.isEmpty ? "播放进度" : "章节进度")
            .accessibilityValue(Text((segments.isEmpty ? Format.clock(Int(position)) :
                (ChapterBar.current(at:position,chapters:segments)?.text ?? "章节间隙")) + LoopTrack.voice(loop)))
            .accessibilityAdjustableAction { direction in
                guard visit.canJump(engine),segments == engine.chapters,total == engine.surfaceDuration else { return }
                if segments.isEmpty {
                    engine.surfaceSeek(position + (direction == .increment ? 10 : -10),session:visit.session)
                } else if let target = Chapter.adjacent(position,in:segments,forward:direction == .increment) {
                    visit.jump(target,engine:engine)
                }
            }
            .disabled(visit.session != nil && !engine.surfaceSeekable)
            .id(visit)
    }
}

struct ChapterList: View {
    let engine:Transport
    let segments:[Chapter]
    var body: some View {
        if !segments.isEmpty {
            let origin = engine.chapterListOrigin
            let list = NativeChapterList(segments,duration:engine.surfaceDuration)
            let active = list.current(engine.surfaceClock)
            DisclosureGroup {
                ForEach(list.rows) { row in
                    let part = row.chapter
                    Button { engine.selectChapter(row,list:list,from:origin) } label: {
                        HStack {
                            if !engine.offline,!part.image.isEmpty {
                                Cover(part.image).frame(width:80,height:45).clipShape(.rect(cornerRadius:6))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment:.leading,spacing:4) {
                                Text(part.text).foregroundStyle(.primary).fixedSize(horizontal:false,vertical:true)
                                Text(row.range).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if active?.id == row.id { Image(systemName:"waveform").accessibilityHidden(true) }
                        }.font(.subheadline).padding(.vertical,3)
                    }.disabled(origin == nil)
                        .accessibilityAddTraits(active?.id == row.id ? .isSelected : [])
                        .accessibilityIdentifier("detail-chapter-\(row.id)")
                }
            } label: {
                Label("章节 · " + (active?.chapter.text ?? "\(list.rows.count) 节"),systemImage:"list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
            }
        }
    }
}

// SettingsManager and PlaybackSettingsScreen. Keep separate upstream
// flags for the two-way gesture and the inline-only fallback.
struct WindowGestureOptions:DynamicProperty {
    @AppStorage("centerSwipeToFullscreenEnabled") var center = true
    @AppStorage("portraitSwipeToFullscreenEnabled") var inline = true
    @AppStorage("portraitSwipeDownMinimizeEnabled") var minimize = true
    @AppStorage("fullscreenGestureReverse") var reverse = false
    @AppStorage("videoPageStoryEnabled") var portrait = true
}

private struct WindowGestureSettings:View {
    private var options = WindowGestureOptions()
    var body:some View {
        Section {
            Picker("中部滑动全屏",selection:Binding<Int>(
                get:{ options.center ? 2 : (options.inline ? 1 : 0) },
                set:{ options.center = $0 == 2; options.inline = $0 != 0 })) {
                Text("关闭").tag(0)
                Text("仅进入全屏").tag(1)
                Text("进入和退出全屏").tag(2)
            }
            if options.center || options.inline {
                Toggle("反转上下滑动方向",isOn:options.$reverse)
                Toggle("竖向视频优先竖屏全屏",isOn:options.$portrait)
            }
            if !options.reverse || (!options.center && !options.inline) {
                Toggle("播放画面中部下滑返回",isOn:options.$minimize)
            }
        } header: { Text("播放画面手势") } footer: {
            Text("从画面中部上滑超过 50 点进入全屏，下滑退出。退出需开启全屏单指滑动，可切集时优先切集。反转后改为下滑进入、上滑退出。未反转时，非全屏下滑 64 点可按离开播放页设置返回。")
        }
    }
}

struct PlayerHeaderOptions:DynamicProperty {
    @AppStorage(PlayerHeaderItem.home.rawValue) private var home = true
    @AppStorage(PlayerHeaderItem.status.rawValue) private var status = true
    @AppStorage(PlayerHeaderItem.audio.rawValue) private var audio = true
    @AppStorage(PlayerHeaderItem.cast.rawValue) private var cast = true
    @AppStorage(PlayerHeaderItem.handoff.rawValue) private var handoff = true
    @AppStorage(PlayerHeaderItem.sponsor.rawValue) private var sponsor = true
    @AppStorage(PlayerHeaderItem.send.rawValue) private var send = true
    @AppStorage(PlayerHeaderItem.bullets.rawValue) private var bullets = true
    @AppStorage(PlayerHeaderItem.style.rawValue) private var style = true
    @AppStorage(PlayerHeaderItem.pip.rawValue) private var pip = true
    @AppStorage(PlayerHeaderItem.comment.rawValue) private var comment = true
    @AppStorage(PlayerHeaderItem.related.rawValue) private var related = true
    @AppStorage(PlayerHeaderItem.summary.rawValue) private var summary = true
    @AppStorage(PlayerHeaderItem.like.rawValue) private var like = true
    @AppStorage(PlayerHeaderItem.dislike.rawValue) private var dislike = true
    @AppStorage(PlayerHeaderItem.coin.rawValue) private var coin = true
    @AppStorage(PlayerHeaderItem.favorite.rawValue) private var favorite = true
    @AppStorage(PlayerHeaderItem.share.rawValue) private var share = true
    func binding(_ item:PlayerHeaderItem) -> Binding<Bool> {
        switch item {
        case .home: return $home
        case .status: return $status
        case .audio: return $audio
        case .cast: return $cast
        case .handoff: return $handoff
        case .sponsor: return $sponsor
        case .send: return $send
        case .bullets: return $bullets
        case .style: return $style
        case .pip: return $pip
        case .comment: return $comment
        case .related: return $related
        case .summary: return $summary
        case .like: return $like
        case .dislike: return $dislike
        case .coin: return $coin
        case .favorite: return $favorite
        case .share: return $share
        }
    }
    var visible:Set<PlayerHeaderItem> { Set(PlayerHeaderItem.allCases.filter { binding($0).wrappedValue }) }
}

struct FullscreenMenuEditor:View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(FullscreenMenu.key) private var stored = ""
    @State private var original:FullscreenMenu
    @State private var draft:FullscreenMenu
    @State private var discarding = false
    init() {
        let current = FullscreenMenu.read(UserDefaults.standard.string(forKey:FullscreenMenu.key) ?? "") ?? FullscreenMenu()
        _original = State(initialValue:current)
        _draft = State(initialValue:current)
    }
    private var dirty:Bool { original != draft }
    private func row(_ item:FullscreenMenu.Item) -> some View {
        let slot = (draft.order.firstIndex(of:item) ?? 0) + 1
        let order = "第 \(slot) 项，共 \(draft.order.count) 项"
        return Group {
            if draft.canHide(item) {
                Toggle(isOn:Binding(get:{ !draft.hidden.contains(item) },set:{ draft.show(item,$0) })) {
                    Text(item.title)
                }
                .accessibilityLabel(Text("在更多菜单显示" + item.title))
                .accessibilityHint(Text(order))
            } else {
                VStack(alignment:.leading,spacing:3) {
                    Text(item.title)
                    Text(item == draft.shortcut ? "顶部快捷项，空间不足时移到更多" :
                         item == .overflow ? "自动收纳顶栏按钮" : "由上方位置设置控制")
                        .font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children:.combine).accessibilityHint(Text(order))
            }
        }
        .accessibilityAction(named:Text("上移")) { draft.shift(item,up:true) }
        .accessibilityAction(named:Text("下移")) { draft.shift(item,up:false) }
        .accessibilityIdentifier("fullscreen-menu-" + item.rawValue)
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Picker("顶部快捷项",selection:Binding(get:{ draft.shortcut },set:{ draft.pin($0) })) {
                        Text("无").tag(Optional<FullscreenMenu.Item>.none)
                        ForEach(FullscreenMenu.shortcuts,id:\.self) { item in
                            Text(item.title).tag(Optional(item))
                        }
                    }.accessibilityIdentifier("fullscreen-top-shortcut")
                    Picker("画质位置",selection:$draft.quality) {
                        Text("底栏和更多").tag(FullscreenMenu.Position.both)
                        Text("仅底栏").tag(FullscreenMenu.Position.bottom)
                        Text("仅更多").tag(FullscreenMenu.Position.more)
                    }.accessibilityIdentifier("fullscreen-quality-position")
                    Picker("倍速位置",selection:$draft.speed) {
                        Text("仅底栏").tag(FullscreenMenu.Position.bottom)
                        Text("仅更多").tag(FullscreenMenu.Position.more)
                    }.accessibilityIdentifier("fullscreen-speed-position")
                } footer: {
                    Text("仅调整全屏底栏与顶栏更多菜单。底栏空间不足时，画质和倍速会移到顶栏更多菜单。右侧播放设置保留独立入口。")
                }
                Section {
                    ForEach(draft.order,id:\.self) { row($0) }
                        .onMove { draft.move($0,to:$1) }
                } header: { Text("显示与排序") } footer: {
                    Text("拖动调整顺序。选为快捷项会重新显示该操作。菜单只列出当前可用的操作，编辑入口始终保留。")
                }
                Button("恢复默认菜单") { draft = FullscreenMenu() }.disabled(draft == FullscreenMenu())
                    .accessibilityIdentifier("fullscreen-menu-reset")
            }
            .environment(\.editMode,.constant(.active))
            .navigationTitle("全屏更多菜单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("取消") { if dirty { discarding = true } else { dismiss() } }
                }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") { stored = draft.encoded; original = draft; dismiss() }
                        .disabled(!dirty).accessibilityIdentifier("fullscreen-menu-save")
                }
            }
            .alert("放弃未保存的修改？",isPresented:$discarding) {
                Button("继续编辑",role:.cancel) {}
                Button("放弃修改",role:.destructive) { dismiss() }
            }
        }.interactiveDismissDisabled(dirty)
    }
}

struct FullscreenActionCountOptions:DynamicProperty {
    @AppStorage(FullscreenActionCountPolicy.like.rawValue) private var like = true
    @AppStorage(FullscreenActionCountPolicy.coin.rawValue) private var coin = true
    @AppStorage(FullscreenActionCountPolicy.favorite.rawValue) private var favorite = true
    @AppStorage(FullscreenActionCountPolicy.share.rawValue) private var share = true
    @AppStorage(FullscreenActionCountPolicy.comment.rawValue) private var comment = true

    func binding(_ count:FullscreenActionCountPolicy) -> Binding<Bool> {
        switch count {
        case .like:return $like
        case .coin:return $coin
        case .favorite:return $favorite
        case .share:return $share
        case .comment:return $comment
        }
    }
}

struct PlayerHeaderSettings:View {
    private var options = PlayerHeaderOptions()
    private var counts = FullscreenActionCountOptions()
    private func toggles(_ items:[PlayerHeaderItem]) -> some View {
        ForEach(items,id:\.self) { item in
            Toggle(isOn:options.binding(item)) {
                Label(item.presentation.title,systemImage:item.presentation.icon)
            }.accessibilityIdentifier(item.rawValue)
        }
    }
    var body:some View {
        Form {
            Section { toggles(PlayerHeaderItem.primary) } header: {
                Text("顶部功能按钮")
            } footer: {
                Text("横屏和单视频竖屏全屏共用设置。时间、电量、听视频和投屏只在横屏显示。点按设备接力可选择附近设备，也可分享带播放进度的网页链接。")
            }
            Section { toggles(PlayerHeaderItem.interaction) } header: {
                Text("互动与侧栏按钮")
            } footer: {
                Text("仅显示当前视频支持的操作。宽度不足时，已开启的按钮会移到更多菜单。")
            }
            Section {
                ForEach(FullscreenActionCountPolicy.allCases,id:\.self) { count in
                    Toggle(count.title,isOn:counts.binding(count))
                        .accessibilityIdentifier(count.rawValue)
                }
            } header: {
                Text("全屏互动数量")
            } footer: {
                Text("在全屏顶栏按钮右上方显示总数。关闭数字会保留按钮。没有返回数量时不显示。")
            }
            Button("恢复默认显示") {
                for item in PlayerHeaderItem.allCases { UserDefaults.standard.removeObject(forKey:item.rawValue) }
                for count in FullscreenActionCountPolicy.allCases { UserDefaults.standard.removeObject(forKey:count.rawValue) }
            }
        }.navigationTitle("全屏顶部按钮").navigationBarTitleDisplayMode(.inline)
    }
}

// Shared by playback settings and the inline/full-screen menus.
struct PlayerChromeSettings:View {
    @AppStorage("hideCenterPlayback") private var hidden = true
    @AppStorage("bottomProgressBehavior") private var progress = PlayerSurfacePolicy.BottomProgress.hidden.rawValue
    var body:some View {
        Toggle("显示中央播放按钮",isOn:Binding(get:{ !hidden },set:{ hidden = !$0 }))
            .accessibilityHint("关闭时播放按钮位于底栏。竖屏全屏、缓冲和小窗口也使用底栏。")
        Picker("控件收起后的底部细进度条",selection:$progress) {
            ForEach(PlayerSurfacePolicy.BottomProgress.allCases,id:\.rawValue) { mode in
                Text(mode.title).tag(mode.rawValue)
            }
        }
    }
}

struct PlaybackGestures: View {
    @State private var editMoreMenu = false
    @AppStorage("chapterPosition") private var position = 1
    @AppStorage(ChapterBar.persistentKey) private var persistentChapters = false
    @AppStorage("paiSurface") private var custom = true
    @AppStorage("playerGlass") private var glassFeedback = true
    @AppStorage("playerControlsTimeout") private var timeout = 0
    @AppStorage("playerCollapseMode") private var collapseMode = 0
    @AppStorage("landscapeBackShowsComments") private var commentsOnBack = false
    @AppStorage(VideoNoteEntry.key) private var showVideoNotes = true
    @AppStorage("pauseOnPlayerCollapse") private var pauseOnFold = false
    @AppStorage("playerShowShots") private var showShots = true
    @AppStorage("playerFilmstrip") private var filmstrip = true
    @AppStorage("phoneExpansion") private var direction = 0
    @AppStorage(InlineTheater.buttonKey) private var theaterButton = true
    @AppStorage(PlayerRotation.enabledKey) private var autoTurn = false
    @AppStorage(PlayerRotation.holdKey) private var holdLandscape = false
    @AppStorage(PlayerRotation.sensitivityKey) private var turnSensitivity = 0
    @AppStorage("playerFineScrub") private var fine = true
    @AppStorage("playerRelativeDrag") private var relative = false
    @AppStorage("playerSnap") private var snap = true
    @AppStorage("playerHeat") private var heat = false
    @AppStorage("jumpSuggestion") private var suggest = true
    @AppStorage("playerDrawerHint") private var drawerHint = true
    @AppStorage(OfflinePlaylistGesturePolicy.key) private var offlineSwipeUp = true
    @AppStorage(RelatedVisibility.key) private var showRelated = true
    @AppStorage("nextVideoPrompt") private var nextPrompt = 2
    private func collapsePicker(_ title:String, tall:Bool) -> some View {
        Picker(title,selection:Binding(get:{ PlayerSurfacePolicy.rule(collapseMode,tall:tall) },
            set:{ collapseMode = PlayerSurfacePolicy.changing(collapseMode,tall:tall,to:$0) })) {
            ForEach(PlayerSurfacePolicy.Rule.allCases,id:\.self) { Text($0.title).tag($0) }
        }
    }
    @AppStorage("speedGesture") private var axis = 0
    @AppStorage("pointerControl") private var pointer = false
    @AppStorage("wideSidePanel") private var side = true
    @AppStorage("tabletCommentPanelWidth") private var tabletSideWidth = 1
    @AppStorage("tabletCommentsFirst") private var tabletCommentsFirst = false
    @AppStorage("videoFreeDragReturn") private var freeDragReturn = false
    @AppStorage("completionChoice") private var completion = 0
    @AppStorage("storyDirectPortrait") private var directPortrait = false
    @AppStorage("continueParts") private var parts = false
    @AppStorage("continueList") private var list = false
    @AppStorage("continueRelated") private var related = false
    @AppStorage("weakPlaybackPrompt") private var weakPrompt = true
    @AppStorage(PlaybackIssuePolicy.key) private var recordIssues = PlaybackIssuePolicy.defaultEnabled
    @AppStorage("prefetchVideo") private var prefetchVideo = false
    @AppStorage("doubleTapSeek") private var doubleTap = false
    @AppStorage("doubleTapBackwardSeconds") private var backwardSeconds = 0
    @AppStorage("doubleTapForwardSeconds") private var forwardSeconds = 0
    @AppStorage("jumpSeconds") private var legacySeconds = 10
    @AppStorage("twoFingerChapter") private var twoFingerChapter = true
    @AppStorage("fullFrame") private var frame = FrameMode.fit.rawValue
    @AppStorage("rememberFrame") private var rememberFrame = false
    @AppStorage("screenDrags") private var screenDrags = true
    @AppStorage("collectionSwipeSwitchEnabled") private var switchEpisodes = true
    @AppStorage("pinchZoomSnapAndBadgeEnabled") private var zoomBadge = true
    @AppStorage("fixedSwipeSeconds") private var fixed = 0
    @AppStorage("holdToSpeed") private var holdToSpeed = true
    @AppStorage("holdSlide") private var slide = 1
    @AppStorage("holdLock") private var lock = false
    @AppStorage("holdFeedback") private var feedback = true
    @AppStorage("holdRate") private var holdRate = 2.0
    var body: some View {
        Form {
            Section {
                Toggle("BiliPai 播放控件",isOn:$custom)
                PlayerNearbyButton()
                Toggle("播放页显示相关推荐",isOn:$showRelated)
                    .accessibilityHint("同时控制全屏推荐。保留手动队列、外部列表及单独的续播设置。")
                NavigationLink("智能倍速与学习模式") { BpxStudySettings() }
                Toggle("竖屏视频卡片直接进入短视频",isOn:$directPortrait)
                    .accessibilityHint("保留普通详情、合集和稍后再看的播放顺序")
                PlayerAmbientSettings()
                OfficialVibrationSettings()
                Toggle("手势与预览的玻璃效果",isOn:$glassFeedback)
                    .accessibilityHint("需要开启外观中的液态玻璃，降低透明度时自动使用高对比背景")
                if custom {
                    if UIDevice.current.userInterfaceIdiom == .phone {
                        Toggle(isOn:$theaterButton) {
                            Text("显示影院模式按钮")
                            Text("只影响手机竖屏内嵌播放器。平板、横屏和键盘快捷键仍可切换。")
                        }.accessibilityIdentifier("show-phone-theater-button")
                        Picker("全屏方向",selection:$direction) {
                            ForEach(PhoneExpansion.allCases,id:\.rawValue) { Text($0.label).tag($0.rawValue) }
                        }
                        if PhoneExpansion.request(direction,phone:true,portraitAction:false) == .horizontal {
                            Toggle("自动横竖屏",isOn:$autoTurn)
                            if autoTurn {
                                Picker("旋转灵敏度",selection:$turnSensitivity) {
                                    ForEach(PlayerRotation.Sensitivity.allCases,id:\.rawValue) { preset in
                                        Text(preset.title).tag(preset.rawValue)
                                    }
                                }
                                Toggle("横屏保持",isOn:$holdLandscape)
                                Text("横放手机进入全屏。开启横屏保持后，竖起手机也会保留全屏，可点返回退出。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button("全屏更多菜单") { editMoreMenu = true }
                        .sheet(isPresented:$editMoreMenu) { FullscreenMenuEditor() }
                    NavigationLink("全屏顶部按钮") { PlayerHeaderSettings() }
                    Toggle("横屏全屏返回先显示评论",isOn:$commentsOnBack)
                        .accessibilityHint("再次返回时保留横屏并离开播放页。关闭评论请点叉号。")
                    Toggle("全屏显示上滑推荐入口",isOn:$drawerHint).disabled(!showRelated)
                    Toggle("缓存全屏底部上划打开播放列表",isOn:$offlineSwipeUp)
                        .accessibilityHint("播放控件隐藏后，在画面底部中央向上滑动。")
                    Picker("片尾下一条提示",selection:$nextPrompt) {
                        Text("关闭").tag(0)
                        Text("右上角提示").tag(1)
                        Text("右下角倒计时").tag(2)
                    }
                    Toggle("上滑进入精准时间轴",isOn:$fine)
                    Toggle("吸附章节与回到原点取消",isOn:$snap)
                    Toggle("相对当前位置拖动",isOn:$relative)
                    Toggle("高能进度条",isOn:$heat)
                    if heat {
                        Text("官方曲线不可用时，按分段弹幕统计热度，可能增加流量。离线时只读缓存。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("拖动时预览画面",isOn:$showShots)
                    if showShots { Toggle("连续缩略图",isOn:$filmstrip) }
                    PlayerChromeSettings()
                    Picker("自动隐藏控件",selection:$timeout) {
                        Text("默认").tag(0)
                        ForEach([8,15,30],id:\.self) { Text("\($0) 秒").tag($0) }
                        Text("从不").tag(-1)
                    }
                    collapsePicker("上滑折叠较高画面",tall:true)
                    collapsePicker("上滑折叠宽屏画面",tall:false)
                    Toggle("折叠时自动暂停",isOn:$pauseOnFold)
                        .disabled(collapseMode == 0)
                }
            } footer: {
                Text("关闭 BiliPai 控件后使用系统播放器。竖屏、方形和 4:3 等较高画面在播放时可上滑收成 16:9 预览。手动暂停后浏览简介或评论，可继续上滑收成播放栏。只有折叠引起的暂停才会在展开时恢复。切换标签和旋转屏幕不会自动暂停。预览图仅在联网播放时按需获取。")
            }
            Section {
                Toggle("记录播放问题",isOn:$recordIssues)
                    .accessibilityIdentifier("player-issue-log-toggle")
                QualityFailureSettings()
                Toggle("弱网降画质提示",isOn:$weakPrompt)
                    .accessibilityIdentifier("pai-weak-network-toggle")
            } footer: {
                Text("长时间或反复缓冲时提示切换到较低画质，点按后才切换。Wi-Fi 和移动网络分别根据你的选择调整提示频率。")
            }
            MiniPlaybackSettings()
            Section {
                Picker("播放结束时",selection:$completion) {
                    ForEach(CompletionChoice.displayOrder,id:\.rawValue) { choice in Text(choice.title).tag(choice.rawValue) }
                }
                if completion == 0 {
                    Toggle("自动续播分 P、合集和番剧",isOn:$parts)
                    Toggle("自动续播稍后再看和外部列表",isOn:$list)
                }
                if completion != 1 && completion != 3 {
                    Toggle("自动续播相关推荐",isOn:$related)
                    Toggle("仅在 Wi-Fi 下预载下一集",isOn:$prefetchVideo)
                        .accessibilityIdentifier("continuation-prefetch")
                    if prefetchVideo {
                        Text("剩余 25 秒时准备下一分 P、合集或队列视频。不会预载相关推荐。隐私模式、低电量或低数据模式下暂停。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: { Text("普通视频会优先播放手动加入的待播视频。关闭推荐续播不会影响待播队列。查看评论或设置播完暂停时会停止。") }
            Section {
                Toggle("显示视频笔记",isOn:$showVideoNotes)
                    .accessibilityIdentifier("playback-show-video-notes")
            } footer: {
                Text("在视频简介和全屏菜单显示笔记入口。关闭后保留已有笔记和书签，仍可从截图或总结主动创建草稿。")
            }
            Section {
                Toggle("视频详情自由跟手返回",isOn:$freeDragReturn)
            } footer: { Text("默认关闭。手机竖屏时，在播放画面下方左右拖动、从底部 64 点内上滑或在简介顶部下拉。接管后拖过短边 24% 或快速外甩可返回。章节、分 P、标签和评论输入优先。减少动态效果时停用。") }
            Section {
                Picker("章节进度条",selection:$position) {
                    Text("隐藏").tag(0); Text("底部").tag(1); Text("顶部").tag(2)
                }
                if custom && position != 0 {
                    Toggle("收起控件后常驻章节条",isOn:$persistentChapters)
                }
                Toggle("双指双击切章节",isOn:$twoFingerChapter)
                Toggle("大屏分栏显示详情",isOn:$side)
                if side {
                    Picker("评论栏宽度",selection:$tabletSideWidth) {
                        ForEach(LargeScreenDetailPolicy.Width.allCases,id:\.rawValue) { option in
                            Text(option.label).tag(option.rawValue)
                        }
                    }.accessibilityIdentifier("tablet-comment-width")
                    Picker("侧栏默认页面",selection:$tabletCommentsFirst) {
                        Text("相关推荐").tag(false)
                        Text("评论").tag(true)
                    }
                    Text("普通视频根据窗口大小调整分栏。接近方形的窗口会把简介和推荐放在播放器下方左侧，右侧显示评论。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } footer: { Text("有章节时可在右侧双指双击跳到下一章。左侧双指双击回到本章开头，开始 3 秒内则回到上一章。详情和全屏菜单也可以选章。") }
            Section {
                Picker("全屏画面比例",selection:$frame) {
                    ForEach(FrameMode.menu,id:\.rawValue) { value in
                        Text(value.title).tag(value.rawValue)
                    }
                }
                Toggle("记住全屏画面调整",isOn:$rememberFrame)
                if custom { Toggle("缩放时吸附铺满并显示倍率",isOn:$zoomBadge) }
            } footer: { Text("退出全屏后恢复自动适配。关闭记忆时，全屏菜单里的调整只用于当前视频及其分 P。全屏或播放竖向视频时，双指捏合缩放，放大后双指平移，轻点还原画面。单指仍可在全屏调整进度。") }
            if custom { WindowGestureSettings() }
            Section {
                Toggle("全屏单指滑动",isOn:$screenDrags)
                if screenDrags {
                    Toggle("全屏上下滑动切集",isOn:$switchEpisodes)
                    Picker("滑动一屏的进度",selection:$fixed) {
                        Text("随视频时长调整").tag(0)
                        ForEach([15,30,60,90,120,180,300],id:\.self) { n in Text("\(n) 秒").tag(n) }
                    }
                }
            } footer: {
                Text("中间横滑预览进度，松手跳转，滑入顶部两角取消。开启切集后，在中间上滑看下一集，下滑看上一集。优先切换分 P，再切换合集视频。左侧上下滑动调整画面明暗，右侧调整播放器音量。开启触觉反馈后，慢滑每 5% 轻振一次，滑到上下限时单独提示。")
            }
            Section {
                NavigationLink("播放倍速与默认速度") { RateSettings() }
                NavigationLink("倍速提示") { SpeedHintSettings() }
                Toggle("长按临时倍速",isOn:$holdToSpeed)
                if holdToSpeed {
                    Stepper(String(format:"长按速度  %g×",holdRate),value:$holdRate,in:1...8,step:0.05)
                    HoldRateEntry(value:$holdRate)
                    Picker("长按后滑动调速",selection:$slide) {
                        Text("关闭").tag(0); Text("分档调速").tag(1); Text("连续调速").tag(2)
                    }
                    Toggle("滑至顶部或底部锁速",isOn:$lock)
                    if lock { Toggle("锁定与解锁提示",isOn:$feedback) }
                }
            } footer: {
                if holdToSpeed,slide != 0 {
                    Text(lock ? "左右滑动调速，上下滑动保留给边缘锁速。" :
                         "向上或向右滑动加速，向下或向左滑动减速。每次长按只沿最先选定的方向调速。")
                }
                Text("半屏和全屏长按后松手恢复原速。开启锁速后，滑到上边缘或下边缘可保持倍速。在右半屏长按 1 秒后下滑可解除，也可以在全屏菜单中恢复。退出全屏或切集会解除锁速。")
            }
            Section {
                Picker("双指滑动调速",selection:$axis) {
                    Text("关闭").tag(0); Text("上下滑动").tag(1); Text("左右滑动").tag(2)
                }
                Toggle("双击两侧快退或快进",isOn:$doubleTap)
                if custom || doubleTap {
                    Picker("快退时长",selection:$backwardSeconds) {
                        Text("沿用原设置（\(PlayerTap.seconds(0,legacy:legacySeconds)) 秒）").tag(0)
                        ForEach(PlayerTap.choices,id:\.self) { Text("\($0) 秒").tag($0) }
                    }
                    Picker("快进时长",selection:$forwardSeconds) {
                        Text("沿用原设置（\(PlayerTap.seconds(0,legacy:legacySeconds)) 秒）").tag(0)
                        ForEach(PlayerTap.choices,id:\.self) { Text("\($0) 秒").tag($0) }
                    }
                }
                if custom && doubleTap { Toggle("快进后提示高能时刻或下一章",isOn:$suggest) }
                Toggle("鼠标滚轮控制",isOn:$pointer)
            } footer: { Text("自定义播放器双击可播放或暂停。开启两侧跳转后，播放时双击左侧或右侧 30% 区域可快退或快进。横屏或全屏且未放大时，双指向上或向右滑动加速，反向减速。滚轮上下调整播放器音量，左右滑动调整进度。直播不支持调速和跳转。") }
        }.navigationTitle("章节与播放手势")
    }
}

private struct HoldRateEntry:View {
    @Binding var value:Double
    @State private var input = ""
    @FocusState private var editing:Bool
    private var candidate:Float? { RateChoices.parseHold(input) }
    private func select(_ speed:Float) {
        value = Double((speed*100).rounded())/100
        input = ""
        editing = false
    }
    var body:some View {
        HStack {
            Menu("预设") {
                ForEach(RateChoices.holdPresets,id:\.self) { speed in
                    Button { select(speed) } label: {
                        let name = String(format:"%g×",speed)
                        if Float(value) == speed { Label(name,systemImage:"checkmark") }
                        else { Text(name) }
                    }
                }
            }.accessibilityLabel("长按倍速预设")
            TextField("自定义长按倍速",text:$input)
                .keyboardType(.decimalPad).focused($editing)
                .accessibilityHint("1 到 8 倍，最多两位小数")
            Button("应用") {
                if let candidate { select(candidate) }
            }.buttonStyle(.borderless).disabled(candidate == nil)
        }
        if !input.trimmed.isEmpty && candidate == nil {
            Text("请输入 1 到 8 之间的倍速，最多两位小数。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct SpeedHintSettings:View {
    @AppStorage(SpeedHint.styleKey) private var style = SpeedHint.Style.ring.rawValue
    @AppStorage(SpeedHint.hiddenKey) private var hidden = false
    @AppStorage(SpeedHint.scaleKey) private var scale = 1.0
    @AppStorage(SpeedHint.alphaKey) private var alpha = 0.5
    var body:some View {
        Form {
            Section {
                Toggle("隐藏倍速提示",isOn:$hidden)
            } footer: {
                Text("影响长按临时倍速和手动选择倍速的提示。双指调速和锁速提示单独显示。")
            }
            if !hidden {
                Section("提示外观") {
                    Picker("倍速提示样式",selection:$style) {
                        Text("圆环进度").tag(SpeedHint.Style.ring.rawValue)
                        Text("经典胶囊").tag(SpeedHint.Style.pill.rawValue)
                    }.pickerStyle(.segmented).accessibilityIdentifier("speed-hint-style")
                    PlayerFeedbackPill(value:.speed(2,temporary:true,lockable:false))
                        .frame(maxWidth:.infinity,minHeight:108)
                        .background(Color.indigo.gradient,in:RoundedRectangle(cornerRadius:14))
                    LabeledContent("大小",value:"\(Int((SpeedHint.scale(scale)*100).rounded()))%")
                    Slider(value:$scale,in:SpeedHint.sizes,step:0.05).accessibilityLabel("提示大小")
                    LabeledContent("背景不透明度",value:"\(Int((SpeedHint.alpha(alpha)*100).rounded()))%")
                    Slider(value:$alpha,in:SpeedHint.alphas,step:0.05).accessibilityLabel("背景不透明度")
                    Button("恢复默认外观") { style = SpeedHint.Style.ring.rawValue; scale = 1; alpha = 0.5 }
                }
            }
        }.navigationTitle("倍速提示")
    }
}

private struct RateSettings:View {
    @AppStorage(ListenOrderPolicy.rememberKey) private var saveAdjustments = true
    @AppStorage("rateOptions") private var saved = ""
    @AppStorage("initialRate") private var initial = 1.0
    @AppStorage("rememberRate") private var remember = false
    @State private var input = ""
    private var options:[Float] { RateChoices.options(saved) }
    private var added:Float? {
        guard let value = RateChoices.parse(input),!options.contains(value) else { return nil }
        return value
    }
    var body:some View {
        Form {
            Section {
                Picker("默认速度",selection:$initial) {
                    ForEach(options,id:\.self) { n in Text(String(format:"%g×",n)).tag(Double((n*100).rounded())/100) }
                }.disabled(remember)
                Toggle("新视频使用上次保存的倍速",isOn:$remember)
                Toggle("保存倍速和听视频顺序",isOn:$saveAdjustments)
            } footer: {
                Text(saveAdjustments
                     ? "手动选择的倍速会保存在本机。关闭第一项后，新视频仍使用默认速度。长按临时倍速不会写入记录。"
                     : "当前倍速和听视频顺序仅本次生效。新视频沿用之前保存的倍速或默认速度。")
            }
            Section("倍速菜单") {
                ForEach(options,id:\.self) { n in
                    HStack {
                        Text(String(format:"%g×",n)).monospacedDigit()
                        Spacer()
                        if n != 1 {
                            Button(role:.destructive) {
                                RateChoices.saveMenu(options.filter { $0 != n })
                            } label: { Image(systemName:"minus.circle").accessibilityLabel("移除此倍速") }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                HStack {
                    TextField("自定义倍速",text:$input).keyboardType(.decimalPad)
                    Button("添加") {
                        guard let added else { return }
                        RateChoices.saveMenu(options + [added])
                        input = ""
                    }.disabled(added == nil)
                }
                Text("支持 0.1 到 8 倍，最多两位小数。保留正常速度 1×。").font(.footnote).foregroundStyle(.secondary)
                Button("恢复上游默认倍速列表") {
                    RateChoices.saveMenu(Pai.speeds)
                }
            }
        }.navigationTitle("播放倍速")
    }
}


// PlayerFeedbackGlass, GestureLevelOverlay, VideoPlayerGestureFeedback (675).
// Render native material without copying video frames or installing interactive overlays.
private struct PlayerMaterial<S:Shape>: ViewModifier {
    let shape:S
    let tint:Double?
    @AppStorage("glass") private var glass = true
    @AppStorage("playerGlass") private var playerGlass = true
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder func body(content:Content) -> some View {
        if glass && playerGlass && !opaque && contrast != .increased {
            content.glassEffect(.regular.tint(.black.opacity(tint ?? 0.56)),in:shape)
                .overlay { shape.stroke(.white.opacity(0.16),lineWidth:0.65) }
        } else {
            content.background(.black.opacity(opaque || contrast == .increased ? 1 : (tint ?? 0.8)),in:shape)
        }
    }
}

extension View {
    func playerMaterial(_ shape:some Shape,tint:Double? = nil) -> some View {
        modifier(PlayerMaterial(shape:shape,tint:tint))
    }
}

// AnimatedBlurredSpeedText. The incoming and outgoing numbers always share
// one geometry. A newer gesture sample retires the previous animation.
private struct SpeedRollingLayer:ViewModifier,Animatable {
    var fraction:Double
    let incoming:Bool
    let direction:Double
    var animatableData:Double {
        get { fraction }
        set { fraction = newValue }
    }
    func body(content:Content) -> some View {
        let p = min(1,max(0,fraction))
        let distance = incoming ? 1-p : -p
        let opacity = incoming ? (p-0.06)/0.78 : 1-1.35*p
        let size = incoming ? min(1.07,max(0.86,0.88+0.12*fraction)) : 1-0.14*p
        content.scaleEffect(CGFloat(size))
            .offset(y:CGFloat(direction * 11 * distance)).opacity(min(1,max(0,opacity)))
            .blur(radius:CGFloat(5.5 * abs(distance)))
    }
}

private struct SpeedReadout:View {
    let speed:Float
    let style:SpeedHint.Style
    let glass:Bool
    let reduced:Bool
    @State private var previous:Float?
    @State private var direction = 1.0
    @State private var fraction = 1.0
    @State private var revision = 0
    @ViewBuilder private func number(_ value:Float) -> some View {
        Text(verbatim:SpeedHint.label(value,style:style)).lineLimit(1).minimumScaleFactor(0.72)
    }
    var body:some View {
        Group {
            if reduced {
                number(speed)
            } else if glass {
                number(speed).contentTransition(.numericText(value:Double(speed)))
                    .animation(.easeOut(duration:0.095),value:speed)
            } else {
                ZStack {
                    if let previous {
                        number(previous)
                            .modifier(SpeedRollingLayer(fraction:fraction,incoming:false,direction:direction))
                    }
                    number(speed)
                        .modifier(SpeedRollingLayer(fraction:previous == nil ? 1 : fraction,incoming:true,direction:direction))
                }.onChange(of:speed) { old,next in
                    revision &+= 1
                    let ticket = revision
                    previous = old
                    direction = next >= old ? 1 : -1
                    fraction = 0
                    let animation:Animation = LongPressSlide.anchor(next)
                        ? .interpolatingSpring(stiffness:540,damping:34.4)
                        : .timingCurve(0.4,0,0.2,1,duration:0.155)
                    withAnimation(animation,completionCriteria:.removed) { fraction = 1 } completion: {
                        if revision == ticket { previous = nil }
                    }
                }.onDisappear { revision &+= 1; previous = nil; fraction = 1 }
            }
        }.monospacedDigit()
    }
}

private struct SpeedBadge:View {
    let speed:Float
    let temporary,locked,sliding,glass,reduced:Bool
    let scale,alpha:Double
    @AppStorage(SpeedHint.styleKey) private var stored = SpeedHint.Style.ring.rawValue
    @ScaledMetric(relativeTo:.caption) private var typeScale:CGFloat = 1
    private var style:SpeedHint.Style { SpeedHint.style(stored) }
    private var slow:Bool { speed < 0.99 }
    private var status:String {
        if locked { return "已锁定" }
        if !temporary { return "倍速" }
        return slow ? "慢速播放" : "加速播放"
    }
    private var tint:Color {
        if locked { return .accentColor }
        if slow { return Color(red:125.0/255,green:211.0/255,blue:252.0/255) }
        return style == .ring ? .white : .accentColor
    }
    private var number:some View {
        SpeedReadout(speed:speed,style:style,glass:glass,reduced:reduced)
    }
    private var ring:some View {
        let fontFactor = max(1,min(typeScale,1.3))
        let size = CGFloat(48*scale)*fontFactor
        let line = CGFloat(2.6*scale)
        let small = SpeedHint.label(speed,style:.ring).count >= 5
        let arc = CGFloat(SpeedHint.sweep(speed))
        return ZStack {
            Circle().stroke(.white.opacity(sliding ? 0.24 : 0.16),lineWidth:line)
                .padding(line/2+1.5)
            Circle().trim(from:0,to:arc).stroke(tint,style:StrokeStyle(lineWidth:line,lineCap:.round))
                .rotationEffect(.degrees(-90)).padding(line/2+1.5)
                .animation(reduced ? nil : .interpolatingSpring(stiffness:540,damping:38.1),value:arc)
            VStack(spacing:1) {
                number.font(.system(size:CGFloat((small ? 11.5 : 13.5)*scale)*fontFactor,weight:.semibold))
                if locked { Image(systemName:"lock.fill").font(.system(size:CGFloat(10*scale))).foregroundStyle(tint) }
            }.padding(.horizontal,line+2)
        }
        .frame(width:size,height:size)
        .playerMaterial(Circle(),tint:min(0.90,max(0.42,alpha*1.18)))
        .scaleEffect(sliding && !reduced ? 1.07 : 1)
        .animation(reduced ? nil : .interpolatingSpring(stiffness:480,damping:34.2),value:sliding)
    }
    private var pill:some View {
        HStack(spacing:6) {
            Image(systemName:locked ? "lock.fill" : (!temporary ? "speedometer" : slow ? "backward.fill" : "forward.fill"))
                .foregroundStyle(tint)
            Text(status).foregroundStyle(.white.opacity(0.88)).lineLimit(1).minimumScaleFactor(0.75)
            number.fontWeight(.semibold)
        }.font(.subheadline.weight(.medium))
            .padding(.horizontal,10).padding(.vertical,6)
            .playerMaterial(Capsule(),tint:SpeedHint.tint(alpha)).scaleEffect(CGFloat(scale))
    }
    var body:some View {
        Group {
            if style == .ring { ring } else { pill }
        }
        .foregroundStyle(.white)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(status).accessibilityValue(String(format:"%g 倍",speed))
        .accessibilityIdentifier("player-gesture-feedback")
        .allowsHitTesting(false)
    }
}

// Only display a hint for a real long press. Its settings preview and the
// separate lock offer never consume the device's one-time introduction.
private struct SpeedSlideCaption:View {
    let speed:Float
    let lockable:Bool
    let mode:Int
    let reduced:Bool
    @AppStorage(SpeedHint.scaleKey) private var scale = 1.0
    @AppStorage(SpeedHint.alphaKey) private var alpha = 0.5
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @State private var attempted = false
    @State private var visible = false
    var body:some View {
        let factor = CGFloat(min(1.3,SpeedHint.scale(scale)))
        VStack(spacing:0) {
            if visible {
                Text(SpeedHint.slideCaption(lockable:lockable))
                    .font(.system(size:11*factor,weight:.medium)).foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .padding(.horizontal,8*factor).padding(.vertical,3*factor)
                    .background(.black.opacity(opaque ? 1 : min(0.56,max(0.28,SpeedHint.alpha(alpha)*0.72))),in:.capsule)
                    .padding(.top,6*factor).transition(reduced ? .identity : .opacity)
                    .accessibilityIdentifier("speed-slide-introduction")
            }
        }.animation(reduced ? nil : .easeOut(duration:visible ? 0.16 : 0.22),value:visible)
        .task(id:speed) {
            guard !Task.isCancelled else { return }
            if !attempted {
                attempted = true
                visible = SpeedHint.consumeSlideHint(temporary:true,locked:false,mode:mode)
            }
            guard visible else { return }
            do { try await Task.sleep(for:.milliseconds(SpeedHint.slideHintMilliseconds)) } catch { return }
            if !Task.isCancelled { visible = false }
        }
    }
}

struct PlayerFeedbackPill:View {
    let value:PlayerFeedback
    var locked = false
    @AppStorage(SpeedHint.scaleKey) private var speedScale = 1.0
    @AppStorage(SpeedHint.alphaKey) private var speedAlpha = 0.5
    @AppStorage("glass") private var glass = true
    @AppStorage("playerGlass") private var playerGlass = true
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    @State private var previousTime:TimeInterval = 0
    @State private var displayed:Double?
    @State private var digits = ""

    private func render(_ current:PlayerFeedback) {
        let now = ProcessInfo.processInfo.systemUptime
        let target = current.number
        guard displayed != target || digits != current.text else { return }
        let seconds = PlayerFeedback.rollDuration(previous:displayed ?? 0,current:target ?? 0,
            elapsed:now-previousTime,step:current.meter == nil ? 0.1 : 1,
            reduced:reduce || steady || displayed == nil || target == nil)
        previousTime = now
        withAnimation(seconds > 0 ? .easeOut(duration:seconds) : nil) {
            displayed = target
            digits = current.text
        }
    }
    private var glassLevel:Bool {
        glass && playerGlass && !opaque && contrast != .increased
    }
    private var accent:Color {
        value.brightnessMeter ? Color(red:1,green:214.0/255,blue:10.0/255) :
            Color(red:85.0/255,green:185.0/255,blue:1)
    }
    private func ruler(_ level:Double) -> some View {
        let needle = accent
        return Canvas { context,size in
            let center = size.width/2
            for index in 0...PlayerGestureLevel.last {
                guard let tick = PlayerGestureLevel.tick(index,level:level),tick.alpha > 0.01 else { continue }
                let x = center + CGFloat(tick.offset)*max(1,center-1.75)
                let width = CGFloat(tick.width)
                let height = max(width+1.5,size.height*CGFloat(tick.height))
                let rect = CGRect(x:x-width/2,y:size.height-height,width:width,height:height)
                context.fill(Path(roundedRect:rect,cornerRadius:width/2),with:.color(.white.opacity(tick.alpha)))
            }
            let pointer = CGRect(x:center-1.2,y:0,width:2.4,height:size.height)
            context.fill(Path(roundedRect:pointer,cornerRadius:1.2),with:.color(needle))
        }.frame(width:86,height:14).clipped().accessibilityHidden(true)
    }
    @ViewBuilder private func meter(_ level:Double) -> some View {
        if glassLevel {
            ruler(level)
        } else {
            VStack(alignment:.leading,spacing:4) {
                Text(value.label).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Capsule().fill(.white.opacity(0.22))
                    .overlay(alignment:.leading) {
                        Capsule().fill(accent.gradient).frame(width:86 * CGFloat(level))
                    }.frame(width:86,height:5)
            }
            .accessibilityHidden(true)
        }
    }
    var body:some View {
        if case .speed(let rate,let temporary,_,let sliding) = value {
            SpeedBadge(speed:rate,temporary:temporary,locked:locked,sliding:sliding && temporary && !locked,
                       glass:glassLevel,reduced:reduce || steady,scale:SpeedHint.scale(speedScale),
                       alpha:SpeedHint.alpha(speedAlpha))
        } else { ordinary }
    }
    private var ordinary:some View {
        HStack(spacing:10) {
            Image(systemName:value.icon).font(.body.weight(.semibold))
                .frame(minWidth:24).fixedSize()
                .contentTransition(.symbolEffect(.replace))
            if let progress = value.meter {
                ViewThatFits(in:.horizontal) {
                    meter(progress)
                    Color.clear.frame(width:0,height:0)
                }
            } else if !value.compactSpeed {
                Text(value.label).font(.subheadline.weight(.medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            if value.number != nil {
                Text(digits.isEmpty ? value.text : digits)
                    .contentTransition(.numericText(value:displayed ?? 0))
                    .font(.body.weight(.semibold).monospacedDigit()).lineLimit(1)
                    .minimumScaleFactor(0.72).layoutPriority(1)
            }
        }
        .padding(.horizontal,18).padding(.vertical,6).frame(minHeight:46)
        .foregroundStyle(.white)
        .playerMaterial(Capsule())
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(value.label).accessibilityValue(value.text)
        .accessibilityIdentifier("player-gesture-feedback")
        .allowsHitTesting(false)
        .onChange(of:value,initial:true) { render(value) }
    }
}

// PlayerSpeedLockZones / resolveLongPressSpeedLockZoneVisualPolicy. These
// guides belong to the video edges, independent of the moving speed badge.
private struct SpeedLockEdges:View {
    let engine:Transport
    @AppStorage("holdLock") private var enabled = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("reduceMotion") private var steady = false
    private var visible:Bool {
        enabled && engine.heldRate.pressing && !engine.heldRate.locked && !engine.controlsLocked &&
            engine.ready && !engine.audioOnly && !engine.live && !engine.requestingPicture &&
            !engine.inPictureInPicture && !engine.dlna.active && !engine.usingProjection &&
            engine.storyPrompt == nil && engine.error == nil
    }
    private func marker(top:Bool,width:CGFloat) -> some View {
        LinearGradient(colors:[Color.accentColor.opacity(0.24),.clear],
                       startPoint:top ? .top : .bottom,endPoint:top ? .bottom : .top)
            .frame(height:16)
            .overlay(alignment:top ? .top : .bottom) {
                Capsule().fill(Color.accentColor.opacity(0.68)).frame(width:width*0.22,height:4)
            }
    }
    var body:some View {
        GeometryReader { bounds in
            if visible {
                VStack(spacing:0) {
                    marker(top:true,width:bounds.size.width)
                    Spacer(minLength:0)
                    marker(top:false,width:bounds.size.width)
                }
                .transition(.opacity)
            }
        }
        .animation(reduced || steady ? nil : .easeOut(duration:0.16),value:visible)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PlayerFeedbackLayer:View {
    let engine:Transport
    @AppStorage("holdSlide") private var slide = 1
    @Environment(\.scenePhase) private var phase
    @AppStorage(SpeedHint.hiddenKey) private var hidden = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false
    var body:some View {
        if let hint = engine.feedback, !engine.controlsLocked, engine.storyPrompt == nil, engine.error == nil,
           hint.visible(hidden:hidden,picture:engine.inPictureInPicture) {
            VStack(spacing:0) {
                PlayerFeedbackPill(value:hint,locked:engine.heldRate.locked)
                if case .speed(let rate,true,let lockable,_) = hint,phase == .active,slide != 0,
                   engine.heldRate.pressing,!engine.heldRate.locked {
                    SpeedSlideCaption(speed:rate,lockable:lockable,mode:slide,reduced:reduce || steady)
                }
            }
            .padding(.horizontal,12)
            .transition(reduce || steady ? .identity : .opacity)
            .allowsHitTesting(false)
        }
    }
}

// AVKit keeps contentOverlayView with the video when it changes presentation.
// Layout of these non-interactive views is independent of the inline detail page.
extension Transport {
    var chapterChrome:BulletChrome {
        BulletChrome().reserving(top:reservedChapterHeight(.top),bottom:reservedChapterHeight(.bottom))
    }
    var canvasChrome:BulletChrome {
        bulletChrome.reserving(top:reservedChapterHeight(.top),bottom:reservedChapterHeight(.bottom))
    }
    var customLoadingMessage:String? {
        guard error == nil else { return nil }
        if seekWaiting && !requestingPicture && !checkingMP4 { return "正在定位播放位置" }
        return PlayerSurfacePolicy.loadingMessage(recovery:recoveryMessage,busy:busy,buffering:buffering,
            requestingPicture:requestingPicture,checkingMP4:checkingMP4,waitingForFrame:waitingForFrame,playing:playing)
    }
}

// Keep the visibility of our full-screen tools with their actual owner.
// A detached AVKit content view can briefly outlive the presentation.
@MainActor @Observable private final class NativeChapterControls {
    var visible = true
    var attached = false
}

private struct NativeChapterOverlay:View {
    let engine:Transport
    let tools:NativeChapterControls
    @AppStorage("chapterPosition") private var position = 1
    @AppStorage(ChapterBar.persistentKey) private var persistent = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.layoutDirection) private var direction
    @Environment(\.dynamicTypeSize) private var type
    private var available:Bool {
        tools.attached && phase == .active && !type.isAccessibilitySize &&
            engine.inFullScreen && engine.customScreen == nil && engine.ready && !engine.busy &&
            engine.error == nil && !engine.portraitPager && !engine.live && !engine.audioOnly &&
            !engine.dlna.active && !engine.dlna.busy && !engine.usingProjection &&
            !engine.player.isExternalPlaybackActive && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.storySwitching && engine.storyPrompt == nil && !engine.bulletScrubbing &&
            engine.dragPreview == nil && engine.surfaceDuration.isFinite && engine.surfaceDuration > 0 &&
            (engine.controlsLocked || (engine.playing && !engine.buffering))
    }
    var body:some View {
        if persistent,available,!engine.chapters.isEmpty {
            GeometryReader { proxy in
                let size = proxy.size
                let safe = proxy.safeAreaInsets
                let rtl = direction == .rightToLeft
                if let edge = ChapterBar.persistent(position,enabled:persistent,chapters:true,
                       full:true,landscape:size.width > size.height,controls:tools.visible,
                       locked:engine.controlsLocked,composing:engine.selectedBullet != nil,
                       occupied:engine.feedback != nil || engine.weakOffer != nil || engine.recoveryMessage != nil),
                   let placement = ChapterBar.NativePlacement(size:size,edge:edge,top:safe.top,bottom:safe.bottom,
                        left:rtl ? safe.trailing : safe.leading,right:rtl ? safe.leading : safe.trailing) {
                    // The AVKit content overlay stays passive. The owning
                    // presenter routes an eligible tap to the chapter sheet.
                    ChapterStripe(engine:engine,segments:engine.chapters,persistent:edge,nativePlacement:placement)
                        .frame(width:placement.hit.width,height:placement.hit.height)
                        .position(x:placement.hit.midX,y:placement.hit.midY)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

@MainActor final class NativeChapterTouch {
    private weak var layer:UIView?
    private weak var window:UIWindow?
    private let press:ChapterBar.NativePress
    init?(_ touch:UITouch,in layer:UIView,engine:Transport) {
        let point = touch.location(in:layer)
        guard let window = layer.window,window === touch.window,engine.inFullScreen,
              engine.customScreen == nil,!engine.controlsLocked,!engine.captionSeekPending,
              let bar = engine.chapterReservation,
              bar.nativeHit(point,key:engine.source?.key,size:layer.bounds.size) else { return nil }
        self.layer = layer
        self.window = window
        press = .init(bar:bar,windowFrame:layer.convert(layer.bounds,to:window),point:point,seek:engine.seekRevision)
    }
    func released(_ gesture:UITapGestureRecognizer,engine:Transport) -> Bool {
        guard let window,let layer,window === layer.window,window === gesture.view?.window,
              window.windowScene?.activationState == .foregroundActive,
              engine.inFullScreen,engine.customScreen == nil,!engine.controlsLocked,!engine.bulletScrubbing,
              !engine.captionSeekPending,!engine.heldRate.pressing,engine.dragPreview == nil,
              !engine.inPictureInPicture,!engine.requestingPicture,!engine.usingProjection,
              !engine.player.isExternalPlaybackActive,engine.selectedBullet == nil else { return false }
        return press.accepts(gesture.location(in:layer),bar:engine.chapterReservation,
                             frame:layer.convert(layer.bounds,to:window),size:layer.bounds.size,
                             key:engine.source?.key,seek:engine.seekRevision)
    }
}

private struct PlaybackLayers:View {
    let engine:Transport
    let placement:CaptionPlacementTouch
    let captionControls,captionComments:Bool
    let nativeFeedback:Bool
    let chapterControls:NativeChapterControls
    let host:BulletHostState
    let liveSource:LiveBulletSource?
    let hdr:PlayerHDRHost
    @State private var hasBounds = false
    @Environment(\.accessibilityReduceMotion) private var reduceEntryMotion
    @AppStorage("reduceMotion") private var steadyEntry = false
    private var coverAnimation:Animation? {
        guard engine.firstFrame else { return nil }
        let ms = DetailEntryWork.fadeMS(automatic:engine.automaticEntry,
            reduced:reduceEntryMotion || steadyEntry,failed:engine.error != nil)
        return ms == 0 ? nil : .easeOut(duration:Double(ms)/1000)
    }
    #if DEBUG && targetEnvironment(simulator)
    private static var layerTrace = ""
    private func traceLine(_ mode:BulletHostState.Work) -> String {
        let top = Int(engine.bulletChrome.top.rounded())
        let bottom = Int(engine.bulletChrome.bottom.rounded())
        return "\(mode.rawValue) covered \(host.covered ? 1 : 0) return \(host.returning ? 1 : 0) frame \(engine.firstFrame ? 1 : 0) top \(top) bottom \(bottom)"
    }
    private func record(_ event:String) {
        guard ProcessInfo.processInfo.arguments.contains("--surface-check") else { return }
        let line = "Bullet host pid \(ProcessInfo.processInfo.processIdentifier) " + event + "\n"
        guard !Self.layerTrace.hasSuffix(line) else { return }
        Self.layerTrace += line
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bullet-host.txt")
        try? Self.layerTrace.write(to:url,atomically:true,encoding:.utf8)
    }
    #endif
    @AppStorage("danmaku") private var danmaku = true
    var body:some View {
        ZStack {
            PlayerAmbientGlow(engine:engine,host:host)
                .allowsHitTesting(false).accessibilityHidden(true)
            if engine.padShade > 0,engine.inFullScreen,!engine.inPictureInPicture,!engine.usingProjection {
                Color.black.opacity(engine.padShade).allowsHitTesting(false).accessibilityHidden(true)
            }
            if engine.waitingForFrame {
                ZStack {
                    Color.black
                    if let poster = engine.source?.cover ?? engine.entryPoster,!poster.isEmpty,!engine.offline {
                        Cover(poster).opacity(0.65)
                    }
                    if nativeFeedback,!engine.busy,!engine.buffering,engine.playing,
                       engine.recoveryMessage == nil,!engine.checkingMP4,!engine.requestingPicture {
                        PlayerLoadingIndicator(engine:engine,label:"正在等待首帧")
                    }
                }
                .transition(.opacity)
            }
            if nativeFeedback,engine.inFullScreen,engine.error == nil,engine.renewalControl == nil {
                if let hint = engine.recoveryMessage {
                    HStack {
                        ProgressView().tint(.white)
                        Text(hint).font(.footnote).foregroundStyle(.white)
                    }.padding(12).background(.black.opacity(0.78),in:.capsule)
                } else if engine.busy || engine.checkingMP4 {
                    ProgressView().tint(.white).padding(12).background(.black.opacity(0.7),in:.circle)
                }
            }
            if let liveSource,engine.live,hasBounds,engine.firstFrame,engine.ready,engine.error == nil,
               !host.covered,!host.background,!host.removing,!engine.inPictureInPicture,!engine.requestingPicture,
               !engine.audioOnly,!engine.dlna.active,!engine.usingProjection,!engine.player.isExternalPlaybackActive {
                LiveBulletDisplay(source:liveSource,engine:engine).id(liveSource.scope)
            }
            if danmaku && !engine.portraitClean && !engine.bullets.isEmpty {
                let work = host.work(visible:hasBounds,firstFrame:engine.firstFrame,
                                     playing:engine.playing,buffering:engine.buffering,
                                     picture:engine.inPictureInPicture,audio:engine.audioOnly)
                DanmakuRenderView(engine:engine,work:work)
                    .colorMultiply(Color(.sRGB,red:hdr.brightness,green:hdr.brightness,blue:hdr.brightness,opacity:1))
                    .opacity(work == .hidden || engine.bulletScrubbing ? 0 : 1)
                #if DEBUG && targetEnvironment(simulator)
                .onChange(of:traceLine(work),initial:true) { _,line in record(line) }
                #endif
            }
            if engine.subtitles.mode != .off,hasBounds,!host.covered,!host.background,!host.removing,
               !engine.audioOnly,!engine.inPictureInPicture,!engine.dlna.active {
                CaptionPlaybackClock(engine:engine) { seconds in
                    CaptionOverlay(session:engine.subtitles,clock:seconds,seek:engine.seekRevision,
                        placement:placement,fullScreen:engine.inFullScreen,portrait:engine.portraitPager,
                        portraitControls:captionControls,portraitComments:captionComments,chrome:engine.bulletChrome,
                        reservedTop:engine.reservedChapterHeight(.top),reservedBottom:engine.reservedChapterHeight(.bottom))
                }
            }
            if nativeFeedback,!host.covered,!host.background,!host.returning {
                NativeChapterOverlay(engine:engine,tools:chapterControls)
            }
            if !host.covered,!host.background,!host.returning { SpeedLockEdges(engine:engine) }
            if nativeFeedback { PlayerFeedbackLayer(engine:engine) }
        }
        .onGeometryChange(for:Bool.self) { proxy in
            proxy.size.width > 1 && proxy.size.height > 1
        } action: { hasBounds = $0 }
        .animation(coverAnimation,value:engine.firstFrame)
        .allowsHitTesting(false)
    }
}

// Use one rectangle for layout and AVKit hit testing. Leave the native
// transport, scrubber, dismiss gestures and all blank space untouched.
private extension SpeedLockGuide.Action {
    func area(in rect:CGRect) -> CGRect {
        let size:CGSize
        switch self {
        case .offer: size = CGSize(width:300,height:100)
        case .hide: size = CGSize(width:110,height:44)
        case .unlock: size = CGSize(width:176,height:44)
        }
        let w = min(size.width,max(0,rect.width-24))
        let h = min(size.height,max(0,rect.height-8))
        let y = rect.minY + min(62,max(0,(rect.height-h)/2))
        let x:CGFloat
        if case .hide = self { x = rect.maxX-w-12 } else { x = rect.midX-w/2 }
        return CGRect(x:x,y:y,width:w,height:h)
    }
}

struct SpeedGuideLayer:View {
    let engine:Transport
    @AppStorage(SpeedHint.scaleKey) private var scale = 1.0
    @AppStorage(SpeedHint.alphaKey) private var alpha = 0.5
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduce
    @AppStorage("reduceMotion") private var steady = false

    @ViewBuilder private func control(_ action:SpeedLockGuide.Action) -> some View {
        switch action {
        case .offer:
            VStack(spacing:2) {
                Text("需要长按锁定倍速吗？")
                    .font(.system(size:CGFloat(14*SpeedHint.scale(scale)),weight:.medium))
                    .lineLimit(1).minimumScaleFactor(0.65)
                HStack(spacing:8) {
                    Button { engine.chooseSpeedGuide(action,enable:true) } label: {
                        Text("开启锁定").frame(maxWidth:.infinity,minHeight:44).contentShape(.rect)
                    }.accessibilityIdentifier("speed-lock-enable")
                    Button { engine.chooseSpeedGuide(action) } label: {
                        Text("不再提示").frame(maxWidth:.infinity,minHeight:44).contentShape(.rect)
                    }.accessibilityIdentifier("speed-lock-dismiss")
                }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6)
            }.padding(.horizontal,CGFloat(12*SpeedHint.scale(scale)))
        case .hide:
            Button { engine.chooseSpeedGuide(action) } label: {
                Label("关闭提示",systemImage:"xmark.circle.fill")
                    .frame(maxWidth:.infinity,minHeight:44).contentShape(.rect)
            }.accessibilityLabel("关闭本次倍速提示").accessibilityIdentifier("speed-press-hide")
        case .unlock:
            Button { engine.chooseSpeedGuide(action) } label: {
                Label(String(format:"%g× · 解除锁速",engine.rate),systemImage:"lock.open.fill")
                    .frame(maxWidth:.infinity,minHeight:44).contentShape(.rect)
            }.accessibilityIdentifier("speed-bangumi-unlock")
        }
    }
    var body:some View {
        if let action = engine.speedGuideAction {
            GeometryReader { proxy in
                let box = action.area(in:CGRect(origin:.zero,size:proxy.size))
                let background = opaque || contrast == .increased ? 1.0 : 0.62*SpeedHint.alpha(alpha)
                control(action)
                    .buttonStyle(.plain).font(.footnote.weight(.medium)).lineLimit(1)
                    .foregroundStyle(.white).shadow(color:.black.opacity(0.85),radius:2,y:1)
                    .frame(width:box.width,height:box.height)
                    .background(.black.opacity(background),in:.rect(cornerRadius:16))
                    .position(x:box.midX,y:box.midY)
            }
            .transition(reduce || steady ? .identity : .opacity)
        }
    }
}

// A second finger on the optional close button must not start zoom,
// abandon a long press, or register a double tap in the AVKit host.
@MainActor func isSpeedGuideTouch(_ touch:UITouch) -> Bool {
    var node = touch.view
    while let view = node {
        if let box = view as? BranchSurface {
            return box.engine?.speedGuideAction != nil || box.engine?.renewalControl != nil
        }
        node = view.superview
    }
    return false
}

// AVKit's passive content overlay cannot host buttons.
private final class BranchSurface:UIView {
    weak var engine:Transport?
    override func point(inside point:CGPoint,with event:UIEvent?) -> Bool {
        guard let engine else { return false }
        if engine.error != nil || engine.renewalControl != nil {
            // Leave the edges, AVKit's close button and scrubber available.
            return Self.failureArea(bounds).contains(point)
        }
        if let action = engine.speedGuideAction { return action.area(in:bounds).contains(point) }
        guard engine.controlsLocked || (engine.ready && engine.storyPrompt != nil) else { return false }
        return super.point(inside:point,with:event)
    }
    static func failureArea(_ rect:CGRect) -> CGRect {
        let w = min(370,max(0,rect.width-32))
        let h = min(182,max(0,rect.height-96))
        return CGRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h)
    }
}
private struct ScreenUnlock:View {
    let engine:Transport
    @AppStorage("playerControlsTimeout") private var timeout = 0
    @State private var visible = true
    @State private var touch = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    var body:some View {
        ZStack(alignment:.leading) {
            Color.black.opacity(0.001).ignoresSafeArea().contentShape(.rect)
                .onTapGesture { visible = true; touch += 1 }
                .accessibilityHidden(true)
            if visible || voiceOver || !engine.surfacePlaying || engine.surfaceBuffering {
                Button { engine.lockControls(false) } label: {
                    Label("解锁",systemImage:"lock.fill").font(.callout.weight(.semibold))
                        .foregroundStyle(.white).padding(.horizontal,14).frame(minHeight:44)
                        .background(.black.opacity(0.75),in:.capsule)
                }.buttonStyle(.plain).padding(.leading,24)
                    .accessibilityIdentifier("full-screen-unlock")
            }
        }
        .accessibilityAction(.escape) { engine.lockControls(false) }
        .task(id:touch) {
            // A paused picture, including the end frame, must keep an obvious
            // way out. VoiceOver always has access to the button.
            guard let delay = PlayerSurfacePolicy.controlDelay(timeout,defaultSeconds:3) else { return }
            do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            visible = false
        }
    }
}
private struct FullScreenChoices:View {
    let engine:Transport
    var body:some View {
        if let error = engine.error {
            GeometryReader { geo in
                let area = BranchSurface.failureArea(CGRect(origin:.zero,size:geo.size))
                PlaybackFailureNotice(engine:engine,message:error,link:engine.source?.link)
                    .frame(width:area.width,height:area.height)
                    .position(x:area.midX,y:area.midY)
            }.ignoresSafeArea()
        } else if let control = engine.renewalControl,let hint = engine.recoveryMessage {
            GeometryReader { geo in
                let area = BranchSurface.failureArea(CGRect(origin:.zero,size:geo.size))
                PlaybackRenewalNotice(engine:engine,control:control,hint:hint)
                    .frame(width:area.width,height:area.height)
                    .position(x:area.midX,y:area.midY)
            }.ignoresSafeArea()
        } else if let question = engine.storyPrompt, engine.ready {
            BranchOverlay(engine:engine,question:question).id(question.id)
        } else if engine.controlsLocked {
            ScreenUnlock(engine:engine)
        } else {
            SpeedGuideLayer(engine:engine).ignoresSafeArea()
        }
    }
}

// The ordinary tap still waits for the double-tap recognizer to fail. A drag,
// second finger, double tap or system cancellation must release its candidate.
// The display layer ignores touches. Claim only the two painted controls
// and require a matching receiver, media revision and button on lift.
@MainActor private final class PlayerHotTap:UITapGestureRecognizer {
    var captions:((UIView) -> CaptionPlacementPolicy.Hit?)?
    private weak var canvasWindow:UIWindow?
    private var canvasFrame:CGRect = .zero
    private weak var player:Transport?
    private weak var map:BulletHitMap?
    private weak var layer:UIView?
    private var pressed:BulletHitMap.HotPress?
    var origin:CGPoint? { pressed?.origin }
    private var seek:UInt = 0
    func capture(_ touch:UITouch,in layer:UIView,engine:Transport) -> Bool {
        let map = engine.bulletHits
        guard engine.chapterChrome.canvas(layer.bounds.size).contains(touch.location(in:layer)),
              let hit = map.captureHot(touch.location(in:layer),at:engine.bulletMediaTime,
                                       revision:engine.bullets.revision,size:layer.bounds.size) else { return false }
        guard let window = layer.window,touch.window === window,
              window.windowScene?.activationState == .foregroundActive,
              hit.accepts(hit.origin,captions:captions?(layer)) else { return false }
        canvasWindow = window
        canvasFrame = layer.convert(layer.bounds,to:window)
        self.player = engine
        self.layer = layer
        self.map = map
        pressed = hit
        seek = engine.seekRevision
        return true
    }
    func cancelCapture() {
        canvasWindow = nil
        player = nil
        layer = nil
        map = nil
        pressed = nil
    }
    private func current(_ layer:UIView) -> Bool {
        guard let canvasWindow,layer.window === canvasWindow,view?.window === canvasWindow,
              canvasWindow.windowScene?.activationState == .foregroundActive else { return false }
        return layer.convert(layer.bounds,to:canvasWindow) == canvasFrame
    }
    private func track(_ touches:Set<UITouch>,event:UIEvent) {
        guard let layer,current(layer),let player,let pressed,let map,map === player.bulletHits,
              touches.count == 1,let finger = touches.first,layer.window != nil,
              finger.window === layer.window,seek == player.seekRevision,!player.bulletScrubbing,
              !player.captionSeekPending else { cancelCapture(); return }
        let cover = captions?(layer)
        for sample in event.coalescedTouches(for:finger) ?? [finger] {
            if !pressed.accepts(sample.location(in:layer),captions:cover) { cancelCapture(); return }
        }
        if !pressed.accepts(finger.location(in:layer),captions:cover) { cancelCapture() }
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        track(touches,event:event)
        super.touchesMoved(touches,with:event)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        track(touches,event:event)
        super.touchesEnded(touches,with:event)
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        cancelCapture()
        super.touchesCancelled(touches,with:event)
    }
    func selection(in layer:UIView,engine:Transport) -> BulletSelection? {
        guard self.layer === layer,player === engine,let map,map === engine.bulletHits,let pressed,seek == engine.seekRevision,
              current(layer),!engine.bulletScrubbing,!engine.captionSeekPending,
              pressed.accepts(location(in:layer),captions:captions?(layer)),
              engine.chapterChrome.canvas(layer.bounds.size).contains(pressed.origin),
              engine.chapterChrome.canvas(layer.bounds.size).contains(location(in:layer)),
              map.confirmHot(pressed,location(in:layer),at:engine.bulletMediaTime,
                             revision:engine.bullets.revision,size:layer.bounds.size) else { return nil }
        return BulletSelection(id:UUID(),row:pressed.item.row,hot:pressed.item.action)
    }
    override func reset() {
        cancelCapture()
        super.reset()
    }
}
// DanmakuActionToolbar uses the touch-down X and the frozen row, both in
// window coordinates. Install controls on the interactive gesture host.
// AVKit's content overlay is only a drawing surface.
@MainActor private final class CanvasBulletToolbar:UIControl,UIGestureRecognizerDelegate {
    private lazy var outside = UITapGestureRecognizer(target:self,action:#selector(tappedOutside))
    @objc private func tappedOutside() { close() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { close() }
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
        guard gestureRecognizer === outside,let target = touch.view else { return false }
        return target !== self && !target.isDescendant(of:self)
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer) -> Bool {
        gestureRecognizer === outside
    }
    enum Action {
        case like(Bool),copy,report,recall,jump(Int),more
        var label:String {
            switch self {
            case .like(let liked): return liked ? "取消点赞" : "点赞"
            case .copy:return "复制弹幕"
            case .report:return "举报弹幕"
            case .recall:return "撤回弹幕"
            case .jump(let seconds):return "跳转到 " + Format.clock(seconds)
            case .more:return "弹幕详情"
            }
        }
        var icon:String {
            switch self {
            case .like(let liked):return liked ? "hand.thumbsup.fill" : "hand.thumbsup"
            case .copy:return "doc.on.doc"
            case .report:return "flag"
            case .recall:return "arrow.uturn.backward"
            case .jump:return "clock.arrow.circlepath"
            case .more:return "ellipsis"
            }
        }
    }
    private var current:(() -> Bool)?
    private var completion:((Action?) -> Void)?
    private var observation:Task<Void,Never>?

    func close(_ action:Action? = nil) {
        guard let callback = completion else { return }
        let accepted = action != nil && current?() == true
        outside.view?.removeGestureRecognizer(outside)
        completion = nil
        current = nil
        observation?.cancel()
        observation = nil
        removeFromSuperview()
        callback(accepted ? action : nil)
    }

    func attach(to host:UIView,window:UIWindow,visible:CGRect,placement:DanmakuToolbarPlacement,
                actions:[Action],valid:@escaping () -> Bool,finish:@escaping (Action?) -> Void) {
        current = valid
        completion = finish
        frame = host.convert(visible,from:window)
        backgroundColor = .clear
        isAccessibilityElement = false
        accessibilityIdentifier = "danmaku-action-toolbar"
        addAction(UIAction { [weak self] _ in self?.close() },for:.touchUpInside)
        host.addSubview(self)
        outside.cancelsTouchesInView = false
        outside.delaysTouchesEnded = false
        outside.delegate = self
        window.addGestureRecognizer(outside)
        let bubble = UIView(frame:convert(placement.frame,from:window))
        bubble.isUserInteractionEnabled = false
        let border = UIBezierPath(roundedRect:placement.body,cornerRadius:placement.radius)
        let arrow = UIBezierPath()
        arrow.move(to:placement.left)
        arrow.addLine(to:placement.tip)
        arrow.addLine(to:placement.right)
        arrow.close()
        border.append(arrow)
        let shape = CAShapeLayer()
        shape.path = border.cgPath
        shape.fillColor = UIColor(white:0.09,alpha:0.96).cgColor
        shape.shadowPath = border.cgPath
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.32
        shape.shadowOffset = CGSize(width:0,height:2)
        shape.shadowRadius = 5
        bubble.layer.addSublayer(shape)
        addSubview(bubble)
        let strip = UIStackView(frame:placement.body.offsetBy(dx:bubble.frame.minX,dy:bubble.frame.minY))
        strip.axis = .horizontal
        strip.distribution = .fillEqually
        addSubview(strip)
        for action in actions {
            let button = UIButton(type:.system)
            button.setImage(UIImage(systemName:action.icon),for:.normal)
            button.accessibilityLabel = action.label
            button.tintColor = .white
            if case .like(true) = action { button.tintColor = .systemPink }
            button.addAction(UIAction { [weak self] _ in self?.close(action) },for:.touchUpInside)
            strip.addArrangedSubview(button)
        }
        if !UIAccessibility.isReduceMotionEnabled {
            bubble.alpha = 0
            strip.alpha = 0
            UIView.animate(withDuration:0.14) { bubble.alpha = 1; strip.alpha = 1 }
        }
        // A paused video need not issue any draws. Observe while presented
        // even then, and always re-check synchronously on button release.
        observation = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
                guard let self else { return }
                if self.window == nil || self.current?() != true { self.close(); return }
            }
        }
    }
}

@MainActor private final class PlayerBulletTap:UITapGestureRecognizer {
    var captions:((UIView) -> CaptionPlacementPolicy.Hit?)?
    private weak var canvasWindow:UIWindow?
    private var canvasFrame:CGRect = .zero
    private weak var hits:BulletHitMap?
    private var pending:UUID?
    private weak var surface:UIView?
    private weak var player:Transport?
    private var rowPress:DanmakuInteractionPolicy.RowPress?
    private(set) var claimed = false
    var origin:CGPoint? { rowPress?.point ?? pressed?.origin }
    private var pressed:BulletHitMap.Press?
    private var sourceKey:String?
    private var seek:UInt = 0
    private var releasedAction:BulletHitMap.Action?
    func capture(_ touch:UITouch,layer:UIView,engine:Transport,allowButton:Bool) {
        cancelCapture()
        guard let window = layer.window,touch.window === window,!engine.captionSeekPending,
              window.windowScene?.activationState == .foregroundActive else { return }
        let point = touch.location(in:layer)
        guard engine.chapterChrome.canvas(layer.bounds.size).contains(point),
              captions?(layer)?.covers(point) != true else { return }
        canvasWindow = window
        canvasFrame = layer.convert(layer.bounds,to:window)
        hits = engine.bulletHits
        surface = layer
        player = engine
        sourceKey = engine.source?.key
        seek = engine.seekRevision
        if allowButton,let press = hits?.captureButton(point,at:engine.bulletMediaTime,
                revision:engine.bullets.revision,size:layer.bounds.size,captions:captions?(layer)) {
            pressed = press
            claimed = true
            return
        }
        pending = hits?.capture(point,at:engine.bulletTime,revision:engine.bullets.revision,
                                size:layer.bounds.size,overlayTime:engine.bulletMediaTime)
        if pending != nil {
            rowPress = .init(point:point,began:touch.timestamp,size:layer.bounds.size,seek:seek)
            claimed = true
        }
    }
    private func current(_ layer:UIView,_ engine:Transport) -> Bool {
        guard let canvasWindow,layer.window === canvasWindow,canvasWindow.windowScene?.activationState == .foregroundActive,
              canvasFrame == layer.convert(layer.bounds,to:canvasWindow),!engine.bulletScrubbing,
              let origin,engine.chapterChrome.canvas(layer.bounds.size).contains(origin) else { return false }
        return surface === layer && player === engine && sourceKey != nil && sourceKey == engine.source?.key &&
            hits === engine.bulletHits && seek == engine.seekRevision && !engine.captionSeekPending &&
            layer.window != nil && layer.window === view?.window
    }
    private func track(_ touches:Set<UITouch>,event:UIEvent) {
        guard claimed else { return }
        guard let layer = surface,let player,current(layer,player),touches.count == 1,let touch = touches.first,
              !player.bulletScrubbing,touch.window === layer.window else { cancelCapture(); return }
        let cover = captions?(layer)
        func accepts(_ sample:UITouch) -> Bool {
            let point = sample.location(in:layer)
            if let rowPress {
                return cover?.covers(rowPress.point) != true && cover?.covers(point) != true &&
                    rowPress.accepts(point,at:sample.timestamp,size:layer.bounds.size,seek:player.seekRevision)
            }
            return pressed?.accepts(point,captions:cover) == true
        }
        // UIKit may batch a short drag with its return to the origin.
        guard accepts(touch),(event.coalescedTouches(for:touch) ?? []).allSatisfy({ accepts($0) })
        else { cancelCapture(); return }
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        track(touches,event:event)
        super.touchesMoved(touches,with:event)
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        cancelCapture()
        super.touchesCancelled(touches,with:event)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        track(touches,event:event)
        if let pressed,let layer = surface,let engine = player,let touch = touches.first {
            let point = touch.location(in:layer)
            releasedAction = hits?.confirmButton(pressed,point:point,at:engine.bulletMediaTime,revision:engine.bullets.revision,
                size:layer.bounds.size,duration:engine.duration,captions:captions?(layer))
        }
        super.touchesEnded(touches,with:event)
    }
    func buttonDestination(layer:UIView,engine:Transport) -> BulletHitMap.Action? {
        guard let pressed,let releasedAction,let hits,current(layer,engine),
              pressed.accepts(pressed.origin,captions:captions?(layer)),
              engine.duration.isFinite,engine.duration > 0,
              hits.currentButton(pressed,revision:engine.bullets.revision,size:layer.bounds.size,
                                 media:engine.bulletMediaTime,captions:captions?(layer)) else { return nil }
        if case .seek(let seconds) = releasedAction,seconds >= engine.duration { return nil }
        return releasedAction
    }
    func confirm(layer:UIView,engine:Transport) -> BulletSelection? {
        guard let id = pending,let hits,current(layer,engine),
              let row = hits.confirm(id,revision:engine.bullets.revision,size:layer.bounds.size,
                                     media:engine.bulletMediaTime,captions:captions?(layer)) else { return nil }
        pending = nil
        return BulletSelection(id:id,row:row,hits:hits)
    }
    func cancelCapture() {
        canvasWindow = nil
        surface = nil
        player = nil
        sourceKey = nil
        rowPress = nil
        pressed = nil
        releasedAction = nil
        if let pending { hits?.release(pending) }
        pending = nil
    }
    override func reset() {
        cancelCapture()
        claimed = false
        super.reset()
    }
}

// AVKit owns taps on its controls. Observe a direct touch only after a
// visible canvas item has claimed it, and resolve the hit before the system
// double-tap delay can move the text or replace its underlying button.
@MainActor private final class NativeCanvasTap:UITapGestureRecognizer {
    var captions:((UIView) -> CaptionPlacementPolicy.Hit?)?
    private enum Hit {
        case row(UUID)
        case hot(BulletHitMap.HotPress)
        case button(BulletHitMap.Press)
    }
    enum Target {
        case bullet(BulletSelection)
        case button(BulletHitMap.Action,FullscreenBulletPool.CanvasPress)
    }
    private weak var map:BulletHitMap?
    private weak var layer:UIView?
    private weak var engine:Transport?
    private weak var canvasWindow:UIWindow?
    private var canvasFrame:CGRect?
    private var press:FullscreenBulletPool.CanvasPress?
    var origin:CGPoint? { press?.point }
    private var hit:Hit?
    private var released = false
    private var action:BulletHitMap.Action?
    private var beganAt:TimeInterval = 0

    func capture(_ touch:UITouch,in layer:UIView,engine:Transport,hot:Bool,rows:Bool,buttons:Bool) -> Bool {
        discard()
        let point = touch.location(in:layer)
        guard touch.window === layer.window,let window = layer.window,
              window.windowScene?.activationState == .foregroundActive,!engine.bulletScrubbing,
              !engine.captionSeekPending,captions?(layer)?.covers(point) != true,
              engine.chapterChrome.canvas(layer.bounds.size).contains(point),
              let origin = FullscreenBulletPool.CanvasPress(visit:engine.nativeToolVisit,page:engine.poolPage,
                    seek:engine.seekRevision,size:layer.bounds.size,point:point) else { return false }
        let map = engine.bulletHits
        let revision = origin.page.revision
        if hot,let found = map.captureHot(point,at:engine.bulletMediaTime,revision:revision,size:origin.size) {
            hit = .hot(found)
        } else if buttons,let found = map.captureButton(point,at:engine.bulletMediaTime,revision:revision,
                                                        size:origin.size,captions:captions?(layer)) {
            hit = .button(found)
        } else if rows,let id = map.capture(point,at:engine.bulletTime,revision:revision,size:origin.size,
                                             overlayTime:engine.bulletMediaTime) {
            hit = .row(id)
        } else { return false }
        self.layer = layer
        self.engine = engine
        self.map = map
        self.canvasWindow = window
        canvasFrame = layer.convert(layer.bounds,to:window)
        press = origin
        beganAt = touch.timestamp
        return true
    }
    private func matches(_ press:FullscreenBulletPool.CanvasPress,layer:UIView,engine:Transport) -> Bool {
        guard let canvasWindow,canvasFrame == layer.convert(layer.bounds,to:canvasWindow) else { return false }
        return self.layer === layer && self.engine === engine && map === engine.bulletHits &&
            !engine.captionSeekPending && engine.chapterChrome.canvas(layer.bounds.size).contains(press.point) &&
            layer.window === canvasWindow && view?.window === canvasWindow &&
            canvasWindow.windowScene?.activationState == .foregroundActive &&
            press.current(visit:engine.nativeToolVisit,page:engine.poolPage,seek:engine.seekRevision,size:layer.bounds.size)
    }
    private func tracks(_ touches:Set<UITouch>,event:UIEvent) -> Bool {
        guard let layer,let engine,let press,let hit,touches.count == 1,let touch = touches.first,
              !engine.bulletScrubbing,touch.window === canvasWindow,matches(press,layer:layer,engine:engine) else { return false }
        let cover = captions?(layer)
        func accepts(_ sample:UITouch) -> Bool {
            let point = sample.location(in:layer)
            guard sample.timestamp >= beganAt,sample.timestamp-beganAt < 0.42,
                  engine.chapterChrome.canvas(layer.bounds.size).contains(point) else { return false }
            switch hit {
            case .row:
                let down = DanmakuInteractionPolicy.RowPress(point:press.point,began:beganAt,size:press.size,seek:press.seek)
                return cover?.covers(press.point) != true && cover?.covers(point) != true &&
                    down.accepts(point,at:sample.timestamp,size:layer.bounds.size,seek:engine.seekRevision)
            case .button(let item):return item.accepts(point,captions:cover)
            case .hot(let item):return item.accepts(point,captions:cover)
            }
        }
        return accepts(touch) && (event.coalescedTouches(for:touch) ?? []).allSatisfy { accepts($0) }
    }
    override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent) {
        if !tracks(touches,event:event) { discard() }
        super.touchesMoved(touches,with:event)
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) {
        discard()
        super.touchesCancelled(touches,with:event)
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) {
        if tracks(touches,event:event),let press,let hit,let layer,let engine,let map,let touch = touches.first {
            let point = touch.location(in:layer)
            switch hit {
            case .row:released = true
            case .hot(let item):
                released = map.confirmHot(item,point,at:engine.bulletMediaTime,revision:press.page.revision,size:press.size)
            case .button(let item):
                action = map.confirmButton(item,point:point,at:engine.bulletMediaTime,revision:press.page.revision,
                                           size:press.size,duration:engine.duration,captions:captions?(layer))
                released = action != nil
            }
        }
        if !released { discard() }
        super.touchesEnded(touches,with:event)
    }
    func confirm(in layer:UIView,engine:Transport,hot:Bool,rows:Bool,buttons:Bool) -> Target? {
        defer { discard() }
        guard released,let hit,let map,let press,matches(press,layer:layer,engine:engine) else { return nil }
        switch hit {
        case .row(let id):
            guard rows,let row = map.confirm(id,revision:press.page.revision,size:press.size,
                                             media:engine.bulletMediaTime,captions:captions?(layer)) else { return nil }
            self.hit = nil // the selection now owns the frozen row
            return .bullet(.init(id:id,row:row,hits:map,pool:press.page,native:press.visit))
        case .hot(let item):
            guard hot,item.accepts(item.origin,captions:captions?(layer)),
                  map.confirmHot(item,item.origin,at:engine.bulletMediaTime,
                                     revision:press.page.revision,size:press.size) else { return nil }
            return .bullet(.init(id:UUID(),row:item.item.row,pool:press.page,hot:item.item.action,native:press.visit))
        case .button(let item):
            guard buttons,let action,item.accepts(item.origin,captions:captions?(layer)),
                  map.currentButton(item,revision:press.page.revision,size:press.size,
                                    media:engine.bulletMediaTime,captions:captions?(layer)) else { return nil }
            if case .seek(let seconds) = action,seconds >= engine.duration { return nil }
            return .button(action,press)
        }
    }
    func discard() {
        if case .row(let id) = hit { map?.release(id) }
        hit = nil
        press = nil
        engine = nil
        layer = nil
        map = nil
        canvasWindow = nil
        canvasFrame = nil
        action = nil
        released = false
    }
    override func reset() {
        discard()
        super.reset()
    }
}

// Bind both taps and both touches to the first contact. Capturing an ID
// in gestureRecognizerShouldBegin would be too late for discrete recognizers.
@MainActor private final class ChapterSurfaceTap:UITapGestureRecognizer {
    weak var owner:Transport?
    private(set) var visit:ChapterSurfaceVisit?
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        if visit == nil,let owner { visit = ChapterSurfaceVisit(owner) }
        super.touchesBegan(touches,with:event)
    }
    override func reset() {
        visit = nil
        super.reset()
    }
}

struct NativePlayer: UIViewControllerRepresentable {
    let engine: Transport
    let landscape: Bool
    @AppStorage("speedGesture") private var axis = 0
    @AppStorage("pointerControl") private var pointer = false
    // Capture the observed reference when the enclosing SwiftUI body is
    // evaluated so AVKit is rebound when recovery replaces a failed player.
    private var exitSelection = PlaybackExitSelection()
    private var automaticPicture:Bool { engine.automaticPicture(exitSelection.value) }
    private let activePlayer:AVPlayer
    // Observe settings changes even when the player's identity is stable.
    private let enhancementRevision:UInt
    private let custom: Bool
    private let expanded: Bool
    private let portraitAction:Bool
    @AppStorage("danmaku") private var hdrBullets = true
    private let liveSource:LiveBulletSource?
    private let bulletHost:BulletHostState
    private let askBas:((BasNavigation) -> Void)?
    private let basInput:Bool
    private let inlineSpeed:Bool?
    private let portraitInput:Bool
    private let portraitControls:Bool
    private let portraitComments:Bool
    private let portraitClean:Bool
    private let portraitManipulating:((Bool) -> Void)?
    private let windowSwipe:PlayerWindowSwipe?
    private let windowMove:((PlayerWindowSwipe.Hint?,Bool) -> Void)?
    @AppStorage("phoneExpansion") private var direction = 0
    init(engine:Transport,landscape:Bool,custom:Bool = false,expanded:Bool = false,portraitAction:Bool = false,
         liveSource:LiveBulletSource? = nil,bulletHost:BulletHostState = BulletHostState(),windowSwipe:PlayerWindowSwipe? = nil,
         windowMove:((PlayerWindowSwipe.Hint?,Bool) -> Void)? = nil,inlineSpeed:Bool? = nil,basInput:Bool = false,
         portraitInput:Bool = true,portraitControls:Bool = true,portraitClean:Bool = false,portraitComments:Bool = false,
         portraitManipulating:((Bool) -> Void)? = nil,
         askBas:((BasNavigation) -> Void)? = nil) {
        self.portraitInput = portraitInput
        self.portraitControls = portraitControls
        self.portraitComments = portraitComments
        self.portraitClean = portraitClean
        self.portraitManipulating = portraitManipulating
        self.askBas = askBas
        self.basInput = basInput
        self.inlineSpeed = inlineSpeed
        self.windowSwipe = windowSwipe
        self.windowMove = windowMove
        self.liveSource = liveSource
        self.bulletHost = bulletHost
        self.portraitAction = portraitAction
        self.custom = custom
        self.expanded = expanded
        self.engine = engine
        self.landscape = landscape
        self.activePlayer = engine.player
        self.enhancementRevision = engine.enhancement.generation
    }
    func makeCoordinator() -> Coordinator { Coordinator(engine) }
    func makeUIViewController(context:Context) -> UIViewController {
        let native = AVPlayerViewController()
        native.showsPlaybackControls = !custom
        native.player = activePlayer
        native.updatesNowPlayingInfoCenter = false
        native.allowsPictureInPicturePlayback = engine.nativePictureAvailable
        native.canStartPictureInPictureAutomaticallyFromInline = automaticPicture
        native.videoGravity = .resizeAspect
        native.delegate = context.coordinator
        let viewport = custom ? PlayerViewport(native) : nil
        viewport?.owner = engine
        context.coordinator.install(native,viewport:viewport,inline:inlineSpeed != nil || (custom && engine.portraitPager))
        if let viewport {
            viewport.enhancementHost.update(native,engine:engine)
            return viewport
        }
        return native
    }
    private static func native(_ container:UIViewController) -> AVPlayerViewController? {
        if let viewport = container as? PlayerViewport { return viewport.native }
        return container as? AVPlayerViewController
    }
    func updateUIViewController(_ container:UIViewController,context:Context) {
        guard let controller = Self.native(container) else { return }
        context.coordinator.askBas = askBas
        context.coordinator.basInput = basInput
        let pager = custom && engine.portraitPager
        context.coordinator.setPortraitInput(pager && portraitInput,controls:portraitControls,clean:portraitClean,activity:portraitManipulating)
        context.coordinator.updateInlineSpeed(pager ? portraitInput : inlineSpeed == true)
        guard engine.ownsDisplay(controller) else { return }
        if !engine.inPictureInPicture { controller.allowsPictureInPicturePlayback = engine.nativePictureAvailable }
        controller.canStartPictureInPictureAutomaticallyFromInline = !engine.requestingPicture && automaticPicture
        if controller.player !== activePlayer {
            controller.player = activePlayer
            (container as? PlayerViewport)?.refreshPlacement()
        }
        (container as? PlayerViewport)?.enhancementHost.update(controller,engine:engine)
        context.coordinator.updateLayers(landscape:landscape,host:bulletHost,liveSource:liveSource,
            controls:pager && portraitControls && !portraitClean,comments:pager && portraitComments)
        let chrome = engine.bulletChrome
        let controls = pager ? portraitControls && !portraitClean : custom && (chrome.top > 0 || chrome.bottom > 0)
        let overlays = hdrBullets && !engine.bullets.isEmpty && !portraitClean && !engine.portraitClean
        context.coordinator.hdr.bind(controller,controls:controls,bullets:overlays,
            eligible:!bulletHost.covered && !bulletHost.background && !engine.inPictureInPicture &&
                !engine.requestingPicture && !engine.live && !engine.audioOnly && !engine.dlna.active &&
                !engine.usingProjection && !activePlayer.isExternalPlaybackActive)
        context.coordinator.axis = axis
        context.coordinator.pointer = pointer
        context.coordinator.windowSwipe = custom ? windowSwipe : nil
        context.coordinator.windowMove = custom ? windowMove : nil
        if custom { context.coordinator.setExpanded(expanded,direction:direction,portrait:portraitAction) }
        context.coordinator.updateGestureOwnership()
    }

    static func dismantleUIViewController(_ container:UIViewController,coordinator:Coordinator) {
        guard let controller = native(container) else { return }
        (container as? PlayerViewport)?.enhancementHost.stop()
        if !coordinator.engine.inPictureInPicture { controller.delegate = nil }
        coordinator.uninstall()
        coordinator.engine.unbindDisplay(controller)
        if !coordinator.engine.inPictureInPicture { controller.player = nil }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate, @preconcurrency AVPlayerViewControllerDelegate {
        let engine:Transport
        var axis = 0 {
            didSet { if axis != oldValue { resetPair() } }
        }
        var pointer = false
        private var landscape = false
        let hdr = PlayerHDRHost()
        private var bulletHost = BulletHostState()
        private var captionControls = false
        private var captionComments = false
        private let placement = CaptionPlacementTouch()
        private let captionPan = UIPanGestureRecognizer()
        private var liveSource:LiveBulletSource?
        func updateLayers(landscape:Bool,host:BulletHostState,liveSource:LiveBulletSource?,controls:Bool,comments:Bool) {
            guard self.landscape != landscape || bulletHost != host || self.liveSource != liveSource ||
                  captionControls != controls || captionComments != comments else { return }
            self.liveSource = liveSource
            captionControls = controls
            captionComments = comments
            self.landscape = landscape
            bulletHost = host
            layers?.configuration = layerConfiguration()
        }
        private var full:Bool { engine.inFullScreen }
        // AVKit can move its content overlay to a different controller when
        // entering full screen. Use standalone content views so that UIKit
        // never has to reparent a child controller during the transition.
        private var layers:(UIView & UIContentView)?
        private let chapterControls = NativeChapterControls()
        private func layerConfiguration() -> some UIContentConfiguration {
            let playback = engine
            let native = tap.view == nil
            let state = bulletHost
            let source = liveSource
            let presentation = hdr
            let chapters = chapterControls
            let placement = self.placement,controls = captionControls,comments = captionComments
            return UIHostingConfiguration {
                PlaybackLayers(engine:playback,placement:placement,captionControls:controls,captionComments:comments,
                    nativeFeedback:native,chapterControls:chapters,host:state,liveSource:source,hdr:presentation)
            }
                .margins(.all,0)
        }
        private var surface:BranchSurface?
        private var tools:FullscreenTools?
        private var lastDistance:CGFloat = 0
        private weak var controller:AVPlayerViewController?
        private let wheel = UIPanGestureRecognizer()
        // The vertical pager owns one-finger vertical motion. Its controls are
        // siblings of this viewport, never children of the transformed video.
        private var portraitInput = false
        private var portraitControls = true
        private var portraitClean = false
        private var portraitReporting = false
        private var portraitManipulating:((Bool) -> Void)?
        private var portraitKey:String?
        private var portraitTapVisit:ChapterSurfaceVisit?
        private let portraitPan = UIPanGestureRecognizer()
        private var portraitDown:ChapterSurfaceVisit?
        private var portraitAnchor:(visit:ChapterSurfaceVisit,start:Double,duration:Double,size:CGSize,scrub:UUID?)?
        private var portraitSecond:Double = 0
        private var portraitTick:TimeInterval = 0
        private let ticks = UISelectionFeedbackGenerator()

        // Native video, custom playback and the pager share this recognizer.
        // Revalidate the screen, subtitle owner and player on every movement.
        private var captionOwner:CaptionPlacementPolicy.Owner? {
            guard !CaptionPlacementPolicy.locked(),!UIAccessibility.isVoiceOverRunning,!engine.captionSeekPending,
                  let layer = layers,let owner = placement.hit?.owner,
                  layer.window?.windowScene?.activationState == .foregroundActive,
                  !bulletHost.covered,!bulletHost.background,!bulletHost.returning,
                  engine.ownsDisplay(controller),controller?.player === engine.player,engine.source != nil,
                  engine.ready,!engine.busy,!engine.live,!engine.audioOnly,engine.error == nil,
                  !engine.usingProjection,!engine.player.isExternalPlaybackActive,
                  !engine.inPictureInPicture,!engine.requestingPicture,!engine.controlsLocked,
                  !engine.dlna.active,!engine.dlna.busy,!engine.storySwitching,engine.storyPrompt == nil,
                  engine.selectedBullet == nil,engine.dragPreview == nil,!engine.heldRate.pressing,
                  pair == nil,inlinePress == nil,portraitAnchor == nil,!contacts.multiple,
                  !engine.portraitPager || canTouchPortrait else { return nil }
            let subtitles = engine.subtitles
            guard owner.accepts(session:subtitles.identity,size:layer.bounds.size,
                portrait:engine.portraitPager,full:engine.inFullScreen,mode:subtitles.mode.rawValue,
                primary:subtitles.primary?.id,secondary:subtitles.secondary?.id,
                timing:subtitles.placementTiming(seek:engine.seekRevision)) else { return nil }
            return owner
        }
        private func currentLines(in layer:UIView) -> CaptionPlacementPolicy.Hit? {
            guard let hit = placement.hit else { return nil }
            let subtitles = engine.subtitles
            guard hit.owner.matches(session:subtitles.identity,size:layer.bounds.size,
                portrait:engine.portraitPager,full:engine.inFullScreen,mode:subtitles.mode.rawValue,
                primary:subtitles.primary?.id,secondary:subtitles.secondary?.id,
                timing:subtitles.placementTiming(seek:engine.seekRevision)) else { return nil }
            return hit
        }
        private func subtitleCovers(_ touch:UITouch) -> Bool {
            guard let layer = layers,touch.window === layer.window else { return false }
            return currentLines(in:layer)?.covers(touch.location(in:layer)) == true
        }
        // UIKit may defer a single tap until the double-tap deadline. A cue
        // that appeared in the meantime can cover the original row or button.
        private func exposed(_ gesture:UITapGestureRecognizer,origin:CGPoint?,in layer:UIView) -> Bool {
            guard let origin,!engine.captionSeekPending,layer.window != nil,layer.window === gesture.view?.window else {
                return false
            }
            guard let hit = currentLines(in:layer) else { return true }
            return !hit.covers(origin) && !hit.covers(gesture.location(in:layer))
        }
        // BasDanmakuOverlay owns a button from DOWN, including when a
        // later move cancels the click. Do not turn that gesture into a
        // seek, volume change, window swipe or hold-to-speed operation.
        private func reservesPlayerDrag(_ touch:UITouch) -> Bool {
            if captionAt(touch) != nil { return true }
            guard let layer = layers,let window = layer.window,window === touch.window,
                  window.windowScene?.activationState == .foregroundActive,
                  !engine.captionSeekPending,!engine.bulletScrubbing,
                  !bulletHost.covered,!bulletHost.background,!bulletHost.returning else { return false }
            let point = touch.location(in:layer)
            let cover = currentLines(in:layer)
            guard cover?.covers(point) != true else { return false }
            let map = engine.bulletHits
            let media = engine.bulletMediaTime,revision = engine.bullets.revision,size = layer.bounds.size
            let native = viewport == nil && full
            if native && !nativeCanvas { return false }
            if canTapHot,map.captureHot(point,at:media,revision:revision,size:size) != nil { return true }
            guard canSelectBullet,native ? nativeButtons : canSeekButton else { return false }
            return map.captureButton(point,at:media,revision:revision,size:size,captions:cover) != nil
        }
        private func captionAt(_ touch:UITouch) -> CaptionPlacementPolicy.Owner? {
            guard let layer = layers,touch.window === layer.window,let owner = captionOwner,
                  placement.hit?.contains(touch.location(in:layer)) == true else { return nil }
            return owner
        }
        @objc private func moveCaption(_ gesture:UIPanGestureRecognizer) {
            defer { portraitActivity() }
            guard let layer = layers,gesture.numberOfTouches <= 1,
                  gesture.state == .began || gesture.state == .changed || gesture.state == .ended else {
                placement.cancel()
                return
            }
            placement.move(gesture.translation(in:layer).y,owner:captionOwner,commit:gesture.state == .ended)
        }
        private var canTouchPortrait:Bool {
            guard engine.portraitPager,portraitInput,engine.ready,!engine.busy,engine.error == nil,
                  !engine.live,!engine.audioOnly,!engine.storySwitching,engine.storyPrompt == nil,
                  !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
                  !engine.dlna.active,!engine.dlna.busy,!engine.player.isExternalPlaybackActive,
                  engine.ownsDisplay(controller),controller?.player === engine.player,
                  let key = engine.source?.key,key == portraitKey,!UIAccessibility.isVoiceOverRunning,
                  viewport?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return false }
            return true
        }
        private func portraitActivity() {
            guard engine.portraitPager else { return }
            let busy = portraitInput && (portraitAnchor != nil || inlinePress != nil || pair != nil || placement.dragging)
            guard portraitReporting != busy else { return }
            portraitReporting = busy
            portraitManipulating?(busy)
        }
        func setPortraitInput(_ enabled:Bool,controls:Bool,clean:Bool,activity:((Bool) -> Void)?) {
            guard engine.portraitPager else { return }
            let key = engine.source?.key
            let reset = (portraitInput && !enabled) || portraitKey != key
            portraitInput = enabled
            portraitControls = controls
            portraitClean = clean
            portraitManipulating = activity
            portraitKey = key
            if reset {
                placement.cancel()
                portraitTapVisit = nil
                portraitDown = nil
                endPortraitPan()
                stopInlineHold()
                if pair != nil { endPair(at:0,cancelled:true) }
                tap.cancelCapture()
                // Cancel the recognizer as well as its preview, so a gesture
                // begun on a departing page cannot finish on the next page.
                for gesture in [portraitPan,contacts,inlineHold,twice,tap] as [UIGestureRecognizer] {
                    gesture.isEnabled = false
                    gesture.isEnabled = true
                }
                portraitActivity()
            }
        }
        private func endPortraitPan() {
            let previous = portraitAnchor
            portraitAnchor = nil
            if let previous {
                if let token = previous.scrub,engine.ownsBulletScrub(token) {
                    engine.endBulletScrub(token)
                    if engine.ownsDisplay(controller) { engine.showFeedback(nil) }
                } else if previous.scrub == nil,previous.visit.current(engine),engine.ownsDisplay(controller) {
                    engine.dragPreview = nil
                    engine.showFeedback(nil)
                }
            }
            portraitActivity()
        }
        private var haptics:Bool {
            UserDefaults.standard.object(forKey:OfficialVibration.master) as? Bool != false
        }
        @objc private func movePortraitPan(_ gesture:UIPanGestureRecognizer) {
            guard gesture.state == .began || gesture.state == .changed || gesture.state == .ended,
                  canTouchPortrait,engine.surfaceSeekable,let view = gesture.view,
                  !contacts.multiple,pair == nil,inlinePress == nil,!engine.heldRate.pressing,
                  let visit = portraitDown,visit.current(engine) else { endPortraitPan(); return }
            let now = ProcessInfo.processInfo.systemUptime
            let size = view.bounds.size
            if gesture.state == .began {
                guard engine.clock.isFinite else { return }
                let start = min(engine.duration,max(0,engine.clock))
                portraitAnchor = (visit,start,engine.duration,size,visit.session == nil ? engine.beginBulletScrub() : nil)
                portraitSecond = floor(start)
                portraitTick = now
                if haptics { ticks.selectionChanged() }
                tap.cancelCapture()
                portraitActivity()
            }
            guard let anchor = portraitAnchor,anchor.visit == visit,anchor.size == size,
                  anchor.scrub.map({ engine.ownsBulletScrub($0) }) ?? (visit.session != nil),
                  anchor.duration == engine.duration,
                  let target = ScreenDrag.target(start:anchor.start,duration:anchor.duration,
                    dx:Double(gesture.translation(in:view).x),width:Double(size.width),
                    fixed:UserDefaults.standard.integer(forKey:"fixedSwipeSeconds")),
                  let seconds = Int(exactly:floor(target)),let duration = Int(exactly:floor(anchor.duration))
            else { endPortraitPan(); return }
            if gesture.state == .ended {
                defer { endPortraitPan() }
                if visit.current(engine),ScreenDrag.commit(start:anchor.start,target:target) {
                    engine.showFeedback(nil)
                    engine.surfaceSeek(target,session:visit.session)
                }
                return
            }
            if floor(target) != portraitSecond {
                portraitSecond = floor(target)
                if haptics,now-portraitTick >= 0.060 {
                    ticks.selectionChanged()
                    portraitTick = now
                }
            }
            engine.dragPreview = target
            engine.showFeedback(.message(Format.clock(seconds) + " / " + Format.clock(duration),"clock"),seconds:nil)
        }
        private var contactVisit:ChapterSurfaceVisit?
        private var remoteSwipe:(visit:ChapterSurfaceVisit,anchor:Double,duration:Double)?
        private var wheelVisit:ChapterSurfaceVisit?
        private var wheelAnchor:Double = 0
        private var contactSurface:PlayerGestureVisit?
        private var chapterVisit:PlayerGestureVisit?
        private var chapterRows:[Chapter] = []
        private func swipe(_ mode:ScreenDrag,state:UIGestureRecognizer.State,point:CGPoint,delta:CGPoint) {
            let finished = state == .failed || state == .cancelled || state == .ended
            defer { if finished { remoteSwipe = nil } }
            guard let visit = contactVisit,visit.current(engine),gesturesAvailable,
                  contactSurface?.current(contacts.view,engine:engine) == true else {
                if remoteSwipe != nil { engine.showFeedback(nil); remoteSwipe = nil }
                tools?.customDrag(mode,state:.cancelled,point:.zero,delta:.zero)
                return
            }
            guard visit.session != nil,mode != .episode else {
                tools?.customDrag(mode,state:state,point:point,delta:delta)
                return
            }
            // Volume and brightness are local controls. Only horizontal
            // seeking has a matching AVTransport action on the receiver.
            guard mode == .seek else { return }
            guard state != .cancelled,state != .failed,engine.surfaceSeekable,
                  let view = viewport?.viewIfLoaded,view === engine.customScreen,
                  view.window?.windowScene?.activationState == .foregroundActive else {
                if remoteSwipe != nil { engine.showFeedback(nil); remoteSwipe = nil }
                return
            }
            if state == .began { remoteSwipe = (visit,engine.surfaceClock,engine.surfaceDuration) }
            let size = view.bounds.size
            guard let drag = remoteSwipe,drag.visit == visit,drag.duration == engine.surfaceDuration,
                  let target = ScreenDrag.target(start:drag.anchor,duration:drag.duration,dx:delta.x,width:size.width,
                       fixed:UserDefaults.standard.integer(forKey:"fixedSwipeSeconds")) else {
                remoteSwipe = nil
                return
            }
            let cancelled = ScreenDrag.cancel(x:point.x,y:point.y,width:size.width,height:size.height)
            let label = cancelled ? "松手取消" : Format.clock(Int(target)) + " / " + Format.clock(Int(drag.duration))
            engine.showFeedback(.message(label,cancelled ? "xmark.circle" : "tv"),seconds:finished ? 0.4 : 1.1)
            if state == .ended,!cancelled,ScreenDrag.commit(start:drag.anchor,target:target) {
                engine.surfaceSeek(target,session:drag.visit.session)
            }
        }
        private let twice = ChapterSurfaceTap()
        private var chapterTaps = ChapterTap()
        private weak var viewport:PlayerViewport?
        private let contacts = PlayerContacts(target:nil,action:nil)
        private var pair:ViewportGesture?
        private var commandGesture:UUID?
        private func releaseCommands() {
            if let commandGesture { engine.endCommandGesture(commandGesture) }
            commandGesture = nil
        }
        private var pairVisit:ChapterSurfaceVisit?
        private var pairSurface:PlayerGestureVisit?
        private var pairSize = CGSize.zero
        private var pairStarted = 0.0
        private var pairRate:TwoFingerRate.Session?
        private var gesturesAvailable:Bool {
            guard engine.ownsDisplay(controller),controller?.player === engine.player,
                  !engine.controlsLocked,!engine.inPictureInPicture,!engine.requestingPicture,
                  !engine.storySwitching,engine.storyPrompt == nil,!engine.dlna.busy,
                  !bulletHost.covered,!bulletHost.background,!bulletHost.returning,
                  !UIAccessibility.isVoiceOverRunning else { return false }
            if viewport != nil,!engine.portraitPager { return requested == full && expanded == full }
            return true
        }
        private var pairValid:Bool {
            gesturesAvailable && (!engine.portraitPager || canTouchPortrait) &&
                pairVisit?.current(engine) == true && pairSurface?.current(contacts.view,engine:engine) == true &&
                !engine.busy && engine.selectedBullet == nil && engine.dragPreview == nil &&
                (pairVisit?.session != nil || (!engine.usingProjection && !engine.player.isExternalPlaybackActive)) &&
                PlayerZoomInput.allowsPinch(ready:engine.ready,
                    audioOnly:engine.audioOnly,live:engine.live,pictureInPicture:engine.inPictureInPicture,
                    hasError:engine.error != nil)
        }
        private func resetPair() {
            if pair != nil { endPair(at:0,cancelled:true) }
            contactVisit = nil
            contactSurface = nil
            chapterTaps = ChapterTap()
            chapterVisit = nil
            chapterRows = []
            wheelVisit = nil
        }
        private func interruptGestures() {
            stopInlineHold()
            tools?.cancelHeldPress()
            resetPair()
        }
        func updateGestureOwnership() {
            guard gesturesAvailable else { interruptGestures(); return }
            if pair != nil && !pairValid { resetPair() }
            if inlineVisit?.current(inlineHold.view,engine:engine) == false { stopInlineHold() }
            tools?.updateHeldPress()
        }
        @objc private func sceneLeaving(_ note:Notification) {
            guard let scene = note.object as? UIWindowScene,
                  scene === contacts.view?.window?.windowScene else { return }
            interruptGestures()
        }
        var windowSwipe:PlayerWindowSwipe?
        var windowMove:((PlayerWindowSwipe.Hint?,Bool) -> Void)?
        private let inlineHold = UILongPressGestureRecognizer()
        private var inlineInput = false
        private var inlineKey:String?
        private var inlineVisit:PlayerGestureVisit?
        private var inlinePress:FullscreenTools?
        private var permitsInline:Bool {
            guard gesturesAvailable,!contacts.singleAction,
                  inlineHold.view?.window?.windowScene?.activationState == .foregroundActive,
                  !UIAccessibility.isVoiceOverRunning,
                  UserDefaults.standard.object(forKey:"holdToSpeed") as? Bool != false else { return false }
            let blocked = (engine.portraitPager && !canTouchPortrait) ||
                engine.dlna.active || engine.dlna.busy || engine.busy || engine.storySwitching || engine.storyPrompt != nil ||
                engine.error != nil || engine.selectedBullet != nil || engine.dragPreview != nil ||
                engine.usingProjection || engine.player.isExternalPlaybackActive
            return InlineRate.permits(input:inlineInput,fullscreen:full || requested || expanded,
                picture:engine.inPictureInPicture || engine.requestingPicture,locked:engine.controlsLocked,
                multiple:contacts.multiple || pair != nil,ready:engine.ready,live:engine.live,
                audioOnly:engine.audioOnly,blocked:blocked)
        }
        func updateInlineSpeed(_ enabled:Bool) {
            inlineInput = enabled
            if inlinePress != nil && (!permitsInline || inlineKey != engine.source?.key || engine.heldRate.previous == nil) {
                stopInlineHold()
            }
        }
        private func stopInlineHold(cancelled:Bool = true) {
            let session = inlinePress
            inlinePress = nil
            inlineKey = nil
            inlineVisit = nil
            session?.stopInlinePress(cancelled:cancelled)
            portraitActivity()
        }
        @objc private func handleInlineHold(_ gesture:UILongPressGestureRecognizer) {
            if gesture.state == .ended {
                stopInlineHold(cancelled:!permitsInline || inlineVisit?.current(gesture.view,engine:engine) != true)
                return
            }
            guard gesture.state == .began || gesture.state == .changed,
                  gesture.numberOfTouches == 1,permitsInline,inlineKey == engine.source?.key,
                  inlineVisit?.current(gesture.view,engine:engine) == true else {
                stopInlineHold()
                return
            }
            if gesture.state == .began {
                guard !engine.heldRate.pressing else { stopInlineHold(); return }
                tap.cancelCapture()
                inlinePress = FullscreenTools(engine:engine)
                portraitActivity()
            } else if engine.heldRate.previous == nil {
                stopInlineHold()
                return
            }
            inlinePress?.movePress(gesture,inline:true)
        }
        private var currentWindow:PlayerWindowSwipe? {
            guard gesturesAvailable,inlinePress == nil,let windowSwipe,windowSwipe.available,windowSwipe.key == engine.source?.key,
                  windowSwipe.full == full,requested == full,engine.ownsDisplay(controller),
                  engine.ready,!engine.busy,!engine.live,!engine.audioOnly,!engine.controlsLocked,
                  !engine.inPictureInPicture,!engine.requestingPicture,!engine.storySwitching,
                  engine.storyPrompt == nil,engine.error == nil,!UIAccessibility.isVoiceOverRunning,
                  viewport?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return nil }
            if full,tools?.swipeKey != windowSwipe.key || engine.episodeSwipeID != nil { return nil }
            return windowSwipe
        }
        private func configurePair() {
            contacts.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
            contacts.cancelsTouchesInView = false
            contacts.delegate = self
            contacts.singleKey = { [weak self] in
                guard let self,self.viewport != nil,self.gesturesAvailable else { return nil }
                return self.tools?.swipeKey
            }
            contacts.captionHit = { [weak self] touch in self?.reservesPlayerDrag(touch) == true }
            contacts.windowContext = { [weak self] in self?.currentWindow }
            contacts.onWindowMove = { [weak self] hint,finished in
                guard let self else { return }
                self.tap.cancelCapture()
                guard self.gesturesAvailable,self.contactSurface?.current(self.contacts.view,engine:self.engine) == true else {
                    self.windowMove?(nil,false)
                    return
                }
                self.windowMove?(hint,finished)
            }
            contacts.switchEpisodes = { [weak self] in self?.engine.episodeSwipeID != nil }
            contacts.onSwipe = { [weak self] mode,state,point,delta in
                self?.swipe(mode,state:state,point:point,delta:delta)
            }
            contacts.suppressSingle = { [weak self] active in
                guard let self else { return }
                if active {
                    self.stopInlineHold()
                    if self.engine.portraitPager { self.endPortraitPan() }
                    self.hotTap.cancelCapture()
                    self.canvasTap.discard()
                }
                if self.engine.portraitPager { self.portraitPan.isEnabled = !active }
                self.inlineHold.isEnabled = !active
                self.tools?.suppressSingleFinger(active)
                self.tap.isEnabled = !active
                self.twice.isEnabled = !active
                self.hotTap.isEnabled = !active
                self.canvasTap.isEnabled = !active
                self.canvasDouble.isEnabled = !active
            }
            contacts.onBegin = { [weak self] sample,time in self?.beginPair(sample,at:time) }
            contacts.onMove = { [weak self] sample in self?.movePair(sample) }
            contacts.onFinish = { [weak self] time,cancel in self?.endPair(at:time,cancelled:cancel) }
        }
        private func beginPair(_ start:ViewportGesture.Sample,at time:Double) {
            releaseCommands()
            guard let host = contacts.view else { return }
            pairVisit = contactVisit
            pairSurface = contactSurface
            pairStarted = time
            pairSize = host.bounds.size
            guard pairValid else { chapterTaps = ChapterTap(); return }
            if chapterVisit != pairSurface || chapterRows != engine.chapters {
                chapterTaps = ChapterTap()
                chapterVisit = pairSurface
                chapterRows = engine.chapters
            }
            if pairVisit?.session != nil {
                // Continue tracking movement to reject drags as chapter taps.
                pair = ViewportGesture(start:start,scale:1,canZoom:false,axis:0)
                return
            }
            if engine.ownsDisplay(controller),!engine.portraitPager {
                commandGesture = engine.beginCommandGesture()
            }
            if viewport != nil { engine.resumeZoomGesture() }
            let transform = viewport != nil && (engine.portraitPager || ViewportGesture.allowsTransform(full:full,
                verticalVideo:engine.verticalVideo,locked:engine.controlsLocked))
            // AVKit owns its pinch. It must still win over our speed and
            // chapter actions when both fingers spread at the same time.
            let speed = full && !engine.portraitPager &&
                (viewport != nil || controller?.videoGravity == .resizeAspect) ? axis : 0
            if speed != 0 { pairRate = TwoFingerRate.Session(rates:RateChoices.menu()) }
            pair = ViewportGesture(start:start,scale:viewport == nil ? 1 : engine.zoomScale,
                                   canZoom:transform,axis:speed,nativePinch:viewport == nil)
            portraitActivity()
        }
        private func movePair(_ sample:ViewportGesture.Sample) {
            guard pairValid else { endPair(at:0,cancelled:true); return }
            guard let action = pair?.move(sample) else { return }
            let w = Double(pairSize.width),h = Double(pairSize.height)
            switch action {
            case .waiting: break
            case let .transform(anchor,dx,dy,factor):
                tools?.hideForViewportGesture()
                engine.pinchZoom(anchor:anchor,dx:dx,dy:dy,factor:factor,width:w,height:h)
            case let .speed(axis,dx,dy):
                if let speed = pairRate?.change(current:engine.rate,axis:axis,x:dx,y:dy,width:w,height:h) {
                    tools?.hideForViewportGesture()
                    engine.moveFingerRate(speed,axis:axis)
                }
            }
        }
        private func endPair(at time:Double,cancelled:Bool) {
            defer { releaseCommands() }
            defer { pair = nil; pairSurface = nil; pairVisit = nil; pairRate = nil; portraitActivity() }
            guard let pair,let visit = pairVisit else { chapterTaps = ChapterTap(); return }
            let valid = !cancelled && pairValid
            if pair.speedLocked,engine.ownsDisplay(controller),
               case .fingerSpeed(let value,_) = engine.feedback,pairRate?.last == value {
                engine.finishFingerRate(cancelled:!valid)
            }
            let size = contacts.view?.bounds.size ?? pairSize
            if viewport != nil,engine.ownsDisplay(controller),visit.current(engine),visit.session == nil,
               pair.pinching || engine.zoomScale < 1 || engine.zoomScale > PlayerZoom.ceiling {
                let snap = UserDefaults.standard.object(forKey:"pinchZoomSnapAndBadgeEnabled") as? Bool != false
                engine.finishZoom(snap:valid && pair.pinching && snap,width:Double(size.width),
                                  height:Double(size.height),animated:valid)
            }
            guard valid,!engine.portraitPager,!engine.chapters.isEmpty,chapterRows == engine.chapters,
                  UserDefaults.standard.object(forKey:"twoFingerChapter") as? Bool != false,
                  let fraction = pair.chapterFraction(elapsed:time-pairStarted,width:Double(size.width)) else {
                chapterTaps = ChapterTap()
                return
            }
            seekChapter(visit:visit,x:fraction,at:time)
        }
        private var inputGestures:[UIGestureRecognizer] {
            if viewport != nil { return [twice,contacts,wheel,hotTap,captionPan] }
            return [twice,contacts,wheel,hotTap,captionPan,canvasDouble,canvasTap]
        }
        private func moveGestures(to host:UIView) {
            interruptGestures()
            if rowToolbar?.superview !== host { rowToolbar?.close() }
            canvasTap.discard()
            placement.cancel()
            chapterTaps = ChapterTap()
            for item in inputGestures where item.view !== host {
                item.view?.removeGestureRecognizer(item)
                host.addGestureRecognizer(item)
            }
        }
        init(_ engine:Transport) { self.engine = engine }
        private var expanded = false
        private var requested = false
        private let tap = PlayerBulletTap()
        private let hotTap = PlayerHotTap()
        private let canvasTap = NativeCanvasTap()
        private let canvasDouble = UITapGestureRecognizer()
        private weak var expandedScene:UIWindowScene?
        private var restoreMask:UIInterfaceOrientationMask?
        private var rotationID = UUID()
        private var expansionID = UUID()
        private func orient(_ controller:AVPlayerViewController,direction:Int,portrait:Bool) {
            let sample = engine.sensorLandscape
            engine.sensorLandscape = nil
            let ticket = UUID()
            rotationID = ticket
            // The mini overlay has already requested this rotation. A denied
            // or timed-out request must not trigger another wait on entry.
            if let handoff = engine.miniResumeRotation,
               let scene = handoff.take(for:controller.view.window?.windowScene) {
                restoreMask = handoff.restore
                expandedScene = restoreMask == nil ? nil : scene
                return
            }
            guard let scene = controller.view.window?.windowScene,
                  let request = PhoneExpansion.request(direction,phone:scene.traitCollection.userInterfaceIdiom == .phone,
                                                      portraitAction:portrait) else { return }
            let previous = scene.effectiveGeometry.interfaceOrientation
            guard previous.isLandscape || previous.isPortrait else { return }
            let wantPortrait = request == .vertical
            // setExpanded applies on a later main-actor turn. A PiP launch,
            // call or route change must not rotate a newly focused window.
            // Manual fullscreen and mini-player transitions keep their policy.
            if let sample {
                guard !wantPortrait,let current = engine.rotationHost,
                      current.scene === scene,current.source == sample.source else { return }
            }
            let exact = sample?.mask
            if let exact,previous.isLandscape {
                expandedScene = scene
                restoreMask = .portrait
                scene.requestGeometryUpdate(.iOS(interfaceOrientations:exact)) { _ in }
                return
            }
            guard previous.isPortrait != wantPortrait else { return }
            expandedScene = scene
            restoreMask = previous.isPortrait ? .portrait : (previous == .landscapeLeft ? .landscapeLeft : .landscapeRight)
            scene.requestGeometryUpdate(.iOS(interfaceOrientations:wantPortrait ? .portrait : (exact ?? .landscape))) { [weak self] _ in
                // iOS can deny rotation. Keep the existing expanded view fully operable.
                guard let self,self.rotationID == ticket,self.expandedScene === scene else { return }
                self.restoreMask = nil
                self.expandedScene = nil
            }
        }
        private func beginInlinePortrait() -> Bool {
            guard expanded,requested,let controller,engine.ownsDisplay(controller),
                  let scene = expandedScene,controller.viewIfLoaded?.window?.windowScene === scene,
                  scene.activationState == .foregroundActive,scene.traitCollection.userInterfaceIdiom == .phone,
                  restoreMask == .portrait else { return false }
            restoreOrientation()
            return true
        }
        private func restoreOrientation() {
            rotationID = UUID()
            defer { restoreMask = nil; expandedScene = nil }
            if engine.consumeLandscapeBack(controller) { return }
            if let scene = expandedScene,let mask = restoreMask {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations:mask)) { _ in }
            }
        }
        func setExpanded(_ enabled:Bool,direction:Int,portrait:Bool) {
            guard enabled != requested else { return }
            interruptGestures()
            requested = enabled
            let ticket = UUID()
            expansionID = ticket
            let move = engine.beginScreenMove(controller)
            viewport?.transition(to:enabled)
            Task { @MainActor [weak self] in
                guard let self,self.expansionID == ticket,let controller = self.controller,self.requested == enabled,
                      self.expanded != enabled,self.engine.ownsDisplay(controller) else { return }
                self.expanded = enabled
                if enabled,let viewport = self.viewport {
                    self.engine.customScreen = viewport.view
                    self.engine.requestInlinePortrait = { [weak self] in self?.beginInlinePortrait() ?? false }
                    self.engine.inFullScreen = true
                    self.attachChoices(viewport)
                    self.orient(controller,direction:direction,portrait:portrait)
                } else {
                    self.restoreOrientation()
                    self.leaveFullScreen()
                }
                self.engine.finishScreenMove(move)
            }
        }
        var askBas:((BasNavigation) -> Void)?
        var basInput = false {
            didSet { if oldValue && !basInput { tap.cancelCapture() } }
        }
        private var canSeekButton:Bool {
            !engine.dlna.active && !engine.dlna.busy && basInput && !contacts.multiple && pair == nil && inlinePress == nil &&
                engine.heldRate.previous == nil && !engine.busy && !engine.requestingPicture &&
                !engine.usingProjection && !engine.player.isExternalPlaybackActive &&
                engine.story == nil && engine.source?.interactive != true && engine.duration.isFinite &&
                engine.duration > 0 && UserDefaults.standard.object(forKey:"dmAdvanced") as? Bool != false
        }
        private var canSelectBullet:Bool {
            (!engine.portraitPager || (!portraitClean && !PlayerZoom.zoomed(engine.zoomScale))) &&
            !engine.captionSeekPending && !engine.bulletScrubbing &&
            !engine.dlna.active && !engine.dlna.busy && engine.ownsDisplay(controller) && engine.ready && !engine.controlsLocked && !engine.inPictureInPicture &&
                !engine.audioOnly && !engine.live && engine.error == nil && engine.selectedBullet == nil &&
                engine.storyPrompt == nil && engine.dragPreview == nil && !engine.storySwitching &&
                !UIAccessibility.isVoiceOverRunning && UserDefaults.standard.object(forKey:"dmTap") as? Bool != false &&
                UserDefaults.standard.object(forKey:"danmaku") as? Bool != false
        }
        private var canTapHot:Bool {
            !engine.portraitPager && engine.ownsDisplay(controller) && engine.ready && !engine.busy &&
            !engine.captionSeekPending && !engine.bulletScrubbing &&
            !engine.controlsLocked && !engine.inPictureInPicture && !engine.requestingPicture &&
            !engine.audioOnly && !engine.live && engine.error == nil && engine.selectedBullet == nil &&
            engine.storyPrompt == nil && engine.dragPreview == nil && !engine.storySwitching &&
            !engine.usingProjection && !engine.player.isExternalPlaybackActive &&
            !engine.dlna.active && !engine.dlna.busy && !engine.heldRate.pressing &&
            !UIAccessibility.isVoiceOverRunning && !bulletHost.background && !bulletHost.covered &&
            UserDefaults.standard.object(forKey:HotDanmakuPolicy.preference) as? Bool != false &&
            UserDefaults.standard.object(forKey:"danmaku") as? Bool != false
        }
        private var nativeCanvas:Bool {
            viewport == nil && full && engine.ownsDisplay(controller) && !engine.portraitPager &&
                !bulletHost.covered && !bulletHost.background && !bulletHost.returning &&
                !UIAccessibility.isVoiceOverRunning && tools?.acceptsCanvasTouch == true
        }
        private var nativeButtons:Bool {
            canSelectBullet && engine.story == nil && engine.source?.interactive != true &&
                engine.duration.isFinite && engine.duration > 0 &&
                UserDefaults.standard.object(forKey:"dmAdvanced") as? Bool != false
        }
        private weak var rowToolbar:CanvasBulletToolbar?
        private func openBulletDetail(_ selection:BulletSelection) {
            if selection.native != nil { tools?.presentBullet(selection) }
            else { engine.selectedBullet = selection }
        }
        private func presentRow(_ selection:BulletSelection,origin:CGPoint?,layer:UIView,host:UIView?) {
            guard selection.hot == nil else { openBulletDetail(selection); return }
            let map = engine.bulletHits, revision = engine.bullets.revision
            let size = layer.bounds.size
            guard let source = engine.bulletToolbarSource,let origin,let host,let window = layer.window,
                  host.window === window,window.windowScene?.activationState == .foregroundActive,
                  let hit = map.confirmed(selection.id,revision:revision,size:size),hit.row == selection.row else {
                selection.releaseCapture()
                return
            }
            let safe = window.bounds.inset(by:window.safeAreaInsets)
            let surface = layer.convert(layer.bounds,to:window).intersection(host.convert(host.bounds,to:window))
            let player = layer.convert(engine.chapterChrome.canvas(size),to:window).intersection(surface)
            let visible = player.intersection(safe)
            let row = layer.convert(hit.rect,to:window)
            let point = layer.convert(origin,to:window)
            let seek = engine.seekRevision,fullscreen = full,portrait = engine.portraitPager
            let available = DanmakuToolbarPlacement.maxWidth(player:player,safe:safe)
            typealias Action = CanvasBulletToolbar.Action
            var actions:[Action] = []
            if !UserDefaults.standard.bool(forKey:"privateMode"),let scope = source.scope,
               let target = DanmakuActionTarget(row:selection.row,source:source,scope:scope) {
                let status = engine.danmakuStatus(target)
                actions.append(.like(status.vote?.liked == true))
                actions.append(.copy)
                if target.mine { actions.append(.recall) }
                else if !status.reported { actions.append(.report) }
            } else { actions.append(.copy) }
            if let seconds = DanmakuInteractionPolicy.jumpSeconds(selection.row.rawText,duration:engine.duration),
               seconds > 0,engine.surfaceSeekable {
                actions.append(.jump(seconds))
            }
            actions.append(.more)
            // Never shrink a button below its touch target. The sheet also
            // holds every action omitted in a narrow split-screen viewport.
            if available < CGFloat(actions.count)*44 { actions = [.copy,.more] }
            let toolbarSize = CGSize(width:CGFloat(actions.count)*44,height:52)
            guard let placement = DanmakuToolbarPlacement.resolve(player:player,safe:safe,row:row,
                        press:point,size:toolbarSize) else { openBulletDetail(selection); return }
            rowToolbar?.close()
            let toolbar = CanvasBulletToolbar(frame:.zero)
            rowToolbar = toolbar
            toolbar.attach(to:host,window:window,visible:visible,placement:placement,actions:actions,
                valid:{ [weak self,weak window,weak host,weak layer,weak toolbar] in
                    guard let self,let window,let host,let layer,let toolbar,self.rowToolbar === toolbar,
                          self.layers === layer,toolbar.superview === host,host.window === window,
                          window.windowScene?.activationState == .foregroundActive,layer.window === window,
                          layer.bounds.size == size,window.bounds.inset(by:window.safeAreaInsets) == safe,
                          layer.convert(layer.bounds,to:window).intersection(host.convert(host.bounds,to:window)) == surface,
                          layer.convert(self.engine.chapterChrome.canvas(size),to:window).contains(placement.frame),
                          self.full == fullscreen,self.engine.portraitPager == portrait,
                          self.canSelectBullet,!self.bulletHost.background,!self.bulletHost.covered,!self.bulletHost.returning,
                          self.engine.bulletToolbarSource == source,self.engine.bulletHits === map,
                          self.engine.bullets.revision == revision,self.engine.seekRevision == seek,
                          map.confirmed(selection.id,revision:revision,size:size) != nil else { return false }
                    if let visit = selection.native {
                        return self.nativeCanvas && visit == self.engine.nativeToolVisit && selection.pool == self.engine.poolPage
                    }
                    return !portrait || self.canTouchPortrait
                },finish:{ [weak self] result in
                    guard let self else { selection.releaseCapture(); return }
                    func releaseRow() {
                        let frozen = map.confirmed(selection.id,revision:revision,size:size) != nil
                        selection.releaseCapture()
                        // A paused canvas may never draw a subsequent frame.
                        if frozen,self.engine.bulletHits === map,self.engine.selectedBullet == nil {
                            self.engine.invalidateBulletTouch()
                        }
                    }
                    guard let result else { releaseRow(); return }
                    switch result {
                    case .copy:
                        UIPasteboard.general.string = selection.row.rawText
                        releaseRow()
                        self.engine.showFeedback(.message("已复制弹幕","doc.on.doc"))
                    case .jump(let seconds):
                        releaseRow()
                        guard self.engine.surfaceSeekable,Double(seconds) < self.engine.duration else { return }
                        self.engine.surfaceSeek(Double(seconds),session:nil)
                    case .like,.report,.recall,.more:
                        switch result {
                        case .like:selection.shortcut = .like
                        case .report:selection.shortcut = .report
                        case .recall:selection.shortcut = .recall
                        default:break
                        }
                        self.openBulletDetail(selection)
                    }
                })
        }
        @objc private func canvasDoubleTapped() { canvasTap.discard() }
        @objc private func canvasTapped() {
            let origin = canvasTap.origin
            guard nativeCanvas,let tools,let layer = layers,
                  exposed(canvasTap,origin:origin,in:layer),
                  let target = canvasTap.confirm(in:layer,engine:engine,hot:canTapHot,
                                                 rows:canSelectBullet,buttons:nativeButtons) else {
                canvasTap.discard()
                return
            }
            switch target {
            case .bullet(let selection):presentRow(selection,origin:origin,layer:layer,host:canvasTap.view)
            case .button(.seek(let position),_):engine.seek(position)
            case .button(.ask(let link),let press):tools.offerButton(link,press:press)
            }
        }
        @objc private func hotTapped() {
            guard viewport != nil || !full else { return }
            guard canTapHot,let layer = layers,layer.window?.windowScene?.activationState == .foregroundActive,
                  exposed(hotTap,origin:hotTap.origin,in:layer),
                  let selected = hotTap.selection(in:layer,engine:engine) else { return }
            engine.selectedBullet = selected
        }
        @objc private func tapped() {
            defer { tap.cancelCapture(); portraitTapVisit = nil }
            guard !engine.controlsLocked,engine.storyPrompt == nil else { return }
            if engine.portraitPager {
                guard canTouchPortrait,portraitTapVisit?.current(engine) == true,inlinePress == nil,
                      pair == nil,portraitAnchor == nil else { return }
            }
            if tap.claimed {
                guard let layer = layers,exposed(tap,origin:tap.origin,in:layer) else { return }
            }
            if canSelectBullet,canSeekButton,let layer = layers,
               layer.window?.windowScene?.activationState == .foregroundActive,
               let action = tap.buttonDestination(layer:layer,engine:engine) {
                switch action {
                case .seek(let seconds): engine.seek(seconds)
                case .ask(let target): askBas?(target)
                }
                return
            }
            if canSelectBullet,let layer = layers,layer.window != nil,
               let selection = tap.confirm(layer:layer,engine:engine) {
                presentRow(selection,origin:tap.origin,layer:layer,host:tap.view)
                return
            }
            // A discarded capture must not be reinterpreted as a controls tap.
            if tap.claimed { return }
            if engine.portraitPager { engine.portraitTap &+= 1 }
            else { engine.controlsPulse &+= 1 }
        }
        func install(_ view:AVPlayerViewController,viewport:PlayerViewport?,inline:Bool = false) {
            self.viewport = viewport
            NotificationCenter.default.addObserver(self,selector:#selector(sceneLeaving(_:)),
                name:UIScene.willDeactivateNotification,object:nil)
            let host:UIView = viewport?.view ?? view.view
            captionPan.minimumNumberOfTouches = 1
            captionPan.maximumNumberOfTouches = 1
            captionPan.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
            captionPan.cancelsTouchesInView = false
            captionPan.delegate = self
            captionPan.addTarget(self,action:#selector(moveCaption(_:)))
            let readLines: (UIView) -> CaptionPlacementPolicy.Hit? = { [weak self] layer in
                self?.currentLines(in:layer)
            }
            tap.captions = readLines
            hotTap.captions = readLines
            canvasTap.captions = readLines
            hotTap.delegate = self
            hotTap.addTarget(self,action:#selector(hotTapped))
            hotTap.cancelsTouchesInView = false
            hotTap.require(toFail:twice)
            if viewport == nil {
                // Keep AVKit double-tap behavior even when doubleTapSeek is off.
                canvasDouble.numberOfTapsRequired = 2
                canvasDouble.addTarget(self,action:#selector(canvasDoubleTapped))
                canvasTap.addTarget(self,action:#selector(canvasTapped))
                canvasTap.require(toFail:canvasDouble)
                canvasTap.require(toFail:twice)
                for gesture in [canvasDouble,canvasTap] as [UITapGestureRecognizer] {
                    gesture.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
                    gesture.cancelsTouchesInView = false
                    gesture.delaysTouchesBegan = false
                    gesture.delaysTouchesEnded = false
                    gesture.delegate = self
                }
            }
            configurePair()
            if viewport != nil {
                tap.require(toFail:hotTap)
                if engine.portraitPager {
                    portraitPan.minimumNumberOfTouches = 1
                    portraitPan.maximumNumberOfTouches = 1
                    portraitPan.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
                    portraitPan.delegate = self
                    portraitPan.addTarget(self,action:#selector(movePortraitPan(_:)))
                    host.addGestureRecognizer(portraitPan)
                    tap.require(toFail:portraitPan)
                    twice.require(toFail:portraitPan)
                }
                tap.addTarget(self,action:#selector(tapped))
                tap.cancelsTouchesInView = false
                tap.require(toFail:twice)
                tap.delegate = self
                host.addGestureRecognizer(tap)
            }
            controller = view
            engine.bindDisplay(view)
            twice.owner = engine
            twice.numberOfTapsRequired = 2
            twice.delegate = self
            twice.addTarget(self,action:#selector(doubleTap(_:)))
            wheel.allowedScrollTypesMask = [.continuous,.discrete]
            wheel.allowedTouchTypes = []
            wheel.addTarget(self,action:#selector(move(_:)))
            wheel.delegate = self
            wheel.cancelsTouchesInView = false
            moveGestures(to:host)
            if inline {
                // Keep this recognizer on the inline host when AVKit re-parents
                // its fullscreen controls. Short taps fail it immediately.
                inlineHold.minimumPressDuration = 0.42
                inlineHold.allowableMovement = 12
                inlineHold.allowedTouchTypes = [NSNumber(value:UITouch.TouchType.direct.rawValue)]
                inlineHold.cancelsTouchesInView = false
                inlineHold.delegate = self
                inlineHold.addTarget(self,action:#selector(handleInlineHold(_:)))
                host.addGestureRecognizer(inlineHold)
                twice.require(toFail:inlineHold)
                if viewport != nil { tap.require(toFail:inlineHold) }
            }
            if let overlay = viewport?.view ?? view.contentOverlayView {
                let content = layerConfiguration().makeContentView()
                content.isUserInteractionEnabled = false
                embed(content,in:overlay)
                layers = content
            }
        }
        private func embed(_ content:UIView,in box:UIView) {
            content.backgroundColor = .clear
            content.frame = box.bounds
            content.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            box.addSubview(content)
        }
        private func attachChoices(_ parent:UIViewController) {
            guard surface == nil,engine.ownsDisplay(controller) else { return }
            // AVKit may present on a different host. Move our own recognizers
            // as a group so a double tap is never handled by both views.
            moveGestures(to:parent.view)
            engine.mountScreen(parent.view)
            let box = BranchSurface(frame:parent.view.bounds)
            box.engine = engine
            box.autoresizingMask = [.flexibleWidth,.flexibleHeight]
            let controls = FullscreenTools(engine:engine)
            if viewport == nil {
                chapterControls.visible = true
                chapterControls.attached = true
                controls.visibilityChanged = { [weak self] visible in self?.chapterControls.visible = visible }
                controls.chapterHit = { [weak self] touch in self?.nativeChapterHit(touch) }
            }
            controls.captionHit = { [weak self] touch in self?.reservesPlayerDrag(touch) == true }
            controls.acceptsHold = { [weak self] in
                guard let self else { return false }
                return self.gesturesAvailable && !self.contacts.singleAction && !self.contacts.multiple &&
                    self.pair == nil && self.inlinePress == nil
            }
            controls.mount(parent.view,overlay:viewport?.view ?? controller?.contentOverlayView)
            tools = controls
            engine.fullscreenTools = controls
            parent.view.addSubview(box)
            let playback = engine
            let choices = UIHostingConfiguration { FullScreenChoices(engine:playback) }
                .margins(.all,0).makeContentView()
            embed(choices,in:box)
            surface = box
        }
        private func leaveFullScreen() {
            chapterControls.attached = false
            chapterControls.visible = true
            let current = engine.ownsDisplay(controller)
            if current {
                engine.customScreen = nil
                engine.requestInlinePortrait = nil
                engine.fullscreenTools = nil
            }
            tools?.unmount()
            tools = nil
            surface?.removeFromSuperview()
            surface = nil
            if let host = viewport?.viewIfLoaded ?? controller?.viewIfLoaded { moveGestures(to:host) }
            if current { engine.inFullScreen = false }
        }
        func uninstall() {
            NotificationCenter.default.removeObserver(self,name:UIScene.willDeactivateNotification,object:nil)
            interruptGestures()
            releaseCommands()
            rowToolbar?.close()
            hdr.stop()
            if engine.portraitPager {
                portraitInput = false
                endPortraitPan()
                if pair != nil { endPair(at:0,cancelled:true) }
                portraitManipulating = nil
                portraitPan.view?.removeGestureRecognizer(portraitPan)
            }
            stopInlineHold()
            inlineHold.view?.removeGestureRecognizer(inlineHold)
            askBas = nil
            windowMove = nil
            windowSwipe = nil
            tap.cancelCapture()
            if engine.ownsDisplay(controller) {
                restoreOrientation()
                engine.showFeedback(nil)
            }
            requested = false
            expansionID = UUID()
            rotationID = UUID()
            tap.view?.removeGestureRecognizer(tap)
            leaveFullScreen()
            for item in inputGestures { item.view?.removeGestureRecognizer(item) }
            layers?.removeFromSuperview()
            layers = nil
        }
        // AVPlayerViewController and the explicit AVPlayerLayer share a host.
        // Native callbacks can only complete their own willStart request.
        private weak var pictureHost:AVPlayerViewController?
        private var nativePicture:(claim:UUID,began:Bool)?
        func clearNativePicture(_ controller:AVPlayerViewController,claim:UUID) {
            guard pictureHost === controller,nativePicture?.claim == claim else { return }
            pictureHost = nil
            nativePicture = nil
        }
        func playerViewControllerWillStartPictureInPicture(_ playerViewController:AVPlayerViewController) {
            guard nativePicture == nil,
                  let claim = engine.beginPicture(playerViewController,delegate:self) else { return }
            pictureHost = playerViewController
            nativePicture = (claim,false)
            interruptGestures()
        }
        func playerViewControllerDidStartPictureInPicture(_ playerViewController:AVPlayerViewController) {
            guard pictureHost === playerViewController,let request = nativePicture,!request.began else { return }
            nativePicture = (request.claim,true)
            engine.pictureEvent(.started,playerViewController,claim:request.claim)
        }
        func playerViewController(_ playerViewController:AVPlayerViewController,
             restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler:@escaping (Bool) -> Void) {
            guard pictureHost === playerViewController,let request = nativePicture,request.began else {
                completionHandler(false)
                return
            }
            engine.restorePicture(playerViewController,claim:request.claim,completion:completionHandler)
        }
        func playerViewControllerDidStopPictureInPicture(_ playerViewController:AVPlayerViewController) {
            guard pictureHost === playerViewController,let request = nativePicture else { return }
            pictureHost = nil
            nativePicture = nil
            engine.pictureEvent(.stopped,playerViewController,claim:request.claim)
        }
        func playerViewController(_ playerViewController:AVPlayerViewController,failedToStartPictureInPictureWithError error:Error) {
            guard pictureHost === playerViewController,let request = nativePicture,!request.began else { return }
            pictureHost = nil
            nativePicture = nil
            engine.pictureEvent(.failed,playerViewController,claim:request.claim)
        }
        func playerViewController(_ playerViewController:AVPlayerViewController,willBeginFullScreenPresentationWithAnimationCoordinator coordinator:UIViewControllerTransitionCoordinator) {
            guard engine.ownsDisplay(playerViewController) else { return }
            interruptGestures()
            let move = engine.beginScreenMove(playerViewController)
            engine.inFullScreen = true
            let target = coordinator.viewController(forKey:.to) ?? playerViewController
            let scheduled = coordinator.animate(alongsideTransition:nil) { [weak self,weak target] context in
                guard let self,self.full,self.engine.ownsDisplay(self.controller) else { return }
                self.engine.finishScreenMove(move,cancelled:context.isCancelled)
                if context.isCancelled { self.leaveFullScreen() }
                else if let target { self.attachChoices(target) }
            }
            if !scheduled { engine.finishScreenMove(move); attachChoices(target) }
        }
        func playerViewController(_ playerViewController:AVPlayerViewController,willEndFullScreenPresentationWithAnimationCoordinator coordinator:UIViewControllerTransitionCoordinator) {
            guard engine.ownsDisplay(playerViewController) else { return }
            interruptGestures()
            let move = engine.beginScreenMove(playerViewController)
            let scheduled = coordinator.animate(alongsideTransition:nil) { [weak self] context in
                guard let self,self.engine.ownsDisplay(self.controller) else { return }
                self.engine.finishScreenMove(move,cancelled:context.isCancelled)
                if !context.isCancelled { self.leaveFullScreen() }
            }
            if !scheduled { engine.finishScreenMove(move); leaveFullScreen() }
        }
        private func nativeChapterHit(_ touch:UITouch) -> NativeChapterTouch? {
            guard viewport == nil,chapterControls.attached,!chapterControls.visible,
                  engine.ownsDisplay(controller),!bulletHost.covered,!bulletHost.background,!bulletHost.returning,
                  let layer = layers,!subtitleCovers(touch) else { return nil }
            return NativeChapterTouch(touch,in:layer,engine:engine)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch) -> Bool {
            if gestureRecognizer === contacts,contacts.multiple { return true }
            let observingCanvas = gestureRecognizer === canvasTap || gestureRecognizer === canvasDouble
            if observingCanvas,gestureRecognizer.numberOfTouches > 0 {
                canvasTap.discard()
                return false
            }
            if gestureRecognizer === tap,tap.claimed,gestureRecognizer.numberOfTouches > 0 {
                tap.cancelCapture()
                return false
            }
            if gestureRecognizer === hotTap,gestureRecognizer.numberOfTouches > 0 {
                hotTap.cancelCapture()
                return false
            }
            if gestureRecognizer === inlineHold && gestureRecognizer.numberOfTouches > 0 {
                stopInlineHold()
                return false
            }
            if isSpeedGuideTouch(touch) || nativeChapterHit(touch) != nil { return false }
            var node = touch.view
            while let view = node {
                if view is UIControl { return false }
                if gestureRecognizer === inlineHold || observingCanvas || gestureRecognizer === contacts,
                    view is UITextView || view.accessibilityTraits.contains(.button) ||
                    view.accessibilityTraits.contains(.adjustable) { return false }
                node = view.superview
            }
            if observingCanvas {
                guard nativeCanvas,let layer = layers,!subtitleCovers(touch) else { return false }
                if gestureRecognizer === canvasDouble { return true }
                return canvasTap.capture(touch,in:layer,engine:engine,hot:canTapHot,rows:canSelectBullet,buttons:nativeButtons)
            }
            if gestureRecognizer === captionPan {
                if gestureRecognizer.numberOfTouches > 0 {
                    placement.cancel()
                    portraitActivity()
                    return true
                }
                guard let owner = captionAt(touch) else { return false }
                placement.arm(owner)
                return true
            }
            if gestureRecognizer === inlineHold || gestureRecognizer === portraitPan {
                if reservesPlayerDrag(touch) { return false }
            }
            if engine.portraitPager {
                guard canTouchPortrait,let view = gestureRecognizer.view else { return false }
                let start = touch.location(in:view)
                if gestureRecognizer === portraitPan {
                    let bottom:CGFloat = portraitControls && !portraitClean ? 140 : 56
                    guard engine.surfaceSeekable,inlinePress == nil,!engine.heldRate.pressing,
                          UserDefaults.standard.object(forKey:"screenDrags") as? Bool != false,
                          start.x >= 48,start.x < view.bounds.width-48,
                          start.y >= 48,start.y < view.bounds.height-bottom else { return false }
                    portraitDown = ChapterSurfaceVisit(engine)
                    return true
                }
                if start.y >= view.bounds.height-56 && portraitControls && !portraitClean { return false }
                if gestureRecognizer === tap { portraitTapVisit = ChapterSurfaceVisit(engine) }
            }
            if gestureRecognizer === contacts {
                // Keep the first down as owner. Replacing the host mid-touch
                // must not allow a second finger to start a different visit.
                if !contacts.hasContacts {
                    guard gesturesAvailable,let surface = PlayerGestureVisit(contacts.view,engine:engine) else { return false }
                    contactSurface = surface
                    contactVisit = ChapterSurfaceVisit(engine)
                }
                return true
            }
            if gestureRecognizer === inlineHold {
                guard permitsInline,let visit = PlayerGestureVisit(inlineHold.view,engine:engine) else { return false }
                inlineVisit = visit
                inlineKey = engine.source?.key
                return inlineKey != nil
            }
            if gestureRecognizer === hotTap {
                guard viewport != nil || !full,canTapHot,let layer = layers,layer.window != nil,!subtitleCovers(touch) else { return false }
                return hotTap.capture(touch,in:layer,engine:engine)
            }
            if gestureRecognizer === tap {
                tap.cancelCapture()
                if canSelectBullet,let layer = layers,layer.window != nil,!subtitleCovers(touch) {
                    tap.capture(touch,layer:layer,engine:engine,allowButton:canSeekButton)
                }
            }
            return true
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer:UIGestureRecognizer) -> Bool {
            if gestureRecognizer === captionPan {
                guard let layer = layers,captionPan.numberOfTouches == 1,placement.ready(captionOwner) else { return false }
                let delta = captionPan.translation(in:layer)
                return abs(delta.y) > 0 && abs(delta.y) >= abs(delta.x)
            }
            if engine.portraitPager {
                guard canTouchPortrait else { return false }
                if gestureRecognizer === portraitPan {
                    guard let view = portraitPan.view,portraitDown?.current(engine) == true,
                          portraitPan.numberOfTouches == 1,!contacts.multiple,pair == nil,
                          inlinePress == nil,!engine.heldRate.pressing else { return false }
                    let offset = portraitPan.translation(in:view)
                    return abs(offset.x) > 0 && abs(offset.x) >= abs(offset.y)*1.2
                }
                if gestureRecognizer === wheel { return false }
            }
            if gestureRecognizer === inlineHold {
                guard permitsInline,inlineHold.numberOfTouches == 1,let view = inlineHold.view,
                      inlineVisit?.current(view,engine:engine) == true,
                      contacts.state != .began,contacts.state != .changed else { return false }
                let point = inlineHold.location(in:view)
                return InlineRate.begins(key:inlineKey,current:engine.source?.key,playing:engine.playing,
                    buffering:engine.buffering,held:engine.heldRate.pressing,
                    x:point.x,y:point.y,width:view.bounds.width,height:view.bounds.height)
            }
            if inlinePress != nil && (gestureRecognizer === tap || gestureRecognizer === twice) { return false }
            if gestureRecognizer === canvasTap || gestureRecognizer === canvasDouble { return nativeCanvas }
            if gestureRecognizer === hotTap { return canTapHot && inlinePress == nil }
            if gestureRecognizer === tap { return !engine.controlsLocked }
            guard engine.ready,!engine.controlsLocked,!engine.inPictureInPicture,!engine.storySwitching,engine.storyPrompt == nil else { return false }
            if gestureRecognizer === contacts {
                guard gesturesAvailable,!engine.live,!engine.audioOnly,engine.error == nil,
                      contactSurface?.current(contacts.view,engine:engine) == true else { return false }
                if viewport != nil { return true }
                return (full && axis != 0 && !engine.dlna.active && controller?.videoGravity == .resizeAspect) ||
                    (!engine.chapters.isEmpty && UserDefaults.standard.object(forKey:"twoFingerChapter") as? Bool != false)
            }
            if gestureRecognizer === twice {
                return !engine.live && !engine.audioOnly && engine.error == nil && !UIAccessibility.isVoiceOverRunning &&
                    PlayerTap.route(custom:tap.view != nil,full:landscape || full,
                                    seekEnabled:UserDefaults.standard.bool(forKey:"doubleTapSeek"))
            }
            return gestureRecognizer === wheel && pointer && !contacts.multiple &&
                inlinePress == nil && !engine.heldRate.pressing
        }
        private func isParentScroll(_ gesture:UIGestureRecognizer) -> Bool {
            guard let scroll = gesture.view as? UIScrollView,gesture === scroll.panGestureRecognizer,
                  let host = viewport?.viewIfLoaded else { return false }
            return host.isDescendant(of:scroll)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer:UIGestureRecognizer) -> Bool {
            // Let the horizontal recognizer choose at UIKit's pan threshold.
            // It fails immediately for a vertical drag, leaving paging free.
            engine.portraitPager && (gestureRecognizer === portraitPan || gestureRecognizer === captionPan) &&
                isParentScroll(otherGestureRecognizer)
        }
        func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer:UIGestureRecognizer) -> Bool {
            if gestureRecognizer === captionPan || otherGestureRecognizer === captionPan { return false }
            if engine.portraitPager {
                if isParentScroll(otherGestureRecognizer) { return false }
                if gestureRecognizer === portraitPan && otherGestureRecognizer === inlineHold ||
                    gestureRecognizer === inlineHold && otherGestureRecognizer === portraitPan { return false }
            }
            return true
        }
        private func seekChapter(visit:ChapterSurfaceVisit,x:Double,at time:Double) {
            guard visit.canJump(engine),let key = visit.key,engine.ownsDisplay(controller),
                  chapterVisit?.current(contacts.view,engine:engine) == true,engine.surfaceSeekable,
                  let forward = chapterTaps.take(key:key,x:x,at:time,timeline:visit.timeline),
                  let target = Chapter.adjacent(engine.surfaceClock,in:engine.chapters,forward:forward),
                  target.seek.isFinite,target.seek >= 0,target.seek < engine.surfaceDuration else { return }
            visit.jump(target,engine:engine)
            engine.showFeedback(.message((forward ? "下一章 · " : "上一章 · ") + String(target.text.prefix(12)),
                                         forward ? "forward.end.fill" : "backward.end.fill"))
        }
        @objc private func doubleTap(_ gesture:UITapGestureRecognizer) {
            guard let view = gesture.view,view.bounds.width > 0,let visit = twice.visit,
                  visit.current(engine),engine.ownsDisplay(controller),gestureRecognizerShouldBegin(gesture) else { return }
            let x = gesture.location(in:view).x / view.bounds.width
            let settings = UserDefaults.standard
            switch PlayerTap.action(x:Double(x),seekEnabled:settings.bool(forKey:"doubleTapSeek"),
                intended:engine.surfaceWillPause,playing:engine.surfacePlaying,buffering:engine.surfaceBuffering,
                backward:settings.integer(forKey:"doubleTapBackwardSeconds"),
                forward:settings.integer(forKey:"doubleTapForwardSeconds"),legacy:settings.integer(forKey:"jumpSeconds")) {
            case .toggle:
                if engine.portraitPager,haptics { ticks.selectionChanged() }
                engine.surfaceToggle(session:visit.session)
            case .seek(let seconds):
                if engine.portraitPager {
                    guard engine.surfaceSeekable else { return }
                    if haptics { ticks.selectionChanged() }
                    engine.surfaceSeek(engine.surfaceClock + Double(seconds),session:visit.session)
                } else if let session = visit.session {
                    guard engine.surfaceSeekable else { return }
                    engine.surfaceSeek(engine.surfaceClock + Double(seconds),session:session)
                } else { engine.doubleTapSeek(seconds,custom:tap.view != nil) }
                engine.showFeedback(.message("\(seconds > 0 ? "+" : "")\(seconds) 秒",
                                             seconds > 0 ? "goforward" : "gobackward"))
            }
        }
        @objc private func move(_ gesture:UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let delta = gesture.translation(in:view)
            if gesture.state == .began {
                lastDistance = 0
                if gesture === wheel {
                    wheelVisit = ChapterSurfaceVisit(engine)
                    wheelAnchor = engine.surfaceClock
                }
            }
            if gesture === wheel {
                defer {
                    if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed { wheelVisit = nil }
                }
                guard let visit = wheelVisit,visit.current(engine),gesturesAvailable,
                      !contacts.multiple,inlinePress == nil,!engine.heldRate.pressing else { wheelVisit = nil; return }
                if let session = visit.session {
                    // Avoid queuing a SOAP Seek on every pointer event.
                    guard gesture.state == .began || gesture.state == .changed || gesture.state == .ended,
                          engine.surfaceSeekable,abs(delta.x) > abs(delta.y),delta.x.isFinite else { return }
                    let target = min(engine.surfaceDuration,max(0,wheelAnchor + Double(delta.x)/3))
                    guard ScreenDrag.commit(start:wheelAnchor,target:target) else { return }
                    engine.showFeedback(.message(Format.clock(Int(target)),"tv"))
                    if gesture.state == .ended { engine.surfaceSeek(target,session:session) }
                    return
                }
                guard gesture.state == .changed || gesture.state == .began else { return }
                if abs(delta.x) > abs(delta.y) && !engine.live {
                    let step = (delta.x-lastDistance)/3
                    if abs(step) >= 1 {
                        lastDistance = delta.x
                        engine.surfaceSeek(engine.surfaceClock + step,session:visit.session)
                        engine.showFeedback(.message(Format.clock(Int(engine.surfaceClock)),"clock"))
                    }
                } else if abs(delta.y) > abs(delta.x) {
                    engine.adjustVolume(Float(-delta.y/350))
                    engine.showFeedback(.volume(PlayerFeedback.percentage(Double(engine.volume)),muted:engine.userMuted))
                    gesture.setTranslation(.zero,in:view)
                    lastDistance = 0
                }
            }
        }
    }
}
