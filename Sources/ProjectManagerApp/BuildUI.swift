#if os(macOS)
  import Foundation
  import SwiftUI
  import AppKit
  import UserNotifications
  import PMCore

  extension AppModel {
    func refreshBuilds(includeBindings: Bool = true) async throws {
      guard let store else { return }
      if includeBindings {
        let next = try await store.bindings()
        if bindings.count != next.count || !zip(bindings, next).allSatisfy({ pair in
          pair.0.matchesExecutionConfiguration(pair.1)
            && pair.0.server.viewURL == pair.1.server.viewURL
            && pair.0.server.browser == pair.1.server.browser
            && pair.0.server.login == pair.1.server.login
        }) { bindings = next }
      }
      let snapshot = try await store.builds()
      if builds != snapshot { builds = snapshot }
    }
    // Log bytes are persisted immediately. Coalesce only the UI snapshot refresh,
    // including a trailing refresh when the remote output goes quiet.
    func scheduleBuildLogRefresh(_ recordID: Int64) {
      pendingLogRecordIDs.insert(recordID)
      guard buildLogRefreshTask == nil else { return }
      buildLogRefreshTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        guard let self else { return }
        let ids = self.pendingLogRecordIDs
        self.pendingLogRecordIDs.removeAll(keepingCapacity: true)
        // Clear before awaiting, so new events always schedule a trailing refresh.
        self.buildLogRefreshTask = nil
        do {
          if let store = self.store {
            let changed = try await store.builds(recordIDs: ids)
            self.buildHistory.updateLogOffsets(changed)
          }
        } catch { self.error = error.localizedDescription }
      }
    }
    func recoverBuilds() async {
      do {
        try await refreshBuilds()
        guard let store else { return }
        for b in builds where b.active && buildActionsState.processes[b.id] == nil {
          if b.queueID != nil || b.number != nil {
            resume(b)
          } else {
            var e = JenkinsEvent("error")
            e.code = "SUBMIT_UNKNOWN"
            e.message = "未取得远程标识，请在 Jenkins 核实后解除锁定"
            try await store.event(b.id, e)
          }
        }
        try await refreshBuilds()
        await notifyFinished()
      } catch { self.error = error.localizedDescription }
    }
    func active(_ b: JenkinsBinding) -> Bool {
      buildIndex.blockingRecord(for: b) != nil || buildLaunch.launching.contains(b.id)
    }
    func startBuild(_ b: JenkinsBinding, branch: String) {
      guard !active(b), let store, let dataDirectory else { return }
      buildLaunch.buildLaunchErrors.removeValue(forKey: b.id)
      buildLaunch.launching.insert(b.id)
      Task {
        var reservedID: Int64?
        defer { buildLaunch.launching.remove(b.id) }
        do {
          let id = try await store.reserveBuild(b, branch: branch, directory: dataDirectory)
          reservedID = id
          // Publish the record before launching the helper. A refresh failure
          // must not leave a permanently invisible SUBMITTING reservation.
          builds = try await store.builds()
          monitor(id, b, branch: branch, resume: nil)
        } catch {
          let message = error.localizedDescription
          buildLaunch.buildLaunchErrors[b.id] = message
          if let id = reservedID {
            // The helper has not been started on this path.
            var e = JenkinsEvent("error")
            e.code = "DEPENDENCY_MISSING"
            e.message = "本地构建准备失败，未启动提交脚本：" + message
            try? await store.event(id, e)
            try? await refreshBuilds()
          }
          // The pending/detail sheet can read this message directly.
          buildNotice = b.type.title + " · " + message
        }
      }
    }
    func startAll(projectID: Int64, branches: [RepoType: String]) {
      let jobs = bindingsByProject[projectID] ?? []
      let hidden = projectsByID[projectID]?.hiddenRepositoryTypes ?? []
      let eligible = jobs.filter { !active($0) && !hidden.contains($0.type) }
      let slots = RepoType.ordered((projectsByID[projectID]?.repositories.map(\.type) ?? []) + jobs.map(\.type))
      let skipped = slots.filter { t in !eligible.contains { $0.type == t } }
      buildNotice =
        skipped.isEmpty
        ? "" : "已跳过：" + skipped.map(\.title).joined(separator: "、") + "（未配置或本软件正在构建）"
      for b in eligible { startBuild(b, branch: branches[b.type] ?? "test") }
    }
    func resume(_ r: BuildRecord) {
      guard r.active, buildActionsState.processes[r.id] == nil, !buildActionsState.buildActions.contains(r.id), let store else { return }
      guard r.queueID != nil || r.number != nil else {
        buildActionsState.buildActionErrors[r.id] = "缺少远程任务标识，请在 Jenkins 核实或解除本地锁定。"
        return
      }
      buildActionsState.buildActionErrors.removeValue(forKey: r.id)
      buildActionsState.buildActions.insert(r.id)
      Task {
        defer { buildActionsState.buildActions.remove(r.id) }
        do {
          let b = try await store.recoveryBinding(recordID: r.id)
          if let repaired = try await store.prepareRecovery(r.id), buildActionsState.processes[r.id] == nil {
            monitor(repaired.id, b, branch: repaired.branch, resume: repaired)
          }
        } catch { buildActionsState.buildActionErrors[r.id] = error.localizedDescription }
      }
    }
    func attachManualBuild(_ r: BuildRecord, number: Int64) {
      guard r.active, r.status == "UNKNOWN", r.queueID == nil, r.number == nil,
        buildActionsState.processes[r.id] == nil, !buildActionsState.buildActions.contains(r.id), let store else { return }
      buildActionsState.buildActionErrors.removeValue(forKey: r.id)
      buildActionsState.buildActions.insert(r.id)
      Task {
        defer { buildActionsState.buildActions.remove(r.id) }
        do {
          let b = try await store.recoveryBinding(recordID: r.id)
          let url = try await Task.detached {
            let client = try JenkinsClient(b.server, connect: b.timeouts["connect_timeout"] ?? 10, timeout: b.timeouts["request_timeout"] ?? 60)
            try client.authenticate()
            return try client.verifiedManualBuild(job: r.jobName, number: number)
          }.value
          let repaired = try await store.attachManualBuild(r.id, number: number, url: url.absoluteString)
          // Resume using the builtin helper and the persisted number, never submit again.
          monitor(repaired.id, b, branch: repaired.branch, resume: repaired)
          try await refreshBuilds()
        } catch { buildActionsState.buildActionErrors[r.id] = error.localizedDescription }
      }
    }
    func monitor(_ id: Int64, _ b: JenkinsBinding, branch: String, resume: BuildRecord?) {
      guard let store else { return }
      let builtin = JenkinsResources.script
      let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/JenkinsHelper")
      let script =
        resume != nil || scriptMode != "external" ? builtin : URL(fileURLWithPath: scriptPath)
      guard let script, FileManager.default.isReadableFile(atPath: script.path) else {
        Task {
          var e = JenkinsEvent("error")
          e.code = "DEPENDENCY_MISSING"
          e.message = "构建脚本不存在或不可读，请检查脚本设置"
          try? await store.event(id, e)
          try? await refreshBuilds()
        }
        return
      }
      if scriptMode != "external" || resume != nil {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
          Task {
            var e = JenkinsEvent("error")
            e.code = "DEPENDENCY_MISSING"
            e.message = "JenkinsHelper 未打包，请重新构建 Xcode 工程"
            try? await store.event(id, e)
            try? await refreshBuilds()
          }
          return
        }
      }
      let p = JenkinsProcess(
        script: script, helper: helper, binding: b, branch: branch, resume: resume)
      buildActionsState.processes[id] = p
      let watchdog = Task { @MainActor in
        guard resume == nil else { return }
        let seconds = BuildRecordSelection.submissionWaitSeconds(
          requestTimeout: b.timeouts["request_timeout"] ?? 60,
          connectTimeout: b.timeouts["connect_timeout"] ?? 10)
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        guard !Task.isCancelled, buildActionsState.processes[id] === p else { return }
        do {
          let changed = try await store.markSubmissionUnknownIfPending(id,
            message: "提交等待超时，未确认远程任务标识。请在 Jenkins 核实后解除本地锁定；不会自动重新提交。")
          guard changed, buildActionsState.processes[id] === p else { return }
          // Stop listening without treating an unconfirmed remote task as cancelled.
          detachMonitor(id)
          try await refreshBuilds()
        } catch { buildActionsState.buildActionErrors[id] = error.localizedDescription }
      }
      monitorTasks[id] = Task {
        var ended = false
        defer {
          watchdog.cancel()
          if buildActionsState.processes[id] === p {
            buildActionsState.processes.removeValue(forKey: id)
            monitorTasks.removeValue(forKey: id)
          }
        }
        do {
          for try await raw in p.events() {
            guard buildActionsState.processes[id] === p else { return }
            var e = raw
            // Keep remote byte offsets unchanged even when redacting displayed secrets.
            if var message = e.message {
              for secret in [b.server.password]
                + b.parameters.filter({ $0.type.lowercased().contains("password") }).map(\.value)
              where !secret.isEmpty {
                message = message.replacingOccurrences(of: secret, with: "[REDACTED]")
              }
              e.message = message
            }
            try await store.event(id, e)
            guard buildActionsState.processes[id] === p else { return }
            if e.event == "log" {
              scheduleBuildLogRefresh(id)
            } else {
              try await refreshBuilds(includeBindings: false)
            }
            if e.event == "finished" || e.event == "error" { ended = true }
          }
          guard buildActionsState.processes[id] === p else { return }
          if !ended {
            var e = JenkinsEvent("error")
            e.code = "PROTOCOL_ERROR"
            e.message = "脚本结束但未返回终态，远程任务可能仍在运行"
            try await store.event(id, e)
          }
          try await refreshBuilds()
          await notifyFinished()
        } catch {
          guard buildActionsState.processes[id] === p else { return }
          var e = JenkinsEvent("error")
          e.code = "PROTOCOL_ERROR"
          e.message = error.localizedDescription
          try? await store.event(id, e)
          try? await refreshBuilds()
        }
      }
    }
    private func detachMonitor(_ id: Int64) {
      let process = buildActionsState.processes.removeValue(forKey: id)
      monitorTasks.removeValue(forKey: id)?.cancel()
      process?.stop()
    }
    func stopRemote(_ r: BuildRecord) {
      guard r.active, !buildActionsState.buildActions.contains(r.id), let store else { return }
      buildActionsState.buildActionErrors.removeValue(forKey: r.id)
      buildActionsState.buildActions.insert(r.id)
      Task {
        var shouldResume = false
        defer {
          buildActionsState.buildActions.remove(r.id)
          if shouldResume && buildActionsState.processes[r.id] == nil { self.resume(r) }
        }
        do {
          let b = try await store.recoveryBinding(recordID: r.id)
          guard let current = try await store.builds(activeOnly: true).first(where: { $0.id == r.id }) else { return }
          try await Task.detached {
            let c = try JenkinsClient(b.server)
            try c.authenticate()
            try c.stop(record: current)
          }.value
          buildNotice = "已处理停止请求，等待 Jenkins 确认远程状态"
          shouldResume = true
        } catch { buildActionsState.buildActionErrors[r.id] = error.localizedDescription }
      }
    }
    func releaseLocalBuild(_ r: BuildRecord) {
      guard r.active, !buildActionsState.buildActions.contains(r.id), let store else { return }
      buildActionsState.buildActionErrors.removeValue(forKey: r.id)
      buildActionsState.buildActions.insert(r.id)
      // Explicit confirmation allows abandoning a stuck local listener too.
      // Remove its identity first so late events cannot overwrite the release.
      detachMonitor(r.id)
      Task {
        defer { buildActionsState.buildActions.remove(r.id) }
        do {
          try await store.releaseBuildLock(r.id)
          try await refreshBuilds()
        } catch { buildActionsState.buildActionErrors[r.id] = error.localizedDescription }
      }
    }
    func notifyFinished() async {
      guard let store else { return }
      let ids = (try? await store.pendingNotifications()) ?? []
      for r in builds where ids.contains(r.id) {
        try? await store.markNotified(r.id)
        let content = UNMutableNotificationContent()
        content.title = "\(r.projectName) · \(r.type.title)"
        content.body = "\(r.branch) #\(r.number.map(String.init) ?? "—") · \(buildStatus(r.status))"
        try? await UNUserNotificationCenter.current().add(
          UNNotificationRequest(identifier: "build-\(r.id)", content: content, trigger: nil))
      }
    }
    func stopMonitoring() { for p in buildActionsState.processes.values { p.stop() } }
    func visit(_ e: Endpoint, onFailure: @escaping @MainActor (String) -> Void) {
      visit(
        address: e.url, base: nil, type: e.type, user: e.username, password: e.password,
        config: e.login, browser: e.browser, login: BrowserLoginPlan.canAutoLogin(e),
        onFailure: onFailure)
    }
    func visit(_ s: Server, onFailure: @escaping @MainActor (String) -> Void) {
      visit(
        address: s.viewURL.isEmpty ? s.baseURL : s.viewURL, base: s.baseURL, type: "JENKINS",
        user: s.username, password: s.password, config: s.login, browser: s.browser,
        login: !s.username.isEmpty && !s.password.isEmpty, onFailure: onFailure)
    }
    private func visit(
      address: String, base: String?, type: String, user: String, password: String,
      config: LoginConfig, browser override: String, login: Bool,
      onFailure: @escaping @MainActor (String) -> Void
    ) {
      // A missing credential still falls back to Open, but its failure uses the same toast.
      guard login else {
        open(address, override: override, onFailure: onFailure)
        return
      }
      let selected = override.isEmpty ? browser : override
      Task {
        do {
          let result = try await Task.detached {
            let plan = try BrowserLoginPlan(
              target: address, base: base, type: type, user: user, password: password,
              config: config)
            return try BrowserLoginService.open(address: address, browser: selected, plan: plan)
          }.value
          if let message = BrowserAutomationDiagnostic.loginFailureMessage(result: result) {
            onFailure(message)
          }
        } catch { onFailure(error.localizedDescription) }
      }
    }

  }

  func buildStatus(_ s: String) -> String {
    [
      "SUBMITTING": "提交中", "QUEUED": "排队中", "RUNNING": "构建中", "SUCCESS": "构建成功", "FAILURE": "构建失败",
      "CANCELLED": "已取消", "ABORTED": "已取消", "UNSTABLE": "构建不稳定", "NOT_BUILT": "未执行",
      "ERROR": "执行异常", "UNKNOWN": "状态未知",
    ][s] ?? "未构建"
  }
  func buildColor(_ s: String) -> Color {
    switch s {
    case "SUCCESS": return .green
    case "FAILURE": return .red
    case "ERROR", "UNKNOWN", "UNSTABLE": return .orange
    case "SUBMITTING", "QUEUED", "RUNNING": return .accentColor
    default: return .secondary
    }
  }

  // Existing backend rows are the single shared location for CLI and Jenkins controls.
  func buildSymbol(_ status: String) -> String {
    switch status {
    case "SUBMITTING": return "arrow.up.circle"
    case "QUEUED": return "clock"
    case "RUNNING": return "arrow.triangle.2.circlepath"
    case "SUCCESS": return "checkmark.circle.fill"
    case "FAILURE": return "xmark.circle.fill"
    case "CANCELLED", "ABORTED": return "stop.circle"
    case "ERROR", "UNSTABLE": return "exclamationmark.triangle"
    case "UNKNOWN": return "questionmark.circle"
    case "UNCONFIGURED": return "hammer"
    default: return "hammer"
    }
  }

  private struct BuildStatusGlyph: View {
    let status: String
    let busy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      let glyph = Image(systemName: buildSymbol(status))
        .foregroundStyle(busy ? Color.white : (status.isEmpty ? Color.primary : buildColor(status)))
      if busy && !reduceMotion && ["SUBMITTING", "QUEUED", "RUNNING"].contains(status) {
        glyph.symbolEffect(.pulse, options: .repeating)
      } else {
        glyph
      }
    }
  }

  struct BuildLogRoute: Identifiable {
    let type: RepoType
    let recordID: Int64?
    let bindingID: Int64?
    let afterID: Int64
    var id: String { type.rawValue }
  }

  @MainActor struct BuildControls: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var launchState: BuildLaunchState
    let projectID: Int64
    let onConfigure: () -> Void
    var body: some View {
      BuildControlsContent(m: m, projectID: projectID, project: m.projectsByID[projectID],
        rows: m.dashboardRows(projectID: projectID), availability: m.directoryAvailability[projectID],
        tools: m.repositoryTools, inGrid: false, compactActions: true, onConfigure: onConfigure)
    }
  }

  // Explicit row snapshots keep the dashboard cards independent from global publications.
  @MainActor struct BuildControlsContent: View {
    let m: AppModel
    let projectID: Int64
    let project: Project?
    let rows: [DashboardBuildRow]
    let availability: ProjectDirectoryAvailability?
    let tools: RepositoryToolAvailability
    let inGrid: Bool
    let compactActions: Bool
    let onConfigure: () -> Void
    var onOpenLog: ((BuildLogRoute) -> Void)? = nil
    @State private var branches: [RepoType: String] = [:]
    @State private var log: BuildLogRoute?

    private func canOpen(_ project: Project, repository: Repository? = nil) -> Bool {
      guard let availability else { return false }
      if let repository { return availability.repositoryIDs.contains(repository.id) }
      return availability.root
    }
    @ViewBuilder var body: some View {
      if inGrid {
        content
      } else {
        content.sheet(item: $log) { route in
          WorkspaceSheet(width: 920, height: 640) {
            BuildLogRouteView(projectID: projectID, route: route).environmentObject(m)
          }
        }
      }
    }
    private var content: some View {
      VStack(alignment: .leading, spacing: inGrid ? CGFloat(ProjectCardLayout.rowSpacing) : 4) {
        header.frame(height: inGrid ? CGFloat(ProjectCardLayout.headerHeight) : nil)
        if rows.isEmpty {
          WorkspaceEmptySection(title: "尚未配置构建", detail: "添加仓库或绑定 Jenkins Job", symbol: "hammer")
        } else {
          ForEach(rows) { row in
            if inGrid {
              backendRow(row).frame(height: CGFloat(ProjectCardLayout.rowHeight))
            } else {
              inspectorBuildRow(row)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .topLeading)
      // Keep the legacy two-row minimum; expand for any additional repositories.
      .frame(height: inGrid ? CGFloat(ProjectCardLayout.buildHeight(rows: rows.count)) : nil, alignment: .topLeading)
    }
    private var header: some View {
      HStack(spacing: 8) {
        Text(inGrid ? "测试构建" : "构建部署")
          .font(inGrid ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
          .foregroundStyle(inGrid ? Color.secondary : Color.primary)
        Spacer(minLength: 4)
        if rows.contains(where: { $0.binding != nil }) {
          Button {
            m.startAll(projectID: projectID, branches: branches.mapValues { $0.isEmpty ? "test" : $0 })
            branches = [:]
          } label: {
            Image(systemName: "play.rectangle.on.rectangle").workspaceIconGlyph()
          }.workspaceIconAction().disabled(!rows.contains { $0.binding != nil && !$0.busy })
            .workspaceTooltip("全部构建（并行）").accessibilityLabel("全部构建（并行）")
        }
        if inGrid, let p = project, p.repositories.isEmpty,
           canOpen(p) {
          RepositoryShortcutControl(m: m, project: p, tools: tools, available: true).font(.callout)
        }
        WorkspaceIconButton(symbol: "slider.horizontal.3", title: "配置 Jenkins Job", action: onConfigure)
      }
    }
    @ViewBuilder private func backendRow(_ row: DashboardBuildRow) -> some View {
      let t = row.type
      let repository = row.repository
      let binding = row.binding
      let latest = row.latest
      let controls = HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        if let binding {
          branchControl(t, binding: binding)
          buildButton(t, binding: binding, latest: latest, blocking: row.blocking, busy: row.busy, pending: row.pending, currentStatus: row.currentStatus)
        } else {
          Text(latest?.active == true ? buildStatus(latest?.status ?? "") : "未绑定 Job")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        logButton(t, binding: binding, record: latest, pending: row.pending,
          enabled: latest != nil || row.busy || row.launchFailed)
      }.fixedSize(horizontal: true, vertical: false)
      let shortcuts = Group {
        if let p = project, let repository, canOpen(p, repository: repository) {
          RepositoryShortcutControl(m: m, project: p, repository: repository, tools: tools, available: true, directPull: true)
        } else {
          Image(systemName: "folder.badge.questionmark").workspaceIconGlyph().foregroundStyle(.secondary)
            .workspaceTooltip("本地仓库不可用").accessibilityLabel("本地仓库不可用")
        }
      }
      let actions = HStack(alignment: .center, spacing: WorkspaceDesign.shortcutHitSpacing) {
        controls
        WorkspaceActionDivider()
        shortcuts
      }.fixedSize(horizontal: true, vertical: false)
      // Dashboard card layout is unchanged; only the inspector splits these controls.
      HStack(alignment: .center, spacing: WorkspaceDesign.shortcutHitSpacing) {
        Text(repository?.displayName ?? t.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        // No nested NSScrollView or gesture recognizers in dashboard cards.
        Spacer(minLength: 2)
        actions
      }
    }

    private func inspectorBuildRow(_ row: DashboardBuildRow) -> some View {
      let title = row.repository?.displayName ?? row.type.title
      return HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        Text(title).font(.callout).lineLimit(1).truncationMode(.middle)
          .help(title).frame(maxWidth: .infinity, alignment: .leading)
        if let binding = row.binding {
          branchControl(row.type, binding: binding)
          buildButton(row.type, binding: binding, latest: row.latest, blocking: row.blocking,
            busy: row.busy, pending: row.pending, currentStatus: row.currentStatus)
        } else {
          Text(row.latest?.active == true ? buildStatus(row.latest?.status ?? "") : "未绑定 Job")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        logButton(row.type, binding: row.binding, record: row.latest, pending: row.pending,
          enabled: row.latest != nil || row.busy || row.launchFailed)
      }
    }

    @ViewBuilder private func branchControl(_ t: RepoType, binding: JenkinsBinding) -> some View {
      if binding.branchEnabled {
        TextField("test", text: Binding(get: { branches[t] ?? "test" }, set: { branches[t] = $0 }))
          .workspaceLogField().font(.system(.caption, design: .monospaced))
          .frame(width: compactActions ? 62 : 84).workspaceTooltip("仅本次构建分支；实际传入：" + binding.branchParameter + "=" + binding.wireBranch(branches[t] ?? "test"))
          .accessibilityLabel(t.title + " 本次构建分支")
      } else {
        Text(inGrid && compactActions ? "无分支" : "无分支参数").font(.caption).foregroundStyle(.secondary).lineLimit(1)
          .workspaceTooltip("按任务配置构建，不传入专用分支参数")
      }
    }
    private func logButton(_ t: RepoType, binding: JenkinsBinding?, record: DashboardBuildRecord?, pending: Bool, enabled: Bool) -> some View {
      Button { openLog(t, binding: binding, record: record, pending: pending) } label: {
        Image(systemName: "doc.text.magnifyingglass").workspaceIconGlyph()
      }.workspaceIconAction().disabled(!enabled)
        .workspaceTooltip(t.title + " · 构建详情 / 日志").accessibilityLabel(t.title + " 构建详情 / 日志")
    }
    private func openLog(_ t: RepoType, binding: JenkinsBinding?, record: DashboardBuildRecord?, pending: Bool) {
      let route = BuildLogRoute(type: t, recordID: pending ? nil : record?.id,
        bindingID: binding?.id, afterID: m.buildHistory.newestID)
      if let onOpenLog { onOpenLog(route) } else { log = route }
    }
    private func buildButton(_ t: RepoType, binding: JenkinsBinding, latest: DashboardBuildRecord?, blocking: DashboardBuildRecord?, busy: Bool, pending: Bool, currentStatus: String) -> some View {
      let status = busy ? (blocking?.status ?? "SUBMITTING") : currentStatus
      let statusText = buildStatus(status)
      return Button {
        if busy { openLog(t, binding: binding, record: blocking ?? latest, pending: pending) }
        else {
          m.startBuild(binding, branch: branches[t].flatMap { $0.isEmpty ? nil : $0 } ?? "test")
          branches[t] = "test"
        }
      } label: {
        Group {
          BuildStatusGlyph(status: status, busy: busy)
        }
        .workspaceIconGlyph()
        .background(busy ? Color.accentColor.opacity(0.16) : Color.clear,
                    in: RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius))
      }.workspaceIconAction()
        .workspaceTooltip(t.title + " · " + statusText + (busy ? " · 点击详情" : " · 点击构建"))
        .accessibilityLabel(t.title + (busy ? " 构建详情" : " 构建")).accessibilityValue(statusText)
    }
  }

  @MainActor struct BuildLogRouteView: View {
    let projectID: Int64
    let route: BuildLogRoute
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var launchState: BuildLaunchState
    @EnvironmentObject var history: BuildHistoryState
    @Environment(\.dismiss) var dismiss
    @State private var resolvedID: Int64?
    @State private var refreshError = ""
    private var candidate: BuildRecord? {
      history.records.first { $0.id > route.afterID && $0.projectID == projectID && $0.type == route.type && (route.bindingID == nil || $0.jobID == route.bindingID) }
    }
    var body: some View {
      Group {
        if let id = route.recordID ?? resolvedID ?? candidate?.id {
          BuildLogView(recordID: id).environmentObject(m)
        } else {
          VStack(alignment: .leading, spacing: 16) {
            HStack {
              Text(route.type.title + " · 构建详情").font(.headline)
              Spacer()
              WorkspaceCloseButton { dismiss() }
            }
            let launching = route.bindingID.map { launchState.launching.contains($0) } ?? false
            let message = route.bindingID.flatMap { launchState.buildLaunchErrors[$0] }
            if launching { ProgressView("正在创建本地构建记录…").controlSize(.small) }
            else { Text(message ?? "尚未找到构建记录，请刷新后核实。") .foregroundStyle(.orange).textSelection(.enabled) }
            if !refreshError.isEmpty { Text(refreshError).foregroundStyle(.orange).textSelection(.enabled) }
            Button("刷新记录") {
              Task {
                do { try await m.refreshBuilds(); refreshError = "" }
                catch { refreshError = error.localizedDescription }
              }
            }.workspaceSecondaryAction()
            Spacer()
          }.padding(16)
        }
      }.task(id: candidate?.id) {
        if resolvedID == nil, let candidate { resolvedID = candidate.id }
      }
    }
  }
  // Present configuration from the stable owning page, never from a lazy Grid card.
  @MainActor struct JobConfigurationSheet: View {
    let projectID: Int64
    @EnvironmentObject var m: AppModel
    init(projectID: Int64) { self.projectID = projectID }
    var body: some View {
      WorkspaceSheet(width: 760, height: 640) {
        JobConfiguration(projectID: projectID).environmentObject(m)
      }
    }
  }
  @MainActor struct JobConfiguration: View {
    let projectID: Int64
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var servers: [(Int64, Server)] = []
    @State private var loadedConfiguration = false
    @State private var configurationError: String?
    @State private var configurationRetry = UUID()
    @State private var serverID: Int64 = 0
    @State private var type: RepoType = .api
    @State private var job = ""
    @State private var branchEnabled = false
    @State private var branchParameter = "BRANCH"
    @State private var branchPrefix = ""
    @State private var parameters: [JenkinsParameter] = []
    @State private var remote: [RemoteJob] = []
    @State private var loadedIdentity = ""
    private var identity: String { "\(serverID)|\(job)" }
    @State private var busy = false
    @State private var saving = false
    @State private var message = ""
    @State private var saveToast: WorkspaceToastMessage?
    @State private var queueTimeout = 600
    @State private var buildTimeout = 0
    @State private var pollInterval = 2
    @State private var connectTimeout = 10
    @State private var requestTimeout = 60
    init(projectID: Int64) { self.projectID = projectID }
    var server: Server? { servers.first { $0.0 == serverID }?.1 }
    private var repositoryIdentity: [RepoType: String] {
      Dictionary(uniqueKeysWithValues: (m.projectsByID[projectID]?.repositories ?? []).map { ($0.type, $0.displayName) })
    }
    private var availableSlots: [RepoType] {
      RepoType.ordered(RepoType.allCases + Array(repositoryIdentity.keys) + (m.bindingsByProject[projectID] ?? []).map(\.type))
    }
    var body: some View {
      VStack(spacing: 0) {
        configurationHeader
        Divider()
        if loadedConfiguration {
          configurationForm
        } else {
          VStack(spacing: 12) {
            if let configurationError {
              Text(configurationError).font(.callout).foregroundStyle(.secondary)
              Button("重新加载") { configurationRetry = UUID() }.workspaceSecondaryAction()
            } else {
              ProgressView("正在读取构建配置…")
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        Divider()
        configurationFooter
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay(alignment: .topTrailing) {
        if let notice = saveToast {
          WorkspaceToast(message: notice) { if saveToast?.id == notice.id { saveToast = nil } }
            .padding(WorkspaceDesign.row)
        }
      }
      .task(id: saveToast?.id) {
        guard let id = saveToast?.id else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        if !Task.isCancelled, saveToast?.id == id { saveToast = nil }
      }
      .interactiveDismissDisabled(saving)
      .task(id: configurationRetry) { await loadConfiguration() }
      .onChange(of: type) { _, _ in loadExisting() }
      .onChange(of: serverID) { _, _ in remote = [] }
      .onChange(of: identity) { _, value in resetForChangedIdentity(value) }
    }

    private var configurationHeader: some View {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Jenkins 构建配置").font(.title2.weight(.semibold))
          if let project = m.projectsByID[projectID] {
            Text(project.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer()
        WorkspaceCloseButton { if !saving { dismiss() } }
          .disabled(saving)
      }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.group)
        .background(.bar)
    }

    private var configurationForm: some View {
      Form {
        jobSection
        branchSection
        parametersSection
        timeoutsSection
        if !message.isEmpty {
          Text(message).foregroundStyle(.secondary).textSelection(.enabled)
        }
      }
      .formStyle(.grouped)
      .textFieldStyle(.roundedBorder)
      .frame(maxHeight: .infinity)
      .disabled(busy)
    }

    private var jobSection: some View {
      Section("构建任务") {
        Picker("仓库类型", selection: $type) {
          ForEach(availableSlots) { Text(repositoryIdentity[$0] ?? $0.title).tag($0) }
        }
        Picker("Jenkins 服务", selection: $serverID) {
          ForEach(servers, id: \.0) { s in Text(s.1.baseURL).tag(s.0) }
        }
        if servers.isEmpty { WorkspaceEmptySection(title: "尚未配置 Jenkins 服务", detail: "请关闭此窗口，在项目编辑 → Jenkins 中添加服务。", symbol: "server.rack") }
        EditorTextField("完整 Job Name", text: $job)
        HStack {
          Button("获取 Job 列表") { discover() }
          Button("获取参数定义") { loadParameters() }.disabled(job.isEmpty)
          if busy { ProgressView().controlSize(.small) }
        }.disabled(server == nil || busy)
        if !remote.isEmpty {
          Picker("远程 Job", selection: $job) {
            Text("手动填写").tag("")
            if !job.isEmpty && !remote.contains(where: { $0.name == job }) {
              Text(job).tag(job)
            }
            ForEach(remote) { Text($0.name).tag($0.name) }
          }
        }
      }
    }

    private var branchSection: some View {
      Section("分支参数") {
        Toggle("启用分支参数", isOn: $branchEnabled)
        if branchEnabled {
          EditorTextField("参数名称", text: $branchParameter)
          Picker("分支参数格式", selection: $branchPrefix) {
            Text("test（不带前缀）").tag("")
            Text("origin/test（带 origin/ 前缀）").tag("origin/")
          }
          LabeledContent("默认分支", value: "test")
          LabeledContent("实际传入", value: branchParameter + "=" + JenkinsBranchDetection.wireValue("test", prefix: branchPrefix))
        } else {
          Text("不传入专用分支参数，使用 Jenkins 任务自身配置；其他构建参数仍然有效。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }

    private var parametersSection: some View {
      Section("其他构建参数") {
        if parameters.isEmpty { WorkspaceEmptySection(title: "没有额外参数", detail: "仅在 Job 需要时添加参数。", symbol: "slider.horizontal.3") }
        ForEach($parameters) { parameter in
          parameterRow(parameter)
        }
        Button("添加参数") {
          var n = 1
          while parameters.contains(where: { $0.name == "PARAM_\(n)" }) { n += 1 }
          parameters.append(JenkinsParameter(name: "PARAM_\(n)"))
        }
      }
    }

    private var timeoutsSection: some View {
      Section("超时（秒）") {
        TextField("队列等待（0 不限）", value: $queueTimeout, format: .number)
        TextField("构建等待（0 不限）", value: $buildTimeout, format: .number)
        TextField("轮询间隔", value: $pollInterval, format: .number)
        TextField("连接超时", value: $connectTimeout, format: .number)
        TextField("请求超时", value: $requestTimeout, format: .number)
      }
    }

    private func parameterRow(_ parameter: Binding<JenkinsParameter>) -> some View {
      HStack {
        TextField("参数名", text: parameter.name)
        parameterValueField(parameter)
        Button(role: .destructive) {
          let id = parameter.wrappedValue.id
          parameters.removeAll { $0.id == id }
        } label: {
          Image(systemName: "minus.circle").workspaceIconGlyph()
        }
        .workspaceIconAction()
        .workspaceTooltip("移除构建参数")
        .accessibilityLabel("移除构建参数")
      }
    }

    @ViewBuilder private func parameterValueField(_ parameter: Binding<JenkinsParameter>) -> some View {
      let value = parameter.wrappedValue
      if value.type.contains("Boolean") {
        Toggle("", isOn: Binding(
          get: { parameter.wrappedValue.value == "true" },
          set: { parameter.wrappedValue.value = $0 ? "true" : "false" }
        )).labelsHidden()
      } else if !value.options.isEmpty {
        Picker("值", selection: parameter.value) {
          ForEach(value.options, id: \.self) { Text($0).tag($0) }
        }.labelsHidden()
      } else {
        TextField("值", text: parameter.value, axis: value.type.contains("Text") ? .vertical : .horizontal)
      }
    }

    private var configurationFooter: some View {
      HStack {
        Spacer()
        Button("保存配置") { save() }.workspacePrimaryAction()
          .disabled(!loadedConfiguration || server == nil || job.isEmpty || busy)
      }.padding()
    }

    private func loadConfiguration() async {
      configurationError = nil
      do {
        guard let store = m.store else { throw PMError("数据库未初始化") }
        let fresh = try await store.servers(projectID: projectID)
        guard !Task.isCancelled else { return }
        servers = fresh
        loadExisting()
        loadedConfiguration = true
      } catch {
        guard !Task.isCancelled else { return }
        configurationError = error.localizedDescription
      }
    }

    private func resetForChangedIdentity(_ value: String) {
      guard value != loadedIdentity else { return }
      // Do not carry parameters from a different Job or server.
      branchEnabled = false
      branchParameter = "BRANCH"
      branchPrefix = ""
      parameters = []
      loadedIdentity = value
      message = "任务已变更，请获取参数定义或手动配置。"
    }
    func loadExisting() {
      remote = []
      if let b = m.bindingsByProject[projectID]?.first(where: { $0.type == type }) {
        serverID = b.serverID
        job = b.name
        branchEnabled = b.branchEnabled
        branchParameter = b.branchParameter.isEmpty ? "BRANCH" : b.branchParameter
        branchPrefix = b.branchPrefix
        parameters = b.parameters
        queueTimeout = b.timeouts["queue_timeout"] ?? 600
        buildTimeout = b.timeouts["build_timeout"] ?? 0
        pollInterval = b.timeouts["poll_interval"] ?? 2
        connectTimeout = b.timeouts["connect_timeout"] ?? 10
        requestTimeout = b.timeouts["request_timeout"] ?? 60
      } else {
        serverID = servers.first?.0 ?? 0
        job = ""
        branchEnabled = false
        branchParameter = "BRANCH"
        branchPrefix = ""
        parameters = []
        queueTimeout = 600
        buildTimeout = 0
        pollInterval = 2
        connectTimeout = 10
        requestTimeout = 60
      }
      loadedIdentity = identity
    }
    func discover() {
      guard let server else { return }
      busy = true
      message = ""
      Task {
        defer { busy = false }
        do {
          remote = try await Task.detached {
            let c = try JenkinsClient(server)
            try c.authenticate()
            return try c.jobs()
          }.value
          let candidates = remote.filter {
            RepoType.jobSlot(name: $0.name, git: repositoryIdentity) == type
          }
          if job.isEmpty && candidates.count == 1 { job = candidates[0].name }
          message = "获取 \(remote.count) 个可构建任务；\(candidates.count==1 ? "可核对自动匹配":"请手动选择正确任务")"
        } catch { message = error.localizedDescription }
      }
    }
    func loadParameters() {
      guard let server else { return }
      let name = job
      let selectedIdentity = identity
      busy = true
      Task {
        defer { busy = false }
        do {
          let fetched = try await Task.detached {
            let c = try JenkinsClient(server)
            try c.authenticate()
            return try c.parameters(name)
          }.value
          guard identity == selectedIdentity else { return }
          let candidates = JenkinsBranchDetection.candidates(fetched)
          let detected = JenkinsBranchDetection.parameterName(
            fetched, preferred: branchEnabled ? branchParameter : nil)
          let previousParameter = branchParameter
          branchEnabled = detected != nil
          branchParameter = detected ?? "BRANCH"
          if let detected, let definition = fetched.first(where: { $0.name == detected }) {
            if let hint = definition.branchPrefixHint { branchPrefix = hint }
            else if previousParameter != detected { branchPrefix = "" }
          } else { branchPrefix = "" }
          let old = Dictionary(
            parameters.map { ($0.name, $0.value) }, uniquingKeysWith: { a, _ in a })
          parameters = fetched.filter { !branchEnabled || $0.name != branchParameter }.map { p in
            var v = p
            if let prior = old[p.name], p.options.isEmpty || p.options.contains(prior) { v.value = prior }
            return v
          }
          if fetched.isEmpty {
            message = "该任务未定义构建参数，已关闭分支参数并清空其他参数。请保存配置。"
          } else if branchEnabled {
            message = "已识别分支参数 \(branchParameter)，请核对分支参数格式及其他参数。"
          } else if candidates.count > 1 {
            message = "存在多个疑似分支参数，请手动核对；未自动启用专用分支参数。"
          } else {
            message = "未识别到分支参数，已关闭分支参数；如使用特殊参数名，可手动启用。"
          }
        } catch { message = error.localizedDescription }
      }
    }
    func save() {
      guard !busy else { return }
      busy = true
      saving = true
      Task {
        defer { busy = false; saving = false }
        do {
          guard let store = m.store else { throw PMError("数据库未初始化") }
          let savedParameters = branchEnabled ? parameters.filter { $0.name != branchParameter } : parameters
          _ = try await store.saveBinding(
            projectID: projectID, serverID: serverID, type: type, name: job,
            branchEnabled: branchEnabled, branchParameter: branchParameter, parameters: savedParameters,
            timeouts: [
              "queue_timeout": queueTimeout, "build_timeout": buildTimeout,
              "poll_interval": pollInterval, "connect_timeout": connectTimeout,
              "request_timeout": requestTimeout,
            ], branchPrefix: branchPrefix)
          do { try await m.refreshBuilds(); dismiss() }
          catch {
            saveToast = WorkspaceToastMessage(source: .editorSave, title: "配置已保存",
              message: "配置已写入，但构建列表刷新失败，请重新打开项目。", warning: true)
          }
        } catch {
          saveToast = WorkspaceToastMessage(source: .editorSave, title: "保存失败",
            message: error.localizedDescription, warning: true)
        }
      }
    }
  }
  @MainActor struct BuildHistoryView: View {
    let projectID: Int64
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var history: BuildHistoryState
    @State private var selected: BuildRecord?
    @State private var search = ""
    @State private var filter = "全部"

    var body: some View {
      let records = history.records.filter { $0.projectID == projectID }
      let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
      let visible = records.filter { r in
        let matchesStatus = filter == "全部" || (filter == "进行中" && r.active)
          || (filter == "成功" && r.status == "SUCCESS")
          || (filter == "异常" && !r.active && ["FAILURE", "ERROR", "UNSTABLE", "UNKNOWN"].contains(r.status))
        return matchesStatus && (query.isEmpty || [r.type.title, r.branch, r.jobName, r.number.map(String.init) ?? "", buildStatus(r.status), r.time].contains { $0.localizedCaseInsensitiveContains(query) })
      }
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Label("构建历史", systemImage: "clock.arrow.circlepath").font(.headline)
          Text("\(records.count) 条").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          Spacer(minLength: 0)
          if records.contains(where: { $0.active }) {
            Label("\(records.filter { $0.active }.count) 进行中", systemImage: "clock")
              .font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
          }
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            searchField
            statusFilter
          }
          VStack(alignment: .leading, spacing: 8) {
            searchField
            statusFilter
          }
        }
        if visible.isEmpty {
          WorkspaceEmptySection(title: records.isEmpty ? "还没有构建记录" : "没有匹配的构建记录",
            detail: records.isEmpty ? "发起测试环境构建后，日志和结果会显示在这里。" : "试试其他关键词或状态。",
            symbol: "clock.arrow.circlepath").workspaceContentSurface()
        } else {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(visible) { r in
              historyRow(r)
            }
          }
        }
      }
      .sheet(item: $selected) { r in
        WorkspaceSheet(width: 920, height: 640) { BuildLogView(recordID: r.id).environmentObject(m) }
      }
    }

    private var searchField: some View {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索构建、分支或编号", text: $search).textFieldStyle(.plain)
        if !search.isEmpty {
          Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            .buttonStyle(.plain).accessibilityLabel("清除搜索")
        }
      }
      .workspaceLogField()
      .frame(minWidth: 120)
    }

    private var statusFilter: some View {
      Picker("构建状态", selection: $filter) {
        ForEach(["全部", "进行中", "成功", "异常"], id: \.self) { Text($0).tag($0) }
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: true, vertical: false)
    }

    private func historyRow(_ r: BuildRecord) -> some View {
      let status = r.status == "UNKNOWN" && !r.active ? "已解除本地锁定" : buildStatus(r.status)
      return Button { selected = r } label: {
        HStack(spacing: 10) {
          BuildStatusGlyph(status: r.status, busy: r.active)
            .frame(width: 30, height: 30)
            .background(buildColor(r.status).opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
              Text(r.type.title).font(.callout.weight(.medium))
              Text("#" + (r.number.map(String.init) ?? "—")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }.lineLimit(1)
            Text(r.branch.isEmpty ? "无分支参数" : r.branch)
              .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Text(r.time).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer(minLength: 4)
          Text(status).font(.caption.weight(.medium)).foregroundStyle(buildColor(r.status))
            .lineLimit(1)
          Image(systemName: "doc.text.magnifyingglass").font(.system(size: 13)).foregroundStyle(.secondary)
            .frame(width: 26, height: 28)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 8))
      .workspaceTooltip("查看构建日志")
    }
  }
  @MainActor struct BuildLogView: View {
    let recordID: Int64
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var actionState: BuildActionState
    @EnvironmentObject var history: BuildHistoryState
    @Environment(\.dismiss) var dismiss
    @State private var log = ""
    @State private var search = ""
    @State private var follow = true
    @State private var confirm = false
    @State private var attachConfirm = false
    @State private var manualNumber = ""
    private var selectedNumber: Int64? { Int64(manualNumber.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil } }
    var r: BuildRecord? { history.record(id: recordID) }
    var filtered: String {
      search.isEmpty
        ? log
        : log.components(separatedBy: .newlines).filter {
          $0.localizedCaseInsensitiveContains(search)
        }.joined(separator: "\n")
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .center, spacing: WorkspaceDesign.row) {
          VStack(alignment: .leading) {
            Text("\(r?.projectName ?? "构建") · \(r?.type.title ?? "")").font(.title3.weight(.semibold))
            Text("\(r?.jobName ?? "") #\(r?.number.map(String.init) ?? "—")").foregroundStyle(
              .secondary
            ).font(.caption.monospacedDigit())
          }
          Spacer()
          Label(r?.status == "UNKNOWN" && r?.active == false ? "已解除本地锁定" : buildStatus(r?.status ?? ""), systemImage: buildSymbol(r?.status ?? ""))
            .font(.callout.weight(.medium)).foregroundStyle(buildColor(r?.status ?? ""))
            .padding(.horizontal, WorkspaceDesign.compact)
            .frame(minHeight: WorkspaceDesign.logControlHeight)
            .background(buildColor(r?.status ?? "").opacity(0.08), in: RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius))
          WorkspaceCloseButton { dismiss() }
        }.fixedSize(horizontal: false, vertical: true)
        if let message = actionState.buildActionErrors[recordID] {
          compactMessage(message)
        } else if let r, !r.error.isEmpty {
          compactMessage(r.error)
        }
        if let r, r.active, r.status == "UNKNOWN", r.queueID == nil, r.number == nil {
          HStack(spacing: 8) {
            Text("关联已有构建 #").font(.callout)
            TextField("构建编号", text: $manualNumber).workspaceLogField().frame(width: 100)
            WorkspaceIconButton(symbol: "link", title: "关联并恢复") { attachConfirm = true }
              .disabled(selectedNumber == nil || actionState.processes[r.id] != nil || actionState.buildActions.contains(r.id))
            WorkspaceIconButton(symbol: "arrow.up.right", title: "查看 Jenkins Job") {
              if let base = URL(string: r.serverURL) {
                let job = r.jobName.components(separatedBy: "/").reduce(base) { $0.appendingPathComponent("job").appendingPathComponent($1) }
                m.open(job.absoluteString)
              }
            }
            Spacer(minLength: 0)
          }.fixedSize(horizontal: false, vertical: true)
          Text("本次提交：\(r.time)（UTC） · 分支：\(r.branch.isEmpty ? "未指定" : r.branch)。请核实后填写编号，不会重新触发构建。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .center, spacing: WorkspaceDesign.compact) {
            TextField("搜索日志", text: $search).workspaceLogField().frame(minWidth: 120)
            logActions
          }
          VStack(alignment: .leading, spacing: WorkspaceDesign.compact) {
            TextField("搜索日志", text: $search).workspaceLogField()
            ScrollView(.horizontal) { logActions }.scrollIndicators(.hidden)
          }
        }.fixedSize(horizontal: false, vertical: true)
        Group {
          if filtered.isEmpty {
            WorkspaceEmptyPage(title: search.isEmpty ? (r?.status == "UNKNOWN" ? "尚未连接远程日志" : "等待构建日志") : "没有匹配的日志", detail: search.isEmpty ? "关联或恢复监控后，任务输出将显示在这里。" : "试试其他关键词，或清除搜索。", symbol: "doc.text.magnifyingglass") {
              if !search.isEmpty { Button("清除搜索") { search = "" }.workspaceSecondaryAction() }
            }.background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
          } else {
            BuildLogTextView(text: filtered, follow: follow)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
        HStack {
          if let r, r.active {
            let hasRemoteID = r.queueID != nil || r.number != nil
            WorkspaceIconButton(symbol: "stop.circle", title: "停止远程任务", role: .destructive) { m.stopRemote(r) }
              .disabled(!hasRemoteID || actionState.buildActions.contains(r.id))
            WorkspaceIconButton(symbol: "arrow.clockwise", title: "恢复监控") { m.resume(r) }
              .disabled(!hasRemoteID || actionState.processes[r.id] != nil || actionState.buildActions.contains(r.id))
            WorkspaceIconButton(symbol: "lock.open", title: "解除本地锁定", role: .destructive) { confirm = true }
              .disabled(actionState.buildActions.contains(r.id))
            if !hasRemoteID {
              Text("尚无远程标识，请先核实 Jenkins").font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer()
          Text("日志偏移：\(r?.offset ?? 0)").font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
      }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).task(
        id: r?.offset
      ) {
        if let r {
          let path = r.logPath
          let content = await Task.detached(priority: .utility) {
            (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
          }.value
          if !Task.isCancelled { log = content }
        }
      }.alert("确认关联已有构建", isPresented: $attachConfirm) {
        Button("确认关联并恢复") {
          if let r, let number = selectedNumber { m.attachManualBuild(r, number: number) }
        }
        Button("取消", role: .cancel) {}
      } message: {
        Text("请确认编号属于本次提交。关联后监控及停止操作将指向该构建，不会重新提交。")
      }.confirmationDialog("解除将停止本地监控并释放本地锁定，不会停止远程任务。提交中的请求可能已被 Jenkins 接收，请先核实远程状态，避免重复构建。", isPresented: $confirm) {
        Button("解除本地锁定", role: .destructive) {
          if let r { m.releaseLocalBuild(r) }
        }
      }
    }
    private var logActions: some View {
      HStack(alignment: .center, spacing: WorkspaceDesign.compact) {
        Button { follow.toggle() } label: {
          Image(systemName: follow ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line.circle")
            .foregroundStyle(follow ? Color.accentColor : Color.secondary)
            .workspaceIconGlyph()
        }
        .buttonStyle(.plain)
        .workspaceBorderedControl(iconOnly: true)
        .workspaceTooltip(follow ? "关闭自动滚动" : "开启自动滚动")
        .accessibilityLabel("自动滚动")
        .accessibilityValue(follow ? "已开启" : "已关闭")
        .accessibilityAddTraits(follow ? .isSelected : [])
        CopyButton(value: log).disabled(log.isEmpty)
        WorkspaceIconButton(symbol: "square.and.arrow.up", title: "导出日志") { export() }
          .disabled(log.isEmpty)
        if let r, !r.buildURL.isEmpty {
          WorkspaceIconButton(symbol: "arrow.up.right", title: "打开 Jenkins") { m.open(r.buildURL) }
        }
      }.fixedSize(horizontal: true, vertical: false)
    }
    private func compactMessage(_ message: String) -> some View {
      Text(message).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading).help(message)
    }
    func export() {
      let p = NSSavePanel()
      p.nameFieldStringValue = "build-\(recordID).log"
      if p.runModal() == .OK, let u = p.url {
        do { try Data(log.utf8).write(to: u) } catch { m.error = error.localizedDescription }
      }
    }
  }
  // AppKit clip-view coordinates allow scrolling a single axis, unlike ScrollViewReader's two-axis anchor.
  @MainActor struct BuildLogTextView: NSViewRepresentable {
    let text: String
    let follow: Bool

    final class Coordinator {
      var textStorage: NSTextStorage?
      var previousText: String?
      var previousFollow = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = true
      scroll.backgroundColor = .textBackgroundColor
      // Explicit TextKit 1 stack for predictable, unwrapped log layout.
      let storage = NSTextStorage()
      context.coordinator.textStorage = storage
      let manager = NSLayoutManager()
      storage.addLayoutManager(manager)
      let container = NSTextContainer(containerSize: NSSize(width: 10_000_000, height: 10_000_000))
      container.widthTracksTextView = false
      container.heightTracksTextView = false
      manager.addTextContainer(container)
      let view = NSTextView(frame: .zero, textContainer: container)
      view.isEditable = false
      view.isSelectable = true
      view.isRichText = false
      view.isHorizontallyResizable = true
      view.isVerticallyResizable = true
      view.autoresizingMask = []
      view.minSize = .zero
      view.maxSize = NSSize(width: 10_000_000, height: 10_000_000)
      view.textContainerInset = NSSize(width: 12, height: 12)
      view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      view.textColor = .textColor
      view.backgroundColor = .textBackgroundColor
      view.isAutomaticQuoteSubstitutionEnabled = false
      view.isAutomaticDashSubstitutionEnabled = false
      scroll.documentView = view
      return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
      guard let view = scroll.documentView as? NSTextView,
            let manager = view.layoutManager, let container = view.textContainer else { return }
      let changed = context.coordinator.previousText != text
      let startedFollowing = follow && !context.coordinator.previousFollow
      context.coordinator.previousText = text
      context.coordinator.previousFollow = follow
      guard changed || startedFollowing else { return }
      let clip = scroll.contentView
      let previous = clip.bounds.origin
      if changed {
        let selection = view.selectedRanges
        view.string = text
        let length = (text as NSString).length
        let validSelection = selection.filter { NSMaxRange($0.rangeValue) <= length }
        view.selectedRanges = validSelection.isEmpty ? [NSValue(range: NSRange(location: 0, length: 0))] : validSelection
        manager.ensureLayout(for: container)
        let rect = manager.usedRect(for: container)
        let size = NSSize(width: max(clip.bounds.width, ceil(rect.maxX + 24)),
                          height: max(clip.bounds.height, ceil(rect.maxY + 24)))
        view.setFrameSize(size)
      }
      // Keep the user's horizontal position; only clamp if the document becomes narrower.
      // Convert AppKit geometry at the UI boundary, not inside PMCore. This avoids
      // importing serialized CGSize accessors into the Swift 6.2.3 SIL optimizer.
      let position = BuildLogViewport.origin(
        previousX: Double(previous.x), previousY: Double(previous.y),
        documentWidth: Double(view.bounds.width), documentHeight: Double(view.bounds.height),
        viewportWidth: Double(clip.bounds.width), viewportHeight: Double(clip.bounds.height),
        follow: follow)
      clip.scroll(to: NSPoint(x: CGFloat(position.x), y: CGFloat(position.y)))
      scroll.reflectScrolledClipView(clip)
    }
  }

  @MainActor struct LoginConfigFields: View {
    @Binding var config: LoginConfig
    var body: some View {
      Toggle("自定义登录表单", isOn: $config.enabled)
      if config.enabled {
        EditorTextField("登录路径（同来源）", text: $config.path)
        EditorTextField("账号 CSS 选择器", text: $config.username)
        EditorTextField("密码 CSS 选择器", text: $config.password)
        EditorTextField("提交 CSS 选择器", text: $config.submit)
      }
    }
  }
#endif

