import Foundation

public struct JenkinsEvent: Codable, Sendable {
  public var event: String
  public var queueId: Int64? = nil, buildNumber: Int64? = nil, startOffset: Int64? = nil,
    offset: Int64? = nil
  public var queueUrl: String? = nil, buildUrl: String? = nil, message: String? = nil,
    result: String? = nil, code: String? = nil
  public init(_ event: String) { self.event = event }
}
public struct JenkinsParameter: Codable, Identifiable, Sendable, Equatable {
  // UI identity must stay stable while the editable parameter name changes.
  public let id = UUID()
  private enum CodingKeys: String, CodingKey { case name, type, value, options, branchPrefixHint }
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.name == rhs.name && lhs.type == rhs.type && lhs.value == rhs.value && lhs.options == rhs.options
  }
  public var name: String, type: String, value: String, options: [String]
  public var branchPrefixHint: String? = nil
  public init(name: String, type: String = "STRING", value: String = "", options: [String] = []) {
    self.name = name
    self.type = type
    self.value = value
    self.options = options
  }
}
/// Infer a dedicated branch field from the current Job, never a previous Job's metadata.
public enum JenkinsBranchDetection {
  public static func candidates(_ parameters: [JenkinsParameter]) -> [JenkinsParameter] {
    parameters.filter {
      $0.name.lowercased().contains("branch") || $0.type.contains("GitParameter")
    }
  }
  public static func prefixHint(defaultValue: String, choices: [String]) -> String? {
    if defaultValue.hasPrefix("origin/") || (!choices.isEmpty && choices.allSatisfy { $0.hasPrefix("origin/") }) { return "origin/" }
    if !defaultValue.isEmpty || !choices.isEmpty { return "" }
    return nil
  }
  public static func wireValue(_ branch: String, prefix: String) -> String {
    let value = branch.isEmpty ? "test" : branch
    return prefix.isEmpty || value.hasPrefix(prefix) ? value : prefix + value
  }
  public static func parameterName(_ parameters: [JenkinsParameter], preferred: String? = nil) -> String? {
    if let preferred, parameters.contains(where: { $0.name == preferred }) { return preferred }
    let matches = candidates(parameters)
    return matches.count == 1 ? matches[0].name : nil
  }
}
public struct RemoteJob: Identifiable, Sendable {
  public var id: String { name }
  public let name: String
  public let url: String
}
public struct JenkinsBinding: Identifiable, Sendable {
  public let id: Int64, projectID: Int64, serverID: Int64
  public let type: RepoType, name: String, server: Server, branchEnabled: Bool,
    branchParameter: String
  public let parameters: [JenkinsParameter], timeouts: [String: Int]
  public var branchPrefix: String = ""
  public func matchesExecutionConfiguration(_ other: Self) -> Bool {
    id == other.id && projectID == other.projectID && serverID == other.serverID && type == other.type
      && name == other.name && server.baseURL == other.server.baseURL
      && server.username == other.server.username && server.password == other.server.password
      && server.auth == other.server.auth && server.allowHTTP == other.server.allowHTTP
      && branchEnabled == other.branchEnabled && branchParameter == other.branchParameter
      && branchPrefix == other.branchPrefix && parameters == other.parameters && timeouts == other.timeouts
  }
  public func wireBranch(_ branch: String) -> String {
    branchEnabled ? JenkinsBranchDetection.wireValue(branch, prefix: branchPrefix) : ""
  }
}
public struct BuildRecord: Identifiable, Sendable, Equatable {
  public let id: Int64, jobID: Int64, projectID: Int64, queueID: Int64?, number: Int64?,
    offset: Int64
  public let projectName: String, type: RepoType, serverURL: String, jobName: String,
    queueURL: String, buildURL: String, branch: String, status: String, logPath: String,
    error: String, time: String
  public let active: Bool
  public func withLogOffset(_ offset: Int64) -> Self {
    Self(id: id, jobID: jobID, projectID: projectID, queueID: queueID, number: number,
      offset: offset, projectName: projectName, type: type, serverURL: serverURL,
      jobName: jobName, queueURL: queueURL, buildURL: buildURL, branch: branch,
      status: status, logPath: logPath, error: error, time: time, active: active)
  }
}
/// The same remote identity is used by the database's active-build constraint
/// and the dashboard's busy state. A retired binding must not hide its record.
public enum BuildRecordSelection {
  public static func blockingRecord(for binding: JenkinsBinding, in records: [BuildRecord]) -> BuildRecord? {
    records.first { $0.active && $0.serverURL == binding.server.baseURL && $0.jobName == binding.name }
  }
  public static func record(projectID: Int64, type: RepoType, binding: JenkinsBinding?, in records: [BuildRecord]) -> BuildRecord? {
    if let binding, let blocking = blockingRecord(for: binding, in: records) { return blocking }
    let own = records.filter { $0.projectID == projectID && $0.type == type }
    if let active = own.first(where: { $0.active }) { return active }
    if let binding, let latest = own.first(where: { $0.jobID == binding.id }) { return latest }
    return own.first
  }
  /// Allow several authentication/HTTP requests before declaring a submission
  /// unconfirmed. This is not a remote cancellation or permission to resubmit.
  public static func submissionWaitSeconds(requestTimeout: Int, connectTimeout: Int) -> Int {
    let request = min(3600, max(1, requestTimeout))
    let connect = min(3600, max(1, connectTimeout))
    return max(120, 4 * request + 2 * connect + 30)
  }
}
/// The dashboard only needs these fields; log offsets, error text and URLs do
/// not change its layout or action state. Full records remain available to logs.
public struct DashboardBuildRecord: Equatable, Sendable {
  public let id: Int64, jobID: Int64, projectID: Int64
  public let type: RepoType, serverURL: String, jobName: String, status: String
  public let active: Bool
  public init(_ record: BuildRecord) {
    id = record.id; jobID = record.jobID; projectID = record.projectID
    type = record.type; serverURL = record.serverURL; jobName = record.jobName
    status = record.status; active = record.active
  }
}

