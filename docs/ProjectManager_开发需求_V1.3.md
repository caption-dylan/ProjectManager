# Project Manager — macOS 项目管理软件开发需求

**版本：V1.3（最终需求基线）**  
**状态：三轮共 74 项选择已确认；无必须再次确认的开发阻塞事项**  
**用途：供 Codex / Swift 开发人员直接实施、测试及交付**

> 本文整合原始需求、Q01–Q74 的全部选择及默认构建分支固定为 `test` 的补充要求。后文的 DDL、协议、工程结构为落实业务规则的技术设计，不代表另行确认了新业务功能。凡涉及真实服务差异的地方，以实际联调验证为准；不得擅自扩大功能范围。示例均使用虚构地址和占位密码，不使用真实凭据。

## 1. 项目定位与范围

面向开发人员的本地 macOS 多项目资源管理及测试环境构建工具。将本地代码仓库、Git 地址、访问地址、数据库连接信息、Jenkins、XXL-Job 统一管理。不是项目进度管理软件、数据库客户端或完整 Git 客户端。

| 项目 | 方案 |
|---|---|
| 平台 | macOS 14+，自用原生 App / DMG |
| 语言/UI | Swift、SwiftUI + 必要的 AppKit；中文简体 |
| 架构 | MVVM + Repository + Service；Swift Concurrency / Actor |
| 存储 | 原生 SQLite3，WAL、外键、参数化 SQL、事务、迁移 |
| 网络 | URLSession（任务配置、状态恢复、停止等 REST API）；构建通过 Shell + curl |
| 目录与 Git | FileManager、Foundation.Process、系统 Git |
| 浏览器 | Chrome / Safari，AppleScript + JavaScript，外部浏览器 |
| UI 设计 | Unslop，全部实际页面和弹窗，浅色及暗黑均审查 |
| 系统集成 | NSPasteboard、NSWorkspace、UserNotifications |
| 服务端 | 无，不使用 Electron、内嵌 WebView 或第三方 AI 解析接口 |
| 密码 | SQLite 明文存储，默认明文展示；不采用业务密码 Keychain 或加密 |

系统 Git 可继续使用其既有 Credential Helper / Keychain 和 SSH Key，这不属于本软件业务密码存储。第一版自用非沙盒应用；按需要配置 Apple Events 权限，不要求 App Store 发布。仅支持测试、生产两个环境；生产没有 Jenkins 构建操作。

## 2. 全局操作与界面

### 2.1 首页

- 单个根目录。一个项目一张自适应 Grid 卡片，API 和 Admin API 合并展示，不拆成独立项目；按项目名称排序。
- 工具栏：搜索项目名称、手动刷新、增加项目、系统设置、三态外观快捷入口；展示当前根目录及扫描结果。
- 每个卡片展示项目名、仓库存在/缺失/冲突状态、API 和 Admin API 对应构建状态、临时分支输入框（默认 `test`）、独立构建按钮、全部构建按钮、日志、详情及编辑删除入口。
- 没有仓库但已保存配置的项目正常展示；有 Jenkins 配置即可构建，不强制依赖本地仓库。没有相应 Job 时提示未配置；不存在的可选 Admin API 不应展示成构建失败。
- 首页、详情共享同一构建状态和临时参数操作模型，不启动重复监控。每次独立构建或全部构建提交后，已消费的临时分支恢复为 `test`。
- 不支持收藏、手动排序、表格切换。搜索、扫描及构建不阻塞整个 UI。

布局示意（非最终视觉稿）：

```text
┌ Project Manager ─────────────────────────── 外观 ▾ 设置 ┐
│ 全部项目         [搜索项目]         刷新    + 新增项目    │
│ ┌ AgentQuant ──────────────┐ ┌ Aivest ───────────────┐ │
│ │ API       [test] [成功] 日志│ │ API [test] [构建] 日志 │ │
│ │ Admin API [test] [构建中] 日志│ │ 无 Admin API         │ │
│ │ 详情  编辑     全部构建    │ │ 详情  编辑   全部构建   │ │
│ └─────────────────────────┘ └──────────────────────┘ │
│ 根目录：…/GitData/DB                     扫描状态       │
└──────────────────────────────────────────────────────┘
```

### 2.2 详情与编辑

详情固定分为测试环境、生产环境、代码仓库、构建历史。测试环境顶部展示构建区，随后为访问地址、Jenkins、XXL-Job、数据库及自定义资源；生产环境展示对应资源、明文凭据及复制/打开/登录；代码仓库展示 Git 地址、本地路径、Clone 状态及重试；历史展示本软件触发的记录与日志。提供表单编辑和单个多行输入框快速识别两种方式；新增和已有项目均适用。

## 3. 项目目录与 Git

### 3.1 扫描

配置示例：`/Users/captain/Documents/GitData/DB`。

```text
DB/
├── AgentQuant/
│   ├── AgentQuant-admin-api/
│   └── AgentQuant-api/
├── Aivest/
│   └── Aivest-api/
└── Other/
    └── documentation/
```

1. 启动自动扫描，另提供手动刷新；不做实时监听。
2. 根目录一级目录为候选项目，二级目录仅识别以 `-admin-api` 或 `-api` 结尾的目录，先匹配 `-admin-api`；不深入仓库内部。非目录不匹配。
3. 名称匹配但没有有效 `.git` 的仓库仍展示，提示非 Git 仓库。没有匹配仓库且没有 SQLite 记录的候选项目不显示。
4. API / Admin API 各最多一个关联仓库。同类型多个候选时显示冲突与候选路径，由用户指定；不得自动选第一个，不得忽略其他候选造成误关联。冲突不影响已经独立配置且可确认身份的远程 Jenkins Job。
5. 将扫描结果与 SQLite 合并；按实际项目文件夹名称关联，不按可修改的显示名称。重复扫描不覆盖已保存的 Git 地址、凭据、构建参数。目录消失保留配置并标记缺失。扫描失败或根目录不可访问不能当作成功的空扫描。
6. 更换根目录时按照实际项目文件夹名称重新匹配，匹配后更新本地路径并保留资源；无匹配的旧记录保留并显示未关联/缺失。被排除目录按原根目录与相对路径识别。
7. 显示名与实际目录名分别保存。修改显示名不重命名目录；目录重命名属于单独操作，须检查目标路径及冲突，不覆盖现有内容。

### 3.2 新增及 Clone

支持 API + Admin API、仅 API、仅 Admin API、仅配置四种方式。仅配置只写 SQLite，不创建任何目录；以后可补 Git 地址并执行 Clone。配置 Git 地址并选择拉取时，创建 `<根目录>/<项目目录名>/`，Git 自行创建目标仓库目录：

```bash
/usr/bin/git clone -- "$API_GIT_URL" "$ROOT/$FOLDER_NAME/$FOLDER_NAME-api"
/usr/bin/git clone -- "$ADMIN_API_GIT_URL" "$ROOT/$FOLDER_NAME/$FOLDER_NAME-admin-api"
```

- 使用 Process.arguments 数组，不拼接 Shell；使用系统 Git 认证及既有凭据，不在本软件维护 Git 账号密码。无凭据或权限不足时提示在系统中配置后重试，不挂起等待终端输入。
- 项目名、目录名、目标路径、Git URL 做合法性验证；禁止路径穿越及越出指定根目录的写操作，拒绝覆盖已有非空目录。已有匹配目录关联而非重新拉取。
- 两个 Clone 独立记录状态：未拉取、拉取中、成功、失败、目录缺失、非 Git、配置冲突。局部失败保留项目和成功仓库，失败仓库可重试；不得自动删除已有文件。实时展示 Clone 进度/错误。
- 重复导入不同 Git URL 时只更新 SQLite，不修改本地 origin、不重新 Clone。已有本地代码保持不变。除 Clone 外不提供 Pull、Push、Commit、Git 状态查询、切换本地分支或 IDE 快捷打开。

