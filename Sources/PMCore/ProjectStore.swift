import Foundation

public struct ProjectDetailSnapshot: Sendable {
  public let project: Project
  public let draft: ProjectDraft
}

public actor ProjectStore {
  private let db: SQLiteConnection
  private let logDirectory: URL
  public init(directory: URL) throws {
    logDirectory = directory.appendingPathComponent("logs/builds")
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let file = directory.appendingPathComponent("project_manager.sqlite")
    db = try SQLiteConnection(path: file.path)
    // Additive settings for existing V1 databases; preserve user values.
    try db.run("INSERT OR IGNORE INTO app_settings(key,value) VALUES ('default_terminal','TERMINAL'),('default_cli','SHELL'),('custom_cli_command',''),('project_grid_mode','adaptive')")
    try db.run("CREATE TABLE IF NOT EXISTS project_search_usage (project_id INTEGER PRIMARY KEY REFERENCES project(id) ON DELETE CASCADE, search_count INTEGER NOT NULL DEFAULT 0)")
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
  public func setting(_ key: String) throws -> String {
    try db.rows("SELECT value FROM app_settings WHERE key=?", [.text(key)]).first?.s("value") ?? ""
  }
  public func setSetting(_ key: String, _ value: String) throws {
    try db.run(
      "INSERT INTO app_settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value,update_time=CURRENT_TIMESTAMP",
      [.text(key), .text(value)])
  }
  public func searchCounts() throws -> [Int64: Int64] {
    Dictionary(uniqueKeysWithValues: try db.rows("SELECT project_id,search_count FROM project_search_usage").map { ($0.n("project_id"), $0.n("search_count")) })
  }
  public func recordSearch(projectID: Int64) throws {
    try db.run("INSERT INTO project_search_usage(project_id,search_count) SELECT id,1 FROM project WHERE id=? ON CONFLICT(project_id) DO UPDATE SET search_count=search_count+1", [.integer(projectID)])
  }
  public func projects() throws -> [Project] {
    let rows = try db.rows("SELECT * FROM project ORDER BY is_archived ASC,name COLLATE NOCASE,id")
    guard !rows.isEmpty else { return [] }
    let repositories = try db.rows("SELECT * FROM project_repository ORDER BY project_id,type,id")
    let grouped = Dictionary(grouping: repositories) { $0.n("project_id") }
    return rows.map { makeProject($0, repositories: grouped[$0.n("id")] ?? []) }
  }
  /// Modal opens and single-project actions must not read or inspect every
  /// other working tree. The actor still owns the complete consistent read.
  public func project(projectID: Int64) throws -> Project? {
    let arguments: [SQLValue] = [.integer(projectID)]
    guard let row = try db.rows("SELECT * FROM project WHERE id=?", arguments).first else { return nil }
    let repositories = try db.rows("SELECT * FROM project_repository WHERE project_id=? ORDER BY type,id", arguments)
    return makeProject(row, repositories: repositories)
  }
  private func makeProject(_ p: [String: SQLValue], repositories: [[String: SQLValue]]) -> Project {
    let repos = repositories.compactMap { r -> Repository? in
      guard r.n("is_hidden") == 0 else { return nil }
      guard let t = RepoType(rawValue: r.s("type")) else { return nil }
      return Repository(
        id: r.n("id"), type: t, gitURL: r.s("git_url"), path: r.s("relative_path"),
        manualPath: r.s("manual_path"),
        status: r.s("manual_path").isEmpty ? r.s("clone_status") : ProjectPaths.manualRepositoryStatus(r.s("manual_path")),
        error: r.s("clone_error"))
    }
    return Project(
      id: p.n("id"), name: p.s("name"), folder: p.s("folder_name"),
      root: p.s("root_path_snapshot"), relativePath: p.s("relative_path"),
      state: p.s("directory_state"), source: p.s("source_type"), remark: p.s("remark"),
      repositories: repos, isArchived: p.n("is_archived") == 1,
      hiddenRepositoryTypes: Set(repositories.filter { $0.n("is_hidden") == 1 }.compactMap { RepoType(rawValue: $0.s("type")) }))
  }
  /// Reversible local status change; no deletion or remote action.
  public func setArchived(projectID: Int64, archived: Bool) throws {
    try db.transaction {
      guard !(try db.rows("SELECT id FROM project WHERE id=?", [.integer(projectID)])).isEmpty else {
        throw PMError("项目不存在")
      }
      try db.run(
        "UPDATE project SET is_archived=?,update_time=CURRENT_TIMESTAMP WHERE id=? AND is_archived!=?",
        [.integer(archived ? 1 : 0), .integer(projectID), .integer(archived ? 1 : 0)])
    }
  }
  public func scan(root: URL) throws -> [ScanCandidate] {
    let root = root.resolvingSymlinksInPath().standardizedFileURL
    let previousRoot = try setting("project_root_path")
    if previousRoot != root.path,
      !(try db.rows("SELECT id FROM project_repository WHERE clone_status='CLONING' LIMIT 1"))
        .isEmpty
    {
      throw PMError("正在拉取代码，暂不能更换根目录")
    }
    let candidates = try ProjectPaths.scan(root: root)
    try db.transaction {
      try setSetting("project_root_path", root.path)
      let excluded = Set(
        try db.rows(
          "SELECT relative_path FROM project_excluded_directory WHERE root_path=?",
          [.text(root.path)]
        ).map { $0.s("relative_path") })
      try db.run("UPDATE project SET directory_state='MISSING' WHERE directory_state != 'UNLINKED'")
      try db.run(
        "UPDATE project_repository SET clone_status='MISSING' WHERE relative_path IS NOT NULL AND manual_path='' AND clone_status != 'CLONING'"
      )
      for p in candidates where !excluded.contains(p.folder) {
        let pid: Int64
        if let existing = try db.rows(
          "SELECT id FROM project WHERE folder_name=?", [.text(p.folder)]
        ).first {
          pid = existing.n("id")
          try db.run(
            "UPDATE project SET root_path_snapshot=?,relative_path=?,directory_state='PRESENT',update_time=CURRENT_TIMESTAMP WHERE id=?",
            [.text(root.path), .text(p.folder), .integer(pid)])
        } else {
          pid = try db.run(
            "INSERT INTO project(name,folder_name,root_path_snapshot,relative_path,source_type,directory_state) VALUES(?,?,?,?,'SCANNED','PRESENT')",
            [.text(p.folder), .text(p.folder), .text(root.path), .text(p.folder)])
        }
        // A project can contain any number of backend working trees. Match
        // existing slots first by path or remote repository name; never assign
        // two directories to the same slot, or overwrite an unrelated remote.
        let existing = try db.rows("SELECT * FROM project_repository WHERE project_id=? ORDER BY id", [.integer(pid)])
        for (category, paths) in p.paths {
          let previous = existing.filter { RepoType(rawValue: $0.s("type"))?.category == category }
          let primary = previous.first { $0.s("type") == category.rawValue }
          var assigned = Set<RepoType>()
          let ordered = paths.sorted { a, b in
            let canonical = p.folder + "/" + p.folder + category.suffix
            if (a == canonical) != (b == canonical) { return a == canonical }
            return a < b
          }
          for path in ordered {
            let u = try ProjectPaths.inside(root: root, relative: path)
            let name = u.lastPathComponent
            guard let named = RepoType.named(name) else { continue }
            let byPath = previous.first { $0.s("relative_path") == path }
            let byName = previous.filter {
              RepoType(rawValue: $0.s("type"))?.repositoryName == name
                || RepoType.name(from: $0.s("git_url")) == name
                || RepoType.name(from: $0.s("manual_path")) == name
            }
            var old = byPath ?? (byName.count == 1 ? byName.first : nil)
            if old == nil, !previous.isEmpty,
              let origin = ProjectPaths.originURL(at: u) {
              let same = previous.filter { $0.s("git_url") == origin }
              if same.count == 1 { old = same.first }
            }
            if let candidate = old, let slot = RepoType(rawValue: candidate.s("type")), assigned.contains(slot) { old = nil }
            let type: RepoType
            if let old, let saved = RepoType(rawValue: old.s("type")) {
              type = saved
            } else if !assigned.contains(category),
              primary == nil || (primary?.s("relative_path").isEmpty == true
                && primary?.s("manual_path").isEmpty == true && primary?.s("clone_status") != "CLONING"
                && (primary?.s("git_url").isEmpty == true || (previous.count == 1 && paths.count == 1))) {
              type = category
              old = primary
            } else {
              type = named
              old = previous.first { $0.s("type") == type.rawValue }
            }
            guard assigned.insert(type).inserted else { continue }
            if old?.n("is_hidden") == 1 { continue }
            if old?.s("clone_status") == "CLONING" { continue }
            if let manual = old?.s("manual_path"), !manual.isEmpty {
              if ProjectPaths.manualRepositoryStatus(manual) == "SUCCESS" {
                try fillMissingGitURL(projectID: pid, type: type, directory: URL(fileURLWithPath: manual, isDirectory: true))
              }
              continue
            }
            let status = FileManager.default.fileExists(atPath: u.appendingPathComponent(".git").path) ? "SUCCESS" : "NOT_GIT"
            try db.run(
              "INSERT INTO project_repository(project_id,type,relative_path,clone_status) VALUES(?,?,?,?) ON CONFLICT(project_id,type) DO UPDATE SET relative_path=excluded.relative_path,clone_status=excluded.clone_status,update_time=CURRENT_TIMESTAMP",
              [.integer(pid), .text(type.rawValue), .text(path), .text(status)])
            if status == "SUCCESS" { try fillMissingGitURL(projectID: pid, type: type, directory: u) }
          }
        }
      }
    }
    return candidates
  }
  /// A discovered origin fills empty configuration only; explicit saved URLs win.
  private func fillMissingGitURL(projectID: Int64, type: RepoType, directory: URL) throws {
    let args: [SQLValue] = [.integer(projectID), .text(type.rawValue)]
    guard let row = try db.rows("SELECT git_url FROM project_repository WHERE project_id=? AND type=?", args).first,
      row.s("git_url").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let origin = ProjectPaths.originURL(at: directory) else { return }
    try db.run("UPDATE project_repository SET git_url=?,update_time=CURRENT_TIMESTAMP WHERE project_id=? AND type=?", [.text(origin)] + args)
  }
  public func chooseRepository(projectID: Int64, type: RepoType, relative: String) throws {
    guard let p = try project(projectID: projectID),
      relative.hasPrefix(p.folder + "/"), relative.split(separator: "/").count == 2,
      RepoType.match(URL(fileURLWithPath: relative).lastPathComponent) == type.category,
      !p.repositories.contains(where: { $0.type != type && $0.path == relative }),
      let repository = p.repositories.first(where: { $0.type == type }),
      repository.manualPath.isEmpty, repository.status != "CLONING"
    else { throw PMError("候选目录无效") }
    let u = try ProjectPaths.inside(root: URL(fileURLWithPath: p.root), relative: relative)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue
    else { throw PMError("候选目录不存在") }
    try db.transaction {
      try db.run(
        "UPDATE project_repository SET relative_path=?,clone_status=?,update_time=CURRENT_TIMESTAMP WHERE project_id=? AND type=?",
        [
          .text(relative),
          .text(
            FileManager.default.fileExists(atPath: u.appendingPathComponent(".git").path)
              ? "SUCCESS" : "NOT_GIT"), .integer(projectID), .text(type.rawValue),
        ])
      try db.run(
        "UPDATE project SET directory_state=CASE WHEN EXISTS(SELECT 1 FROM project_repository WHERE project_id=? AND clone_status='CONFLICT') THEN 'CONFLICT' ELSE 'PRESENT' END WHERE id=?",
        [.integer(projectID), .integer(projectID)])
      try fillMissingGitURL(projectID: projectID, type: type, directory: u)
    }
  }
  /// Read both metadata and resources on the same store actor without suspension.
  public func detailSnapshot(projectID: Int64) throws -> ProjectDetailSnapshot {
    guard let project = try self.project(projectID: projectID) else {
      throw PMError("项目不存在")
    }
    return ProjectDetailSnapshot(project: project, draft: try makeDraft(for: project))
  }

  public func draft(projectID: Int64) throws -> ProjectDraft {
    guard let p = try project(projectID: projectID) else {
      throw PMError("项目不存在")
    }
    return try makeDraft(for: p)
  }

  private func makeDraft(for p: Project) throws -> ProjectDraft {
    let projectID = p.id
    var d = ProjectDraft()
    d.name = p.name
    d.folder = p.folder
    d.remark = p.remark
    for r in p.repositories {
      d.repositoryNames[r.type] = r.displayName
      if !r.gitURL.isEmpty { d.git[r.type] = r.gitURL }
      if !r.manualPath.isEmpty { d.manualGitPaths[r.type] = r.manualPath }
    }
    let a: [SQLValue] = [.integer(projectID)]
    d.endpoints = try db.rows(
      "SELECT * FROM project_endpoint WHERE project_id=? ORDER BY sort_num,id", a
    ).map { r in
      var e = Endpoint()
      e.environment = r.s("environment")
      e.type = r.s("type")
      e.name = r.s("name")
      e.url = r.s("url")
      e.username = r.s("username")
      e.password = r.s("password")
      e.browser = r.s("browser")
      e.login = try readLogin("endpoint_id", r.n("id"))
      e.remark = r.s("remark")
      return e
    }
    d.databases = try db.rows(
      "SELECT * FROM project_database WHERE project_id=? ORDER BY sort_num,id", a
    ).map { r in
      var e = DBResource()
      e.environment = r.s("environment")
      e.type = r.s("type")
      e.name = r.s("name")
      e.host = r.s("host")
      e.port = Int(r.n("port"))
      e.username = r.s("username")
      e.password = r.s("password")
      e.index = r["db_index"]?.int.map(Int.init)
      e.remark = r.s("remark")
      e.extra =
        (try? JSONDecoder().decode([String: String].self, from: Data(r.s("extra_config").utf8)))
        ?? [:]
      e.schemas = try db.rows(
        "SELECT * FROM project_database_schema WHERE database_id=? ORDER BY sort_num,id",
        [.integer(r.n("id"))]
      ).map { Schema(name: $0.s("name"), label: $0.s("label")) }
      return e
    }
    d.servers = try db.rows("SELECT * FROM jenkins_server WHERE project_id=? AND retired=0", a).map
    { r in
      var e = Server()
      e.baseURL = r.s("base_url")
      e.viewURL = r.s("view_url")
      e.username = r.s("username")
      e.password = r.s("password")
      e.auth = r.s("auth_mode")
      e.allowHTTP = r.n("allow_http") == 1
      e.browser = r.s("browser")
      e.login = try readLogin("server_id", r.n("id"))
      e.importedJobs = try bindings(projectID: projectID).filter { $0.serverID == r.n("id") }.map { binding in
        var job = ImportedJenkinsJob()
        job.name = binding.name
        job.type = binding.type
        job.branchEnabled = binding.branchEnabled
        job.branchParameter = binding.branchParameter
        job.branchPrefix = binding.branchPrefix
        job.preserveBranchWhenMissing = false
        return job
      }
      return e
    }
    d.resources = try db.rows(
      "SELECT * FROM project_resource WHERE project_id=? ORDER BY sort_num,id", a
    ).map { r in
      var e = CustomResource()
      e.environment = r.s("environment")
      e.name = r.s("name")
      e.content = r.s("content")
      e.remark = r.s("remark")
      return e
    }
    return d
  }
  /// Read a consistent saved configuration on the store actor. No remote requests,
  /// build state, application preferences, or local path fields are included.
  public func exportConfiguration(projectID: Int64? = nil, scope: ConfigurationExportScope) throws -> Data {
    let selected = try projects().filter { projectID == nil || $0.id == projectID }
    guard !selected.isEmpty else { throw PMError("没有可导出的项目") }
    let result = try selected.map { p in
      let d = try makeDraft(for: p)
      let jobs = scope.includes("TEST") ? try bindings(projectID: p.id) : []
      return ConfigurationExport.project(d, bindings: jobs, scope: scope)
    }
    return try ConfigurationExport.encode(result, scope: scope)
  }
  /// Preview against saved remote URLs, falling back to the selected local Git origin
  /// for old scanned records with empty URLs. Never match by names or mutate on preview.
  public func previewConfigurationImport(_ file: ConfigurationImport) throws -> ConfigurationImportPreview {
    let existing = try projects()
    var byGit: [String: Set<Int64>] = [:]
    for project in existing {
      for repo in project.repositories {
        let saved = repo.gitURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = saved.isEmpty ? ProjectPaths.discoveredOrigin(project: project, repository: repo) : ConfigurationImport.gitKey(saved)
        if let key { byGit[key, default: []].insert(project.id) }
      }
    }
    var seenGit = Set<String>(), seenTargets = Set<Int64>()
    var rows: [ConfigurationImportPreview.Row] = []
    for (i, project) in file.projects.enumerated() {
      let keys = Set(project.git.compactMap { ConfigurationImport.gitKey($0.gitURL) })
      guard seenGit.isDisjoint(with: keys) else { throw PMError("导入文件第 \(i+1) 个项目与其他项目 Git 地址重复，无法确定覆盖目标") }
      seenGit.formUnion(keys)
      let matches = keys.reduce(into: Set<Int64>()) { $0.formUnion(byGit[$1] ?? []) }
      guard matches.count <= 1 else { throw PMError("导入文件第 \(i+1) 个项目匹配多个本地项目，请先修正 Git 地址冲突") }
      let target = matches.first
      if let target, !seenTargets.insert(target).inserted { throw PMError("多个导入项目匹配同一本地项目，请先修正导入文件") }
      rows.append(.init(id: i, importedName: project.name, existingID: target,
                        existingName: existing.first { $0.id == target }?.name, hasGit: !keys.isEmpty))
    }
    let candidates = existing.map { ConfigurationImportPreview.Candidate(id: $0.id, name: $0.name, folder: $0.folder) }.sorted { $0.id < $1.id }
    return .init(scope: file.scope, rows: rows, candidates: candidates, manualBindings: [:])
  }
  /// Entire file commits or rolls back. Do not scan, clone, call Jenkins, or change machine paths.
  public func importConfiguration(_ file: ConfigurationImport, confirmed: ConfigurationImportPreview) throws -> ConfigurationImportPreview {
    try db.transaction {
      let preview = try previewConfigurationImport(file).applyingManualBindings(confirmed.manualBindings)
      guard preview == confirmed else { throw PMError("项目匹配结果已变化，请重新打开文件确认") }
      var folders = Set(try projects().map { $0.folder.lowercased() })
      let root = try setting("project_root_path")
      if !root.isEmpty {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        folders.formUnion(entries.map { $0.lowercased() })
      }
      for row in preview.rows {
        let project = file.projects[row.id]
        var draft = project.draft()
        var slotMap: [RepoType: RepoType] = [:]
        if let id = row.existingID {
          let previous = try self.draft(projectID: id)
          draft.folder = previous.folder; draft.manualGitPaths = previous.manualGitPaths
          draft.repositoryNames = previous.repositoryNames
          // Match existing repositories by remote/name before accepting a portable
          // slot key. A different import order must not swap local paths or jobs.
          let incoming = draft.git
          var used = Set<RepoType>()
          for type in RepoType.ordered(incoming.keys) {
            guard let url = incoming[type] else { continue }
            let exact = previous.git.filter { $0.value == url }.map(\.key)
            let target = exact.count == 1 ? exact.first : RepoType.name(from: url).flatMap { RepoType.matching(name: $0, in: previous.repositoryIdentity) }
            if let target, used.insert(target).inserted { slotMap[type] = target }
          }
          for type in RepoType.ordered(incoming.keys) where slotMap[type] == nil {
            if used.insert(type).inserted { slotMap[type] = type; continue }
            guard let url = incoming[type], let name = RepoType.name(from: url), let named = RepoType.named(name), used.insert(named).inserted else { throw PMError("Git 仓库标识冲突，请核对导入配置") }
            slotMap[type] = named
          }
          draft.git = Dictionary(uniqueKeysWithValues: incoming.map { (slotMap[$0.key] ?? $0.key, $0.value) })
          // Local-only repository references were intentionally excluded by export.
          for (type, url) in previous.git where draft.git[type] == nil && ConfigurationImport.gitKey(url) == nil { draft.git[type] = url }
        } else {
          let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
          let clean = String(project.name.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
          let base = (clean.isEmpty || clean == "." || clean == "..") ? "导入项目" : clean
          var folder = base, n = 2
          while folders.contains(folder.lowercased()) { folder = "\(base)-\(n)"; n += 1 }
          folders.insert(folder.lowercased()); draft.folder = folder
        }
        let id = try saveInTransaction(draft, projectID: row.existingID, section: nil, configurationScope: file.scope)
        if file.scope.includes("TEST") {
          // Retire obsolete jobs without deleting their historical/active records.
          try db.run("UPDATE jenkins_job SET retired=1 WHERE server_id IN (SELECT id FROM jenkins_server WHERE project_id=?)", [.integer(id)])
          let servers = try self.servers(projectID: id)
          let importedSlots = project.jenkins.flatMap(\.jobs).compactMap { job -> RepoType? in
            guard let type = RepoType(rawValue: job.type) else { return nil }
            return slotMap[type] ?? type
          }
          guard Set(importedSlots).count == importedSlots.count else { throw PMError("导入 Jenkins Job 仓库标识冲突，请核对配置") }
          for service in project.jenkins {
            let root = try ImportParser.canonicalRoot(service.baseURL)
            guard let sid = servers.first(where: { $0.1.baseURL == root })?.0 else { throw PMError("导入 Jenkins 服务失败") }
            var names = Set<String>()
            for job in service.jobs {
              guard let type = RepoType(rawValue: job.type), names.insert(job.name).inserted else { throw PMError("导入 Jenkins Job 无效或重复") }
              try saveBindingInTransaction(projectID: id, serverID: sid, type: slotMap[type] ?? type, name: job.name,
                branchEnabled: job.branchEnabled, branchParameter: job.branchParameter, parameters: job.parameters,
                timeouts: job.timeouts, branchPrefix: job.branchPrefix)
            }
          }
        }
      }
      return preview
    }
  }
  private func active(_ id: Int64) throws -> Bool {
    try !db.rows(
      "SELECT b.id FROM jenkins_build_record b JOIN jenkins_job j ON b.job_id=j.id JOIN jenkins_server s ON j.server_id=s.id WHERE s.project_id=? AND b.is_active=1 LIMIT 1",
      [.integer(id)]
    ).isEmpty
  }
  /// A nil section retains the original full-save behavior. A scoped save validates and
  /// writes only that category, without rewriting other rows or pending Jenkins bindings.
  @discardableResult public func save(_ d: ProjectDraft, projectID: Int64? = nil,
                                      section: ProjectEditSection? = nil) throws -> Int64 {
    try db.transaction { try saveInTransaction(d, projectID: projectID, section: section) }
  }
  private func saveInTransaction(_ d: ProjectDraft, projectID: Int64?, section: ProjectEditSection?,
                                 configurationScope: ConfigurationExportScope? = nil) throws -> Int64 {
    func includes(_ value: ProjectEditSection) -> Bool {
      if value == .jenkins && configurationScope == .production { return false }
      return section == nil || section == value
    }
    func includesEnvironment(_ value: String) -> Bool { configurationScope?.includes(value) ?? true }
    let environmentClause = configurationScope == .test || configurationScope == .production ? " AND environment=?" : ""
    guard projectID != nil || includes(.general) else { throw PMError("请先保存基本信息") }
    if includes(.general) {
      try ProjectPaths.validateName(d.folder)
      guard !d.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw PMError("请输入项目名称")
      }
    }
    let endpoints = d.endpoints.filter { includes($0.isXXLJob ? .xxlJob : .endpoints) }
    for e in endpoints {
      guard let u = URLComponents(string: e.url),
        ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil, u.user == nil,
        u.password == nil
      else { throw PMError("访问地址无效") }
    }
    if includes(.databases) {
      for r in d.databases {
        guard !r.host.isEmpty, (1...65535).contains(r.port) else { throw PMError("数据库主机或端口无效") }
      }
    }
    let roots = includes(.jenkins) ? try d.servers.map { try ImportParser.canonicalRoot($0.baseURL) } : []
    guard Set(roots).count == roots.count else { throw PMError("Jenkins 服务重复") }
    let id: Int64
    if let projectID {
      id = projectID
      guard let old = try db.rows("SELECT folder_name FROM project WHERE id=?", [.integer(id)]).first
      else { throw PMError("项目不存在") }
      if includes(.general) {
        guard old.s("folder_name") == d.folder else { throw PMError("编辑时不能直接修改实际目录名称") }
        try db.run(
          "UPDATE project SET name=?,remark=?,update_time=CURRENT_TIMESTAMP WHERE id=?",
          [.text(d.name), .text(d.remark), .integer(id)])
      }
    } else {
      let root = try setting("project_root_path")
      id = try db.run(
        "INSERT INTO project(name,folder_name,source_type,remark) VALUES(?,?,'CONFIG_ONLY',?)",
        [.text(d.name), .text(d.folder), .text(d.remark)])
      try db.run(
        "DELETE FROM project_excluded_directory WHERE root_path=? AND relative_path=?",
        [.text(root), .text(d.folder)])
    }
    let a: [SQLValue] = [.integer(id)]
    let scopedArgs = a + (configurationScope.flatMap { $0 == .all ? nil : SQLValue.text($0.rawValue) }.map { [$0] } ?? [])
    if includes(.git) {
      let oldRepos = try db.rows("SELECT * FROM project_repository WHERE project_id=?", a)
      let remotes = d.git.values.filter { !$0.isEmpty }
      guard Set(remotes).count == remotes.count else { throw PMError("Git 地址重复，请核对") }
      for old in oldRepos where old.s("clone_status") == "CLONING" {
        guard let type = RepoType(rawValue: old.s("type")), d.git[type] == old.s("git_url") else { throw PMError("正在拉取代码，暂不能修改 Git 地址") }
      }
      try db.run(
        "UPDATE project_repository SET git_url=NULL,update_time=CURRENT_TIMESTAMP WHERE project_id=?",
        a)
      // Manual bindings are only edited by a Git/full save, not by other sections.
      var paths: [RepoType: String] = [:]
      let slots = RepoType.ordered(d.repositoryTypes + oldRepos.compactMap { RepoType(rawValue: $0.s("type")) })
      for t in slots where !d.removedRepositoryTypes.contains(t) {
        let old = oldRepos.first { $0.s("type") == t.rawValue }
        let previous = old?.s("manual_path") ?? ""
        let requested = d.manualGitPaths[t] ?? ""
        let path = requested.isEmpty || requested == previous ? requested : try ProjectPaths.manualRepositoryPath(requested)
        if path != previous, old?.s("clone_status") == "CLONING" { throw PMError("正在拉取代码，暂不能修改本地绑定") }
        if !path.isEmpty { paths[t] = path }
        if path == previous { continue }
        if path.isEmpty {
          // A subsequent scan re-discovers the automatic path. Do not use a stale root.
          try db.run("UPDATE project_repository SET manual_path='',relative_path=NULL,clone_status='NOT_CLONED',clone_error=NULL,update_time=CURRENT_TIMESTAMP WHERE project_id=? AND type=?", [.integer(id), .text(t.rawValue)])
        } else {
          try db.run("INSERT INTO project_repository(project_id,type,manual_path,clone_status) VALUES(?,?,?,'SUCCESS') ON CONFLICT(project_id,type) DO UPDATE SET manual_path=excluded.manual_path,clone_status='SUCCESS',clone_error=NULL,update_time=CURRENT_TIMESTAMP", [.integer(id), .text(t.rawValue), .text(path)])
        }
      }
      guard Set(paths.values).count == paths.count else { throw PMError("多个仓库不能绑定同一本地目录") }
      for (t, v) in d.git where !v.isEmpty {
        try db.run(
          "INSERT INTO project_repository(project_id,type,git_url) VALUES(?,?,?) ON CONFLICT(project_id,type) DO UPDATE SET git_url=excluded.git_url,is_hidden=0,update_time=CURRENT_TIMESTAMP",
          [.integer(id), .text(t.rawValue), .text(v)])
      }
      for (t, path) in paths where !path.isEmpty {
        try db.run("UPDATE project_repository SET is_hidden=0 WHERE project_id=? AND type=?", [.integer(id), .text(t.rawValue)])
      }
      for t in d.removedRepositoryTypes {
        try db.run("UPDATE project_repository SET is_hidden=1,git_url=NULL,manual_path='',update_time=CURRENT_TIMESTAMP WHERE project_id=? AND type=?", [.integer(id), .text(t.rawValue)])
      }
      // Explicit removal stays hidden across scans; retain rows and local paths
      // for history and later restoration. Clean only unused visible slots.
      try db.run("DELETE FROM project_repository WHERE project_id=? AND is_hidden=0 AND type NOT IN ('API','ADMIN_API') AND COALESCE(git_url,'')='' AND COALESCE(relative_path,'')='' AND manual_path='' AND clone_status!='CLONING'", a)
    }
    if includes(.endpoints) || includes(.xxlJob) {
      // Preserve endpoint identity (and login overrides) for unchanged environment/type/URL.
      let oldEndpoints = try db.rows("SELECT * FROM project_endpoint WHERE project_id=?", a).filter {
        includes($0.s("type") == "XXL_JOB" ? .xxlJob : .endpoints) && includesEnvironment($0.s("environment"))
      }
      var retained = Set<Int64>()
      for (i, e) in endpoints.enumerated() {
        let values: [SQLValue] = [
          .text(e.name), .text(e.username), .text(e.password),
          e.browser.isEmpty ? .null : .text(e.browser), .text(e.remark), .integer(Int64(i)),
        ]
        if let old = oldEndpoints.first(where: {
          !retained.contains($0.n("id")) && $0.s("environment") == e.environment
            && $0.s("type") == e.type && $0.s("url") == e.url
        }) {
          let eid = old.n("id")
          retained.insert(eid)
          try db.run(
            "UPDATE project_endpoint SET name=?,username=?,password=?,browser=?,remark=?,sort_num=?,update_time=CURRENT_TIMESTAMP WHERE id=?",
            values + [.integer(eid)])
          try writeLogin(e.login, "endpoint_id", eid)
        } else {
          let eid = try db.run(
            "INSERT INTO project_endpoint(name,username,password,browser,remark,sort_num,project_id,environment,type,url) VALUES(?,?,?,?,?,?,?,?,?,?)",
            values + [.integer(id), .text(e.environment), .text(e.type), .text(e.url)])
          try writeLogin(e.login, "endpoint_id", eid)
        }
      }
      for old in oldEndpoints where !retained.contains(old.n("id")) {
        try db.run("DELETE FROM project_endpoint WHERE id=?", [.integer(old.n("id"))])
      }
    }
    if includes(.databases) {
      try db.run("DELETE FROM project_database WHERE project_id=?" + environmentClause, scopedArgs)
      for (i, e) in d.databases.enumerated() {
        let extra = String(decoding: try JSONEncoder().encode(e.extra), as: UTF8.self)
        let did = try db.run(
          "INSERT INTO project_database(project_id,environment,type,name,host,port,username,password,db_index,extra_config,remark,sort_num) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
          [
            .integer(id), .text(e.environment), .text(e.type), .text(e.name), .text(e.host),
            .integer(Int64(e.port)), .text(e.username), .text(e.password),
            e.index.map { .integer(Int64($0)) } ?? .null, .text(extra), .text(e.remark),
            .integer(Int64(i)),
          ])
        for (j, s) in e.schemas.enumerated() {
          try db.run(
            "INSERT INTO project_database_schema(database_id,name,label,sort_num) VALUES(?,?,?,?)",
            [.integer(did), .text(s.name), .text(s.label), .integer(Int64(j))])
        }
      }
    }
    if includes(.resources) {
      try db.run("DELETE FROM project_resource WHERE project_id=?" + environmentClause, scopedArgs)
      for (i, e) in d.resources.enumerated() {
        try db.run(
          "INSERT INTO project_resource(project_id,environment,name,content,remark,sort_num) VALUES(?,?,?,?,?,?)",
          [
            .integer(id), .text(e.environment), .text(e.name), .text(e.content), .text(e.remark),
            .integer(Int64(i)),
          ])
      }
    }
    if includes(.jenkins) {
      let oldServers = try db.rows(
        "SELECT * FROM jenkins_server WHERE project_id=? AND retired=0", a)
      // Saving is local configuration replacement, independent of remote build state.
      // Historical build snapshots and active locks are retained for explicit recovery.
      for s in oldServers where !roots.contains(s.s("base_url")) {
        try db.run(
          "UPDATE jenkins_server SET retired=1,username='',password='' WHERE id=?",
          [.integer(s.n("id"))])
        try db.run("UPDATE jenkins_job SET retired=1 WHERE server_id=?", [.integer(s.n("id"))])
      }
      let imported = d.servers.flatMap(\.importedJobs)
      let slots = imported.compactMap(\.type)
      guard slots.count == imported.count, Set(slots).count == slots.count else {
        throw PMError("导入的 Jenkins Job 类型缺失或重复，请在预览中修正")
      }
      for (i, s) in d.servers.enumerated() {
        try db.run(
          "INSERT INTO jenkins_server(project_id,base_url,view_url,username,password,auth_mode,allow_http,browser) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(project_id,base_url) DO UPDATE SET view_url=excluded.view_url,username=excluded.username,password=excluded.password,auth_mode=excluded.auth_mode,allow_http=excluded.allow_http,browser=excluded.browser,retired=0,update_time=CURRENT_TIMESTAMP",
          [
            .integer(id), .text(roots[i]), .text(s.viewURL), .text(s.username), .text(s.password),
            .text(s.auth), .integer(s.allowHTTP ? 1 : 0),
            s.browser.isEmpty ? .null : .text(s.browser),
          ])
        if let sid = try db.rows(
          "SELECT id FROM jenkins_server WHERE project_id=? AND base_url=?",
          [.integer(id), .text(roots[i])]
        ).first?.n("id") {
          try writeLogin(s.login, "server_id", sid)
          for j in s.importedJobs {
            guard let type = j.type else { throw PMError("请选择 Jenkins Job 仓库类型") }
            let previous = try bindings(projectID: id).first { $0.serverID == sid && $0.name == j.name }
            // Preserve other parameters, timeouts and history for the same remote identity.
            let preserve = j.preserveBranchWhenMissing && previous != nil
            let enabled = preserve ? previous!.branchEnabled : j.branchEnabled
            let parameter = preserve ? previous!.branchParameter : j.branchParameter
            let prefix = preserve ? previous!.branchPrefix : j.branchPrefix
            let params = (previous?.parameters ?? []).filter { !enabled || $0.name != parameter }
            if let p = previous, p.type == type, p.branchEnabled == enabled,
              p.branchParameter == parameter, p.branchPrefix == prefix { continue }
            // Rebind the same remote identity without deleting its history.
            if let p = previous, p.type != type {
              guard try db.rows("SELECT id FROM jenkins_build_record WHERE job_id=? AND is_active=1 LIMIT 1", [.integer(p.id)]).isEmpty else {
                throw PMError("该 Jenkins Job 正在构建，结束后再调整仓库绑定")
              }
              try db.run("UPDATE jenkins_job SET retired=1 WHERE id=?", [.integer(p.id)])
            }
            try saveBindingInTransaction(projectID: id, serverID: sid, type: type, name: j.name,
              branchEnabled: enabled, branchParameter: parameter, parameters: params,
              timeouts: previous?.timeouts ?? [:], branchPrefix: prefix)
          }
        }
      }
    }
    return id
  }
  public func delete(projectID: Int64) throws {
    let paths = try builds(projectID: projectID).map(\.logPath)
    try db.transaction {
      guard try !active(projectID) else { throw PMError("存在活动构建，禁止删除") }
      guard let p = try project(projectID: projectID) else { return }
      guard !p.repositories.contains(where: { $0.status == "CLONING" }) else {
        throw PMError("正在拉取代码，暂不能删除")
      }
      if !p.root.isEmpty, !p.relativePath.isEmpty {
        try db.run(
          "INSERT OR IGNORE INTO project_excluded_directory(root_path,relative_path) VALUES(?,?)",
          [.text(p.root), .text(p.relativePath)])
      }
      try db.run("DELETE FROM project WHERE id=?", [.integer(projectID)])
    }
    for path in paths { removeManagedLog(path) }
  }
  public func prepareClone(projectID: Int64, type: RepoType) throws -> (URL, String) {
    guard let p = try project(projectID: projectID),
      let r = p.repositories.first(where: { $0.type == type }), !r.gitURL.isEmpty
    else { throw PMError("请配置 Git 地址") }
    guard r.manualPath.isEmpty else { throw PMError("已手动绑定本地目录，请先解除绑定再拉取代码") }
    guard r.status != "CLONING", r.status != "CONFLICT" else { throw PMError("当前仓库不可拉取") }
    let root = try setting("project_root_path")
    guard !root.isEmpty else { throw PMError("请先设置项目根目录") }
    var rootIsDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root, isDirectory: &rootIsDirectory),
      rootIsDirectory.boolValue
    else {
      throw PMError("项目根目录不存在")
    }
    let folderName = RepoType.name(from: r.gitURL) ?? type.repositoryName ?? (p.folder + type.suffix)
    try ProjectPaths.validateName(folderName)
    let relative = r.path.isEmpty ? p.folder + "/" + folderName : r.path
    let target = try ProjectPaths.inside(root: URL(fileURLWithPath: root), relative: relative)
    guard !p.repositories.contains(where: { $0.id != r.id && ($0.path == relative || $0.manualPath == target.path) }) else { throw PMError("目标目录已被其他仓库绑定") }
    guard !FileManager.default.fileExists(atPath: target.path) else {
      throw PMError("目标目录已存在，不覆盖现有文件")
    }
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try db.transaction {
      try db.run(
        "UPDATE project SET root_path_snapshot=?,relative_path=?,directory_state='PRESENT',source_type='MANUAL' WHERE id=?",
        [.text(root), .text(p.folder), .integer(projectID)])
      try db.run(
        "UPDATE project_repository SET relative_path=?,clone_status='CLONING',clone_error=NULL WHERE id=?",
        [.text(relative), .integer(r.id)])
    }
    return (target, r.gitURL)
  }
  public func finishClone(projectID: Int64, type: RepoType, error: String?) throws {
    try db.run(
      "UPDATE project_repository SET clone_status=?,clone_error=?,update_time=CURRENT_TIMESTAMP WHERE project_id=? AND type=?",
      [
        .text(error == nil ? "SUCCESS" : "FAILURE"), error.map(SQLValue.text) ?? .null,
        .integer(projectID), .text(type.rawValue),
      ])
  }
}

