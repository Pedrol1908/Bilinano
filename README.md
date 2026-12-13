# BiliPai for iOS

[![iOS 构建](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml/badge.svg)](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml)　[下载 IPA](https://github.com/Pedrol1908/Bilinano/releases/latest)　[上游项目](https://github.com/jay3-yy/BiliPai)　[移植说明](PORT.md)

BiliPai 的非官方 SwiftUI 移植版。适用于运行 **iOS / iPadOS 27.0 及以上版本**的 iPhone 和 iPad。界面、功能规则和图标来自 BiliPai 0.13.2 (666)，使用 Apple 平台的 SwiftUI、AVKit、AVFoundation、Core Image、CryptoKit 和钥匙串实现。

## 安装

1. 在 [Releases](https://github.com/Pedrol1908/Bilinano/releases) 选择 `BiliPai-unsigned.ipa`，同页的 `SHA256SUMS` 可用于校验。
2. 该包未签名。使用自己的 Apple ID 和支持当前 iOS 版本的签名工具进行自签，或在 Mac 上按下方步骤用 Xcode 安装。请勿将 Apple 密码、证书或登录凭据提交到此仓库。
3. 打开首页左上角或“我的 → 登录”。可以使用短信、密码、TV 或网页扫码、本人 Cookie，也可以在哔哩哔哩官方网页完成验证。访客可浏览部分公开内容。请勿向他人发送验证码、Cookie 或登录二维码。

### 为什么有的安装包只有扫码

早期 iOS 移植包只接入了二维码登录。上游 [LoginScreen.kt](https://github.com/jay3-yy/BiliPai/blob/1df2f37e78d8c64a4238fecf0f6eb38934241d8b/app/src/main/java/com/android/purebilibili/feature/login/LoginScreen.kt) 默认选中 TV 扫码，同时提供其他入口。iOS 从 0.2.0 起，在“我的 → 登录”顶部可以切到短信、密码、扫码或本人 Cookie。页面下方还可用官方网页和本人设备间的登录传输。弹出额外的安全验证时请使用官方流程。

在“我的 → 设置 → 关于”可确认当前版本。旧版同名 IPA 可能仍保留在本机，安装时请核对版本目录和校验值。

## 0.4.4 的变化

使用系统当前的 HDR 播放资格检查。新增独立的界面测试目标，在模拟器里点击系统全屏按钮，检查离线双语字幕与双轨播放。设备安装包不含界面测试和样本。

## 0.4.3 的变化

“设置 → 播放 → 音质与视频编码”可设首选和备选编码，自动音质只选普通音轨，也可跟随上次选择。视频、竖屏视频和听视频的菜单可选平台返回的音质与 AI 配音。杜比和无损在超过 1.5 倍速时优先切至普通音轨，降低倍速后恢复。设备、音频路由和账号权限会影响实际效果。下载队列保存音质偏好，缓存列表显示取得的音轨。平台要求验证时停止重试。

## 0.4.2 的变化

原生播放器全屏时随视频显示字幕和弹幕，互动选项可以重新选择。字幕导出为 JSON 时保留逐字时间。模拟器增加跨进程读取两条离线字幕、全屏播放和剧情失败恢复的检查。

## 0.4.1 的变化

播放菜单可切换主副字幕、双语显示和逐字高亮，调整字幕时间、位置、样式并点击台词跳转。可导入 JSON、BCC、SRT、WebVTT、ASS 和 SSA 文本，导出 JSON、SRT 或 WebVTT。离线下载会分别保存各条可用字幕，可继续读取旧版单轨字幕。自动开启方式在设置中选择。

## 0.4.0 的变化

互动视频可显示剧情选项、条件判断、倒计时和默认分支。支持同分集定位和跨分集切换，坐标选项可切到列表。播放器和缓存队列会优先选用上游规则中的常规 CDN。剧情测试使用上游演示视频和构造的分支数据，仍需平台实际互动视频验收。

## 0.3.3 的变化

登录触发绑定手机验证时可在应用中继续，或转入官方安全中心。只有本人选择发送并完成安全验证后才请求短信。验证码和临时验证信息不持久保存。登录设备和记录位于设置的隐私区。TV 扫码或安全中心授权若提供应用凭据，会与对应账号一同保存在本机钥匙串中，用于读取设备清单，不进入 Cookie、备份或跨设备传输。普通网页会话可以独立查询登录记录。联网验证和真实账号测试仍待完成。

## 0.3.2 的变化

按上游 ApiClient 和 VideoPlaybackUseCase 为视频、直播、动态、弹幕及收藏夹选择对应网页。列表提供分集编号时同步加载视频详情与播放地址，确认分集后才播放。账号切换时清空两分钟有效的详情缓存。若平台要求验证，仍会提示并保留官方页面入口。

## 0.3.1 的变化

播放设置中加入全屏双击跳转、单集循环、顺序播放和列表循环。分集、番剧和列表可分别设置续播，稍后再看与收藏夹的播放范围为当前加载的列表。登录遇到平台返回的二次验证时，可在隔离的官方页面继续。真实账号流程仍需实测。

## 0.3.0 的变化

- 首次启动可以选择预设。主屏幕只保留 BiliPai 蓝图标。设置中可选面容、指纹或锁屏密码验证。
- 视频页支持章节、横屏选集、平板侧栏、双指调速、鼠标滚轮和备用播放地址。可按番剧标记自动跳过片头、片尾。直播支持实时弹幕、醒目留言、勋章和按用户过滤。
- 离线缓存支持分集多选、暂停、续传、并发数设置、本机选集、字幕和普通弹幕。播放前检查下载的音视频轨道。队列按添加时的账号恢复，已完成的文件在本机账号间共用。
- 搜索增加联想、时长和分区筛选。稍后再看和本人收藏夹支持搜索、排序、批量复制、移动与清理，修改前需要确认。
- Aicu 公开记录查询、加密通知配置、插件规则及 JS 内容页已有部分实现。详见下方限制。

## 主要功能

| 入口 | 当前范围 |
| --- | --- |
| 登录与账号 | 短信、密码、TV / 网页扫码、本人 Cookie、官方网页登录、钥匙串多账号。设备传输使用加密二维码和本机身份验证，跨系统互操作待实测 |
| 首页方格与搜索 | 21 个分区、排行榜、每周必看、追番时间表、直播分区与赛事、竖屏视频、专栏、话题、音频和本机媒体 |
| 播放 | 选集、画质、倍速、弹幕发送和过滤、平台字幕、进度、AI 总结、视频配乐、评论回复、投币和本机笔记 |
| 动态与历史 | 文字动态、转发、图片查看、云端视频历史翻页与单条删除、可选进度上报、本机回顾 |
| 听视频 | 队列、背景音频、系统媒体控制、定时淡出和播完暂停 |
| 我的 | 消息中心、文字私信、UP 主、合集、关注、收藏夹管理、追番与订阅、剧评、离线缓存、硬币与经验记录 |
| 设置 | 主题色、底栏、隐私、弹幕、键盘与手柄、前台角标、本机与 WebDAV 配置备份 |

[逐项对照上游 77 个导航入口](PORT.md) · [后续更新与重编说明](BUILD.zh-CN.md) · [当前构建和测试](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml)

## 使用限制与隐私

77 个上游导航入口中，12 个有对应实现、61 个部分实现、3 个交给系统处理。图标切换入口已按要求移除。入口可打开不代表子功能全部移植。未用真实账号验证登录、平台风控、账号操作和设备间传输。真机签名、后台音频、远程通知、手柄和网络备份仍需实测。

- 第三方 Aicu 查询需单独同意，目标 UID 和筛选条件会发给 Aicu，使用隔离会话。隐私验证只保护指定入口，离线文件没有额外加密。
- 插件支持一部分推荐和弹幕规则、上游 BPX 示例、本地 JS 模块、分页和本机存储。脚本网络未开放，无法运行 Android 原生插件。仅从可信来源安装。
- 加密通知兼容上游 AES-256-GCM v1 负载。远程通知要有 APNs 签名权限和自己的发送端，详见[构建说明](BUILD.zh-CN.md)。默认不开启。
- 缓存需保持应用在前台，退出后手动恢复。仅缓存有权离线观看的内容。分段校验失败或服务器不支持续传时可能需重下。
- 平台可能限制访客或机房网络的请求。看到 HTTP 412 时可稍后重试或用官方页面验证，勿向他人发送账号凭据。

## 本地构建

使用带 iOS 27 或更新 SDK 的 Xcode。直接打开 `BiliPai.xcodeproj`，选择 BiliPai scheme 与模拟器即可运行。真机调试需要在 Signing & Capabilities 中选择自己的 Team 和可用的 Bundle Identifier。普通构建不依赖 Gradle 或第三方 Swift 包。

```sh
git clone https://github.com/Pedrol1908/Bilinano.git
cd Bilinano
bash Tools/ipa.sh
python3 Tools/check_ipa.py
```

输出为 `build/BiliPai-unsigned.ipa` 和 `build/SHA256SUMS`。GitHub Actions 在 `xcode-27` 上校验来源、运行测试、构建真机包和启动模拟器。模拟器验证使用独立的 Debug 构建。

## 源码与许可

[Android 子模块](https://github.com/Pedrol1908/BiliPai/tree/1df2f37e78d8c64a4238fecf0f6eb38934241d8b) 固定到 [jay3-yy/BiliPai 的 1df2f37](https://github.com/jay3-yy/BiliPai/commit/1df2f37e78d8c64a4238fecf0f6eb38934241d8b)。iOS 所需的生成文件随仓库提供。需要从 Kotlin 重新提取时运行以下命令。

```sh
git submodule update --init --depth 1 Android
python3 Tools/import_bilipai.py
python3 Tools/check_port.py
git diff --exit-code -- Tools/ports.json Tools/upstream.json Tools/routes.json iOS LICENSE
```

遵循 [GNU GPLv3](LICENSE)。分发时请保留原作者声明并提供对应源码，详见 [NOTICE.md](NOTICE.md)。本项目与哔哩哔哩无隶属关系。内容版权、访问权限和画质由平台与账号权益决定。
