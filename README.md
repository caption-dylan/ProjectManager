## V0.4.66 — 性能采样与 Git 操作 Signpost

- 为 Git Refresh、Git Diff、Git History 增加 Instruments Points of Interest 区间，便于与 Time Profiler 主线程调用栈对齐；原有 JSONL 耗时记录保留。
- 新增 `docs/性能采样_Instruments_0.4.66.md`，规范 Release 下窗口最大化/还原、拖拽调整、188 项目 Dashboard 与 Git 工作流的复现步骤及采样分析方法。
- 当前性能 JSONL 已证明主线程存在明显停顿，但无法提供停顿期间的调用栈；因此本次不对未经证实的 SwiftUI 布局或 ObservableObject 传播链做高风险重构。需要按采样文档取得 Time Profiler trace 后，再依据热点调用栈实施定点治理。

## V0.4.65 — 明确原生窗口缩放尺寸

- macOS 15 及以上使用 SwiftUI 原生 `windowIdealSize(.maximum)` 指定放大目标，窗口缩放、原尺寸恢复和动画继续由系统处理。macOS 14 保留默认原生行为。
- 已在 macOS 26.4 的 0.4.65 (69) Debug 应用中实际验证：较小窗口双击放大，再次双击恢复到原尺寸；原生构建通过。macOS 14 的默认行为未实机验证。

## V0.4.64 — 恢复系统原生双击缩放

- 移除自定义标题栏双击拦截、窗口尺寸恢复算法和缩放动画，完全由 macOS 原生窗口行为处理，并遵循系统双击标题栏设置。

## V0.4.63 — 修复 macOS CGRect 编译错误

- 窗口尺寸计算及对应测试显式导入 CoreGraphics；Linux 使用 Foundation 几何类型，避免仅依赖 Foundation 在 macOS 中暴露的部分几何 API。
- 窗口恢复算法及 UI 行为保持 V0.4.62，不修改数据库。原生验证脚本增加 macOS SDK 下的独立几何源码类型检查。
- Linux 测试不能替代 macOS SDK 的原生编译验证。

## V0.4.62 — 主窗口双击放大与恢复

- 主窗口标题栏空白区域双击时保存实际窗口位置及大小，再次双击恢复。使用当前屏幕可见区域，不进入全屏；系统已放大而无记录时恢复为适合屏幕的居中默认大小。
- 手动调整窗口后，以新尺寸作为下一次恢复点；更换显示器时将恢复位置限制在当前屏幕范围内。
- 不拦截标题栏控制按钮、内容区域、弹窗、全屏窗口；尊重系统明确设置的最小化/不执行操作。无数据库迁移。
- 几何计算可在 Linux 测试；macOS 标题栏事件传递及实际窗口恢复需要真机验收。

## V0.4.61 — 系统设置及项目详情移除重复分类大标题

- 左侧保留通用、终端与 CLI、浏览器、Jenkins、NiceDB 分类菜单；右侧直接展示对应表单，移除重复的大标题及其分隔线。
- 查看项目弹窗左侧保留测试环境、生产环境、代码仓库、构建历史，右侧直接展示对应资源或记录，不再重复显示分类大标题。保留项目名称、资源分组及空状态。
- 保留表单内小分组标题、自动保存提示、右上角关闭与 Esc 行为。不修改设置数据、业务逻辑或数据库结构。
- macOS 原生布局需真机验证。

## V0.4.60 — 刷新时终端与导入按钮保持稳定

- 移除终端、T、M 按钮与全局扫描状态的联动禁用；保留实际目录、仓库状态及启动时的路径校验。刷新过程中使用当前项目快照，扫描发现目录实际变化后正常更新。
- 导入按钮不再随普通刷新禁用；仅在读取文件、预览窗口打开或数据库未初始化时禁用。扫描与导入由 ProjectStore actor 串行处理，提交仍重新验证匹配结果。
- 项目列表、当前详情、根目录及扫描候选仅在值变化时发布，避免无变化刷新产生额外视图更新。刷新按钮仍禁止重复扫描，底部扫描进度正常显示。
- 不修改 CLI 命令、Git 分支操作、Jenkins 或数据库结构。macOS 原生视觉效果需真机确认。

## V0.4.59 — 未匹配项目手动绑定导入

- 导入预览未匹配的项目默认新增，可通过「手动绑定」选择已有项目（显示名称及本地文件夹名），也可更换或恢复新增。自动匹配项目保持原规则。
- 手动绑定后实时更新覆盖目标及计数，禁止重复占用同一目标；确认时在同一事务重新验证自动匹配和手动选择。项目 ID、本地目录、绑定路径、构建历史及其他环境保留，按导入范围覆盖配置。
- 不新增远程操作、不修改 Git remote、不改变 JSON v1 或数据库结构。详见 `docs/配置导入手动绑定_0.4.59.md`。

## V0.4.58 — 扫描本地 Git origin，导入避免重复项目

- 原两级扫描及仓库类型规则保持不变；选定 API/Admin API 仓库时读取本地 Git 配置中的 `remote.origin.url`，仅补齐空白 Git 地址，已有地址优先。支持 `.git` 目录及 worktree 的 `.git` 指针文件。
- 导入预览及事务确认对旧版已扫描但地址为空的仓库实时读取 origin，无需先刷新；匹配仍为去除首尾空白后的精确地址，冲突拒绝。不访问网络、不修改 Git 配置、不导出本地路径。
- 缺少 origin、无效仓库、本地路径类型 origin、未选定的冲突仓库不猜测；既有重复项目不自动合并。无数据库迁移。

## V0.4.57 — 按 Git 地址导入覆盖配置

- 首页导出旁新增导入入口，兼容 V1 JSON 单/多项目导出文件，预览新增/覆盖清单后确认；Git 地址匹配不依赖项目名称，任意一个仓库远程地址相同即命中。冲突拒绝整批；无 Git 地址的项目新增并明确提示不能去重。
- ALL/TEST/PROD 按文件范围替换配置（空列表清空），共用名称、备注及远程 Git 地址更新，另一环境保留。保留本机路径、项目 ID、下架状态、构建历史及全局设置。Jenkins Job 参数、分支、超时完整覆盖，不查询远程状态。
- 全文件事务、提交前重新核对匹配，失败回滚；不扫描/Clone/触发构建。导出格式保持 v1，无数据库迁移。详见 `docs/配置导入_0.4.57.md`。macOS 原生 UI 仍须真机验收。

## V0.4.56 — 弹窗统一关闭入口及 Esc

- 编辑项目、系统设置、项目详情、Jenkins 构建配置、构建详情（包含记录准备中）、识别示例统一右上角 ×；移除编辑器及设置底部关闭按钮，保留保存区。
- 共享 `WorkspaceCloseButton` 使用中性图标样式和原生 `.cancelAction`（Esc）；示例浮层打开时禁用父编辑器关闭动作，避免一次 Esc 关闭两层。项目编辑及 Jenkins 配置保存期间禁止关闭；只查询 Jenkins 时仍可关闭。
- 构建日志窗口关闭不停止远程构建或本地监控。系统 Alert、危险确认、文件面板、Toast 保留各自原生或原有行为；不安装全局键盘监听。不涉及数据库迁移。macOS 原生键盘事件及嵌套弹窗仍须真机验收。

## V0.4.55 — 配置导出与中性按钮美化

- 首页工具栏导出所有项目，项目卡片与详情页导出单项目。支持全部、测试、生产三个范围，导出已保存的结构化 JSON（v1）；全项目包含已下架项目。Git 远程地址及项目名称、备注为共用配置；Jenkins 仅随测试/全部导出。
- 采用字段白名单，不导出本地项目目录、自动扫描路径、Git 手动绑定、本地 CLI/脚本配置、构建日志及内部 ID。自定义资源正文、备注和远程地址原样保留，不做任意文本路径脱敏。含明文凭据，保存前提示，文件以 0600 权限原子替换。本次仅实现导出，尚无该 JSON 的自动导入入口。
- 普通/主要按钮使用自适应中性背景、细描边、固定尺寸；危险操作使用红色文字和图标、淡色背景或悬停高亮。去掉大面积蓝色/红色主按钮，保留原生确认弹窗、键盘快捷键、侧栏选中与构建状态颜色。
- 无数据库迁移；macOS 原生 UI 及保存面板仍须真机验收。见 `docs/配置导出与按钮样式_0.4.55.md`。

