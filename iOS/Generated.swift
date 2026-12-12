// Generated from jay3-yy/BiliPai 6d18af3d84b6d967f6e184b062ec8e85d00e137b by Tools/import_bilipai.py.
// GPL-3.0. Edit the importer or source pin to update.
struct Endpoint: Sendable {
    let url: String
    let post: Bool
    static let getNavInfo = Endpoint(url: "https://api.bilibili.com/x/web-interface/nav", post: false)
    static let getSpi = Endpoint(url: "https://api.bilibili.com/x/frontend/finger/spi", post: false)
    static let getRecommendParams = Endpoint(url: "https://api.bilibili.com/x/web-interface/wbi/index/top/feed/rcmd", post: false)
    static let getPopularVideos = Endpoint(url: "https://api.bilibili.com/x/web-interface/popular", post: false)
    static let getRankingVideos = Endpoint(url: "https://api.bilibili.com/x/web-interface/ranking/v2", post: false)
    static let getRegionVideos = Endpoint(url: "https://api.bilibili.com/x/web-interface/dynamic/region", post: false)
    static let getVideoInfo = Endpoint(url: "https://api.bilibili.com/x/web-interface/view", post: false)
    static let getRelatedVideos = Endpoint(url: "https://api.bilibili.com/x/web-interface/archive/related", post: false)
    static let getPlayUrl = Endpoint(url: "https://api.bilibili.com/x/player/wbi/playurl", post: false)
    static let getPlayUrlLegacy = Endpoint(url: "https://api.bilibili.com/x/player/playurl", post: false)
    static let getDanmakuSeg = Endpoint(url: "https://api.bilibili.com/x/v2/dm/web/seg.so", post: false)
    static let getReplyListLegacy = Endpoint(url: "https://api.bilibili.com/x/v2/reply", post: false)
    static let getPlayerInfo = Endpoint(url: "https://api.bilibili.com/x/player/wbi/v2", post: false)
    static let getLiveRecommendList = Endpoint(url: "https://api.live.bilibili.com/xlive/web-interface/v1/webMain/getMoreRecList", post: false)
    static let getLiveList = Endpoint(url: "https://api.live.bilibili.com/room/v3/area/getRoomList", post: false)
    static let getLivePlayUrl = Endpoint(url: "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo", post: false)
    static let getDynamicFeed = Endpoint(url: "https://api.bilibili.com/x/polymer/web-dynamic/v1/feed/all", post: false)
    static let getHistoryList = Endpoint(url: "https://api.bilibili.com/x/web-interface/history/cursor", post: false)
    static let getFavFolders = Endpoint(url: "https://api.bilibili.com/x/v3/fav/folder/created/list-all", post: false)
    static let getFavoriteList = Endpoint(url: "https://api.bilibili.com/x/v3/fav/resource/list", post: false)
    static let getWatchLaterList = Endpoint(url: "https://api.bilibili.com/x/v2/history/toview", post: false)
    static let addToWatchLater = Endpoint(url: "https://api.bilibili.com/x/v2/history/toview/add", post: true)
    static let deleteFromWatchLater = Endpoint(url: "https://api.bilibili.com/x/v2/history/toview/del", post: true)
    static let likeVideo = Endpoint(url: "https://api.bilibili.com/x/web-interface/archive/like", post: true)
    static let hasLiked = Endpoint(url: "https://api.bilibili.com/x/web-interface/archive/has/like", post: false)
    static let dealFavorite = Endpoint(url: "https://api.bilibili.com/x/v3/fav/resource/deal", post: true)
    static let search = Endpoint(url: "https://api.bilibili.com/x/web-interface/wbi/search/type", post: false)
    static let getSpaceVideos = Endpoint(url: "https://api.bilibili.com/x/space/wbi/arc/search", post: false)
    static let getTrendingList = Endpoint(url: "https://s.search.bilibili.com/main/hotword", post: false)
    static let getBangumiIndex = Endpoint(url: "https://api.bilibili.com/pgc/season/index/result", post: false)
    static let getSeasonDetail = Endpoint(url: "https://api.bilibili.com/pgc/view/web/season", post: false)
    static let getBangumiPlayUrl = Endpoint(url: "https://api.bilibili.com/pgc/player/web/v2/playurl", post: false)
    static let getBangumiPlayUrlLegacy = Endpoint(url: "https://api.bilibili.com/pgc/player/web/playurl", post: false)
    static let generateQrCode = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate", post: false)
    static let pollQrCode = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll", post: false)
    static let generateHdQrCode = Endpoint(url: "https://passport.bilibili.com/x/passport-tv-login/qrcode/auth_code", post: true)
    static let pollHdQrCode = Endpoint(url: "https://passport.bilibili.com/x/passport-tv-login/qrcode/poll", post: true)
    static let getCaptcha = Endpoint(url: "https://passport.bilibili.com/x/passport-login/captcha", post: false)
    static let getCountryList = Endpoint(url: "https://passport.bilibili.com/web/generic/country/list", post: false)
    static let getWebKey = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/key", post: false)
    static let sendSmsCode = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/sms/send", post: true)
    static let loginBySms = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/login/sms", post: true)
    static let loginByPassword = Endpoint(url: "https://passport.bilibili.com/x/passport-login/web/login", post: true)
    static let getReplyFeed = Endpoint(url: "https://api.bilibili.com/x/msgfeed/reply", post: false)
    static let getAtFeed = Endpoint(url: "https://api.bilibili.com/x/msgfeed/at", post: false)
    static let getLikeFeed = Endpoint(url: "https://api.bilibili.com/x/msgfeed/like", post: false)
    static let getSystemNotices = Endpoint(url: "https://message.bilibili.com/x/sys-msg/query_notify_list", post: false)
    static let getSessions = Endpoint(url: "https://api.vc.bilibili.com/session_svr/v1/session_svr/get_sessions", post: false)
    static let fetchSessionMsgs = Endpoint(url: "https://api.vc.bilibili.com/svr_sync/v1/svr_sync/fetch_session_msgs", post: false)
    static let sendMsg = Endpoint(url: "https://api.vc.bilibili.com/web_im/v1/web_im/send_msg", post: true)
    static let updateAck = Endpoint(url: "https://api.vc.bilibili.com/session_svr/v1/session_svr/update_ack", post: true)
    static let getFeedUnread = Endpoint(url: "https://api.bilibili.com/x/msgfeed/unread", post: false)
    static let getUnreadCount = Endpoint(url: "https://api.vc.bilibili.com/session_svr/v1/session_svr/single_unread", post: false)
    static let getUserCard = Endpoint(url: "https://api.bilibili.com/x/web-interface/card", post: false)
    static let getSessionDetail = Endpoint(url: "https://api.vc.bilibili.com/session_svr/v1/session_svr/session_detail", post: false)
    static let getAccountLoginRecords = Endpoint(url: "https://api.bilibili.com/x/member/web/login/log", post: false)
    static let getAccountCoinLedger = Endpoint(url: "https://api.bilibili.com/x/member/web/coin/log", post: false)
    static let getAccountExperienceLedger = Endpoint(url: "https://api.bilibili.com/x/member/web/exp/log", post: false)
}

