#if os(macOS)
import SwiftUI
import AppKit
import Combine
import Foundation
import PMCore

// Tab-owned state survives pane switches and detached hosting-view replacement.
// Nothing is expanded or tested automatically when a project opens.
@MainActor final class ProjectInspectorExpansion: ObservableObject {
  @Published private var expanded: Set<UUID> = []
  func contains(_ id: UUID) -> Bool { expanded.contains(id) }
  func toggle(_ id: UUID) {
    if expanded.contains(id) { expanded.remove(id) }
    else { expanded.insert(id) }
  }
}

private enum InspectorEnvironment: String, CaseIterable, Identifiable {
  case test = "TEST", production = "PROD"
  var id: String { rawValue }
  var title: String { self == .test ? "测试环境" : "生产环境" }
  var tint: Color { self == .test ? .blue : .orange }
}

private struct InspectorColumnHeading: View {
  let title: String
  var body: some View {
    Text(title).font(.caption2).foregroundStyle(.secondary)
      .frame(width: WorkspaceDesign.iconTarget)
      .accessibilityHidden(true)
  }
}

@MainActor private struct InspectorNameButton: View {
  let name: String
  var icon: String? = nil
  let expanded: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon { Image(systemName: icon).foregroundStyle(.secondary).accessibilityHidden(true) }
        Text(name).lineLimit(1).truncationMode(.middle)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.callout)
      .frame(minHeight: WorkspaceDesign.iconTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(name + (expanded ? " · 收起详情" : " · 展开详情"))
    .accessibilityLabel(name)
    .accessibilityValue(expanded ? "已展开" : "已收起")
  }
}

@MainActor private struct InspectorField: View {
  let name: String
  let value: String
  var secret = false
  @State private var revealed = false

  var body: some View {
    HStack(spacing: 3) {
      Text(name).font(.caption).foregroundStyle(.secondary)
        .lineLimit(1).frame(width: 50, alignment: .leading).help(name)
      Text(value.isEmpty ? "—" : secret && !revealed ? "••••••••" : value)
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .textSelection(.enabled)
      if secret {
        WorkspaceIconButton(symbol: revealed ? "eye.slash" : "eye",
          title: revealed ? "隐藏" + name : "显示" + name) { revealed.toggle() }
          .disabled(value.isEmpty)
      }
      CopyButton(value: value, title: "复制" + name).disabled(value.isEmpty)
    }
    .contentShape(Rectangle())
    .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
    .onChange(of: value) { _, _ in revealed = false }
  }
}