## V0.4.54 — Jenkins 队列地址兼容与日志布局修复

- 接受 Jenkins 返回的规范队列地址、相对路径及可核实的代理地址；代理地址只提取队列 ID，在配置的 Jenkins 上核实 Job/queueId，不访问返回的其他域名。
- 200/201/202/204/302/303 无有效队列标识时保持状态未知，不自动重发构建。已有 UNKNOWN 且无远程标识的活动记录可手动填写已确认的构建编号，验证原服务/Job 后关联并恢复日志监控；拒绝重复关联。手动关联需核实本次提交的任务编号。
- 日志弹窗错误文本按内容高度排列（最多三行，完整内容悬停查看），顶部工具栏、底部操作区固定高度，日志区填充剩余空间。无需 SQLite 迁移。
- macOS 原生窗口效果及用户实际 Jenkins 的响应仍须真机验证。

## V0.4.53 — Git 仓库手动绑定本地目录

- 编辑项目 → Git 仓库：API、Admin API 分别选择、更换或解除本地绑定，使用原生目录选择器；支持不同名称及扫描根目录外的 Git 工作区。
- 手动绑定优先于自动扫描，首页终端/T/M 和仓库详情使用绑定路径；目录缺失时保留原绑定、禁用打开和自动 Clone，不回退到其他仓库。解除绑定后恢复扫描。快速识别保留手动路径。
- SQLite v3 → v4 增加 `project_repository.manual_path`，默认空，保留现有自动扫描路径和其他数据。Git 配置独立保存或全量保存生效。
- 不移动目录、不修改 Git remote、不强制匹配 URL 或名称；分支操作沿用本地 Git 配置。全局自动扫描的项目发现规则不变，不自动合并其他项目。macOS 原生 UI 待验证。

## V0.4.52 — 提交状态详情与弹窗内保存失败提示

- 构建忙碌与详情使用相同的远程身份（服务根地址 + Job），旧绑定和跨项目的同一远程任务不再隐藏日志；提交准备期间也可点击状态和详情图标，记录出现后直接展示对应日志。
- 提交超时只将尚未取得队列/构建号的记录标记 UNKNOWN（默认 290 秒，按配置的请求/连接超时计算，最少 120 秒），不自动重试、不判定远程停止。可在本地监控运行时确认解除锁定；先停止本地监听、隔离迟到事件，再释放锁。没有远程标识时停止远程任务/恢复监控不可用，须先核实 Jenkins。
- 编辑项目全量/覆盖保存与 Jenkins Job 保存错误直接在当前 Sheet 的右上角 Toast 显示，5 秒自动关闭，保留草稿；配置已写入但后续刷新失败单独提示，避免误认未保存。主页 Alert 不在编辑/配置 Sheet 后弹出。无需数据库迁移。
- Linux 只验证核心、模拟协议、静态界面和语法；macOS 原生编译、点击和层级仍待验证。

## V0.4.51 — 普通终端入口及 Jenkins 异常解锁

- 当前位置仅执行 cd，不启动默认 CLI；T/M 保持 checkout + pull 成功后启动 CLI。
- Jenkins 服务、Job 保存不再依赖活动构建状态；仅本地校验及事务写入，保留历史与远程任务身份。删除项目仍保留活动构建保护。
- 恢复监控及停止按历史记录原服务/Job/队列或构建号定位；已退役 Job 可使用仍配置的原服务，移除原服务后须重新添加原地址，禁止把旧任务发往新服务。
- 已知队列返回其他 origin 的构建 URL 时，不请求该 URL；仅在路径匹配且配置地址的构建 API 确认 queueId 一致后继续。首次提交 Location 不可信仍拒绝。
- 构建日志新增解除本地锁定，需确认且本地监控已停止；保留 UNKNOWN 和历史，不宣称远程停止，不自动重新提交。无 SQLite 迁移。

## V0.4.50 — 终端复用当前窗口新标签

- 点击项目终端入口时，Terminal、iTerm2、Ghostty 在已有前置窗口中打开新标签；没有现有窗口时才创建首个窗口。Ghostty 改用 AppleScript 新标签 API，不再 `open -n` 启动独立实例。
- 命令仍通过 osascript argv 传递，保留项目目录、分支 checkout/pull、CLI 选择和安全处理。Ghostty 需 1.3.0+ 并允许 AppleScript 自动化；三种终端均需 macOS 自动化授权。
- 无 SQLite 迁移。Linux 静态测试不替代 macOS AppleScript/Apple Events 实际验收。
- 详见 `docs/CLI新标签启动_0.4.50.md`。

## V0.4.49 — 从实际识别规则反推示例

- 仍使用编辑器右上角唯一识别示例 Popover，新增 Git 分类和输入格式选择，六类共 26 个独立模板，支持复制单个模板。规则页列出真实标题、别名、环境优先级、推断条件及限制，标明仅分类识别适用的格式。
- 依据当前 ImportParser 的 lexer、header、field、flush 等分支及现有回归用例整理；模板由真实解析器进行测试，检查资源类型/数量和关键字段，不修改识别算法或数据库。规则说明为源码人工归纳，不是自动生成的完整语法规范。
- 详见 docs/快速识别规则参考_0.4.49.md；实际 macOS Popover 布局和原生类型检查待真机验证。

## V0.4.48 — 统一快速识别示例说明

- 编辑项目窗口右上角新增唯一「识别示例」入口，使用原生 Popover，不占表单及固定操作栏高度。根据当前分类默认选择数据库、Jenkins、XXL-Job、访问地址或全量识别示例，可自由切换。
- 示例含 MySQL 多库标签/非标准端口、Redis DB Index、MongoDB authSource、ClickHouse JDBC、Jenkins Job 可选分支、网页凭据及测试/生产标题；全量示例额外含两种 Git 仓库。所有地址和密码均为演示值。
- 支持选中文本和一键复制当前模板，不直接填充草稿、不触发识别或保存。保留预览、分类保存和全量覆盖确认规则。示例与解析回归测试共用数据；无需数据库迁移，macOS Popover 效果待真机验证。

## V0.4.47 — 首页搜索框尺寸固定

- 搜索框固定为 200 × 32 pt，使用水平内边距，不再因清除按钮出现而增高。清除按钮预留固定 28 × 28 pt 空间，空输入时不显示、不接收点击及辅助功能焦点。
- 保留实时项目筛选、清空搜索、原有颜色及两秒图标提示；搜索框周边操作和内容布局不变。无需数据库迁移。实际 macOS 尺寸及焦点效果待真机验证。

## V0.4.46 — 编辑项目固定操作栏

- 移除右侧重复分类标题；各资源分类的添加、快速识别与独立保存共用滚动区外的固定工具栏，保存靠右。基本信息和 Git 仅显示保存，整体快速识别的「识别并预览」也固定在顶部；覆盖预览沿用底部确认覆盖并保存。
- 右侧工具栏与滚动内容统一使用系统窗口背景色，保留分隔线、原有主/次操作样式、资源空状态及内部表单标签。未保存基本信息或全量识别待确认时仍显示必要提示。
- 保留分类事务、独立保存防闪烁、五秒 Toast、左侧菜单顺序和底部全量保存。无需数据库迁移。实际布局需 macOS 真机验证。

## V0.4.45 — 编辑项目菜单排序

- 左侧菜单按基本信息、Git 仓库、数据库、Jenkins、XXL-Job、访问地址、自定义资源、快速识别排列。识别后仍在末尾按需显示覆盖预览。
- 仅调整菜单顺序，保留默认基本信息页、分类保存、资源计数、项目详情排序和现有业务逻辑；无需数据库迁移。

## V0.4.44 — 独立保存不切换整个表单的禁用状态

- 分类保存锁及五秒 Toast 移至独立引用状态，仅保存/关闭按钮、实际目录字段和 Toast 子视图订阅，不再在分类保存时禁用整张表单。保留全量保存锁、原有分类事务及关闭后刷新首页的机制。
- 分类保存使用点击时的快照，保存期间仍可编辑其他内容；后续修改不会被本次回写覆盖，需要再次保存。Jenkins 只清理已提交且未修改的待导入 Job，新建或修改的待导入 Job 保留。新增项目的实际目录字段在首次保存期间仍锁定，保存成功后沿用已提交目录和项目 ID。
- 关闭与保存操作仍有互斥保护，Sheet 使用固定的交互关闭策略（通过关闭按钮或 Esc 关闭）；底部关闭文案固定，不因首次分类保存重新布局。原生按钮自身的状态变化和已保存 Jenkins 临时 Job 消失属于预期局部变化。
- 无 SQLite 迁移。静态检查和 Linux 核心测试不能证明 macOS 实际闪烁完全消失，仍需真机确认。

