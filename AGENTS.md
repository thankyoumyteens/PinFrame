# PinFrame 本机交付

每次修改 PinFrame 的代码后，在结束前构建最新的 macOS App，并更新 `~/Applications/PinFrame.app`。用户通过 Spotlight（⌘ 空格）搜索「PinFrame」启动该版本。只在 DerivedData 或临时目录中构建不算交付完成。

- 使用 Xcode 的 `PinFrame` scheme 和 Debug 配置。沿用项目的 Bundle ID 和当前可用的本机签名配置，以便系统沿用已有的屏幕录制权限。
- 构建成功后，把产物更新到同一个安装路径。先验证新包再替换旧包，避免把构建失败或签名无效的包放到安装目录。保留现有的本机签名配置和应用数据。
- 用 `-derivedDataPath` 将交付构建放到系统临时目录，避免在仓库或 Xcode 的 DerivedData 中留下被 Spotlight 收录的 App 副本。交付前检查 Spotlight 的「PinFrame」搜索结果，只保留 `~/Applications/PinFrame.app`。确认属于本项目、未运行且已无需保留的 Debug 或临时 App 副本可移入废纸篓。
- 更新后用 Launch Services 注册安装路径，并请求 Spotlight 导入。验证安装包和新构建一致，并确认 Spotlight 搜索结果包含安装路径。检查是否还有从 Xcode 或临时路径运行的旧实例。缺少权限、旧实例仍在运行或当前会话无法验证时，说明具体状态。
- 如果为验证而启动 PinFrame，记录本次启动的实例。测试完成后，在交付前正常退出该实例并确认它已停止。只有能确认由本次验证启动的实例才可以退出。

## DeviceHub

每次使用完 DeviceHub 后立即正常退出应用，避免后台占用内存。
