# BiliPai for iOS

[![iOS 构建](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml/badge.svg)](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml)　[下载 IPA](https://github.com/Pedrol1908/Bilinano/releases/latest)　[上游项目](https://github.com/jay3-yy/BiliPai)　[移植说明](PORT.md)

BiliPai 的非官方 SwiftUI 移植版。适用于运行 **iOS / iPadOS 27.0 及以上版本**的 iPhone 和 iPad。界面、功能规则和图标来自 BiliPai 0.13.0 (664)，使用 Apple 平台的 SwiftUI、AVKit、AVFoundation、Core Image、CryptoKit 和钥匙串实现。

## 安装

1. 在 [Releases](https://github.com/Pedrol1908/Bilinano/releases) 选择 `BiliPai-unsigned.ipa`，同页的 `SHA256SUMS` 可用于校验。
2. 该包未签名。使用自己的 Apple ID 和支持当前 iOS 版本的签名工具进行自签，或在 Mac 上按下方步骤用 Xcode 安装。请勿将 Apple 密码、证书或登录凭据提交到此仓库。
3. 打开首页左上角或“我的 → 登录”。可以使用短信、密码、TV 或网页扫码、本人 Cookie，也可以在哔哩哔哩官方网页完成验证。访客可浏览部分公开内容。请勿向他人发送验证码、Cookie 或登录二维码。

## 0.2.0 新增功能

| 入口 | 当前范围 |
| --- | --- |
| 登录与账号 | 短信、密码、TV / 网页扫码、本人 Cookie、官方网页登录、钥匙串多账号。设备传输使用加密二维码和本机身份验证，跨系统互操作待实测 |
| 首页方格与搜索 | 21 个分区、排行榜、每周必看、追番时间表、直播分区与赛事、竖屏视频、专栏、话题、音频和本机媒体 |
| 播放 | 选集、画质、倍速、弹幕发送和过滤、平台字幕、进度、AI 总结、视频配乐、评论回复、投币和本机笔记 |
| 动态与历史 | 文字动态、转发、图片查看、云端视频历史翻页与单条删除、可选进度上报、本机回顾 |
| 听视频 | 队列、背景音频、系统媒体控制、定时淡出和播完暂停 |
| 我的 | 消息中心、文字私信、UP 主、合集、关注、收藏夹管理、追番与订阅、剧评、离线缓存、硬币与经验记录 |
| 设置 | 主题色、底栏、隐私、弹幕、键盘与手柄、前台角标、本机与 WebDAV 配置备份 |

[逐项对照上游 77 个导航入口](PORT.md) · [后续更新与重编说明](BUILD.zh-CN.md) · [0.2.0 构建和测试](https://github.com/Pedrol1908/Bilinano/actions/runs/48926695541)

当前为部分移植。上游 Android 插件、第三方用户历史查询、自定义推送、图标切换及其他设备客户端尚未实现。真实登录、风控、跨设备传输、账号互动、后台音频和网络备份仍需在本人设备上确认。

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

[Android 子模块](https://github.com/Pedrol1908/BiliPai/tree/6d18af3d84b6d967f6e184b062ec8e85d00e137b) 固定到 [jay3-yy/BiliPai 的 6d18af3](https://github.com/jay3-yy/BiliPai/commit/6d18af3d84b6d967f6e184b062ec8e85d00e137b)。iOS 所需的生成文件随仓库提供。需要从 Kotlin 重新提取时运行以下命令。

```sh
git submodule update --init --depth 1 Android
python3 Tools/import_bilipai.py
python3 Tools/check_port.py
git diff --exit-code -- Tools/ports.json Tools/upstream.json Tools/routes.json iOS LICENSE
```

遵循 [GNU GPLv3](LICENSE)。分发时请保留原作者声明并提供对应源码，详见 [NOTICE.md](NOTICE.md)。本项目与哔哩哔哩无隶属关系。内容版权、访问权限和画质由平台与账号权益决定。
