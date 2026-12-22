# ProjectManager 性能采样（0.4.66）

## 本次诊断目标

现有 JSONL 已确认主线程存在数百毫秒至数秒的停顿，但 heartbeat 只能记录“停顿发生了”，不能取得停顿发生期间的调用栈。因此不能仅凭 JSONL 断言是 SwiftUI、AppKit、Git 或某个 ObservableObject 导致。

本版本为 Git History、Git Diff、Git Refresh 增加 Points of Interest signpost 区间。可在 Instruments 中将这些区间与主线程采样时间线对齐。

## 采样步骤（必须使用 Release）

1. Xcode 打开 ProjectManager.xcodeproj，选择 ProjectManager scheme 和 Release。
2. Product > Profile（快捷键 Command-I），选择 Time Profiler。
3. 在 Instruments 中确认录制目标为 ProjectManager。
4. 开始录制后，等待应用空闲 5 秒。
5. 按固定顺序复现，每项重复 3 次：
   - 窗口从当前大小双击标题栏最大化，再双击恢复。
   - 从窗口右下角连续拖动调整大小约 10 秒。
   - 在 188 个项目的「全部项目」页面滚动，然后切换到一个项目 Tab，再切回「全部项目」。
   - 打开一个 Git Tab，刷新仓库、选择变更文件、切换历史记录。
6. 每个动作之间等待 3 秒，并在记录中记下动作时间。
7. 停止录制，保存 Instruments trace 文件。

## Instruments 分析

- 在 Call Tree 中启用 Separate by Thread、Invert Call Tree、Hide System Libraries（分析应用代码时）。
- 选择 Main Thread，按 Self Weight 和 Total Weight 排序。
- 检查停顿区间内是否出现 SwiftUI AttributeGraph/Layout、AppKit Window/NSView、Core Animation 提交、同步文件/进程调用或锁等待。
- 展开调用栈，保留从应用自身函数到系统框架的完整路径。
- 在 Points of Interest 中查看 Git Refresh、Git Diff、Git History signpost，与 Time Profiler 的主线程热点对齐。
- 导出或截图：Main Thread Top 20、最重的 3 条完整调用栈、Points of Interest 时间线。

## 同时提供

- 同一轮操作导出的 ProjectManager-performance.jsonl。
- Instruments trace 文件（如果文件较大，至少提供上述调用栈截图）。
- 说明复现时是否连接外接显示器，以及是否开启 ScreenZone 等常驻窗口管理应用。

## 隐私

Time Profiler 采样可能包含项目路径、文件名和函数名。分享前请检查截图及导出内容。性能 JSONL 仅记录仓库目录名和当前选中文件相对路径，不应包含凭据。