enum Pai {
    static let regions: [(Int,String,String)] = [(1,"86","中国大陆"), (5,"852","中国香港特别行政区"), (2,"853","中国澳门特别行政区"), (3,"886","中国台湾"), (4,"1","美国"), (9,"1","加拿大"), (10,"81","日本"), (12,"82","韩国"), (11,"65","新加坡"), (13,"60","马来西亚"), (7,"61","澳大利亚"), (14,"44","英国"), (8,"33","法国"), (16,"49","德国")]
    static let hdApp = "dfca71928277209b"
    static let hdSalt = "b5475a8825547a4fc26c7d518eaaa02e"
    static let revision = "6d18af3d84b6d967f6e184b062ec8e85d00e137b"
    static let mixin = [46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52]
    static let homeTabs = ["RECOMMEND", "FOLLOW", "POPULAR", "LIVE", "GAME"]
    static let desktop = ["plat": "1", "feed_version": "V1", "x_num": "3", "y_num": "4", "pc_wx_install": "0", "pc_wx_gm_install": "0", "ps": "30"]
    static let features = "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,onlyfansQaCard,forwardListHidden,ugcDelete"
    static let maxWidth = 1280
    static let timers = [0, 15, 30, 45, 60]
    static let fade = 12.0
    static let complete = 0.95
    static let resumeMS = 15_000
    static let deltaMS = 8_000
    static let speeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.3, 1.5, 1.75, 2, 2.5, 3]
    static let quality = [6: "240P 极速", 16: "360P 流畅", 32: "480P 清晰", 64: "720P 高清", 74: "720P60 高帧率", 80: "1080P 高清", 112: "1080P+ 高码率", 116: "1080P60 高帧率", 120: "4K 超清", 125: "HDR 真彩色", 126: "杜比视界", 127: "8K 超高清", 129: "HDR Vivid"]
    static let BiliPink = 0xFA7298
    static let iOSSystemBlue = 0x007AFF
    static let iOSPurple = 0xAF52DE
    static let BiliBackground = 0xF1F2F3
    static let DarkBackground = 0x0D0D0D
    static let DarkSurface = 0x1A1A1A
}
