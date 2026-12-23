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
    guard !group.isEmpty, ["TEST", "PROD", "ALL"].contains(environment) else {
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
    let selected = candidates.filter {
      (environment == "ALL" || $0.db.environment == environment) && (only == nil || $0.db.id == only)
    }
    guard selected.allSatisfy({ ["TEST", "PROD"].contains($0.db.environment) }) else {
      throw PMError("数据库环境无效，尚未同步。")
    }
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
      let env = db.environment == "TEST" ? "development" : "production"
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
      } else if driver == "mongodb" {
        let auth = trim(db.extra["authSource"] ?? "")
        record["target"] = ["driver": driver, "host": host, "port": db.port,
          "database": c.schema, "user": db.username, "tls": "disable", "ca_file": NSNull(),
          "ssh": NSNull(), "srv": false, "auth_source": auth.isEmpty ? c.schema : auth, "options": ""] as [String: Any]
      } else {
        record["driver"] = driver
        record["tls"] = "disable"
        record["host"] = host
        record["port"] = db.port
        // Explicit empty values replace stale saved settings too.
        record["database"] = c.schema
        record["user"] = db.username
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
      // An empty password explicitly clears the old NiceDB credential slot.
      record["password"] = db.password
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
    if skipped > 0 { lines.append("存在未更新的连接，请核对 NiceDB CLI 版本及同步结果。") }
    if failed > 0 { lines.append("部分导入失败，成功项已保留。请检查 NiceDB 中的连接配置后再同步。") }
    lines += warnings
    return lines.joined(separator: "\n")
  }
}

/// One temporary CLI request per schema (the CLI accepts exactly one connection).
public struct NiceDBTestPlan: Sendable {
  public struct Entry: Sendable {
    public let label: String
    public let payload: Data
  }
  public let entries: [Entry]
  public let warnings: [String]

  public static func make(database: DBResource) throws -> Self {
    // Reuse the sync mapping, including Redis index, MongoDB authSource and explicit TLS disable.
    // Temporary tests do not require a saved project name or an existing NiceDB connection.
    let plan = try NiceDBImportPlan.make(projectName: "临时连接测试", databases: [database],
                                       environment: database.environment, only: database.id)
    guard let rows = try JSONSerialization.jsonObject(with: plan.payload) as? [[String: Any]],
          !rows.isEmpty else { throw PMError("无法生成临时连接测试配置。") }
    let entries = try rows.map { row -> Entry in
      let target = (row["target"] as? [String: Any]) ?? row
      let label = (target["database"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        ?? (target["database"] as? Int).map { "DB \($0)" } ?? "默认库"
      return Entry(label: label, payload: try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]))
    }
    return Self(entries: entries, warnings: plan.warnings.map {
      $0.replacingOccurrences(of: "同步", with: "测试").replacingOccurrences(of: "在 NiceDB 核对", with: "核对")
    })
  }
}

