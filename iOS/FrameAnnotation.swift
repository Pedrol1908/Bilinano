// GPL-3.0 · VideoPlayerFrameCaptureHost, PostcardCaptureHintPill
// and VideoFrameAnnotationSheet. Never capture the live view hierarchy.
import SwiftUI
import UIKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import Photos
import CoreTransferable

struct PlayerFramePreview:Identifiable {
    let id = UUID()
    let capturedAt = Date()
    let image:UIImage
    let item:Media
    let scope:HistoryScope
    let positionMS:Int
    let partIDs:[Int]
    let offline:Bool
    let quote:String
    let nearbyDanmaku:[String]
    let output:ObjectIdentifier
    var title:String { item.title }
    var second:Int { positionMS / 1000 }
    @MainActor init(image:UIImage,item:Media,scope:HistoryScope,positionMS:Int,engine:Transport,output:AVPlayerItem) {
        self.image = image
        self.item = item
        self.scope = scope
        self.positionMS = max(0,positionMS)
        self.partIDs = engine.parts.map(\.id)
        self.offline = engine.offline
        self.output = ObjectIdentifier(output)
        let time = Double(positionMS) / 1000
        let subtitles = engine.subtitles
        let a = CaptionDocument.row(subtitles.rows(subtitles.primary),at:time,delay:subtitles.offset)
        let b = CaptionDocument.row(subtitles.rows(subtitles.secondary),at:time,delay:subtitles.offset)
        let nearby = engine.bullets.rows.compactMap { row -> (Double,String)? in
            guard !row.special,abs(row.start-time) <= 5 else { return nil }
            return (row.start,row.rawText)
        }
        let candidates = FrameAnnotationPolicy.nearby(nearby,at:time)
        nearbyDanmaku = candidates
        quote = FrameAnnotationPolicy.quote(primary:a?.text,secondary:b?.text,nearby:candidates)
    }
    @MainActor static func available(_ engine:Transport,library:Library) -> Bool {
        guard let source = engine.source,source.kind == .video,source.cid > 0,source.episodeRestriction == nil,
              library.activeVideo === engine,library.ready,!library.privacy.locked,!library.showLogin,
              engine.ready,engine.firstFrame,!engine.busy,engine.error == nil,!engine.controlsLocked,
              !engine.live,!engine.audioOnly,!engine.inPictureInPicture,!engine.requestingPicture,
              !engine.storySwitching,engine.storyPrompt == nil,!engine.usingProjection,
              !engine.player.isExternalPlaybackActive,!engine.dlna.active,
              engine.player.currentItem?.status == .readyToPlay else { return false }
        // Transport.currentFrame separately awaits AVAsset.hasProtectedContent
        // before constructing the image generator. There is no fallback path.
        return true
    }
    @MainActor func matches(_ engine:Transport,library:Library) -> Bool {
        guard Self.available(engine,library:library),let current = engine.player.currentItem else { return false }
        return output == ObjectIdentifier(current) && engine.source?.key == item.key &&
            scope.accepts(library.historyScope,loggedIn:library.account?.id)
    }
}

private enum FrameInkRenderer {
    typealias Stroke = FrameAnnotationPolicy.Stroke
    static func draw(_ stroke:Stroke,in context:CGContext,size:CGSize) {
        guard let first = stroke.points.first else { return }
        let rgb = stroke.ink.rawValue
        let color = CGColor(red:CGFloat(rgb >> 16 & 255)/255,green:CGFloat(rgb >> 8 & 255)/255,
                            blue:CGFloat(rgb & 255)/255,alpha:1)
        let width = CGFloat(stroke.width(shortSide:Double(min(size.width,size.height))))
        func point(_ sample:FrameAnnotationPolicy.Sample) -> CGPoint {
            CGPoint(x:CGFloat(sample.x)*size.width,y:CGFloat(sample.y)*size.height)
        }
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        let start = point(first)
        if stroke.points.count == 1 {
            context.fillEllipse(in:CGRect(x:start.x-width/2,y:start.y-width/2,width:width,height:width))
            return
        }
        context.beginPath()
        context.move(to:start)
        var previous = start
        for sample in stroke.points.dropFirst() {
            let next = point(sample)
            context.addQuadCurve(to:CGPoint(x:(previous.x+next.x)/2,y:(previous.y+next.y)/2),control:previous)
            previous = next
        }
        context.addLine(to:previous)
        context.strokePath()
    }
}