### 3.3 删除与重新新增

存在活动构建时禁止删除项目，等待构建真正结束或手动停止并确认远端结束后才允许。尚不能确认是否仍活动的远程任务不得被当作已结束。正常删除仅移除本地项目配置、构建历史和日志、相关管理记录；不删除源码、不删除或取消远程 Jenkins 记录。保存根路径与相对路径排除标识，之后扫描跳过。没有独立恢复列表；用户通过新增项目重新加入时解除对应排除记录并关联现有目录。删除文件仅限本软件管理的日志目录，不能误删项目目录。

## 4. 资源模型及表单

| 资源 | 字段 / 规则 |
|---|---|
| 项目 | 显示名称、实际目录名称、路径、来源、备注 |
| Git 仓库 | API / ADMIN_API，Git URL，本地路径、Clone 状态 |
| 访问地址 | 环境、名称、类型、URL、可选账号密码、浏览器覆盖、自定义登录配置、备注 |
| Jenkins | 测试环境、服务根 URL（保留 context path）、View URL、账号密码、basic/form、允许 HTTP、浏览器及表单覆盖 |
| Jenkins Job | 完整 Job Name、Job URL、API / ADMIN_API、分支参数开关与参数名、其他构建参数 |
| XXL-Job | 访问 URL、账号密码、浏览器覆盖及登录配置 |
| MySQL | 环境、主机、端口、账号密码、库名列表及业务库/调度库等标签 |
| Redis | 环境、主机、端口、可选用户名、密码、DB Index |
| MongoDB | 环境、主机、端口、账号密码、库名、可选 authSource |
| ClickHouse | 环境、主机、端口、账号密码、库名、可选协议 |
| 自定义资源 | 环境、名称、内容、备注；若为访问地址可使用 OTHER endpoint 及自定义登录规则 |

所有资源可按实际情况缺省；同类型数据库数量不限制。访问地址、数据库等使用一对多模型。不提供数据库实际认证/连接测试、查询或修改能力。

## 5. 粘贴文本自动识别与全量覆盖

### 5.1 示例输入（脱敏）

```text
#git地址
http://git.example.com:8093/demo/demo-api.git
http://git.example.com:8093/demo/demo-admin-api.git

#访问地址
https://demo-api.example.com
https://demo-admin-api.example.com
https://demo-test-admin-ui.example.com
admin
Demo$Pass@123
https://demo-test-admin.example.com
user
Demo#Pass+456
https://demo-h5.example.com

#Jenkins
http://jenkins.example.com:8082/view/test-demo/
admin
Demo%Pass@123

#任务管理器
https://demo.example.com/xxl-job-admin
admin
Demo+Pass

#mysql
db.example.com:53306
root
Demo@Pass
业务库 demo_db
调度库 demo_xxl_job

#redis（database: 10)
redis.example.com:56379
Demo+Redis

#生产 mysql
prod.example.com:53306/business
app
Demo?Pass
#生产 mongodb
mongo.example.com:27017/business
admin
Demo@@Pass#
#生产 clickhouse
ck.example.com:8123/default
app
DemoClick
```

### 5.2 解析规则

以本地 Swift 状态机解析分类标题、资源块、凭据行和库名行；支持大小写不同的英文类型标题、常见中英文括号与空行。`#git地址` → Git；`#访问地址` → 测试 endpoint；`#生产访问地址` → 生产 endpoint；`#Jenkins` → Jenkins；`#任务管理器` → XXL-Job；`#mysql`、`#redis` 等 → 测试数据库；`#生产 mysql/mongodb/clickhouse/redis` 等 → 对应生产数据库。

地址优先识别明确服务路径 `/xxl-job-admin`，随后域名中的 `-test-admin-ui`（若依）、`-test-admin`（ThinkPHP）、`-admin-api`、`-api`、`-h5`，其余 OTHER。Git 地址按仓库名优先识别 `-admin-api.git`、`-api.git`，不确定时手动指定。多个 URL 各自成为资源，账号、密码归属当前对应资源，不能串到下一个 URL。Redis 缺省用户名，密码单行；标题中的 database 数字提取为 DB Index。MySQL `业务库 xxx`、`调度库 xxx` 保留标签及名称；`host:port/database` 拆成主机、端口、库名，支持合理的 IPv6 方括号写法。Jenkins `/view/.../` 与服务根 URL 分离，不把 View 当 Job。

仅识别有效分类标题，不把所有 `#` 开头的行当标题；密码保留原始字符（包括 `%`、`$`、`@`、`#`、`+`、`?`、引号和空格），不 URL Decode、不展开变量、不进行 Shell 转义后存储。只规范化非凭据字段及换行；如果一行可能是密码又可能是标题/URL，标记歧义，预览手工修正。未知内容、缺失字段、重复候选显示在预览，不能静默丢弃。原文仅存在于当前编辑内存，不持久化、不写日志。

### 5.3 保存行为

识别 → 展示结构化结果及新增/更新/移除预览 → 手动修正 → 确认覆盖 → 单一 SQLite 事务 → 更新界面。取消或保存失败保留旧配置。新文本未提供的旧访问地址、Git 地址、数据库、Jenkins 服务配置在确认覆盖后移除；本地源码不受影响，已关联的本地目录不能因地址变更而丢失。

| 数据 | 覆盖行为 |
|---|---|
| 访问地址、Git 地址、数据库、Jenkins 服务信息 | 全量覆盖，不做旧字段增量合并 |
| Jenkins Job / 参数 / 构建历史 | 服务根地址及完整 Job Name 一致且关联有效时保留；账号、密码或 View 修改不影响关联；服务地址变化须重新配置 |
| 本地目录、自定义资源 | 关联仍有效时保留；不删除源码、不修改 origin |
| 原始文本 | 不保存 |

Jenkins 身份使用规范化根 URL（scheme、host、有效端口、context path；末尾斜杠归一）+ 完整 Job Name（保留大小写及层级）比较。仅凭同名或同 View 不可跨服务复用。导入文本通常没有 Job Name：同根 URL 下原绑定仍有效时保留，查询暂时失败不能据此认定无效；可标记待验证，禁止不确定绑定的构建。不同根 URL 必须重新配置 Job，不能自动绑定旧 Job/历史到新服务器。历史和任务标识保留其真实来源，不能改写。正在活动的任务身份不能被覆盖破坏；对会导致活动任务失去关联的保存操作明确阻止并提示先结束任务（数据一致性技术保护，非新增业务功能）。

技术设计边界：对于失效的旧 Job，使用退役/解除绑定标记隔离旧身份，不将历史显示成新 Job 的历史；保留与清理仍遵守每 Job 100 次及删除项目规则，不提供额外归档管理功能。对于同一访问地址保留自定义登录适配配置时，必须核验环境、类型和 URL 的身份一致；不将旧选择器套用到不同来源。以上为技术实现保护，并非另行确认的业务扩展。

## 6. Jenkins 任务配置

### 6.1 服务与认证

示例 `http://jenkins.example.com:8082/jenkins/view/test-demo/` 的根为 `http://jenkins.example.com:8082/jenkins`，View URL 单独保存。Job 完整路径如 `folder/demo-api`，REST 路径为 `/job/folder/job/demo-api/`。每段按 URL 路径正确编码，不能简单使用 View 名称或显示名称。Multibranch 等特殊 Job 路径以 Jenkins 实际返回及有效任务身份为准。

