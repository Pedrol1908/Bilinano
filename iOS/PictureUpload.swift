// GPL-3.0 · MessageRepository, MessageSendPayloadFactory, CommentRepository and DynamicCreateModels
import Foundation

enum PictureUse:Sendable {
    case letter,comment,dynamic
    var limit:Int {
        switch self { case .letter: return 1; case .comment: return 9; case .dynamic: return 18 }
    }
    var endpoint:Endpoint { self == .letter ? .uploadPrivateMessageImage : .uploadCommentImage }
    var fields:[String:String] { self == .letter ? ["biz":"im"] : ["biz":"new_dyn","category":"daily"] }
    static let maxBytes = 15*1024*1024
}

// A draft retains the temporary file while a pending send holds a reference.
// Original image filenames, local paths and camera metadata never enter form fields.
final class DraftPhoto:Sendable,Identifiable {
    let id = UUID()
    let preview:Data
    private let file:URL
    init(jpeg:Data,preview:Data) throws {
        guard !jpeg.isEmpty,jpeg.count <= PictureUse.maxBytes,!preview.isEmpty else { throw Failure("图片为空或大于 15 MB") }
        self.preview = preview
        file = FileManager.default.temporaryDirectory.appendingPathComponent("BiliPai-draft-"+id.uuidString+".jpg")
        try jpeg.write(to:file,options:[.atomic,.completeFileProtection])
    }
    func read() throws -> Data { try Data(contentsOf:file,options:.mappedIfSafe) }
    deinit { try? FileManager.default.removeItem(at:file) }
}

struct ImageForm {
    let boundary:String
    let body:Data
    init(bytes:Data,use:PictureUse,csrf:String) throws {
        guard !bytes.isEmpty,bytes.count <= PictureUse.maxBytes else { throw Failure("图片为空或大于 15 MB") }
        guard !csrf.isEmpty, csrf.rangeOfCharacter(from:.controlCharacters) == nil else { throw Failure("请重新登录") }
        let key = "BiliPai-" + UUID().uuidString
        var data = Data()
        func append(_ text:String) { data.append(contentsOf:text.utf8) }
        append("--\(key)\r\nContent-Disposition: form-data; name=\"file_up\"; filename=\"image.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n")
        data.append(bytes)
        append("\r\n")
        var fields = use.fields
        fields["csrf"] = csrf
        for (field,value) in fields.sorted(by:{ $0.key < $1.key }) {
            append("--\(key)\r\nContent-Disposition: form-data; name=\"\(field)\"\r\nContent-Type: text/plain\r\n\r\n\(value)\r\n")
        }
        append("--\(key)--\r\n")
        body = data
        boundary = key
    }
}

struct UploadedPicture:Sendable {
    let url:String
    let width:Int
    let height:Int
    let size:Double

    init(_ data:Wire) throws {
        guard let link = data["image_url"].text.secureURL,let host = link.host?.lowercased(),
              link.user == nil,link.password == nil,link.port == nil || link.port == 443,
              ["hdslb.com","bilibili.com"].contains(where:{ host == $0 || host.hasSuffix("."+$0) }),
              !link.path.isEmpty, data["image_width"].int > 0,data["image_height"].int > 0,
              data["img_size"].real.isFinite,data["img_size"].real >= 0 else {
            throw Failure("平台未返回有效图片，请重新选择")
        }
        url = link.absoluteString
        width = data["image_width"].int; height = data["image_height"].int; size = data["img_size"].real
    }
    var fields:[String:Any] { ["img_src":url,"img_width":width,"img_height":height,"img_size":size] }
    func message() throws -> String {
        let fields:[String:Any] = ["url":url,"width":width,"height":height,"imageType":"jpeg","original":1,"size":size]
        return String(decoding:try JSONSerialization.data(withJSONObject:fields),as:UTF8.self)
    }
    static func comments(_ photos:[Self]) throws -> String? {
        if photos.isEmpty { return nil }
        guard photos.count <= PictureUse.comment.limit else { throw Failure("评论最多附带 9 张图片") }
        return String(decoding:try JSONSerialization.data(withJSONObject:photos.map(\.fields)),as:UTF8.self)
    }
}