// The canvas and exported bitmap share the same normalized paths. Encode
// on a dedicated actor so that a 4K PNG never blocks the transport's clock.
private actor FrameInkEncoder {
    static let shared = FrameInkEncoder()
    func encode(_ source:CGImage,strokes:[FrameAnnotationPolicy.Stroke]) throws -> Data {
        try Task.checkCancellation()
        let width = source.width,height = source.height
        guard width > 0,height > 0,width <= 3840,height <= 3840 else { throw Failure("截图尺寸不可用") }
        let output:CGImage
        if strokes.isEmpty { output = source }
        else {
            guard let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                        space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Failure("无法合成截图，请稍后重试") }
            let size = CGSize(width:width,height:height)
            ctx.draw(source,in:CGRect(origin:.zero,size:size))
            ctx.translateBy(x:0,y:size.height)
            ctx.scaleBy(x:1,y:-1)
            for stroke in strokes {
                try Task.checkCancellation()
                FrameInkRenderer.draw(stroke,in:ctx,size:size)
            }
            guard let image = ctx.makeImage() else { throw Failure("无法生成批注图") }
            output = image
        }
        try Task.checkCancellation()
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil)
        else { throw Failure("无法创建 PNG 文件") }
        CGImageDestinationAddImage(destination,output,nil)
        guard CGImageDestinationFinalize(destination),bytes.length > 0 else { throw Failure("无法导出 PNG 文件") }
        return bytes as Data
    }
}

private struct FrameSharePNG:Transferable {
    let image:CGImage
    let saved:Data?
    let valid:@MainActor @Sendable () -> Bool
    static var transferRepresentation:some TransferRepresentation {
        DataRepresentation(exportedContentType:.png) { (value:FrameSharePNG) in
            guard await value.valid() else { throw CancellationError() }
            let result:Data
            if let saved = value.saved { result = saved }
            else { result = try await FrameInkEncoder.shared.encode(value.image,strokes:[]) }
            guard !Task.isCancelled,await value.valid() else { throw CancellationError() }
            return result
        }
    }
}

