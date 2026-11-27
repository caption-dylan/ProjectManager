# UI 重构与尺寸约束 · 0.4.13

参考 Unslop by Damir Sokolovsky (@heydamir), CC BY 4.0：https://github.com/heydamir/unslop/blob/main/skills/unslop/SKILL.md 。读取公开指南，应用其设计流程于 SwiftUI；不是在 Mac 上执行 Web 专用技能的渲染脚本。

## 方向

面向管理大量后端项目的开发人员。准确、紧凑、安静；以系统中性背景、原生字体和 SF Symbols 为基础，强调色只用于当前分类与主要操作。核心视觉是可编辑连接参数、分支与真实构建状态，无装饰图片或虚构统计。

## 截图审查与处理

- 原编辑页高度由 Form 理想尺寸决定，主窗口较小时可能超出：在主窗口内容区域读取尺寸，所有自定义 sheet 通过 WorkspaceSheet 设置明确宽高；嵌套 sheet 继承上一级弹窗的内容尺寸。理想尺寸仅作为上限，预留 32pt 宽、48pt 高。macOS 原生外框仍须真机检查。
- 所有资源堆成一个长表单：左侧 172pt 分类导航（基本信息、Git、访问地址、数据库、Jenkins、自定义资源；导入后额外显示覆盖预览），右侧独立滚动区；底部取消与保存固定。导入文本与警告可滚动，原文不持久化。
- 字段标签和输入值难以辨别：文字标签位于输入框上方、原生圆角边框、账号和密码并排，环境与类型并排；URL/JDBC 使用整行，保留明文凭据行为及所有原有字段。资源间 16pt 间距，资源卡 16pt 内边距，边框统一 8pt；添加按钮移至列表上方。
- 识别结果：独立覆盖预览，保留警告、统计和原文，分类切换不丢失 draft；不修改智能识别规则、覆盖语义或 SQLite 结构。已有错误分类不会自动迁移，需重新识别或手动修改。
- 首页：清晰搜索框、项目名称与本地状态分组、详情/编辑的动作图标、保留原有 Grid 与所有构建/CLI 功能。
- 详情、Jenkins 设置、日志：采用相同尺寸限制，配置表单输入框明确边界；错误日志长内容独立滚动。系统 Settings 独立窗口未改变，不是 sheet。

## 九项原则

间距采用 4pt 基准；色彩系统语义色；图标 SF Symbols；文案中文短标签；系统字体、标题适度 semibold；分类布局；可聚焦原生控件和选中状态；不加入无关视觉；不引入额外动画。

## 验证

50 项核心测试（含 3 个尺寸边界用例），7 项打包模拟测试；arm64/x86_64 macOS 目标 Swift frontend parse。HTML 预览是可交互的布局参考，不是实际 App。当前无 macOS SDK，不能验证 SwiftUI 类型检查、原生窗口外框和所有真实控件尺寸。需要在 Mac 上执行 scripts/verify-macos.sh 并测试 720×520、1050×760、全屏、两种外观、长资源列表、嵌套弹窗、导入失败及保存。以前版本预览保留供历史参考。

## SwiftUI Pro + SwiftUI Design Principles + Liquid Glass

参考 Paul Hudson 的 SwiftUI Pro 2.0.0 (`https://github.com/twostraws/SwiftUI-Agent-Skill`)、Arjit Jaiswal 的 SwiftUI Design Principles 1.1.1 (`https://github.com/arjitj2/swiftui-design-principles`) 及 Apple HIG Materials (`https://developer.apple.com/design/human-interface-guidelines/materials`)；阅读公开原始指南后按桌面场景应用，而非安装或执行第三方技能。

新增 `WorkspaceDesign.swift`，统一间距、内容面板、主次操作样式；在 macOS 26 + Xcode 26 SDK 使用 `.glassProminent` / `.glass`，保留 macOS 14/15 原生 bordered 按钮及旧编译器回退。系统 toolbar 使用系统自动样式，不重复叠加玻璃；资源和日志内容保持稳定背景。原生 `DisclosureGroup` 展示资源摘要（首条与空白新建条目默认展开），其余按需展开。导航宽度根据 sheet 大小调整，输入框使用较大原生尺寸，危险操作补充辅助功能名称。保留明确的取消快捷键及固定操作栏。Xcode 文件引用已更新。

验证：50 项核心测试、7 项打包模拟测试；两个架构的 Swift 语法解析与工程 plist lint；浏览器验证编辑预览 24 个分类/尺寸/主题组合和展开、导入、主页/材质开关。HTML 是 CSS 示意，不是 SwiftUI 或真实 Liquid Glass 渲染。macOS SDK 的完整编译、实际窗口尺寸、VoiceOver 与降低透明度仍需 Mac 验收。保留部署目标 14.0 和 Swift 5 语言模式，不进行无关架构迁移。
