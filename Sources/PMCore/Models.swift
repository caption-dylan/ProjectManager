import Foundation

/// Both modes are grids. Adaptive uses the available content width, not screen width.
public enum ProjectGridMode: String, Sendable {
  case adaptive, single
  public static let minimumCardWidth: Double = 448
  public static let spacing: Double = 16
  public func columnCount(contentWidth: Double) -> Int {
    guard self == .adaptive, contentWidth.isFinite, contentWidth > 0 else { return 1 }
    return max(1, Int((contentWidth + Self.spacing) / (Self.minimumCardWidth + Self.spacing)))
  }
}

/// Stable card geometry: the second slot is reserved, not a fake repository.
public enum ProjectCardLayout {
  public static let rowHeight: Double = 32
  public static let rowSpacing: Double = 8
  public static let headerHeight: Double = 28
  public static var buildHeight: Double { headerHeight + rowSpacing + 2 * rowHeight + rowSpacing }
}

public enum ProjectDashboardState: Equatable, Sendable {
  case loading, setup, empty, noMatches, projects, unavailable
  public static func resolve(loading: Bool, ready: Bool, root: String, total: Int, matches: Int, searching: Bool) -> Self {
    if loading && total == 0 { return .loading }
    if !ready && total == 0 { return .unavailable }
    if total == 0 { return root.isEmpty ? .setup : .empty }
    if searching && matches == 0 { return .noMatches }
    return .projects
  }
}

