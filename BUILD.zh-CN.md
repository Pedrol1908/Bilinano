# BiliPai iOS 更新与构建交接

## 复制给其他编程智能体

> 请直接在 https://github.com/Pedrol1908/Bilinano 的 main 上工作，不要新建开发分支或 PR。只以 https://github.com/jay3-yy/BiliPai 为上游。先读仓库根目录的 BUILD.zh-CN.md、PORT.md、README.md、NOTICE.md 以及 .github/workflows/ios.yml。比较 Android 子模块固定的提交与上游最新 main，快进同步我的 Pedrol1908/BiliPai fork，把差异逐项移植到现有 SwiftUI 工程。保留 iOS 27+，同步代码、来源映射、功能表和测试，推送 main，等待设备构建和模拟器验证结束。给出完整提交号、功能差异、未验证项和验证链接。把通过校验的未签名真机 IPA、SHA256SUMS 和截图交付到 D:\2022\bilibili源码 下的新版本目录，保留原包。需要发布时请使用新版本号并校验公开下载的文件。

只要重新打包时可以改用这一句。

> 请重编 https://github.com/Pedrol1908/Bilinano 当前 main，保持源码和 Android 指针不变。手动运行 ios.yml 并等两个作业通过，下载 BiliPai-iOS 与 iPhone-preview，按 BUILD.zh-CN.md 校验 IPA 后交付。

如果智能体无法读取本机文件，将本文件发给它。需要 GitHub 写入权限时，在可信工具中直接登录。请勿把令牌、Apple 密码、证书或 Cookie 粘进对话或提交到 Git。

## 核对来源与更新

1. 在独立目录克隆 https://github.com/Pedrol1908/Bilinano.git 并核对 git remote get-url origin、git status 和 git branch --show-current。只操作这个仓库的 main 与已获授权的 fork。不要复用同名旧目录，不要强推或覆盖本机未提交的修改。
2. 用 git ls-tree HEAD Android 获取旧 SHA，用 git ls-remote https://github.com/jay3-yy/BiliPai.git refs/heads/main 查询最新 SHA。通过 GitHub 的 Sync fork 或 Git 快进更新 Pedrol1908/BiliPai 的 main。若出现分叉，保留独有提交，先检查差异。不要推送至 jay3-yy 的仓库。
3. 运行 git submodule update --init Android。Android 默认为浅克隆，可按需用 git -C Android fetch --unshallow origin 补齐历史。确认新提交在 fork 中，比较两个版本的 Kotlin、接口、模型、资源、导航、测试和授权声明。使用 git -C Android checkout --detach 新SHA 后同步修改 Tools/import_bilipai.py 的 SHA、NOTICE.md 和 README.md 中的来源版本。
4. 保持唯一主图标为上游 BiliPai 蓝色图标，不添加备选图标或切换菜单。更新接口和配置提取规则，运行 python3 Tools/import_bilipai.py。Kotlin 和 Compose 不会自动转换为 SwiftUI。新增业务逻辑、交互与 Apple 平台适配要手动完成。维护生成器中 ports 对应的上游文件名，更新 PORT.md 的每个受影响入口和 Tests/main.swift。新增可独立测试的 Swift 文件时同步更新工作流的 swiftc 文件列表。
5. 更新 BiliPai.xcconfig 的版本和构建号。检查 git diff 和 git status，按文件暂存 Android 指针、来源清单、iOS、工程、文档与测试。运行 python3 Tools/check_port.py 检查映射和上游文件哈希，运行 python3 Tools/check_swift.py 检查括号与条件编译配对、重复声明与未知接口引用（跳过字符串与注释，不需要 Xcode），重复运行生成器并确认没有新的未暂存差异。运行 git diff --cached --check 后提交并普通推送到 origin main。
6. 主分支正式构建的提交说明不要带 [device]，该标记用于中间版本单独跑设备作业。手动运行工作流会跑两个作业。只有文档改动时无需改变版本号。

## 从 Windows 构建

无需在 Windows 安装 Xcode。打开 https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml ，选择 Run workflow 和 main。已经登录 GitHub CLI 时也可执行以下命令。将 RUN_ID 替换为本次的数字编号。