@MainActor struct ProjectInspectorRepositorySection: View {
  @ObservedObject var model: AppModel
  let project: Project
  let onConfigure: () -> Void
  let onInternationalization: (Repository?) -> Void
  let onWorkspaceShortcut: (Repository, ProjectWorkspaceShortcut) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        Text("代码仓库").font(.subheadline.weight(.semibold))
        Spacer()
        WorkspaceIconButton(symbol: "slider.horizontal.3", title: "配置代码仓库", action: onConfigure)
      }
      if project.repositories.isEmpty {
        HStack {
          Text("尚无代码仓库").font(.caption).foregroundStyle(.secondary)
          Spacer()
          WorkspaceIconButton(symbol: "globe", title: project.name + " 国际化") { onInternationalization(nil) }
        }
      }
      ForEach(project.repositories) { repository in
        if repository.id != project.repositories.first?.id { Divider() }
        repositoryRow(repository)
      }
    }
  }

  private func repositoryRow(_ repository: Repository) -> some View {
    let available = model.directoryAvailability[project.id]?.repositoryIDs.contains(repository.id) == true
    let tools = model.repositoryTools
    return VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(repository.displayName).font(.callout.weight(.medium))
          .lineLimit(1).truncationMode(.middle)
          .help(repository.displayName)
          .frame(maxWidth: .infinity, alignment: .leading)
        if repository.status != "SUCCESS" {
          Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            .help(statusName(repository.status)).accessibilityLabel(statusName(repository.status))
        }
        WorkspaceIconButton(symbol: "globe", title: repository.displayName + " 国际化") {
          onInternationalization(repository)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        matrixLabel("")
        ForEach(["Git", "Shell", "测试", "生产", "IDE"], id: \.self) {
          InspectorColumnHeading(title: $0)
        }
      }
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        matrixLabel("拉取")
        RepositoryPullControl(state: model.repositoryPulls, project: project, repository: repository,
          gitExecutable: tools.gitExecutable, available: available, inspectorMatrix: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        matrixLabel("外部")
        externalButton(.sourceTree, repository, available: available && tools.sourceTree)
        externalButton(.terminal, repository, available: available)
        externalButton(.test, repository, available: available && tools.gitExecutable != nil && repository.status == "SUCCESS")
        externalButton(.master, repository, available: available && tools.gitExecutable != nil && repository.status == "SUCCESS")
        externalButton(.idea, repository, available: available && tools.idea)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        matrixLabel("内部")
        ForEach(ProjectWorkspaceShortcut.allCases, id: \.self) { shortcut in
          WorkspaceIconButton(symbol: shortcut.symbol,
            title: shortcut.title + " · " + repository.displayName + "（应用内）") {
            onWorkspaceShortcut(repository, shortcut)
          }
          .disabled(!available || !shortcut.isEnabled(repository: repository, gitExecutable: tools.gitExecutable))
        }
        Color.clear.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
          .accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func matrixLabel(_ value: String) -> some View {
    Text(value).font(.caption2).foregroundStyle(.secondary)
      .frame(width: 30, alignment: .leading)
  }

  private func externalButton(_ shortcut: RepositoryShortcut, _ repository: Repository, available: Bool) -> some View {
    WorkspaceIconButton(symbol: shortcut.symbol, title: shortcut.title + " · " + repository.displayName + "（外部）") {
      switch shortcut {
      case .terminal: model.openCLI(project, repository: repository)
      case .test: model.openCLI(project, repository: repository, mode: .test)
      case .master: model.openCLI(project, repository: repository, mode: .master)
      case .sourceTree, .idea: model.openRepositoryTool(shortcut, project: project, repository: repository)
      }
    }
    .disabled(!available)
  }
}

// A per-project bounded queue. Test state only applies to the configuration
// actually tested; editing a connection never leaves a stale green checkmark.
@MainActor final class ProjectInspectorDatabaseTests: ObservableObject {
  struct Result {
    let database: DBResource
    let message: String
    let warning: Bool
    let failed: Bool
  }
  private struct Job {
    let database: DBResource
    let path: String
    let completion: @MainActor (Result) -> Void
  }
  @Published private(set) var pendingIDs: Set<UUID> = []
  @Published private var results: [UUID: Result] = [:]
  private var queue: [Job] = []
  private var running = 0
  private let concurrencyLimit = 3

  func result(for database: DBResource) -> Result? {
    guard let result = results[database.id], result.database == database else { return nil }
    return result
  }

  func start(_ databases: [DBResource], path: String,
             onResult: @escaping @MainActor (String, Bool) -> Void) {
    let selected = databases.filter { !pendingIDs.contains($0.id) }
    guard !selected.isEmpty else { return }
    var remaining = selected.count
    var failures = 0
    for database in selected {
      pendingIDs.insert(database.id)
      results.removeValue(forKey: database.id)
      queue.append(Job(database: database, path: path) { result in
        remaining -= 1
        if result.warning { failures += 1 }
        guard remaining == 0 else { return }
        if selected.count == 1 {
          onResult(result.message, result.warning)
        } else {
          onResult("连接测试完成 · 正常 \(selected.count - failures) / \(selected.count) · 提示或失败 \(failures)",
                   failures > 0)
        }
      })
    }
    drain()
  }

  private func drain() {
    while running < concurrencyLimit, !queue.isEmpty {
      let job = queue.removeFirst()
      running += 1
      let database = job.database
      let path = job.path
      Task {
        let result: Result
        do {
          let report = try await Task.detached(priority: .utility) {
            let plan = try NiceDBTestPlan.make(database: database)
            return try NiceDBCLI.test(plan, configuredPath: path)
          }.value
          result = Result(database: database, message: report.message,
            warning: report.failed > 0 || !report.warnings.isEmpty, failed: report.failed > 0)
        } catch {
          result = Result(database: database,
            message: (error as? PMError)?.message ?? "数据库连接测试失败，请检查连接配置。",
            warning: true, failed: true)
        }
        results[database.id] = result
        pendingIDs.remove(database.id)
        running -= 1
        job.completion(result)
        drain()
      }
    }
  }
}

@MainActor struct ProjectInspectorDatabaseSection: View {
  @EnvironmentObject var m: AppModel
  let draft: ProjectDraft
  @ObservedObject var expansion: ProjectInspectorExpansion
  @ObservedObject var tests: ProjectInspectorDatabaseTests
  let onConfigure: () -> Void
  let onResult: @MainActor (String, Bool) -> Void
  let onTestResult: @MainActor (String, Bool) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 3) {
        Text("数据库管理").font(.subheadline.weight(.semibold))
        Spacer()
        if m.niceDBSyncBusy { ProgressView().controlSize(.mini) }
        WorkspaceIconButton(symbol: "arrow.up.circle", title: "同步全部测试及生产数据库到 NiceDB") {
          m.syncNiceDB(draft: draft, environment: "ALL", onResult: onResult)
        }.disabled(m.niceDBSyncBusy)
        WorkspaceIconButton(symbol: "slider.horizontal.3", title: "配置数据库", action: onConfigure)
      }
      HStack(spacing: 3) {
        Spacer()
        InspectorColumnHeading(title: "复制")
        InspectorColumnHeading(title: "测试")
      }
      ForEach(InspectorEnvironment.allCases) { environment in
        let databases = draft.databases.filter { $0.environment == environment.rawValue }
        if !databases.isEmpty {
          environmentHeader(environment, databases: databases)
          ForEach(databases) { database in databaseRow(database) }
        }
      }
    }
  }

  private func environmentHeader(_ environment: InspectorEnvironment, databases: [DBResource]) -> some View {
    HStack(spacing: 3) {
      Text(environment.title).font(.caption.weight(.medium)).foregroundStyle(environment.tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
          Button("同步" + environment.title + "到 NiceDB") {
            m.syncNiceDB(draft: draft, environment: environment.rawValue, onResult: onResult)
          }.disabled(m.niceDBSyncBusy)
        }
      CopyButton(value: databases.map { db in
        "# " + environment.title + " · " + (db.name.isEmpty ? db.type : db.name) + " · " + db.type + "\n" + db.copyText
      }.joined(separator: "\n\n"), title: "复制" + environment.title + "全部数据库信息")
      environmentTestButton(environment, databases: databases)
    }
  }

  private func environmentTestButton(_ environment: InspectorEnvironment, databases: [DBResource]) -> some View {
    let busy = databases.contains { tests.pendingIDs.contains($0.id) }
    return Button {
      tests.start(databases, path: m.niceDBCLIPath, onResult: onTestResult)
    } label: {
      Group {
        if busy { ProgressView().controlSize(.mini) }
        else { Image(systemName: "bolt.horizontal.circle") }
      }.workspaceIconGlyph()
    }
    .workspaceIconAction().disabled(busy)
    .workspaceTooltip(busy ? environment.title + "正在测试连接" : "测试" + environment.title + "全部数据库")
    .accessibilityLabel("测试" + environment.title + "全部数据库")
  }

  private func databaseRow(_ database: DBResource) -> some View {
    let name = database.name.isEmpty ? database.type : database.name
    let open = expansion.contains(database.id)
    return VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 3) {
        InspectorNameButton(name: name, icon: "cylinder", expanded: open) { expansion.toggle(database.id) }
        CopyButton(value: database.copyText, title: "复制" + name + "完整连接信息")
        testButton(database)
      }
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
      if open { databaseDetails(database) }
    }
  }

  private func testButton(_ database: DBResource) -> some View {
    let busy = tests.pendingIDs.contains(database.id)
    let result = tests.result(for: database)
    return Button {
      tests.start([database], path: m.niceDBCLIPath, onResult: onTestResult)
    } label: {
      Group {
        if busy { ProgressView().controlSize(.mini) }
        else {
          Image(systemName: result.map { $0.failed ? "xmark.circle" : $0.warning ? "exclamationmark.circle" : "checkmark.circle" } ?? "bolt.horizontal.circle")
            .foregroundStyle(result.map { $0.failed ? Color.red : $0.warning ? Color.orange : Color.green } ?? Color.primary)
        }
      }.workspaceIconGlyph()
    }
    .workspaceIconAction().disabled(busy)
    .workspaceTooltip(busy ? "正在测试连接" : result.map { $0.warning ? "上次测试有提示，点击重新测试" : "连接成功，点击重新测试" } ?? "测试连接（不保存、不使用 TLS）")
    .accessibilityLabel("测试数据库连接")
    .contextMenu {
      if let result { Button("查看最近测试结果") { onTestResult(result.message, result.warning) } }
    }
  }

  private func databaseDetails(_ database: DBResource) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      InspectorField(name: "类型", value: database.type)
      InspectorField(name: "主机", value: database.host)
      InspectorField(name: "端口", value: String(database.port))
      if !database.username.isEmpty { InspectorField(name: "账号", value: database.username) }
      if !database.password.isEmpty { InspectorField(name: "密码", value: database.password, secret: true) }
      if let index = database.index { InspectorField(name: "数据库", value: String(index)) }
      ForEach(database.schemas) { schema in
        InspectorField(name: schema.label.isEmpty ? "数据库" : schema.label, value: schema.name)
      }
      ForEach(database.extra.keys.sorted(), id: \.self) { key in
        let lower = key.lowercased()
        InspectorField(name: key, value: database.extra[key] ?? "",
          secret: lower.contains("password") || lower.contains("token") || lower.contains("secret") || lower == "jdbcurl")
      }
      if !database.remark.isEmpty { InspectorField(name: "备注", value: database.remark) }
      HStack {
        Spacer()
        Button("同步到 NiceDB", systemImage: "arrow.up.circle") {
          m.syncNiceDB(draft: draft, environment: database.environment, only: database.id, onResult: onResult)
        }.font(.caption).buttonStyle(.borderless).disabled(m.niceDBSyncBusy)
      }
      Divider()
    }
    .padding(.bottom, 3)
  }
}

