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
4. 更新接口和配置提取规则，运行 python3 Tools/import_bilipai.py。Kotlin 和 Compose 不会自动转换为 SwiftUI。新增业务逻辑、交互与 Apple 平台适配要手动完成。维护生成器中 ports 对应的上游文件名，更新 PORT.md 的每个受影响入口和 Tests/main.swift。新增可独立测试的 Swift 文件时同步更新工作流的 swiftc 文件列表。
5. 更新 BiliPai.xcconfig 的版本和构建号。检查 git diff 和 git status，按文件暂存 Android 指针、来源清单、iOS、工程、文档与测试。运行 python3 Tools/check_port.py 检查映射和上游文件哈希，重复运行生成器并确认没有新的未暂存差异。运行 git diff --cached --check 后提交并普通推送到 origin main。
6. 主分支正式构建的提交说明不要带 [device]，该标记用于中间版本单独跑设备作业。手动运行工作流会跑两个作业。只有文档改动时无需改变版本号。

## 从 Windows 构建

无需在 Windows 安装 Xcode。打开 https://github.com/Pedrol1908/Bilinano/actions/workflows/ios.yml ，选择 Run workflow 和 main。已经登录 GitHub CLI 时也可执行以下命令。将 RUN_ID 替换为本次的数字编号。

~~~sh
gh workflow run ios.yml --repo Pedrol1908/Bilinano --ref main
gh run list --repo Pedrol1908/Bilinano --workflow ios.yml --branch main --limit 5
gh run watch RUN_ID --repo Pedrol1908/Bilinano --exit-status
gh run download RUN_ID --repo Pedrol1908/Bilinano --name BiliPai-iOS --dir build
gh run download RUN_ID --repo Pedrol1908/Bilinano --name iPhone-preview --dir build/preview
python3 Tools/check_ipa.py build/BiliPai-unsigned.ipa
~~~

在 Windows 可把 python3 换成 python -X utf8。必须核对运行记录的 head_sha、目标仓库和分支。检查 ios 作业的 SDK、测试结果、真机包与 simulator 作业的安装、启动、进程检查，查看四张截图。模拟器运行的是独立的 Debug 构建。若构建失败，保留错误日志，修复后重新运行。不要将旧版的截图或 IPA 当成本次产物。

## 校验与交付

- Windows 用 Get-FileHash -Algorithm SHA256 -LiteralPath .\build\BiliPai-unsigned.ipa 与 SHA256SUMS 比较。Mac 可在 build 目录执行 shasum -a 256 -c SHA256SUMS。
- 交付目录按版本或提交号区分，不覆盖旧包。IPA 需要自行签名。无 D 盘访问能力时，给出可下载产物与校验值。
- 用户要求发布时，确认版本未占用，用通过完整检查的提交创建新标签与 Release，附上 IPA、SHA256SUMS、GPLv3 源码链接和测试限制。发布后重新下载核对哈希。
- 基准记录为 https://github.com/Pedrol1908/Bilinano/actions/runs/48926695541 ，对应 0.2.0、a802958af4480b28f8b681e1a02d16a519a074bb、94 项策略和模型检查。新版本请使用各自的实际构建记录。
