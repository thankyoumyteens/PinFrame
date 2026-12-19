# PinFrame

PinFrame 是一款菜单栏截图工具，支持 macOS 14 及以上版本。可以截取指定显示器上的区域，把截图复制到剪贴板、保存为 PNG，或贴在其他窗口上方作为参考。

## 使用

| 操作 | 入口 |
| --- | --- |
| 区域截图 | 菜单栏「区域截图」或 `⌃⌥S` |
| 复制整屏 | 菜单栏「复制整屏」或 `⌃⌥⇧S` |
| 保存整屏为 PNG | 菜单栏「保存整屏为 PNG」或 `⌃⌥⇧D` |
| 窗口截图 | 菜单栏「窗口截图」，在系统选择器里选中一个窗口 |
| 截图历史 | 菜单栏「截图历史」，预览、复制、保存或重新贴图 |
| 设置 | 菜单栏「设置」，可自定义快捷键、设置是否捕获鼠标指针，以及新贴图是否默认置顶 |

在「设置 → 通用」开启「登录时启动」，PinFrame 会在登录 macOS 后自动打开。如果系统要求批准，可点击「打开登录项设置」。

在「设置 → 全局快捷键」中，每项功能最多可绑定三个快捷键。打开「添加快捷键」或已有绑定旁的「修改」，先选择修饰键，再按下主键。例如先选「⌘ Command」，再单按 S，即可绑定 ⌘S。也可以选择「不加修饰键」或直接录制整个快捷键。按「取消录制」可取消，用「移除」可删除已有绑定。

首次截图时，按系统提示授予 PinFrame 屏幕录制权限。如果系统要求重新打开应用，退出并重启 PinFrame 后再试。

通过全局快捷键截图时，目标是鼠标所在的显示器。通过菜单栏截图时，目标是菜单栏图标所在的显示器。区域截图会先抓取一帧，再显示静态遮罩。松开鼠标后会保留选区。将鼠标移到选区的边缘或四角时，光标会提示缩放方向，拖动即可调整大小。在「调整选区」模式下，拖动选区内部可移动，在选区外拖动可重新框选。未框选时按 **Return** 选中整屏，按 **Esc** 取消截图。裁切结果保留捕获的像素分辨率，支持 Retina 屏和普通外接显示器。

用贴着选区边缘的工具栏上的「箭头」「文字」和「马赛克」直接在选区内标注。单击放置文字后，按 **Return** 确认输入。标注跟随原画面，调整选区后只会输出新选区内的部分。用 **⌘Z** 撤销最近一次标注。按 **Return** 或点「复制」写入剪贴板，也可「保存 PNG」或「贴图」。窗口截图选好窗口后，也可在截图遮罩上直接标注。

拖动贴图移动位置，用滚轮、触控板滚动或拖动窗口边缘缩放。可在贴图底边或右键菜单切换置顶、调整不透明度或开启鼠标穿透。开启后可从菜单栏选择「关闭贴图鼠标穿透」恢复鼠标操作。

截图在成功复制、保存或贴图后会写入本机历史，最多保留最近 30 张。相同图像会合并成一条，可在历史窗口删除单条记录。

在截图工具栏的「更多操作」或截图历史中点「识别文字」，可以查看并复制 Vision 在本机识别出的文本。截图历史会在预览下方显示识别结果。

保存 PNG 时，对话框默认打开「下载」（`~/Downloads`）。可在「设置 → 保存 → 默认保存位置」中更改文件夹，也可在保存对话框里为当前截图另选目录。

在「设置 → 保存」开启「直接保存 PNG」后，保存整屏、选区或窗口截图时都会跳过对话框。截图会写入默认保存位置，文件名带有日期和时间。

整屏截图完成后，目标显示器右上角会短暂显示通知并播放提示音。在「设置 → 截图与贴图」中可分别关闭通知和声音。

## 全屏游戏

PinFrame 会尝试在游戏所在的空间显示框选遮罩。检测到遮罩无法显示时，会自动复制刚捕获的整屏画面。也可以直接用整屏快捷键抓取并复制一帧。

游戏兼容性需在目标游戏中验证。对同一款游戏分别切换全屏与无边框窗口模式，记录以下结果：

| 检查项 | 要记录的结果 |
| --- | --- |
| 区域截图快捷键 | 是否触发、能否框选、是否发生黑屏或游戏失焦 |
| 整屏复制快捷键 | 是否触发、粘贴出的画面是否正确 |
| 遮罩无法显示 | 是否自动复制整屏 |
| 游戏键位冲突 | 更换为设置中的另一组快捷键后是否恢复 |

## 实现

- ScreenCaptureKit 的 `SCScreenshotManager` 按显示器捕获单帧。
- 单窗口截图使用 ScreenCaptureKit 的系统窗口选择器。
- AppKit 管理菜单栏、截图编辑遮罩、贴图窗口和剪贴板。
- Core Graphics 与 Core Text 负责像素裁切、标注渲染和文字排版。
- `RegisterEventHotKey` 注册系统级快捷键。更换快捷键时发生冲突会在设置中提示。
- SwiftUI 提供设置页。

参考 [ScreenCaptureKit 单帧截图文档](https://developer.apple.com/documentation/ScreenCaptureKit/SCScreenshotManager/captureImage%28contentFilter%3Aconfiguration%3AcompletionHandler%3A%29) 和 [AppKit 全屏空间文档](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct)。

## 本地运行

用 Xcode 打开 `PinFrame.xcodeproj`，选择 PinFrame scheme，按 **⌘R**。应用启动后，在 macOS 菜单栏查找取景框图标。

也可以在项目根目录执行构建。

```sh
xcodebuild -project PinFrame.xcodeproj -scheme PinFrame -configuration Debug -destination 'platform=macOS' -derivedDataPath DerivedData build
```

要让屏幕录制权限在 Debug 重新构建后沿用，可在项目根目录创建本机文件 `DebugSigning.local.xcconfig`，使用钥匙串中已有的 Apple Development 证书和对应的 Team ID。

```xcconfig
CODE_SIGN_STYLE = Manual
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

更换签名后需要重新授予一次屏幕录制权限。后续构建请保持同一个签名团队和 Bundle ID。
