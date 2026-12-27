// GPL-3.0 · DynamicPublishComposer, CommentInputDialog and ChatViewModel
import SwiftUI
import PhotosUI
import CoreTransferable
import ImageIO
import UniformTypeIdentifiers

private struct PickedImage:Transferable,Sendable {
    let photo:DraftPhoto
    static var transferRepresentation:some TransferRepresentation {
        FileRepresentation(importedContentType:.image) { item in
            let url = item.file
            let length = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard (1...PictureUse.maxBytes).contains(length) else { throw Failure("图片为空或超过 15 MB") }
            let options = [kCGImageSourceShouldCache:false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL,options),CGImageSourceGetCount(source) > 0 else {
                throw Failure("无法打开所选图片")
            }
            let small = try jpeg(source,limit:220,quality:0.8)
            var body = try jpeg(source,limit:4096,quality:0.9)
            if body.count > PictureUse.maxBytes { body = try jpeg(source,limit:3072,quality:0.8) }
            return PickedImage(photo:try DraftPhoto(jpeg:body,preview:small))
        }
    }
    private static func jpeg(_ source:CGImageSource,limit:Int,quality:Double) throws -> Data {
        try Task.checkCancellation()
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                     kCGImageSourceCreateThumbnailWithTransform:true,
                                     kCGImageSourceThumbnailMaxPixelSize:limit]
        let data = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary),
              let output = CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else {
            throw Failure("不支持此图片格式")
        }
        CGImageDestinationAddImage(output,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw Failure("无法准备图片") }
        return data as Data
    }
}

@MainActor @Observable final class PictureDraft {
    private(set) var photos:[DraftPhoto] = []
    private(set) var loading = false
    private(set) var issue:String?
    private(set) var owner:Int?
    private var version = UUID()
    @ObservationIgnored private var work:Task<Void,Never>?

    func clear() {
        version = UUID()
        work?.cancel(); work = nil
        photos = []; owner = nil; issue = nil; loading = false
    }
    func remove(_ id:UUID) {
        photos.removeAll { $0.id == id }
        if photos.isEmpty { owner = nil }
    }
    func snapshot(for user:Int) throws -> [DraftPhoto] {
        guard !loading,photos.isEmpty || owner == user else { throw Failure("请重新选择图片") }
        return photos
    }
    // The sticker preview belongs to a single snapshot of the attachment
    // tray. A late download must not overwrite a picker edit or another user.
    func appendCommentSticker(_ image:DraftPhoto,user:Int,expected:[UUID]) -> Bool {
        guard user > 0,!loading,owner == nil || owner == user,photos.map(\.id) == expected,
              photos.count < PictureUse.comment.limit else { return false }
        if photos.contains(where:{ $0.preview == image.preview }) {
            guard let bytes = try? image.read(),
                  !photos.contains(where:{ $0.preview == image.preview && (try? $0.read()) == bytes }) else { return false }
        }
        owner = user
        issue = nil
        photos.append(image)
        return true
    }
    func append(_ items:[PhotosPickerItem],use:PictureUse,user:Int) {
        guard !loading,!items.isEmpty,user > 0 else { return }
        if let owner, owner != user { clear() }
        owner = user
        let token = version
        let allowed = items.prefix(max(0,use.limit-photos.count))
        issue = nil; loading = true
        work = Task { [weak self] in
            defer { if self?.version == token { self?.loading = false } }
            for item in allowed {
                do {
                    guard let image = try await item.loadTransferable(type:PickedImage.self) else { throw Failure("无法读取图片") }
                    guard !Task.isCancelled, self?.version == token else { return }
                    self?.photos.append(image.photo)
                } catch {
                    guard !Task.isCancelled, self?.version == token else { return }
                    self?.issue = error.localizedDescription
                }
            }
        }
    }
}

struct PicturePicker:View {
    let draft:PictureDraft
    let use:PictureUse
    @State private var selection:[PhotosPickerItem] = []
    @Environment(Library.self) private var library

    var body:some View {
        let count = draft.photos.count
        HStack(spacing:10) {
            if count < use.limit {
                PhotosPicker(selection:$selection,maxSelectionCount:max(1,use.limit - count),
                             selectionBehavior:.ordered,matching:.images,preferredItemEncoding:.current) {
                    if use == .letter {
                        Image(systemName:"photo").font(.title3).frame(minWidth:32,minHeight:38)
                    } else {
                        Label("配图 \(count)/\(use.limit)",systemImage:"photo.on.rectangle")
                            .font(.subheadline)
                    }
                }.disabled(draft.loading || library.account == nil).accessibilityLabel("选择图片")
            }
            if draft.loading { ProgressView() }
            if !draft.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing:10) {
                        ForEach(draft.photos) { image in
                            if let preview = UIImage(data:image.preview) {
                                Button { draft.remove(image.id) } label: {
                                    Image(uiImage:preview).resizable().scaledToFill()
                                        .frame(width:56,height:56).clipShape(.rect(cornerRadius:8))
                                        .overlay(alignment:.topTrailing) {
                                            Image(systemName:"xmark.circle.fill").symbolRenderingMode(.palette)
                                                .foregroundStyle(.white,.black.opacity(0.65))
                                        }
                                }.buttonStyle(.plain).disabled(draft.loading).accessibilityLabel("移除图片")
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }.onChange(of:selection) {
            guard let me = library.account,!selection.isEmpty else { return }
            draft.append(selection,use:use,user:me.id)
            selection = []
        }
        .onChange(of:library.account?.id) { draft.clear(); selection = [] }
        .onDisappear { if draft.loading { draft.clear() } }
        if let issue = draft.issue { Text(issue).font(.caption).foregroundStyle(.red) }
        if !draft.photos.isEmpty {
            Text("单张上限 15 MB。将以静态 JPEG 发送，动图只保留第一帧。").font(.caption2).foregroundStyle(.secondary)
        }
    }
}
