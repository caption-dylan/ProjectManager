import Foundation
#if os(macOS)
import Darwin
#endif

/// NiceDB CLI protocol 1. No shell, temporary credential files, or direct database access.
public struct NiceDBImportPlan: Sendable {
  public let group: String
  public let count: Int
  public let payload: Data
  public let warnings: [String]

  public static func make(projectName: String, databases: [DBResource], environment: String,
                          only: UUID? = nil) throws -> Self {
    let group = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !group.isEmpty, ["TEST", "PROD"].contains(environment) else {
      throw PMError("项目名称或数据库环境无效。")
    }
    struct Candidate {
      let db: DBResource
      let schema: String
      let base: String
    }
    func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    var candidates: [Candidate] = []
    for db in databases {
      var schemas: [String] = []
      if db.type.uppercased() == "REDIS" {
        schemas = [String(db.index ?? 0)]
      } else {
        var seen = Set<String>()
        schemas = db.schemas.map { trim($0.name) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        if schemas.isEmpty { schemas = [""] }
      }
      let defaultName = group + "-" + db.type.lowercased() + (db.environment == "TEST" ? "-test" : "")
      let name = trim(db.name).isEmpty ? defaultName : trim(db.name)
      for schema in schemas {
        let base = schemas.count > 1 ? "\(name)-\(schema)" : name
        candidates.append(Candidate(db: db, schema: schema, base: base))
      }
    }
    // Calculate labels across the project so individual and batch imports use the same names.
    let frequencies = Dictionary(grouping: candidates, by: { $0.base.lowercased() }).mapValues { $0.count }
    let selected = candidates.filter { $0.db.environment == environment && (only == nil || $0.db.id == only) }
    guard !selected.isEmpty else { throw PMError("当前环境没有可同步的数据库。") }
    var records: [[String: Any]] = []
    var warnings = Set<String>()
    for (offset, c) in selected.enumerated() {
      let db = c.db
      let driver = db.type.lowercased()
      let host = trim(db.host).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      guard ["mysql", "redis", "mongodb", "clickhouse"].contains(driver) else {
        throw PMError("第 \(offset + 1) 条连接的数据库类型暂不支持 NiceDB 同步。")
      }
      guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || "/@?#,\\".contains($0) }),
            (1...65535).contains(db.port), driver != "redis" || (db.index ?? 0) >= 0 else {
        throw PMError("第 \(offset + 1) 条连接的主机、端口或 Redis DB Index 无效，请先编辑项目。")
      }
      let env = environment == "TEST" ? "development" : "production"
      var name = c.base
      if frequencies[c.base.lowercased(), default: 0] > 1 {
        name += " [\(env) \(host):\(db.port)"
        if !c.schema.isEmpty { name += "/\(c.schema)" }
        if !db.username.isEmpty { name += " · \(db.username)" }
        name += "]"
      }
      var record: [String: Any] = ["name": name, "environment": env]
      if driver == "redis" {
        // Native Redis target uses an integer DB index, not a SQL schema string.
        record["target"] = ["driver": driver, "host": host, "port": db.port,
          "database": db.index ?? 0, "user": db.username, "tls": "disable", "ca_file": NSNull(),
          "ssh": NSNull(), "mode": ["kind": "single"]] as [String: Any]
      } else if driver == "mongodb", let auth = db.extra["authSource"], !trim(auth).isEmpty {
        record["target"] = ["driver": driver, "host": host, "port": db.port,
          "database": c.schema, "user": db.username, "tls": "disable", "ca_file": NSNull(),
          "ssh": NSNull(), "srv": false, "auth_source": trim(auth), "options": ""] as [String: Any]
      } else {
        record["driver"] = driver
        record["tls"] = "disable"
        record["host"] = host
        record["port"] = db.port
        if !c.schema.isEmpty { record["database"] = c.schema }
        if !db.username.isEmpty { record["user"] = db.username }
        if driver == "clickhouse" {
          let proto = trim(db.extra["protocol"] ?? "").lowercased()
          if proto == "https" {
            warnings.insert("ClickHouse 原配置为 HTTPS；按同步规则关闭 TLS，端口保持原值，请在 NiceDB 核对连接是否可用。")
          }
          if !proto.isEmpty && !["http", "https"].contains(proto) {
            warnings.insert("ClickHouse 非 HTTP(S) 协议未同步，需在 NiceDB 核对驱动配置。")
          }
          if !db.jdbcURL.isEmpty {
            warnings.insert("ClickHouse 完整 JDBC URL 未传入；仅同步结构化主机、端口、库名、凭据（TLS 按同步规则关闭），请核对额外 JDBC 参数。")
          }
        }
      }
      if !db.password.isEmpty { record["password"] = db.password }
      records.append(record)
    }
    let payload = try JSONSerialization.data(withJSONObject: records, options: [.sortedKeys])
    guard payload.count <= 16 * 1024 * 1024 else { throw PMError("同步内容超过 NiceDB CLI 的 16 MiB 输入限制。") }
    return Self(group: group, count: records.count, payload: payload, warnings: warnings.sorted())
  }
}

public struct NiceDBSyncReport: Sendable {
  public let created: Int
  public let updated: Int
  public let skipped: Int
  public let failed: Int
  public let warnings: [String]
  public var message: String {
    var lines = ["新增 \(created) · 更新 \(updated) · 跳过 \(skipped) · 失败 \(failed)"]
    if skipped > 0 { lines.append("重复连接已保留原配置（包括环境、TLS、密码和原分组），不会覆盖或移动。") }
    if failed > 0 { lines.append("部分导入失败，成功项已保留。请检查 NiceDB 中的连接配置后再同步。") }
    lines += warnings
    return lines.joined(separator: "\n")
  }
}