- 账号密码认证：默认 Basic Auth，允许配置 Form Auth，失败不自动切换。支持 HTTP（明确配置 allow_http）及 HTTPS；HTTP 不加密凭据，UI 提示但无需每次构建确认。
- Basic Auth 调用 `whoAmI/api/json` 验证实际认证身份；Form Auth 获取登录页、处理隐藏字段与会话 Cookie、提交实际受支持的 Jenkins 登录表单，之后验证身份。SSO / MFA / 自定义认证若未适配须明确报错，不自动绕过。
- POST 自动处理 CSRF Crumb 与同会话 Cookie；如服务未启用 CSRF 按真实响应处理，不能将 401/403 误判为已关闭 CSRF。不得为了运行工具而关闭 Jenkins CSRF 或 TLS 校验。
- View API 获取任务列表（必要时遍历文件夹），结合仓库名、实际完整 Job Name、API/Admin API 类型进行匹配。只匹配可构建 Job；多候选、无法识别或无法访问时要求手工绑定。允许用户手工填写/修改 Job；不支持将同一个远程 Job 同时当成两个可独立构建的任务而重复提交。
- 查询 Job 参数定义；支持 String、Text、Choice、Boolean、Password 和手动键值。未知插件参数允许手工补充；不读取分支候选列表、不提供文件上传型参数。选择类非分支参数可使用下拉框；分支永远文本输入。密码型参数遵守明文存储但不输出日志。

### 6.2 分支和构建

分支默认固定 `test`；不是用户可持久化修改的默认设置。不读取本地 Git、远程 Git 或 Jenkins 分支候选值。每次可临时填写其他分支；临时值只对当次提交有效，提交后恢复 `test`，不保存到默认配置；历史记录保存当次实际分支。分支参数名可配置（如 `BRANCH`、`branch`），无需分支参数的 Job 可关闭传递。禁止重复参数名或分支参数与其他参数冲突。无需检查本地未提交代码，Jenkins 独立构建远程仓库。

- 首页和详情均提供 API / Admin API 独立构建和全部构建，点击直接执行，无确认弹窗。
- 全部构建并行提交所有已配置且当前可执行的 Job；跳过未配置、已在本软件活动中的 Job 并提示原因。没有可执行 Job 时禁用。每个 Job 各自拥有进程、状态、记录及日志。
- 仅阻止本软件重复提交，不检查其他人员远程排队或构建，不同步其历史。不使用 `lastBuild` 推定本软件构建结果。去重键应为规范化 Jenkins 根 URL + 完整 Job Name（跨项目仍同一远端任务），而非仅本地 job_id；提交前原子锁定，避免首页/详情或并行点击竞态。
- 提交中、排队中、构建中及无法排除仍活动的状态保留本地提交锁；已确认终态才释放。对未收到远端标识且存在提交不确定性的情况见 7.4。

## 7. Jenkins Shell 协议与构建生命周期

### 7.1 脚本交付及依赖

内置 `jenkins-build.sh`，用户可在设置中指定外部脚本覆盖。外部脚本必须兼容同一命令行及 JSON Lines 协议。完全非交互式，缺少参数、依赖或权限立即明确报错；不要求输入账号、密码、项目、分支或确认。保留终端 text 模式。内置脚本使用 macOS 自带 `/bin/bash`（兼容 3.2）、`/usr/bin/curl` 及必要系统命令，并配套随 App 编译及签名的 Swift 原生辅助可执行程序，负责 JSON 解析、事件编码、URL 编码、登录表单解析等；不得要求用户安装 jq、python3、Homebrew 或 Xcode 才能构建。表单解析须正确处理 HTML 实体、隐藏字段及相对 action，拒绝未知表单及跨来源凭据提交。Swift 辅助工具通过 stdin/文件传递敏感值，不把密码输出到事件。

**现有脚本检查结果**：当前提供的 `jenkins-build.sh` 已支持 basic/form、CSRF、cookie、`--check-login`、构建及日志查询，但依赖 jq、Form 模式依赖 python3，未实现 `--output-mode jsonl`。必须完成上述改造，不能将旧脚本原样标记为已兼容。此次交付为需求文档，不是已改造脚本。

### 7.2 参数契约

| 参数 | 约束/默认 |
|---|---|
| `--url URL` | Jenkins 根 URL，必填，可由 JENKINS_URL 提供 |
| `--user USER` | 必填，可由 JENKINS_USER 提供 |
| `--password PASSWORD` | 必填或环境变量 JENKINS_PASSWORD；App 优先环境变量 |
| `--job JOB` | 完整 Job Name，除 check-login 外必填，可由 JOB_NAME 提供 |
| `--param KEY=VALUE` | 可重复，按第一个等号拆分；值保持原样；未传参数使用服务默认 |
| `--auth-mode basic/form` | 默认 basic |
| `--allow-http` | 默认不允许 HTTP，按服务配置开启 |
| `--queue-timeout SEC` | 默认 600，0 不限 |
| `--build-timeout SEC` | 默认 0 不限 |
| `--poll-interval SEC` | 默认 2，必须大于 0 |
| `--connect-timeout SEC` | 默认 10，必须大于 0 |
| `--request-timeout SEC` | 默认 60，必须大于 0 |
| `--output-mode text/jsonl` | 默认 text；App 强制 jsonl |
| `--check-login` | 仅验证登录，不提交构建，无需 Job |
| `--no-wait` | 取得已接受队列标识后退出；终端兼容，App 常规构建不使用 |
| `--no-logs` | 等待结果但不输出构建正文；终端兼容 |
| `--help` / `-h` | 使用说明 |

命令行 > 环境变量 > 脚本默认值。所有秒数使用非负十进制整数，避免算术注入。参数名不能为空、不得含换行或会造成 curl 文件读取歧义的字符；值原样传递。调用示例（终端密码单引号包裹；不要保存真实密码到历史）：

```bash
JENKINS_PASSWORD='Demo$Pass@123' /bin/bash jenkins-build.sh \
  --url 'http://jenkins.example.com:8082' --user 'admin' \
  --job 'test-demo-api' --auth-mode basic --allow-http \
  --param 'BRANCH=test' --output-mode jsonl
```

Swift 调用使用 `Process.executableURL = /bin/bash`、`arguments` 数组、`environment["JENKINS_PASSWORD"]`，不使用 `bash -c` 或字符串命令拼接，不手动为参数添加 Shell 引号。为外部脚本传入绝对路径及受控环境；内置辅助工具使用 App Bundle 绝对路径。标准输出/错误分别异步读取，避免管道阻塞；不记录完整带凭据命令。

### 7.3 JSON Lines 协议（v1 技术契约）

UTF-8，stdout 仅输出每行一个 JSON 对象，每个事件写出后及时 flush；stderr 仅诊断且脱敏。App 支持任意分块读取、UTF-8 跨块、半行缓存，未知事件可忽略并记录无敏感信息的诊断，格式错误显示协议异常。队列、构建标识和日志偏移应在事件到达时持久化。

```jsonl
{"event":"authenticated"}
{"event":"submitting"}
{"event":"queued","queueId":123,"queueUrl":"https://jenkins.example.com/queue/item/123/"}
{"event":"started","buildNumber":128,"buildUrl":"https://jenkins.example.com/job/test-demo-api/128/"}
{"event":"log","message":"Compiling sources...\n","startOffset":0,"offset":21}
{"event":"finished","result":"SUCCESS"}
```

