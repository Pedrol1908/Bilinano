// GPL-3.0 · LiveRoomPreferences, LiveDanmakuOverlay and LiveDanmakuRenderPolicy.
import SwiftUI
import AVKit
import CoreVideo

struct LiveBulletSource:Equatable {
    let chat:LiveChat
    let scope:HistoryScope
    let room:Int
    let landscape:Bool
    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.chat === rhs.chat && lhs.scope == rhs.scope && lhs.room == rhs.room && lhs.landscape == rhs.landscape
    }
}

private struct LiveBulletSettings:DynamicProperty {
    @AppStorage(LiveBulletProfiles.key) var profiles = LiveBulletProfiles()
    @AppStorage("dmScale") var scale = 1.0
    @AppStorage("opacity") var opacity = 0.9
    @AppStorage("dmDuration") var duration = DanmakuFlow.defaultScroll
    @AppStorage("dmStaticDuration") var pinned = DanmakuFlow.defaultPinned
    @AppStorage("dmSpeed") var speed = 1.0
    @AppStorage("dmFixedVelocity") var fixed = false
    @AppStorage("dmStaticToScroll") var moving = false
    @AppStorage("dmTop") var top = false
    @AppStorage("dmBottom") var bottom = false
    @AppStorage("dmScroll") var scroll = false
    @AppStorage("dmColor") var color = false
    @AppStorage("dmFontWeight") var weight = DanmakuTypeface.standard
    @AppStorage("dmArea") var area = 1.0
    @AppStorage("dmLineHeight") var spacing = 1.2
    var legacy:LiveBulletStyle {
        LiveBulletStyle(scale:scale,opacity:opacity,speed:speed,duration:duration,pinned:pinned,
                        fixed:fixed,moving:moving,hideScroll:scroll,hideTop:top,hideBottom:bottom,
                        hideColor:color,area:area,spacing:spacing)
    }
    func resolve(wide:Bool,full:Bool) -> LiveBulletStyle {
        profiles.resolve(wide:wide,full:full,legacy:legacy)
    }
    func scoped<T>(_ path:WritableKeyPath<LiveBulletProfiles.Slot,T?>,_ wide:Bool,_ fallback:T) -> Binding<T> {
        Binding(get:{
            let current = wide ? profiles.landscape : profiles.portrait
            return current[keyPath:path] ?? fallback
        },set:{ value in
            var next = profiles
            if wide { next.landscape[keyPath:path] = value }
            else { next.portrait[keyPath:path] = value }
            profiles = next
        })
    }
    func size(_ full:Bool) -> Binding<Double> {
        Binding(get:{ resolve(wide:full,full:full).scale },set:{ value in
            var next = profiles
            next.setScale(value,full:full,legacy:legacy)
            profiles = next
        })
    }
}