## V0.4.43 — 首页项目卡片悬停（方案 06 + 轻量 Liquid Glass 光感）

- 首页项目卡片使用独立悬停修饰器：背景轻微提亮、浅蓝边框、8 pt 柔和阴影、5%～8% 径向鼠标光感。进入 0.18 秒、离开 0.20 秒；鼠标移动直接更新光感，不对项目内容做位置动画。卡片不缩放、不移动、不改变高度、内边距及网格间距。
- 下架项目保持 1.5 pt 红色边框，悬停使用红色调而非蓝色。操作按钮轻微强调，保留禁用状态、构建状态颜色及原有 2 秒 tooltip。只影响首页卡片；详情/编辑等资源表面不变。
- 使用本地 SwiftUI 状态与原生径向渐变模拟轻量玻璃光感，兼容 macOS 14+，并非强制整卡 Liquid Glass 材质。支持减少动态效果（静态光感、无过渡）及减少透明度（关闭跟随光感），退出/失焦清除悬停状态。视觉层不拦截鼠标事件。
- 无业务规则及数据库变化；Linux 语法及静态检查不替代 macOS SwiftUI 原生编译与实际鼠标交互验证。

## V0.4.42 — 独立保存时保持编辑器稳定

- 分类保存仍立即提交 SQLite；不再在打开编辑器时重载首页项目、Jenkins 绑定和构建记录。关闭编辑器后合并刷新。Git/新项目仍按原规则扫描及启动拉取，但扫描快照延迟发布；拉取导致的全量刷新同样延后。
- 编辑器使用稳定的会话和本地草稿，不直接订阅首页全局状态；保存不替换草稿、菜单或滚动视图标识，减少无意义赋值。底部进度区域固定，分类保存不插入进度控件，关闭布局动画；保存期间仍锁定编辑和关闭以保证写入一致性。Toast 仍为 5 秒浮层。
- 保留保存全部、分类事务隔离、失败提示、已保存新项目 ID 及所有既有业务规则。无需 SQLite 迁移。原生界面抖动是否消失需 macOS 真机确认。

## V0.4.41 — 数据库环境名称联动与完整 IPv4 识别

- 数据库编辑中的环境 Picker 立即更新当前连接名称：TEST 添加末尾 `-test`，PROD 删除末尾 `-test`（大小写不敏感，消除重复后缀）。保留自定义名称主体；名称为空且已有项目名时按项目名和数据库类型生成。其他连接字段、真实库名、凭据不变，仅保存数据库或保存全部后持久化。打开编辑器时不自动重命名已有连接。
- 快速识别在标题、列表序号处理前保护完整四段 IPv4。数据库分类识别与显式数据库标题支持裸 IPv4，未提供端口时使用数据库类型的常用端口并提示核对；也支持独立端口字段。已有地址后的裸 IP 形密码继续作为凭据。未标记类型的全量裸 IP 不猜测用途。旧版本在 Linux 上未复现带端口地址的截断，当前防御调整仍需 macOS 验证。已保存的错误地址不会自动猜测修复。
- NiceDB 同步保持 development/production、TLS disable 与 conflict skip。无需数据库迁移。

## V0.4.40 — NiceDB 环境与 TLS 同步规则

- 单条、批量同步共用规则：TEST → development（开发环境），PROD → production（生产环境），不再生成 staging。MySQL、Redis、MongoDB、ClickHouse 均明确发送 tls=disable（不使用 TLS），不自动改端口；ClickHouse 原配置为 HTTPS 时提示核对。关闭 TLS 后应仅在可信网络中使用，要求 TLS 的服务可能无法连接。
- 保留 conflict skip：已有 NiceDB 连接（包括此前同步的 staging/TLS 配置）不会被覆盖；如需修改，请在 NiceDB 中编辑。ProjectManager 原始连接、凭据传输及 SQLite 结构不变。

## V0.4.39 — 数据库快速识别保留完整 IPv4

- 全量与数据库分类快速识别共用原文四段数字主机提取规则，保留全部数字和点，URLComponents 继续解析端口、路径和 URI 凭据；ClickHouse 重复地址判断同样使用原文数字主机。普通域名、IPv6、非标准端口及中文库名标签沿用原规则。不进行网络测试或额外 IP 有效性判断。
- 数据库分类预览单独显示完整主机及端口，允许选择文本并垂直扩展。已保存的错误地址不会自动猜测修改，请手动更正后保存数据库分类。
- 原版在 Linux 未复现用户反馈的截断；本次针对性防御处理及回归测试不代表已经复现或验证 macOS 的实际问题。无需数据库迁移。

## V0.4.38 — 项目编辑按菜单独立保存

- 基本信息、Git 仓库、访问地址、XXL-Job、数据库、Jenkins、自定义资源在右侧顶部各自提供「保存当前分类」入口。保存不关闭编辑窗口，其他分类的未保存草稿保留；成功或失败使用 5 秒 Toast，原有底部「保存全部」继续可用。
- SQLite 按分类独立校验并在单一事务写入，仅当前分类的表或共享表中的对应类型行会更新。访问地址与 XXL-Job 删除互不影响；Jenkins 活动构建保护保留，其他分类不会被未保存的 Jenkins 配置阻塞。仅保存 Git 时可能按原选项拉取仓库；不额外触发远端数据库操作。
- 新项目先保存基本信息取得项目 ID，再保存其他分类；关闭不会撤销已成功保存的分类。全量快速识别与覆盖预览仍须确认覆盖并保存，不提供单独保存以避免绕过覆盖确认。分类内的快速识别追加结果随当前分类保存。
- 无 SQLite 迁移；macOS 原生 SwiftUI 编译与实际操作需真机验证。

## V0.4.37 — 隐藏未配置的项目详情资源区块

- 测试和生产环境仅展示已配置的资源。Jenkins 服务仅在测试环境且存在服务时显示；XXL-Job、数据库、访问地址、自定义资源分别按当前环境筛选，空区块连同标题及操作按钮全部隐藏。
- 所有资源为空时仅保留环境标题，不新增空状态卡片。项目编辑、代码仓库及构建历史的空状态不变；仍可在编辑项目中添加资源。
- 保留资源顺序、打开/登录、复制、Jenkins 配置、NiceDB 同步及 5 秒 Toast。无 SQLite 迁移；macOS 原生界面仍需验收。

## V0.4.36 — 项目详情独立 XXL-Job 区块

- 测试环境顺序：Jenkins 服务、XXL-Job、数据库连接、访问地址、自定义资源；生产环境不显示 Jenkins，其他顺序一致。
- 按环境和 `Endpoint.isXXLJob` 分类，两类区块互斥，空状态分别展示；共用原有打开、登录、账号/密码/地址复制及 5 秒 Toast 回调。无数据库迁移，编辑项目及导入不变。
- 将资源区块与资源行拆成独立 View 函数，减少详情主 ViewBuilder 负担。macOS 原生界面仍需真机验证。

## V0.4.35 — NiceDB 同步与登录失败 Toast

- 项目详情右上角共用非模态 Toast 浮层，不参与列表布局，不占高度、不改变滚动位置；支持浅色/暗色与手动关闭。
- NiceDB 批量、单条同步的成功、警告及失败均经当前详情的回调展示，保留计数和脱敏原因。登录失败及打开回退失败使用同一浮层，登录成功仍不提示。
- 每条消息独立 ID，显示后 5 秒自动关闭；新消息替换旧消息并重新计时，过期计时任务不清除新消息。关闭详情后不在其他项目显示旧结果；切换环境不影响当前浮层。
- 保留同步互斥、重复跳过、密码 STDIN、登录旧请求过滤和其他错误处理。无数据库迁移。原生 macOS UI 与计时交互需真机验证。

## V0.4.34 — NiceDB CLI 一键同步