public enum RepoType: String, CaseIterable, Sendable, Identifiable {
  case api = "API"
  case admin = "ADMIN_API"
  public var id: String { rawValue }
  public var title: String { self == .api ? "API" : "Admin API" }
  public var suffix: String { self == .api ? "-api" : "-admin-api" }
  public static func match(_ name: String) -> Self? {
    let lower = name.lowercased()
    return lower.hasSuffix("-admin-api") ? .admin : lower.hasSuffix("-api") ? .api : nil
  }
}
public struct Repository: Identifiable, Sendable, Equatable {
  public let id: Int64
  public let type: RepoType
  public let gitURL: String
  public let path: String
  public let manualPath: String
  public var effectivePath: String { manualPath.isEmpty ? path : manualPath }
  public let status: String
  public let error: String
}
public struct Project: Identifiable, Sendable, Equatable {
  public let id: Int64
  public let name: String
  public let folder: String
  public let root: String
  public let relativePath: String
  public let state: String
  public let source: String
  public let remark: String
  public let repositories: [Repository]
  /// Local management status; independent of directory and Jenkins build state.
  public let isArchived: Bool
}
public struct LoginConfig: Sendable, Equatable {
  public var enabled = false
  public var path = "", username = "", password = "", submit = ""
  public init() {}
}
public struct Endpoint: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var environment = "TEST"
  public var type = "OTHER"
  public var name = ""
  public var url = ""
  public var username = ""
  public var password = ""
  public var browser = ""
  public var login = LoginConfig()
  public var remark = ""
  public var isXXLJob: Bool { type == "XXL_JOB" }
  public init(type: String = "OTHER") { self.type = type }
}
public struct Schema: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var name: String
  public var label: String
  public init(name: String, label: String = "") {
    self.name = name
    self.label = label
  }
}
public struct DBResource: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var environment = "TEST"
  public var type = "MYSQL"
  public var name = ""
  public var host = ""
  public var port = 3306
  public var username = ""
  public var password = ""
  public var index: Int?
  public var schemas: [Schema] = []
  public var extra: [String: String] = [:]
  public var remark = ""
  public init() {}
  /// Apply an explicit editor environment change to the connection label only.
  /// Keep custom label bases and never change credentials, host or schema names.
  public mutating func changeEnvironment(to value: String, projectName: String) {
    guard ["TEST", "PROD"].contains(value), value != environment else { return }
    environment = value
    var base = name
    if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let project = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !project.isEmpty else { return }
      base = "\(project)-\(type.lowercased())"
    }
    // Normalize existing suffixes, including case variants and accidental duplicates.
    while base.lowercased().hasSuffix("-test") { base.removeLast(5) }
    name = base + (value == "TEST" ? "-test" : "")
  }
  public var jdbcURL: String {
    get { extra["jdbcURL"] ?? "" }
    set { extra["jdbcURL"] = newValue.isEmpty ? nil : newValue }
  }
  public var copyText: String {
    let address = (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    var lines: [String] = []
    if type == "CLICKHOUSE" && !jdbcURL.isEmpty {
      lines += [jdbcURL, address]
      lines += schemas.map { $0.label.isEmpty ? "数据库: \($0.name)" : "\($0.label) \($0.name)" }
      lines += ["用户名: \(username)", "密码: \(password)"]
    } else if type == "REDIS" {
      if environment == "TEST", let index { lines.append("#redis（database: \(index)）") }
      lines.append(address)
      if !username.isEmpty { lines.append(username) }
      lines.append(password)
      if environment != "TEST", let index { lines.append("database: \(index)") }
    } else {
      let inline = environment == "PROD" && schemas.count == 1 && schemas[0].label.isEmpty
      lines += [address + (inline ? "/\(schemas[0].name)" : ""), username, password]
      if !inline { lines += schemas.map { $0.label.isEmpty ? $0.name : "\($0.label) \($0.name)" } }
    }
    lines += extra.keys.sorted().filter { $0 != "jdbcURL" }.map { "\($0): \(extra[$0]!)" }
    return lines.joined(separator: "\n")
  }
}
/// Editable Job candidates from a text import; only committed with the project transaction.
public struct ImportedJenkinsJob: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var name = ""
  public var type: RepoType? = nil
  public var branchEnabled = false
  public var branchParameter = "BRANCH"
  public var branchPrefix = ""
  public var preserveBranchWhenMissing = true
  public init() {}
}
public struct Server: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var baseURL = ""
  public var viewURL = ""
  public var username = ""
  public var password = ""
  public var importedJobs: [ImportedJenkinsJob] = []
  public var auth = "basic"
  public var allowHTTP = false
  public var browser = ""
  public var login = LoginConfig()
  public init() {}
}
public struct CustomResource: Identifiable, Sendable, Equatable {
  public var id = UUID()
  public var environment = "TEST"
  public var name = ""
  public var content = ""
  public var remark = ""
  public init() {}
}
/// A persisted editing category. Import/preview are intentionally not independent save targets.
public enum ProjectEditSection: String, CaseIterable, Sendable {
  case general, git, endpoints, xxlJob, databases, jenkins, resources
}
public struct ProjectDraft: Sendable {
  public var name = ""
  public var folder = ""
  public var remark = ""
  public var git: [RepoType: String] = [:]
  /// Explicitly selected absolute working-tree roots, independent of the scan root.
  public var manualGitPaths: [RepoType: String] = [:]
  public var endpoints: [Endpoint] = []
  public var databases: [DBResource] = []
  public var servers: [Server] = []
  public var resources: [CustomResource] = []
  public init() {}
  /// A successful scoped save consumes only the pending Job actions in its snapshot.
  /// New or edited actions (including actions moved to another server) remain pending.
  public mutating func discardCommittedJenkinsJobs(from snapshot: ProjectDraft) {
    for i in servers.indices {
      let current = servers[i]
      guard let committed = snapshot.servers.first(where: {
        $0.id == current.id && $0.baseURL == current.baseURL
      }) else { continue }
      let pending = current.importedJobs.filter { !committed.importedJobs.contains($0) }
      if pending != current.importedJobs { servers[i].importedJobs = pending }
    }
  }
  /// Populate imported connection labels without changing real schemas or manually entered labels.
  public mutating func fillMissingDatabaseNames(for ids: Set<UUID>? = nil) {
    let projectName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !projectName.isEmpty else { return }
    for i in databases.indices where databases[i].name.isEmpty && (ids?.contains(databases[i].id) ?? true) {
      let type = databases[i].type.lowercased()
      let suffix = databases[i].environment == "TEST" ? "-test" : ""
      databases[i].name = "\(projectName)-\(type)\(suffix)"
    }
  }
}
public struct ScanCandidate: Sendable, Equatable {
  public let folder: String
  public let paths: [RepoType: [String]]
}
public enum ProjectPaths {
  /// Canonicalize a new, explicitly chosen Git working-tree root. Do not accept a child folder.
  public static func manualRepositoryPath(_ path: String) throws -> String {
    guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw PMError("请选择有效的绝对目录") }
    let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    guard manualRepositoryStatus(url.path) == "SUCCESS" else { throw PMError("请选择包含 .git 的 Git 工作区根目录") }
    return url.path
  }
  /// A missing or replaced path stays bound; never follow a newly introduced symlink.
  public static func manualRepositoryStatus(_ path: String) -> String {
    guard path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return "MISSING" }
    let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    var isDir: ObjCBool = false
    guard url.path == path, url.resolvingSymlinksInPath().path == path,
      FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue
    else { return "MISSING" }
    return FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) ? "SUCCESS" : "NOT_GIT"
  }
  /// Read only the repository's own origin, including Git worktrees/submodules
  /// whose .git is a gitdir pointer file. No network, global config or includes.
  static func originURL(at directory: URL) -> String? {
    guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) else { return nil }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", directory.path, "config", "--local", "--no-includes", "--null", "--get-all", "remote.origin.url"]
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["GIT_TERMINAL_PROMPT"] = "0"
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    output.fileHandleForWriting.closeFile()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
    let raw = text.split(separator: "\0").map(String.init)
    let keys = Set(raw.compactMap(ConfigurationImport.gitKey))
    guard raw.allSatisfy({ ConfigurationImport.gitKey($0) != nil }), keys.count == 1 else { return nil }
    return keys.first
  }
  /// Only use the selected working tree, never a conflicting or missing candidate.
  static func discoveredOrigin(project: Project, repository: Repository) -> String? {
    guard repository.status == "SUCCESS" else { return nil }
    if !repository.manualPath.isEmpty {
      guard manualRepositoryStatus(repository.manualPath) == "SUCCESS" else { return nil }
      return originURL(at: URL(fileURLWithPath: repository.manualPath, isDirectory: true))
    }
    guard project.state != "MISSING", !project.root.isEmpty, !repository.path.isEmpty,
          let directory = try? inside(root: URL(fileURLWithPath: project.root), relative: repository.path) else { return nil }
    return originURL(at: directory)
  }
  public static func validateName(_ name: String) throws {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name != ".", name != "..",
      !name.contains("/"), !name.contains("\\"), !name.contains("\0")
    else { throw PMError("非法目录名称") }
  }
  public static func inside(root: URL, relative: String) throws -> URL {
    guard !relative.hasPrefix("/"),
      !relative.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
        $0 == ".." || $0 == "." || $0.isEmpty
      })
    else { throw PMError("非法相对路径") }
    let base = root.standardizedFileURL.resolvingSymlinksInPath()
    var target = base
    // Resolve each existing ancestor, including symlinks before a not-yet-created leaf.
    let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
    for component in relative.split(separator: "/") {
      let next = target.appendingPathComponent(String(component))
      if (try? FileManager.default.destinationOfSymbolicLink(atPath: next.path)) != nil {
        throw PMError("不允许通过符号链接写入项目目录")
      }
      target = next.standardizedFileURL.resolvingSymlinksInPath()
      guard target.path.hasPrefix(prefix) else { throw PMError("目标路径超出项目根目录") }
    }
    return target
  }
  public static func scan(root: URL) throws -> [ScanCandidate] {
    let fm = FileManager.default
    func dirs(_ url: URL) throws -> [URL] {
      try fm.contentsOfDirectory(
        at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
      ).filter {
        let v = try $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return v.isDirectory == true && v.isSymbolicLink != true
      }
    }
    return try dirs(root).compactMap { p in
      var matches: [RepoType: [String]] = [:]
      for child in try dirs(p) {
        if let t = RepoType.match(child.lastPathComponent) {
          matches[t, default: []].append(p.lastPathComponent + "/" + child.lastPathComponent)
        }
      }
      return matches.isEmpty
        ? nil : ScanCandidate(folder: p.lastPathComponent, paths: matches.mapValues { $0.sorted() })
    }
  }
}

/// Bounded sheet size for the presenting content area (also used by nested sheets).
public enum WorkspaceSheetLayout {
  public static func size(parentWidth: Double, parentHeight: Double, preferredWidth: Double, preferredHeight: Double) -> (width: Double, height: Double) {
    let availableWidth = max(1, parentWidth - 32)
    let availableHeight = max(1, parentHeight - 48)
    return (min(availableWidth, max(1, preferredWidth)), min(availableHeight, max(1, preferredHeight)))
  }
}
