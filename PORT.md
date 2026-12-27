# BiliPai 0.15.6 与 iOS 0.8.55 源码功能对照

上游为 [jay3-yy/BiliPai 的 2029a08](https://github.com/jay3-yy/BiliPai/tree/2029a0881b2ae3adb9074b5c7c1c68bf9d39b7c0)，版本 0.15.6（701）。Android 子模块固定在同一提交；已编译的 0.8.7（136）基线使用 0.13.8（676）。上游的 Kotlin 和 Compose 界面需要用 SwiftUI 重写。系统播放器、钥匙串、设备认证、相机和文件选择器使用 Apple 能力。

## 0.8.55 源码进度

[上游 701](https://github.com/jay3-yy/BiliPai/compare/eda178aacb24e7473b0fe59677c50338b745513b...2029a0881b2ae3adb9074b5c7c1c68bf9d39b7c0) 更新了版本说明和更新提示的展示时机。来源固定到 0.15.6（701），播放相关实现沿用 700 末的代码。个人镜像可按完整提交号取回 701，镜像的 main 仍在 700。

[构建 700 后续提交](https://github.com/jay3-yy/BiliPai/compare/0343aa5041362953f77d499b42593b95996095f8...eda178aacb24e7473b0fe59677c50338b745513b) 共 19 次提交，涉及 244 个文件。版本号仍为 0.15.5（700）。更新包含循环播放的弹幕同步、深色弹幕对比度、缓存截断、听视频播放条、AI 伴读、笔记草稿等变化。此处更新来源引用，移植情况见下文各项。

[上游 697 至 700](https://github.com/jay3-yy/BiliPai/compare/55c583e2806c815fc9c4e72f2dceb0dbca7de20b...0343aa5041362953f77d499b42593b95996095f8) 涉及 11 个提交，含播放地址恢复、投屏、竖屏、楼中楼、听视频、直播过滤、导航和 Android 构建变动。子模块与来源映射基于 700，功能仍逐项移植。

- 按 `PlayUrlCachePolicy.isPlayUrlDeadlineExpired` 和 `VideoPlaybackViewModel.recoverPlaybackSource` 处理播放失败与停滞。HTTP 403 且视频或音频地址的实际 deadline 已到，优先重新获取一次播放地址，保留当前时间、画质、语言和播放意图。已过期地址不记作缺失文件。重取后再次失败沿用普通回退，身份验证和平台限制优先。尚未实测长时间后台、音轨单独到期与重复 403。

本阶段按要求集中写源码，尚未编译和运行测试。上次设备编译为 0.8.54。新增的回归用例留待集中验证。

- 按 `VideoShareSheet` 和 `ExternalDragSourcePolicy` 接入预览拖放。链接模式提供文本，卡片模式只在生成后提供 JPEG。提取数据时再次检查播放来源、卡片版本与会话。
- 按 `ContentDynamicShareSheet`、`VideoDynamicShareRepository`、`DynamicCreateModels` 和 `ShareRichTextTools` 移植转发到动态、提及用户、话题和表情。真实发布必须由用户确认。动态和可选评论独立记录结果，只有评论明确失败才可单独重试，结果不明时禁止重复提交。

- 按 `ContentMessageShareSheet`、`MessageShareGrpcRepository` 和 `MessageUserInfoLoader` 接入分享给好友。账号有效后才读取推荐联系人。没有推荐可用时尝试最近的单聊，也可分页加载关注或按 UID 查询。发送按钮先显示完整收件人和附言供用户确认。视频卡片使用 IM 的视频消息类型，收到有效消息键后才单独发附言。仅明确失败的项目允许再次提交。未测试实际消息投递、不同登录方式的授权和不同系统的跨应用拖放。

- 移植 `PortraitVideoEnhancementSurface`、`Anime4KPipelineRenderer` 和 `Fsr1Shaders`。自定义视频控件的更多菜单可启用画质增强、切换 Anime4K 效率档与质量档、选择 FSR 1.0 并调节锐度。跨视频记忆需单独确认。使用独立 AVFoundation 视频输出和 Metal 叠层，按温度和低电量模式调档。首帧超时、帧失效及不支持的播放场景保留系统原画面。受保护、需旋转变换及 HDR 视频暂不处理。尚未编译着色器，也未在真机测量色彩、速度、同步、功耗或内存。
- `Tools/import_bilipai.py` 同时调用 `Tools/import_anime4k.py` 从固定提交转换九个 GLSL 文件。Metal 源文件保留许可声明，应用同时包含 `PlayerEnhancementLicenses.txt`。本批渲染层暂以物理内存的六分之一和 768 MiB 中较小值限制中间纹理，输出最长边限制 4096 像素，最多同时处理一帧。

- 按 `SsdpDiscovery`、`SsdpCastClient`、`DlnaCastPlugin` 和 `DlnaCastRoutePolicy` 接入手动 DLNA 搜索、设备描述与嵌套渲染器、投送确认、播放暂停、快进快退、进度和独立的停止与断开。只有电视接受播放请求后才暂停本机。账号切换、隐私锁和退出时释放控制。优先投送符合条件的在线 HTTPS 单文件音视频，设备限同一子网内的私有或链路本地 IPv4 地址。分轨与单文件中转见下项。真机多播需要相应签名和权限，未联网搜设备或实测投送。

- 对照 `VideoPlayerOverlay.resolveCastPlayUrl`、`VideoCastPolicy`、`LocalProxyServer` 和 `LocalDashManifestBuilder`，在电视专用单文件线路之外增加 DASH 选轨、MPD 生成与手机中转。已播放且同时含音视频的合规单文件允许在明确的线路缺失或网络故障时中转。区域、预览、DRM、拒绝投屏和登录错误不启用中转。中转只面向选定电视和本机接口，路径随会话生成，关闭后撤销。iOS 后台挂起和切换网络可能中断中转。未验证电视端兼容性、Range 请求、进退后台或实际清晰度切换。

- `VideoPlayerOverlay` 投屏播放状态已接到自定义播放控件、拖动、手势、章节、键盘、手柄与时间点分享。同一播放页的有效电视会话跟随换源，地址不变时不重复投送，改变时沿用电视的时间与播放状态。按 `SsdpDevicePresentationPolicy` 对已收到广播但未取得描述的电视显示重试入口，补全设备信息后仍需用户确认。
- 按 `CastLiveUpdateCoordinator`、`LiveUpdateActionReceiver` 和 `LiveUpdatePolicy` 的会话隔离与状态更新规则接入 iOS「正在播放」和系统播放、暂停、切换、停止指令。系统能否展示并控制已暂停本机音频的投屏会话有待真机验证。未移植 Android 通知样式，未添加后台保活。终端适配、自动重投、遥控时序和断线处理均未经运行验证。

- `PortraitVideoPager` 的竖屏播放器改用原有自定义 AVKit 播放面。接入 `PortraitPlayerChrome` 的标题展开、UP、详情、选集与播放工具栏，`PortraitProgressBar` 的宽度分档、拖动预览、精确时间与辅助操作，`PortraitPageGestureModifier` 的单击显隐、双击分区、长按倍速、横向拖动、双指缩放和平移。清屏时隐藏弹幕，恢复后可选弹幕。接入字幕、动态环境光和画质增强。真实触控、横拖与纵向滚动冲突、首帧和画面切换待测。

- `PortraitVideoEngagementSession` 与 `PortraitVideoEngagementSeed` 对应右侧互动栏、作者关注与更多菜单内的点踩。点赞长按进入三连确认，收藏长按选夹。投币、三连与收藏沿用正式面板，增加当前竖屏分 P、账号、隐私和弹窗身份约束。`PortraitSharePolicy` 复用详情页分享、公开链接、分 P 和时间点选择，账号分享沿用原确认。
- `PortraitCommentPresentationPolicy` 与 `VideoCommentSheetHost` 通过竖屏评论抽屉接入主楼、子楼和回复。播放器随抽屉变换，展开期间禁用翻页、自动切换和播放手势，子楼可返回原楼层。提交状态未知时避免重复发送。本批仅编写源码，没有执行真实账号操作、Swift 用例或设备测试。

- 按 `PortraitVideoLoadPolicy`、`PortraitPrefetchWindowExecutor`、`PortraitWifiPreloadQueue` 和 `PortraitPagerSwitchPolicy`，手动滚动四分之一页后优先准备候选，越过中点切换，反向滑动可回原页。程序选集等待滚动结束。前台首个视频就绪后再启动预载。Wi-Fi 默认预取后续两条的播放信息，开启播放器预取后扩展为三条。只为第一候选预卷，双轨一并接手，未准备好时沿用前台加载。iOS 使用 AVFoundation 约 3 秒时长目标，不控制 Android 的精确字节数。蜂窝网络默认不预取，单独允许后只预取资料和地址。低数据、低电量及隐私模式不预取。网络切换、快速来回翻页和实际流量待测。

- 对照 `GoogleCastPlugin`、`GoogleCastRouteManager`、`GoogleCastRoutePolicy` 与 `Media3CastPlaybackController`，为链接 Google Cast iOS 发送端 SDK 的工程提供手动搜索、设备去重、确认、默认媒体接收器加载和遥控。只接受与本机同一局域网的 IPv4 设备。沿用电视选轨和中转逻辑，通过接收器、SDK 会话和媒体会话标识限定指令。默认工程没有 Google Cast SDK，常规构建隐藏其入口。未编译适配层，未验证 SDK 版本、设备发现、投送、进度或 DASH 兼容性。

- 按 `PortraitDetailPresentationPolicy`、`VideoDetailPhoneInlineLayout`、`VideoDetailInlineCollapseState` 和 `CollapsedPlayerControls` 调整单栏播放页。按当前画面比例分配展开高度，竖向或偏方的画面播放时折叠为 16∶9 预览，正常宽屏及部分暂停状态可收至 56 点工具栏。保留自动暂停与主动暂停的区别。工具栏显示播放动作、展开、首页、关闭和设置。手势和暂停回放、旋转与 iPad 分栏待测。

- 按 `DanmakuSettingsPolicy`、`DanmakuConfig`、`AdvancedDanmakuOverlay`、`BasScenePainter` 和 `BasScriptParser` 补弹幕字重及备份恢复。普通弹幕、模式 7、BAS 文字与按钮使用字重设置。BAS 文字支持指定字体族与加粗，未知名称回退系统字体，按钮点击区域按文字实测尺寸取整。云屏蔽等级和显示字重相互独立。设备字体差异、暂停中刷新和命中区域待测。

- 按 `VideoInfoSection`、`VideoPlaybackViewModel` 和 `ViewGrpcRepository` 接入普通稿件的配乐区。优先展示分 P 多曲接口的结果，按播放器单曲信息及配乐标签兜底，按 ID 补封面。单曲可直达详情，多首显示选曲列表。账号、稿件或分 P 改变后忽略过期结果。网络响应、封面和播放切换尚待验证。

- 按 `CommandDanmakuPolicy`、`CommandDanmakuOverlayState`、`VideoPlayerSectionHosts` 和 `DanmakuManager` 解析分段弹幕元数据内的指令，按原播放时间显示卡片。接入关联视频、UP、文本、关注、点赞、投币、收藏、投票和评分入口，沿用当前视频和账号约束。`gradeDanmaku` 由上游 `ApiClient` 生成。应用自定义全屏和详情页接入，独立竖屏信息流和 AVKit 原生独立全屏暂未接入。未执行真实投票、评分或其他账号写操作。

- 按 `VideoPlayerFrameCaptureHost`、`VideoFrameAnnotationSheet` 和 `VideoProgressBar` 接入截图工具与进度悬停预览。沿用原截图限制，标注支持手指、笔压、笔宽、颜色、撤销、清空、保存与分享。截图固定账号、稿件、分 P 和截帧时间。
- `OnDeviceFrameOcrEngine` 在 iOS 使用 Apple Vision，结果按块选择、按顺序合并，可复制选中内容或带入本地笔记。不会上传截图。`VideoPostcardModels` 与 `VideoPostcardRenderer` 对应电影胶片、相纸与流光三种 1200 像素宽卡片。使用当前双语字幕、附近弹幕、短注与可选资料。可将时间点及文字带入本机或云端私有笔记草稿。PNG 导出、权限、笔压、触控、文本识别与排版均待测。

- 对照 `HotDanmakuPolicy`、`HotDanmakuBar` 和 `VideoPlayerSectionHosts`，按当前分 P 已过滤的普通弹幕构建索引。取包含边界的最近 15 秒内至少 10 赞的候选，按点赞、弹幕 ID 与原顺序排列，按 ID 和正文去重，最多显示三条。显示期间隐藏普通层重复项，点赞与跟发需要确认。默认开启，可在设置中关闭。触控与手势冲突、长文本、自定义全屏与账号反馈待测。

- 按 `VideoHdrPresentationPolicy` 和 `VideoPlayerSection` 读取当前视频的 PQ、HLG 传递函数。显示弹幕时 RGB 乘以 0.78，保留用户透明度。系统支持受限高动态范围预设，无法逐一指定上游 1.6、1.8、2.5 三种窗口高光上限。原生控件不推断可见性，画中画、投屏、轨道不明或无覆盖层时使用自动策略。切换画质时放弃旧轨道异步结果。真实 HDR 面板、原生全屏与路由切换待测。

- `UpPreviewSheet`、`UpPreviewSheetPolicy`、`PortraitVideoPager` 对应竖屏作者预览抽屉。接入用户资料、投稿、粉丝、获赞和关注操作。`getUpStat` 通过上游 `ApiClient` 生成。打开抽屉时保留当前页，收起后恢复交互。普通播放页仍沿用直接进入空间。作者信息缺失、弱网、关闭手势和关注结果待测。

- 对照 `VideoCommentBackToTopPolicy`、`VideoCommentCountPolicy`、`CommentPaginationPolicy` 和 `SubReplySortPolicy` 补回顶入口、评论计数、楼中楼稀疏页继续请求和已发回复的尾部暂存与去重。当前账号和稿件的服务端评论数可以覆盖旧值，包括 0。保留 iOS 现有 REST 排序参数，未等价接入上游 gRPC 游标和完整对话筛选。实际回帖和长列表定位待测。

- `VideoPostcardModels.buildPostcardNoteBlocks`、`VideoPlaybackViewModel` 和 `VideoNoteRepository` 对应截帧笔记交接。保留 CID、分 P 序号和总数。OCR 选择文字作为引用，批注和明信片区分引用与短注。云端只交接草稿，手动确认才私有保存，禁用公开发布。修正笔记数据重复解包，保留同一会话中的草稿，保存前重新读取云端比对。服务端无原子版本条件，其他设备在最后读取后写入仍可能产生冲突。没有实际读取或保存用户的笔记。

- 跟进 700 的 `SsdpCastClient`、`LocalProxyServer` 和 `VideoPlayerOverlay`。DLNA 每个会话独立跟踪启动、连续终止和失联时间，正常前台约每秒轮询一次，后台放宽到约五秒，持续失联约 30 秒时释放控制。投送成功后按对应请求确认，避免旧回调暂停其他视频。中转按实例隔离路径、接收端和轨道。iOS 仍可能在后台暂停。未验证真实电视的状态上报和断线恢复。

- 跟进 700 的 `SubReplyThreadRows`、`SubReplySheet` 和 `SubReplyDetailComponents`。楼中楼支持经典和树状模式，按父回复建立层级，孤立项独立显示，依可用宽度限制缩进，允许折叠分支。模式切换只对回复行短暂柔焦并恢复，低电量、热状态和减少动态效果时简化过渡。视频未加背景模糊。评论分页、父楼缺失与连续切换待测。

- 700 的 `PortraitPagerSwitchPolicy` 与 `PortraitVideoPager` 对应竖屏锁定。按 BV 和 CID 区分，屏蔽手动翻页和误触，允许已启用的自动完播切换。换分 P 和画中画时清理旧锁。`BiliTvBufferingIndicator` 与 `PortraitVideoCoverLayer` 使用原生进度指示器及当前主轨的 AVPlayer 访问日志，依据同一事件的字节增量和单调时钟计算，不包含独立音轨。仅在缓冲提示可见时采样，估计值标注“约”。未复刻 Android 动画资源，真实吞吐与触控待测。

- 按上游 700 `MiniPlayerManager.shouldPausePlaybackOnEnterBackground` 补齐「停止播放」下的独立听视频队列。进入后台、锁屏、后台切换全局设置或切换队列时，禁止被暂停的播放自动重新起播。保留当前会话的后台选择、手动画中画过渡和用户主动暂停。后台缓冲、蓝牙耳机恢复、锁屏操作与直播待测。

- 跟进 700 的 `FullscreenPlayerOverlay.rememberFullscreenRotationWait`。iPhone 小窗展开时如需转横屏，保留原输出至布局就绪、请求被拒或 450 毫秒超时。iPad、多窗口和无需旋转的场景不额外等待。只交接原有播放会话，避免重复请求方向。iOS 无折叠屏桌面模式对应路径。实际旋转锁、超时回调、退出恢复与画面连续性待测。

- 按 `AiSummaryFetchPolicy`、`AiSummaryRetryPolicy`、`AiSummaryUiPolicy` 和 `AiSummarySection` 区分服务端排队、传输重试、登录、无语音及不支持。排队和普通请求分别限制重试次数，没有正文但有大纲时保留内容。本地与电视跳转前核对账号、分 P、当前页面和播放控制权，交接到私有笔记时保留实际分 P 序号。异步返回、接口限流和真实草稿保存待测。

- 对照 `CommentTranslationPolicy`、`CommentGrpcRepository`、`ReplyTranslationViewModel` 和 `CommentMentionInsertPolicy` 加入评论翻译、原文切换和多选提及。确认后才请求 B 站 `Reply/TranslateReply`，仅提交内容类型和编号、回复编号，不发送评论正文或登录凭据。翻译结果按会话和内容区分。点击 @ 主动打开搜索并按光标插入。真实 gRPC 访问要求、中文输入法、光标位置和提及通知待测。

- `VideoDetailBackPolicy` 和 `VideoDetailScreenStateHolder` 对应自定义播放器返回动作。可选横屏返回先显示评论，再次返回离开页面且不主动请求恢复方向。系统或下一页仍可改变方向。竖屏、切换阶段、无评论时仍退出全屏，独立的影院模式先收起。返回箭头、Esc、无障碍返回和拖动关闭的交互待测。

- `RelatedVideoItem`、`RelatedVideoList` 和 `RelatedVideoCardLayoutPolicy` 对应相关推荐卡片。提供窄宽度布局、封面、发布日期、已知关注标记、复制 BV、稍后再看、队列和作者入口。独立总结绑定推荐的目标。原有本机筛选增加确认，不把本机隐藏冒充平台反馈。窄屏排版、真实账号和在推荐页切换总结待测。

- 按 `DanmakuTypeFilterPolicy`、`DanmakuComposerPolicy`、`DanmakuColorOptions` 和 `DanmakuViewportPolicy`，将渐变标记接入解码、显示、彩色过滤、发送面板和本地回显。新增竖屏弹幕区域选择。实际会员资格、渐变渲染、缩放后区域及真实发送均待测。

- 对应 `PortraitMainPlayerSyncPolicy`、`PortraitProgressSyncPolicy` 和 `PortraitDetailSheet`，普通详情与竖屏流之间传递当前 BV、CID、秒级进度和播放意图。对应 `PortraitDetailPresentationPolicy` 的共享路径，播放就绪且允许移动画面时，详情和竖屏复用同一 Transport 及现有音视频轨。用本次访问标识限制旧界面回调，返回时按最终 BV、CID、账号与播放归属决定是否可直接收回，无法移交时沿用快照恢复。独立竖屏入口保持原有流程。返回路径、画面首帧和声音连续性待测。

- `BpxSandboxRuntime`、`BpxPlayerTrackMergePolicy` 与 `DanmakuManager` 的播放轨道入口已接入普通和竖屏视频。内置简介脚本默认关，每份结果至多读取 64 个章节标记、1500 条字幕和 2500 条弹幕。保留官方章节及用户字幕选择，不给插件弹幕赋予服务端互动身份。换分 P 或切换互动节点时取消旧任务，无痕和锁定时不启动扩展。仅支持本机离线元数据权限和节选的清单格式，联网弹幕和完整 BPX 宿主仍缺。尚未编译运行。

- 对照 `LandscapeDanmakuComposer`、`DanmakuComposerPolicy` 与 `VideoPlaybackViewModel` 实现横屏输入和样式切换。普通弹幕沿用上游实际提交参数，UP 主关注指令单独调用 `sendCommandDanmaku`，不伪造本地普通弹幕回显。仅新增源码和待执行断言，未发送任何弹幕。

- 按 `EpisodeSelectionSheet`、`PlayerEpisodeMenu` 和 `CollectionSheet` 接入选集面板高度、侧栏、分区、定位与分享。通过 `CollectionEpisodeAccessPolicy` 对照可见行稿件，缺失的充电角标最多并行查询三个，同稿件不同分 P 共用，标记不改变播放权限。尚未运行界面。

- 按 `SpecialDanmakuSource` 和 `SpecialDanmakuIndexReader` 接入独立高级弹幕源。按当前播放窗口取数，限制来源、文件大小和服务器不支持范围请求时的回退读取，和普通分段去重合并。`DownloadDanmakuAssetService` 对应的新下载可选保存独立高级弹幕，缓存清单区分普通分段和独立文件，离线只读本机。原有缓存不自动补档。尚未验证 CDN 范围响应、实际弹幕时间、设备开销与下载中断。

- 按 `SubReplyDetailComponents`、`VideoCommentViewModel` 与 `CommentGrpcRepository` 接入「查看对话」。使用上游 `DialogList` 的只读 gRPC 请求，独立游标、跨页去重并保留本地回复，沿用播放器评论屏蔽和相关操作。未请求真实评论数据，分页、回复回写和返回位置待验。

- 对应 `BluetoothAudioExperiencePolicy` 和 `VideoPlaybackViewModel`，设备音效与音画偏移在本机按端口标识摘要保存，旧的分类偏移可继续读取。可选自动音质在耳机尝试 Hi-Res，外放有普通音轨时回退常规音质。自动切换不写入上次手选音质，手选优先到下次实际切换设备。iOS 蓝牙音箱和耳机的分类受系统限制，尚未验证物理设备、通话中断和曲目切换。

- 对照 `BluetoothAvSyncCalibratorDialog` 增加可选节拍校准器。每 800 毫秒显示一次短闪光并播放一次短提示音，按 25 毫秒步进调整至 ±300 毫秒，确认后应用。设备、会话或视频变化会阻止写入过期校准值。未验证不同输出设备的声音延迟、帧延迟和主播放干扰。

- `PortraitVideoPager` 的弹幕发送按实际提交时刻定位，临时保留本页的文字、关注选项、字号、颜色和位置。发送成功后清空文字及关注选项，播放会话、分 P、账号或锁定状态改变时清空草稿。未实际发送。

- 普通详情已有 `BasDanmakuOverlay` 按钮。竖屏连播现在共用同一套按下、抬起和遮挡判断，支持片内定位与确认后打开站内稿件、分 P 或番剧。目标查询绑定原来的账号、分 P、弹幕快照及跳转序号。使用内部播放页，保留原竖屏页的回退状态。原生 AVKit 控制器、旋转后的按钮命中和设备回退仍需实测。

- 根据 `BasScriptParser` 和 `BasLexer` 增加对象与数组模板参数的嵌套绑定。BAS 按钮可给出 BV 号，AV 和 BV 同时出现时需指向同一稿件。只解析声明式目标，限制深度和展开总量，拒绝循环和任意外链。复杂模板和画面点击仍待实测。

- 按 `SpecialDanmakuThermalPolicy` 分开模式 7 和 BAS 的温控刷新时间，分别计数。升温时按各层负载限在 60 或 30 Hz，严重发热时两者各限 30 Hz。回到前台重新读取热状态，降温、跳转、暂停及换源清除旧时间戳。实际刷新受显示链上限影响，耗电和设备温升尚未测量。

- `PlaylistManager`、`AudioModeMusicPlayer` 和 `MusicPlayerContent` 的听视频队列编辑。支持移动、下一首、移除及只保留当前项，保护播放中的条目。卡片菜单可插播，听视频页、自然播完与耳机下一首共用选曲逻辑。按视频和 CID 区分，稍后再看只变更本次快照，离线只读。未实际操作账号或测试播放连续性。

- 按 `PlaylistManager` 和 `PlaylistTransportPreferences` 区分自动结束、手动切歌和插播。随机播放记住已播项和回退顺序，队列编辑按条目键保留记录。自然播完时指定的下一首优先于单曲循环。离线收听仍沿用原流程。未实测蓝牙、控制中心或长队列。

- 按 `HotDanmakuBar` 和 `AnimatedCountText` 接入首次计数及后续变更动画。保留原先的命中区域、点赞与跟发确认，在条目离开和减少动态效果时取消动画。沿用上游普通详情和全屏入口。尚未验证不同刷新率设备和辅助功能。

- 按 `LargeScreenVideoLayoutPolicy` 与 `TabletVideoLayout` 适配横向、近方形与竖视频三栏窗口。侧栏支持四档宽度、默认页选择和已加载热评预览，独立保留分区阅读状态，预览不增加请求。分屏缩放、键盘弹出、滚动交接及实际设备画面待验。

- `BasDanmakuOverlay.activate` 对应的网页入口复用系统 Safari 视图。仅在明确选择后用结构化参数构造 `www.bilibili.com` 的稿件、剧集或季度链接，保留三位以内的有效小数。按钮文本和任意网址不参与拼接。切换媒体、锁定或更改账号后关闭。没有访问真实网页，网页能否按时间定位仍需实测。

- 按 `DanmakuExportCodec` 与 `CommunityDanmakuPackPolicy` 接入当前已加载的普通弹幕导出、系统保存和主动分享。排除高级弹幕、BAS 和本地回显。屏蔽规则支持本地导入与导出，未接社区服务。此处不覆盖整部视频的全量抓取。尚未实测不同格式与文件 App 的互操作。

- `NextWatchOverlay` 和 `NextWatchSuggestion` 对应的顶部提示在显示时固定候选，实际点击前重新核对。覆盖下一 P、合集、外部播单、待播队列和只点按打开的推荐。合集续播及预热按发布时间取下一集，浏览排序保留。暂停、切源、队列变化、实际完播时序仍待测。

- 按 `SubtitleControlModel`、`PiliSubtitleTools` 和 `PortraitSubtitleOverlay` 接入字幕位置锁、上下拖动、重置与控制栏避让。普通和竖屏偏移独立，幅度限制在画面高度的 ±30%。切换视频、账号与窗口时撤销旧手势。AVKit 层级、拖动与滚动手势冲突仍需设备验证。

- 按 `TabletVideoLayout.rememberSecondaryTabs` 接入队列、合集和 UP 投稿。固定三栏只追加队列标签，其他分栏按视频内容提供合集与投稿。`TabletOwnerUploadsViewModel` 与 `SpaceVideoPagingSource` 对应按 UP 和账号分开的发布顺序分页、去重、末页判断与重试。仅在打开标签时取稿件，未实际请求账号内容或实测宽屏滚动。

- 按 `PlaybackResumeNoticePolicy`、`PlaybackResumeFeedback` 与 `PartResumeNoticeChip` 实现保存位置到达提示和上次观看分 P。仅在视频可播放且主轨实际时间接近恢复目标时提示，默认 2 秒。跨分 P 提示默认 5 秒，按播放令牌、账号、BV 与 CID 限制，关闭后迟到的元数据不能覆盖。云端历史账号分离时不从主账号读取分 P 提示。同步、辅助功能、遮挡与跳转待测。

- 按 `CommentSearchLoader`、`CommentSearchWorkGate` 和 `CommentSearchSheet` 补视频评论搜索。沿用 iOS 的账号隔离 REST 页码，保留置顶、热评和内嵌回复，按屏蔽规则过滤。离开前台或查看结果时取消补拉，返回续读未完成页；关闭搜索释放结果。重复页、请求失败、计数不足和上限显示部分结果。上游 gRPC 游标、全部过滤折叠语义和动态变化中的评论总量仍有差异。未编译或实测。

- 对照 `ReplyCommentImageSaver` 和 `ShareImagePreviewSheet` 接入评论图片导出。按服务端分享许可显示操作，包含原文、作者、时间、投票摘要与配图，分页最多 10 页、48 MiB。只请求添加照片权限，番剧、动态与搜索列表不直接提供此入口。未编译及实测。

- 按 `AudioBarReturnPolicy`、`MiniPlayerManager` 和 `AudioNowPlayingBar` 接入标签栏播放条。正常停播返回只在内存保留恢复信息，用户点继续听时才入队。保留小窗、画中画、账号及隐私限制。暂不覆盖直播、临时队列和离线，不改变后台释放逻辑。未编译或实测。

- 按 `GestureLevelOverlay`、`GlassGestureLevelHapticPolicy` 和 `Md3GestureLevelHapticPolicy` 移植 21 格滚动刻度、越界回退和快速拖动触感合并。保留应用内音量与画面最低 10% 亮度，不改系统设置。未涵盖上游逐位模糊动画和键鼠反馈，未编译或实测。

- 对照 `ReplyPageControl`、`VideoCommentVoteCard` 和 `DynamicVoteDialog` 读取主楼投票卡、置顶与页面控制。按排序保留卡片，已投票优先于预选。限定主账号、同一投票和非无痕模式，提交仅在用户点确认后进行，不自动重发。依赖 REST 返回可选字段，尚无 gRPC 独有卡片支持。没有执行真实投票、编译或测试。

- 对照 `PlaybackCdnDiagnostics`、`CdnRegionPlugin` 和 `CdnRangeRequest`，手动按顺序测量不同视频节点各 32 KiB，仅接收有效分段响应，十分钟内复用结果。显示 AVPlayer 访问与错误日志中的数值，复制时不带媒体地址。测速协议仅指 URLSession 请求，无法据此推断播放协议。未运行测速、编译或实测。

- 按 `PlaybackLifecycleCoordinator` 和 `PlayerLifecyclePlaybackPolicy` 接入一次性前台恢复。要求同一窗口归属、登录域、媒体与音视频轨、音频输出及计时器状态。不会重载进度、改音量或覆盖用户暂停。直播、听视频和延时释放不在本批，未编译及设备实测。

- 依照 `VideoCommentRefreshContainer` 和 `VideoDetailInlineScrollRecovery` 接入内联评论刷新，手势必须从列表顶部开始，使用 iOS 弹性滚动和 72 点释放阈值。排序、账号、页面布局变化或开始离开时撤销刷新，切换全屏时中断未完成的折叠滚动。无新增封面过渡，未编译或模拟验证。

- 按 `VideoTriplePressState` 和 `TriplePressHapticPolicy` 补长按识别后 900ms 蓄力、六个渐强触感节点和松手回退。iOS 用 280ms 识别长按，轻点和长按分开，保留确认面板与辅助功能。仅对详情与竖屏操作生效，未接独立全屏顶部三连样式。未编译或执行真实互动。

- 按 `PlaybackPositionTimeline` 和 `SubtitlePositionTimeline` 补可见字幕时钟。结合 280ms 句尾保留、逐词或主副字幕变化安排下一次更新，播放中按 1～100ms 换算，暂停时等待事件。换播放器、切轨和拖动后重新取时，不改变播放器主监视器。未编译或实测。

- 按 `TopControlBar`、`LandscapeUpInfo` 和 `VideoPlayerOverlayVisualPolicy` 补全屏标题、在线人数、横屏作者信息及适应窗口的渐变与中心播放按钮。在线人数沿用设置和 30 秒间隔，切换视频、分 P 或账号隔离读取。只改自绘播放器，AVKit 系统控件维持原样。未编译或实测。

- 依照 `PortraitDetailSheet`、`PortraitDetailVideoListPolicy` 接入 75% 高度简介、作者预览、直播标记、标签与选集。优先稍后再看和推荐，列表最多 12 条，点击后接续当前队列。直播标记用 HTTPS 房间链接打开，不批量改写普通滑动队列。未编译或实测。

- 按 `PlaybackSeekController` 补在线定位的方向判断、500ms 容差与前台 2 秒显示锁上限。仍要求播放且缓冲超过 450ms 时显示定位提示，保留 AVFoundation 的缓冲和恢复机制，不强制调用播放。超过 5 秒无更新且偏差至少 3 秒的自绘时间轴手势撤销。冷启动、离线、外放和自动片段跳过保持原路径。未编译和播放实测。

- 参考 `PlaybackReleaseScheduler` 和 `VideoPlayerState`。普通详情交还播放权后，停止媒体和观察任务，将不再使用的播放器与后续播放实例隔离。以列表可见项与滚动事件替代 Android 绘制监听，空闲 120ms 后释放，普通等待上限 600ms，滚动中 1500ms。最多保留一组旧轨，切账号、退后台及内存压力立即清理。小窗、系统画中画、听视频与投屏沿用原有交接路径。未编译或实测。

- 按 `PlaybackUserActionTracker`、`PlayerOverlayModels`、`VideoPlayerOverlay` 接入播放问题记录，缓冲 10 秒、就绪后无首帧 5 秒、操作无响应 2 秒时提示。使用现有 AVPlayer 观察循环，前台当前播放窗口有效时才计时。发布默认开、调试默认关，事件仅在本机内存，不复制影片标识、完整地址或登录信息。自绘播放按钮可记录意图，系统 AVKit 独立按钮无法捕获点击，未编译或实测。

- 对照 `VideoPlaybackViewModel.previewSponsorContribution` 和 `VideoPlaybackPolicies`，已校验的 skip 草稿可在原播放器预览。预览期间暂停自动片段与 AB 循环干预，定位最多等待 8 秒，跳转后展示 1.25 秒，原本暂停则重新暂停，片尾避免自动重播。切换账号、曲目、手动暂停或拖动后不再调度旧请求。没有调用投稿或验证播放。

- 按 `PiliPlaybackOrder`、`NextWatchSuggestion` 和 `PlayInOrderNextPolicyTest` 分开管理 BV 方向与合集显示顺序。本次播放按 BV 记住最多 128 项，切换账号或结束会话时清除。保留合集按发布时间续播，未把切换方向应用于离线、竖屏、听视频、稍后再看专属模式。未编译或实测。

- 按 `PlaybackOrderSelectionSheetPolicy` 和 `PlaybackOrderDisplayPolicy` 接入自绘及系统全屏菜单，保持已有存储值，播放完成与预加载使用相同开关。稍后再看不再强制把自动模式改成顺序播放。定时结束和当前互动优先。未编译或实测。

- 移植 `PluginPollingPolicy` 与 `SponsorBlockPlaybackSession`。在线正常播放以 750 毫秒和 400 毫秒进度差过滤重复采样，进入或离开区间、暂停恢复和用户定位优先。自动跳过后 3 秒内保留进度，随后检测超过 2 秒的回拉。撤销保留本次消费记录，单次跳过和离线逻辑独立。未编译或实测。

- 按 `SponsorContributionEditorState` 和 `SponsorBlockPlaybackSession` 区分本地保存和社区结果。混合模式本地保存后立即更新本集，社区失败时保留同一份投稿，可手动确认重试，切账号、视频、分 P、离线或设置变化后禁止沿用。仅社区投稿失败保留编辑内容。未实际投稿或编译。

- 按 `PlayerSponsorSegmentsPanel` 补毫秒范围、完整类别、跳转目标及反馈菜单。向后跳过会重置后续片段状态并保留本次跳过。修正章节和 UP 规则生成的片段只写本集覆盖记录，离线社区片段不能投票，社区整段标记不能改类。未实际投票或编译。

- 移植 `LocalSponsorDetector` 的官方章节和 AI 提纲识别，优先使用手动记录，保留时长、重合、屏蔽与置信度约束。已打开的总结可更新同一播放会话，迟到章节不重发社区请求。按视频、分 P、账号和设置隔离；离线仍只读缓存。未实测或编译。

- 移植 `LocalSponsorDetector` 字幕规则。4～8 秒短段需同时出现开场、推广后续和回到正题；常规段限制 165 秒，末尾另按最后四分之一识别互动和片尾。优先复用播放器中的官方轨，识别在后台执行，并按账号、视频、字幕会话和设置隔离。未联网实测或编译。

- 按 `LocalSponsorDetector` 移植评论时间范围、单点聚合、点赞和置顶权重，使用 `CommentRepository` 的旧版热评参数。中段单点在 iOS 用同一始末时间的 POI，避免被当作跳过区间。提供独立开关，离线与隐私模式不新增读取。未编译或实测。

- 移植 `LocalSponsorDetector` 弹幕来源与评论联动。复用同一会话普通弹幕，最多六段、每批三段，不移动播放窗口，不用整页 XML。检测限制和账号变化会终止后续读取；活动商品仅标位置，已有赞助范围时不重复标出。未编译或实测。

- 接入 `PlaybackPostLoadPlan` 时序。保留标签和互动请求立即发起，播放器信息 150 毫秒、作者卡片 450 毫秒、扩展和定时心跳 900 毫秒。切换互动分支重置起点，已等待完的任务不累加延迟。尚未测量首帧和网络时序。

- 按 `OnlineCountPolling` 和 `VideoOnlineCountVisibilityEffect` 接入播放引擎内的单个刷新任务。首次请求最早在播放起点 1.5 秒后发出，后续每 30 秒刷新，最后一个界面退出会取消等待。保留同一播放的最近值，服务明确拒绝时停止。未编译或实测。

- 按 `VideoPlaybackViewModel.loadFollowingMids` 和 `ActionRepository` 接入推荐视频的关注标记。当前播放出现推荐后最早 450 毫秒发起，每页 50 条、最多四页，10 分钟内复用。旧操作版本和旧账号结果不回填。名单缺失不决定能否点击关注。未登录实测或编译。

- 按 `ContinuousPlayerTransitionPolicy` 和 `VideoDetailBackPolicy` 接入全屏按钮、返回、键盘和滑动退出。复用同一控制器和已有旋转超时，按请求区分过期拒绝回调。原本横屏、同窗竖屏、iPad、系统 AVKit 全屏保持各自行为。未编译或实测旋转。

- 按 `LargeScreenInWindowFullscreenMotion` 在原 AVKit 宿主外应用独立的两轴比例、中心偏移和圆角。按同一窗口和播放键冻结几何，完成回调只结束自己的过渡。退出时侧栏延后恢复。未编译或测量真机动画。

- 按 `DetailRelatedVisibility` 和 `FullscreenRelatedVisibility` 同步推荐区与全屏面板，默认开启。隐藏时不显示推荐卡片、加载提示和推荐栏，原来选中推荐的平板回到评论或笔记。现有 `VideoUpNext` 只存用户主动加入的队列。未编译或实测。

- 对照 `PlayerUpNextAndDrawerOverlays` 和 `PlaylistManager` 接入全屏外部列表，逐项显示当前、受限和可切换状态。切换时重新确认播放会话、账号、隐私锁、索引和视频，不把外部列表写入手动队列。未编译或实测。

- 同步 `VideoDetailPlatformPolicy` 和 `VideoDetailScreenStateHolder` 的切屏进度策略。只在播放或带播放意图的缓冲时记录正进度，三秒内复用原时钟、同一视频与宿主恢复一次。系统控件的时间跳变使旧记录失效。未编译或实测。

- 对照 `PlaybackPostLoadPlan` 和 `PluginPollingPolicy`，仅推迟在线常规轮询，首条数据、更新、回退和片段边界不等待轮询窗口。离线仍沿用本地采样。未编译或实测。

- 导入上游 `smart-player-control.bpx.js`，按 `BpxPlayerControlHost` 接入播放事件、倍速和跳转。仅执行内置示例的必要事件，控制动作间隔 1.5 秒，3 秒内过滤临近跳转。独立保留手动倍速偏好。未编译或实测。

- 支持 `player.control` 单挂载、显式处理函数和五种播放事件。复用本地受限脚本环境，按权限分别提供视频编号、进度等字段，在同一会话内处理限速、暂停、跳转和提示。播放结束后仅允许提示。网络、存储、复合挂载与自定义设置暂不支持。未编译或实测。

- 对照 `BpxSettingsPolicy` 和 `BpxSettingsRenderer` 写入扩展配置与运行时类型转换。仅向脚本提供当前可见字段，旧安装记录沿用清单默认值。本机播放扩展仅支持非敏感字段，暂不支持密钥、复合挂载、存储与联网。未编译或实测。

- 按 `DanmakuManager.snapshotExportableDanmaku` 将普通扩展轨道并入弹幕导出来源。缓存回放、无痕、扩展版本变化时排除旧扩展轨道。仍按已加载数据导出，不额外请求未加载的分段。未编译或实测。

- 按 `PlaybackTransitionPolicy` 与 `PlaybackFirstFrameTracker` 补入媒体源切换期的目标位置。沿用现有在线跳转的有限等待和会话标识。暂停到达目标可正常显示，后台与投屏接管时释放界面等待，手动回拖保留原方向判断。未编译或实测。

- 依照 `VideoPlaybackPolicies` 和 `OfflineSponsorPlayback` 区分在线手动跳过与本地暂停。片尾跳转回调和 AVKit 结束通知共用一次完成标识，保留正常的定时停止、重播和连播决策。未编译或实测。

- 接入 `SponsorBlockInsightPolicy` 与 `SponsorBlockInsightSection`。仅记录普通在线播放的实际跳过操作，按片段长度计算节省时间。无痕、隐私锁和关闭记忆进度时不新增。统计分享由用户主动操作，不上传跳过记录。未编译或实测。

- 按 `SponsorBlockDailySummaryWorker` 与 `SponsorBlockInsightPolicy` 移植。iOS 缺少 Android 周期任务的精确定时保证，改用当日有记录才安排的本地通知，时间默认 21 点可调。更新账号、无痕状态、清空或新增记录时重算。不会自动申请权限或注册远程推送。未编译、未发送通知。

- 按 `SponsorBlockPlugin` 与 `PlayerOverlayModels` 接入颜色覆盖和默认标记范围，兼容既有全部、仅赞助和隐藏偏好，整段标签不会铺满进度条。未编译或实测。

- 同步 `SponsorBlockServerRouter` 的备用地址归一化、优先顺序与节点池隔离。自定义备用列表取代自动备站，默认主站未指定列表时保留原备站。旧版主站可直接查询，备用站只按哈希前缀读取。未编译或联网实测。

- 对照 `SponsorBlockPlaybackSession` 与 `SponsorBlockRepository` 加入可选远程片段计数。仅向用户保存的 HTTPS 来源发送该条 UUID，不带用户 ID、视频编号和本机历史。无痕、离线、本地片段和过期会话不触发。没有实际发送或联网验证。

- 按 `MiniPlayerOverlay` 对齐贴边动画、释放提示、手柄拖拽与默认尺寸。保留原输出，尊重减少动态效果，进入画中画时隐藏小窗。未编译或实测。

- 蓝牙断连记录只在同一播放对的两秒内使用一次，通话回到媒体输出时对正在播放的音视频淡入。音频路由稳定 150 毫秒后再应用自动选轨，保留同一设备短暂中断前手选的音质。尚未编译或连接真机耳机。

- 合并平台列出的档位和当前 DASH 实际轨道。缺流时显示权限提示或当前视频不可切换，已返回的可播轨道优先。手选只接受同一音画对上的精确档位，选轨、拖动或 CDN 切换中不可重复换画质。单个 durl 不显示画质切换。上游 App API 冷却条件已写入策略，当前 iOS 接口无对应的冷却信号。未编译或实测。

- 本次竖屏后台播放选择限当前 BV。后台支持分 P、合集和列表连播及循环，前台对齐最后播放的条目，避免旧滚动状态覆盖新位置或自动恢复用户的远程暂停。尚未编译，锁屏播放、蓝牙控制和前台定位有待真机验证。

- 画质或编码回滚后显示失败原因、目标档位和原档位，可在播放设置中关闭、只提醒一次或启用诊断。用户主动关闭才记录已读，关闭只提醒一次后清除此记录，已读状态不随设置备份。未编译或实测。

- 按上游区分手动、按住和双指方向的提示，补充隐藏、大小和透明度设置、导入和导出。保存倍速遵循播放调整记忆选项，临时音质回退不保存为用户偏好。未编译或实测。

- 等待已有补档及首帧或暂停就绪，同一响应与音画对才显示首播降档说明。仅当返回中含权限标记且账号状态明确时提示权限要求，脱敏导出不附账号状态。未编译或实测。

- 从外部列表进入竖屏时保留队列顺序和分 P，联动前后台连播设置。返回详情仅同步已确认条目，队列外链接独立打开。队列为进入时快照，尚未编译或实测。

- 按上游长按锁速引导的范围、已请求标志和 5 秒时限接入。画中画、切源和强制取消时隐藏，隐藏配置仅从偏好或备份读取。原生全屏触点及辅助功能未编译或实测。

- 手动画中画等待同一会话与音视频对就绪、定位结束和独立视频层出帧，切集后不继续旧请求。自动画中画遵循本次后台选择及正在播放的画面。画中画交接期间不再启动手动换轨。未编译或实测。

- 省流量优先于自动最高和手选高档，首播请求 480P 或更低。按上游 `Dash.getBestVideo` 和 `findClosestTarget`，只返回高档时选最低可用档并写明流量风险。自动模式区别于 127 和 129，普通及竖屏预载区分模式。后续增加可选 DASH 自适应换轨，见上文，未编译或实测。

- 锁屏与耳机上一条和下一条使用由详情带入的列表、稍后再看、分 P 和合集。普通竖屏推荐流不作为远程队列。后台切条时使用播放中条目定位，返回前台时不覆盖其后的暂停。未编译或实测。

- 正在换源定位时用目标进度和实际进度中较新的一项记录全屏转场，等两轨定位结束并显示首帧后才修复意外回退。手动拖动、暂停和换集取消旧记录。手动画中画仍在前台准备时保留定位等待。未编译或实测。

- 默认请求独占音频，关闭后使用系统混音选项。系统中断结束后需同一播放归属、系统允许、未锁定、未结束且后台条件允许才能恢复。暂停状态安装媒体时不主动请求音频焦点。混音受系统和其他应用影响，未编译或真机实测。

- 默认关闭。打开后仅在活动的 iPhone 自定义详情页读取倾斜方向，使用上游三档阈值和 500 毫秒横竖切换间隔。手动进入后先等手机真正横放，手动退出后先等手机回正，倒置不触发退出。动作数据不保存或上传。系统可拒绝旋转请求，仍待编译及真机验证。

- 普通视频同会话切分 P 时沿用实际生效的档位。切换还没生效时保留上一个档位，当前档不可用则按实际流选择。四个菜单可点选当前档查看提示，新档确认生效后才提示成功，不改全局画质偏好。未编译或实测。

- 仅针对明确传入的队列。耳机、锁屏和前后台连播共享随机顺序，展示和上下滑动保持原顺序，成功加载后才记为播放。历史保留在当前详情和账号会话，重启后不恢复。未编译或实测。

- 按网络分别设置默认画质。普通视频默认 Wi-Fi 1080P、移动数据 720P，升级时保留先前较低的移动画质。未识别 Wi-Fi 时使用移动档位，只有明确蜂窝网络才触发仅移动省流量。竖屏预载和配置备份同步支持，未编译或实测。

- 对照上游 74e9408ba，缓存续传检查响应范围、实体、总量和文件边界。已确认截断的待完成轨道可重新下载。已安装的缓存只读检查，不自动删除，AVPlayer 自有缓存由 iOS 管理。缺少长度和容器边界时仍依赖系统判断。未编译或实测。

- 按上游 1c496ea9d 和 cc9c1b746 先锁定手势主轴。上下滑 22 点收起，左右滑超过 64 点切曲，悬浮球可拖动、换边和点按还原，键盘和冲突页面避让。紧凑播放栏和独立播放条分开处理。位置仅当前会话保存，未编译或实测。

- 对照 3d52b807c 和 633a20e11，普通、全屏、竖屏共用弹幕样式。自动模式每 650 毫秒采集缩小后的帧亮度，按 0.62 与 0.48 阈值切换。可设 0 至 5 级描边，BAS 和高级独立画布保留原样。直播弹幕叠层另行移植。未编译或实测。

- 对照 d8b914b68，队列与底部播放条避免订阅高频进度。现有歌曲来源的 LRC 支持时间轴、行与词段高亮、原文和点击跳转。未增加外部搜词或新翻译来源，未编译或测量性能。

- 对照 57ae9a161 和上游后续合并，重播时刷新普通弹幕时间轴、特殊弹幕调度和官方蒙版窗口，取消旧窗口的任务。同一段的在途请求、屏蔽和撤回记录继续有效。未编译或实测。

- 按上游 10787a47e，编辑草稿与确认保存分开。本次会话内保留草稿，切换账号清理，追加后能撤销未修改的尾部。冲突时展示差异并由用户选择，保存结果未确定时先核对。没有实际保存、上传或运行测试，未编译。

- 对应上游视频伴读的兼容文本请求、上下文预算、字幕截取和时间戳。只使用用户配置的 HTTPS 模型端点，密钥仅本机钥匙串保存。拒绝重定向、凭据文本及过大响应，不传 B 站登录状态。未发起模型调用或目录请求，未编译或实测。

- 伴读按视频分 P 和账号隔离，显式发送前展示目标主机和上下文范围。支持最近六轮已完成对话、按进度截取字幕、切换字幕轨、更新播放位置、停止生成、新对话、跳转时间点、查看官方总结和手动追加可编辑笔记草稿。切换视频、账号、模型或锁定时隔离旧对话。不自动提交笔记。未发起对话、未编译或实测。

- 视频伴读按上游限制附加两张图片，按提交时的进度截取字幕。支持系统选图、单帧提取、缩放压缩、移除和取消。图片不进入历史、笔记或后续请求。模型兼容性只给提示。未编译或联网实测。

- 视频伴读新增 6 个内置技能和最多 24 个自定义技能。按账号本地保存，可手动指定、停用或按提问匹配。仅向本次伴读添加所选文字指令，不发起工具调用。未编译或实测。

- 伴读读取增量事件和普通 JSON 响应，跳过推理内容。只将完整回答纳入后续上下文、跳转和笔记。中断或取消时清空预览，不以兼容为由重复发送收费请求。尚未编译或连接模型。

- DLNA 和 Google Cast 发送仍须在前台确认。将收到投屏结果后的本机暂停操作绑定到原请求，处理切后台、关闭选台面板和延后确认。仅设置 DLNA 地址不会暂停。切集、换输出、拖动和本地播放意图变化会撤销待办。尚未编译或连接接收设备。

- 直播普通文字弹幕进入原生播放画面，随直播会话、前后台和输出状态切换。上游不将历史、醒目留言和系统通知混入滚动文字。当前颜色、描边和显示偏好仍共用方向设置，暂未接入表情位图、点按或画中画弹幕。尚未编译或进入直播间。

- 按账号把最多 2,000 个 UTF-16 单元的伴读提示与模型配置保存在本机钥匙串，附加前可在详情页展开查看。建议只填入编辑框，用户手动发送。仅复制已完成的回答至本机剪贴板。尚未编译或调用模型。

- 按上游章节面板补缩略图、时间范围、当前项定位、进度标记和触感。切换视频、分 P、投屏会话或播放轨道后，失效的菜单不会跳到新视频。未编译或实测原生全屏。

- 跟随窗口焦点和画中画、外部播放、中断状态更新传感器观察周期。恢复时清除旧的方向采样和防抖时间，保留手动方向锁定。延迟设置方向前再次匹配播放会话、窗口和输出。尚未编译或实测。

- 按 701 的 BpxSandboxRuntime 识别同一份本机扩展的 player.track 与 player.control。分别选择函数、裁剪输入、限制时长和处理结果。安装时默认关闭，不支持联网、持久化或其他挂载，未编译或实际加载扩展。

- 根据 LiveRoomPreferences 及 DanmakuSettingsStore 区分播放窗口方向和全屏状态。文字颜色、描边、行高和区域共用。未设置的直播参数沿用现有偏好，不改普通视频全局参数。未编译或直播实测。

- 增加离线 detail.companion 入口，按优先级排列。允许与本机轨道、控制挂载并存。脚本只在点开后运行，按授权提供公开元数据或前 320 行站内字幕。支持本地文本、时间列表和表格，外链、表单、图片、托管 AI 等仍不执行。未编译或加载插件。

- 支持 interactive-guide.bpx.js 对应的本机按钮和列表回调。固定原始处理函数和视频信息，禁止回调与跳转混用。每次会话最多 12 轮，失败保留原内容，取消后忽略迟到响应。多级页面、表单、图片和托管 AI 仍待移植。未编译或执行插件。

- 面板支持 push、replace 和 pop，保留上游的 8 层历史。顶部和文档按钮都能回到上页，返回不会重新运行处理函数。窗口关闭或会话失效丢弃页面。未编译或执行扩展。

- 按 BPX 上游实现 1 至 16 个表单字段、默认值、必填与选项校验。提交内容按 UTF-8 限制在 4 KiB 内，计入当前面板的 12 轮交互。同一面板内保留编辑内容。尚未编译或实际执行扩展。

- 实现 action.menu 清单与详情、播放器更多入口，按优先级和脚本标识排列。按点按时的视频及当前分 P 构造上下文，播放位置单独授权。结果可带消息、交互面板、复制提议和外链，剪贴板及外链需用户主动确认。未运行脚本或编译。

- 按 BPX 的图片卡片和域名限制移植。图片由宿主单独获取，仅接受授权的 HTTPS 主机，限制地址、体积、重定向和响应格式。脚本仍不能直接联网。混合指令不执行。未编译或请求远端图片。

- 将卡片、相关推荐和评论操作绑定到实际选中的一行，主评论、子评论、会话和搜索行复用入口。开启无痕模式、账号切换或来源变化后不再复用之前的动作。非播放行不允许跳转当前播放器。未编译或实际操作扩展。

- 增加 BiliPai.storage 的 get、set、remove 和 clear。应用校验分区、每条 64 KiB 与每个分区 128 键限制。提交前检查原会话、扩展修订与数据是否已改变。只保留本机数据。未编译或实际运行脚本。

- 按 BpxLifecycle 识别 BPX 2 的生命周期订阅，单独投递 onEvent 并设置 2 秒上限。关闭、账号变化、锁定和无痕模式撤销过期任务。安装仍默认关闭，停用时不运行，未编译或实际运行扩展。

- 对照 BpxPolicy 和 BpxInstaller 的本机更新语义。完全相同的文件保持原状，拒绝其他标识、降级和同版本换源码。不同内容的未签名新版经明确确认后使用独立存储与默认设置并保持关闭。未编译或导入真实扩展。

- 按 701 的 video-bookmarks.bpx.js 移植视频书签、近两秒合并、编辑、删除、最近 60 个视频、Markdown 与手动 Webhook。iOS 新增原生存储，按主账号隔离，最多存 127 个视频，移出最近列表仍可在原视频查看。每个 BV 共用一组记录，跳转作用于当前分 P。同步地址和可选令牌保存在设备钥匙串，逐次确认后只向指定的公网 HTTPS 接口提交本视频数据，不给脚本网络权限。未编译、未真实发送。

- 参照 PortraitPageSupplement 和 PortraitVideoPager 将高能进度条接入竖屏，沿用普通播放的开关。只加载已停稳且有首帧的当前分 P，官方数据不可用时沿用弹幕密度回退。详情借出引擎时停止取数，竖屏复用已有结果。仍限制在 24 小时内，未经运行验证。

- 内置 701 的 menu-notes.bpx.js，使用同一套权限确认与手动启用流程。安装和更新后首次明确启用才按订阅顺序投递 installed 或 updated，再投递 enabled。旧记录不推断初装。每次回调限 2 秒，失败或取消不补发，未实际运行。

- 按 VideoPlayerMenuEntries、PiliPlayerMenuSession 和 PlayerMenuEditor 补充自定义全屏菜单中的稍后再看、视频笔记、重载、举报、CDN、音质、编码和弹幕设置。普通视频重载时保留当前分 P、位置和播放意图，举报只打开官方页面。系统原生全屏不共用该菜单，未编译。

- 参照 comment-formatter.bpx.js 和 BpxComposerPolicy 加入评论与回复草稿的本地预览、时间轴排版、剧透预警、标点清理和撤销。只提供内置原生处理，尚未开放通用 comment.composer 扩展，未运行。

- 按 AdaptiveDashTrackPolicy、VideoPlaybackUseCase 和 SettingsModels 添加默认关闭的 DASH 自适应画质。普通视频首次按自动模式选轨，保留同档不同码率，限制在起播档位和设备支持的同一编码族与动态范围。主轨和当前独立音轨需有完整字节范围。保留现有音轨选择、播放意图、进度和回滚。AVPlayer 通过换轨近似 Media3 的自适应播放，非逐段无缝切换。播放中等待、低缓冲和持续富余分别按 2、3、10 秒采样窗口判断，升档冷却 20 秒。仅凭实际传输增量允许升档，缺少日志不升档。手动选档或编码变更成功时停止自动调档，自动换轨失败时排除失败的候选。未编译或实测。

- 按 CommentContentProjection、AiReplyFilter 和 RepeatedReplyDetector 接入主楼、预览、子楼、对话和定位回复。疑似 AI 默认按本地规则折叠，另可隐藏。重复长评折叠默认关闭，按同一视频、15 分钟窗口及至少 3 位作者判断。UP 主和本人豁免。搜索与平板紧凑预览已使用同一过滤规则。可选模型和命中历史仍待移植，未编译或测量误判率。

- QualityMenu 的当前画质提示已接入详情、自定义全屏、竖屏和 AVKit 菜单。可点当前项锁定，手动指定 CDN 成功后也停止本次自动调档。自动调档具备候选时不重复弹出弱网降档提示。未运行。

- 对照 Android 701 的 CommentGrpcRepository、CommentRepository 与 VideoCommentViewModel 接入视频主楼 MainList、楼中楼 DetailList、时间和热度排序。主楼首屏允许在传输或解析失败时改用 REST，按回复数直接用旧列表。后续页固定来源，区分游标和页码，自动探测空页有上限。未解释的首屏空响应有评论数依据时延迟 350 毫秒再读一次。保留关闭、投票、置顶和账号状态。属地补查总预算 4.5 秒，按楼层匹配，搜索不发补查。搜索与平板预览沿用正文过滤，刷新首屏的只读文字预览只存内存，按视频、会话及排序分开。仅移植源码和编写待执行用例，接口、设备和实际账号效果未验证。

- 普通视频四处画质菜单可选“自动（本次播放）”，手动档与自动降档分别记录。同一 BV 续播已知分 P 时保留档位和配音偏好，只有确实缺少所选配音才回默认。省流时按真实可播放档位收窄范围，保留可用的手选 CDN。换源或在听视频和视频间交接时只继承系统中断状态，不继承旧媒体的恢复指令。AirPlay 或 HDMI 因系统配置变化退回扬声器时暂停本机。竖屏支持章节列表、跳转与拖动预览，复用同一会话的热度和已加载弹幕分段。书签后台读写，编辑、删除和清空绑定原版本，快速标记保留点击时的进度和最新笔记。全部为待编译源码。

- 系统 AVKit 全屏在播放设置加入“视频与弹幕”，沿用全屏菜单顺序与隐藏项。按可用性提供已加载弹幕的搜索、时间跳转、详情互动、发送和设置，也可打开稍后再看、笔记、播放信息、封面、缓存、剪辑、定时与重载。视频举报只打开官方页面。操作按详情页、轨道、视频和账号隔离，弹幕草稿只在当前系统全屏会话内留存。画面点选另见下文。原生弹窗布局、登录和写操作均未运行。

- 对照 VideoPlaybackViewModel 和 AdaptiveDashTrackPolicy，自动切档尚未确认时允许手动选中目标、退回原档或另选一档。切换沿用最新定位与暂停意图，按媒体、账号、清单、输出和音画轨道排除迟到采样。同一语言下自动重选避开失败规格，仍可手动重试。

- 对照 MiniPlayerManager 和 MainActivity 分开处理系统及手动画中画。进入请求和系统确认分开，过期请求不能暂停新播放。已打开的小窗可沿用同一播放器切集，还原详情限定当前账号、页面和音画轨道。尚未实测 AVKit 回调顺序。

- 对照 DanmakuManager.captureTap、DanmakuClickPolicy、HotDanmakuPolicy 和 BasDanmakuOverlay，为系统全屏接入触下捕获、单击确认、普通弹幕详情、高赞点赞与跟发确认。高级弹幕时间点可定位，站内链接展示目标后按用户选择在当前播放器或官网打开。无痕、离线不打开链接。双击、长按、拖动、转屏与切源丢弃未确认选择。系统控件命中、读屏和弹窗层次仍待设备验收。

- 按 PortraitVideoPager、PortraitPageSupplement 和 PortraitMainPlayerSyncPolicy 区分滑动经过的页面与停稳页面。列表变化后丢弃旧几何，页面借用与归还进度按播放实例、分 P 和账号隔离。字幕与章节只交给对应的停稳页，取消不写成加载失败。尚未实测旋转、翻页及字幕网络请求。

- 按 SentCommentReplyStore、VideoCommentViewModel、VideoCommentPagePreparation 和 ReplyPreviewReactionViewModel 合并当前视频评论页已确认的发送、删除与赞踩。首屏刷新、补查、楼中楼与对话不应用旧数据撤销同一页已确认的操作，游标保持服务端语义。未接跨页面销毁后的全局写入缓存。

- 按 ContentFilterHistory、ContentFilterRules 和 CommentContentProjection 接入评论命中历史。主楼、子楼、对话、可见搜索和紧凑预览中的过滤原因可在评论设置查看。上限 100 条，内存警告、切换账号、锁定与无痕切换时清空。排除 UID 只跳过 AI 识别。没有引入外部检测服务，未使用真实账号执行任何写入。

- 按 video-bookmarks.bpx.js 的单 BV 记录和全局索引拆分书签编辑版本。编辑、添加和删除单条不再因其他视频的已知写入失效。同 BV 改动、来源未知的归档变化、整视频清空和同步确认仍检查原版本。未改变归档格式，未联网同步。

- 按 ViewPointSegmentBar 与 VideoPlayerProgressContent 加入带标题的分段章节、播放进度填充和可选的常驻条。自定义控件按空间决定是否展示分段标题。常驻条底部按实测高度向字幕预留空间，置顶时避开提示。系统播放器沿用章节面板与原有内嵌标记。字幕位置锁定后仍保留可见区域，点到字幕不选中下层弹幕。布局和手势均待真机确认。

- 按 SubReplyDetailComponents、SubReplySortPolicy 和 VideoCommentViewModel，在搜索与深链的目标回复实际出现后只定位一次，高亮 1.4 秒。每轮最多读取 3 个分页批次，之后由用户决定是否继续。手动滚动、切换排序、刷新或账号切换取消旧定位。未接入定向回复 RPC 和折叠树自动展开。

- 按 HeuristicScorer 和 DualEngineReplyDetector 加入可选的逐条评分，沿用上游确定性规则、前缀清理与保护条件。得分达到 3 时按回复编号标记，默认保留原作者规则。上游未随仓提供模型包和词表，Android 的 ONNX Runtime 与 JNI 不能直接用于 iOS。没有模型推理、下载或外部评论分析，未达阈值的评论不会被该评分拦截。

- 投屏接入换电视、同机重投、投屏清晰度、未确认定位的手动重试和停止后本机续播。换机仅限不同 DLNA 设备，发送暂停给原机前要认出原媒体。电视返回 SOAP 错误时只显示设备错误码。线路只提供单档时没有切档菜单。Google Cast 仍依赖未链接的 SDK，电视兼容性未实测。

- 蓝牙通话结束后，系统允许恢复但通话输出尚未解除时限时等待。换设备、换账号、主动暂停和输出迟迟未恢复时不抢播。睡眠定时按固定淡出窗口调整音量，增加自定义时长和深夜提示。切到同一内容的听视频保留倒计时或播完暂停，播完暂停优先于 AB 循环。iOS 挂起时不能保证准点执行，恢复或再次播放前补判到期。

- 评论定位接入详情查询，按实际根楼顺序翻页并展开挡住目标的折叠分支。自动查找每轮最多三个分页批次，仍未定位时可手动继续。首屏返回 12006 时只保留已确认的只读目标。手机与平板侧栏共用阅读位置，全屏抽屉单独记录。栏宽变化后按评论和行内偏移重新定位。

- 普通在线视频评论编辑器接入本机 BPX 草稿工具，支持文字、颜文字、常用语和经授权脚本的候选，能预览、确认及撤销。支持已启用的本机 .bpx.js，未移植图片贴纸、纯 JSON 包、评论脚本持久存储及托管模型。

- 视频书签详情支持跳到原时间，未保存的编辑会先要求确认。复制单条 Markdown 时按当前分 P 生成时间链接，视频索引标明当前视频和 BV 号。书签详情沿用 video-bookmarks.bpx.js 现有来源，本次不涉及 menu-notes.bpx.js。

- 起播和切换分 P 时持续读取网络类型与低数据模式，取得播放地址和历史后按当前网络从本次响应选择画质。Wi-Fi 预热的受限媒体不交给蜂窝网络。自动档按网络费用、低数据模式、节流设置及倍速隔离吞吐量样本。手动锁档保留，重新获取地址时丢弃配置已变的响应。切档仍会重建 AVPlayerItem，未实测连续性。

- 竖屏进度条按停稳页面、手势、轨道和窗口位置绑定拖动预览。高度变化和左右安全区交换时，即使可用宽度相同也取消旧拖动。旧缩略图请求不能推进下一条视频。

- 系统全屏的普通发弹幕面板会暂停正在播放的视频，发送、取消或下滑关闭后只允许原面板恢复一次。手动操作、跳转、切换分 P 或输出、退后台、定时结束都会取消恢复。已有草稿可继续编辑，跟发不改普通草稿。本项仅涉及系统全屏。

## 0.8.54（183）联合投稿创作团队

- 对照 `VideoInfoDisplayPolicy`、`VideoInfoSection` 和 `UserAvatarCornerMark`。普通视频有有效创作成员时，播放页用横滑成员栏代替重复的主 UP 与折叠名单。主 UP 优先，其他创作成员按首次出现排序。保留直播导航、计时器、分区与声明。展示成员职务、认证及会员标记，资料缺失时只从同一成员补充。仅有联合投稿标记时不生成成员。
- `UserActionRepository`、`ActionRepository`、`ListModels` 与 `FollowActionConfirmation` 对应独立的成员关注状态和取消关注确认。主 UP 使用既有稿件关注状态，其他成员按会话和 MID 区分。主 UP 和其他成员写后均查询一次，不能确认时提示重新查询。空间或关注列表变更关系后，播放页旧确认失效。未登录时由用户主动打开登录。自己的账号、离线及隐私锁下不提交。私密关注和黑名单关系仅显示。
- `VideoContentSection`、`SettingsModels` 与 `SettingsManager` 对应主 UP 关注按钮显示偏好，默认打开。其他成员的关注按钮不受影响。真实关系回包、跨页面同步与网络故障仍需实测。

## 0.8.53（182）播放页分享

- 对照 `VideoDetailPhoneContent`、`VideoPlayerOverlay`、`VideoSharePolicy`、`ContentSharePayload` 和 `VideoShareSheet`。普通在线稿件通过详情互动行、系统导航栏、半屏和全屏播放器分享。点击时固定稿件、分 P 和进度。默认关闭时间点，开启时按毫秒保留有效小数。分 P 缺失时不附加进度。身份或播放目标过期后关闭旧面板。独立的进度分享、番剧、直播和离线原生分享保留原路径。
- 按 `VideoShareCardService` 绘制 1080 像素宽、最多三行标题的 JPEG，附 UP 主、播放量、封面和相同链接的二维码。仅在用户切到卡片后读取封面，生成失败可以改用链接。卡片分享使用系统面板，添加到相册需单独点击并授权。尚缺站内私信选人、动态转发、指定第三方应用和跨应用拖拽，未实测 iOS 二维码、分享扩展及相册行为。

## 0.8.52（181）视频剪辑和弹幕身份

- `VideoClipStudioPolicy` 和 `VideoClipStudioSheet` 对应普通稿件全屏菜单、起止滑杆、起止点按秒微调、当前进度取点、范围和默认文件名。沿用上游 1～60 秒限制，默认选取 15 秒，接近片尾时向前取满可用时长。只有正好一秒的素材可以不显示滑杆直接导出整段。
- `VideoClipTransformerEngine` 对应 AVFoundation 单源及分轨合成、MP4 和 M4A 输出、进度、取消、文件检查和系统分享。使用当前轨道原始时间线。受限、试播、付费、直播、番剧、互动稿件、无明确授权或 AVFoundation 不能导出的资源不提供导出。旧缓存没有权限记录时不开放。临时文件按单次导出隔离。实际在线资源的兼容性、方向、编码、音画同步、色彩和系统文件提供程序仍需测试。
- `DanmakuProto`、`DanmakuParser` 与 `DanmakuManager` 的发送者标签可能全是数字。不能依靠其数值判定本人。仅认可当前会话的服务端本人标记和本机发送回执，临时消息不能撤回。

## 0.8.51（180）播放进度、字幕和弹幕

- 按 `VideoAbLoopPolicy`、`VideoProgressBar`、`ChapterListPanel` 和 `SeekPreviewFilmstrip` 补全屏章节入口、章节条位置选择、可隐藏的 AB 控件和循环标记。精细预览只绘制可见范围，窄屏和大字号折叠标题。
- 按 `PlayerSubtitleSettingsPanel` 和 `PiliSubtitleSession` 分开设置正文与描边颜色，支持五种预设、系统选色和六位十六进制输入。旧版白黄开关可通过备份恢复。描边宽度按字号折算，尚需验证多语种换行与高亮。
- 对照 `DanmakuPoolSheet`、`DanmakuManager` 和 `DanmakuContextMenu`，增加已加载片段的 UP 和本人标记、登录、详情、点赞、举报与撤回。来源、登录会话或分段变化时旧操作失效。角标不授予操作权限。未移植全量历史列表。
- BAS 按 `BasScriptParser` 只解析站内稿件与番剧数字标识，确认后重新核对目标和播放会话。跨视频入口按整秒向下取整，本片定位保留毫秒。外部链接、脚本和来源不符的跳转均不执行。合集订阅变更只读回查一次，状态未确认时不重发。

## 0.8.50（179）播放音效和全屏快捷项

- `PlayerAudioEffectPolicy`、`PlayerAudioEffectController` 和 `PiliPlayerMenuPolicy` 对应五种预设、1～3 倍输入增益和双声道联动限幅。按上游频带、阈值、压缩比、启动与释放时间实现软件处理。使用 iOS 音频回调，滤波器实现与 Android 硬件不同，尚未对照频响、耗电或听感。自动平衡曲目响度单独设置。
- `BluetoothAudioExperiencePolicy` 对应耳机接入和设备切换后的默认扩音复位。按进程内的设备标识比较，不记录名称或设备号。iOS 无法可靠区分所有音箱和耳机，USB、蓝牙媒体及通话设备按耳机保护处理。换路由时撤销待确认的增益。增益和保护开关均不从备份导入。
- `PlayerMenuEditor` 和 `PlayerControlRows` 对应顶部快捷入口、菜单可见项和旧配置兼容。弹幕列表、离线缓存、保存封面、播放信息可以任选一项作为顶部快捷项。宽度不足时转到更多菜单。
- `DanmakuPoolSheet` 对应已加载片段的搜索、排序、刷新、跳转、复制与本机屏蔽。未包含列表内全部互动、全量历史弹幕或 UP 主标识。封面只从校验过的地址加载，最长边 3840 像素，用户点保存后申请相册添加权限。

## 0.8.49（178）音轨处理、全屏菜单与 UP 主资料

- `MonoDownmixAudioSink`、`LoudnessNormalizationAudioProcessor` 与 `HiResCompatibleRenderersFactory` 对应可选的单耳混音及分块响度均衡。通过 MediaToolbox 处理已解码双声道，先混音再按两声道共同 RMS 调整，使用目标 0.10、0.4～2.4 范围和 8% 收敛率。仅附加在当前实际发声的本地或渐进式单一音轨，保护内容、直播、HLS 和外放旁路，实际有样本后才确认处理。不支持的格式或未收到样本时退回原声。未包含手动扩音及完整五段音效。
- `PlayerMenuEditor` 和 `VideoPlayerMenuEntries` 对应 11 组全屏更多菜单的拖动排序、恢复默认，画质和倍速的独立位置及窄屏回退。保留右侧独立播放设置。尚缺逐项显隐、独立快捷项与完整操作组。配置导出增加播放偏好，不导出弱网统计。
- `OwnerDecoratedAvatar` 与 `VideoInfoSection` 对应认证角标、头像挂件和年度大会员昵称色。复用当前 UP 主的卡片，来源或账号不符时拒绝旧响应，离线时头像仅读内存缓存。未验证真实账号、图片显示或真机播放。

## 0.8.48（177）普通播放控制、投屏与选集

- `VideoPlayerOverlay` 和 `CastPluginApi` 对应 AirPlay 已连接的单轨外放。支持暂停、继续、前后 15 秒和当前连续可寻址区间内的拖动。直播不提供定位。换设备、重新定位和失效区间不得沿用旧输入。暂未移植 DLNA 和 Google Cast。
- `QualityMenu` 与 `WeakNetworkQualityDegradeBanner` 对应临时倍速的菜单状态和弱网降档提示。仅推荐已获取的较低档位，用户选择后才执行该次降档。Wi-Fi 和蜂窝网络分别记录提示频率，隐私模式不写入。保留既有播放失败恢复逻辑。
- `VideoPlayerSection` 和 `VideoSettingsPanel` 对应自定义播放器水平及垂直翻转，应用到视频、环境光采样与官方蒙版，控件和文字不翻转。排除原生控件、画中画、外放及特殊高动态范围档位。换分 P 或视频还原。
- `CollectionEpisodePolicy`、`PlayerEpisodeMenuPolicy` 与 `EpisodeListNavigationActions` 对应可见结果中首集、末集、当前集定位及按外层集分组。最近观看把本分区当前集置顶，保持原连播次序。强化订阅关系返回码和缓存写入检查。
- `BasScriptParser`、`BasScenePainter` 与 `BasDanmakuOverlay` 对应高级弹幕按钮及当前视频内的时间定位。仅自定义播放器在有效触摸后可跳转。原生播放器只展示按钮。不执行任意脚本、跨视频跳转或外链。图层、遮挡、大量弹幕下的性能和触摸仍待核对。

## 0.8.47（176）普通视频详情的直播标记与合集订阅

- `VideoOwnerLiveBadge`、`VideoCatalogRepository` 与 `ApiClient` 对应普通视频 UP 主直播状态。公开空间请求不带登录凭据，合并同一会话的并发查询，最多缓存 32 位 UP 主各 30 秒。仅使用明确的站内房间号进入直播间。直播标记使用系统波形，遵循减少动态效果设置。
- `CollectionRow` 与 `CollectionEpisodePolicy` 对应合集中当前集的位置，按上游分区及外层集数计算。先按 BV 与 CID 定位，内嵌分 P 缺少匹配时回退同一 BV。倒序展示不改变服务端集号。
- `CollectionSubscriptionButton`、`ActionRepository`、`ListModels` 与 `SettingsManager` 对应当前主账号的订阅与取消。复用互动关系中的 `season_fav`，未知时允许手动重查。缓存仅保存账号、合集编号和已知状态，不据此发起写入。提交后检查会话、拒绝重定向，结果不确定时只允许重新查询。未进行真实账号操作、访问直播间或核对真机显示。

## 0.8.46（175）半屏长按、蓝牙断连恢复与 BAS 透视

- `VideoPlayerSection`、`VideoPlayerSectionEffects` 和 `PlaybackSpeedPolicy` 对应普通详情半屏长按、滑动调速、锁速后播放速率漂移恢复、六档长按预设与两位小数输入。删除倍速项后将默认和上次速度改为最近可用档。半屏锁速要求滑动至少 72 点并进入边缘 36 点内，较小窗口锁定区限制为高度的四分之一。
- `BluetoothAudioExperiencePolicy` 与 `MiniPlayerManager` 对应蓝牙媒体设备断开后的暂停和续播。不会自行播放。手动或系统播放恢复时核对账号、分 P、音画轨、路由与时间。符合条件时回退 2.5 秒，按实际播放时钟淡入 320 毫秒，不覆盖用户静音、片段静音和定时音量。音效处理、均衡器及扩音另行核对。
- `BasScenePainter` 和 `BasTimeline` 对应 BAS 文字三轴旋转、父子空间变换、透视投影和层级。保留绘制预算和无效投影限制。仍缺交互按钮、跳转和部分脚本语法。未核对真实图形渲染、耗电与物理蓝牙路由。

## 0.8.45（174）播放控件、点播线路和 BAS 弹幕

- `PlayerSettingsStore`、`VideoPlayerOverlay` 和 `VideoPlaybackUseCase` 对应播放键位置、缓冲时的播放意图与控件收起后的细进度条。播放键默认放底栏，中央播放键会避让加载提示、片尾推荐和预览。窄屏将选集与清晰度等入口收进菜单。VoiceOver 只在进度可用时允许调节。
- `PiliPlayerMenuSession` 和 `CdnTransferRuntime` 对应普通视频当前分 P 的线路选择。音视频只能切换至当前响应中仍有效的原地址。复核账号、媒体、音视频实例和拒绝状态后再换线。失败节点冷却 30 秒。没有实现跨视频偏好、测速或域名替换。
- `BasLexer`、`BasScriptParser`、`BasTimeline` 和 `BasScenePainter` 对应文本与矢量模板、参数、克隆、匿名动画、椭圆弧、描边和视图框。限制语法深度、对象数和曲线复杂度。缺少父节点时只隐藏无效子树。插件改变填充颜色后仍检查可见描边。暂不支持按钮、跳转、三维投影及部分扩展属性。
- 设备构建模式仅核对来源、断言与安装包。真实播放、VoiceOver、各尺寸布局、图形渲染与耗电暂未核验。

## 0.8.44（173）竖屏选集、离线续播和详情交互

- `PortraitCollectionPolicy`、`PortraitVideoPager` 和 `NextWatchSuggestion` 对应竖屏选集与分 P。推荐列表按 BV 去重，展开的播放列表单独按 BV 与 CID 识别。保留无 CID 的首个页面位置，从详情返回时按同一账号及同一分 P 恢复。详情与竖屏选集按合集编号共享排序，顺序调整用于选集面板和后续插入，不重排已展开的页面。仅支持普通视频已有的分 P 和合集数据。
- `OfflineEpisodeQueuePolicy` 和 `OfflineVideoPlayerScreen` 对应在打开与播完时复核本地文件，分 P 跳转携带离线限制。`AudioLibraryPolicy` 对应带当前位置切换到听视频。临时离线队列与原有听视频队列分开。旧缓存缺少合集分组标识，只对同 BV 的普通视频分 P 排序。番剧不合并，转听位置精度为整秒。
- `VideoInfoSection`、`VideoInfoDisplayPolicy` 和 `VideoDetailResponse` 对应普通视频荣誉入口、分区、发布时间、声明、互动及联合投稿徽标，展开简介后可复制 BV 号。尚缺 UP 主开播提示、部分赞助徽标和合集订阅。
- `FullscreenDoubleTapPolicy` 对应双击开关、分区和播放意图。关闭两侧跳转后，自定义控件仍接收双击暂停或播放。可分别设置前进与后退秒数，支持 5、10、15、30 和 60 秒。未指定时沿用原有设置。
- 本批需要集中验证竖屏插入列表后的视口、离线文件在播放中被移除、短视频返回、真实稿件荣誉路由与双击手势仲裁。模拟器和真机待验。

## 0.8.43（172）弹幕权重与手机详情返回

- `DanmakuContentRepository`、`BiliGrpcClient`、`ProtoWire` 和 `DanmakuManager` 对应分段取数、权重切换与预载。云屏蔽开启时，仅在已有设备标识、账号匹配且未开启隐私模式时请求 DmSegMobile。对服务拒绝、取消和无法确认的错误停止重试。允许回退的连接错误触发 30 秒冷却。仅信任成功的云分段，HTTP、XML 和旧缓存不套用该权重。
- `DownloadDanmakuAssetService` 对应离线分段。带权重的附件独立命名，记录在缓存清单中。关闭过滤后重新打开时，保留本次会话已确认的本地发送和撤回状态。
- `VideoDetailPhoneInlineLayout`、`VideoDetailFreeDragReturn` 和 `PageFreeDragPolicy` 对应手机竖屏详情区的两侧横拖、简介顶部下拉、底边 64 点内上划。评论编辑、横向滚动行和系统侧滑边缘优先。主页卡片共享过渡和横向列表滑到边缘后移交手势尚未补齐。
- 仍需核对线上 HTTP/2 响应尾部状态、缓存续传、实际弹幕命中率和系统底边手势。本批为设备构建模式，模拟器与真机交互待验。

## 0.8.42（171）全屏顶栏、BAS 弹幕和详情首屏

- `FullscreenTopBarSettings` 和 `TopControlBarLayoutPolicy` 对应 18 项开关。按播放场景和可用宽度筛选，保留返回和设置入口。“分享播放进度”使用系统分享链接。尚未实现 Android 附近设备接力协议。
- `PlayerVolumeController` 的手动静音在本次应用会话内共享。双轨同步静音状态，片段静音和定时淡出单独计算音量。
- `BasScriptParser`、`BasTimeline` 和 `BasScenePainter` 对应模式 9 的部分文本与矢量路径语法。支持父子关系、串行和并行变换、透明度、位移及缓动。仅解析受限的声明式数据，不执行模板或外部程序。按钮跳转、三维投影和复杂路径仍有差异。权重筛选使用现有 HTTP 分段数据，尚缺上游 gRPC 云权重来源及其缓存策略。
- `VideoDetailEntryWorkHandoff` 和 `RelatedVideoPublicationGate` 对应普通播放页按导航和布局时序分帧加载。播放器先行，评论和推荐依次放行。处理旧会话返回、评论首屏取消、后台恢复和小窗复用。导航回弹、高刷新率、遮挡和真机性能仍待测。

## 0.8.41（170）播放手势、预载与智能防遮挡

- 按 `PortraitInWindowFullscreenMotion` 和 `VideoPlayerSectionPolicy` 更新竖屏等比过渡、中部手势和进度提示。保留原 AVKit 播放面。中部滑动全屏由自定义控件处理。单帧和胶片带按播放比例切出竖屏预览。
- 对照 `NextContinuationPreheater`。只在用户打开设置后提前读取详情和播放地址，AVFoundation 负责音视频资源的预读范围。下一集必须匹配播放会话、分 P、画质、编码、音轨、倍速和时效。正式播放遇到预载资产的网络限制时，允许按常规设置重建一次，明确拒绝访问时仍停止。
- 按 `WebMaskParser` 和 `WebMaskSvgGeometry` 处理官方蒙版。按媒体时钟选帧并裁剪弹幕，复用同一分 P 的蒙版源，内存告警时释放。下载和解压均有限额。暂未覆盖复杂样式、SVG 弧线、嵌套蒙版、离线视频和番剧。实际解压、画面对齐与耗电仍需验证。
- 待集中验收的场景包括预载切换网络、双轨续播、横竖屏过渡、系统返回手势、小窗恢复和平台蒙版。此版不代表已完成上述项目。

## 0.8.40（169）播放线路、互动视频、弹幕与定时关闭

- 对照上游 9c8bd3c33。音视频分别记录当前分 P 中缺少的文件，只采用当前失败轨道的匹配日志。换签名后优先选择可用镜像。记录仅留在播放会话中。上游明确拒绝访问时仍停止。
- 对照 f58fb242f。负时间的互动分支在实际播完后才显示，保留图晚到、选择失败和切换分支期间的新暂停意图。同 CID 使用节点时间，换 CID 从零开始。
- 对照 b153a7191。弹幕按速度系数除法计算时长，固定流速参考物理像素宽度，顶部和底部可转为滚动。轨道间距考虑宽弹幕追上前一条的情况。
- 对照 `SleepTimerFinishedEvent` 和 `MiniPlayerManager`。保留倒计时原时长，当前内容模式按视频和分 P 匹配。到期保持暂停，收到明确操作后可重复。切换账号、换片或手动恢复会使过期提示失效。淡出可自定义为 3～120 秒。

以上为代码进度。真实线路错误、分支图、密集弹幕、锁屏计时和不同窗口上的提示仍待运行验证。

## 0.8.39（168）离开播放页的五种行为

对照 `PlaybackConsolidatedPolicy`、`MiniPlayerManager` 和 `BackgroundPlaybackPolicyTest`，把离开、后台和小窗三个设置合并为一个选择器，仍以三个原键保存。新装默认停止。旧版只设置过小窗时沿用原后台默认值。打开设置不会写入缺失值。按返回键离开普通视频时，后台音频模式停止播放，仍在详情时切到桌面可继续听声音。听视频使用独立队列。700 起后台暂停行为见 0.8.55。

对照 `PlayerBackgroundPlaybackSession` 按播放器、账号、视频或直播间保存至多 16 条临时设置，支持清除单项，未接入上游的同步修改全局偏好。关闭自定义控件且开启自动小窗时，通过导航栏按钮进入小窗。边缘侧滑返回仍需真机核对。

待运行的模拟器用例使用双轨样本切换五种行为并模拟进入后台，核对两个 AVPlayer 的策略、暂停位置和起播命令次数。实际系统画中画、退后台、锁屏、控制中心和耳机仍需真机验证。

## 0.8.38（167）官方振动轨

按 697 的 `OfficialVibrationTrackParser`、`OfficialVibrationTrackPlayer` 和上游测试解析 AHAP、RichTap v1/v2。主地址来自 `event.shake.file`，分 P 的播放信息可提供 `vibrate_url` 作为后备。下载限 HTTPS 官方域名，限制为 4 MiB，不附带账号凭证。Core Haptics 负责短促和连续触觉，连续强度与锐度曲线各最多 16 个控制点。第一帧容差 120 毫秒。向前跳过 750 毫秒以上或向后超过 120 毫秒时重新定位。主动拖动立即停止当前事件。

本批只接普通在线视频。需要在真机验证官方视频是否返回可用轨道，触觉输出是否符合音画，以及后台切换和耗电。模拟器用注入文件验证时序，不证明硬件输出。

## 0.8.37（166）全屏滑动切集

对照 697 的 `MiniPlayerOverlay` 和 `MiniPlayerOverlayPositionPolicy`，小窗按两个方向计算惯性，支持靠近边缘时快甩收起、收起预览和把手拖动。缩放后等待所有触点离开。还需在真机核对连贯缩放、屏幕边缘和系统手势冲突。

对照 `VideoPlayerSectionPolicy`、`PiliPlaybackOrder` 和 `PiliEpisodeNavigation`。先遍历当前视频有效分 P，合集按发布时间、创建时间和原始顺序决定相邻视频。开启合集倒序后，同一视频各分 P 保持原顺序。合集面板、全屏选集和自动连播使用相同排序。内置合集按视频匹配，外部队列保留对分 P 的匹配。禁用、锁屏、外部列表、缓存、互动视频和独立竖屏流不会接管手势。还需核对系统与自定义播放器在旋转、缩放、投屏和真实合集下的反馈。

## 0.8.36（165）离线播放空降助手

[上游 692 到 697](https://github.com/jay3-yy/BiliPai/compare/26ab03627d490e3c4fb8bf0f141ebab10ed068b2...55c583e2806c815fc9c4e72f2dceb0dbca7de20b) 涉及 29 个提交、469 个文件。此处更新来源并优先核对空降提示、离线跳过和静音恢复。播放器其余差异仍需逐项验证。

对照 `DownloadSponsorSnapshot`、`OfflineSponsorPlayback`、`LocalSponsorDetector` 和 `SponsorBlockPlaybackSession`。新缓存按 BV、CID 和所选主服务器保存独立快照。仅本地模式无社区请求。离线时按设置使用快照、本机标注、UP 主规则和章节标题提示。仅按章节识别的片段默认手动跳过。远程优先时可以在离线片段列表选择本机屏蔽，并在本地片段库恢复。在线和离线按相同的 BV 与分 P 过滤，屏蔽缓存不会向服务器投票。暂停定位不会触发自动跳过。静音段在播放恢复前预先压低两轨音量，离开时保留用户的静音开关。隐私模式不会自动补取下载的空降附件。旧缓存可从离线播放页的片段列表入口手动联网补齐，沿用下载网络偏好。上游会在联网时自动检查，iOS 由用户点按后访问社区。原下载时间、分 P 和片段版本未变才会更新索引。尚缺社区备份库和其他自动识别来源。真实服务与长视频仍需核对。

## 0.8.35（164）分 P 字幕

对照 `PiliSubtitleSessions`、`PiliSubtitleTools`、`VideoDetailScreenStateHolder`，按当前账号会话、BV 和 CID 区分文档，最多保留 24 份。导入正文保留在内存，平台字幕重新获取。用户手选平台字幕后，按上游 `PiliSubtitleSessionTest` 的行为保留所选轨道的标识和顺序。回到同一分 P 时匹配新清单，自动选轨仍按当时的偏好执行。双语字幕读取失败时可以重试原选择。重新打开离线视频时，如果缓存清单已移除主字幕，按新清单的默认偏好初始化，不把旧副轨自动改成主轨。单独选择的副轨和已导入的文档仍按原选择恢复。多窗口、真实视频权限与系统文件导入仍待核实。

## 0.8.34（163）普通视频相关推荐与合集分 P

[上游 689 到 692](https://github.com/jay3-yy/BiliPai/compare/02dd47ca506596917c981ea1e6c32e66607f4120...26ab03627d490e3c4fb8bf0f141ebab10ed068b2) 共 22 个提交，修改了 222 个文件。77 个导航入口未变。按 `VideoDetailSessionPolicy` 处理同一视频的过期合集编号，保留有效的手选分 P。首帧确认后才更新待播队列。缓存转在线必须匹配原分 P。真实合集、竖屏翻页、尾段预热和自由拖拽返回仍需逐项核对。692 的官方振动轨、小窗手势和离开播放页设置仍待移植或复验。

对照 `RelatedVideoFilter`、`VideoCatalogRepository` 和 `VideoTagFilter`，播放页可启用标签关键词过滤。缺少标签时按需补查并重新筛选。退出播放页后取消排队的补查，已经发出的请求按订阅者数量释放。上游相关推荐接口按 BV 请求列表，没有独立分页参数。实际推荐、网络超时、滚动交接和关联连播仍待验证。

## 0.8.33（162）动态环境光

对照上游 `AmbientFrameController` 和 `PlayerAmbientGlow` 接入 AVKit 当前帧与 Core Image。仅在有留白的播放区域显示，支持强度、低耗、热控和减少动态效果。上游 Android 的图形管线与 iOS 有差异，取色效果、真实 HDR 标识、离屏释放和耗电仍需真机验证。

## 0.8.32（161）空降助手查询与列表

- 播放时按分 P 筛选片段。列表按视频显示角标，离线列表只读本地库。
- 复用相同查询，支持空结果缓存、ETag 和服务器限流。自定义服务仅在能力检测表明不支持分组查询时才使用明文视频编号。
- 社区备份数据库、真实服务兼容性与长列表功耗待核对。

## 0.8.31（160）普通弹幕互动

[上游 687 到 689](https://github.com/jay3-yy/BiliPai/compare/e44cced2a4b72383e323601cb536ef4ac0b46927...02dd47ca506596917c981ea1e6c32e66607f4120) 有 14 个提交、164 个文件变化。本批对照 `DanmakuClickPolicy`、`DanmakuManager` 和 `DanmakuRepository` 更新普通视频弹幕。

- 点按条件按全窗口过滤、合并后的数量计算，超过 8,000 条时停用命中检测。释放旧点击缓存，拒绝旧画布迟到的绘制结果。
- 已接入点赞查询、点赞与取消、举报、可选屏蔽和本人撤回。离线时保留本地菜单。云端操作结果、真实账号权限和高密度内存仍待验证。
- 保留历史版本的差异说明。BAS、环境光和空降助手的最新变化待继续核对。设置助手等其他模块在播放器完成之后再跟进。

## 0.8.30（159）分段弹幕与点按

- 同段跳播使旧触点失效。高能进度和离线附件区分空段与拒绝。发送回显使用请求中的毫秒数，单独禁发不清除已经可见的弹幕。

- 当前视频先读分段总数，无法取得时参考时长。相邻段独立重试，切换分 P 或账号后拒收旧结果。明确关闭或拒绝时停止在线请求并禁用发送。
- 普通弹幕按下时确定目标，拖动和双击取消选择。菜单支持复制原文、屏蔽文字或发送者、识别时间标记并跳播。点赞、举报和撤回尚未接入。
- 模式 7 独立跟随媒体时钟。支持路径、延迟、缓动、透明度、旋转和画面裁剪。BAS、特殊弹幕点按和全部字体效果仍有差异。长视频连续切段、真机触控与高温表现待验。

## 0.8.29（158）上游 687 的播放页变化

[上游 686 到 687](https://github.com/jay3-yy/BiliPai/compare/e99326dd15bbffca47899d513a8682747a76859e...e44cced2a4b72383e323601cb536ef4ac0b46927) 新增 7 个提交，112 个文件变化。本批只跟进 c5f99ff7e 的播放相关改动。

- 按实际绘制的普通弹幕、特殊弹幕及下一条的时间调度。低电量、发热和系统屏幕能力仍影响实际帧率。未实现上游全局掉帧检测。
- 简介用文字位置和所在行的偏移还原，相关推荐按视频和分 P 还原。iOS 共用一条简介与推荐列表，没有 Android 平板独立双列的最后触摸仲裁。
- 切换横竖布局时按首条可见回复和行内偏移交接滚动位置，排序和视频变化使用新会话。仍需不同字号、iPad 分屏与真实长列表验证。
- 插件、年度报告和搜索改动待播放器完成后再处理。

## 0.8.28（157）独立竖屏流

- 竖屏卡片直达默认关闭，按素材方向、推荐链接尺寸和封面高宽比识别，保留稍后再看、合集和互动视频的入口。
- 对照 StoryScreen、StoryFeedPolicy、StoryFeedSession 与 StoryViewModel，按会话隔离未读条目，识别 vertical_av、别名和 aid。支持以实际高宽比筛选、续页失败后重试。服务拒绝和认证失败不会自动切换来源。
- 对照 PortraitVideoPager、PortraitPagerSwitchPolicy 与 PortraitPlaybackAdvancePolicy，候选页停稳再切换播放，首帧前显示封面。保存各页进度和暂停意愿，按竖屏队列独立处理播放结束。进入详情仍保留隐私验证，返回时核对会话和视频。
- 自动化覆盖上游本地样本的短拖回弹、后台恢复、翻到第二页再返回。联网推荐、账户切换、详情跨页、共享封面过渡与系统画中画待继续核对。

## 0.8.27（156）播放页键盘操作

- 根据 PlayerKeyboardPolicy、FullscreenKeyboardPolicy、CustomShortcutPolicy、VideoPlayerSectionHosts 和 VideoScreenshotUtils 移植。播放器支持 13 项可改键操作和额外的方向、定位、倍速键。SwiftUI 只为前台可操作的播放页注册，无需抢占文本焦点。冲突项已自定义且原默认键可用时，恢复其默认键。其他冲突交换两键，确保两项功能仍可访问。保留 Esc 和系统组合键。按键设置随播放配置导出和导入。
- 上下方向键调节播放器音量，应用没有改动系统音量。左右方向键前后跳转 5 秒，Shift 组合跳转 10 秒。方括号仅按本视频的分 P 切换。自定义全屏仅在已开启自定义播放器时可用。影院模式按当前窗口收起宽屏侧栏并扩大内嵌区域，普通竖屏窗口可能没有可增加的宽度。
- 截图通过 AVAssetImageGenerator 预览当前视频帧，不包含系统界面或弹幕。内容保护、退出、换片和账号变化时拒绝旧结果，分享由用户操作。后台、画中画、直播、文本输入和浮层下停用本组快捷键。投币、收藏、三连调用现有交互面板。
- 实体键盘、不同键盘布局、iPad 分屏、系统分享、真机受保护视频和账号写操作待独立验证。模拟器中使用构造的按键标识。

## 0.8.26（155）播放器故障恢复

- 对照 core-player 的 PlayerErrorRecoveryPolicy、PlaybackStallRecoveryPolicyTest 和 PremiumAudioPlaybackFailurePolicy。区分明确的播放器操作超时、URL 超时、音频解码失败与平台拒绝。同一播放会话最多自动重建一次当前线路，手动重试开启新会话。
- iOS 适配只对前台已就绪的本地文件计算定位等待时间。用上游 stallTimeoutMS 作上限，系统中断、进入后台、轮询中断和新定位都会重新计时。没有将 AVFoundation 的通用错误归入本地超时。
- 在切换卡住的线路之前核查媒体错误记录。嵌套的登录请求或取消授权优先级高于网络超时，拒绝后停止自动恢复并关闭兼容播放入口。缓存双轨只从原文件重建。
- 确认 Hi-Res 音频解码失败后，优先选择仍可用的普通音频，保留视频轨和用户音质偏好。真实扬声器、耳机、受限媒体及弱网由设备复验。

## 0.8.25（154）播放器显示区域

- 对照 VideoPlayerSectionPolicy、VideoPlayerSurfaceRecoveryEffects、VideoAspectRatio 和 PlayerViewportResizeUiRegressionTest。SwiftUI 宿主完成布局后按宿主边界与中心设置 AVKit 子视图，拒绝零尺寸、已被替换的播放器和上一次转场的任务。重新绑定时保留当前窗口的有效尺寸。
- 模拟器运行上游 player_portrait.mp4，通过原始旋转矩阵显示为 90 × 160。前两次保持暂停，后五次保持播放。第 4 次和第 6 次用窄窗口复测。核对内容矩形和子视图、播放位置、音视频对象与进程。该场景没有替代上游独立竖屏翻页播放器、真实 iPad 多窗口和外接显示器测试。

## 0.8.24（153）系统播放控制与耳机按键

- 依据 BluetoothAudioExperiencePolicy、MiniPlayerManager、PlaybackService 和 BackgroundAudioService。使用 MPRemoteCommandCenter 接收播放、暂停、停止、播放暂停切换、上一项、下一项、拖动进度和双向跳转。停止按上游语义处理为暂停。按键切集以分 P、已有播单和待播队列为序。同一视频的多个分 P 在播单中分别按 BV 和 CID 定位，缺少精确匹配时再找未指定 CID 的条目。自动连播和系统切集使用相同的定位逻辑。
- 新播放会话独占系统指令和正在播放信息。释放旧回调，拒绝迟到的事件。私密或无痕设置下隐藏标题和作者。应用锁定后停用控制。画中画切分 P 保留同一播放器，原画面保持暂停直至换入新视频。
- iOS 直接提供媒体指令，不暴露 Android 的原始按键按下和松开事件。上下曲无法从系统区分蓝牙或控制中心来源。上游多图标通知按用户要求只保留 BiliPai 蓝。模拟器调用控制入口和画中画委托，不证明真实耳机、系统窗口和外设操作通过。

## 0.8.23（152）普通视频起播与清晰度选择

[上游 682 到 686](https://github.com/jay3-yy/BiliPai/compare/56b1d2d0f3b085c3ffd626bf5ca08c6306cafd62...e99326dd15bbffca47899d513a8682747a76859e) 共 22 次提交，426 个文件变化。此次对照 PlaybackQualityDiscovery、VideoRepository 和 VideoLoadPolicy。新增的竖屏视口、播放页评论扩展键盘、插件音轨等仍需分项移植。图标继续只保留 BiliPai 蓝。

- 目标为 16 或 32 时保留当前档位。其余普通视频先请求 129，按实际可播轨选择。只查询最高可用档以下的一个缺失档位。仅有高动态范围画面、设备无法解码首批视频轨或指定低档缺失时，起播前等待补查，超时目标为 1.5 秒。如果设备无法解码首批视频轨且平台拒绝补查，报告原始错误并停止。已有可用档位时异步更新清晰度菜单。
- 以画质、编码编号和编码字符串去重，保留首个响应的音轨、语言和时长。补查返回时核实登录、视频、分 P、当前请求和播放器状态。旧响应不得覆盖新会话或触发换源。三处菜单仅按服务器字段显示大会员标记。
- 样本检查以构造响应测试合并、超时和取消。实际多档返回、会员权限和不同设备的 HDR 解码需要独立核对。

## 0.8.22（151）系统画中画

- 小窗或详情暂停时立即按视频位置和输出延迟对齐独立音轨。已有跳转尚未完成时保留原请求。用上游样本模拟音频落后 151 毫秒，在周期校正停止时检查暂停能否单独将偏差收至 35 毫秒以内，保持视频位置和播放次数。

- 依据 PlayerPipEntryAction、MiniPlayerManager、MainActivity 和 VideoDetailScreen 的播放接管选择、还原和过期回调处理。只有系统支持并开启对应模式时，窗口按钮才优先使用桌面画中画。播放设置和小窗菜单保留手动请求。使用 AVPlayerLayer 和 AVPictureInPictureController 申请，复用原 AVPlayer 及独立音轨。进入时收起横屏评论和楼中楼。
- 接入 AVKit 还原回调。当前界面可见时保留原详情。详情退出后，只有原播放器和账号仍有效时才能重建。等待新窗口绑定后回复。拒绝旧控制器、跨账号和重复还原。
- 模拟器的委托事件由测试注入。系统窗口、锁屏、后台、耳机与真机视频画面仍需签名安装后验证。无法从模拟事件得出系统允许画中画的结论。

## 0.8.21（150）应用内小窗

- 分轨播放过程中修正音画漂移时，按播放器当前速度和输出延迟计算未来 120 毫秒的音频位置，交给系统时钟调度。暂停、等待加载和手动跳转仍使用原有对齐路径。保留 1.5 倍速连续三次音画前进且相差小于 250 毫秒的检查。

- 对照 MiniPlayerManager 和 MiniPlayerOverlay 的布局、位置和控制策略。手动进入允许覆盖自动进入偏好。自动进入仅在允许后台、未选择离开时停止、已开启应用内模式且用户用播放器返回时触发。跳转到推荐视频不触发自动收起。
- 小窗和详情共用 Transport，按当前分 P 还原。输出交接与窗口操作分别检查当前控制器和一次性标识。开始其他播放时关闭旧小窗。切换账号、历史身份或触发隐私锁会结束小窗。全屏评论等面板仍由详情页负责。
- 横竖视频按真实画面大小适配，限制缩放范围，支持向两侧收纳。短窗将播放合并至顶栏，窄窗通过菜单提供操作。按设置控制 App 退到后台时的 AVKit 自动画中画。直接请求桌面画中画、脱离页面后的系统还原、直播及互动视频小窗仍待补充。不能以应用内小窗测试推断系统接管成功。

## 0.8.20（149）加载时暂停与中断

- 对照 PlayerLifecyclePlaybackPolicy 及其测试、VideoDetailPlayerFactory 和 VideoPlaybackUseCase。上游在等待期间保留播放请求，主动暂停、输出设备断开或远程暂停可以撤销该请求。iOS 在本次播放开始时确定初始意图，注册音频会话通知，安装媒体时读取最新意图。切换视频后旧会话的回调失效。
- 系统允许恢复时，若媒体还在加载，只恢复待起播意图。媒体已装好时才发出播放命令。睡眠定时器到期先阻止起播。普通视频、音频模式与直播共用起播路径，保留用户关闭自动播放的设置和明确指定的播放选择。
- 对照 VideoPlayerSurfaceRecoveryEffects、VideoPlayerSectionPolicy 及其测试。暂停时内嵌输出丢失，按上游初始延迟等待后重接同一播放器。保留原媒体、暂停意图与音轨。恢复播放后只在时钟已前进却仍无画面时重试。采样使用对象标识，移除原有的逐次字符串拼接。系统全屏和画中画不参与内嵌重接。
- 模拟器使用上游本地双轨样本和程序注入的事件。蓝牙连接、耳机、电话打断、控制中心、真实联网缓冲与不同账号切换需进一步验证。

## 0.8.19（148）弹幕与返回手势

- 对照 VideoPlayerSectionPolicy、VideoPlayerSectionHosts 和 SharedTransitionProvider。iOS 将自定义 AVKit 主画面作为交互返回期间的共享画面。若首帧尚未显示，返回时暂停更新。已有视频帧时保留可见弹幕，手动暂停或缓冲则保持静止。折叠、退到后台、只听音频、进入系统画中画及视口失效时隐藏本地画布并保留时间线。
- 修复自定义播放器的普通弹幕和标题栏重叠。测量上下两排控件的实际高度，用同一坐标绘制和响应点按。模式 7 弹幕继续使用原视频的相对位置。
- 手势日志取自模拟器的本地样本。真机音频切换、iPad 分屏、不同来源页返回的共享封面过渡、视频滤镜与动态刷新率仍有缺口。

## 0.8.18（147）全屏评论与高级弹幕

- 按 TimedDanmakuWindow 和 AdvancedDanmakuOverlay 的实现，播放时只更新活跃的模式 7 弹幕和刚开始的条目。倒退或跨过一秒以上时，用截至每个位置的最晚结束时间二分定位，防止遗漏先开始、后结束的长轨迹。保留上游 100 毫秒候选余量，实际绘制仍按原持续时间判断。普通弹幕排布与特殊动画、字体、设备热状态降频仍需核对。

- 修复 0.8.17 短内容把横向章节列表撑高的问题。折叠所需的最小滚动高度由独立占位层提供。横向章节列表按双行卡片和系统字号确定自身高度，直接核对标题行与卡片之间的实际距离。
- 对照 VideoDetailPlatformPolicy、VideoDetailScreenStateHolder、VideoDetailStateHolderSections、VideoContentSection。自定义播放器的非竖屏全屏模式可从顶部打开评论，近平方窗口按播放模式判断。画中画、锁定、离线、切片与新会话不能沿用旧面板。
- 对照 VideoCommentSheetHost。使用当前视频的评论分页、排序和文字草稿，内嵌和全屏的滚动位置分开记录。换排序使两个旧位置失效。正文与楼中楼复用 Discussion，楼中楼仍使用 iOS 弹层。详情页退栈后不持久保存草稿。
- 按 LandscapeEndDrawerLayoutPolicy 选择 320、348、380 或 420 点宽度，并受可用宽度限制。沿侧栏向外拖动超过宽度的 42% 或速度达到 900 点每秒关闭。使用 iOS 动画并尊重减少动态效果设置。上游还包括评论内搜索、投票卡、部分装饰与群组转场效果，仍有差异。
- 界面测试使用上游缓存视频与构造评论，需另验在线长列表、真实账号权限、键盘和分屏。只读界面通过不代表已验证真实发布、收藏或投币。

## 0.8.17（146）播放页跟手折叠

[上游 681 到 682](https://github.com/jay3-yy/BiliPai/compare/a6fabf8509623dae3eb2d5407bb831f4ceac55f0...56b1d2d0f3b085c3ffd626bf5ca08c6306cafd62) 有 24 个提交、96 个文件变动。此次固定新版来源并核对折叠、手势和对应测试。上游还调整了媒体按键松开触发、共享转场、弹幕暂停时机、相关推荐标签回填和直播过滤。各项需要单独核对和接入。

- 参考 VideoDetailInlineCollapseState、VideoDetailInlineCollapseMotion、VideoDetailScrollCoordinator 和 PlayerCollapseFlingConnection。上滑先缩小画面，列表到顶后下拉才展开。缓慢松手按一半行程决定终点，快速反向滑动按方向决定。阈值按 SwiftUI 点换算。画面逐步变暗，折叠条在行程超过 55% 后逐步接管。
- 简介、评论和笔记共用播放器折叠进度，各自记录扣除播放器高度变化后的列表偏移。切分 P、切账号会重置。进入全屏或出现暂时零行程时保留进度。评论列表仍按评论对象与排序隔离。
- 参考 PlayerCollapseAutoPausePolicy 与 PlayerCollapsePlaybackEffect。新增可选的折叠自动暂停，默认关闭。仅在手势完成折叠且正在播放时记住暂停原因。恢复前核对视频和播放指令，手动暂停、计时结束、音频中断或旧界面的回调不会取得恢复权限。布局变化不能直接发出播放指令。
- iOS 折叠后保留 58 点控制条。自动化界面场景使用上游缓存视频、简介与笔记。联网评论中的长列表定位、动态行高、折叠后中断和 iPad 窗口变化仍需实测。

## 0.8.16（145）播放器双指操作

- 对照 VideoPlayerZoomGestureModifier、VideoPlayerSectionPolicy、TwoFingerSpeedGesturePolicy、PortraitPagerZoomAndKeyPolicy 和 PlayerZoomGestureUiRegressionTest。自定义播放器的固定容器内只有视频画面移动。全屏或竖向视频才能缩放，默认吸附至原始比例和铺满倍率，可关闭吸附及倍率提示。放大后可点还原。
- 以双指的实际中心和距离计算缩放和平移。在未放大的全屏中，调速锁定方向后不再同时缩放。放大后双指平移保留倍率，抬起一指后要等另一指也抬起，下一次单指才会开始拖动进度。单指方向按固定视口内的落下位置与移动距离确定，切集或窗口尺寸变化会取消未完成的拖动。三指打断、临时倍速、锁屏、切集与画中画分别处理。双指切章限同侧短触两次。
- iOS 使用点坐标，起始移动阈值为 8 点。回弹使用 UIKit 弹簧，遵循减少动态效果。系统控件模式继续走 AVKit。模拟器检查放大和单指恢复，平行双指、混合触控与真机外设还需实际设备核对。

## 0.8.15（144）待播队列

- 对照 PlaylistManager、PlaylistManagerShufflePolicyTest、PlaylistMemoryCheckpointTest 和 PlaylistTransportPreferencesTest。以 BV 和 CID 区分分 P。推荐和选集可以指定下一条或加入末尾，推荐页可批量加入。移动和删除按实际分集保留选中项与指定项，清空不停止当前播放。
- 采用固定的随机顺序记录本轮已播项，片尾提示与实际选择读取同一候选。支持上一条、下一条、列表循环与随机。手动指定下一条优先于随机顺序。对照 NextPlaybackResolver 和 PlayInOrderNextPolicyTest，自动续播先处理剩余分 P 和合集。未单独入队的分 P 在首帧确认后沿用当前视频的位置。全局播完暂停与单集循环优先于自动跳转。
- 待播队列与听视频、番剧选集和稍后再看各自独立。快照按主账号和历史账号隔离。冷启动可从本机历史手动继续，不因重启自动播放。无痕模式只保存在内存中。旧会话和旧版队列的回调不能覆盖已确认的修改。
- 初次编辑和手动排序同步写入本机，切换后的分集在显示首帧后才确认。模拟器重启测试使用独立的本地样本，分别核对 A1、A2、B、C，不能证明公网首帧、后台终止、画中画及跨进程自动连播。

## 0.8.14（143）与上游 681

[本次上游变更](https://github.com/jay3-yy/BiliPai/compare/0ea6fcb9fcd7329224cd113cc065a22f041ec733...a6fabf8509623dae3eb2d5407bb831f4ceac55f0)共 5 个提交、15 个文件。功能入口数量保持不变。

- ReplyComponents 现在优先响应直接回复。正文、回复按钮和长按菜单打开单独的回复编辑器，楼中楼预览仍进入讨论，正文中的时间戳仍可跳播。取消回复保留原草稿。对根评论的直接回复出现在预览中，回复子评论时分别保留根目标和直接目标。禁止将回复同步到动态。
- PlayerKeyboardPolicy 和 FullscreenPlayerOverlay 对应前台激活且布局稳定后注册快捷键，输入文字时暂停接管快捷键。Esc 可退出自定义全屏。Apple 的快捷键无需强制召唤软件键盘，仍需外接键盘实测。
- SharedContainerFreeDragPhysics 在短边约 80% 的拖动距离达到 60% 缩放下限，手指继续平移。保留抬指速度、尾段衰减和再次抓取。本地取消采用 170 毫秒时间曲线近似 Android 容器的打开进度。跨页来源封面和落点动画仍有差异。
- ProfileLayoutPolicy 对应常规宽度下的个人页双栏，背景根据两栏的实际偏移量统一滚动。辅助功能大字号保留单栏。仍需 iPad 核对窄窗切换、滚动和背景，未移植全部壁纸效果。

## 0.8.13（142）番剧分集和续播

对照上游 680 的 BangumiRepository、BangumiResumePolicy、BangumiSeasonActionPolicy、BangumiCurrentPlaybackTracker 和 BangumiDetailEpisodePanels。

- 将详情、选集和追番面板原先的三次详情请求合并为一次。缺少正片或分组字段时再请求 `pgc/web/season/section`。主响应优先，空组隐藏，补充失败保留原内容并提供手动重试。
- 按分组生成待播放列表。切换季度、正片和预告时分别核对剧集编号与 CID。保留没有 BV 的合法番剧集，缺少必要编号或地区受限的条目只显示原因。服务器明确拒播且没有返回 video_info 时停止线路回退。
- 追番和追番状态写入检查当前账号，会话变更后不再复用旧结果。详情展示季度、地区、题材、权限标签和当前集。播放页首帧后才更新本次播放的分集。续播受记忆、隐私、云端设置和历史账号约束，已有本地记录时优先使用本地秒数。
- 自动化用例覆盖分组、去重、错季、权限、续播和切换到预告再返回正片。构造数据不能证明公网番剧、实际付费权限、追番写入或切集后的音画准确。课程、独立番剧播放控制、稍后再看和折叠过渡仍待完善。

## 0.8.12（141）与上游 680

[本批 Android 差异](https://github.com/jay3-yy/BiliPai/compare/cd3324cec6ccea539a72d8c24de92f113ad6b21d...0ea6fcb9fcd7329224cd113cc065a22f041ec733)涉及 30 个提交和 275 个文件。与 0.8.11 的来源清单重叠 70 个文件。仍有 55 个部分移植的导航入口，来源清单不用于估算完成度。

- VideoPlaybackViewModel、VideoDetailResponse 和 VideoInfoSection 对应 DetailTagRequest、DetailTag 和 VideoIntroduction。详情标签使用新接口及当前 CID，配乐与普通话题分开去重。BGM 标签默认关闭。账号或分 P 变更后不再引用旧结果。标签过滤插件的请求退避和推荐补取尚未接入。
- VideoPlayerDanmakuLoadPolicy 对应 BulletDurationGate。播放器时长无效时先看分 P 元数据。无缓存且两者都没有时，每 100 毫秒重新检查，最多等 600 毫秒后开始首段加载。关闭弹幕会取消挂起的窗口。
- SharedContainerFreeDragPhysics 和 VideoDetailTransitionPolicy 对应 FreeDragReturn.Motion 与 DetailDragTransform。按触点和相对旋转计算偏移，使用渐近缩放和临界阻尼回弹。系统返回由 NavigationStack 处理，未复刻跨页面共享封面的全部转场。模拟器短拖检查不能代替真机快速反向、触控辅助及 iPad 分屏验收。
- 680 还包含直播控制层与账号隔离、番剧折叠和分组、动态交互、搜索、消息、用户空间标签、网页会话和首页反馈变更。这些差异仍需后续移植及验证。原作者的 Android 原生服务和外观需按 Apple 平台能力逐项对照。

## 0.8.11（140）与上游 677

- 对照 PlayerLifecyclePlaybackPolicy，音频中断使用 iOS 27 的会话停用和恢复建议通知。只在系统建议恢复、原来有播放意图且没有手动暂停时续播。模拟器注入中断处理事件，真实来电和耳机切换仍待真机验证。
- 对照 VideoInfoSection、VideoInfoDisplayPolicy、VideoCatalogRepository 和 VideoActionFeedbackPolicy。接入默认展开偏好、简介与标签联动、desc_v2 精确作者、BV 和网页链接、话题及用户搜索。仅将网页地址交给系统，不打开本地文件链接。保留原有联合投稿去重和三连确认。成功提示不抢占操作，失败弹窗保留。
- 对照 RelatedVideoFilter、RelatedVideoPublicationGate 和 VideoDetailParentUiSnapshot。视频加载结束后才请求推荐，按会话和视频拒绝过时结果。保留上游单次返回的条目、顺序和尺寸。按 BV 与 CID 区分分 P，父页消失时记录播放意图、位置和列表行。恢复时核对登录会话，已删除分 P 不沿用旧时间。
- 模型测试覆盖重排、重复项、缺失值、错配账号和链接。界面测试加入展开与收起。公网推荐、返回手势中断、跨视频导航、横屏互动与真实账号仍待验收。按标签额外联网过滤、完整播放器状态和跨进程待播队列仍有差异。

## 0.8.10（139）与上游 677

- 对照 CommentScrollMemory、CommentReplyPreview、VideoPlaybackPolicies 和 CommentRepository。VideoCommentPage 保留最热页和当前其他排序的一个分页对象，切换排序时重建滚动会话。SwiftUI 按列表纵向点偏移恢复，不跨账号，也不持久化到磁盘。评论高度大幅变化时仍需检查滚动误差。
- 可见主楼按服务端顺序显示回复预览，不足时限一次第一页补取，优先保留已选条目，按 rpid 去重。切换排序、当前分页对象和账号后不接收旧结果。回复子楼时分别填根评论和直接父评论，图片上传完成后复核账号、页面及目标。定位到子回复但楼层不可见时保持只读。
- 模拟器的播放页操作用例新增评论预览、进入楼中楼和切换最新排序。未向平台发布内容。长列表恢复、跨端同步、真实拒绝和真实发布未验收，完整 gRPC 评论能力尚缺。

## 0.8.9（138）与上游 677

- 对照 PlayerErrorRecoveryPolicy 与播放生命周期，安装新线路时清除旧的等待状态。重复播放命令检查限于远程控制入口。模拟器复测首次请求超时、暂停换轨和播放中换轨。
- 对照 DanmakuManager、DanmakuSegmentWindowPolicy 与 DataManager，按会话、媒体、来源、CID 和请求令牌校验分段回调。初次请求失败可按上游读整片 XML 并按 360 秒切片。明确的平台拒绝不会触发回退。按弹幕 ID 去重，保留缺 ID 的各条记录，成功的空段与请求失败分开处理。回显须提交成功且仍在同一账号与分 P。
- 对照 DanmakuParser、AdvancedDanmakuData、DanmakuMerger、DanmakuSettingsStore 和 VideoDanmakuRenderSurface，按媒体时间在视频区域绘制模式 7。普通弹幕先屏蔽再合并，支持次数与屏蔽阈值、查看原文和屏蔽发送者。Y 轴旋转采用平面投影，未实现模式 9、遮罩、完整点击菜单和所有特殊效果。实发、边缘点按与密集场景未实测。
- 对照 BiliSubtitlePolicy、SubtitleOverridePolicyTest 与 SubtitleSeekEmulatorTest，自动开关考虑静音，缺轨时按实际可用字幕降级。手选仍只作用于当前播放会话，切换分 P 清空。双轨暂停跳转同时核对本机视频、音轨、字幕和静默区。

## 0.8.8（137）与上游 677

- Transport 与 NativePlayer 对照 PlayerErrorRecoveryPolicy、PlayerLifecyclePlaybackPolicy 和 VideoPlayerSurfaceRecoveryEffects。按失败原因决定重试、换线或停止，切轨成功再记忆，音轨单独回滚。画中画的开始、失败、结束由 AVKit 委托确认，跨页面保留原控制器。待真机验证后台、切账号、连续换轨和音频路由。
- PlayerSurface 与 PlaybackUI 对照 VideoPlayerZoomGestureModifier 和 VideoDetailFreeDragReturn。使用 SwiftUI 的点坐标及速度，按手势起点缩放，限制自由拖拽范围。未完整覆盖平板分栏和横竖屏动画。
- 历史优先读 history.cid，动态红点显示单独控制。ContinuationPolicy 中的评论、弹幕、下载、直播与首页策略仅按已接入的入口计入功能，纯策略测试不能证明界面可用。

## 0.8.7（136）与上游 676

- 对照 PlaybackHeartbeatPolicy、HistoryRepository 和 BackgroundAudioService，在线点播与听视频区分会话用时、最远位置和当前进度。移动端播放心跳和原有进度请求分开，间隔约 30 秒，暂停时补报并去重。按选定历史账号、会话、进度记忆、隐私与同步开关过滤。真实云端返回未验证。
- 对照 ListenVideoScreen 与 AudioPlaybackProgressStore，默认不自动播放。启用后每次启动首次进入听视频时，用本地队列、主账号和历史账号共同定位分 P，接近末尾时重播。同一进程不反复触发。已有播放、临时稍后再看、锁定及清除历史等情形不接管。未移植完整跨会话视频待播队列。
- 长按变速改为单行方向图标和数字。上游的自由跟手返回、播放超时与后台释放策略、首页推荐列数及分页游标、负反馈归因仍需逐项移植和验证。

## 0.8.6（135）与上游 675

- 按 VideoTriplePressState、VideoActionSection 和 VideoEngagementViewModel 接入详情页长按 900 毫秒三连、点赞和点踩互斥。VoiceOver 提供“一键三连”操作。首行四项，第二行最多五项，辅助字号两列。
- VideoTriplePolicy、VideoTripleSheet 与 Network 参照 ActionRepository、VideoInteractionUseCase 和 FavoriteFolderIdPolicy。确认前复查互动状态、硬币消耗和默认收藏夹。原创最多 2 枚，转载最多 1 枚，已投过则不追加。按点赞、同时点赞的投币、默认收藏夹的顺序补齐缺少的操作。投币前按当前登录凭据选用上游 App 或 Web 接口，发出后不切换接口重试。
- iOS 额外提供消耗确认。状态不全或收藏夹不一致时不发起三连。分步记录成功、明确拒绝和不确定的结果。仅当返回值与点踩方向相符才接受上游幂等码。普通接口操作、点踩和投币仍需要本人真机验证。
- 尚缺上游的完整联动动画、部分平板与竖屏交互、跨场景自动连播、部分高级弹幕、DLNA 和 Google Cast。新版动态返回刷新和空间页变化仍需逐项核对。

## 0.8.5（134）与上游 675

- 对照 VideoProgressScrubbingPolicy、FineScrubbingGuide 和相应用例，退出精调时参考上一触点和预览位置继续拖动。引导持续 1.5 秒，每个进程首次显示，关闭后仅在明显上滑松手时询问。取消跳转时不询问。
- VideoActionSection、VideoEngagementViewModel、VideoActionCountText 对应详情页统计和个人互动状态。验证整数、缺失值和溢出，个人投币回调按新总数去重，互动请求按登录会话、用户和视频隔离。保留笔记、缓存和稍后看。评论和分享可从操作栏触达。
- 对照 PlayerFeedbackGlass、GestureLevelOverlay 和 VideoPlayerGestureFeedback，在内嵌与全屏播放中显示音量、画面亮度、跳转和倍速反馈。滑动时区分 0、1–25、26–60 和 61–100 的音量图标，启用系统高对比或降低透明度时回退。长按超过 5× 的基础速度可保留。
- 0.8.5 使用合成响应验证操作栏。该版本的点踩、长按三连、小窗、竖屏自定义缩放、部分后台场景和新版动态刷新仍待移植。真实账号、机型和公网需要独立检查。

## v0.13.6 对照与本轮范围

iOS 0.8.4（133）根据 PlayerUpNextAndDrawerOverlays、PlaylistManager 与 EndScreenNextPromptPolicy 接入全屏侧栏、章节跳转、推荐列表、当前播放会话内的待播队列、片尾 5 秒提示或 8 秒倒计时。自动续播推荐默认关闭，独立于已有的列表设置。用户可插播下一条、调整顺序和清空队列。跨页面和重启后的队列保留、随机播放、部分外部列表编辑仍有差异。

ProgressHeatPolicy.swift、Transport.swift 和 PlayerSurface.swift 对照 PbpProgressPolicy、VideoProgressScrubbingPolicy 及上游测试。开启高能进度条后优先读 getPbpData，缺数据时可按分段弹幕统计。高能时刻可吸附，双击快进后提供 3.2 秒的跳转提示，优先选择前方 8 至 120 秒内的高能点，缺少时用下一章。未开启时不额外请求热度。离线不联网读取热度。超长视频暂限制 24 小时内。在线曲线、分段数据、实际推荐和自动续播仍需联网核验。

iOS 0.8.3（132）按 VideoDetailPlatformPolicy 和 PortraitDetailPresentationPolicy 接入普通全屏、竖屏入口和四种方向偏好。iPhone 只向播放视图所在场景请求方向，退出时恢复原方向。iPad 保留窗口，旋转仍受系统控制。VideoProgressScrubbingPolicy 的上滑精调、相对拖动、章节吸附与回到原点取消已接入，高能峰值吸附在 0.8.4 补充。空降助手跳过后 4 秒内可撤销，保留播放或暂停状态。

播放页评论和楼中楼支持有效时间跳转、按图片数量排版以及本地过滤。CommentBlockPolicy.swift、CommentBlockSettings.swift、Discussion.swift 和 LocatedDiscussion.swift 覆盖 UID、昵称、关键词、提及、纯表情和带货规则。长按评论可加规则并撤销。不修改服务器数据，仍需真实评论区的翻页、定位和互动验证。

iOS 0.8.2（131）接入空降助手的远程、本地、远程优先三种片段来源，可保存标记、修改类别、确认或屏蔽片段、操作 UP 主固定片头片尾及导入导出 JSON。标记窗口可同时添加多段，未编辑的时间根据重开时的进度更新。草稿仅在当前播放会话保存 5 分钟，账号、视频或分 P 改变即清空。远程投稿默认关闭，用户需先启用再确认。单独验证本地解析、合并和写盘，未向社区服务器实际投稿或投票。

iOS 0.8.1（130）接入播放页自绘控件、竖屏和全屏共用的分章进度条、双轨缓冲进度、播放中隐藏计时、清晰度、倍速、字幕、静音、选集、上滑折叠规则、章节卡与拖动预览。PlayerSurface.swift 复用 Transport 和同一个 AVKit 播放实例，保留系统控件选项。PlayerSurfacePolicy.swift 处理预览索引与折叠规则。getVideoshot 来自上游 ApiClient.kt，小尺寸、离线、请求失败时保留时间和章节提示。0.8.2 追加连续预览条，基于真实时间索引间隔和可用宽度排布，最多保留六张当前显示需要的预览图。可选单帧或关闭。

播放器和详情页仍为部分实现。滚动折叠的动画、部分手势和全屏面板、空降助手的自动识别、社区备份、服务器路由与统计、DLNA、Cast、特殊弹幕等尚有差异。上游 669 至 674 的搜索直播、壁纸、睡眠提醒等更新也需要继续核查。同步子模块和通过静态检查只能证明来源，真实视频、真实账号和设备适配仍需独立验证。

## v0.13.3 差异

已同步上游 ac4f465（668）。已接入首帧显示、错误恢复、分 P 切换、音轨选择和观看历史账号。起播时并行确认进度与选轨，预加载所选音视频的 AVAsset。播放详情确认后错开评论与推荐请求，视频卡片默认 16∶10，可选 16∶9 与优先官方图源的 4∶3，按可见键预加载相邻封面。直播间接入长按点赞与纯表情屏蔽。动态头像栏支持按账号置顶和隐藏，红点按作者更新和本次阅读记录显示。聊天头像转场与玻璃细节还需继续对齐。

## 如何读这份表

[导航清单](Tools/routes.json) 取自 ScreenRoutes.kt。下表逐项说明 iOS 端现有入口。**有实现**表示已在 Swift 代码中找到对应功能，**部分**列出已知差异，**系统**表示交由 iOS 服务处理，**按要求移除**表示有意省去的功能。每行只说明实现范围，不代表已通过全部联网、登录和真机测试。上游一个入口往往还有多个子功能，导航清单也不包含全部后台服务、插件和其他设备端。

| 上游入口 | 进度 | iOS 入口与差异 | 对应代码 |
| --- | --- | --- | --- |
| Home | 部分 | 首页推荐、关注、热门、直播与可选频道，按可见键和方向预加载封面并限制缩略图内存，推荐失败时明确标出热门回退。卡片菜单可“首页不感兴趣”，可按本机 BV、UP 主、分区与标题关键词列表过滤；缺少 Android 全部信息流样式与完整反馈策略 | App.swift |
| ListenVideo | 部分 | 0.8.44 转听时保留当前秒数，离线临时队列与常用队列隔离。启动后首次进入可按分 P 续播、听视频队列、上下首、缺失音轨时暂停并等待选音质、音频中断恢复、可用音轨与 AI 配音、系统媒体控制、定时、到期后重复与自定义淡出，未覆盖所有音效和音频路由 | PlaybackUI.swift |
| Search | 部分 | 视频、UP 主、番剧、影视、直播间以及专栏与话题。支持网页联想，视频可筛时长（五档）、分区（22 项，分区号按上游搜索表修正美食 221 与时尚 115）、发布时间（不限/一天/一周/半年/自定义，起止按当天 23:59:59 与本日或 N 天前 00:00 计算，HistoryFilterPolicy 同批的 SearchFilterPolicy.swift）与六种排序，筛选生效时图标变实心；缺少 gRPC 联想及部分高级筛选 | Explore.swift |
| SearchTrending | 有实现 | 搜索框下方的热搜与本机记录 | Explore.swift |
| TopicDetail | 部分 | 从搜索或动态进入话题动态分页，显示分享图、创建者、描述、浏览/讨论/动态计数与分享链接，按服务端 all_sort_by 显示排序段并切换 sort_by；缺少更多话题详情字段 | Activity.swift |
| Settings | 部分 | 首页右上角或我的设置，具体项目见下文 | Account.swift |
| Login | 部分 | 短信、密码、TV 与网页扫码、本人 Cookie、官方网页、多账号、加密传输。可在单台手机上主动保存官方登录码，在哔哩哔哩中从相册扫码并返回确认。授权另一台设备时打开官方确认页。符合上游规则的二次验证可读取脱敏手机号、完成安全验证、发送并验证短信，或在官方安全中心继续。短信默认 HD，密码默认网页，两者均可切换。网页短信已统一提交拨号区号与来源，需复测 86005。已接入 App 安全验证。验证码绑定手机号、地区、接口和本次请求。发码响应成功不代表手机已收到短信。HD 表单使用本机 Apple 型号和系统版本，需验证平台兼容性、真实登录与设备互传 | Login.swift |
| Profile | 部分 | 0.8.14 增加常规宽度双栏与共享滚动背景，需 iPad 验证。账号资料、下拉查看头像与个人入口，未提供所有个人资料编辑与会员功能 | Account.swift |
| AccountLedger | 有实现 | 我的账号记录中查看硬币和经验记录 | Inbox.swift |
| AicuQuery | 有实现 | 我的和 UP 主空间可进入 Aicu，单独同意后可按 UID、关键词、日期和层级查询评论与弹幕，支持排队、热搜、翻页和原内容跳转。视频、动态、专栏的评论按原内容及回复编号定位，弹幕按进度跳转。第三方返回与平台可见性需联网复验 | AicuPage.swift |
| History | 部分 | 0.8.15 提供本机继续待播队列的入口。已接入 676 播放心跳，云端效果待测。可选择独立的观看历史账号。本机与云端视频记录、搜索已加载记录、翻页和单项删除，核对播放账号、观看账号与登录会话，按分 P 读取进度。每行还会显示“已看完 / 已看 / 时长 / 已看时长”文案；封面进度条按上游 VideoProgressDisplayPolicy 计算（有云端记录时以云端为准、-1 表示看完、95% 以上算看完、没有进度不显示，ProgressDisplayPolicy.swift 同时提供“已看完/已看/时长/已看时长”文案），内容筛选按上游分成全部、视频、番剧、直播、专栏五类（HistoryFilterPolicy.swift：本机按媒体类型匹配，番剧/直播/专栏各自归类，其余算视频；非“全部”且本页为空时继续翻页），云端仍按视频取回，选番剧/直播/专栏时会提示切到本机。主动上报默认关闭，仍待本人多账号实测 | History.swift |
| PersonalRecap | 部分 | 本机最近 400 条分集与视频的时间段统计、作者排行。进度合计不代表真实观看总时长 | History.swift |
| Favorite | 部分 | 收藏夹新建、编辑、删除、搜索、排序、清理失效项及视频的批量移除、移动与复制。也可批量缓存已加载或选中的普通视频。非视频收藏（文章、笔记、已发布笔记、话题、课程）的解析、分页与移除映射已按上游移植（FavoriteCategoryPolicy.swift），收藏夹页可进入“非视频收藏”，按分类分页、左滑移除；五类都能移除，文章走 favoriteOpusAction 的 opus 请求体（action 3 收藏 / 4 取消） | ShelfBrowser.swift |
| FavoriteSubscribed | 部分 | 我的追番与订阅中浏览订阅收藏夹及合集 | Space.swift |
| Subscriptions | 部分 | 已关注的番剧和影视，详情页可切换“想看/在看/看过”追番状态（BangumiFollowStatus，pgc/web/follow/status/update）；我的追番/追剧页可按状态筛选（全部/想看/在看/看过，getMyFollowBangumi 的 follow_status），并支持批量选择后设置追番状态（updateBangumiFollowStatusBatch），批量模式可全选或取消全选当前已加载番剧 | Space.swift |
| LikedVideos | 有实现 | 我的点赞视频，受平台可见性限制 | Browse.swift |
| WatchLater | 有实现 | 加入、移出、单条撤销、自动分页、刷新已加载页、搜索、未看完筛选、排序、批量移动、复制和清理。按显示顺序播放或全部听，临时听视频队列不会覆盖原队列。支持已显示或所选普通视频的分集批量缓存。移除操作先确认再同步，尚未验证真实账号与列表更新 | ShelfBrowser.swift |
| LiveList | 部分 | 首页直播频道及推荐，限哔哩哔哩 | Catalog.swift |
| LiveSearch | 有实现 | 分区与发现中搜索直播间 | Discovery.swift |
| LiveArea | 有实现 | 直播父分区与子分区 | Discovery.swift |
| LiveAreaDetail | 部分 | 按在线人数分页，未包含全部筛选和直播标签编辑 | Browse.swift |
| LiveMatch | 部分 | 按日期和项目查看赛程，未提供完整赛季树和评分 | Discovery.swift |
| MatchInfo | 部分 | 队名、比分、阶段、直播间和可用回放 | Discovery.swift |
| LiveFollowing | 部分 | 关注的正在直播账号，未展示全部未开播预约 | Browse.swift |
| Following | 部分 | 关注、粉丝、关注与取消关注；关注分组的读取与排序已按上游移植（FollowGroupOrderPolicy.swift：编号必须为正且唯一、CSRF 非空、保存前校验集合未变、默认分组不参与排序）；“我的 → 关注分组排序”可拖动改名后的分组顺序并保存，保存前会重新读取一次以拒绝并发改动（FollowGroupOrderPage.swift）；粉丝列表可加入黑名单、关注列表可取消关注、黑名单可移出（统一走 modifyRelation） | Space.swift |
| DownloadList | 部分 | 下载列表可按标题、UP 主、分集、合集名、BV 号与画质搜索（中文、全拼、首字母），五种筛选（全部、进行中、已完成、合集/分P、纯音频）、六种排序（最近缓存、最早缓存、文件从大到小、时长从长到短、标题、下载中优先）与合集/分P 分组，已缓存与队列合并在同一列表；最近离线续播的选择策略已移植（DownloadListPolicy.swift）但未接界面。列表批量获取分集、确认可用画质与重试失败项，分集选择、批量队列、并发、暂停、续传、音质偏好、实际轨道信息、轨道检查和删除。可批量导出 MP4、独立音轨和多语言 SRT，保留特殊格式分轨 ZIP。离线页顶部提供“继续播放”入口，挑看过最远的已缓存视频（至少 5 秒，DownloadList.offlineResume）；进程退出后队列恢复为暂停；失败项按 30/60 秒自动重试两次（只对瞬时故障，见 DownloadRecoveryPolicy.swift），进度按 200 毫秒节流且单调，离线播放失败按缺失、无权限、损坏、解码失败分类。iOS 不允许长期后台执行，尚无持续后台下载或自动补导出 | CacheViews.swift |
| OfflineVideoPlayer | 部分 | 0.8.44 同 BV 普通缓存续播和文件重验。0.8.36 新缓存按分 P 读取空降片段和章节提示，旧缓存不自动联网补取。沙盒内选集、音视频、进度和新缓存的章节，旧缓存不会自动补章，允许的番剧可缓存，可选逐轨缓存字幕和分段弹幕，字幕缺轨时保留可用轨道，可切换语言与双语字幕并读取旧版单轨文件。普通视频可保留缓存并主动切换到同一分 P 在线播放，缓存由本机账号共用，缓存分段内的模式 7 和受限 BAS 需实测 | Transport.swift |
| Dynamic | 部分 | 动态翻页、UP 主头像栏、指定作者筛选、置顶与隐藏、四种排序、在线标记、作者未读红点、视频筛选、文字与图文发布、标题、关闭评论、点赞、转发和删除本人动态。最多选 18 张静态图片。投票已按 DynamicVoteModels 与 DynamicVoteDialog 移植模型、payload 合并、单选/多选切换、截止与已投判定和请求体（DynamicVotePolicy.swift），投票卡片从 additional.vote 识别并兼容旧的 major.vote，并新增 getVoteInfo、doVote、vote/create、vote/update 四个接口，Service 增加 JSON body POST 通道；建票与改票的模型和校验（标题、2..20 个选项、choice_cnt、60 秒到 90 天）也已移植。预约仍未移植；动态的纯文本编辑已按上游移植（DynamicEditPolicy.swift：upload_id 格式、WBI 签名前的查询字段、标题为空时省略）；自己的动态可在菜单里“编辑动态”，保存后卡片即时显示新正文；编辑会带上已有图片（draw 取 src/宽高、opus 取 url/宽高/大小，按地址去重；字段已用锁定上游的测试样本 SpaceModelsParsingTest.kt:413 与 DynamicOpusAuthorTimestampTest.kt:53 核对），图片按上游放在 dyn_req.pics 而不是 content；含图动态会把 scene 切到 2，话题与发布选项可随编辑传入（DynamicEditTopic/DynamicEditOption），编辑表单可勾选“仅自己可见”并选择评论设置（开放评论/关闭评论/精选评论），未选时不发送 option；投票按上游 type 4 内容项保留（voteID/voteTitle） | Activity.swift |
| DynamicDetail | 部分 | 动态详情、原动态、图片浏览及图片评论回复，一级评论可手动同步到动态，部分复杂卡片会简化 | Activity.swift |
| ArticleCollection | 有实现 | 专栏页进入文集列表 | Reading.swift |
| ArticleDetail | 部分 | 正文、图片、文集、作者、赞、收藏和评论。复杂富文本可打开官方排版 | Reading.swift |
| Story | 部分 | 0.8.55 源码加入竖屏手势、控制栏、拖动缩略图、画质增强、互动侧栏、评论抽屉、UP 主预览、分享、中点切页、锁定、Wi-Fi 预载及普通详情与竖屏连播之间的进度交接。0.8.44 支持竖屏普通视频选集和同 BV 分 P。分区与发现中上下翻页播放短视频，可选音质与 AI 配音，与详情页共用首帧、全屏菜单、播放重试和兼容 MP4，未涵盖全部手势 | ShortVideo.swift |
| OpenSourceLicenses | 有实现 | 设置中查看 GPLv3 和原作者声明 | Account.swift |
| AppearanceSettings | 部分 | 跟随系统、浅色、深色、主题色和液态玻璃，未覆盖 Android 皮肤 | Account.swift |
| HomeSettings | 部分 | 首页频道排序、列数与缩放，可选三种全局视频卡片封面比例及首页相邻图片预加载，设置页可查看并清空首页不感兴趣的本机视频/UP/分区列表，缺少全部推荐过滤选项 | Account.swift |
| PlaybackSettings | 部分 | 弹幕合并、屏蔽计数、时间偏移、高级弹幕显示与普通弹幕点按开关。画质、优先和备选编码、默认音质、自动播放、续播、倍速和弹幕样式，分段章节（社区片段按类别颜色画在进度条上）、双指双击上一章或下一章、双指横向或纵向调速、全屏双击跳转、顺序和循环播放、鼠标滚轮，支持全屏横滑预览与取消、两侧调暗画面及调整应用内音量、自定义倍速菜单、默认与上次速度、长按分档或连续调速、上下边缘锁速、右侧长按下滑解锁、全屏防误触锁及画面比例记忆。全屏画面比例可选九种并按视频记忆，自定义控件已接入双指中心缩放、平移、释放后 1×–5× 限制、吸附开关与还原按钮，详见 0.8.16。字幕字体可在 SubtitleUI.swift 的“字幕字体”中导入 TTF、OTF、TTC：先校验扩展名与 32 MiB 上限，复制到临时文件并注册成功后才发布，最多保留 12 个，按 PostScript 名去重；文件缺失、被删除或名称不是纯文件名时回到系统字体。仍需验证竖向内嵌视频、真机多点触控与外设 | ChapterControls.swift |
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
| WebDavBackup | 部分 | HTTPS 连接测试、手动上传配置和预览恢复。远端快照的命名、PROPFIND 解析、最新版选择、保留数量与清理、目录探测（已存在/创建/回退确认）、基址与目录规范化、自动备份的完整性与 24 小时周期已按上游移植（WebDavBackupPolicy.swift），远端版本的列出、预览恢复与删除已接 HTTP（Preferences.swift 的 DAV），设置页可刷新列表、点行预览、左滑删除；上传改为写时间戳快照并按保留数清理，“下载并预览”取最新一份。无自动计划的实际调度、Android ZIP 全量恢复 | Preferences.swift |
| TipsSettings | 部分 | 设置中的使用指南，无全部分步提示开关 | SettingsTools.swift |
| KeyboardShortcutsSettings | 部分 | 0.8.14 增加自定义全屏 Esc 与输入避让。视频播放暂停、快进快退和弹幕切换，支持调整步长，无自定义键位 | Controls.swift |
| GamepadControlSettings | 部分 | 配对的扩展手柄 A、方向键及 Y 操作，需真机联调 | Controls.swift |
| BlockedListSettings | 部分 | 设置中的黑名单，UP 主空间可拉黑与解除 | Space.swift |
| CommentFraudHistorySettings | 部分 | 可选保存本人近期评论，手动核对访客接口的返回页，未命中不能推断删除或屏蔽 | Management.swift |
| IconSettings | 按要求移除 | 仅保留 BiliPai 蓝作为主屏幕图标，不打包额外图标和切换菜单 | — |
| AnimationSettings | 部分 | 减少应用内动画和底栏收起，缺少精细动画参数 | SettingsTools.swift |
| VideoPlayer | 部分 | 0.8.55 源码增加画幅折叠、HDR 与画质增强、过期地址恢复、DLNA、中转与可选 Google Cast、动态与私信分享、截帧标注、OCR、台词明信片、评论树、翻译、提及、配乐、AI 总结、指令和高赞弹幕。Google Cast 依赖官方 SDK。0.8.54 加入横向创作团队、成员独立关注和主 UP 关注按钮设置。0.8.53 统一稿件链接、分 P 和时间点分享，加入封面二维码卡片。0.8.52 增加获准稿件的片段导出，区分弹幕发送者标签和账号身份。0.8.51 补章节直达、AB 标记、字幕配色、弹幕列表互动和站内按钮确认。0.8.50 增加音效预设、扩音保护、顶部快捷项及已加载弹幕列表。0.8.49 补单耳混音、响度均衡、全屏菜单排序和 UP 标识。0.8.48 加入投屏遥控、弱网提示、翻转、选集与 BAS 本片跳转。0.8.47 显示 UP 主直播状态、合集位置和账号订阅入口。0.8.46 半屏长按、锁速恢复、蓝牙断开续播与 BAS 文字透视。0.8.45 补底栏播放键、细进度条模式、手动线路、BAS 模板和弧线。0.8.44 更新简介标记、荣誉导航与双击分区，双向跳转时长可独立设置。0.8.43 加入云端权重分段与手机详情返回手势。0.8.42 全屏顶栏可配置，部分 BAS、会话静音与分帧首屏。0.8.41 加入官方蒙版、下一集预热、全屏手势及竖屏预览裁切。0.8.40 增加缺失线路记忆、互动分支到时处理、弹幕流速和定时重复。0.8.39 统一离开播放页设置和双轨后台策略。0.8.38 普通在线视频官方振动轨。0.8.37 全屏上下滑动切分 P 和合集。0.8.36 提供离线空降片段与章节提示。0.8.35 分 P 字幕和缺轨重试。0.8.34 相关推荐标签过滤和补查。0.8.33 可选动态环境光。0.8.32 空降助手分 P 过滤、角标和查询缓存。0.8.31 普通弹幕互动与高密度点按限制。0.8.30 读取分段总数，支持模式 7 路径和普通弹幕点按。0.8.29 跟进上游 687 的弹幕密度、简介与相关推荐阅读位置、评论布局交接。0.8.28 加入竖屏流停稳换片、暂停记忆、独立播完行为和推荐分页。0.8.27 加入播放页键盘映射、按键自定义、影院模式与当前帧预览。0.8.26 接入本地定位超时、拒绝时停止请求和无损音频解码回退。0.8.25 按实际窗口更新竖屏进出全屏的画面尺寸。0.8.24 接入锁屏控制、耳机切集和双向跳转。0.8.23 接入普通视频起播画质查询和异步补全。0.8.22 接入主动请求系统画中画与还原回调。0.8.21 加入应用内小窗及暂停状态交接。0.8.20 修复加载期间的自动播放请求覆盖稍后暂停的问题。0.8.19 处理交互返回时的弹幕和播放器控制栏重叠。0.8.18 增加全屏评论、换侧和独立滚动位置。0.8.17 接入播放页跟手折叠、位置恢复与折叠自动暂停。0.8.16 接入自定义播放器双指缩放、平移和还原。0.8.15 接入待播队列保存、随机轮次和分 P 插播。0.8.14 更新评论正文回复、快捷键与返回动画。0.8.12 更新分 P 标签、弹幕时长与自由拖拽返回。0.8.11 更新简介、作者统计、互动反馈和推荐返回。0.8.10 更新评论排序、位置、楼中楼预览和回复目标。0.8.9 更新双轨换线、弹幕窗口、重复内容筛选和模式 7，详见页首。已接入画内控制、单帧与连续预览、章节卡、全屏侧栏、待播队列、片尾提示、方向请求、高能曲线、精准拖动、评论时间跳转和屏蔽，详见本页顶部。0.8.7 更新临时倍速提示并接入播放心跳。0.8.5 按 0.13.7（675）同步精准时间轴退出重锚、首次引导约 1.5 秒与关闭时松手确认；详情操作栏读取真实 stat.like/coin/favorite/share/reply，显示全站总数、个人选中状态和已投币数，补分享和评论入口。0.8.6 接入点踩、长按三连和投币前复查，见本页顶部。按分集编号并行请求并核对详情、音视频独立线路、音轨错误时保留主画面并尝试同音质备用地址及其他普通音轨、主动校正与渲染进度分别计时、首帧和音轨检测、前台内嵌画面重新绑定、起播和中途卡顿超时切线、网络故障后重新取址与一次降档、播放设置与全屏同画质编码切换、明确解码失败时按备选和 AVC 回退、音质和 AI 配音选择、分段章节、社区片段按类别颜色标在进度条上、全屏章节菜单和双指双击切章、横屏选集、大屏侧栏、视频标签、倍速、字幕、点赞、投币、收藏、笔记、弹幕、评论、配乐、AI 总结、热门评论首屏复用和可重试的相关视频。互动视频可按剧情条件显示选项，支持定时选择、坐标选项、同分集跳转和切换视频轨。原生全屏接入剧情选择、弹幕与字幕，支持失败后重选，需真机确认全屏切换与线上复杂剧情。支持主副字幕、逐字高亮、时间偏移、字幕跳转与文件导入导出。已接入分 P 与 UP 主合集分区、嵌套分 P、选集搜索与倒序、联合投稿团队、转载投币上限和可选的在线人数。在没有备用线路时检查实际进度，暂停拖动与系统静音同步到分轨音频。切换视频和账号时校验互动对象，关注、点赞、已投币数和收藏状态独立更新，收藏夹支持多选和新建，提交前复核。播放器失败后手动重试会重新创建播放器，按已确认的分 P 恢复本次进度。普通访客视频登录后重新获取线路并保留暂停状态。播放信息提供阶段、码率、画面尺寸、缓冲与双轨进度。双轨音画可按输出类型校准。普通视频在获得原始播放权限后，可以手动检查并切换公开单文件 MP4，支持保留当前时间及切回原线路。支持从系统选择 AirPlay 输出，分轨视频需先取得可用单文件线路或在本机临时合并普通缓存。全屏画面比例可选自动、裁剪、拉伸、等宽、等高、16∶9、4∶3、原始和限制九种：固定比例先按目标比例算出内层视口再由画面适配，原始与限制按统一缩放渲染且从不放大，AVKit 自有布局处不改写其约束。本机笔记仍按账号保存；云端私有笔记在播放页菜单的“视频笔记”里读写（VideoNoteEditor.swift、VideoNoteSheet.swift）：Quill delta 正文、时间点 tags、摘要与 UTF-16 长度、保存与删除参数、错误码分支与 7 个 x/note 接口都已接上，编辑器状态、可见性、分享文案、空态与 AI 草稿按上游策略移植；公开笔记在同一个弹层里按页列出（每页 10 条、加载更多、点开可读正文并按上游样式渲染段落/引用/时间点，只打开 http(s) 链接，VideoNotePublicPolicy.swift）；AI 总结弹层可“存为笔记”，把摘要与时间点大纲写成草稿，已有笔记时按上游追加到末尾并提示。弹幕屏蔽规则按上游解析成关键词、re:/regex: 正则与 uid: 用户三类（逗号在正则括号内不切分，DanmakuRulePolicy.swift），屏蔽词输入框已改用这套规则；弹幕设置里可“导入屏蔽规则”，粘贴纯文本、JSON 或 XML 后先预览可导入条数与三类计数、跳过禁用项并列出无法识别的规则，确认后按条追加（DanmakuRuleImportSheet）。空降助手支持 16 类，AI 类及独家标签只显示，手动跳过、仅显示、总是跳过、跳过一次及忽略分开处理。进度条可选全部、仅赞助或隐藏。切换分 P 时取消旧请求。仅本地模式和缓存回放不取远程片段，片段静音与播放器个人音量分开控制。服务器查询默认按哈希前缀再按 BV/CID。投票回到提供片段的服务器，本地片段只在本机确认或屏蔽。UP 规则、库管理、JSON 导入导出和草稿见 SponsorLibraryPolicy.swift、SponsorLibraryView.swift 及 SponsorBlockSettings.swift。睡眠定时可选 5/12/20/30 秒淡出（窗口不超过剩余时间、平方余弦曲线、结束时按深夜与“播完当前内容”给不同提示，SleepTimerPolicy.swift）；换集续播建议按上游规则挑分 P（进度至少 15 秒、比当前多看 8 秒以上、优先更靠后的分 P，同分取靠前，ResumePlaybackPolicy.swift），合集分集已并入候选（标签为“第N集 标题”），每个目标只提示一次并记在本机；AB 循环可设 A/B 两点（至少间隔 0.5 秒，新点更早时自动交换，移动 A 会按跨度丢弃 B，播到 B 回跳 A，换视频清空，见 AbLoopPolicy.swift）。字幕字体的导入和渲染已实现，见 PlaybackSettings。DLNA 和高级弹幕字重已接入源码待实测。Google Cast 需另行链接 SDK，部分高级弹幕仍在移植 | PlaybackUI.swift |
| Space | 部分 | 作者资料、可下拉的空间头图、开播入口、投稿、动态、合集、专栏、音频、关注与粉丝。小店商品的解析与链接净化已按上游移植（SpaceShopPolicy.swift：价格前缀拼接、标签与权益用竖线连接、空行跳过、“查看更多”仅在开关打开时给出，链接只接受 http(s) 或经 url 参数解出的 http(s)）；小店请求需要 appkey 签名，未移植。支持充电排行（getUpowerRank，按舰长/提督等级筛选）与大航海列表（getMemberGuard，前三名领奖台与分页），支持勋章墙（getSpaceMedalWall，显示粉丝牌等级/佩戴/直播状态） | Space.swift |
| SeasonSeriesDetail | 有实现 | 合集和系列分别查询并分页 | Browse.swift |
| Live | 部分 | 播放地址按上游 LivePlaybackPolicy 解析候选：协议 HLS → http_stream，格式 fmp4 → ts → flv，编码 avc → hevc；音质表取房间的 accept_qn，缺失时回退共享档位表，只记忆协议、格式与编码，不保存房间地址。线路推进在同一候选内换下一条并跳过刚失败的域名，候选用尽再换下一个，全部用尽才按当前档位重新取址；403/404/412/5xx 与连接、解码失败换源，直播窗口前移时回到最新。首帧 7 秒预算、意外结束恢复、自动退出全屏和自动小窗的判定已移植，线路探测策略也已实现。房间页已接入清晰度菜单（取房间 accept_qn 或共享档位）与 HLS 线路菜单（列出已解析候选的协议与格式，切换时重新安装对应 URL）；403/404/412/5xx 与连接、解码失败会按 Live.advance 在同候选换下一条 URL、再换候选，全部用尽按当前 qn 重新取址，直播窗口前移回最新；线路探测已接入：对每条 HLS URL 最多两次 HEAD 测速，延迟按主机用 65/35 EWMA 记忆，菜单可“切到最快线路”；清晰度与线路偏好存入本机。另有 HLS、WSS 实时弹幕、历史回退、发送、醒目留言、勋章、撤回同步、在线榜和账号级纯表情过滤，支持轻点与长按连续点赞。直播投票面板可查看当前投票与历史，显示选项百分比、进行中/已结束与剩余或结束时间，可从弹幕页刷新，DM_INTERACTION 投票事件会实时刷新面板；礼物、舰队和互动消息以系统提示显示，直播间禁言、警告、切断与未开播提示也以系统消息显示，投票事件显示投票公告，关注互动显示关注人数，投票面板每 10 秒自动刷新并支持下拉刷新；待验证真实房间与平台写入，缺礼物面板与房管工具 | LivePlaybackPolicy.swift |
| AudioMode | 部分 | 听视频、系统音频输出选择、后台音频和系统播放控制，需真机验证耳机与锁屏 | Transport.swift |
| Bangumi | 部分 | 索引、时间表、番剧和影视分区，筛选维度有限 | Discovery.swift |
| BangumiDetail | 部分 | 0.8.13 增加独立分组补取、正片与预告切换、关联季度、续播和权限提示。保留简介、评分人数、追番统计、追番状态与取消。课程、稍后再看和完整折叠过渡未齐，真实账号写入待复验。 | Explore.swift |
| BangumiReview | 部分 | 短评、长评和阅读全文；短评的发布、修改、删除与点赞/点踩已按上游移植（BangumiReviewPolicy.swift，评分夹在 2–10、内容去空白、review_type 固定 2）；点评页可写短评、长按行点赞或点踩、本人可改可删 | Space.swift |
| BangumiPlayer | 部分 | 支持分组内选集与连播、首帧后回写当前集、按集恢复时间、权限拒绝提示和跳过片头片尾。真实切集、云端进度和番剧独立播放控制仍需完善。 | Transport.swift |
| Partition | 有实现 | 由上游提取 21 个分区和 5 类影视映射 | Discovery.swift |
| Category | 部分 | 分区内容、分页和排行榜，未覆盖全部排序 | Browse.swift |
| Onboarding | 部分 | 首次运行展示使用须知和三种可选预设，设置中可重放，未覆盖 Android 服务与公告渠道 | Welcome.swift |
| Inbox | 部分 | 消息分类、会话列表、确认移除、关注与粉丝通讯录、搜索关注的人和黑名单入口。未覆盖全部分组和垃圾箱 | Inbox.swift |
| ReplyMe | 有实现 | 回复通知、原评论引用、翻页、用户主页、原文、楼层定位与单条删除。定位失败可重试 | NoticeFeed.swift |
| AtMe | 有实现 | 提及通知、翻页、用户主页、原文、楼层定位和单条删除 | NoticeFeed.swift |
| LikeMe | 有实现 | 最新与累计独立显示、点赞用户分页、用户主页、原文、逐项开关和删除。支持定位评论与弹幕时间 | NoticeFeed.swift |
| SystemNotice | 有实现 | 系统通知分页、正文链接与视频编号、进入与刷新时同步已读、失败重试和删除确认。账号行为需实测 | NoticeFeed.swift |
| Chat | 部分 | 历史翻页、文字和单张图片发送、图片展示、本人消息撤回、已读、置顶、免打扰。举报的原因列表、提交条件与表单字段已按上游移植（MessageReportPolicy.swift），私信长按可直接选择原因并提交；缺少完整群聊管理，发送与撤回需本人账号实测 | Inbox.swift |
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
- [结构检查](Tools/check_swift.py) 在不装 Xcode 的机器上检查 Swift 源码：括号配对与 `#if`/`#endif` 配对（跳过字符串与注释）、顶层声明重复、以及 `Endpoint` 引用是否存在于生成表。它不能代替编译，只覆盖机器能确定的那部分错误。
- [设备包检查](Tools/check_ipa.py) 检查 ZIP、Info.plist、ARM64 可执行文件、设备 SDK、最低系统、图标和许可文件。[模拟器脚本](Tools/simulator.sh) 使用独立 Debug 构建检查界面、上游脚本、断点续传、线上双轨播放及缓存后的本机回放。本机故障检查通过延迟加载器和缺失音频文件模拟故障，真实网络情况仍需单独测试。本机回环测试只用上游视频和由它等比放大的测试画面，核对分段、404 后切换备用线路和实际播放尺寸。上游四份样本（30 秒独立画面、AAC、FLAC 和 3 秒带声音的 MP4）从 Android 的 debug 目录直接注入模拟器沙盒，未打进真机包。公开接口可能临时返回 HTTP 412，测试结果以对应运行记录为准。
- 音质选项根据当前平台返回的音轨列出，自动模式仅选普通音轨。AV1、HEVC 和杜比视界依赖设备支持。杜比、无损和配音还需用符合条件的视频、设备和音响实测，选中音轨不能证明实际音频输出格式。
- 私信、评论、动态通过系统照片选择器取图，单张上限 15 MB，转换为最长边 4096 像素的静态 JPEG 后提交，动图只发首帧。只有点击发布或发送才上传到平台，若后续提交失败，已上传的图片仍可能保留在平台。
- 通知和 Aicu 通过上游 REST 详情接口核对评论编号、内容编号、类型与根评论，回复列表沿用 iOS 页码分页。未复用 Android 的 gRPC 排序与分页实现。复杂的原生协议链接、已删除楼层和可见性差异仍需联网验证。
- 投屏只在用户要求时向平台请求地址，按账号选择可用授权，不会将 API 请求或账号 Cookie 交给接收设备。可临时合并的离线缓存需有额外存储空间。模拟器上的文件轨道验证不能验证电视或音响的实际输出。
- 自动化测试未使用真实账号发送验证码、私信、评论、投币、清理列表或修改收藏。还需验证平台风控、跨设备传输、弱网、长时间双轨同步、外设、后台音频、WebDAV 和实际签名安装。watchOS、tvOS、小组件、Android Auto、独立插件生态及其他直播平台均不在当前 iOS 应用中。