private struct FrameInkCanvas:UIViewRepresentable {
    typealias Policy = FrameAnnotationPolicy
    let ink:Policy.Ink
    let tip:Policy.Tip
    let strokes:[Policy.Stroke]
    let commit:(Policy.Stroke) -> Void
    let drawing:(Bool) -> Void
    func makeUIView(context:Context) -> Surface {
        let surface = Surface()
        surface.isOpaque = false
        surface.backgroundColor = .clear
        surface.contentMode = .redraw
        surface.isMultipleTouchEnabled = false
        surface.isExclusiveTouch = true
        return surface
    }
    func updateUIView(_ view:Surface,context:Context) {
        view.ink = ink
        view.tip = tip
        view.strokes = strokes
        view.commit = commit
        view.drawing = drawing
        view.setNeedsDisplay()
    }
    final class Surface:UIView {
        var ink = Policy.Ink.red
        var tip = Policy.Tip.medium
        var strokes:[Policy.Stroke] = []
        var commit:((Policy.Stroke) -> Void)?
        var drawing:((Bool) -> Void)?
        private var active:UITouch?
        private var live:Policy.Stroke?
        private func append(_ touch:UITouch) {
            let location = touch.preciseLocation(in:self)
            let pressure = touch.type == .pencil && touch.maximumPossibleForce > 0
                ? Double(touch.force / touch.maximumPossibleForce) : nil
            guard let sample = Policy.Sample(x:location.x,y:location.y,width:bounds.width,height:bounds.height,
                                             pressure:pressure) else { return }
            if let last = live?.points.last,last.x == sample.x,last.y == sample.y { return }
            live?.points.append(sample)
            setNeedsDisplay()
        }
        override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard active == nil,let touch = touches.first else { return }
            active = touch
            live = Policy.Stroke(ink:ink,tip:tip,points:[])
            drawing?(true)
            append(touch)
        }
        override func touchesMoved(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard let active,touches.contains(active) else { return }
            for sample in event?.coalescedTouches(for:active) ?? [active] { append(sample) }
        }
        override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
            guard let active,touches.contains(active) else { return }
            append(active)
            let stroke = live
            finish()
            if let stroke,!stroke.points.isEmpty { commit?(stroke) }
        }
        override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) { finish() }
        private func finish() {
            active = nil
            live = nil
            drawing?(false)
            setNeedsDisplay()
        }
        override func draw(_ rect:CGRect) {
            guard let ctx = UIGraphicsGetCurrentContext() else { return }
            ctx.clear(bounds)
            for stroke in strokes { FrameInkRenderer.draw(stroke,in:ctx,size:bounds.size) }
            if let live { FrameInkRenderer.draw(live,in:ctx,size:bounds.size) }
        }
    }
}

