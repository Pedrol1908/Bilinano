// GPL-3.0 · ShareImagePreviewSheet, ShareImageRenderer and ReplyShareContext (BiliPai 700)
import SwiftUI
import Photos
import CoreImage.CIFilterBuiltins

private struct VideoReplySourceKey:EnvironmentKey {
    static let defaultValue:ReplySharePolicy.Source? = nil
}
extension EnvironmentValues {
    var videoReplySource:ReplySharePolicy.Source? {
        get { self[VideoReplySourceKey.self] }
        set { self[VideoReplySourceKey.self] = newValue }
    }
}

@MainActor private final class ReplyShareCanvas {
    enum Failure:LocalizedError {
        case picture,limit,encoding
        var errorDescription:String? {
            switch self {
            case .picture: return "部分图片加载失败，请重试以导出完整内容。"
            case .limit: return "评论内容超过单次图片导出上限。"
            case .encoding: return "生成评论图片失败，请重试。"
            }
        }
    }
    private let paper,ink,muted:UIColor
    private let width:CGFloat = 976
    private let bottom:CGFloat = 5948
    private var y:CGFloat = 52
    private var layers = [(CGContext) -> Void]()
    private var pages = [Data]()
    private var bytes = 0
    init(dark:Bool) {
        paper = dark ? UIColor(white:0.09,alpha:1) : .white
        ink = UIColor(white:dark ? 0.93 : 0.09,alpha:1)
        muted = UIColor(white:dark ? 0.72 : 0.40,alpha:1)
    }
    private func flush() throws {
        try Task.checkCancellation()
        guard !layers.isEmpty else { return }
        guard pages.count < 10 else { throw Failure.limit }
        let size = CGSize(width:1080,height:min(6000,ceil(y)+52))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let data = autoreleasepool {
            UIGraphicsImageRenderer(size:size,format:format).pngData { renderer in
                paper.setFill()
                renderer.fill(CGRect(origin:.zero,size:size))
                for draw in layers { draw(renderer.cgContext) }
            }
        }
        guard !data.isEmpty else { throw Failure.encoding }
        bytes += data.count
        guard bytes <= 48*1024*1024 else { throw Failure.limit }
        pages.append(data)
        layers.removeAll()
        y = 52
    }
    private func image(_ path:String,pixels:Int) async throws -> UIImage {
        try Task.checkCancellation()
        guard let url = CreatorAppearance.image(path),
              let result = await CardImages.shared.image(url,pixels:pixels,creator:true),
              result.size.width > 0,result.size.height > 0 else { throw Failure.picture }
        try Task.checkCancellation()
        return result
    }
    private func author(_ doc:ReplySharePolicy.Document) async throws {
        let avatar:UIImage?
        if doc.avatar.isEmpty { avatar = nil }
        else { avatar = try await image(doc.avatar,pixels:128) }
        let left:CGFloat = avatar == nil ? 52 : 158
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string:doc.author,attributes:[.font:UIFont.boldSystemFont(ofSize:38),
            .foregroundColor:ink,.paragraphStyle:style])
        let meta = NSAttributedString(string:doc.metadata,attributes:[.font:UIFont.systemFont(ofSize:27),.foregroundColor:muted])
        layers.append { context in
            if let avatar {
                let box = CGRect(x:52,y:52,width:84,height:84)
                context.saveGState()
                context.addEllipse(in:box)
                context.clip()
                avatar.draw(in:box)
                context.restoreGState()
            }
            name.draw(in:CGRect(x:left,y:52,width:1028-left,height:48))
            meta.draw(at:CGPoint(x:left,y:103))
        }
        y += 112
    }
    private func text(_ body:String,heading:Bool = false,emotes:[String:String] = [:]) async throws {
        guard !body.isEmpty else { return }
        let font = heading ? UIFont.boldSystemFont(ofSize:48) : UIFont.systemFont(ofSize:40)
        let string = NSMutableAttributedString(string:body,attributes:[.font:font,.foregroundColor:ink])
        var count = 0
        for key in emotes.keys.sorted(by:{ $0.count > $1.count }) {
            guard let url = emotes[key] else { continue }
            let icon = try await image(url,pixels:80)
            var start = 0
            while start < string.length {
                let area = NSRange(location:start,length:string.length-start)
                let range = (string.string as NSString).range(of:key,options:.literal,range:area)
                if range.location == NSNotFound { break }
                count += 1
                guard count <= 512 else { throw Failure.limit }
                let attachment = NSTextAttachment()
                attachment.image = icon
                attachment.bounds = CGRect(x:0,y:-10,width:52,height:52)
                string.replaceCharacters(in:range,with:NSAttributedString(attachment:attachment))
                start = range.location + 1
            }
        }
        // Keep each shaped line intact, including surrogate pairs and inline emotes.
        let storage = NSTextStorage(attributedString:string)
        let layout = NSLayoutManager()
        let box = NSTextContainer(size:CGSize(width:width,height:CGFloat.greatestFiniteMagnitude))
        box.lineFragmentPadding = 0
        layout.addTextContainer(box)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(for:box)
        var index = glyphs.location
        while index < NSMaxRange(glyphs) {
            var line = NSRange(location:0,length:0)
            let rect = layout.lineFragmentRect(forGlyphAt:index,effectiveRange:&line)
            guard NSMaxRange(line) > index,rect.height.isFinite,rect.height > 0,rect.height <= 5900 else { throw Failure.encoding }
            if y + ceil(rect.height) > bottom { try flush(); await Task.yield() }
            let point = CGPoint(x:52,y:y-rect.minY)
            layers.append { [storage,line] _ in
                withExtendedLifetime(storage) { layout.drawGlyphs(forGlyphRange:line,at:point) }
            }
            y += ceil(rect.height) + 12
            index = NSMaxRange(line)
        }
        y += 16
    }
    private func picture(_ path:String) async throws {
        let picture = try await image(path,pixels:1536)
        let height = ceil(width * picture.size.height / picture.size.width)
        guard height.isFinite,height > 0,height <= 58_960 else { throw Failure.limit }
        if y+height > bottom,height <= bottom-52 { try flush(); await Task.yield() }
        var part:CGFloat = 0
        while part < height {
            if y >= bottom { try flush(); await Task.yield() }
            let take = min(bottom-y,height-part)
            let clip = CGRect(x:52,y:y,width:width,height:take)
            let full = CGRect(x:52,y:y-part,width:width,height:height)
            layers.append { context in
                context.saveGState()
                context.clip(to:clip)
                picture.draw(in:full)
                context.restoreGState()
            }
            part += take
            y += take
        }
        y += 28
    }
    private func footer(_ doc:ReplySharePolicy.Document) throws {
        if y+208 > bottom { try flush() }
        let qr = CIFilter.qrCodeGenerator()
        qr.message = Data(doc.address.absoluteString.utf8)
        qr.correctionLevel = "M"
        guard let output = qr.outputImage,let cg = CIContext().createCGImage(output,from:output.extent) else { throw Failure.encoding }
        let scale = 180 / (cg.width+8)
        guard scale >= 1 else { throw Failure.encoding }
        let size = CGFloat(cg.width*scale)
        let pad = floor((180-size)/2)
        let box = CGRect(x:848,y:y+14,width:180,height:180)
        let title = NSAttributedString(string:"识别二维码，查看评论",attributes:[.font:UIFont.systemFont(ofSize:34),.foregroundColor:ink])
        let stamp = NSAttributedString(string:"BiliPai · "+doc.generated,attributes:[.font:UIFont.systemFont(ofSize:27),.foregroundColor:muted])
        layers.append { context in
            title.draw(at:CGPoint(x:52,y:box.minY+42))
            stamp.draw(at:CGPoint(x:52,y:box.minY+105))
            context.saveGState()
            context.setFillColor(UIColor.white.cgColor)
            context.fill(box)
            context.interpolationQuality = .none
            UIImage(cgImage:cg).draw(in:CGRect(x:box.minX+pad,y:box.minY+pad,width:size,height:size))
            context.restoreGState()
        }
        y += 208
    }
    func render(_ doc:ReplySharePolicy.Document,qr:Bool) async throws -> [Data] {
        let extras = doc.detail
        let texts = [doc.author,doc.message,extras.note,extras.vote,doc.source?.title ?? ""]
        guard texts.reduce(0,{ $0+$1.utf8.count }) <= 100_000,
              extras.pictures.count+extras.noteImages.count <= 24,extras.emotes.count <= 64 else { throw Failure.limit }
        try await author(doc)
        try await text(doc.message,emotes:extras.emotes)
        for path in extras.pictures { try await picture(path) }
        try await text(extras.note)
        for path in extras.noteImages { try await picture(path) }
        if !extras.vote.isEmpty { try await text("投票："+extras.vote) }
        if let source = doc.source {
            try await text(source.title,heading:true)
            if !source.cover.isEmpty { try await picture(source.cover) }
        }
        if qr { try footer(doc) }
        try flush()
        return pages
    }
}

