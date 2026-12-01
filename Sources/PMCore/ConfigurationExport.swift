import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum ConfigurationExportScope: String, CaseIterable, Identifiable, Sendable {
  case all = "ALL", test = "TEST", production = "PROD"
  public var id: String { rawValue }
  public var title: String {
    switch self { case .all: return "导出全部"; case .test: return "导出测试环境"; case .production: return "导出生产环境" }
  }
  func includes(_ environment: String) -> Bool { self == .all || rawValue == environment }
}

/// Explicit portable allowlist. Never encode the persisted Project, Repository,
/// ProjectDraft or BuildRecord directly: they contain machine-specific paths and IDs.
public enum ConfigurationExport {
  static func remoteGitURL(_ value: String) -> Bool {
    if let u = URLComponents(string: value), let scheme = u.scheme?.lowercased(),
       ["https", "http", "ssh", "git"].contains(scheme), let host = u.host, !host.isEmpty { return true }
    // SCP syntax (including host:path); exclude local paths, file URLs and drive letters.
    return value.range(of: #"^(?:[^\s/@:]+@)?(?:\[[0-9A-Fa-f:]+\]|[^\s/:]+):[^\s].*$"#, options: .regularExpression) != nil
      && !value.lowercased().hasPrefix("file:") && !value.contains("://") && !value.contains("\\")
      && value.range(of: #"^[A-Za-z]:"#, options: .regularExpression) == nil
  }
  private static func login(_ l: LoginConfig) -> [String: Any] {
    ["enabled": l.enabled, "path": l.path, "username": l.username, "password": l.password, "submit": l.submit]
  }
  static func project(_ d: ProjectDraft, bindings: [JenkinsBinding], scope: ConfigurationExportScope) -> [String: Any] {
    let git: [[String: Any]] = RepoType.ordered(d.git.keys).compactMap { type in
      guard let url = d.git[type], remoteGitURL(url) else { return nil }
      return ["type": type.rawValue, "gitURL": url]
    }
    let databases: [[String: Any]] = d.databases.filter { scope.includes($0.environment) }.map { db in
      var result: [String: Any] = ["environment": db.environment, "type": db.type, "name": db.name,
        "host": db.host, "port": db.port, "username": db.username, "password": db.password,
        "schemas": db.schemas.map { ["name": $0.name, "label": $0.label] }, "remark": db.remark,
        "extra": db.extra.filter { ["jdbcURL", "authSource", "protocol"].contains($0.key) }]
      if let index = db.index { result["index"] = index }
      return result
    }
    let endpoints: [[String: Any]] = d.endpoints.filter { scope.includes($0.environment) }.map { e in
      ["environment": e.environment, "type": e.type, "name": e.name, "url": e.url,
       "username": e.username, "password": e.password, "browser": e.browser, "login": login(e.login), "remark": e.remark]
    }
    let resources: [[String: Any]] = d.resources.filter { scope.includes($0.environment) }.map { r in
      ["environment": r.environment, "name": r.name, "content": r.content, "remark": r.remark]
    }
    // Jenkins is test-only. Associate committed Job configurations with their server,
    // not importedJobs (which are transient parser candidates and do not hold all fields).
    let jenkins: [[String: Any]] = scope.includes("TEST") ? d.servers.map { s in
      let jobs: [[String: Any]] = bindings.filter { $0.server.baseURL == s.baseURL }.map { b in
        ["type": b.type.rawValue, "name": b.name, "branchEnabled": b.branchEnabled,
         "branchParameter": b.branchParameter, "branchPrefix": b.branchPrefix, "timeouts": b.timeouts,
         "parameters": b.parameters.map { ["name": $0.name, "type": $0.type, "value": $0.value, "options": $0.options] as [String: Any] }]
      }
      return ["environment": "TEST", "baseURL": s.baseURL, "viewURL": s.viewURL,
              "username": s.username, "password": s.password, "auth": s.auth, "allowHTTP": s.allowHTTP,
              "browser": s.browser, "login": login(s.login), "jobs": jobs]
    } : []
    return ["name": d.name, "remark": d.remark, "git": git, "databases": databases,
            "endpoints": endpoints, "jenkins": jenkins, "resources": resources]
  }
  static func encode(_ projects: [[String: Any]], scope: ConfigurationExportScope) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["format": "ProjectManager.configuration", "version": 1,
      "scope": scope.rawValue, "projects": projects], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }
  public static func filename(projectName: String?, scope: ConfigurationExportScope) -> String {
    let raw = projectName ?? "全部项目"
    let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
    let safe = raw.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    return "\(String((safe.isEmpty ? "项目" : safe).prefix(100)))-配置-\(scope.rawValue).json"
  }
  /// The export contains credentials. Stage in a private directory and atomically
  /// rename a 0600 file into place, even when replacing an existing export.
  public static func write(_ data: Data, to destination: URL) throws {
    let fm = FileManager.default
    let folder = destination.deletingLastPathComponent().appendingPathComponent(".projectmanager-export-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: folder) }
    let staged = folder.appendingPathComponent("config.json")
    guard fm.createFile(atPath: staged.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw PMError("无法创建导出文件") }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
    try data.write(to: staged)
    guard rename(staged.path, destination.path) == 0 else { throw PMError("无法写入导出文件，请检查目标目录权限") }
  }
}
