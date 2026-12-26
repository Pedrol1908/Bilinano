// GPL-3.0 · VideoPostcardRenderer and VideoPostcardSheet
import Photos
import SwiftUI
import UIKit

private struct FramePostcardPrint:View {
    let frame:UIImage
    let design:FramePostcardPolicy.Design
    let metadata:String
    let palette:[Color]
    private var template:FramePostcardPolicy.Template { design.template }
    private var quote:String { template.quoted(design.quote) }
    private var mood:String { FrameAnnotationPolicy.line(design.mood,limit:100) }

    private func color(_ rgb:UInt32) -> Color {
        Color(.sRGB,red:Double((rgb >> 16) & 255)/255,
              green:Double((rgb >> 8) & 255)/255,blue:Double(rgb & 255)/255,opacity:1)
    }
    // Sample the same 16x16 top and bottom halves as the Android renderer.
    static func gradient(_ frame:CGImage) -> [Color] {
        var pixels = [UInt8](repeating:0,count:16*16*4)
        return pixels.withUnsafeMutableBytes { buffer -> [Color] in
            guard let base = buffer.baseAddress,
                  let context = CGContext(data:base,width:16,height:16,bitsPerComponent:8,bytesPerRow:64,
                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue |
                    CGBitmapInfo.byteOrder32Big.rawValue) else { return [.gray,.black] }
            context.interpolationQuality = .high
            context.draw(frame,in:CGRect(x:0,y:0,width:16,height:16))
            func part(_ row:Int,_ factor:Double) -> Color {
                func value(_ channel:Int,_ delta:Double,_ minimum:Double,_ maximum:Double) -> Double {
                    var sum = 0
                    for i in 0..<128 { sum += Int(buffer[(row*16+i)*4+channel]) }
                    let value = (Double(sum/128)*factor+delta).rounded()
                    return min(maximum,max(minimum,value))/255
                }
                return Color(.sRGB,red:value(0,14,18,175),green:value(1,16,18,175),
                             blue:value(2,22,22,185),opacity:1)
            }
            return [part(0,0.56),part(8,0.34)]
        }
    }

    private var picture:some View {
        let aspect = Double(frame.size.width/max(1,frame.size.height))
        let radius:CGFloat = template == .cinema ? 10 : (template == .polaroid ? 12 : 28)
        return Image(uiImage:frame).resizable().scaledToFill()
            .frame(width:CGFloat(1200-2*template.inset),height:CGFloat(template.height(aspect:aspect)))
            .clipped()
            .overlay(alignment:.bottom) {
                if template == .cinema {
                    LinearGradient(colors:[.clear,color(0x0F1013).opacity(0.57)],
                                   startPoint:.top,endPoint:.bottom).frame(height:140)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:radius))
    }

    private var caption:some View {
        let cinema = template == .cinema
        let paper = template == .polaroid
        let heading:Color = paper ? color(0x1D1F24) : (cinema ? color(0xFFF8EC) : .white)
        let body:Color = paper ? color(0x5A5F6A) : (cinema ? color(0xB5B2A8) : .white.opacity(0.84))
        let foot:Color = paper ? color(0x8C919C) : (cinema ? color(0x8A877E) : .white.opacity(0.69))
        return VStack(alignment:.leading,spacing:0) {
            if !quote.isEmpty {
                Text(verbatim:quote).font(.system(size:paper ? 38 : 40,weight:.bold))
                    .foregroundStyle(heading).multilineTextAlignment(cinema ? .center : .leading)
                    .frame(maxWidth:.infinity,alignment:cinema ? .center : .leading)
                    .padding(.bottom,cinema ? 24 : (paper ? 20 : 18))
            }
            if !mood.isEmpty {
                Text(verbatim:mood).font(.system(size:27))
                    .foregroundStyle(body).multilineTextAlignment(cinema ? .center : .leading)
                    .frame(maxWidth:.infinity,alignment:cinema ? .center : .leading)
                    .padding(.bottom,cinema ? 24 : (paper ? 22 : 18))
            }
            if design.details {
                if cinema { color(0x2A2C32).frame(height:2).padding(.vertical,12) }
                Text(verbatim:metadata).font(.system(size:cinema ? 24 : 23))
                    .foregroundStyle(foot).padding(.top,paper ? 8 : 4)
            }
        }
        .lineSpacing(6).fixedSize(horizontal:false,vertical:true)
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    @ViewBuilder var body:some View {
        switch template {
        case .cinema:
            VStack(spacing:0) {
                Canvas { context,_ in
                    for x in stride(from:44,through:1155,by:58) {
                        context.fill(Path(roundedRect:CGRect(x:CGFloat(x),y:34,width:28,height:18),
                                          cornerRadius:6),with:.color(color(0x1D1F24)))
                    }
                }.frame(width:1200,height:112)
                picture
                caption.padding(.horizontal,56).padding(.top,42).padding(.bottom,34)
                    .frame(minHeight:140,alignment:.top)
            }.frame(width:1200).background(color(0x0F1013))
        case .polaroid:
            VStack(spacing:0) {
                picture
                caption.padding(.top,38).padding(.bottom,28).frame(minHeight:130,alignment:.top)
            }.padding(.horizontal,42).padding(.top,42)
                .background(color(0xFAF8F4),in:RoundedRectangle(cornerRadius:22))
                .shadow(color:.black.opacity(0.15),radius:28,y:12)
                .padding(56).frame(width:1200).background(color(0xEAE6DF))
        case .atmosphere:
            VStack(spacing:34) {
                picture.shadow(color:.black.opacity(0.35),radius:34,y:16)
                caption.padding(.horizontal,24).padding(.top,30).padding(.bottom,22)
                    .frame(minHeight:116,alignment:.top)
                    .background(.white.opacity(0.17),in:RoundedRectangle(cornerRadius:28))
                    .overlay { RoundedRectangle(cornerRadius:28).stroke(.white.opacity(0.31),lineWidth:2) }
            }.padding(64).frame(width:1200)
                .background(LinearGradient(colors:palette,startPoint:.topLeading,endPoint:.bottomTrailing))
        }
    }
}


struct PlayerFramePostcardView:View {
    let capture:PlayerFramePreview
    let valid:() -> Bool
    let addNote:(String,String) -> Void
    @State private var draft:FramePostcardPolicy.Design
    @State private var rendered:FramePostcardPolicy.Design?
    @State private var preview:UIImage?
    @State private var busy = false
    @State private var feedback:String?
    @State private var retry = 0
    @State private var visible = false
    @State private var saving:Task<Void,Never>?
    init(capture:PlayerFramePreview,valid:@escaping () -> Bool,addNote:@escaping (String,String) -> Void) {
        self.capture = capture
        self.valid = valid
        self.addNote = addNote
        _draft = State(initialValue:.init(quote:capture.quote))
    }
    private var note:String { FramePostcardPolicy.note(draft.quote,draft.mood) }
    private var usable:Bool { visible && valid() && !busy && rendered == draft && preview != nil }

