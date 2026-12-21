import CSQLite
import Foundation

public struct PMError: LocalizedError, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
public enum SQLValue: Sendable, Equatable {
  case null
  case integer(Int64)
  case text(String)
  public var string: String? {
    switch self {
    case .text(let v): return v
    case .integer(let v): return String(v)
    case .null: return nil
    }
  }
  public var int: Int64? { string.flatMap(Int64.init) }
}
public typealias SQLRow = [String: SQLValue]
final class SQLiteConnection {
  private var db: OpaquePointer?
  init(path: String) throws {
    guard
      sqlite3_open_v2(
        path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        == SQLITE_OK
    else {
      if let db { sqlite3_close(db) }
      throw PMError("无法打开 SQLite")
    }
    do {
      try executeScript(
        "PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL;")
      let version = try rows("PRAGMA user_version").first?["user_version"]?.int ?? -1
      if version == 0 {
        guard let url = Bundle.module.url(forResource: "001_init", withExtension: "sql") else {
          throw PMError("初始化 SQL 不存在")
        }
        try executeScript(String(contentsOf: url, encoding: .utf8))
      } else if !(1...6).contains(version) {
        throw PMError("不支持的数据库版本 \(version)")
      }
      if version < 2 {
        try executeScript("BEGIN IMMEDIATE; ALTER TABLE jenkins_job ADD COLUMN branch_prefix TEXT NOT NULL DEFAULT ''; PRAGMA user_version=2; COMMIT;")
      }
      if version < 3 {
        try transaction {
          try run("ALTER TABLE project ADD COLUMN is_archived INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0,1))")
          try run("CREATE INDEX idx_project_archive_name ON project(is_archived,name COLLATE NOCASE,id)")
          try run("PRAGMA user_version=3")
        }
      }
      if version < 4 {
        try transaction {
          try run("ALTER TABLE project_repository ADD COLUMN manual_path TEXT NOT NULL DEFAULT ''")
          try run("PRAGMA user_version=4")
        }
      }
      if version < 5 { try migrateRepositorySlots() }
      if version < 6 {
        guard let url = Bundle.module.url(forResource: "006_repository_visibility", withExtension: "sql") else {
          throw PMError("仓库显示状态迁移 SQL 不存在")
        }
        try executeScript(String(contentsOf: url, encoding: .utf8))
      }
    } catch {
      sqlite3_close(db)
      db = nil
      throw error
    }
  }
  /// Rebuild only the three constrained tables. Preserve IDs, foreign keys,
  /// AUTOINCREMENT high-water marks, indexes, Job parameters and build records.
  private func migrateRepositorySlots() throws {
    try executeScript("PRAGMA foreign_keys=OFF")
    defer { try? executeScript("PRAGMA foreign_keys=ON") }
    try transaction {
      for (table, column) in [("project_repository", "type"), ("jenkins_job", "repository_type"), ("jenkins_build_record", "repository_type_snapshot")] {
        guard let original = try rows("SELECT sql FROM sqlite_master WHERE type='table' AND name=?", [.text(table)]).first?.s("sql") else {
          throw PMError("仓库数据迁移缺少表")
        }
        let previous = "\(column) IN ('API','ADMIN_API')"
        guard original.contains(previous) else { throw PMError("仓库数据迁移约束不匹配") }
        let next = previous + " OR (substr(\(column),1,4)='API:' AND length(\(column))>4) OR (substr(\(column),1,10)='ADMIN_API:' AND length(\(column))>10)"
        let temp = table + "_v5"
        let indexes = try rows("SELECT sql FROM sqlite_master WHERE type='index' AND tbl_name=? AND sql IS NOT NULL", [.text(table)]).map { $0.s("sql") }
        let sequence = try rows("SELECT seq FROM sqlite_sequence WHERE name=?", [.text(table)]).first?.n("seq") ?? 0
        let create = original.replacingOccurrences(of: "CREATE TABLE " + table, with: "CREATE TABLE " + temp)
          .replacingOccurrences(of: "CREATE TABLE \"" + table + "\"", with: "CREATE TABLE " + temp)
          .replacingOccurrences(of: previous, with: next)
        guard create != original, create.contains("CREATE TABLE " + temp) else { throw PMError("仓库数据迁移建表失败") }
        try executeScript(create)
        try run("INSERT INTO \(temp) SELECT * FROM \(table)")
        try run("DROP TABLE \(table)")
        try run("ALTER TABLE \(temp) RENAME TO \(table)")
        for index in indexes { try executeScript(index) }
        if sequence > 0 {
          try run("INSERT INTO sqlite_sequence(name,seq) SELECT ?,? WHERE NOT EXISTS(SELECT 1 FROM sqlite_sequence WHERE name=?)", [.text(table), .integer(sequence), .text(table)])
          try run("UPDATE sqlite_sequence SET seq=MAX(seq,?) WHERE name=?", [.integer(sequence), .text(table)])
        }
      }
      guard try rows("PRAGMA foreign_key_check").isEmpty else { throw PMError("仓库数据迁移外键检查失败") }
      try run("PRAGMA user_version=5")
    }
  }
  deinit { sqlite3_close(db) }
  private func error() -> PMError { PMError(String(cString: sqlite3_errmsg(db))) }
  func executeScript(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
  }
  func rows(_ sql: String, _ bindings: [SQLValue] = []) throws -> [SQLRow] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw error() }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_bind_parameter_count(stmt) == Int32(bindings.count) else {
      throw PMError("SQL 参数数量错误")
    }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (i, v) in bindings.enumerated() {
      let index = Int32(i + 1)
      let rc: Int32
      switch v {
      case .null: rc = sqlite3_bind_null(stmt, index)
      case .integer(let n): rc = sqlite3_bind_int64(stmt, index, n)
      case .text(let s):
        rc = s.withCString { sqlite3_bind_text(stmt, index, $0, Int32(s.utf8.count), transient) }
      }
      guard rc == SQLITE_OK else { throw error() }
    }
    var result: [SQLRow] = []
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        var row: SQLRow = [:]
        for i in 0..<sqlite3_column_count(stmt) {
          let key = String(cString: sqlite3_column_name(stmt, i))
          if sqlite3_column_type(stmt, i) == SQLITE_NULL {
            row[key] = .null
          } else if sqlite3_column_type(stmt, i) == SQLITE_INTEGER {
            row[key] = .integer(sqlite3_column_int64(stmt, i))
          } else if let p = sqlite3_column_text(stmt, i) {
            row[key] = .text(
              String(
                decoding: UnsafeBufferPointer(start: p, count: Int(sqlite3_column_bytes(stmt, i))),
                as: UTF8.self))
          }
        }
        result.append(row)
      default: throw error()
      }
    }
  }
  @discardableResult func run(_ sql: String, _ args: [SQLValue] = []) throws -> Int64 {
    _ = try rows(sql, args)
    return sqlite3_last_insert_rowid(db)
  }
  func transaction<T>(_ body: () throws -> T) throws -> T {
    try executeScript("BEGIN IMMEDIATE")
    do {
      let value = try body()
      try executeScript("COMMIT")
      return value
    } catch {
      try? executeScript("ROLLBACK")
      throw error
    }
  }
}
extension Dictionary where Key == String, Value == SQLValue {
  func s(_ key: String) -> String { self[key]?.string ?? "" }
  func n(_ key: String) -> Int64 { self[key]?.int ?? 0 }
}
