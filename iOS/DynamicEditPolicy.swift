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

struct DynamicEditTopic: Equatable, Sendable {
    let id: Int
    let name: String
    var fields: [String: Any] {
        ["id": id, "name": name, "from_source": "dyn.web.list", "from_topic_id": 0]
    }
}

struct DynamicEditOption: Equatable, Sendable {
    var privatePub: Int?
    var timerPubTime: Int?
    var closeComment: Int?
    var upChooseComment: Int?
    var fields: [String: Any] {
        var out: [String: Any] = [:]
        if let value = privatePub { out["private_pub"] = value }
        if let value = timerPubTime { out["timer_pub_time"] = value }
        if let value = closeComment { out["close_comment"] = value }
        if let value = upChooseComment { out["up_choose_comment"] = value }
        return out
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
                     pictures: [DynamicPicture] = [], scene: Int? = nil,
                     topic: DynamicEditTopic? = nil, option: DynamicEditOption? = nil,
                     voteID: Int = 0, voteTitle: String = "") throws -> [String: Any] {
        guard !dynamicID.trimmed.isEmpty else { throw Failure("无法识别该动态") }
        let raw = text.trimmed
        guard !raw.isEmpty else { throw Failure("内容不能为空") }
        var items: [[String: Any]] = [["type": 1, "raw_text": raw, "biz_id": ""]]
        if voteID > 0 {
            items.append(["type": 4, "raw_text": voteTitle.trimmed.isEmpty ? "投票" : voteTitle.trimmed,
                          "biz_id": String(voteID)])
            items.append(["type": 1, "raw_text": " ", "biz_id": ""])
        }
        var content: [String: Any] = ["contents": items]
        let name = title.trimmed
        if !name.isEmpty { content["title"] = name }
        var request: [String: Any] = ["content": content, "scene": scene ?? (pictures.isEmpty ? 1 : 2),
                                      "upload_id": uploadID]
        if !pictures.isEmpty { request["pics"] = pictures.map(\.fields) }
        if let topic = topic, topic.id > 0 { request["topic"] = topic.fields }
        if let option = option { request["option"] = option.fields }
        return ["dyn_req": request, "dyn_id_str": dynamicID]
    }
}
