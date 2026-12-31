# BiliPai 0.16.2 与 iOS 0.8.55 源码功能对照

上游为 [jay3-yy/BiliPai 的 10742da](https://github.com/jay3-yy/BiliPai/tree/10742da31470306292aa7786122ab0817efa2d80)，版本 0.16.2（711）。Android 子模块固定在同一提交；已编译的 0.8.7（136）基线使用 0.13.8（676）。上游的 Kotlin 和 Compose 界面需要用 SwiftUI 重写。系统播放器、钥匙串、设备认证、相机和文件选择器使用 Apple 能力。

## 0.8.55 源码进度

- 主评论和子回复遇到重复置顶项、已删项或被过滤的商品内容时，按实际新增结果限量续读，逐页保留成功偏移。同步动态返回不明时可手动浏览本人动态与图片核对，回执仅增加原图数量，不替用户认定成功或重发。没有进行网络请求、账号写入或运行断言。

- 外部媒体播放页可临时切换备用线路、回到上次确实出画的同集线路、打开下一集和回到直播边缘。目标集解析失败、待授权或二次过期时允许按目标手动重取；继续沿用原来源授权、链接重取次数及来源隔离。未联网解析、播放或运行断言。

- 视频笔记对含图片或复杂引用的稿件提供独立只读预览，图片仅点击后按上游可信域名读取。可定位已确认来源的时间点，跨分 P 沿用确认和重试。可编辑稿保留链接目标和原引用，修改链接文字时保护原始属性，引用修改支持撤销。未增加上传或新建链接，未运行网络、设备或断言。

- 串行分片沿用上游 15 秒请求时限及 25 秒分片等待边界，用户限速主动暂停的时间单独扣除。退避和重试共享当前分片预算，时间到后取消原请求，迟到回调不能完成新读取。未运行弱网、限速或解码测试。

- 伴读预览按评论页或弹幕段显示取样进度与失败情况，支持本页暂停继续、沿用原时间点和只补读缺失分段。切换账号、视频、授权或进入后台清掉当前材料，补读后重新预览，不自动发送。沿用四路并发与最多十二段抽样。未调用外部模型，未运行网络、编译或断言。

- BAS 弹幕按属性二分查找当前关键帧，跳转、缩放时保留原始单位和分段曲线。多行文字按画布限量缓存 Core Text 排版并使用原生描边与阴影。空路径保留时间轴，非文字节点不能作为父层。沿用路径、节点上限与动作权限，未进行画面或性能验证。

- 增强并发播放在低于 5 秒缓冲且有空闲名额时，首片可另选已授权同轨主机并行请求。慢速补片和短响应续读仅保留通过范围与强 ETag 约束的最长前缀，按顺序交付胜出的完整数据。增强模式最多三轮，共享分片 25 秒预算，限时等待且不重试明确拒绝。播放网络信息单列首片并行次数。来源 CdnPlaybackDataSource，未运行网络或设备验收。

- 按 CdnPlaybackDataSource 区分并发主动让出与实际失败。清空缓存或切网后，同一长读取可在下一个安全窗口重新调度，旧请求仍禁止回写缓存、命中和发布统计。真实分片失败后该次读取保持单连接。解码失败只清理当前代实际使用过缓存的来源。未运行换网、清理或媒体测试。

- 自定义时间轴在窗口、分屏、横向轨道、显示比例或毫秒时长改变后取消旧拖动，清除弹幕与定位预览，避免按旧宽度提交时间。保留一个物理像素内的布局波动与精准预览的纵向移动，未改系统 AVKit 进度条和键盘快捷键，未执行窗口或设备验证。

- IPTV 订阅失败可按上次更新时间打开本机列表，主附源只成功一部分时保留完整缓存，允许切换本次临时列表。按频道保存首选线路并按地址摘要匹配，更新时保留收藏与线路设置。播放中临时切线不改首选。复用 BpxIptvPlaylistImporter 来源，失败恢复和线路偏好属于 iOS 适配，未联网、编译或执行断言。

- 空降后撤销走双轨用户定位路径，暂停等待旧音轨并按新定位同步。AB 回 A 途中撤销仅接受新请求的画面位置，定位取消或无法确认时不宣称回到起点。已写未运行的跨圈撤销断言，音画同步仍待后续设备验收。

- BPX 频道页允许用户主动在同一插件的其他频道、分类中查找收藏和分集进度。一次读取指定的一页或一条详情，以稳定标识匹配并由用户确认，重排后按新顺序定位。同名与重复标识不自动认领，更换脚本后不沿用旧来源授权，未扩大脚本网络权限。未运行断言、脚本或真实媒体。

- 空降片段投票、纠错、本地确认和屏蔽绑定当前播放、账号及片段列表，刷新时保留在途请求的占位并丢弃旧回执。无痕时隐藏社区投票及纠错，超时、断连与服务端异常保留为未确认，当前片段可查看最近一次反馈。未改变新片段投稿流程，未发送真实反馈，未运行断言或构建。

- 双语字幕仅标记实际绑定的轨道，可单侧改选、互换后等待缺轨恢复或放弃等待。导入字幕可分配主副轨或仅加入列表，按来源浏览字幕并把现有轨道设为播放轨。全屏和内联支持只剩副轨时开启副字幕。仅使用清单现有轨道，未接入额外翻译服务，未编译或验证。

- 双指切章识别期间拖动、定位或切换输出会中止旧手势，并遵循振动开关。同一投票的命令卡共用已投状态，小窗内支持滚动与独立关闭。卡片有空间时按测量结果错开，空间不够时保留原叠放顺序。没有执行断言、界面测试或真实投票。

- 视频笔记支持在同一稿件内粘贴含多个时间标签的纯文本和富文本，保留原标签的分 P 和来源。歧义、超量和未知标签保留为文字，无法保留原标签的替换会中止。整次粘贴可以撤销或重做，从选中标签进入既有定位和跨分 P 确认流程。未增加图片上传，未执行编译或断言。

- 分 P 切换与自动返回均未成功时，内联及全屏菜单保留原分 P 的精确时钟与暂停意图，可按原选择重试、单次按当前设置和默认配音重取，或按目标分 P 自己的定位重新打开。限制在原账号、原访问和明确的两个分 P 内，过期操作、权限拒绝与换号不提供这组额外操作。未执行编译、断言或设备验证。

- 711 双语字幕目录撤回与恢复。临时缺失一轨时保留原手选轨道的键、语言和模式，返回同一分 P 后按最新目录重新绑定。预览和导出按每一轨的版本独立作废旧结果。没有新增翻译服务，保留 24 项会话上限及无痕隔离。补待执行 checkCaptionDirectory711c，未运行。

- 711 播放页评论发送回执。本机收到明确编号后可只读定位，发送结果未知时用户可在原账号和原回复目标下翻页查找候选。保留原草稿和发送限制，不凭相同文字断定发布成功，不自动重发。同步动态仍需另查。补待执行 checkCommentReceiptLookup711，未使用账号。

- 711 弹幕规则热切换。全屏池和画面共用过滤状态，设置变化后旧的点击、冻结与热门计数失效。零透明度普通弹幕不再占据触摸或热门位置，保留原始弹幕。补待执行 checkBulletProjection711c，未运行。

- 711 播放信息和网络设置按当前双轨展示有效读取、续读成功、分片失败回退和平台拒绝原因。并发调节优先采样顺序交付的有效字节，不累计未采用的慢片副本。用户取消和策略变更不算线路失败。切轨、换网和无痕清除相应统计，事件不写入媒体地址。附待执行 checkTransferEvents711，未做网络压测或编译。

- 711 外部媒体频道内跨分类定位。主动查找时在同一挂载的其他分类轮换分页，独立保留翻页游标、失败重试与已找到记录，每次最多四页及十二个详情。点选后按原页面和实际 ID 重新读取，重排时按分集匹配。切分类、撤权、修改记录或进入无痕后丢弃旧查找。无稳定 ID 的条目不根据同名推断。没有跨频道检索、通用网络权限或外部账号调用。附待执行 checkBpxCategories711，未运行脚本或播放器。

- 711 竖屏列表切换首帧前暂停和退出。预设进度单独不能确认新页，手动暂停可以取消上一确认页的自动恢复。选集面板、切歌与随机开关同时绑定队列与本次播放。补待执行断言，未运行设备验证。

- 711 伴读评论、观点和弹幕梗样本绑定本次统一过滤配置。设置变化、账号或视频变更时拒收过期结果，文字样本需要重新读取并确认。无关筛选设置也可能触发重读。峰值只计数。已经送到模型的内容无法撤回。仅已写源码和断言，没有发送真实模型请求。

- 711 播放页 iPad 鼠标。仅在整窗详情与评论列表内处理主键纵向拖动、减速和滚轮结束，保留系统触摸与滚轮。多窗口、输入框、横向控件和辅助操作不接管，没有全局模拟触摸。待执行 checkDetailMouse711a 及后续外设操作。

- 711 空降助手与 AB。多个自动跳过区间相接并覆盖全圈时，保留 A 点起始内容。尾段跨 B 点则直接回到 A 点，统计截止至 B，部分跳过不报完整片段的社区观看。保留原始撤销对象、静音和跳过一次语义。已附待执行 checkSponsorLoop711，未运行播放器。

- 711 听视频黑名单和返回播放条。支持播放中曲目、队列与合集入口，整条 BV 移除与跳转、清空后暂停、管理和恢复。监听列表按主账号保存屏蔽项，接力时保留当前项，纯本地队列除外。最小化后保持返回入口，切回视频按当前曲目重建详情。独立本地音乐、空间投稿和歌手列表尚未完整接入。已写待执行断言，未编译或实机操作。

- 711 播放页相关推荐、弹幕和评论接入内容过滤。原弹幕保留到显示前，普通、高级、BAS 和全屏弹幕池使用同一设置，补同传高亮及提示冷却。主页、动态、搜索、排行榜及直播列表也读取相同规则。可预览规则备份，再合并或替换。播放页按需取标签和分区，每轮最多两批，每批至多 32 个请求。导入会拒绝超过 240 个 UTF-16 单元或包含高风险嵌套的正则表达式。实际迁移、显示和性能尚未测试。

- 711 连续切换分 P。可保留最后一次正常出画的 DASH 分 P 及原位置，原线路全部失效时同账号、同 CID、同配音和原画质最多重新取流一次。403 需在对应轨道上同时匹配文件和有效期，撤权、缺轨、禁用镜像和路由变化不能借恢复绕过。仍保留原暂停意图和重选失败分 P 的入口。附待执行 checkPreviousPartRenewal711，未编译或复现双轨过期。

- [上游 710 至 711](https://github.com/jay3-yy/BiliPai/compare/12ac7375ed33084314140b3211625dc68b76055d...10742da31470306292aa7786122ab0817efa2d80) 共 7 个提交、117 个文件。更新 Android 固定来源、接口生成器与着色器来源。BPX 媒体清单从 Android 构建文件读取兼容上限。合并过滤器、听视频黑名单和返回入口的移植另行记录。未运行复核、测试或编译。

- 外部媒体线路过期重取时，默认播放遵循新清单的默认线路。iOS 仅对本次显式手选且仍能唯一识别的同一媒体线路预选并重新确认，无法匹配则列出候选供重选。独立音轨随视频一起切换，保留暂停意图、倍速及静音，原位置超出新时长时提示并从头播放。真实地址过期、授权和双轨恢复尚未实测。

- 缓存视频接入当前列表与全部缓存、定位、超过 6 项时搜索和二次确认删除非当前项。按账号、播放实例、实际音画文件与缓存版本绑定操作。选中后仅从缓存启动，不回退网络。普通视频按 BV、可识别番剧按 season 分组，跨 BV 合集缺少上游 groupKey，不自动合并。自定义全屏隐藏控件时支持底部中央上划，系统边缘留给 iOS，原生全屏由菜单打开。设置备份加入缓存手势和新视频默认评论排序。已附未执行断言。

- 缓存视频的字幕面板可主动联网更新，遵守账号、当前分 P 和仅 Wi-Fi 设置。新字幕先写入独立目录，再提交缓存索引。失败时保留旧字幕，更新后保留选轨、导入与偏移。未实现下载列表的批量更新和外部导出目录同步。未联网或执行断言。

- BPX 频道卡片、搜索、详情和相关内容的封面独立于播放按钮。逐张确认域名后才由宿主读取 HTTPS 缩略图，凭据、签名、私网和无效地址仅显示占位。离开、锁定、切后台或撤销来源时取消并清图，不持久化封面。未执行断言或公网请求。

- 主搜索结果按已启用来源展示“扩展搜”，来源内按挂载优先级排序。明确点选后才把提交的关键词交给该离线脚本，不广播到所有来源。切账号、锁定、修订授权或进入无痕时撤下入口。站内 BV 结果优先打开原生播放页，仅转交 BV 号，不采用扩展提供的外链或媒体属性。没有开放脚本网络或任意 URI。已写来源排序、会话和 BV 分流断言，未执行。

- BPX 频道增加详情收藏、最近 10 项续播和当前分类内手动跨页查找。每轮最多读 4 页和 12 个详情，支持停止、继续与重试。用来源和分集的原始 ID 正向匹配本机记录，不从历史摘要推算地址，不新增持久化标题或链接。匿名分季、歧义分集、其他分类或来源不再提供的记录无法自动定位。未运行断言。

- 播放详情的系统侧滑返回在 UIKit 交互转场期间冻结列表、延迟退出，取消后按新的折叠高度恢复阅读位置。旋转、分屏、键盘升降或输出变化会使旧的拖动和折叠暂停回调失效。依赖原生导航转场回调和 SwiftUI 布局测量，未在设备上执行。

- 在线播放中断网导致首次笔记读取失败，联网后在同一会话且前台空闲时重读一次。保存和删除回执未明时只允许手动查询。公开笔记可刷新与原页重试，仅在专栏、原视频和分 P 时间点归属明确时跳转，跨 P 复用已有确认。归属不明的旧笔记仅供阅读。纯离线播放器仍未开放笔记会话。未执行断言。

- 伴读合并进行中的相同采样，账号、CID、隐私、时间范围、防剧透与筛选条件隔离。各使用者独立授权和取消，最后一人退出时取消读取，已结束样本不复用。未运行并发断言。

- 空降助手与 AB 循环共用同一时间轴。iOS 在自动跳过会覆盖整个有效循环时保留该段，关闭循环后可触发，不提前耗掉“仅一次”。局部重叠、显式跳过和静音保留原逻辑。记录按实际片尾截断，撤销和投票使用原始片段。管理页和竖屏菜单按来源、动作和生效策略显示，分类颜色随进度条。未运行断言或设备场景。

- AI 伴读按每批读取复用当前 CID 的弹幕权限，撤权时作废样本，最新评论排除置顶。预览和发送内容区分未抽样与读取失败的分段，防剧透时间点受提问进度及回拖位置共同限制。发送仍需本次预览确认。只写了源码及待执行断言，未连接模型或真实账号。

- 字幕列表允许独立选择浏览轨、定位和高亮当前句，不更改播放中的双语选轨。增加 ±100 毫秒微调、样式页时间入口，以及从平台轨道、缓存和导入文件选择整轨导出。导出使用原始时间轴，文件交由 iOS 系统面板保存。独立浏览或导出失败需用户刷新目录重选。已附未执行的时间和重叠行断言。

- 播放页评论可分别指定新视频默认最热或最新、切换当前页排序。删除后依据删除前的可见顺序分别恢复正文和侧栏位置，iPad 评论预览显示实际排序。上游默认偏好使用 3/2，本端已有“回复最多”保留在单页菜单。删除时的翻页与手动滚动竞态仍待实测。

- 普通视频当前前台 DASH 双轨接入按需/固定/自动并行读取。按 90 秒内的节点速率分摊分片，对首片延迟允许备用线路补片，按字节顺序交给 AVFoundation。换网、换账号、进入无痕或限速时退出并行，默认不使用蜂窝。只使用当前音视频轨已返回的有效 HTTPS `/upgcxcode/` 下 `.m4s`，跨线路要求相同路径、长度和强 ETag。未开放自定义主机或替换签名地址，系统直连、后台、投屏和直播不走此路径。速率、弱标签、分片边界及设置备份等断言已写，未运行，实际缓冲和网络消耗待验证。

- 710 图文评论与回复。每张图片确认后显示进度，提交正文前可取消，退出或修改草稿后迟到的回执不再清空新内容。无痕回执按当前草稿隔离，提交后结果不明时保留待核对提示。取消上传不撤回已到服务器的图片。补了待执行断言，未使用真实账号上传或发评论。

- 710 全屏和半屏调速。双指动作判轴后使用同一基准，重复档位不重复提交。新增三指取消、锁速取消恢复、章节双击目标校验与延迟回调隔离，投屏或媒体项切换时旧手势失效。原生 AVKit 捏合与系统栏仍交由系统管理。附待执行断言，未实测。

- 710 普通视频分 P 切换。预热任务按实际网络路径绑定，交接时再次读取轨道有效期、音频路由、偏移和播放速度。第三次点选保留原有已确认画面的回退资格，真正返回前再按当前网络和省流策略选择可恢复的原双轨。不能安全回退时保留当前恢复流程或提示重试，未为旧分 P 自动重取低档。待执行断言已补，未编译与实测。

- 710 BPX v2 本机视频来源。插件设置支持审阅、安装、替换、停用和移除，按账号与安装实例隔离。复用现有禁止脚本联网的独立 Worker，连接频道筛选、站内扩展搜索、分页、详情、EPG、相关内容、分集和 media.resolve，空线路或播放失败时按条件重新解析，过期结果和播放失败累计最多两次自动刷新。更换服务器需单独确认，切片或撤权取消旧请求。保留上游 external-vod-template 源码供用户主动试用，未执行脚本。自定义后端、脚本网络和存储未开放，未展示第三方封面或打开链接，收藏和进度只在可重新定位的条目上展示。待运行断言已登记，本批未测试或编译。

- 710 播放页横滑与笔记。内容区域按可见标签顺序横滑，优先垂直滚动、内层横向控件和系统返回，取消时中断旧折叠回调。预览呈现当前列表和目的标签。连续富文本笔记新增窄屏预览、宽屏并排预览与时间点跳转，保留选区和撤销，跳转前重新匹配目标。已附待执行断言，未编译或运行界面。

- 710 普通弹幕。回显使用带延迟的当前播放时钟，切换位置后回到原发稿时间。无可靠弹幕 ID 时仅按本人标志和匹配字段一对一去除重复显示，缺失可靠身份时予以保留；同时保留合并计数、区分渐变来源，重置失去可见画面的冻结命中行。已附待执行断言，未运行发送或展示验收。

- 710 普通播放进度。在请求新分 P 之前、应用退到后台时保存已播放的原稿件进度。后台和前台上报分开，同一会话以成功回执判定一秒内的重复位置，保留后退和已播完状态，切换账号、关闭同步或无痕时撤回等待写入的进度。上报队列不持久化，已抵达服务端的写入无法撤回。附待执行断言，没有实际提交云端记录。

- 710 普通播放器 DASH 分片请求。收到不完整的 206 响应时最多延迟重试两次，强 ETag 可续接，无强标识重取整片。远端实体改变后停止复用旧轨，清理和无痕切换使在途请求失去写入资格，已命中片段不重复取流。保留 Transport 现有换线，尚未移植跨镜像并行和动态并发。已补待执行断言，未启动网络或播放器验证。

- 710 普通详情进入竖屏后的推荐。按当前稿件更新推荐种子，提供自动、短视频优先、首页推荐和当前视频相关四种来源，结合近看标题和作者去重。切换筛选只重建未看内容，顺序播放可等候下一批，外部播放列表独立。详情自动模式首次按条件加入首页及最多 60 条稍后再看。Story 使用对应主账号 HD 会话，纯网页登录在没有指定稿件时回退到个性化首页。未新增 TV 授权续期，访客沿用原请求方式。附待执行断言，未编译、未联网试播。

- 710 普通视频双语字幕。保留已读成功的一侧，给失败轨独立重试和错误说明，主副互换复用已有内容。目录刷新时保留手选语言的原始标识，目标轨重新出现后恢复，临时降级显示与用户请求的模式分开。已写待执行断言，未编译或运行。

- 710 外部媒体与 IPTV。已有 JS 模块在声明播放权限后，可从直连条目、分组或子集进入 AVKit 播放器，展示节目单，切线保留时刻及暂停，支持分离音轨、按账号与提供方保存本机进度与收藏、章节点按、弹幕与内嵌字幕。远程字幕单独确认，切换和退出取消。IPTV 原生导入支持主备 HTTPS 域名订阅、预览确认、缓存、分组搜索和换台，未生成 JS 包。通用 BPX 频道与动态解析刷新尚未接完，服务器协议受 AVPlayer 限制，系统独立全屏和画中画未覆盖自绘轨道，TTML 仅基础文本。已写入待执行断言。当前未编译、未做网络或设备验收。

- 710 视频伴读。按 CompanionInsights、CompanionInsightLoader、CompanionInsightPreview 接入热评与最新对照、近 30 秒弹幕梗和弹幕高峰，最新区只取返回的 replies。预览显示本次样本和时间，支持跳转、防剧透、过滤脱敏、回拖失效与逐次确认。未持久化对话样本，跨面板合并和跨会话历史待补。待执行 checkCompanionInsights710。

- 710 竖屏连播新增 AI 总结、时间点跳转、截图预览和同一播放器横屏展示。iPhone 优先请求系统旋转，受限窗口采用内部横向布局，保留竖屏控件。空降助手按 LocalSponsorStore 和 SponsorBlockPlaybackSession 接入当前 UP 白名单、本地库迁移、撤销提示、恢复声音和预览标记，撤销窗口为五秒。待执行本批短视频与空降助手断言，未调用真实接口。

- 710 详情页折叠与转屏。仅暂停时缩小按横、竖片各自的规则决定是否吸附，保留部分折叠的实际高度和列表余量。手动全屏必须确认手机进入横持角度才允许回正退出，保护期内保留最新方向，在同一窗口再次判断；拖动、姿态失效或换窗口时撤销延迟操作。待执行 checkInlineRelease710，设备旋转与分屏仍待集中验收。

- 710 评论与竖屏连播。按 SubReplyThreadRows、ReplyComponents、CommentGrpcRepository 等去掉楼中楼首层缩进，窄屏调整嵌套连线、折叠与回展，时间旁展示 UP 主点赞标签。短视频与半屏共用独立菜单设置，支持清屏、锁定、上下集、弹幕及字幕操作。TodayWatchFeedbackStore 的不感兴趣仅过滤本机新推荐，按账号隔离并保留明确选中的视频，站内点踩单独处理。待执行 checkShortMenu710、checkReplyLayout710 和既有树状回复断言。

- 710 编辑播放地址。依据 PiliPlayerMenuPolicy、PiliPlayerMenuSession 和 VideoPlaybackViewModel，在播放信息中编辑本分 P 视频和可选音轨。应用前读取媒体轨道并绑定 BV、CID、账号、窗口、输出和当前轨道，保留播放意图与进度。临时线路不写入原清单、配置、投屏、剪辑或诊断；使用平台画质或手动恢复可退出。原地址过期按原身份重新请求。HTTP 仍受系统传输安全策略限制。待执行 checkPlaybackSources710 和双轨换源、失败恢复、取消及过期签名场景。

- 710 长按调速。按 VideoPlayerSectionPolicy、VideoPlayerGestureFeedback 和播放器设置接入双轴判向、防抖、调速和锁定交接，提供圆环与经典胶囊两种显示，支持动态数字、减弱动效与首次滑动提示。备份保留样式，首次提示记录只留本机。待执行 checkSpeedSlide710 及长按期间取消、锁定、转屏和前后台场景。

- 710 竖屏更多菜单、影院模式与弹幕。按 PlayerMenuStore 和 PlayerMenuEditor 接半屏独立排序、显示和隐藏，切换分 P 绑定原菜单目标，画幅可预选至下次全屏，BPX 操作保留视频与会话限制。手机影院模式和 iPad 舞台各自记忆，手机竖屏入口可隐藏，iPad 可展开侧栏。分段弹幕读取渐变样式表、描边和本人标记，使用跨段样式，会员样式不可用时按来源回落，保留关键词过滤。待执行 checkPortraitMenu710、checkInlineTheater710、checkDanmakuGradient710。

- [上游 704 至 710](https://github.com/jay3-yy/BiliPai/compare/c4e5bdbaa6cefe453be4de3e2812898a1e00494a...12ac7375ed33084314140b3211625dc68b76055d) 共 47 个提交、468 个文件。相邻源码和 Android 子模块均固定至 0.16.2（710），更新接口及派生资源。新增长按调速、影院模式入口、弹幕渐变与本人发送回显、空降管理、伴读预览、外部媒体等播放差异，逐项接入后单独记录。仅更新源码，未运行复核、测试和构建。

- 704 评论和楼中楼删除。对照 ParticleDissolveEffect、ThanosParticlePolicy、原始着色器、VideoContentSection、TabletVideoLayout、SubReplyDetailComponents 和 VideoCommentViewModel，用 ReplyDissolve.metal 与 SwiftUI 在当前行内绘制，弹窗与大屏共用。离屏、减弱动效、隐私模式、超大图层或等待超时跳过效果。写入由确认动作持有，离开视图只取消视觉等待，换号和锁定阻断尚未发出的操作；失败恢复内容。待执行 testReplyDissolve704，无真实删除与设备验证。

- 704 播放页横滑和全屏互动计数。参考 AppMiuixSegmentedControl，按标签真实布局区分滚动和滑动选中，把屏幕边缘留给系统返回，保留双击回顶。对应 TopControlBar 和 FullscreenActionCountSettings，顶部点赞、投币、收藏、分享、评论各自控制角标，已确认的互动结果优先显示，账号切换后不沿用。配置备份含角标开关和三项播放网络偏好。待执行 checkDetailTabs704、checkFullscreenActionCounts704。

- 704 小电视缓冲动画和播放信息。直接导入上游 BiliTvBufferingIndicator 的 WebP 与静态 PNG，退后台、减弱动效或动画不可用时使用静帧。按 VideoPlayerOverlay 在限速且控制栏可见时显示当前两轨合计下载速率、限速与可连续播放时长。设置页统计整个会话，播放信息只读当前轨道，热备和下一分 P 的预取不计入当前读数。待执行 checkTransferReadout704 及跨线路、静态回退和多窗口场景。

- 704 播放网络与缓存。按 PlaybackBandwidthLimiter、DownloadQueuePolicy、PlaybackMediaCache、SettingsModels、PlaybackSettingsScreen 与 VideoPlayerState 接入不限速、自适应、四档固定速率、三种条件、四档容量和实时统计。符合条件的本机 HTTPS DASH .m4s 视频与音轨共享速率预算，已缓存区间不消耗网络配额。按会话、音视频、媒体路径、长度和响应标识隔离临时分片，切换账号取消旧读取，调整速率唤醒旧等待，故障轨独立清除。无痕不写分片，直播、离线、投屏和不支持 Range 的直连不承诺限速。待执行 checkBandwidth704 及真实 206、200 回退、暂停拖动、换轨与断网恢复场景。

- P01/P11 对照 704 PlaybackWindowVisibility、PlaybackPowerPolicy、MiniPlayerManager 与 VideoDetailPlatformPolicy。沿用所属场景的窗口监听，切后台时暂停不必要的预热和自动升档。AVKit 持有画中画时，失焦和窗口重建不视为结束。iOS 没有公开贴边状态，依赖系统画中画交接。checkPicture704 已写，未执行，分屏、锁屏和设备通话待验收。

- P01 对照 704 PlayerKeyboardPolicy、VideoPlayerSection、FullscreenPlayerOverlay。外接键盘焦点在所属窗口稳定后限时恢复，不抢编辑器、系统全屏和覆盖层的操作。切换页面或播放组合后放弃过期按键。checkKeyboard704 已写，未执行，分屏和硬件焦点仍需后续实测。

- P07 对照 704 的 AppDisplayPolicy、VideoCommentAppearance、VideoInfoSection 和 ReplyComponents。新增评论与简介字号和行距设置以及预览，叠加系统动态字体。接入普通与竖屏简介、评论、子回复、翻译、搜索与定位，保留链接和文字重排。全局非播放文字样式另计。checkReading704 已写，未执行。

- [上游 703 到 704](https://github.com/jay3-yy/BiliPai/compare/81e7764559f81e22c4dcdf8d7380c0d554cd33cd...c4e5bdbaa6cefe453be4de3e2812898a1e00494a) 共 6 个提交、88 个文件。相邻源码已快进，Android 子模块已从个人镜像按 SHA 取得。新增播放限速及缓存上限、评论与简介阅读样式、画中画与外接键盘调整等。先更新来源及派生资源，以下逐项记录 iOS 接入情况。未运行复核、构建和测试。

- P10 对照 VideoFreeAiChatController、VideoFreeAiChatSheet、AiModelProtocol。伴读可切换模型支持的思考强度，同模型只改此项保留温度、对话和附图。未配置时给设置入口，发送前预览信息、字幕、历史、附图和服务主机，确认一次只对应本次内容。变更服务、技能或字幕授权后取消原请求。断线不自动重发，可重新编辑问题。checkCompanion703 已写，未执行，未调用真实模型。

- P10 对照 CommentInputDialog.updateTextFieldValue、composerUndoStack 和 CommentMention.editCommentMentions。评论、回复的内置排版、表情输入和 BPX 输入扩展共用保留选区、文字与已选提及对象的撤销记录，按新光标处理同名提及。扩展只提供文字，不能通过输入昵称绑定新用户。会话、草稿版本和发送状态变化后旧预览失效。checkComposerMentionUndo703 已写，未执行。同步本批 P01、P02、P04、P09、P10 来源表。

- P09 对照 VideoAbLoopPolicy、VideoPlayerSection、SponsorBlockPlaybackSession 与 VideoPlaybackViewModel。AB 点按实际解码毫秒设置，播放中轮询和片尾通知共用回 A 判定。拖动优先于自动空降和 AB，取消拖动才允许原片尾回调继续。回 A 保留撤销期限、保护区间和仅跳一次记录，按新位置恢复静音。checkSponsorLoop703 已写，未执行，末帧和双轨声音仍需后续设备验收。

- P08 对照 VideoNoteEditorStatePolicy、VideoPlaybackViewModel.loadVideoNote、VideoNoteSection 和 VideoNoteContentCodec。云端版本可手动重读，字段顺序不同不单独触发冲突，未知属性与编号变化仍需选择。比较和合并预览带格式、引用和分 P 时间点。删除云端版需确认并重读，保留本机修改。保存或删除结果不明确时重进也须先读状态，不重复写入。checkVideoNoteRecovery703 已写，未执行或访问真实笔记。

- P07 对照 VideoCommentViewModel、CommentSearchLoader、CommentSearchWorkGate、CommentSearchSheet 与 PortraitCommentSheet。主楼已删除时竖屏返回评论列表，子回复删除仍保留已打开的主楼。定位中被删只回到已确认主楼，搜索忽略已删楼层的晚到响应和重复游标，仍记录已用请求数。checkCommentFloorRemoval703 已写，未运行。

- P06 对照 ChapterListPanel 和 ViewPointSegmentBarPolicy。普通详情、横向卡片和横屏抽屉与原生章节列表共用原始跳转起点、实际时长及重叠章节高亮。进度条继续按裁剪后的段落绘制。抽屉跟随当前输出的播放时间，选中行支持读屏，切换会话、分 P、输出或失效按钮不触发跳转，重选当前章从原起点播放。checkChapterLists703 已写，未执行。

- P03 对照 PortraitVideoPager、PortraitMainPlayerSyncPolicy 和 PortraitProgressSyncPolicy。选集和抽屉重访保留当前竖屏会话相同分 P 的暂停和小数秒，明确点播放可覆盖。取流和首帧前记录翻页、退回详情或退后台的意图。未确定 CID 不套用其他分集的进度，首次进入新页从零秒开始，显式队列仍需实际开始后确认。checkPortraitLoading703 已写，未运行。

- P05 对照 DanmakuManager.captureTap、DanmakuClickPolicy、BasDanmakuOverlay 与 RenderEngine。近距离点按先排除被 BAS 按钮、热词或字幕遮挡的文字位置，再选仍可见的弹幕。点赞、跟发和 BAS 跳转绑定原始触点，按住时出现遮挡或换成其他目标，即使恢复原画面也取消旧操作。checkDanmakuLayerContacts703 已写，未执行。

- P04 对照 PlaybackPositionState、SubtitlePositionTimeline、BiliSubtitlePolicy 和 PiliSubtitleSession。进出全屏、竖屏、切换输出或回到前台重新读取暂停画面时间。双语字幕、逐词高亮、列表跳转和定时刷新统一使用带偏移的毫秒位置。字幕列表区分电视与本机时间轴，过期的会话、字幕版本和越界时间不能跳转。checkCaptionClock703 已写，未执行。

- P01/P02 对照 703 VideoPlaybackViewModel.refreshPlaybackAudio、refreshingMediaSource 和 CDN 重选。普通视频重新取流时，内嵌、自定义与系统全屏可修改恢复位置、快进快退和恢复后的播放意图。取消旧音画定位，拖动沿用重试点、手选画质和手动跳过语义，未向故障播放器发起新定位。更换账号会话、输出、访次、分 P、页面或播放组合后旧入口失效。checkRenewalControl703 已写，未编译或运行。

- P02 对照 VideoPlaybackPolicies.PlaybackRecoveryUpdate、VideoPlayerSection、PlaybackCdnDiagnostics。播放信息按当前会话和分 P 显示最近 32 个恢复步骤。取到新地址后等待本机音画就绪才提示恢复，暂停成功单独说明。出错卡片、竖屏可主动复制限定字段与恢复步骤，仅本机剪贴板保留 5 分钟。无痕模式不记录、不提供快捷复制。checkPlaybackRecoveryTrace703 已写，未编译、执行或验收。

- P01 系统全屏对照 BottomControlBar、AudioQualitySelectionMenu、PlayerEpisodeMenu。原生快捷菜单保留，新增实时“画质与声音”面板，观察并可取消画质和配音请求，展示音质偏好与实际输出。选集菜单可进入搜索定位，按 BV / CID 标记准备、失败和重试。快捷项文字仍是打开时快照，晚到操作受会话、音画组合、输出和请求 ID 约束。checkNativeMenus703 已写，未编译或验收。来源表同步登记 P01/P02 的 Kotlin 入口。

- P02 对照 VideoPlaybackUseCase.seekTo 和 VideoPlaybackViewModel.refreshPlaybackAudio。暂停时独立音轨稍后就绪，也在换轨和分 P 确认前按实际画面位置与校准值定位。相同暂停目标避免连续定位。旧回调须匹配播放组合、输出、跳转和偏移，定位同一轮不再直接唤起声音。播放中校时较慢时以主时钟安排恢复。checkPausedAudio703 已写，未运行，双轨实听和蓝牙延迟待集中验收。

- P01 对照 703 的 VideoPlaybackViewModel.requestQuality、refreshPlaybackAudio。手选档位在暂停和拖动时保留，等视频和独立音轨都已定位后，按最新播放位置和意图接入。预热时遇到跳转、暂停或换网丢弃旧预热项，保留明确选择，等待时显示阶段并可取消。自动升档仍按原规则撤回。账号、分 P、输出、清单或播放实例变化时禁止旧操作接管。checkTierHandoff703 已写，未执行。

- 为 P01/P02 补充 VideoLoadError、错误提示、PlaybackCooldownManager、PlaybackSessionStore、VideoCodecSessionPolicy 与高级音轨故障的来源映射。Tools/import_bilipai.py 登记上游 703 的 242 个 API 方法和 1,507 个来源文件。只生成来源与对应表，未运行任何复核、编译或测试。

- P01/P02 接入 703 VideoCodecSessionPolicy 与 PlaybackSessionStore 的会话屏蔽。普通视频 AV1 解码出错且存在设备支持的替代编码时，同一播放会话的重试和连续播放保留屏蔽。若长期首选 AV1，本次取流临时首选 AVC。分 P、配音、补档和续期排除坏编码，普通原声起播可按上游目录查询缺失低档，账号与会话切换不继承。checkCodecContinuity703 已写，未运行。

- P02 对照 PlayerErrorRecoveryPolicy 和 fallbackFromPremiumAudioPlaybackError。纯本机解码错误不再把同主机的其他音画文件判为故障，卡顿监测发现解码错误也交给同一恢复逻辑。Hi-Res 解码失败跳过同编码镜像，保留原音质请求和画面，普通轨输出后再提示临时降级，无普通音轨和普通音轨不可用分开提示。网络、拒绝、过期续期优先。checkLocalDecode703 已写，未运行。

- P02 对应 703 的 PlaybackCooldownManager、VideoPlaybackUseCase 和 retryPlayback。普通视频前台起播的可重试故障按 BV 记录，同一视频 3 次后本机等待 60 秒，连续 8 次后全局等待 120 秒，最多保留 50 条，切换会话清空。内嵌、全屏、竖屏显示倒计时，允许手动解除本次本机等待。取消、平台拒绝、预取和解码故障不计入，服务端限制及画质验证规则独立保留。checkPlaybackCooldown703 已写，未运行。

- P02 对应 703 的 VideoLoadError、VideoRepository.classifyPlayUrlError 和 VideoDetailPlaybackErrorNotice。普通视频详情、取流和续期把服务拒绝、验证、地区/会员、下架、网络与空流分开，业务码不与 CDN 错误混用，提示不带原始服务文本。内嵌与全屏共用可滚动提示，登录由用户操作，明确拒绝不展示无效重试或兼容播放。竖屏、迷你窗及 AVKit 菜单跟随同一条件。checkPlaybackLoad703 已写，尚未编译、运行或进行 UI 验收。

- 按 VideoCodecSessionPolicy.resolveNextVideoCodecFallback 与 VideoPlaybackViewModel.retryWithCodecFallback，解码失败优先同档次选编码，再用 AVC。旧清单无可用线路时，同一失败编码限一次申请原分 P 与配音的新清单。按设备支持、历史故障、过期时间和输出权限过滤，不自动修改长期编码设置。保留进度、用户暂停和仍可用的独立声音。新增 checkDecoderRead703，未运行。

- 手动重试对应 VideoPlaybackViewModel.retryPlayback，普通视频出错暂停前保留已确认分 P、配音、画质、播放意图和小数秒位置。重新取流不借用新队列或预加载，旧配音已撤回才回默认音轨；再次失败可沿用原请求。保留主动暂停和拖至零秒，换账号、失去页面或分 P 不匹配时拒绝套用。新增 checkPlaybackRetry703，未运行。

- 按 CollectionEpisodePolicy 区分按 BV 定位与当前分 P 精确选中。合集无当前 CID 时，同 BV 条目可定位但不会阻止点击，嵌套横向列表也跟随居中。选集面板、预览及嵌套分 P 绑定待切和上次失败目标，搜索中仍可取消或重试。对照 CollectionSheet 和 VideoPlaybackViewModel.switchPage。新增 checkEpisodeFocus703，未运行。

- 普通详情、竖屏、自定义和系统全屏共用音质菜单状态，按实际音轨显示勾选，另列请求的音质偏好和编码。全屏菜单加入切换配音、切回原声和取消请求。系统已展开菜单按打开瞬间显示，下次打开更新。对照 AudioQualitySelectionMenu、AudioStreamSelectionPolicy 与 BottomControlBar。新增 checkAudioVoiceMenus703，未运行。

- 切换配音失败时按原分 P、原语言和当前倍速回退，先尝试仍可用的旧音画线路。合法地址全部过期时在本次剩余额度内重取原配音，保留原画质、最新定位和暂停。异步返回须对应原授权、输出和会话，原有限制不能因回退放宽。依据 VideoPlaybackViewModel.changeAudioLanguage、recoverFailedTrack 与 VideoPlaybackUseCase。新增 checkVoiceReturn703，未运行。

- 换分 P 前只保留原播放队列中属于已选画质与配音、且未失效的音画线路。回退前与安装前分别按当下有效期选择，原线路到期可用其同轨备用。回退仍绑定会话、播放配置、上一个已显示分 P 和原进度，不恢复被用户暂停的播放。参考 VideoPlaybackViewModel.switchPage、recoverFailedTrack 和 VideoPlaybackPolicies。新增 checkPartRoutes703，未运行。

- 按 SettingsManager、VideoNoteVisibilityPolicy 加入默认开启的显示视频笔记开关，应用于视频简介、详情菜单与全屏入口。按 VideoSupplementSection、VideoContentSection、TabletVideoLayout 接入官方网页编辑器，登录后主动打开，保留会话内未保存草稿，网页不传草稿与账号数据。截图和总结中的手动创建独立保留。新增 checkVideoNoteEntry703，未运行。

- 双轨卡顿区分缓冲与校时。SoundSync 与分 P 确认共用 350 毫秒界限，播放中反复校时或持续错位的声音不能靠时钟前进重置超时。读取错误日志期间如果已同步、暂停、换网或更换输出则放弃旧动作。单纯错位不计为 CDN 故障。沿用 VideoPlaybackViewModel.schedulePlaybackStallRecovery、VideoPlaybackPolicies 的等待与播放意图。新增 checkCompanionOutput703，未运行。

- 播放页 BPX 字幕摘要对照 BpxRuntimeLogStore、BpxDiagnosticsSheet 增加会话内的执行与用量记录。按安装区分，最多 80 条用量、30 条执行记录，支持筛选与清空。仅记录时间、字符数量和结果分类，不把字幕、回答或接口信息写入记录。取消或失败的调用只记输入，费用看服务商账单。新增 checkBpxSummaryLog703，未运行。

- 普通播放页公开笔记单独取列表，识别接口已解包的响应。访客与私有笔记读取失败时保留浏览入口，按 CVID 合并分页，支持失败重试、作者空间、详情归属校对与原文跳转。系统分享分清当前草稿和已保存版。参考 VideoNoteRepository、VideoNoteResponse、VideoNoteSection、PiliVideoContentActions、VideoNoteSharePolicy。公开笔记的时间点目前只读，作者等级为文字。新增 checkPublicNotes703，未运行。

- 互动弹幕按 CommandDanmakuOverlay 的 VoteCommandCard 补读缺失选项与投后占比，按选项编号对齐。发送中、回执不明与手动查询期间不自动读，逾期和离开显示窗口的结果不能覆盖当前卡片。三连、关注、投票与评分补充 VoiceOver 状态。新增 checkCommandVoteRead703，未运行。

- 音质切换失败后保留可用的原画面，单独重装有效的声音线路。已降级的音轨按旧编号和类型在当前响应中查找，倍速优先；原音质没有可用首地址时还可沿用有效备用，需重开两轨时复用限次恢复。对应 VideoPlaybackViewModel.applyAudioQualityForRoute、refreshPlaybackAudio、recoverFailedTrack。新增 checkReturnSound703，未运行。

- 画质或编码切换失败时，先排除本轮缺失和卡死的文件，再独立选取原画质的有效音画地址。普通 DASH 必需轨道确实过期才共用一次重新取流机会，限定当前会话、分 P、配音、输出设备和原画质。缺轨或非法地址不能触发续期，回退时沿用用户暂停和睡眠定时。对应 VideoPlaybackViewModel.recoverFailedTrack、requestQuality 与 PlayUrlCachePolicy。新增 checkReturnRoutes703，未运行。

- 画质、编码或需要更换视频的配音切换失败时，前台还没有首帧则回到切换点，切换期间的主动定位优先，保留零秒和亚秒。画面已经显示、后台播放或保留原画面的音轨切换沿用实际位置。切换后的暂停确认也检查独立音轨与校准位置的误差，不发播放命令。`checkTrackReturn703` 待执行，尚未实测 AVKit 定位、画中画与分轨失败。

- 接入 VideoPlayerSurfaceRecoveryEffects 的媒体切换输出恢复。复用播放窗口时若切换后立即暂停且没有首帧，稳定后只重连一次本机画面，不发播放命令。仍在播放且缺少首帧时按上游 750 毫秒间隔最多重连两次，原首帧超时不重置。播放器已有持续观察，无需轮询未创建的媒体对象。排除画中画接管、投屏、后台和系统全屏拆挂。`checkSwitchSurface703` 待执行，AVKit 输出时序未实测。

- 对照 PortraitVideoPager.handlePlaybackEnd 与 pendingAutoAdvanceSlot。竖屏片尾才自动接管下一播放源并对齐页面，不再等待滚动完成。手动滑动仍等落位。保留读屏、减少动态效果、洗牌及回绕时的直接定位。前后台共用片尾条件，后台另查下一项的播放选择，待处理的系统暂停阻止自动连播。`checkPortraitEndSlot703` 尚未执行，切后台、连续极短片与动画中断待实测。

- 按 VideoCommentViewModel.setSubReplySortMode、applyDeletedSubComment 和 SubReplySortPolicy，楼中楼分页进行中可以换排序，旧列表菜单和旧游标不再接管新列表。删除确认绑定账号、列表、来源及展示实例，删除已定位的子回复后仅在原排序和阅读位置没变时恢复相邻回复。播放页双栏与弹窗之间切换时沿用已知主楼。扩展 `checkReplySheetReturn701`，尚未执行，独立路由缺主楼时不猜测目标。

- 按 VideoPlayerSubtitleControls、PiliSubtitleSession 和 PiliSubtitleTools，为字幕面板接入按 BV 与分 P 单独选择字号。可跟随全局偏好、固定标准或固定大号。手选平台字幕与导入字幕时恢复两个槽位的原顺序，平台轨道按键与语言绑定新地址。目录返回前保留导入预览、字号和偏移，沿用当前账号会话内 24 项缓存。`checkCaptionPartSize703` 待执行，未实测系统全屏切回。

- 手动获取平台已列出但未返回线路的画质时，详情、全屏和竖屏菜单均可取消。按请求、音画实例和当前目录绑定按钮。沿用 VideoPlaybackViewModel.requestQuality 在切分 P、切配音期间拦截旧菜单的行为。按原 15 秒预算等待网络和至多一次断线恢复，保留用户选择的档位，授权拒绝、取消、返回不同 BV/CID 或配音时不重试。未运行 `checkTierRead703`，未实测权益与网络切换。

- 播放区投票和评论卡共用登录会话内的回执及网络写入锁，评分另按视频和分 P 隔离。平台明确拒绝或发送前失败才释放写入，超时、断线、返回缺少本人选项或提交后会话失效时保留待查询状态。由用户选择只读查询投票或评分，空结果不重发，退出当前登录或切换隐私模式清空内存。`checkCommandBallots703` 待运行。独立动态页、本地进程退出后的状态不在共享范围。

- 互动弹幕沿用上游 703 普通投票完整视口、其他卡片避让底栏的布局。自定义播放器把卡片放在原生手势层与播放控制之间，章节条、跳转和播放按钮在前。拖动、双指缩放和遮盖时撤去入口，恢复时按详情窗口、输出、进度修订及手势重新绑定，首次点按必须在显示时间内，确认时允许用户读完内容。系统播放器保留单独入口。`checkCommandVisits703` 待运行，手势冲突与系统控件层次待真机验收。

- 按 703 的 BpxManagedAiBlock、BpxManagedAiPolicy 与 BpxPolicy 接入字幕区间摘要。仅 BPX 2 详情面板可声明固定任务。默认关闭，需启用伴读及独立开关、预览后单次发送。只选可信平台字幕，一小时内最多 80 条、6,000 个 UTF-16 单元，固定输入共限 10,000，模型回答限 4,096。最多跳转 8 个实际引用。脚本不接收摘要、密钥和模型地址。面板仅展示本次用量与状态，未持久化日志。关面板、停用、改模型、切账号或字幕会取消或丢弃结果。普通伴读也接入模型变更通知。未运行脚本或联网使用模型，未实测取消与计费。

- 对照 703 的 VideoCommentViewModel.sendComment、VideoComposerDraftState 与 VideoCommentSheetHost。普通视频的主评论、楼层和子回复按账号会话、评论区、根楼层与回复目标共享一次发布状态。离开时取消尚未发出的准备，提交后继续接收单次回执。换页后返回的编号或结果未知会在对应输入框提示，由用户确认后再发，保留新编辑内容。共享状态不缓存正文或图片，切换账号或隐私模式时清除，无痕模式留在原编辑器。未连接真实账号或验证写入。

- 对照 703 的 VideoNoteTimestampList、VideoNoteTimestampChips 与 VideoPlaybackViewModel。跨分 P 笔记显示当前选集名、秒数和播放方式，缺页、重复编号、时长缺失及投屏限制分别说明。确认后若缓存状态已改变则重新询问。本地播放限定缓存，残缺缓存需确认联网，保留原文件。准备期间显示网络与两轨状态。跳转失败时保留草稿，仅允许原会话、同一记录和同一次准备失败的时间点手动重试，包括零秒。新取流的时长不足时停止切换。未编译或实测。

- 对照 703 的 VideoPlaybackViewModel.schedulePlaybackStallRecovery 和 VideoPlaybackPolicies。在线播放在锁定清晰度、没有下一档时也跟踪网络变化。换网后重算短时卡顿，旧网络的挂起判断不能直接更换线路。保留原有最终超时和重试次数。画面定位、缓冲和主动校准的静音区间暂停独立音轨计时。断网或单独等音频超过 0.8 秒时普通和系统全屏区分提示，双轨恢复按实际输出收起。未实测切网、长时断流和音画校准。

- 对照 703 的 BpxComposerPolicy、BpxInstaller 和 CommentInputDialog。评论贴纸 JSON 可同时带图片、固定键盘和颜文字页。按键支持长按变体、插入时间、替换选区、撤销与预览。按下时固定播放时间，确认时核对评论会话、选区、图片顺序、包与页签。附图逐张授权。设置页只浏览，代码型扩展另行安装，ZIP 不接收外部清单。未编译或实测。

- 对照 703 的 PortraitVideoPager、PortraitProgressSyncPolicy 与 PortraitMainPlayerSyncPolicy。竖屏滑动从触摸到减速停稳都记住原播放页和队列顺序。中途变更窗口尺寸，即使变回原尺寸也不把偏移误作切页。列表末尾追加内容允许继续翻页，原页面重排则回到原播放项。暂停后主动定位到零或移动不足一秒也会更新详情页进度，普通播放仍按一秒间隔记录。未实测分屏连续缩放、外接键盘翻页和后台返回。

- 对照 703 的 VideoPlaybackViewModel.changeAudioLanguage、PlaybackQualityMode 和 PlaybackStallRecoveryPolicy。切配音时独立读取当前网络，菜单显示连接、重取、准备和确认阶段。换网、断线和省流改档共用一次重取机会，从点选起最多等 15 秒，首次取得目录后最多再准备 8 秒且不延长总时限。安装前重读路径、目标档位、播放位置和暂停意图。没有旧轨可回退时也等新音画输出，恢复旧轨时检查服务修订和两轨拒绝码，回退只允许一次。未实测网络丢失、系统音频路由变化或播放器同步。

- 对照 703 的 VideoNoteEditorStatePolicy、VideoNoteSection 和 VideoNoteContentCodec。视频笔记首次遇到连接失败时可写会话内草稿，联网读到云端版本前禁止保存。版本冲突时可预览仅用云端、追加本机新增段落、保留两版或合并互不冲突的原段落。确认后只改本机编辑区，继续编辑前可撤销选择。保存按钮仍会先读云端快照。不可唯一定位、同段样式变动或标题冲突的版本不会自动合并。复制本机部分保留已支持样式及时间点 CID，无法复制其它客户端的额外字段。仅在本次登录会话内保留，未实测断网、平台写入或并发更新。

- 按 703 的 DanmakuManager.updateViewport 分开弹幕排版和来源筛选。缩放、切窗、字号、区域和滚动方式改变时废弃旧触点，保留已筛选时间线。缩减轨道、官方蒙版盖住触点、字幕盖住文字边缘、上方热词或 BAS 按钮出现时取消被遮挡的选中行。普通、竖屏和系统全屏点按在抬手时核对窗口和目标。暂停画面可重新点选，播放中的冻结副本不能成为新的点按目标。未实测跨窗口拖移、系统双击仲裁和异步绘制顺序。

- 对照 703 的 SponsorBlockPlaybackSession、VideoPlaybackViewModel 和 VideoAbLoopPolicy。切画质、换源安装和主动拖回使用不同的空降处理。普通视频在同账号、同一分 P 的全屏重载、故障重试或缓存转在线时保留有效的 AB 点、精确进度和已跳过片段。撤销后继续保护原时间段，静音按新片段表和当前位置重新判断。配置变化不沿用旧空降决定，重播、隐私模式和切分 P 不继承重载记录。刷新本地库不会丢弃尚未返回的社区读取。未实测重载、分轨静音、短预告和网络时序。

- 播放器的字幕面板在已有平台轨道时也可刷新目录，不重启互动剧情或改写章节。普通播放与竖屏按当前配音、页面和加载任务接收列表。新旧轨道 ID 与语言一致时复用已读内容。保留导入字幕、插件轨道、偏移和手动关闭选择。双语中一轨撤下时保留可用一轨，其余候选仅供重新选择。未取得任何可用目录时保留原列表并提示，未实测签名地址刷新或切配音时序。

- 703 的 PlaybackRequest.retryAfterScopeChange 和 VideoPlaybackViewModel.switchPage 在 iOS 合并用于分 P 准备。原任务仍持有页面、登录会话和目标 CID，且服务修订改变时，在原 15 秒取流期限内最多重新取流一次。重新请求不沿用旧预热结果，保留最新暂停选择、清晰度和配音意图。仍属当前请求的中断会提示并允许重试。失去回退条件后仍等新音画就绪再允许换轨，未选择必需音轨时保留选择入口。未实测换网、退后台和预滚期间的权益切换。

- 对照 703 的 DanmakuClickPolicy、DanmakuHitTest、ScrollLine、ReverseScrollLayer 和 DanmakuTapAnchor，普通弹幕按当前画面内的文字矩形判定。按屏幕密度换算容差，直接命中优先，间隙选择最近项，同距选上层。字幕、遮罩、热词和 BAS 按钮继续独立处理。点按期间保留正反滚动行，放开后按播放时钟重新排布。工具条按可见片段修正触点。三连、关注按固定槽位居中，窄屏支持横滑，关注头像仅允许平台图片域名。未实测多窗口、掉帧、暂停与连续点按。

- 703 的评论时间、IP 归属地和公开性别标签接入主楼、楼中楼和视频内搜索。默认显示归属地，默认隐藏性别，可在评论设置中分别修改。点赞和点踩独立响应，计数同时预留操作前后宽度，窄屏将回复与删除移到下一行。保留现有服务端确认和删除确认。未实测大字号、读屏和极窄侧栏。

- 703 手动查询评论可见性。从播放页自己评论的菜单或已有的本机发布记录打开。主楼先读访客最新列表和置顶，再查楼层。子回复按访客分页查找，楼层不可用时按子回复编号查。只有访客查询明确未找到才使用发布账号对照，区分隐身、仅作者查到、删除提示、查无此条和结果未知。无痕禁用，历史开关开启时只更新已有本机记录。iOS 每个身份最多翻 10 页后改查单条，未启用自动后台检测。未实际联网。

- 703 的评论选人保留昵称、UID 与 UTF-16 位置。主楼、楼中楼和竖屏复用草稿，按编辑会话、内容版本和图片列表确认发送。服务在上传前后和发出评论前核对登录会话、历史绑定和隐私状态。只有拿到有效评论编号才清理对应原稿。仅返回编号时刷新列表，启用本机记录时保留编号。缺少编号或传输中断时保留原稿，允许刷新和手动解除该草稿的重复提交保护。服务接口按名称映射，重名时沿用首个有效选择，纯手输不生成 UID。草稿只在当前页面内存中保留，关闭整页不保证恢复。尚未编译、发评或测试。

- 按 703 TopControlBar、LandscapeUpVideosDrawerContent 和 TopControlBarLayoutPolicy，普通视频自定义横屏全屏的头像和昵称可直接打开右侧 UP 投稿。按发布时间每次请求 20 条，临近末四条加载下一页，按 BV 去重、当前项高亮、保留失败前内容并可重试。切账号、退出全屏、切集后旧抽屉失效。单独播放时在原播放器换片，外部列表从详情路径打开，保留原队列。关注沿用原账号与取消确认，离线只显示名称与本机图标。过小窗口、超大辅助字号和遮挡时仍隐藏头像按钮。未联网或实测。

- 703 竖屏片尾提示按 NextWatchOverlay 在最后五秒显示。入口或已激活合集优先下一 P，再按发布时间取下一集。推荐页回到实际下一页，外部列表使用当前顺序或已排好的随机项。播放模式不被提示改动。当前播放项、时间、下一项或窗口归属变化后拒绝旧点击。暂停、单循环、清屏和评论遮挡时不显示。

- 按 703 PlaybackRequest.retryAfterScopeChange 处理冷启动读请求被取消。账号、登录会话、历史绑定和当前任务都一致且服务版本变化时最多重取一次。继续用同一个播放任务读取最新播放或暂停意图，放弃过时预热资源。已离开的请求不重启，原任务二次失败会退出加载并给出重试入口。iOS 的账号修订号与 Android 的权益作用域不同，实际取消时序待真机验证。
- 按 703 PortraitCollectionPolicy 和 PortraitVideoPager 对齐前台和后台的竖屏续播。入口合集及手选激活的合集可接管下一集，偶然刷到的合集保留选集，自动续分 P 不激活合集。顺播走下一条推荐，自动模式遵守原连播设置。外部播放列表仍有自己的顺序。

[上游 701 到 703](https://github.com/jay3-yy/BiliPai/compare/2029a0881b2ae3adb9074b5c7c1c68bf9d39b7c0...81e7764559f81e22c4dcdf8d7380c0d554cd33cd) 共 20 个提交，涉及 236 个文件。固定来源到 0.15.7（703），个人镜像可按完整提交号取回。重点变化包括账号权益更新后的冷启动、竖屏合集、横屏 UP 主投稿、评论身份与提及、弹幕点按、听视频与直播。各功能按下文逐项记录，固定来源不表示已经全部移植。

- 播放信息可显示节点测速的首字节等待、下载字节、即时速率、整体进度和按速度或请求次数排序的结果。按上游 CdnSpeedTest 和 PlaybackCdnPreferenceMenu 处理同速时的延迟和 1.15 倍对比门槛。只取当前可用的三个不同节点以内，每条最多 32 KiB。最常用按打开面板时 AVPlayer 主轨访问日志中可归属的请求计数，可能有漏计。播放中读到的半段样本不能用于换线。无痕时不记请求次数。
- 普通视频回复弹窗和楼中楼共用相同对象的文字及图片草稿，按账号会话、视频、主楼及目标区分。仅留在当前评论页，重新编辑后旧发布结果不清空新稿。无痕、删楼与账号切换会撤销相应草稿。
- 普通弹幕按双语字幕实测高度、弹幕区域和胶片避让，绘制和点按使用相同裁剪区域。竖屏热度图绑定当前页与请求，章节面板在原页面旋转时暂时禁用定位。保留同一媒体、输出和跳转的时间目标，放弃旧进度条上的触点坐标。以上均为源码，未编译或运行。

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

- 普通在线视频评论编辑器接入本机 BPX 草稿工具，支持文字、颜文字、常用语和经授权脚本的候选，能预览、确认及撤销。支持已启用的本机 .bpx.js，图片贴纸和纯图片 JSON 的后续进展见本版贴纸包一节，评论脚本持久存储及托管模型仍未移植。

- 视频书签详情支持跳到原时间，未保存的编辑会先要求确认。复制单条 Markdown 时按当前分 P 生成时间链接，视频索引标明当前视频和 BV 号。书签详情沿用 video-bookmarks.bpx.js 现有来源，本次不涉及 menu-notes.bpx.js。

- 起播和切换分 P 时持续读取网络类型与低数据模式，取得播放地址和历史后按当前网络从本次响应选择画质。Wi-Fi 预热的受限媒体不交给蜂窝网络。自动档按网络费用、低数据模式、节流设置及倍速隔离吞吐量样本。手动锁档保留，重新获取地址时丢弃配置已变的响应。切档仍会重建 AVPlayerItem，未实测连续性。

- 竖屏进度条按停稳页面、手势、轨道和窗口位置绑定拖动预览。高度变化和左右安全区交换时，即使可用宽度相同也取消旧拖动。旧缩略图请求不能推进下一条视频。

- 系统全屏的普通发弹幕面板会暂停正在播放的视频，发送、取消或下滑关闭后只允许原面板恢复一次。手动操作、跳转、切换分 P 或输出、退后台、定时结束都会取消恢复。已有草稿可继续编辑，跟发不改普通草稿。本项仅涉及系统全屏。

- 普通视频切换画质或编码时，若同一清单内的音轨、已载入地址和当前可用线路匹配，保留独立 AVPlayerItem、已完成的音频处理和仍有效的备选线路。定位到校准时间误差不超过 35 毫秒时跳过重复音频定位。受限预热项、音轨变更、过期线路、画中画、投屏和恢复故障仍走原路径。没有实测切换耗时。

- 播放有足够缓冲时，升档先在静音且不接管外放的 AVPlayer 上定位和准备视频。原画面在准备期间继续，接管时使用最新播放时间。暂停、跳转、变速、换源、输出或会话变化会取消。到 1.5 秒仍未就绪，自动升档保留原画质，手动选择可按正常流程安装。降档不等待。iOS 使用额外的临时解码器，尚未实测机型性能、耗电与切换延迟。

- 竖屏「更多」菜单支持章节和当前分 P 热度曲线显隐。隐藏曲线不改变全局设置，不会重新请求热度。章节面板可以隐藏标记，顶部和底部位置设置沿用普通播放页。

- 自定义全屏弹幕编辑复用系统全屏的暂停和恢复规则，二级样式或颜色面板不触发续播。只有原会话能归还播放意图，手动暂停、输出变化、切分 P 和退后台会使其失效。两个全屏入口共享发送颜色、位置与字号，草稿文字和关注状态只在内存保存。

- 楼中楼定位可以手动滚动中断并显式继续。切排序和样式时保留同一目标楼层的折叠状态，旧定位回调不能重新跳转。分页时若后到的父回复遮住原首行，回到对应可见分支。普通重排用 SwiftUI 的滚动 ID 保持位置，未实测像素偏移。

- 按 changeQualityFromCache 和 changeQualityFromApi 为普通视频增加手动获取高画质的入口。登录后只对平台列出、尚未返回有效轨道且满足已知权益条件的 80 至 127 档发起一次签名 Web 请求。必须是同一会话、分 P 与配音，并实际取得可解码的目标档才会切换。平台要求验证时按当前会话对 112 以上的按需获取冷却 120 秒。129 档使用下述 Bili HD 授权按需获取，清单已有的可播放档不受此限制。未使用真实账号测试。

- 画中画从应用小窗进入时保留原小窗标识。系统请求恢复时等待原小窗重新挂载，最多 3 秒，只把当前账号、媒体和同一输出交还给原小窗。恢复不自动播放或定位。普通视频小窗自动进入画中画需要已出首帧且实际播放中，手动按钮仍可独立使用。AVKit 回调顺序待设备验证。

- 普通视频显式选集沿用 VideoPlaybackViewModel.switchPage 的提交顺序。准备新分 P 时保留原媒体、进度和选中项，基于同一次详情确认 BV 和 CID，按会话取流并读取允许的历史。重复选择合并，改选、取消和过期回调不能撤回新选择。仅缺配音时回到默认轨道。已缓存目标、投屏、画中画和自动连播沿用专用路径。实际 AVPlayer 解码仍在提交后，不能保证解码失败时无缝回退。

- 竖屏弹幕按翻页会话、账号、BV、AID 和 CID 分开保留文字与样式。只有原停稳页、借用播放器和媒体项仍有效时才能回显发送结果。关闭时沿用一次性暂停恢复，横屏样式与竖屏草稿分开。

- 播放页评论搜索把原始分页和过滤投影分开。修改规则、撤销及预览切换不重发已有分页，正文、评论时间点与补拉预览按同一规则和最新原文重算。仅当前有效的结果写入命中历史。未使用外部模型。

- 普通分 P 切换 AI 配音时保留现有播放，使用独立静音 AVPlayer 准备新音轨。准备阶段允许改选和取消，拖动、变速或校准后重新跟随当前时间，取流后共用 8 秒准备时限。若新清单仍允许使用已加载的同一条视频地址则只换声音。首次交接失败仅在同账号、分 P、输出、有效地址和权限允许时尝试一次恢复之前的音轨。拒绝、过期地址、改选或跨会话不沿用旧音轨。iOS 的临时播放器、时限与回退条件为 AVFoundation 适配，尚未验证。

- 普通视频和听视频从后台唤醒时先处理已到期的定时，再按剩余时长调整淡出音量。定时编辑与播放会话和原截止时间绑定，换片、换定时或收到到期提示时放弃旧编辑。系统全屏和听视频详情显示到期提示，再次播放需用户确认。

- 普通弹幕窗口在连续向前滚动一段、同会话同分 P 且缓存重叠时，允许复用旧绘制内容等待新帧，禁用旧点击区域。拖动、调偏移、重播、换源、换筛选或撤回不复用。参考 701 的分段窗口和 rollWindowForward 行为，渲染由 SwiftUI 实现。

- 播放页搜索定位到子回复但主楼不可读时，依据经服务端确认的目标、真实根回复与对话标识读取只读上下文，支持分页、失败重试、目标高亮、时间戳跳转以及重新加载楼层。新分页包含真实目标时替换占位内容，已删除目标不重新插入。

- 对照 VideoRepository.fetchPlaybackUrl 的 EXPLICIT 129 分支，普通视频、全屏、竖屏画质菜单支持主动按需获取 HDR Vivid。仅在设备可播放 HDR、已有 Bili HD 授权且主动账号大会员有效、平台已列出该档并缺少实际轨道时启用。仅使用当前授权请求一次，禁止跳转或降级为网页请求。回执必须仍属于当前登录与分 P，需有目标 DASH 视频轨才可继续。不代表设备已经能呈现 HDR Vivid 动态元数据。

- 同 BV 手动选集在目标取流后继续保留原分 P，使用临时静音播放器按目标进度预载画面及需要的独立音轨。倍速、声音偏移、路由或目标地址改变后重新准备，准备共用 10 秒时限。取流、准备失败和超时都保留原分 P。两轨拆离后按新清单、实际轨道和起播位置成对交接。AVFoundation 静音预载属于平台适配，尚不能覆盖预载完成后正式播放器首帧失败的回退。

- 同 BV 手动分 P 的双轨预载交出后，正式播放器仍可能在显示首帧或独立声音起播时失败。记录最近已确认分 P 的实际位置、轨道、工作线路和档位。短时间内首次输出失败可按当前播放意图返回一次，复用原详情重新进入字幕、弹幕、系统遥控和历史生命周期。音画未同步时暂缓写入新进度与确认队列。账号、媒体、路由、定位和权限变化以及旧地址过期时不重放。仅接入源码，尚未运行。

- 系统媒体命令入队时标记单调时钟，播放页按媒体、输出和会话接收。切换轨道、切集、定时到期等事件撤销旧投递，排队的下一集不会改作快进。电话中断待恢复时保留暂停撤销，DLNA 接收端使用独立控制。

- 普通、全屏和竖屏的弹幕点击按两行字幕各自的实际显示矩形排除遮挡。字幕文档、时间偏移与定位版本改变后旧命中失效。单击确认前再次判断字幕、热评与 BAS 覆盖；普通弹幕手势按上游移动半径与松手时限适配。

- 播放页评论删除请求按视频会话去重，排序或详情改变后按原操作确认删除，搜索和楼层同步隐藏，避免重复扣数。离开搜索查看详情或规则时保留首个可见行，回到原搜索时优先原行、再相邻结果，用户已拖动或改查询不抢回滚动。

- 普通视频单独换线时，当前声音地址与目标首选音频完全一致且仍在有效清单中，可以保留独立音轨解码器和缓冲。主动换音频线路、缓冲空、定位或授权变化时重新装载。弱网超时异步读取双轨日志后重看实际进度，已恢复的加载不再换线，缺画面或缺音频输出继续处理。保留读取日志期间的暂停、换设备、改选和系统控制。

- 竖屏更多菜单可直接关闭字幕、切主语言、切换双语或进入字幕设置。字幕操作绑定停稳页面、播放器、配对和字幕会话，旧列表中的语言不能误写到下一页，设置面板保留原导入入口。

- 随手摘录对应上游 menu-notes.bpx.js，支持视频卡片、推荐、评论和当前时间点的复制预览。允许在同分 P 重新取时间或回到摘录位置。内置版本更新复用原权限审核，同 ID 本地改版不启用专用操作。沿用上游只记录最近启用或更新版本的行为，不自动保存摘录。

- DLNA 同机换源和控制前读取当前媒体，断网或接收端换片撤销进度回传，重连后需要确认媒体归属。停止并返回本机前读取电视状态和当前位置，无法确认时保留电视播放。连续连接但不支持 TrackURI 的旧电视只保留手动控制。相同地址的不同 CID 不共用播放进度。Google Cast 停止前刷新快照，实际支持仍取决于 SDK。UPnP 读取和执行之间可能发生接收端换片，未做真机验证。

- 按上游播放卡顿恢复区分启动首帧和播放中超时。可用自适应画质先处理短暂卡顿，长期无输出仍受独立时限约束。每个分 P 分开记录因卡顿换掉的视频与声音文件，清单签名和排序改变时不重复循环尝试。用户手选、重新启动或切换账号时按对应范围恢复可用候选。

- 手动选集准备双轨时监听实际网络，断网拆掉候选，路径改变则重新准备，不延长原来的 10 秒时限。高档清单获取后切到省流网络且确实缺低档时，同一分 P 同一配音至多追加一次低档清单。明确手选锁档保留原选择。云端和本地进度统一按目标实际时长取末 5 秒重播边界。

- 竖屏横划与底部进度条复用当前页 videoshot 图和章节预览，换页后放弃旧拖动与旧图。高能曲线和高能点按实际时长重新定位。

- DLNA 同机换片时分开持有原中转与候选中转。Play 只发送一次，回执异常时按电视当前 URI 保留对应中转，切到第三个媒体后退出控制。明确断开或失去局域网时清理相应监听与下载。

- 评论扩展支持固定贴纸和脚本图片候选。应用按已声明的 HTTPS 图片域名逐张询问并取图，不为脚本开放通用联网。照片顺序、回复对象、账号或扩展版本变化时旧结果失效。后续已接入本地贴纸包，格式与限制见本版贴纸包一节。

- 通话中断前遇到蓝牙通话模式、空输出或多输出时保留最后确认的蓝牙、有线或 USB 耳机。中断恢复只在原设备仍匹配时授权，输出不明沿用两秒窗口等待。

- 移植 scheduleHdrAutoUpgradeIfNeeded，普通视频首次 SDR 出画后只安排一轮，按声明与设备支持顺序选择 129、126、125。授权、分 P、配音、会话、网络、设备和播放意图仍有效时才接管。拒绝或验证要求直接结束。预备失败保留当前播放，接管后沿用切轨恢复，独立于同动态范围的自适应档位。

- 按 VideoCommentViewModel 的删除回执同步同一账号会话、同一评论区的存活列表。跨入口拦截重复删除，按各页最新父楼计数扣一次。清理旧引用、定位、预览和规则输入，不跨会话保留同步记录。

- 移植 video-bookmarks 的独立同步设置和当前分 P 导出，清空或停用书签后仍可在本机移除当前账号的 Webhook 配置。跨窗口撤销时取消旧发送任务与确认，其他视频的索引变化不作废本视频预览。

- 按 shouldRememberResumeIntentForBuffering 与 shouldClearResumeIntentForPlayWhenReadyChange 区分系统许可和一般自动播放。许可早于初始媒体项时保留原设备，在安装时重新匹配会话、实际输出和时限，等待期间的暂停继续生效。

- 按 SsdpCastClient.cast 和 refreshPlaybackState 对同一设备的发现别名去重，在首次投送、重投和换机提交前重新读取设备描述。旧电视不返回 TrackURI 时手动控制前再次判断设备。换机时读取原电视的实际媒体、播放状态和进度，未确认时不向新电视投送。

- 移植 PagesSelector 和 CollectionRow，按 CID 定位当前分 P，保留真实 P 号、播放指示与取消切换。列表显示顺序与播放顺序分开保存。合集显示封面与发布时间，忽略无效子页。

- 滚动弹幕按最近发布的快照衔接，复杂弹幕按场景开始点和回退位置限制复用帧。热榜按过滤后、合并前的 DMID、点赞和原文索引。

- 按 NearbyProtocol v3 移植设备接力，普通视频、听视频、番剧与直播从本机权限解析。设备发现仅声明设备身份信息，配对需双端八组校验码确认。双向 TLS 会话支持设备在线状态、推送、拉取、最新进度与起播确认。私钥依赖安全隔区，身份与信任表存于本机钥匙串。前后台、无痕、账号变化和解锁状态管理连接。尚未执行编译、TLS 互通或实际双机验证。

- 按 LivePlayerViewModel.changeQuality 和 MAX_PLAYBACK_RELOAD_ATTEMPTS，接力后用户选择直播画质时只接受服务端已确认的 HLS 档位。过滤 FLV 后统一索引，切房、换轨和新请求废弃旧回执。自动重取一次后仍失败则显示重试提示。

- 单台已连接设备且本机正在播放时，从播放入口直接展示接力卡片。上滑 98 点或短边窗口高度的 16%，或上甩超过 28 点且速度达到 750 点每秒时发起。收起时撤销未完成的手势，发送前重新判断媒体、模式、倍速与播放状态。

- 按 701 的 NearbyHandoffRuntime、NearbyHandoffHost 与 NearbyPlaybackBridge 接入接收卡片、远端播放提示、分段进度、已有普通视频的换片确认和失败时尝试恢复原片。主动拉取绑定当前窗口和所选内容，接收结果绑定本次请求。画中画、投屏、锁定或不可安全换片时拒绝接管。关闭配对面板撤销未完成的授权。连接按阶段提示错误，重连只处理空闲连接。在线播放变化按五秒进度区间比较，直播不按进度发送。支持切换本地接口和监听端口。尚未编译或双机验证，连接超时阶段受系统回调可用信息限制。

- 按 PlaylistManager、VideoPlaybackViewModel 与 NearbyProtocol 接入接力队列。普通视频可保留本次顺序、单曲循环、列表循环及随机前后历史，同 BV 的内部队列优先采用完整分 P。纯听临时队列可调整顺序，不覆盖常用队列和设置。跨 BV 最多 24 条，接收端从当前项重建随机历史。暂不合并已有临时纯听队列，不接收混有番剧或重复媒体的纯听队列。未实测旧页面、播放状态还原和断开时的双机输出。

- 按 VideoPlaybackViewModel、WeakNetworkQualityDegradeBanner 等接入弱网降档提示的轨道归属。用户手选画质、配音或线路后撤回旧建议，过时的卡顿数据不能发起恢复。只推荐当前清单中可精确切换的更低档位。旧会话的响应不会写入新会话，权限拒绝、硬超时和真实播放失败仍走原处理。接受推荐以切换请求被受理为准，首帧效果未验证。

- 按 CommentSearchSheet、VideoCommentViewModel 和 SubReplyDetailComponents 处理播放页评论。搜索排除折叠主楼及其子回复，也排除单独折叠的回复。规则变化时保留详情和编辑上下文，正文和时间跳转按最新可见性处理。普通楼中楼和搜索详情使用独立滚动容器，返回时定位原回复或仍可见的父楼及相邻旧回复。按会话、排序和主楼归属丢弃迟到定位，像素偏移由 SwiftUI 管理。未编译或运行。

- 对照 701 的 PlayerControlRows、VideoPlayerSection、CommandDanmakuOverlay 和 PiliSubtitleSession。互动弹幕初次布局按窗口和控制栏估计可用高度，控件淡出保留之前的高度，切集、切换窗口方向和章节时更新。同步双语顺序、主轨空档的副轨提升、玻璃默认样式与自定义字幕的边距、字号、透明度和行数。仅处理互动弹幕和控件的重叠，未实现所有普通弹幕按字幕轮廓自动避让。系统材质、字体、阴影、窄窗和真实回放效果未测。

- 按 701 的 VideoPlaybackViewModel.switchPage、requestQuality、recoverPlaybackSource 与 PlaybackFirstFrameTracker 处理手动分 P 切换。选定分 P 后清除旧线路选择，载入和首帧期间点击音画选项会提示稍候，新分 P 请求仍可替换旧请求。移交前要求相应类型的轨道已启用并定位在目标附近。原播放器加载失败时先保留用户最新播放意图，切换成功丢弃旧错误，切换失败或主动取消后仅在仍属于原会话时尝试恢复。切换后的画质、音质和配音等待本地音画就绪再确认，暂停时不强制起播。未运行断言、编译或真机验证。

- 按 PortraitVideoPager 与 PortraitPagerSwitchPolicy 处理竖屏翻页。滑动经过的条目只用于预取，停稳且居中才交出播放器。旋转、分屏尺寸变化及反向回拖时保留原页。返回详情按原页面、播放代次和 BV、CID 判断是否写回。进度仍按整秒保存，iOS 滚动、旋转和场景回调顺序待测。

- 对照 VideoPlaybackPolicies.shouldRetrySubtitleLoadWithPlayerInfo 与 resolveSubtitleTrackLoadDecision，绑定同一账号、BV、CID、请求与轨道。只将可信字幕文件服务器的 HTTP 401、403、404、410 或 412 作为地址可能失效的信号。两轨共享一次正常播放器信息请求，仅地址参数已更新且轨道、语言、主机、路径仍对应时重取失败轨。播放器接口业务拒绝、限流与取消不会重试。同名字幕按稳定顺序编号，自动双语可同时加载，极少字幕的主轨由完整副轨替代。手动选择、导入与离线不自动调换。未运行或请求真实字幕。

- 对照 ReplyComponents、ReplyPreviewState、CommentReplyPreview、SubReplyDetailComponents 与 TabletVideoLayout，预览区可按原楼和目标回复定位、展开和复制。定位过程中若规则更新或分页失败，会停止自动跳转。可见区同时最多补取两份预览，仅在当前 VideoCommentPage 内共享，按规则、账号、无痕、排序变化失效，最多保留 128 份，后续读取时淘汰超过 60 秒的内容。无痕、竖屏专页和缺少可靠标识时仅打开整楼。适配 iPad 热评加载和空态。

- 对照 ReplyPreviewReactionViewModel 与 CommentMediaPolicy，预览点赞默认开启，可在评论设置中关闭。单条回复只允许一个在途操作，预览和楼中楼共享回执。确认失败时恢复显示，不重发写操作。表情按可见行从可信图床读取，单行超过 12 个不同图片时多余部分保留文字。未连接真实账号或执行点赞，未实测定位、缓存或表情加载。

- 贴纸包。对照 BpxLocalStickerPackImporter、BpxStickerCache、BpxOfflineCodec 与 BpxComposerPanelContent，在播放页评论、回复和插件设置加入本地导入、预览、安装、选图、加入草稿和删除。ZIP 仅处理未加密 ZIP32 的存储或 Deflate，包文件最多 40 MiB，单图最多 4 MiB，解压后合计最多 32 MiB 和 60 张。按受限内存、实际解压量和 CRC 读取，使用应用生成的路径保存。外部 BPX JSON 仅接受纯图片贴纸，网络图片逐张确认并沿用 2 MiB 上限。动图仍以首帧静态 JPEG 加入草稿。未运行文件导入、解码、网络操作或发评论。

- 对照 701 的 BluetoothDisconnectRewindTracker、MiniPlayerManager 和媒体队列同步逻辑。无输出端口时先停双轨，保留原位置、播放命令、拖动和音画对最多两秒。确认离开蓝牙后才允许手动续播回退。系统媒体指令按到达顺序处理，上一项与下一项各自绑定分 P、普通列表、竖屏或听视频目标。连续相对跳转在上一次目标上累加。iOS 只提供合成后的媒体指令，无法还原耳机按键的原始按下和抬起事件。

- 对照 SsdpCastClient 和 SsdpLocalNetworkPolicy，DLNA 会话绑定本机网卡索引、地址和子网掩码；切换电视前重读原电视身份。一次失联即暂停遥控，设备重新可达时按媒体地址确认原会话。没有 TrackURI 的设备在连续连接期间保留经设备确认的手动遥控，中断后须重新投屏。同一网卡、地址和掩码不能单独区分两个相同网段的 Wi-Fi。

- 对照 MiniPlayerManager、MiniPlayerOverlay、VideoDetailPlayerTransitionHost 和 AudioModeMusicPlayer，WindowGroup 仅由原场景承载小窗和恢复详情，短暂失去焦点不迁移。应用层统一处理听视频前后台，小窗与详情共用切换到听视频入口，保留分 P、离在线来源、暂停意图与睡眠设置。听视频使用独立播放器，切换可能需要缓冲。

- 对照 DanmakuManager.prepareForSeekScrub、cancelSeekScrub、seekTo 及 DanmakuPlaybackSyncPolicy。普通、全屏、竖屏进度条和画面横滑共享一次拖动。暂停弹幕显示和蒙版窗口，保留分段、特殊文件来源、遮罩读取器及请求限制。取消按实际播放时钟恢复，提交按最终目标和弹幕偏移恢复，拒绝旧画面松手操作。仅对播放中的同一手动定位抑制一次 1.5 秒内、目标相差不超过 0.5 秒的重复时间通知。系统原生进度条不提供每次按下事件，继续处理其时间跳转通知。

- 对照 701 DanmakuTapAnchor、DanmakuActionToolbar、DanmakuToolbarBubbleShape。按下点和可见矩形统一到当前窗口，保留 6 点边距，先下后上，工具条只放在播放器和安全区交集内。文字按原绘制中心冻结。快捷操作复用原弹幕详情的点赞读取、举报表单及撤回确认，不直接提交。失去焦点、旋转、换播放器或换分 P 后关闭。尚未实测系统控件层级、读屏和分屏。

- 对照 701 switchPage、recoverPlaybackSource、PlaybackCdnFallbackPolicyTest。目标分 P 各自记录视频和音频失败的文件，优先在所选编码和音轨内换用上游提供的有效备用地址，保留另一轨已准备好的位置。过期地址最多重取一次，账号限制不重试。沿用同一网络探测器到安装前，重新按音频输出、校准、倍速和省流偏好选择。撤销回退权限不再等同于已出画或已开始记录观看。

- 对照 changeAudioLanguage、getInitialPlayback 和 PlaybackQualityDiscovery。新配音从目标语言的清单补查档位，在旧音轨仍可用时静音准备新音轨，兼顾手动选择、设备音质和倍速。使用同一份候选线路准备和安装，遇到明确过期时只重取一次。失败恢复时使用原请求音质。

- 对照 SponsorSkipUI 和 SponsorBlockPlaybackSession，手动跳过提示可以关闭。跳回时只保留当前片段的观看选择，恢复后续片段。刷新同一分 P 的列表时保留仅跳一次的记录。限制迟到的回执操作其他分 P。

- 对照 SeekPreviewBubble、SeekPreviewFilmstrip、VideoProgressBar 和 SeekTickHapticPolicy，缩略图绑定到分 P 和当前播放器，拖动和转屏复用同一份目录。精细拖动显示全片进度、缓冲、起点、章节、循环及有效空降标志，无图用五分刻度。进入精细模式、吸附和跨秒遵循触感设置。

- 按 701 SeekPreviewFilmstrip 的顺序先取中心附近可见缩略图，停稳后才准备相邻图。普通单帧和竖屏预览共用这套策略。当前预览最多留六张，额外预取受网络、隐私、预载偏好、功耗和内存限制。

- 根据 VideoContentSection 的双击判定，把简介与评论页签的回顶请求绑定至当前页、账号、布局和评论位置。复用列表回顶动作，保留播放器折叠高度。

- 对照 SponsorBlockRepository 与 voteCurrentSponsorSegment，反馈和浏览各自处理。发送前匹配片段来源及当前配置，只在成功提交新片段后清理查询缓存。未完成的重复反馈会提示等待，换分 P 或重播后忽略旧返回。

- 按 VideoPlayerState.onEvents 与 PlayerLifecyclePlaybackPolicy 的暂停优先顺序处理来电和缓冲。系统恢复许可绑定首个实际装入的音画对。原两秒内等主副轨和定位就绪，检查仍在排队的耳机暂停，激活前后核对同一输出与会话。需要真机确认各类设备返回路由的顺序。

- 对照 AppVelocityAdaptiveTickTracker、SeekTickHapticPolicy 和两种进度条。将旧的快慢两档改成按相邻有效跨秒间隔计算的连续强度，24 毫秒至 150 毫秒从 0.36 增至 1。iOS 用轻触反馈发生器表达相对强度，保留吸附与精细模式的独立提示。

- 按 PortraitVideoPager.initialStartPositionMs、onExitSnapshot 和 VideoDetailPortraitOverlayAdapter，竖屏翻回、进入详情和独立播放器返回都保留小数秒。交接时优先读主播放器的进度，正在定位时保留目标。重建时只在同账号会话、BV 和已确认的 CID 上使用精确进度。把原先三个只期望整数秒的场景改为断言原始值。

- 对照 VideoNoteSection 和 PiliVideoContentActions 的时间点操作。当前分 P 跳转复用播放进度控制，其他分 P 需确认，并按笔记 CID 重新匹配选集。切账号、投屏或离开原播放会话后旧入口失效。编辑中的草稿沿用当前账号的临时保存。

- 按 SubReplyDetailComponents 的末两行和不满屏续页条件更新楼中楼，折叠时等待触底及尾行变化。普通、竖屏、搜索和定向楼层复用同一载入策略，保留手动按钮。标题总数取楼层声明、服务端总数和已载入数的最大值。

- 对照 VideoSubtitleOverlayHost、PlayerPanelViewport 和 PiliExternalSubtitleLinesContent，按同一窗口内的实际重叠区域为横屏侧栏、可换侧评论和精准胶片条留出字幕空间。导入文件使用独立字号和描边。极窄区域限制行数，面板完全覆盖画面时隐藏字幕。

- 对照 PortraitVideoPager.inactivitySnapshot 和 PlayerLifecyclePlaybackPolicy。竖屏与窗口的后台通知共用一次暂停记录。只在原会话、窗口和同一耳机或本机扬声器下继续。尚未解析的页面可以取得第一组 CID 和轨道，安装时再次检查输出，不把旧许可当作自动播放设置。真机来电、蓝牙和同时切换分 P 的回调顺序待测。

- 按 shouldApplyDeferredPortraitRestoreOnResume 和 VideoDetailScreenStateHolder.applyPortraitExitRestore 接入独立竖屏和详情往返。退出时记住原收听会话与音频输出。若有新听视频、画中画、小窗或另一播放窗口，旧页面不接管。输出变化时重新加载会保持暂停。仅在子页仍持有播放器时短暂等待其释放，最长约 720 毫秒。

- 音质与视频编码菜单绑定分 P、轨道、输出和倍速。失效选择不落到新音轨，缺音轨时可以在装载前直接选声音。仅有高规格音轨时先确定用户所选音质再恢复 1 倍速。

- 长按加速与音质切换同到时，保留原偏好与回退点。定位、画质或配音尚未落定时延后变速引起的换轨，等可用输出再记忆音质。

- 画中画还原期间，窗口迁移只替换目标详情标识。原窗口不得提前回应系统或停止新播放，进入纯听时收起旧详情。

- 楼中楼对整条分页链判重，成功读取一页就记住下一页。定向定位从楼层游标分批继续，可主动停止。滚动、切换身份或离开前台会取消定位。

- BAS 按钮按绘制顺序接收点击，避让双语字幕并隔离拖动和长按。普通弹幕超过上限时仍单独处理有限个高级按钮与热门动作。

- 点分 P 时保留同一对已确认的配音、画质和编码选择，准备和装载共用。旧轨道迟到的首帧不覆盖新分 P，省流限制在媒体预载前和装载前各应用一次。

- 视频笔记支持窄屏集中时间点与预览切换，宽屏并排显示时间点或实时预览。时间点按草稿内的真实位置和 CID 定位，同秒标记互不覆盖，字符数沿用提交正文的 UTF-16 计数。

- 视频笔记按正文块提供加粗、斜体、下划线、删除线、高亮、项目符号及格式撤销和重做。更新旧笔记时逐键保留未编辑的原属性。暂不支持在单个段落中对任意选区设置样式。

- 从笔记跳到另一分 P 时，在原播放仍持有页面的在线准备阶段保留编辑器，允许取消本次跳转。准备失败或被其他选择替代时不主动关掉草稿。已接管后的首帧失败仍由播放器处理。

- 手动选线路以最后一次点击为准，点回当前线路可撤销待处理选择。拖动、定位、切换音频输出或更换详情页时旧请求失效。选线时停止旧的画质补查和预载。

- 上游的首帧前 500 毫秒与首帧后空缓冲条件同样用于 AVKit 异步返回后的判断。拖动、换网、用户改选或输出已恢复时收回旧动作。无画面或音轨未选中本身不会令健康线路进入冷却。

- 切章节、系统进度拖动、回拖和重播时取目标窗口。分段请求按整个窗口和本次请求隔离，特殊文件按当前时间决定是否复用。官方蒙版按实际媒体进度载入。

- iPad 宽屏在评论栏内看楼中楼，返回保留下层阅读位置。切换排序清理旧的定向加载，换样式重置折叠。删除根评论与子回复分别处理，翻页重排按行内偏移恢复。

- 播放器扩展菜单接入自定义全屏和系统全屏，书签可重新读取进度。当前播放、分 P 和投屏会话变化时旧菜单不再生效，读取时间点沿用已有权限。

- 故障单轨按当前分 P 和账号，从该轨播放清单中排除过期、风险、冷却、同文件及已失败的地址。双轨同时故障时先准备完整替换，再消耗同画质备用编码及普通音轨。待确认的切轨请求随实际轨道调整，保留原始恢复点；自动改用其他编码或普通音质不保存为偏好。

- 过期重取绑定原音画实例与分 P。未确认的音画换轨在新清单中重新匹配，保留请求编号、定位和暂停意图。原档位消失时允许确认新输出，失败时不重开过期地址。新清单缺声或地址无效时提示重新选择。

- 笔记支持原生跨段选区，加粗、斜体、下划线、删除线、高亮及整行列表，撤销和重做。分片保存保留时间点、引用和云端其他属性，超时后按提交结构核对回执。正文输入框仍按段落排列。

- 重叠的本地跳过片段依次参考时长、来源、锁定、置信度和票数，并保留社区优先。等待手动处理的提示暂时阻止交叠的自动动作。按设置仅在进入静音段时显示一次原因。

- AVKit 横屏收起应用工具后按偏好显示常驻章节条，点击打开本分 P 章节列表。按下时记录窗口布局和媒体身份，避让原生控件、字幕和弹幕。AVKit 没有独立系统控件可见性回调，按本应用控件状态处理。

- 普通播放、自定义及原生全屏的播放线路菜单支持循环切到下一条有效的音画组合。换线后的提示等本机画面与声音就绪，旧页面、定位、设备或换集后取消。保留片段来源面板原映射并合并重叠片段的新增来源。

- 沿用 VideoNoteSection.addTextAfterSelection，光标或选区末尾插入时间点，引用和已有时间点作为整块保留。合并展示没有换行分隔的云端操作，支持按原行展开编辑。

- 切分 P 准备失败或首帧失败并返回原分 P 后，可在详情、选集和原生全屏菜单重试。重试保留笔记指定秒数，沿用当前播放或暂停意图，重新准备授权媒体。启动定位不清掉历史续播提示，用户拖动、换集和会话变化时撤销旧提示。

- 空降助手本地片段库可手选导入 SQLite、CSV、PostgreSQL COPY 文本和普通 ZIP。独立索引并区分本地社区备份来源，按 BV 和 CID 补缺。只有在线第一分 P 接受未指定 CID 的内容。ZIP 限非加密 stored/deflate，单表上限 1 GiB，单条文本记录上限 8 MiB，不接收 PGDMP。

- 网络精确定位或离线双轨定位时同步暂停独立声音，主画面仍在定位期间不把主动静音当成音频卡顿。任一侧先就绪都等待另一侧，并按当前播放意图和设备恢复。播放中的常规音频校准沿用原时钟。

- 音频输出、同一媒体换轨及系统中断保留已排队的 Pause。耳机切换键按换轨前的播放意图解释，旧的播放、下一首和定位指令仍失效。准备好的分 P 接管与只更换独立声音的恢复会读取暂停状态。

- 视频笔记连续编辑支持系统文字剪贴、跨段替换、中文候选词确定后记录历史。保留既有时间点、引用、样式和未改动操作的来源。外部富文本和附件暂不导入。

- 通话前未确认输出或通话后换了另一副耳机、电视及接口时不自动转移声音。外部设备只在进程内区分，不写入诊断与偏好。配置变化先经过空输出时仍按此前的耳机或接收端处理断开。

- 竖屏连续翻页在转屏时按首个窗口尺寸回正播放页。切换前保留已播页进度和暂停，未出首帧时退出不把未播分集交还给详情。外接键盘可用方向键、翻页键及空格或 K，编辑或浮层时让出快捷键。

- 书签和摘录可在面板停用。按脚本、挂载点和授权变化取消过时菜单与写入，书签同步确认限当前账号、配置和单次选择。支持停发并移除本机同步地址和令牌，不能撤回已送达内容或撤销接收端令牌。

- 播放中拔出设备、系统不建议恢复、通话后设备变化或等待输出超时，保留当前播放暂停状态。普通播放、竖屏、原生全屏工具及听视频提供带当前输出类别的继续入口，确认时绑定原音画和设备，激活期间换输出则不执行旧按钮。此提示不会延长系统恢复窗口。

- 音质选择对照 PlaybackLoadPreferences、AudioOutputRouteMonitor 与 BluetoothAudioExperiencePolicy 区分手选、偏好与当前音轨。当前本机音画确认前换接收端、转投屏或被来电打断，不把旧轨写入 lastAudio。设备稳定后沿用 150 ms 延迟重新取舍。待设备验证。

- 竖屏进度写回绑定落页、媒体和当前播放轮次，首帧前拒绝占位零。定位按方向判到达，保留两秒上限。播放时进度拖动五秒无移动且进度漂移至少三秒才清理。与手势、窗口和缩略图联动仍待真机验收。

- 空降助手按上游显式回拖和「仅跳一次」区分重置。撤销后在返回片段终点前不自动跳过重叠片段，跳过次数按实际执行计。撤销与手动提示分开，回拖撤销旧按钮。保护重叠区和双提示为 iOS 交互适配。

- 对照 VideoNoteSection 的 currentSpanStyle、VideoNoteTimestampList 和 VideoNoteContentCodec。空选区格式应用于后续输入，项目符号按整行修改，时间点索引支持更新与撤销。仅同 CID 用当前进度替换，原始时间点的未知字段和自定义标题保留。跨分 P 只定位或移除。

- 对照 MiniPlayerManager 的待进入和已激活状态、VideoDetailScreenStateHolder 和 PlaybackTransitionPolicy。显式画中画先用原播放器完成定位及音画确认，最长等 4 秒，再交给独立的 AVPlayerLayer 和 AVKit。准备期间可取消，后续拖动、选线、换设备及来电使旧请求失效。原生入口在当前输出就绪后开放，已开启的窗口沿用原还原和切集逻辑。系统时序和后台策略尚未在设备上验证。

- PlayerPipEntryAction 根据硬件支持与会话退出设置选择系统画中画或应用内小窗。系统画中画暂时无法启动时按当前音频、切换进度和手势给出提示。播放页保持原位，不自动切换成应用内小窗。

- 分 P 预加载按 VideoPlaybackViewModel.recoverPlaybackSource 的媒体归属处理异步错误日志。读取日志后重新取网络、倍速、声音设备、档位和已就绪的轨道。音画 403 分开判断过期，保留拒绝请求和登录限制的真实状态，避免显示误导性的线路重试。未实测线路切换。

- 竖屏翻页按真实视口和媒体控制字幕、弹幕与底部留白。热度曲线按会话、BV、CID 和 AID 暂存，最多四页、十二万个点。完整的官方曲线优先，弹幕密度重新判断权限与时长。离线和私密模式不跨页复用。

- 播放页笔记对照 VideoNoteSection、VideoNoteContentCodec 与 RichTextClipboardCompatibilityTest 接入 UIKit 富文本剪贴。映射上游支持的六种样式，一次粘贴只占一次撤销。上游没有 href 字段，含标题的网页链接保留标题和可见地址，仅接无账号信息的 HTTP 和 HTTPS。高亮统一为黄色，不导入附件、图片及其余样式。

- 楼中楼定位时切排序取消旧任务。可重新展开已折叠的目标，未加载时经显式选择回原排序继续查找。侧栏和弹窗同次访问保留主输入文字、图片、排序和已定位状态。未持久化到磁盘，单独回复弹窗和像素级位置恢复另计。

- 对照 VideoPlaybackViewModel.switchPage 和 MiniPlayerManager.cancelSleepAfterCurrentForSwitch，在有效选集时解除上一分 P 的播完暂停，保留按分钟定时。详情、选集面板与原生全屏显示准备进度。取消按请求编号和原会话判断，同一 CID 重新发起后不接受旧菜单的取消。细分进度文案为 iOS 适配。

- 普通分 P 获取清单借用 VideoPlaybackViewModel 初始加载的 15 秒限制，包括等待联网与一次断线重读。重读沿用 BV、CID、配音与账号，按实际新网络选请求档位。自选云进度额外限制为 3 秒，失败时走本地续播。后续媒体准备仍单列 10 秒，过期地址刷新共享剩余时间。上述时间为取消请求的界限，底层服务结束可能更晚。

- 播放器信息和字幕目录绑定 BV、CID、配音与访问会话，旧面板不写入下一分 P。未读到平台字幕可重新获取，保留手动关闭、BPX 和导入轨。双语轨道并发读取，一侧失败不丢失原选择。设备和网络未验收。

- 竖屏普通预载和停稳后下一页 Wi-Fi 预滚分开。下一页最多提示 AVFoundation 缓冲三秒，回拖不打断，跨多页撤销。编码、倍速、音质、CID 或网络变化后重排。失败仅在后续窗口变化允许一次备用地址或预滚重试。

- 普通点播接入 701 PlaybackCdnPreference 的 23 个设置值，沿用 playback_cdn_preference。播放器与两种全屏均可单独选择下次载入偏好。固定节点仅对平台允许的 HTTPS /upgcxcode/ 地址替换主机，保留编码后的路径、查询和原始备选。Akamai 只提前已有原地址。预载身份包含线路设置。仅有高风险 PCDN 的代理改写、第三方插件与跨网络速度记忆尚存平台差异。

- CdnSpeedTest 的当前网络推荐接到初次打开和分 P 准备。只使用主动测速完整读取的 206 结果，等速时选首字节更快的节点。推荐最多保留 30 分钟，不随 10 分钟测速冷却一起续期。账号会话、网络、可用地址、配对音轨、冷却、权限或手选偏好不满足时不采用。仅当前播放器内存，未接进程外网络速度记忆。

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

- `FullscreenTopBarSettings` 和 `TopControlBarLayoutPolicy` 对应 18 项开关。按播放场景和可用宽度筛选，保留返回和设置入口。保留系统进度链接分享。Android 701 设备接力协议的接入与限制见本版记录。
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

- 703 起同步点按的 8,000 条上限只计当前帧的普通弹幕矩形。释放旧点击缓存，拒绝旧画布迟到的绘制结果。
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