struct ReplySharePreview:View {
    typealias Document = ReplySharePolicy.Document
    let document:Document
    let scope:HistoryScope
    let current:() -> Bool
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var showQR = true
    @State private var retry = 0
    @State private var displayed:Request?
    @State private var pages = [Data]()
    @State private var failure:String?
    @State private var message:String?
    @State private var handoff = false
    @State private var zoom:Zoom?
    @State private var saved:Set<Request> = []
    @State private var saving:SaveState = .idle
    private enum SaveState:Hashable { case idle,authorizing,waiting,writing }
    private struct Zoom:Identifiable { let id:Int }
    private struct Request:Hashable {
        let document:UUID
        let qr,dark:Bool
        let retry:Int
    }
    private var request:Request {
        Request(document:document.id,qr:showQR,dark:scheme == .dark,retry:retry)
    }
    private var live:Bool {
        current() && library.historyScope == scope && !library.privacy.locked
    }
    private var ready:Bool { live && displayed == request && !pages.isEmpty }
    private var busy:Bool { saving != .idle || handoff || zoom != nil }
    var body:some View {
        NavigationStack {
            VStack(spacing:12) {
                Toggle("显示二维码页脚",isOn:$showQR).disabled(busy)
                if ready {
                    ScrollView {
                        LazyVStack(spacing:14) {
                            ForEach(pages.indices,id:\.self) { index in
                                if let image = UIImage(data:pages[index]) {
                                    Button { zoom = Zoom(id:index) } label: {
                                        Image(uiImage:image).resizable().scaledToFit()
                                    }.buttonStyle(.plain)
                                     .accessibilityLabel("放大第 \(index+1) 页，共 \(pages.count) 页")
                                }
                            }
                        }
                    }
                    if let message { Text(message).font(.footnote) }
                    HStack {
                        Button(saved.contains(request) ? "已保存" : "保存到相册",systemImage:"square.and.arrow.down") {
                            guard ready,!busy,phase == .active,!saved.contains(request) else { return }
                            message = nil
                            saving = .authorizing
                        }.disabled(saved.contains(request))
                        Spacer()
                        if saving != .idle { ProgressView() }
                        Button("分享图片",systemImage:"square.and.arrow.up") {
                            guard ready,!busy,phase == .active else { return }
                            message = nil
                            handoff = true
                        }
                    }.disabled(busy)
                } else if let failure {
                    Spacer()
                    Text(failure).multilineTextAlignment(.center)
                    Button("重试") { retry += 1 }
                    Spacer()
                } else {
                    Spacer()
                    ProgressView("正在生成评论图片…")
                    Spacer()
                }
            }
            .padding()
            .navigationTitle("评论图片预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("关闭") { dismiss() }.disabled(saving != .idle) }
        }
        .interactiveDismissDisabled(saving != .idle)
        .task(id:request) { await generate(request) }
        .task(id:saving) { await save() }
        .onChange(of:phase) {
            if phase == .active,saving == .waiting { saving = .writing }
        }
        .onChange(of:live,initial:true) {
            if !live { handoff = false; zoom = nil; pages.removeAll(); dismiss() }
        }
        .fullScreenCover(item:$zoom) { target in
            if ready,pages.indices.contains(target.id),let large = UIImage(data:pages[target.id]) {
                NavigationStack {
                    GeometryReader { bounds in
                        ScrollView([.horizontal,.vertical]) {
                            Image(uiImage:large).resizable().scaledToFit()
                                .frame(width:max(bounds.size.width,large.size.width))
                        }
                    }
                    .navigationTitle("第 \(target.id+1) 页")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { zoom = nil } }
                }
            }
        }
        .sheet(isPresented:$handoff) {
            if ready {
                Activity(pages:pages) { failed in
                    handoff = false
                    if failed && ready { message = "分享图片失败，请重试。" }
                }
            }
        }
    }
    private func generate(_ key:Request) async {
        guard live,!Task.isCancelled else { return }
        displayed = nil
        failure = nil
        message = nil
        saving = .idle
        handoff = false
        zoom = nil
        pages.removeAll()
        do {
            let result = try await ReplyShareCanvas(dark:key.dark).render(document,qr:key.qr)
            guard !Task.isCancelled,request == key,live else { return }
            pages = result
            displayed = key
        } catch {
            guard !Task.isCancelled,request == key,live else { return }
            failure = error.localizedDescription
        }
    }
    private func save() async {
        guard saving == .authorizing || saving == .writing else { return }
        let key = request
        guard ready,!Task.isCancelled,!saved.contains(key) else { saving = .idle; return }
        if saving == .authorizing {
            let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
            guard !Task.isCancelled,request == key,ready else { return }
            if status == .authorized || status == .limited {
                saving = phase == .active ? .writing : .waiting
            } else {
                message = "请在系统设置中允许添加照片后重试。"
                saving = .idle
            }
            return
        }
        guard phase == .active else { saving = .waiting; return }
        let images = pages
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for (index,data) in images.enumerated() {
                    let options = PHAssetResourceCreationOptions()
                    options.originalFilename = "BiliPai_reply_\(index+1).png"
                    PHAssetCreationRequest.forAsset().addResource(with:.photo,data:data,options:options)
                }
            }
            guard !Task.isCancelled,request == key,ready else { return }
            saved.insert(key)
            message = "已保存 \(images.count) 张图片到相册"
        } catch {
            guard !Task.isCancelled,request == key,ready else { return }
            message = "保存失败，请检查相册权限或可用空间。"
        }
        saving = .idle
    }
    private struct Activity:UIViewControllerRepresentable {
        let pages:[Data]
        let done:@MainActor (Bool) -> Void
        func makeUIViewController(context:Context) -> UIActivityViewController {
            let items = pages.enumerated().map { index,data in
                let image = NSItemProvider()
                image.suggestedName = "BiliPai_reply_\(index+1).png"
                image.registerDataRepresentation(forTypeIdentifier:"public.png",visibility:.all) { complete in
                    complete(data,nil)
                    return nil
                }
                return image
            }
            let activity = UIActivityViewController(activityItemsConfiguration:UIActivityItemsConfiguration(itemProviders:items))
            activity.completionWithItemsHandler = { _,_,_,error in
                let failed = error != nil
                Task { @MainActor in done(failed) }
            }
            return activity
        }
        func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
    }
}