~~~sh
gh workflow run ios.yml --repo Pedrol1908/Bilinano --ref main
gh run list --repo Pedrol1908/Bilinano --workflow ios.yml --branch main --limit 5
gh run watch RUN_ID --repo Pedrol1908/Bilinano --exit-status
gh run download RUN_ID --repo Pedrol1908/Bilinano --name BiliPai-iOS --dir build
gh run download RUN_ID --repo Pedrol1908/Bilinano --name iPhone-preview --dir build/preview
python3 Tools/verify_delivery.py build build/preview
~~~

在 Windows 可把 python3 换成 python -X utf8。请在此次构建的源码检出目录运行校验脚本。脚本会检查原包哈希、版本、设备架构、图标、截图完整性、进程记录和七项结果。必须核对运行记录的 head_sha、目标仓库和分支。检查 ios 作业的 SDK、测试结果、真机包与 simulator 作业的安装、启动、进程检查，查看 16 张截图和下列七份测试记录。模拟器运行独立签名的 Debug 版本。若构建失败，保留错误日志，修复后重新运行。不要将旧版的截图或 IPA 当成本次产物。

## 模拟器验证

模拟器在新环境运行，Android 子模块必须固定到本次提交。检查 iPhone-preview 内的启动、进程、截图与以下文本结果。不要向自动化环境放入真实会话或个人测试凭据。