| 事件 | 字段/语义 |
|---|---|
| authenticated | 身份验证成功 |
| submitting | 开始提交 POST；之后异常可能产生未知远端任务 |
| queued | queueId、queueUrl，必须来自本次 POST 返回 Location |
| started | buildNumber、buildUrl，必须对应已取得的队列 |
| log | message、startOffset、offset；offset 为服务返回的 X-Text-Size，不以 Swift 字符长度推算；同一段日志作为整体提交 |
| finished | result：SUCCESS、FAILURE、ABORTED、UNSTABLE、NOT_BUILT 等实际 Jenkins 终态；取消排队可使用 CANCELLED 表示本地明确终态 |
| error | code、message；若有 httpStatus、queueId、buildNumber 可附带；不得含凭据 |

建议错误码 `AUTH_FAILED`、`CRUMB_FAILED`、`JOB_NOT_FOUND`、`PARAM_INVALID`、`SUBMIT_REJECTED`、`SUBMIT_UNKNOWN`、`QUEUE_TIMEOUT`、`BUILD_TIMEOUT`、`NETWORK_ERROR`、`PROTOCOL_ERROR`、`DEPENDENCY_MISSING`。退出码 0 表示成功（no-wait 表示已接受；check-login 表示认证成功）；1 为异常或非 SUCCESS 终态；130 中断、143 终止。退出码不是 Jenkins 真实构建结果。已获得远端标识时本地退出/超时不自动取消远端任务。

### 7.4 REST API 流程与恢复

| 方法 / 路径（相对于服务根 URL） | 用途 |
|---|---|
| GET `/whoAmI/api/json` | 校验身份 |
| GET `/crumbIssuer/api/json` | Crumb 及对应会话 |
| GET `/view/<view>/api/json` | View 下任务发现（按实际 URL 查询） |
| GET `/job/<job>/api/json` | 可构建性、参数定义及历史定位 |
| POST `/job/<job>/build` | 非参数构建 |
| POST `/job/<job>/buildWithParameters` | 参数构建，表单 URL 编码 |
| GET `/queue/item/<id>/api/json` | 排队状态、取消状态、executable |
| GET `/job/<job>/<number>/api/json` | 对应构建状态及结果 |
| GET `/job/<job>/<number>/logText/progressiveText?start=<offset>` | 增量日志 |
| GET `/job/<job>/<number>/consoleText` | 完整日志（必要时补齐） |
| POST `/queue/cancelItem?id=<id>` | 取消本次排队 |
| POST `/job/<job>/<number>/stop` | 停止本次远程构建 |

以上为典型接口，实际按 Jenkins 版本、插件与 context path 验证。普通任务与参数任务区分；参数任务即使没有显式参数也使用适当的默认值提交方式。POST 成功后取得 Location，校验 URL 属于配置的服务根与可信同来源，不盲目跟随跨站重定向或把认证信息传给其他域名。以服务实际响应判断是否已接受，缺失 Location 不得自动重试提交。HTTP 状态、网络超时及权限错误应明确提示。

流程：先原子写入本地 SUBMITTING 记录及活动锁 → POST → 立即保存 Queue ID/URL → 查询队列（取消则终态）→ 保存 executable.number/url → 以实际 Build Number 查询状态及增量日志 → 明确结果后保存终态、清理历史、通知并释放锁。日志按 X-Text-Size / X-More-Data 获取，构建结束时补齐最终日志，持久化文件和偏移量保持一致；异常恢复不能重复追加。日志文件比偏移记录超前时可按持久化文件长度截回最后确认边界后重放。必要时获取完整日志进行修复。

退出 App 时停止本地监控进程，不取消远程构建；下次启动读取本地未完成记录。已知 Build Number 直接查询；只有 Queue ID 继续查队列；队列被清理时，按该 Job 历史的 queueId 精确定位对应 Build Number（不持久化其他人员历史）。无法定位则状态未知，不使用 lastBuild、不猜测、不自动重新提交。若 POST 可能已发送但没有 Queue ID，保留 UNKNOWN 与本地活动锁，提示去 Jenkins 页面核实；仅在确定没有活动远端任务后解除锁，不擅自重试。此为处理网络不确定性的技术保护。恢复查询使用原服务身份及当前有效认证，不将旧记录关联到新服务器。

### 7.5 状态、停止与通知

| 状态 | UI / 行为 |
|---|---|
| 未配置 | 提示补 Job，不能构建 |
| 未构建 | 可构建 |
| SUBMITTING / QUEUED / RUNNING | 提交中/排队中/构建中，禁止重复提交 |
| SUCCESS | 绿色成功，可再次构建 |
| FAILURE | 红色失败，日志可查看，可再次构建 |
| ABORTED / CANCELLED | 已取消，可再次构建 |
| UNSTABLE / NOT_BUILT | 不稳定/未执行，明确结果，不视为成功 |
| ERROR | 确定未产生远端活动任务的本地执行异常 |
| UNKNOWN | 远端状态不明，查询/核实，不自动重复提交 |

排队中提供取消，构建中提供停止；调用对应 REST POST，使用正确 CSRF 与 session，之后轮询实际状态。取消请求返回成功不等于构建已结束；队列与执行状态竞态时重新查询准确的远端身份。结束本地 Shell 不等于远端停止。每个 Job 保存本软件触发的最近 100 次构建及对应日志，活动记录不清理，终态后清理最旧终态记录；不删除远端构建。通知包含项目、仓库类型、当次分支、构建编号和结果，避免重启恢复时重复通知；权限拒绝不影响构建与界面。日志页面实时输出、自动滚动及暂停滚动、搜索、复制、单独日志导出、跳转远端构建页面；日志导出不属于项目配置导出。

## 8. 外部浏览器自动登录

支持 Chrome 与 Safari，通过 AppleScript 调用 JavaScript；全局选择默认浏览器，各访问地址（包含 Jenkins、XXL-Job）可单独覆盖；每次打开新标签页。普通 API、Admin API、H5 直接打开；带认证的若依、ThinkPHP、Jenkins、XXL-Job 使用独立登录适配器，支持每地址配置登录路径、账号输入框 CSS selector、密码 selector、提交按钮 selector。OTHER 可使用自定义配置。

流程：打开指定浏览器新标签页 → 记录浏览器窗口/标签身份 → 等待页面加载及表单出现 → 校验实际标签页 URL 的 scheme/host/port 与明确配置的可信登录来源 → 已登录则直接访问目标 → 填入账号密码并触发页面必要的 input/change 事件 → 提交一次 → 判断登录状态及目标跳转。浏览器切换标签不应影响当前任务。对自定义登录路径只允许受控来源；拒绝跨来源或不确定的凭据填写。使用结构化参数及安全 JSON 编码，不能把密码拼接到 AppleScript / JavaScript 源代码或 URL 后直接执行，避免引号、反斜杠、换行等导致注入；执行过程中不记录凭据或含凭据脚本。

首次使用提示 macOS 自动化授权，Chrome / Safari 按实际浏览器版本启用 Allow JavaScript from Apple Events 等对应选项。浏览器未安装、Apple Events 权限拒绝、页面结构不同、验证码/MFA、登录失败等均保留已打开页面并提示手动处理；不绕过验证码、不自动重试提交、不静默切换浏览器。若无法自动打开则提示原因。登录适配器需用四种真实项目登录页联调，无法保证所有二次开发版本通用；用户可配置选择器和路径。账号密码默认明文展示，保留 URL、账号、密码的独立复制功能及单资源复制全部（非整项目复制）。

## 9. 数据库及复制规范

数据库仅保存/展示连接信息。每个实例一个完整信息复制按钮；不连接实际数据库。剪贴板写入成功后按钮变为打勾，2 秒恢复；每按钮独立状态，重复点击重置计时，不弹确认框。复制失败不显示成功状态。测试、生产资源均可复制。