- 项目详情 → 测试/生产环境 → 数据库连接，新增「一键同步到 NiceDB」；每条资源也有独立同步入口。只同步已保存的当前环境配置，不修改 ProjectManager 项目。
- 系统设置 → NiceDB：自动发现 CLI 或手动选择可执行文件，检测 `version --json` 的协议版本 1。无须启动 Shell；密码仅通过 JSON STDIN 发送，不生成明文临时文件，不记录原始输出。
- 新连接导入项目同名根分组，测试映射为 staging，生产映射为 production；MySQL、Redis、MongoDB、ClickHouse 支持。多个库名拆分为多个连接，Redis DB Index 和 MongoDB authSource 保留；ClickHouse JDBC 扩展参数不直接导入，会提示核对。TLS 默认保持 NiceDB 的 verify，仅明确配置 ClickHouse HTTP 时映射 disable。
- 默认 `--conflict skip`，重复时保留 NiceDB 原名称、环境、密码和分组，不更新或移动既有连接（含跨项目/跨环境重复端点）；不自动关闭 GUI、不测试远程数据库、不删除连接、不修改 NiceDB SQLite 或 Keychain。NiceDB CLI 执行期间全局禁止重复导入。
- 读取退出码及 JSON envelope，展示新增/更新/跳过/失败计数；GUI 占用时提示 Command+Q，部分失败保留成功项，恢复异常停止重试。提示为数据库区域页内消息。无新增数据库迁移，仅用已有 app_settings 保存可选 CLI 路径。
- 实际 NiceDB Fork 及 macOS 原生编译须在本机验证；Linux 专项测试使用模拟 CLI，不宣称实际 Keychain 写入已验证。

## V0.4.33 — 全局设置使用主窗口内 Sheet

- 右上角齿轮不再使用 SettingsLink，取消独立 Settings Scene，统一从当前 Dashboard 呈现 WorkspaceSheet（最大 760 × 580 pt，随父窗口缩小）。
- 应用菜单「设置…」与 Command+, 通过当前窗口的 FocusedValue 路由至同一弹窗；其他弹窗已打开时不叠加全局设置。
- 保留通用、终端与 CLI、浏览器、Jenkins 四个分类及即时保存逻辑。固定标题和底部关闭栏，表单独立滚动，Esc 关闭；设置操作错误在当前 Sheet 内显示。
- 系统目录/文件选择器、外部 macOS 自动化设置入口保持原行为。无数据库迁移，无浏览器或构建业务逻辑变化。
- Linux 语法检查不能代替 macOS 原生 SwiftUI 编译与实际弹窗验证。

## V0.4.32 — 修复浏览器诊断空脚本读取及 EOF 错误提示，优化 AppIcon 留白

- 浏览器测试和仅打开模式不再生成/读取空的登录脚本；Chrome/Safari 仅在登录模式读取 UTF-8 凭据脚本。浏览器测试直接执行无凭据的 `1+1`，短暂加载失败可重试。
- `-39` 为 EOF 读取异常，不等同于自动化授权失败；区分本地脚本读取、浏览器检测、登录执行及结果验证阶段，仍然不显示原始含凭据输出。
- 所有自动登录类型延迟提交以减少页面跳转中断 Apple Event 返回的可能，并在同一文档内防止重复提交。原有同源限制及人工验证码处理不变。
- AppIcon 保留原设计，清理外围残留像素，主体宽度由约 87% 增至约 94%，重新生成 10 个透明 PNG 尺寸。
- 保留页内错误提示、Release 优化和 SQLite 结构。本地测试不代表 macOS 原生 AppleScript 或真实浏览器验收。

## V0.4.31 — 自动登录失败改为非阻塞的页内提示

- Jenkins、若依、ThinkPHP、XXL-Job 及自定义自动登录失败均通过独立回调显示在当前项目详情顶部，不写入全局弹窗错误状态。
- 页内提示保留脱敏原因，可复制、可关闭；不自动消失，以便用户从浏览器切回后查看。再次登录清除旧提示，过期回调不覆盖新提示。
- 普通打开、系统设置的浏览器诊断以及其他业务错误处理不变；无凭据时的登录打开回退也使用页内回调。无需数据库迁移。
- 原生 macOS 界面和浏览器自动登录仍需真机验收。

## V0.4.30 — 修复 Editor.swift 快速识别预览类型检查超时

- 实际 Xcode 日志定位到 `Editor.swift:447:14` 的 `webImportPreview`。BuildUI.swift 两种架构编译已通过，保留 V0.4.29 的 SIL 修复。
- 将预览拆成独立列表、条目、警告和确认按钮函数，账号摘要与 Job 分支摘要在 ViewBuilder 外进行显式 String 计算。保留原有预览、合并及确认语义。
- 不改变数据库、图标或 Release 优化设置。Linux 语法解析不等于 macOS SwiftUI 类型检查，仍需 Mac 构建验证。

## V0.4.29 — 修复 Swift 6.2.3 Release 编译器 SIL 反序列化崩溃

- 实际 Xcode 日志定位到 `PerformanceSILLinker` 读取 `PMCore.BuildLogViewport.origin` 时找不到 `CoreFoundation.CGSize.width`，不是普通 SwiftUI 类型检查错误。
- PMCore 滚动算法改为纯 Double 参数和返回值；CGPoint/CGSize/CGFloat 转换仅留在 AppKit UI 层，移除已定位的跨模块 SDK 几何属性访问路径。
- 保留横向位置、仅纵向自动跟随、内容缩小时边界限制及 V0.4.28 AppIcon。无需数据库迁移。
- 构建脚本失败摘要补充 SIL 崩溃诊断。首次更新建议清理项目 DerivedData 后重新构建 Release。未在真实 macOS SDK 验证，不保证工具链其他问题不存在。

## V0.4.27 — Jenkins 配置使用项目内弹窗

- 首页卡片的配置按钮由 Dashboard 持有弹窗状态，项目详情由 ProjectDetail 持有弹窗状态；不再从懒加载卡片内部呈现配置。
- 两个入口复用 JobConfigurationSheet，沿用 WorkspaceSheet 尺寸约束、原生 Sheet 和固定操作栏，显示当前项目名称。
- 不修改构建参数、保存逻辑或数据库结构。

## V0.4.26 — 资源操作与分类快速识别

- 编辑项目：访问地址、XXL-Job、数据库、Jenkins 服务、自定义资源均在折叠条目标题行提供删除图标，删除只修改草稿，保存后生效。
- 四类资源各自提供快速识别、预览及确认入口，访问地址、XXL-Job、数据库追加到现有配置；其他分类不受影响。数据库保留默认类型、命名规则和 JDBC 参数。
- Jenkins 独立识别服务、Job 与分支；同根地址保留原服务配置并合并 Job，导入的 Job 可能更新对应仓库现有绑定。重复待保存的不同同类型 Job 不自动替换，显示警告。已保存的其他 Job 不受影响。
- 全局快速识别仍维持原有覆盖语义。无需 SQLite 迁移。
- Linux 回归测试 94 项通过（含本地 Jenkins 模拟服务），打包模拟 7 项、浏览器 JS 模拟 10 项通过；arm64/x86_64 Swift 语法检查和 Xcode 工程格式检查通过。macOS 原生编译和 UI 实测未执行。

## V0.4.8 — 修复 Mac 实际编译日志中的 CLIOpenButton 类型检查超时

- 用户提供的 Xcode Release 日志在 `CLILaunch.swift:109:25` 报错：`the compiler is unable to type-check this expression in reasonable time`；`App.swift` 已完成编译。
- 拆分 `CLIOpenButton` 的目录检查、分支按钮可用性、图标名称及按钮子视图，移除复杂 `ForEach`、三元表达式和 `.disabled` 组合表达式；保持三个图标及原有行为。
- macOS Swift Package 直接使用 SDK SQLite，取消仅在 macOS 上不必要的 pkg-config 查询；Linux 保留原配置。
- Release 脚本显式选择通用 macOS destination，保留项目原有架构配置和失败日志。
- 此修复不修改数据库及 Jenkins 业务逻辑。Linux 核心回归和两种目标的语法解析不等于 SwiftUI 的 macOS 完整编译；需要再次在 Mac 运行 `bash scripts/build-app.sh`。

# ProjectManager — V1.3 需求开发源码 0.4.7

