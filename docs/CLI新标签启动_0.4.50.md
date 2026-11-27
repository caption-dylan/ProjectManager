# CLI 终端新标签启动（V0.4.50）

## 行为

- Terminal.app：存在窗口时在前置窗口新建标签；没有窗口时通过 `do script` 创建首个窗口。
- iTerm2：存在窗口时在前置窗口创建新标签并向新 Session 写入命令；没有窗口时创建首个窗口并写入命令。
- Ghostty：存在窗口时使用 AppleScript `new tab in front window`；没有窗口时创建首个窗口，然后向新 Terminal 输入命令并按 Enter。
- 各次点击不再主动创建新窗口或独立 Ghostty 进程。
- CLI 命令仍通过 `osascript` 参数传递，不拼接到 AppleScript 源码；Shell 路径及 CLI 命令的安全处理不变。
- 需要 macOS 自动化权限。Ghostty 要求 1.3.0 或更高版本并启用 AppleScript。
- 不涉及 SQLite、设置或项目数据迁移。

## 验证限制

AppleScript 本身及实际窗口/标签行为须在 macOS 终端应用中验证。本次 Linux Swift 测试只验证生成的 AppleScript 结构与行为目标，不能验证系统 Apple Events。