普通数据库不带分类标题，测试 Redis 是明确例外。复制由结构化数据重新生成，不保存原始文本。使用原始多行文本风格，不增加项目名称或客户端专用导入格式。

测试 MySQL（一个实例一个复制按钮，所有库名按顺序保留标签）：

```text
db.example.com:53306
root
password
业务库 demo_db
调度库 demo_xxl_job
```

生产 MySQL、MongoDB、ClickHouse 分别：

```text
prod.example.com:53306/business
app
password
```

```text
mongo.example.com:27017/business
admin
password
```

```text
ck.example.com:8123/default
app
password
```

测试 Redis：

```text
#redis（database: 10）
redis.example.com:56379
password
```

多库实例保留所有库名；Redis 如配置了可选用户名，复制时在地址与密码之间增加用户名行；可选 authSource 等非示例字段以明确的 key: value 行补充，避免丢失必要连接信息（技术格式扩展，仅用于实际配置了这些字段的情况）。未配置字段不虚构。普通数据库的空账号/密码需避免造成后续行错位；展示/复制保持一致。

## 10. SQLite 数据库设计及完整初始化 DDL

数据库位于 `~/Library/Application Support/ProjectManager/project_manager.sqlite`。根目录及全局设置保存在 app_settings，不设 workspace 表。业务表采用整数自增主键、UTC 时间文本、参数化 SQL；Repository 更新 `update_time`，不使用 MySQL 的 ON UPDATE 语法。数据库迁移使用 `PRAGMA user_version`，每连接开启 `foreign_keys` 和合理 busy_timeout。WAL 下写操作由数据库 Actor 串行管理。业务删除在事务内处理；日志文件删除使用可重试的文件清理流程，不能因文件删除失败破坏数据库一致性。

DDL 为可执行的初始 schema v1。涉及项目/服务/Job 活动状态的跨表规则由 Service 在事务内维护。`is_active` 表示尚未解除本地提交锁的构建，不代表 Jenkins 当前必然正在运行；`retired` 表示解绑的旧服务/Job 身份，防止旧历史串到新任务。`browser` 为 NULL 时继承全局浏览器。浏览器自定义配置统一关联 endpoint 或 Jenkins server，二选一。XXL-Job 使用 endpoint 类型 `XXL_JOB`。路径快照与当前根目录分开，便于根目录更换后保留未匹配项目。

```sql
PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA busy_timeout = 5000;
BEGIN IMMEDIATE;

CREATE TABLE app_settings (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE project (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    folder_name TEXT NOT NULL CHECK (length(trim(folder_name)) > 0),
    root_path_snapshot TEXT,
    relative_path TEXT,
    source_type TEXT NOT NULL CHECK (source_type IN ('SCANNED','MANUAL','CONFIG_ONLY')),
    directory_state TEXT NOT NULL DEFAULT 'UNLINKED'
        CHECK (directory_state IN ('UNLINKED','PRESENT','MISSING','CONFLICT')),
    remark TEXT NOT NULL DEFAULT '',
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX uq_project_folder ON project(folder_name);
CREATE INDEX idx_project_name ON project(name COLLATE NOCASE, id);

CREATE TABLE project_excluded_directory (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    root_path TEXT NOT NULL,
    relative_path TEXT NOT NULL,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(root_path, relative_path)
);

CREATE TABLE project_repository (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    type TEXT NOT NULL CHECK (type IN ('API','ADMIN_API')),
    git_url TEXT,
    relative_path TEXT,
    clone_status TEXT NOT NULL DEFAULT 'NOT_CLONED' CHECK (clone_status IN
        ('NOT_CLONED','CLONING','SUCCESS','FAILURE','MISSING','NOT_GIT','CONFLICT')),
    clone_error TEXT,
    clone_log_path TEXT,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(project_id, type)
);

CREATE TABLE project_endpoint (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    type TEXT NOT NULL CHECK (type IN ('API','ADMIN_API','RUOYI_ADMIN','THINKPHP_ADMIN','H5','XXL_JOB','OTHER')),
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    username TEXT,
    password TEXT,
    browser TEXT CHECK (browser IN ('CHROME','SAFARI')),
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_endpoint_project ON project_endpoint(project_id, environment, sort_num, id);

CREATE TABLE project_database (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    type TEXT NOT NULL CHECK (type IN ('MYSQL','REDIS','MONGODB','CLICKHOUSE')),
    name TEXT NOT NULL DEFAULT '',
    host TEXT NOT NULL,
    port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
    username TEXT,
    password TEXT,
    db_index INTEGER CHECK (db_index >= 0),
    extra_config TEXT NOT NULL DEFAULT '{}',
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (type = 'REDIS' OR db_index IS NULL)
);
CREATE INDEX idx_database_project ON project_database(project_id, environment, sort_num, id);

CREATE TABLE project_database_schema (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    database_id INTEGER NOT NULL REFERENCES project_database(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (length(name) > 0),
    label TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(database_id, name)
);
CREATE INDEX idx_schema_sort ON project_database_schema(database_id, sort_num, id);

CREATE TABLE project_resource (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    name TEXT NOT NULL,
    content TEXT NOT NULL DEFAULT '',
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_resource_project ON project_resource(project_id, environment, sort_num, id);

CREATE TABLE jenkins_server (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    base_url TEXT NOT NULL,
    view_url TEXT,
    username TEXT NOT NULL,
    password TEXT NOT NULL,
    auth_mode TEXT NOT NULL DEFAULT 'basic' CHECK (auth_mode IN ('basic','form')),
    allow_http INTEGER NOT NULL DEFAULT 0 CHECK (allow_http IN (0,1)),
    browser TEXT CHECK (browser IN ('CHROME','SAFARI')),
    retired INTEGER NOT NULL DEFAULT 0 CHECK (retired IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX uq_server_identity ON jenkins_server(project_id, base_url);

CREATE TABLE project_endpoint_login_config (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    endpoint_id INTEGER REFERENCES project_endpoint(id) ON DELETE CASCADE,
    server_id INTEGER REFERENCES jenkins_server(id) ON DELETE CASCADE,
    custom_enabled INTEGER NOT NULL DEFAULT 0 CHECK (custom_enabled IN (0,1)),
    login_path TEXT,
    username_selector TEXT,
    password_selector TEXT,
    submit_selector TEXT,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK ((endpoint_id IS NOT NULL AND server_id IS NULL) OR
           (endpoint_id IS NULL AND server_id IS NOT NULL)),
    UNIQUE(endpoint_id),
    UNIQUE(server_id)
);

CREATE TABLE jenkins_job (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id INTEGER NOT NULL REFERENCES jenkins_server(id) ON DELETE CASCADE,
    repository_type TEXT NOT NULL CHECK (repository_type IN ('API','ADMIN_API')),
    job_name TEXT NOT NULL CHECK (length(job_name) > 0),
    job_url TEXT,
    branch_enabled INTEGER NOT NULL DEFAULT 0 CHECK (branch_enabled IN (0,1)),
    branch_parameter_name TEXT,
    binding_state TEXT NOT NULL DEFAULT 'PENDING' CHECK (binding_state IN ('PENDING','VALID','INVALID')),
    queue_timeout INTEGER NOT NULL DEFAULT 600 CHECK (queue_timeout >= 0),
    build_timeout INTEGER NOT NULL DEFAULT 0 CHECK (build_timeout >= 0),
    poll_interval INTEGER NOT NULL DEFAULT 2 CHECK (poll_interval > 0),
    connect_timeout INTEGER NOT NULL DEFAULT 10 CHECK (connect_timeout > 0),
    request_timeout INTEGER NOT NULL DEFAULT 60 CHECK (request_timeout > 0),
    retired INTEGER NOT NULL DEFAULT 0 CHECK (retired IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (branch_enabled = 0 OR (branch_parameter_name IS NOT NULL AND length(branch_parameter_name) > 0)),
    UNIQUE(server_id, job_name)
);
CREATE UNIQUE INDEX uq_job_slot ON jenkins_job(server_id, repository_type) WHERE retired = 0;
-- Service additionally enforces at most one active binding per project/repository_type,
-- even if several Jenkins server rows exist.

CREATE TABLE jenkins_job_parameter (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id INTEGER NOT NULL REFERENCES jenkins_job(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (length(name) > 0),
    type TEXT NOT NULL DEFAULT 'STRING',
    value TEXT,
    options_json TEXT NOT NULL DEFAULT '[]',
    required INTEGER NOT NULL DEFAULT 0 CHECK (required IN (0,1)),
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(job_id, name)
);

CREATE TABLE jenkins_build_record (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id INTEGER NOT NULL REFERENCES jenkins_job(id) ON DELETE CASCADE,
    project_name_snapshot TEXT NOT NULL,
    repository_type_snapshot TEXT NOT NULL CHECK (repository_type_snapshot IN ('API','ADMIN_API')),
    server_url_snapshot TEXT NOT NULL,
    job_name_snapshot TEXT NOT NULL,
    queue_id INTEGER CHECK (queue_id >= 0),
    queue_url TEXT,
    build_number INTEGER CHECK (build_number >= 0),
    build_url TEXT,
    branch TEXT,
    status TEXT NOT NULL CHECK (status IN ('SUBMITTING','QUEUED','RUNNING','SUCCESS','FAILURE','ABORTED','CANCELLED','UNSTABLE','NOT_BUILT','ERROR','UNKNOWN')),
    result TEXT,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0,1)),
    error_code TEXT,
    error_message TEXT,
    log_offset INTEGER NOT NULL DEFAULT 0 CHECK (log_offset >= 0),
    log_file_length INTEGER NOT NULL DEFAULT 0 CHECK (log_file_length >= 0),
    log_path TEXT NOT NULL UNIQUE,
    submit_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    start_time TEXT,
    end_time TEXT,
    notification_sent INTEGER NOT NULL DEFAULT 0 CHECK (notification_sent IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (status NOT IN ('SUBMITTING','QUEUED','RUNNING') OR is_active = 1),
    CHECK (status NOT IN ('SUCCESS','FAILURE','ABORTED','CANCELLED','UNSTABLE','NOT_BUILT','ERROR') OR is_active = 0)
);
CREATE UNIQUE INDEX uq_active_remote_job ON jenkins_build_record(server_url_snapshot, job_name_snapshot) WHERE is_active = 1;
CREATE INDEX idx_build_history ON jenkins_build_record(job_id, submit_time DESC, id DESC);
CREATE INDEX idx_build_active ON jenkins_build_record(is_active, id);
CREATE INDEX idx_build_queue ON jenkins_build_record(server_url_snapshot, queue_id);
CREATE UNIQUE INDEX uq_remote_build ON jenkins_build_record(server_url_snapshot, job_name_snapshot, build_number) WHERE build_number IS NOT NULL;

INSERT INTO app_settings(key, value) VALUES
    ('project_root_path',''),
    ('appearance_mode','system'),
    ('jenkins_script_mode','builtin'),
    ('jenkins_script_path',''),
    ('default_browser','CHROME');

PRAGMA user_version = 1;
COMMIT;
```

