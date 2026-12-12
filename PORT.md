# 从 BiliPai 移植到 SwiftUI

## 代码与资源来源

此版本的 Android 依据为 [jay3-yy/BiliPai 0.13.0 (664)](https://github.com/jay3-yy/BiliPai/tree/6d18af3d84b6d967f6e184b062ec8e85d00e137b)，[Pedrol1908/BiliPai](https://github.com/Pedrol1908/BiliPai) 是其 GitHub fork。上游以 Kotlin、Jetpack Compose 和 Android 播放器为主。iOS 使用 Swift 实现相应逻辑，并为 Apple 平台编写视图、系统服务适配、Xcode 工程、测试与打包脚本。

- [Tools/upstream.json](Tools/upstream.json) 保存该版本所用文件的路径和 SHA-256。
- [Tools/ports.json](Tools/ports.json) 列出各组 Swift 文件参考的上游源文件，便于逐项对照。
- [Tools/import_bilipai.py](Tools/import_bilipai.py) 读取指定提交的 Git 对象，提取 Retrofit 接口、WBI 排列、默认频道、推荐参数、主题颜色、画质、速度和定时规则，生成 [iOS/Generated.swift](iOS/Generated.swift)。图标使用上游弹幕播放窗原始前景和指定的暖白底色。
- [Tests/main.swift](Tests/main.swift) 验证模型解析、网格、进度、WBI、音视频流和弹幕分段处理。测试使用构造数据，无需个人账号。

## 平台差异

| 上游模块 | iOS 实现与边界 |
| --- | --- |
| HomeScreen、HomeFeedGridPolicy、VideoCard | SwiftUI 自适应网格和系统 Liquid Glass。推荐接口失败时，页面标明正在展示热门视频 |
| VideoRepository、SearchRepository、ApiClient | 使用 URLSession 访问上游声明的网页接口。登录、区域、权限和平台验证均可能影响结果 |
| LoginViewModel | 扫码登录，验证后将会话写入本机钥匙串。未移植短信、密码和多账号切换 |
| VideoDetailScreen、AudioStreamSelectionPolicy | 系统播放器使用可用的 H.264 或 HEVC 视频与标准音轨，也能处理单段合流视频。双轨通过播放时钟校准，部分 CDN、编码及系统画中画行为需要真机验证 |
| DanmakuProto、SubtitleContentRepository | 按当前 6 分钟分段加载滚动、顶部与底部弹幕。可以选择显示首个中文或可用平台字幕。未实现高级弹幕、发弹幕、本地字幕编辑或直播弹幕 |
| LiveRepository、BangumiRepository | 直播使用 HLS，番剧从目录进入选集。对受限内容保留官方页面入口 |
| HistoryPlaybackPolicy、VideoNoteModels | 观看进度和带时间点的文本笔记在本机保存。云端观看历史只读，最近 30 条。动态、评论仅展示首批数据 |
| ListenVideoScreen、SleepTimerFadePolicy | 听视频队列、上一首与下一首、定时或播完暂停、余弦淡出。后台表现受 iOS 音频路由与电源管理影响 |
| WatchLaterRepository、DownloadAssetPolicy | 稍后再看、收藏及点赞由用户主动触发。仅支持普通视频的前台缓存，不含番剧下载、后台断点续传和批量任务 |

## 数据和验证

登录会话保存在 iOS 钥匙串中。历史、搜索词、听视频队列和本机笔记按账号存储。离线视频保存在应用沙盒内，由本机各账号共用，退出登录不会自动清除这些文件。删除缓存可在“我的 → 离线缓存”左滑操作。关闭本机历史和搜索记录不会更改哔哩哔哩平台的记录方式。

`Tools/check_ipa.py` 检查归档完整性、Info.plist、ARM64 Mach-O 的平台和编译 SDK、最低系统、应用图标与许可文件。模拟器检查包括安装、启动、进程存活和首页截图。实际账号操作、区域限制内容、长时间播放、耳机切换、锁屏、AirPlay 和画中画需要进一步真机测试。
