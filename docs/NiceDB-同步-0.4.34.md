# NiceDB CLI 同步（V0.4.40 更新）

## 安装与使用

在 NiceDB Fork 源码目录执行用户手册中的 `cargo build --release --locked -p nd-cli --bin nicedb-cli`，然后 `./scripts/install-cli.sh`。默认路径 `~/.local/bin/nicedb-cli`。也可以直接选择 Fork 的 `target/release/nicedb-cli`。系统设置 → NiceDB → 检测 CLI（仅协议 V1，不访问配置库）。

正常退出 NiceDB GUI（Command+Q），打开项目详情，进入测试或生产环境，在数据库区域选择全部同步，或按连接单条同步。完成后重新打开 NiceDB。只处理已保存资源。

## 调用契约

- `nicedb-cli version --json`
- `nicedb-cli connection import --stdin --group <项目名称> --conflict update --json`
- 参数数组直接调用，JSON 输入通过 stdin，stdout 独立解析，原始 stderr 丢弃以避免泄露密码。无 Shell、无临时凭据文件、无远程连接测试、无自动重试/强制退出 NiceDB。
- `TEST` → `development`，`PROD` → `production`；分组是根目录下项目名，不创建多层路径。缺失连接名沿用项目名-类型[-test]。多个库名拆分，连接名附加库名。同一项目内重复名称附加环境和端点信息，单条与批量使用一致的规则。
- Redis 用原生 single target，database 为整数；MongoDB 明确 authSource 时用原生 target；ClickHouse 仅使用结构化连接字段，所有新连接明确使用 TLS disable，不自动修改端口；原 ClickHouse HTTPS 配置会提示核对。关闭 TLS 后仅建议在可信网络使用。完整 JDBC 及未建模的高级参数不能无损同步。
- 不存在则新增；存在则更新。名称不变时 IP、端口、账号、密码变化仍可匹配原记录，空密码显式清除原凭据。所有同步记录均禁用 TLS。先读取分组和连接列表，再使用 `--dry-run` 验证全批，更新仅允许同项目根分组、同环境、同驱动匹配项；实际导入使用预检返回的 UUID 防止重定向到另一条记录。预检失败不写入。NiceDB 的匹配键为全局名称、端点，跨项目/环境冲突拒绝更新；不绕过生产降级保护。对于同名连接使用旧端点后缀而无法唯一匹配的情形，阻止新增并要求设置唯一名称、核对旧记录。不支持原子跨 CLI 调用锁，预检至写入期间应避免其他客户端同时修改配置。
- 退出码 5：GUI 或其他 CLI 占用；8：停止重试、人工恢复；9：部分失败，保留成功项；其他错误仅显示脱敏提示。批次结果同时校验协议、状态和数量，未知结果先人工核对。同步不自动取消正在写入的 CLI。

## 验证

`swift test --filter NiceDBSyncTests` 包含 JSON 映射、密码精确保留、单条/批量名称、各驱动、无效字段、模拟 CLI 新增/更新/跨项目冲突/重复匹配/部分失败/忙/恢复/协议不匹配/错误输出等测试。模拟 CLI 使用 Python 3（仅开发测试），应用无需 Python。真实 NiceDB CLI 二进制、GUI、Keychain 及 macOS SwiftUI 编译未在 Linux 验证。