DDL 实现说明：初始浏览器 CHROME 仅为可修改的技术默认值，不是新增业务限制；用户可切换 Safari。目录名的唯一性和文件系统实际大小写行为需在 Service 中校验；路径解析及 symlink 检查不能仅依靠 SQLite。`extra_config` 保存 authSource、协议等 JSON；应用层验证 JSON 类型。`jenkins_job` 不强制外键关联本地仓库，以支持仅配置项目。Job 退役时保留其身份和记录，不允许新任务继承旧身份；不再使用的服务凭据按覆盖规则移除（例如清空退役记录凭据），活动任务存在时拒绝破坏其配置。固定默认 `test` 与 100 次保留量为业务常量，不提供设置修改。历史记录不得保存全部参数中的密码明文快照；分支、远端身份、结果足以还原构建归属。

本地文件：

```text
~/Library/Application Support/ProjectManager/
├── project_manager.sqlite
├── project_manager.sqlite-wal
├── project_manager.sqlite-shm
└── logs/
    ├── clone/
    └── builds/<job_id>/<record_id>.log
App Bundle/
└── Contents/
    ├── Resources/Scripts/jenkins-build.sh
    └── Helpers/JenkinsHelper
```

内置脚本及辅助工具为应用资源，外部脚本路径在 SQLite 配置。数据和日志目录限制为当前用户（建议目录 0700，文件 0600），不得包含于安装包、Git 或诊断上传中。业务凭据仍为明文，不提供备份、恢复、加密或项目文件导入导出。清理日志仅针对受控目录；日志不可保证 Jenkins 自身不会输出秘密，应避免本软件额外输出凭据并对已知敏感字段脱敏。

## 11. 工程目录与职责

```text
ProjectManager/
├── ProjectManager.xcodeproj
├── App/
│   ├── ProjectManagerApp.swift
│   ├── AppContainer.swift
│   └── AppLifecycleManager.swift
├── Core/
│   ├── Database/              # SQLite Actor、迁移、事务、SQL 绑定
│   ├── Network/               # URLSession、Cookie、CSRF、URL 校验
│   ├── Process/               # Process、异步管道、取消及退出清理
│   ├── FileSystem/            # 路径校验、文件读写、权限
│   ├── Components/            # 状态按钮、复制控件、表单、日志视图
│   └── Appearance/
├── Models/
├── Repositories/             # Project、Repository、Endpoint、Database、Jenkins 等
├── Services/
│   ├── ProjectScanner/
│   ├── ProjectImportParser/
│   ├── ProjectService/
│   ├── GitCloneService/
│   ├── BrowserLoginService/
│   │   ├── BrowserDriver/     # ChromeDriver、SafariDriver
│   │   └── LoginAdapter/      # RuoYi、ThinkPHP、Jenkins、XxlJob、Custom
│   ├── JenkinsService/
│   ├── BuildProcessService/
│   ├── BuildRecoveryService/
│   ├── BuildLogService/
│   ├── ClipboardService/
│   └── NotificationService/
├── Features/
│   ├── Dashboard/
│   ├── ProjectDetail/
│   ├── ProjectEditor/
│   ├── ProjectImport/
│   ├── Repository/
│   ├── Environment/
│   ├── BrowserLogin/
│   ├── Jenkins/
│   ├── BuildHistory/
│   └── Settings/
├── Resources/
│   ├── Scripts/jenkins-build.sh
│   ├── Migrations/001_init.sql
│   └── LoginAdapters/
├── JenkinsHelper/             # Swift 命令行 target，随应用签名打包
├── Tests/                     # 单元、集成、模拟 REST、解析及迁移测试
└── UITests/
```

View 只负责展示与事件转发，ViewModel 管理页面状态，Service 编排业务，Repository 负责持久化；禁止在 SwiftUI View 中直接拼 SQL、执行 Shell 或浏览器脚本。UI 更新在 MainActor，网络/进程/扫描/数据库不阻塞主线程。共享 BuildCoordinator 维护每个远端 Job 活动锁及状态，数据库唯一索引提供持久化防重。应用退出停止本地监控进程并关闭连接，不发送远端 stop。

## 12. 系统设置及 Unslop 规范

