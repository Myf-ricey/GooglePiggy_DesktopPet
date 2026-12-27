# GooglePiggy Desktop Pet

一只会陪你和 Codex 一起工作的 Windows / macOS 透明桌面小猪。

| 平台 | 最新版本 | 下载与说明 |
| --- | --- | --- |
| Windows 10/11 x64 | **1.0.0** | [下载 Windows 便携包](https://github.com/Myf-ricey/GooglePiggy_DesktopPet/releases/download/v1.0.0-windows/GooglePiggy-1.0.0-windows-x64.zip) · [安装与使用](README-WINDOWS.md) |
| macOS 13+ | **1.0.0** | [macOS Release](https://github.com/Myf-ricey/GooglePiggy_DesktopPet/releases/tag/v1.0.0-macos) · [macOS 说明](README-MAC.md) |

## 小猪会做什么

- 思考时拿书阅读，执行工具时追胡萝卜，压缩上下文时整理物品，完成任务时跳跃庆祝。
- 每个独立聊天是一户家庭；子代理显示为最多三只小猪，更多子代理用 `+N` 提示。
- 鼠标移到大猪上展开任务列表，点击切换家庭并打开对应对话；每个任务保留自己的动画进度。
- 拖动全家到屏幕边缘可以藏起，点击露出的尾巴展开；Windows 支持左、右、上边缘，底边不隐藏。
- 空闲时会偷吃、睡觉；右键菜单可进入休息模式、设置自启动或退出。
- Codex 发出权限请求时显示确认气泡，支持“允许一次”“拒绝”及长内容滚动。

Windows 1.0.0 新增「换衣间」和「物理属性」。右键猪猪，试穿 20 件配饰、预览 21 种动作，或开启投掷、碰撞和自动翻正。物理属性默认关闭，升级保留原有设置。

## Windows 快速开始

1. 下载上表中的 Windows ZIP，**完整解压**到固定目录。
2. 双击 `pig_pet.exe` 即可试用，无需安装 Python。
3. 如需快捷方式、自启动和 Codex 联动，在解压目录打开 PowerShell，运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

安装器会打印 Codex Hook 审核步骤；按提示在 Codex 的 `/hooks` 中审核十二项 GooglePiggy Hook，再新建聊天或重启客户端。安装目录需要保留，程序和 Hook 都从该目录运行。

升级、可选安装参数、权限说明和故障排查见 [Windows 使用说明](README-WINDOWS.md)。

## macOS

macOS 1.0.0 的「换衣间」提供 20 件配饰，支持导入图片、调整搭配和预览动作。右键打开「物理属性」，可开启投掷、碰撞和自动翻正。物理属性默认关闭，升级保留已有选择。安装与使用见 [README-MAC.md](README-MAC.md)。

## 版本规划

同一轮功能更新使用同一目标版本号，允许 Windows / macOS 错峰发布。Windows 当前为 **1.0.0**，macOS 当前为 **1.0.0**，分别使用独立安装包和更新通道。详见 [版本号规则](VERSIONING.md) 和 [Windows 外观交接](releases/appearance-0.5.6/WINDOWS-HANDOFF.md)。

## 开发与验证

Windows 源码使用 Python 3.11+，本次在 Python 3.13、Windows 11 x64、150% DPI 单屏环境验证。

```powershell
py -3 -m pip install -r requirements-dev.txt
py -3 pig_pet.py --qa-only
py -3 -m unittest discover -s tests/windows_060 -v
py -3 -m unittest tools.test_animation_assets tools.test_autostart tools.test_appearance tools.test_appearance_stability tools.test_appearance_startup tools.test_windows_edge_policy tools.test_handoff_053 tools.test_notifications tools.test_completed_family_visibility tools.test_windows_port tools.test_windows_update tools.test_internal_memory tools.test_compressed_rollout tools.test_state_audit -q
powershell.exe -NoProfile -ExecutionPolicy Bypass -File hooks/codex-pig-hook.ps1 -SelfTest
py -3 -m PyInstaller --noconfirm pig_pet.spec
py -3 tools/test_windows_runtime.py --exe
py -3 tools/test_state_runtime.py dist/GifPigDesktopPet/pig_pet.exe
py -3 tools/test_appearance_startup_runtime.py --exe dist/GifPigDesktopPet/pig_pet.exe
```

也可运行 `build-release.ps1` 完成 Windows 构建与检查。macOS 构建见 `build-macos.sh` 和 [Mac 发布检查](RELEASE-CHECKLIST-MAC.md)。

Windows 本版标签为 `v1.0.0-windows`，构建 `20261227.8-night-physics-release`。各平台更新器只识别本平台发行。

[Windows 1.0.0 发布说明](RELEASE-NOTES-v1.0.0-windows.md) · [验收报告](https://github.com/Myf-ricey/GooglePiggy_DesktopPet/releases/download/v1.0.0-windows/ACCEPTANCE.md)

## 许可

程序代码采用 [MIT License](LICENSE)。角色与动画素材的使用范围见 [ASSET-NOTICE.md](ASSET-NOTICE.md)。
