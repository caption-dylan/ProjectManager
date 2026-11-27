import Foundation

/// V1 portable JSON only. Explicit decoding excludes machine paths, IDs and settings.
public struct ConfigurationImport: Sendable {
  public let scope: ConfigurationExportScope
  let projects: [PortableProject]

  public static func decode(_ data: Data) throws -> Self {
    guard data.count <= 32 * 1024 * 1024 else { throw PMError("配置文件超过 32 MB") }
    let file: Envelope
    do { file = try JSONDecoder().decode(Envelope.self, from: data) }
    catch { throw PMError("配置 JSON 格式不正确或缺少必要字段，请使用 ProjectManager 导出的文件") }
    guard file.format == "ProjectManager.configuration", file.version == 1,
          let scope = ConfigurationExportScope(rawValue: file.scope), !file.projects.isEmpty else {
      throw PMError("不支持的配置格式、版本或导出范围，或文件没有项目")
    }
    for (i, p) in file.projects.enumerated() {
      guard !p.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !p.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw PMError("第 \(i+1) 个项目名称无效") }
      guard Set(p.git.map(\.type)).count == p.git.count,
        p.git.allSatisfy({ RepoType(rawValue: $0.type) != nil && gitKey($0.gitURL) != nil }) else { throw PMError("第 \(i+1) 个项目 Git 地址或类型无效、重复") }
      let envs = p.databases.map(\.environment) + p.endpoints.map(\.environment) + p.resources.map(\.environment) + p.jenkins.map(\.environment)
      guard envs.allSatisfy({ ["TEST", "PROD"].contains($0) && scope.includes($0) }),
        p.jenkins.allSatisfy({ $0.environment == "TEST" }) else { throw PMError("第 \(i+1) 个项目包含导出范围以外的配置") }
      let slots = p.jenkins.flatMap(\.jobs).map(\.type)
      guard Set(slots).count == slots.count, slots.allSatisfy({ RepoType(rawValue: $0) != nil }) else { throw PMError("第 \(i+1) 个项目 Jenkins Job 类型无效或重复") }
    }
    return Self(scope: scope, projects: file.projects)
  }
  public static func read(from url: URL) throws -> Self {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
    return try decode(data)
  }
  /// Match literally (except surrounding whitespace); don't conflate different transports,
  /// hosts, credentials or case-sensitive repository paths.
  static func gitKey(_ raw: String) -> String? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }), ConfigurationExport.remoteGitURL(value) else { return nil }
    return value
  }
  private struct Envelope: Decodable {
    let format: String, version: Int, scope: String, projects: [PortableProject]
  }
  struct PortableProject: Decodable, Sendable {
    let name: String, remark: String
    let git: [Git], databases: [Database], endpoints: [Web], jenkins: [Service], resources: [Resource]
    func draft() -> ProjectDraft {
      var d = ProjectDraft(); d.name = name; d.remark = remark
      for g in git { if let t = RepoType(rawValue: g.type) { d.git[t] = g.gitURL.trimmingCharacters(in: .whitespacesAndNewlines) } }
      d.databases = databases.map { $0.model() }; d.endpoints = endpoints.map { $0.model() }
      d.servers = jenkins.map { $0.model() }; d.resources = resources.map { $0.model() }
      return d
    }
  }
  struct Git: Decodable, Sendable { let type: String, gitURL: String }
  struct Login: Decodable, Sendable {
    let enabled: Bool; let path: String, username: String, password: String, submit: String
    func model() -> LoginConfig {
      var l = LoginConfig(); l.enabled = enabled; l.path = path; l.username = username; l.password = password; l.submit = submit; return l
    }
  }
  struct Database: Decodable, Sendable {
    struct SchemaRow: Decodable, Sendable { let name: String, label: String }
    let environment: String, type: String, name: String, host: String, port: Int, username: String, password: String
    let schemas: [SchemaRow], remark: String, extra: [String: String], index: Int?
    func model() -> DBResource {
      var d = DBResource(); d.environment = environment; d.type = type; d.name = name; d.host = host; d.port = port
      d.username = username; d.password = password; d.schemas = schemas.map { Schema(name: $0.name, label: $0.label) }
      d.remark = remark; d.extra = extra.filter { ["jdbcURL", "authSource", "protocol"].contains($0.key) }; d.index = index; return d
    }
  }
  struct Web: Decodable, Sendable {
    let environment: String, type: String, name: String, url: String, username: String, password: String, browser: String, login: Login, remark: String
    func model() -> Endpoint {
      var e = Endpoint(type: type); e.environment = environment; e.name = name; e.url = url; e.username = username; e.password = password
      e.browser = browser; e.login = login.model(); e.remark = remark; return e
    }
  }
  struct Resource: Decodable, Sendable {
    let environment: String, name: String, content: String, remark: String
    func model() -> CustomResource {
      var r = CustomResource(); r.environment = environment; r.name = name; r.content = content; r.remark = remark; return r
    }
  }
  struct Service: Decodable, Sendable {
    let environment: String, baseURL: String, viewURL: String, username: String, password: String, auth: String, allowHTTP: Bool, browser: String, login: Login, jobs: [Job]
    func model() -> Server {
      var s = Server(); s.baseURL = baseURL; s.viewURL = viewURL; s.username = username; s.password = password; s.auth = auth; s.allowHTTP = allowHTTP
      s.browser = browser; s.login = login.model(); return s
    }
  }
  struct Job: Decodable, Sendable {
    let type: String, name: String, branchEnabled: Bool, branchParameter: String, branchPrefix: String, timeouts: [String: Int], parameters: [JenkinsParameter]
  }
}

public struct ConfigurationImportPreview: Equatable, Sendable {
  public struct Row: Identifiable, Equatable, Sendable {
    public let id: Int
    public let importedName: String
    public let existingID: Int64?
    public let existingName: String?
    public let hasGit: Bool
  }
  public struct Candidate: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    public let folder: String
  }
  public let scope: ConfigurationExportScope
  public let rows: [Row]
  public let candidates: [Candidate]
  public let manualBindings: [Int: Int64]

  /// Apply explicit choices to the original automatic preview only. No writes.
  public func applyingManualBindings(_ bindings: [Int: Int64]) throws -> Self {
    guard manualBindings.isEmpty else { throw PMError("请从原始匹配结果选择手动绑定") }
    var used = Set(rows.compactMap(\.existingID))
    var result = rows
    for (index, target) in bindings.sorted(by: { $0.key < $1.key }) {
      guard let position = rows.firstIndex(where: { $0.id == index }), rows[position].existingID == nil else {
        throw PMError("仅未匹配项目可以手动绑定")
      }
      guard let candidate = candidates.first(where: { $0.id == target }) else { throw PMError("手动绑定的项目已不存在") }
      guard used.insert(target).inserted else { throw PMError("同一个本地项目不能被多个导入项目覆盖") }
      let row = rows[position]
      result[position] = .init(id: row.id, importedName: row.importedName, existingID: target,
                               existingName: candidate.name, hasGit: row.hasGit)
    }
    return .init(scope: scope, rows: result, candidates: candidates, manualBindings: bindings)
  }
  public var overwriteCount: Int { rows.filter { $0.existingID != nil }.count }
  public var createCount: Int { rows.count - overwriteCount }
  public var noGitCount: Int { rows.filter { !$0.hasGit }.count }
}