基于 0.1.0 继续开发。`docs/ProjectManager_开发需求_V1.3.md` 保持不变，是全部 74 项已确认规则的需求基线。本次已新增 Jenkins 构建和浏览器自动登录的源码实现，仍不是已经完成真实 macOS 验收的正式发行版。

## 在 Mac 上运行

macOS 14+，开发编译需要 Xcode 15+ / Swift 5.9+。解压后进入本目录：

```bash
open ProjectManager.xcodeproj
```

选择 ProjectManager scheme 和 My Mac，按 ⌘R；Xcode 工程的 Bundle JenkinsHelper 构建阶段会单独编译 Swift 辅助程序并复制到 App 的 Contents/Helpers。该构建阶段已通过工程格式检查，尚未在真实 Xcode 验证。若出现签名提示，选择本地签名。

```bash
swift test
bash scripts/build-app.sh
```

App 预期路径 `DerivedData/Build/Products/Release/ProjectManager.app`。运行安装后的 App 不需要 jq、python3、Homebrew 或 Xcode；构建任务调用随 App 打包的 Swift Helper 和系统 curl。`python3 scripts/test-jenkins-mock.py` 仅是开发阶段的可选本地模拟测试工具，Python 不是软件运行依赖。

## 使用流程

1. 在系统设置选择一个项目根目录，或先创建仅配置项目。启动自动扫描和手动刷新；源码保留在原目录。
2. 新增/编辑项目，粘贴文本解析或通过表单录入，保存前核对。Jenkins 服务根 URL 与 View URL 分开，允许明确配置 HTTP / Basic 或 Form。
3. 首页项目卡片或测试环境中的构建配置齿轮进入 Job 设置。选择 API 或 Admin API，获取 Job 列表，核对自动匹配或手填完整 Job Name；读取参数定义、设置分支参数名（如 BRANCH）、填写其他参数并保存。启用分支参数时默认 test，可临时修改；不需要分支的 Job 可关闭该选项，其他参数仍然有效。
4. 独立构建或全部构建（并行），日志按钮查看本次真实事件。历史页仅记录本 App 提交任务。停止按钮向 Jenkins 发送 REST 请求；退出 App 只结束本地监控，启动恢复已知远程身份。
5. 浏览器默认设置 Chrome / Safari；每个资源可以单独覆盖。Chrome 菜单 View > Developer > Allow JavaScript from Apple Events；Safari 开发菜单中启用 Allow JavaScript from Apple Events（不同版本菜单名称可能变化）。macOS 系统设置 → 隐私与安全性 → 自动化，允许 App 控制浏览器。点击登录打开新标签页；若默认规则不匹配，编辑登录路径和 CSS 选择器。遇验证码、权限错误或无法确认登录时，保留网页并手动处理。真实项目页面和权限尚未联调。

## 本轮新增的文件与模块

- `Sources/PMCore/Jenkins.swift`：Swift 原生 JenkinsClient、curl 调用、Basic/Form、CSRF/Cookie、Job 发现、参数定义、队列/日志/结果查询及停止，命令行协议。
- `Sources/JenkinsHelper/main.swift`：独立 Swift CLI 入口；`Sources/PMCore/Resources/jenkins-build.sh` 是无 jq/python3 依赖的 Bash 入口，调用辅助程序（不能只复制脚本单独运行）。
- `Sources/PMCore/JenkinsProcess.swift`：Process 参数数组、stdout JSON Lines 跨块解码、stderr 排空、停止本地监控。
- `Sources/PMCore/ProjectStore.swift`：Job/参数绑定、原子防重、状态、日志偏移、恢复修复、历史清理、登录配置及通知标记，继续使用原 13 张表。
- `Sources/PMCore/BrowserLoginPlan.swift`：四种框架的初始表单选择器、自定义覆盖、同来源校验及安全 JSON 编码。
- `Sources/ProjectManagerApp/BrowserLogin.swift`：Chrome/Safari AppleScript 驱动，凭据脚本经私有临时文件传递，不在 URL 中携带密码。
- `Sources/ProjectManagerApp/BuildUI.swift`：首页/详情独立与并行构建、Job/参数设置、日志窗口、停止/恢复及通知。
- `scripts/bundle-helper.sh`：Xcode 构建阶段；`scripts/test-jenkins-mock.py`：开发阶段本地模拟测试。
- `docs/Unslop_源码审查.md`：按公开 Unslop 规范执行的源码级审查及真实截图待验收清单。

## Shell 命令示例（开发机单独调试）

```bash
swift build --product JenkinsHelper
export PM_JENKINS_HELPER="$(swift build --show-bin-path)/JenkinsHelper"
JENKINS_PASSWORD='your-password' bash Sources/PMCore/Resources/jenkins-build.sh \
  --url 'http://jenkins.example.com:8082' --user 'admin' \
  --auth-mode basic --allow-http --check-login
```

执行构建：去掉 `--check-login`，增加 `--job 'folder/project-api' --param 'BRANCH=test' --output-mode jsonl`。旧版脚本仅作为历史参考保留于 docs，不再是默认执行脚本。内部恢复参数 `--resume-queue`、`--resume-build`、`--log-offset` 只查询既有任务，不重新提交。

## 实际测试与当前限制

在 Linux Swift 6.2.1（包语言模式 Swift 5）中实际完成：15 项 XCTest 全通过（含本地模拟 HTTP 服务两项测试）；模拟 Jenkins CLI 另验证 Basic、Form、CSRF、特殊字符、增量日志、队列/构建恢复、跨来源 Location 拒绝、取消和停止。普通 `swift test` 不启动模拟服务器时，依赖它的两项测试会明确跳过。日志见 `docs/jenkins-mock-test-results.txt`。macOS 源文件通过 Swift 语法解析，Xcode 工程通过 plutil 检查，Shell 通过 bash -n 检查。

以下仍需完成真实验证或进一步完善：

- Linux 无 macOS SDK，SwiftUI/AppKit、AppleScript 字典语义、系统通知、Xcode Helper 构建与签名没有真实 Mac 编译/运行验证。未生成 App 或 DMG，不能声称 40 项验收全部完成。
- Chrome/Safari 登录方案与四种适配器已写入代码，测试验证的是登录计划生成和来源拒绝；尚未实际控制浏览器，也未验证若依、ThinkPHP、Jenkins、XXL-Job 真实页面、已登录识别、复杂验证码、Safari 标签页变动行为。自动登录结果根据页面表单/路由判断，不能保证自定义页面登录成功；不绕过人工验证。
- Jenkins 网络验证使用本机模拟服务，没有访问真实 Jenkins。插件、Multibranch 特殊编码、反向代理、复杂参数、队列停止竞态和长时间网络中断需要实测。外部脚本须兼容 JSONL；恢复用内置 Helper，以避免外部脚本重新提交。
- 按公开 Unslop 指南已做源码审查和视觉样式调整；无真实截图及已安装的 Unslop 技能，T40 未通过，必须真机逐屏截图验收。
- 0.1.0 的遗留细节仍待完善：独立目录重命名、有效 Git 元数据的更严格校验、持久化 Clone 日志、精确覆盖差异预览及复杂文本歧义。没有修改或扩大已确认业务范围。
- 凭据按需求明文存 SQLite，不使用业务凭据加密；应用对已知密码做日志脱敏，但远端 Jenkins 输出可能包含其它秘密。真实项目密码不要提交到 Git。测试只使用虚拟凭据。HTTP 传输不加密。

## 项目结构

```text
ProjectManager.xcodeproj
Package.swift
Sources/CSQLite/
Sources/PMCore/
Sources/JenkinsHelper/
Sources/ProjectManagerApp/
Tests/PMCoreTests/
scripts/
docs/
```

保持原 V1.3 需求规则与 13 张 SQLite 表，不引入 Electron、服务器、Git Pull/Push、数据库查询、备份及其它已排除功能。

## 0.3.0 — 智能识别增强

在 0.2.0 基础上替换本地 Swift 文本解析器；支持标题可选、别名、中英文键值、字段乱序、分号或 Tab 分隔的行内字段、Git SSH URL、数据库 URI、多实例和环境区块。识别失败或歧义显示行号，原文仅保留在当前编辑会话，可展开核对；未识别到资源不替换表单。保留 Q52 全量覆盖规则与既有配置关联、默认 test 分支及其余确认规则。