struct LiveBulletControls:View {
    let landscape:Bool
    @State private var editing:Bool?
    private var settings = LiveBulletSettings()
    init(landscape:Bool) { self.landscape = landscape }
    private var wide:Bool { editing ?? landscape }
    private var current:LiveBulletStyle { settings.resolve(wide:wide,full:false) }
    private func slider(_ title:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,step:Double,
                        suffix:String = "%") -> some View {
        let amount = LiveBulletStyle.clamp(value.wrappedValue,range,fallback:range.lowerBound)
        let label = suffix == "%" ? "\(Int((amount*100).rounded()))%" :
            String(format:step < 1 ? "%.1f" : "%.0f",amount) + suffix
        return VStack(alignment:.leading,spacing:4) {
            LabeledContent(title,value:label)
            Slider(value:Binding(get:{ amount },set:{ value.wrappedValue = $0 }),in:range,step:step)
                .accessibilityLabel(title).accessibilityValue(label)
        }
    }
    private var shared:some View {
        DisclosureGroup("共用样式") {
            slider("显示区域",settings.$area,0.25...1,step:0.25)
            Stepper(value:settings.$weight,in:1...9) {
                Text("弹幕字重 \(settings.weight)").fontWeight(DanmakuTypeface.weight(settings.weight))
            }
            slider("直播弹幕行距",settings.$spacing,1...3,step:0.1,suffix:" 倍")
            BulletContrastControls(live:true)
        }
    }
    private var timing:some View {
        let style = current
        return DisclosureGroup("时长与密度") {
            slider("滚动时长",settings.scoped(\.duration,wide,style.duration),1...50,step:1,suffix:" 秒")
            slider("固定时长",settings.scoped(\.pinned,wide,style.pinned),1...50,step:1,suffix:" 秒")
            Toggle("密集模式",isOn:settings.scoped(\.massive,wide,style.massive))
            Toggle("固定弹幕转滚动",isOn:settings.scoped(\.moving,wide,style.moving))
            Toggle("固定滚动速度",isOn:settings.scoped(\.fixed,wide,style.fixed))
        }
    }
    private var filters:some View {
        let style = current
        return DisclosureGroup("隐藏类型") {
            Toggle("滚动弹幕",isOn:settings.scoped(\.hideScroll,wide,style.hideScroll))
            Toggle("顶部弹幕",isOn:settings.scoped(\.hideTop,wide,style.hideTop))
            Toggle("底部弹幕",isOn:settings.scoped(\.hideBottom,wide,style.hideBottom))
            Toggle("彩色弹幕",isOn:settings.scoped(\.hideColor,wide,style.hideColor))
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            slider("非全屏字号",settings.size(false),0.5...2.5,step:0.01)
            slider("全屏字号",settings.size(true),0.5...2.5,step:0.01)
            shared
            Divider()
            Picker("窗口方向",selection:Binding(get:{ wide },set:{ editing = $0 })) {
                Text("竖屏").tag(false)
                Text("横屏").tag(true)
            }.pickerStyle(.segmented)
            Text("以下选项按窗口方向保存。透明度只设置一侧时，另一侧会沿用该值。")
                .font(.footnote).foregroundStyle(.secondary)
            slider("不透明度",settings.scoped(\.opacity,wide,current.opacity),0...1,step:0.01)
            slider("滚动速度",settings.scoped(\.speed,wide,current.speed),0.5...3,step:0.01)
            timing
            filters
            if settings.profiles != LiveBulletProfiles() {
                Button("直播字号和横竖屏选项恢复跟随视频") { settings.profiles = LiveBulletProfiles() }
                    .font(.footnote)
            }
        }
        .onChange(of:landscape) { editing = nil }
    }
}

