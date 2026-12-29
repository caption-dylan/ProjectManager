#if os(macOS)
  import SwiftUI
  import Foundation
  import Combine
  import AppKit
  import QuartzCore
  import PMCore
  import UserNotifications
  import UniformTypeIdentifiers

  // Log progress must not invalidate the dashboard's observable object.
  @MainActor final class BuildHistoryState: ObservableObject {
    @Published private(set) var records: [BuildRecord] = []
    private var indices: [Int64: Int] = [:]
    var newestID: Int64 { records.first?.id ?? 0 }
    func record(id: Int64) -> BuildRecord? { indices[id].map { records[$0] } }
    func replace(_ snapshot: [BuildRecord]) {
      guard records != snapshot else { return }
      indices = Dictionary(uniqueKeysWithValues: snapshot.enumerated().map { ($0.element.id, $0.offset) })
      records = snapshot
    }
    func updateLogOffsets(_ updates: [BuildRecord]) {
      var next = records
      var changed = false
      for update in updates {
        guard let i = indices[update.id], next[i].offset < update.offset,
          DashboardBuildRecord(next[i]) == DashboardBuildRecord(update) else { continue }
        next[i] = next[i].withLogOffset(update.offset)
        changed = true
      }
      if changed { records = next }
    }
  }

  @MainActor final class CloneLogState: ObservableObject {
    @Published private(set) var logs: [Int64: String] = [:]
    func append(_ text: String, projectID: Int64) { logs[projectID, default: ""] += text }
  }

  /// Build submission state affects project cards and build controls only.
  @MainActor final class BuildLaunchState: ObservableObject {
    @Published var launching = Set<Int64>() {
      didSet {
        let changed = oldValue.symmetricDifference(launching)
        if !changed.isEmpty { onDashboardRowsInvalidated?(changed) }
      }
    }
    @Published private(set) var buildRevision = 0
    func advanceBuildRevision() { buildRevision &+= 1 }
    @Published var buildLaunchErrors: [Int64: String] = [:] {
      didSet {
        let next = Set(buildLaunchErrors.keys)
        let changed = failedLaunchIDs.symmetricDifference(next)
        failedLaunchIDs = next
        if !changed.isEmpty { onDashboardRowsInvalidated?(changed) }
      }
    }
    private(set) var failedLaunchIDs = Set<Int64>()
    var onDashboardRowsInvalidated: ((Set<Int64>) -> Void)?
  }

  /// Jenkins actions and attached process handles are consumed by build detail.
  @MainActor final class BuildActionState: ObservableObject {
    @Published var buildActions = Set<Int64>()
    @Published var buildActionErrors: [Int64: String] = [:]
    @Published var processes: [Int64: JenkinsProcess] = [:]
  }

  @MainActor final class AppModel: ObservableObject {
    let repositoryPulls = RepositoryPullState()
    let buildLaunch = BuildLaunchState()
    let buildActionsState = BuildActionState()
    @Published var projects: [Project] = [] {
      didSet {
        projectsRevision &+= 1
        projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        rebuildSearchIndex()
        dashboardRowsCache.removeAll(keepingCapacity: true)
      }
    }
    /// Monotonic revisions let the dashboard compare large inputs in O(1)
    /// instead of walking every project and availability dictionary on each
    /// parent body evaluation.
    private(set) var projectsRevision = 0
    private(set) var searchIndex = DashboardSearchIndex()
    private(set) var searchIndexRevision = 0
    let detailTabs = ProjectDetailTabs()
    private var searchCounts: [Int64: Int64] = [:]
    private var searchSessionQuery = ""
    private var countedSearchIDs = Set<Int64>()
    private func rebuildSearchIndex() {
      searchIndex = DashboardSearchIndex(projects, searchCounts: searchCounts)
      searchIndexRevision &+= 1
      cachedQuery = nil
    }
    func updateSearchSession(_ query: String) {
      searchSessionQuery = query
      if query.isEmpty { countedSearchIDs.removeAll(keepingCapacity: true); return }
      let matches = filteredProjects(query)
      if matches.count == 1, let project = matches.first { recordSearchSelection(project.id) }
    }
    func recordSearchSelection(_ id: Int64) {
      guard detail == nil, !searchSessionQuery.isEmpty, let store,
        filteredProjects(searchSessionQuery).contains(where: { $0.id == id }),
        countedSearchIDs.insert(id).inserted else { return }
      Task {
        do {
          try await store.recordSearch(projectID: id)
          guard projectsByID[id] != nil else { return }
          objectWillChange.send()
          searchCounts[id, default: 0] += 1
          rebuildSearchIndex()
        } catch { self.error = "搜索次数保存失败：" + error.localizedDescription }
      }
    }
    func openDetail(_ p: Project) {
      recordSearchSelection(p.id)
      detailTabs.open(p)
    }
    private var cachedQuery: String?
    private var cachedMatches: [Project] = []
    func filteredProjects(_ query: String) -> [Project] {
      if cachedQuery == query { return cachedMatches }
      let startedAt = DispatchTime.now().uptimeNanoseconds
      cachedMatches = searchIndex.matching(query)
      cachedQuery = query
      PerformanceDiagnostics.shared.recordDuration("dashboard_filter_projects", startedAt: startedAt,
        fields: ["query_length": query.count, "project_count": projects.count, "match_count": cachedMatches.count])
      return cachedMatches
    }
    private(set) var projectsByID: [Int64: Project] = [:]
    @Published private(set) var directoryAvailability: [Int64: ProjectDirectoryAvailability] = [:] {
      didSet {
        if oldValue != directoryAvailability {
          directoryAvailabilityRevision &+= 1
        }
      }
    }
    private(set) var directoryAvailabilityRevision = 0
    private var directoryGeneration = 0

    private var directoryProbe: Task<[Int64: ProjectDirectoryAvailability], Never>?
    func refreshDirectoryAvailability() async {
      directoryGeneration += 1
      let generation = directoryGeneration
      let revision = projectsRevision
      let snapshot = projects
      directoryProbe?.cancel()
      let probe = Task.detached(priority: .utility) {
        var result: [Int64: ProjectDirectoryAvailability] = [:]
        result.reserveCapacity(snapshot.count)
        for project in snapshot {
          if Task.isCancelled { break }
          result[project.id] = ProjectDirectoryAvailability.inspect(project)
        }
        return result
      }
      directoryProbe = probe
      let availability = await probe.value
      guard generation == directoryGeneration else { return }
      directoryProbe = nil
      guard revision == projectsRevision, !probe.isCancelled, !Task.isCancelled else { return }
      if directoryAvailability != availability { directoryAvailability = availability }
    }
    @Published var repositoryTools = RepositoryToolAvailability()
    private var toolProbeGeneration = 0
    func refreshRepositoryTools() async {
      toolProbeGeneration += 1
      let generation = toolProbeGeneration
      let git = await Task.detached(priority: .utility) { RepositoryToolProbe.gitExecutable() }.value
      guard generation == toolProbeGeneration, !Task.isCancelled else { return }
      let snapshot = RepositoryToolAvailability(gitExecutable: git,
        sourceTree: RepositoryToolProbe.application(.sourceTree) != nil,
        idea: RepositoryToolProbe.application(.idea) != nil)
      if repositoryTools != snapshot { repositoryTools = snapshot }
    }
    @Published var root = ""
    @Published var appearance = "system"
    @Published var browser = "CHROME"
    @Published var scriptMode = "builtin"
    @Published var scriptPath = ""
    @Published var gridMode: ProjectGridMode = .adaptive
    @Published var terminalClient = "TERMINAL"
    @Published var cliClient = "SHELL"
    @Published var customCLICommand = ""
    @Published var niceDBCLIPath = ""
    @Published var niceDBSyncBusy = false
    @Published var error: String?
    @Published var scanning = false
    @Published var initializing = true
    @Published var candidates: [ScanCandidate] = []
    let cloneHistory = CloneLogState()
    @Published var editing: EditorSession?
    var detail: ProjectDetailSession? { detailTabs.active }
    // Resource-only saves do not change Project equality.
    @Published private(set) var detailRevision = UUID()
    var store: ProjectStore?
    var dataDirectory: URL?
    @Published var bindings: [JenkinsBinding] = [] {
      didSet {
        let nextByProject = Dictionary(grouping: bindings, by: \.projectID)
        let affectedProjects = Set(bindingsByProject.keys).union(nextByProject.keys).filter { projectID in
          let previous = (bindingsByProject[projectID] ?? []).sorted { $0.id < $1.id }
          let next = (nextByProject[projectID] ?? []).sorted { $0.id < $1.id }
          guard previous.count == next.count else { return true }
          return zip(previous, next).contains { pair in
            !pair.0.matchesExecutionConfiguration(pair.1)
          }
        }
        bindingsByProject = nextByProject
        bindingProjectIDs = Dictionary(bindings.map { ($0.id, $0.projectID) }, uniquingKeysWith: { first, _ in first })
        bindingsRevision &+= 1
        // Binding edits affect only the owning project's build rows. Keep
        // unaffected row projections cached instead of flushing all 188 cards.
        for projectID in affectedProjects {
          dashboardRowsCache.removeValue(forKey: projectID)
        }
      }
    }
    private(set) var bindingsRevision = 0
    private(set) var bindingsByProject: [Int64: [JenkinsBinding]] = [:]
    private var bindingProjectIDs: [Int64: Int64] = [:]
    let buildHistory = BuildHistoryState()
    @Published var buildNotice = ""
    private var dashboardBuildRecords: [DashboardBuildRecord] = []
    var builds: [BuildRecord] {
      get { buildHistory.records }
      set {
        let projection = newValue.map(DashboardBuildRecord.init)
        if dashboardBuildRecords != projection {
          dashboardBuildRecords = projection
          buildIndex = BuildRecordIndex(newValue)
          dashboardRowsCache.removeAll(keepingCapacity: true)
          buildLaunch.advanceBuildRevision()
        }
        buildHistory.replace(newValue)
      }
    }
    private(set) var buildIndex = BuildRecordIndex()
    var buildLogRefreshTask: Task<Void, Never>?
    var pendingLogRecordIDs: Set<Int64> = []
    private var dashboardRowsCache: [Int64: [DashboardBuildRow]] = [:]
    private func invalidateDashboardRows(for bindingIDs: Set<Int64>) {
      for id in bindingIDs {
        if let projectID = bindingProjectIDs[id] {
          dashboardRowsCache.removeValue(forKey: projectID)
        }
      }
    }

    func dashboardRows(projectID: Int64) -> [DashboardBuildRow] {
      if let cached = dashboardRowsCache[projectID] { return cached }
      let startedAt = DispatchTime.now().uptimeNanoseconds
      let rows = DashboardBuildRow.make(projectID: projectID,
        repositories: projectsByID[projectID]?.repositories ?? [],
        bindings: bindingsByProject[projectID] ?? [], index: buildIndex,
        launching: buildLaunch.launching, failed: buildLaunch.failedLaunchIDs,
        hiddenRepositoryTypes: projectsByID[projectID]?.hiddenRepositoryTypes ?? [])
      dashboardRowsCache[projectID] = rows
      if DispatchTime.now().uptimeNanoseconds - startedAt >= 1_000_000 {
        PerformanceDiagnostics.shared.recordDuration("dashboard_rows_build", startedAt: startedAt,
          fields: ["project_id": projectID, "row_count": rows.count])
      }
      return rows
    }
    var monitorTasks: [Int64: Task<Void, Never>] = [:]
    private var started = false
    // Scoped saves commit immediately, but do not republish the dashboard while
    // the editor sheet is open. Keep these flags outside ObservableObject state.
    private var editorNeedsRefresh = false
    private var editorScanSnapshot: (root: String, candidates: [ScanCandidate])?

    init() {
      buildLaunch.onDashboardRowsInvalidated = { [weak self] ids in
        self?.invalidateDashboardRows(for: ids)
      }
    }

    func start() async {
      guard !started else { return }
      started = true
      let diagnosticsStartedAt = DispatchTime.now().uptimeNanoseconds
      PerformanceDiagnostics.shared.updateContext(["phase": "app_startup"])
      defer {
        initializing = false
        PerformanceDiagnostics.shared.recordDuration("app_startup_completed", startedAt: diagnosticsStartedAt)
      }
      await refreshRepositoryTools()
      do {
        let dir = try FileManager.default.url(
          for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("ProjectManager")
        let s = try await Task.detached { try ProjectStore(directory: dir) }.value
        store = s
        dataDirectory = dir
        root = try await s.setting("project_root_path")
        appearance = try await s.setting("appearance_mode")
        browser = try await s.setting("default_browser")
        scriptMode = try await s.setting("jenkins_script_mode")
        scriptPath = try await s.setting("jenkins_script_path")
        terminalClient = TerminalClient(rawValue: try await s.setting("default_terminal"))?.rawValue ?? "TERMINAL"
        cliClient = CLIClient(rawValue: try await s.setting("default_cli"))?.rawValue ?? "SHELL"
        customCLICommand = try await s.setting("custom_cli_command")
        niceDBCLIPath = try await s.setting("nicedb_cli_path")
        gridMode = ProjectGridMode(rawValue: try await s.setting("project_grid_mode")) ?? .adaptive
        searchCounts = try await s.searchCounts()
        // A successful scan already reloads projects, jobs and directories.
        // Still show the saved data when the configured root is unavailable.
        if root.isEmpty { try await reload() }
        else { await scan() }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [
          .alert, .sound,
        ])
        await recoverBuilds()
      } catch { self.error = error.localizedDescription }
    }
    func reload() async throws {
      guard let store else { return }
      let snapshot = try await store.projects()
      if projects != snapshot { projects = snapshot }
      await refreshDirectoryAvailability()
      detailTabs.reconcile(projectsByID)
      detailRevision = UUID()
      try await refreshBuilds()
    }
    func scan(_ newRoot: String? = nil) async {
      guard !scanning, let store else { return }
      let path = newRoot ?? root
      guard !path.isEmpty else { return }
      scanning = true
      defer { scanning = false }
      do {
        let found = try await store.scan(root: URL(fileURLWithPath: path))
        let scannedRoot = try await store.setting("project_root_path")
        if candidates != found { candidates = found }
        if root != scannedRoot { root = scannedRoot }
        try await reload()
      } catch {
        if initializing { try? await reload() }
        self.error = error.localizedDescription
      }
    }
    func chooseRoot() {
      let p = NSOpenPanel()
      p.canChooseDirectories = true
      p.canChooseFiles = false
      p.allowsMultipleSelection = false
      if p.runModal() == .OK, let u = p.url { Task { await scan(u.path) } }
    }
    func update(_ key: String, _ value: String) {
      Task {
        do {
          guard let store else { return }
          try await store.setSetting(key, value)
          switch key {
          case "appearance_mode":
            appearance = value
            NSApp.appearance =
              value == "system" ? nil : NSAppearance(named: value == "dark" ? .darkAqua : .aqua)
          case "default_browser": browser = value
          case "jenkins_script_mode": scriptMode = value
          case "jenkins_script_path": scriptPath = value
          case "project_grid_mode": gridMode = ProjectGridMode(rawValue: value) ?? .adaptive
          case "default_terminal": terminalClient = value
          case "default_cli": cliClient = value
          case "custom_cli_command": customCLICommand = value
          case "nicedb_cli_path": niceDBCLIPath = value
          default: break
          }
        } catch { self.error = error.localizedDescription }
      }
    }
    func syncNiceDB(draft: ProjectDraft, environment: String, only: UUID? = nil,
                    onResult: @escaping @MainActor (String, Bool) -> Void) {
      guard !niceDBSyncBusy else { return }
      niceDBSyncBusy = true
      let path = niceDBCLIPath
      Task {
        defer { niceDBSyncBusy = false }
        do {
          let report = try await Task.detached(priority: .utility) {
            let plan = try NiceDBImportPlan.make(projectName: draft.name, databases: draft.databases,
                                                 environment: environment, only: only)
            return try NiceDBCLI.sync(plan, configuredPath: path)
          }.value
          onResult(report.message, report.failed > 0 || !report.warnings.isEmpty)
        } catch {
          // Core errors are deliberately sanitized; never display third-party raw stderr.
          onResult((error as? PMError)?.message ?? "NiceDB 同步失败，请检查配置。", true)
        }
      }
    }
    func edit(_ p: Project? = nil, section: String = "general") {
      guard store != nil, editing == nil else { return }
      if let p { recordSearchSelection(p.id) }
      // Present synchronously. An existing project's editable snapshot loads
      // inside the sheet; never wait on the store actor before presenting it.
      editing = EditorSession(projectID: p?.id, draft: p == nil ? ProjectDraft() : nil,
        root: root, projectName: p?.name ?? "", initialSection: section)
    }
    // A save error belongs to the editor that initiated the operation, not
    // the dashboard's alert behind its modal sheet. Distinguish commit and refresh.
    func save(_ d: ProjectDraft, id: Int64?, clone: Bool) async throws -> (id: Int64, refreshFailed: Bool) {
      guard let store else { throw PMError("数据库未初始化") }
      let pid = try await store.save(d, projectID: id)
      editorNeedsRefresh = true
      if !detailTabs.items.isEmpty { detailRevision = UUID() }
      do {
        if !root.isEmpty {
          let found = try await store.scan(root: URL(fileURLWithPath: root))
          let scannedRoot = try await store.setting("project_root_path")
          editorScanSnapshot = (scannedRoot, found)
        }
        if clone {
          let current = try await store.projects()
          for t in RepoType.ordered(d.git.keys) where !(d.git[t] ?? "").isEmpty {
            if let p = current.first(where: { $0.id == pid }),
              let r = p.repositories.first(where: { $0.type == t }),
              r.manualPath.isEmpty, ["NOT_CLONED", "FAILURE", "MISSING"].contains(r.status) {
              startClone(pid, t)
            }
          }
        }
        return (pid, false)
      } catch {
        return (pid, true)
      }
    }
    /// Commit immediately, keeping the editor's draft and dashboard presentation stable.
    /// Git/new-project directory discovery still runs before any requested clone, but
    /// the scan's UI snapshot is published only after the editor is dismissed.
    func saveSection(_ d: ProjectDraft, id: Int64?, section: ProjectEditSection,
                     clone: Bool) async throws -> (id: Int64, refreshFailed: Bool) {
      guard let store else { throw PMError("数据库未初始化") }
      let pid = try await store.save(d, projectID: id, section: section)
      editorNeedsRefresh = true
      if !detailTabs.items.isEmpty { detailRevision = UUID() }
      do {
        if (section == .git || id == nil), !root.isEmpty {
          let found = try await store.scan(root: URL(fileURLWithPath: root))
          let scannedRoot = try await store.setting("project_root_path")
          editorScanSnapshot = (scannedRoot, found)
        }
        if section == .git, clone {
          // Dashboard projects may intentionally be stale during editing.
          let current = try await store.projects()
          for t in RepoType.ordered(d.git.keys) where !(d.git[t] ?? "").isEmpty {
            if let p = current.first(where: { $0.id == pid }),
               let r = p.repositories.first(where: { $0.type == t }),
               r.manualPath.isEmpty, ["NOT_CLONED", "FAILURE", "MISSING"].contains(r.status) {
              startClone(pid, t)
            }
          }
        }
        return (pid, false)
      } catch {
        // The commit succeeded. Never let a follow-up error create a second project.
        return (pid, true)
      }
    }
    func editorDidDismiss() {
      guard editing == nil, editorNeedsRefresh else { return }
      editorNeedsRefresh = false
      detailRevision = UUID()
      let scanSnapshot = editorScanSnapshot
      editorScanSnapshot = nil
      Task {
        do {
          if let scanSnapshot {
            root = scanSnapshot.root
            candidates = scanSnapshot.candidates
          }
          try await reload()
        } catch { self.error = error.localizedDescription }
      }
    }
    private func refreshAfterClone() async throws {
      if editing != nil {
        editorNeedsRefresh = true
      } else {
        try await reload()
      }
    }
    func setArchived(_ p: Project, archived: Bool) {
      Task {
        do {
          guard let store else { throw PMError("数据库未初始化") }
          try await store.setArchived(projectID: p.id, archived: archived)
          // Status does not affect active tasks; refresh only local project metadata.
          projects = try await store.projects()
          await refreshDirectoryAvailability()
        } catch { self.error = error.localizedDescription }
      }
    }
    func remove(_ p: Project) {
      Task {
        do {
          try await store?.delete(projectID: p.id)
          searchCounts.removeValue(forKey: p.id)
          try await reload()
        } catch { self.error = error.localizedDescription }
      }
    }
    func choose(_ p: Project, _ t: RepoType, _ path: String) {
      Task {
        do {
          try await store?.chooseRepository(projectID: p.id, type: t, relative: path)
          try await reload()
        } catch { self.error = error.localizedDescription }
      }
    }
    func startClone(_ id: Int64, _ type: RepoType) {
      guard let store else { return }
      Task {
        do {
          try await GitClone.run(store: store, projectID: id, type: type) { [weak self] line in
            Task { @MainActor in self?.cloneHistory.append(line, projectID: id) }
          }
          try await refreshAfterClone()
        } catch {
          self.error = error.localizedDescription
          try? await refreshAfterClone()
        }
      }
      Task {
        try? await Task.sleep(for: .milliseconds(200))
        try? await refreshAfterClone()
      }
    }
    func open(
      _ address: String, override: String = "",
      onFailure: (@MainActor (String) -> Void)? = nil
    ) {
      // Ordinary Open retains its existing error handling. A login fallback supplies
      // a dedicated toast failure handler instead of the global alert state.
      let report: @MainActor (String) -> Void = onFailure ?? { [weak self] message in
        self?.error = message
      }
      guard let url = BrowserLoginPlan.webAddress(address) else {
        report("访问地址无效，请填写完整的 http:// 或 https:// 地址")
        return
      }
      let bundle =
        (override.isEmpty ? browser : override) == "SAFARI"
        ? "com.apple.Safari" : "com.google.Chrome"
      guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
        report("指定浏览器未安装")
        return
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration) { application, failure in
        if failure != nil || application == nil {
          Task { @MainActor in report("无法打开浏览器，请检查浏览器安装状态及访问地址。") }
        }
      }
    }
    var colorScheme: ColorScheme? {
      appearance == "dark" ? .dark : appearance == "light" ? .light : nil
    }
  }
  /// One menu for all export entry points. A native save panel is presented in
  /// the active window context; no dashboard alert is used from a detail sheet.
  @MainActor struct ConfigurationExportMenu: View {
    @EnvironmentObject var m: AppModel
    var project: Project? = nil
    var iconOnly = true
    var body: some View {
      ConfigurationExportControl(m: m, project: project, iconOnly: iconOnly,
        enabled: m.store != nil && (project != nil || !m.projects.isEmpty))
    }
  }

  // The card variant receives explicit inputs rather than observing AppModel.
  @MainActor struct ConfigurationExportControl: View {
    let m: AppModel
    var project: Project? = nil
    var iconOnly = true
    let enabled: Bool
    @State private var busy = false
    @State private var failure: String?
    var body: some View {
      Menu {
        ForEach(ConfigurationExportScope.allCases) { scope in
          Button(scope.title) { export(scope) }
        }
      } label: {
        if iconOnly {
          Image(systemName: "square.and.arrow.up").workspaceIconGlyph()
        } else {
          Label("导出配置", systemImage: "square.and.arrow.up")
        }
      }
      .menuStyle(.borderlessButton)
      .menuIndicator(iconOnly ? .hidden : .visible)
      .fixedSize()
      .workspaceBorderedControl(iconOnly: iconOnly, showsBorder: false)
      .disabled(busy || !enabled)
      .workspaceTooltip(project == nil ? "导出所有项目配置" : "导出当前项目配置")
      .accessibilityLabel(project == nil ? "导出所有项目配置" : "导出当前项目配置")
      .alert("导出失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("确定") { failure = nil }
      } message: { Text(failure ?? "") }
    }
    private func export(_ scope: ConfigurationExportScope) {
      guard !busy, let store = m.store else { return }
      // Explain credential exposure before fetching or writing the snapshot.
      let panel = NSSavePanel()
      panel.title = scope.title
      panel.message = "导出文件包含明文账号、密码及连接配置，请妥善保管。不会导出本机绑定路径。"
      panel.allowedContentTypes = [.json]
      panel.canCreateDirectories = true
      panel.nameFieldStringValue = ConfigurationExport.filename(projectName: project?.name, scope: scope)
      guard panel.runModal() == .OK, let url = panel.url else { return }
      busy = true
      let id = project?.id
      Task {
        defer { busy = false }
        do {
          let data = try await store.exportConfiguration(projectID: id, scope: scope)
          try await Task.detached(priority: .utility) { try ConfigurationExport.write(data, to: url) }.value
        } catch { failure = (error as? PMError)?.message ?? "无法导出配置，请检查项目和目标目录权限。" }
      }
    }
  }

  /// A global import entry: preview matching before writing any configuration.
  @MainActor struct ConfigurationImportButton: View {
    @EnvironmentObject var m: AppModel
    @State private var session: ImportSession?
    @State private var reading = false
    @State private var failure: String?
    private struct ImportSession: Identifiable {
      let id = UUID()
      let file: ConfigurationImport
      let preview: ConfigurationImportPreview
    }
    var body: some View {
      Button { chooseFile() } label: {
        Label("导入配置", systemImage: "square.and.arrow.down").labelStyle(.iconOnly).workspaceIconGlyph()
      }
      .workspaceIconAction()
      .workspaceTooltip("导入配置（按 Git 地址覆盖）")
      .accessibilityLabel("导入配置")
      // Ordinary refresh must not change the import button's appearance.
      // ProjectStore serializes scanning and preview/commit; commit revalidates the preview.
      .disabled(reading || session != nil || m.store == nil)
      .sheet(item: $session) { selected in
        WorkspaceSheet(width: 680, height: 480) {
          ConfigurationImportSheet(file: selected.file, preview: selected.preview).environmentObject(m)
        }
      }
      .alert("无法读取导入配置", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("确定") { failure = nil }
      } message: { Text(failure ?? "") }
    }
    private func chooseFile() {
      guard let store = m.store, !reading, session == nil else { return }
      let panel = NSOpenPanel()
      panel.title = "导入项目配置"
      panel.message = "请选择 ProjectManager 导出的 JSON 文件。导入前将预览匹配结果。"
      panel.allowedContentTypes = [.json]
      panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let url = panel.url else { return }
      reading = true
      Task {
        defer { reading = false }
        do {
          let file = try await Task.detached(priority: .utility) { try ConfigurationImport.read(from: url) }.value
          let preview = try await store.previewConfigurationImport(file)
          session = ImportSession(file: file, preview: preview)
        } catch { failure = (error as? PMError)?.message ?? "读取配置文件失败，请检查文件权限。" }
      }
    }
  }

  @MainActor private struct ConfigurationImportSheet: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    let file: ConfigurationImport
    let preview: ConfigurationImportPreview
    @State private var resolvedPreview: ConfigurationImportPreview
    init(file: ConfigurationImport, preview: ConfigurationImportPreview) {
      self.file = file; self.preview = preview
      _resolvedPreview = State(initialValue: preview)
    }
    @State private var saving = false
    @State private var completed = false
    @State private var message: String?
    @State private var warning = false
    private var scopeTitle: String {
      switch preview.scope { case .all: return "全部环境"; case .test: return "测试环境"; case .production: return "生产环境" }
    }
    var body: some View {
      VStack(spacing: 0) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 5) {
            Text(completed ? "配置导入完成" : "导入项目配置").font(.title3.weight(.semibold))
            Text("\(scopeTitle) · 覆盖 \(resolvedPreview.overwriteCount) 个 · 新增 \(resolvedPreview.createCount) 个").foregroundStyle(.secondary)
          }
          Spacer()
          WorkspaceCloseButton { if !saving { dismiss() } }.disabled(saving)
        }.padding(16)
        Divider()
        VStack(alignment: .leading, spacing: 8) {
          Text("按 Git 地址自动匹配；未匹配时可新增或手动绑定已有项目。名称不参与自动匹配。导入范围内的旧配置将被替换（包括空列表），共用项目名称、备注及 Git 远程地址也会更新。本地目录、其他环境及构建历史保留。")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
          if preview.noGitCount > 0 {
            Label("\(preview.noGitCount) 个项目没有远程 Git 地址；未手动绑定时将新增，重复导入可能产生重复项目。", systemImage: "exclamationmark.triangle")
              .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        Divider()
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(resolvedPreview.rows) { row in
              HStack(alignment: .top, spacing: 12) {
                Image(systemName: row.existingID == nil ? "plus.circle" : "arrow.triangle.2.circlepath")
                  .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.importedName).font(.callout.weight(.medium))
                  Text(row.existingName.map { "覆盖现有项目：\($0)" } ?? "未匹配到相同 Git 地址 · 新建项目").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if preview.rows[row.id].existingID == nil {
                  Menu {
                    Button("新增项目（不绑定）") { chooseTarget(nil, for: row.id) }
                    Divider()
                    if preview.candidates.isEmpty { Text("没有可绑定的本地项目") }
                    ForEach(preview.candidates) { candidate in
                      Button("\(candidate.name) · \(candidate.folder)") { chooseTarget(candidate.id, for: row.id) }
                        .disabled(resolvedPreview.rows.contains { $0.id != row.id && $0.existingID == candidate.id })
                    }
                  } label: {
                    Label(resolvedPreview.manualBindings[row.id] == nil ? "手动绑定" : "更换绑定", systemImage: "link")
                      .font(.callout)
                  }
                  .menuStyle(.borderlessButton).fixedSize().disabled(saving || completed)
                }
                Text(resolvedPreview.manualBindings[row.id] != nil ? "手动覆盖" : (row.existingID == nil ? "新增" : "覆盖"))
                  .font(.caption.weight(.medium)).foregroundStyle(.secondary)
              }.padding(.vertical, 10).padding(.horizontal, 16)
              Divider().padding(.leading, 16)
            }
          }
        }.frame(maxHeight: .infinity)
        Divider()
        if let message {
          Label(message, systemImage: warning ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.callout).foregroundStyle(warning ? Color.orange : Color.green)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(12)
        }
        HStack(spacing: 12) {
          Text("仅写入本地配置，不执行 Git Clone 或 Jenkins 请求。")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
          if saving { ProgressView().controlSize(.small) }
          if !completed {
            Button("确认导入") { commit() }.workspacePrimaryAction().disabled(saving)
          }
        }.padding(16)
      }.interactiveDismissDisabled(saving)
    }
    private func chooseTarget(_ target: Int64?, for rowID: Int) {
      guard !saving, !completed else { return }
      var choices = resolvedPreview.manualBindings
      choices[rowID] = target
      do {
        resolvedPreview = try preview.applyingManualBindings(choices)
        message = nil
      } catch {
        warning = true; message = (error as? PMError)?.message ?? "无法绑定该项目"
      }
    }
    private func commit() {
      guard !saving, !completed, let store = m.store else { return }
      saving = true; message = nil
      Task {
        defer { saving = false }
        do {
          let result = try await store.importConfiguration(file, confirmed: resolvedPreview)
          completed = true
          do {
            try await m.reload()
            warning = false; message = "导入成功：覆盖 \(result.overwriteCount) 个，新增 \(result.createCount) 个项目。"
          } catch {
            warning = true; message = "配置已导入，但刷新失败，请重新打开软件查看。"
          }
        } catch {
          warning = true; message = (error as? PMError)?.message ?? "导入失败，配置未写入，请检查文件内容。"
        }
      }
    }
  }

  // Session lifetime is independent of the visible tab.
  @MainActor final class ProjectDetailSession: Identifiable, ObservableObject {
    let id = UUID()
    let projectID: Int64
    var title: String
    var section = "TEST"
    var snapshot: ProjectDetailSnapshot?
    var revision: UUID?
    let inspectorExpansion = ProjectInspectorExpansion()
    let inspectorTests = ProjectInspectorDatabaseTests()
    @Published var terminals: [ProjectTerminalSession] = []
    @Published var activeTerminal: ProjectTerminalSession?
    // Keep one chronological order across all workspace types, independent
    // of the arrays retaining each terminal, Git model and i18n descriptor.
    @Published private(set) var workspaceTabOrder: [String] = []

    func recordWorkspaceTab(_ id: String) {
      guard !workspaceTabOrder.contains(id) else { return }
      workspaceTabOrder.append(id)
    }

    func removeWorkspaceTab(_ id: String) {
      workspaceTabOrder.removeAll { $0 == id }
    }

    init(_ project: Project) { projectID = project.id; title = project.name }
  }

  @MainActor final class ProjectDetailTabs: ObservableObject {
    @Published private(set) var items: [ProjectDetailSession] = []
    @Published var selectedID: Int64?
    var active: ProjectDetailSession? { items.first { $0.projectID == selectedID } }
    func open(_ project: Project) {
      if !items.contains(where: { $0.projectID == project.id }) { items.append(ProjectDetailSession(project)) }
      selectedID = project.id
    }
    func close(_ id: Int64) {
      guard let index = items.firstIndex(where: { $0.projectID == id }) else { return }
      if selectedID == id { selectedID = index > 0 ? items[index - 1].projectID : nil }
      items.remove(at: index).terminals.forEach { $0.stop() }
    }
    func closeOthers(keeping projectID: Int64) {
      guard items.contains(where: { $0.projectID == projectID }) else { return }
      for id in items.map(\.projectID) where id != projectID { close(id) }
      selectedID = projectID
    }
    func closeAll() {
      for id in items.map(\.projectID) { close(id) }
      selectedID = nil
    }
    func reconcile(_ projects: [Int64: Project]) {
      for tab in items.filter({ projects[$0.projectID] == nil }) { close(tab.projectID) }
      var renamed = false
      for tab in items {
        if let name = projects[tab.projectID]?.name, name != tab.title { tab.title = name; renamed = true }
      }
      if renamed { objectWillChange.send() }
    }
  }

  /// A transparent SwiftUI sibling still receives every layout proposal. Give
  /// each tab its own layout root and keep its last frame while it is hidden.
  /// Keep the native view in the window so scroll, tasks and first responder
  /// lifecycle survive selection changes. SwiftUI owns eviction via ForEach.
  @MainActor struct WorkspacePage<Content: View, Revision: Equatable>: NSViewRepresentable {
    let active: Bool
    let revision: Revision
    @ViewBuilder let content: () -> Content

    final class Container: NSView {
      private var host: NSHostingView<Content>?
      private var revision: Revision?
      private var active = false
      private var animatingZoom = false
      private var scaled = false
      private var pendingFit: Task<Void, Never>?

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? {
        guard active else { return nil }
        // A click immediately after a zoom must target the final coordinates.
        if pendingFit != nil {
          switch NSApp.currentEvent?.type {
          case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel: finishZoom()
          default: break
          }
        }
        return super.hitTest(point)
      }

      func update(_ page: WorkspacePage) {
        let changed = active != page.active
        active = page.active
        if changed || (pendingFit != nil && revision != page.revision) { resetZoom() }
        guard active || changed else { return }
        if let host {
          if changed || revision != page.revision { host.rootView = page.content() }
          if changed { host.isHidden = !active }
        } else {
          let host = NSHostingView(rootView: page.content())
          host.sizingOptions = []
          host.autoresizingMask = []
          autoresizesSubviews = false
          clipsToBounds = true
          wantsLayer = true
          self.host = host
          if !bounds.isEmpty { host.frame = bounds }
          addSubview(host)
        }
        revision = page.revision
        if active { fitVisiblePage() }
      }

      override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if active { needsLayout = true }
      }

      override func layout() {
        super.layout()
        fitVisiblePage()
      }

      // AppKit animates a title-bar zoom as a sequence of live resizes.
      // Reuse the current layer tree for the intermediate frames. A mouse
      // drag still gets interactive layout and accurate hit testing.
      override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        if pendingFit != nil { finishZoom() }
        animatingZoom = active && NSEvent.pressedMouseButtons & 1 == 0
      }

      override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        guard animatingZoom else { return }
        guard scaled, host?.frame != bounds else { finishZoom(); return }
        // Let the settled viewport and native frame reach SwiftUI together.
        // Fall back if the window returns to an already published size.
        pendingFit = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
          guard !Task.isCancelled else { return }
          self?.finishZoom()
        }
      }

      private func finishZoom() {
        resetZoom()
        fitVisiblePage()
      }

      private func resetZoom() {
        pendingFit?.cancel()
        pendingFit = nil
        animatingZoom = false
        guard scaled else { return }
        setContentTransform(CATransform3DIdentity)
        scaled = false
      }

      private func setContentTransform(_ transform: CATransform3D) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayerTransform = transform
        CATransaction.commit()
      }

      private func fitVisiblePage() {
        guard active, let host, !bounds.isEmpty else { return }
        if animatingZoom, !host.frame.isEmpty, layer != nil {
          let sx = bounds.width / host.frame.width
          let sy = bounds.height / host.frame.height
          if scaled || sx != 1 || sy != 1 {
            setContentTransform(CATransform3DMakeScale(sx, sy, 1))
            scaled = true
          }
        } else if host.frame != bounds {
          host.frame = bounds
        }
      }
    }

    func makeNSView(context: Context) -> Container { Container() }
    func updateNSView(_ view: Container, context: Context) { view.update(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Container, context: Context) -> CGSize? {
      proposal.replacingUnspecifiedDimensions()
    }
  }

  @MainActor private struct ProjectDetailWorkspace: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.workspaceSize) private var size
    @ObservedObject var tabs: ProjectDetailTabs
    let home: DashboardHome

    var body: some View {
      let selected = tabs.active?.id
      ZStack(alignment: .topLeading) {
        WorkspacePage(active: selected == nil, revision: size) {
          home
            .environmentObject(model).environmentObject(model.buildLaunch)
            .environmentObject(model.buildActionsState)
            .environmentObject(model.buildHistory).environmentObject(model.cloneHistory)
            .environment(\.workspaceSize, size)
        }
        .allowsHitTesting(selected == nil)
        .accessibilityHidden(selected != nil)
        ForEach(tabs.items) { session in
          let active = selected == session.id
          WorkspacePage(active: active, revision: size) {
            ProjectDetail(session: session, isActive: active,
                          onClose: { tabs.close(session.projectID) })
              .environmentObject(model).environmentObject(model.buildLaunch)
              .environmentObject(model.buildActionsState)
              .environmentObject(model.buildHistory).environmentObject(model.cloneHistory)
              .environment(\.workspaceSize, size)
          }
          .allowsHitTesting(active)
          .accessibilityHidden(!active)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .transaction { $0.animation = nil }
      .onChange(of: selected, initial: true) { _, id in
        PerformanceDiagnostics.shared.updateContext([
          "screen": id == nil ? "dashboard" : "project",
          "tab": id == nil ? "all-projects" : "detail"
        ])
      }
    }
  }

  @MainActor private struct ProjectTabsBar: View {
    @ObservedObject var tabs: ProjectDetailTabs
    // Reserve symmetric space for window controls and primary toolbar actions.
    let windowWidth: CGFloat
    private var maximumToolbarWidth: CGFloat {
      max(homeWidth, windowWidth - 340)
    }
    private let homeWidth: CGFloat = 122
    private func tabWidth(_ tab: ProjectDetailSession) -> CGFloat {
      let textWidth = ceil((tab.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width)
      return min(220, max(126, textWidth + 88))
    }
    private var barWidth: CGFloat {
      let desired = tabs.items.isEmpty ? homeWidth : homeWidth + 9 + tabs.items.reduce(CGFloat(0)) { $0 + tabWidth($1) } + CGFloat(max(0, tabs.items.count - 1)) * 4
      return min(desired, maximumToolbarWidth)
    }
    private func tabShape(first: Bool = false, last: Bool = false) -> UnevenRoundedRectangle {
      UnevenRoundedRectangle(topLeadingRadius: first ? 14 : 7,
        bottomLeadingRadius: first ? 14 : 7,
        bottomTrailingRadius: last ? 14 : 7,
        topTrailingRadius: last ? 14 : 7)
    }
    var body: some View {
        Group {
          HStack(spacing: 4) {
            Button { tabs.selectedID = nil } label: {
              ZStack {
                tabShape(first: true, last: tabs.items.isEmpty)
                  .fill(tabs.selectedID == nil ? Color.accentColor.opacity(0.15) : Color.clear)
                Label("全部项目", systemImage: "square.grid.2x2")
                  .font(.callout.weight(tabs.selectedID == nil ? .semibold : .regular))
                  .lineLimit(1)
                  .padding(.horizontal, 10)
              }
              .frame(width: homeWidth, height: 28)
              .contentShape(Rectangle())
              .workspaceTabHover(selected: tabs.selectedID == nil, in: tabShape(first: true, last: tabs.items.isEmpty))
            }
            .buttonStyle(.plain)
            .frame(width: homeWidth, height: 28)
            .contentShape(Rectangle())
            .accessibilityAddTraits(tabs.selectedID == nil ? .isSelected : [])
              .contextMenu {
                Button("关闭全部") { tabs.closeAll() }.disabled(tabs.items.isEmpty)
              }
            if !tabs.items.isEmpty {
            WorkspaceActionDivider()
            ScrollViewReader { reader in
              ScrollView(.horizontal) {
                HStack(spacing: 4) {
                  ForEach(tabs.items) { tab in
                    HStack(spacing: 3) {
                      Button { tabs.selectedID = tab.projectID } label: {
                        Label(tab.title, systemImage: "folder")
                          .font(.callout.weight(tabs.selectedID == tab.projectID ? .semibold : .regular))
                          .lineLimit(1).frame(maxWidth: 160).contentShape(Rectangle())
                      }.buttonStyle(.plain)
                        .accessibilityAddTraits(tabs.selectedID == tab.projectID ? .isSelected : [])

                      Button { tabs.close(tab.projectID) } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                          .frame(width: 22, height: 26).contentShape(Rectangle())
                      }.buttonStyle(.plain).accessibilityLabel("关闭 " + tab.title)
                    }
                    .contentShape(Rectangle())
                    .background {
                      TabRightClickMenuBridge(
                        canCloseOthers: tabs.items.count > 1,
                        onClose: { tabs.close(tab.projectID) },
                        onCloseOthers: { tabs.closeOthers(keeping: tab.projectID) },
                        onCloseAll: { tabs.closeAll() }
                      )
                    }
                    .padding(.horizontal, 7).frame(width: tabWidth(tab), height: 28)
                      .background(tabs.selectedID == tab.projectID ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.035),
                                  in: tabShape(last: tab.id == tabs.items.last?.id))
                      .workspaceTabHover(selected: tabs.selectedID == tab.projectID, in: tabShape(last: tab.id == tabs.items.last?.id))
                      .workspaceTooltip(tab.title).id(tab.projectID)
                  }
                }
              }.scrollIndicators(.hidden)
                .onChange(of: tabs.selectedID) { _, id in if let id { reader.scrollTo(id, anchor: .center) } }
                .onAppear { if let id = tabs.selectedID { reader.scrollTo(id, anchor: .center) } }
            }
            }
          }.frame(height: 30)
        }
        .labelStyle(.titleAndIcon)
        .frame(width: barWidth)
    }
  }

  /// AppKit right-click bridge for tabs hosted inside the unified NSToolbar.
  /// SwiftUI contextMenu is unreliable in this principal toolbar item, so monitor
  /// right-clicks within each tab's exact bounds and present a native NSMenu.
  private struct TabRightClickMenuBridge: NSViewRepresentable {
    let canCloseOthers: Bool
    let onClose: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void

    func makeCoordinator() -> Coordinator {
      Coordinator()
    }

    func makeNSView(context: Context) -> TabRightClickMonitorView {
      let view = TabRightClickMonitorView()
      view.onRightClick = { [weak coordinator = context.coordinator] event, sourceView in
        coordinator?.showMenu(event: event, in: sourceView)
      }
      context.coordinator.update(
        canCloseOthers: canCloseOthers,
        onClose: onClose,
        onCloseOthers: onCloseOthers,
        onCloseAll: onCloseAll
      )
      view.coordinator = context.coordinator
      return view
    }

    func updateNSView(_ view: TabRightClickMonitorView, context: Context) {
      context.coordinator.update(
        canCloseOthers: canCloseOthers,
        onClose: onClose,
        onCloseOthers: onCloseOthers,
        onCloseAll: onCloseAll
      )
      view.coordinator = context.coordinator
    }

    static func dismantleNSView(_ view: TabRightClickMonitorView, coordinator: Coordinator) {
      view.stopMonitoring()
    }

    @MainActor final class Coordinator: NSObject {
      private var canCloseOthers = false
      private var onClose: () -> Void = {}
      private var onCloseOthers: () -> Void = {}
      private var onCloseAll: () -> Void = {}

      func update(canCloseOthers: Bool, onClose: @escaping () -> Void,
                  onCloseOthers: @escaping () -> Void, onCloseAll: @escaping () -> Void) {
        self.canCloseOthers = canCloseOthers
        self.onClose = onClose
        self.onCloseOthers = onCloseOthers
        self.onCloseAll = onCloseAll
      }

      func showMenu(event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let close = NSMenuItem(title: "关闭标签页", action: #selector(closeTab), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        let others = NSMenuItem(title: "关闭其它", action: #selector(closeOtherTabs), keyEquivalent: "")
        others.target = self
        others.isEnabled = canCloseOthers
        menu.addItem(others)
        menu.addItem(.separator())
        let all = NSMenuItem(title: "关闭全部", action: #selector(closeAllTabs), keyEquivalent: "")
        all.target = self
        menu.addItem(all)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
      }

      @objc private func closeTab() { onClose() }
      @objc private func closeOtherTabs() { onCloseOthers() }
      @objc private func closeAllTabs() { onCloseAll() }
    }
  }

  private final class TabRightClickMonitorView: NSView {
    weak var coordinator: TabRightClickMenuBridge.Coordinator?
    var onRightClick: ((NSEvent, NSView) -> Void)?
    private var eventMonitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      startMonitoringIfNeeded()
    }

    func stopMonitoring() {
      if let eventMonitor {
        NSEvent.removeMonitor(eventMonitor)
        self.eventMonitor = nil
      }
    }

    private func startMonitoringIfNeeded() {
      guard eventMonitor == nil, window != nil else { return }
      eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
        guard let self, let window = self.window, event.window === window else { return event }
        let point = self.convert(event.locationInWindow, from: nil)
        guard self.bounds.contains(point) else { return event }
        self.onRightClick?(event, self)
        return nil
      }
    }

    deinit {
      if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }
  }

  struct EditorSession: Identifiable {
    let id = UUID()
    let projectID: Int64?
    let draft: ProjectDraft?
    let root: String
    let projectName: String
    var initialSection: String = "general"
  }
  @MainActor final class ProjectAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
      PerformanceDiagnostics.shared.start()
    }
    func applicationWillTerminate(_ notification: Notification) {
      model?.detailTabs.items.flatMap(\.terminals).forEach { $0.stop() }
      model?.stopMonitoring()
    }
  }
  @main @MainActor struct ProjectManagerApp: App {
    @NSApplicationDelegateAdaptor(ProjectAppDelegate.self) private var delegate
    @StateObject private var model = AppModel()
    var body: some Scene {
      // Keep the window's preferred size explicit. Asking SwiftUI for the
      // maximum ideal content size makes AppKit's title-bar zoom perform an
      // expensive ideal-size negotiation across the entire workspace.
      mainWindow
    }
    private var mainWindow: some Scene {
      WindowGroup {
        WorkspaceWindowContent()
          .frame(minWidth: CGFloat(WorkspaceWindowLayout.minimumWidth), minHeight: 520)
          .environmentObject(model).environmentObject(model.buildLaunch)
          .environmentObject(model.buildActionsState)
          .environmentObject(model.buildHistory).environmentObject(model.cloneHistory)
          .preferredColorScheme(model.colorScheme).task {
          delegate.model = model
          await model.start()
          NSApp.appearance =
            model.appearance == "system"
            ? nil : NSAppearance(named: model.appearance == "dark" ? .darkAqua : .aqua)
        }
      }.defaultSize(width: 1050, height: 760)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { WorkspaceSettingsCommands(tabs: model.detailTabs) }
    }
  }
  // Route the application menu and Command-comma to the active dashboard,
  // rather than letting SwiftUI create a separate Settings window.
  private struct WorkspaceSettingsPresentationKey: FocusedValueKey {
    typealias Value = Binding<Bool>
  }
  private extension FocusedValues {
    var workspaceSettingsPresentation: Binding<Bool>? {
      get { self[WorkspaceSettingsPresentationKey.self] }
      set { self[WorkspaceSettingsPresentationKey.self] = newValue }
    }
  }
  @MainActor private struct WorkspaceSettingsCommands: Commands {
    @FocusedValue(\.workspaceSettingsPresentation) private var presentation
    @ObservedObject var tabs: ProjectDetailTabs
    var body: some Commands {
      // A terminal view can only live in one window.
      CommandGroup(replacing: .newItem) {}
      CommandGroup(replacing: .appSettings) {
        Button("设置…") { presentation?.wrappedValue = true }
          .keyboardShortcut(",", modifiers: .command)
          .disabled(presentation == nil || presentation?.wrappedValue == true)
      }
      CommandGroup(after: .appInfo) {
        Button("导出性能诊断日志…") {
          PerformanceDiagnostics.shared.exportLog()
        }
      }
      // Replace the system Close Window command, rather than competing for Cmd-W.
      // The permanent dashboard is not a closable tab.
      CommandGroup(replacing: .saveItem) {
        Button("关闭当前标签页") {
          guard let id = tabs.selectedID, let window = NSApp.keyWindow,
                window.attachedSheet == nil, window.sheetParent == nil,
                NSApp.modalWindow == nil else { return }
          tabs.close(id)
        }
        .keyboardShortcut("w", modifiers: .command)
        .disabled(presentation == nil || tabs.selectedID == nil)
      }
    }
  }
  // Sheets use the presenting window's content size, not their form's ideal size.
  private struct WorkspaceSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 1050, height: 760)
  }

  /// Publish a bounded stream of live viewport updates while resizing.
  /// A leading update keeps layout responsive, intermediate updates are
  /// coalesced to at most 20 Hz, and the final settled size is always applied.
  /// This avoids both the old end-only jump and per-frame SwiftUI invalidation.
  @MainActor private final class WorkspaceViewport: ObservableObject {
    @Published private(set) var size = WorkspaceSizeKey.defaultValue
    private var lastPublish = ContinuousClock.now
    private var pending: Task<Void, Never>?
    private let minimumInterval: Duration = .milliseconds(50)

    func measure(_ value: CGSize) {
      guard value.width > 0, value.height > 0, value != size else { return }
      PerformanceDiagnostics.shared.recordGeometryUpdate(value)
      let now = ContinuousClock.now
      let elapsed = lastPublish.duration(to: now)
      pending?.cancel()
      if elapsed >= minimumInterval {
        publish(value, at: now)
        return
      }
      let delay = minimumInterval - elapsed
      pending = Task { [weak self] in
        do { try await Task.sleep(for: delay) } catch { return }
        guard !Task.isCancelled else { return }
        self?.publish(value, at: .now)
      }
    }

    private func publish(_ value: CGSize, at instant: ContinuousClock.Instant) {
      pending = nil
      lastPublish = instant
      guard value != size else { return }
      size = value
    }
  }

  @MainActor private struct WorkspaceWindowContent: View {
    @StateObject private var viewport = WorkspaceViewport()
    var body: some View {
      Dashboard()
        .environment(\.workspaceSize, viewport.size)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { viewport.measure($0) }
    }
  }

  extension EnvironmentValues {
    var workspaceSize: CGSize {
      get { self[WorkspaceSizeKey.self] }
      set { self[WorkspaceSizeKey.self] = newValue }
    }
  }
  @MainActor struct WorkspaceSheet<Content: View>: View {
    @Environment(\.workspaceSize) private var parentSize
    let preferredWidth: CGFloat
    let preferredHeight: CGFloat
    let content: Content
    init(width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content) {
      preferredWidth = width; preferredHeight = height; self.content = content()
    }
    var body: some View {
      let bounds = WorkspaceSheetLayout.size(parentWidth: Double(parentSize.width), parentHeight: Double(parentSize.height), preferredWidth: Double(preferredWidth), preferredHeight: Double(preferredHeight))
      let size = CGSize(width: CGFloat(bounds.width), height: CGFloat(bounds.height))
      content.frame(width: size.width, height: size.height)
        .environment(\.workspaceSize, size)
    }
  }
  @MainActor struct CopyButton: View {
    let value: String
    var title = "复制"
    @State private var copied = false
    @State private var reset: Task<Void, Never>?
    var body: some View {
      Button {
        let paste = NSPasteboard.general
        paste.clearContents()
        guard paste.setString(value, forType: .string) else { return }
        copied = true
        reset?.cancel()
        reset = Task {
          try? await Task.sleep(for: .seconds(2))
          if !Task.isCancelled { copied = false }
        }
      } label: {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
          .workspaceIconGlyph()
          .accessibilityLabel(copied ? "已复制" : title)
          .foregroundStyle(copied ? Color.green : Color.primary)
      }.workspaceIconAction().workspaceTooltip(copied ? "已复制" : title)
    }
  }
  func statusName(_ s: String) -> String {
    switch s {
    case "SUCCESS": return "已拉取"
    case "NOT_GIT": return "非 Git 仓库"
    case "MISSING": return "目录缺失"
    case "CONFLICT": return "目录冲突"
    case "CLONING": return "拉取中"
    case "FAILURE": return "拉取失败"
    case "PRESENT": return "本地目录已关联"
    case "UNLINKED": return "仅配置"
    default: return "未拉取"
    }
  }
  // Keystrokes update only the small search field. The dashboard receives a
  // trimmed, debounced query, and clearing applies immediately.
  @MainActor private struct DashboardSearchField: View {
    @Binding var appliedQuery: String
    let width: CGFloat
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    private func clearSearch() {
      search = ""
      appliedQuery = ""
    }
    // Reserve the clear-button slot even when the search is empty. Its 28 pt
    // hit target must not increase the header height when typing starts.
    var body: some View {
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: WorkspaceDesign.iconSize))
          .foregroundStyle(.secondary)
          .workspaceTooltip("搜索项目")
        TextField("搜索项目", text: $search)
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .accessibilityLabel("搜索项目")
          .frame(maxWidth: .infinity)
        ZStack {
          Color.clear.allowsHitTesting(false).accessibilityHidden(true)
          if !search.isEmpty {
            WorkspaceIconButton(symbol: "xmark.circle.fill", title: "清空搜索") { clearSearch() }
          }
        }
        .frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.logControlHeight, alignment: .trailing)
      }
      .padding(.leading, WorkspaceDesign.compact)
      .frame(width: width, height: 32)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius))
      .overlay {
        RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
          .strokeBorder(searchFocused ? Color.accentColor : Color.primary.opacity(contrast == .increased ? 0.48 : 0.18), lineWidth: searchFocused ? 2 : 1)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .task(id: search) {
        let raw = search
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
          do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
        guard !Task.isCancelled, raw == search else { return }
        if appliedQuery != query { appliedQuery = query }
      }
    }
  }

  @MainActor private struct DashboardHome: View {
    @EnvironmentObject private var m: AppModel
    @EnvironmentObject private var buildLaunch: BuildLaunchState
    @Environment(\.workspaceSize) private var workspaceSize
    @Binding var remove: Project?
    @Binding var configuringProject: Project?
    @Binding var buildLog: DashboardLogSession?
    @Binding var detailPopup: ProjectDetailSession?
    @State private var appliedQuery = ""
    @State private var searchReset = 0
    private func clearSearch() {
      appliedQuery = ""
      searchReset += 1
    }
    @ViewBuilder private func projectContent(_ filtered: [Project]) -> some View {
      switch ProjectDashboardState.resolve(loading: m.initializing || m.scanning, ready: m.store != nil,
        root: m.root, total: m.projects.count, matches: filtered.count, searching: !appliedQuery.isEmpty) {
      case .loading:
        VStack(spacing: 12) {
          ProgressView().controlSize(.large)
          Text(m.scanning ? "正在扫描项目" : "正在加载项目").font(.headline)
          Text("读取本地目录和项目配置").font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      case .setup:
        WorkspaceEmptyPage(title: "开始管理你的项目", detail: "选择代码根目录，自动发现 API 和 Admin API 仓库；也可以手动创建仅配置项目。", symbol: "folder.badge.plus") {
          Button("选择根目录") { m.chooseRoot() }.workspacePrimaryAction()
          Button("手动新增") { m.edit() }.workspaceSecondaryAction()
        }
      case .empty:
        WorkspaceEmptyPage(title: "还没有项目", detail: "当前目录未发现符合规则的仓库。可以刷新扫描、选择其他目录或手动新增项目。", symbol: "folder") {
          Button("新增项目") { m.edit() }.workspacePrimaryAction()
          Button("重新扫描") { Task { await m.scan() } }.workspaceSecondaryAction()
          Button("更换目录") { m.chooseRoot() }.buttonStyle(.link)
        }
      case .noMatches:
        WorkspaceEmptyPage(title: "没有匹配的项目", detail: "请尝试其他项目名称，或清除当前搜索条件。", symbol: "magnifyingglass") {
          Button("清除搜索") { clearSearch() }.workspacePrimaryAction()
        }
      case .unavailable:
        WorkspaceEmptyPage(title: "无法加载项目", detail: "项目配置尚未初始化。请查看错误信息，关闭并重新启动应用。", symbol: "exclamationmark.triangle") {
          Button("关闭应用") { NSApp.terminate(nil) }.workspaceSecondaryAction()
        }
      case .projects:
        projectGrid(filtered)
      }
    }
    private func projectGrid(_ filtered: [Project]) -> some View {
      let _ = PerformanceDiagnostics.shared.updateContext([
        "project_count": m.projects.count,
        "visible_project_count": filtered.count
      ])
      return DashboardGrid(m: m, projects: filtered, mode: m.gridMode,
        layoutWidth: workspaceSize.width,
        availability: m.directoryAvailability,
        availabilityRevision: m.directoryAvailabilityRevision,
        projectsRevision: m.projectsRevision,
        searchIndexRevision: m.searchIndexRevision,
        filterQuery: appliedQuery,
        tools: m.repositoryTools,
        bindingsRevision: m.bindingsRevision, buildRevision: buildLaunch.buildRevision,
        launching: buildLaunch.launching, failed: buildLaunch.failedLaunchIDs,
        exportEnabled: m.store != nil,
        onOpenDetailPopup: { project in
          m.recordSearchSelection(project.id)
          detailPopup = ProjectDetailSession(project)
        },
        onConfigure: { m.recordSearchSelection($0.id); configuringProject = $0 }, onRemove: { remove = $0 },
        onOpenLog: { projectID, route in buildLog = DashboardLogSession(projectID: projectID, route: route) })
        .equatable()
    }
    var body: some View {
      let filtered = m.filteredProjects(appliedQuery)
      let archivedCount = m.searchIndex.archivedCount
      let margin = CGFloat(WorkspaceWindowLayout.dashboardMargin)
      return VStack(spacing: 0) {
        HStack(spacing: workspaceSize.width < 680 ? WorkspaceDesign.compact : WorkspaceDesign.row) {
          VStack(alignment: .leading, spacing: 4) {
            Text("全部项目").font(.title.weight(.semibold))
            Text("\(m.projects.count - archivedCount) 个在架 · \(archivedCount) 个已下架 · \(m.searchIndex.repositoryCount) 个仓库")
              .foregroundStyle(.secondary).font(.subheadline.monospacedDigit()).lineLimit(1)
          }
          Spacer(minLength: WorkspaceDesign.compact)
          DashboardSearchField(appliedQuery: $appliedQuery, width: CGFloat(WorkspaceWindowLayout.searchWidth(windowWidth: Double(workspaceSize.width)))).id(searchReset)
          HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
            ConfigurationImportButton()
            ConfigurationExportMenu()
            WorkspaceIconButton(symbol: "arrow.clockwise", title: "刷新项目") {
              Task { await m.scan() }
            }.disabled(m.scanning || m.root.isEmpty)
          }
          WorkspaceActionDivider()
          Button { m.edit() } label: {
            Image(systemName: "folder.badge.plus").workspaceIconGlyph()
          }.buttonStyle(.borderedProminent).controlSize(.regular)
            .workspaceTooltip("新增项目").accessibilityLabel("新增项目")
            .disabled(m.store == nil)
        }.padding(.horizontal, margin).padding(.vertical, WorkspaceDesign.row)
          .background(Color(nsColor: .windowBackgroundColor))
        Divider()
        projectContent(filtered).frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(nsColor: .windowBackgroundColor))
        Divider()
        HStack {
          Image(systemName: "folder").font(.system(size: 14)).workspaceTooltip("项目根目录")
          Text(m.root.isEmpty ? "未设置根目录" : m.root).lineLimit(1).truncationMode(.middle)
          Spacer()
          if m.scanning {
            ProgressView().controlSize(.small)
            Text("扫描中")
          } else {
            Text("\(filtered.count) 个项目")
          }
        }.foregroundStyle(.secondary).font(.caption.monospacedDigit())
          .padding(.horizontal, margin).padding(.vertical, WorkspaceDesign.compact)
        if !m.buildNotice.isEmpty {
          Text(m.buildNotice).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
        }
      }
      .onChange(of: appliedQuery) { _, query in m.updateSearchSession(query) }
    }
  }

  @MainActor struct Dashboard: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.workspaceSize) private var workspaceSize
    @State private var remove: Project?
    @State private var configuringProject: Project?
    @State private var buildLog: DashboardLogSession?
    @State private var showSettings = false
    @State private var detailPopup: ProjectDetailSession?
    // The editor belongs to the presenting detail sheet when one is open.
    private var dashboardEditor: Binding<EditorSession?> {
      Binding(get: { detailPopup == nil ? m.editing : nil },
              set: { if detailPopup == nil { m.editing = $0 } })
    }
    private var settingsPresentation: Binding<Bool> {
      Binding(get: { showSettings }, set: { value in
        if !value || (m.editing == nil && configuringProject == nil && buildLog == nil && detailPopup == nil) {
          showSettings = value
        }
      })
    }
    @ToolbarContentBuilder private var dashboardToolbar: some ToolbarContent {

        ToolbarItem(placement: .principal) {
          ProjectTabsBar(tabs: m.detailTabs, windowWidth: workspaceSize.width)
        }
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            m.update("project_grid_mode", m.gridMode == .adaptive ? "single" : "adaptive")
          } label: {
            Image(systemName: m.gridMode == .adaptive ? "rectangle.grid.1x2" : "square.grid.2x2")
          }
          .disabled(m.store == nil)
          .workspaceTooltip(m.gridMode == .adaptive ? "切换为单列网格" : "切换为自适应网格")
          .accessibilityLabel(m.gridMode == .adaptive ? "切换为单列网格" : "切换为自适应网格")
          Menu {
            ForEach([("system", "跟随系统"), ("light", "浅色模式"), ("dark", "暗黑模式")], id: \.0) { v in
              Button {
                m.update("appearance_mode", v.0)
              } label: {
                if m.appearance == v.0 { Label(v.1, systemImage: "checkmark") } else { Text(v.1) }
              }
            }
          } label: {
            Image(
              systemName: m.appearance == "dark"
                ? "moon" : m.appearance == "light" ? "sun.max" : "circle.lefthalf.filled")
          }.workspaceTooltip("切换外观").accessibilityLabel("切换外观")
          Button { settingsPresentation.wrappedValue = true } label: { Image(systemName: "gearshape") }
            .workspaceTooltip("系统设置").accessibilityLabel("系统设置")
        }
    }

    private var dashboardPresentations: some View {
      Color.clear
        .sheet(isPresented: $showSettings) {
          WorkspaceSheet(width: 760, height: 580) { SettingsView().environmentObject(m) }
        }.sheet(item: dashboardEditor, onDismiss: { m.editorDidDismiss() }) { s in
          WorkspaceSheet(width: 960, height: 680) { ProjectEditorLoader(session: s, m: m) }
        }.sheet(item: $detailPopup) { session in
          WorkspaceSheet(width: 960, height: 680) {
            ProjectDetail(session: session, isActive: true, onClose: { detailPopup = nil })
              .sheet(item: $m.editing, onDismiss: { m.editorDidDismiss() }) { s in
                WorkspaceSheet(width: 960, height: 680) { ProjectEditorLoader(session: s, m: m) }
              }
              .alert("操作失败", isPresented: Binding(
                get: { m.error != nil && m.editing == nil },
                set: { if !$0 && m.editing == nil { m.error = nil } }
              )) {
                Button("确定") { m.error = nil }
              } message: {
                Text(m.error ?? "")
              }
          }
        }.sheet(item: $configuringProject) { p in
          JobConfigurationSheet(projectID: p.id).environmentObject(m)
        }.sheet(item: $buildLog) { session in
          WorkspaceSheet(width: 920, height: 640) {
            BuildLogRouteView(projectID: session.projectID, route: session.route).environmentObject(m)
          }
        }.alert(
          "操作失败", isPresented: Binding(get: { m.error != nil && m.editing == nil && configuringProject == nil && buildLog == nil && detailPopup == nil && !showSettings }, set: { if !$0 && m.editing == nil && configuringProject == nil && buildLog == nil && detailPopup == nil && !showSettings { m.error = nil } })
        ) {
          Button("确定") { m.error = nil }
        } message: {
          Text(m.error ?? "")
        }.confirmationDialog(
          "移除项目管理记录？", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
          titleVisibility: .visible
        ) {
          Button("移除", role: .destructive) {
            if let p = remove { m.remove(p) }
            remove = nil
          }
          Button("取消", role: .cancel) { remove = nil }
        } message: {
          Text("不会删除本地源码。")
        }
    }

    var body: some View {
      ProjectDetailWorkspace(tabs: m.detailTabs, home: DashboardHome(
        remove: $remove, configuringProject: $configuringProject,
        buildLog: $buildLog, detailPopup: $detailPopup))
      .frame(minWidth: CGFloat(WorkspaceWindowLayout.minimumWidth), minHeight: 520)
      .toolbar { dashboardToolbar }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        Task {
          await m.refreshRepositoryTools()
          await m.refreshDirectoryAvailability()
        }
      }
      .focusedSceneValue(\.workspaceSettingsPresentation, settingsPresentation)
      .background { dashboardPresentations.frame(width: 0, height: 0) }
    }
  }

  private struct DashboardLogSession: Identifiable {
    let id = UUID()
    let projectID: Int64
    let route: BuildLogRoute
  }

  /// A stable, equatable grid boundary. Presenting a sheet, typing in a form,
  /// changing settings unrelated to the grid, or logging must not rebuild it.
  @MainActor private struct DashboardGrid: View, Equatable {
    let m: AppModel
    let projects: [Project]
    let mode: ProjectGridMode
    let layoutWidth: CGFloat
    let availability: [Int64: ProjectDirectoryAvailability]
    let availabilityRevision: Int
    let projectsRevision: Int
    let searchIndexRevision: Int
    let filterQuery: String
    let tools: RepositoryToolAvailability
    let bindingsRevision: Int
    let buildRevision: Int
    let launching: Set<Int64>
    let failed: Set<Int64>
    let exportEnabled: Bool
    let onOpenDetailPopup: (Project) -> Void
    let onConfigure: (Project) -> Void
    let onRemove: (Project) -> Void
    let onOpenLog: (Int64, BuildLogRoute) -> Void
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.m === rhs.m && lhs.projectsRevision == rhs.projectsRevision
        && lhs.searchIndexRevision == rhs.searchIndexRevision
        && lhs.filterQuery == rhs.filterQuery && lhs.mode == rhs.mode
        && lhs.layoutWidth == rhs.layoutWidth
        && lhs.availabilityRevision == rhs.availabilityRevision && lhs.tools == rhs.tools
        && lhs.bindingsRevision == rhs.bindingsRevision && lhs.buildRevision == rhs.buildRevision
        && lhs.launching == rhs.launching && lhs.failed == rhs.failed
        && lhs.exportEnabled == rhs.exportEnabled
    }
    var body: some View {
      let startedAt = DispatchTime.now().uptimeNanoseconds
      // Reuse the window's measured width instead of nesting another GeometryReader.
      let spacing = CGFloat(ProjectGridMode.spacing)
      let margin = CGFloat(WorkspaceWindowLayout.dashboardMargin)
      let available = max(1, layoutWidth - 2 * margin)
      let count = mode.columnCount(contentWidth: Double(available))
      let cardWidth = floor((available - CGFloat(count - 1) * spacing) / CGFloat(count))
      let columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top), count: count)
      let content = ScrollView {
        LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
          ForEach(projects) { p in
            DashboardCard(m: m, p: p, rows: m.dashboardRows(projectID: p.id),
              availability: availability[p.id], tools: tools, exportEnabled: exportEnabled,
              compactActions: cardWidth < 580, onOpenDetailPopup: { onOpenDetailPopup(p) },
              onConfigure: { onConfigure(p) },
              onRemove: { onRemove(p) }, onOpenLog: { onOpenLog(p.id, $0) })
              .equatable()
          }
        }.padding(margin)
      }
      .workspaceFastControls()
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      PerformanceDiagnostics.shared.recordDuration("dashboard_grid_body_build", startedAt: startedAt,
        fields: ["project_count": projects.count, "column_count": count, "layout_width": Int(layoutWidth)])
      return content
    }
  }

  /// No EnvironmentObject subscription in a lazy card or its action controls.
  /// Equality ignores unrelated global state and changes to callback instances.
  @MainActor private struct DashboardCard: View, Equatable {
    let m: AppModel
    let p: Project
    let rows: [DashboardBuildRow]
    let availability: ProjectDirectoryAvailability?
    let tools: RepositoryToolAvailability
    let exportEnabled: Bool
    let compactActions: Bool
    let onOpenDetailPopup: () -> Void
    let onConfigure: () -> Void
    let onRemove: () -> Void
    let onOpenLog: (BuildLogRoute) -> Void
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.m === rhs.m && lhs.p == rhs.p && lhs.rows == rhs.rows
        && lhs.availability == rhs.availability && lhs.tools == rhs.tools
        && lhs.exportEnabled == rhs.exportEnabled && lhs.compactActions == rhs.compactActions
    }
    private var projectStatusSymbol: String {
      switch p.state {
      case "SUCCESS", "PRESENT": return "checkmark.circle"
      case "MISSING", "CONFLICT", "FAILURE", "NOT_GIT": return "exclamationmark.triangle"
      case "CLONING": return "arrow.down.circle"
      default: return "folder"
      }
    }
    private func projectActions(_ p: Project) -> some View {
      HStack(spacing: 4) {
        WorkspaceIconButton(symbol: "info.circle", title: "弹窗查看项目详情", action: onOpenDetailPopup)
        WorkspaceIconButton(symbol: "macwindow", title: "在 Tab 中打开项目详情") { m.openDetail(p) }
        WorkspaceIconButton(symbol: "square.and.pencil", title: "编辑项目") { m.edit(p) }
        ConfigurationExportControl(m: m, project: p, iconOnly: true, enabled: exportEnabled)
        WorkspaceIconButton(symbol: p.isArchived ? "arrow.up.bin" : "archivebox",
                            title: p.isArchived ? "重新上架" : "下架项目") {
          m.setArchived(p, archived: !p.isArchived)
        }
        WorkspaceIconButton(symbol: "trash", title: "移除项目", role: .destructive, action: onRemove)
      }.fixedSize()
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .top, spacing: 8) {
          VStack(alignment: .leading, spacing: 4) {
            Text(p.name).font(.system(.headline, design: .default).weight(.semibold)).lineLimit(1).workspaceTooltip(p.name)
            HStack(spacing: 6) {
              Label(statusName(p.state), systemImage: projectStatusSymbol)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).workspaceTooltip(statusName(p.state))
              if p.isArchived {
                Label("已下架", systemImage: "archivebox")
                  .font(.caption).imageScale(.large).foregroundStyle(.secondary).fixedSize().workspaceTooltip("已下架")
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          projectActions(p)
        }.frame(height: 40, alignment: .center)
        Divider()
        BuildControlsContent(m: m, projectID: p.id, project: p, rows: rows,
          availability: availability, tools: tools, inGrid: true, compactActions: compactActions, onConfigure: onConfigure, onOpenLog: onOpenLog)
      }.workspaceProjectHoverSurface(
        padding: WorkspaceDesign.group,
        archived: p.isArchived
      )
      .accessibilityElement(children: .contain)
    }
  }
  @MainActor struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.workspaceSize) private var workspaceSize
    @Environment(\.dismiss) private var dismiss
    @State private var section = "general"
    @State private var browserTesting = false
    @State private var browserTestResult = ""
    @State private var niceDBTesting = false
    @State private var niceDBTestResult = ""
    private let menuItems: [WorkspaceMenuItem] = [
      .init(id: "general", title: "通用", symbol: "gearshape"),
      .init(id: "cli", title: "终端与 CLI", symbol: "terminal"),
      .init(id: "browser", title: "浏览器", symbol: "globe"),
      .init(id: "jenkins", title: "Jenkins", symbol: "hammer"),
      .init(id: "nicedb", title: "NiceDB", symbol: "cylinder"),
      .init(id: "i18n", title: "国际化", symbol: "globe")
    ]
    private func testBrowser() {
      let selected = m.browser
      let bundle = selected == "SAFARI" ? "com.apple.Safari" : "com.google.Chrome"
      guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else {
        browserTestResult = "所选浏览器未安装。"
        return
      }
      browserTesting = true
      browserTestResult = ""
      Task {
        defer { browserTesting = false }
        do {
          let result = try await Task.detached {
            try BrowserLoginService.open(address: "about:blank", browser: selected, diagnostic: true)
          }.value
          browserTestResult = result == "TEST_OK" ? "浏览器自动化及 JavaScript 检测通过（1 + 1 = 2）。" : "未能确认 JavaScript 执行结果，请检查浏览器设置。"
        } catch { browserTestResult = error.localizedDescription }
      }
    }
    var body: some View {
      VStack(spacing: 0) {
        settingsHeader
        Divider()
        settingsContent
        Divider()
        settingsFooter
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("操作失败", isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) {
          Button("确定") { m.error = nil }
        } message: { Text(m.error ?? "") }
    }
    private var settingsHeader: some View {
      HStack {
        Text("系统设置").font(.title2.weight(.semibold))
        Spacer()
        WorkspaceCloseButton { dismiss() }
      }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.group)
        .background(.bar)
    }
    private var settingsContent: some View {
      HStack(spacing: 0) {
        WorkspaceSidebar(title: "设置分类", items: menuItems, selection: $section,
                         width: CGFloat(min(152, WorkspaceWindowLayout.sidebarWidth(contentWidth: Double(workspaceSize.width)))))
        Divider()
        settingsForm
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var settingsFooter: some View {
      HStack {
        Image(systemName: "checkmark.circle").foregroundStyle(.secondary).accessibilityHidden(true)
        Text("修改自动保存").font(.caption).foregroundStyle(.secondary)
        Spacer()
      }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.row)
        .background(.bar)
    }
    private var niceDBSettings: some View {
      Section("NiceDB CLI") {
        LabeledContent("可执行文件") {
          HStack {
            Text(m.niceDBCLIPath.isEmpty ? "自动查找" : m.niceDBCLIPath)
              .lineLimit(3).textSelection(.enabled)
            Button("选择…") {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = false
              panel.canChooseFiles = true
              panel.allowsMultipleSelection = false
              if panel.runModal() == .OK, let url = panel.url {
                niceDBTestResult = ""
                m.update("nicedb_cli_path", url.path)
              }
            }
            if !m.niceDBCLIPath.isEmpty {
              Button("自动查找") {
                niceDBTestResult = ""
                m.update("nicedb_cli_path", "")
              }
            }
          }
        }
        HStack {
          Button("检测 CLI") { testNiceDB() }.workspaceSecondaryAction().disabled(niceDBTesting)
          if niceDBTesting { ProgressView().controlSize(.small) }
        }
        if !niceDBTestResult.isEmpty {
          Text(niceDBTestResult).font(.callout).textSelection(.enabled)
        }
        Text("默认查找 ~/.local/bin/nicedb-cli、Homebrew、/usr/local/bin 和应用 PATH。检测只读取协议版本，不打开配置库。同步前请正常退出 NiceDB GUI；完成后重新打开。新连接：测试 → 开发环境，生产 → 生产环境，均不使用 TLS。已有连接更新 IP、端口、账号、密码及 TLS 等同步字段；仅更新同项目同环境匹配项，跨项目或环境冲突将阻止同步。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    private func testNiceDB() {
      let path = m.niceDBCLIPath
      niceDBTesting = true
      niceDBTestResult = ""
      Task {
        defer { niceDBTesting = false }
        do {
          try await Task.detached(priority: .utility) { try NiceDBCLI.check(configuredPath: path) }.value
          niceDBTestResult = "NiceDB CLI 协议 V1 检测通过。"
        } catch {
          niceDBTestResult = (error as? PMError)?.message ?? "NiceDB CLI 检测失败。"
        }
      }
    }
    @ViewBuilder private var settingsForm: some View {
      if section == "i18n" {
        InternationalizationSettingsSection(store: m.store)
      } else {
        Form {
        if section == "general" {
        Section("项目管理") {
          LabeledContent("项目根目录") {
            HStack {
              Text(m.root.isEmpty ? "未设置" : m.root).lineLimit(2)
              Button("选择…") { m.chooseRoot() }
            }
          }
          Text("启动时自动扫描，支持手动刷新").foregroundStyle(.secondary)
        }
        Section("外观") {
          Picker(
            "外观模式",
            selection: Binding(get: { m.appearance }, set: { m.update("appearance_mode", $0) })
          ) {
            Text("跟随系统").tag("system")
            Text("浅色模式").tag("light")
            Text("暗黑模式").tag("dark")
          }.pickerStyle(.menu)
        }
        }
        if section == "cli" {
        Section("CLI 客户端") {
          Picker("默认终端", selection: Binding(get: { m.terminalClient }, set: { m.update("default_terminal", $0) })) {
            ForEach(TerminalClient.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
          }.pickerStyle(.menu)
          Picker("默认 CLI", selection: Binding(get: { m.cliClient }, set: { m.update("default_cli", $0) })) {
            ForEach(CLIClient.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
          }
          if m.cliClient == "CUSTOM" { CustomCLICommandField() }
          Text("仓库图标：终端 = 当前位置（仅打开 Shell）；T = checkout test 后 pull；M = checkout master 后 pull。T/M 的 Git 操作成功后启动默认 CLI，失败时保留终端。需事先安装所选 CLI，首次使用可能需要 macOS 自动化授权。Terminal、iTerm2、Ghostty 均优先在当前窗口新建标签；当前终端无窗口时创建首个窗口。首次使用需授予 macOS 自动化权限，Ghostty 需 1.3.0 或更高版本并启用 AppleScript。仅支持 zsh / Bash 兼容 Shell。").font(.caption).foregroundStyle(.secondary)
        }
        }
        if section == "browser" {
        Section("浏览器") {
          Picker(
            "默认浏览器",
            selection: Binding(get: { m.browser }, set: { m.update("default_browser", $0) })
          ) {
            Text("Chrome").tag("CHROME")
            Text("Safari").tag("SAFARI")
          }
          HStack {
            Button("检测浏览器自动化") { testBrowser() }.workspaceSecondaryAction().disabled(browserTesting)
            if browserTesting { ProgressView().controlSize(.small) }
            Button("打开自动化设置") {
              if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                NSWorkspace.shared.open(url)
              }
            }.workspaceSecondaryAction()
          }
          if !browserTestResult.isEmpty {
            Text(browserTestResult).font(.callout).textSelection(.enabled)
          }
          Text("允许 Chrome / Safari 的 Apple Events JavaScript，并在系统设置 → 隐私与安全性 → 自动化授予访问权限。").font(
            .caption
          ).foregroundStyle(.secondary)
        }
        }
        if section == "nicedb" { niceDBSettings }
        if section == "jenkins" {
        Section("Jenkins") {
          LabeledContent("默认分支", value: "test")
          LabeledContent("历史保留", value: "100 次 / Job")
          Picker(
            "脚本",
            selection: Binding(get: { m.scriptMode }, set: { m.update("jenkins_script_mode", $0) })
          ) {
            Text("内置脚本").tag("builtin")
            Text("外部脚本").tag("external")
          }
          if m.scriptMode == "external" {
            HStack {
              Text(m.scriptPath.isEmpty ? "未选择" : m.scriptPath).lineLimit(2)
              Button("选择…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                panel.canChooseFiles = true
                if panel.runModal() == .OK, let u = panel.url {
                  m.update("jenkins_script_path", u.path)
                }
              }
            }
            Text("外部脚本必须兼容 JSON Lines 协议。").font(.caption).foregroundStyle(.secondary)
          }
        }
        }
        }.formStyle(.grouped).textFieldStyle(.roundedBorder).id(section)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
#endif
