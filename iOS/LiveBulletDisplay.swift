// GPL-3.0 · LiveRoomPreferences, LiveDanmakuOverlay and LiveDanmakuRenderPolicy.
import SwiftUI
import AVKit
import CoreVideo

struct LiveBulletSource:Equatable {
    let chat:LiveChat
    let scope:HistoryScope
    let room:Int
    static func == (lhs:Self,rhs:Self) -> Bool {
        lhs.chat === rhs.chat && lhs.scope == rhs.scope && lhs.room == rhs.room
    }
    static func area(_ raw:Double) -> Double { raw.isFinite ? min(1,max(0.25,raw)) : 1 }
}

struct LiveBulletDisplay:View {
    let source:LiveBulletSource
    let engine:Transport
    @AppStorage("liveDanmaku") private var enabled = true
    var body:some View {
        if enabled,source.room > 0,source.chat.inputRoom == source.room,source.chat.session == source.scope,
           source.chat.connected,engine.playing,!engine.buffering {
            LiveBulletRows(source:source,engine:engine)
                .id(source.room)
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
    @AppStorage("dmTop") private var top = false
    @AppStorage("dmBottom") private var bottom = false
    @AppStorage("dmScroll") private var scroll = false
    @AppStorage("dmColor") private var color = false
    @AppStorage("dmArea") private var area = 1.0
    @AppStorage("dmTextColor") private var configuredColor = DanmakuContrast.original
    @AppStorage("dmDuration") private var duration = DanmakuFlow.defaultScroll
    @AppStorage("dmStaticDuration") private var pinnedDuration = DanmakuFlow.defaultPinned
    @AppStorage("dmSpeed") private var speed = 1.0
    @AppStorage("dmFixedVelocity") private var fixed = false
    @AppStorage("dmStaticToScroll") private var moving = false
    @Environment(\.displayScale) private var displayScale
    @State private var mounted = ProcessInfo.processInfo.systemUptime
    @State private var expired = 0.0
    @State private var sample:(item:ObjectIdentifier,light:Bool)?

    init(source:LiveBulletSource,engine:Transport) {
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
        let types = BulletFilter("",top:top,bottom:bottom,scroll:scroll,color:color)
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
        return Run(item:ObjectIdentifier(item),area:LiveBulletSource.area(area),flipped:engine.videoFlip.vertical)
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
            let flow = DanmakuFlow(duration:duration,pinnedDuration:pinnedDuration,speedFactor:speed,
                fixedVelocity:fixed,staticToScroll:moving,displayScale:Double(displayScale))
            let key = run
            let light = key != nil && key?.item == sample?.item && sample?.light == true
            GeometryReader { geometry in
                let deadline = last.start + flow.timing(width:Double(geometry.size.width)).lookback
                if deadline > expired,deadline > ProcessInfo.processInfo.systemUptime {
                    TimelineView(.animation) { _ in
                        BulletOverlay(snapshot:snapshot,time:ProcessInfo.processInfo.systemUptime,
                            chrome:engine.bulletChrome,lightBackground:light,livePresentation:page)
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