/// Preserves newest-first order and the cross-project remote lock. Build the
/// indexes once per state change, then perform constant-time card lookups.
public struct BuildRecordIndex: Sendable {
  private struct RemoteJobKey: Hashable, Sendable {
    let serverURL: String
    let jobName: String
  }
  private struct Slot: Hashable, Sendable {
    let projectID: Int64
    let type: RepoType
  }
  private struct SlotJob: Hashable, Sendable {
    let slot: Slot
    let jobID: Int64
  }
  private struct Execution: Hashable, Sendable {
    let projectID: Int64
    let jobID: Int64
    let remote: RemoteJobKey
  }
  private let byProject: [Int64: [BuildRecord]]
  private let activeByRemoteJob: [RemoteJobKey: BuildRecord]
  private let activeBySlot: [Slot: BuildRecord]
  private let latestBySlot: [Slot: BuildRecord]
  private let latestBySlotJob: [SlotJob: BuildRecord]
  private let latestByExecution: [Execution: BuildRecord]
  private let activeTypesByProject: [Int64: Set<RepoType>]

  public init(_ records: [BuildRecord] = []) {
    byProject = Dictionary(grouping: records, by: \.projectID)
    var active: [RemoteJobKey: BuildRecord] = [:]
    var activeSlots: [Slot: BuildRecord] = [:]
    var slots: [Slot: BuildRecord] = [:]
    var jobs: [SlotJob: BuildRecord] = [:]
    var executions: [Execution: BuildRecord] = [:]
    var types: [Int64: Set<RepoType>] = [:]
    for record in records {
      let remote = RemoteJobKey(serverURL: record.serverURL, jobName: record.jobName)
      let slot = Slot(projectID: record.projectID, type: record.type)
      let job = SlotJob(slot: slot, jobID: record.jobID)
      let execution = Execution(projectID: record.projectID, jobID: record.jobID, remote: remote)
      if slots[slot] == nil { slots[slot] = record }
      if jobs[job] == nil { jobs[job] = record }
      if executions[execution] == nil { executions[execution] = record }
      if record.active {
        if active[remote] == nil { active[remote] = record }
        if activeSlots[slot] == nil { activeSlots[slot] = record }
        types[record.projectID, default: []].insert(record.type)
      }
    }
    activeByRemoteJob = active; activeBySlot = activeSlots; latestBySlot = slots
    latestBySlotJob = jobs; latestByExecution = executions; activeTypesByProject = types
  }

  public func records(projectID: Int64) -> [BuildRecord] { byProject[projectID] ?? [] }

  public func activeTypes(projectID: Int64) -> Set<RepoType> { activeTypesByProject[projectID] ?? [] }

  public func blockingRecord(for binding: JenkinsBinding) -> BuildRecord? {
    activeByRemoteJob[RemoteJobKey(serverURL: binding.server.baseURL, jobName: binding.name)]
  }

  public func currentStatus(for binding: JenkinsBinding) -> String {
    latestByExecution[Execution(projectID: binding.projectID, jobID: binding.id,
      remote: RemoteJobKey(serverURL: binding.server.baseURL, jobName: binding.name))]?.status ?? ""
  }

  public func record(projectID: Int64, type: RepoType, binding: JenkinsBinding?) -> BuildRecord? {
    if let binding, let blocking = blockingRecord(for: binding) { return blocking }
    let slot = Slot(projectID: projectID, type: type)
    if let active = activeBySlot[slot] { return active }
    if let binding, let latest = latestBySlotJob[SlotJob(slot: slot, jobID: binding.id)] { return latest }
    return latestBySlot[slot]
  }
}