设置：单根目录选择、更换根目录、内置/外部 Jenkins 脚本、Chrome/Safari 全局选择及授权说明、构建通知状态、外观三态。固定默认 test、100 次保留量只展示，不允许改为可配置业务规则。外观存 SQLite `appearance_mode` (`system/light/dark`)，启动恢复；系统设置及工具栏均可选择三种模式，立即同步所有窗口、弹窗及详情，跟随系统时响应系统变化。

- 原生 macOS 专业工具风格，SF Pro、SF Symbols、语义颜色、合理对比度；构建日志等宽字体。优先系统控件，操作密度适中。
- 自适应 Grid，窗口缩放时不重叠、不截断关键内容；详情用清晰分组，避免层层卡片；参数输入与操作按钮就近排列。
- 状态必须同时有文字/图标，不能仅依赖颜色。构建、扫描、Clone 局部加载；错误提示可定位并支持适当重试。复制成功仅打勾 2 秒。
- 禁止无意义渐变、过多阴影、大面积无效留白、过度圆角、多层嵌套卡片、无意义标签和装饰图标。
- 全部页面及弹窗（首页、详情、新增、编辑、快速识别预览、Clone、任务/参数配置、日志、生产资源、浏览器登录配置、设置、权限和错误弹窗）均须在浅色及暗黑模式使用 Unslop 实际审查；截图验证后修正布局，而非只在提示词写 Unslop。没有可用 Unslop 技能时应报告缺失并由开发者安装/配置，不宣称已审查。

## 13. 异常处理及安全边界

| 场景 | 行为 |
|---|---|
| 根目录未配置/无权限/不存在 | 引导配置或重试，不删除已保存数据 |
| 扫描同类型多仓库 | 显示全部候选路径、冲突状态，用户指定 |
| Clone 缺少凭据/失败 | 保留配置及成功部分，查看错误并重试，不覆盖文件 |
| 导入格式模糊或缺少字段 | 预览明确标记，允许修正；未确认不保存 |
| 全量覆盖涉及活动任务 | 不破坏任务身份，提示先结束再保存 |
| Jenkins 401/403/错误地址/CSRF | 区分认证、权限及 CSRF，不自动切换认证模式 |
| Jenkins POST 响应不明 | 标记 UNKNOWN，阻止自动重提；核实后恢复 |
| 队列取消与开始竞态 | 按原 Queue/Build 身份重新查询，不能误停其他任务 |
| 本地退出/请求超时 | 不取消远端任务；下次恢复 |
| 外部脚本不兼容 | 明确显示协议错误，不按退出码伪造结果 |
| 浏览器未安装/权限拒绝/验证码 | 保留页面（能打开时），提示手动处理，不自动重试 |
| 剪贴板失败 | 不显示成功反馈 |
| SQLite 写入失败 | 回滚事务，不显示已保存；日志清理可重试 |

明文存储、明文展示、HTTP 支持是明确需求，不擅自增加加密或密码隐藏；但实际生产凭据应避免写入需求、测试数据、源代码及日志。HTTP 无传输加密，配置界面明确告知；默认 TLS 校验正常启用。浏览器自动登录需用户在系统和浏览器授权，不能绕过权限。凭据仅传给对应用户配置的服务，不向第三方发送。

## 14. 开发实施顺序

| 阶段 | 交付内容 |
|---|---|
| P01 | Xcode 原生工程、SQLite 初始化迁移、Repository、全局设置、外观基础 |
| P02 | 根目录扫描、Grid、搜索、新增、删除排除、根目录更换及候选冲突 |
| P03 | Git Clone、局部重试、表单、文本识别、覆盖预览及事务 |
| P04 | 测试/生产环境资源展示、数据库格式化、复制按钮与反馈 |
| P05 | Chrome/Safari 驱动、四种适配器及自定义规则、实际网页登录联调 |
| P06 | Jenkins Job/参数获取、改造 Shell/Swift helper、结构化事件协议 |
| P07 | 独立/并行构建、活动锁、日志、取消停止、恢复、历史、通知 |
| P08 | 全部界面浅色暗黑适配、Unslop 截图审查、错误及边界修复 |
| P09 | 单元/集成/UI 测试，真实服务联调，干净 macOS 14+ 环境验证及 App/DMG 打包 |

不得在阶段未验证时宣称功能已完成。所有真实服务器测试应使用用户明确授权的测试环境；生产数据库不连接、不测试、不发起构建。

## 15. 验收标准

| 编号 | 验收场景 | 预期结果 |
|---|---|---|
| T01 | 扫描示例目录及无匹配 Other | AgentQuant 一卡含双仓库、Aivest 一卡；Other 不展示 |
| T02 | 匹配目录没有 .git | 展示并标记非 Git |
| T03 | 同类型两个候选 | 不自动选首个；冲突可手动指定 |
| T04 | 启动及手动刷新、目录缺失/扫描失败 | 不覆盖已配置数据；缺失提示，失败不误清除 |
| T05 | 修改显示名后更换根目录 | 按实际目录名匹配，未匹配配置保留 |
| T06 | 新增仅配置项目 | 无任何本地文件夹创建；首页正常展示 |
| T07 | 双仓库 Clone 一成功一失败 | 保留成功仓库与配置；只重试失败项 |
| T08 | 目标已有非空目录 | 不覆盖或删除；报冲突 |
| T09 | 导入 Git URL 改变 | SQLite 更新；本地 origin 和源码保持不变 |
| T10 | 删除项目并重新扫描 | 源码仍在，卡片不重新出现；新增同目录可解除排除 |
| T11 | 活动构建中删除 | 禁止，实际远端终态后才允许 |
| T12 | 完整样例粘贴识别 | Git、网站账号、Jenkins、XXL-Job、各数据库及环境正确关联 |
| T13 | 特殊字符密码及歧义输入 | 密码逐字符一致；歧义预览，无错误展开或静默丢弃 |
| T14 | 导入取消、事务失败 | 旧配置完整保留；原文无持久化 |
| T15 | 同服务根及 Job、变更账号密码/View | 保留 Job、参数、历史；旧资源按范围全量覆盖 |
| T16 | Jenkins 根地址变更 | 重新配置，不继承其他服务器 Job 身份；不破坏活动记录 |
| T17 | View、嵌套 Job、匹配歧义 | 根与 View 正确拆分；完整 Job 路径；允许手动绑定 |
| T18 | Basic 成功及失败、Form 手动选择 | 正常验证；失败不自动切换；CSRF/cookie 正确 |
| T19 | 无参数/带参数构建 | 使用正确 REST 路径及参数；无需交互确认 |
| T20 | 临时分支 master 后再构建 | 本次 master；下次 test；历史记录分别准确 |
| T21 | 不启用分支参数 | 不传分支参数；其他参数仍可使用 |
| T22 | 全部构建含未配置或活动 Job | 跳过并提示；其余任务并行；全部不可执行则禁用 |
| T23 | 首页/详情同时点击相同 Job | 仅本软件一个活动提交；不检查或同步其他人员任务 |
| T24 | 远程 FAILURE、UNSTABLE、ABORTED | 显示准确终态，不以本地退出码伪造结果 |
| T25 | 队列/构建取消 | 调用正确远端 API，仅操作自身任务；确认实际结果 |
| T26 | 退出重开，已知 Build Number | 本地进程退出，远端继续；恢复日志及结果 |
| T27 | 队列过期但有 queueId | 精确定位对应构建，不使用 lastBuild |
| T28 | POST 超时且无队列标识 | UNKNOWN；不自动重提、不释放未确认活动锁 |
| T29 | 日志跨块、中文、换行、恢复 | JSON Lines 正确解析、日志完整无重复 |
| T30 | 同 Job 超过 100 次终态 | 删除最旧本地历史及日志，活动任务保留，远端不受影响 |
| T31 | 构建通知/权限关闭 | 完成通知正确；拒绝权限不影响任务 |
| T32 | 外部脚本不支持 JSON Lines | 明确拒绝或提示协议异常，不错误标记成功 |
| T33 | 无 jq/python3 的干净 macOS | 内置 Shell 与 Swift helper 正常完成 basic/form 流程 |
| T34 | Chrome/Safari 全局及单地址覆盖 | 指定浏览器新标签页，四类登录页面正确填充并提交 |
| T35 | 已登录/验证码/权限拒绝/跨来源 | 已登录进入目标；需人工时保留页面；跨来源不填凭据 |
| T36 | 测试 MySQL 业务库+调度库、Redis index | 单实例完整复制，Redis 特殊标题正确 |
| T37 | 生产数据库复制、连续点击 | 原始多行格式，成功打勾 2 秒，连续点击重置 |
| T38 | 三态外观与重启 | 全部窗口立即切换，重启恢复，跟随系统正确 |
| T39 | SQLite 初始化、外键、唯一约束、删除 | 事务完整，活动锁防重，项目删除级联记录且不删源码 |
| T40 | 全部页面截图及 DMG 安装 | 两种外观均通过 Unslop 实际审查；macOS 14+ 可运行 |