public struct NiceDBTestReport: Sendable {
  public struct Item: Sendable {
    public let label: String
    public let success: Bool
    public let reason: String
  }
  public let items: [Item]
  public let warnings: [String]
  public var failed: Int { items.filter { !$0.success }.count }
  public var message: String {
    (["不使用 TLS · 成功 \(items.count - failed) / \(items.count) · 失败 \(failed)"]
      + items.map { "\($0.label)：\($0.success ? "连接成功" : $0.reason)" }
      + warnings).joined(separator: "\n")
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
    let results: [ImportItem]?
  }
  private struct ImportItem: Decodable {
    let index: Int
    let action: String
    let connection: ConnectionSummary?
  }
  private struct ConnectionSummary: Decodable {
    let id: String
    let name: String
    let folder: String?
    let environment: String
    let driver: String
  }
  private struct FolderSummary: Decodable {
    let id: String
    let name: String
    let parent: String?
  }
  private struct ListEnvelope<Item: Decodable>: Decodable {
    let protocolVersion: Int
    let success: Bool
    let code: String
    let data: [Item]?
  }
  // Import results have a different item shape; decode test responses separately.
  private struct TestEnvelope: Decodable {
    let protocolVersion: Int
    let success: Bool
    let code: String
    let data: TestData?
  }
  private struct TestData: Decodable {
    let total: Int
    let failed: Int
    let results: [TestItem]
  }
  private struct TestItem: Decodable {
    let success: Bool
    let code: String
  }
  private struct Response {
    let status: Int32
    let envelope: Envelope?
    let testEnvelope: TestEnvelope?
    let raw: Data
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
    return Response(status: process.terminationStatus,
                    envelope: try? JSONDecoder().decode(Envelope.self, from: data),
                    testEnvelope: try? JSONDecoder().decode(TestEnvelope.self, from: data), raw: data)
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
  private static func testReason(_ code: String) -> String {
    // Only known, sanitized reason categories may reach the UI.
    switch code {
    case "AUTH_FAILED": return "认证失败（AUTH_FAILED）"
    case "TLS_FAILED": return "TLS 协商失败（TLS_FAILED）"
    case "ROUTE_FAILED": return "网络路由失败（ROUTE_FAILED）"
    case "INITIALIZATION_FAILED": return "初始化失败（INITIALIZATION_FAILED）"
    case "TIMEOUT": return "连接超时（TIMEOUT）"
    case "KEYCHAIN_ERROR": return "凭据错误（KEYCHAIN_ERROR）"
    default: return "连接失败（CONNECTION_FAILED）"
    }
  }

  public static func test(_ plan: NiceDBTestPlan, configuredPath: String) throws -> NiceDBTestReport {
    let url = try executable(configuredPath: configuredPath)
    try checkVersion(url)
    var items: [NiceDBTestReport.Item] = []
    for entry in plan.entries {
      let response: Response
      do {
        response = try run(url, arguments: ["connection", "test", "--stdin", "--timeout", "15", "--json"],
                           input: entry.payload)
      } catch {
        throw PMError("无法执行 NiceDB 临时连接测试，请检查 CLI 路径及运行状态。")
      }
      if response.status == 2 {
        throw PMError("NiceDB CLI 拒绝临时测试命令或连接参数，请升级至支持临时连接测试的版本并核对数据库配置。")
      }
      guard let envelope = response.testEnvelope, envelope.protocolVersion == 1,
            let data = envelope.data, data.total == 1,
            data.results.count == 1, let item = data.results.first,
            (response.status == 0 && envelope.success && envelope.code == "OK" && data.failed == 0 && item.success)
              || (response.status == 7 && !envelope.success && envelope.code == "TEST_FAILED" && data.failed == 1 && !item.success)
      else { throw PMError("NiceDB CLI 未返回有效的临时连接测试结果，请检查 CLI 版本及运行状态。") }
      items.append(.init(label: entry.label, success: item.success,
                         reason: item.success ? "" : testReason(item.code)))
    }
    return NiceDBTestReport(items: items, warnings: plan.warnings)
  }

  private static func readList<Item: Decodable>(_ url: URL, arguments: [String],
                                                as type: Item.Type) throws -> [Item] {
    let response = try run(url, arguments: arguments)
    guard response.status == 0 else { throw failure(response) }
    guard let e = try? JSONDecoder().decode(ListEnvelope<Item>.self, from: response.raw),
          e.protocolVersion == 1, e.success, e.code == "OK", let data = e.data else {
      throw PMError("无法核对 NiceDB 已有连接，请检查 CLI 版本；尚未同步。")
    }
    return data
  }