/// Equatable input for a single card row. The full binding is retained for
/// actions, but never use random Server UUIDs or log progress in equality.
public struct DashboardBuildRow: Identifiable, Equatable, Sendable {
  public let type: RepoType
  public let repository: Repository?
  public let binding: JenkinsBinding?
  public let latest: DashboardBuildRecord?
  public let blocking: DashboardBuildRecord?
  public let currentStatus: String
  public let launching: Bool
  public let launchFailed: Bool
  public var id: RepoType { type }
  public var busy: Bool { blocking != nil || launching }
  public var pending: Bool { launching && blocking == nil }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    let sameBinding: Bool
    switch (lhs.binding, rhs.binding) {
    case (nil, nil): sameBinding = true
    case let (a?, b?): sameBinding = a.matchesExecutionConfiguration(b)
    default: sameBinding = false
    }
    return lhs.type == rhs.type && lhs.repository == rhs.repository && sameBinding
      && lhs.latest == rhs.latest && lhs.blocking == rhs.blocking
      && lhs.currentStatus == rhs.currentStatus && lhs.launching == rhs.launching
      && lhs.launchFailed == rhs.launchFailed
  }

  public static func make(projectID: Int64, repositories: [Repository], bindings: [JenkinsBinding],
                          index: BuildRecordIndex, launching: Set<Int64>, failed: Set<Int64>,
                          hiddenRepositoryTypes: Set<RepoType> = []) -> [Self] {
    let repoByType = Dictionary(repositories.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
    let bindingByType = Dictionary(bindings.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
    let slots = RepoType.ordered(Array(repoByType.keys) + Array(bindingByType.keys) + Array(index.activeTypes(projectID: projectID)))
    return slots.map { type in
      let binding = bindingByType[type]
      return Self(type: type, repository: repoByType[type], binding: binding,
        latest: index.record(projectID: projectID, type: type, binding: binding).map(DashboardBuildRecord.init),
        blocking: binding.flatMap { index.blockingRecord(for: $0) }.map(DashboardBuildRecord.init),
        currentStatus: binding.map { index.currentStatus(for: $0) } ?? "",
        launching: binding.map { launching.contains($0.id) } ?? false,
        launchFailed: binding.map { failed.contains($0.id) } ?? false)
    }.filter { !hiddenRepositoryTypes.contains($0.type) || $0.busy }
  }
}

public struct JenkinsResponse {
  public let status: Int, headers: [String: String], data: Data
  public var json: [String: Any] {
    get throws {
      guard let d = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw PMError("Jenkins 返回非对象 JSON")
      }
      return d
    }
  }
}
public final class JenkinsClient {
  let server: Server, root: URL, temp: URL, cookie: URL
  let connect: Int, timeout: Int
  var crumb: (String, String)?
  public init(_ server: Server, connect: Int = 10, timeout: Int = 60) throws {
    self.server = server
    self.connect = connect
    self.timeout = timeout
    let canonical = try ImportParser.canonicalRoot(server.baseURL)
    guard let u = URL(string: canonical),
      u.scheme == "https" || (u.scheme == "http" && server.allowHTTP)
    else { throw PMError("HTTP 连接需要显式允许") }
    guard !server.username.isEmpty, !server.password.isEmpty,
      ["basic", "form"].contains(server.auth)
    else { throw PMError("认证配置不完整") }
    root = u
    temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    cookie = temp.appendingPathComponent("cookies")
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    guard FileManager.default.createFile(
      atPath: cookie.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
      try? FileManager.default.removeItem(at: temp)
      throw PMError("无法创建 Jenkins 会话文件")
    }
  }
  deinit { try? FileManager.default.removeItem(at: temp) }
  public func url(_ path: String) throws -> URL {
    guard let u = URL(string: root.absoluteString + path) else { throw PMError("无效 Jenkins 路径") }
    return try trusted(u.absoluteString)
  }
  public func trusted(_ value: String, relativeTo: URL? = nil) throws -> URL {
    guard let u = URL(string: value, relativeTo: relativeTo ?? root)?.absoluteURL,
      u.scheme == root.scheme, u.host?.lowercased() == root.host?.lowercased(),
      (u.port ?? (u.scheme == "https" ? 443 : 80))
        == (root.port ?? (root.scheme == "https" ? 443 : 80)), u.user == nil, u.password == nil,
      u.fragment == nil,
      u.path == root.path || u.path.hasPrefix(root.path + "/") || root.path.isEmpty
    else { throw PMError("拒绝不可信 Jenkins 地址") }
    return u
  }
  public func jobURL(_ name: String) throws -> URL {
    let parts = name.components(separatedBy: "/")
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
      throw PMError("Job 路径无效")
    }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    return try url(
      parts.map { "/job/" + ($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "") }
        .joined() + "/")
  }
  private func quoted(_ s: String) -> String {
    "\""
      + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
      .replacingOccurrences(of: "\t", with: "\\t") + "\""
  }
  public func request(
    _ address: URL, post: Bool = false, fields: [(String, String)] = [], csrf: Bool = true
  ) throws -> JenkinsResponse {
    let u = try trusted(address.absoluteString)
    let h = temp.appendingPathComponent("headers")
    let b = temp.appendingPathComponent("body")
    let cfg = temp.appendingPathComponent("config")
    var config = "url = \(quoted(u.absoluteString))\n"
    if server.auth == "basic" {
      config += "user = \(quoted(server.username + ":" + server.password))\n"
    }
    if post, csrf, let crumb { config += "header = \(quoted(crumb.0 + ": " + crumb.1))\n" }
    if post {
      config += "request = \"POST\"\n"
      for (k, v) in fields {
        guard !k.isEmpty, !k.contains("="), !k.contains("@"), !k.contains("\n"), !k.contains("\r")
        else { throw PMError("参数名称非法") }
        config += "data-urlencode = \(quoted(k + "=" + v))\n"
      }
    }
    try Data(config.utf8).write(to: cfg)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cfg.path)
    defer { try? FileManager.default.removeItem(at: cfg) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    p.arguments = [
      "-q", "--silent", "--show-error", "--connect-timeout", String(connect), "--max-time",
      String(timeout), "--cookie", cookie.path, "--cookie-jar", cookie.path, "--dump-header",
      h.path, "--output", b.path, "--config", cfg.path,
    ]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw PMError("网络请求失败 (curl \(p.terminationStatus))") }
    let raw = String(decoding: try Data(contentsOf: h), as: UTF8.self)
    var status = 0
    var headers: [String: String] = [:]
    for line in raw.components(separatedBy: .newlines) {
      if line.hasPrefix("HTTP/") {
        status = Int(line.split(separator: " ").dropFirst().first ?? "") ?? 0
        headers = [:]
      } else if let i = line.firstIndex(of: ":") {
        headers[String(line[..<i]).lowercased()] = line[line.index(after: i)...].trimmingCharacters(
          in: .whitespaces)
      }
    }
    return JenkinsResponse(status: status, headers: headers, data: try Data(contentsOf: b))
  }
  func get(_ u: URL) throws -> [String: Any] {
    let r = try request(u)
    guard r.status == 200 else { throw PMError("Jenkins GET HTTP \(r.status)") }
    return try r.json
  }
  public func authenticate() throws {
    if server.auth == "form" {
      let login = try url("/login")
      let r = try request(login)
      guard r.status == 200 else { throw PMError("登录页面 HTTP \(r.status)") }
      let f = try JenkinsForm.parse(String(decoding: r.data, as: UTF8.self))
      let action = try trusted(f.action, relativeTo: login)
      guard action.path.hasSuffix("/j_spring_security_check") else {
        throw PMError("不支持的 Jenkins 登录表单")
      }
      let response = try request(
        action, post: true,
        fields: f.fields.filter { !["j_username", "j_password"].contains($0.0) } + [
          ("j_username", server.username), ("j_password", server.password),
        ], csrf: false)
      guard [200, 302, 303].contains(response.status) else {
        throw PMError("表单登录 HTTP \(response.status)")
      }
    }
    let r = try request(url("/whoAmI/api/json"))
    guard r.status == 200, let j = try? r.json, j["authenticated"] as? Bool == true,
      j["anonymous"] as? Bool != true, j["name"] as? String == server.username
    else { throw PMError("认证失败 HTTP \(r.status)，请检查认证方式及账号") }
    let c = try request(url("/crumbIssuer/api/json"))
    if c.status == 404 {
      crumb = nil
    } else {
      guard c.status == 200, let j = try? c.json, let k = j["crumbRequestField"] as? String,
        let v = j["crumb"] as? String, !k.isEmpty,
        k.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
        !v.contains("\n"), !v.contains("\r")
      else { throw PMError("CSRF 获取失败 HTTP \(c.status)") }
      crumb = (k, v)
    }
  }
  public func jobs() throws -> [RemoteJob] {
    var result: [RemoteJob] = []
    var seen = Set<String>()
    func visit(_ base: URL, depth: Int) throws {
      guard depth < 20, seen.insert(base.absoluteString).inserted else { return }
      let q = try api(base, "jobs[name,fullName,url,buildable]")
      let list = try get(q)["jobs"] as? [[String: Any]] ?? []
      for j in list {
        guard let raw = j["url"] as? String else { continue }
        let u = try trusted(raw)
        if j["buildable"] as? Bool == true {
          let name = j["fullName"] as? String ?? jobName(from: u)
          result.append(.init(name: name, url: u.absoluteString))
        } else if j["buildable"] == nil {
          try visit(u, depth: depth + 1)
        }
      }
    }
    try visit(server.viewURL.isEmpty ? root : trusted(server.viewURL), depth: 0)
    return result.sorted { $0.name < $1.name }
  }
  func jobName(from u: URL) -> String {
    let p = u.pathComponents
    return p.indices.filter { $0 > 0 && p[$0 - 1] == "job" }.map { p[$0] }.joined(separator: "/")
  }
  func api(_ base: URL, _ tree: String? = nil) throws -> URL {
    var u = URLComponents(
      url: base.appendingPathComponent("api/json"), resolvingAgainstBaseURL: false)!
    if let tree { u.queryItems = [.init(name: "tree", value: tree)] }
    return u.url!
  }
  public func parameters(_ name: String) throws -> [JenkinsParameter] {
    let j = try get(api(jobURL(name)))
    return Self.definitions(j)
  }
  static func definitions(_ j: [String: Any]) -> [JenkinsParameter] {
    (j["property"] as? [[String: Any]] ?? []).flatMap {
      $0["parameterDefinitions"] as? [[String: Any]] ?? []
    }.compactMap { p in
      guard let n = p["name"] as? String else { return nil }
      let type = p["type"] as? String ?? p["_class"] as? String ?? "STRING"
      if type.contains("FileParameter") { return nil }
      let v = (p["defaultParameterValue"] as? [String: Any])?["value"]
      let s = type.contains("Password") ? "" : (v.map { String(describing: $0) } ?? "")
      let branch = n.lowercased().contains("branch") || type.contains("GitParameter")
      let choices = p["choices"] as? [String] ?? []
      var parameter = JenkinsParameter(
        name: n, type: type,
        value: type.contains("Boolean") ? ((v as? Bool == true) ? "true" : "false") : s,
        options: branch ? [] : choices)
      if branch { parameter.branchPrefixHint = JenkinsBranchDetection.prefixHint(defaultValue: s, choices: choices) }
      return parameter
    }
  }
  // The queue response comes from the configured server. A reverse proxy may advertise
  // a different origin. Never request that origin; verify the expected local build's queueId.
  func verifiedBuild(jobURL: URL, queue: Int64, executable: [String: Any]) throws -> (Int64, URL) {
    guard let n = (executable["number"] as? NSNumber)?.int64Value, n >= 0,
      let raw = executable["url"] as? String, let advertised = URL(string: raw)
    else { throw PMError("远程构建标识无效") }
    let expected = try trusted(jobURL.appendingPathComponent(String(n)).absoluteString)
    guard ["http", "https"].contains(advertised.scheme?.lowercased() ?? ""), advertised.host != nil,
      advertised.user == nil, advertised.password == nil, advertised.fragment == nil, advertised.query == nil
    else { throw PMError("远程构建地址格式无效") }

    // Never follow an advertised URL. Reverse proxies can rewrite both origin
    // and context path (also in build history after a fast failure).
    // Compare encoded paths for the fast path: decoding %2F can obscure segment boundaries.
    let trim = CharacterSet(charactersIn: "/")
    let advertisedPath = URLComponents(url: advertised, resolvingAgainstBaseURL: false)?.percentEncodedPath
    let expectedPath = URLComponents(url: expected, resolvingAgainstBaseURL: false)?.percentEncodedPath
    if let advertisedPath, let expectedPath,
      advertisedPath.trimmingCharacters(in: trim) == expectedPath.trimmingCharacters(in: trim),
      (try? trusted(raw)) != nil {
      return (n, expected)
    }

    // A path/origin mismatch is not by itself a build failure. Query only the
    // configured Job's canonical build URL and require BOTH identifiers.
    // This proves ownership even if the advertised path has been rewritten;
    // an unrelated Job/queue cannot be monitored or stopped on this evidence.
    let detail = try get(api(expected, "number,queueId"))
    guard (detail["number"] as? NSNumber)?.int64Value == n,
      (detail["queueId"] as? NSNumber)?.int64Value == queue else {
      throw PMError("拒绝不可信 Jenkins 地址：无法核实构建编号与原队列的关联")
    }
    return (n, expected)
  }
  // Only the queue identifier is extracted from a proxy-advertised address.
  // All authenticated requests remain on the configured origin.
  func submissionQueue(_ location: String?, jobURL: URL) throws -> (Int64, URL) {
    guard let location, !location.isEmpty else {
      throw PMError("Jenkins 已响应提交，但未返回 Location 队列地址。请关联已确认的构建编号。")
    }
    let base = URL(string: root.absoluteString + "/")!
    guard let advertised = URL(string: location, relativeTo: base)?.absoluteURL,
      ["http", "https"].contains(advertised.scheme ?? ""), advertised.host != nil,
      advertised.user == nil, advertised.password == nil, advertised.query == nil, advertised.fragment == nil,
      let id = Int64(advertised.lastPathComponent), id >= 0
    else { throw PMError("Jenkins 返回的队列地址格式无效，请关联构建编号。") }
    let expected = try url("/queue/item/\(id)/")
    let slash = CharacterSet(charactersIn: "/")
    let path = advertised.path.trimmingCharacters(in: slash)
    let expectedPath = expected.path.trimmingCharacters(in: slash)
    guard path == expectedPath || path == "queue/item/\(id)" else {
      throw PMError("Jenkins 返回的地址不是有效队列路径，请关联构建编号。")
    }
    if path == expectedPath, (try? trusted(advertised.absoluteString)) != nil { return (id, expected) }
    // For a rewritten host/context, require evidence from the configured Jenkins.
    let response = try request(url("/queue/item/\(id)/api/json"))
    if response.status == 200 {
      let detail = try response.json
      guard (detail["id"] as? NSNumber)?.int64Value == id else { throw PMError("队列编号无法核实") }
      if let task = detail["task"] as? [String: Any], let raw = task["url"] as? String,
        let address = URL(string: raw), address.path.trimmingCharacters(in: slash) == jobURL.path.trimmingCharacters(in: slash) {
        return (id, expected)
      }
      if let executable = detail["executable"] as? [String: Any] {
        let (n, address) = try verifiedBuild(jobURL: jobURL, queue: id, executable: executable)
        let build = try get(api(address, "number,queueId"))
        guard (build["queueId"] as? NSNumber)?.int64Value == id,
          (build["number"] as? NSNumber)?.int64Value == n else { throw PMError("无法核实队列与构建的关联") }
        return (id, expected)
      }
    } else if response.status == 404 {
      let history = try get(api(jobURL, "builds[number,url,queueId]"))
      if let match = (history["builds"] as? [[String: Any]])?.first(where: { ($0["queueId"] as? NSNumber)?.int64Value == id }) {
        _ = try verifiedBuild(jobURL: jobURL, queue: id, executable: match)
        return (id, expected)
      }
    }
    throw PMError("无法在原 Jenkins 核实队列与当前 Job 的关联，请手动关联构建编号。")
  }
  // Explicit user-selected build number, never infer ownership from lastBuild.
  public func verifiedManualBuild(job: String, number: Int64) throws -> URL {
    guard number > 0 else { throw PMError("请输入有效的正整数构建编号") }
    let address = try trusted(jobURL(job).appendingPathComponent(String(number)).absoluteString)
    let detail = try get(api(address, "number,building,result"))
    guard (detail["number"] as? NSNumber)?.int64Value == number,
      detail["building"] is Bool else { throw PMError("无法核实指定 Job 的构建编号") }
    return address
  }
  public func stop(record: BuildRecord) throws {
    guard record.active, try ImportParser.canonicalRoot(record.serverURL) == root.absoluteString else {
      throw PMError("原 Jenkins 地址不匹配，未发送停止请求")
    }
    let job = try jobURL(record.jobName)
    if let n = record.number {
      // Number and Job were validated when the build event was persisted.
      try stop(queue: nil, buildURL: job.appendingPathComponent(String(n)).absoluteString)
      return
    }
    guard let q = record.queueID else { throw PMError("缺少远程任务标识，请在 Jenkins 核实") }
    let response = try request(url("/queue/item/\(q)/api/json"))
    if response.status == 404 {
      let history = try get(api(job, "builds[number,url,queueId]"))
      guard let match = (history["builds"] as? [[String: Any]])?.first(where: {
        ($0["queueId"] as? NSNumber)?.int64Value == q
      }) else { throw PMError("队列已清理且未找到对应构建，未发送停止请求") }
      let (_, address) = try verifiedBuild(jobURL: job, queue: q, executable: match)
      try stop(queue: nil, buildURL: address.absoluteString)
    } else {
      guard response.status == 200 else { throw PMError("队列 HTTP \(response.status)") }
      let state = try response.json
      if state["cancelled"] as? Bool == true { return }
      if let executable = state["executable"] as? [String: Any] {
        let (_, address) = try verifiedBuild(jobURL: job, queue: q, executable: executable)
        try stop(queue: nil, buildURL: address.absoluteString)
      } else { try stop(queue: q, buildURL: "") }
    }
  }
  public func stop(queue: Int64?, buildURL: String) throws {
    let u: URL
    if !buildURL.isEmpty {
      u = try trusted(buildURL).appendingPathComponent("stop")
    } else if let queue {
      u = try url("/queue/cancelItem?id=\(queue)")
    } else {
      throw PMError("缺少远程任务标识")
    }
    let r = try request(u, post: true)
    guard (200..<400).contains(r.status) else { throw PMError("停止请求 HTTP \(r.status)") }
  }
}
public enum JenkinsForm {
  static func decode(_ s: String) -> String {
    var out = s
    let regex = try! NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|amp|quot|apos|lt|gt);")
    for m in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
      guard let r = Range(m.range, in: out), let k = Range(m.range(at: 1), in: s) else { continue }
      let key = String(s[k])
      let named = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">"]
      let scalar =
        key.hasPrefix("#x")
        ? UInt32(key.dropFirst(2), radix: 16) : key.hasPrefix("#") ? UInt32(key.dropFirst()) : nil
      if let value = named[key] ?? scalar.flatMap(UnicodeScalar.init).map(String.init) {
        out.replaceSubrange(r, with: value)
      }
    }
    return out
  }
  static func attributes(_ tag: String) -> [String: String] {
    let re = try! NSRegularExpression(
      pattern: #"([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#)
    var a: [String: String] = [:]
    for m in re.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
      if let k = Range(m.range(at: 1), in: tag),
        let v = (2...4).compactMap({ Range(m.range(at: $0), in: tag) }).first
      {
        a[String(tag[k]).lowercased()] = decode(String(tag[v]))
      }
    }
    return a
  }
  public static func parse(_ html: String) throws -> (action: String, fields: [(String, String)]) {
    let re = try! NSRegularExpression(pattern: #"(?is)<form\b([^>]*)>(.*?)</form\s*>"#)
    let input = try! NSRegularExpression(pattern: #"(?is)<input\b[^>]*>"#)
    for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
      guard let a = Range(m.range(at: 1), in: html), let b = Range(m.range(at: 2), in: html),
        let action = attributes(String(html[a]))["action"]
      else { continue }
      let body = String(html[b])
      let attrs = input.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap {
        Range($0.range, in: body).map { attributes(String(body[$0])) }
      }
      guard attrs.contains(where: { $0["name"] == "j_username" }),
        attrs.contains(where: { $0["name"] == "j_password" })
      else { continue }
      return (
        action,
        attrs.filter { $0["type"]?.lowercased() == "hidden" }.compactMap { a in
          a["name"].map { ($0, a["value"] ?? "") }
        }
      )
    }
    throw PMError("无法识别 Jenkins 登录表单")
  }
}