- plugin-check.txt 验证上游 BPX 示例和隔离的 JS 内容模块。
- branch-check.txt 在同一组上游音视频上运行构造的互动剧情，检查选项触发、暂停和倒计时、选择失败后的状态保留与重试、默认选择、变量更新、结束节点及双轨跳转。
- 0.4.29 起将全屏和两项短信 UI 测试分别启动。逐项检查 player-tests.log，不可只看某一次成功标记。
- testSMSInput 使用独立模拟器进程，拦截网络请求。用合成号码检查默认 HD、位数、请求表单、发码后倒计时、验证码长度、前导零与换号失效，没有向平台发短信。检查 player-tests.log 中实际测试结果。
- fixture-check.txt 使用上游 player_speed_video.mp4 和 player_speed_standard.m4a。模拟首个媒体源不可用和音轨缺少后续分段，检查从 65536 字节处续传、双轨原文件比对、30 秒 MP4 合并、M4A 和双语 SRT 导出、离线播放、暂停、跳转与 1.25 倍速。另检查分轨临时合并、投屏线路保留暂停位置、恢复原轨道及清理文件。AirPlay 设备连接仍需真机验证。
- recovery-check.txt 使用模拟器内的延迟加载和丢失音轨，核对超时切线、暂停状态、跳转和双轨恢复。只用上游样本，不代替真实弱网测试。
- subtitles-check.txt 由 PlayerChecks 的 XCUITest 点击 AVKit 的全屏按钮。用新进程读取 fixture 保存的构造字幕，检查中英文默认顺序、切换、取消、时间偏移、逐字时间和进入全屏后的双轨播放。核对 player-tests.log 的测试结果和截图中的中英文字及高亮。字幕文件不来自线上视频。
- 检查 recovery-check.txt 中的原生暂停拖动、静音传递、音画校准、1.5 倍速恢复和两次换轨。0.4.27 增加锁速和手动覆盖。0.4.28 起还会用纯音频作为错误的视频源、纯视频作为错误的音频源，检查带画面和声音的双轨恢复、音频中断后的继续和取消恢复，以及同一上游样本的本机 P1 → P2 → P1 快速切换。画质切换测试使用两个指向同一上游视频的模拟档位，不能据此确认不同分辨率或编码的设备兼容性。真机应再测正常线路与兼容播放的切换、前后台、蓝牙、长视频、横竖屏、长按临时倍速和横滑取消。
- 0.4.31 起检查 fixture 的离线跳章、subtitles 的重启读章和全屏选章。0.4.32 起还要核对延迟和错轨恢复时视频播放项是否保留、普通音质回退、96 kHz FLAC → 48 kHz AAC → FLAC、3 秒 H.264/AAC 单文件。输入文件采样率无法代表系统和扬声器最终输出采样率。
- 0.4.35 起，单独核对 loopback-check.txt 的 404 备用线路、暂停拖动、高低画质、首帧和同步。Tools/rendition.swift 用 AVFoundation 将锁定的 160×90 样本等比放大到 320×180。Tools/sample_http.py 只监听构建机 127.0.0.1 的临时端口。http-trace.txt 中应有 missing 404 和 low.mp4、high.mp4、sound.m4a 各自的 206。检查实际解码尺寸，仍需用平台提供的高清源测试码率、编码、权限和外网。不要修改设备包网络安全策略。
- 0.4.35 起，testBilingualFullScreen 还要核对“画面比例 → 等高”、锁定操作和解锁后重新打开工具。真机另测按视频记忆、切到画中画、旋转、报错和剧情弹出时能否恢复操作。
- 0.4.36 起，模型验证编码优先顺序、同档筛选、避免重复及旧来源隔离。recovery 注入一次 AV1 解码错误后检查上游 AVC 画面、音轨及暂停位置。这个测试不要求模拟器能解 AV1。真机要分别核对首选和备选、暂停和播放中切换、不同编码下的画面颜色以及改回原线路。即使时钟正常推进，也要核对播放和本地缓存截图有无黑屏或绿屏。
- 0.4.68 起，“视频笔记”弹层可列出公开笔记并按页加载。真机要核对真实视频的公开笔记总数与翻页、正文样式（加粗/高亮/列表/引用/时间点），以及非 http(s) 链接是否被拒。
- 0.4.67 起，“我的 → 关注分组排序”可拖动分组并保存。真机要核对真实分组名称与人数、拖动后的顺序、并发改动时的拒绝提示，以及保存成功后的按钮状态。
- 0.4.66 起，AI 视频总结可“存为笔记”，草稿按上游结构生成并在已有笔记时追加。真机要核对真实总结的摘要与时间点是否完整、追加到已有笔记后的顺序，以及保存后的反馈文案。
- 0.4.65 起，播放页菜单可打开“视频笔记”，读写云端私有笔记并插入当前时间点。真机要核对真实登录下的读取、保存后的 note_id 复用、删除后的列表刷新，以及未登录、缺少 CSRF、视频禁用笔记三种错误分支的文案。
- 0.4.64 起，下载列表可搜索（中文/全拼/首字母）、五种筛选、六种排序与合集分组，已缓存与队列合并在同一列表。真机要核对输入拼音时的命中、分组展开后的行操作、排序键重开后是否保留，以及已缓存条目左滑删除后的列表刷新。
- 0.4.63 起，队列失败自动重试两次（30/60 秒，仅瞬时故障），进度按 200 毫秒节流且单调，离线播放失败分类后只在可重试时保留“重新播放”。真机要核对断网重连后的重试时刻、暂停与继续是否清空重试计数，以及本地文件损坏时的提示与按钮状态。
- 0.4.62 起，图片字段用上游测试样本固定下来（draw 的 src/width/height、opus 的 url/width/height），并加入去重与 size 缺失的回归用例。
- 0.4.61 起，含图动态可编辑且保留图片（scene 切 2）。真机要核对编辑后图片数量与顺序不变、图片尺寸字段正确，以及多图动态的保存。
- 0.4.60 起，含图动态的编辑入口置灰，避免只提交正文时丢图。真机要核对含图动态的菜单文案与不可点状态，以及纯文字动态仍能正常编辑。
- 0.4.59 起，动态详情菜单可编辑自己的动态。真机要核对真实保存、正文未变时的禁用、保存后卡片是否即时更新，以及图片动态编辑后的表现。
- 0.4.58 起，策略测试新增动态编辑的 upload_id 格式、签名查询与纯文本正文。真机要核对真实编辑保存、标题为空时的省略，以及 WBI 签名后的实际返回。
- 0.4.57 起，策略测试新增小店商品解析（价格拼接、标签与权益连接、空行跳过、查看更多开关）与链接净化（只接受 http(s) 或 url 参数解出的 http(s)）。真机要核对真实小店的字段与“查看更多”跳转。
- 0.4.56 起，工作流在生成器之后执行 Tools/check_swift.py，检查括号配对、重复声明与未知接口引用。它不代替 swiftc，只是把能在无 macOS 环境下判定的错误提前暴露。
- 0.4.55 起，策略测试新增关注分组的编号规则、集合比对、远端漂移与默认分组过滤。真机要核对真实排序保存、并发修改时的拒绝，以及默认分组是否确实被排除。
- 0.4.54 起，番剧点评页可写短评、长按点赞点踩、本人可改可删。真机要核对真实发布与修改、评分步进范围、转发选项与删除确认。
- 0.4.53 起，策略测试新增番剧短评的评分夹取、内容去空白、分页游标规则与四个写接口的表单字段。真机要核对真实发布/修改/删除、评分边界与转发选项。
- 0.4.52 起，WebDAV 上传改为写时间戳快照并在成功后清理旧版本，“下载并预览”取最新一份。真机要核对连续上传三次后的列表条数、保留 7 份的边界与目录首次创建。
- 0.4.51 起，WebDAV 设置页可列出远端版本、预览恢复与删除。真机要接一台真实 WebDAV（Nextcloud 或坚果云）核对 PROPFIND 的 207 响应、GET 大小上限与删除 404 的容错。
- 0.4.50 起，策略测试新增 WebDAV 快照命名（UTC）、PROPFIND 解析与时间回退、最新版选择、保留清理、基址与目录规范化、目录探测判定和自动备份周期。真机要对接一台真实 WebDAV 服务核对列出、恢复指定版本与清理。
- 0.4.49 起，收藏夹里的“非视频收藏”页面可切换五个分类、分页加载与左滑移除。真机要核对切换分类时的刷新、加载更多是否重复、移除后列表是否即时更新，以及未登录时的提示。
- 0.4.48 起，文章取消收藏改走 favoriteOpusAction 的 JSON 体，策略测试新增 opus 请求体（action 3/4、biz 2、编号校验）。真机要核对真实取消后文章是否从收藏列表消失。
- 0.4.47 起，策略测试新增非视频收藏五类的解析与移除映射。真机要核对真实收藏的字段（尤其文章 opus_id 与课程 season_id）、分页终止，以及移除后列表是否刷新。
- 0.4.46 起，私信举报有了界面入口。真机要核对长按菜单、原因选择、其他问题的必填提示、提交成功后的关闭与失败提示，以及举报后平台是否给出反馈。
- 0.4.45 起，策略测试新增私信举报的原因列表、提交条件、描述回退与表单字段（含两个 JSON 字符串），以及投票卡片的两条识别路径。真机要核对举报的真实提交、原因必填项与平台返回。
- 0.4.43 起，JSON body POST 与投票提交接入，策略测试新增请求体的 JSON 序列化断言。真机要核对真实投票提交后的票数刷新、CSRF 缺失时的提示，以及 412 与限流时的表现。
- 0.4.42 起，策略测试新增动态投票的 payload 合并与作废、单选/多选切换、截止与已投判定、CSRF 与选项校验、匿名请求体。真机要核对真实投票的票数刷新、单选与多选上限、已投锁定，以及截止后服务端的实际返回。
- 0.4.41 起，策略测试新增云笔记的 delta 编解码、标签表、摘要与 UTF-16 长度、错误分类、保存参数顺序与空笔记拦截。真机要核对真实保存与删除、`note_id` 复用、三个错误码的实际返回，以及同一视频多人编辑时的冲突。
- 0.4.40 起，策略测试新增字幕字体的扩展名、32 MiB 上限、纯文件名、去重、容量、删除与系统字体回退。真机要核对导入后的实际字形、竖屏与全屏字号、删除后是否回到系统字体，以及导入失败时原字体是否保留。
- 0.4.39 起，策略测试新增直播候选排序、音质表、线路推进与冷却跳过、错误恢复表、首帧预算和最快线路选择。真机要核对真实房间的候选协议、切线路后首帧与音画、403 与直播窗口前移的表现，并确认没有把房间地址或签名写进设置。
- 0.4.38 起，策略测试新增九种画面比例的视口几何、原始与限制的统一缩放，以及缩放边界、橡皮筋与贴合阈值。全屏画面比例菜单顺序与上游一致。真机要逐项核对固定比例、原始和限制在横竖屏、画中画和切后台后的实际显示，注意固定比例只改内层视口，不改画面像素。
- 0.4.37 起，全屏解锁后应直接看到工具按钮，并能再次打开菜单。真机需另测普通视频断网、文件丢失、从缓存改用网络、暂停位置、登录与重试，核对没有误删文件、切错分 P 或未经确认消耗移动数据。
- 检查 player-tests.log 的 testSMSInput、testWebSMSSubmit 与 testBilingualFullScreen。网页测试从验证组件回调开始，离线模拟提交失败，检查 86005 的错误阶段。不会接触真实账号。
- playback-check.txt 通过访客接口读取公开视频，检查画面、时间推进、独立音轨同步、暂停、跳转和 1.25 倍速。HTTP 412 意味着请求受限，请保留失败证据，等平台允许后再测。不要将本地样本成功当成网络验证成功。
- offline-check.txt 检查同一公开样本的下载、存储清单和本机文件回放。字幕只在平台提供时检查，弹幕以成功保存的分段为准。
- 核对 home、sms、password、discovery、settings、aicu、authors（构造的动态头像栏）、notices、push、welcome、plugins、fixture、recovery、loopback、subtitles、branch、playback、offline。界面截图只能证明截图时的状态，真实登录、远程通知、账号操作和弱网需要另行验证。