常用端口和主机名属于推测，需要用户核对；未知非标准端口无法可靠判定类型，需手动补充。字面密码不做 URL Decode；仅 URI userinfo 按 URI 标准解码，并给出提示。无标题且无环境提示时沿用测试环境默认值。无法无歧义理解任意自然语言、所有复制格式、MongoDB SRV/多节点 URI 或未知 URI 扩展参数，须在预览修正。未引入外部 AI 或网络调用。

测试详见 `docs/智能识别_0.3.0.md` 及 `docs/smart-import-test-results.txt`。此前 macOS 真机、实际浏览器及 Unslop 截图审查限制不变。


## 0.4.0 — CLI 快捷入口（最新需求增量）

本轮明确新增 CLI 快捷入口及有限的 Git 分支切换、拉取功能，覆盖 V1.3 中 Q10 的仅 Clone 限制（仅限下述两个固定分支快捷操作；不增加通用 Git 客户端）。其余业务规则保持不变。详见 `docs/CLI快捷入口_0.4.0.md`。

- 首页和项目详情的每个 API / Admin API 仓库显示三个无文字图标：terminal（当前位置）、t.square（test）、m.square（master）。鼠标悬停显示说明。无有效 Git 仓库时分支图标禁用；无有效路径时全部禁用。
- 设置 → CLI 客户端：默认终端可选 Terminal / iTerm2；默认 CLI 可选 Shell、Codex、Claude Code、Gemini 或自定义单行命令；SQLite 设置自动迁移及持久化。需用户自行安装所选工具。普通 Shell 不启动额外程序。
- 分支快捷入口在对应仓库的终端执行 checkout 和 pull，确认当前分支匹配后才执行 pull；两步成功后才启动 CLI。失败保留终端供排错。不使用 reset、强制 checkout、stash 或自动修改 origin。git pull 遵循系统 Git 配置，可能发生合并或冲突。不会自动触发 Jenkins 构建。
- 新增 5 项 CLI 测试，包含真实本地 Git 远程仓库测试。全量 26 项 XCTest（含 Jenkins 模拟服务）通过，无跳过。详见 `docs/cli-regression-test-results.txt`。
- 当前仍未在 macOS 真机验证 Terminal / iTerm2 AppleScript 控制、终端内工具安装及 UI 图标布局，亦未进行 Unslop 实际截图验收。


## 0.4.1 — 首页单列 Grid / 操作图标合并 / Ghostty

- 首页仍使用 LazyVGrid，但固定为一个 flexible 列，每行一个项目，宽窗口也不增加列。
- 不新增独立 API / Admin API 行；在原测试构建行尾部追加当前位置、test、master 三个 CLI 图标。单独构建、日志、全部构建和 Jenkins 设置均使用图标，保留 tooltip 与无障碍说明。详情测试页复用同一控件。
- 默认终端下拉框新增 Ghostty，与 Terminal、iTerm2 并列；保存为 GHOSTTY，复用 SQLite 设置键。使用 /usr/bin/open -n -b com.mitchellh.ghostty --args -e /bin/zsh -ilc ... 打开独立实例，命令作为独立参数传递，结束后保留交互 Shell。需安装支持 -e 的 Ghostty 版本。
- 全量 27 项 XCTest（含模拟 Jenkins）通过，无跳过。macOS Swift 源码语法解析通过。日志见 docs/ui-regression-test-results.txt。未在真实 macOS / Ghostty 上进行运行或视觉验收。
- 本增量只修改界面及终端启动方式，不修改原有构建和 Git 规则，不改动 SQLite 表结构。


## 0.4.2 — 项目卡片自适应 Grid

- 首页默认使用自适应多列卡片 Grid，最小目标卡片宽度 448pt，卡片间距 16pt，左右内边距各 24pt；窗口宽约 960pt 起显示双列，1424pt 起显示三列。窗口缩窄时自动减少列数。
- 工具栏图标一键切换自适应 Grid / 单列 Grid，使用 app_settings 的 project_grid_mode 保存模式，旧数据库通过 INSERT OR IGNORE 增量初始化；无新增表。
- 每张卡片保留原有 API / Admin API 构建行与所有 CLI 图标，不新增独立操作行。其他功能、Ghostty 设置、分支规则均不变。
- 搜索无结果与项目为空时提供对应空状态。
- 29 项 XCTest（含 Jenkins 模拟服务）通过，新增列数计算及布局偏好持久化测试；详见 docs/grid-regression-test-results.txt。macOS Swift 源码语法解析和 Xcode 工程格式检查通过；未实际编译运行 SwiftUI 或执行 Unslop 真机截图验收。

## 0.4.3 — 可选 Jenkins 分支参数

- API 与 Admin API 独立配置「启用分支参数」。关闭后不自动传递分支参数，首页与详情用「无分支参数」代替输入框，历史也明确显示。启用后仍默认 test。
- 获取参数定义时，若没有分支候选或已配置的自定义分支名，则关闭分支参数；唯一候选可自动匹配，多候选需核对。读取无参数任务会清空原表单参数，必须保存才生效。若 Jenkins 使用特殊命名，可手动启用。其他参数独立保留；若手动配置了分支名作为普通参数，也应删除该普通参数才能完全不传分支。
- 无参数任务使用 /build，参数化任务使用 /buildWithParameters（不自动补分支）。CLI 快捷入口、Grid、构建日志及数据库结构不变。
- 实际测试：30 项 XCTest 全通过，含本地模拟服务；另验证无参数 POST /build 和仅 ENV 参数 POST /buildWithParameters，见 docs/optional-branch-test-results.txt。仍未在 macOS 真机及真实 Jenkins 联调。

## 0.4.4 远程分支值兼容

- Jenkins Job 设置新增分支参数格式：`test` 或 `origin/test`。参数名支持 `git_branch` 等真实名称。
- 获取参数定义时，如果默认值为 `origin/...` 或提供的选项全部采用该前缀，预选 `origin/`；元数据不足时手动核对。不额外获取动态分支列表。
- 首页仍默认 `test`，仅在提交时转换为所选格式；已经带 `origin/` 的值不重复拼接，历史保存实际提交值。无分支参数不受影响，CLI checkout 操作不受影响。
- SQLite 版本 1 自动升级到 2：新增 `jenkins_job.branch_prefix`，旧配置默认为不带前缀，不删除旧数据。
- 本地模拟服务及 Swift 测试 31 项通过，详见 `docs/origin-branch-test-results.txt`。尚未在真实 macOS 或 Jenkins Git Parameter 插件环境验证。

## 0.4.5 Jenkins 文本智能识别

快速识别支持 `Jenkins URL / Job Name / origin/test / username / password` 多行格式，以及原有仅 URL、账号、密码的格式。可省略分支，也支持 `Job Name:`、`git_branch:`、`分支:`、`分支参数名:` 等带标签字段。以 `-api`、`-admin-api` 推断仓库类型；无法确定时使用带标签格式并在预览中选择。

- `origin/test` 推断为 `git_branch` 和 `origin/` 前缀；普通 `test` 推断为 `BRANCH`。这是候选值，实际参数名应按 Jenkins 参数定义核对。
- 识别结果包含可编辑 Job 配置，确认保存时与项目资源在同一 SQLite 事务内写入。无分支信息的新 Job 默认不传分支；同一服务、同名 Job 未提供分支时保留原配置。
- 同一 Job 已有的非分支参数、超时及历史保持关联。重复仓库类型或未选择类型时阻止保存；活动构建期间继续保护任务绑定。
- 每次构建仍默认 test，不把文本中的其他临时分支变成持久默认值。
- 本次不增加数据库表或字段；不发送文本至外部 AI 服务。测试采用虚构凭据。
- 本地模拟 Jenkins 全量测试 35 项通过；macOS SwiftUI 仅语法检查，真实 Jenkins、浏览器及 Xcode 真机验收未完成。

## 0.4.6 — 构建与代码全面审查修复

