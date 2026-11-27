# 0.4.1 需求增量

首页固定单列 Grid，每行一个项目。原 API / Admin API 测试构建行右侧依次保留分支输入、构建状态图标、日志图标并追加 CLI 的终端、T、M 图标；不额外创建仓库操作行。全部构建使用图标。状态及操作说明通过 tooltip / accessibility 提供。

系统设置默认终端提供 Terminal、iTerm2、Ghostty 三项，默认 CLI 设置独立保留。Ghostty 采用新实例启动，避免已有实例忽略初始命令；使用系统 zsh 登录交互 Shell，结束后进入交互 Shell，失败不执行后续 CLI 并显示错误。需已安装 Ghostty，尚未真机验证。

实现参考：https://ghostty.org/docs/config/reference （-e / initial-command）。

验收：调整窗口宽度后始终一行一个项目；首页仅一组原有 API / Admin API 构建行；各图标操作对应仓库，悬停提示正确；构建运行时禁用重复提交；切换 Ghostty 后重启设置保持，三个 CLI 图标正确进入目标目录，test/master 按顺序 checkout/pull，失败后停留终端。上述 macOS 界面与真实 Ghostty 验收待真机执行。
