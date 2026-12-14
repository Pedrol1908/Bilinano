// GPL-3.0 · DynamicCreateRepository (edit path), DynamicCreateModels
import Foundation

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

    // This port only sends text, so a picture dynamic must not be edited: the
    // create path would carry the existing pics through and drop them here.
    static func canEdit(imageCount: Int) -> Bool { imageCount == 0 }

    // A text-only edit keeps the create path's dyn_req shape; a text dynamic uses scene 1.
    static func body(dynamicID: String, text: String, title: String,
                     uploadID: String, scene: Int = 1) throws -> [String: Any] {
        guard !dynamicID.trimmed.isEmpty else { throw Failure("无法识别该动态") }
        let raw = text.trimmed
        guard !raw.isEmpty else { throw Failure("内容不能为空") }
        var content: [String: Any] = ["contents": [["type": 1, "raw_text": raw, "biz_id": ""]]]
        let name = title.trimmed
        if !name.isEmpty { content["title"] = name }
        return ["dyn_req": ["content": content, "scene": scene, "upload_id": uploadID],
                "dyn_id_str": dynamicID]
    }
}
