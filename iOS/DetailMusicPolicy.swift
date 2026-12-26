// GPL-3.0 · VideoInfoSection.resolveDisplayBgmList, BgmInfo,
// BilibiliNavigationTargetParser and ViewGrpcRepository (BiliPai 697).
import Foundation

struct DetailMusicPolicy {
    struct Key:Hashable,Sendable {
        let bv:String
        let aid,cid:Int
        let scope:HistoryScope

        init?(_ item:Media,scope:HistoryScope,online:Bool) {
            guard online,item.kind == .video,item.episode == 0,!item.bv.isEmpty,
                  item.aid > 0,item.cid > 0 else { return nil }
            bv = item.bv
            aid = item.aid
            cid = item.cid
            self.scope = scope
        }
        var fields:[String:String] { ["aid":String(aid),"cid":String(cid)] }

        func musicPage(_ music:String) -> URL? {
            guard !music.isEmpty else { return nil }
            var page = URLComponents(string:"https://music.bilibili.com/h5/music-detail")
            page?.queryItems = [URLQueryItem(name:"music_id",value:music),
                                URLQueryItem(name:"cid",value:String(cid)),
                                URLQueryItem(name:"aid",value:String(aid)),
                                URLQueryItem(name:"na_close_hide",value:"1"),
                                URLQueryItem(name:"isMulti",value:"1")]
            return page?.url
        }
    }

    static func musicID(in raw:String) -> String {
        guard let link = URLComponents(string:raw.trimmed),link.user == nil,link.password == nil,
              let host = link.host?.lowercased() else { return "" }
        let app = link.scheme?.lowercased() == "bilibili" && host == "music" && link.port == nil
        let web = raw.trimmed.biliLink != nil && host == "music.bilibili.com" &&
            link.path.split(separator:"/").contains("music-detail")
        guard app || web else { return "" }
        return link.queryItems?.first { $0.name == "music_id" }?.value?.trimmed ?? ""
    }

    struct Song:Hashable,Sendable {
        let music,title,artist,cover:String
        let link:URL?

        init?(_ row:Wire,key:Key) {
            let address = row["jump_url"].text.trimmed
            let identifier = row["music_id"].text.trimmed.or(DetailMusicPolicy.musicID(in:address))
            let name = row["music_title"].text.trimmed
            guard !identifier.isEmpty || !name.isEmpty else { return nil }
            music = identifier
            title = (name.hasPrefix("发现") ? String(name.dropFirst(2)).trimmed : name).or("未知音乐")
            artist = row["actor"].text.trimmed
            cover = ["cover_url","cover","mv_cover"].compactMap {
                row[$0].text.trimmed.secureURL?.absoluteString
            }.first ?? ""
            link = address.biliLink ?? key.musicPage(identifier)
        }

        var track:Wire {
            Wire(["music_id":music,"music_title":title,"actor":artist,"cover_url":cover,
                  "jump_url":link?.absoluteString ?? ""])
        }
    }

    private var single:(Key,Song)?
    private(set) var loaded:Key?
    private var multiple:[Song] = []
    private(set) var failed = false

    mutating func playerInfo(_ data:Wire,for key:Key) {
        if let song = Song(data["bgm_info"],key:key) { single = (key,song) }
        else if single?.0 != key { single = nil }
    }
    mutating func finish(_ list:[Wire]?,for key:Key) {
        loaded = key
        failed = list == nil
        multiple = (list ?? []).compactMap { Song($0,key:key) }
    }
    mutating func retry() {
        loaded = nil
        failed = false
        multiple = []
    }

    // Never display the previous part's songs, even during a rapid account
    // change. Wait for the multi-song response before publishing a fallback.
    func songs(for key:Key,tags:[DetailTag]) -> [Song] {
        guard loaded == key else { return [] }
        if !multiple.isEmpty { return multiple }
        if let single,single.0 == key { return [single.1] }
        return tags.filter(\.isBGM).compactMap { Song($0.track,key:key) }
    }

    static func heading(_ songs:[Song]) -> String {
        guard let lead = songs.first else { return "" }
        let label = "发现音乐《\(lead.title)》"
        if songs.count > 1 { return label + "等\(songs.count)首音乐" }
        return lead.artist.isEmpty ? label : label + " · " + lead.artist
    }
    static func missingCovers(_ songs:[Song]) -> [String] {
        var seen = Set<String>()
        return songs.compactMap {
            guard $0.cover.isEmpty,!$0.music.isEmpty,seen.insert($0.music).inserted else { return nil }
            return $0.music
        }
    }
}