  /// NiceDB matches globally by name/endpoint. Preview first, restrict updates to the
  /// selected project and environment, and pin the resulting IDs for the actual import.
  private static func checkedImportPayload(_ plan: NiceDBImportPlan, url: URL,
                                           arguments: [String]) throws -> Data {
    let folders = try readList(url, arguments: ["folder", "list", "--json"], as: FolderSummary.self)
    let existing = try readList(url, arguments: ["connection", "list", "--json"], as: ConnectionSummary.self)
    func fold(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    let groups = folders.filter { $0.parent == nil && fold($0.name) == fold(plan.group) }
    guard groups.count <= 1 else { throw PMError("NiceDB 存在同名项目分组，无法安全同步。") }
    let groupID = groups.first?.id
    let preview = try run(url, arguments: arguments + ["--dry-run"], input: plan.payload)
    if preview.status == 9 {
      throw PMError("NiceDB 更新预检失败（名称、端点冲突、生产环境保护或连接配置无效），尚未同步。")
    }
    guard preview.status == 0 else { throw failure(preview) }
    guard let e = preview.envelope, e.protocolVersion == 1, e.success, e.code == "OK",
          let d = e.data, d.failed == 0, d.skipped == 0,
          let created = d.created, let updated = d.updated,
          created >= 0, updated >= 0, created + updated == plan.count,
          let items = d.results, items.count == plan.count,
          var rows = try JSONSerialization.jsonObject(with: plan.payload) as? [[String: Any]],
          rows.count == plan.count else {
      throw PMError("NiceDB 未返回有效的更新预检结果，尚未同步。")
    }
    var seenIndices = Set<Int>()
    var seenIDs = Set<String>()
    var conflicts: [String] = []
    for item in items {
      guard rows.indices.contains(item.index), seenIndices.insert(item.index).inserted,
            let connection = item.connection, UUID(uuidString: connection.id) != nil,
            seenIDs.insert(connection.id).inserted,
            let name = rows[item.index]["name"] as? String,
            let environment = rows[item.index]["environment"] as? String,
            fold(connection.name) == fold(name), connection.environment == environment else {
        throw PMError("NiceDB 连接匹配不唯一或预检结果无效，尚未同步。")
      }
      let old = existing.filter { $0.id == connection.id }
      switch item.action {
      case "updated":
        guard old.count == 1 else {
          conflicts.append("连接「\(connection.name)」：无法在现有列表中唯一确认该记录")
          break
        }
        var differences: [String] = []
        if groupID == nil || old[0].folder != groupID {
          let owner = old[0].folder.map { id in folders.first { $0.id == id }?.name ?? "未知分组" } ?? "未分组"
          differences.append("所在分组：\(owner)（当前项目：\(plan.group)）")
        }
        if old[0].environment != environment {
          differences.append("环境：\(old[0].environment)（当前：\(environment)）")
        }
        if old[0].driver != connection.driver {
          differences.append("驱动：\(old[0].driver)（当前：\(connection.driver)）")
        }
        if !differences.isEmpty {
          conflicts.append("连接「\(old[0].name)」：" + differences.joined(separator: "；"))
        }
      case "created":
        guard old.isEmpty else { throw PMError("NiceDB 预检连接 ID 冲突，尚未同步。") }
        // Older duplicate labels include the endpoint. If it changed, do not silently
        // create a duplicate when an old label with the same base still exists.
        if let suffix = name.range(of: " [\(environment) ") {
          let prefix = fold(String(name[..<suffix.upperBound]))
          if existing.contains(where: { $0.folder == groupID && $0.environment == environment
                                        && fold($0.name).hasPrefix(prefix) }) {
            throw PMError("存在使用旧地址区分的同名数据库，请为连接设置唯一名称并核对 NiceDB 旧记录后再同步。")
          }
        }
      default: throw PMError("NiceDB 更新预检返回未知操作，尚未同步。")
      }
      rows[item.index]["id"] = connection.id
    }
    guard conflicts.isEmpty else {
      throw PMError("已阻止覆盖以下 NiceDB 连接，本次未同步任何数据：\n" + conflicts.joined(separator: "\n")
                    + "\n请在 NiceDB 中核对，或修改本项目的连接名称和地址后重试。")
    }
    let payload = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
    guard payload.count <= 16 * 1024 * 1024 else { throw PMError("同步内容超过 NiceDB CLI 的 16 MiB 输入限制。") }
    return payload
  }

  public static func sync(_ plan: NiceDBImportPlan, configuredPath: String) throws -> NiceDBSyncReport {
    let url = try executable(configuredPath: configuredPath)
    try checkVersion(url)
    let arguments = ["connection", "import", "--stdin", "--group", plan.group,
      "--conflict", "update", "--json"]
    let payload = try checkedImportPayload(plan, url: url, arguments: arguments)
    let response = try run(url, arguments: arguments, input: payload)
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