enum ProjectInspectorService: Identifiable {
  case jenkins(Server), endpoint(Endpoint)

  var id: UUID {
    switch self { case .jenkins(let server): return server.id; case .endpoint(let endpoint): return endpoint.id }
  }
  var environment: String {
    switch self { case .jenkins: return "TEST"; case .endpoint(let endpoint): return endpoint.environment }
  }
  var address: String {
    switch self {
    case .jenkins(let server): return server.viewURL.isEmpty ? server.baseURL : server.viewURL
    case .endpoint(let endpoint): return endpoint.url
    }
  }
  var name: String {
    switch self {
    case .jenkins:
      guard let components = URLComponents(string: address), let host = components.host else { return "Jenkins" }
      return host + (components.port.map { ":\($0)" } ?? "") + components.path
    case .endpoint(let endpoint): return endpoint.name.isEmpty ? endpoint.type : endpoint.name
    }
  }
  var canLogin: Bool {
    switch self {
    case .jenkins(let server): return !server.username.isEmpty && !server.password.isEmpty
    case .endpoint(let endpoint): return BrowserLoginPlan.canAutoLogin(endpoint)
    }
  }
  var browser: String {
    switch self { case .jenkins(let server): return server.browser; case .endpoint(let endpoint): return endpoint.browser }
  }
  @MainActor func login(using model: AppModel, onFailure: @escaping @MainActor (String) -> Void) {
    switch self {
    case .jenkins(let server): model.visit(server, onFailure: onFailure)
    case .endpoint(let endpoint): model.visit(endpoint, onFailure: onFailure)
    }
  }