private struct FrameAnnotationEditor:View {
    typealias Policy = FrameAnnotationPolicy
    let capture:PlayerFramePreview
    let valid:() -> Bool
    let addNote:(String,String) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var strokes:[Policy.Stroke] = []
    @State private var tip = Policy.Tip.medium
    @State private var ink = Policy.Ink.red
    @State private var drawing = false
    @State private var request:UUID?
    @State private var saved:Data?
    @State private var message:String?
    private var busy:Bool { drawing || request != nil }
    private func save(_ id:UUID) async {
        defer { if request == id { request = nil } }
        guard valid(),request == id,!drawing,let original = capture.image.cgImage else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
        guard !Task.isCancelled,valid(),request == id else { return }
        guard status == .authorized || status == .limited else {
            message = "请在系统设置中允许添加照片后重试。"
            return
        }
        do {
            let png = try await FrameInkEncoder.shared.encode(original,strokes:strokes)
            // The permission dialog may still be leaving. Never initiate
            // a write after a background transition or a change of source.
            while UIApplication.shared.applicationState == .inactive {
                try await Task.sleep(for:.milliseconds(100))
            }
            guard !Task.isCancelled,valid(),request == id,UIApplication.shared.applicationState == .active else { return }
            let filename = "BiliPai-\(capture.item.cid)-\(capture.positionMS)-note.png"
            try await PHPhotoLibrary.shared().performChanges {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = filename
                options.uniformTypeIdentifier = UTType.png.identifier
                PHAssetCreationRequest.forAsset().addResource(with:.photo,data:png,options:options)
            }
            guard !Task.isCancelled,valid(),request == id else { return }
            saved = png
            message = "已保存到相册"
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled,valid(),request == id else { return }
            message = "无法保存批注图，请检查相册权限和可用空间。"
        }
    }
    private var palette:some View {
        HStack(spacing:0) {
            ForEach(Policy.Ink.allCases,id:\.self) { color in
                Button { ink = color } label: {
                    Circle().fill(Color(pai:color.rawValue)).frame(width:25,height:25)
                        .overlay { Circle().strokeBorder(.black.opacity(0.22),lineWidth:1) }
                        .overlay {
                            if ink == color {
                                Image(systemName:"checkmark").font(.caption.bold())
                                    .foregroundStyle(color == .white || color == .yellow ? Color.black : Color.white)
                            }
                        }
                        .frame(width:44,height:44)
                }
                .accessibilityLabel(color.name)
                .accessibilityAddTraits(ink == color ? .isSelected : [])
            }
        }
    }
    private var widths:some View {
        Picker("画笔粗细",selection:$tip) {
            ForEach(Policy.Tip.allCases,id:\.self) { tip in Text(tip.name).tag(tip) }
        }.pickerStyle(.segmented).frame(minWidth:112,maxWidth:180)
    }
    private var actions:some View {
        HStack(spacing:10) {
            if let saved,let image = capture.image.cgImage {
                let share = FrameSharePNG(image:image,saved:saved,valid:{ valid() })
                ShareLink(item:share,preview:SharePreview("批注截图")) {
                    Label("分享批注",systemImage:"square.and.arrow.up")
                }.buttonStyle(.bordered)
            } else {
                Button {
                    guard valid(),!busy,phase == .active else { return }
                    request = UUID()
                } label: {
                    if request != nil { ProgressView("正在保存") }
                    else { Label("存入相册",systemImage:"square.and.arrow.down") }
                }.buttonStyle(.bordered)
            }
            Button {
                guard valid(),!busy,phase == .active else { return }
                let title = capture.quote.or("画面批注记录（" + Format.clock(capture.second) + "）")
                let status = saved == nil ? "批注画面" : "已保存批注画面"
                addNote(title,status + "（共 \(strokes.count) 笔标注）")
            } label: { Label("记入笔记",systemImage:"note.text.badge.plus") }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("记录时间点、摘录与笔数，图片请单独存入相册")
        }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
    }
    var body:some View {
        VStack(spacing:8) {
            Image(uiImage:capture.image).resizable().scaledToFit()
                .accessibilityLabel("待批注的视频画面")
                .overlay {
                    FrameInkCanvas(ink:ink,tip:tip,strokes:strokes,commit:{ line in
                        guard valid(),request == nil else { return }
                        saved = nil
                        strokes.append(line)
                    },drawing:{ drawing = $0 })
                    .allowsHitTesting(request == nil && phase == .active)
                }
                .clipped()
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(.black)
            ViewThatFits(in:.horizontal) {
                HStack(spacing:12) { palette; widths; actions }
                VStack(spacing:8) {
                    HStack(spacing:6) { palette; widths }
                    actions
                }
            }
            .disabled(busy)
            .padding(.horizontal,8)
            .padding(.bottom,8)
        }
        .navigationTitle("批注 · " + Format.clock(capture.second))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
        .toolbar {
            ToolbarItemGroup(placement:.topBarTrailing) {
                Button("撤销",systemImage:"arrow.uturn.backward") {
                    guard !strokes.isEmpty,!busy else { return }
                    strokes.removeLast()
                    saved = nil
                }.disabled(strokes.isEmpty || busy)
                Button("清空",systemImage:"trash") {
                    strokes.removeAll()
                    saved = nil
                }.disabled(strokes.isEmpty || busy)
            }
        }
        .task(id:request) { if let request { await save(request) } }
        .problem($message)
    }
}