public enum JenkinsRunner {
  public static func run(
    client c: JenkinsClient, job: String, parameters: [(String, String)], queueTimeout: Int = 600,
    buildTimeout: Int = 0, poll: Int = 2, noWait: Bool = false, noLogs: Bool = false,
    check: Bool = false, resumeQueue: Int64? = nil, resumeBuild: Int64? = nil,
    offset initialOffset: Int64 = 0, emit: (JenkinsEvent) -> Void
  ) -> Int32 {
    var code = "AUTH_FAILED"
    do {
      try c.authenticate()
      emit(.init("authenticated"))
      if check { return 0 }
      let jobURL = try c.jobURL(job)
      var queue = resumeQueue
      var number = resumeBuild
      var buildURL: URL? = try number.map {
        try c.trusted(jobURL.appendingPathComponent(String($0)).absoluteString)
      }
      if queue == nil && number == nil {
        code = "JOB_NOT_FOUND"
        let detail = try c.get(c.api(jobURL))
        guard detail["buildable"] as? Bool != false else { throw PMError("任务不可构建") }
        code = "PARAM_INVALID"
        let keys = parameters.map { $0.0 }
        guard Set(keys).count == keys.count,
          keys.allSatisfy({
            !$0.isEmpty && !$0.contains("=") && !$0.contains("@") && !$0.contains("\n")
              && !$0.contains("\r")
          })
        else { throw PMError("构建参数非法或重复") }
        let parameterized =
          !JenkinsClient.definitions(detail).isEmpty
          || (detail["property"] as? [[String: Any]] ?? []).contains {
            $0["parameterDefinitions"] != nil
          }
        code = "SUBMIT_UNKNOWN"
        emit(.init("submitting"))
        let r = try c.request(
          jobURL.appendingPathComponent(
            parameterized || !parameters.isEmpty ? "buildWithParameters" : "build"), post: true,
          fields: parameters)
        guard [200, 201, 202, 204, 302, 303].contains(r.status) else {
          if [400, 401, 403, 404, 405, 422].contains(r.status) { code = "SUBMIT_REJECTED" }
          throw PMError("提交构建 HTTP \(r.status)")
        }
        let (id, u) = try c.submissionQueue(r.headers["location"], jobURL: jobURL)
        queue = id
        var e = JenkinsEvent("queued")
        e.queueId = id
        e.queueUrl = u.absoluteString
        emit(e)
        if noWait { return 0 }
      }
      let start = Date()
      code = "NETWORK_ERROR"
      while number == nil {
        guard let q = queue else { throw PMError("没有可恢复的远程标识") }
        let r = try c.request(c.url("/queue/item/\(q)/api/json"))
        var j: [String: Any] = [:]
        if r.status == 404 {
          let h = try c.get(c.api(jobURL, "builds[number,url,queueId]"))
          if let b = (h["builds"] as? [[String: Any]])?.first(where: {
            ($0["queueId"] as? NSNumber)?.int64Value == q
          }) {
            j["executable"] = b
          } else {
            code = "QUEUE_UNKNOWN"
            throw PMError("队列已清理且未找到对应构建")
          }
        } else {
          guard r.status == 200 else { throw PMError("队列 HTTP \(r.status)") }
          j = try r.json
        }
        if j["cancelled"] as? Bool == true {
          var e = JenkinsEvent("finished")
          e.result = "CANCELLED"
          emit(e)
          return 1
        }
        if let x = j["executable"] as? [String: Any] {
          let (n, received) = try c.verifiedBuild(jobURL: jobURL, queue: q, executable: x)
          number = n
          buildURL = received
          break
        }
        if queueTimeout > 0 && Date().timeIntervalSince(start) >= Double(queueTimeout) {
          code = "QUEUE_TIMEOUT"
          throw PMError("等待队列超时")
        }
        Thread.sleep(forTimeInterval: Double(poll))
      }
      guard let b = buildURL, let n = number else { throw PMError("没有构建编号") }
      var e = JenkinsEvent("started")
      e.buildNumber = n
      e.buildUrl = b.absoluteString
      emit(e)
      var offset = initialOffset
      let begin = Date()
      while true {
        let state = try c.get(c.api(b))
        var more = false
        if !noLogs {
          var u = URLComponents(
            url: b.appendingPathComponent("logText/progressiveText"), resolvingAgainstBaseURL: false
          )!
          u.queryItems = [.init(name: "start", value: String(offset))]
          let r = try c.request(u.url!)
          guard r.status == 200, let next = r.headers["x-text-size"].flatMap(Int64.init),
            next >= offset
          else {
            code = "PROTOCOL_ERROR"
            throw PMError("增量日志响应无效")
          }
          more = r.headers["x-more-data"]?.lowercased() == "true"
          if next > offset || !r.data.isEmpty {
            var l = JenkinsEvent("log")
            l.startOffset = offset
            l.offset = next
            l.message = String(decoding: r.data, as: UTF8.self)
            emit(l)
            offset = next
          }
        }
        if state["building"] as? Bool == false, let result = state["result"] as? String, !more {
          var end = JenkinsEvent("finished")
          end.result = result
          emit(end)
          return result == "SUCCESS" ? 0 : 1
        }
        if buildTimeout > 0 && Date().timeIntervalSince(begin) >= Double(buildTimeout) {
          code = "BUILD_TIMEOUT"
          throw PMError("等待构建超时")
        }
        Thread.sleep(forTimeInterval: Double(poll))
      }
    } catch {
      var e = JenkinsEvent("error")
      e.code = code
      e.message = error.localizedDescription
      emit(e)
      return 1
    }
  }
  public static func cli(
    _ args: [String], env: [String: String] = ProcessInfo.processInfo.environment
  ) -> Int32 {
    var s = Server()
    s.baseURL = env["JENKINS_URL"] ?? ""
    s.username = env["JENKINS_USER"] ?? ""
    s.password = env["JENKINS_PASSWORD"] ?? ""
    var job = env["JOB_NAME"] ?? ""
    var mode = "text"
    var params: [(String, String)] = []
    var qt = 600
    var bt = 0
    var poll = 2
    var ct = 10
    var rt = 60
    var check = false
    var noWait = false
    var noLogs = false
    var resumeQueue: Int64?
    var resumeBuild: Int64?
    var offset: Int64 = 0
    var i = 0
    func emit(_ raw: JenkinsEvent) {
      var e = raw
      if !s.password.isEmpty, let message = e.message {
        e.message = message.replacingOccurrences(of: s.password, with: "[REDACTED]")
      }
      if mode == "jsonl" {
        if let d = try? JSONEncoder().encode(e) { FileHandle.standardOutput.write(d + Data([10])) }
      } else {
        let line = e.message ?? e.result ?? e.queueUrl ?? e.buildUrl ?? e.event
        FileHandle.standardOutput.write(Data((line + (e.event == "log" ? "" : "\n")).utf8))
      }
    }
    do {
      while i < args.count {
        let k = args[i]
        i += 1
        switch k {
        case "--allow-http": s.allowHTTP = true
        case "--check-login": check = true
        case "--no-wait": noWait = true
        case "--no-logs": noLogs = true
        case "--help", "-h":
          print(
            "--url URL --user USER [--password PASSWORD] --job JOB [--param KEY=VALUE] [--auth-mode basic/form] [--allow-http] [--queue-timeout SEC] [--build-timeout SEC] [--poll-interval SEC] [--connect-timeout SEC] [--request-timeout SEC] [--output-mode text/jsonl] [--check-login] [--no-wait] [--no-logs]"
          )
          return 0
        default:
          guard i < args.count else { throw PMError("参数缺值") }
          let v = args[i]
          i += 1
          switch k {
          case "--url": s.baseURL = v
          case "--user": s.username = v
          case "--password": s.password = v
          case "--job": job = v
          case "--auth-mode": s.auth = v
          case "--output-mode": mode = v
          case "--resume-queue", "--resume-build", "--log-offset":
            guard let n = Int64(v), n >= 0 else { throw PMError("恢复参数无效") }
            if k == "--resume-queue" {
              resumeQueue = n
            } else if k == "--resume-build" {
              resumeBuild = n
            } else {
              offset = n
            }
          case "--param":
            guard let j = v.firstIndex(of: "=") else { throw PMError("参数需要 KEY=VALUE") }
            params.append((String(v[..<j]), String(v[v.index(after: j)...])))
          case "--queue-timeout", "--build-timeout", "--poll-interval", "--connect-timeout",
            "--request-timeout":
            guard !v.isEmpty, v.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(v), n >= 0
            else { throw PMError("超时参数无效") }
            switch k {
            case "--queue-timeout": qt = n
            case "--build-timeout": bt = n
            case "--poll-interval": poll = n
            case "--connect-timeout": ct = n
            default: rt = n
            }
          default: throw PMError("未知参数 \(k)")
          }
        }
      }
      guard ["text", "jsonl"].contains(mode), poll > 0, ct > 0, rt > 0, check || !job.isEmpty else {
        throw PMError("必填参数缺失或参数无效")
      }
      let c = try JenkinsClient(s, connect: ct, timeout: rt)
      return run(
        client: c, job: job, parameters: params, queueTimeout: qt, buildTimeout: bt, poll: poll,
        noWait: noWait, noLogs: noLogs, check: check, resumeQueue: resumeQueue,
        resumeBuild: resumeBuild, offset: offset, emit: emit)
    } catch {
      var e = JenkinsEvent("error")
      e.code = "PARAM_INVALID"
      e.message = error.localizedDescription
      emit(e)
      return 1
    }
  }
}