  var fields: [(String, String, Bool)] {
    switch self {
    case .jenkins(let server):
      var values: [(String, String, Bool)] = [("地址", address, false)]
      if server.baseURL != address { values.append(("根地址", server.baseURL, false)) }
      values += [("账号", server.username, false), ("密码", server.password, true)]
      return values
    case .endpoint(let endpoint):
      var values: [(String, String, Bool)] = [("地址", endpoint.url, false)]
      if !endpoint.username.isEmpty || !endpoint.password.isEmpty {
        values += [("账号", endpoint.username, false), ("密码", endpoint.password, true)]
      }
      if !endpoint.remark.isEmpty { values.append(("备注", endpoint.remark, false)) }
      return values
    }
  }
}

@MainActor struct ProjectInspectorServiceSection: View {
  @EnvironmentObject var m: AppModel
  let title: String
  let resources: [ProjectInspectorService]
  let groupedByEnvironment: Bool
  @ObservedObject var expansion: ProjectInspectorExpansion
  let onConfigure: () -> Void
  let loginFailureHandler: @MainActor () -> (@MainActor (String) -> Void)

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 3) {
        Text(title).font(.subheadline.weight(.semibold))
        Spacer()
        WorkspaceIconButton(symbol: "slider.horizontal.3", title: "配置" + title, action: onConfigure)
      }
      HStack(spacing: 3) {
        Spacer()
        InspectorColumnHeading(title: "打开")
        InspectorColumnHeading(title: "登录")
      }
      if groupedByEnvironment {
        ForEach(InspectorEnvironment.allCases) { environment in
          let items = resources.filter { $0.environment == environment.rawValue }
          if !items.isEmpty {
            Text(environment.title).font(.caption.weight(.medium))
              .foregroundStyle(environment.tint)
            ForEach(items) { item in resourceRow(item) }
          }
        }
      } else {
        ForEach(resources) { item in resourceRow(item) }
      }
    }
  }

  private func resourceRow(_ resource: ProjectInspectorService) -> some View {
    let open = expansion.contains(resource.id)
    let fields = resource.fields
    return VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: 3) {
        InspectorNameButton(name: resource.name, expanded: open) { expansion.toggle(resource.id) }
        WorkspaceIconButton(symbol: "arrow.up.right.square", title: "打开 " + resource.name) {
          m.open(resource.address, override: resource.browser)
        }
        if resource.canLogin {
          WorkspaceIconButton(symbol: "key", title: "登录 " + resource.name) {
            resource.login(using: m, onFailure: loginFailureHandler())
          }
        } else {
          Color.clear.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget).accessibilityHidden(true)
        }
      }
      .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
      if open {
        ForEach(fields.indices, id: \.self) { index in
          InspectorField(name: fields[index].0, value: fields[index].1, secret: fields[index].2)
        }
        HStack {
          Spacer()
          CopyButton(value: fields.map { "\($0.0): \($0.1)" }.joined(separator: "\n"), title: "复制全部服务信息")
        }
        Divider()
      }
    }
  }
}

@MainActor struct ProjectInspectorCustomSection: View {
  let resources: [CustomResource]
  @ObservedObject var expansion: ProjectInspectorExpansion

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("自定义资源").font(.subheadline.weight(.semibold))
      ForEach(InspectorEnvironment.allCases) { environment in
        let items = resources.filter { $0.environment == environment.rawValue }
        if !items.isEmpty {
          Text(environment.title).font(.caption.weight(.medium)).foregroundStyle(environment.tint)
          ForEach(items) { resource in
            HStack(spacing: 3) {
              InspectorNameButton(name: resource.name, expanded: expansion.contains(resource.id)) {
                expansion.toggle(resource.id)
              }
              CopyButton(value: resource.content)
            }
            .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 5))
            if expansion.contains(resource.id) {
              Text(resource.content).font(.caption).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
              if !resource.remark.isEmpty { InspectorField(name: "备注", value: resource.remark) }
              Divider()
            }
          }
        }
      }
    }
  }
}
#endif
