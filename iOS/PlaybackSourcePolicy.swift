// GPL-3.0 · PiliPlayerMenuPolicy, PiliPlayerMenuSession and VideoPlaybackViewModel.
import Foundation

enum PlaybackSourceEdit {
    struct Owner:Equatable,Sendable {
        let bv:String
        let cid:Int
        let account,visit,pair,output,seat:UUID
        func matches(_ other:Self?) -> Bool {
            !bv.isEmpty && cid > 0 && self == other
        }
    }
    struct Links:Equatable,Sendable {
        let video:URL
        let audio:URL?
        init(video:URL,audio:URL?) {
            self.video = video
            self.audio = audio
        }
        init?(picture:String,sound:String) {
            guard let video = PlaybackSourceEdit.media(picture) else { return nil }
            let trimmed = sound.trimmingCharacters(in:.whitespacesAndNewlines)
            let audio = PlaybackSourceEdit.media(trimmed)
            guard trimmed.isEmpty || audio != nil else { return nil }
            self.init(video:video,audio:audio)
        }
    }
    struct Form:Identifiable {
        let id = UUID()
        let owner:Owner
        let title:String
        let original:Links
        let current:Links
    }
    // Do not re-encode a signed query. The system's transport security
    // settings still apply to HTTP. No app cookie or login field is accepted.
    static func media(_ raw:String) -> URL? {
        let value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty,value.utf8.count <= 16_384,!value.contains("\\"),
              value.rangeOfCharacter(from:.whitespacesAndNewlines) == nil,
              value.rangeOfCharacter(from:.controlCharacters) == nil,
              let url = URL(string:value,encodingInvalidCharacters:false),
              let scheme = url.scheme?.lowercased(),scheme == "https" || scheme == "http",
              let host = url.host,!host.isEmpty,url.user == nil,url.password == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return nil }
        let privateFields:Set<String> = ["sessdata","bili_jct","access_key","mobile_access_key","access_token","cookie","refresh_token"]
        guard !(parts.queryItems ?? []).contains(where:{ privateFields.contains($0.name.lowercased()) }) else { return nil }
        return url
    }
    static func position(sample:Double,requested:Double,loading:Bool) -> Double {
        if loading,requested.isFinite,requested >= 0 { return requested }
        if sample.isFinite,sample >= 0 { return sample }
        return requested.isFinite ? max(0,requested) : 0
    }
}
