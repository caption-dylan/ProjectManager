# CLI 快捷入口 — V0.4.0 增量需求

## 需求变更

用户新增三个纯图标按钮：进入当前位置、进入 test 分支（checkout + pull）、进入 master 分支（checkout + pull）；系统设置支持默认 CLI 客户端。此项最新需求对 Q10 的“仅 Clone”作有限例外，不影响其余 74 项已确认规则。原 V1.3 文件保留用于追溯。

## 行为

| SF Symbol | 行为 |
|---|---|
| terminal | 进入对应仓库路径，不变更分支，不拉取，启动所选 CLI |
| t.square | 进入对应仓库路径，git checkout test、git pull，成功后启动所选 CLI |
| m.square | 进入对应仓库路径，git checkout master、git pull，成功后启动所选 CLI |

首页项目卡片和详情代码仓库页按仓库分别显示，不自动对两个仓库同时执行。仅配置项目没有有效目录时不可操作；非 Git 目录只允许当前位置操作。若项目没有仓库记录但存在有效项目目录，保留单个项目根目录入口。终端内保留所有 Git 错误输出。使用 && 而非 &，执行前验证确切 Git 工作树根目录；checkout 使用 -- 消除路径歧义，确认实际分支后再 pull。不强制丢弃本地修改，不自动 stash，失败后不启动 CLI；若 checkout 成功但 pull 失败，终端停留在切换后的分支供处理。使用原有 Git 认证及本地配置，不改 origin。与 Jenkins 默认构建分支 test 相互独立。

## 设置

`default_terminal`（TERMINAL/ITERM2）、`default_cli`（SHELL/CODEX/CLAUDE/GEMINI/CUSTOM）、`custom_cli_command` 保存在既有 app_settings 表中，不增加表。仅执行用户在设置中明确输入的自定义命令，不执行导入文本中的命令。首次打开需授予 macOS 自动化权限；所选 CLI 必须已安装并可从终端 PATH 找到。默认 Terminal + Shell。支持 zsh/Bash 兼容 Shell。

## 验收

- API 和 Admin API 进入正确目录，路径含中文、空格、单引号不被解析为命令。
- 当前位置保留当前分支；test/master 切换并拉取真实本地远程仓库，成功后才执行 CLI 命令。
- checkout 冲突、pull 失败、错误仓库根目录时不启动 CLI；目录缺失及路径越界拒绝。
- 设置保存后重启仍保持，老数据库迁移兼容。
- 真机验收：两种终端的 AppleScript、CLI 实际启动、三个图标的浅色/暗黑布局、悬停提示、辅助功能标签。Linux 无 macOS SDK，暂未完成。
