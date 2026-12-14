// GPL-3.0 · DynamicCreateRepository (edit path), DynamicCreateModels
import Foundation

// DynamicCreatePic: the edit path must carry the existing pictures or they are lost.
struct DynamicPicture: Equatable, Sendable {
    let url: String
    let width: Int
    let height: Int
    let size: Double
    var fields: [String: Any] {
        ["img_src": url, "img_width": width, "img_height": height, "img_size": size]
    }
}

enum DynamicEdit {
    // upload_id is "{mid}_{epochSeconds}_{1000...9999}".
    static func uploadID(mid: Int, seconds: Int, random: Int) -> String {
        String(mid) + "_" + String(seconds) + "_" + String(min(9999, max(1000, random)))
    }

    // editFeedDynamic signs these five query fields with WBI before the call.
    static func query(csrf: String, uploadID: String) -> [String: String] {
        ["platform": "web", "csrf": csrf,
         "x-bili-device-req-json": "{\"platform\":\"web\",\"device\":\"pc\",\"spmid\":\"333.1368\"}",
         "w_dyn_req.upload_id": uploadID,
         "w_dyn_req.meta": "{\"app_meta\":{\"from\":\"create.dynamic.web\",\"mobi_app\":\"web\"}}"]
    }

    // The create path uses scene 1 for text and 2 when pictures are attached.
    static func body(dynamicID: String, text: String, title: String, uploadID: String,
                     pictures: [DynamicPicture] = [], scene: Int? = nil) throws -> [String: Any] {
        guard !dynamicID.trimmed.isEmpty else { throw Failure("无法识别该动态") }
        let raw = text.trimmed
        guard !raw.isEmpty else { throw Failure("内容不能为空") }
        var content: [String: Any] = ["contents": [["type": 1, "raw_text": raw, "biz_id": ""]]]
        let name = title.trimmed
        if !name.isEmpty { content["title"] = name }
        if !pictures.isEmpty { content["pics"] = pictures.map(\.fields) }
        return ["dyn_req": ["content": content, "scene": scene ?? (pictures.isEmpty ? 1 : 2),
                            "upload_id": uploadID],
                "dyn_id_str": dynamicID]
    }
}