public enum NiceDBCLI {
  public static func executable(configuredPath: String) throws -> URL {
    let fm = FileManager.default
    let custom = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let home = fm.homeDirectoryForCurrentUser.path
    let paths: [String]
    if !custom.isEmpty {
      paths = [(custom as NSString).expandingTildeInPath]
    } else {
      let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        .map(String.init).filter { $0.hasPrefix("/") }.map { $0 + "/nicedb-cli" }
      paths = [home + "/.local/bin/nicedb-cli", "/opt/homebrew/bin/nicedb-cli", "/usr/local/bin/nicedb-cli"] + envPaths
    }
    for path in paths where path.hasPrefix("/") && fm.isExecutableFile(atPath: path) {
      var directory: ObjCBool = false
      if fm.fileExists(atPath: path, isDirectory: &directory), !directory.boolValue {
        return URL(fileURLWithPath: path)
      }
    }
    throw PMError(custom.isEmpty ? "找不到 nicedb-cli，请在系统设置 → NiceDB 选择 CLI 可执行文件。" : "配置的 NiceDB CLI 路径不可执行，请在系统设置中重新选择。")
  }

  private struct Envelope: Decodable {
    let protocolVersion: Int
    let success: Bool
    let code: String
    let data: ResultData?
  }
  private struct ResultData: Decodable {
    let protocolVersion: Int?
    let created: Int?
    let updated: Int?
    let skipped: Int?
    let failed: Int?
  }
  private struct Response {
    let status: Int32
    let envelope: Envelope?
  }
  private static func run(_ executable: URL, arguments: [String], input: Data? = nil) throws -> Response {
    let process = Process()
    let stdout = Pipe()
    let stdin = Pipe()
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    #if os(macOS)
    _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    #endif
    do { try process.run() } catch { throw PMError("无法启动 NiceDB CLI，请检查文件路径及执行权限。") }
    let writer = stdin.fileHandleForWriting
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .utility).async {
      defer { try? writer.close(); group.leave() }
      if let input { try? writer.write(contentsOf: input) }
    }
    // Drain stdout concurrently with stdin writing to prevent pipe-buffer deadlocks.
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    group.wait()
    guard process.terminationReason == .exit else {
      throw PMError("NiceDB CLI 异常终止，写入结果未知；请先核对 NiceDB 配置和凭据，不要自动重试。")
    }
    return Response(status: process.terminationStatus, envelope: try? JSONDecoder().decode(Envelope.self, from: data))
  }
  private static func failure(_ response: Response) -> PMError {
    switch response.status {
    case 5: return PMError("NiceDB 配置正在使用（CONFIG_BUSY）。请正常退出 NiceDB GUI（Command+Q）及其他 CLI 后重新同步，不要删除锁文件。")
    case 8: return PMError("NiceDB 需要人工恢复（RECOVERY_REQUIRED）。停止重试，检查配置和 Keychain。")
    case 6: return PMError("NiceDB 凭据授权或确认不足，请检查系统 Keychain 及 NiceDB 配置。")
    case 4: return PMError("NiceDB 存在重复名称、端点或分组歧义，请检查已有连接。")
    case 2: return PMError("NiceDB CLI 拒绝了输入或命令，请核对 CLI 版本及数据库字段。")
    case 3: return PMError("NiceDB 找不到指定记录，请检查配置。")
    default: return PMError("NiceDB CLI 未确认成功（退出码 \(response.status)）。请检查配置路径、权限或协议；写入结果未知时先核对再重试。")
    }
  }
  public static func check(configuredPath: String) throws {
    let url = try executable(configuredPath: configuredPath)
    try checkVersion(url)
  }
  private static func checkVersion(_ url: URL) throws {
    let response = try run(url, arguments: ["version", "--json"])
    guard response.status == 0 else { throw failure(response) }
    guard let e = response.envelope, e.success, e.code == "OK", e.protocolVersion == 1, e.data?.protocolVersion == 1 else {
      throw PMError("NiceDB CLI 协议不兼容，需要 protocolVersion 1 的 CLI。")
    }
  }
  public static func sync(_ plan: NiceDBImportPlan, configuredPath: String) throws -> NiceDBSyncReport {
    let url = try executable(configuredPath: configuredPath)
    try checkVersion(url)
    let response = try run(url, arguments: ["connection", "import", "--stdin", "--group", plan.group,
      "--conflict", "skip", "--json"], input: plan.payload)
    guard response.status == 0 || response.status == 9 else { throw failure(response) }
    guard let e = response.envelope, e.protocolVersion == 1, let d = e.data,
          let created = d.created, let updated = d.updated, let skipped = d.skipped, let failed = d.failed,
          [created, updated, skipped, failed].allSatisfy({ $0 >= 0 && $0 <= plan.count }),
          created + updated + skipped + failed == plan.count,
          (response.status == 0 && e.success && e.code == "OK" && failed == 0) || (response.status == 9 && !e.success && failed > 0) else {
      throw PMError("NiceDB CLI 返回了无法确认的批次结果；请先检查 NiceDB 中的连接，不要自动重试。")
    }
    return NiceDBSyncReport(created: created, updated: updated, skipped: skipped, failed: failed, warnings: plan.warnings)
  }
}
