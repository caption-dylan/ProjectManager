# 0.4.14 · 工作台 UI 统一重构

以 0.4.13 为基线，继续使用 Unslop、SwiftUI Pro、SwiftUI Design Principles 和 Apple Liquid Glass 设计原则（公开指南，非安装运行第三方 skill）。

- 首页：固定构建区域为 104pt，标题与底部动作区分别固定 40/30pt。真实仓库行 32pt，间距 8pt，预留两行区域而不生成虚构 Admin API 行。保持 LazyVGrid、自适应列数、单列切换与原有构建/CLI 能力。未绑定任务时用文字和配置入口代替不可用构建按钮；本地目录无效时仅显示状态符号；没有历史时不显示无效日志入口。目录状态以现有数据及 CLILaunchPlan 校验为准。
- 首页空状态：区分首次启动、空目录、搜索无结果、扫描/初始化、初始化失败，明确可执行的下一步，居中占满可用内容区域。已加载项目在后台扫描时仍显示。
- 新增/编辑：继续采用分类导航、可折叠资源、固定操作栏、窗口尺寸约束；减少重复嵌套外框，加入资源分类空状态，保持原有输入字段、导入覆盖语义。
- 详情：测试/生产、仓库及构建历史保留各自入口，资源使用统一内容面板，空分类有简短说明。日志空内容与搜索无结果分开处理。
- Jenkins 配置：缺少服务及额外参数时显示明确说明，Job 和分支参数名称使用上方标签输入框。保留原有认证、参数、超时和任务流程。
- 设置：通用、终端与 CLI、浏览器、Jenkins 分为四个分类，固定尺寸滚动表单。浏览器自定义登录仍是编辑页内联字段；系统确认对话框保持原生。
- 设计：系统语义色、12pt 内容圆角、紧凑卡片；Glass 仅用于原生工具栏和主次动作，不给内容堆叠玻璃；macOS 14/15 使用原生回退。

## 验证

- 完整 Jenkins mock 流程及 Swift 测试：53/53，无失败；新增 3 项测试检查固定构建区域和首页状态逻辑。
- 打包流程模拟：7/7。两个架构 Swift frontend parse、Xcode 工程 plist lint 通过。没有改变数据库结构、构建脚本、智能识别或业务逻辑。
- 独立 HTML 布局示意：19 个页面/状态 × 两种外观 × 三种窗口尺寸，共 114 次浏览器渲染验证，另验证单列和自适应布局等高，未出现 JS 页面异常。示例数据不是实际项目状态。HTML 中的编辑、详情、系统确认及自定义登录示意用于布局参考，不是原生界面或真实业务模拟。
- Linux 环境无 macOS SDK；完整 SwiftUI 类型检查、原生 Liquid Glass、真实窗口尺寸、视觉与 VoiceOver 仍需 Mac 验收。建议运行 scripts/build-app.sh，再核对最小窗口/双列、单列、无项目、目录缺失、零/单/双仓库及所有 sheet。

参考：
- https://github.com/heydamir/unslop/blob/main/skills/unslop/SKILL.md
- https://github.com/twostraws/SwiftUI-Agent-Skill/blob/main/swiftui-pro/references/design.md
- https://github.com/arjitj2/swiftui-design-principles
- https://developer.apple.com/design/human-interface-guidelines/layout
- https://developer.apple.com/design/human-interface-guidelines/materials