## 16. 明确不开发范围

多根目录、实时目录监听、收藏及手动排序、列表视图切换、Git Pull/Push/Commit/状态/本地分支切换、IDE 快捷打开、数据库连接测试或查询修改、生产 Jenkins 构建、其他人员构建历史同步、自动分支列表、持久化临时分支、整项目复制、原始文本历史、配置文件导入导出、SQLite 备份恢复、源码删除、独立已移除项目恢复列表、自研浏览器扩展、内嵌 WKWebView、多语言、Mac App Store 发布。单个构建日志导出及粘贴文本快速识别仍保留。

## 17. 已确认规则追溯（74 项）

| 编号 | 选择 | 确认内容 |
|---|---|---|
| Q01 | A | 单个项目根目录 |
| Q02 | A | 一项目一卡，API/Admin API 合并 |
| Q03 | B | 启动扫描＋手动刷新 |
| Q04 | A | 名称匹配即展示，非 Git 提示 |
| Q05 | A | 目录删除保留配置，标记缺失 |
| Q06 | C | 可仅创建项目配置 |
| Q07 | A | Clone 局部成功保留，失败重试 |
| Q08 | A | 只移除管理记录，源码保留，扫描排除 |
| Q09 | A | 系统 Git 凭据 |
| Q10 | A | 仅 Clone |
| Q11 | B | 识别预览确认保存 |
| Q12 | A | 全量覆盖（具体范围由 Q52 细化） |
| Q13 | A | 不保存原始文本 |
| Q14 | A | 支持自定义资源 |
| Q15 | A | 固定测试、生产 |
| Q16 | B | 同类型数据库不限数量 |
| Q17 | B | 改显示名不自动改目录 |
| Q18 | C | 自动获取 Job、匹配、手动修正 |
| Q19 | B | 独立及全部构建 |
| Q20 | A | 全部构建并行 |
| Q21 | A | 手动填写分支 |
| Q22 | C | 默认分支、允许临时修改、不再确认；默认持久化规则以 Q55 为准 |
| Q23 | C | 不检查本地代码 |
| Q24 | B | 退出后远端继续，重启恢复 |
| Q25 | A | 仅监控本软件触发的构建 |
| Q26 | A | 取消排队和停止构建 |
| Q27 | B | 界面状态及 macOS 通知 |
| Q28 | C | 内置脚本，外部可覆盖 |
| Q29 | C | 每个任务最近 100 次 |
| Q30 | A | 排队/运行时禁止本软件重复提交 |
| Q31 | A | 测试构建直接执行，不确认 |
| Q32 | C | 浏览器自动填写并登录 |
| Q33 | A | 默认明文展示 |
| Q34 | A | 原始多行复制格式 |
| Q35 | B | 不支持整项目复制 |
| Q36 | A | 不支持 IDE 快捷打开 |
| Q37 | A | 不支持数据库连接测试 |
| Q38 | A | 不备份 |
| Q39 | A | 不支持项目配置文件导入导出 |
| Q40 | A | 自适应 Grid |
| Q41 | A | 按项目名称排序 |
| Q42 | B | macOS 14+ |
| Q43 | A | 中文简体 |
| Q44 | A | 自用原生 App/DMG |
| Q45 | A | 所有页面、弹窗 Unslop 审查 |
| Q46 | C | 系统/浅色/暗黑，立即生效、持久化 |
| Q47 | B | Chrome/Safari，AppleScript，由用户选 |
| Q48 | B | 四种内置适配器＋各地址自定义路径/选择器 |
| Q49 | A | 验证码或失败保留页面、人工处理 |
| Q50 | A | 每次新标签页 |
| Q51 | A | 仅配置不创建任何文件夹 |
| Q52 | B | 覆盖访问地址、Git、数据库、Jenkins 服务；有效关联保留 Job/参数/历史/本地目录/自定义资源 |
| Q53 | B | 无恢复列表，新增项目解除排除 |
| Q54 | A | 全部构建跳过未配置 Job 并提示 |
| Q55 | A | 每次默认 test，临时分支不保存 |
| Q56 | B | 首页和详情均支持独立/全部构建 |
| Q57 | A | 外部脚本须兼容参数及 JSON Lines |
| Q58 | A | 仅防本软件重复，不查他人构建 |
| Q59 | A | 退出停止本地监控，远端继续，重启恢复 |
| Q60 | B | basic/form 可配置，默认 basic，不自动切换 |
| Q61 | B | 数据库复制无分类标题（Q63 例外） |
| Q62 | A | MySQL 每实例一个复制按钮，包含所有库 |
| Q63 | B | 测试 Redis 首行 #redis（database: 10），随后地址、密码 |
| Q64 | C | 新根目录同名匹配，旧配置未匹配仍保留 |
| Q65 | A | 删除项目及本地构建记录/日志，不删除远端构建 |
| Q66 | B | 设置与工具栏均提供三态外观 |
| Q67 | A | 活动构建禁止删除项目，结束或停止后才删除 |
| Q68 | A | 更换根目录依据实际文件夹名匹配 |
| Q69 | A | 根 URL + 完整 Job Name 一致保留；账号、密码、View 变更不影响；根地址变更重新配置 |
| Q70 | A | 全部构建跳过本软件活动 Job，执行其余并提示 |
| Q71 | B | 全局浏览器默认＋单地址覆盖 |
| Q72 | A | Git 地址变化只更新 SQLite，不改 origin、不重新 Clone |
| Q73 | B | macOS 系统命令＋Swift helper，不要求 jq/python3 |
| Q74 | A | API/Admin API 各一个，多候选显示冲突并手工指定 |

补充已确认规则：默认构建分支固定为 `test`；密码明文保存；所有复制成功反馈 2 秒；测试一键构建使用 Shell；生产信息复制；原生 Swift、SQLite、Unslop。

## 18. 交付说明

需求确认结束，无必须再次选择的阻塞事项。实现中的技术保护（如 UNKNOWN 防重、活动任务配置保护、旧 Job 身份隔离、初始浏览器可修改默认值）已明确标为技术设计，不扩大业务功能。实际 Jenkins 版本、反向代理、插件参数、登录表单、浏览器权限与 macOS 安装环境必须联调。当前文档不包含完成的软件、改造后的脚本或实际服务测试结果。开发时若真实环境出现无法遵守已确认规则的阻塞，应报告具体证据，不能静默修改业务规则。