- 修复 macOS 界面中的多属性包装器编译错误，补齐显式 Combine/Foundation 导入；修复 Helper 查找及缺失依赖 JSONL、Job 参数串用、旧配置执行、重复恢复、CSRF 与队列校验及参数编辑身份。
- 保留当前默认自适应 Grid 与单列切换，不增加重复 API 行；隐藏未关联也无 Job 的仓库行。复制只显示图标，成功后 2 秒恢复。
- 38 项 XCTest 含模拟 Jenkins 测试全部通过，无跳过。详情见 `docs/最终审查报告_V0.4.6.md`、`docs/final-audit-test-results.txt`。
- `bash scripts/verify-macos.sh` 在真实 Mac 检查 Debug/Release 构建及 Helper/资源；当前 Linux 无法执行此脚本的 Xcode 阶段。
- `docs/全部界面预览_V0.4.6.html` 可在浏览器打开，覆盖首页、表单、识别、详情、任务配置、日志、设置和弹窗状态，仅为界面说明，不是 SwiftUI 运行截图。

## 0.4.7 — macOS 编译热修复

- 修复 `App.swift` 和 `BuildUI.swift` 中 `runModal()==.OK` 的运算符空格问题。Swift 编译器最小复现报错 `'==' is not a postfix unary operator`，修正后最小用例类型检查通过。
- `scripts/build-app.sh` 保留完整构建日志，失败时提取 `error:` 诊断。
- 本版本未在 macOS SDK / Xcode 环境进行完整编译；历史 0.4.6 测试报告仍为历史记录。

V0.4.8 验证：Linux Swift 6.2.1 下运行 `python3 scripts/test-jenkins-mock.py`，38 项测试全部通过（0 失败、0 跳过），模拟 HTTP 检查通过；arm64/x86_64 macOS 目标语法解析及 Bash 语法检查通过。完整 macOS SwiftUI 类型检查仍待实际 Xcode 执行。


## V0.4.9 — JenkinsHelper 打包修复

- 根据 V0.4.8 实际 Xcode Release 日志定位：SwiftPM 双架构内部构建发生资源包递归复制，最终 `File name too long (63)`。
- Helper 使用干净环境、显式 macOS SDK/部署版本、单架构 native SwiftPM 编译，之后以 lipo 合并，检查所有目标架构。
- 使用独立 `jenkins-helper-native` 缓存，避免复用旧递归资源目录；建议第一次升级执行 `rm -rf ./DerivedData`。
- 不修改业务代码、数据库和界面。Linux 可验证脚本流程及核心测试；实际 macOS SwiftPM、lipo 和 Xcode 打包需在 Mac 上重新验证。

## V0.4.10 — lipo 校验参数顺序热修复

- 根据 V0.4.9 的真实 Xcode Release 日志，arm64 Helper 已成功编译链接；失败发生在 Apple lipo 的 `-verify_arch` 参数解析。
- 两处校验改为 `lipo <input_file> -verify_arch <arch_type> ...`，保留原有隔离编译及双架构合并。
- 修复开发用 mock，使它拒绝错误参数顺序；增加单架构错误、合并缺失架构的失败保护回归测试。
- 业务代码、SQLite、UI 不变。测试为 Linux Bash 流程模拟，不代表真实 macOS lipo 或 Xcode 全部通过。可直接替换 `scripts/bundle-helper.sh` 后重跑 `bash scripts/build-app.sh`，无需再次清理已正常的编译缓存。

## V0.4.11 — ClickHouse JDBC 智能识别与完整地址保存

- 支持无标题的四行 JDBC 导出：完整 `jdbc:clickhouse://` URL、重复的 `host:port`、库名、同行账号与密码；识别为一条数据库配置。也支持账号密码分行、显式字段和 URL 中已有库名的格式。
- 同一 JDBC 地址后紧邻、尚未读取凭据的相同裸主机端口视为冗余；不同 JDBC URL 仍独立识别。完整 JDBC URL 原样保存于现有 `extra_config.jdbcURL`，包含查询参数及原始编码；无需迁移 SQLite。
- 编辑表单新增完整 JDBC URL，详情和复制信息保留完整 URL、库名和凭据。复制使用带标签的库名/账号/密码格式便于重新导入。JDBC URL 和单独的库名不自动互相改写。
- Xcode Bundle JenkinsHelper 阶段改用 `/bin/bash "$SRCROOT/scripts/bundle-helper.sh"`，避免单独替换脚本时丢失执行权限导致构建失败。
- Linux 上 42 项 Swift 回归测试（含 4 项 ClickHouse 测试）无失败、无跳过；7 项打包流程模拟测试通过，arm64/x86_64 Swift 源码语法检查通过。真实 Xcode 类型检查、链接、打包和界面运行仍需 Mac 验证。

### V0.4.12 — 智能识别规则

- Git 导入仅接受以 `-admin-api.git` 或 `-api.git` 结尾的 Git 地址，其他 Git 地址忽略；Admin API 优先。
- 网页域名包含 `-admin-api` 时优先识别为 Admin API，避免 `-test-admin-api` 被匹配成 ThinkPHP 管理后台。
- Jenkins 支持 `demo-api  origin/test` 同行、Tab 分隔和原有分行格式。多个 Job 共用末尾的账号密码；多 Job 清单中未写分支的任务明确关闭自动分支参数（含已有任务），单 Job 省略分支仍保留已有配置。
- 保留默认构建分支 `test`、原有其他构建参数及历史。`git_branch` 仍为推测值，可在预览中核对修改。不改变 SQLite 表结构。

## 0.4.13 — Unslop 编辑界面与窗口尺寸

按 Unslop 公开指南重构编辑页：分类侧栏、独立滚动编辑区、显式输入边框、固定操作栏。新增 WorkspaceSheet 与尺寸单元测试，应用到编辑、详情、Jenkins Job 和日志弹窗；保留 Grid 及所有业务流程。不修改数据库表或智能识别规则。详见 `docs/Unslop_UI_0.4.13.md` 和 `docs/编辑界面预览_V0.4.13.html`。当前原生 SwiftUI 尚待 Xcode 验证。

同版结合 SwiftUI Pro、SwiftUI Design Principles 与 Apple Liquid Glass 指南：共享原生控件样式、分类资源折叠和 macOS 26 玻璃按钮；旧系统自动回退。不新增第三方运行依赖。预览为 HTML 布局示意，非原生渲染。

## 0.4.14 · 全界面统一与首页等高卡片

首页空状态与等高 Grid、精简未配置操作、资源空状态、详情与日志面板、分类设置。完整说明见 `docs/UI重构_0.4.14.md`；预览见 `docs/全部界面预览_V0.4.14.html`。53 项核心回归测试和 7 项打包流程模拟测试通过；实际 macOS 原生编译与渲染待验证。

## 0.4.15 · XXL-Job 独立配置菜单

- 新增/编辑项目侧栏添加 XXL-Job，使用现有 Endpoint 类型 `XXL_JOB` 分组；访问地址与 XXL-Job 分别计数、添加、编辑、删除。
- 保留环境、名称、管理 URL、登录凭据、浏览器、自定义登录及备注，复用原有自动登录和 SQLite 存储。已有正确类型自动归类，无需迁移。
- 导入规则和详情页保持原状，覆盖预览单独计数 XXL-Job。新版 HTML 仅为布局示意；原生 macOS 编译及界面仍需验证。
- Linux 验证：55 项 Swift 测试与 7 项打包模拟测试全部通过；双架构 Swift 语法解析、Xcode 工程格式及 HTML JavaScript 语法检查通过。

## V0.4.16 — 全局左侧菜单

- 新增共享 WorkspaceSidebar / WorkspaceMenuItem。项目编辑（快速识别及覆盖预览）、项目详情、系统设置统一左侧菜单；无顶部页面 Tab。
- 外观模式改为下拉选项；首页工具栏、普通参数选择器保留。
- 编辑草稿和导入状态由父 View 持有，切换菜单不丢失；识别成功进入覆盖预览。保留原弹窗尺寸约束。
- 核心 55 项测试、打包模拟 7 项测试、浏览器导航布局 66 次检查通过。macOS SwiftUI 完整编译和真机视觉尚未验证。

### V0.4.17 — 项目下架与重新上架