extension ProjectStore {
  private func readLogin(_ column: String, _ id: Int64) throws -> LoginConfig {
    var c = LoginConfig()
    if let r = try db.rows(
      "SELECT * FROM project_endpoint_login_config WHERE \(column)=?", [.integer(id)]
    ).first {
      c.enabled = r.n("custom_enabled") == 1
      c.path = r.s("login_path")
      c.username = r.s("username_selector")
      c.password = r.s("password_selector")
      c.submit = r.s("submit_selector")
    }
    return c
  }
  private func writeLogin(_ c: LoginConfig, _ column: String, _ id: Int64) throws {
    try db.run(
      "INSERT INTO project_endpoint_login_config(\(column),custom_enabled,login_path,username_selector,password_selector,submit_selector) VALUES(?,?,?,?,?,?) ON CONFLICT(\(column)) DO UPDATE SET custom_enabled=excluded.custom_enabled,login_path=excluded.login_path,username_selector=excluded.username_selector,password_selector=excluded.password_selector,submit_selector=excluded.submit_selector",
      [
        .integer(id), .integer(c.enabled ? 1 : 0), .text(c.path), .text(c.username),
        .text(c.password), .text(c.submit),
      ])
  }
  public func servers(projectID: Int64) throws -> [(Int64, Server)] {
    try db.rows(
      "SELECT * FROM jenkins_server WHERE project_id=? AND retired=0 ORDER BY id",
      [.integer(projectID)]
    ).map { ($0.n("id"), serverModel($0)) }
  }
  private func serverModel(_ r: SQLRow) -> Server {
    var s = Server()
    s.baseURL = r.s("base_url")
    s.viewURL = r.s("view_url")
    s.username = r.s("username")
    s.password = r.s("password")
    s.auth = r.s("auth_mode")
    s.allowHTTP = r.n("allow_http") == 1
    s.browser = r.s("browser")
    return s
  }
  public func bindings(projectID: Int64? = nil) throws -> [JenkinsBinding] {
    let sql =
      "SELECT j.*,s.project_id FROM jenkins_job j JOIN jenkins_server s ON s.id=j.server_id WHERE j.retired=0 AND s.retired=0"
      + (projectID == nil ? "" : " AND s.project_id=?")
    return try bindingRows(sql, projectID.map { [.integer($0)] } ?? [])
  }
  // A retired Job can still be monitored using the original server if it is configured.
  // Never substitute a new server or Job for a historical remote task.
  public func recoveryBinding(recordID: Int64) throws -> JenkinsBinding {
    let sql = "SELECT j.*,s.project_id FROM jenkins_build_record b JOIN jenkins_job j ON j.id=b.job_id JOIN jenkins_server s ON s.id=j.server_id WHERE b.id=? AND b.is_active=1 AND s.retired=0 AND s.base_url=b.server_url_snapshot AND j.job_name=b.job_name_snapshot"
    guard let binding = try bindingRows(sql, [.integer(recordID)]).first else {
      throw PMError("原 Jenkins 服务已移除或地址不匹配。请重新添加原服务后恢复监控，或解除本地锁定。")
    }
    return binding
  }
  private func bindingRows(_ sql: String, _ args: [SQLValue]) throws -> [JenkinsBinding] {
    return try db.rows(sql, args).compactMap { r in
      guard let t = RepoType(rawValue: r.s("repository_type")),
        let s = try db.rows("SELECT * FROM jenkins_server WHERE id=?", [.integer(r.n("server_id"))])
          .first
      else { return nil }
      let p = try db.rows(
        "SELECT * FROM jenkins_job_parameter WHERE job_id=? ORDER BY sort_num,id",
        [.integer(r.n("id"))]
      ).map {
        JenkinsParameter(
          name: $0.s("name"), type: $0.s("type"), value: $0.s("value"),
          options: (try? JSONDecoder().decode([String].self, from: Data($0.s("options_json").utf8)))
            ?? [])
      }
      let timeoutKeys = [
        "queue_timeout", "build_timeout", "poll_interval", "connect_timeout", "request_timeout",
      ]
      return JenkinsBinding(
        id: r.n("id"), projectID: r.n("project_id"), serverID: r.n("server_id"), type: t,
        name: r.s("job_name"), server: serverModel(s), branchEnabled: r.n("branch_enabled") == 1,
        branchParameter: r.s("branch_parameter_name"), parameters: p,
        timeouts: Dictionary(uniqueKeysWithValues: timeoutKeys.map { ($0, Int(r.n($0))) }),
        branchPrefix: r.s("branch_prefix"))
    }
  }
  @discardableResult public func saveBinding(
    projectID: Int64, serverID: Int64, type: RepoType, name: String, branchEnabled: Bool,
    branchParameter: String, parameters: [JenkinsParameter], timeouts: [String: Int] = [:],
    branchPrefix: String = ""
  ) throws -> Int64 {
    try db.transaction {
      try saveBindingInTransaction(projectID: projectID, serverID: serverID, type: type, name: name,
        branchEnabled: branchEnabled, branchParameter: branchParameter, parameters: parameters,
        timeouts: timeouts, branchPrefix: branchPrefix)
    }
  }
  @discardableResult private func saveBindingInTransaction(
    projectID: Int64, serverID: Int64, type: RepoType, name: String, branchEnabled: Bool,
    branchParameter: String, parameters: [JenkinsParameter], timeouts: [String: Int], branchPrefix: String
  ) throws -> Int64 {
    let parts = name.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
      throw PMError("Job Name 无效")
    }
    let keys = parameters.map(\.name) + (branchEnabled ? [branchParameter] : [])
    guard
      keys.allSatisfy({
        !$0.isEmpty && !$0.contains("=") && !$0.contains("@") && !$0.contains("\n")
          && !$0.contains("\r")
      }), Set(keys).count == keys.count, ["", "origin/"].contains(branchPrefix)
    else { throw PMError("构建参数名称无效或重复") }
      guard
        try !db.rows(
          "SELECT id FROM jenkins_server WHERE id=? AND project_id=? AND retired=0",
          [.integer(serverID), .integer(projectID)]
        ).isEmpty
      else { throw PMError("Jenkins 服务不存在") }
      let existing = try db.rows(
        "SELECT * FROM jenkins_job WHERE server_id=? AND job_name=?",
        [.integer(serverID), .text(name)]
      ).first
      if let existing, existing.n("retired") == 0, existing.s("repository_type") != type.rawValue {
        throw PMError("该远程 Job 已绑定其他仓库")
      }
      try db.run(
        "UPDATE jenkins_job SET retired=1 WHERE server_id IN (SELECT id FROM jenkins_server WHERE project_id=?) AND repository_type=?",
        [.integer(projectID), .text(type.rawValue)])
      let vals: [SQLValue] = [
        .integer(serverID), .text(type.rawValue), .text(name), .integer(branchEnabled ? 1 : 0),
        .text(branchParameter), .text(branchEnabled ? branchPrefix : ""), .integer(Int64(timeouts["queue_timeout"] ?? 600)),
        .integer(Int64(timeouts["build_timeout"] ?? 0)),
        .integer(Int64(timeouts["poll_interval"] ?? 2)),
        .integer(Int64(timeouts["connect_timeout"] ?? 10)),
        .integer(Int64(timeouts["request_timeout"] ?? 60)),
      ]
      try db.run(
        "INSERT INTO jenkins_job(server_id,repository_type,job_name,branch_enabled,branch_parameter_name,branch_prefix,queue_timeout,build_timeout,poll_interval,connect_timeout,request_timeout,binding_state) VALUES(?,?,?,?,?,?,?,?,?,?,?,'VALID') ON CONFLICT(server_id,job_name) DO UPDATE SET repository_type=excluded.repository_type,branch_enabled=excluded.branch_enabled,branch_parameter_name=excluded.branch_parameter_name,branch_prefix=excluded.branch_prefix,queue_timeout=excluded.queue_timeout,build_timeout=excluded.build_timeout,poll_interval=excluded.poll_interval,connect_timeout=excluded.connect_timeout,request_timeout=excluded.request_timeout,retired=0,binding_state='VALID'",
        vals)
      let id = try db.rows(
        "SELECT id FROM jenkins_job WHERE server_id=? AND job_name=?",
        [.integer(serverID), .text(name)])[0].n("id")
      try db.run("DELETE FROM jenkins_job_parameter WHERE job_id=?", [.integer(id)])
      for (i, p) in parameters.enumerated() {
        let options = String(decoding: try JSONEncoder().encode(p.options), as: UTF8.self)
        try db.run(
          "INSERT INTO jenkins_job_parameter(job_id,name,type,value,options_json,sort_num) VALUES(?,?,?,?,?,?)",
          [
            .integer(id), .text(p.name), .text(p.type), .text(p.value), .text(options),
            .integer(Int64(i)),
          ])
      }
      return id
  }
  public func builds(projectID: Int64? = nil, activeOnly: Bool = false) throws -> [BuildRecord] {
    let q =
      "SELECT b.*,s.project_id FROM jenkins_build_record b JOIN jenkins_job j ON b.job_id=j.id JOIN jenkins_server s ON j.server_id=s.id WHERE 1=1"
      + (projectID == nil ? "" : " AND s.project_id=?") + (activeOnly ? " AND b.is_active=1" : "")
      + " ORDER BY b.id DESC"
    return try buildRecords(q, projectID.map { [.integer($0)] } ?? [])
  }
  /// Fetch only the log records that changed. Avoid scanning the entire build
  /// history every 250 ms during parallel builds.
  public func builds(recordIDs: Set<Int64>) throws -> [BuildRecord] {
    guard !recordIDs.isEmpty else { return [] }
    let ids = recordIDs.sorted()
    var result: [BuildRecord] = []
    for start in stride(from: 0, to: ids.count, by: 500) {
      let batch = Array(ids[start..<min(start + 500, ids.count)])
      let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
      result += try buildRecords(
        "SELECT b.*,s.project_id FROM jenkins_build_record b JOIN jenkins_job j ON b.job_id=j.id JOIN jenkins_server s ON j.server_id=s.id WHERE b.id IN (\(placeholders)) ORDER BY b.id DESC",
        batch.map(SQLValue.integer))
    }
    return result.sorted { $0.id > $1.id }
  }
  private func buildRecords(_ q: String, _ arguments: [SQLValue]) throws -> [BuildRecord] {
    try db.rows(q, arguments).compactMap { r in
      guard let t = RepoType(rawValue: r.s("repository_type_snapshot")) else { return nil }
      return BuildRecord(
        id: r.n("id"), jobID: r.n("job_id"), projectID: r.n("project_id"),
        queueID: r["queue_id"]?.int, number: r["build_number"]?.int, offset: r.n("log_offset"),
        projectName: r.s("project_name_snapshot"), type: t, serverURL: r.s("server_url_snapshot"),
        jobName: r.s("job_name_snapshot"), queueURL: r.s("queue_url"), buildURL: r.s("build_url"),
        branch: r.s("branch"), status: r.s("status"), logPath: r.s("log_path"),
        error: r.s("error_message"), time: r.s("submit_time"), active: r.n("is_active") == 1)
    }
  }
  public func reserveBuild(_ b: JenkinsBinding, branch: String, directory: URL) throws -> Int64 {
    try db.transaction {
      guard let current = try bindings(projectID: b.projectID).first(where: { $0.id == b.id }),
        current.matchesExecutionConfiguration(b)
      else { throw PMError("构建配置已变更") }
      guard let p = try project(projectID: b.projectID) else {
        throw PMError("项目不存在")
      }
      let logs = logDirectory
      guard
        directory.appendingPathComponent("logs/builds").standardizedFileURL.path
          == logs.standardizedFileURL.path
      else { throw PMError("日志目录不匹配") }
      try FileManager.default.createDirectory(
        at: logs, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let path = logs.appendingPathComponent(UUID().uuidString + ".log").path
      return try db.run(
        "INSERT INTO jenkins_build_record(job_id,project_name_snapshot,repository_type_snapshot,server_url_snapshot,job_name_snapshot,branch,status,log_path) VALUES(?,?,?,?,?,?,'SUBMITTING',?)",
        [
          .integer(b.id), .text(p.name), .text(b.type.rawValue), .text(b.server.baseURL),
          .text(b.name), .text(b.wireBranch(branch)), .text(path),
        ])
    }
  }
  public func prepareRecovery(_ id: Int64) throws -> BuildRecord? {
    guard
      let r = try db.rows(
        "SELECT * FROM jenkins_build_record WHERE id=? AND is_active=1", [.integer(id)]
      ).first
    else { return nil }
    let path = r.s("log_path")
    let saved = r.n("log_file_length")
    let actual =
      (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
    if actual < saved {
      if FileManager.default.fileExists(atPath: path) {
        let f = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? f.close() }
        try f.truncate(atOffset: 0)
      }
      try db.run(
        "UPDATE jenkins_build_record SET log_offset=0,log_file_length=0 WHERE id=?", [.integer(id)])
    } else if actual > saved {
      let f = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
      defer { try? f.close() }
      try f.truncate(atOffset: UInt64(saved))
    }
    return try builds(activeOnly: true).first { $0.id == id }
  }
  /// Attach only an explicitly selected, remotely verified build to an unresolved record.
  public func attachManualBuild(_ id: Int64, number: Int64, url: String) throws -> BuildRecord {
    try db.transaction {
      guard number > 0, let record = try builds(activeOnly: true).first(where: { $0.id == id }),
        record.status == "UNKNOWN", record.queueID == nil, record.number == nil else {
        throw PMError("构建状态已变化，不能手动关联")
      }
      guard (try db.rows("SELECT id FROM jenkins_build_record WHERE id<>? AND server_url_snapshot=? AND job_name_snapshot=? AND build_number=?", [.integer(id), .text(record.serverURL), .text(record.jobName), .integer(number)])).isEmpty else {
        throw PMError("该构建已关联其他历史记录")
      }
      var e = JenkinsEvent("started"); e.buildNumber = number; e.buildUrl = url
      try event(id, e)
      guard let updated = try prepareRecovery(id) else { throw PMError("构建记录已失效") }
      return updated
    }
  }
  public func event(_ id: Int64, _ e: JenkinsEvent) throws {
    let a: [SQLValue] = [.integer(id)]
    guard
      let r = try db.rows("SELECT * FROM jenkins_build_record WHERE id=? AND is_active=1", a).first
    else { return }
    switch e.event {
    case "queued":
      guard let q = e.queueId, q >= 0, let u = e.queueUrl, let remote = URL(string: u),
        let base = URL(string: r.s("server_url_snapshot")),
        BrowserLoginPlan.origin(remote) == BrowserLoginPlan.origin(base),
        remote.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
          == (base.path + "/queue/item/\(q)").trimmingCharacters(
            in: CharacterSet(charactersIn: "/")),
        r["queue_id"]?.int == nil || r["queue_id"]?.int == q
      else { throw PMError("无效或不匹配的队列标识") }
      try db.run(
        "UPDATE jenkins_build_record SET queue_id=?,queue_url=?,status='QUEUED',error_code=NULL,error_message=NULL WHERE id=?",
        [.integer(q), .text(u)] + a)
    case "started":
      guard let n = e.buildNumber, n >= 0, let u = e.buildUrl, let remote = URL(string: u),
        let base = URL(string: r.s("server_url_snapshot")),
        BrowserLoginPlan.origin(remote) == BrowserLoginPlan.origin(base),
        remote.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
          == (base.path
          + r.s("job_name_snapshot").components(separatedBy: "/").map { "/job/" + $0 }.joined()
          + "/\(n)").trimmingCharacters(in: CharacterSet(charactersIn: "/")),
        r["build_number"]?.int == nil || r["build_number"]?.int == n
      else { throw PMError("无效或不匹配的构建标识") }
      try db.run(
        "UPDATE jenkins_build_record SET build_number=?,build_url=?,status='RUNNING',error_code=NULL,error_message=NULL,start_time=COALESCE(start_time,CURRENT_TIMESTAMP) WHERE id=?",
        [.integer(n), .text(u)] + a)
    case "log":
      guard let start = e.startOffset, let offset = e.offset, offset >= start,
        let message = e.message
      else { throw PMError("日志协议错误") }
      if offset <= r.n("log_offset") { return }
      guard start == r.n("log_offset") else { throw PMError("日志偏移不连续") }
      let path = r.s("log_path")
      if !FileManager.default.fileExists(atPath: path) {
        _ = FileManager.default.createFile(
          atPath: path, contents: Data(), attributes: [.posixPermissions: 0o600])
      }
      let f = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
      defer { try? f.close() }
      try f.truncate(atOffset: UInt64(r.n("log_file_length")))
      try f.seekToEnd()
      let bytes = Data(message.utf8)
      try f.write(contentsOf: bytes)
      try f.synchronize()
      try db.run(
        "UPDATE jenkins_build_record SET log_offset=?,log_file_length=? WHERE id=?",
        [.integer(offset), .integer(r.n("log_file_length") + Int64(bytes.count))] + a)
    case "finished":
      guard r["queue_id"]?.int != nil || r["build_number"]?.int != nil else {
        throw PMError("没有远程任务标识，不能认定构建终态")
      }
      guard let result = e.result,
        ["SUCCESS", "FAILURE", "ABORTED", "CANCELLED", "UNSTABLE", "NOT_BUILT"].contains(result)
      else { throw PMError("未知 Jenkins 终态") }
      try db.run(
        "UPDATE jenkins_build_record SET status=?,result=?,is_active=0,end_time=CURRENT_TIMESTAMP,error_message=NULL WHERE id=?",
        [.text(result), .text(result)] + a)
      try prune(r.n("job_id"))
    case "error":
      let safe =
        ["AUTH_FAILED", "PARAM_INVALID", "JOB_NOT_FOUND", "SUBMIT_REJECTED", "DEPENDENCY_MISSING"]
        .contains(e.code ?? "") && r["queue_id"]?.int == nil && r["build_number"]?.int == nil
      try db.run(
        "UPDATE jenkins_build_record SET status=?,is_active=?,error_code=?,error_message=?,end_time=CASE WHEN ?=0 THEN CURRENT_TIMESTAMP ELSE end_time END WHERE id=?",
        [
          .text(safe ? "ERROR" : "UNKNOWN"), .integer(safe ? 0 : 1),
          .text(e.code ?? "PROTOCOL_ERROR"), .text(e.message ?? "执行异常"), .integer(safe ? 0 : 1),
        ] + a)
      if safe { try prune(r.n("job_id")) }
    default: break
    }
  }
  /// Only mark an unconfirmed submission. A queue/build event that arrived
  /// first wins; never overwrite a known remote identity or a terminal state.
  public func markSubmissionUnknownIfPending(_ id: Int64, message: String) throws -> Bool {
    try db.transaction {
      guard !(try db.rows("SELECT id FROM jenkins_build_record WHERE id=? AND is_active=1 AND status='SUBMITTING' AND queue_id IS NULL AND build_number IS NULL", [.integer(id)])).isEmpty else { return false }
      var event = JenkinsEvent("error")
      event.code = "SUBMIT_UNKNOWN"
      event.message = message
      try self.event(id, event)
      return true
    }
  }
  private func prune(_ job: Int64) throws {
    let rows = try db.rows(
      "SELECT id,log_path FROM jenkins_build_record WHERE job_id=? AND is_active=0 ORDER BY id DESC LIMIT -1 OFFSET 100",
      [.integer(job)])
    for r in rows {
      try db.run("DELETE FROM jenkins_build_record WHERE id=?", [.integer(r.n("id"))])
      removeManagedLog(r.s("log_path"))
    }
  }
  private func removeManagedLog(_ path: String) {
    guard !path.isEmpty else { return }
    let u = URL(fileURLWithPath: path).standardizedFileURL
    let base = logDirectory.standardizedFileURL.path + "/"
    guard u.path.hasPrefix(base), u.pathExtension == "log" else { return }
    try? FileManager.default.removeItem(at: u)
  }
  /// Explicit local-only release. Remote result remains unknown, including known queue/build IDs.
  public func releaseBuildLock(_ id: Int64) throws {
    _ = try db.transaction {
      try db.run(
        "UPDATE jenkins_build_record SET status='UNKNOWN',is_active=0,notification_sent=1,error_message=CASE WHEN COALESCE(error_message,'')='' THEN '已解除本地锁定；远程状态未确认' ELSE error_message || '；已解除本地锁定，远程状态未确认' END WHERE id=? AND is_active=1",
        [.integer(id)])
    }
  }
  public func acknowledgeUnknown(_ id: Int64) throws {
    let row = try db.rows(
      "SELECT job_id FROM jenkins_build_record WHERE id=? AND status='UNKNOWN' AND queue_id IS NULL AND build_number IS NULL",
      [.integer(id)]
    ).first
    try db.run(
      "UPDATE jenkins_build_record SET status='ERROR',is_active=0,end_time=CURRENT_TIMESTAMP WHERE id=? AND status='UNKNOWN' AND queue_id IS NULL AND build_number IS NULL",
      [.integer(id)])
    if let row { try prune(row.n("job_id")) }
  }
  public func markNotified(_ id: Int64) throws {
    try db.run("UPDATE jenkins_build_record SET notification_sent=1 WHERE id=?", [.integer(id)])
  }
  public func pendingNotifications() throws -> [Int64] {
    try db.rows("SELECT id FROM jenkins_build_record WHERE is_active=0 AND notification_sent=0", [])
      .map { $0.n("id") }
  }
}