struct LiveBulletDisplay:View {
    let source:LiveBulletSource
    let engine:Transport
    @AppStorage("liveDanmaku") private var enabled = true
    private var settings = LiveBulletSettings()
    @State private var fullscreenWide:Bool?
    init(source:LiveBulletSource, engine:Transport) {
        self.source = source
        self.engine = engine
    }
    var body:some View {
        if enabled,source.room > 0,source.chat.inputRoom == source.room,source.chat.session == source.scope,
           source.chat.connected,engine.playing,!engine.buffering {
            let full = engine.inFullScreen
            let wide = full ? (fullscreenWide ?? source.landscape) : source.landscape
            let style = settings.resolve(wide:wide,full:full)
            LiveBulletRows(source:source,engine:engine,style:style)
                .id(source.room)
                .onGeometryChange(for:Bool?.self) { proxy in
                    full && proxy.size.width > 1 && proxy.size.height > 1 ? proxy.size.width > proxy.size.height : nil
                } action: { fullscreenWide = $0 }
                .clipped().allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct LiveBulletRows:View {
    let source:LiveBulletSource
    let engine:Transport
    @AppStorage private var level:Int
    @AppStorage private var members:Bool
    @AppStorage private var hideImages:Bool
    @AppStorage private var blocked:String
    @AppStorage("dmWords") private var words = ""
    let style:LiveBulletStyle
    @AppStorage("dmTextColor") private var configuredColor = DanmakuContrast.original
    @Environment(\.displayScale) private var displayScale
    @State private var mounted = ProcessInfo.processInfo.systemUptime
    @State private var expired = 0.0
    @State private var sample:(item:ObjectIdentifier,light:Bool)?

    init(source:LiveBulletSource,engine:Transport,style:LiveBulletStyle) {
        self.style = style
        self.source = source
        self.engine = engine
        let owner = source.scope.primary
        _level = AppStorage(wrappedValue:0,"liveLevel-\(owner)")
        _members = AppStorage(wrappedValue:false,"liveMembers-\(owner)")
        _hideImages = AppStorage(wrappedValue:false,"liveHideImages-\(owner)")
        _blocked = AppStorage(wrappedValue:"","liveBlocked-\(owner)")
    }
    // The room is already bounded at 120 entries. Rebuild the live snapshot
    // on arrivals or filter changes only. History has no monotonic start time.
    private func visible() -> [Bullet] {
        let owner = source.scope.primary
        let excluded = Set(blocked.split(separator:",").compactMap { Int($0) })
        let room = BulletFilter("",top:false,bottom:false,scroll:false,color:false)
        let types = BulletFilter("",top:style.hideTop,bottom:style.hideBottom,
                                 scroll:style.hideScroll,color:style.hideColor)
        let rules = DanmakuRules.parse(words).compactMap(DanmakuRules.matcher)
        let removed = source.chat.removed
        return source.chat.lines.compactMap { line -> Bullet? in
            guard !removed.contains(line.id),let row = line.overlayRow(since:mounted,owner:owner,filter:types),
                  line.allows(owner:owner,words:room,blocked:excluded,minLevel:level,formal:members,hideImages:hideImages)
            else { return nil }
            let user = line.uid > 0 ? String(line.uid) : ""
            guard !rules.contains(where:{ $0.matches(line.text,userHash:user) }) else { return nil }
            return row
        }
    }
    private struct Run:Equatable {
        let item:ObjectIdentifier
        let area:Double
        let flipped:Bool
    }
    private var run:Run? {
        guard configuredColor == DanmakuContrast.automatic,let item = engine.player.currentItem,
              ProcessInfo.processInfo.thermalState != .critical else { return nil }
        return Run(item:ObjectIdentifier(item),area:style.share,flipped:engine.videoFlip.vertical)
    }
    private func sampleLight(_ run:Run?) async {
        guard !Task.isCancelled else { return }
        sample = nil
        guard let run,let item = engine.player.currentItem,ObjectIdentifier(item) == run.item,
              (try? await item.asset.load(.hasProtectedContent)) == false,!Task.isCancelled else { return }
        var transform = CGAffineTransform.identity
        if let track = try? await item.asset.loadTracks(withMediaType:.video).first {
            transform = (try? await track.load(.preferredTransform)) ?? .identity
        }
        guard !Task.isCancelled,item === engine.player.currentItem,item.status == .readyToPlay else { return }
        let reader = DanmakuLumaReader()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes:CVPixelBufferAttributes())
        output.suppressesPlayerRendering = false
        item.add(output)
        defer { if item.outputs.contains(where:{ $0 === output }) { item.remove(output) } }
        while !Task.isCancelled,item === engine.player.currentItem,item.status == .readyToPlay,
              ProcessInfo.processInfo.thermalState != .critical {
            let time = item.currentTime()
            if time.isNumeric,let buffer = output.pixelBufferAndDisplayTime(forItemTime:time).pixelBuffer,
               let luma = await reader.measure(buffer,transform:transform,area:run.area,flipped:run.flipped) {
                guard !Task.isCancelled,item === engine.player.currentItem else { return }
                let light = DanmakuContrast.light(luma,previous:sample?.light == true)
                if sample?.light != light { sample = (run.item,light) }
            }
            do { try await Task.sleep(for:.milliseconds(DanmakuContrast.interval)) } catch { return }
        }
    }
    var body:some View {
        let rows = visible()
        if let last = rows.last {
            let snapshot = BulletSnapshot(rows:rows)
            let page = BulletPresentation(revision:snapshot.revision,options:BulletOptions(merge:false),
                standard:rows,hot:HotDanmakuPolicy.Index([]),
                advanced:TimedDanmakuWindow<Bullet>([]) { _ in (.nan,.nan) })
            let flow = style.flow(displayScale:Double(displayScale))
            let key = run
            let light = key != nil && key?.item == sample?.item && sample?.light == true
            GeometryReader { geometry in
                let deadline = last.start + flow.timing(width:Double(geometry.size.width)).lookback
                if deadline > expired,deadline > ProcessInfo.processInfo.systemUptime {
                    TimelineView(.animation) { _ in
                        BulletOverlay(snapshot:snapshot,time:ProcessInfo.processInfo.systemUptime,
                            chrome:engine.bulletChrome,lightBackground:light,livePresentation:page,liveStyle:style)
                    }
                    .task(id:key) { await sampleLight(key) }
                    .task(id:deadline) {
                        let delay = max(0,deadline - ProcessInfo.processInfo.systemUptime)
                        do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                        if !Task.isCancelled { expired = deadline }
                    }
                }
            }
        }
    }
}
