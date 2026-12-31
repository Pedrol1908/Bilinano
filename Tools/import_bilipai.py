"""Generate the iOS port's tables from the pinned BiliPai tree. Python 3.9+."""
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "Android"
SHA = "10742da31470306292aa7786122ab0817efa2d80"

def git(*args):
    return subprocess.check_output(["git", "-C", str(SRC), *args])

if git("rev-parse", "HEAD").decode().strip() != SHA:
    sys.exit("Check out BiliPai at " + SHA)
tree = git("ls-tree", "-r", "--name-only", SHA).decode().splitlines()
# Keep a single Git process for a deterministic, fast read on Windows and macOS.
reader = subprocess.Popen(["git", "-C", str(SRC), "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
sources = {}
def original(path):
    reader.stdin.write(f"{SHA}:{path}\n".encode())
    reader.stdin.flush()
    fields = reader.stdout.readline().split()
    if len(fields) != 3 or fields[1] != b"blob":
        raise ValueError("Not an upstream file: " + path)
    blob = reader.stdout.read(int(fields[2]))
    if reader.stdout.read(1) != b"\n":
        raise ValueError("Truncated blob: " + path)
    sources[path] = hashlib.sha256(blob).hexdigest()
    return blob

def kotlin(name, module=""):
    paths = [p for p in tree if p.startswith(module) and "/src/main/" in p and p.endswith("/" + name + ".kt")]
    if len(paths) != 1:
        raise ValueError((name, paths))
    return original(paths[0]).decode("utf8")

def extract(text, pattern):
    match = re.search(pattern, text, re.S)
    if not match:
        raise ValueError("Review upstream change: " + pattern)
    return match[1]

def out(path, contents):
    file = ROOT / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_bytes(contents if isinstance(contents, bytes) else (contents.rstrip() + "\n").encode())

api = kotlin("ApiClient")
android_build = int(extract(original("app/build.gradle.kts").decode("utf8"), r'(?:^|\n)\s*versionCode\s*=\s*(\d+)'))
app_sign = kotlin("AppSignUtils")
mobile_app = extract(app_sign, r'val ANDROID_APP_KEY = "(\w+)"')
mobile_salt = extract(app_sign, r'val ANDROID_APP_SEC = "(\w+)"')
phone = kotlin("LoginPhonePolicy")
regions = re.findall(r'phoneRegion\(cid = (\d+), countryId = "(\d+)", name = localizedString\([^,]+, "([^"]+)"', phone)
assert len(regions) >= 10
tv_key = extract(app_sign, r'val TV_APP_KEY = "(\w+)"')
tv_salt = extract(app_sign, r'val TV_APP_SEC = "(\w+)"')
app_key = extract(app_sign, r'val ANDROID_HD_APP_KEY = "(\w+)"')
app_sec = extract(app_sign, r'val ANDROID_HD_APP_SEC = "(\w+)"')
screens = re.findall(r'object (\w+)\s*:\s*ScreenRoutes\("([^"]+)"', kotlin("ScreenRoutes"))
out("Tools/routes.json", json.dumps(dict(screens), indent=2))

wbi = kotlin("WbiUtils")
colors = kotlin("Color", "design-tokens/")
home = kotlin("HomeFeedRequestPolicy")
quality, audio_src = kotlin("VideoQuality").split("enum class AudioQuality")
audio_qualities = re.findall(r'^\s+[A-Z_0-9]+\((\d+), "([^"]+)"\)', audio_src.split("enum class VideoDecodeFormat")[0], re.M)
assert len(audio_qualities) == 6
audio_default = extract(kotlin("PlayerSettingsStore"),r'const val DEFAULT_AUDIO_QUALITY_FOLLOW_LAST = (-?\d+)')
audio_auto = extract(kotlin("AudioStreamModels"),r'const val AUDIO_QUALITY_AUTO = (-?\d+)')
audio_limit = extract(kotlin("AdaptiveDashTrackPolicy"),r'const val PREMIUM_AUDIO_SPEED_COMPATIBILITY_THRESHOLD = ([\d.]+)f')
speed = kotlin("PlaybackSpeedPolicy")
timer = kotlin("PlayerSleepTimerPolicy")
transferLimits = kotlin("BiliPaiTransferCrypto")
loginScreen = kotlin("LoginScreen")

stalls = kotlin("VideoPlaybackPolicies")
surface = kotlin("VideoPlayerSectionPolicy")
surface_effects = kotlin("VideoPlayerSurfaceRecoveryEffects")
fade = kotlin("SleepTimerFadePolicy")
tabs = kotlin("HomeTopCategoryPolicy")
grid = kotlin("HomeFeedGridPolicy")
progress = kotlin("VideoProgressDisplayPolicy", "core-data/")
resume = kotlin("ResumePlaybackPolicy")
# Resolve Retrofit annotations by method name, retaining the HTTP method.
names = """
getNavInfo getSpi getRecommendParams getPopularVideos getRankingVideos getRegionVideos getVideoInfo
getRelatedVideos getPlayUrl getPlayUrlLegacy getPlayUrlApp getTvPlayUrl getDanmakuView getDanmakuSeg getDanmakuXml getReplyListMain getReplyListLegacy getPlayerInfo getInteractEdgeInfo
getLiveRecommendList getLiveList getLivePlayUrl getDynamicFeed getDynamicAuthorUpdatesPortal getDynamicAuthorUpdatesPage getDynamicUplist getHistoryList
getFavFolders getFavoriteList getWatchLaterList addToWatchLater deleteFromWatchLater
getWatchLaterPage deleteMultipleFromWatchLater clearWatchLater copyWatchLaterToFavorite moveWatchLaterToFavorite
batchDelFavResource copyFavResources moveFavResources cleanInvalidFavResource sortFavResources
likeVideo dislikeVideo hasLiked dealFavorite search getSpaceVideos getTrendingList getSearchSuggest
getBangumiIndex getSeasonDetail getSeasonSections getBangumiPlayUrl getBangumiPlayUrlLegacy generateQrCode pollQrCode
generateHdQrCode pollHdQrCode getCaptcha getCountryList getWebKey sendSmsCode loginBySms loginByPassword
sendSmsCodeByApp loginBySmsApp loginByPasswordApp
safeCenterGetInfo safeCenterPreCapture safeCenterSendSms safeCenterVerifySms oauth2AccessToken getAccountLoginDevices
getLikeDetail deleteSystemNotice updateSystemNoticeCursor deleteFeedItem setFeedNotice removeSession searchMessageContacts
getReplyFeed getAtFeed getLikeFeed getSystemNotices getSessions fetchSessionMsgs sendMsg updateAck getFeedUnread getUnreadCount getUserCard getSessionDetail getAccountLoginRecords getAccountCoinLedger getAccountExperienceLedger
getReplyReply addReply uploadCommentImage uploadPrivateMessageImage likeReply hateReply deleteReply getDynamicDetail getDynamicDetailFallback likeDynamic repostDynamic createFeedDynamic deleteDynamic getUserDynamicFeed getTopicFeed getTopicDetail
getFollowings getFollowers getRelation getRelationStat getRelationBlacks modifyRelation getSpaceInfo getUpStat getSpaceAggregate getUpowerRank getMemberGuard getSpaceMedalWall getSeasonsSeriesList getSeasonArchives getSeriesArchives getLikedVideos getCollectedFavFolders getMyFollowBangumi followBangumi unfollowBangumi updateBangumiFollowStatus updateBangumiFollowStatusBatch getBangumiShortReviews getBangumiLongReviews getTimeline getPopularPreciousVideos getWeeklySeriesList getWeeklySeriesVideos getLegacyRegionVideos getLiveAreaList getLiveSecondAreaList getFollowedLive getLiveMatchSchedule getMatchInfo getLiveMatchGames getPgcRanking getPgcSeasonRanking
getFavoriteSeasonList favoriteSeason unfavoriteSeason
reportHeartbeat reportHistory deleteHistoryItem getHistoryShadow setHistoryShadow getVideoRelation coinVideo coinVideoApp getAiConclusion sendDanmaku sendCommandDanmaku recallDanmaku likeDanmaku gradeDanmaku getDanmakuThumbupStats reportDanmaku addDanmakuFilterRule getLiveDanmakuHistory getDanmuInfoWbi sendLiveDanmaku clickLikeLiveRoom getLiveRoomInit getLiveVotePanel getLiveVoteHistory getVideoTags getOnlineCount getVideoshot getPbpData
searchArticle searchTopic searchMentionUsers searchDynamicPublishTopics getEmotes getStoryFeed getSpaceArticleList getSpaceAudioList getSongInfo getSongStream getSongLyric getBgmMultipleMusic getBgmDetail getBgmRecommendList getArticleView getArticleInfo getCollection likeArticle addFavorite removeFavorite
getSpacePrivacy updateSpacePrivacy createFavFolder editFavFolder deleteFavFolders getFavFolderInfo
getMsgDnd getSessionPushSetting setMsgDnd setPushSetting setTop getReplyDetail
getPrivateVideoNoteIds getPrivateVideoNoteInfo getVideoNoteForbidState saveVideoNote deleteVideoNote getPublicVideoNoteList getPublicVideoNoteInfo
getVoteInfo doVote createVote updateVote reportPrivateMessage
getFavoriteArticles getFavoriteNotes getPublishedFavoriteNotes getFavoriteTopics getFavoriteCourses
deleteFavoriteNote deletePublishedFavoriteNote deleteFavoriteTopic deleteFavoriteCourse favoriteOpusAction
postBangumiShortReview modifyBangumiShortReview deleteBangumiShortReview likeBangumiReview dislikeBangumiReview
getSortableFollowGroups updateFollowGroupOrder editFeedDynamic
""".split()
routes = []
for name in names:
    part = api.split("suspend fun " + name + "(", 1)
    if len(part) != 2:
        raise ValueError(name)
    verb, expr = re.findall(r'@(?:retrofit2.http.)?(GET|POST)\(([^)\n]+)\)', part[0])[-1]
    path = expr.strip('"') if expr.startswith('"') else extract(api, rf'const val {expr} = "([^"]+)"')
    if not path.startswith("https://"):
        domain = "passport" if path.startswith(("x/passport-", "x/safecenter/", "web/generic/country/")) else "api"
        if path.startswith(("session_svr/", "svr_sync/", "web_im/", "link_setting/")):
            domain = extract(api, r'val messageApi: MessageApi.*?baseUrl\("https://([a-z.]+)\.bilibili.com/')
        if path.startswith("audio/music-service-c/"):
            domain = extract(api, r'val audioApi: AudioApi.*?baseUrl\("https://([a-z.]+)\.bilibili.com/')
        if name == "getStoryFeed":
            domain = extract(api, r'val storyApi: StoryApi.*?baseUrl\("https://([a-z.]+)\.bilibili.com/')
        path = "https://" + domain + ".bilibili.com/" + path
    routes.append(f'    static let {name} = Endpoint(url: "{path}", post: {str(verb == "POST").lower()})')
mixin = [int(x) for x in re.findall(r'\d+', extract(wbi, r'mixinKeyEncTab = intArrayOf\((.*?)\)'))]
assert sorted(mixin) == list(range(64))
speeds = extract(speed, r'DEFAULT_PLAYBACK_SPEED_OPTIONS\s*=\s*listOf\(([^)]+)').replace("f","")
timers = extract(timer, r'listOf\(([\d, ]+)\)')
qualities = re.findall(r'^\s+[A-Z_0-9]+\((\d+), "([^"]+)"\)', quality, re.M)
platform = extract(home, r'fun buildHomeDesktopFeedParams.*?mapOf\((.*?)\n\)')
base = dict(re.findall(r'"(\w+)" to "([\w.]+)"', platform))
base["ps"] = extract(home, r'HOME_DESKTOP_FEED_DEFAULT_PAGE_SIZE = (\d+)')
categories = re.findall(r'HomeCategory\.(\w+)', extract(tabs, r'val DEFAULT_HOME_TOP_CATEGORIES = listOf\((.*?)\)'))
privacy = re.findall(r'^\s+[A-Z_]+\("([a-z_]+)", "([^"]+)", SpacePrivacyGroup\.\w+(, true)?\)',kotlin("SpacePrivacyPolicy"),re.M)
assert len(privacy) >= 15
partition = kotlin("PartitionScreen")
partitions = re.findall(r'PartitionCategory\((\d+), "([^"]+)"', extract(partition, r'val allPartitions = listOf\((.*?)\n\)'))
types = dict(re.findall(r'([A-Z_]+)\((\d+), "[^"]+"\)', kotlin("BangumiModels").split("enum class BangumiType")[1].split(";")[0]))
special = {x:types[y] for x,y in re.findall(r'(\d+) -> BangumiType\.(\w+).value', partition)}
assert len(partitions) >= 16 and len(special) == 5
rows = ["// Generated from jay3-yy/BiliPai " + SHA + " by Tools/import_bilipai.py.",
        "// GPL-3.0. Edit the importer or source pin to update.",
        "struct Endpoint: Sendable {", "    let url: String", "    let post: Bool", *routes, "}", "",
        "enum Pai {",
        f"    static let upstreamBuild = {android_build}",
        "    static let privacy: [(String,String,Bool)] = [" + ", ".join(f'("{k}","{label}",{str(bool(flip)).lower()})' for k,label,flip in privacy) + "]",
        "    static let partitions: [(Int,String)] = [" + ", ".join(f'({i},"{name}")' for i,name in partitions) + "]",
        "    static let seasonTypes: [Int:Int] = [" + ", ".join(f'{i}:{v}' for i,v in special.items()) + "]",
        "    static let regions: [(Int,String,String)] = [" + ", ".join(f'({cid},"{dial}","{label}")' for cid,dial,label in regions) + "]",
        '    static let tvApp = "' + tv_key + '"',
        '    static let tvSalt = "' + tv_salt + '"',
        '    static let mobileApp = "' + mobile_app + '"',
        '    static let mobileSalt = "' + mobile_salt + '"',
        '    static let hdApp = "' + app_key + '"',
        '    static let hdSalt = "' + app_sec + '"',
        '    static let revision = "' + SHA + '"',
        "    static let mixin = " + str(mixin),
        "    static let homeTabs = " + json.dumps(categories),
        "    static let desktop = [" + json.dumps(base)[1:-1] + "]",
        '    static let features = "' + extract(api, r'DYNAMIC_FEED_FEATURES =\s*"([^"]+)"') + '"',
        '    static let detailFeatures = "' + extract(api, r'DYNAMIC_DETAIL_FEATURES =\s*"([^"]+)"') + '"',
        "    static let maxWidth = " + extract(grid, r'resolveHomeFeedMaxContentWidth\(\).*?= (\d+).dp'),
        "    static let timers = [" + timers + "]",
        "    static let qrDelayMS = " + extract(loginScreen,r'LaunchedEffect\(qrChunks, autoPlayChunks\).*?coroutines.delay\(([\d_]+)L\)'),
        "    static let transferLimit = " + extract(transferLimits,r'const val MAX_PAYLOAD_BYTES = ([\d_]+)'),
        "    static let transferRawLimit = " + extract(transferLimits,r'const val MAX_UNCOMPRESSED_BYTES = ([\d_]+)'),
        "    static let transferMinSize = " + extract(transferLimits,r'const val GZIP_MIN_BYTES = ([\d_]+)'),
        "    static let frameTimeoutMS = " + extract(stalls,r'PLAYBACK_CDN_FIRST_FRAME_FALLBACK_TIMEOUT_MS = ([\d_]+)L'),
        "    static let surfaceDelayMS = " + extract(surface,r'FOREGROUND_SURFACE_RECOVERY_DELAY_MS = ([\d_]+)L'),
        "    static let surfaceTimeoutMS = " + extract(surface,r'FOREGROUND_SURFACE_RECOVERY_TIMEOUT_MS = ([\d_]+)L'),
        "    static let mediaSwitchRetries = " + extract(surface_effects,r'MEDIA_SWITCH_SURFACE_RETRY_ATTEMPTS = ([\d_]+)'),
        "    static let mediaSwitchRetryMS = " + extract(surface_effects,r'MEDIA_SWITCH_SURFACE_RETRY_INTERVAL_MS = ([\d_]+)L'),
        "    static let startTimeoutMS = " + extract(stalls,r'PLAYBACK_STARTUP_RECOVERY_TIMEOUT_MS = ([\d_]+)L'),
        "    static let stallTimeoutMS = " + extract(stalls,r'PLAYBACK_STALL_RECOVERY_TIMEOUT_MS = ([\d_]+)L'),
        "    static let startupBufferMS = " + extract(stalls,r'if \(firstFrameRendered\) 0L else (\d+)L'),
        "    static let fade = " + extract(fade, r'FADE_DURATION_DEFAULT_SEC = (\d+)') + ".0",
        "    static let complete = " + extract(progress, r'COMPLETED_PROGRESS_THRESHOLD = ([\d.]+)f'),
        "    static let resumeMS = " + extract(resume, r'minResumePositionMs: Long = ([\d_]+)L'),
        "    static let deltaMS = " + extract(resume, r'minDeltaFromCurrentMs: Long = ([\d_]+)L'),
        "    static let speeds: [Float] = [" + speeds + "]",
        "    static let audioQuality = [" + ", ".join(f'{k}: "{v}"' for k,v in audio_qualities) + "]",
        "    static let followLastAudio = " + audio_default,
        "    static let autoAudio = " + audio_auto,
        "    static let premiumAudioSpeed: Float = " + audio_limit,
        "    static let quality = [" + ", ".join(f'{k}: "{v}"' for k,v in qualities) + "]"]
for key in ["BiliPink","iOSSystemBlue","iOSPurple","BiliBackground","DarkBackground","DarkSurface"]:
    rows.append("    static let " + key + " = 0x" + extract(colors, rf'val {key} = Color\(0xFF(\w+)\)'))
# Keep the selected BiliPai blue artwork as the only iOS launcher icon.
blue = "app/src/main/res/mipmap-xxxhdpi/ic_launcher_bilipai_foreground.png"
out("iOS/AppIcon.icon/Assets/mark.png", original(blue))
out("LICENSE", original("LICENSE"))
samples = ["plugins/samples/" + name + ".json" for name in ("keyword_filter","short_video_filter","advanced_filter","danmaku_cleaner")]
samples += ["plugins/bpx-cookbook/" + name for name in ("declickbait.bpx.json","three-material-skin.bpx.json","hidden-gems-lens.bpx.js","comment-rep.bpx.js","desc-chapters.bpx.js","smart-player-control.bpx.js","video-bookmarks.bpx.js","menu-notes.bpx.js","comment-formatter.bpx.js")]
samples.append("plugins/bpx-cookbook/external-vod-template.bpx.js")
samples.append("plugins/bpx-cookbook/iptv-live-template.bpx.js")
samples.append("plugins/bpx-cookbook/bangumi-wiki.bpx.js")
rows.append("    static let samples: [String:String] = [")
for path in samples:
    body = original(path).decode("utf8")
    rows.append('        "' + Path(path).name + '": ' + json.dumps(body,ensure_ascii=False) + ',')
rows.append("    ]")
out("iOS/Generated.swift", "\n".join([*rows, "}"]))
# Resolve human-translated files alongside the inputs consumed by the generator.
# The mapping is produced from git objects, including with a sparse checkout.
ports = {
    "OfficialVibrationPolicy.swift OfficialVibrationPlayer.swift": "OfficialVibrationTrackParser OfficialVibrationTrackPlayer VideoResponse PlayerInfoResponse VideoPlaybackUseCase VideoPlaybackViewModel SettingsManager AnimationSettingsScreen",
    "AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift": "DanmakuParser AdvancedDanmakuData AdvancedDanmakuOverlay SpecialDanmakuThermalPolicy DanmakuPlaybackSyncPolicy BasEasing BasLexer BasModels BasScriptParser BasTimeline BasDanmakuOverlay BasScenePainter BasDanmakuFilterPolicy DanmakuSettingsPolicy DanmakuConfig DanmakuSettingsPanel",
    "DanmakuActionPolicy.swift DanmakuActions.swift": "ApiClient DanmakuRepository DanmakuThumbupResponse SendDanmakuResponse DanmakuManager VideoPlaybackViewModel VideoDetailOverlayHost DanmakuContextMenu DanmakuReportForm PiliDanmakuReportActions",
    "OfflineSponsorPolicy.swift": "DownloadSponsorSnapshot OfflineSponsorPlayback PlayerVolumeController DownloadManager DownloadTask SponsorBlockPlugin LocalSponsorDetector LocalSponsorStore SponsorBlockPlaybackSession SponsorBlockSegmentLoader",
    "SponsorFeedPolicy.swift SponsorFeedBadge.swift": "SponsorBlockSegmentLoader SponsorBlockServerCooldown SponsorBlockRepository SponsorFeedBadge IdUtils SponsorBlockConfigStore SponsorBlockModels VideoCard RelatedVideoItem PlayerUpNextAndDrawerOverlays",
    "AmbientFramePolicy.swift PlayerAmbientGlow.swift": "AmbientEnvironment AmbientFramePolicy AmbientFrameController AmbientPlayerBinding AmbientGpuBlurPolicy PlayerAmbientGlow PlayerAmbientLayout TopControlBar VideoPlayerSection",
    "RelatedFilterPolicy.swift RelatedVideoLookup.swift": "RelatedVideoFilter RelatedVideoPublicationGate VideoPlaybackViewModel VideoCatalogRepository VideoTagFilter BiliPaiFeedFilterPlugin ContentFilterPreferences RelatedResponse",
    "CaptionSessionPolicy.swift": "PiliSubtitleSession PiliSubtitleTools VideoDetailScreenStateHolder VideoPlaybackViewModel VideoPlayerSubtitleControlCallbacks VideoPlayerOverlayContracts BiliSubtitlePolicy",
    "DanmakuInteractionPolicy.swift": "DanmakuClickPolicy DanmakuController ByteDanceDanmakuEngine DanmakuManager DanmakuContextMenu DanmakuSettingsStore MaskDanmaku WebMaskSvgGeometry BasDanmakuOverlay",
    "DanmakuRenderPolicy.swift DanmakuRenderView.swift": "ScrollLine ReverseScrollLayer DanmakuConfig DanmakuManager DanmakuPlaybackSyncPolicy DanmakuSettingsPolicy DanmakuSettingsPanel DanmakuSettingsStore DanmakuDensity DanmakuController RenderClock DanmakuDisplayRefresh DanmakuOverlayViewPolicy ContentDisplayPreferences ContentDisplayPreferencesUi DeviceThermalBudgetPolicy PlayerInfoResponse DanmakuRepository WebMaskParser WebMaskSvgGeometry MaskDanmaku BasScenePainter BasDanmakuOverlay VideoPlayerSection",
    "DetailReading.swift DetailReadingPolicy.swift": "IntroReadingPosition RelatedReadingPosition VideoDetailParentUiSnapshot VideoDetailScreenStateHolder TabletVideoLayout VideoContentSection VideoInfoSection",
    "CommentLayoutPolicy.swift": "VideoCommentScrollPositionEffects VideoDetailScreenStateHolder CommentScrollMemory",
    "PortraitSwitchPolicy.swift": "PortraitPagerSwitchPolicy PortraitVideoPager PortraitCollectionPolicy PortraitPlaybackAdvancePolicy PlaybackCompletionPolicy StoryScreen NextWatchSuggestion PortraitDetailSheet PortraitVideoLoadPolicy",
    "StoryFeedPolicy.swift StoryFeedSession.swift": "PortraitStoryNavigationPolicy VideoVerticalInferencePolicy StoryScreen StoryFeedPolicy StoryFeedSession StoryViewModel StoryRepository VideoRepository SettingsManager StoryModels VideoDetailResponse ApiClient PortraitPagerSwitchPolicy",
    "PlayerKeyboardPolicy.swift": "PlayerKeyboardPolicy FullscreenKeyboardPolicy CustomShortcutPolicy KeyboardShortcutStore",
    "SystemPicture.swift": "MainActivity VideoDetailScreen MiniPlayerManager PlayerPipEntryAction LivePlayerPipPolicy",
    "MiniPlayerPolicy.swift MiniPlayer.swift": "MiniPlayerManager MiniPlayerOverlay MiniPlayerOverlayLayoutPolicy MiniPlayerOverlayPositionPolicy MiniPlayerOverlayChromePolicy MiniPlayerOverlayShellPolicy MiniPlayerOverlayPollingPolicy PlayerPipEntryAction SleepTimerWindDownComponents PlayerBackgroundPlaybackSession SettingsManager PlaybackConsolidatedPolicy PlaybackSettingsScreen VideoPlaybackUseCase",
    "VideoTriplePolicy.swift VideoTripleSheet.swift": "ApiClient AppSignUtils VideoActionSection ActionRepository VideoEngagementViewModel VideoInteractionUseCase VideoActionFeedbackPolicy VideoActionFeedbackMessagePolicy TripleActionVisualStatePolicy TripleActionMotionSpec VideoTriplePressState FavoriteFolderIdPolicy PortraitVideoEngagementSession",
    "PlayerActions.swift VideoFolderSheet.swift": "ActionRepository UserActionRepository VideoEngagementViewModel VideoActionCountText VideoPlaybackViewModel VideoPlaybackPolicies VideoDetailFavoriteFolderOverlayAdapter FavoriteFolderIdPolicy FavoriteModels ListModels CollectionSubscriptionButton PortraitVideoEngagementSession",
    "PlaybackInformation.swift": "VideoCodecSessionPolicy VideoSettingsPanel PiliPlaybackInformationDialog BluetoothAudioExperiencePolicy PlayerAudioBluetoothDialog VideoDecoderDiagnostics PiliPlayerMenuSession CdnTransferPanel CdnTransferControls PiliPlayerMenuStore MonoDownmixAudioSink LoudnessNormalizationAudioProcessor PlayerAudioEffectPolicy PlayerAudioEffectController PiliPlayerMenuPolicy",
    "FullscreenTools.swift": "PiliPlaybackOrder PiliEpisodeNavigation PlayerFeedbackGlass GestureLevelOverlay VideoPlayerGestureFeedback VideoCodecSessionPolicy VideoSettingsPanel VideoAspectRatio PlayerAspectRatioSession VideoPlayerSectionEffects VideoPlayerOverlay VideoPlayerZoomGestureModifier PlaybackSpeedPolicy SettingsModels VideoPlayerSection VideoPlayerSectionPolicy FullscreenPlayerOverlay PlayerGestureHandler GestureLevelOverlayPolicy VideoControlCenterMotion BottomControlBar TopControlBar PlayerEpisodeMenuPolicy PiliPlayerMenuSession CdnTransferPanel CdnTransferControls CastPluginApi",
    "EpisodeGuide.swift EpisodePanel.swift": "PiliPlaybackOrder PiliEpisodeNavigation VideoPlayerSectionPolicy PlaylistManager VideoDetailResponse VideoInfoDisplayPolicy VideoInfoSection OnlineCountPolling PlaybackAncillaryTaskPolicy VideoOnlineCountVisibilityEffect PlayerEpisodeMenuPolicy PlayerEpisodeMenu EpisodeSelectionSheet CollectionRow CollectionSheet CollectionEpisodePolicy EpisodeSortTransition FormatUtils LocalizedFormatUtils OfflineEpisodeQueuePolicy SettingsManager PortraitVideoPager VideoDetailSessionPolicy SettingsShareRegistry CollectionSubscriptionButton TabletVideoLayout ActionRepository ListModels EpisodeListNavigationActions UserActionRepository FollowActionConfirmation UserAvatarCornerMark",
    "CacheExportPolicy.swift CacheExport.swift": "DownloadTrackMuxer DownloadStoragePolicy DownloadSplitArchive DownloadManager DownloadListScreen DownloadSubtitleAssetService VideoClipStudioPolicy VideoClipStudioSheet VideoClipTransformerEngine",
    "CachePolicy.swift CacheTransfer.swift CacheViews.swift": "DownloadListNavigationPolicy DownloadManager DownloadTask OfflineVideoPlayerScreen FeedBatchDownload DownloadListScreen DownloadResumePolicy DownloadQueuePolicy DownloadTrackIntegrity DownloadAssetPolicy ResumableAssetDownloader BatchDownloadSelectionPolicy DownloadPreferenceControls DownloadCdnPolicy DownloadDanmakuAssetService DownloadSubtitleAssetService OfflineEpisodeQueuePolicy DanmakuContentRepository DanmakuManager AudioLibraryPolicy VideoClipStudioPolicy VideoClipTransformerEngine",
    "DownloadRecoveryPolicy.swift": "DownloadRetryPolicy DownloadProgressUpdateGate OfflinePlaybackErrorPolicy",
    "DownloadListPolicy.swift": "DownloadListQueryPolicy OfflineEpisodeQueuePolicy PinyinUtils",
    "Privacy.swift Welcome.swift": "PrivacyAuthenticationPolicy PrivacyAuthenticationPrompt OnboardingScreen OnboardingSettingsGuidePolicy",
    "LiveChat.swift LiveProtocol.swift LiveLikeButton.swift": "LiveMessageEmote LiveRepository LiveInteractionSheets LivePlayerViewModel LivePlayerScreen DanmakuRepository LiveDanmakuClient LiveDanmakuConnectionHealthPolicy DanmakuProtocol LiveRealtimeMessagePolicy LiveDanmakuFilterPolicy LiveChatSection LiveCardContainerTransition LiveRoomLayout LivePlayerControls BangumiPlayerScreen BangumiPlayerComponents BiliPaiNavDisplayHost",
    "LiveVotePolicy.swift": "LiveVotePanel LiveInteractionModels",
    "AbLoopPolicy.swift": "VideoAbLoopPolicy",
    "DanmakuRulePolicy.swift": "DanmakuKeywordFilterPolicy",
    "HistoryFilterPolicy.swift": "HistoryFilterPolicy HistoryFilterTabChromePolicy",
    "SearchFilterPolicy.swift": "SearchVideoFilterPolicy SearchVideoFilterSheet",
    "ResumePlaybackPolicy.swift": "ResumePlaybackPolicy VideoPlaybackViewModel",
    "ProgressDisplayPolicy.swift": "VideoProgressDisplayPolicy WatchLaterProgressPolicy",
    "SleepTimerPolicy.swift": "SleepTimerFadePolicy PlayerSleepTimerPolicy SleepTimerWindDownComponents MiniPlayerManager PlaybackCompletionPolicy",
    "SponsorLibraryPolicy.swift SponsorLibraryView.swift": "LocalSponsorStore SponsorBlockCommunityPolicy SponsorBlockPlugin SponsorBlockPlaybackSession SponsorBlockModels SponsorContributionDraftMemory",
    "SponsorBlockPolicy.swift SponsorBlockSettings.swift": "SponsorBlockCommunityPolicy SponsorBlockRepository SponsorBlockConfigStore SponsorBlockPlugin SponsorBlockPlaybackSession LocalSponsorStore SponsorBlockModels",
    "PlayerSurface.swift PlayerSurfacePolicy.swift": "VideoDetailTransitionPolicy VideoPlayerZoomGestureModifier PlayerFeedbackGlass VideoDetailPlatformPolicy PortraitDetailPresentationPolicy BottomControlBar PlayerOrientationPolicy VideoshotResponse SeekPreviewBubble SeekPreviewFilmstrip VideoProgressScrubbingPolicy VideoProgressBar PortraitProgressBar PlayerControlsAutoHide PlayerControlRows VideoDetailScrollCoordinator VideoDetailInlineCollapseState CollapsedPlayerControls SettingsModels VideoPlayerOverlay VideoPlayerSectionPolicy PlayerGestureHandler VideoInfoSection VideoActionSection FineScrubbingGuide VideoDetailPhoneContent TabletVideoLayout TabletopDetailControls ImmersiveStatusBarBackdrop InlineVideoStatusBarBackdrop BottomBarChromeMotionSpec VideoPlayerProgressContent FullscreenTopBarSettings TopControlBar TopControlBarLayoutPolicy VideoSettingsPanel PlayerActionCountBadge VideoPlayerTopBarPolicy PlayerVolumeController FullscreenDoubleTapPolicy PlaybackSettingsScreen PlayerSettingsStore VideoPlayerOverlayProgressState VideoPlaybackUseCase VideoPlayerSection VideoPlayerMenuEntries PlayerMenuEditor PlayerMenuStore DanmakuPoolSheet VideoClipStudioSheet VideoClipStudioPolicy VideoSharePolicy VideoShareSheet VideoShareCardService ContentSharePayload ExternalDragSourcePolicy SettingsManager PortraitVideoEnhancementSurface VideoEnhancementSessionPolicy CastPluginApi PortraitSharePolicy",
    "LivePlaybackPolicy.swift": "LivePlaybackPolicy LivePlaybackPreferencesPolicy LiveModels",
    "SubtitleFontPolicy.swift": "SubtitleFontFile",
    "VideoNotePolicy.swift": "VideoNoteContentCodec VideoNoteTagPolicy VideoNoteModels VideoNoteRepository",
    "VideoNoteEditor.swift VideoNoteSheet.swift": "VideoNoteEditorStatePolicy VideoNoteVisibilityPolicy VideoNoteSharePolicy VideoNoteEmotionPolicy AiSummaryNoteDraftPolicy VideoNoteSection",
    "VideoNotePublicPolicy.swift": "VideoNoteRepository VideoNoteModels VideoNoteSection VideoNoteResponse VideoPlaybackViewModel PiliVideoContentActions",
    "DynamicVotePolicy.swift": "DynamicVoteModels DynamicVoteRepository DynamicVoteDialog",
    "MessageReportPolicy.swift": "MessageManagementRepository MessageActionDialog",
    "FavoriteCategoryPolicy.swift": "PersonalFavoriteRepository FavoriteModels",
    "WebDavBackupPolicy.swift": "WebDavBackupPolicy WebDavBackupService WebDavBackupAutoSchedulePolicy",
    "BangumiReviewPolicy.swift": "BangumiReviewRepository BangumiReviewModels",
    "FollowGroupOrderPolicy.swift": "FollowGroupOrderRepository ListModels",
    "FollowGroupOrderPage.swift": "FollowGroupOrderViewModel FollowGroupOrderRepository",
    "SpaceShopPolicy.swift": "SpaceShopRepository",
    "DynamicEditPolicy.swift": "DynamicCreateRepository DynamicCreateModels VideoDynamicShareRepository VideoShareToDynamicDialog ContentDynamicShareSheet VideoSharePolicy ContentSharePayload ShareRichTextTools",
    "LandscapeComments.swift LandscapeCommentsPolicy.swift": "VideoDetailPlatformPolicy VideoDetailStateHolderSections VideoDetailScreenStateHolder VideoContentSection VideoCommentSheetHost LandscapeEndDrawerLayoutPolicy LandscapeSidePanel",
    "InlinePlayerPolicy.swift InlinePlayer.swift": "VideoDetailInlineCollapseState VideoDetailInlineCollapseMotion VideoDetailScrollCoordinator PlayerCollapseFlingConnection PlayerCollapseAutoPausePolicy PlayerCollapsePlaybackEffect VideoDetailTransitionPolicy VideoDetailPlatformPolicy CollapsedPlayerControls SettingsManager PortraitDetailPresentationPolicy LargeScreenVideoLayoutPolicy TabletVideoLayoutPolicy VideoDetailPhoneInlineLayout VideoDetailScreenStateHolder",
    "PlayerViewport.swift": "VideoPlayerZoomGestureModifier VideoPlayerSectionPolicy TwoFingerSpeedGesturePolicy PortraitPagerZoomAndKeyPolicy SettingsModels PortraitInWindowFullscreenMotion SharedDetailPlayerView VideoDetailPhoneInlineLayout VideoPlayerSectionOutputStage PortraitVideoEnhancementSurface VideoEnhancementSessionPolicy",
    "ChapterControls.swift ChapterPolicy.swift": "SharedTransitionProvider VideoPlayerSectionHosts SettingsManager SettingsModels PortraitPagerZoomAndKeyPolicy PlayerFeedbackGlass GestureLevelOverlay GestureLevelOverlayPolicy VideoPlayerGestureFeedback PlayerPageBackdrop VideoAspectRatio PlayerAspectRatioSession VideoPlayerSectionEffects VideoPlayerOverlay VideoPlayerZoomGestureModifier OfflineVideoPlayerScreen VideoPlayerSectionPolicy FullscreenPlayerOverlay VideoDetailCommonOverlayAdapter InteractiveChoiceOverlay PlaybackCompletionPolicy FullscreenDoubleTapPolicy BangumiEpisodeSkipPolicy ViewPointSegmentBarPolicy ViewPointSegmentBar PlayerInfoResponse TwoFingerSpeedGesturePolicy TwoFingerSpeedFeedbackOverlay LargeScreenVideoLayoutPolicy VideoPlayerDesktopPointerHost PortraitVideoPager VideoPlayerSection PlaybackSettingsScreen FullscreenTopBarSettings TopControlBar TopControlBarLayoutPolicy VideoSettingsPanel VideoDetailEntryWorkHandoff VideoDetailEntryLoadPolicy VideoDetailEntryReveal PlayerSettingsStore VideoPlaybackUseCase PlaybackSpeedPolicy PlaybackSpeedPreferenceControl PlaybackSpeedOptionsMenuPreference BasDanmakuOverlay PlayerMenuEditor PlayerMenuStore VideoPlayerMenuEntries PortraitVideoEnhancementSurface VideoEnhancementSessionPolicy CastPluginApi PortraitPageGestureModifier SeekTickHapticPolicy",
    "PluginRules.swift PluginSettings.swift": "RuleEngine JsonRulePlugin JsonPluginManager JsonPluginEditorScreen DanmakuManager BasScenePainter",
    "ScriptModule.swift ScriptPage.swift": "BiliPaiJsRuntime BiliPaiJsPluginModels BiliPaiJsPluginContentScreen BiliPaiJsPluginInstallStore BiliPaiJsModuleResultCache",
    "Push.swift PushSettings.swift": "PushCrypto PushConfigTransfer PushConfigStore PushPayload PushIngressRouter CustomPushSettingsScreen BiliPaiNotificationDispatcher",
    "Aicu.swift AicuPage.swift": "AicuRepository AicuModels AicuViewModel AicuScreen AicuResponsePolicy AicuConsentPolicy AicuNavigationPolicy",
    "Controls.swift Management.swift": "PlayerKeyboardPolicy FullscreenKeyboardPolicy KeyboardShortcutStore CustomShortcutPolicy GamepadControlEngine KeyboardShortcutsSettingsScreen FavoriteManagementPolicy FavoriteFolderEditorDialog MessageNotificationSettingsScreen ForegroundMessageSync CommentFraudRepository VideoPlayerOverlay CastPluginApi",
    "Preferences.swift SettingsTools.swift": "SpacePrivacyPolicy SpacePrivacyRepository WebDavBackupPolicy WebDavBackupService SettingsShareModels SettingsSharePolicy SettingsShareService BottomBarSettingsScreen OnboardingScreen AnimationSettingsScreen SettingsManager FullscreenTopBarSettings DanmakuSettingsStore PlaybackSettingsScreen PlayerSettingsStore SettingsModels PlaybackSpeedPolicy PlaybackSpeedPreferenceControl BluetoothAudioExperiencePolicy PlayerMenuStore PiliPlayerMenuStore PlayerAudioEffectPolicy Anime4KPlugin VideoEnhancementPluginApi Anime4KConfig",
    "Reading.swift Audio.swift ShortVideo.swift": "PortraitPagerSwitchPolicy PortraitVideoPager StoryFeedSession StoryViewModel PortraitPlaybackAdvancePolicy ArticleModels ArticleRepository ArticleCollectionScreen ArticleDetailScreen TopicDetailScreen StoryModels StoryRepository StoryFeedPolicy StoryScreen PlayerInfoResponse AudioModels AudioRepository MusicDetailScreen BgmDetailScreen ExternalMediaPlayerScreen PortraitCollectionPolicy NextWatchSuggestion PortraitDetailSheet PortraitProgressBar PortraitPlayerChrome PortraitPageGestureModifier PortraitPagerZoomAndKeyPolicy PortraitAmbientLight PortraitVideoEnhancementSurface PortraitCommentSheet PortraitVideoEngagementSession PortraitSharePolicy PortraitVideoLoadPolicy PortraitPrefetchWindowExecutor PortraitWifiPreloadQueue",
    "Transfer.swift Scanner.swift": "LoginScreen BiliPaiTransferKeyStore BiliPaiTransferCrypto BiliPaiTransferChunks BiliPaiTransferSession QrTransferModels BiliPaiSessionBundle BiliPaiTransferScanner OfficialQrAuthorizationContent",
    "History.swift": "PlaylistManager HistoryRepository PersonalRecapScreen",
    "Watch.swift PlayerTools.swift ShelfBrowser.swift": "ContentDisplayPreferencesUi DanmakuDensity FeedBatchDownload PlaylistManager WatchLaterPlaybackPolicy WatchLaterRepository WatchLaterScreen FavoriteDetailPolicy FavoriteManagementPolicy FavoriteResourceOrderPolicy FavoriteRepository VideoHistoryReportFields HistoryDeletePolicy HistoryPaginationPolicy PersonalRecapPolicy LiveDanmakuSettingsPolicy LiveChatSection LiveDanmakuFilterPolicy DanmakuSettingsPanel DanmakuSettingsStore BasDanmakuFilterPolicy PortraitVideoEngagementSession",
    "Space.swift ProfileImages.swift": "SpaceBannerPullConnection ProfileAvatarExpansion SpaceScreen SpaceModels SpaceProfileRepository SeasonSeriesDetailViewModel BangumiDetailComponents BangumiSeasonActionPolicy BangumiReviewModels BangumiReviewRepository BangumiTimelineScreen BangumiFollowStatusPolicy UserActionRepository ActionRepository FollowActionConfirmation",
    "Browse.swift Discovery.swift": "BangumiFollowStatusPolicy PartitionScreen PartitionRankingRepository WeeklySeriesScreen WeeklySeriesViewModel LiveAreaScreen LiveAreaDetailScreen LiveMatchScreen LiveMatchModels MatchInfoModels LiveFollowingScreen LikedVideosRepository FollowingListScreen FavoriteRepository UserActionRepository ActionRepository FollowActionConfirmation",
    "AuthorUpdates.swift AuthorPanel.swift": "DynamicAuthorUpdatesApi DynamicModels DynamicViewModel DynamicScreenStatePolicy DynamicSidebar DynamicScreen DynamicSettingsStore DynamicInteractionPolicy DynamicMajorCardPolicy DynamicRichTextPolicy DynamicDetailFallbackPolicy",
    "CommentBlockPolicy.swift CommentBlockSettings.swift": "CommentBlockRules CommentBlockPreference ContentFilterRules GoodsReplyFilter CommentMediaPolicy ReplyComponents BiliImageQualityPolicy FormatUtils",
    "Social.swift Discussion.swift Activity.swift": "VideoCommentScrollPositionEffects VideoDetailScreenStateHolder IntroReadingPosition RelatedReadingPosition VideoDetailInlineCollapseState PlayerCollapseFlingConnection VideoDetailScrollCoordinator ReplyComponents DynamicViewModel DynamicScreenStatePolicy DynamicScreen VideoDetailEntryWorkHandoff CommentRepository CommentScrollMemory CommentReplyPreview VideoPlaybackPolicies SettingsManager CommentDetailScreen DynamicRepository DynamicCreateRepository DynamicCreateModels DynamicDetailScreen TopicRepository DynamicInteractionPolicy DynamicMajorCardPolicy DynamicRichTextPolicy ForwardedContent DynamicCard DynamicCommentSheet VideoDetailFreeDragReturn PortraitCommentSheet PortraitCommentPresentationPolicy VideoCommentSheetHost",
    "PictureUpload.swift PicturePicker.swift": "ChatViewModel ChatMessageMutationPolicy MessageRepository MessageSendPayloadFactory MessageResponse ResponseModels DynamicCreateRepository DynamicCreateModels DynamicPublishComposer CommentRepository CommentInputDialog VideoCommentViewModel",
    "CommentAnchor.swift LocatedDiscussion.swift": "MessageFeedCommon AicuNavigationPolicy CommentThreadLocation CommentRepository CommentDetailViewModel ResponseModels ApiClient",
    "NoticePolicy.swift NoticeFeed.swift": "MessageResponse MessageManagementModels MessageManagementRepository MessageRepository MessageAuxiliaryPages MessageFeedCommon AtMeScreen ReplyMeScreen LikeMeScreen LikeDetailScreen SystemNoticeScreen SystemNoticeContentPolicy ApiClient",
    "Mail.swift Inbox.swift": "MessageManagementRepository MessageAuxiliaryPages ChatMessageMutationPolicy ChatViewModel ChatScreen MessageResponse MessageRepository MessageSendPayloadFactory AccountLedgerRepository AccountLedgerResponse AccountLoginActivityResponse AccountLoginActivityRepository ContentMessageShareSheet ContentSharePayload VideoShareToFollowingDialog VideoSharePolicy MessageShareGrpcRepository MessageUserInfoLoader ApiClient",
    "LoginApp.swift": "LoginAppAuthPolicy LoginCaptchaRetryPolicy PiliPlusLoginIdentityPolicy LoginRiskPolicy LoginViewModel LoginPhonePolicy AppSignUtils ApiClient",
    "Passport.swift Login.swift LoginSecurity.swift": "LoginViewModel LoginScreen LoginActivitySettingsScreen LoginActivityViewModel AccountLoginActivityRepository LoginActivityRequestPolicy AccountLoginActivityResponse PiliPlusLoginIdentityPolicy PiliPlusLoginIdentityStore AppSignUtils LoginRiskPolicy LoginCookieImportPolicy SessionRepository CaptchaModels LoginPhonePolicy GeetestConfigPolicy CaptchaManager BilibiliLoginQr",
    "App.swift Design.swift CardPosters.swift": "PortraitStoryNavigationPolicy VideoVerticalInferencePolicy VideoCardCoverRatio HomeCoverPreloadWindowPolicy HomeFeedCoverPreload HomeCoverRequestPolicy HorizontalVideoCardLayoutPolicy RelatedVideoItem HomeScreen VideoCard HomeFeedMergePolicy AppSpacingTokens AppShapeTokens HomeCardReturnFlags HomeCoverReturnPrefetch ScrollCompactNavigation DecorativeAnimationGate",
    "Policies.swift": "HomeNotInterestedPolicy HomeFeedPinchZoomPolicy FeedGridColumnPreference WatchLaterProgressPolicy PlaybackProgressPolicy",
    "Models.swift": "IdUtils SponsorFeedBadge VideoVerticalInferencePolicy FeedBatchDownload FormatUtils BangumiModels DynamicModels SearchModels HistoryModels LiveModels FavoriteModels",
    "Network.swift Account.swift": "DanmakuProto DanmakuContentRepository ProfileScreen ProfileLayoutPolicy LiveRepository VideoCastPolicy FeedBatchDownload ApiClient LoginRiskPolicy LoginActivityRequestPolicy SessionRepository LoginViewModel LoginModels HistoryRepository WatchLaterRepository VideoRepository NextContinuationPreheater ProtoWire BiliGrpcClient UserActionRepository ActionRepository ListModels VideoInfoSection VideoContentSection SettingsModels SettingsManager VideoDynamicShareRepository ContentDynamicShareSheet DynamicCreateModels MessageShareGrpcRepository MessageRepository MessageSendPayloadFactory MessageResponse ContentMessageShareSheet ContentSharePayload VideoSharePolicy MessageUserInfoLoader PortraitVideoLoadPolicy PortraitVideoPager",
    "DashPolicy.swift TrackControls.swift": "PlaybackQualityDiscovery BangumiRepository VideoCodecSessionPolicy VideoQuality VideoResponse PlayerSettingsStore AudioStreamModels AudioStreamSelectionPolicy AdaptiveDashTrackPolicy VideoLoadPolicy BottomControlBar VideoSettingsPanel DownloadPreferenceControls PiliPlayerMenuSession CdnTransferPanel CdnTransferControls VideoCastPolicy",
    "Catalog.swift Explore.swift": "VideoDetailSessionPolicy DownloadManager CdnUrlClassifier VideoResponse VideoCatalogRepository VideoRepository LiveRepository SearchRepository SuggestionRequests SearchScreen BangumiRepository BangumiSeasonActionPolicy BangumiResumePolicy BangumiDetailScreen BangumiDetailEpisodePanels BangumiDetailComponents SubtitleContentRepository PlayerInfoResponse DanmakuRepository",
    "RemotePlaybackPolicy.swift": "BluetoothAudioExperiencePolicy MiniPlayerManager PlaybackService BackgroundAudioService PlayerAudioBluetoothDialog MonoDownmixAudioSink LoudnessNormalizationAudioProcessor HiResCompatibleRenderersFactory LoudnessAwareRenderersFactory PlayerAudioEffectController PlayerAudioEffectPolicy PiliPlayerMenuPolicy",
    "PlaybackSessionPolicy.swift": "PlaybackHeartbeatPolicy HistoryRepository AppSignUtils BackgroundAudioService PlayHistoryStore AudioPlaybackProgressStore ListenVideoScreen PlaybackPreferencesSettings VideoPlaybackViewModel NextContinuationPreheater EntryPlaybackHeadPrefetch VideoPlaybackUseCase",
    "Library.swift": "BangumiCurrentPlaybackTracker BangumiResumePolicy ListenVideoScreen PlayHistoryStore PlaybackPreferencesSettings PlaylistManager WatchLaterScreen WatchLaterPlaybackPolicy HistoryPlaybackPolicy HomeWatchLaterPolicy VideoNoteModels DownloadManager DownloadAssetPolicy OfflineVideoRoutingPolicy PlayerVolumeController AudioLibraryPolicy OfflineEpisodeQueuePolicy OfflineVideoPlayerScreen SettingsManager SettingsShareRegistry CollectionSubscriptionButton CollectionEpisodePolicy VideoInfoSection ActionRepository FollowActionConfirmation",
    "Projection.swift ProjectionPanel.swift": "VideoCastPolicy VideoRepository AppSignUtils DownloadTrackMuxer VideoPlayerOverlay CastPluginApi CastLiveUpdateCoordinator DlnaCastPlugin SsdpCastClient DlnaCastRoutePolicy",
    "Recovery.swift": "AudioStreamSelectionPolicy AudioStreamModels PlayerLifecyclePlaybackPolicy VideoDetailPlayerFactory PlaybackFirstFrameTracker VideoPlayerSurfaceRecoveryEffects VideoPlayerSectionPolicy VideoPlaybackPolicies VideoPlaybackViewModel PlayerErrorRecoveryPolicy PremiumAudioPlaybackFailurePolicy CdnTransferRuntime CdnTransferPolicy PiliPlayerMenuSession PiliPlayerMenuPolicy CdnRegionPolicy VideoCastPolicy PlayUrlCachePolicy",
    "Transport.swift PlaybackUI.swift": "PiliPlaybackOrder PiliEpisodeNavigation VideoDetailSessionPolicy VideoDetailScreenStateHolder DanmakuContextMenu DanmakuManager AdvancedDanmakuOverlay DanmakuSegmentWindowPolicy IntroReadingPosition RelatedReadingPosition VideoDetailParentUiSnapshot DanmakuOverlayViewPolicy PortraitVideoPager PortraitPlaybackAdvancePolicy PlayerKeyboardPolicy VideoScreenshotUtils VideoScreenshotSharePrompt VideoPlayerSectionHosts PlayerErrorRecoveryPolicy PremiumAudioPlaybackFailurePolicy PlayerLifecyclePlaybackPolicy VideoDetailPlayerFactory PlayerCollapsePlaybackEffect PlayerCollapseAutoPausePolicy VideoDetailInlineCollapseMotion VideoPlayerZoomGestureModifier BangumiCurrentPlaybackTracker BangumiResumePolicy SharedContainerFreeDragPhysics VideoDetailFreeDragReturn VideoDetailTransitionPolicy VideoPlayerDanmakuLoadPolicy VideoDetailResponse VideoInfoDisplayPolicy VideoInfoSection VideoActionFeedbackPolicy VideoCatalogRepository VideoPlaybackViewModel RelatedVideoFilter RelatedVideoPublicationGate DownloadListNavigationPolicy OfflineVideoRoutingPolicy VideoCodecSessionPolicy VideoSettingsPanel VideoAspectRatio PlayerAspectRatioSession VideoPlayerSectionEffects VideoPlayerSectionPolicy OfflineVideoPlayerScreen VideoDetailEntryWorkHandoff PlaybackLoadResult ConfirmedPlaybackData PlaybackProgressManager BackgroundAudioService BluetoothAudioExperiencePolicy PiliPlaybackInformationDialog VideoCastPolicy DownloadTrackMuxer PlaylistManager WatchLaterPlaybackPolicy VideoPlaybackUseCase VideoLoadPolicy VideoPlaybackPolicies SleepTimerWindDownComponents InteractiveVideoChoicePolicy DanmakuConfig SharedContentRepository VideoRepository AudioStreamSelectionPolicy VideoDetailScreen ListenVideoScreen QualitySelectionPolicy CdnFallbackRace VideoDetailPlaybackSessionEffects NextContinuationPreheater EntryPlaybackHeadPrefetch PlayerInfoResponse PortraitInWindowFullscreenMotion SharedDetailPlayerView VideoPlayerSection VideoDetailEntryLoadPolicy VideoDetailEntryReveal BasDanmakuOverlay BasScenePainter FullscreenTopBarSettings TopControlBar PlayerVolumeController DanmakuContentRepository PageFreeDragPolicy AudioLibraryPolicy OfflineEpisodeQueuePolicy CdnTransferRuntime PiliPlayerMenuSession PlaybackSpeedPolicy MiniPlayerManager PlayerSettingsStore CollectionRow CollectionEpisodePolicy CollectionSubscriptionButton CastPluginApi CastLiveUpdateCoordinator LiveUpdateActionReceiver VideoPlayerOverlay PlayerMenuEditor MonoDownmixAudioSink LoudnessNormalizationAudioProcessor HiResCompatibleRenderersFactory LoudnessAwareRenderersFactory PlayerAudioEffectController PlayerAudioEffectPolicy DanmakuPoolSheet DownloadManager BatchDownloadSelectionPolicy VideoDetailPhoneContent VideoShareSheet VideoSharePolicy VideoShareCardService ContentSharePayload FollowActionConfirmation UserActionRepository VideoContentSection ExternalDragSourcePolicy SettingsManager ShareRichTextTools DynamicEmoteCatalog ChatEmotePanel EmoteModels ResponseModels DynamicCreateModels ContentDynamicShareSheet CommentMediaPolicy VideoDynamicShareRepository ContentMessageShareSheet MessageShareGrpcRepository MessageRepository MessageUserInfoLoader PortraitVideoEnhancementSurface VideoEnhancementSessionPolicy DlnaCastPlugin SsdpCastClient LocalDashManifestBuilder LocalProxyServer LiveUpdatePolicy LiveUpdateNotificationFactory PortraitAmbientLight PortraitSharePolicy PortraitVideoLoadPolicy PortraitPrefetchWindowExecutor PortraitWifiPreloadQueue PlayUrlCachePolicy",
    "SubtitlePolicy.swift SubtitleUI.swift": "BiliSubtitlePolicy SubtitleDocumentCodec SubtitleContentRepository PiliSubtitleSession PiliSubtitleTools SubtitleToolsStore PlayerSubtitleSettingsPanel DownloadSubtitleAssetService",
    "Interactive.swift BranchOverlay.swift": "InteractiveVideoChoicePolicy VideoPlayerState VideoDetailResponse InteractiveVideoVariablePolicy InteractVideoResponse InteractiveChoiceOverlay VideoPlaybackViewModel VideoRepository PlayerInfoResponse",
    "SurfaceOutputPolicy.swift": "VideoPlayerSectionPolicy PlaybackFirstFrameTracker VideoPlayerSurfaceRecoveryEffects VideoAspectRatio PortraitInWindowFullscreenMotion SharedDetailPlayerView VideoDetailPhoneInlineLayout VideoPlayerSectionOutputStage",
    "TimedDanmakuPolicy.swift": "TimedDanmakuWindow AdvancedDanmakuOverlay",
    "Danmaku.swift": "DanmakuSegmentWindowPolicy ApiClient VideoPlaybackViewModel DanmakuProto DanmakuParser DataManager DanmakuManager DanmakuContentRepository DanmakuPlaybackSyncPolicy VideoDanmakuRenderSurface DanmakuSettingsStore DanmakuSettingsPolicy AdvancedDanmakuData DanmakuMerger BasDanmakuFilterPolicy BasScriptParser BasDanmakuOverlay ProtoWire",
    "VideoQueuePolicy.swift PlayerDrawer.swift": "PlaylistManager NextPlaybackResolver EndScreenNextPromptPolicy PlayerUpNextAndDrawerOverlays VideoPlayerSection SettingsManager",
    "ProgressHeatPolicy.swift": "PbpModels PbpProgressPolicy DanmakuContentRepository DanmakuRepository VideoProgressScrubbingPolicy VideoRepository VideoPlaybackViewModel VideoPlayerSection VideoProgressBar PortraitProgressBar",
    "ContinuationPolicy.swift": "ProfileLayoutPolicy SettingsSharedContainerTransition SharedContainerFreeDragPhysics VideoDetailResponse VideoDetailTransitionPolicy VideoDetailParentUiSnapshot VideoInfoSection VideoCatalogRepository RelatedVideoItem PlayerErrorRecoveryPolicy PlayerLifecyclePlaybackPolicy VideoPlayerSurfaceRecoveryEffects VideoPlaybackPolicies VideoPlayerZoomGestureModifier VideoDetailFreeDragReturn VideoDetailInlineCollapseState TabletVideoLayout VideoPlayerOverlay ImmersiveStatusBarBackdrop InlineVideoStatusBarBackdrop VideoInfoDisplayPolicy VideoActionFeedbackPolicy CommentScrollMemory CommentReplyPreview RelatedVideoFilter RelatedVideoPublicationGate PlaylistTransportPreferences DownloadResumePolicy DownloadAssetPolicy DownloadPersistencePolicy DownloadTrackIntegrity OfflineEpisodeQueuePolicy LiveAudioOnlyPlaybackPolicy LiveDanmakuConnectionHealthPolicy PortraitPagerZoomAndKeyPolicy PortraitPagerSwitchPolicy HomeFeedRequestPolicy HomeFeedRequestCoordinator HomeFeedMergePolicy DynamicSettingsStore DynamicReturnAutoRefreshPolicy DynamicInteractionPolicy DynamicMajorCardPolicy DynamicRichTextPolicy HomeCoverReturnPrefetch ScrollCompactNavigation DampedDragAnimation AdvancedDanmakuData DanmakuMerger DanmakuSegmentWindowPolicy VideoDetailEntryWorkHandoff VideoDetailEntryLoadPolicy VideoDetailEntryReveal VideoDetailScreenStateHolder PageFreeDragPolicy VideoDetailPhoneInlineLayout",
}
ports["ContinuationPolicy.swift Network.swift PlaybackUI.swift"] = "VideoOwnerLiveBadge VideoCatalogRepository SpaceModels ApiClient BilibiliNavigationTargetParser CollectionSubscriptionButton ActionRepository ListModels"
ports["ChapterPolicy.swift ChapterControls.swift PlaybackUI.swift ShortVideo.swift FullscreenTools.swift Transport.swift"] = "QualityMenu WeakNetworkQualityDegradeBanner WeakNetworkPromptLearningPolicy SoftwareDecodeOverloadBanner VideoPlayerOverlay PortraitVideoPager"
ports["ContinuationPolicy.swift EpisodeGuide.swift PlaybackUI.swift CardPosters.swift"] = "OwnerDecoratedAvatar VideoInfoSection UserAvatarCornerMark UpBadgeNamePolicy UserVipBadge OfficialVerifyBadgePolicy CreatorCardStats VideoCatalogRepository UserModels NavModels VideoDetailResponse"
ports["PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift DanmakuActions.swift"] = "DanmakuPoolSheet DanmakuManager DanmakuCloudRuleSyncPolicy FullscreenPlayerOverlay DanmakuContextMenu PiliDanmakuReportActions VideoPlayerSection"
ports["PlayerSurface.swift ChapterControls.swift ChapterPolicy.swift PlayerDrawer.swift PlaybackUI.swift"] = "VideoAbLoopPolicy VideoPlayerProgressContent VideoProgressBar ChapterListPanel SeekPreviewFilmstrip"
ports["SubtitlePolicy.swift SubtitleUI.swift Preferences.swift"] = "PlayerSubtitleSettingsPanel SubtitleToolsStore PiliSubtitleSession"
ports["CacheExport.swift CacheExportPolicy.swift Transport.swift PlaybackUI.swift Catalog.swift DashPolicy.swift Models.swift"] = "VideoClipStudioPolicy VideoClipStudioSheet VideoClipTransformerEngine VideoPlayerOverlay VideoResponse VideoDetailSessionPolicy VideoPlaybackUseCase"
ports["PlayerEnhancementPolicy.swift"] = "Anime4KConfig VideoEnhancementPluginApi Anime4KPlugin VideoEnhancementConfigLoadGuard VideoEnhancementSessionPolicy Anime4KOutputPolicy Anime4KFirstFrameFallbackPolicy Anime4KDisplayPolicy Anime4KShaderRepository DeviceThermalBudgetPolicy"
ports["PlayerEnhancementHost.swift"] = "PortraitVideoPager PortraitVideoEnhancementSurface Anime4KGLSurfaceView Anime4KInputSurface Anime4KFirstFrameFallbackPolicy VideoEnhancementSessionPolicy Anime4KPlugin DeviceThermalBudgetPolicy"
ports["PlayerEnhancementGPU.swift PlayerAnimePasses.swift"] = "Anime4KShaderRepository Anime4KPipelineRenderer Anime4KShaders FboManager MpvAnime4KShader Fsr1Shaders QuadRenderUtils"
ports["PlayerDLNAProtocolPolicy.swift"] = "LocalProxyServer LocalDashManifestBuilder SsdpCastClient SsdpDiscovery SsdpLocalNetworkPolicy SsdpDevicePresentationPolicy DlnaCastRoutePolicy"
ports["PlayerDLNAController.swift PlayerDLNADiscovery.swift PlayerDLNAPanel.swift"] = "LocalProxyServer LocalDashManifestBuilder SsdpCastClient DlnaCastPlugin CastPluginApi DlnaCastRoutePolicy SsdpDiscovery SsdpLocalNetworkPolicy SsdpDevicePresentationPolicy VideoPlayerOverlay"
ports["PlayerCastRoutePolicy.swift"] = "VideoCastPolicy VideoRepository VideoResponse VideoPlayerOverlay LocalDashManifestBuilder"
ports["PlayerCastRelayPolicy.swift PlayerCastRelay.swift"] = "LocalProxyServer LocalDashManifestBuilder VideoPlayerOverlay DlnaCastPlugin SsdpCastClient"
ports["PlayerCastContinuationPolicy.swift"] = "VideoPlayerOverlay CastPluginApi LocalDashManifestBuilder"
ports["PlayerTelevisionRemotePolicy.swift"] = "CastLiveUpdateCoordinator LiveUpdatePolicy LiveUpdateActionReceiver LiveUpdateNotificationFactory CastPluginApi VideoPlayerOverlay"
ports["PortraitChrome.swift"] = "PortraitVideoEngagementSession PortraitPlayerChrome PortraitVideoPager PortraitDetailSheet PortraitSubtitleOverlay QualityMenu VideoPlayerOverlay"
ports["PortraitProgressBar.swift PortraitProgressPolicy.swift"] = "PortraitProgressBar PortraitProgressBarLayoutPolicy PortraitProgressSyncPolicy PlayerChromeLayout VideoProgressScrubbingPolicy VideoProgressBar SeekPreviewBubble SeekTickHapticPolicy BottomControlBar PlaybackTransitionPolicy"
ports["PortraitEngagement.swift"] = "PortraitVideoEngagementSession PortraitVideoEngagementSeed PortraitVideoPager TopControlBar VideoPlayerOverlay VideoEngagementViewModel FavoriteInteractionSettingsStore"
ports["PortraitComments.swift PortraitCommentPolicy.swift"] = "PortraitCommentPresentationPolicy PortraitCommentSheet VideoCommentSheetHost PortraitVideoPager PortraitDetailPresentationPolicy"
ports["PortraitPreloadPolicy.swift PortraitWarmPlayer.swift"] = "PortraitVideoLoadPolicy PortraitPrefetchWindowExecutor PortraitWifiPreloadQueue PortraitVideoPager"
ports["GoogleCastPolicy.swift PlayerGoogleCast.swift"] = "CastOptionsProvider GoogleCastRouteManager GoogleCastRoutePolicy GoogleCastPlugin Media3CastPlaybackController CastPluginApi VideoPlayerOverlay"
ports["PlayerDLNAProtocolPolicy.swift PlayerDLNAController.swift PlayerDLNAPanel.swift"] = "CastOptionsProvider GoogleCastRouteManager GoogleCastRoutePolicy GoogleCastPlugin Media3CastPlaybackController CastPluginApi VideoPlayerOverlay"
ports["InlinePresentationPolicy.swift PlaybackUI.swift PlayerSurface.swift ChapterControls.swift Transport.swift Preferences.swift"] = "PortraitDetailPresentationPolicy LargeScreenVideoLayoutPolicy TabletVideoLayoutPolicy VideoDetailPhoneInlineLayout VideoDetailInlineCollapseState VideoDetailInlineCollapseMotion PlayerCollapseAutoPausePolicy PlayerCollapsePlaybackEffect VideoDetailTransitionPolicy CollapsedPlayerControls VideoDetailScreenStateHolder"
ports["PlaybackUI.swift PlayerTools.swift Preferences.swift AdvancedDanmakuView.swift"] = "DanmakuSettingsPolicy DanmakuConfig DanmakuSettingsPanel AdvancedDanmakuOverlay BasDanmakuOverlay BasScenePainter BasScriptParser"
ports["DetailMusicPolicy.swift DetailMusic.swift ContinuationPolicy.swift PlaybackUI.swift Account.swift"] = "VideoInfoSection VideoPlaybackViewModel ViewGrpcRepository PlayerInfoResponse BilibiliNavigationTargetParser AppNavigation"
ports["CommandDanmakuPolicy.swift CommandDanmakuView.swift"] = "CommandDanmakuPolicy CommandDanmakuOverlay CommandDanmakuOverlayState DanmakuProto DanmakuManager VideoPlayerSection VideoPlayerSectionHosts DanmakuRepository DynamicVoteRepository SendDanmakuResponse DanmakuSettingsPanel ApiClient"
ports["Transport.swift PlaybackUI.swift PlayerTools.swift Preferences.swift Danmaku.swift Network.swift"] = "CommandDanmakuPolicy CommandDanmakuOverlay CommandDanmakuOverlayState DanmakuProto DanmakuManager VideoPlayerSection VideoPlayerSectionHosts DanmakuRepository DynamicVoteRepository SendDanmakuResponse DanmakuSettingsPanel ApiClient"
ports["FrameAnnotationPolicy.swift FrameAnnotation.swift PlayerSurface.swift PlaybackUI.swift"] = "VideoFrameAnnotationPolicy VideoFrameAnnotationSheet VideoPlayerSection VideoProgressBar VideoPostcardModels VideoScreenshotUtils"
ports["FrameOCRPolicy.swift PlayerFrameOCRView.swift"] = "OnDeviceFrameOcrEngine VideoFrameOcrPolicy VideoFrameOcrSheet VideoPlayerSection VideoPostcardModels"
ports["FramePostcardPolicy.swift PlayerFramePostcardView.swift"] = "VideoPostcardModels VideoPostcardRenderer VideoPostcardSheet VideoPlayerSection"
ports["HotDanmakuPolicy.swift HotDanmakuBar.swift"] = "HotDanmakuPolicy HotDanmakuBar DanmakuConfig DanmakuManager VideoPlayerSectionHosts DanmakuSettingsPanel SettingsManager"
ports["Danmaku.swift DanmakuInteractionPolicy.swift DanmakuRenderView.swift Transport.swift PlaybackUI.swift ChapterControls.swift PlayerTools.swift Preferences.swift"] = "HotDanmakuPolicy HotDanmakuBar DanmakuConfig DanmakuManager VideoPlayerSectionHosts DanmakuSettingsPanel SettingsManager"
ports["VideoHDRPolicy.swift PlayerHDRHost.swift ChapterControls.swift"] = "VideoHdrPresentationPolicy VideoPlayerSection"
ports["UPPreviewPolicy.swift UPPreview.swift"] = "UpPreviewSheet UpPreviewSheetPolicy PortraitVideoPager PortraitCommentPresentationPolicy ApiClient"
ports["PortraitCommentPolicy.swift PortraitChrome.swift PortraitSwitchPolicy.swift ShortVideo.swift"] = "UpPreviewSheet UpPreviewSheetPolicy PortraitVideoPager PortraitCommentPresentationPolicy ApiClient"
ports["VideoCommentPolicy.swift Discussion.swift Social.swift PlaybackUI.swift PortraitComments.swift CommentBlockSettings.swift Preferences.swift"] = "VideoCommentBackToTopPolicy VideoContentSection VideoCommentCountPolicy SubReplySortPolicy VideoCommentViewModel CommentPaginationPolicy ResponseModels BackToTopSettingsStore SettingsManager"
ports["FrameNotePolicy.swift FrameNoteSession.swift FrameAnnotation.swift PlayerFrameOCRView.swift PlayerFramePostcardView.swift VideoNoteSheet.swift"] = "VideoPostcardModels VideoPlaybackViewModel VideoPlayerSection VideoFrameOcrSheet VideoFrameAnnotationSheet VideoPostcardSheet VideoNoteRepository VideoNoteResponse"
ports["PlayerDLNAMonitorPolicy.swift PlayerDLNAController.swift PlayerCastRelayPolicy.swift Transport.swift"] = "SsdpCastClient LocalProxyServer VideoPlayerOverlay DlnaCastPlugin"
ports["ReplyThreadPolicy.swift ReplyThreadView.swift Discussion.swift Social.swift CommentBlockSettings.swift Preferences.swift"] = "SubReplyThreadRows SubReplyThreadRowContent SubReplyDetailComponents SubReplySheet VideoDetailScreenStateHolder SettingsManager SubReplySortPolicy AppMotionEasing"
ports["PortraitPagerLockPolicy.swift ShortVideo.swift"] = "PortraitPagerSwitchPolicy PortraitVideoPager PortraitVideoCoverLayer"
ports["PlaybackNetworkSpeedPolicy.swift PlayerLoadingIndicator.swift ShortVideo.swift PlaybackUI.swift ChapterControls.swift"] = "BiliTvBufferingIndicator PortraitVideoCoverLayer VideoPlayerOverlay VideoPlayerSection VideoPlayerSectionSuccessOverlay"
ports["PlaybackNetworkSpeedPolicy.swift PlayerLoadingIndicator.swift PlaybackInformation.swift PlayerSurface.swift Transport.swift PlaybackMediaTransfer.swift"] = "BiliTvBufferingIndicator VideoPlayerOverlay PlaybackBandwidthLimiter PlaybackMediaCache"
ports["MiniFullscreenRotationPolicy.swift MiniPlayer.swift ChapterControls.swift Transport.swift"] = "FullscreenPlayerOverlay MiniPlayerManager VideoPlayerOverlay"
ports["VideoSummaryPolicy.swift PlayerTools.swift Network.swift VideoNoteSheet.swift PlaybackUI.swift"] = "AiSummaryFetchPolicy AiSummaryRetryPolicy AiSummaryUiPolicy AiSummarySection VideoSupplementSection AiSummaryNoteDraftPolicy VideoPlaybackViewModel VideoRepository AiSummaryResponse"
ports["CommentActionPolicy.swift CommentActionView.swift Network.swift Social.swift Discussion.swift PlaybackUI.swift"] = "CommentTranslationPolicy ReplyTranslationViewModel ReplyComponents CommentGrpcRepository BiliGrpcClient ProtoWire HtmlEntityUtils ResponseModels CommentMentionInsertPolicy CommentInputDialog VideoPlaybackViewModel CommentRepository"
ports["DetailBackPolicy.swift PlaybackUI.swift ChapterControls.swift PlayerSurface.swift LandscapeComments.swift Transport.swift Preferences.swift"] = "VideoDetailBackPolicy VideoDetailScreenStateHolder VideoDetailPhoneContent PlaybackSettingsScreen SettingsManager"
ports["RelatedVideoCardPolicy.swift RelatedVideoCard.swift PlaybackUI.swift"] = "RelatedVideoActionPolicy RelatedVideoCardLayoutPolicy RelatedVideoItem RelatedVideoList VideoContentSection AiSummarySection WatchLaterRepository"
ports["DanmakuColorPolicy.swift DanmakuColorView.swift Danmaku.swift Watch.swift PlaybackUI.swift PlayerTools.swift Transport.swift Preferences.swift DanmakuRenderView.swift"] = "DanmakuTypeFilterPolicy DanmakuViewportPolicy DanmakuComposerPolicy DanmakuColorOptions DanmakuSendDialog DanmakuRepository DanmakuProto DanmakuParser SettingsModels PortraitVideoPager DanmakuViewportHost TextDrawItem VideoRepository"
ports["PortraitMainPlayerSyncPolicy.swift ShortVideo.swift PlayerSurface.swift PlaybackUI.swift"] = "PortraitMainPlayerSyncPolicy PortraitProgressSyncPolicy PortraitVideoPager PortraitDetailSheet VideoDetailScreenStateHolder VideoDetailTransitionPolicy"
ports["BpxPlayerTrackPolicy.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift PluginSettings.swift Transport.swift SubtitleUI.swift CaptionSessionPolicy.swift PlaybackUI.swift PortraitChrome.swift Danmaku.swift"] = "BpxPlayerTrackMergePolicy BpxModels BpxSandboxRuntime VideoPlaybackViewModel BpxOfflineCodec BpxCompatibility BpxInstaller BpxInstallAuditSheet BpxSettingsPolicy DanmakuManager ExternalMediaDanmaku"
ports["DanmakuComposerPolicy.swift LandscapeDanmakuComposer.swift PlayerTools.swift PlayerSurface.swift PlaybackUI.swift"] = "LandscapeDanmakuComposer PlainLandscapeDanmakuComposer DanmakuSendDialog DanmakuComposerPolicy VideoPlayerOverlay VideoPlaybackViewModel DanmakuRepository ApiClient SendDanmakuResponse"
ports["EpisodeSheetPolicy.swift EpisodeGuide.swift EpisodePanel.swift PlaybackUI.swift Network.swift"] = "EpisodeSheetLayoutPolicy PlayerEpisodeMenuPolicy EpisodeSelectionSheet PlayerEpisodeMenu CollectionSheet CollectionEpisodeAccessPolicy SharedContentRepository EpisodeListNavigationActions"
ports["SpecialDanmakuPolicy.swift SpecialDanmakuSource.swift Danmaku.swift Transport.swift"] = "SpecialDanmakuSource SpecialDanmakuIndexReader SpecialDanmakuWindow DanmakuProto DanmakuManager"
ports["PortraitMainPlayerSyncPolicy.swift Transport.swift ShortVideo.swift PlaybackUI.swift"] = "PortraitDetailPresentationPolicy VideoDetailScreenStateHolder PortraitMainPlayerSyncPolicy PortraitVideoPager"
ports["OfflineSpecialDanmaku.swift SpecialDanmakuPolicy.swift SpecialDanmakuSource.swift CachePolicy.swift CacheTransfer.swift Network.swift Danmaku.swift Transport.swift"] = "DownloadDanmakuAssetService DanmakuRepository DanmakuContentRepository SpecialDanmakuSource SpecialDanmakuIndexReader SpecialDanmakuWindow DanmakuManager"
ports["VideoConversationPolicy.swift Network.swift Social.swift Discussion.swift"] = "CommentGrpcRepository CommentRepository VideoCommentViewModel SubReplyDetailComponents SubReplySortPolicy CommentPagingSession BiliGrpcClient ProtoWire ResponseModels"
ports["PlayerRouteAudioPolicy.swift PlaybackInformation.swift Transport.swift Preferences.swift"] = "BluetoothAudioExperiencePolicy PlaybackLoadPreferences VideoPlaybackViewModel PiliPlayerMenuStore BackgroundAudioService PlayerAudioBluetoothDialog PiliPlaybackInformationDialog AudioStreamSelectionPolicy"
ports["BluetoothCalibratorPolicy.swift BluetoothCalibrator.swift PlaybackInformation.swift"] = "BluetoothAvSyncCalibratorDialog PlayerAudioBluetoothDialog BluetoothAudioExperiencePolicy"
ports["PortraitChrome.swift PlayerTools.swift DanmakuComposerPolicy.swift"] = "PortraitVideoPager DanmakuComposerPolicy DanmakuSendDialog DanmakuRepository"
ports["AdvancedDanmakuPolicy.swift Models.swift Network.swift PortraitMainPlayerSyncPolicy.swift PlaybackUI.swift ShortVideo.swift"] = "BasModels BasDanmakuOverlay BasScriptParser VideoPlayerSectionHosts PortraitMainPlayerSyncPolicy PortraitVideoPager"
ports["AdvancedDanmakuPolicy.swift Models.swift"] = "BasScriptParser BasLexer BasModels BasDanmakuOverlay"
ports["DanmakuRenderPolicy.swift DanmakuRenderView.swift AdvancedDanmakuView.swift"] = "SpecialDanmakuThermalPolicy AdvancedDanmakuOverlay BasDanmakuOverlay DeviceThermalBudgetPolicy"
ports["ListenQueuePolicy.swift ListenQueueSection.swift PlaybackUI.swift Library.swift Transport.swift Design.swift"] = "PlaylistManager AudioModeMusicPlayer MusicPlayerContent ListenVideoScreen ListenVideoViewModel"
ports["ListenOrderPolicy.swift ListenOrderControls.swift PlaybackUI.swift Library.swift Transport.swift Account.swift Preferences.swift"] = "PlaylistManager PlaylistTransportPreferences VideoPlaybackViewModel MusicPlayerVisualPolicy MusicPlayerContent"
ports["HotDanmakuBar.swift HotDanmakuPolicy.swift HotDanmakuCountView.swift PlaybackUI.swift"] = "HotDanmakuBar HotDanmakuPolicy AnimatedCountText AppMotionEasing VideoPlayerSectionHosts"
ports["LargeScreenDetailPolicy.swift PlaybackUI.swift ChapterControls.swift Preferences.swift"] = "LargeScreenVideoLayoutPolicy LargeScreenVideoLayout TabletVideoLayoutPolicy TabletVideoLayout"
ports["AdvancedDanmakuPolicy.swift PlaybackUI.swift ShortVideo.swift Reading.swift"] = "BasDanmakuOverlay BasModels BasScriptParser VideoPlayerSectionHosts"
ports["DanmakuPackPolicy.swift DanmakuPackView.swift Danmaku.swift PlayerTools.swift Transport.swift CacheExport.swift"] = "DanmakuExportCodec CommunityDanmakuPackPolicy CommunityDanmakuPackDialog DanmakuSettingsPanel DanmakuManager VideoPlayerSectionSuccessOverlay DanmakuCloudRuleSyncPolicy DanmakuProto"
ports["NextWatchPolicy.swift VideoQueuePolicy.swift Transport.swift PlaybackUI.swift PlayerSurface.swift"] = "NextWatchOverlay VideoPlayerSection VideoPlaybackViewModel NextWatchSuggestion EndScreenNextPromptPolicy"
ports["CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift FullscreenTools.swift PlayerViewport.swift ShortVideo.swift Preferences.swift"] = "PiliSubtitleTools BiliSubtitlePolicy SubtitleControlModel PortraitSubtitleOverlay VideoPlayerSectionPolicy VideoPlayerSection SettingsManager"
ports["TabletContentPolicy.swift TabletContentPane.swift PlaybackUI.swift"] = "TabletVideoLayout TabletVideoLayoutPolicy TabletOwnerUploadsPane TabletOwnerUploadsViewModel SpaceVideoPagingSource ForwardPagingSource ForwardPagingSession SpaceLoadPolicy UserContentRepository"
ports["PlaybackResumeNoticePolicy.swift PlaybackResumeFeedback.swift Transport.swift PlaybackUI.swift Account.swift Preferences.swift"] = "PlaybackResumeNoticePolicy PlaybackResumeFeedback PartResumeNoticeChip VideoPlaybackViewModel VideoPlayerSection SettingsManager"
ports["VideoCommentSearchPolicy.swift VideoCommentSearch.swift Social.swift Discussion.swift PlaybackUI.swift PortraitComments.swift LandscapeComments.swift"] = "CommentSearchLoader CommentSearchWorkGate CommentSearchSheet VideoCommentViewModel ReplyComponents ResponseModels"
ports["ReplySharePolicy.swift ReplyShareImage.swift Social.swift Discussion.swift PlaybackUI.swift"] = "ReplyCommentImageSaver ReplyComponents ShareImageDocument ShareImagePreviewSheet ShareImageRenderer ReplyShareContext"
ports["AudioBarPolicy.swift AudioBar.swift App.swift MiniPlayer.swift Preferences.swift Library.swift Transport.swift PlaybackUI.swift"] = "AudioBarReturnPolicy MiniPlayerManager AudioNowPlayingVisibilityPolicy AudioNowPlayingBar AudioNowPlayingSession AppNavigationBottomChrome SettingsManager"
ports["ChapterPolicy.swift ChapterControls.swift FullscreenTools.swift"] = "GestureLevelOverlay GestureLevelOverlayPolicy GlassGestureLevelHapticPolicy Md3GestureLevelHapticPolicy AnimatedGesturePercentText"
ports["VideoCommentHeaderPolicy.swift VideoCommentVote.swift VideoCommentPolicy.swift Discussion.swift CommentActionView.swift Social.swift Network.swift PortraitComments.swift"] = "ResponseModels VideoCommentVoteCard DynamicVoteDialog DynamicVoteRepository DynamicVoteModels VideoContentSection VideoCommentSheetHost VideoCommentViewModel"
ports["Recovery.swift PlaybackCDNDiagnostics.swift Transport.swift PlaybackInformation.swift"] = "CdnRegionPolicy CdnRegionPlugin CdnRangeRequest PlaybackCdnPlugin PlaybackCdnDiagnostics CdnTransferPanel PlaybackNetworkDiagnostics VideoPlaybackViewModel"
ports["PlaybackLifetimePolicy.swift MiniPlayer.swift MiniPlayerPolicy.swift PlaybackUI.swift Transport.swift"] = "PlaybackLifecycleCoordinator PlayerLifecyclePlaybackPolicy VideoPlayerState"
ports["InlineCommentRefreshPolicy.swift Discussion.swift PlaybackUI.swift"] = "VideoCommentRefreshContainer PortraitDetailPresentationPolicy VideoDetailPhoneInlineLayout VideoContentSection VideoDetailInlineScrollRecovery VideoDetailReturnLoadBudgetPolicy AdaptivePullToRefreshPolicy"
ports["VideoTripleHoldPolicy.swift VideoTripleSheet.swift PlaybackUI.swift PortraitEngagement.swift"] = "VideoTriplePressState TriplePressHapticPolicy VideoActionSection TripleActionMotionSpec"
ports["CaptionClockPolicy.swift CaptionPlaybackClock.swift SubtitleUI.swift SubtitlePolicy.swift Transport.swift ChapterControls.swift"] = "PlaybackPositionTimeline PlaybackPositionState PlaybackWindowVisibility SubtitlePositionTimeline VideoPlayerSection PortraitSubtitleOverlay PiliSubtitleTools BiliSubtitlePolicy PiliSubtitleSession SubtitleDocumentCodec"
ports["PlayerSurfacePolicy.swift PlayerSurface.swift"] = "VideoPlayerOverlayVisualPolicy VideoPlayerOverlay TopControlBar OnlineCountPolling LandscapeUpInfo CenterPlaybackControl"
ports["PortraitDetailPolicy.swift PortraitDetailSheet.swift PortraitSwitchPolicy.swift PortraitChrome.swift ShortVideo.swift"] = "PortraitDetailSheet PortraitDetailVideoListPolicy PortraitVideoPager PortraitCollectionPolicy VideoOwnerLiveBadge"
ports["PlaybackSeekPolicy.swift PlayerSurface.swift Transport.swift ChapterControls.swift ShortVideo.swift PlaybackUI.swift"] = "PlaybackSeekController VideoPlayerSection PortraitVideoPager"
ports["PlaybackReleasePolicy.swift PlaybackRelease.swift App.swift Library.swift Transport.swift CardPosters.swift PlaybackUI.swift"] = "PlaybackReleaseScheduler VideoPlayerState HomeFeedCoverPreload"
ports["PlaybackIssuePolicy.swift PlaybackIssueNotice.swift PlaybackInformation.swift ChapterControls.swift Preferences.swift Transport.swift PlaybackUI.swift ShortVideo.swift"] = "PlaybackUserActionTracker VideoPlayerState PlayerOverlayModels VideoPlayerOverlay PlaybackSettingsScreen SettingsModels"
ports["SponsorPreviewPolicy.swift SponsorBlockSettings.swift Transport.swift"] = "SponsorContributionEditorState VideoPlaybackViewModel VideoPlayerSectionHosts VideoPlaybackPolicies SponsorBlockPlaybackSession"
ports["VideoPartOrderPolicy.swift Transport.swift NextWatchPolicy.swift EpisodeGuide.swift EpisodePanel.swift PlaybackUI.swift FullscreenTools.swift"] = "PiliPlaybackOrder NextWatchSuggestion PiliCollectionMenuSession VideoPlaybackViewModel"
ports["ChapterPolicy.swift PlayerSurfacePolicy.swift PlayerSurface.swift FullscreenTools.swift Transport.swift ChapterControls.swift ShortVideo.swift"] = "PlaybackOrderDisplayPolicy PlaybackOrderSelectionSheetPolicy PlaybackOrderSelectionSheet VideoPlayerMenuEntries PlaybackCompletionBehaviorSyncPolicy VideoPlaybackViewModel PortraitVideoPager SettingsModels"
ports["SponsorLibraryPolicy.swift Transport.swift"] = "PluginPollingPolicy SponsorBlockPlaybackSession SponsorBlockPlugin VideoPlaybackViewModel"
ports["SponsorLibraryPolicy.swift SponsorBlockSettings.swift"] = "SponsorContributionEditorState SponsorContributionDraftMemory VideoPlaybackViewModel SponsorBlockPlaybackSession SponsorBlockSessionApi"
ports["SponsorLibraryPolicy.swift SponsorBlockSettings.swift Transport.swift"] = "PlayerSponsorSegmentsPanel SponsorBlockModels LocalSponsorStore SponsorBlockPlaybackSession VideoPlaybackViewModel SponsorBlockPlugin"
ports["SponsorInferencePolicy.swift SponsorBlockPolicy.swift OfflineSponsorPolicy.swift SponsorLibraryPolicy.swift SponsorBlockSettings.swift Transport.swift PlayerTools.swift"] = "LocalSponsorDetector LocalSponsorStore SponsorBlockPlaybackSession SponsorBlockPlugin AiSummaryFetchPolicy VideoPlaybackViewModel"
ports["SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift"] = "LocalSponsorDetector SponsorBlockPlugin SponsorBlockPlaybackSession SubtitleContentRepository SubtitleCueMemoryCache"
ports["SponsorSocialPolicy.swift SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift"] = "LocalSponsorDetector SponsorBlockPlugin CommentRepository SponsorBlockPlaybackSession"
ports["SponsorSocialPolicy.swift SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Danmaku.swift Transport.swift"] = "LocalSponsorDetector SponsorBlockPlugin DanmakuContextMenu DanmakuContentRepository VideoPlayerDanmakuLoadPolicy"
ports["PlaybackSessionPolicy.swift PlaybackUI.swift Transport.swift"] = "PlaybackPostLoadPlan VideoPlaybackViewModel PluginPollingPolicy"
ports["EpisodeGuide.swift EpisodePanel.swift PortraitChrome.swift PlayerSurface.swift Transport.swift"] = "OnlineCountPolling VideoOnlineCountVisibilityEffect VideoOnlineCountLabel PlaybackPostLoadPlan VideoPlaybackViewModel"
ports["RelatedVideoCardPolicy.swift RelatedVideoCard.swift Library.swift PlaybackUI.swift PortraitEngagement.swift UPPreview.swift"] = "VideoPlaybackViewModel ActionRepository RelatedVideoItem PlaybackPostLoadPlan"
ports["MiniFullscreenRotationPolicy.swift PlaybackUI.swift ChapterControls.swift Transport.swift"] = "ContinuousPlayerTransitionPolicy VideoDetailBackPolicy FullscreenPlayerOverlay VideoDetailPlayerTransitionHost"
ports["LargeScreenDetailPolicy.swift PlayerViewport.swift PlaybackUI.swift"] = "LargeScreenInWindowFullscreenMotion LargeScreenVideoLayout TabletVideoLayout VideoDetailPlayerTransitionHost"
ports["VideoQueuePolicy.swift Preferences.swift ChapterControls.swift PlaybackUI.swift PlayerSurface.swift PlayerDrawer.swift"] = "DetailRelatedVisibility FullscreenRelatedVisibility VideoDetailSettingsCache SettingsManager VideoPlayerSection TabletVideoLayout PlaylistManager"
ports["VideoQueuePolicy.swift Transport.swift PlayerDrawer.swift PlayerSurface.swift PlaybackUI.swift"] = "FullscreenRelatedVisibility PlayerUpNextAndDrawerOverlays PlaylistManager VideoPlayerSection"
ports["PlayerSurfacePolicy.swift ChapterControls.swift Transport.swift"] = "VideoDetailPlatformPolicy VideoDetailScreenStateHolder"
ports["Transport.swift SponsorLibraryPolicy.swift PlaybackSessionPolicy.swift"] = "PlaybackPostLoadPlan PluginPollingPolicy VideoPlaybackViewModel"
ports["BpxControlPolicy.swift PluginSettings.swift ChapterControls.swift Transport.swift Preferences.swift"] = "BpxPlayerControlHost BpxPolicy BpxSandboxRuntime BpxLifecycle VideoPlaybackViewModel"
ports["BpxLocalTrackPolicy.swift BpxControlPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift PluginSettings.swift Transport.swift"] = "BpxPlayerControlHost BpxPolicy BpxSandboxRuntime BpxLifecycle BpxInstaller BpxInstallAuditSheet VideoPlaybackViewModel"
ports["BpxFormPolicy.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift"] = "BpxSettingsPolicy BpxSettingsRenderer BpxModels BpxSandboxRuntime BpxInstaller"
ports["DanmakuPackPolicy.swift DanmakuPackView.swift Transport.swift BpxPlayerTrackPolicy.swift"] = "DanmakuManager DanmakuExportCodec VideoPlayerSectionSuccessOverlay BpxPlayerTrackMergePolicy"
ports["PlaybackSeekPolicy.swift Transport.swift ChapterControls.swift"] = "PlaybackTransitionPolicy PlaybackFirstFrameTracker VideoPlaybackViewModel PlaybackSeekController"
ports["SponsorLibraryPolicy.swift Transport.swift"] = "VideoPlaybackPolicies VideoPlaybackViewModel OfflineSponsorPlayback SponsorBlockPlaybackSession"
ports["SponsorInsightPolicy.swift SponsorInsightView.swift SponsorBlockSettings.swift Library.swift Transport.swift"] = "SponsorBlockInsightPolicy SponsorBlockInsightSection VideoPlaybackViewModel"
ports["SponsorBlockPolicy.swift SponsorInsightPolicy.swift SponsorInsightView.swift SponsorDaily.swift SponsorBlockSettings.swift Library.swift App.swift"] = "SponsorBlockInsightPolicy SponsorBlockDailySummaryWorker SponsorBlockPlugin SponsorBlockInsightSection"
ports["SponsorBlockPolicy.swift SponsorBlockSettings.swift ChapterControls.swift PlayerSurface.swift Transport.swift"] = "SponsorBlockPlugin SponsorBlockCommunityPolicy SponsorBlockModels PlayerOverlayModels SponsorBlockPlaybackSession"
ports["SponsorBlockPolicy.swift SponsorFeedPolicy.swift SponsorFeedBadge.swift SponsorBlockSettings.swift Transport.swift"] = "SponsorBlockPlugin SponsorBlockServerRouter SponsorBlockRepository SponsorBlockPlaybackSession SponsorFeedBadge"
ports["SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift"] = "SponsorBlockCommunityPolicy SponsorBlockRepository SponsorBlockPlugin SponsorBlockPlaybackSession"
ports["MiniPlayer.swift MiniPlayerPolicy.swift"] = "MiniPlayerManager MiniPlayerOverlay MiniPlayerOverlayLayoutPolicy MiniPlayerOverlayPositionPolicy AppMotionEasing"
ports["RemotePlaybackPolicy.swift PlayerRouteAudioPolicy.swift Transport.swift"] = "BluetoothAudioExperiencePolicy BackgroundAudioService MiniPlayerManager PlayerVolumeFadeController"
ports["DashPolicy.swift Models.swift Transport.swift PlayerSurface.swift PlaybackUI.swift PortraitChrome.swift FullscreenTools.swift"] = "VideoPlaybackUseCase QualitySelectionPolicy"
ports["PortraitSwitchPolicy.swift ShortVideo.swift Transport.swift"] = "PortraitVideoPager PortraitPlaybackAdvancePolicy PortraitCollectionPolicy PortraitPagerSwitchPolicy"
ports["PlaybackIssuePolicy.swift PlaybackIssueNotice.swift PlaybackUI.swift Transport.swift ChapterControls.swift Preferences.swift"] = "VideoDetailOverlayHost VideoPlaybackPolicies VideoPlaybackViewModel SettingsManager SettingsModels PlaybackSettingsScreen"
ports["ChapterPolicy.swift ChapterControls.swift Transport.swift Preferences.swift Account.swift"] = "SettingsModels PlaybackSettingsScreen VideoPlayerGestureFeedback VideoPlayerSectionPolicy TwoFingerSpeedFeedbackOverlay VideoPlayerSection PlayerSettingsStore SettingsManager ContentDisplayPreferences FullscreenPlayerOverlay ContentDisplayPreferencesUi"
ports["DashPolicy.swift PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Transport.swift"] = "VideoPlaybackPolicies VideoPlaybackViewModel QualityManager VideoResponse VideoDetailOverlayHost"
ports["PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift PlaybackUI.swift ShortVideo.swift Transport.swift"] = "PortraitVideoPager PortraitMainPlayerSyncPolicy PortraitProgressSyncPolicy PlaylistManager PlaybackCompletionPolicy PortraitPlaybackAdvancePolicy"
ports["ChapterPolicy.swift ChapterControls.swift Transport.swift FullscreenTools.swift PlaybackUI.swift ShortVideo.swift Preferences.swift"] = "VideoPlayerSection VideoPlayerSectionPolicy VideoPlayerGestureFeedback SettingsManager BangumiPlayerComponents OfflineVideoPlayerScreen PortraitVideoPager"
ports["MiniPlayerPolicy.swift SystemPicture.swift Transport.swift ChapterControls.swift PlaybackUI.swift"] = "MiniPlayerManager VideoDetailPlatformEffectsHost PlayerPipEntryAction"
ports["DashPolicy.swift PlaybackSessionPolicy.swift Account.swift Preferences.swift ShortVideo.swift Transport.swift PlaybackIssuePolicy.swift"] = "PlaybackQualityMode NetworkUtils QualityManager VideoPlaybackUseCase VideoPlaybackViewModel VideoPlaybackPolicies SettingsManager PlaybackSettingsScreen NextContinuationPreheater VideoResponse SelectionUtils"
ports["PortraitSwitchPolicy.swift Transport.swift ShortVideo.swift"] = "MiniPlayerManager BluetoothAudioExperiencePolicy PortraitVideoPager PlaylistManager PortraitMainPlayerSyncPolicy"
ports["PlayerSurfacePolicy.swift PlaybackSeekPolicy.swift Transport.swift"] = "VideoDetailPlatformPolicy VideoDetailScreenStateHolder PlaybackSeekController VideoPlayerSection"
ports["Recovery.swift Transport.swift Audio.swift PlaybackInformation.swift MiniPlayer.swift Preferences.swift"] = "MiniPlayerManager VideoDetailPlayerFactory PlayerLifecyclePlaybackPolicy BackgroundAudioService SystemMediaPreferences PlaybackSettingsScreen PlaybackSettingDirectory SettingsManager PlaybackPreferencesSettings"
ports["MiniFullscreenRotationPolicy.swift PlaybackUI.swift ChapterControls.swift Transport.swift Preferences.swift"] = "PlayerRotationSensitivity PlayerAutoRotateObserver VideoDetailPlatformPolicy VideoDetailScreenStateHolder ContentDisplayPreferences SettingsManager"
ports["DashPolicy.swift PlaybackSessionPolicy.swift Network.swift Transport.swift FullscreenTools.swift PlayerSurface.swift PortraitChrome.swift PlaybackUI.swift"] = "VideoPlaybackViewModel VideoPlaybackUseCase NextContinuationPreheater PlaybackQualityMode VideoLoadPolicy"
ports["PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift ShortVideo.swift PlaybackUI.swift"] = "PlaylistManager PortraitVideoPager PortraitMainPlayerSyncPolicy PortraitPlaybackAdvancePolicy PlaybackCompletionPolicy"
ports["DashPolicy.swift Transport.swift Account.swift ShortVideo.swift Preferences.swift"] = "PlaybackLoadPreferences NetworkUtils SettingsManager PlaybackSettingsScreen PlaybackSettingsSelectionPolicy"
ports["CachePolicy.swift CacheTransfer.swift Library.swift Transport.swift"] = "PlaybackHttpDataSourceFactory PlaybackMediaCache VideoPlaybackPolicies VideoPlaybackViewModel VideoPlayerState"
ports["AudioBarPolicy.swift AudioBar.swift Account.swift Activity.swift Reading.swift Inbox.swift Discussion.swift Explore.swift Audio.swift"] = "AudioNowPlayingBar AppNavigationBottomChrome AudioNowPlayingVisibilityPolicy BottomBarScrollHidePolicy SettingsPageScaffold"
ports["DanmakuColorPolicy.swift Preferences.swift PlayerTools.swift ShortVideo.swift DanmakuRenderView.swift PlaybackUI.swift"] = "DanmakuAdaptiveContrastPolicy TextDrawItem DanmakuSettingsStore DanmakuSettingsPanel DanmakuSettingsPolicy DanmakuConfig DanmakuManager PortraitVideoPager VideoPlayerSectionHosts"
ports["PlaybackUI.swift AudioBar.swift Library.swift Transport.swift Audio.swift PlaybackSessionPolicy.swift"] = "AudioModeScreen MusicPlayerContent AppNavigationBottomChrome AudioNowPlayingVisibilityPolicy AudioNowPlayingBar AudioNowPlayingSession LyricsParser LyricsTimelinePolicy LyricsHighlightPolicy LyricsModels AppleMusicLyricsView AppleMusicKaraokeText PlayerMiniLyrics"
ports["Danmaku.swift Transport.swift DanmakuRenderView.swift"] = "DanmakuManager DanmakuPlaybackSyncPolicy"
ports["VideoNoteEditor.swift FrameNotePolicy.swift Library.swift PlaybackUI.swift VideoNoteSheet.swift"] = "VideoNoteEditorStatePolicy AiSummaryNoteDraftPolicy VideoNoteModels VideoNoteRepository VideoNoteSection VideoPlaybackViewModel VideoFreeAiChatController"
ports["CompanionModelPolicy.swift CompanionModel.swift CompanionChatPolicy.swift PluginSettings.swift"] = "AiModelProtocol AiModelNativeSpec AiModelConfigStore VideoFreeAiChatController AiToolProtocol VideoNoteModels AiVideoCompanionHost"
ports["VideoCompanion.swift PlaybackUI.swift CompanionChatPolicy.swift CompanionModel.swift VideoNoteSheet.swift"] = "AiVideoCompanionHost VideoFreeAiChatController VideoFreeAiChatSheet VideoCompanionSnapshotModels AiSummaryNoteDraftPolicy VideoNoteModels"
ports["CompanionModelPolicy.swift CompanionModel.swift CompanionImage.swift VideoCompanion.swift"] = "AiImageEncoder AiModelProtocol VideoFreeAiChatController VideoFreeAiChatSheet VideoPlayerSectionHosts"
ports["CompanionSkillPolicy.swift CompanionSkillSettings.swift CompanionChatPolicy.swift VideoCompanion.swift"] = "AiSkillEngine AiSkillStore AiSkillSettingsComponents VideoFreeAiChatController VideoFreeAiChatSheet"
ports["CompanionModel.swift CompanionStreamPolicy.swift VideoCompanion.swift"] = "AiModelProtocol AiModelConfigStore VideoFreeAiChatController VideoFreeAiChatSheet"
ports["PlayerCastContinuationPolicy.swift Transport.swift"] = "VideoPlayerOverlay CastPluginApi"
ports["LiveProtocol.swift LiveChat.swift PlaybackUI.swift ChapterControls.swift PlayerTools.swift DanmakuRenderView.swift LiveBulletDisplay.swift"] = "LiveRealtimeMessagePolicy LivePlayerViewModel LiveRoomPreferences LiveDanmakuSettingsPolicy LiveDanmakuAdvancedSettings LiveDanmakuRenderPolicy LiveDanmakuOverlay DanmakuAdaptiveContrastPolicy DanmakuModels SettingsManager"
ports["CompanionChatPolicy.swift CompanionModel.swift VideoCompanion.swift"] = "AiModelConfigStore VideoFreeAiChatController VideoFreeAiChatSheet"
ports["FullscreenTools.swift ChapterPolicy.swift"] = "ChapterListPanel VideoPlayerSectionPolicy"
ports["MiniFullscreenRotationPolicy.swift Transport.swift PlaybackUI.swift ChapterControls.swift"] = "PlayerAutoRotateObserver VideoDetailPlatformPolicy VideoDetailStateHolderSections"
ports["BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift Transport.swift"] = "BpxModels BpxCompatibility BpxSandboxRuntime BpxPlayerControlHost BpxPolicy"
ports["LiveProtocol.swift LiveBulletDisplay.swift PlaybackUI.swift LiveChat.swift Preferences.swift DanmakuColorPolicy.swift"] = "LiveDanmakuSettingsPolicy LiveRoomPreferences LivePlayerScreen LiveDanmakuAdvancedSettings LiveDanmakuRenderPolicy DanmakuSettingsStore DanmakuConfig DanmakuSettingsPolicy"
ports["BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxDocumentPolicy.swift BpxDetailPanel.swift ScriptModule.swift PlaybackUI.swift"] = "BpxModels BpxPolicy BpxVideoDetailSlots BpxSheetBlocks BpxSandboxRuntime"
ports["BpxDocumentPolicy.swift BpxDetailPanel.swift BpxCallbackPolicy.swift ScriptModule.swift"] = "BpxVideoDetailSlots BpxSheetBlocks BpxPolicy BpxSandboxRuntime"
ports["BpxDocumentPolicy.swift BpxDetailPanel.swift"] = "BpxVideoDetailSlots BpxModels BpxSheetBlocks"
ports["BpxManagedSummary.swift BpxDocumentPolicy.swift BpxLifecycleHost.swift BpxLocalTrackSettings.swift"] = "BpxDiagnosticsSheet BpxRuntimeLogStore BpxManagedAiBlock BpxInstaller PluginLifecycle"
ports["BpxManagedSummary.swift BpxDocumentPolicy.swift BpxDetailPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift CompanionModel.swift CompanionStreamPolicy.swift PluginSettings.swift VideoCompanion.swift"] = "BpxManagedAiBlock BpxManagedAiPolicy BpxRuntimeLogStore BpxPolicy BpxModels BpxOfflineCodec AiModelConfigStore"
ports["BpxSheetFormPolicy.swift BpxSheetForm.swift BpxDocumentPolicy.swift BpxDetailPanel.swift"] = "BpxSheetBlocks BpxModels BpxPolicy BpxVideoDetailSlots"
ports["BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxMenuPolicy.swift BpxDetailPanel.swift ScriptModule.swift PlaybackUI.swift"] = "BpxActions BpxActionMenus BpxPolicy BpxNetworkGuard BpxSandboxRuntime BpxVideoDetailSlots VideoPlayerOverlay"
ports["BpxImagePolicy.swift BpxImageRow.swift BpxDocumentPolicy.swift BpxDetailPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift"] = "BpxModels BpxSheetBlocks BpxOfflineCodec BpxPolicy BpxNetworkGuard BpxVideoDetailSlots"
ports["BpxRowMenu.swift BpxMenuPolicy.swift BpxDetailPanel.swift Design.swift PlaybackUI.swift RelatedVideoCard.swift Discussion.swift VideoCommentSearch.swift"] = "VideoCard RelatedVideoActionSheet ReplyComponents BpxActionMenus BpxActions"
ports["BpxStoragePolicy.swift BpxStorage.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxDetailPanel.swift ScriptModule.swift Transport.swift"] = "BpxQuickJsEngine BpxSandboxRuntime BpxInstaller BpxLifecycle"
ports["BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxLifecycleHost.swift BpxStorage.swift ScriptModule.swift App.swift"] = "BpxLifecycle BpxInstaller BpxPolicy BpxQuickJsEngine PluginLifecycle"
ports["BpxLocalTrackSettings.swift BpxUpdatePolicy.swift"] = "BpxPolicy BpxInstaller BpxInstallAuditSheet BpxSettingsPolicy BpxCompatibility"
ports["VideoBookmarkPolicy.swift VideoBookmarkStore.swift VideoBookmarkSyncPolicy.swift VideoBookmarkSync.swift VideoBookmarkSheet.swift PlaybackUI.swift PluginSettings.swift BpxImageRow.swift"] = "BpxActionMenus BpxVideoDetailSlots BpxNetworkGuard BpxQuickJsEngine BpxPolicy BpxSandboxRuntime"
ports["ShortVideo.swift PortraitProgressBar.swift PlaybackUI.swift Transport.swift ProgressHeatPolicy.swift"] = "PortraitPageSupplement PortraitVideoPager SettingsManager PbpProgressPolicy VideoProgressBar"
ports["BpxLocalTrackSettings.swift BpxLifecycleHost.swift BpxLocalTrackPolicy.swift BpxRowMenu.swift BpxMenuPolicy.swift"] = "BpxLifecycle BpxInstaller PluginLifecycle BpxActionMenus"
ports["BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift PluginSettings.swift"] = "BpxComposerPolicy BpxBuiltinCatalog BpxComposerPanelContent CommentInputDialog CommentMention"
ports["AbLoopPolicy.swift SponsorLibraryPolicy.swift Transport.swift"] = "VideoAbLoopPolicy VideoPlayerSection SponsorBlockPlaybackSession VideoPlaybackViewModel"
ports["PlaybackIssueNotice.swift Recovery.swift PlaybackUI.swift ChapterControls.swift Transport.swift"] = "VideoPlaybackViewModel VideoPlayerSection PlaybackCdnDiagnostics VideoPlaybackPolicies"
ports["PlayerSurface.swift PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift"] = "VideoPlayerMenuEntries PiliPlayerMenuSession VideoPlayerOverlay PlayerMenuEditor"
ports["AdaptiveVideoPolicy.swift DashPolicy.swift PlaybackNetworkSpeedPolicy.swift Transport.swift Account.swift Preferences.swift"] = "AdaptiveDashTrackPolicy VideoPlaybackUseCase VideoResponse SettingsManager SettingsModels PlayerSettingsCache PlaybackSettingsScreen"
ports["CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift Discussion.swift"] = "CommentContentProjection AiReplyFilter RepeatedReplyDetector GoodsReplyFilter ContentFilterRules ReplyComponents"
ports["Transport.swift PlayerSurface.swift PortraitChrome.swift PlaybackUI.swift FullscreenTools.swift AdaptiveVideoPolicy.swift"] = "QualityMenu PlaybackQualityMode VideoQuality VideoPlaybackUseCase AdaptiveDashTrackPolicy"
ports["CommentListRPCPolicy.swift MobileCommentPolicy.swift CommentLocationPolicy.swift Network.swift Social.swift VideoCommentPolicy.swift Discussion.swift PortraitComments.swift PlaybackUI.swift"] = "CommentGrpcRepository BiliGrpcClient ProtoWire ResponseModels MobileCommentPagination CommentReadAccessPolicy CommentFirstPageRecovery CommentReadRouteMemo CommentRepository VideoCommentViewModel CommentPagingSession CommentPaginationPolicy SubReplySortPolicy AiReplyFilter"
ports["CommentExcerpt.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift PlaybackUI.swift CommentProjectionPolicy.swift VideoCommentPreviewCache.swift App.swift Discussion.swift"] = "CommentContentProjection ReplyComponents CommentSearchSheet VideoCommentViewModel TabletVideoLayout CommentSearchWorkGate CommentSearchLoader RepeatedReplyDetector AiReplyFilter VideoCommentLoadPolicy"
ports["AdaptiveVideoPolicy.swift DashPolicy.swift Catalog.swift Transport.swift PlaybackUI.swift PortraitChrome.swift PlayerSurface.swift FullscreenTools.swift"] = "AdaptiveDashTrackPolicy VideoPlaybackUseCase VideoPlaybackViewModel VideoPlaybackPolicies PlaybackQualityMode PiliPlayerMenuSession CdnRegionPolicy"
ports["Recovery.swift Transport.swift SystemPicture.swift MiniPlayerPolicy.swift PlayerRouteAudioPolicy.swift"] = "PlayerLifecyclePlaybackPolicy BackgroundAudioService BluetoothAudioExperiencePolicy PlayerPipEntryAction MiniPlayerManager"
ports["ShortVideo.swift PortraitProgressBar.swift PortraitProgressPolicy.swift Transport.swift Danmaku.swift ChapterPolicy.swift"] = "PortraitVideoPager PortraitPageSupplement VideoProgressBar ChapterListPanel ViewPointSegmentBarPolicy PbpProgressPolicy DanmakuManager DanmakuSegmentWindowPolicy VideoRepository"
ports["NativePlaybackPanel.swift FullscreenTools.swift Transport.swift PlayerSurfacePolicy.swift PlaybackUI.swift PlayerTools.swift DanmakuActions.swift"] = "VideoPlayerMenuEntries PiliPlayerMenuSession VideoPlayerOverlay VideoDetailOverlayHost DanmakuPoolSheet DanmakuContextMenu DanmakuSendDialog VideoPlaybackViewModel PlayerMenuEditor"
ports["AdaptiveVideoPolicy.swift Transport.swift"] = "VideoPlaybackViewModel AdaptiveDashTrackPolicy VideoPlaybackUseCase VideoPlaybackPolicies PlaybackQualityMode PiliPlayerMenuSession CdnRegionPolicy"
ports["SystemPicture.swift ChapterControls.swift MiniPlayerPolicy.swift Transport.swift"] = "MainActivity MiniPlayerManager PlayerPipEntryAction"
ports["ChapterControls.swift FullscreenTools.swift NativePlaybackPanel.swift PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift"] = "DanmakuManager DanmakuClickPolicy HotDanmakuPolicy DanmakuContextMenu VideoDetailOverlayHost BasDanmakuOverlay VideoPlayerSectionHosts"
ports["ShortVideo.swift PortraitChrome.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift"] = "PortraitVideoPager PortraitPageSupplement PortraitMainPlayerSyncPolicy PortraitPagerSwitchPolicy"
ports["Social.swift Discussion.swift"] = "SentCommentReplyStore VideoCommentViewModel VideoCommentPagePreparation ReplyPreviewReactionViewModel"
ports["CommentHitHistory.swift CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift Discussion.swift CommentExcerpt.swift VideoCommentSearch.swift PlaybackUI.swift App.swift"] = "ContentFilterHistory ContentFilterRules GoodsReplyFilter AiReplyFilter RepeatedReplyDetector CommentContentProjection ReplyPreviewState ContentFilterHistoryScreen CommentSearchSheet CommentSearchLoader TabletVideoLayout"
ports["ChapterPolicy.swift ChapterControls.swift PlayerSurface.swift PlaybackUI.swift SubtitleUI.swift CaptionPlacementPolicy.swift Transport.swift Preferences.swift"] = "ViewPointSegmentBar ViewPointSegmentBarPolicy VideoPlayerOverlay VideoPlayerProgressContent VideoPlayerSection VideoPlayerSectionPolicy PortraitSubtitleOverlay SettingsModels SettingsManager"
ports["Discussion.swift LocatedDiscussion.swift ReplyThreadView.swift VideoCommentPolicy.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift"] = "SubReplyDetailComponents SubReplySortPolicy VideoCommentViewModel CommentSearchSheet"
ports["CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift"] = "HeuristicScorer CommentFilterEngine DualEngineReplyDetector DualEngineFilterConfig DualEngineAiStore DualEngineModelPack DualEngineModelStore DualEngineOrtLoader DualEngineLocalOnnx"
ports["PlayerCastContinuationPolicy.swift PlayerDLNAProtocolPolicy.swift PlayerDLNADiscovery.swift PlayerDLNAController.swift PlayerDLNAPanel.swift Transport.swift"] = "SsdpCastClient DlnaCastPlugin CastPluginApi VideoPlayerOverlay"
ports["PlayerRouteAudioPolicy.swift Recovery.swift Transport.swift"] = "BluetoothAudioExperiencePolicy MiniPlayerManager"
ports["SleepTimerPolicy.swift PlaybackUI.swift Transport.swift"] = "SleepTimerFadePolicy PlayerSleepTimerPolicy PlayerSleepTimerSettings SleepTimerWindDownComponents MiniPlayerManager PlayerBackgroundPlaybackSession"
ports["CommentAnchor.swift LocatedDiscussion.swift Discussion.swift VideoCommentSearch.swift ReplyThreadPolicy.swift Social.swift MobileCommentPolicy.swift CommentListRPCPolicy.swift Network.swift"] = "CommentThreadLocation CommentRepository CommentGrpcRepository SentCommentReplyStore VideoCommentViewModel SubReplyThreadRows SubReplyDetailComponents"
ports["BpxComposerPolicy.swift BpxComposerPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift Discussion.swift"] = "BpxComposerPolicy BpxPolicy BpxModels BpxSandboxRuntime CommentInputDialog BpxComposerPanelContent BpxInstallAuditSheet BpxVideoDetailSlots FormatUtils"
ports["Discussion.swift LandscapeCommentsPolicy.swift CommentLayoutPolicy.swift"] = "VideoCommentScrollPositionEffects VideoDetailScreenStateHolder VideoCommentSheetHost CommentScrollMemory"
ports["DashPolicy.swift AdaptiveVideoPolicy.swift Transport.swift"] = "NetworkUtils VideoPlaybackPolicies VideoPlaybackUseCase PlaybackQualityMode AdaptiveDashTrackPolicy"
ports["PortraitProgressPolicy.swift PortraitProgressBar.swift ShortVideo.swift"] = "PortraitVideoPager PortraitPageSupplement"
ports["DanmakuComposerPolicy.swift FullscreenTools.swift NativePlaybackPanel.swift"] = "VideoPlaybackViewModel DanmakuSendDialog DanmakuComposerPolicy DanmakuSameSendConfirmation"
ports["VideoQualityStandby.swift AdaptiveVideoPolicy.swift Transport.swift Recovery.swift"] = "VideoPlaybackUseCase AdaptiveDashTrackPolicy VideoPlaybackViewModel PlaybackQualityMode"
ports["PortraitProgressPolicy.swift PortraitChrome.swift ShortVideo.swift"] = "VideoPlayerOverlay ChapterListPanel PortraitVideoPager"
ports["DanmakuComposerPolicy.swift LandscapeDanmakuComposer.swift PlaybackUI.swift FullscreenTools.swift"] = "VideoPlaybackViewModel VideoDetailScreenStateHolder VideoPlayerOverlay PlainLandscapeDanmakuComposer LandscapeDanmakuComposer DanmakuSendDialog DanmakuComposerPolicy SettingsManager DanmakuSettingsStore"
ports["Discussion.swift ReplyThreadPolicy.swift ReplyThreadView.swift VideoCommentPolicy.swift"] = "SubReplyDetailComponents SubReplyThreadRows SubReplySortPolicy"
ports["DashPolicy.swift Network.swift Transport.swift PlayerSurface.swift PlaybackUI.swift PortraitChrome.swift FullscreenTools.swift"] = "VideoPlaybackUseCase QualitySelectionPolicy VideoPlaybackViewModel VideoPlaybackPolicies VideoRepository VideoLoadPolicy"
ports["Transport.swift MiniPlayer.swift MiniPlayerPolicy.swift"] = "MainActivity MiniPlayerManager MiniPlayerOverlay PlayerPipEntryAction"
ports["VideoPartSwitchPolicy.swift Transport.swift PlaybackUI.swift EpisodePanel.swift FullscreenTools.swift Network.swift"] = "VideoPlaybackViewModel VideoDetailSessionPolicy PlaybackRequest VideoPlaybackUseCase NextContinuationPreheater VideoRepository"
ports["PortraitChrome.swift ShortVideo.swift DanmakuComposerPolicy.swift PlayerTools.swift"] = "PortraitVideoPager PortraitPlayerChrome DanmakuSendDialog DanmakuComposerPolicy"
ports["CommentBlockPolicy.swift CommentProjectionPolicy.swift Discussion.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift"] = "ContentFilterProjection CommentContentProjection VideoCommentViewModel ReplyPreviewState"
ports["AdaptiveVideoPolicy.swift VideoQualityStandby.swift Transport.swift TrackControls.swift"] = "VideoPlaybackViewModel VideoPlaybackUseCase AudioStreamSelectionPolicy"
ports["SleepTimerPolicy.swift MiniPlayer.swift Transport.swift PlaybackUI.swift AudioBar.swift NativePlaybackPanel.swift"] = "MiniPlayerManager SleepTimerFadePolicy SleepTimerWindDownComponents PlayerSleepTimerSettings AppNavigation"
ports["Danmaku.swift PlaybackUI.swift Transport.swift"] = "DanmakuManager DanmakuSegmentWindowPolicy DanmakuPlaybackSyncPolicy ByteDanceDanmakuEngine"
ports["LocatedDiscussion.swift VideoConversationPolicy.swift Discussion.swift"] = "VideoCommentViewModel SubReplyDetailComponents"
ports["DashPolicy.swift Transport.swift Network.swift Passport.swift"] = "VideoRepository PlaybackStreamDataSource PlaybackQualityDiscovery ApiClient AppSignUtils"
ports["VideoPartSwitchPolicy.swift VideoQualityStandby.swift Transport.swift"] = "VideoPlaybackViewModel VideoDetailSessionPolicy NextContinuationPreheater VideoPlaybackUseCase"
ports["Transport.swift VideoPartSwitchPolicy.swift Recovery.swift"] = "VideoPlaybackViewModel VideoDetailSessionPolicy VideoPlaybackUseCase NextContinuationPreheater"
ports["RemotePlaybackPolicy.swift Transport.swift SleepTimerPolicy.swift"] = "MiniPlayerManager BluetoothAudioExperiencePolicy BackgroundAudioService"
ports["CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift DanmakuInteractionPolicy.swift PlaybackUI.swift"] = "VideoPlayerSection PlayerGestureHandler DanmakuManager"
ports["Discussion.swift VideoCommentPolicy.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift"] = "VideoCommentViewModel CommentSearchSheet SubReplyDetailComponents"
ports["Transport.swift Recovery.swift AdaptiveVideoPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies PlayerErrorRecoveryPolicy CdnRegionPolicy"
ports["ShortVideo.swift PortraitChrome.swift PortraitProgressPolicy.swift"] = "PortraitSubtitleOverlay VideoPlayerOverlay BottomControlBar SubtitleControlModel PortraitVideoPager PortraitPageSupplement BiliSubtitlePolicy"
ports["BpxMenuPolicy.swift BpxDetailPanel.swift BpxLocalTrackSettings.swift"] = "BpxActions BpxActionMenus BpxInstaller BpxLifecycle"
ports["PlayerDLNAController.swift PlayerDLNAProtocolPolicy.swift PlayerCastContinuationPolicy.swift Transport.swift"] = "SsdpCastClient DlnaCastPlugin VideoPlayerOverlay"
ports["Recovery.swift Transport.swift DashPolicy.swift"] = "VideoPlaybackPolicies VideoPlaybackViewModel CdnRegionPolicy"
ports["VideoPartSwitchPolicy.swift AdaptiveVideoPolicy.swift Transport.swift DashPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies VideoRepository PlaybackQualityMode NetworkUtils"
ports["ShortVideo.swift PortraitChrome.swift PortraitProgressBar.swift PortraitProgressPolicy.swift ProgressHeatPolicy.swift"] = "PortraitVideoPager PortraitPageSupplement SeekPreviewBubble PbpProgressPolicy VideoProgressScrubbingPolicy VideoProgressBar"
ports["PlayerCastContinuationPolicy.swift PlayerCastRelay.swift PlayerDLNAController.swift PlayerDLNAPanel.swift"] = "LocalProxyServer SsdpCastClient VideoPlayerOverlay"
ports["BpxComposerPolicy.swift BpxLocalTrackPolicy.swift BpxImageRow.swift BpxLocalTrackSettings.swift BpxComposerPanel.swift BpxCommentFormatter.swift CommentActionView.swift Discussion.swift PicturePicker.swift"] = "BpxComposerPolicy BpxSandboxRuntime BpxStickerCache BpxComposerPanelContent CommentInputDialog"
ports["PlayerRouteAudioPolicy.swift Transport.swift"] = "BluetoothAudioExperiencePolicy MiniPlayerManager AudioOutputRouteMonitor PlaybackLoadPreferences AudioStreamSelectionPolicy"
ports["AdaptiveVideoPolicy.swift DashPolicy.swift Transport.swift Network.swift"] = "VideoLoadPolicy VideoPlaybackViewModel VideoRepository VideoPlaybackUseCase"
ports["Discussion.swift VideoCommentPreviewCache.swift VideoCommentPolicy.swift"] = "VideoCommentViewModel"
ports["VideoBookmarkSheet.swift VideoBookmarkSync.swift VideoBookmarkSyncPolicy.swift"] = "BpxActionMenus BpxVideoDetailSlots BpxNetworkGuard BpxSandboxRuntime"
ports["Recovery.swift Transport.swift PlayerRouteAudioPolicy.swift"] = "BluetoothAudioExperiencePolicy MiniPlayerManager PlayerLifecyclePlaybackPolicy"
ports["PlayerDLNAProtocolPolicy.swift PlayerDLNADiscovery.swift PlayerCastContinuationPolicy.swift PlayerDLNAController.swift PlayerDLNAPanel.swift"] = "SsdpCastClient DlnaCastPlugin VideoPlayerOverlay"
ports["EpisodePanel.swift EpisodeGuide.swift EpisodeSheetPolicy.swift PlaybackUI.swift"] = "PagesSelector CollectionRow VideoContentSection TabletVideoLayout PlayerEpisodeMenu EpisodeSortTransition CollectionSheet CollectionEpisodePolicy"
ports["Danmaku.swift HotDanmakuPolicy.swift DanmakuRenderPolicy.swift AdvancedDanmakuView.swift"] = "DanmakuManager HotDanmakuPolicy ByteDanceDanmakuEngine AdvancedDanmakuOverlay BasDanmakuOverlay SpecialDanmakuThermalPolicy"
ports["NearbyPolicy.swift NearbyDiscovery.swift NearbyIdentity.swift NearbyLink.swift NearbySession.swift NearbyHost.swift NearbyPanel.swift NearbyPlayback.swift NearbyReceive.swift NearbyPreferenceHint.swift App.swift Audio.swift ChapterControls.swift FullscreenTools.swift Library.swift MiniPlayer.swift PlaybackUI.swift PlayerSurface.swift PlayerSurfacePolicy.swift PortraitChrome.swift Transport.swift"] = "NearbyHandoffFeatureGate NearbyProtocol NearbyPlaybackBridge NearbyPlaybackProgress NearbySession NearbyIdentity NearbyTlsKeyManager NearbyDiscovery NearbyDuplexConnection NearbyConnectionFailure NearbySocketLifecycle NearbyHandoffRuntime NearbyHandoffHost NearbyDevicesPanel NearbyQrPairing NearbyReceiveStageOverlay NearbySendStageOverlay NearbyRemotePlaybackBanner VideoPlayerMenuEntries TopControlBar VideoSettingsPanel AudioModeMusicPlayer PlaylistManager"
ports["LivePlaybackPolicy.swift Transport.swift NearbyPreferenceHint.swift"] = "LivePlayerViewModel LivePlaybackPolicy LivePlaybackPreferencesPolicy LiveModels NearbyPlaybackProgress"
ports["NearbySendStage.swift NearbyPanel.swift NearbySession.swift NearbyPolicy.swift Audio.swift"] = "NearbySendStageOverlay NearbyFlightMotion NearbyHandoffHost NearbyDevicesPanel NearbyPlaybackBridge"
ports["NearbyListenPolicy.swift Library.swift ListenQueuePolicy.swift ListenQueueSection.swift ListenOrderControls.swift App.swift NearbyReceive.swift"] = "NearbyPlaybackBridge NearbyProtocol PlaylistManager VideoPlaybackViewModel AudioModeMusicPlayer MusicPlayerContent"
ports["VideoQueuePolicy.swift Transport.swift NearbyPlayback.swift PlayerSurface.swift FullscreenTools.swift NearbyReceive.swift"] = "NearbyPlaybackBridge PlaylistManager NearbyPlaybackProgress NearbyHandoffHost"
ports["NearbyFailurePolicy.swift NearbyLink.swift NearbySession.swift"] = "NearbyConnectionFailure NearbyDuplexConnection NearbySession NearbySocketLifecycle"
ports["NearbyReceiveStage.swift NearbyStagePolicy.swift NearbyHost.swift NearbyPanel.swift NearbySession.swift NearbyPolicy.swift NearbySendStage.swift NearbyPreferenceHint.swift NearbyReceive.swift"] = "NearbyReceiveStageOverlay NearbyRemotePlaybackBanner NearbyFlightMotion NearbyHandoffHost NearbyHandoffRuntime NearbySendStageOverlay NearbySession NearbyProtocol NearbyPlaybackProgress NearbyDevicesPanel"
ports["AdaptiveVideoPolicy.swift Transport.swift NearbyPlayback.swift"] = "VideoPlaybackViewModel VideoPlayerOverlay WeakNetworkQualityDegradeBanner WeakNetworkPromptLearningPolicy NearbyPlaybackBridge"
ports["VideoCommentSearchPolicy.swift VideoCommentSearch.swift ReplyThreadPolicy.swift Discussion.swift"] = "CommentSearchSheet VideoCommentViewModel SubReplyDetailComponents"
ports["CommandDanmakuPolicy.swift CommandDanmakuView.swift PlaybackUI.swift"] = "PlayerControlRows VideoPlayerSection VideoPlayerSectionHosts CommandDanmakuOverlay"
ports["CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift"] = "VideoPlayerSection PiliSubtitleSession PlayerSubtitleSettingsPanel PortraitSubtitleOverlay BiliSubtitlePolicy"
ports["Transport.swift VideoPartSwitchPolicy.swift VideoQualityStandby.swift ContinuationPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies VideoDetailSessionPolicy PlaybackFirstFrameTracker VideoPlaybackUseCase"
ports["ShortVideo.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift"] = "PortraitVideoPager PortraitPagerSwitchPolicy PortraitMainPlayerSyncPolicy PortraitProgressSyncPolicy"
ports["CaptionSessionPolicy.swift Catalog.swift SubtitlePolicy.swift SubtitleUI.swift"] = "VideoPlaybackPolicies VideoPlaybackViewModel BiliSubtitlePolicy PiliSubtitleSession"
ports["Discussion.swift VideoCommentPolicy.swift CommentExcerpt.swift LocatedDiscussion.swift VideoCommentPreviewCache.swift"] = "ReplyComponents ReplyPreviewState CommentReplyPreview TabletVideoLayout SubReplyDetailComponents"
ports["Social.swift Discussion.swift VideoCommentPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift CommentExcerpt.swift VideoCommentPreviewCache.swift Preferences.swift"] = "ReplyPreviewReactionViewModel ReplyComponents ReplyPreviewState CommentMediaPolicy TabletVideoLayout SettingsManager PlaybackSettingsScreen"
ports["BpxStickerPolicy.swift BpxStickerPanel.swift BpxComposerPolicy.swift BpxImageRow.swift BpxCommentFormatter.swift"] = "BpxLocalStickerPackImporter BpxStickerCache BpxOfflineCodec BpxComposerPolicy BpxComposerPanelContent CommentInputDialog BpxModels BpxPolicy BpxInstaller PluginsScreen"
ports["PlayerRouteAudioPolicy.swift RemotePlaybackPolicy.swift Transport.swift ListenQueuePolicy.swift ListenOrderPolicy.swift"] = "BluetoothAudioExperiencePolicy AudioOutputRouteMonitor BackgroundAudioService MiniPlayerManager PlayerVolumeFadeController PlayerLifecyclePlaybackPolicy PlaylistManager"
ports["PlayerDLNAController.swift PlayerDLNAMonitorPolicy.swift PlayerDLNAPanel.swift PlayerSurface.swift PlaybackUI.swift Transport.swift"] = "SsdpCastClient SsdpLocalNetworkPolicy DlnaCastPlugin VideoPlayerOverlay"
ports["MiniPlayer.swift MiniPlayerPolicy.swift App.swift Library.swift Transport.swift PlaybackUI.swift"] = "MiniPlayerManager MiniPlayerOverlay MiniPlayerOverlayPositionPolicy VideoDetailPlayerTransitionHost AudioModeMusicPlayer"
ports["Danmaku.swift DanmakuInteractionPolicy.swift DanmakuRenderView.swift Transport.swift PlayerSurface.swift PortraitProgressBar.swift FullscreenTools.swift ChapterControls.swift"] = "DanmakuManager DanmakuPlaybackSyncPolicy VideoPlayerSectionSuccessOverlay FullscreenPlayerOverlay PortraitVideoPager BangumiPlayerOverlayHost"
ports["DanmakuInteractionPolicy.swift ChapterControls.swift PlaybackUI.swift DanmakuActions.swift Transport.swift"] = "DanmakuTapAnchor DanmakuActionToolbar DanmakuToolbarBubbleShape DanmakuManager DanmakuContextMenu"
ports["VideoPartSwitchPolicy.swift VideoQualityStandby.swift Recovery.swift Transport.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies VideoPlaybackUseCase PlaybackFirstFrameTracker PlayUrlCachePolicy"
ports["AdaptiveVideoPolicy.swift Catalog.swift Transport.swift VideoQualityStandby.swift"] = "VideoPlaybackViewModel VideoRepository PlaybackQualityDiscovery AudioStreamSelectionPolicy PlayUrlCachePolicy"
ports["SponsorLibraryPolicy.swift SponsorLibraryView.swift PlaybackUI.swift Transport.swift"] = "SponsorSkipUI SponsorBlockPlaybackSession SponsorBlockPlugin VideoPlaybackViewModel"
ports["PlayerSurfacePolicy.swift PlayerSurface.swift PortraitProgressBar.swift"] = "VideoPlaybackPolicies PlayerOverlayModels VideoProgressBar VideoProgressScrubbingPolicy SeekTickHapticPolicy SeekPreviewBubble SeekPreviewFilmstrip"
ports["PlayerSurfacePolicy.swift PlayerSurface.swift PortraitProgressBar.swift CardPosters.swift"] = "SeekPreviewBubble SeekPreviewFilmstrip VideoProgressBar"
ports["VideoCommentPolicy.swift PlaybackUI.swift Discussion.swift"] = "VideoContentSection CommentScrollMemory"
ports["SponsorBlockPolicy.swift SponsorFeedPolicy.swift Transport.swift"] = "SponsorBlockRepository SponsorBlockPlaybackSession VideoPlaybackViewModel SponsorBlockPlugin"
ports["Recovery.swift RemotePlaybackPolicy.swift Transport.swift"] = "VideoPlayerState PlayerLifecyclePlaybackPolicy AudioOutputRouteMonitor BluetoothAudioExperiencePolicy MiniPlayerManager"
ports["PlayerSurfacePolicy.swift PortraitProgressPolicy.swift PlayerSurface.swift PortraitProgressBar.swift"] = "VideoProgressBar PortraitProgressBar SeekTickHapticPolicy AppRichHapticEngine"
ports["PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift ShortVideo.swift PlaybackUI.swift Transport.swift"] = "PortraitMainPlayerSyncPolicy PortraitProgressSyncPolicy PortraitVideoPager VideoDetailPortraitOverlayAdapter VideoDetailScreenStateHolder"
ports["VideoNoteEditor.swift VideoNoteSheet.swift Transport.swift"] = "PiliVideoContentActions VideoNoteSection VideoNoteContentCodec"
ports["Discussion.swift VideoCommentPolicy.swift ReplyThreadView.swift PortraitComments.swift"] = "SubReplyDetailComponents SubReplyThreadRows VideoContentSection"
ports["CaptionPlacementPolicy.swift SubtitleUI.swift PlayerSurface.swift PlaybackUI.swift PlayerDrawer.swift LandscapeComments.swift"] = "VideoPlayerSection PlayerPanelViewport LandscapeSidePanel VideoPlayerSectionPolicy PiliSubtitleTools PiliSubtitleSession PortraitSubtitleOverlay"
ports["PortraitMainPlayerSyncPolicy.swift ShortVideo.swift Transport.swift PlayerRouteAudioPolicy.swift"] = "PortraitVideoPager PlayerLifecyclePlaybackPolicy BluetoothAudioExperiencePolicy MiniPlayerManager PortraitMainPlayerSyncPolicy"
ports["PortraitMainPlayerSyncPolicy.swift PlaybackUI.swift ShortVideo.swift Transport.swift"] = "PortraitMainPlayerSyncPolicy VideoDetailScreenStateHolder VideoDetailPortraitOverlayAdapter PortraitVideoPager MiniPlayerManager"
ports["AdaptiveVideoPolicy.swift Transport.swift TrackControls.swift FullscreenTools.swift PlayerSurface.swift NearbyPreferenceHint.swift"] = "VideoPlaybackViewModel AudioStreamSelectionPolicy AudioOutputRouteMonitor PiliPlayerMenuSession"
ports["ContinuationPolicy.swift Transport.swift"] = "VideoPlaybackViewModel AudioStreamSelectionPolicy VideoPlaybackUseCase BluetoothAudioExperiencePolicy"
ports["MiniPlayerPolicy.swift MiniPlayer.swift Library.swift Transport.swift"] = "MainActivity MiniPlayerManager"
ports["Discussion.swift VideoCommentPolicy.swift MobileCommentPolicy.swift"] = "SubReplyPagingSource SubReplyPageRequest VideoCommentViewModel SubReplyDetailComponents SubReplyThreadRows CommentPaginationPolicy"
ports["DanmakuInteractionPolicy.swift AdvancedDanmakuView.swift PlaybackUI.swift ChapterControls.swift"] = "BasDanmakuOverlay BasScenePainter AdvancedDanmakuOverlay VideoPlayerSectionHosts VideoPlayerSection PlayerGestureHandler DanmakuClickPolicy DanmakuManager"
ports["AdaptiveVideoPolicy.swift VideoPartSwitchPolicy.swift Transport.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies VideoPlaybackUseCase VideoDetailSessionPolicy PlaybackQualityMode NetworkUtils"
ports["VideoNoteSheet.swift VideoNoteEditor.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteModels PiliVideoContentActions"
ports["VideoNoteEditor.swift FrameNotePolicy.swift VideoNoteSheet.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteEditorStatePolicy"
ports["AdaptiveVideoPolicy.swift TrackControls.swift PlayerSurface.swift FullscreenTools.swift"] = "AudioQualitySelectionMenu AudioStreamSelectionPolicy AudioStreamModels VideoPlayerMenuEntries BottomControlBar VideoPlaybackViewModel"
ports["VideoNotePublicPolicy.swift VideoNoteSheet.swift ChapterControls.swift PlaybackUI.swift PlayerSurface.swift NativePlaybackPanel.swift"] = "VideoNoteVisibilityPolicy VideoSupplementSection VideoContentSection TabletVideoLayout PiliVideoContentActions SettingsManager PlaybackSettingDirectory"
ports["VideoNoteSheet.swift VideoNoteEditor.swift Transport.swift VideoPartSwitchPolicy.swift"] = "VideoNoteSection VideoPlaybackViewModel VideoDetailSessionPolicy PiliVideoContentActions"
ports["Recovery.swift Transport.swift PlayerSurface.swift TrackControls.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies CdnRegionPolicy PiliPlayerMenuSession"
ports["Transport.swift Recovery.swift SurfaceOutputPolicy.swift"] = "VideoPlaybackPolicies VideoPlaybackViewModel PlaybackFirstFrameTracker PlayerErrorRecoveryPolicy"
ports["Danmaku.swift DanmakuRenderView.swift SpecialDanmakuPolicy.swift Transport.swift"] = "DanmakuManager DanmakuSegmentWindowPolicy DanmakuPlaybackSyncPolicy"
ports["Discussion.swift ReplyThreadPolicy.swift ReplyThreadView.swift LocatedDiscussion.swift Social.swift"] = "TabletVideoLayout SubReplyDetailComponents SubReplyThreadRows VideoCommentViewModel SubReplySortPolicy"
ports["BpxMenuPolicy.swift BpxDetailPanel.swift VideoBookmarkSheet.swift PlayerSurface.swift PlaybackUI.swift FullscreenTools.swift NativePlaybackPanel.swift"] = "VideoPlayerOverlay BpxActionMenus BpxActions BpxLifecycle"
ports["Recovery.swift Transport.swift ContinuationPolicy.swift DashPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies CdnUrlClassifier CdnMirrorPoolPolicy"
ports["ContinuationPolicy.swift Transport.swift Recovery.swift DashPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies PlayUrlCachePolicy VideoPlaybackUseCase"
ports["VideoNotePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift FrameNotePolicy.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteModels VideoNoteTagPolicy VideoNoteEditorStatePolicy"
ports["ChapterPolicy.swift ChapterControls.swift DanmakuRenderView.swift FullscreenTools.swift"] = "VideoPlayerOverlay VideoPlayerProgressContent ViewPointSegmentBar ViewPointSegmentBarPolicy VideoPlayerSection"
ports["Recovery.swift Transport.swift TrackControls.swift PlayerSurface.swift FullscreenTools.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies VideoPlayerSection"
ports["VideoPartSwitchPolicy.swift PlaybackResumeNoticePolicy.swift EpisodePanel.swift Transport.swift FullscreenTools.swift"] = "VideoPlaybackViewModel VideoDetailSessionPolicy PlaybackResumeNoticePolicy VideoPlayerSection"
ports["SponsorCommunityBackupPolicy.swift SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift Transport.swift CacheTransfer.swift OfflineSponsorPolicy.swift"] = "LocalSponsorCommunityBackup LocalSponsorStore LocalSponsorDetector SponsorBlockPlugin SponsorBlockPlaybackSession OfflineSponsorPlayback VideoPlaybackViewModel"
ports["PlaybackSeekPolicy.swift Transport.swift Recovery.swift"] = "PlaybackTransitionPolicy PlaybackSeekController VideoPlaybackViewModel VideoPlaybackPolicies"
ports["RemotePlaybackPolicy.swift Transport.swift Recovery.swift PlayerRouteAudioPolicy.swift"] = "MiniPlayerManager PlayerLifecyclePlaybackPolicy BackgroundAudioService VideoPlayerState"
ports["VideoNoteEditor.swift VideoNoteSheet.swift VideoNotePolicy.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteEditorStatePolicy VideoNoteTagPolicy"
ports["PlayerRouteAudioPolicy.swift Transport.swift Recovery.swift RemotePlaybackPolicy.swift"] = "AudioOutputRouteMonitor BluetoothAudioExperiencePolicy PlayerLifecyclePlaybackPolicy BackgroundAudioService"
ports["ShortVideo.swift PortraitSwitchPolicy.swift"] = "PortraitVideoPager PortraitPagerSwitchPolicy PortraitProgressSyncPolicy PortraitMainPlayerSyncPolicy"
ports["BpxDetailPanel.swift BpxMenuPolicy.swift VideoBookmarkPolicy.swift VideoBookmarkSheet.swift VideoBookmarkStore.swift VideoBookmarkSync.swift VideoBookmarkSyncPolicy.swift PlaybackUI.swift"] = "BpxActions BpxInstaller BpxLifecycle"
ports["Recovery.swift PlaybackResumeFeedback.swift PlaybackUI.swift Transport.swift FullscreenTools.swift ShortVideo.swift"] = "PlayerLifecyclePlaybackPolicy AudioOutputRouteMonitor BluetoothAudioExperiencePolicy BackgroundAudioService VideoPlayerState"
ports["ShortVideo.swift PortraitProgressBar.swift PortraitProgressPolicy.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift"] = "PortraitVideoPager PortraitProgressSyncPolicy PortraitPagerSwitchPolicy PortraitMainPlayerSyncPolicy PlaybackSeekController"
ports["SponsorLibraryPolicy.swift SponsorLibraryView.swift Transport.swift"] = "SponsorBlockPlugin SponsorBlockPlaybackSession VideoPlaybackViewModel"
ports["MiniPlayerPolicy.swift SystemPicture.swift Transport.swift ChapterControls.swift PlaybackUI.swift MiniPlayer.swift"] = "MiniPlayerManager VideoDetailScreenStateHolder PlayerPipEntryAction MainActivity PlaybackTransitionPolicy PlayerLifecyclePlaybackPolicy"
ports["MiniPlayerPolicy.swift Transport.swift PlaybackUI.swift"] = "VideoDetailScreenStateHolder PlayerPipEntryAction MiniPlayerManager"
ports["VideoPartSwitchPolicy.swift Transport.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies PlayerErrorRecoveryPolicy PlaybackLoadPreferences NetworkUtils PlayUrlCachePolicy"
ports["ShortVideo.swift PortraitProgressPolicy.swift ProgressHeatPolicy.swift Transport.swift"] = "PortraitVideoPager PortraitPageSupplement PbpProgressPolicy"
ports["Discussion.swift LocatedDiscussion.swift ReplyThreadPolicy.swift VideoCommentPolicy.swift"] = "SubReplyDetailComponents SubReplyThreadRows SubReplySheet SubReplySortPolicy VideoCommentViewModel"
ports["VideoPartSwitchPolicy.swift Transport.swift EpisodePanel.swift FullscreenTools.swift"] = "VideoPlaybackViewModel MiniPlayerManager PlaybackCompletionPolicy VideoPlayerSection EpisodeSelectionSheet CollectionRow"
ports["VideoPartSwitchPolicy.swift Transport.swift Network.swift"] = "VideoPlaybackViewModel VideoRepository VideoPlaybackPolicies PlaybackQualityMode NetworkUtils VideoPlaybackUseCase"
ports["CaptionSessionPolicy.swift SubtitleUI.swift PlaybackUI.swift Transport.swift PortraitChrome.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies BiliSubtitlePolicy PiliSubtitleSession VideoDetailScreenStateHolder PortraitVideoPager"
ports["CaptionSessionPolicy.swift SubtitleUI.swift"] = "VideoPlayerSubtitleControls PiliSubtitleSession PiliSubtitleTools BiliSubtitlePolicy VideoPlaybackViewModel VideoPlaybackPolicies"
ports["ShortVideo.swift PortraitSwitchPolicy.swift PortraitPreloadPolicy.swift PortraitWarmPlayer.swift Transport.swift"] = "PortraitVideoPager PortraitWifiPreloadQueue PortraitPrefetchWindowExecutor PortraitVideoLoadPolicy"
ports["DashPolicy.swift Transport.swift Network.swift PlaybackSessionPolicy.swift ShortVideo.swift TrackControls.swift FullscreenTools.swift PlayerSurface.swift Preferences.swift"] = "CdnRegionPolicy CdnOptimizationPolicy CdnUrlClassifier SettingsManager VideoPlaybackViewModel VideoRepository PortraitWifiPreloadQueue NextContinuationPreheater"
ports["PlaybackCDNDiagnostics.swift Recovery.swift Transport.swift"] = "CdnRegionPolicy CdnOptimizationPolicy CdnSpeedTest VideoPlaybackViewModel CdnRangeRequest"
ports["PlaybackCDNDiagnostics.swift PlaybackInformation.swift Recovery.swift Transport.swift"] = "CdnSpeedTest PlaybackCdnPreferenceMenu CdnTransferRuntime CdnRangeRequest"
ports["Discussion.swift ReplyThreadPolicy.swift Library.swift App.swift"] = "VideoComposerDraftState VideoCommentViewModel VideoCommentSheetHost"
ports["CommandDanmakuPolicy.swift CommandDanmakuView.swift PlayerSurface.swift ChapterControls.swift Transport.swift PlaybackUI.swift"] = "CommandDanmakuOverlay CommandDanmakuOverlayState VideoPlayerSectionHosts PlayerGestureHandler PlayerControlRows"
ports["CommandDanmakuPolicy.swift CommandDanmakuView.swift VideoCommentVote.swift Library.swift App.swift Network.swift Transport.swift"] = "CommandDanmakuOverlayState VideoPlayerSectionHosts DanmakuRepository DynamicVoteRepository VideoCommentVoteCard DynamicVoteModels"
ports["CaptionPlacementPolicy.swift SubtitleUI.swift DanmakuRenderPolicy.swift DanmakuRenderView.swift PlaybackUI.swift"] = "DanmakuConfig DanmakuOverlayViewPolicy DanmakuManager VideoPlayerSection PlayerPanelViewport PortraitSubtitleOverlay BiliSubtitlePolicy"
ports["PortraitProgressBar.swift PortraitProgressPolicy.swift ShortVideo.swift"] = "PortraitVideoPager PortraitPageSupplement PortraitProgressSyncPolicy ChapterListPanel PbpProgressPolicy"
ports["PortraitSwitchPolicy.swift ShortVideo.swift"] = "PortraitCollectionPolicy PortraitVideoPager PortraitPlaybackAdvancePolicy"
ports["Recovery.swift Network.swift Transport.swift"] = "PlaybackRequest VideoPlaybackViewModel VideoRepository"
ports["ShortVideo.swift PortraitSwitchPolicy.swift NextWatchPolicy.swift"] = "NextWatchSuggestion NextWatchOverlay PortraitVideoPager PortraitCollectionPolicy"
ports["UPPreviewPolicy.swift PlayerDrawer.swift PlayerSurface.swift PlaybackUI.swift"] = "TopControlBar TopControlBarLayoutPolicy LandscapeUpVideosDrawerContent LandscapeEndDrawerLayoutPolicy VideoPlayerOverlay ApiClient"
ports["CommentActionPolicy.swift CommentActionView.swift PlaybackUI.swift Discussion.swift PortraitComments.swift Network.swift"] = "CommentMention CommentMentionInsertPolicy VideoComposerDraftState VideoCommentViewModel CommentRepository ApiClient CommentInputDialog"
ports["CommentActionPolicy.swift CommentActionView.swift Discussion.swift Management.swift Network.swift Library.swift"] = "CommentFraudDetectionPolicy CommentFraudStatus CommentFraudDialog CommentRepository CommentFraudRepository VideoCommentViewModel CommentFraudHistoryScreen"
ports["CommentLocationPolicy.swift CommentActionView.swift Discussion.swift Social.swift VideoCommentSearch.swift CommentBlockSettings.swift Preferences.swift"] = "ReplyComponents CommentSearchSheet UserSexText CompositionLocals SettingsManager"
ports["DanmakuInteractionPolicy.swift DanmakuRenderPolicy.swift PlaybackUI.swift CommandDanmakuPolicy.swift CommandDanmakuView.swift"] = "DanmakuManager DanmakuClickPolicy DanmakuHitTest DanmakuTapAnchor DanmakuActionToolbar ScrollLine ReverseScrollLayer RenderEngine CommandDanmakuOverlay CommandDanmakuPolicy"
ports["VideoPartSwitchPolicy.swift Recovery.swift Transport.swift Network.swift"] = "VideoPlaybackViewModel PlaybackRequest VideoRepository VideoDetailSessionPolicy"
mapping = {}
ports["PlaybackBandwidthPolicy.swift PlaybackMediaTransfer.swift PlaybackNetworkSettings.swift Transport.swift Account.swift Library.swift"] = "PlaybackBandwidthLimiter PlaybackMediaCache PlaybackSettingsScreen SettingsModels SettingsManager DownloadQueuePolicy VideoPlayerState CdnPlaybackDataSource PlaybackPreferencesSettings"
ports["DetailReadingPolicy.swift DetailReading.swift Discussion.swift CommentExcerpt.swift LocatedDiscussion.swift VideoCommentPreviewCache.swift VideoCommentSearch.swift PortraitDetailSheet.swift Account.swift"] = "AppDisplayPolicy VideoCommentAppearance ReplyComponents SubReplyDetailComponents VideoInfoSection AppearanceSettingsScreen"
ports["PlaybackLifetimePolicy.swift MiniPlayerPolicy.swift MiniPlayer.swift Transport.swift"] = "PlaybackWindowVisibility PlaybackPowerPolicy MiniPlayerManager VideoDetailPlatformPolicy MainActivity"
ports["PlayerKeyboardPolicy.swift Controls.swift PlaybackUI.swift"] = "PlayerKeyboardPolicy VideoPlayerSection FullscreenPlayerOverlay"
ports["PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Transport.swift Catalog.swift DashPolicy.swift Models.swift PlaybackUI.swift ChapterControls.swift MiniPlayer.swift ShortVideo.swift FullscreenTools.swift"] = "VideoLoadError VideoRepository VideoDetailPlaybackErrorNotice VideoDetailPlayerTransitionHost VideoPlaybackViewModel"
ports["PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Library.swift Transport.swift ShortVideo.swift"] = "PlaybackCooldownManager VideoPlaybackUseCase VideoPlaybackViewModel VideoDetailPlaybackErrorNotice"
ports["DashPolicy.swift Recovery.swift Transport.swift PlaybackIssuePolicy.swift"] = "VideoCodecSessionPolicy PlaybackSessionStore VideoPlaybackViewModel PremiumAudioPlaybackFailurePolicy PlayerErrorRecoveryPolicy"
ports["FullscreenTools.swift PlayerSurfacePolicy.swift EpisodePanel.swift TrackControls.swift"] = "BottomControlBar AudioQualitySelectionMenu PlayerEpisodeMenu VideoPlaybackViewModel"
ports["AdaptiveVideoPolicy.swift Transport.swift Recovery.swift PlayerSurfacePolicy.swift FullscreenTools.swift"] = "VideoPlaybackViewModel VideoPlaybackUseCase VideoPlaybackPolicies VideoPlayerState"
ports["PlaybackIssuePolicy.swift PlaybackIssueNotice.swift PlaybackInformation.swift Transport.swift Recovery.swift ShortVideo.swift"] = "PlaybackCdnDiagnostics VideoPlayerSection VideoPlaybackPolicies VideoPlaybackViewModel VideoPlayerState"
ports["FullscreenActionCountPolicy.swift PlayerSurface.swift ChapterControls.swift Preferences.swift"] = "FullscreenActionCountSettings PlayerActionCountBadge TopControlBar VideoSettingsPanel"
ports["LargeScreenDetailPolicy.swift PlaybackUI.swift"] = "AppMiuixSegmentedControl VideoDetailPhoneContent"
ports["Preferences.swift PlaybackBandwidthPolicy.swift"] = "PlaybackSettingsScreen SettingsModels SettingsManager"
ports["Discussion.swift VideoCommentPolicy.swift ReplyDissolve.swift"] = "ParticleDissolveEffect ThanosParticlePolicy VideoContentSection TabletVideoLayout SubReplyDetailComponents VideoCommentViewModel"
ports["InlinePresentationPolicy.swift PlaybackUI.swift PlayerSurface.swift ChapterControls.swift Preferences.swift"] = "TabletVideoLayoutPolicy TabletVideoLayout VideoDetailPhoneInlineLayout PlaybackSettingsScreen SettingsManager SettingsShareRegistry SettingsModels"
ports["PortraitMenuPolicy.swift PortraitMenuEditor.swift PlayerSurface.swift Transport.swift PlaybackUI.swift Preferences.swift BpxDetailPanel.swift"] = "PlayerMenuStore PlayerMenuEditor VideoPlayerMenuEntries VideoPlayerOverlay VideoPlayerSection PiliEpisodeNavigation PlayerAspectRatioSession"
ports["Danmaku.swift DanmakuColorPolicy.swift DanmakuColorView.swift DanmakuComposerPolicy.swift PlayerTools.swift Watch.swift CacheTransfer.swift Transport.swift PlaybackUI.swift"] = "DanmakuProto DanmakuParser DanmakuModels ByteDanceDanmakuEngine TextData TextDrawItem DanmakuTypeFilterPolicy DanmakuManager DanmakuColorOptions DanmakuComposerPolicy LandscapeDanmakuComposer PlainLandscapeDanmakuComposer"
ports["ChapterPolicy.swift ChapterControls.swift FullscreenTools.swift Preferences.swift"] = "VideoPlayerSectionPolicy VideoPlayerGestureFeedback VideoPlayerSection PortraitVideoPager PlaybackSettingsScreen SettingsModels SettingsManager SettingsShareRegistry"
ports["PlaybackSourcePolicy.swift PlaybackSourceEditor.swift Transport.swift PlaybackInformation.swift"] = "PiliPlayerMenuPolicy PiliPlayerMenuSession VideoDetailScreenStateHolder VideoPlaybackViewModel"
ports["ShortMenuPolicy.swift PortraitChrome.swift ShortVideo.swift PortraitMenuPolicy.swift PortraitMenuEditor.swift PortraitEngagement.swift"] = "TodayWatchFeedbackStore PortraitVideoPager PlayerMenuStore PlayerMenuEditor VideoPlayerMenuEntries VideoPlayerOverlay"
ports["ReplyThreadPolicy.swift ReplyThreadView.swift Discussion.swift CommentActionView.swift Social.swift MobileCommentPolicy.swift VideoCommentSearchPolicy.swift Network.swift"] = "SubReplyThreadRows SubReplyThreadRowContent SubReplyDetailComponents ReplyComponents VideoCommentViewModel CommentGrpcRepository ResponseModels"
ports["InlinePlayerPolicy.swift InlinePlayer.swift PlaybackUI.swift MiniFullscreenRotationPolicy.swift"] = "VideoDetailScrollCoordinator VideoDetailInlineCollapseState PlayerCollapseFlingConnection PlayerAutoRotateObserver VideoDetailPlatformPolicy"
ports["ShortVideo.swift PortraitChrome.swift ShortMenuPolicy.swift ShortLandscape.swift PlayerTools.swift"] = "PortraitVideoPager VideoPlayerOverlay VideoPlayerMenuEntries VideoScreenshotUtils VideoScreenshotSharePrompt VideoDetailPortraitOverlayAdapter VideoDetailScreenStateHolder AiSummaryFetchPolicy AiSummaryRetryPolicy AiSummaryUiPolicy PlayerOrientationPolicy"
ports["SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift SponsorBlockSettings.swift Transport.swift PlayerSurface.swift"] = "LocalSponsorStore SponsorBlockPlugin SponsorBlockPlaybackSession SponsorBlockSessionApi PiliSponsorMenuSession PlayerSponsorSegmentsPanel SponsorSkipUI VideoPlaybackPolicies VideoPlaybackViewModel PlayerOverlayModels VideoProgressBar"
ports["CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift MobileCommentPolicy.swift VideoCommentPolicy.swift"] = "CompanionInsights CompanionInsightLoader CompanionInsightPreview VideoCompanionSnapshotModels VideoFreeAiChatController VideoFreeAiChatSheet AiVideoCompanionHost"
ports["ExternalMediaPolicy.swift ExternalMediaScene.swift ExternalMediaEngine.swift ScriptPage.swift PluginSettings.swift"] = "BpxModels ExternalMediaPlayerScreen ExternalMediaPlaybackPolicy BpxExternalMediaStore BpxMediaDetailSheet BpxMediaNavigation BiliPaiJsPluginContentScreen"
ports["IPTVPolicy.swift IPTVHTTPPolicy.swift IPTVStore.swift IPTVLibraryView.swift IPTVChannels.swift BpxMenuPolicy.swift BpxImageRow.swift PluginSettings.swift"] = "BpxIptvPlaylistImporter BpxNetworkGuard BpxWorkshopComponents BpxInstallAuditSheet"
ports["ExternalMediaTrackPolicy.swift ExternalMediaTrackOverlay.swift ExternalMediaCaptionSession.swift ExternalMediaScene.swift"] = "ExternalMediaDanmaku ExternalMediaPlayerScreen ExternalMediaPlaybackPolicy BpxModels BpxNetworkGuard BpxPolicy ExternalMediaLaunchStore"
ports["PortraitRecommendationPolicy.swift StoryFeedPolicy.swift StoryFeedSession.swift ShortVideo.swift ShortMenuPolicy.swift PortraitSwitchPolicy.swift Network.swift"] = "PortraitRecommendationFeedLoader PortraitPagerSwitchPolicy StoryRepository StoryFeedPolicy StoryFeedSession StoryViewModel PortraitVideoPager PortraitCollectionPolicy PortraitPlaybackAdvancePolicy PlaybackCompletionPolicy"
ports["PlaybackBandwidthPolicy.swift PlaybackMediaTransfer.swift"] = "PlaybackMediaCache PlaybackBandwidthLimiter CdnPlaybackDataSource CdnTransferPolicy CdnRangeRequest"
ports["PlaybackReportPolicy.swift PlaybackReports.swift Transport.swift Library.swift Watch.swift App.swift"] = "PlaybackHistorySession PlayerHistorySessions VideoPlaybackViewModel VideoHistoryReportFields PlaybackHeartbeatPolicy HistoryRepository"
ports["Danmaku.swift DanmakuInteractionPolicy.swift DanmakuRenderView.swift Transport.swift"] = "DanmakuManager DanmakuTypeFilterPolicy DanmakuParser VideoDanmakuRenderSurface"
ports["DetailPagingPolicy.swift DetailPaging.swift PlaybackUI.swift"] = "VerticalPriorityPagerGesture VideoContentSection TabletVideoLayout VideoDetailInlineScrollRecovery VideoDetailInlineCollapseState PlayerCollapseFlingConnection VideoDetailPredictiveBackFreeze"
ports["VideoNoteSheet.swift VideoNoteEditor.swift VideoNotePolicy.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteEditorStatePolicy"
ports["BpxMediaSourcePolicy.swift BpxMediaSettings.swift BpxMediaStore.swift BpxLocalTrackPolicy.swift ScriptModule.swift PluginSettings.swift"] = "BpxOfflineCodec BpxCompatibility BpxModels BpxPolicy BpxNetworkGuard BpxInstaller BpxSandboxRuntime BpxWorkshopComponents BpxInstallAuditSheet BpxSourceAuditSheet BpxBuiltinCatalog"
ports["BpxMediaRoutePolicy.swift ExternalMediaPolicy.swift ExternalMediaScene.swift"] = "BpxMediaNavigation ExternalMediaLaunchStore ExternalMediaPlaybackPolicy ExternalMediaPlayerScreen BpxExternalMediaStore BpxSandboxRuntime"
ports["BpxMediaChannelPolicy.swift BpxMediaChannel.swift"] = "BpxModels BpxChannelScreen BpxMediaDetailSheet BpxSourceSheets BpxMediaNavigation BpxSandboxRuntime"
ports["Transport.swift VideoPartSwitchPolicy.swift DashPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackUseCase PlaybackQualityMode"
ports["ChapterPolicy.swift ChapterControls.swift PlayerViewport.swift PlayerSurface.swift FullscreenTools.swift"] = "VideoPlayerZoomGestureModifier TwoFingerSpeedGesturePolicy VideoPlayerSection VideoPlayerSectionPolicy VideoPlayerGestureFeedback"
ports["CommentActionPolicy.swift ReplyThreadPolicy.swift Discussion.swift Network.swift"] = "VideoCommentViewModel VideoComposerDraftState CommentRepository"
ports["PlaybackParallelPolicy.swift PlaybackParallelReader.swift PlaybackMediaTransfer.swift Transport.swift"] = "CdnPlaybackDataSource CdnTransferPolicy CdnTransferRuntime CdnMirrorPoolPolicy CdnAutoConcurrencyController CdnRangeRequest CdnUrlClassifier CdnNodeCatalog PlaybackBandwidthLimiter PlaybackMediaCache VideoPlayerState"
ports["PlaybackParallelPolicy.swift PlaybackNetworkSettings.swift Preferences.swift"] = "PlaybackNetworkSettingsScreen CdnTransferControls CdnRegionPlugin CdnMirrorPoolPolicy"
ports["VideoCommentPolicy.swift Discussion.swift CommentLayoutPolicy.swift CommentExcerpt.swift PlaybackUI.swift"] = "SettingsManager VideoDetailScreenStateHolder VideoCommentSheetHost CommentSortFilterBar VideoCommentViewModel CommentScrollMemory VideoCommentScrollPositionEffects"
ports["SubtitleUI.swift SubtitlePolicy.swift CaptionClockPolicy.swift"] = "PiliSubtitleTools PlayerSubtitleSettingsPanel PiliSubtitleSession BiliSubtitlePolicy SubtitlePositionTimeline SubtitleDocumentCodec"
ports["CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift Transport.swift"] = "CompanionInsights CompanionInsightLoader CompanionInsightPreview VideoFreeAiChatController VideoFreeAiChatSheet VideoCompanionSnapshotModels"
ports["SponsorLibraryPolicy.swift SponsorBlockSettings.swift PlayerSurface.swift Transport.swift"] = "SponsorBlockPlaybackSession VideoPlaybackViewModel VideoPlaybackPolicies VideoAbLoopPolicy PlayerSponsorSegmentsPanel PiliSponsorMenuSession"
ports["CompanionInsightPolicy.swift CompanionInsightLoader.swift VideoCompanion.swift"] = "OnDemandRequestCache CompanionInsightLoader CompanionInsights VideoFreeAiChatController"
ports["VideoNoteEditor.swift VideoNotePublicPolicy.swift VideoNoteSheet.swift"] = "VideoPlaybackViewModel VideoNoteRepository VideoNoteResponse VideoNoteSection VideoNoteEditorStatePolicy VideoNoteContentCodec"
ports["PlaybackUI.swift DetailBackPolicy.swift InlinePlayer.swift InlinePlayerPolicy.swift Discussion.swift"] = "VideoDetailPredictiveBackFreeze PlayerCollapseFlingConnection VideoDetailInlineCollapseMotion VideoDetailScrollCoordinator VideoDetailInlineCollapseState"
ports["BpxMediaChannel.swift BpxMediaChannelPolicy.swift BpxMediaStore.swift"] = "BpxChannelScreen BpxMediaDetailSheet BpxMediaNavigation BpxSourceSheets BpxExternalMediaStore ExternalMediaPlayerScreen"
ports["Explore.swift BpxSearchSourcesBar.swift BpxMediaSourcePolicy.swift BpxMediaChannel.swift BpxMediaChannelPolicy.swift BpxMediaSettings.swift"] = "SearchScreen BpxSourceSheets BpxChannelScreen BpxMediaDetailSheet BpxMediaNavigation BpxModels BpxInstallAuditSheet BpxSandboxRuntime"
ports["BpxMediaCover.swift BpxMediaCoverPolicy.swift BpxMediaChannel.swift BpxMediaSettings.swift BpxImageRow.swift BpxImagePolicy.swift"] = "BpxChannelScreen BpxMediaDetailSheet BpxModels BpxPolicy BpxNetworkGuard"
ports["CachePolicy.swift CacheTransfer.swift CaptionSessionPolicy.swift SubtitleUI.swift Transport.swift Network.swift"] = "OfflineVideoPlayerScreen DownloadManager DownloadSubtitleAssetService PiliSubtitleTools PiliSubtitleSession"
ports["OfflinePlaylist.swift OfflinePlaylistPolicy.swift EpisodePanel.swift PlaybackUI.swift Transport.swift FullscreenTools.swift PlayerSurface.swift"] = "OfflineVideoPlayerScreen OfflineEpisodeQueuePolicy DownloadMultiPartGroupItem DownloadListQueryPolicy DownloadManager"
ports["OfflinePlaylistGesture.swift OfflinePlaylistGesturePolicy.swift ChapterControls.swift PlayerSurface.swift Preferences.swift VideoCommentPolicy.swift"] = "OfflineVideoPlayerScreen VideoPlayerSectionPolicy SettingsManager CommentSortFilterBar VideoDetailScreenStateHolder"
ports["ExternalMediaPolicy.swift ExternalMediaEngine.swift ExternalMediaScene.swift BpxMediaRoutePolicy.swift"] = "ExternalMediaPlayerScreen ExternalMediaPlaybackPolicy BpxMediaNavigation ExternalMediaLaunchStore BpxModels"
ports["Recovery.swift VideoPartSwitchPolicy.swift Transport.swift"] = "VideoPlaybackViewModel VideoPlaybackUseCase PlayUrlCachePolicy PlayerErrorRecoveryPolicy PlaybackFirstFrameTracker"
ports["ListenBlacklistPolicy.swift ListenBlacklist.swift ListenQueuePolicy.swift ListenQueueSection.swift Library.swift EpisodePanel.swift"] = "ListenVideoBlacklistStore ListenVideoLibraryPolicy ListenVideoBlacklistSheet ListenVideoSectionsDialog ListenVideoScreen MusicPlayerContent AudioModeMusicPlayer PlaylistManager VideoPlaybackPolicies VideoPlaybackViewModel"
ports["AudioBarPolicy.swift AudioBar.swift Library.swift ListenQueueSection.swift PlaybackUI.swift"] = "AudioNowPlayingSession MiniPlayerManager AudioModeMusicPlayer AppNavigation AppNavigationPlaybackPolicy LocalAudioModels"
ports["ContentFilterBackupPolicy.swift ContentFilterPolicy.swift ContentFilterSettings.swift PluginSettings.swift PluginRules.swift"] = "BiliPaiFeedFilterPlugin ContentFilterRules ContentFilterBackup ContentFilterPreferences LiveBlockRules RecommendationBlockRules RelatedVideoFilter"
ports["RelatedFilterPolicy.swift RelatedVideoLookup.swift PlaybackUI.swift ContentFilterPolicy.swift Models.swift"] = "RelatedVideoFilter RelatedVideoPublicationGate BiliPaiFeedFilterPlugin VideoTagFilter ContentFilterRules"
ports["App.swift Explore.swift Discovery.swift Activity.swift CommentBlockPolicy.swift CommentExcerpt.swift Discussion.swift ContentFilterPolicy.swift"] = "BiliPaiFeedFilterPlugin ContentFilterRules ContentFilterPreferences LiveBlockRules RecommendationBlockRules"
ports["DanmakuPluginPolicy.swift DanmakuFilterHint.swift Danmaku.swift AdvancedDanmakuView.swift AdvancedDanmakuPolicy.swift PlaybackUI.swift CacheTransfer.swift PluginRules.swift App.swift"] = "BiliPaiFeedFilterPlugin PluginManager PluginStore PluginEffectHintPolicy PluginEffectHintBus DanmakuManager RuleEngine JsonPluginManager ContentFilterRules"
ports["DetailMousePolicy.swift DetailMouseScroll.swift Discussion.swift PlaybackUI.swift"] = "PrimaryMouseTouchScrollAdapter PullToRefreshMouseWheelRelease VideoActivity"
ports["CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift CompanionModel.swift"] = "CompanionInsights CompanionInsightLoader CompanionInsightPreview VideoFreeAiChatController AiVideoCompanionHost BiliPaiFeedFilterPlugin ContentFilterRules"
ports["PortraitMainPlayerSyncPolicy.swift ShortVideo.swift Transport.swift"] = "PortraitMainPlayerSyncPolicy PortraitVideoPager PortraitProgressSyncPolicy PlaylistManager"
ports["BpxMediaChannelPolicy.swift BpxMediaChannel.swift ExternalMediaPolicy.swift"] = "BpxChannelScreen BpxMediaDetailSheet BpxMediaNavigation BpxExternalMediaStore BpxModels BpxSandboxRuntime"
ports["PlaybackParallelPolicy.swift PlaybackParallelReader.swift PlaybackMediaTransfer.swift PlaybackNetworkSpeedPolicy.swift PlaybackInformation.swift PlaybackNetworkSettings.swift"] = "CdnPlaybackDataSource CdnTransferPolicy CdnTransferRuntime CdnAutoConcurrencyController CdnMirrorPoolPolicy PlaybackMediaCache PlaybackBandwidthLimiter"
ports["Danmaku.swift DanmakuRenderView.swift PlaybackUI.swift Transport.swift"] = "DanmakuManager HotDanmakuPolicy DanmakuClickPolicy DanmakuTypeFilterPolicy DanmakuSettingsStore"
ports["CommentActionPolicy.swift CommentActionView.swift Discussion.swift ReplyThreadPolicy.swift"] = "VideoCommentViewModel CommentRepository CommentThreadLocation SubReplyThreadRows"
ports["VideoPartSwitchPolicy.swift Recovery.swift Transport.swift PlaybackIssueNotice.swift FullscreenTools.swift"] = "VideoPlaybackViewModel VideoDetailSessionPolicy VideoPlaybackUseCase PlaybackRequest VideoPlayerSection"
ports["VideoNotePastePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift"] = "VideoNoteSection VideoNoteContentCodec VideoNoteModels VideoNoteEditorStatePolicy VideoNoteTagPolicy"
ports["ChapterControls.swift ChapterPolicy.swift CommandDanmakuPolicy.swift CommandDanmakuView.swift"] = "ViewPointSegmentBar ViewPointSegmentBarPolicy VideoPlayerZoomGestureModifier VideoPlayerSection CommandDanmakuPolicy CommandDanmakuOverlay CommandDanmakuOverlayState"
ports["CaptionReselectionPolicy.swift CaptionSessionPolicy.swift SubtitleUI.swift FullscreenTools.swift PlaybackUI.swift"] = "VideoPlaybackViewModel PiliSubtitleSession PiliSubtitleTools BiliSubtitlePolicy VideoPlayerSubtitleControls"
ports["SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift SponsorBlockSettings.swift Transport.swift App.swift"] = "SponsorBlockPlaybackSession SponsorBlockRepository PlayerSponsorSegmentsPanel SponsorSkipUI VideoPlaybackViewModel LocalSponsorStore"
ports["SponsorLibraryPolicy.swift Transport.swift PlaybackSeekPolicy.swift"] = "VideoPlaybackViewModel VideoPlaybackPolicies PlaybackSeekController SponsorBlockPlaybackSession VideoPlayerSection"
ports["CompanionSamplingPolicy.swift CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift VideoCompanion.swift"] = "AiVideoCompanionHost VideoFreeAiChatController CompanionInsightLoader CompanionInsights CompanionInsightPreview"
ports["VideoNoteMediaPolicy.swift FrameNotePolicy.swift VideoNotePublicPolicy.swift VideoNotePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift"] = "VideoNoteContentCodec VideoNoteModels VideoNoteSection VideoNoteEditorStatePolicy VideoNoteTagPolicy VideoNoteRepository VideoPlaybackViewModel ArticleContentBlockParser"
ports["Discussion.swift ReplyThreadPolicy.swift VideoCommentPolicy.swift"] = "VideoCommentViewModel VideoCommentLoadPolicy SubReplyPagingSource CommentRepository DynamicRepository"
ports["PlayerPadSettingsPolicy.swift PlayerPadSettings.swift PlayerPadPolicy.swift PlaybackPadInput.swift Controls.swift Transport.swift ChapterControls.swift Preferences.swift"] = "GamepadAxisNormalizer GamepadControlEngine GamepadControlSettingsScreen GamepadControlPlugin VideoPlayerSection VideoPlayerSectionHosts PlayerKeyboardPolicy"
ports["CompanionHistoryPolicy.swift CompanionHistory.swift VideoCompanion.swift"] = "SettingsAssistantHistoryStore VideoFreeAiChatController VideoFreeAiChatSheet"
ports["CompanionCardPolicy.swift CompanionCardView.swift CompanionChatPolicy.swift VideoCompanion.swift"] = "AssistantIntelligentUi AssistantMarkdownComponents VideoFreeAiChatController VideoFreeAiChatSheet"
ports["ExternalPlaybackPolicy.swift ExternalMediaPicture.swift ExternalMediaChrome.swift ExternalMediaGesturePolicy.swift ExternalMediaGestures.swift ExternalMediaEngine.swift ExternalMediaScene.swift"] = "ExternalMediaPlayerScreen ExternalMediaPlaybackPolicy VideoProgressBar VideoProgressBarLayoutPolicy VideoProgressScrubbingPolicy VideoPlayerGestureFeedback GestureLevelOverlayPolicy PlayerPresentationPolicy BpxExternalMediaStore"
ports["BpxHTTPPolicy.swift BpxHTTP.swift BpxHTTPBridge.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxStorage.swift BpxDetailPanel.swift PluginSettings.swift"] = "BpxQuickJsEngine BpxNetworkGuard BpxSandboxRuntime BpxVideoDetailSlots BpxPolicy BpxOfflineCodec BpxCompatibility BpxInstaller BpxInstallAuditSheet BpxSheetBlocks"
ports["Discussion.swift ReplyThreadPolicy.swift CommentActionView.swift PlaybackUI.swift"] = "CommentInputDialog VideoComposerDraftState VideoCommentViewModel VideoCommentSheetHost"
ports["BpxMediaSessionPolicy.swift BpxMediaSourcePolicy.swift BpxMediaStore.swift BpxMediaPermissions.swift BpxMediaSettings.swift BpxMediaChannel.swift BpxSearchSourcesBar.swift ScriptModule.swift BpxLocalTrackPolicy.swift BpxHTTPBridge.swift BpxHTTPPolicy.swift BpxStorage.swift BpxStoragePolicy.swift ExternalMediaScene.swift PluginSettings.swift"] = "BpxQuickJsEngine BpxNetworkGuard BpxSandboxRuntime BpxPolicy BpxInstaller BpxSettingsPolicy BpxSettingsRenderer BpxInstallAuditSheet BpxSourceAuditSheet BpxOfflineCodec BpxChannelScreen BpxMediaNavigation BpxExternalMediaStore ExternalMediaPlayerScreen BpxIptvPlaylistImporter BpxSourceSheets"
ports["PlayerRouteAudioPolicy.swift AdaptiveVideoPolicy.swift Transport.swift VideoPartSwitchPolicy.swift"] = "BluetoothAudioExperiencePolicy PlaybackLoadPreferences AudioStreamSelectionPolicy VideoPlaybackViewModel VideoPlaybackPolicies VideoPlaybackUseCase"
ports["LargeScreenDetailPolicy.swift Transport.swift PlaybackUI.swift PlayerViewport.swift"] = "LargeScreenInWindowFullscreenMotion LargeScreenVideoLayout LargeScreenVideoLayoutPolicy VideoDetailPlayerTransitionHost"
ports["AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift DanmakuPluginPolicy.swift"] = "AdvancedDanmakuOverlay AdvancedDanmakuData DanmakuManager DanmakuParser"
ports["ReplyThreadPolicy.swift Discussion.swift"] = "VideoPlaybackViewModel VideoCommentViewModel VideoComposerDraftState CommentInputDialog"
ports["SponsorBlockSettings.swift SponsorLibraryPolicy.swift"] = "PlayerSponsorSegmentsPanel SponsorBlockPlaybackSession SponsorBlockModels"
ports["BpxMediaUpgradePolicy.swift BpxMediaRecovery.swift BpxMediaStore.swift BpxMediaChannel.swift BpxMediaSettings.swift ExternalMediaPolicy.swift ExternalMediaScene.swift"] = "BpxPolicy BpxInstaller BpxExternalMediaStore BpxMediaNavigation BpxInstallAuditSheet BpxChannelScreen BpxMediaDetailSheet BpxSourceAuditSheet ExternalMediaPlayerScreen"
ports["SubtitlePolicy.swift SubtitleUI.swift PlaybackUI.swift CaptionSessionPolicy.swift"] = "ExternalDropTargetPolicy PiliSubtitleTools PiliSubtitleSession SubtitleDocumentCodec"
ports["AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift DanmakuInteractionPolicy.swift"] = "BasScenePainter BasScriptParser BasTimeline BasModels BasDanmakuOverlay"
for targets, refs in ports.items():
    for name in refs.split():
        kotlin(name, {"CommentPaginationPolicy":"app/","DanmakuConfig":"app/","ContentDisplayPreferences":"app/src/main/java/com/android/purebilibili/core/store/","DampedDragAnimation":"app/","PlayerErrorRecoveryPolicy":"core-player/","PlaybackCompletionPolicy":"app/","BiliSubtitlePolicy":"core-data/","VideoProgressDisplayPolicy":"core-data/"}.get(name,""))
    mapping[targets] = [path for path in sources if Path(path).stem in refs.split()]
# Pin the upstream cases alongside the Swift files that implement their behavior.
for target, cases in {
    "BpxMediaUpgradePolicy.swift BpxMediaRecovery.swift BpxMediaStore.swift BpxMediaChannel.swift BpxMediaSettings.swift ExternalMediaPolicy.swift ExternalMediaScene.swift": ["BpxV2CorePolicyTest","BpxUniversalExternalMediaPolicyTest"],
    "SubtitlePolicy.swift SubtitleUI.swift PlaybackUI.swift CaptionSessionPolicy.swift": ["MultiInstanceAndDropPolicyTest","PiliSubtitleSessionTest","SubtitleDocumentCodecTest"],
    "AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift DanmakuInteractionPolicy.swift": ["BasTimelineTest","BasScriptParserTest","BasPathFrameTest"],
    "PlayerRouteAudioPolicy.swift AdaptiveVideoPolicy.swift Transport.swift VideoPartSwitchPolicy.swift": ["AudioStreamSelectionPolicyTest","BluetoothAudioExperiencePolicyTest","VideoPlaybackUseCaseQualitySwitchTest"],
    "LargeScreenDetailPolicy.swift Transport.swift PlaybackUI.swift PlayerViewport.swift": ["LargeScreenVideoReturnPolicyTest","TabletPortraitFullscreenStructureTest","LargeScreenVideoLayoutPolicyTest"],
    "AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift DanmakuPluginPolicy.swift": ["AdvancedDanmakuParserTest","DanmakuPluginPipelineTest"],
    "ReplyThreadPolicy.swift Discussion.swift": ["VideoComposerDraftStateTest","CommentInputDialogLayoutPolicyTest"],
    "SponsorBlockSettings.swift SponsorLibraryPolicy.swift": ["SponsorBlockPlaybackSessionTest","PlayerSponsorSegmentsPanelTest"],
    "BpxMediaSessionPolicy.swift BpxMediaSourcePolicy.swift BpxMediaStore.swift BpxMediaPermissions.swift BpxMediaSettings.swift BpxMediaChannel.swift BpxSearchSourcesBar.swift ScriptModule.swift BpxLocalTrackPolicy.swift BpxHTTPBridge.swift BpxHTTPPolicy.swift BpxStorage.swift BpxStoragePolicy.swift ExternalMediaScene.swift PluginSettings.swift": ["BpxUniversalExternalMediaPolicyTest","BpxQuickJsEngineTest","BpxV2CorePolicyTest","BpxCompatibilityTest","BpxIptvPlaylistImporterTest"],
    "Discussion.swift ReplyThreadPolicy.swift CommentActionView.swift PlaybackUI.swift": ["VideoComposerDraftStateTest","CommentInputDialogLayoutPolicyTest","VideoCommentThreadRecoveryTest"],
    "BpxHTTPPolicy.swift BpxHTTP.swift BpxHTTPBridge.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxStorage.swift BpxDetailPanel.swift PluginSettings.swift": ["BpxV2CorePolicyTest","BpxQuickJsEngineTest","BpxCompatibilityTest"],
    "ExternalPlaybackPolicy.swift ExternalMediaPicture.swift ExternalMediaChrome.swift ExternalMediaGesturePolicy.swift ExternalMediaGestures.swift ExternalMediaEngine.swift ExternalMediaScene.swift": ["BpxUniversalExternalMediaPolicyTest","VideoProgressBarPolicyTest","VideoProgressScrubbingPolicyTest","GestureLevelOverlayPolicyTest","PlayerPresentationPolicyTest"],
    "CompanionCardPolicy.swift CompanionCardView.swift CompanionChatPolicy.swift VideoCompanion.swift": ["AiReasoningAndIntelligentUiTest","VideoFreeAiChatPolicyTest"],
    "CompanionHistoryPolicy.swift CompanionHistory.swift VideoCompanion.swift": ["VideoFreeAiChatPolicyTest"],
    "PlayerPadSettingsPolicy.swift PlayerPadSettings.swift PlayerPadPolicy.swift PlaybackPadInput.swift Controls.swift Transport.swift ChapterControls.swift Preferences.swift": ["GamepadAxisNormalizerTest","VideoPlayerSectionPolicyTest"],
    "Discussion.swift ReplyThreadPolicy.swift VideoCommentPolicy.swift": ["VideoCommentViewModelTest","VideoCommentLoadPolicyTest","SubReplyPagingSourceTest"],
    "VideoNoteMediaPolicy.swift FrameNotePolicy.swift VideoNotePublicPolicy.swift VideoNotePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift": ["VideoNoteContentCodecTest","VideoNoteTimestampRoundTripTest","VideoNoteEditorStatePolicyTest","ArticleRichTextRendererTest","ArticleMediaCardPolicyTest"],
    "CompanionSamplingPolicy.swift CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift VideoCompanion.swift": ["OnDemandRequestCacheTest","VideoFreeAiChatPolicyTest"],
    "SponsorLibraryPolicy.swift Transport.swift PlaybackSeekPolicy.swift": ["PlaybackSeekControllerTest","SponsorBlockPlaybackSessionTest","VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift SponsorBlockSettings.swift Transport.swift App.swift": ["SponsorBlockPlaybackSessionTest","PlayerSponsorSegmentsPanelTest","VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "CaptionReselectionPolicy.swift CaptionSessionPolicy.swift SubtitleUI.swift FullscreenTools.swift PlaybackUI.swift": ["BiliSubtitlePolicyTest","PiliSubtitleSessionTest","VideoLoadRequestPolicyTest"],
    "ChapterControls.swift ChapterPolicy.swift CommandDanmakuPolicy.swift CommandDanmakuView.swift": ["ViewPointSegmentBarPolicyTest","CommandDanmakuPolicyTest","CommandDanmakuOverlayPolicyTest","CommandDanmakuOverlayStateTest","CommandDanmakuActionTouchUiRegressionTest"],
    "VideoNotePastePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift": ["VideoNoteTimestampRoundTripTest","VideoNoteContentCodecTest","VideoNoteEditorStatePolicyTest"],
    "VideoPartSwitchPolicy.swift Recovery.swift Transport.swift PlaybackIssueNotice.swift FullscreenTools.swift": ["VideoLoadRequestPolicyTest","VideoPlaybackUseCaseQualitySwitchTest","PlayerErrorRecoveryPolicyTest"],
    "CommentActionPolicy.swift CommentActionView.swift Discussion.swift ReplyThreadPolicy.swift": ["CommentThreadLocationTest","CommentTargetRecoveryTest","SubReplyThreadRowsTest"],
    "Danmaku.swift DanmakuRenderView.swift PlaybackUI.swift Transport.swift": ["DanmakuPluginPipelineTest","HotDanmakuPolicyTest","DanmakuClickPolicyTest"],
    "PlaybackParallelPolicy.swift PlaybackParallelReader.swift PlaybackMediaTransfer.swift PlaybackNetworkSpeedPolicy.swift PlaybackInformation.swift PlaybackNetworkSettings.swift": ["CdnTransferPolicyTest","CdnAutoConcurrencyControllerTest","CdnPlaybackDataSourceTest"],
    "BpxMediaChannelPolicy.swift BpxMediaChannel.swift ExternalMediaPolicy.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "PortraitMainPlayerSyncPolicy.swift ShortVideo.swift Transport.swift": ["PortraitMainPlayerSyncPolicyTest","PortraitProgressSyncPolicyTest","PlaylistManagerShufflePolicyTest"],
    "CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift CompanionModel.swift": ["VideoFreeAiChatPolicyTest","BiliPaiFeedFilterPluginTest"],
    "DetailMousePolicy.swift DetailMouseScroll.swift Discussion.swift PlaybackUI.swift": ["PrimaryMouseTouchScrollAdapterTest","PullToRefreshMouseWheelReleaseTest"],
    "ListenBlacklistPolicy.swift ListenBlacklist.swift ListenQueuePolicy.swift ListenQueueSection.swift Library.swift EpisodePanel.swift": ["ListenVideoBlacklistTest","ListenVideoCollectionViewModelTest"],
    "AudioBarPolicy.swift AudioBar.swift Library.swift ListenQueueSection.swift PlaybackUI.swift": ["AppNavigationPlaybackPolicyTest","AudioModeViewModelOwnerPolicyTest"],
    "ContentFilterBackupPolicy.swift ContentFilterPolicy.swift ContentFilterSettings.swift PluginSettings.swift PluginRules.swift": ["BiliPaiFeedFilterPluginTest","ContentFilterBackupTest"],
    "RelatedFilterPolicy.swift RelatedVideoLookup.swift PlaybackUI.swift ContentFilterPolicy.swift Models.swift": ["BiliPaiFeedFilterPluginTest"],
    "App.swift Explore.swift Discovery.swift Activity.swift CommentBlockPolicy.swift CommentExcerpt.swift Discussion.swift ContentFilterPolicy.swift": ["BiliPaiFeedFilterPluginTest"],
    "DanmakuPluginPolicy.swift DanmakuFilterHint.swift Danmaku.swift AdvancedDanmakuView.swift AdvancedDanmakuPolicy.swift PlaybackUI.swift CacheTransfer.swift PluginRules.swift App.swift": ["DanmakuPluginPipelineTest","BiliPaiFeedFilterPluginTest","PluginEffectHintPolicyTest"],
    "Recovery.swift VideoPartSwitchPolicy.swift Transport.swift": ["PlayUrlCachePolicyTest","PlayerErrorRecoveryPolicyTest","VideoLoadRequestPolicyTest"],
    "ExternalMediaPolicy.swift ExternalMediaEngine.swift ExternalMediaScene.swift BpxMediaRoutePolicy.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "OfflinePlaylist.swift OfflinePlaylistPolicy.swift EpisodePanel.swift PlaybackUI.swift Transport.swift FullscreenTools.swift PlayerSurface.swift": ["OfflineEpisodeQueuePolicyTest","DownloadListQueryPolicyTest"],
    "OfflinePlaylistGesture.swift OfflinePlaylistGesturePolicy.swift ChapterControls.swift PlayerSurface.swift Preferences.swift VideoCommentPolicy.swift": ["VideoPlayerSectionPolicyTest","CommentSortFilterBarPolicyTest"],
    "CachePolicy.swift CacheTransfer.swift CaptionSessionPolicy.swift SubtitleUI.swift Transport.swift Network.swift": ["DownloadAssetPolicyTest","PiliSubtitleSessionTest"],
    "BpxMediaCover.swift BpxMediaCoverPolicy.swift BpxMediaChannel.swift BpxMediaSettings.swift BpxImageRow.swift BpxImagePolicy.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "Explore.swift BpxSearchSourcesBar.swift BpxMediaSourcePolicy.swift BpxMediaChannel.swift BpxMediaChannelPolicy.swift BpxMediaSettings.swift": ["BpxUniversalExternalMediaPolicyTest","BpxCompatibilityTest"],
    "BpxMediaChannel.swift BpxMediaChannelPolicy.swift BpxMediaStore.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "PlaybackUI.swift DetailBackPolicy.swift InlinePlayer.swift InlinePlayerPolicy.swift Discussion.swift": ["VideoDetailPredictiveBackFreezeTest","VideoDetailInlineCollapseMotionTest","VideoDetailScrollCoordinatorTest","VideoDetailInlineCollapseStateTest"],
    "VideoNoteEditor.swift VideoNotePublicPolicy.swift VideoNoteSheet.swift": ["VideoNoteEditorStatePolicyTest","VideoNoteContentCodecTest","VideoNoteTimestampRoundTripTest","VideoNoteTagPolicyTest"],
    "CompanionInsightPolicy.swift CompanionInsightLoader.swift VideoCompanion.swift": ["OnDemandRequestCacheTest","VideoFreeAiChatPolicyTest"],
    "SponsorLibraryPolicy.swift SponsorBlockSettings.swift PlayerSurface.swift Transport.swift": ["SponsorBlockPlaybackSessionTest","PlayerSponsorSegmentsPanelTest","PiliSponsorMenuSessionTest","VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift Transport.swift": ["VideoFreeAiChatPolicyTest"],
    "SubtitleUI.swift SubtitlePolicy.swift CaptionClockPolicy.swift": ["SubtitleDocumentCodecTest","PiliSubtitleSessionTest","SubtitlePositionTimelineTest","BiliSubtitlePolicyTest"],
    "VideoCommentPolicy.swift Discussion.swift CommentLayoutPolicy.swift CommentExcerpt.swift PlaybackUI.swift": ["CommentSortFilterBarPolicyTest","CommentScrollMemoryTest","MainCommentReplyVisibilityTest","VideoCommentLayoutSwitchUiTest"],
    "PlaybackParallelPolicy.swift PlaybackParallelReader.swift PlaybackMediaTransfer.swift Transport.swift": ["CdnTransferPolicyTest","CdnMirrorPoolPolicyTest","CdnAutoConcurrencyControllerTest","CdnPlaybackDataSourceTest","CdnUrlClassifierTest"],
    "PlaybackParallelPolicy.swift PlaybackNetworkSettings.swift Preferences.swift": ["CdnMirrorPoolPolicyTest"],
    "CommentActionPolicy.swift ReplyThreadPolicy.swift Discussion.swift Network.swift": ["CommentRepositoryImagePayloadTest"],
    "ChapterPolicy.swift ChapterControls.swift PlayerViewport.swift PlayerSurface.swift FullscreenTools.swift": ["TwoFingerSpeedGesturePolicyTest","VideoPlayerSectionPolicyTest"],
    "Transport.swift VideoPartSwitchPolicy.swift DashPolicy.swift": ["VideoLoadRequestPolicyTest","VideoPlaybackUseCaseQualitySwitchTest","PlaybackQualityModeTest"],
    "BpxMediaSourcePolicy.swift BpxMediaSettings.swift BpxMediaStore.swift BpxLocalTrackPolicy.swift ScriptModule.swift PluginSettings.swift": ["BpxUniversalExternalMediaPolicyTest","BpxCompatibilityTest"],
    "BpxMediaRoutePolicy.swift ExternalMediaPolicy.swift ExternalMediaScene.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "BpxMediaChannelPolicy.swift BpxMediaChannel.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "DetailPagingPolicy.swift DetailPaging.swift PlaybackUI.swift": ["VerticalPriorityPagerGestureTest","VideoDetailInlineScrollRecoveryTest","VideoDetailPredictiveBackFreezeTest"],
    "VideoNoteSheet.swift VideoNoteEditor.swift VideoNotePolicy.swift": ["VideoNoteContentCodecTest"],
    "Danmaku.swift DanmakuInteractionPolicy.swift DanmakuRenderView.swift Transport.swift": ["DanmakuTypeFilterPolicyTest","DanmakuVisibilityTest"],
    "PlaybackReportPolicy.swift PlaybackReports.swift Transport.swift Library.swift Watch.swift App.swift": ["PlaybackHistorySessionTest","PlaybackHeartbeatPolicyTest"],
    "PlaybackBandwidthPolicy.swift PlaybackMediaTransfer.swift": ["PlaybackMediaCacheRepairTest","CdnRangeRequestTest","CdnTransferPolicyTest"],
    "PortraitRecommendationPolicy.swift StoryFeedPolicy.swift StoryFeedSession.swift ShortVideo.swift ShortMenuPolicy.swift PortraitSwitchPolicy.swift Network.swift": ["PortraitPagerSwitchPolicyTest","PortraitPlaybackAdvancePolicyTest","StoryFeedPolicyTest","PortraitCollectionPolicyTest"],
    "CaptionSessionPolicy.swift SubtitleUI.swift": ["BiliSubtitlePolicyTest","PiliSubtitleSessionTest","VideoLoadRequestPolicyTest"],
    "ExternalMediaPolicy.swift ExternalMediaScene.swift ExternalMediaEngine.swift ScriptPage.swift PluginSettings.swift": ["BpxUniversalExternalMediaPolicyTest"],
    "IPTVPolicy.swift IPTVHTTPPolicy.swift IPTVStore.swift IPTVLibraryView.swift IPTVChannels.swift BpxMenuPolicy.swift BpxImageRow.swift PluginSettings.swift": ["BpxIptvPlaylistImporterTest"],
    "ExternalMediaTrackPolicy.swift ExternalMediaTrackOverlay.swift ExternalMediaCaptionSession.swift ExternalMediaScene.swift": ["ExternalMediaDanmakuMappingTest","BpxUniversalExternalMediaPolicyTest"],
    "CompanionInsightPolicy.swift CompanionInsightLoader.swift CompanionInsightPreview.swift CompanionChatPolicy.swift VideoCompanion.swift MobileCommentPolicy.swift VideoCommentPolicy.swift": ["VideoFreeAiChatPolicyTest"],
    "ShortVideo.swift PortraitChrome.swift ShortMenuPolicy.swift ShortLandscape.swift PlayerTools.swift": ["AiSummaryUiPolicyTest","AiSummaryRetryPolicyTest"],
    "SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift SponsorBlockSettings.swift Transport.swift PlayerSurface.swift": ["LocalSponsorStoreTest","SponsorBlockPlaybackSessionTest"],
    "InlinePlayerPolicy.swift InlinePlayer.swift PlaybackUI.swift MiniFullscreenRotationPolicy.swift": ["VideoDetailScrollCoordinatorTest","PlayerRotationSequenceTest"],
    "ShortMenuPolicy.swift PortraitChrome.swift ShortVideo.swift PortraitMenuPolicy.swift PortraitMenuEditor.swift PortraitEngagement.swift": ["TodayWatchFeedbackStoreTest","FullscreenMenuCustomizationTest"],
    "ReplyThreadPolicy.swift ReplyThreadView.swift Discussion.swift CommentActionView.swift Social.swift MobileCommentPolicy.swift VideoCommentSearchPolicy.swift Network.swift": ["SubReplyThreadRowsTest","ReplyComponentsPolicyTest","CommentSpecialLabelParsingTest"],
    "PlaybackSourcePolicy.swift PlaybackSourceEditor.swift Transport.swift PlaybackInformation.swift": ["PiliPlayerMenuPolicyTest"],
    "InlinePresentationPolicy.swift PlaybackUI.swift PlayerSurface.swift ChapterControls.swift Preferences.swift": ["TabletTheaterModePolicyTest"],
    "PortraitMenuPolicy.swift PortraitMenuEditor.swift PlayerSurface.swift Transport.swift PlaybackUI.swift Preferences.swift BpxDetailPanel.swift": ["FullscreenMenuCustomizationTest","PlayerAspectRatioSessionTest"],
    "Danmaku.swift DanmakuColorPolicy.swift DanmakuColorView.swift DanmakuComposerPolicy.swift PlayerTools.swift Watch.swift CacheTransfer.swift Transport.swift PlaybackUI.swift": ["DanmakuTypeFilterPolicyTest","DanmakuComposerPolicyTest","DanmakuProtoPolicyTest","TextDrawItemStrokeColorTest"],
    "ChapterPolicy.swift ChapterControls.swift FullscreenTools.swift Preferences.swift": ["LongPressSpeedSlideAndRingPolicyTest"],
    "LargeScreenDetailPolicy.swift PlaybackUI.swift": ["AppMiuixNonGlassTabGesturePolicyTest"],
    "PlaybackBandwidthPolicy.swift PlaybackMediaTransfer.swift PlaybackNetworkSettings.swift Transport.swift Account.swift Library.swift": ["PlaybackMediaCachePolicyTest","PlaybackMediaCacheRepairTest","DownloadQueuePolicyTest"],
    "PlaybackLifetimePolicy.swift MiniPlayerPolicy.swift MiniPlayer.swift Transport.swift": ["PlaybackWindowVisibilityTest","PlaybackPowerPolicyTest"],
    "PlayerKeyboardPolicy.swift Controls.swift PlaybackUI.swift": ["PlayerKeyboardPolicyTest"],
    "PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Transport.swift Catalog.swift DashPolicy.swift Models.swift PlaybackUI.swift ChapterControls.swift MiniPlayer.swift ShortVideo.swift FullscreenTools.swift": ["VideoLoadErrorTest"],
    "PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Library.swift Transport.swift ShortVideo.swift": ["PlaybackCooldownManagerTest"],
    "DashPolicy.swift Recovery.swift Transport.swift PlaybackIssuePolicy.swift": ["VideoCodecSessionPolicyTest", "PlaybackSessionStoreTest", "PremiumAudioPlaybackFailurePolicyTest", "PlayerErrorRecoveryPolicyTest"],
    "VideoPartSwitchPolicy.swift Recovery.swift Transport.swift Network.swift": ["PlaybackRequestPolicyTest", "VideoLoadRequestPolicyTest", "PlaybackFirstFrameTrackerTest"],
    "DanmakuInteractionPolicy.swift DanmakuRenderPolicy.swift PlaybackUI.swift CommandDanmakuPolicy.swift CommandDanmakuView.swift": ["DanmakuActionToolbarPolicyTest", "DanmakuHitTestTest", "ScrollLinePauseAndHitTest", "ReverseScrollLayerTest", "CommandDanmakuOverlayPolicyTest"],
    "CommentLocationPolicy.swift CommentActionView.swift Discussion.swift Social.swift VideoCommentSearch.swift CommentBlockSettings.swift Preferences.swift": ["ReplyComponentsPolicyTest"],
    "CommentActionPolicy.swift CommentActionView.swift Discussion.swift Management.swift Network.swift Library.swift": ["CommentFraudDetectionPolicyTest", "PostedCommentVisibilityTest"],
    "CommentActionPolicy.swift CommentActionView.swift PlaybackUI.swift Discussion.swift PortraitComments.swift Network.swift": ["CommentMentionTest", "CommentPostRequestTest", "PostedCommentVisibilityTest", "VideoComposerDraftStateTest"],
    "UPPreviewPolicy.swift PlayerDrawer.swift PlayerSurface.swift PlaybackUI.swift": ["TopControlBarLayoutPolicyTest", "LandscapeEndDrawerLayoutPolicyTest", "UpPreviewSheetPolicyTest"],
    "ShortVideo.swift PortraitSwitchPolicy.swift NextWatchPolicy.swift": ["PortraitCollectionPolicyTest", "NextWatchSuggestionTest"],
    "PortraitSwitchPolicy.swift ShortVideo.swift": ["PortraitCollectionPolicyTest", "PortraitPlaybackAdvancePolicyTest"],
    "Recovery.swift Network.swift Transport.swift": ["PlaybackRequestPolicyTest", "VideoLoadRequestPolicyTest"],
    "PlaybackCDNDiagnostics.swift PlaybackInformation.swift Recovery.swift Transport.swift": ["CdnRegionPolicyTest", "CdnMirrorPoolPolicyTest"],
    "Discussion.swift ReplyThreadPolicy.swift Library.swift App.swift": ["VideoComposerDraftStateTest", "VideoCommentThreadRecoveryTest"],
    "CaptionPlacementPolicy.swift SubtitleUI.swift DanmakuRenderPolicy.swift DanmakuRenderView.swift PlaybackUI.swift": ["PlayerPanelViewportTest", "DanmakuVisibilityTest", "PortraitSubtitleOverlayPolicyTest"],
    "PortraitProgressBar.swift PortraitProgressPolicy.swift ShortVideo.swift": ["PortraitProgressSyncPolicyTest", "PortraitVideoPagerPolicyTest", "PbpProgressPolicyTest"],
    "PlaybackCDNDiagnostics.swift Recovery.swift Transport.swift": ["CdnRegionPolicyTest", "CdnOptimizationPolicyTest", "CdnRangeRequestTest", "PlaybackCdnFallbackPolicyTest"],
    "DashPolicy.swift Transport.swift Network.swift PlaybackSessionPolicy.swift ShortVideo.swift TrackControls.swift FullscreenTools.swift PlayerSurface.swift Preferences.swift": ["CdnRegionPolicyTest", "CdnOptimizationPolicyTest", "NextContinuationPreheaterTest", "PlaybackCdnFallbackPolicyTest"],
    "ShortVideo.swift PortraitSwitchPolicy.swift PortraitPreloadPolicy.swift PortraitWarmPlayer.swift Transport.swift": ["PortraitPrefetchWindowExecutorTest", "PortraitVideoLoadPolicyTest", "PortraitVideoPagerPolicyTest"],
    "CaptionSessionPolicy.swift SubtitleUI.swift PlaybackUI.swift Transport.swift PortraitChrome.swift": ["VideoLoadRequestPolicyTest", "PiliSubtitleSessionTest", "BiliSubtitlePolicyTest"],
    "VideoPartSwitchPolicy.swift Transport.swift Network.swift": ["VideoLoadRequestPolicyTest", "PlaybackQualityModeTest", "PlaybackRequestPolicyTest", "PlaybackStallRecoveryPolicyTest"],
    "VideoPartSwitchPolicy.swift Transport.swift EpisodePanel.swift FullscreenTools.swift": ["VideoLoadRequestPolicyTest", "PlayerSleepTimerPolicyTest", "PlaybackCompletionPolicyTest", "PlaybackFirstFrameTrackerTest"],
    "Discussion.swift LocatedDiscussion.swift ReplyThreadPolicy.swift VideoCommentPolicy.swift": ["SubReplyThreadRowsTest", "SubReplyDetailPresentationPolicyTest", "VideoCommentThreadRecoveryTest"],
    "ShortVideo.swift PortraitProgressPolicy.swift ProgressHeatPolicy.swift Transport.swift": ["PortraitPageSupplementUiTest", "PortraitVideoPagerPolicyTest", "PbpProgressPolicyTest"],
    "VideoPartSwitchPolicy.swift Transport.swift": ["PlaybackCdnFallbackPolicyTest", "PlayerErrorRecoveryPolicyTest", "PlayUrlCachePolicyTest", "PlaybackStallRecoveryPolicyTest", "VideoLoadRequestPolicyTest"],
    "MiniPlayerPolicy.swift Transport.swift PlaybackUI.swift": ["PlayerPipEntryActionTest", "BackgroundPlaybackPolicyTest"],
    "MiniPlayerPolicy.swift SystemPicture.swift Transport.swift ChapterControls.swift PlaybackUI.swift MiniPlayer.swift": ["PlayerPipEntryActionTest", "VideoDetailPipParamsPolicyTest", "MainActivityPipRenderPolicyTest", "PlaybackTransitionPolicyTest", "BackgroundPlaybackPolicyTest"],
    "SponsorLibraryPolicy.swift SponsorLibraryView.swift Transport.swift": ["SponsorBlockPluginPolicyTest", "SponsorBlockPlaybackSessionTest", "VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "ShortVideo.swift PortraitProgressBar.swift PortraitProgressPolicy.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift": ["PortraitProgressSyncPolicyTest", "PlaybackSeekControllerTest", "PortraitVideoPagerPolicyTest"],
    "Recovery.swift PlaybackResumeFeedback.swift PlaybackUI.swift Transport.swift FullscreenTools.swift ShortVideo.swift": ["PlayerLifecyclePlaybackPolicyTest", "BluetoothAudioExperiencePolicyTest", "MiniPlayerMediaControlPolicyTest"],
    "BpxDetailPanel.swift BpxMenuPolicy.swift VideoBookmarkPolicy.swift VideoBookmarkSheet.swift VideoBookmarkStore.swift VideoBookmarkSync.swift VideoBookmarkSyncPolicy.swift PlaybackUI.swift": ["BpxLifecycleTest", "BpxV2CorePolicyTest"],
    "ShortVideo.swift PortraitSwitchPolicy.swift": ["PortraitPagerSwitchPolicyTest", "PortraitProgressSyncPolicyTest", "PortraitVideoPagerPolicyTest"],
    "PlayerRouteAudioPolicy.swift Transport.swift Recovery.swift RemotePlaybackPolicy.swift": ["BluetoothAudioExperiencePolicyTest", "PlayerLifecyclePlaybackPolicyTest", "BackgroundPlaybackPolicyTest"],
    "VideoNoteEditor.swift VideoNoteSheet.swift VideoNotePolicy.swift": ["RichTextClipboardCompatibilityTest", "VideoNoteEditorStatePolicyTest", "VideoNoteContentCodecTest", "VideoNoteTimestampRoundTripTest"],
    "RemotePlaybackPolicy.swift Transport.swift Recovery.swift PlayerRouteAudioPolicy.swift": ["PlayerLifecyclePlaybackPolicyTest", "MiniPlayerMediaControlPolicyTest", "BackgroundPlaybackPolicyTest"],
    "PlaybackSeekPolicy.swift Transport.swift Recovery.swift": ["PlaybackTransitionPolicyTest", "PlaybackSeekControllerTest", "PlaybackStallRecoveryPolicyTest"],
    "SponsorCommunityBackupPolicy.swift SponsorBlockPolicy.swift SponsorLibraryPolicy.swift SponsorLibraryView.swift Transport.swift CacheTransfer.swift OfflineSponsorPolicy.swift": ["LocalSponsorCommunityBackupTest", "LocalSponsorStoreTest", "LocalSponsorDetectorTest", "SponsorBlockPlaybackSessionTest"],
    "VideoPartSwitchPolicy.swift PlaybackResumeNoticePolicy.swift EpisodePanel.swift Transport.swift FullscreenTools.swift": ["PlaybackResumeNoticePolicyTest", "VideoLoadRequestPolicyTest", "PlaybackFirstFrameTrackerTest"],
    "Recovery.swift Transport.swift TrackControls.swift PlayerSurface.swift FullscreenTools.swift": ["PlaybackCdnFallbackPolicyTest", "PlaybackFirstFrameTrackerTest", "PiliPlayerMenuPolicyTest"],
    "ChapterPolicy.swift ChapterControls.swift DanmakuRenderView.swift FullscreenTools.swift": ["ViewPointSegmentBarPolicyTest"],
    "VideoNotePolicy.swift VideoNoteEditor.swift VideoNoteSheet.swift FrameNotePolicy.swift": ["VideoNoteContentCodecTest", "VideoNoteEditorStatePolicyTest", "VideoNoteTagPolicyTest", "VideoNoteTimestampRoundTripTest"],
    "ContinuationPolicy.swift Transport.swift Recovery.swift DashPolicy.swift": ["PlaybackCdnFallbackPolicyTest", "PlayUrlCachePolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "Recovery.swift Transport.swift ContinuationPolicy.swift DashPolicy.swift": ["PlaybackCdnFallbackPolicyTest", "CdnUrlClassifierTest", "PremiumAudioPlaybackFailurePolicyTest"],
    "BpxMenuPolicy.swift BpxDetailPanel.swift VideoBookmarkSheet.swift PlayerSurface.swift PlaybackUI.swift FullscreenTools.swift NativePlaybackPanel.swift": ["BpxLifecycleTest", "BpxV2CorePolicyTest"],
    "Discussion.swift ReplyThreadPolicy.swift ReplyThreadView.swift LocatedDiscussion.swift Social.swift": ["SubReplyDetailPresentationPolicyTest", "SubReplyThreadRowsTest", "MainCommentReplyVisibilityTest", "SubReplySortPolicyTest"],
    "Danmaku.swift DanmakuRenderView.swift SpecialDanmakuPolicy.swift Transport.swift": ["DanmakuSegmentWindowPolicyTest", "DanmakuPlaybackSyncPolicyTest"],
    "Transport.swift Recovery.swift SurfaceOutputPolicy.swift": ["PlaybackStallRecoveryPolicyTest", "PlaybackCdnFallbackPolicyTest", "PlayerErrorRecoveryPolicyTest"],
    "Recovery.swift Transport.swift PlayerSurface.swift TrackControls.swift": ["PlaybackCdnFallbackPolicyTest", "PlaybackStallRecoveryPolicyTest", "CdnRegionPolicyTest"],
    "VideoNoteSheet.swift VideoNoteEditor.swift Transport.swift VideoPartSwitchPolicy.swift": ["PiliVideoContentActionsTest", "VideoLoadRequestPolicyTest", "VideoNoteEditorStatePolicyTest"],
    "VideoNoteEditor.swift FrameNotePolicy.swift VideoNoteSheet.swift": ["VideoNoteContentCodecTest", "VideoNoteTimestampRoundTripTest", "VideoNoteEditorStatePolicyTest"],
    "VideoNoteSheet.swift VideoNoteEditor.swift": ["VideoNoteTimestampRoundTripTest", "VideoNoteContentCodecTest", "VideoNoteEditorStatePolicyTest"],
    "AdaptiveVideoPolicy.swift VideoPartSwitchPolicy.swift Transport.swift": ["VideoLoadRequestPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest", "PlaybackQualityModeTest"],
    "DanmakuInteractionPolicy.swift AdvancedDanmakuView.swift PlaybackUI.swift ChapterControls.swift": ["DanmakuClickPolicyTest", "DanmakuClickCaptureTest", "BasTimelineTest", "BasScriptParserTest", "VideoPlayerSeekGesturePolicyTest"],
    "Discussion.swift VideoCommentPolicy.swift MobileCommentPolicy.swift": ["SubReplyPagingSourceTest", "SubReplyPageRequestTest", "SubReplyDetailPresentationPolicyTest"],
    "MiniPlayerPolicy.swift MiniPlayer.swift Library.swift Transport.swift": ["MainActivityAudioModePipPolicyTest", "BackgroundPlaybackPolicyTest", "MiniPlayerManagerLeakCleanupTest"],
    "ContinuationPolicy.swift Transport.swift": ["AudioStreamSelectionPolicyTest", "BluetoothAudioExperiencePolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "AdaptiveVideoPolicy.swift Transport.swift TrackControls.swift FullscreenTools.swift PlayerSurface.swift NearbyPreferenceHint.swift": ["AudioStreamSelectionPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "PortraitMainPlayerSyncPolicy.swift PlaybackUI.swift ShortVideo.swift Transport.swift": ["PortraitMainPlayerSyncPolicyTest", "PortraitVideoPagerPolicyTest", "PortraitProgressSyncPolicyTest"],
    "PortraitMainPlayerSyncPolicy.swift ShortVideo.swift Transport.swift PlayerRouteAudioPolicy.swift": ["PortraitVideoPagerPolicyTest", "PortraitMainPlayerSyncPolicyTest", "PlayerLifecyclePlaybackPolicyTest", "BluetoothAudioExperiencePolicyTest"],
    "CaptionPlacementPolicy.swift SubtitleUI.swift PlayerSurface.swift PlaybackUI.swift PlayerDrawer.swift LandscapeComments.swift": ["PlayerPanelViewportTest", "LandscapeEndDrawerLayoutPolicyTest", "VideoPlayerSectionPolicyTest", "BiliSubtitlePolicyTest", "PortraitSubtitleOverlayPolicyTest"],
    "Discussion.swift VideoCommentPolicy.swift ReplyThreadView.swift PortraitComments.swift": ["SubReplyDetailPresentationPolicyTest", "SubReplyThreadRowsTest"],
    "VideoNoteEditor.swift VideoNoteSheet.swift Transport.swift": ["PiliVideoContentActionsTest", "VideoNoteTimestampRoundTripTest", "VideoNoteContentCodecTest"],
    "PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift ShortVideo.swift PlaybackUI.swift Transport.swift": ["PortraitMainPlayerSyncPolicyTest", "PortraitProgressSyncPolicyTest", "PortraitSeekUiSyncPolicyTest", "PortraitVideoPagerPolicyTest"],
    "PlayerSurfacePolicy.swift PortraitProgressPolicy.swift PlayerSurface.swift PortraitProgressBar.swift": ["SeekTickHapticPolicyTest", "AppRichHapticEngineTest", "VideoProgressBarPolicyTest"],
    "Recovery.swift RemotePlaybackPolicy.swift Transport.swift": ["PlayerLifecyclePlaybackPolicyTest", "BluetoothAudioExperiencePolicyTest"],
    "SponsorBlockPolicy.swift SponsorFeedPolicy.swift Transport.swift": ["SponsorBlockPlaybackSessionTest", "VideoPlaybackViewModelSponsorBlockPolicyTest", "SponsorBlockClientPolicyTest"],
    "VideoCommentPolicy.swift PlaybackUI.swift Discussion.swift": ["VideoContentTabDoubleTapPolicyTest", "CommentScrollMemoryTest"],
    "PlayerSurfacePolicy.swift PlayerSurface.swift PortraitProgressBar.swift CardPosters.swift": ["SeekPreviewBubblePolicyTest", "VideoProgressBarPolicyTest", "VideoshotDataTest"],
    "PlayerSurfacePolicy.swift PlayerSurface.swift PortraitProgressBar.swift": ["VideoLoadRequestPolicyTest", "SeekPreviewBubblePolicyTest", "VideoProgressBarPolicyTest", "VideoProgressScrubbingPolicyTest", "SeekTickHapticPolicyTest", "VideoshotDataTest"],
    "SponsorLibraryPolicy.swift SponsorLibraryView.swift PlaybackUI.swift Transport.swift": ["SponsorBlockPlaybackSessionTest", "SponsorBlockPluginPolicyTest", "VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "AdaptiveVideoPolicy.swift Catalog.swift Transport.swift VideoQualityStandby.swift": ["PlaybackQualityDiscoveryTest", "AudioStreamSelectionPolicyTest", "PlayUrlCachePolicyTest", "PlaybackCdnFallbackPolicyTest"],
    "VideoPartSwitchPolicy.swift VideoQualityStandby.swift Recovery.swift Transport.swift": ["PlaybackCdnFallbackPolicyTest", "PlayerErrorRecoveryPolicyTest", "PlayUrlCachePolicyTest", "PlaybackFirstFrameTrackerTest"],
    "DanmakuInteractionPolicy.swift ChapterControls.swift PlaybackUI.swift DanmakuActions.swift Transport.swift": ["DanmakuActionToolbarPolicyTest", "DanmakuToolbarBubbleUiTest", "DanmakuContextMenuPolicyTest"],
    "Danmaku.swift DanmakuInteractionPolicy.swift DanmakuRenderView.swift Transport.swift PlayerSurface.swift PortraitProgressBar.swift FullscreenTools.swift ChapterControls.swift": ["DanmakuPlaybackSyncPolicyTest", "VideoPlayerOverlayPolicyTest", "VideoPlayerSectionPolicyTest"],
    "MiniPlayer.swift MiniPlayerPolicy.swift App.swift Library.swift Transport.swift PlaybackUI.swift": ["MiniPlayerManagerLeakCleanupTest", "MiniPlayerMediaControlPolicyTest", "AudioModeSleepTimerPolicyTest", "AudioModeSourcePolicyTest"],
    "PlayerDLNAController.swift PlayerDLNAMonitorPolicy.swift PlayerDLNAPanel.swift PlayerSurface.swift PlaybackUI.swift Transport.swift": ["SsdpCastClientTest", "SsdpLocalNetworkPolicyTest", "VideoPlayerOverlayCastPolicyTest"],
    "PlayerRouteAudioPolicy.swift RemotePlaybackPolicy.swift Transport.swift ListenQueuePolicy.swift ListenOrderPolicy.swift": ["BluetoothAudioExperiencePolicyTest", "BackgroundPlaybackPolicyTest", "MediaQueueSyncPolicyTest", "PlayerLifecyclePlaybackPolicyTest"],
    "BpxStickerPolicy.swift BpxStickerPanel.swift BpxComposerPolicy.swift BpxImageRow.swift BpxCommentFormatter.swift": ["BpxComposerPolicyTest", "BpxV2CorePolicyTest"],
    "Social.swift Discussion.swift VideoCommentPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift CommentExcerpt.swift VideoCommentPreviewCache.swift Preferences.swift": ["ReplyComponentsPolicyTest", "ReplyPreviewCacheTest", "CommentReplyPreviewTest", "CommentMediaPolicyTest"],
    "Discussion.swift VideoCommentPolicy.swift CommentExcerpt.swift LocatedDiscussion.swift VideoCommentPreviewCache.swift": ["ReplyComponentsPolicyTest", "ReplyPreviewCacheTest", "CommentReplyPreviewTest", "CommentTargetRecoveryTest", "SubReplyDetailPresentationPolicyTest", "VideoDetailScreenMethodSizeStructureTest"],
    "CaptionSessionPolicy.swift Catalog.swift SubtitlePolicy.swift SubtitleUI.swift": ["VideoLoadRequestPolicyTest", "PiliSubtitleSessionTest"],
    "ShortVideo.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift": ["PortraitPagerSwitchPolicyTest", "PortraitMainPlayerSyncPolicyTest"],
    "Transport.swift VideoPartSwitchPolicy.swift VideoQualityStandby.swift ContinuationPolicy.swift": ["PlaybackStallRecoveryPolicyTest", "PlaybackFirstFrameTrackerTest", "VideoLoadRequestPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift": ["PiliSubtitleSessionTest", "PortraitSubtitleOverlayPolicyTest"],
    "CommandDanmakuPolicy.swift CommandDanmakuView.swift PlaybackUI.swift": ["CommandDanmakuOverlayPolicyTest", "CommandDanmakuOverlayStateTest"],
    "VideoCommentSearchPolicy.swift VideoCommentSearch.swift ReplyThreadPolicy.swift Discussion.swift": ["CommentSearchLoaderTest", "CommentSearchWorkGateTest", "SubReplyDetailPresentationPolicyTest"],
    "AdaptiveVideoPolicy.swift Transport.swift NearbyPlayback.swift": ["SoftwareDecodeOverloadBannerPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "NearbyReceiveStage.swift NearbyStagePolicy.swift NearbyHost.swift NearbyPanel.swift NearbySession.swift NearbyPolicy.swift NearbySendStage.swift NearbyPreferenceHint.swift NearbyReceive.swift": ["NearbyProtocolTest", "NearbyPlaybackProgressTest"],
    "NearbyFailurePolicy.swift NearbyLink.swift NearbySession.swift": ["NearbyConnectionFailureTest", "NearbyDuplexConnectionTest"],
    "VideoQueuePolicy.swift Transport.swift NearbyPlayback.swift PlayerSurface.swift FullscreenTools.swift NearbyReceive.swift": ["PlaylistManagerShufflePolicyTest", "NearbyPlaybackProgressTest"],
    "NearbyListenPolicy.swift Library.swift ListenQueuePolicy.swift ListenQueueSection.swift ListenOrderControls.swift App.swift NearbyReceive.swift": ["NearbyPlaybackProgressTest", "PlaylistManagerShufflePolicyTest", "AudioModeCollectionPlaylistPolicyTest"],
    "NearbySendStage.swift NearbyPanel.swift NearbySession.swift NearbyPolicy.swift Audio.swift": ["NearbyProtocolTest", "NearbyPlaybackProgressTest"],
    "LivePlaybackPolicy.swift Transport.swift NearbyPreferenceHint.swift": ["LivePlaybackPolicyTest", "NearbyPlaybackProgressTest"],
    "NearbyPolicy.swift NearbyDiscovery.swift NearbyIdentity.swift NearbyLink.swift NearbySession.swift NearbyHost.swift NearbyPanel.swift NearbyPlayback.swift NearbyReceive.swift NearbyPreferenceHint.swift App.swift Audio.swift ChapterControls.swift FullscreenTools.swift Library.swift MiniPlayer.swift PlaybackUI.swift PlayerSurface.swift PlayerSurfacePolicy.swift PortraitChrome.swift Transport.swift": ["NearbyProtocolTest", "NearbyPlaybackProgressTest", "NearbyTlsKeyManagerTest", "NearbyDuplexConnectionTest", "NearbyConnectionFailureTest"],
    "Danmaku.swift HotDanmakuPolicy.swift DanmakuRenderPolicy.swift AdvancedDanmakuView.swift": ["HotDanmakuPolicyTest", "DanmakuVisibilityTest", "TimedDanmakuWindowTest", "DanmakuSegmentWindowPolicyTest", "SpecialDanmakuThermalPolicyTest"],
    "EpisodePanel.swift EpisodeGuide.swift EpisodeSheetPolicy.swift PlaybackUI.swift": ["PagePreviewNestedScrollTest", "PlayerEpisodeMenuPolicyTest", "PlayerEpisodeMenuUiTest", "CollectionEpisodePolicyTest"],
    "PlayerDLNAProtocolPolicy.swift PlayerDLNADiscovery.swift PlayerCastContinuationPolicy.swift PlayerDLNAController.swift PlayerDLNAPanel.swift": ["SsdpCastClientTest", "VideoPlayerOverlayCastPolicyTest", "SsdpDiscoveryPolicyTest"],
    "Recovery.swift Transport.swift PlayerRouteAudioPolicy.swift": ["BluetoothAudioExperiencePolicyTest", "PlayerLifecyclePlaybackPolicyTest"],
    "VideoBookmarkSheet.swift VideoBookmarkSync.swift VideoBookmarkSyncPolicy.swift": ["BpxV2CorePolicyTest", "BpxQuickJsEngineTest"],
    "Discussion.swift VideoCommentPreviewCache.swift VideoCommentPolicy.swift": ["VideoCommentViewModelTest", "VideoCommentThreadRecoveryTest", "VideoCommentCountPolicyTest"],
    "AdaptiveVideoPolicy.swift DashPolicy.swift Transport.swift Network.swift": ["VideoLoadPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest", "PlaybackCooldownManagerTest"],
    "PlayerRouteAudioPolicy.swift Transport.swift": ["BluetoothAudioExperiencePolicyTest", "AudioStreamSelectionPolicyTest"],
    "BpxComposerPolicy.swift BpxLocalTrackPolicy.swift BpxImageRow.swift BpxLocalTrackSettings.swift BpxComposerPanel.swift BpxCommentFormatter.swift CommentActionView.swift Discussion.swift PicturePicker.swift": ["BpxComposerPolicyTest"],
    "PlayerCastContinuationPolicy.swift PlayerCastRelay.swift PlayerDLNAController.swift PlayerDLNAPanel.swift": ["LocalProxyServerPolicyTest", "SsdpCastClientTest", "VideoPlayerOverlayCastPolicyTest"],
    "ShortVideo.swift PortraitChrome.swift PortraitProgressBar.swift PortraitProgressPolicy.swift ProgressHeatPolicy.swift": ["PortraitVideoPagerPolicyTest", "PbpProgressPolicyTest", "VideoProgressScrubbingPolicyTest"],
    "VideoPartSwitchPolicy.swift AdaptiveVideoPolicy.swift Transport.swift DashPolicy.swift": ["VideoLoadPolicyTest", "PlaybackQualityModeTest", "VideoLoadRequestPolicyTest"],
    "Recovery.swift Transport.swift DashPolicy.swift": ["PlaybackStallRecoveryPolicyTest", "PlaybackCdnFallbackPolicyTest"],
    "PlayerDLNAController.swift PlayerDLNAProtocolPolicy.swift PlayerCastContinuationPolicy.swift Transport.swift": ["DlnaCastRoutePolicyTest", "VideoPlayerOverlayCastPolicyTest", "VideoCastPolicyTest"],
    "BpxMenuPolicy.swift BpxDetailPanel.swift BpxLocalTrackSettings.swift": ["BpxLifecycleTest"],
    "ShortVideo.swift PortraitChrome.swift PortraitProgressPolicy.swift": ["PortraitVideoPagerPolicyTest", "BiliSubtitlePolicyTest"],
    "Transport.swift Recovery.swift AdaptiveVideoPolicy.swift": ["PlaybackStallRecoveryPolicyTest", "PlaybackCdnFallbackPolicyTest", "CdnRegionPolicyTest"],
    "Discussion.swift VideoCommentPolicy.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift": ["VideoCommentViewModelTest", "SubReplyThreadRowsTest"],
    "CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift DanmakuInteractionPolicy.swift PlaybackUI.swift": ["DanmakuClickPolicyTest"],
    "RemotePlaybackPolicy.swift Transport.swift SleepTimerPolicy.swift": ["BluetoothAudioExperiencePolicyTest", "PlayerSleepTimerPolicyTest"],
    "Transport.swift VideoPartSwitchPolicy.swift Recovery.swift": ["VideoLoadRequestPolicyTest", "PlaybackRequestPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest"],
    "VideoPartSwitchPolicy.swift VideoQualityStandby.swift Transport.swift": ["VideoLoadRequestPolicyTest", "PlaybackRequestPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest"],
    "DashPolicy.swift Transport.swift Network.swift Passport.swift": ["PlaybackStreamDataSourceTest", "PlaybackQualityDiscoveryTest", "HdQrLoginPolicyTest"],
    "LocatedDiscussion.swift VideoConversationPolicy.swift Discussion.swift": ["VideoCommentViewModelTest", "SubReplyDetailPresentationPolicyTest"],
    "Danmaku.swift PlaybackUI.swift Transport.swift": ["DanmakuSegmentWindowPolicyTest", "DanmakuPlaybackSyncPolicyTest"],
    "SleepTimerPolicy.swift MiniPlayer.swift Transport.swift PlaybackUI.swift AudioBar.swift NativePlaybackPanel.swift": ["SleepTimerFadePolicyTest"],
    "AdaptiveVideoPolicy.swift VideoQualityStandby.swift Transport.swift TrackControls.swift": ["AudioStreamSelectionPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "CommentBlockPolicy.swift CommentProjectionPolicy.swift Discussion.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift": ["ContentFilterProjectionTest"],
    "PortraitChrome.swift ShortVideo.swift DanmakuComposerPolicy.swift PlayerTools.swift": ["PortraitVideoPagerPolicyTest", "DanmakuComposerPolicyTest"],
    "VideoPartSwitchPolicy.swift Transport.swift PlaybackUI.swift EpisodePanel.swift FullscreenTools.swift Network.swift": ["VideoLoadRequestPolicyTest", "PlaybackRequestPolicyTest", "NextContinuationPreheaterTest"],
    "Transport.swift MiniPlayer.swift MiniPlayerPolicy.swift": ["MiniPlayerOverlayShellPolicyTest", "PlayerPipEntryActionTest"],
    "DashPolicy.swift Network.swift Transport.swift PlayerSurface.swift PlaybackUI.swift PortraitChrome.swift FullscreenTools.swift": ["VideoPlaybackUseCaseQualitySwitchTest", "QualitySelectionPolicyTest", "VideoLoadPolicyTest", "PlaybackCooldownManagerTest"],
    "Discussion.swift ReplyThreadPolicy.swift ReplyThreadView.swift VideoCommentPolicy.swift": ["SubReplyDetailPresentationPolicyTest", "SubReplyThreadRowsTest", "SubReplySortPolicyTest"],
    "DanmakuComposerPolicy.swift LandscapeDanmakuComposer.swift PlaybackUI.swift FullscreenTools.swift": ["DanmakuComposerPolicyTest"],
    "PortraitProgressPolicy.swift PortraitChrome.swift ShortVideo.swift": ["PortraitVideoPagerPolicyTest", "ViewPointSegmentBarPolicyTest"],
    "VideoQualityStandby.swift AdaptiveVideoPolicy.swift Transport.swift Recovery.swift": ["VideoPlaybackUseCaseQualitySwitchTest", "AdaptiveDashTrackPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest"],
    "DanmakuComposerPolicy.swift FullscreenTools.swift NativePlaybackPanel.swift": ["DanmakuComposerPolicyTest"],
    "PortraitProgressPolicy.swift PortraitProgressBar.swift ShortVideo.swift": ["PortraitPageSupplementUiTest", "PortraitVideoPagerPolicyTest"],
    "DashPolicy.swift AdaptiveVideoPolicy.swift Transport.swift": ["PlaybackQualityModeTest", "PlaybackDefaultQualityPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest"],
    "Discussion.swift LandscapeCommentsPolicy.swift CommentLayoutPolicy.swift": ["VideoCommentLayoutSwitchUiTest", "CommentScrollMemoryTest"],
    "BpxComposerPolicy.swift BpxComposerPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift Discussion.swift": ["BpxComposerPolicyTest"],
    "CommentAnchor.swift LocatedDiscussion.swift Discussion.swift VideoCommentSearch.swift ReplyThreadPolicy.swift Social.swift MobileCommentPolicy.swift CommentListRPCPolicy.swift Network.swift": ["CommentThreadLocationTest", "CommentTargetRecoveryTest", "SubReplyThreadRowsTest"],
    "SleepTimerPolicy.swift PlaybackUI.swift Transport.swift": ["SleepTimerFadePolicyTest", "PlayerSleepTimerPolicyTest"],
    "PlayerRouteAudioPolicy.swift Recovery.swift Transport.swift": ["BluetoothAudioExperiencePolicyTest"],
    "PlayerCastContinuationPolicy.swift PlayerDLNAProtocolPolicy.swift PlayerDLNADiscovery.swift PlayerDLNAController.swift PlayerDLNAPanel.swift Transport.swift": ["SsdpCastClientTest", "VideoPlayerOverlayCastPolicyTest", "DlnaCastRoutePolicyTest"],
    "CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift": ["DualEngineFilterTest"],
    "Discussion.swift LocatedDiscussion.swift ReplyThreadView.swift VideoCommentPolicy.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift": ["SubReplyDetailPresentationPolicyTest", "SubReplySortPolicyTest"],
    "ChapterPolicy.swift ChapterControls.swift PlayerSurface.swift PlaybackUI.swift SubtitleUI.swift CaptionPlacementPolicy.swift Transport.swift Preferences.swift": ["ViewPointSegmentBarPolicyTest", "VideoPlayerSectionPolicyTest"],
    "CommentHitHistory.swift CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift Discussion.swift CommentExcerpt.swift VideoCommentSearch.swift PlaybackUI.swift App.swift": ["AiReplyFilterTest", "RepeatedReplyDetectorTest", "GoodsReplyFilterTest", "TabletVideoLayoutPolicyTest", "CommentSearchLoaderTest"],
    "Social.swift Discussion.swift": ["VideoCommentViewModelTest", "VideoCommentThreadRecoveryTest"],
    "ShortVideo.swift PortraitChrome.swift PortraitSwitchPolicy.swift PortraitMainPlayerSyncPolicy.swift": ["PortraitMainPlayerSyncPolicyTest", "PortraitPageSupplementUiTest", "PortraitVideoPagerPolicyTest"],
    "ChapterControls.swift FullscreenTools.swift NativePlaybackPanel.swift PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift": ["DanmakuClickCaptureTest", "DanmakuClickPolicyTest", "HotDanmakuPolicyTest", "DanmakuContextMenuPolicyTest"],
    "SystemPicture.swift ChapterControls.swift MiniPlayerPolicy.swift Transport.swift": ["PlayerPipEntryActionTest", "MainActivityPipRenderPolicyTest", "VideoDetailPipPlayerLayerPolicyTest"],
    "AdaptiveVideoPolicy.swift Transport.swift": ["AdaptiveDashTrackPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest"],
    "NativePlaybackPanel.swift FullscreenTools.swift Transport.swift PlayerSurfacePolicy.swift PlaybackUI.swift PlayerTools.swift DanmakuActions.swift": ["FullscreenMenuCustomizationTest", "VideoPlayerOverlayPolicyTest", "DanmakuPoolSheetLayoutPolicyTest", "DanmakuContextMenuPolicyTest", "DanmakuSendDialogLayoutPolicyTest"],
    "ShortVideo.swift PortraitProgressBar.swift PortraitProgressPolicy.swift Transport.swift Danmaku.swift ChapterPolicy.swift": ["PortraitPageSupplementUiTest", "PortraitVideoPagerPolicyTest", "ViewPointSegmentBarPolicyTest", "PbpProgressPolicyTest", "DanmakuSegmentWindowPolicyTest"],
    "Recovery.swift Transport.swift SystemPicture.swift MiniPlayerPolicy.swift PlayerRouteAudioPolicy.swift": ["PlayerLifecyclePlaybackPolicyTest", "BluetoothAudioExperiencePolicyTest", "BackgroundPlaybackPolicyTest", "PlayerPipEntryActionTest"],
    "AdaptiveVideoPolicy.swift DashPolicy.swift Catalog.swift Transport.swift PlaybackUI.swift PortraitChrome.swift PlayerSurface.swift FullscreenTools.swift": ["AdaptiveDashTrackPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest", "PlaybackQualityModeTest", "CdnRegionPolicyTest"],
    "CommentExcerpt.swift VideoCommentSearch.swift VideoCommentSearchPolicy.swift PlaybackUI.swift CommentProjectionPolicy.swift VideoCommentPreviewCache.swift App.swift Discussion.swift": ["VideoCommentViewModelTest", "VideoCommentLoadPolicyTest", "CommentSearchLoaderTest", "CommentSearchWorkGateTest", "TabletVideoLayoutPolicyTest", "AiReplyFilterTest", "RepeatedReplyDetectorTest"],
    "CommentListRPCPolicy.swift MobileCommentPolicy.swift CommentLocationPolicy.swift Network.swift Social.swift VideoCommentPolicy.swift Discussion.swift PortraitComments.swift PlaybackUI.swift": ["CommentGrpcRepositoryTest", "CommentGrpcPaginationPolicyTest", "MobileCommentPaginationTest", "CommentFirstPageRecoveryTest", "CommentReadAccessPolicyTest", "CommentReadRouteMemoTest", "CommentPagingSessionTest", "SubReplySortPolicyTest"],
    "Transport.swift PlayerSurface.swift PortraitChrome.swift PlaybackUI.swift FullscreenTools.swift AdaptiveVideoPolicy.swift": ["PlaybackQualityModeTest", "AdaptiveDashTrackPolicyTest"],
    "CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift Discussion.swift": ["AiReplyFilterTest", "RepeatedReplyDetectorTest", "GoodsReplyFilterTest"],
    "AdaptiveVideoPolicy.swift DashPolicy.swift PlaybackNetworkSpeedPolicy.swift Transport.swift Account.swift Preferences.swift": ["AdaptiveDashTrackPolicyTest", "VideoPlaybackUseCaseAdaptiveSourceTest"],
    "PlayerSurface.swift PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift": ["FullscreenMenuCustomizationTest"],
    "BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift PluginSettings.swift": ["BpxComposerPolicyTest"],
    "BpxLocalTrackSettings.swift BpxLifecycleHost.swift BpxLocalTrackPolicy.swift BpxRowMenu.swift BpxMenuPolicy.swift": ["BpxLifecycleTest", "BpxV2CorePolicyTest"],
    "VideoBookmarkPolicy.swift VideoBookmarkStore.swift VideoBookmarkSyncPolicy.swift VideoBookmarkSync.swift VideoBookmarkSheet.swift PlaybackUI.swift PluginSettings.swift BpxImageRow.swift": ["BpxV2CorePolicyTest", "BpxQuickJsEngineTest"],
    "BpxLocalTrackSettings.swift BpxUpdatePolicy.swift": ["BpxV2CorePolicyTest", "BpxCompatibilityTest"],
    "BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxLifecycleHost.swift BpxStorage.swift ScriptModule.swift App.swift": ["BpxLifecycleTest", "BpxV2CorePolicyTest"],
    "BpxStoragePolicy.swift BpxStorage.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxDetailPanel.swift ScriptModule.swift Transport.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "BpxRowMenu.swift BpxMenuPolicy.swift BpxDetailPanel.swift Design.swift PlaybackUI.swift RelatedVideoCard.swift Discussion.swift VideoCommentSearch.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "BpxImagePolicy.swift BpxImageRow.swift BpxDocumentPolicy.swift BpxDetailPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift": ["BpxV2CorePolicyTest"],
    "BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxMenuPolicy.swift BpxDetailPanel.swift ScriptModule.swift PlaybackUI.swift": ["BpxLifecycleTest", "BpxV2CorePolicyTest"],
    "BpxSheetFormPolicy.swift BpxSheetForm.swift BpxDocumentPolicy.swift BpxDetailPanel.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "BpxDocumentPolicy.swift BpxDetailPanel.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "BpxManagedSummary.swift BpxDocumentPolicy.swift BpxDetailPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift CompanionModel.swift CompanionStreamPolicy.swift PluginSettings.swift VideoCompanion.swift": ["BpxManagedAiAndLogRedactionTest"],
    "BpxDocumentPolicy.swift BpxDetailPanel.swift BpxCallbackPolicy.swift ScriptModule.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxDocumentPolicy.swift BpxDetailPanel.swift ScriptModule.swift PlaybackUI.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "LiveProtocol.swift LiveBulletDisplay.swift PlaybackUI.swift LiveChat.swift Preferences.swift DanmakuColorPolicy.swift": ["LiveDanmakuSettingsPolicyTest", "LiveDanmakuRenderPolicyTest"],
    "BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift Transport.swift": ["BpxCompatibilityTest", "BpxV2CorePolicyTest", "BpxPlayerTrackMergePolicyTest"],
    "MiniFullscreenRotationPolicy.swift Transport.swift PlaybackUI.swift ChapterControls.swift": ["VideoDetailFullscreenOrientationPolicyTest", "VideoDetailLayoutModePolicyTest", "PlayerRotationSensitivityTest"],
    "FullscreenTools.swift ChapterPolicy.swift": ["VideoPlayerSectionPolicyTest", "VideoProgressScrubbingPolicyTest"],
    "CompanionChatPolicy.swift CompanionModel.swift VideoCompanion.swift": ["AiSessionGuardTest", "VideoFreeAiChatPolicyTest"],
    "LiveProtocol.swift LiveChat.swift PlaybackUI.swift ChapterControls.swift PlayerTools.swift DanmakuRenderView.swift LiveBulletDisplay.swift": ["LiveRealtimeMessagePolicyTest", "LiveDanmakuRenderPolicyTest", "DanmakuAdaptiveContrastPolicyTest"],
    "PlayerCastContinuationPolicy.swift Transport.swift": ["VideoPlayerOverlayCastPolicyTest"],
    "CompanionModel.swift CompanionStreamPolicy.swift VideoCompanion.swift": ["SettingsAssistantProtocolTest", "VideoFreeAiChatPolicyTest"],
    "CompanionSkillPolicy.swift CompanionSkillSettings.swift CompanionChatPolicy.swift VideoCompanion.swift": ["AiSkillAndCapabilitiesTest", "VideoFreeAiChatPolicyTest"],
    "CompanionModelPolicy.swift CompanionModel.swift CompanionImage.swift VideoCompanion.swift": ["AiModelEndpointAndImportTest", "VideoFreeAiChatPolicyTest"],
    "VideoCompanion.swift PlaybackUI.swift CompanionChatPolicy.swift CompanionModel.swift VideoNoteSheet.swift": ["VideoFreeAiChatPolicyTest", "AiSummaryNoteDraftPolicyTest", "VideoNoteEditorStatePolicyTest"],
    "CompanionModelPolicy.swift CompanionModel.swift CompanionChatPolicy.swift PluginSettings.swift": ["AiModelEndpointAndImportTest", "AiModelNativeSpecTest", "AiSessionGuardTest", "AiToolProtocolAndGateTest", "AiReasoningAndIntelligentUiTest", "VideoFreeAiChatPolicyTest"],
    "VideoNoteEditor.swift FrameNotePolicy.swift Library.swift PlaybackUI.swift VideoNoteSheet.swift": ["VideoNoteEditorStatePolicyTest", "AiSummaryNoteDraftPolicyTest", "VideoNoteTimestampRoundTripTest", "VideoFreeAiChatPolicyTest"],
    "Danmaku.swift Transport.swift DanmakuRenderView.swift": ["DanmakuPlaybackSyncPolicyTest", "DanmakuSyncPolicyTest"],
    "PlaybackUI.swift AudioBar.swift Library.swift Transport.swift Audio.swift PlaybackSessionPolicy.swift": ["LyricsParserTest", "LyricsTimelinePolicyTest", "LyricsHighlightPolicyTest", "LyricPlaybackClockTest", "AudioNowPlayingVisibilityPolicyTest"],
    "DanmakuColorPolicy.swift Preferences.swift PlayerTools.swift ShortVideo.swift DanmakuRenderView.swift PlaybackUI.swift": ["DanmakuAdaptiveContrastPolicyTest", "TextDrawItemStrokeColorTest", "DanmakuSettingsMappingPolicyTest"],
    "AudioBarPolicy.swift AudioBar.swift Account.swift Activity.swift Reading.swift Inbox.swift Discussion.swift Explore.swift Audio.swift": ["AudioNowPlayingVisibilityPolicyTest", "AudioNowPlayingBarMotionPolicyTest", "BottomBarScrollHidePolicyTest"],
    "CachePolicy.swift CacheTransfer.swift Library.swift Transport.swift": ["PlaybackHttpDataSourcePolicyTest", "PlaybackMediaCacheRepairTest"],
    "DashPolicy.swift Transport.swift Account.swift ShortVideo.swift Preferences.swift": ["PlaybackDefaultQualityPolicyTest", "PlaybackSettingsSelectionPolicyTest", "PlaybackLoaderTest"],
    "PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift ShortVideo.swift PlaybackUI.swift": ["PlaylistManagerShufflePolicyTest", "PortraitVideoPagerPolicyTest", "PortraitMainPlayerSyncPolicyTest", "PortraitPlaybackAdvancePolicyTest", "PlaybackCompletionPolicyTest"],
    "DashPolicy.swift PlaybackSessionPolicy.swift Network.swift Transport.swift FullscreenTools.swift PlayerSurface.swift PortraitChrome.swift PlaybackUI.swift": ["VideoLoadPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest", "NextContinuationPreheaterTest", "PlaybackTransitionPolicyTest", "PlayInOrderNextPolicyTest"],
    "MiniFullscreenRotationPolicy.swift PlaybackUI.swift ChapterControls.swift Transport.swift Preferences.swift": ["PlayerRotationSensitivityTest", "VideoDetailLayoutModePolicyTest", "VideoDetailFullscreenOrientationPolicyTest"],
    "Recovery.swift Transport.swift Audio.swift PlaybackInformation.swift MiniPlayer.swift Preferences.swift": ["BackgroundPlaybackPolicyTest", "BackgroundAudioPolicyTest"],
    "PlayerSurfacePolicy.swift PlaybackSeekPolicy.swift Transport.swift": ["FullscreenPlaybackPositionPolicyTest", "VideoPlaybackUserSeekPolicyTest", "PlaybackSeekControllerTest"],
    "PortraitSwitchPolicy.swift Transport.swift ShortVideo.swift": ["MiniPlayerMediaControlPolicyTest", "MediaQueueSyncPolicyTest", "BluetoothAudioExperiencePolicyTest", "PortraitVideoPagerPolicyTest", "PortraitMainPlayerSyncPolicyTest", "PortraitCollectionPolicyTest"],
    "DashPolicy.swift PlaybackSessionPolicy.swift Account.swift Preferences.swift ShortVideo.swift Transport.swift PlaybackIssuePolicy.swift": ["PlaybackQualityModeTest", "PlaybackDefaultQualityPolicyTest", "VideoPlaybackUseCaseQualitySwitchTest", "VideoLoadRequestPolicyTest", "PlaybackSettingsSelectionPolicyTest", "NextContinuationPreheaterTest", "SelectionUtilsTest"],
    "MiniPlayerPolicy.swift SystemPicture.swift Transport.swift ChapterControls.swift PlaybackUI.swift": ["BackgroundPlaybackPolicyTest", "PlayerPipEntryActionTest", "VideoDetailPipParamsPolicyTest"],
    "ChapterPolicy.swift ChapterControls.swift Transport.swift FullscreenTools.swift PlaybackUI.swift ShortVideo.swift Preferences.swift": ["VideoPlayerSectionPolicyTest", "LongPressSpeedHintClosePolicyTest", "LongPressSpeedHintSettingsPolicyTest"],
    "PortraitMainPlayerSyncPolicy.swift PortraitSwitchPolicy.swift PlaybackUI.swift ShortVideo.swift Transport.swift": ["PortraitVideoPagerPolicyTest", "PortraitMainPlayerSyncPolicyTest", "PortraitProgressSyncPolicyTest", "PlaylistManagerShufflePolicyTest", "PlaybackCompletionPolicyTest", "PortraitPlaybackAdvancePolicyTest"],
    "DashPolicy.swift PlaybackIssuePolicy.swift PlaybackIssueNotice.swift Transport.swift": ["VideoLoadRequestPolicyTest", "QualityManagerDeviceCapabilityTest", "BangumiPlayUrlResponseParsingTest", "PlaybackQualityDiscoveryTest"],
    "ChapterPolicy.swift ChapterControls.swift Transport.swift Preferences.swift Account.swift": ["LongPressSpeedHintSettingsPolicyTest", "VideoPlayerSectionPolicyTest", "VideoGestureFeedbackPolicyTest", "TwoFingerSpeedGesturePolicyTest", "PlayerSettingsStoreParityTest", "PlaybackSpeedPreferencePolicyTest", "ContentDisplayPreferencesTest"],
    "PlaybackIssuePolicy.swift PlaybackIssueNotice.swift PlaybackUI.swift Transport.swift ChapterControls.swift Preferences.swift": ["QualitySwitchFailureDialogStructureTest", "VideoLoadRequestPolicyTest", "PlaybackSettingsSelectionPolicyTest"],
    "PortraitSwitchPolicy.swift ShortVideo.swift Transport.swift": ["PortraitVideoPagerPolicyTest", "PortraitPlaybackAdvancePolicyTest", "PortraitCollectionPolicyTest", "PortraitPagerSwitchPolicyTest"],
    "DashPolicy.swift Models.swift Transport.swift PlayerSurface.swift PlaybackUI.swift PortraitChrome.swift FullscreenTools.swift": ["VideoPlaybackUseCaseQualitySwitchTest", "QualitySelectionPolicyTest"],
    "RemotePlaybackPolicy.swift PlayerRouteAudioPolicy.swift Transport.swift": ["BluetoothAudioExperiencePolicyTest"],
    "MiniPlayer.swift MiniPlayerPolicy.swift": ["MiniPlayerOverlayPositionPolicyTest", "MiniPlayerOverlayLayoutPolicyTest"],
    "SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift": ["SponsorBlockPluginPolicyTest", "SponsorBlockPlaybackSessionTest"],
    "SponsorBlockPolicy.swift SponsorFeedPolicy.swift SponsorFeedBadge.swift SponsorBlockSettings.swift Transport.swift": ["SponsorBlockPluginPolicyTest", "SponsorFeedBadgePolicyTest"],
    "SponsorBlockPolicy.swift SponsorBlockSettings.swift ChapterControls.swift PlayerSurface.swift Transport.swift": ["SponsorBlockPluginPolicyTest"],
    "SponsorBlockPolicy.swift SponsorInsightPolicy.swift SponsorInsightView.swift SponsorDaily.swift SponsorBlockSettings.swift Library.swift App.swift": ["SponsorBlockPluginPolicyTest"],
    "SponsorInsightPolicy.swift SponsorInsightView.swift SponsorBlockSettings.swift Library.swift Transport.swift": ["SponsorBlockPluginPolicyTest"],
    "PlaybackSeekPolicy.swift Transport.swift ChapterControls.swift": ["PlaybackTransitionPolicyTest", "PlaybackFirstFrameTrackerTest", "PlaybackSeekControllerTest"],
    "DanmakuPackPolicy.swift DanmakuPackView.swift Transport.swift BpxPlayerTrackPolicy.swift": ["BpxPlayerTrackMergePolicyTest"],
    "BpxFormPolicy.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift": ["BpxV2CorePolicyTest", "BpxCompatibilityTest"],
    "BpxLocalTrackPolicy.swift BpxControlPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift PluginSettings.swift Transport.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest", "BpxCompatibilityTest"],
    "BpxControlPolicy.swift PluginSettings.swift ChapterControls.swift Transport.swift Preferences.swift": ["BpxV2CorePolicyTest", "BpxLifecycleTest"],
    "Transport.swift SponsorLibraryPolicy.swift PlaybackSessionPolicy.swift": ["PluginPollingPolicyTest", "PlaybackPostLoadPlanPolicyTest"],
    "PlayerSurfacePolicy.swift ChapterControls.swift Transport.swift": ["FullscreenPlaybackPositionPolicyTest"],
    "VideoQueuePolicy.swift Transport.swift PlayerDrawer.swift PlayerSurface.swift PlaybackUI.swift": ["FullscreenRelatedVisibilityPolicyTest", "PlaylistUiStatePolicyTest", "ExternalPlaylistSyncPolicyTest"],
    "VideoQueuePolicy.swift Preferences.swift ChapterControls.swift PlaybackUI.swift PlayerSurface.swift PlayerDrawer.swift": ["DetailRelatedVisibilityTest", "FullscreenRelatedVisibilityPolicyTest", "TabletVideoLayoutPolicyTest"],
    "LargeScreenDetailPolicy.swift PlayerViewport.swift PlaybackUI.swift": ["LargeScreenVideoLayoutPolicyTest", "TabletPortraitFullscreenStructureTest"],
    "MiniFullscreenRotationPolicy.swift PlaybackUI.swift ChapterControls.swift Transport.swift": ["ContinuousPlayerTransitionPolicyTest", "VideoDetailBackPolicyTest", "FullscreenPlayerOverlayPolicyTest"],
    "RelatedVideoCardPolicy.swift RelatedVideoCard.swift Library.swift PlaybackUI.swift PortraitEngagement.swift UPPreview.swift": ["RelatedVideoItemPolicyTest", "VideoInteractionStatusCacheTest", "PlaybackPostLoadPlanPolicyTest"],
    "EpisodeGuide.swift EpisodePanel.swift PortraitChrome.swift PlayerSurface.swift Transport.swift": ["OnlineCountPollingTest", "PlaybackPostLoadPlanPolicyTest"],
    "PlaybackSessionPolicy.swift PlaybackUI.swift Transport.swift": ["PlaybackPostLoadPlanPolicyTest", "PluginPollingPolicyTest"],
    "SponsorSocialPolicy.swift SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Danmaku.swift Transport.swift": ["LocalSponsorDetectorTest", "DanmakuContextMenuPolicyTest", "DanmakuRepositoryPolicyTest"],
    "SponsorSocialPolicy.swift SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift": ["LocalSponsorDetectorTest", "SponsorBlockPlaybackSessionTest"],
    "SponsorInferencePolicy.swift SponsorBlockPolicy.swift SponsorBlockSettings.swift Transport.swift": ["LocalSponsorDetectorTest", "SponsorBlockPlaybackSessionTest"],
    "SponsorInferencePolicy.swift SponsorBlockPolicy.swift OfflineSponsorPolicy.swift SponsorLibraryPolicy.swift SponsorBlockSettings.swift Transport.swift PlayerTools.swift": ["LocalSponsorDetectorTest", "SponsorBlockPlaybackSessionTest", "LocalSponsorStoreTest"],
    "SponsorLibraryPolicy.swift SponsorBlockSettings.swift Transport.swift": ["LocalSponsorDetectorTest", "PlayerSponsorSegmentsPanelTest", "SponsorBlockPlaybackSessionTest", "LocalSponsorStoreTest"],
    "SponsorLibraryPolicy.swift SponsorBlockSettings.swift": ["SponsorBlockPlaybackSessionTest", "VideoPlaybackViewModelSponsorBlockPolicyTest", "SponsorContributionDraftMemoryTest"],
    "SponsorLibraryPolicy.swift Transport.swift": ["PluginPollingPolicyTest", "SponsorBlockPlaybackSessionTest", "SponsorBlockPluginPolicyTest", "VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "ChapterPolicy.swift PlayerSurfacePolicy.swift PlayerSurface.swift FullscreenTools.swift Transport.swift ChapterControls.swift ShortVideo.swift": ["PlaybackOrderDisplayPolicyTest", "PlaybackOrderSelectionSheetPolicyTest", "PlaybackCompletionBehaviorSyncPolicyTest", "PlaybackCompletionPolicyTest", "PortraitPlaybackAdvancePolicyTest"],
    "VideoPartOrderPolicy.swift Transport.swift NextWatchPolicy.swift EpisodeGuide.swift EpisodePanel.swift PlaybackUI.swift FullscreenTools.swift": ["NextWatchSuggestionTest", "PlayInOrderNextPolicyTest"],
    "SponsorPreviewPolicy.swift SponsorBlockSettings.swift Transport.swift": ["SponsorContributionDraftMemoryTest", "SponsorBlockPlaybackSessionTest"],
    "PlaybackIssuePolicy.swift PlaybackIssueNotice.swift PlaybackInformation.swift ChapterControls.swift Preferences.swift Transport.swift PlaybackUI.swift ShortVideo.swift": ["PlaybackUserActionTrackerTest", "VideoPlayerOverlayPolicyTest"],
    "PlaybackReleasePolicy.swift PlaybackRelease.swift App.swift Library.swift Transport.swift CardPosters.swift PlaybackUI.swift": ["PlaybackReleaseSchedulerPolicyTest"],
    "PlaybackSeekPolicy.swift PlayerSurface.swift Transport.swift ChapterControls.swift ShortVideo.swift PlaybackUI.swift": ["PlaybackSeekControllerTest"],
    "PortraitDetailPolicy.swift PortraitDetailSheet.swift PortraitSwitchPolicy.swift PortraitChrome.swift ShortVideo.swift": ["PortraitDetailVideoListPolicyTest", "PortraitCollectionPolicyTest", "PortraitCollectionContextPolicyTest"],
    "PlayerSurfacePolicy.swift PlayerSurface.swift": ["VideoPlayerOverlayChromeModePolicyTest", "TopControlBarLayoutPolicyTest", "OnlineCountPollingTest"],
    "CaptionClockPolicy.swift CaptionPlaybackClock.swift SubtitleUI.swift SubtitlePolicy.swift Transport.swift ChapterControls.swift": ["PlaybackPositionTimelineTest", "SubtitlePositionTimelineTest"],
    "VideoTripleHoldPolicy.swift VideoTripleSheet.swift PlaybackUI.swift PortraitEngagement.swift": ["VideoTriplePressStateTest", "TriplePressHapticPolicyTest", "VideoTriplePressPolicyTest"],
    "InlineCommentRefreshPolicy.swift Discussion.swift PlaybackUI.swift": ["PortraitDetailPresentationPolicyTest", "VideoDetailInlineScrollRecoveryTest", "VideoDetailReturnLoadBudgetPolicyTest", "AdaptivePullToRefreshPolicyTest"],
    "PlaybackLifetimePolicy.swift MiniPlayer.swift MiniPlayerPolicy.swift PlaybackUI.swift Transport.swift": ["PlaybackLifecycleCoordinatorTest", "PlayerLifecyclePlaybackPolicyTest"],
    "Recovery.swift PlaybackCDNDiagnostics.swift Transport.swift PlaybackInformation.swift": ["CdnRangeRequestTest", "CdnRegionPolicyTest", "PlaybackNetworkDiagnosticsTest"],
    "VideoCommentHeaderPolicy.swift VideoCommentVote.swift VideoCommentPolicy.swift Discussion.swift CommentActionView.swift Social.swift Network.swift PortraitComments.swift": ["DynamicVoteModelsTest"],
    "ChapterPolicy.swift ChapterControls.swift FullscreenTools.swift": ["GlassGestureLevelHapticPolicyTest", "Md3GestureLevelHapticPolicyTest", "VideoGestureFeedbackPolicyTest"],
    "AudioBarPolicy.swift AudioBar.swift App.swift MiniPlayer.swift Preferences.swift Library.swift Transport.swift PlaybackUI.swift": ["AudioBarReturnPolicyTest", "AudioNowPlayingVisibilityPolicyTest"],
    "ReplySharePolicy.swift ReplyShareImage.swift Social.swift Discussion.swift PlaybackUI.swift": ["ReplyComponentsPolicyTest", "ContentSharePolicyTest", "ReplyMenuConsistencyTest"],
    "VideoCommentSearchPolicy.swift VideoCommentSearch.swift Social.swift Discussion.swift PlaybackUI.swift PortraitComments.swift LandscapeComments.swift": ["CommentSearchLoaderTest", "CommentSearchWorkGateTest"],
    "PlaybackResumeNoticePolicy.swift PlaybackResumeFeedback.swift Transport.swift PlaybackUI.swift Account.swift Preferences.swift": ["PlaybackResumeNoticePolicyTest"],
    "TabletContentPolicy.swift TabletContentPane.swift PlaybackUI.swift": ["TabletSecondaryPanePolicyTest", "SpaceVideoPagingSourceTest", "SpaceLoadPolicyTest"],
    "CaptionPlacementPolicy.swift SubtitleUI.swift ChapterControls.swift FullscreenTools.swift PlayerViewport.swift ShortVideo.swift Preferences.swift": ["BiliSubtitlePolicyTest", "VideoPlayerSectionPolicyTest", "PortraitSubtitleOverlayPolicyTest"],
    "NextWatchPolicy.swift VideoQueuePolicy.swift Transport.swift PlaybackUI.swift PlayerSurface.swift": ["NextWatchSuggestionTest", "EndScreenNextPromptPolicyTest", "NextWatchPollDelayPolicyTest"],
    "DanmakuPackPolicy.swift DanmakuPackView.swift Danmaku.swift PlayerTools.swift Transport.swift CacheExport.swift": ["CommunityDanmakuPackPolicyTest"],
    "AdvancedDanmakuPolicy.swift PlaybackUI.swift ShortVideo.swift Reading.swift": ["BasScriptParserTest"],
    "LargeScreenDetailPolicy.swift PlaybackUI.swift ChapterControls.swift Preferences.swift": ["LargeScreenVideoLayoutPolicyTest", "TabletVideoLayoutPolicyTest", "TabletSecondaryPanePolicyTest"],
    "HotDanmakuBar.swift HotDanmakuPolicy.swift HotDanmakuCountView.swift PlaybackUI.swift": ["HotDanmakuPolicyTest", "AnimatedCountTextUiTest"],
    "ListenOrderPolicy.swift ListenOrderControls.swift PlaybackUI.swift Library.swift Transport.swift Account.swift Preferences.swift": ["PlaylistManagerShufflePolicyTest", "MusicPlayerVisualPolicyTest", "PlaybackCompletionPolicyTest"],
    "ListenQueuePolicy.swift ListenQueueSection.swift PlaybackUI.swift Library.swift Transport.swift Design.swift": ["ListenVideoLibraryPolicyTest", "ListenVideoLayoutPolicyTest"],
    "DanmakuRenderPolicy.swift DanmakuRenderView.swift AdvancedDanmakuView.swift": ["SpecialDanmakuThermalPolicyTest", "DeviceThermalBudgetPolicyTest"],
    "AdvancedDanmakuPolicy.swift Models.swift": ["BasScriptParserTest", "BasLexerTest"],
    "AdvancedDanmakuPolicy.swift Models.swift Network.swift PortraitMainPlayerSyncPolicy.swift PlaybackUI.swift ShortVideo.swift": ["BasScriptParserTest", "PortraitMainPlayerSyncPolicyTest"],
    "PortraitChrome.swift PlayerTools.swift DanmakuComposerPolicy.swift": ["DanmakuComposerPolicyTest"],
    "BluetoothCalibratorPolicy.swift BluetoothCalibrator.swift PlaybackInformation.swift": ["BluetoothAudioExperiencePolicyTest"],
    "PlayerRouteAudioPolicy.swift PlaybackInformation.swift Transport.swift Preferences.swift": ["BluetoothAudioExperiencePolicyTest"],
    "VideoConversationPolicy.swift Network.swift Social.swift Discussion.swift": ["CommentGrpcRepositoryTest", "CommentGrpcPaginationPolicyTest", "VideoCommentThreadRecoveryTest", "SubReplyDetailPresentationPolicyTest"],
    "OfflineSpecialDanmaku.swift SpecialDanmakuPolicy.swift SpecialDanmakuSource.swift CachePolicy.swift CacheTransfer.swift Network.swift Danmaku.swift Transport.swift": ["SpecialDanmakuIndexReaderTest", "SpecialDanmakuWindowTest", "DanmakuRepositoryPolicyTest"],
    "PortraitMainPlayerSyncPolicy.swift Transport.swift ShortVideo.swift PlaybackUI.swift": ["PortraitDetailPresentationPolicyTest", "PortraitMainPlayerSyncPolicyTest"],
    "SpecialDanmakuPolicy.swift SpecialDanmakuSource.swift Danmaku.swift Transport.swift": ["SpecialDanmakuIndexReaderTest", "SpecialDanmakuWindowTest"],
    "EpisodeSheetPolicy.swift EpisodeGuide.swift EpisodePanel.swift PlaybackUI.swift Network.swift": ["EpisodeSheetLayoutPolicyTest", "PlayerEpisodeMenuPolicyTest", "PlayerEpisodeMenuUiTest"],
    "DanmakuComposerPolicy.swift LandscapeDanmakuComposer.swift PlayerTools.swift PlayerSurface.swift PlaybackUI.swift": ["DanmakuComposerPolicyTest", "DanmakuComposerUiRegressionTest"],
    "BpxPlayerTrackPolicy.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift PluginSettings.swift Transport.swift SubtitleUI.swift CaptionSessionPolicy.swift PlaybackUI.swift PortraitChrome.swift Danmaku.swift": ["BpxPlayerTrackMergePolicyTest", "BpxV2CorePolicyTest", "BpxCompatibilityTest"],
    "PortraitMainPlayerSyncPolicy.swift ShortVideo.swift PlayerSurface.swift PlaybackUI.swift": ["PortraitMainPlayerSyncPolicyTest", "PortraitProgressSyncPolicyTest", "PortraitSeekUiSyncPolicyTest"],
    "DanmakuColorPolicy.swift DanmakuColorView.swift Danmaku.swift Watch.swift PlaybackUI.swift PlayerTools.swift Transport.swift Preferences.swift DanmakuRenderView.swift": ["DanmakuTypeFilterPolicyTest", "DanmakuViewportPolicyTest", "DanmakuComposerPolicyTest", "DanmakuProtoPolicyTest"],
    "RelatedVideoCardPolicy.swift RelatedVideoCard.swift PlaybackUI.swift": ["RelatedVideoActionPolicyTest", "RelatedVideoCardLayoutPolicyTest", "RelatedVideoItemPolicyTest"],
    "DetailBackPolicy.swift PlaybackUI.swift ChapterControls.swift PlayerSurface.swift LandscapeComments.swift Transport.swift Preferences.swift": ["VideoDetailBackPolicyTest"],
    "CommentActionPolicy.swift CommentActionView.swift Network.swift Social.swift Discussion.swift PlaybackUI.swift": ["CommentTranslationPolicyTest", "MentionSearchResponseParsingTest"],
    "VideoSummaryPolicy.swift PlayerTools.swift Network.swift VideoNoteSheet.swift PlaybackUI.swift": ["AiSummaryFetchPolicyTest", "AiSummaryNoteDraftPolicyTest", "AiSummaryTimestampLayoutPolicyTest", "AiSummaryRetryPolicyTest", "AiSummaryUiPolicyTest"],
    "MiniFullscreenRotationPolicy.swift MiniPlayer.swift ChapterControls.swift Transport.swift": ["FullscreenPlayerOverlayPolicyTest"],
    "PlaybackNetworkSpeedPolicy.swift PlayerLoadingIndicator.swift ShortVideo.swift PlaybackUI.swift ChapterControls.swift": ["PlaybackNetworkSpeedFormatPolicyTest"],
    "PortraitPagerLockPolicy.swift ShortVideo.swift": ["PortraitPagerSwitchPolicyTest"],
    "ReplyThreadPolicy.swift ReplyThreadView.swift Discussion.swift Social.swift CommentBlockSettings.swift Preferences.swift": ["SubReplyThreadRowsTest", "VideoCommentCountPolicyTest", "SubReplySheetPolicyTest"],
    "PlayerDLNAMonitorPolicy.swift PlayerDLNAController.swift PlayerCastRelayPolicy.swift Transport.swift": ["SsdpCastClientTest", "LocalProxyServerPolicyTest", "VideoPlayerOverlayCastPolicyTest"],
    "FrameNotePolicy.swift FrameNoteSession.swift FrameAnnotation.swift PlayerFrameOCRView.swift PlayerFramePostcardView.swift VideoNoteSheet.swift": ["VideoPostcardPolicyTest", "VideoNoteContentCodecTest", "VideoNoteEditorStatePolicyTest", "VideoNoteVisibilityPolicyTest"],
    "VideoCommentPolicy.swift Discussion.swift Social.swift PlaybackUI.swift PortraitComments.swift CommentBlockSettings.swift Preferences.swift": ["VideoCommentBackToTopPolicyTest", "VideoCommentCountPolicyTest", "SubReplySortPolicyTest", "CommentPaginationPolicyTest"],
    "PortraitCommentPolicy.swift PortraitChrome.swift PortraitSwitchPolicy.swift ShortVideo.swift": ["PortraitCommentPresentationPolicyTest"],
    "UPPreviewPolicy.swift UPPreview.swift": ["UpPreviewSheetPolicyTest", "UpPreviewPredictiveBackUiTest"],
    "VideoHDRPolicy.swift PlayerHDRHost.swift ChapterControls.swift": ["VideoHdrPresentationPolicyTest"],
    "HotDanmakuPolicy.swift HotDanmakuBar.swift": ["HotDanmakuPolicyTest"],
    "FramePostcardPolicy.swift PlayerFramePostcardView.swift": ["VideoPostcardPolicyTest"],
    "FrameOCRPolicy.swift PlayerFrameOCRView.swift": ["VideoFrameOcrPolicyTest"],
    "FrameAnnotationPolicy.swift FrameAnnotation.swift PlayerSurface.swift PlaybackUI.swift": ["VideoFrameAnnotationPolicyTest", "VideoScreenshotUtilsTest"],
    "Transport.swift PlaybackUI.swift PlayerTools.swift Preferences.swift Danmaku.swift Network.swift": ["CommandDanmakuActionTouchUiRegressionTest", "CommandDanmakuVisibilityUiRegressionTest"],
    "CommandDanmakuPolicy.swift CommandDanmakuView.swift": ["CommandDanmakuPolicyTest", "CommandDanmakuOverlayPolicyTest", "CommandDanmakuOverlayStateTest"],
    "DetailMusicPolicy.swift DetailMusic.swift ContinuationPolicy.swift PlaybackUI.swift Account.swift": ["VideoInfoDisplayPolicyTest", "BgmDetailPolicyTest"],
    "PlaybackUI.swift PlayerTools.swift Preferences.swift AdvancedDanmakuView.swift": ["DanmakuSettingsMappingPolicyTest", "DanmakuSettingsPanelPolicyTest"],
    "InlinePresentationPolicy.swift PlaybackUI.swift PlayerSurface.swift ChapterControls.swift Transport.swift Preferences.swift": ["PortraitDetailPresentationPolicyTest", "LargeScreenVideoLayoutPolicyTest", "TabletVideoLayoutPolicyTest", "VideoDetailInlineCollapseStateTest", "VideoDetailInlineCollapseMotionTest", "PlayerCollapseAutoPausePolicyTest"],
    "PlayerDLNAProtocolPolicy.swift PlayerDLNAController.swift PlayerDLNAPanel.swift": ["VideoPlayerOverlayCastPolicyTest"],
    "GoogleCastPolicy.swift PlayerGoogleCast.swift": ["CastOptionsProviderPolicyTest", "GoogleCastMediaLoaderTest", "GoogleCastRoutePolicyTest", "Media3CastPlaybackPolicyTest", "GoogleCastPluginTest"],
    "PortraitPreloadPolicy.swift PortraitWarmPlayer.swift": ["PortraitPrefetchWindowExecutorTest", "PortraitVideoLoadPolicyTest", "PortraitPagerSwitchPolicyTest"],
    "PortraitComments.swift PortraitCommentPolicy.swift": ["PortraitCommentPresentationPolicyTest", "PortraitCommentReplyRoutingPolicyTest"],
    "PortraitEngagement.swift": ["PortraitVideoEngagementSessionTest"],
    "PortraitProgressBar.swift PortraitProgressPolicy.swift": ["PortraitProgressBarLayoutPolicyTest", "PortraitProgressSyncPolicyTest", "PortraitSeekUiSyncPolicyTest", "VideoProgressScrubbingPolicyTest", "SeekPreviewBubblePolicyTest", "SeekTickHapticPolicyTest"],
    "PlayerTelevisionRemotePolicy.swift": ["LiveUpdatePolicyTest"],
    "PlayerCastContinuationPolicy.swift": ["VideoPlayerOverlayCastPolicyTest"],
    "PlayerCastRelayPolicy.swift PlayerCastRelay.swift": ["LocalDashManifestBuilderTest", "LocalProxyServerPolicyTest"],
    "PlayerCastRoutePolicy.swift": ["VideoCastPolicyTest", "VideoPlayerOverlayCastPolicyTest"],
    "PlayerDLNAProtocolPolicy.swift": ["SsdpCastClientTest", "SsdpDiscoveryPolicyTest", "SsdpLocalNetworkPolicyTest", "SsdpDevicePresentationPolicyTest", "DlnaCastRoutePolicyTest"],
    "PlayerEnhancementPolicy.swift": ["VideoEnhancementSessionPolicyTest", "VideoEnhancementConfigLoadGuardTest", "Anime4KThermalPolicyTest", "Anime4KOutputPolicyTest", "Anime4KFirstFrameFallbackPolicyTest", "Anime4KDisplayPolicyTest", "DeviceThermalBudgetPolicyTest"],
    "Mail.swift Inbox.swift": ["MessageShareGrpcRepositoryTest", "ContentSharePolicyTest"],
    "DynamicEditPolicy.swift": ["ContentSharePolicyTest", "DynamicApiContractTest"],
    "Preferences.swift SettingsTools.swift": ["VideoDetailHeaderSettingsTest"],
    "CacheExport.swift CacheExportPolicy.swift Transport.swift PlaybackUI.swift Catalog.swift DashPolicy.swift Models.swift": ["VideoClipStudioPolicyTest"],
    "CacheExportPolicy.swift CacheExport.swift": ["VideoClipStudioPolicyTest"],
    "Projection.swift ProjectionPanel.swift": ["VideoPlayerOverlayCastPolicyTest"],
    "ContinuationPolicy.swift Network.swift PlaybackUI.swift": ["SpaceAggregateRequestPolicyTest", "CollectionSubscriptionPolicyTest"],
    "ChapterPolicy.swift ChapterControls.swift PlaybackUI.swift ShortVideo.swift FullscreenTools.swift Transport.swift": ["SpeedSelectionMenuOptionsTest", "SoftwareDecodeOverloadBannerPolicyTest"],
    "ContinuationPolicy.swift EpisodeGuide.swift PlaybackUI.swift CardPosters.swift": ["UserAvatarCornerMarkTest", "UpBadgeNamePolicyTest", "UserVipBadgePolicyTest", "OfficialVerifyBadgePolicyTest"],
    "PlayerSurfacePolicy.swift PlaybackUI.swift Transport.swift DanmakuActions.swift": ["DanmakuPoolSheetLayoutPolicyTest", "DanmakuClickPolicyTest", "DanmakuCloudRuleSyncPolicyTest", "DanmakuReportParityPolicyTest"],
    "Watch.swift PlayerTools.swift ShelfBrowser.swift": ["BasDanmakuFilterPolicyTest"],
    "PlayerSurface.swift ChapterControls.swift ChapterPolicy.swift PlayerDrawer.swift PlaybackUI.swift": ["VideoProgressBarPolicyTest", "VideoProgressBarLayoutPolicyTest"],
    "SubtitlePolicy.swift SubtitleUI.swift Preferences.swift": ["SubtitleWordTimingTest", "PiliSubtitleSessionTest"],
    "CachePolicy.swift CacheTransfer.swift CacheViews.swift": ["OfflineEpisodeQueuePolicyTest"],
    "Library.swift": ["AudioLibraryPolicyTest", "VideoInteractionStatusCacheTest"],
    "AdvancedDanmakuPolicy.swift AdvancedDanmakuView.swift": ["BasDurationTest", "BasLexerTest", "BasPathFrameTest", "BasScriptParserTest", "BasTimelineTest", "BasDanmakuFilterPolicyTest", "DanmakuSettingsPolicyTest"],
    "OfficialVibrationPolicy.swift OfficialVibrationPlayer.swift": ["OfficialVibrationTrackParserTest"],
    "SleepTimerPolicy.swift": ["SleepTimerFadePolicyTest","PlaybackCompletionPolicyTest"],
    "Interactive.swift BranchOverlay.swift": ["InteractiveVideoChoicePolicyTest"],
    "DanmakuRenderPolicy.swift DanmakuRenderView.swift": ["DanmakuConfigPolicyTest", "DanmakuPlaybackSyncPolicyTest", "DanmakuDensityTest", "DanmakuSurfacePolicyTest", "WebMaskParserTest"],
    "DetailReading.swift DetailReadingPolicy.swift": ["IntroReadingPositionUiTest","RelatedReadingPositionUiTest"],
    "CommentLayoutPolicy.swift": ["VideoCommentLayoutSwitchUiTest","CommentScrollMemoryTest"],
    "PortraitSwitchPolicy.swift": ["PortraitPagerSwitchPolicyTest","PortraitCollectionPolicyTest","PortraitPlaybackAdvancePolicyTest","PortraitVideoPagerUiRegressionTest"],
    "StoryFeedPolicy.swift StoryFeedSession.swift": ["PortraitStoryNavigationPolicyTest","VideoVerticalInferencePolicyTest","StoryFeedPolicyTest","StoryFeedSessionTest","VideoDimensionPolicyTest"],
    "PlayerKeyboardPolicy.swift": ["PlayerKeyboardPolicyTest","CustomShortcutPolicyTest","VideoScreenshotUtilsTest"],
    "Transport.swift PlaybackUI.swift": ["VideoDetailInternalBvidSyncPolicyTest", "PlayerErrorRecoveryPolicyTest", "PlaybackStallRecoveryPolicyTest", "PremiumAudioPlaybackFailurePolicyTest", "VideoDetailShareSheetStructureTest", "VideoInfoDisplayPolicyTest", "VideoDetailHeaderSettingsTest", "MentionSearchResponseParsingTest", "DynamicEmoteCatalogPolicyTest", "DynamicCreateModelsTest", "ContentSharePolicyTest"],
    "DashPolicy.swift TrackControls.swift": ["PlaybackQualityDiscoveryTest"],
    "SystemPicture.swift": ["PlayerPipEntryActionTest","MainActivityPipRenderPolicyTest","VideoDetailPipPlayerLayerPolicyTest","VideoDetailPipOverlayPolicyTest","LivePlayerPipPolicyTest"],
    "MiniPlayerPolicy.swift MiniPlayer.swift": ["MiniPlayerManagerLeakCleanupTest", "MiniPlayerOverlayLayoutPolicyTest", "MiniPlayerOverlayPositionPolicyTest", "MiniPlayerOverlayChromePolicyTest", "MiniPlayerOverlayShellPolicyTest", "PlayerPipEntryActionTest", "PlaybackConsolidatedPolicyTest", "BackgroundPlaybackPolicyTest", "PlayerBackgroundPlaybackSessionTest"],
    "Network.swift Account.swift": ["ProfileLayoutPolicyTest", "BiliGrpcCancellationTest", "BiliGrpcExceptionTest", "ProtoWireCodecTest", "VideoInteractionStatusCacheTest", "VideoDetailHeaderSettingsTest", "DynamicApiContractTest", "DynamicCreateModelsTest", "ContentSharePolicyTest", "MessageShareGrpcRepositoryTest", "VideoSharePolicyTest"],
    "Catalog.swift Explore.swift": ["VideoDetailInternalBvidSyncPolicyTest","BangumiSectionMergePolicyTest","BangumiExternalPlaylistPolicyTest","BangumiResumePolicyTest","BangumiSeasonActionPolicyTest"],
    "RemotePlaybackPolicy.swift": ["BluetoothAudioExperiencePolicyTest", "PlaybackServicePolicyTest", "BackgroundPlaybackPolicyTest", "MonoDownmixAudioSinkTest", "LoudnessNormalizationAudioProcessorTest", "PlayerAudioEffectPolicyTest", "PiliPlayerMenuPolicyTest"],
    "PlaybackSessionPolicy.swift": ["PlaybackPreferencesSettingsTest", "PlaybackHeartbeatPolicyTest", "NextContinuationPreheaterTest"],
    "SurfaceOutputPolicy.swift": ["VideoPlayerSectionPolicyTest", "VideoPlayerSurfacePolicyTest", "PlayerViewportResizeUiRegressionTest", "PortraitInWindowFullscreenMotionTest"],
    "Recovery.swift": ["PlaybackCdnFallbackPolicyTest", "PremiumAudioPlaybackFailurePolicyTest", "PlayerLifecyclePlaybackPolicyTest", "PlayerErrorRecoveryPolicyTest", "PlaybackStallRecoveryPolicyTest", "CdnTransferPolicyTest", "PiliPlayerMenuPolicyTest", "PlayUrlCachePolicyTest"],
    "Social.swift Discussion.swift Activity.swift": ["ReplyComponentsPolicyTest","CommentReplyPreviewTest","CommentReplyTargetPolicyTest"],
    "SubtitlePolicy.swift SubtitleUI.swift": ["BiliSubtitlePolicyTest", "SubtitleOverridePolicyTest", "SubtitleSeekEmulatorTest"],
    "TimedDanmakuPolicy.swift": ["TimedDanmakuWindowTest"],
    "DanmakuActionPolicy.swift DanmakuActions.swift": ["DanmakuRepositoryPolicyTest", "DanmakuClickPolicyTest", "DanmakuReportParityPolicyTest", "DanmakuContextMenuPolicyTest"],
    "OfflineSponsorPolicy.swift": ["DownloadPersistencePolicyTest", "PlayerVolumeControllerTest", "LocalSponsorDetectorTest", "SponsorBlockPlaybackSessionTest"],
    "SponsorFeedPolicy.swift SponsorFeedBadge.swift": ["SponsorBlockClientPolicyTest", "SponsorFeedBadgePolicyTest", "VideoPlaybackViewModelSponsorBlockPolicyTest"],
    "AmbientFramePolicy.swift PlayerAmbientGlow.swift": ["AmbientFrameControllerTest", "AmbientFramePolicyTest", "AmbientPresentationBindingTest", "PlayerAmbientGlowPolicyTest"],
    "RelatedFilterPolicy.swift RelatedVideoLookup.swift": ["VideoTagFilterTest", "RelatedVideoFilterTest", "RelatedVideoPublicationGateTest"],
    "CaptionSessionPolicy.swift": ["PiliSubtitleSessionTest", "SubtitleOverridePolicyTest", "BiliSubtitlePolicyTest"],
    "DanmakuInteractionPolicy.swift": ["DanmakuClickPolicyTest","DanmakuReportParityPolicyTest","DanmakuClickCaptureTest"],
    "Danmaku.swift": ["DanmakuProtoPolicyTest", "DanmakuSegmentWindowPolicyTest", "VideoPlayerDanmakuLoadPolicyTest", "DataManagerTimelineTest", "DanmakuPlaybackSyncPolicyTest", "DanmakuClickPolicyTest", "DanmakuClickCaptureTest", "DanmakuRepositoryPolicyTest", "DanmakuContentSegmentsTest"],
    "AuthorUpdates.swift AuthorPanel.swift": ["DynamicSettingsStoreTest","DynamicScreenStatePolicyTest","DynamicInteractionPolicyTest","DynamicMajorCardPolicyTest","DynamicRichTextPolicyTest"],
    "App.swift Design.swift CardPosters.swift": ["ScrollCompactNavigationPolicyTest","HomeCoverDecodeCacheTest","VideoCardScrollLiteVisualPolicyTest"],
    "VideoTriplePolicy.swift VideoTripleSheet.swift": ["VideoActionFeedbackPolicyTest","VideoActionFeedbackMessagePolicyTest","TripleActionVisualStatePolicyTest","TripleActionMotionSpecTest"],
    "LandscapeComments.swift LandscapeCommentsPolicy.swift": ["LandscapeEndDrawerLayoutPolicyTest","VideoDetailFullscreenOrientationPolicyTest"],
    "InlinePlayerPolicy.swift InlinePlayer.swift": ["VideoDetailInlineCollapseStateTest","VideoDetailInlineCollapseMotionTest","VideoDetailScrollStatePersistenceStructureTest","PlayerCollapseAutoPausePolicyTest","VideoDetailPlayerCollapsePolicyTest"],
    "EpisodeGuide.swift EpisodePanel.swift": ["VideoPlayerSectionPolicyTest", "VideoHonorNavigationPolicyTest", "VideoInfoDisplayPolicyTest", "CollectionSubscriptionPolicyTest", "ListModelsMappingTest", "CollectionEpisodePolicyTest", "PlayerEpisodeMenuPolicyTest", "VideoInteractionStatusCacheTest", "UserAvatarCornerMarkTest"],
    "FullscreenTools.swift": ["VideoPlayerSectionPolicyTest"],
    "PlayerViewport.swift": ["PlayerZoomGestureUiRegressionTest", "VideoPlayerSectionPolicyTest", "TwoFingerSpeedGesturePolicyTest", "PortraitPagerZoomAndKeyPolicyTest", "PortraitInWindowFullscreenMotionTest"],
    "ChapterControls.swift ChapterPolicy.swift": ["NavigationDanmakuReturnPolicyTest", "VideoPlayerSectionPolicyTest", "VideoGestureFeedbackPolicyTest", "GestureLevelOverlayPolicyTest", "PlayerPageBackdropPolicyTest", "FullscreenDoubleTapPolicyTest", "PlaybackSpeedPreferencePolicyTest", "PortraitPagerZoomAndKeyPolicyTest", "PortraitVideoPagerPolicyTest"],
    "VideoQueuePolicy.swift PlayerDrawer.swift": ["NextPlaybackResolverTest","PlayInOrderNextPolicyTest","PlaylistManagerShufflePolicyTest","PlaylistMemoryCheckpointTest","PlaylistTransportPreferencesTest","EndScreenNextPromptPolicyTest", "VideoProgressScrubbingPolicyTest"],
    "ProgressHeatPolicy.swift": ["PbpProgressPolicyTest", "VideoProgressScrubbingPolicyTest"],
    "ContinuationPolicy.swift": ["VideoInfoDisplayPolicyTest", "RelatedVideoFilterTest", "RelatedVideoNavigationReturnPolicyTest", "SharedContainerFreeDragTest", "VideoDetailInlineCollapseStateTest", "AdvancedDanmakuParserTest", "CommentScrollMemoryTest", "DanmakuMergerPolicyTest", "DanmakuSegmentWindowPolicyTest", "VideoDetailEntryWorkHandoffTest", "VideoDetailEntryLoadPolicyTest", "RelatedVideoPublicationGateTest", "PageFreeDragPolicyTest"],
    "CommentBlockPolicy.swift CommentBlockSettings.swift": ["LocalCommentBlockTest", "CommentMediaPolicyTest", "ReplyComponentsPolicyTest"],
    "PlayerSurface.swift PlayerSurfacePolicy.swift": ["VideoDetailFullscreenOrientationPolicyTest", "PlayerOrientationPolicyTest", "VideoshotDataTest", "VideoDetailScrollCoordinatorTest", "VideoProgressScrubbingPolicyTest", "SeekPreviewBubblePolicyTest", "TabletVideoLayoutPolicyTest", "ImmersiveStatusBarBackdropPolicyTest", "VideoPlayerOverlayPolicyTest", "BottomControlBarUiRegressionTest", "TopControlBarPolicyTest", "TopControlBarLayoutPolicyTest", "PlayerVolumeControllerTest", "FullscreenMenuCustomizationTest", "VideoSharePolicyTest", "ContentSharePolicyTest", "VideoShareSheetStructureTest", "ExternalDragSourcePolicyTest", "PortraitSharePolicyTest"],
    "SponsorLibraryPolicy.swift SponsorLibraryView.swift": [
        "LocalSponsorStoreTest", "SponsorBlockPlaybackSessionTest", "SponsorBlockPluginPolicyTest",
        "SponsorContributionDraftMemoryTest",
    ]
}.items():
    for case in cases:
        matches = [path for path in tree if ("/src/test/" in path or "/src/androidTest/" in path) and path.endswith("/" + case + ".kt")]
        if len(matches) != 1:
            raise ValueError((case, matches))
        original(matches[0])
        mapping[target].append(matches[0])
render_constants = "danmaku-engine/src/main/java/com/bytedance/danmaku/render/engine/utils/Constants.kt"
original(render_constants)
mapping["DanmakuRenderPolicy.swift DanmakuRenderView.swift"].append(render_constants)
speed_text = "app/src/main/res/values/strings_playback_plugins.xml"
original(speed_text)
mapping["ChapterPolicy.swift ChapterControls.swift FullscreenTools.swift Preferences.swift"].append(speed_text)
for shader in ["thanos_vertex.glsl", "thanos_fragment.glsl"]:
    path = "app/src/main/res/raw/" + shader
    original(path)
    mapping["Discussion.swift VideoCommentPolicy.swift ReplyDissolve.swift"].append(path)
for image in ["raw/bili_tv_buffering.webp", "drawable-nodpi/bili_tv_buffering_static.png"]:
    path = "app/src/main/res/" + image
    out("iOS/" + Path(image).name, original(path))
    mapping["PlaybackNetworkSpeedPolicy.swift PlayerLoadingIndicator.swift ShortVideo.swift PlaybackUI.swift ChapterControls.swift"].append(path)
push_sample = "tools/push-test/send_push.py"
original(push_sample)
mapping["Push.swift PushSettings.swift"].append(push_sample)
for asset in ["player_speed_video.mp4", "player_speed_standard.m4a", "player_speed_hires.flac", "player_parity_en.mp4"]:
    path = "app/src/debug/assets/" + asset
    original(path)
    mapping["CachePolicy.swift CacheTransfer.swift CacheViews.swift"].append(path)
    mapping["Transport.swift PlaybackUI.swift"].append(path)
vertical_sample = "app/src/debug/assets/player_portrait.mp4"
original(vertical_sample)
mapping["PlayerViewport.swift"].append(vertical_sample)
mapping["PluginRules.swift PluginSettings.swift"].extend(samples)
mapping["BpxHTTPPolicy.swift BpxHTTP.swift BpxHTTPBridge.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxStorage.swift BpxDetailPanel.swift PluginSettings.swift"].append("plugins/bpx-cookbook/bangumi-wiki.bpx.js")
mapping["BpxControlPolicy.swift PluginSettings.swift ChapterControls.swift Transport.swift Preferences.swift"].append("plugins/bpx-cookbook/smart-player-control.bpx.js")
mapping["BpxPlayerTrackPolicy.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift ScriptModule.swift PluginSettings.swift Transport.swift SubtitleUI.swift CaptionSessionPolicy.swift PlaybackUI.swift PortraitChrome.swift Danmaku.swift"].append("plugins/bpx-cookbook/desc-chapters.bpx.js")
mapping["VideoBookmarkPolicy.swift VideoBookmarkStore.swift VideoBookmarkSyncPolicy.swift VideoBookmarkSync.swift VideoBookmarkSheet.swift PlaybackUI.swift PluginSettings.swift BpxImageRow.swift"].append("plugins/bpx-cookbook/video-bookmarks.bpx.js")
mapping["BpxLocalTrackSettings.swift BpxLifecycleHost.swift BpxLocalTrackPolicy.swift BpxRowMenu.swift BpxMenuPolicy.swift"].append("plugins/bpx-cookbook/menu-notes.bpx.js")
mapping["BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift PluginSettings.swift"].append("plugins/bpx-cookbook/comment-formatter.bpx.js")
comment_preferences = "app/src/main/java/com/android/purebilibili/feature/settings/ContentDisplayPreferences.kt"
original(comment_preferences)
mapping["CommentHitHistory.swift CommentProjectionPolicy.swift CommentBlockPolicy.swift CommentBlockSettings.swift Discussion.swift CommentExcerpt.swift VideoCommentSearch.swift PlaybackUI.swift App.swift"].append(comment_preferences)
mapping["BpxComposerPolicy.swift BpxComposerPanel.swift BpxLocalTrackPolicy.swift BpxLocalTrackSettings.swift BpxUpdatePolicy.swift ScriptModule.swift BpxCommentFormatterPolicy.swift BpxCommentFormatter.swift CommentActionView.swift Discussion.swift"].append("plugins/bpx-cookbook/comment-formatter.bpx.js")
mapping["BpxMediaSourcePolicy.swift BpxMediaSettings.swift BpxMediaStore.swift BpxLocalTrackPolicy.swift ScriptModule.swift PluginSettings.swift"].append("plugins/bpx-cookbook/external-vod-template.bpx.js")
mapping["BpxMediaSessionPolicy.swift BpxMediaSourcePolicy.swift BpxMediaStore.swift BpxMediaPermissions.swift BpxMediaSettings.swift BpxMediaChannel.swift BpxSearchSourcesBar.swift ScriptModule.swift BpxLocalTrackPolicy.swift BpxHTTPBridge.swift BpxHTTPPolicy.swift BpxStorage.swift BpxStoragePolicy.swift ExternalMediaScene.swift PluginSettings.swift"].append("plugins/bpx-cookbook/iptv-live-template.bpx.js")
mapping["BpxMenuPolicy.swift BpxDetailPanel.swift BpxLocalTrackSettings.swift"].append("plugins/bpx-cookbook/menu-notes.bpx.js")
mapping["VideoBookmarkSheet.swift VideoBookmarkSync.swift VideoBookmarkSyncPolicy.swift"].append("plugins/bpx-cookbook/video-bookmarks.bpx.js")
mapping["BpxMenuPolicy.swift BpxDetailPanel.swift VideoBookmarkSheet.swift PlayerSurface.swift PlaybackUI.swift FullscreenTools.swift NativePlaybackPanel.swift"].extend(["plugins/bpx-cookbook/video-bookmarks.bpx.js","plugins/bpx-cookbook/menu-notes.bpx.js"])
import import_anime4k
if import_anime4k.PIN != SHA:
    raise ValueError("Update the Anime4K generator pin for this upstream revision")
for path in tree:
    if path.startswith(import_anime4k.ASSETS) and (path.endswith(".glsl") or path.endswith("/LICENSE")):
        original(path)
        mapping["PlayerEnhancementGPU.swift PlayerAnimePasses.swift"].append(path)
metal, passes = import_anime4k.generate(SRC)
out("iOS/PlayerAnime4K.metal", metal)
out("iOS/PlayerAnimePasses.swift", passes)
reader.stdin.close()
if reader.wait():
    raise RuntimeError("git cat-file failed")
out("Tools/ports.json", json.dumps(mapping, indent=2))
out("Tools/upstream.json", json.dumps({"commit": SHA, "sha256": sources}, indent=2, sort_keys=True))
print("Imported", len(routes), "API methods and", len(sources), "source files from", SHA)
