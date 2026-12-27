import Foundation

enum VideoBookmarkSyncPolicy {
    enum Method:String,Codable,Sendable,CaseIterable { case post = "POST",put = "PUT" }
    // The cookbook sends loadVideoRecord(bvid, ctx), never index_v1.
    // Keep the current part's metadata and link option tied to that record
    // even when another video advances the archive's shared generation.
    struct Selection:Identifiable,Sendable {
        let id = UUID()
        let scope:HistoryScope
        let edition:UUID
        let includeURL:Bool
        let linksRevision:String
        let record:VideoBookmarkPolicy.Record
        let payload:Data
        init(scope:HistoryScope,edition:UUID,includeURL:Bool,record:VideoBookmarkPolicy.Record,
             linksRevision:String = "") throws {
            guard !record.items.isEmpty else { throw VideoBookmarkPolicy.Issue.missing }
            self.scope = scope
            self.edition = edition
            self.includeURL = includeURL
            self.linksRevision = linksRevision
            self.record = record
            payload = try record.webhook(includeURL:includeURL)
        }
        func matches(scope:HistoryScope,edition:UUID,includeURL:Bool,record:VideoBookmarkPolicy.Record,
                     linksRevision:String = "") -> Bool {
            self.scope == scope && self.edition == edition && self.includeURL == includeURL &&
                self.linksRevision == linksRevision && self.record == record
        }
    }
    struct Settings:Equatable,Sendable,Codable {
        let revision:UUID
        let endpoint:URL
        let method:Method
        let authenticated:Bool
    }
    // A confirmation belongs to one presentation, even if another preview
    // later shows exactly the same address, bytes and account.
    struct Revocation:Identifiable,Equatable,Sendable {
        let id = UUID()
        let scope:HistoryScope
        let settings:Settings
        func matches(scope:HistoryScope,settings:Settings?) -> Bool {
            self.scope == scope && self.settings == settings
        }
    }
    struct Review:Identifiable,Equatable,Sendable {
        let id = UUID()
        let scope:HistoryScope
        let settings:Settings
        let payload:Data
        let markdown:String
        let count:Int
        func matches(scope:HistoryScope,settings:Settings?,payload:Data) -> Bool {
            self.scope == scope && self.settings == settings && self.payload == payload
        }
    }
    static func endpoint(_ raw:String) -> URL? {
        let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let candidate = BpxMenuPolicy.externalURL(value),let host = candidate.host,
              let names = try? BpxImagePolicy.domains([host]),
              let url = BpxImagePolicy.url(value,allowed:names),
              let components = URLComponents(url:url,resolvingAgainstBaseURL:false),
              !components.percentEncodedPath.hasPrefix("//"),!components.path.hasPrefix("//"),
              let decoded = url.absoluteString.removingPercentEncoding,
              !CompanionModelPolicy.sensitive(decoded) else { return nil }
        return url
    }
    static func allowed(_ token:String,for url:URL) -> Bool {
        guard !token.isEmpty else { return true }
        guard token.utf8.count <= 4096,
              token.range(of:#"^[A-Za-z0-9._~+/-]+=*\z"#,options:.regularExpression) != nil,
              let address = url.absoluteString.removingPercentEncoding else { return false }
        return !address.contains(token) && !url.absoluteString.contains(token)
    }
    static func review(scope:HistoryScope,settings:Settings,payload:Data) throws -> Review {
        let invalid = Failure("当前视频没有可发送的有效书签。")
        guard endpoint(settings.endpoint.absoluteString) == settings.endpoint,
              payload.count <= 1_048_576,let wire = String(data:payload,encoding:.utf8),
              let object = (try? JSONSerialization.jsonObject(with:payload)) as? [String:Any],
              Set(object.keys) == ["source","bvid","title","ownerName","url","content","items"],
              object["source"] as? String == "bilipai.video_bookmarks",
              let bv = object["bvid"] as? String,bv.range(of:#"^BV[A-Za-z0-9]{10}\z"#,options:.regularExpression) != nil,
              object["title"] is String,object["ownerName"] is String,object["url"] is String,
              let markdown = object["content"] as? String,!markdown.isEmpty,
              let items = object["items"] as? [[String:Any]],!items.isEmpty else { throw invalid }
        for item in items {
            guard Set(item.keys).isSubset(of:["id","timeSec","tag","note","createdAt","updatedAt"]),
                  item["id"] is String,item["tag"] is String,item["note"] is String,
                  let time = item["timeSec"] as? NSNumber,CFGetTypeID(time) != CFBooleanGetTypeID(),
                  time.doubleValue.isFinite,time.doubleValue >= 0 else { throw invalid }
            for field in ["createdAt","updatedAt"] where field == "createdAt" || item[field] != nil {
                guard let date = item[field] as? NSNumber,CFGetTypeID(date) != CFBooleanGetTypeID(),
                      date.doubleValue.isFinite,date.doubleValue >= 0 else { throw invalid }
            }
        }
        guard !CompanionModelPolicy.sensitive(wire),!CompanionModelPolicy.sensitive(markdown) else {
            throw Failure("书签可能包含登录凭据或密钥，请先移除。")
        }
        return Review(scope:scope,settings:settings,payload:payload,markdown:markdown,count:items.count)
    }
    static func request(_ review:Review,token:String) throws -> Data {
        let setting = review.settings
        let url = setting.endpoint
        guard endpoint(url.absoluteString) == url,let host = url.host,
              setting.authenticated == !token.isEmpty,allowed(token,for:url),
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else {
            throw Failure("同步设置已变更，请重新确认。")
        }
        if !token.isEmpty,review.payload.range(of:Data(token.utf8)) != nil || review.markdown.contains(token) {
            throw Failure("书签中可能包含同步令牌，已停止发送。")
        }
        var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { path += "?" + query }
        guard path.hasPrefix("/"),!path.hasPrefix("//"),path.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("同步接口的路径无效。")
        }
        let authority = host + (url.port.map { ":" + String($0) } ?? "")
        var lines = ["\(setting.method.rawValue) \(path) HTTP/1.1","Host: \(authority)",
                     "Content-Type: application/json; charset=utf-8","Content-Length: \(review.payload.count)",
                     "Accept-Encoding: identity","Cache-Control: no-store","Connection: close"]
        if !token.isEmpty { lines.append("Authorization: Bearer " + token) }
        var wire = Data((lines.joined(separator:"\r\n") + "\r\n\r\n").utf8)
        wire.append(review.payload)
        return wire
    }
    static func status(_ response:Data) -> Int? {
        guard let end = response.range(of:Data([13,10,13,10])),end.lowerBound-response.startIndex <= 32_768,
              let header = String(data:response[..<end.lowerBound],encoding:.isoLatin1),
              let first = header.components(separatedBy:"\r\n").first else { return nil }
        let fields = first.split(separator:" ")
        guard fields.count >= 2,fields[0] == "HTTP/1.1" || fields[0] == "HTTP/1.0",
              fields[1].count == 3,let code = Int(fields[1]),(200...599).contains(code) else { return nil }
        return code
    }
}