## 跨设备登录复查

短信流程只用合成数据跑自动检查，不能把用户号码、验证码或登录票据写入仓库、构建参数、截图、测试日志。按 LoginPhonePolicy 的 resolveSmsApiCid 区分地区列表编号与拨号区号。针对收码后提交报 86005 的情况，检查网页发码和登录的 cid、tel 与 source 一致。HD 与网页会话不能互用。真机验收分别记录安全验证、平台接受发码、手机收到、验证成功、重开后账号状态。实际验证码由本人在手机内输入。检查登录码的官方地址、类型和同次请求编号。单手机扫码保存功能只请求添加照片权限。模拟器不得操作真实登录码或会话。使用上游登录与传输模块检查分块、轮换间隔、压缩阈值、签名、加密参数和设备指纹。测试只能使用构造数据，不能把真实传输码、私钥或登录凭据放入日志。设备包的策略测试使用独立 gzip 编码器和解码器交叉核对。Android Keystore 和 iOS 钥匙串的硬件互操作仍需实际设备验证。

## 远程通知可选配置

使用本机测试通知只需保存共享密钥并允许通知。真实远程接收另需支持推送的 App ID、签名与描述文件。使用 Xcode 为对应的签名目标开启 Push Notifications 和 Background Modes 中的 Remote notifications，确认签名包含正确的 aps-environment。安装后在消息提醒内注册设备，用本人的服务配置设备令牌和 APNs 环境。无上述权限的普通自签包无法注册 APNs。