    @MainActor private func render(_ design:FramePostcardPolicy.Design) async {
        guard valid(),design == draft else { return }
        feedback = nil
        do { try await Task.sleep(for:.milliseconds(160)) } catch { return }
        guard !Task.isCancelled,valid(),design == draft else { return }
        let meta = FramePostcardPolicy.metadata(title:capture.title,author:capture.item.name,
                                               time:capture.positionMS,date:capture.capturedAt)
        var colors:[Color] = [.gray,.black]
        if design.template == .atmosphere,let source = capture.image.cgImage {
            colors = FramePostcardPrint.gradient(source)
        }
        let card = FramePostcardPrint(frame:capture.image,design:design,metadata:meta,palette:colors)
            .environment(\.layoutDirection,.leftToRight)
        let renderer = ImageRenderer(content:card)
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width:1200,height:nil)
        renderer.isOpaque = true
        let image = renderer.uiImage
        guard !Task.isCancelled,valid(),design == draft else { return }
        preview = image
        rendered = design
        if image == nil { feedback = "未能生成明信片，请重试。" }
    }

    private func save() {
        guard usable,let image = preview else { return }
        let design = draft
        busy = true
        feedback = nil
        saving = Task { @MainActor in
            defer { busy = false; saving = nil }
            let status = await PHPhotoLibrary.requestAuthorization(for:.addOnly)
            guard !Task.isCancelled,visible,valid(),design == draft else { return }
            guard status == .authorized || status == .limited else {
                feedback = "需要允许添加照片才能保存。"
                return
            }
            guard let bytes = image.pngData() else { feedback = "图片编码失败。"; return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with:.photo,data:bytes,options:nil)
                }
                if !Task.isCancelled,visible,valid() { feedback = "已保存到相册。" }
            } catch {
                if !Task.isCancelled,visible,valid() { feedback = "未能保存明信片，请检查照片权限和空间。" }
            }
        }
    }

    @ViewBuilder private var card:some View {
        if let preview,rendered == draft,valid() {
            let image = Image(uiImage:preview)
            image.resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:420)
                .accessibilityLabel("明信片预览").draggable(image)
            ShareLink(item:image,preview:SharePreview("视频明信片",image:image)) {
                Label("分享明信片",systemImage:"square.and.arrow.up")
            }.disabled(!usable)
            Button { save() } label: {
                Label(busy ? "正在保存…" : "保存到相册",systemImage:"square.and.arrow.down")
            }.disabled(!usable)
        } else if rendered == draft {
            Button("重新生成") { retry += 1 }
        } else { ProgressView("正在生成明信片…") }
        if let feedback { Text(verbatim:feedback).font(.footnote) }
    }
    var body:some View {
        Form {
            Section {
                Picker("样式",selection:$draft.template) {
                    ForEach(FramePostcardPolicy.Template.allCases,id:\.self) { option in
                        Text(verbatim:option.rawValue).tag(option)
                    }
                }.pickerStyle(.segmented)
                card
            } header: { Text(FramePostcardPolicy.timestamp(capture.positionMS)) }
            Section("台词与心情") {
                TextField("输入台词",text:$draft.quote,axis:.vertical).lineLimit(1...3)
                    .onChange(of:draft.quote) { draft.quote = String(draft.quote.prefix(120)) }
                if !capture.nearbyDanmaku.isEmpty {
                    Menu("从附近弹幕选择") {
                        ForEach(capture.nearbyDanmaku,id:\.self) { line in
                            Button { draft.quote = String(line.prefix(120)) } label: { Text(verbatim:line) }
                        }
                    }
                }
                TextField("写下此刻的心情",text:$draft.mood,axis:.vertical).lineLimit(1...2)
                    .onChange(of:draft.mood) { draft.mood = String(draft.mood.prefix(100)) }
                Toggle("显示视频、UP 主、时间和日期",isOn:$draft.details)
                Button("添加到笔记") {
                    guard !busy,valid(),!note.isEmpty else { return }
                    addNote(draft.quote,draft.mood)
                }.disabled(note.isEmpty)
            }
        }
        .navigationTitle("台词明信片").navigationBarTitleDisplayMode(.inline)
        .disabled(!valid() || busy)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { visible = true }
        .onDisappear { visible = false; saving?.cancel() }
        .task(id:draft) { await render(draft) }
        .task(id:retry) { if retry > 0 { await render(draft) } }
    }
}