struct PlayerFrameSheet:View {
    let capture:PlayerFramePreview
    let valid:() -> Bool
    let commit:(String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(Library.self) private var library
    @State private var path:[Route] = []
    @State private var note = ""
    @State private var moodNote = ""
    @State private var cloud:FrameNotePolicy.Draft?
    @State private var finished = false
    private enum Route:Hashable { case ink,ocr,postcard,note }
    private func addNote(_ quote:String,_ mood:String) {
        guard valid(),phase == .active,!finished,path.last != .note else { return }
        note = quote
        moodNote = mood
        path.append(.note)
    }
    private var localNote:String {
        [note.trimmed,moodNote.trimmed].filter { !$0.isEmpty }.joined(separator:"\n\n")
    }
    private var insertion:FrameNotePolicy.Draft? {
        guard !capture.offline,valid(),capture.scope.accepts(library.historyScope,loggedIn:library.account?.id)
        else { return nil }
        return FrameNotePolicy.Draft(id:capture.id,scope:capture.scope,aid:capture.item.aid,
            cid:capture.item.cid,positionMS:capture.positionMS,parts:capture.partIDs,quote:note,mood:moodNote)
    }
    private var confirmNote:some View {
        Form {
            Section {
                TextField("台词或摘录",text:$note,axis:.vertical).lineLimit(3...12)
                TextField("心情或批注",text:$moodNote,axis:.vertical).lineLimit(2...6)
            } header: {
                Text(Format.clock(capture.second) + " · " + capture.title)
            } footer: {
                Text("只带入文字和截图时的播放位置，不上传图片。")
            }
            Section {
                Button("保存到本机笔记",systemImage:"iphone") {
                    guard valid(),phase == .active,!localNote.isEmpty,!finished else { return }
                    finished = true
                    commit(localNote)
                }.disabled(localNote.isEmpty || finished)
                Button("加入私有笔记草稿",systemImage:"note.text.badge.plus") {
                    guard valid(),phase == .active,!finished,cloud == nil,let insertion else { return }
                    cloud = insertion
                }.disabled(insertion == nil || finished)
            } footer: {
                if capture.offline { Text("离线播放时可保存到本机。") }
                else if library.account == nil { Text("登录后可编辑云端私有笔记。") }
                else if insertion?.shortened == true {
                    Text("云端引用和心情各保留最多 160 个字符，超长部分会截短。本机笔记保留完整文字。")
                } else { Text("私有笔记会先打开编辑器，点保存后才写入云端。") }
            }
        }
        .navigationTitle("记录这一刻").navigationBarTitleDisplayMode(.inline)
        .sheet(item:$cloud) { draft in
            VideoNoteSheet(item:capture.item,time:capture.second,frameDraft:draft,frameValid:valid)
        }
    }
    private var entry:some View {
        GeometryReader { screen in
            ScrollView {
                VStack(spacing:14) {
                    Image(uiImage:capture.image).resizable().scaledToFit()
                        .frame(maxHeight:max(130,screen.size.height * 0.60))
                        .accessibilityLabel("视频截图")
                    Text(capture.title).font(.subheadline).lineLimit(2)
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:132),spacing:10)],spacing:10) {
                        Button { addNote(capture.quote,"") } label: {
                            Label("记笔记",systemImage:"note.text.badge.plus")
                        }
                        NavigationLink(value:Route.ink) { Label("画面批注",systemImage:"pencil.tip.crop.circle") }
                        NavigationLink(value:Route.ocr) { Label("提取文字",systemImage:"text.viewfinder") }
                        NavigationLink(value:Route.postcard) { Label("明信片",systemImage:"photo.on.rectangle") }
                        if let image = capture.image.cgImage {
                            let file = FrameSharePNG(image:image,saved:nil,valid:{ valid() })
                            ShareLink(item:file,preview:SharePreview(capture.title,image:Image(uiImage:capture.image))) {
                                Label("分享原图",systemImage:"square.and.arrow.up")
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }.frame(maxWidth:.infinity).padding()
            }
        }
        .navigationTitle("视频截图 · " + Format.clock(capture.second))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
    }
    var body:some View {
        let current = valid()
        NavigationStack(path:$path) {
            entry.navigationDestination(for:Route.self) { route in
                switch route {
                case .ink: FrameAnnotationEditor(capture:capture,valid:valid,addNote:addNote)
                case .ocr: PlayerFrameOCRView(capture:capture,valid:valid,addNote:addNote)
                case .postcard: PlayerFramePostcardView(capture:capture,valid:valid,addNote:addNote)
                case .note: confirmNote
                }
            }
        }
        .opacity(current && (!library.privacy.enabled || phase == .active) ? 1 : 0)
        .allowsHitTesting(current && phase == .active)
        .onChange(of:current,initial:true) { if !current { dismiss() } }
    }
}
