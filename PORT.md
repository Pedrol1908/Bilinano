# BiliPai 0.14.3 与 iOS 0.8.22 功能对照

上游为 [jay3-yy/BiliPai 的 56b1d2d](https://github.com/jay3-yy/BiliPai/tree/56b1d2d0f3b085c3ffd626bf5ca08c6306cafd62)，版本 0.14.3（682）。Android 子模块固定在同一提交；已编译的 0.8.7（136）基线使用 0.13.8（676）。上游的 Kotlin 和 Compose 界面需要用 SwiftUI 重写。系统播放器、钥匙串、设备认证、相机和文件选择器使用 Apple 能力。

## 0.8.22（151）系统画中画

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
| ListenVideo | 部分 | 启动后首次进入可按分 P 续播、听视频队列、上下首、缺失音轨时暂停并等待选音质、音频中断恢复、可用音轨与 AI 配音、系统媒体控制、定时与淡出，未覆盖所有音效和音频路由 | PlaybackUI.swift |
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
| OfflineVideoPlayer | 部分 | 沙盒内选集、音视频、进度和新缓存的章节，旧缓存不会自动补章，允许的番剧可缓存，可选逐轨缓存字幕和分段弹幕，字幕缺轨时保留可用轨道，可切换语言与双语字幕并读取旧版单轨文件。普通视频可保留缓存并主动切换到同一分 P 在线播放，缓存由本机账号共用，未支持特殊弹幕 | Transport.swift |
| Dynamic | 部分 | 动态翻页、UP 主头像栏、指定作者筛选、置顶与隐藏、四种排序、在线标记、作者未读红点、视频筛选、文字与图文发布、标题、关闭评论、点赞、转发和删除本人动态。最多选 18 张静态图片。投票已按 DynamicVoteModels 与 DynamicVoteDialog 移植模型、payload 合并、单选/多选切换、截止与已投判定和请求体（DynamicVotePolicy.swift），投票卡片从 additional.vote 识别并兼容旧的 major.vote，并新增 getVoteInfo、doVote、vote/create、vote/update 四个接口，Service 增加 JSON body POST 通道；建票与改票的模型和校验（标题、2..20 个选项、choice_cnt、60 秒到 90 天）也已移植。预约仍未移植；动态的纯文本编辑已按上游移植（DynamicEditPolicy.swift：upload_id 格式、WBI 签名前的查询字段、标题为空时省略）；自己的动态可在菜单里“编辑动态”，保存后卡片即时显示新正文；编辑会带上已有图片（draw 取 src/宽高、opus 取 url/宽高/大小，按地址去重；字段已用锁定上游的测试样本 SpaceModelsParsingTest.kt:413 与 DynamicOpusAuthorTimestampTest.kt:53 核对），图片按上游放在 dyn_req.pics 而不是 content；含图动态会把 scene 切到 2，话题与发布选项可随编辑传入（DynamicEditTopic/DynamicEditOption），编辑表单可勾选“仅自己可见”并选择评论设置（开放评论/关闭评论/精选评论），未选时不发送 option；投票按上游 type 4 内容项保留（voteID/voteTitle） | Activity.swift |
| DynamicDetail | 部分 | 动态详情、原动态、图片浏览及图片评论回复，一级评论可手动同步到动态，部分复杂卡片会简化 | Activity.swift |
| ArticleCollection | 有实现 | 专栏页进入文集列表 | Reading.swift |
| ArticleDetail | 部分 | 正文、图片、文集、作者、赞、收藏和评论。复杂富文本可打开官方排版 | Reading.swift |
| Story | 部分 | 分区与发现中上下翻页播放短视频，可选音质与 AI 配音，与详情页共用首帧、全屏菜单、播放重试和兼容 MP4，未涵盖全部手势 | ShortVideo.swift |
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
| VideoPlayer | 部分 | 0.8.22 接入主动请求系统画中画与还原回调。0.8.21 加入应用内小窗及暂停状态交接。0.8.20 修复加载期间的自动播放请求覆盖稍后暂停的问题。0.8.19 处理交互返回时的弹幕和播放器控制栏重叠。0.8.18 增加全屏评论、换侧和独立滚动位置。0.8.17 接入播放页跟手折叠、位置恢复与折叠自动暂停。0.8.16 接入自定义播放器双指缩放、平移和还原。0.8.15 接入待播队列保存、随机轮次和分 P 插播。0.8.14 更新评论正文回复、快捷键与返回动画。0.8.12 更新分 P 标签、弹幕时长与自由拖拽返回。0.8.11 更新简介、作者统计、互动反馈和推荐返回。0.8.10 更新评论排序、位置、楼中楼预览和回复目标。0.8.9 更新双轨换线、弹幕窗口、重复内容筛选和模式 7，详见页首。已接入画内控制、单帧与连续预览、章节卡、全屏侧栏、待播队列、片尾提示、方向请求、高能曲线、精准拖动、评论时间跳转和屏蔽，详见本页顶部。0.8.7 更新临时倍速提示并接入播放心跳。0.8.5 按 0.13.7（675）同步精准时间轴退出重锚、首次引导约 1.5 秒与关闭时松手确认；详情操作栏读取真实 stat.like/coin/favorite/share/reply，显示全站总数、个人选中状态和已投币数，补分享和评论入口。0.8.6 接入点踩、长按三连和投币前复查，见本页顶部。按分集编号并行请求并核对详情、音视频独立线路、音轨错误时保留主画面并尝试同音质备用地址及其他普通音轨、主动校正与渲染进度分别计时、首帧和音轨检测、前台内嵌画面重新绑定、起播和中途卡顿超时切线、网络故障后重新取址与一次降档、播放设置与全屏同画质编码切换、明确解码失败时按备选和 AVC 回退、音质和 AI 配音选择、分段章节、社区片段按类别颜色标在进度条上、全屏章节菜单和双指双击切章、横屏选集、大屏侧栏、视频标签、倍速、字幕、点赞、投币、收藏、笔记、弹幕、评论、配乐、AI 总结、热门评论首屏复用和可重试的相关视频。互动视频可按剧情条件显示选项，支持定时选择、坐标选项、同分集跳转和切换视频轨。原生全屏接入剧情选择、弹幕与字幕，支持失败后重选，需真机确认全屏切换与线上复杂剧情。支持主副字幕、逐字高亮、时间偏移、字幕跳转与文件导入导出。已接入分 P 与 UP 主合集分区、嵌套分 P、选集搜索与倒序、联合投稿团队、转载投币上限和可选的在线人数。在没有备用线路时检查实际进度，暂停拖动与系统静音同步到分轨音频。切换视频和账号时校验互动对象，关注、点赞、已投币数和收藏状态独立更新，收藏夹支持多选和新建，提交前复核。播放器失败后手动重试会重新创建播放器，按已确认的分 P 恢复本次进度。普通访客视频登录后重新获取线路并保留暂停状态。播放信息提供阶段、码率、画面尺寸、缓冲与双轨进度。双轨音画可按输出类型校准。普通视频在获得原始播放权限后，可以手动检查并切换公开单文件 MP4，支持保留当前时间及切回原线路。支持从系统选择 AirPlay 输出，分轨视频需先取得可用单文件线路或在本机临时合并普通缓存。全屏画面比例可选自动、裁剪、拉伸、等宽、等高、16∶9、4∶3、原始和限制九种：固定比例先按目标比例算出内层视口再由画面适配，原始与限制按统一缩放渲染且从不放大，AVKit 自有布局处不改写其约束。本机笔记仍按账号保存；云端私有笔记在播放页菜单的“视频笔记”里读写（VideoNoteEditor.swift、VideoNoteSheet.swift）：Quill delta 正文、时间点 tags、摘要与 UTF-16 长度、保存与删除参数、错误码分支与 7 个 x/note 接口都已接上，编辑器状态、可见性、分享文案、空态与 AI 草稿按上游策略移植；公开笔记在同一个弹层里按页列出（每页 10 条、加载更多、点开可读正文并按上游样式渲染段落/引用/时间点，只打开 http(s) 链接，VideoNotePublicPolicy.swift）；AI 总结弹层可“存为笔记”，把摘要与时间点大纲写成草稿，已有笔记时按上游追加到末尾并提示。弹幕屏蔽规则按上游解析成关键词、re:/regex: 正则与 uid: 用户三类（逗号在正则括号内不切分，DanmakuRulePolicy.swift），屏蔽词输入框已改用这套规则；弹幕设置里可“导入屏蔽规则”，粘贴纯文本、JSON 或 XML 后先预览可导入条数与三类计数、跳过禁用项并列出无法识别的规则，确认后按条追加（DanmakuRuleImportSheet）。空降助手支持 16 类，AI 类及独家标签只显示，手动跳过、仅显示、总是跳过、跳过一次及忽略分开处理。进度条可选全部、仅赞助或隐藏。切换分 P 时取消旧请求。仅本地模式和缓存回放不取远程片段，片段静音与播放器个人音量分开控制。服务器查询默认按哈希前缀再按 BV/CID。投票回到提供片段的服务器，本地片段只在本机确认或屏蔽。UP 规则、库管理、JSON 导入导出和草稿见 SponsorLibraryPolicy.swift、SponsorLibraryView.swift 及 SponsorBlockSettings.swift。睡眠定时可选 5/12/20/30 秒淡出（窗口不超过剩余时间、平方余弦曲线、结束时按深夜与“播完当前内容”给不同提示，SleepTimerPolicy.swift）；换集续播建议按上游规则挑分 P（进度至少 15 秒、比当前多看 8 秒以上、优先更靠后的分 P，同分取靠前，ResumePlaybackPolicy.swift），合集分集已并入候选（标签为“第N集 标题”），每个目标只提示一次并记在本机；AB 循环可设 A/B 两点（至少间隔 0.5 秒，新点更早时自动交换，移动 A 会按跨度丢弃 B，播到 B 回跳 A，换视频清空，见 AbLoopPolicy.swift）。字幕字体的导入和渲染已实现，见 PlaybackSettings。缺少 DLNA、Google Cast 和部分高级弹幕等 | PlaybackUI.swift |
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
