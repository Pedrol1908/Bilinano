// SPDX-License-Identifier: GPL-3.0-or-later
// BiliPai 710 · BpxChannelScreen, BpxMediaDetailSheet, BpxPolicy and
// BpxNetworkGuard. A host-side thumbnail never grants a BPX network API.
import Foundation

enum BpxMediaCoverPolicy {
    // Only the detail hero has a backdrop fallback. An invalid cover must
    // never silently redirect approval to the second field.
    static func address(_ raw:Wire,detail:Bool) -> String {
        let cover = raw["coverUrl"].text.trimmed
        return detail && cover.isEmpty ? raw["backdropUrl"].text.trimmed : cover
    }
    struct Size:Equatable {
        let width:Double?
        let ratio:Double
        init(list:Bool,poster:Bool,detail:Bool,series:Bool,related:Bool) {
            if detail { width = series ? 92 : 128 }
            else if related { width = 88 }
            else { width = list ? 112 : nil }
            ratio = (detail ? series : poster && !list && !related) ? 2.0/3.0 : 16.0/10.0
        }
    }
    struct Target:Equatable,Sendable {
        let url:URL
        let host:String
        var origin:String { host + (url.port.map { ":" + String($0) } ?? "") }

        // Parsing does no DNS or network I/O. The exact domain is a
        // candidate for the confirmation dialog, never a persistent grant.
        init?(_ address:String) {
            let text = address.trimmed
            guard text.utf8.count <= 4096,text.lowercased().hasPrefix("https://") else { return nil }
            let authority = text.dropFirst(8).prefix { $0 != "/" && $0 != "?" }
            guard let name = authority.split(separator:":",omittingEmptySubsequences:false).first,
                  let names = try? BpxImagePolicy.domains([String(name)]),let host = names.first,
                  let url = BpxImagePolicy.url(text,allowed:names),url.host == host,
                  BpxImagePolicy.request(url,allowed:names) != nil,
                  let decoded = text.removingPercentEncoding else { return nil }
            // External media can supply its own signed URLs. Do not forward
            // keys, nested escaped credentials or a signed query as a cover.
            let secrets = #"(?i)(?:^|[?&;/])(?:auth|key|secret|signature|sig|sign|session(?:id)?|(?:x-amz-|x-goog-)(?:signature|credential|security-token)|(?:access|client)[_-]?secret)\s*[:=]"#
            guard decoded.range(of:secrets,options:.regularExpression) == nil,
                  decoded.range(of:#"%[0-9a-fA-F]{2}"#,options:.regularExpression) == nil else { return nil }
            self.host = host
            self.url = url
        }
    }

    struct Owner:Equatable,Sendable {
        let scope:HistoryScope
        let provider:String
        let installation:UUID
        let revision:String
        let card:UUID
        let visit:UUID
        let target:Target
    }
    struct Request:Equatable,Identifiable,Sendable {
        let id = UUID()
        let owner:Owner
    }
    enum Permission:Equatable,Sendable {
        case idle,asking(Request),reading(Request),shown(Request),failed(Request)

        mutating func ask(_ owner:Owner?) -> Request? {
            guard let owner else { return nil }
            switch self {
            case .idle,.failed:break
            case .asking,.reading,.shown:return nil
            }
            let request = Request(owner:owner)
            self = .asking(request)
            return request
        }
        mutating func decline(_ request:Request) {
            if self == .asking(request) { self = .idle }
        }
        mutating func confirm(_ request:Request,current:Owner?) -> Bool {
            guard self == .asking(request) else { return false }
            guard request.owner == current else { self = .idle; return false }
            self = .reading(request)
            return true
        }
        mutating func finish(_ request:Request,current:Owner?,success:Bool) -> Bool {
            guard self == .reading(request) else { return false }
            guard request.owner == current else { self = .idle; return false }
            self = success ? .shown(request) : .failed(request)
            return true
        }
    }
}
