# BiliPai for iOS

[![iOS 构建](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml/badge.svg)](https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml)　[下载 IPA](https://github.com/Pedrol1908/Bilinano/releases/latest)　[上游项目](https://github.com/jay3-yy/BiliPai)　[移植说明](PORT.md)

BiliPai 的非官方 SwiftUI 移植版。适用于运行 **iOS / iPadOS 27.0 及以上版本**的 iPhone 和 iPad。界面、功能规则和图标来自 BiliPai 0.13.0 (664)，使用 Apple 平台的 SwiftUI、AVKit、AVFoundation、Core Image、CryptoKit 和钥匙串实现。

## 安装

1. 在 [Releases](https://github.com/Pedrol1908/Bilinano/releases) 选择 `BiliPai-unsigned.ipa`，同页的 `SHA256SUMS` 可用于校验。
2. 该包未签名。使用自己的 Apple ID 和支持当前 iOS 版本的签名工具进行自签，或在 Mac 上按下方步骤用 Xcode 安装。请勿将 Apple 密码、证书或登录凭据提交到此仓库。
3. 在“我的”进入扫码登录，用另一台已登录哔哩哔哩的设备确认。访客也可以浏览公开内容。

## 功能

| 入口 | 当前版本 |
| --- | --- |
| 首页 | 推荐、关注、热门、直播、游戏，可在设置中换成番剧、知识或科技。双指缩放调整列数，窄屏和宽屏分别记忆 |
| 搜索 | 视频、UP 主、番剧、影视、直播间，支持视频排序、热搜与本机搜索记录 |
| 播放 | 系统播放器、分集、切换画质、倍速、弹幕、可用字幕、续播提示、评论、相关推荐和时间点笔记 |
| 动态与历史 | 关注动态、按账号区分的本机历史、最近云端历史 |
| 听视频 | 长按视频卡片加入队列，支持背景音频、系统媒体控制、定时淡出和播完暂停 |
| 我的 | 扫码登录、稍后再看、收藏夹、番剧、离线缓存、笔记、主题色、外观和隐私选项 |

**移植范围**　首版覆盖主要观看流程。Android 插件、电视与手表应用、桌面小组件、Android Auto、WebDAV、私信、AI 总结、投屏协议和完整字幕编辑尚未移植。更多差异见 [PORT.md](PORT.md)。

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
git diff --exit-code -- Tools/ports.json Tools/upstream.json iOS LICENSE
```

遵循 [GNU GPLv3](LICENSE)。分发时请保留原作者声明并提供对应源码，详见 [NOTICE.md](NOTICE.md)。本项目与哔哩哔哩无隶属关系。内容版权、访问权限和画质由平台与账号权益决定。
