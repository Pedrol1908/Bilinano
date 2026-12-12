# BiliPai · SwiftUI

[Android 原版](https://github.com/jay3-yy/BiliPai) 的非官方 iOS 移植，采用 GPLv3 许可证。iOS 源码位于 `iOS/`。构建使用 Xcode 27 与 iOS 27 SDK。

原版固定为 0.13.0 (664)，提交 `6d18af3d84b6d967f6e184b062ec8e85d00e137b`，可在 [Android 子模块](https://github.com/Pedrol1908/BiliPai/tree/6d18af3d84b6d967f6e184b062ec8e85d00e137b) 查看。运行以下命令重新生成接口、播放器配置、主题与图标资源。

```sh
git submodule update --init --depth 1 Android
python3 Tools/import_bilipai.py
```

上游著作权及变更说明见 [NOTICE.md](NOTICE.md)。
