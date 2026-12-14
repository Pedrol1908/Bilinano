# BiliPai 0.13.3 与 iOS 0.4.30 功能对照

上游为 [jay3-yy/BiliPai 的 ac4f465](https://github.com/jay3-yy/BiliPai/tree/ac4f46574a196063b89bfe0367e3fa177e090d8d)。Android 子模块固定在同一提交。上游的 Kotlin 和 Compose 界面需要用 SwiftUI 重写。系统播放器、钥匙串、设备认证、相机和文件选择器使用 Apple 能力。

## v0.13.3 差异

已同步上游 ac4f465（668）。已接入首帧显示、错误恢复、分 P 切换、音轨选择和观看历史账号。起播时并行确认进度与选轨，预加载所选音视频的 AVAsset。播放详情确认后错开评论与推荐请求，视频卡片默认 16∶10，可选 16∶9 与优先官方图源的 4∶3，按可见键预加载相邻封面。直播长按点赞与表情屏蔽、动态头像和红点、聊天头像转场与玻璃细节还需继续对齐。

## 如何读这份表

[导航清单](Tools/routes.json) 取自 ScreenRoutes.kt。下表逐项说明 iOS 端现有入口。**有实现**表示已在 Swift 代码中找到对应功能，**部分**列出已知差异，**系统**表示交由 iOS 服务处理，**按要求移除**表示有意省去的功能。每行只说明实现范围，不代表已通过全部联网、登录和真机测试。上游一个入口往往还有多个子功能，导航清单也不包含全部后台服务、插件和其他设备端。

| 上游入口 | 进度 | iOS 入口与差异 | 对应代码 |
| --- | --- | --- | --- |
| Home | 部分 | 首页推荐、关注、热门、直播与可选频道，按可见键和方向预加载封面并限制缩略图内存，推荐失败时明确标出热门回退。缺少 Android 全部信息流样式和反馈策略 | App.swift |
| ListenVideo | 部分 | 听视频队列、上下首、缺失音轨时暂停并等待选音质、音频中断恢复、可用音轨与 AI 配音、系统媒体控制、定时与淡出，未覆盖所有音效和音频路由 | PlaybackUI.swift |
| Search | 部分 | 视频、UP 主、番剧、影视、直播间以及专栏与话题。支持网页联想和视频时长、分区筛选，缺少 gRPC 联想及部分高级筛选 | Explore.swift |
| SearchTrending | 有实现 | 搜索框下方的热搜与本机记录 | Explore.swift |
| TopicDetail | 部分 | 从搜索或动态进入话题动态分页，缺少多种话题排序 | Activity.swift |
| Settings | 部分 | 首页右上角或我的设置，具体项目见下文 | Account.swift |
| Login | 部分 | 短信、密码、TV 与网页扫码、本人 Cookie、官方网页、多账号、加密传输。可在单台手机上主动保存官方登录码，在哔哩哔哩中从相册扫码并返回确认。授权另一台设备时打开官方确认页。符合上游规则的二次验证可读取脱敏手机号、完成安全验证、发送并验证短信，或在官方安全中心继续。短信默认 HD，密码默认网页，两者均可切换。网页短信已统一提交拨号区号与来源，需复测 86005。已接入 App 安全验证。验证码绑定手机号、地区、接口和本次请求。发码响应成功不代表手机已收到短信。HD 表单使用本机 Apple 型号和系统版本，需验证平台兼容性、真实登录与设备互传 | Login.swift |
| Profile | 部分 | 账号资料、下拉查看头像与个人入口，未提供所有个人资料编辑与会员功能 | Account.swift |
| AccountLedger | 有实现 | 我的账号记录中查看硬币和经验记录 | Inbox.swift |
| AicuQuery | 有实现 | 我的和 UP 主空间可进入 Aicu，单独同意后可按 UID、关键词、日期和层级查询评论与弹幕，支持排队、热搜、翻页和原内容跳转。视频、动态、专栏的评论按原内容及回复编号定位，弹幕按进度跳转。第三方返回与平台可见性需联网复验 | AicuPage.swift |
| History | 部分 | 可选择独立的观看历史账号。本机与云端视频记录、搜索已加载记录、翻页和单项删除，核对播放账号、观看账号与登录会话，按分 P 读取进度。云端暂限视频，主动上报默认关闭，仍待本人多账号实测 | History.swift |
| PersonalRecap | 部分 | 本机最近 400 条分集与视频的时间段统计、作者排行。进度合计不代表真实观看总时长 | History.swift |
| Favorite | 部分 | 收藏夹新建、编辑、删除、搜索、排序、清理失效项及视频的批量移除、移动与复制。也可批量缓存已加载或选中的普通视频。未包含完整非视频分类 | ShelfBrowser.swift |
| FavoriteSubscribed | 部分 | 我的追番与订阅中浏览订阅收藏夹及合集 | Space.swift |
| Subscriptions | 部分 | 已关注的番剧和影视，缺少批量状态操作 | Space.swift |
| LikedVideos | 有实现 | 我的点赞视频，受平台可见性限制 | Browse.swift |
| WatchLater | 有实现 | 加入、移出、单条撤销、自动分页、刷新已加载页、搜索、未看完筛选、排序、批量移动、复制和清理。按显示顺序播放或全部听，临时听视频队列不会覆盖原队列。支持已显示或所选普通视频的分集批量缓存。移除操作先确认再同步，尚未验证真实账号与列表更新 | ShelfBrowser.swift |
| LiveList | 部分 | 首页直播频道及推荐，限哔哩哔哩 | Catalog.swift |
| LiveSearch | 有实现 | 分区与发现中搜索直播间 | Discovery.swift |
| LiveArea | 有实现 | 直播父分区与子分区 | Discovery.swift |
| LiveAreaDetail | 部分 | 按在线人数分页，未包含全部筛选和直播标签编辑 | Browse.swift |
| LiveMatch | 部分 | 按日期和项目查看赛程，未提供完整赛季树和评分 | Discovery.swift |
| MatchInfo | 部分 | 队名、比分、阶段、直播间和可用回放 | Discovery.swift |
| LiveFollowing | 部分 | 关注的正在直播账号，未展示全部未开播预约 | Browse.swift |
| Following | 部分 | 关注、粉丝、关注与取消关注，缺少完整分组和粉丝管理 | Space.swift |
| DownloadList | 部分 | 列表批量获取分集、确认可用画质与重试失败项，分集选择、批量队列、并发、暂停、续传、音质偏好、实际轨道信息、轨道检查和删除。可批量导出 MP4、独立音轨和多语言 SRT，保留特殊格式分轨 ZIP。进程退出后可手动恢复，尚无持续后台下载或自动补导出 | CacheViews.swift |
| OfflineVideoPlayer | 部分 | 沙盒内选集、音视频与进度，允许的番剧可缓存，可选逐轨缓存字幕及普通弹幕，可切换语言与双语字幕并读取旧版单轨文件。缓存由本机账号共用，未支持特殊弹幕 | Transport.swift |
| Dynamic | 部分 | 动态翻页、视频筛选、文字与图文发布、标题、关闭评论、点赞、转发和删除本人动态。最多选 18 张静态图片。缺少投票、预约和编辑 | Activity.swift |
| DynamicDetail | 部分 | 动态详情、原动态、图片浏览及图片评论回复，一级评论可手动同步到动态，部分复杂卡片会简化 | Activity.swift |
| ArticleCollection | 有实现 | 专栏页进入文集列表 | Reading.swift |
| ArticleDetail | 部分 | 正文、图片、文集、作者、赞、收藏和评论。复杂富文本可打开官方排版 | Reading.swift |
| Story | 部分 | 分区与发现中上下翻页播放短视频，可选音质与 AI 配音，与详情页共用首帧、全屏菜单、播放重试和兼容 MP4，未涵盖全部手势 | ShortVideo.swift |
| OpenSourceLicenses | 有实现 | 设置中查看 GPLv3 和原作者声明 | Account.swift |
| AppearanceSettings | 部分 | 跟随系统、浅色、深色、主题色和液态玻璃，未覆盖 Android 皮肤 | Account.swift |
| HomeSettings | 部分 | 首页频道排序、列数与缩放，可选三种全局视频卡片封面比例及首页相邻图片预加载，缺少全部推荐过滤选项 | Account.swift |
| PlaybackSettings | 部分 | 画质、优先和备选编码、默认音质、自动播放、续播、倍速和弹幕样式，分段章节、双指横向或纵向调速、全屏双击跳转、顺序和循环播放、鼠标滚轮，支持全屏横滑预览与取消、两侧调暗画面及调整应用内音量、自定义倍速菜单、默认与上次速度、长按分档或连续调速、上下边缘锁速、右侧长按下滑解锁和全屏菜单。仍缺少部分缩放手势和外设联调 | ChapterControls.swift |
| SpacePrivacySettings | 有实现 | 按服务器提供的字段展示开关，处理反向字段，仅提交变化 | SettingsTools.swift |
| LoginActivitySettings | 有实现 | 设置的隐私区和账号记录页可查看本机标记、设备名称、来源、时间、登录 IP 与地区。设备与日志可独立刷新。需要平台签发的 HD 凭据查询设备，网页登录仅可查日志，尚未实测账号 | LoginSecurity.swift |
| PermissionSettings | 系统 | 查看相机与仅添加照片的授权状态，进入系统设置管理权限 | SettingsTools.swift |
| MessageNotificationSettings | 部分 | 前台角标、分类统计、会话免打扰与置顶。无常驻轮询，APNs 需另行配置 | Controls.swift |
| CustomPushSettings | 部分 | 消息提醒内支持共享密钥、二维码、加密本机通知及 APNs 接收。远程需签名权限及发送端，不能复用 Android UnifiedPush 或 FCM 设备令牌 | PushSettings.swift |
| PluginsSettings | 部分 | 设置内提供上游推荐、弹幕规则、BPX 示例、霜樱配色与本地安装。未支持 Android 原生插件和全部挂载点 | PluginSettings.swift |
| JsPluginContent | 部分 | 隔离的 WebKit 脚本执行、参数与分页、详情、列表和网格、存储与外部播放。未开放脚本网络权限、RSS 和自定义请求头 | ScriptPage.swift |
| ExternalMedia | 系统 | 从文件选择器打开系统可解码的本机视频与音频 | Audio.swift |
| BottomBarSettings | 部分 | 动态、历史、听视频标签的显示与收起行为，未支持任意重排 | SettingsTools.swift |
| SettingsShare | 部分 | 导入与导出 iOS JSON 选项，校验白名单和数值范围，不承诺 Android 配置兼容 | Preferences.swift |
| WebDavBackup | 部分 | HTTPS 连接测试、手动上传配置和预览恢复。无自动计划、Android ZIP 全量恢复或远端历史版本 | Preferences.swift |
| TipsSettings | 部分 | 设置中的使用指南，无全部分步提示开关 | SettingsTools.swift |
| KeyboardShortcutsSettings | 部分 | 视频播放暂停、快进快退和弹幕切换，支持调整步长，无自定义键位 | Controls.swift |
| GamepadControlSettings | 部分 | 配对的扩展手柄 A、方向键及 Y 操作，需真机联调 | Controls.swift |
| BlockedListSettings | 部分 | 设置中的黑名单，UP 主空间可拉黑与解除 | Space.swift |
| CommentFraudHistorySettings | 部分 | 可选保存本人近期评论，手动核对访客接口的返回页，未命中不能推断删除或屏蔽 | Management.swift |
| IconSettings | 按要求移除 | 仅保留 BiliPai 蓝作为主屏幕图标，不打包额外图标和切换菜单 | — |
| AnimationSettings | 部分 | 减少应用内动画和底栏收起，缺少精细动画参数 | SettingsTools.swift |
| VideoPlayer | 部分 | 按分集编号并行请求并核对详情、音视频独立线路、首帧和音轨检测、前台内嵌画面重新绑定、起播和中途卡顿超时切线、网络故障后重新取址与一次降档、同画质编码切换、音质和 AI 配音选择、分段章节、横屏选集、大屏侧栏、视频标签、倍速、字幕、点赞、投币、收藏、笔记、弹幕、评论、配乐、AI 总结、热门评论首屏复用和可重试的相关视频。互动视频可按剧情条件显示选项，支持定时选择、坐标选项、同分集跳转和切换视频轨。原生全屏接入剧情选择、弹幕与字幕，支持失败后重选，需真机确认全屏切换与线上复杂剧情。支持主副字幕、逐字高亮、时间偏移、字幕跳转与文件导入导出。已接入分 P 与 UP 主合集分区、嵌套分 P、选集搜索与倒序、联合投稿团队、转载投币上限和可选的在线人数。在没有备用线路时检查实际进度，暂停拖动与系统静音同步到分轨音频。切换视频和账号时校验互动对象，关注、点赞、已投币数和收藏状态独立更新，收藏夹支持多选和新建，提交前复核。播放器失败后手动重试会重新创建播放器，按已确认的分 P 恢复本次进度。普通访客视频登录后重新获取线路并保留暂停状态。播放信息提供阶段、码率、画面尺寸、缓冲与双轨进度。双轨音画可按输出类型校准。普通视频在获得原始播放权限后，可以手动检查并切换公开单文件 MP4，支持保留当前时间及切回原线路。支持从系统选择 AirPlay 输出，分轨视频需先取得可用单文件线路或在本机临时合并普通缓存。缺少 DLNA、Google Cast 及自定义字幕字体等 | PlaybackUI.swift |
| Space | 部分 | 作者资料、可下拉的空间头图、开播入口、投稿、动态、合集、专栏、音频、关注与粉丝。未覆盖商店、支持者和勋章墙 | Space.swift |
| SeasonSeriesDetail | 有实现 | 合集和系列分别查询并分页 | Browse.swift |
| Live | 部分 | HLS、WSS 实时弹幕、历史回退、发送、醒目留言、勋章与账号级过滤。缺礼物、投票与房管工具 | PlayerTools.swift |
| AudioMode | 部分 | 听视频、系统音频输出选择、后台音频和系统播放控制，需真机验证耳机与锁屏 | Transport.swift |
| Bangumi | 部分 | 索引、时间表、番剧和影视分区，筛选维度有限 | Discovery.swift |
| BangumiDetail | 部分 | 选集、简介、评分、追番与取消，缺少完整章节与课程 | Space.swift |
| BangumiReview | 部分 | 短评、长评和阅读全文，尚无剧评发布编辑 | Space.swift |
| BangumiPlayer | 部分 | 播放平台允许的剧集，可按平台标记自动跳过片头片尾。缺少部分番剧专项播放策略 | Transport.swift |
| Partition | 有实现 | 由上游提取 21 个分区和 5 类影视映射 | Discovery.swift |
| Category | 部分 | 分区内容、分页和排行榜，未覆盖全部排序 | Browse.swift |
| Onboarding | 部分 | 首次运行展示使用须知和三种可选预设，设置中可重放，未覆盖 Android 服务与公告渠道 | Welcome.swift |
| Inbox | 部分 | 消息分类、会话列表、确认移除、关注与粉丝通讯录、搜索关注的人和黑名单入口。未覆盖全部分组和垃圾箱 | Inbox.swift |
| ReplyMe | 有实现 | 回复通知、原评论引用、翻页、用户主页、原文、楼层定位与单条删除。定位失败可重试 | NoticeFeed.swift |
| AtMe | 有实现 | 提及通知、翻页、用户主页、原文、楼层定位和单条删除 | NoticeFeed.swift |
| LikeMe | 有实现 | 最新与累计独立显示、点赞用户分页、用户主页、原文、逐项开关和删除。支持定位评论与弹幕时间 | NoticeFeed.swift |
| SystemNotice | 有实现 | 系统通知分页、正文链接与视频编号、进入与刷新时同步已读、失败重试和删除确认。账号行为需实测 | NoticeFeed.swift |
| Chat | 部分 | 历史翻页、文字和单张图片发送、图片展示、本人消息撤回、已读、置顶、免打扰。缺少举报和完整群聊管理，发送与撤回需本人账号实测 | Inbox.swift |
| Web | 系统 | 官方文章排版使用 Safari，登录使用临时隔离的网页会话 | Reading.swift |
| WeeklySeries | 有实现 | 每周必看期数和视频列表 | Discovery.swift |
| BgmDetail | 部分 | 配乐详情、关联 MV 与相关推荐，未实现全部互动 | Audio.swift |
| MusicDetail | 部分 | 音频编号、封面、播放、歌词与评论。部分格式和付费内容受平台限制 | Audio.swift |
| NativeMusic | 部分 | 通过系统播放器与听视频模式播放，无独立的完整音乐库体验 | Audio.swift |

## 登录与隐私

应用在验证账号后才将会话存入 iOS 钥匙串。只有匹配官方路径、请求编号与扫码类型的登录码才提供保存到相册的按钮。设备间传输二维码不支持保存。多账号切换会重新校验身份。密码只用于当次公钥加密请求。相机用于识别二维码。设备间登录采用临时密钥、接收设备指纹、用户确认、本机身份认证以及加密分块。登录分块支持 900 毫秒自动轮播和手动翻页，传输内容按上游 GZIP 规则压缩并检查长度和 CRC。仅应在本人的两台设备间使用。iOS 加密往返已用模拟数据验证，Android 与 iOS 之间的 RSA 参数和分块互操作仍需实测。未实现 Android 插件与设置整包传输。

本机历史、搜索、队列和笔记按账号保存。离线视频由本机账号共用，退出账号不会删除已下载的视频。隐私模式阻止本机新增观看与搜索记录及本应用的进度上报，不控制平台自身日志。云端历史开关由用户单独确认。配置备份不包含会话、密码、历史和私信。字幕偏好与样式随配置导出，字幕文件和下载链接不进入配置。

## 验证与复查

- [生成器](Tools/import_bilipai.py) 从锁定版本的 Git 对象提取接口、参数、主题、图标、上游导航、分区和空间隐私字段。[来源哈希](Tools/upstream.json) 和 [移植映射](Tools/ports.json) 可用于复核。
- [模型与策略测试](Tests/main.swift) 使用构造数据，覆盖登录校验、加密、消息、分页、进度、历史、分区、隐私和配置导入等。测试数量不等于真机验收的功能数量。
- [设备包检查](Tools/check_ipa.py) 检查 ZIP、Info.plist、ARM64 可执行文件、设备 SDK、最低系统、图标和许可文件。[模拟器脚本](Tools/simulator.sh) 使用独立 Debug 构建检查界面、上游脚本、断点续传、线上双轨播放及缓存后的本机回放。本机故障检查通过延迟加载器和缺失音频文件模拟故障，真实网络情况仍需单独测试。上游两份 30 秒样本从 Android 的 debug 目录直接注入模拟器沙盒，未打进真机包。公开接口可能临时返回 HTTP 412，测试结果以对应运行记录为准。
- 音质选项根据当前平台返回的音轨列出，自动模式仅选普通音轨。AV1、HEVC 和杜比视界依赖设备支持。杜比、无损和配音还需用符合条件的视频、设备和音响实测，选中音轨不能证明实际音频输出格式。
- 私信、评论、动态通过系统照片选择器取图，单张上限 15 MB，转换为最长边 4096 像素的静态 JPEG 后提交，动图只发首帧。只有点击发布或发送才上传到平台，若后续提交失败，已上传的图片仍可能保留在平台。
- 通知和 Aicu 通过上游 REST 详情接口核对评论编号、内容编号、类型与根评论，回复列表沿用 iOS 页码分页。未复用 Android 的 gRPC 排序与分页实现。复杂的原生协议链接、已删除楼层和可见性差异仍需联网验证。
- 投屏只在用户要求时向平台请求地址，按账号选择可用授权，不会将 API 请求或账号 Cookie 交给接收设备。可临时合并的离线缓存需有额外存储空间。模拟器上的文件轨道验证不能验证电视或音响的实际输出。
- 自动化测试未使用真实账号发送验证码、私信、评论、投币、清理列表或修改收藏。还需验证平台风控、跨设备传输、弱网、长时间双轨同步、外设、后台音频、WebDAV 和实际签名安装。watchOS、tvOS、小组件、Android Auto、独立插件生态及其他直播平台均不在当前 iOS 应用中。