- 首页项目右上角操作菜单新增「下架项目」/「重新上架」。
- 在架项目优先、已下架项目置底，两组内部沿用名称不区分大小写排序，ID 兜底排序。搜索仍包含所有项目。
- 已下架卡片显示中性色状态标识，保持原卡片高度、布局和操作。
- 下架仅变更本地管理状态，不删除目录、资源、构建历史，不请求 Jenkins 停止或禁用任务；原有构建及 CLI 操作保持可用。
- SQLite schema v3 添加 project.is_archived 与排序索引；v1/v2 自动迁移，既有项目默认在架。扫描、编辑和导入不会覆盖该字段。旧版本程序无法直接打开已升级的数据库。
- 测试：59 项 Swift 自动化测试通过，7 项打包模拟测试通过；arm64/x86_64 macOS 目标 Swift 语法解析通过。原生 macOS SDK 编译及 UI 验收尚未执行。

### V0.4.18 — 卡片操作图标及悬停说明

- 首页卡片右上角显示详情、编辑、下架/重新上架、移除四个图标，取消省略号菜单和底部操作栏；移除仍需确认，项目根目录 CLI 入口保留在构建区域。
- 自定义操作图标统一 17 pt、工具栏 18 pt、点击目标 28×28 pt，侧栏图标同步放大；构建区域调整为 108 pt，继续保持等高卡片。主要文字操作（保存、取消、新增项目等）保留。
- `WorkspaceTooltipModifier` 使用 2 秒延迟、独立鼠标穿透 AppKit 提示窗口；离开、切换窗口/应用时关闭，已显示的提示在点击或滚动时关闭。应用自有操作图标均提供中文说明及无障碍标签；系统自带控件行为由 macOS 管理。
- 59 项核心回归测试、7 项打包模拟测试、双架构 Swift 语法解析、Xcode 工程格式检查通过。原生 SwiftUI/AppKit 类型检查和悬停、显示尺寸需真机验收；SQLite 不变。

### V0.4.19 — 主窗口工具栏恢复原生尺寸

- 主窗口最右上角的布局切换、外观、设置三个图标取消固定 18 pt 字体，恢复 macOS 原生工具栏尺寸及字重。
- 其他图标仍为 17 pt，点击区域及 2 秒悬停说明保持不变。业务及数据库无变更。
- 仅进行双架构 Swift 语法解析、Xcode 工程格式与局部变更检查；实际工具栏渲染仍需 macOS 验收。

### V0.4.20 — 快速识别数据库名称

- 快速识别自动生成 `项目名-数据库类型-test`（测试）或 `项目名-数据库类型`（生产），数据库类型小写，项目名称保持原大小写。
- 使用当前项目显示名称；原文项目名称在数据库之后也能识别。新项目尚未命名时，待填写项目名后补齐空名称，不覆盖手动修改的名称。
- 仅生成连接显示名称，不修改实际库名、连接参数或 SQLite 表结构。同环境同类型的多实例允许同名，仍可手动区分。

### V0.4.21 — ClickHouse 地址去重与凭据识别修复

- 修复数字开头的 IP/主机名被误当成列表序号的问题，保留完整主机地址。
- 同一 ClickHouse 配置块中，JDBC URL 与相同主机、端口的普通地址合并为一条记录，保留原始 JDBC URL 及全部查询参数；兼容重复地址、反向排列及带地址标签的重复行。不同端口、独立 JDBC URL 与独立配置块仍分别保存。
- 支持库名后用户名与密码同行（空格或 Tab 分隔）或分行（允许空行）；未标注用户名去除两端空白，分行密码与显式标注凭据保持原文。保留原有连接名称规则，不修改 SQLite 表结构。

### V0.4.22 — Jenkins 浏览器登录与构建日志滚动
- Jenkins 优先打开目标 View，已有浏览器会话可复用；同源登录链接可触发一次登录页回退。登录提交延迟执行，页面重定向期间的 JavaScript 临时错误可重试；通过退出链接或同源 whoAmI 接口确认认证，验证码、跨来源页面和登录拒绝均保留页面供人工处理。
- 项目详情 Jenkins 提供“打开”（系统打开网页，不自动填写）及“登录”；设置 → 浏览器提供自动化检测（新开空白页）及自动化授权设置入口。仅显示安全分类及错误编号，不回显可能包含凭据的 osascript 原始输出。
- 构建日志采用 NSTextView/NSScrollView，保留手动横向滚动，自动跟随只更新纵向位置；关闭跟随时保留双轴位置（内容变窄时限制在有效范围内）。搜索、复制、导出、远程停止和恢复监控保持不变。
- 无 SQLite 迁移。Linux Swift 75 项、浏览器 JavaScript 模拟 10 项、打包模拟 7 项通过；双架构 Swift 语法检查通过。未在 macOS SDK 下完成原生编译、AppleScript 编译或真机测试。


### V0.4.23 — 数据库条目删除及独立快速识别
- 编辑项目 → 数据库：删除图标位于资源标题右侧，折叠时也可直接删除；移除仅修改当前草稿，保存后生效。展开与删除分别操作，统一 17 pt 图标及 2 秒悬停提示。
- 新增独立“快速识别”入口，与手动添加并列。输入多行连接信息后先预览，再确认追加数据库；不覆盖已有数据库、Git、访问地址、Jenkins 等资源。新增条目默认展开供核对，保存项目后持久化。
- 默认类型 MySQL、默认环境测试，可调整；明确标题、URI、常用端口/主机名提示优先，未知端口按选择的默认类型推测并提示核对。连接 `host:53306/schema` 可分离主机、端口、库名，后续两行按账号、密码识别。原始连接参数保留，不进行网络连接验证。
- 沿用 `项目名-类型-test` / `项目名-类型` 命名及 ClickHouse JDBC 规则；仅追加数据库，不迁移 SQLite。
- 81 项 Swift 测试（0 失败、0 跳过）、7 项打包模拟、10 项浏览器 JS 模拟和双架构语法检查通过。实际 macOS SwiftUI 类型检查、界面及悬停仍需真机验收。

### V0.4.24 — 项目详情排序及普通网页打开修复

- 测试环境资源顺序：Jenkins 服务、数据库连接、访问地址、自定义资源；生产环境保持原有不展示测试 Jenkins 的规则，其余资源顺序一致。
- 普通打开统一通过 NSWorkspace 按资源指定浏览器或全局默认浏览器启动，不依赖 Apple Events / JavaScript；支持自动登录的配置独立显示「登录」。
- 打开前校验 HTTP(S) 地址并保留完整路径、查询参数和片段；详情弹窗内显示操作错误，避免主窗口弹窗被遮挡。
- 不修改 SQLite 表结构或现有资源配置。真实浏览器启动、自动登录和 SwiftUI 弹窗需在 macOS 真机验证。
- 验证：85 项 Swift 测试（0 失败，含 Jenkins 模拟服务）、10 项浏览器 JS 模拟、7 项打包模拟、arm64/x86_64 Swift 语法及 Xcode 工程格式检查通过。

### V0.4.25 — 已下架项目红色边框

- 首页 Grid 的已下架项目使用 macOS 系统红色 1.5 pt 内描边；重新上架恢复原有边框，浅色和暗黑外观均使用系统颜色。
- 卡片尺寸、排序、业务逻辑及 SQLite 不变。仅验证双架构 Swift 语法及 Xcode 工程格式，实际界面需 macOS 验收。


### V0.4.28 — 应用图标及 Jenkins 配置编译排查

- 使用最终确认的无齿轮 Liquid Glass 项目管理图标，保留透明背景，生成 macOS 16/32/128/256/512 pt 的 1x/2x PNG，共 10 张；Xcode Debug/Release 均引用 AppIcon。SwiftPM 命令行目标排除 Xcode 专用资源目录。
- 将 BuildUI.swift 的 Jenkins 配置拆分为标题、表单、四个独立 Section、参数编辑行和底部操作栏，并明确配置弹窗初始化方式，降低 SwiftUI 类型推断负担。保留原有 Sheet、Job 参数和日志滚动逻辑。
- 当前用户提供的日志仅包含编译失败摘要，缺少编译器 error: 行，不能确认真实根因；此调整是针对可能的类型推断问题，并非经 macOS 复现的确定修复。
- Linux 上 94 项 Swift 测试（含 Jenkins 模拟服务）、10 项浏览器 JavaScript 模拟、7 项打包模拟、arm64/x86_64 Swift 语法解析、Xcode 工程格式和图标尺寸校验通过。没有 macOS SDK，未完成原生 SwiftUI 类型检查、actool 图标编译或实际 .app 运行。
- 如编译仍失败，请执行 `grep -n -C 5 'error:' build-release.log` 并提供输出。