发送端把上游加密对象放进 bilipai 字段，aps 使用 content-available 为 1 的后台负载。APNs 请求使用 background 类型、优先级 5 和当前签名的 Bundle ID。示意格式如下，不能直接作为有效密文使用。

~~~json
{"aps":{"content-available":1},"bilipai":{"v":1,"enc":"aes-256-gcm","iv":"BASE64_NONCE","ct":"BASE64_CIPHERTEXT_AND_TAG"}}
~~~

协议见 Android/tools/push-test/send_push.py 及 iOS/Push.swift。加密附加数据为 bilipai-push-v1。iOS 会验证消息时间、标识和认证标签，再提交本地通知。后台投递可能延迟或被系统限制。仓库未提供推送证书、服务器和设备令牌。不要在构建产物、截图或日志中留下推送配置二维码或其他密钥。

## 校验与交付

- Windows 用 Get-FileHash -Algorithm SHA256 -LiteralPath .\build\BiliPai-unsigned.ipa 与 SHA256SUMS 比较。Mac 可在 build 目录执行 shasum -a 256 -c SHA256SUMS。
- 交付目录按版本或提交号区分，不覆盖旧包。IPA 需要自行签名。无 D 盘访问能力时，给出可下载产物与校验值。
- 用户要求发布时，确认版本未占用，用通过完整检查的提交创建新标签与 Release，附上 IPA、SHA256SUMS、GPLv3 源码链接和测试限制。发布后重新下载核对哈希。
- 0.2.0 的基准记录为 https://github.com/Pedrol1908/Bilinano/actions/runs/48926695541 ，对应 94 项策略和模型检查。0.3.0 已扩展到 191 项、12 张模拟器截图和 4 份运行结果。请引用对应版本的实际构建记录和测试结果。
