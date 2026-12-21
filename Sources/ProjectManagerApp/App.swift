#if os(macOS)
  import SwiftUI
  import Foundation
  import Combine
  import AppKit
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

  @MainActor final class AppModel: ObservableObject {
    let repositoryPulls = RepositoryPullState()
    @Published var projects: [Project] = [] {
      didSet {
        projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        rebuildSearchIndex()
        dashboardRowsCache.removeAll(keepingCapacity: true)
      }
    }
    private(set) var searchIndex = DashboardSearchIndex()
    let detailTabs = ProjectDetailTabs()
    private var searchCounts: [Int64: Int64] = [:]
    private var searchSessionQuery = ""
    private var countedSearchIDs = Set<Int64>()
    private func rebuildSearchIndex() {
      searchIndex = DashboardSearchIndex(projects, searchCounts: searchCounts)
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
      cachedMatches = searchIndex.matching(query)
      cachedQuery = query
      return cachedMatches
    }
    private(set) var projectsByID: [Int64: Project] = [:]
    @Published private(set) var directoryAvailability: [Int64: ProjectDirectoryAvailability] = [:]
    private var directoryGeneration = 0

    func refreshDirectoryAvailability() async {
      directoryGeneration += 1
      let generation = directoryGeneration
      let snapshot = projects
      let availability = await Task.detached(priority: .utility) {
        Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, ProjectDirectoryAvailability.inspect($0)) })
      }.value
      guard generation == directoryGeneration, projects == snapshot, !Task.isCancelled else { return }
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
        bindingsByProject = Dictionary(grouping: bindings, by: \.projectID)
        bindingProjectIDs = Dictionary(bindings.map { ($0.id, $0.projectID) }, uniquingKeysWith: { first, _ in first })
        bindingsRevision &+= 1
        dashboardRowsCache.removeAll(keepingCapacity: true)
      }
    }
    private(set) var bindingsRevision = 0
    private(set) var bindingsByProject: [Int64: [JenkinsBinding]] = [:]
    private var bindingProjectIDs: [Int64: Int64] = [:]
    let buildHistory = BuildHistoryState()
    @Published private(set) var buildRevision = 0
    private var dashboardBuildRecords: [DashboardBuildRecord] = []
    var builds: [BuildRecord] {
      get { buildHistory.records }
      set {
        let projection = newValue.map(DashboardBuildRecord.init)
        if dashboardBuildRecords != projection {
          dashboardBuildRecords = projection
          buildIndex = BuildRecordIndex(newValue)
          dashboardRowsCache.removeAll(keepingCapacity: true)
          buildRevision &+= 1
        }
        buildHistory.replace(newValue)
      }
    }
    private(set) var buildIndex = BuildRecordIndex()
    var buildLogRefreshTask: Task<Void, Never>?
    var pendingLogRecordIDs: Set<Int64> = []
    private var dashboardRowsCache: [Int64: [DashboardBuildRow]] = [:]
    private(set) var failedLaunchIDs = Set<Int64>()

    private func invalidateDashboardRows(for bindingIDs: Set<Int64>) {
      for id in bindingIDs {
        if let projectID = bindingProjectIDs[id] {
          dashboardRowsCache.removeValue(forKey: projectID)
        }
      }
    }

    func dashboardRows(projectID: Int64) -> [DashboardBuildRow] {
      if let cached = dashboardRowsCache[projectID] { return cached }
      let rows = DashboardBuildRow.make(projectID: projectID,
        repositories: projectsByID[projectID]?.repositories ?? [],
        bindings: bindingsByProject[projectID] ?? [], index: buildIndex,
        launching: launching, failed: failedLaunchIDs,
        hiddenRepositoryTypes: projectsByID[projectID]?.hiddenRepositoryTypes ?? [])
      dashboardRowsCache[projectID] = rows
      return rows
    }
    @Published var launching = Set<Int64>() {
      didSet { invalidateDashboardRows(for: oldValue.symmetricDifference(launching)) }
    }
    @Published var buildLaunchErrors: [Int64: String] = [:] {
      didSet {
        let next = Set(buildLaunchErrors.keys)
        invalidateDashboardRows(for: failedLaunchIDs.symmetricDifference(next))
        failedLaunchIDs = next
      }
    }
    @Published var buildActions = Set<Int64>()
    @Published var buildActionErrors: [Int64: String] = [:]
    @Published var processes: [Int64: JenkinsProcess] = [:]
    var monitorTasks: [Int64: Task<Void, Never>] = [:]
    @Published var buildNotice = ""
    private var started = false
    // Scoped saves commit immediately, but do not republish the dashboard while
    // the editor sheet is open. Keep these flags outside ObservableObject state.
    private var editorNeedsRefresh = false
    private var editorScanSnapshot: (root: String, candidates: [ScanCandidate])?
    func start() async {
      guard !started else { return }
      started = true
      defer { initializing = false }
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
        try await reload()
        if !root.isEmpty { await scan() }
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
      } catch { self.error = error.localizedDescription }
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
    func edit(_ p: Project? = nil) {
      guard store != nil, editing == nil else { return }
      if let p { recordSearchSelection(p.id) }
      // Present synchronously. An existing project's editable snapshot loads
      // inside the sheet; never wait on the store actor before presenting it.
      editing = EditorSession(projectID: p?.id, draft: p == nil ? ProjectDraft() : nil,
        root: root, projectName: p?.name ?? "")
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
    private var dashboardHome: some View {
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
    }

    @ToolbarContentBuilder private var dashboardToolbar: some ToolbarContent {
      ToolbarItem(placement: .principal) {
        ProjectTabsBar(tabs: m.detailTabs, availableWidth: workspaceSize.width)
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
          Image(systemName: m.appearance == "dark"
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
        }
        .sheet(item: dashboardEditor, onDismiss: { m.editorDidDismiss() }) { session in
          WorkspaceSheet(width: 960, height: 680) { ProjectEditorLoader(session: session, m: m) }
        }
        .sheet(item: $detailPopup) { session in
          WorkspaceSheet(width: 960, height: 680) {
            ProjectDetail(session: session, isActive: true, onClose: { detailPopup = nil })
              .sheet(item: $m.editing, onDismiss: { m.editorDidDismiss() }) { editorSession in
                WorkspaceSheet(width: 960, height: 680) { ProjectEditorLoader(session: editorSession, m: m) }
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
        }
        .sheet(item: $configuringProject) { project in
          JobConfigurationSheet(projectID: project.id).environmentObject(m)
        }
        .sheet(item: $buildLog) { session in
          WorkspaceSheet(width: 920, height: 640) {
            BuildLogRouteView(projectID: session.projectID, route: session.route).environmentObject(m)
          }
        }
        .alert(
          "操作失败",
          isPresented: Binding(
            get: { m.error != nil && m.editing == nil && configuringProject == nil && buildLog == nil && detailPopup == nil && !showSettings },
            set: { if !$0 && m.editing == nil && configuringProject == nil && buildLog == nil && detailPopup == nil && !showSettings { m.error = nil } }
          )
        ) {
          Button("确定") { m.error = nil }
        } message: {
          Text(m.error ?? "")
        }
        .confirmationDialog(
          "移除项目管理记录？",
          isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
          titleVisibility: .visible
        ) {
          Button("移除", role: .destructive) {
            if let project = remove { m.remove(project) }
            remove = nil
          }
          Button("取消", role: .cancel) { remove = nil }
        } message: {
          Text("不会删除本地源码。")
        }
    }

    var body: some View {
      ProjectDetailWorkspace(tabs: m.detailTabs, homeRevision: dashboardRevision) {
        dashboardHome
      }
      .frame(minWidth: CGFloat(WorkspaceWindowLayout.minimumWidth), minHeight: 520)
      .onChange(of: appliedQuery) { _, query in m.updateSearchSession(query) }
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
    let availability: [Int64: ProjectDirectoryAvailability]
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
      lhs.m === rhs.m && lhs.projects == rhs.projects && lhs.mode == rhs.mode
        && lhs.availability == rhs.availability && lhs.tools == rhs.tools
        && lhs.bindingsRevision == rhs.bindingsRevision && lhs.buildRevision == rhs.buildRevision
        && lhs.launching == rhs.launching && lhs.failed == rhs.failed
        && lhs.exportEnabled == rhs.exportEnabled
    }
    var body: some View {
      GeometryReader { geometry in
        let spacing = CGFloat(ProjectGridMode.spacing)
        let margin = CGFloat(WorkspaceWindowLayout.dashboardMargin)
        let available = max(1, geometry.size.width - 2 * margin)
        let count = mode.columnCount(contentWidth: Double(available))
        let cardWidth = floor((available - CGFloat(count - 1) * spacing) / CGFloat(count))
        let columns = Array(repeating: GridItem(.fixed(cardWidth), spacing: spacing, alignment: .top), count: count)
        ScrollView {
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
      }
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
      .init(id: "nicedb", title: "NiceDB", symbol: "cylinder")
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
    private var settingsForm: some View {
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
#endif
