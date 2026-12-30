#if os(macOS)
  import SwiftUI
  import Foundation
  import AppKit
  import Combine
  import PMCore
  // A scoped save must not invalidate the form or propagate isEnabled through it.
  // The editor holds the reference in State; only its action buttons and toast observe it.
  @MainActor private final class EditorScopedSaveState: ObservableObject {
    @Published var busy = false
    @Published var toast: WorkspaceToastMessage?
  }

  @MainActor private struct EditorScopedSaveLock: ViewModifier {
    @ObservedObject var state: EditorScopedSaveState
    func body(content: Content) -> some View {
      content.disabled(state.busy)
    }
  }

  @MainActor private struct EditorSaveToastOverlay: View {
    @ObservedObject var state: EditorScopedSaveState
    var body: some View {
      Group {
        if let notice = state.toast {
          WorkspaceToast(message: notice) {
            if state.toast?.id == notice.id { state.toast = nil }
          }.padding(WorkspaceDesign.row)
        }
      }
      .task(id: state.toast?.id) {
        guard let id = state.toast?.id else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        guard !Task.isCancelled, state.toast?.id == id else { return }
        state.toast = nil
      }
    }
  }

  /// Lightweight presentation first, editable data second. Failure never opens
  /// an empty editable draft that might accidentally overwrite saved resources.
  @MainActor struct ProjectEditorLoader: View {
    let session: EditorSession
    let m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ProjectDraft?
    @State private var failure: String?
    @State private var retry = UUID()
    init(session: EditorSession, m: AppModel) {
      self.session = session; self.m = m
      _draft = State(initialValue: session.draft)
    }
    var body: some View {
      Group {
        if let draft {
          ProjectEditor(session: session, m: m, initialDraft: draft)
        } else {
          VStack(spacing: 0) {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                Text("编辑项目").font(.title2.weight(.semibold))
                Text(session.projectName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
              WorkspaceCloseButton { dismiss() }
            }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.group)
            Divider()
            VStack(spacing: 12) {
              if let failure {
                Text("无法加载项目配置").font(.headline)
                Text(failure).font(.callout).foregroundStyle(.secondary)
                Button("重新加载") { retry = UUID() }.workspaceSecondaryAction()
              } else {
                ProgressView("正在读取项目配置…").controlSize(.regular)
              }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.task(id: retry) {
        guard draft == nil, let id = session.projectID else { return }
        failure = nil
        do {
          guard let store = m.store else { throw PMError("数据库未初始化") }
          let fresh = try await store.draft(projectID: id)
          guard !Task.isCancelled else { return }
          draft = fresh
        } catch {
          guard !Task.isCancelled else { return }
          failure = error.localizedDescription
        }
      }
    }
  }

  @MainActor struct ProjectEditor: View {
    let session: EditorSession
    // The editor owns its draft; dashboard publications need not invalidate it.
    let m: AppModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.workspaceSize) private var workspaceSize
    @State private var draft: ProjectDraft
    @State private var projectID: Int64?
    @State private var scopedSave = EditorScopedSaveState()
    @State private var raw = ""
    @State private var newGitAddress = ""
    @State private var warnings: [String] = []
    @State private var section = "general"
    @State private var clone = false
    @State private var saving = false
    @State private var showingImportExamples = false
    private var isSaving: Bool { saving || scopedSave.busy }
    @State private var parsed = false
    @State private var importFailure = false
    @State private var webImportScope: ScopedWebImport?
    @State private var webRaw = ""
    @State private var webEnvironment = "TEST"
    @State private var webPreview: ImportResult?
    @State private var webImportedIDs: Set<UUID> = []
    @State private var showDatabaseImport = false
    @State private var databaseRaw = ""
    @State private var databaseDefaultType = "MYSQL"
    @State private var databaseEnvironment = "TEST"
    @State private var databasePreview: ImportResult?
    @State private var databaseImportedIDs: Set<UUID> = []
    init(session: EditorSession, m: AppModel, initialDraft: ProjectDraft) {
      self.session = session
      self.m = m
      _draft = State(initialValue: initialDraft)
      _projectID = State(initialValue: session.projectID)
      _section = State(initialValue: session.initialSection)
      _clone = State(initialValue: session.projectID == nil)
    }
    var body: some View {
      VStack(spacing: 0) {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: 4) {
            Text(projectID == nil ? "新增项目" : "编辑项目").font(.title2.weight(.semibold))
            Text(draft.name.isEmpty ? "配置项目资源" : draft.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          Spacer()
          QuickImportExampleHelp(section: section, presented: $showingImportExamples)
          WorkspaceCloseButton { if !isSaving && !showingImportExamples { dismiss() } }
            .disabled(saving || showingImportExamples)
            .modifier(EditorScopedSaveLock(state: scopedSave))
        }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.group)
          .background(.bar)
        Divider()
        HStack(spacing: 0) {
          WorkspaceSidebar(title: "项目配置", items: menuItems, selection: $section,
                           width: CGFloat(WorkspaceWindowLayout.sidebarWidth(contentWidth: Double(workspaceSize.width))))
          Divider()
          VStack(spacing: 0) {
            sectionActionBar
            ScrollView {
              VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
                sectionSaveGuidance
                selectedSection
              }.padding(pagePadding).frame(maxWidth: .infinity, alignment: .topLeading)
            }.id(section).frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          .background(Color(nsColor: .windowBackgroundColor))
        }.frame(maxHeight: .infinity).disabled(saving)
        Divider()
        HStack {
          ProgressView().controlSize(.small).opacity(saving ? 1 : 0)
            .frame(width: 16, height: 16).accessibilityHidden(!saving)
          Text(parsed ? "保存将覆盖已导入的资源" : "单独保存立即生效；关闭将放弃未保存修改")
            .font(.caption).foregroundStyle(.secondary).lineLimit(workspaceSize.width < 640 ? 2 : 1)
          Spacer()
          Button(parsed ? "确认覆盖并保存" : "保存全部") {
            saveAll()
          }.workspacePrimaryAction().disabled(saving || draft.name.isEmpty)
            .modifier(EditorScopedSaveLock(state: scopedSave))
        }.padding(.horizontal, WorkspaceDesign.page).padding(.vertical, WorkspaceDesign.row)
          .background(.bar)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { EditorSaveToastOverlay(state: scopedSave) }
        .interactiveDismissDisabled(true) // Explicit Close/Esc remains available when idle.
        // Native control state, save feedback and first-save labels update without
        // animating the form's geometry or resetting ScrollView identity.
        .transaction { transaction in
          transaction.animation = nil
          transaction.disablesAnimations = true
        }
        .onChange(of: draft.name) { _, _ in
          // A new project may be named after quick import. Do not replace edited labels.
          if parsed { draft.fillMissingDatabaseNames() }
          else { draft.fillMissingDatabaseNames(for: databaseImportedIDs) }
        }
    }
    private func saveAll() {
      guard !isSaving else { return }
      saving = true
      var d = draft
      if d.folder.isEmpty { d.folder = d.name }
      Task {
        defer { saving = false }
        do {
          let result = try await m.save(d, id: projectID, clone: clone)
          projectID = result.id
          if result.refreshFailed {
            draft.folder = d.folder
            draft.discardCommittedJenkinsJobs(from: d)
            parsed = false
            if section == "preview" { section = "general" }
            scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: "配置已保存",
              message: "配置已写入，但目录扫描或拉取准备失败。关闭编辑器后可检查首页。", warning: true)
          } else { dismiss() }
        } catch {
          scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: "保存失败",
            message: error.localizedDescription, warning: true)
        }
      }
    }
    private var pagePadding: CGFloat { CGFloat(WorkspaceWindowLayout.pagePadding(contentWidth: Double(workspaceSize.width))) }
    private var sectionTitle: String {
      menuItems.first(where: { $0.id == section })?.title ?? "当前分类"
    }

    // Keep all category-level actions outside the scroll view. A shared
    // background on the right pane avoids the separate material strip.
    @ViewBuilder private var sectionActionBar: some View {
      if let target = ProjectEditSection(rawValue: section) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: WorkspaceDesign.row) {
            sectionResourceActions(target)
            Spacer(minLength: 0)
            sectionSaveButton(target)
          }
          VStack(alignment: .leading, spacing: WorkspaceDesign.compact) {
            HStack(spacing: WorkspaceDesign.compact) { sectionResourceActions(target) }
            sectionSaveButton(target).frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
        .padding(.horizontal, pagePadding).padding(.vertical, WorkspaceDesign.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
      } else if section == "import" {
        HStack(spacing: WorkspaceDesign.row) {
          importPreviewButton
          Spacer(minLength: 0)
        }
        .padding(.horizontal, pagePadding).padding(.vertical, WorkspaceDesign.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
      }
    }

    private func sectionSaveButton(_ target: ProjectEditSection) -> some View {
      Button("保存" + sectionTitle) { saveCurrentSection(target) }
        .workspacePrimaryAction()
        .disabled(saving || parsed || (projectID == nil && target != .general) ||
                  (target == .general && draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        .modifier(EditorScopedSaveLock(state: scopedSave))
        .fixedSize()
    }

    @ViewBuilder private func sectionResourceActions(_ target: ProjectEditSection) -> some View {
      switch target {
      case .databases:
        Button { draft.databases.append(DBResource()) } label: {
          Label("添加数据库", systemImage: "plus").imageScale(.large)
        }.workspaceSecondaryAction().workspaceTooltip("手动添加数据库")
        Button { showDatabaseImport.toggle() } label: {
          Label("快速识别", systemImage: "text.viewfinder").imageScale(.large)
        }.workspaceSecondaryAction().workspaceTooltip("快速识别并新增数据库")
      case .jenkins:
        Button { draft.servers.append(Server()) } label: {
          Label("添加服务", systemImage: "plus").imageScale(.large)
        }.workspaceSecondaryAction().workspaceTooltip("添加 Jenkins 服务")
        webImportButton(.jenkins)
      case .xxlJob:
        endpointAddButton(isXXLJob: true)
        webImportButton(.xxlJob)
      case .endpoints:
        endpointAddButton(isXXLJob: false)
        webImportButton(.endpoints)
      case .resources:
        Button { draft.resources.append(CustomResource()) } label: {
          Label("添加资源", systemImage: "plus").imageScale(.large)
        }.workspaceSecondaryAction().workspaceTooltip("添加资源")
      case .general, .git:
        EmptyView()
      }
    }

    private func endpointAddButton(isXXLJob: Bool) -> some View {
      let title = isXXLJob ? "添加 XXL-Job" : "添加访问地址"
      return Button {
        draft.endpoints.append(Endpoint(type: isXXLJob ? "XXL_JOB" : "OTHER"))
      } label: {
        Label(title, systemImage: "plus").imageScale(.large)
      }.workspaceSecondaryAction().workspaceTooltip(title)
    }

    @ViewBuilder private var sectionSaveGuidance: some View {
      if let target = ProjectEditSection(rawValue: section) {
        if parsed {
          Text("全量识别后请确认覆盖并保存").font(.caption).foregroundStyle(.secondary)
        } else if projectID == nil && target != .general {
          Text("请先保存基本信息").font(.caption).foregroundStyle(.secondary)
        }
      }
    }

    private func saveCurrentSection(_ target: ProjectEditSection) {
      guard !isSaving, !parsed, projectID != nil || target == .general else { return }
      let title = sectionTitle
      var snapshot = draft
      if target == .general, snapshot.folder.isEmpty { snapshot.folder = snapshot.name }
      let savedID = projectID
      let shouldClone = clone
      scopedSave.busy = true
      Task {
        defer { scopedSave.busy = false }
        do {
          let result = try await m.saveSection(snapshot, id: savedID, section: target, clone: shouldClone)
          if projectID != result.id { projectID = result.id }
          if target == .general, draft.folder != snapshot.folder { draft.folder = snapshot.folder }
          if target == .jenkins, snapshot.servers.contains(where: { !$0.importedJobs.isEmpty }) {
            // The form remains editable while the snapshot is being committed.
            // Consume only the pending Job actions that were actually saved and are unchanged.
            draft.discardCommittedJenkinsJobs(from: snapshot)
          }
          scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: title + "已保存",
            message: result.refreshFailed ? "配置已写入，但目录扫描或拉取准备失败，请关闭编辑器后检查首页。" : "已保存点击时的当前分类；之后的修改仍需再次保存。",
            warning: result.refreshFailed)
        } catch {
          scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: title + "保存失败",
            message: error.localizedDescription, warning: true)
        }
      }
    }

    private var menuItems: [WorkspaceMenuItem] {
      var items: [WorkspaceMenuItem] = [
        .init(id: "general", title: "基本信息", symbol: "info.circle"),
        .init(id: "git", title: "Git 仓库", symbol: "chevron.left.forwardslash.chevron.right", count: draft.repositoryTypes.filter { !(draft.git[$0] ?? "").isEmpty || !(draft.manualGitPaths[$0] ?? "").isEmpty || draft.repositoryNames[$0] != nil }.count),
        .init(id: "databases", title: "数据库", symbol: "cylinder", count: draft.databases.count),
        .init(id: "jenkins", title: "Jenkins", symbol: "hammer", count: draft.servers.count),
        .init(id: "xxlJob", title: "XXL-Job", symbol: "clock", count: draft.endpoints.filter(\.isXXLJob).count),
        .init(id: "endpoints", title: "访问地址", symbol: "link", count: draft.endpoints.filter { !$0.isXXLJob }.count),
        .init(id: "resources", title: "自定义资源", symbol: "doc.text", count: draft.resources.count),
        .init(id: "import", title: "快速识别", symbol: "text.viewfinder")
      ]
      if parsed {
        items.append(.init(id: "preview", title: "覆盖预览", symbol: "doc.text.magnifyingglass", count: warnings.count))
      }
      return items
    }

    private var importSection: some View {
      EditorGroup {
            Text("支持原始多行文本、无标题地址、中英文键值、连接 URI 和混合格式。识别后预览并确认覆盖；原始文本不会保存。")
              .foregroundStyle(.secondary)
            if importFailure {
              Label("未识别到可保存的资源，已保留当前表单。请核对原文或手动填写。", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
              ForEach(Array(warnings.enumerated()), id: \.offset) { w in
                Text(w.element).font(.caption)
              }
            }
            TextEditor(text: $raw).font(.system(.body, design: .monospaced))
              .frame(height: 220).scrollContentBackground(.hidden).padding(8)
              .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
              .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }

      }
    }
    private var importPreviewButton: some View {
      Button("识别并预览") {
        let r = ImportParser.parse(raw, preserving: draft)
        warnings = r.warnings
        let count =
          r.draft.git.count + r.draft.endpoints.count + r.draft.databases.count
          + r.draft.servers.count
        guard count > 0 else {
          importFailure = true
          return
        }
        importFailure = false
        draft = r.draft
        parsed = true
        section = "preview"
      }.workspacePrimaryAction().disabled(
        raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    @ViewBuilder private var selectedSection: some View {
      switch section {
      case "import": importSection
      case "preview": previewSection
      case "git": gitSection
      case "endpoints": endpointSection(isXXLJob: false)
      case "xxlJob": endpointSection(isXXLJob: true)
      case "databases": databasesSection
      case "jenkins": jenkinsSection
      case "resources": resourcesSection
      default: generalSection
      }
    }
    private var generalSection: some View {
            EditorGroup {
              EditorTextField("显示名称", text: $draft.name)
              EditorTextField("实际目录名称", text: $draft.folder).disabled(projectID != nil)
                .modifier(EditorScopedSaveLock(state: scopedSave))
              EditorTextField("备注", text: $draft.remark)
            }
    }

    private var gitSection: some View {
            EditorGroup {
              ForEach(draft.repositoryTypes) { t in
                HStack(alignment: .center, spacing: 8) {
                  EditorTextField(t.title, text: Binding(get: { draft.git[t] ?? "" }, set: { draft.git[t] = $0 }))
                  if draft.repositoryNames[t] != nil || draft.git[t]?.isEmpty == false || draft.manualGitPaths[t] != nil {
                    Button {
                      draft.git.removeValue(forKey: t)
                      draft.manualGitPaths.removeValue(forKey: t)
                      draft.repositoryNames.removeValue(forKey: t)
                      draft.removedRepositoryTypes.insert(t)
                    } label: { Image(systemName: "minus.circle").workspaceIconGlyph() }
                      .workspaceIconAction().workspaceTooltip("移除 Git 配置（不会删除本地文件）")
                      .accessibilityLabel("移除 " + t.title)
                  }
                }
                VStack(alignment: .leading, spacing: 6) {
                  HStack {
                    Text("本地目录").font(.subheadline.weight(.medium))
                    Spacer()
                    Button(draft.manualGitPaths[t] == nil ? "手动绑定…" : "更换目录…") { chooseGitDirectory(t) }
                      .workspaceSecondaryAction()
                    if draft.manualGitPaths[t] != nil {
                      Button("恢复自动识别") { draft.manualGitPaths.removeValue(forKey: t) }
                        .workspaceSecondaryAction()
                    }
                  }
                  Text(draft.manualGitPaths[t] ?? "自动识别（项目根目录下的仓库）")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                  if let path = draft.manualGitPaths[t], ProjectPaths.manualRepositoryStatus(path) != "SUCCESS" {
                    Text("已绑定目录缺失或不再是 Git 工作区，请更换目录。")
                      .font(.caption).foregroundStyle(.orange)
                  }
                }.padding(.bottom, 8)
              }
              HStack(alignment: .center, spacing: 8) {
                EditorTextField("新增 Git 地址", text: $newGitAddress)
                Button("添加") {
                  if draft.addGitURL(newGitAddress, preserving: draft.repositoryIdentity) {
                    newGitAddress = ""
                  } else {
                    scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: "无法添加", message: "请填写有效且不重复的 -api Git 地址；同名仓库请先核对。", warning: true)
                  }
                }.workspaceSecondaryAction().disabled(newGitAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }
              Text("支持任意数量的 -api 仓库；手动绑定优先于自动识别，支持不同名称及根目录之外的 Git 工作区。移除配置不会删除本地文件。T/M 使用本地仓库已有的 Git remote。")
                .font(.caption).foregroundStyle(.secondary)
              Toggle("保存后拉取尚未存在的仓库", isOn: $clone).disabled(session.root.isEmpty)
              if session.root.isEmpty { Text("未设置根目录，仍可手动绑定；自动识别和 Clone 暂不可用。").foregroundStyle(.secondary) }
            }
    }

    private func chooseGitDirectory(_ type: RepoType) {
      let panel = NSOpenPanel()
      panel.title = "绑定 \(type.title) 本地 Git 目录"
      panel.prompt = "绑定目录"
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      if let current = draft.manualGitPaths[type] { panel.directoryURL = URL(fileURLWithPath: current) }
      else if !session.root.isEmpty { panel.directoryURL = URL(fileURLWithPath: session.root) }
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do { draft.manualGitPaths[type] = try ProjectPaths.manualRepositoryPath(url.path) }
      catch { scopedSave.toast = WorkspaceToastMessage(source: .editorSave, title: "绑定失败", message: error.localizedDescription, warning: true) }
    }

    private func endpointSection(isXXLJob: Bool) -> some View {
      let symbol = isXXLJob ? "clock" : "link"
      let matching = draft.endpoints.filter { $0.isXXLJob == isXXLJob }
      return EditorGroup {
        if matching.isEmpty {
          WorkspaceEmptySection(
            title: isXXLJob ? "尚无 XXL-Job 配置" : "尚无访问地址",
            detail: isXXLJob ? "添加任务调度管理地址、环境及登录凭据。" : "添加 API、管理后台或 H5 地址。",
            symbol: symbol)
        }
        if webImportScope == (isXXLJob ? .xxlJob : .endpoints) {
          webImportPanel(isXXLJob ? .xxlJob : .endpoints)
        }
        ForEach($draft.endpoints) { $e in
          if e.isXXLJob == isXXLJob {
            WorkspaceResourceEditor(
              title: e.name.isEmpty ? endpointTypeTitle(e.type) : e.name,
              subtitle: (e.environment == "PROD" ? "生产 · " : "测试 · ") + e.url,
              symbol: symbol,
              initiallyExpanded: matching.first?.id == e.id || e.url.isEmpty || webImportedIDs.contains(e.id),
              removeTitle: isXXLJob ? "移除 XXL-Job" : "移除访问地址",
              onRemove: {
                let id = e.id
                draft.endpoints.removeAll { $0.id == id }
              }
            ) {
              endpointFields($e, isXXLJob: isXXLJob)
            }
          }
        }
      }
    }

    private func endpointFields(_ endpoint: Binding<Endpoint>, isXXLJob: Bool) -> some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        EditorTextField("名称", text: endpoint.name)
        HStack(alignment: .center, spacing: 16) {
          Picker("环境", selection: endpoint.environment) {
            Text("测试").tag("TEST")
            Text("生产").tag("PROD")
          }
          if !isXXLJob {
            Picker("类型", selection: endpoint.type) {
              ForEach(["API", "ADMIN_API", "RUOYI_ADMIN", "THINKPHP_ADMIN", "H5", "OTHER"], id: \.self) {
                Text(endpointTypeTitle($0)).tag($0)
              }
            }
          }
          Spacer(minLength: 0)
        }
        EditorTextField(isXXLJob ? "管理地址" : "URL", text: endpoint.url)
        HStack(alignment: .top, spacing: 12) {
          EditorTextField("账号", text: endpoint.username)
          EditorTextField("密码", text: endpoint.password)
        }
        Picker("浏览器", selection: endpoint.browser) {
          Text("全局默认").tag("")
          Text("Chrome").tag("CHROME")
          Text("Safari").tag("SAFARI")
        }
        LoginConfigFields(config: endpoint.login)
        EditorTextField("备注", text: endpoint.remark)
      }
    }

    private func databaseEnvironmentBinding(_ resource: Binding<DBResource>) -> Binding<String> {
      Binding(get: { resource.wrappedValue.environment }, set: { value in
        var updated = resource.wrappedValue
        updated.changeEnvironment(to: value, projectName: draft.name)
        resource.wrappedValue = updated
      })
    }

    private var databasesSection: some View {
            EditorGroup {
              if draft.databases.isEmpty { WorkspaceEmptySection(title: "尚无数据库", detail: "添加数据库连接、库名及凭据。", symbol: "cylinder") }
              if showDatabaseImport { databaseImportPanel }
              ForEach($draft.databases) { $d in
                WorkspaceResourceEditor(
                  title: d.name.isEmpty ? d.type : d.name,
                  subtitle: (d.environment == "PROD" ? "生产 · " : "测试 · ") + d.type + " · " + d.host + ":" + String(d.port),
                  symbol: "cylinder",
                  initiallyExpanded: draft.databases.first?.id == d.id || d.host.isEmpty || databaseImportedIDs.contains(d.id),
                  removeTitle: "移除数据库",
                  onRemove: {
                    let id = d.id
                    draft.databases.removeAll { $0.id == id }
                    databaseImportedIDs.remove(id)
                  }
                ) {
                  EditorTextField("名称", text: $d.name)
                  HStack(alignment: .center, spacing: 16) {
                    Picker("环境", selection: databaseEnvironmentBinding($d)) {
                      Text("测试").tag("TEST")
                      Text("生产").tag("PROD")
                    }
                    Picker("类型", selection: $d.type) {
                      ForEach(["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"], id: \.self) {
                        Text($0).tag($0)
                      }
                    }
                    Spacer(minLength: 0)
                  }
                  HStack(alignment: .top, spacing: 12) {
                    EditorTextField("主机", text: $d.host)
                    EditorNumberField("端口", value: $d.port).frame(width: 96)
                  }
                  HStack(alignment: .top, spacing: 12) {
                    EditorTextField("账号", text: $d.username)
                    EditorTextField("密码", text: $d.password)
                  }
                  if d.type == "REDIS" {
                    EditorNumberField("DB Index", value: Binding(get: { d.index ?? 0 }, set: { d.index = $0 }))
                  } else {
                    ForEach($d.schemas) { $s in
                      HStack(alignment: .bottom, spacing: 12) {
                        EditorTextField("标签", text: $s.label)
                        EditorTextField("库名", text: $s.name)
                        Button(role: .destructive) {
                          d.schemas.removeAll { $0.id == s.id }
                        } label: {
                          Image(systemName: "minus.circle").workspaceIconGlyph()
                        }.workspaceIconAction().workspaceTooltip("移除库名").accessibilityLabel("移除库名")
                      }
                    }
                    Button("添加库名") { d.schemas.append(Schema(name: "")) }.workspaceSecondaryAction()
                  }
                  if d.type == "MONGODB" {
                    EditorTextField(
                      "authSource",
                      text: Binding(
                        get: { d.extra["authSource"] ?? "" }, set: { d.extra["authSource"] = $0 }))
                  }
                  if d.type == "CLICKHOUSE" {
                    EditorTextField("完整 JDBC URL", text: $d.jdbcURL)
                    EditorTextField(
                      "协议",
                      text: Binding(
                        get: { d.extra["protocol"] ?? "" }, set: { d.extra["protocol"] = $0 }))
                  }
                  EditorTextField("备注", text: $d.remark)
                  HStack {
                    Spacer()
                    NiceDBConnectionTestButton(database: d, configuredPath: m.niceDBCLIPath) { message, warning in
                      scopedSave.toast = WorkspaceToastMessage(source: .niceDBTest,
                        title: warning ? "数据库连接测试提示" : "数据库连接测试成功",
                        message: message, warning: warning)
                    }
                  }
                }
              }
            }
    }

    private var databaseImportPanel: some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        HStack {
          Text("快速识别数据库").font(.headline)
          Spacer()
          WorkspaceIconButton(symbol: "xmark", title: "关闭数据库快速识别") {
            showDatabaseImport = false
            databaseRaw = ""
            databasePreview = nil
          }
        }
        Text("粘贴连接地址、账号及密码。非标准端口使用默认类型，明确的数据库标题或 URI 优先。识别结果仅新增，不覆盖已有配置。")
          .font(.callout).foregroundStyle(.secondary)
        HStack(spacing: 16) {
          Picker("默认类型", selection: $databaseDefaultType) {
            ForEach(["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"], id: \.self) { Text($0).tag($0) }
          }
          Picker("默认环境", selection: $databaseEnvironment) {
            Text("测试").tag("TEST")
            Text("生产").tag("PROD")
          }
        }
        TextEditor(text: $databaseRaw).font(.system(.body, design: .monospaced))
          .frame(height: 110).scrollContentBackground(.hidden).padding(8)
          .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
          .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
          .accessibilityLabel("数据库连接原文")
        Button("识别并预览") {
          databasePreview = ImportParser.parseDatabases(databaseRaw, projectName: draft.name,
            defaultType: databaseDefaultType, environment: databaseEnvironment)
        }.workspacePrimaryAction().disabled(databaseRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if let result = databasePreview { databaseImportPreview(result) }
      }.workspaceContentSurface()
        .onChange(of: databaseRaw) { _, _ in databasePreview = nil }
        .onChange(of: databaseDefaultType) { _, _ in databasePreview = nil }
        .onChange(of: databaseEnvironment) { _, _ in databasePreview = nil }
    }

    private func databaseImportPreview(_ result: ImportResult) -> some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        Divider()
        Text(result.draft.databases.isEmpty ? "未识别到数据库" : "识别到 \(result.draft.databases.count) 条数据库配置")
          .font(.headline)
        ForEach(result.draft.databases) { db in
          VStack(alignment: .leading, spacing: 4) {
            Text(db.name.isEmpty ? db.type : db.name).font(.callout.weight(.medium))
            Text("\(db.environment == "PROD" ? "生产" : "测试") · \(db.type)")
            Text("\(db.host.contains(":") ? "[\(db.host)]" : db.host):\(db.port)")
              .font(.system(.caption, design: .monospaced))
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
            if !db.schemas.isEmpty { Text("库名：" + db.schemas.map(\.name).joined(separator: "、")) }
            Text("账号：" + (db.username.isEmpty ? "未填写" : db.username) + " · 密码：" + (db.password.isEmpty ? "未填写" : "已识别"))
          }.font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(Array(result.warnings.enumerated()), id: \.offset) { item in
          Text(item.element).font(.caption).foregroundStyle(.orange)
        }
        Button("确认新增 \(result.draft.databases.count) 条数据库") {
          let ids = Set(result.draft.databases.map(\.id))
          draft.databases.append(contentsOf: result.draft.databases)
          databaseImportedIDs.formUnion(ids)
          draft.fillMissingDatabaseNames(for: ids)
          databaseRaw = ""
          databasePreview = nil
          showDatabaseImport = false
        }.workspacePrimaryAction().disabled(result.draft.databases.isEmpty)
      }
    }

    private func webImportTitle(_ scope: ScopedWebImport) -> String {
      switch scope {
      case .endpoints: return "访问地址"
      case .xxlJob: return "XXL-Job"
      case .jenkins: return "Jenkins"
      }
    }

    private func resetWebImport(_ scope: ScopedWebImport? = nil) {
      webImportScope = scope
      webRaw = ""
      webEnvironment = "TEST"
      webPreview = nil
    }

    private func webImportButton(_ scope: ScopedWebImport) -> some View {
      Button {
        resetWebImport(webImportScope == scope ? nil : scope)
      } label: { Label("快速识别", systemImage: "text.viewfinder").imageScale(.large) }
        .workspaceSecondaryAction().workspaceTooltip("快速识别" + webImportTitle(scope))
    }

    private func webImportPanel(_ scope: ScopedWebImport) -> some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        HStack {
          Text("快速识别" + webImportTitle(scope)).font(.headline)
          Spacer()
          WorkspaceIconButton(symbol: "xmark", title: "关闭快速识别", action: { resetWebImport() })
        }
        Text(scope == .jenkins ? "粘贴服务地址、Job、分支和凭据；相同服务根地址复用已有服务配置。确认导入的 Job 可能更新对应仓库的构建绑定。" : "粘贴地址和登录凭据，识别结果仅新增当前分类，不覆盖已有配置。")
          .font(.callout).foregroundStyle(.secondary)
        if scope != .jenkins {
          Picker("默认环境", selection: $webEnvironment) {
            Text("测试").tag("TEST")
            Text("生产").tag("PROD")
          }
        }
        TextEditor(text: $webRaw).font(.system(.body, design: .monospaced))
          .frame(height: 110).scrollContentBackground(.hidden).padding(8)
          .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
          .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
          .accessibilityLabel(webImportTitle(scope) + "原文")
        Button("识别并预览") {
          webPreview = ImportParser.parseWebResources(webRaw, projectName: draft.name, scope: scope, environment: webEnvironment, repositoryIdentity: draft.repositoryIdentity)
        }.workspacePrimaryAction().disabled(webRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if let result = webPreview { webImportPreview(result, scope: scope) }
      }.workspaceContentSurface()
        .onChange(of: webRaw) { _, _ in webPreview = nil }
        .onChange(of: webEnvironment) { _, _ in webPreview = nil }
    }

    // Keep preview data preparation outside the SwiftUI result builder, and
    // type-check each row independently (Xcode 26.2 / Swift 6.2.3).
    private func webImportPreview(_ result: ImportResult, scope: ScopedWebImport) -> some View {
      let count: Int = result.draft.endpoints.count + result.draft.servers.count
      var proposed = draft
      let mergeWarnings = ImportParser.appendWebResources(result, to: &proposed, scope: scope)
      let allWarnings: [String] = result.warnings + mergeWarnings
      let proposedDraft = proposed
      let heading: String = count == 0 ? "未识别到当前分类资源" : "识别到 \(count) 条资源配置"
      return VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        Divider()
        Text(heading).font(.headline)
        webImportEndpoints(result.draft.endpoints)
        webImportServers(result.draft.servers)
        webImportWarnings(allWarnings)
        webImportConfirmation(result, proposed: proposedDraft, scope: scope, count: count)
      }
    }

    private func webImportEndpoints(_ endpoints: [Endpoint]) -> some View {
      ForEach(endpoints) { endpoint in
        webImportEndpointRow(endpoint)
      }
    }

    private func webImportEndpointRow(_ endpoint: Endpoint) -> some View {
      let title: String = endpointTypeTitle(endpoint.type)
      let environment: String = endpoint.environment == "PROD" ? "生产 · " : "测试 · "
      let address: String = environment + endpoint.url
      let credentials: String = webImportCredentialSummary(username: endpoint.username, password: endpoint.password)
      return VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.callout.weight(.medium))
        Text(address)
        Text(credentials)
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func webImportServers(_ servers: [Server]) -> some View {
      ForEach(servers) { server in
        webImportServerRow(server)
      }
    }

    private func webImportServerRow(_ server: Server) -> some View {
      let credentials: String = webImportCredentialSummary(username: server.username, password: server.password)
      return VStack(alignment: .leading, spacing: 4) {
        Text(server.viewURL).font(.callout.weight(.medium))
        Text(credentials)
        ForEach(server.importedJobs) { job in
          Text(webImportJobSummary(job))
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func webImportCredentialSummary(username: String, password: String) -> String {
      let account: String = username.isEmpty ? "未填写" : username
      let passwordStatus: String = password.isEmpty ? "未填写" : "已识别"
      return "账号：\(account) · 密码：\(passwordStatus)"
    }

    private func webImportJobSummary(_ job: ImportedJenkinsJob) -> String {
      let branch: String
      if job.preserveBranchWhenMissing {
        branch = "保留已有分支设置（新 Job 无分支）"
      } else if job.branchEnabled {
        branch = "\(job.branchParameter)=\(job.branchPrefix)test"
      } else {
        branch = "无分支参数"
      }
      return "\(job.name) · \(branch)"
    }

    private func webImportWarnings(_ warnings: [String]) -> some View {
      ForEach(Array(warnings.enumerated()), id: \.offset) { item in
        Text(item.element).font(.caption).foregroundStyle(.orange)
      }
    }

    private func webImportConfirmation(_ result: ImportResult, proposed: ProjectDraft, scope: ScopedWebImport, count: Int) -> some View {
      let title: String = scope == .jenkins ? "确认导入 Jenkins" : "确认新增 \(count) 条资源"
      return Button(title) {
        draft = proposed
        webImportedIDs.formUnion(result.draft.endpoints.map(\.id))
        webImportedIDs.formUnion(result.draft.servers.map(\.id))
        resetWebImport()
      }
      .workspacePrimaryAction()
      .disabled(count == 0)
    }

    private var jenkinsSection: some View {
            EditorGroup {
              if draft.servers.isEmpty { WorkspaceEmptySection(title: "尚无 Jenkins 服务", detail: "添加服务后可配置 API 和 Admin API 的 Job。", symbol: "server.rack") }
              if webImportScope == .jenkins { webImportPanel(.jenkins) }
              ForEach($draft.servers) { $s in
                WorkspaceResourceEditor(
                  title: "Jenkins",
                  subtitle: s.baseURL,
                  symbol: "hammer",
                  initiallyExpanded: draft.servers.first?.id == s.id || s.baseURL.isEmpty || webImportedIDs.contains(s.id),
                  removeTitle: "移除 Jenkins 服务",
                  onRemove: {
                    let id = s.id
                    draft.servers.removeAll { $0.id == id }
                  }
                ) {
                  EditorTextField("服务根 URL", text: $s.baseURL)
                  EditorTextField("View URL", text: $s.viewURL)
                  HStack(alignment: .top, spacing: 12) {
                    EditorTextField("账号", text: $s.username)
                    EditorTextField("密码", text: $s.password)
                  }
                  Picker("认证模式", selection: $s.auth) {
                    Text("Basic Auth").tag("basic")
                    Text("Form Auth").tag("form")
                  }
                  Toggle("允许 HTTP（凭据不加密传输）", isOn: $s.allowHTTP)
                  Picker("浏览器", selection: $s.browser) {
                    Text("全局默认").tag("")
                    Text("Chrome").tag("CHROME")
                    Text("Safari").tag("SAFARI")
                  }
                  LoginConfigFields(config: $s.login)
                  ForEach($s.importedJobs) { $j in
                    VStack(alignment: .leading, spacing: 12) {
                      HStack(alignment: .bottom, spacing: 12) {
                        EditorTextField("Job Name", text: $j.name)
                        Button(role: .destructive) {
                          s.importedJobs.removeAll { $0.id == j.id }
                        } label: { Image(systemName: "minus.circle").workspaceIconGlyph() }.workspaceIconAction()
                          .workspaceTooltip("移除 Job 配置").accessibilityLabel("移除 Job 配置")
                      }
                      Picker("仓库类型", selection: $j.type) {
                        Text("请选择").tag(nil as RepoType?)
                        ForEach(RepoType.ordered(draft.repositoryTypes + draft.servers.flatMap(\.importedJobs).compactMap(\.type))) { Text(draft.repositoryTitle($0)).tag(Optional($0)) }
                      }
                      Toggle("未提供分支时保留已有设置", isOn: $j.preserveBranchWhenMissing)
                      if !j.preserveBranchWhenMissing {
                        Toggle("启用分支参数", isOn: $j.branchEnabled)
                        if j.branchEnabled {
                          EditorTextField("分支参数名称", text: $j.branchParameter)
                          Picker("分支格式", selection: $j.branchPrefix) {
                            Text("test").tag("")
                            Text("origin/test").tag("origin/")
                          }
                        }
                      } else {
                        Text("新 Job 未提供分支时默认不传分支参数。已有同名 Job 保留原配置。").font(.caption).foregroundStyle(.secondary)
                      }
                    }.editorResourceSurface()
                  }
                  Button("添加 Job 配置") { s.importedJobs.append(ImportedJenkinsJob()) }.workspaceSecondaryAction()
                }
              }
            }
    }

    private var resourcesSection: some View {
            EditorGroup {
              if draft.resources.isEmpty { WorkspaceEmptySection(title: "尚无自定义资源", detail: "保存项目相关的其他配置信息。", symbol: "doc.text") }
              ForEach($draft.resources) { $r in
                WorkspaceResourceEditor(
                  title: r.name.isEmpty ? "新资源" : r.name,
                  subtitle: r.environment == "PROD" ? "生产" : "测试",
                  symbol: "doc.text",
                  initiallyExpanded: draft.resources.first?.id == r.id || r.name.isEmpty,
                  removeTitle: "移除自定义资源",
                  onRemove: {
                    let id = r.id
                    draft.resources.removeAll { $0.id == id }
                  }
                ) {
                  EditorTextField("名称", text: $r.name)
                  Picker("环境", selection: $r.environment) {
                    Text("测试").tag("TEST")
                    Text("生产").tag("PROD")
                  }
                  EditorTextField("内容", text: $r.content, axis: .vertical)
                  EditorTextField("备注", text: $r.remark)
                }
              }
            }
    }
    private var previewSection: some View {
              EditorGroup {
                Text("本次保存全量覆盖地址、Git 地址、数据库及 Jenkins 服务；保留有效关联和自定义资源。")
                  .foregroundStyle(.orange)
                Text(
                  "Git \(draft.git.filter { !$0.value.isEmpty }.count) · 访问地址 \(draft.endpoints.filter { !$0.isXXLJob }.count) · XXL-Job \(draft.endpoints.filter(\.isXXLJob).count) · 数据库 \(draft.databases.count) · Jenkins \(draft.servers.count) · Job \(draft.servers.flatMap(\.importedJobs).count)"
                )
                .font(.callout.monospacedDigit())
                if !warnings.isEmpty {
                  Text("有 \(warnings.count) 条识别提示，请根据行号核对，请在左侧分类中核对并修改对应字段。")
                    .foregroundStyle(.secondary)
                }
                DisclosureGroup("查看原文（含行号，仅当前编辑会话）") {
                  let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
                    of: "\r", with: "\n"
                  ).components(separatedBy: "\n")
                  ScrollView([.vertical, .horizontal]) {
                    Text(
                      lines.enumerated().map { "\($0.offset + 1)  \($0.element)" }.joined(
                        separator: "\n")
                    )
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                  }.frame(maxHeight: 240)
                }
                ForEach(Array(warnings.enumerated()), id: \.offset) { w in
                  Label(w.element, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
              }
    }
  }
  private func endpointTypeTitle(_ type: String) -> String {
    switch type {
    case "API": return "业务 API"
    case "ADMIN_API": return "管理 API"
    case "RUOYI_ADMIN": return "若依后台"
    case "THINKPHP_ADMIN": return "ThinkPHP 后台"
    case "H5": return "H5"
    case "XXL_JOB": return "XXL-Job"
    default: return "其他"
    }
  }
  @MainActor struct EditorTextField: View {
    let title: String
    @Binding var text: String
    var axis: Axis = .horizontal
    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal) {
      self.title = title; self._text = text; self.axis = axis
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(.primary)
        TextField(title, text: $text, axis: axis).labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large)
          .accessibilityLabel(Text(title))
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  @MainActor struct EditorNumberField: View {
    let title: String
    @Binding var value: Int
    init(_ title: String, value: Binding<Int>) { self.title = title; self._value = value }
    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(.primary)
        TextField(title, value: $value, format: .number.grouping(.never)).labelsHidden().textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel(Text(title))
      }
    }
  }
  // A single help entry; local presentation state never changes the draft.
  @MainActor private struct QuickImportExampleHelp: View {
    let section: String
    @Binding var presented: Bool
    @State private var selection: QuickImportExample = .all
    @State private var copied = false
    @State private var formatID = "standard"
    @State private var showRules = false
    private var format: QuickImportFormat {
      selection.formats.first { $0.id == formatID } ?? selection.formats[0]
    }

    var body: some View {
      Button {
        selection = QuickImportExample(rawValue: section) ?? .all
        copied = false
        formatID = "standard"
        showRules = false
        presented = true
      } label: {
        Label("识别示例", systemImage: "questionmark.circle")
      }
      .workspaceSecondaryAction()
      .workspaceTooltip("查看快速识别格式示例")
      .popover(isPresented: $presented, arrowEdge: .bottom) { helpContent }
    }

    private var helpContent: some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        HStack {
          Text("快速识别示例").font(.headline)
          Spacer()
          WorkspaceCloseButton(title: "关闭示例") { presented = false }
        }
        Picker("示例分类", selection: $selection) {
          ForEach(QuickImportExample.allCases) { example in
            Text(example.title).tag(example)
          }
        }.pickerStyle(.menu)
        Picker("输入格式", selection: $formatID) {
          ForEach(selection.formats) { item in Text(item.title).tag(item.id) }
        }.pickerStyle(.menu)
        Toggle("查看识别规则及字段别名", isOn: $showRules).toggleStyle(.checkbox)
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            Text(showRules ? selection.rules : format.note).font(.callout).foregroundStyle(.secondary)
            if !showRules {
              Text(format.text).font(.system(.body, design: .monospaced))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
          }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 260)
          .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
          .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary).allowsHitTesting(false) }
        Text("各格式是独立示例，请任选一种；地址及密码均为演示值，替换后核对识别预览。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          Text(copied ? "已复制" : " ").font(.caption).foregroundStyle(.secondary)
          Spacer()
          Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(format.text, forType: .string)
          } label: { Label("复制示例", systemImage: "doc.on.doc") }
            .workspaceSecondaryAction()
        }
      }
      .padding(WorkspaceDesign.page)
      .frame(width: 460)
      .onChange(of: selection) { _, _ in formatID = "standard"; copied = false }
      .onChange(of: formatID) { _, _ in copied = false }
    }
  }

  @MainActor private struct EditorGroup<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        content
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  private extension View {
    @MainActor func editorResourceSurface() -> some View {
      self.workspaceContentSurface()
    }
  }
  @MainActor private final class ProjectDetailNSSplitView: NSSplitView {
    var initialLeadingWidth: CGFloat = 320
    var didSetInitialPosition = false
    var onResizeEnded: ((CGFloat) -> Void)?
    var onLiveResizeEnded: (() -> Void)?
    private var pendingDividerPosition: CGFloat?
    private var dividerPreview: NSView?
    private var isDraggingDivider = false

    override func layout() {
      super.layout()
      guard bounds.width > 0, arrangedSubviews.count == 2,
            !isDraggingDivider else { return }
      let target = constrainedResourceWidth(initialLeadingWidth)
      if !didSetInitialPosition || abs(arrangedSubviews[0].frame.width - target) > 0.5 {
        didSetInitialPosition = true
        setPosition(target, ofDividerAt: 0)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
      }
    }

    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      // Moving between Retina and non-Retina displays changes pixel alignment
      // even when the window's logical size remains unchanged.
      needsLayout = true
      needsDisplay = true
      for pane in arrangedSubviews {
        pane.needsLayout = true
        pane.needsDisplay = true
      }
      window?.invalidateCursorRects(for: self)
    }

    override func drawDivider(in rect: NSRect) {
      guard let leading = arrangedSubviews.first else {
        super.drawDivider(in: rect)
        return
      }
      // Use the actual hosted pane boundary, not a cached divider rectangle.
      let boundary = NSRect(x: leading.frame.maxX, y: bounds.minY,
                            width: dividerThickness, height: bounds.height)
      super.drawDivider(in: backingAlignedRect(boundary, options: [.alignAllEdgesNearest]))
    }

    func constrainedResourceWidth(_ proposed: CGFloat) -> CGFloat {
      let available = max(0, bounds.width - dividerThickness - 300)
      let lower = min(260, available)
      let upper = min(460, available)
      return min(max(proposed, lower), upper)
    }

    // Window live-resize changes only native pane frames. Defer replacing the
    // hosted SwiftUI roots until the resize gesture ends.
    override func viewDidEndLiveResize() {
      super.viewDidEndLiveResize()
      onLiveResizeEnded?()
    }

    private var dividerHitRect: NSRect {
      let dividerWidth = max(8, dividerThickness + 6)
      let dividerX = (arrangedSubviews.first?.frame.maxX ?? 0) + dividerThickness / 2
      return NSRect(x: dividerX - dividerWidth / 2, y: bounds.minY,
                    width: dividerWidth, height: bounds.height)
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(dividerHitRect, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      guard dividerHitRect.contains(point) else {
        super.mouseDown(with: event)
        return
      }
      isDraggingDivider = true
      let dividerWidth = max(2, dividerThickness)
      let preview = NSView(frame: NSRect(
        x: point.x - dividerWidth / 2, y: bounds.minY,
        width: dividerWidth, height: bounds.height
      ))
      preview.wantsLayer = true
      preview.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
      preview.layer?.cornerRadius = dividerWidth / 2
      addSubview(preview, positioned: .above, relativeTo: nil)
      dividerPreview = preview
      pendingDividerPosition = point.x
    }

    override func mouseDragged(with event: NSEvent) {
      guard isDraggingDivider, let preview = dividerPreview else {
        super.mouseDragged(with: event)
        return
      }
      let point = convert(event.locationInWindow, from: nil)
      let position = constrainedResourceWidth(point.x)
      pendingDividerPosition = position
      preview.frame.origin.x = position - preview.frame.width / 2
    }

    override func mouseUp(with event: NSEvent) {
      guard isDraggingDivider else {
        super.mouseUp(with: event)
        return
      }
      let point = convert(event.locationInWindow, from: nil)
      let position = constrainedResourceWidth(pendingDividerPosition ?? point.x)
      dividerPreview?.removeFromSuperview()
      dividerPreview = nil
      pendingDividerPosition = nil
      isDraggingDivider = false
      setPosition(position, ofDividerAt: 0)
      let width = arrangedSubviews.first?.frame.width ?? initialLeadingWidth
      let boundedWidth = constrainedResourceWidth(width)
      if abs(boundedWidth - initialLeadingWidth) > 1 {
        initialLeadingWidth = boundedWidth
        onResizeEnded?(boundedWidth)
      }
      onLiveResizeEnded?()
    }

    var isDividerBeingDragged: Bool { isDraggingDivider }
  }

  @MainActor private struct ProjectDetailResizableSplit: NSViewRepresentable {
    let leading: AnyView
    let trailing: AnyView
    let leadingWidth: CGFloat
    let leadingRevision: String
    let trailingRevision: String
    let onResize: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
      Coordinator(onResize: onResize, leadingRevision: leadingRevision, trailingRevision: trailingRevision)
    }

    func makeNSView(context: Context) -> ProjectDetailNSSplitView {
      let split = ProjectDetailNSSplitView()
      split.isVertical = true
      split.dividerStyle = .thin
      split.autoresizingMask = [.width, .height]
      split.initialLeadingWidth = leadingWidth

      let leadingHost = NSHostingView(rootView: leading)
      let trailingHost = NSHostingView(rootView: trailing)
      // A different resource section has a different intrinsic content size.
      // Keep native pane geometry independent of those SwiftUI size proposals.
      leadingHost.sizingOptions = []
      trailingHost.sizingOptions = []
      leadingHost.translatesAutoresizingMaskIntoConstraints = true
      trailingHost.translatesAutoresizingMaskIntoConstraints = true
      split.addArrangedSubview(leadingHost)
      split.addArrangedSubview(trailingHost)
      split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
      split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
      split.adjustSubviews()

      context.coordinator.leadingHost = leadingHost
      context.coordinator.trailingHost = trailingHost
      context.coordinator.splitView = split
      split.delegate = context.coordinator
      split.onResizeEnded = { [weak coordinator = context.coordinator] width in
        coordinator?.onResize(width)
      }
      split.onLiveResizeEnded = { [weak coordinator = context.coordinator] in
        coordinator?.applyPendingRootViews()
      }
      return split
    }

    func updateNSView(_ split: ProjectDetailNSSplitView, context: Context) {
      let coordinator = context.coordinator
      coordinator.onResize = onResize
      // Keep the newest SwiftUI values, but do not install them during live
      // window resizing or divider dragging. NSHostingView root replacement can
      // invalidate a large subtree and cause visible resize stutter.
      coordinator.stageRootViews(leading: leading, trailing: trailing,
                                 leadingRevision: leadingRevision, trailingRevision: trailingRevision)
      if !split.isDividerBeingDragged && !split.inLiveResize {
        coordinator.applyPendingRootViews()
      }
      if !split.didSetInitialPosition {
        split.initialLeadingWidth = leadingWidth
        split.needsLayout = true
      }
    }

    @MainActor final class Coordinator: NSObject, NSSplitViewDelegate {
      var onResize: (CGFloat) -> Void
      var leadingRevision: String
      var trailingRevision: String
      weak var splitView: ProjectDetailNSSplitView?
      var leadingHost: NSHostingView<AnyView>?
      var trailingHost: NSHostingView<AnyView>?
      private var pendingLeading: (view: AnyView, revision: String)?
      private var pendingTrailing: (view: AnyView, revision: String)?

      init(onResize: @escaping (CGFloat) -> Void, leadingRevision: String, trailingRevision: String) {
        self.onResize = onResize
        self.leadingRevision = leadingRevision
        self.trailingRevision = trailingRevision
      }

      func stageRootViews(leading: AnyView, trailing: AnyView,
                          leadingRevision: String, trailingRevision: String) {
        pendingLeading = (leading, leadingRevision)
        pendingTrailing = (trailing, trailingRevision)
      }

      func applyPendingRootViews() {
        let diagnosticsStartedAt = DispatchTime.now().uptimeNanoseconds
        var leadingChanged = false, trailingChanged = false
        // A navigation change in the left inspector must not reinstall the
        // right Git/Shell hosting tree, and vice versa.
        if let pending = pendingLeading, let leadingHost, leadingRevision != pending.revision {
          leadingHost.rootView = pending.view
          leadingRevision = pending.revision
          leadingChanged = true
        }
        if let pending = pendingTrailing, let trailingHost, trailingRevision != pending.revision {
          trailingHost.rootView = pending.view
          trailingRevision = pending.revision
          trailingChanged = true
        }
        pendingLeading = nil
        pendingTrailing = nil
        if leadingChanged || trailingChanged {
          PerformanceDiagnostics.shared.recordDuration("split_host_root_update", startedAt: diagnosticsStartedAt,
            fields: ["revision_changed": true, "resource_changed": leadingChanged, "workspace_changed": trailingChanged])
        }
      }

      func splitView(_ splitView: NSSplitView,
                     constrainSplitPosition proposedPosition: CGFloat,
                     ofSubviewAt dividerIndex: Int) -> CGFloat {
        self.splitView?.constrainedResourceWidth(proposedPosition) ?? proposedPosition
      }
    }
  }

  /// The panes have independent SwiftUI roots. Forward window dimensions for
  /// sheets without replacing either root when only the window frame changes.
  @MainActor private final class SplitDimensions: ObservableObject {
    @Published var size: CGSize
    init(_ size: CGSize) { self.size = size }
  }

  private struct SplitEnvironment: ViewModifier {
    @ObservedObject var dimensions: SplitDimensions
    func body(content: Content) -> some View {
      content.environment(\.workspaceSize, dimensions.size)
    }
  }

  @MainActor struct ProjectDetail: View {
    let session: ProjectDetailSession
    let isActive: Bool
    let onClose: () -> Void
    var projectID: Int64 { session.projectID }
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var cloneHistory: CloneLogState
    @State private var snapshot: ProjectDetailSnapshot?
    @State private var loadedRevision: UUID?
    @State private var loadError: String?
    @State private var retryID = UUID()
    @Environment(\.workspaceSize) private var workspaceSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var section: String
    @State private var showResources = true
    @State private var selectedWorkspaceTabID = "terminal-home"
    @State private var internationalizationTabs: [ProjectInternationalizationTab] = []
    @State private var gitTabs: [ProjectGitTab] = []
    @State private var resourceWidth: CGFloat = 320
    @State private var splitDimensions = SplitDimensions(CGSize(width: 1050, height: 760))
    init(session: ProjectDetailSession, isActive: Bool, onClose: @escaping () -> Void) {
      self.session = session
      self.isActive = isActive
      self.onClose = onClose
      _section = State(initialValue: session.section == "PROD" ? "TEST" : session.section)
      _snapshot = State(initialValue: session.snapshot)
      _loadedRevision = State(initialValue: session.revision)
    }
    @State private var showJobConfiguration = false
    @State private var toast: WorkspaceToastMessage?
    @State private var detailVisible = false
    @State private var loginAttempt = UUID()
    private let menuItems: [WorkspaceMenuItem] = [
      .init(id: "TEST", title: "项目信息", symbol: "sidebar.left"),
      .init(id: "REPO", title: "代码仓库", symbol: "chevron.left.forwardslash.chevron.right"),
      .init(id: "HISTORY", title: "构建历史", symbol: "clock.arrow.circlepath")
    ]
    private var currentSnapshot: ProjectDetailSnapshot? {
      snapshot
    }
    var p: Project? { currentSnapshot?.project }
    var body: some View {
      VStack(spacing: 0) {
        HStack(spacing: 12) {
          ViewThatFits(in: .horizontal) {
            detailNavigation(iconOnly: false)
            detailNavigation(iconOnly: true)
            Menu {
              Button("终端", systemImage: "terminal") {
                selectedWorkspaceTabID = "terminal-home"
                showResources = false
              }
              ForEach(menuItems) { item in
                Button(item.title, systemImage: item.symbol) {
                  section = item.id
                  showResources = true
                }
              }
            } label: {
              Label(
                internationalizationTabs.first(where: { $0.id == selectedWorkspaceTabID })?.name ?? "终端",
                systemImage: internationalizationTabs.contains(where: { $0.id == selectedWorkspaceTabID }) ? "globe" : "terminal"
              )
                .lineLimit(1)
            }.fixedSize()
          }.frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 8) {
            if let p {
              ConfigurationExportMenu(project: p)
              WorkspaceIconButton(symbol: "square.and.pencil", title: "编辑项目") { m.edit(p) }
            }
            WorkspaceIconButton(symbol: "sidebar.left", title: showResources ? "收起资源栏" : "展开资源栏") { showResources.toggle() }
              .keyboardShortcut("i", modifiers: [.command, .option])
            WorkspaceCloseButton(action: onClose)
          }.fixedSize()
        }.padding(.horizontal, WorkspaceDesign.group).padding(.vertical, 10)
          .background(.bar)
        Rectangle().fill(WorkspaceDesign.separator).frame(height: 1)
        Group {
          if workspaceSize.width >= 800 && showResources {
            ProjectDetailResizableSplit(
              leading: AnyView(resourcePanel.environmentObject(m).environmentObject(cloneHistory)
                .modifier(SplitEnvironment(dimensions: splitDimensions)).environment(\.colorScheme, colorScheme)),
              trailing: AnyView(terminalPanel.environmentObject(m).environmentObject(cloneHistory)
                .modifier(SplitEnvironment(dimensions: splitDimensions)).environment(\.colorScheme, colorScheme)),
              leadingWidth: resourceWidth,
              leadingRevision: resourceContentRevision,
              trailingRevision: workspaceContentRevision
            ) { width in
              resourceWidth = width
            }
          } else if showResources {
            resourcePanel
          } else {
            terminalPanel
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
          .overlay(alignment: .topTrailing) { toastOverlay }
      .task(id: toast?.id) {
        guard let id = toast?.id else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        guard !Task.isCancelled, toast?.id == id else { return }
        toast = nil
      }
      .onAppear {
        detailVisible = isActive
        session.section = section
      }
      .onChange(of: workspaceSize, initial: true) { _, size in
        if splitDimensions.size != size { splitDimensions.size = size }
      }
      .onChange(of: isActive) { _, active in
        detailVisible = active
        if active && loadedRevision != m.detailRevision { retryID = UUID() }
        if !active {
          loginAttempt = UUID()
          toast = nil
        }
      }
      .onChange(of: m.detailRevision) { _, revision in
        guard isActive, loadedRevision != revision else { return }
        retryID = UUID()
      }
      .onChange(of: section) { _, value in
        session.section = value
      }
      .onDisappear {
        detailVisible = false
        loginAttempt = UUID()
        toast = nil
      }
      .sheet(isPresented: $showJobConfiguration) {
        JobConfigurationSheet(projectID: projectID).environmentObject(m)
      }
      .task(id: retryID) {
        let targetRevision = m.detailRevision
        if snapshot != nil && loadError == nil && loadedRevision == targetRevision { return }
        snapshot = nil
        loadError = nil
        do {
          guard let store = m.store else { throw PMError("数据库未初始化") }
          let fresh = try await store.detailSnapshot(projectID: projectID)
          guard !Task.isCancelled, targetRevision == m.detailRevision else { return }
          snapshot = fresh
          loadedRevision = targetRevision
          session.snapshot = fresh
          session.revision = targetRevision
        } catch {
          guard !Task.isCancelled, targetRevision == m.detailRevision else { return }
          loadError = (error as? PMError)?.message ?? "读取项目配置失败，请重新加载。"
          loadedRevision = targetRevision
        }
      }
    }
    private var splitSharedRevision: [String] {
      // Native layout owns pane geometry. Only content affects these revisions.
      [
        String(projectID), String(describing: session.revision),
        String(describing: m.detailRevision), String(describing: loadedRevision),
        snapshot == nil ? "no-snapshot" : "snapshot",
        loadError ?? "", String(describing: colorScheme)
      ]
    }

    private var resourceContentRevision: String {
      var revision: [String] = splitSharedRevision
      revision.append(section)
      revision.append(resourceWidth < 420 ? "resource-compact" : "resource-regular")
      return revision.joined(separator: "|")
    }

    private var workspaceContentRevision: String {
      let gitRevision: String = gitTabs.map { tab -> String in
        [tab.id, tab.directoryPath].joined(separator: ":")
      }.joined(separator: ",")
      let internationalizationRevision: String = internationalizationTabs.map { tab -> String in
        [tab.id, tab.name, tab.rootPath].joined(separator: ":")
      }.joined(separator: ",")
      var revision: [String] = splitSharedRevision
      revision.append(selectedWorkspaceTabID)
      revision.append(gitRevision)
      revision.append(internationalizationRevision)
      revision.append(m.repositoryTools.gitExecutable ?? "")
      return revision.joined(separator: "|")
    }

    private var terminalPanel: some View {
      TerminalPanel(
        tab: session,
        repositoryTools: m.repositoryTools,
        project: p,
        internationalizationTabs: $internationalizationTabs,
        selectedWorkspaceTabID: $selectedWorkspaceTabID,
        gitTabs: $gitTabs,
        projectID: projectID,
        store: m.store
      )
      .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var resourcePanel: some View {
    Group {
      if let d = currentSnapshot?.draft {
          ScrollViewReader { reader in
            ScrollView {
              VStack(alignment: .leading, spacing: section == "TEST" ? 10 : 20) {
                if section == "REPO" {
                  if p?.repositories.isEmpty != false {
                    WorkspaceEmptySection(title: "尚无代码仓库", detail: "请在项目编辑中配置 Git 地址，或刷新本地目录。", symbol: "folder").workspaceContentSurface()
                  }
                  if let p {
                    ForEach(p.repositories) { r in
                      VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 10) {
                          Text(r.displayName).font(.headline)
                          Label(statusName(r.status), systemImage: r.status == "SUCCESS" ? "checkmark.circle.fill" : "circle.dashed")
                            .font(.caption).foregroundStyle(.secondary)
                          ScrollView(.horizontal) {
                            CLIOpenButton(project: p, repository: r, directoryAvailable: m.directoryAvailability[p.id]?.repositoryIDs.contains(r.id) ?? false)
                          }.scrollIndicators(.hidden)
                          repositoryBranchActions(p, r)
                        }
                        field("Git 地址", r.gitURL)
                        field(r.manualPath.isEmpty ? "本地目录（自动识别）" : "本地目录（手动绑定）", r.effectivePath)
                        if !r.manualPath.isEmpty && r.status != "SUCCESS" {
                          Text("手动绑定目录不可用，请在编辑项目 → Git 仓库中更换。")
                            .font(.caption).foregroundStyle(.orange)
                        }
                        if !r.error.isEmpty { Text(r.error).foregroundStyle(.orange) }
                        if r.status == "CONFLICT",
                          let c = m.candidates.first(where: { $0.folder == p.folder })
                        {
                          ForEach(c.paths[r.type.category] ?? [], id: \.self) { path in
                            Button("关联 \(path)") { m.choose(p, r.type, path) }
                          }
                        }
                        if r.manualPath.isEmpty && ["NOT_CLONED", "FAILURE", "MISSING"].contains(r.status)
                          && !r.gitURL.isEmpty
                        {
                          Button("拉取代码") { m.startClone(projectID, r.type) }.workspacePrimaryAction()
                        }
                      }.workspaceContentSurface()
                    }
                  }
                  if let l = cloneHistory.logs[projectID], !l.isEmpty {
                    Text("Clone 输出").font(.headline)
                    Text(l).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                  }
                } else if section == "HISTORY" {
                  BuildHistoryView(projectID: projectID)
                } else {
                  environmentResources(d)
                }
              }.padding(section == "TEST" ? 10 : WorkspaceDesign.group)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("project-resource-top")
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: section) { _, _ in
              var transaction = Transaction(animation: nil)
              transaction.disablesAnimations = true
              withTransaction(transaction) { reader.scrollTo("project-resource-top", anchor: .top) }
            }
          }
        } else if loadedRevision == m.detailRevision, let loadError {
          VStack(spacing: 12) {
            Text("无法加载最新项目详情").font(.headline)
            Text(loadError).font(.callout).foregroundStyle(.secondary)
            Button("重新加载") { retryID = UUID() }.workspaceSecondaryAction()
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ProgressView("正在加载项目详情").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
      .frame(minWidth: workspaceSize.width >= 800 ? 260 : nil, maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .windowBackgroundColor))
      .environmentObject(m.buildHistory)
      .environmentObject(m.buildLaunch)
      .environmentObject(m.buildActionsState)
      .environment(\.compactActions, (workspaceSize.width >= 800 ? resourceWidth : workspaceSize.width) < 420)
    }

    private func detailNavigation(iconOnly: Bool) -> some View {
      HStack(spacing: 4) {
        detailNavigationButton("终端", symbol: "terminal", selected: !showResources, iconOnly: iconOnly, first: true) {
          selectedWorkspaceTabID = "terminal-home"
          showResources = false
        }
        ForEach(menuItems) { item in
          detailNavigationButton(item.title, symbol: item.symbol,
            selected: showResources && section == item.id, iconOnly: iconOnly, last: item.id == menuItems.last?.id) {
            section = item.id
            showResources = true
          }
        }
      }
      .padding(3)
      .background(Color.primary.opacity(0.025), in: Capsule())
      .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
      .fixedSize(horizontal: true, vertical: false)
    }
    private func detailNavigationButton(_ title: String, symbol: String, selected: Bool,
                                        iconOnly: Bool, first: Bool = false, last: Bool = false,
                                        action: @escaping () -> Void) -> some View {
      let shape = UnevenRoundedRectangle(topLeadingRadius: first ? 14 : 7,
        bottomLeadingRadius: first ? 14 : 7,
        bottomTrailingRadius: last ? 14 : 7,
        topTrailingRadius: last ? 14 : 7)
      return Button(action: action) {
        Group {
          if iconOnly { Image(systemName: symbol).frame(width: 20) }
          else { Label(title, systemImage: symbol) }
        }
        .font(.callout.weight(selected ? .semibold : .regular))
        .padding(.horizontal, 10).frame(height: 28)
        .background(selected ? Color.accentColor.opacity(0.15) : Color.clear, in: shape)
        .workspaceTabHover(selected: selected, in: shape)
        // Use the complete rectangular button bounds as the hit target,
        // including the rounded capsule's corner and padding areas.
        .contentShape(Rectangle())
      }.buttonStyle(.plain).help(title).accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    // Only configured sections participate in the environment layout.
    private func repositoryBranchActions(_ project: Project, _ repository: Repository) -> some View {
      HStack(spacing: 8) {
        branchButton(project, repository, .test)
        branchButton(project, repository, .master)
      }.disabled(repository.status != "SUCCESS" || m.repositoryTools.gitExecutable == nil)
    }
    private func branchButton(_ project: Project, _ repository: Repository, _ mode: CLILaunchMode) -> some View {
      Menu {
        Button("切换并拉取最新代码") { launchBranch(project, repository, mode, codex: false) }
        Button("切换、拉取并打开 Codex") { launchBranch(project, repository, mode, codex: true) }
      } label: {
        Label(mode == .test ? "测试代码" : "生产代码", systemImage: "arrow.down.circle")
          .font(.callout).frame(maxWidth: .infinity)
      }.menuStyle(.borderlessButton).padding(8)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .help("切换到 \(mode.rawValue) 并拉取代码，可选择继续打开 Codex")
    }
    private func launchBranch(_ project: Project, _ repository: Repository, _ mode: CLILaunchMode, codex: Bool) {
      do {
        try session.openTerminal(project: project, repository: repository, mode: mode, codex: codex,
          gitExecutable: m.repositoryTools.gitExecutable)
        if let active = session.activeTerminal { selectedWorkspaceTabID = active.workspaceTabID }
        if workspaceSize.width < 800 { showResources = false }
      } catch { m.error = error.localizedDescription }
    }
    // The inspector is an all-environment workbench. The legacy TEST route
    // is retained internally for existing tabs; production is no longer a page.
    private func environmentResources(_ draft: ProjectDraft) -> some View {
      VStack(alignment: .leading, spacing: 10) {
        if let project = p {
          ProjectInspectorRepositorySection(
            model: m, project: project,
            onConfigure: { m.edit(project, section: "git") },
            onInternationalization: { openInternationalization(project, $0) },
            onWorkspaceShortcut: { repository, shortcut in
              do {
                selectedWorkspaceTabID = try shortcut.open(project: project, repository: repository,
                  session: session, gitTabs: &gitTabs, gitExecutable: m.repositoryTools.gitExecutable)
                if workspaceSize.width < 800 { showResources = false }
              } catch { m.error = error.localizedDescription }
            })
          Divider()
        }
        BuildControls(projectID: projectID, onConfigure: { showJobConfiguration = true })
        if !m.buildNotice.isEmpty {
          Text(m.buildNotice).font(.caption).foregroundStyle(.secondary)
        }
        if !draft.databases.isEmpty {
          Divider()
          ProjectInspectorDatabaseSection(
            draft: draft, expansion: session.inspectorExpansion, tests: session.inspectorTests,
            onConfigure: { if let project = p { m.edit(project, section: "databases") } },
            onResult: showNiceDBToast, onTestResult: showDatabaseTestToast)
        }
        if !draft.servers.isEmpty {
          Divider()
          ProjectInspectorServiceSection(title: "Jenkins 服务",
            resources: draft.servers.map { .jenkins($0) }, groupedByEnvironment: false,
            expansion: session.inspectorExpansion,
            onConfigure: { if let project = p { m.edit(project, section: "jenkins") } },
            loginFailureHandler: loginFailureHandler)
        }
        inspectorEndpoints(draft, isXXLJob: true)
        inspectorEndpoints(draft, isXXLJob: false)
        if !draft.resources.isEmpty {
          Divider()
          ProjectInspectorCustomSection(resources: draft.resources, expansion: session.inspectorExpansion)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .environment(\.workspaceInspectorFlatActions, true)
    }

    @ViewBuilder private func inspectorEndpoints(_ draft: ProjectDraft, isXXLJob: Bool) -> some View {
      let endpoints = draft.endpoints.filter { $0.isXXLJob == isXXLJob }
      if !endpoints.isEmpty {
        Divider()
        ProjectInspectorServiceSection(title: isXXLJob ? "XXL-Job" : "访问地址",
          resources: endpoints.map { .endpoint($0) }, groupedByEnvironment: true,
          expansion: session.inspectorExpansion,
          onConfigure: { if let project = p { m.edit(project, section: isXXLJob ? "xxlJob" : "endpoints") } },
          loginFailureHandler: loginFailureHandler)
      }
    }

    private func openInternationalization(_ project: Project, _ repository: Repository?) {
      let repositoryPath: String = {
        guard let repository else { return "" }
        // Auto-discovered repository.path is relative to project.root;
        // only manualPath is already an absolute local filesystem path.
        if !repository.manualPath.isEmpty {
          return URL(fileURLWithPath: repository.manualPath, isDirectory: true)
            .standardizedFileURL.path
        }
        guard !project.root.isEmpty, !repository.path.isEmpty,
              let resolved = try? ProjectPaths.inside(
                root: URL(fileURLWithPath: project.root, isDirectory: true),
                relative: repository.path
              ) else { return "" }
        return resolved.standardizedFileURL.path
      }()
      let projectPath: String = {
        guard !project.root.isEmpty, !project.relativePath.isEmpty,
              let resolved = try? ProjectPaths.inside(
                root: URL(fileURLWithPath: project.root, isDirectory: true),
                relative: project.relativePath
              ) else { return "" }
        return resolved.standardizedFileURL.path
      }()
      let rootPath = !repositoryPath.isEmpty ? repositoryPath : projectPath
      let tabID = rootPath.isEmpty ? "i18n:\(repository?.type.title ?? project.name)" : "i18n:\(rootPath)"
      let tabName = repository?.displayName ?? project.name
      let newTab = ProjectInternationalizationTab(id: tabID, name: tabName, rootPath: rootPath)
      if let index = internationalizationTabs.firstIndex(where: { $0.id == tabID }) {
        internationalizationTabs[index] = newTab
      } else {
        internationalizationTabs.append(newTab)
      }
      session.recordWorkspaceTab(tabID)
      selectedWorkspaceTabID = tabID
      section = "TEST"
      showResources = workspaceSize.width >= 800
    }

    // A newer attempt invalidates older login callbacks, even when the same
    // detail sheet stays open. Sync results share the same overlay slot.
    private func loginFailureHandler() -> @MainActor (String) -> Void {
      let attempt = UUID()
      loginAttempt = attempt
      if toast?.source == .login { toast = nil }
      return { message in
        guard self.detailVisible, self.loginAttempt == attempt else { return }
        self.toast = WorkspaceToastMessage(source: .login, title: "自动登录未完成", message: message, warning: true)
      }
    }
    private func showNiceDBToast(_ message: String, _ warning: Bool) {
      guard detailVisible else { return }
      toast = WorkspaceToastMessage(source: .niceDB, title: warning ? "NiceDB 同步提示" : "NiceDB 同步完成", message: message, warning: warning)
    }
    private func showDatabaseTestToast(_ message: String, _ warning: Bool) {
      guard detailVisible else { return }
      toast = WorkspaceToastMessage(source: .niceDBTest,
        title: warning ? "数据库连接测试提示" : "数据库连接测试成功",
        message: message, warning: warning)
    }
    @ViewBuilder private var toastOverlay: some View {
      if let notice = toast {
        WorkspaceToast(message: notice) {
          guard toast?.id == notice.id else { return }
          toast = nil
        }
        .padding(WorkspaceDesign.group)
        .zIndex(1)
      }
    }
    func field(_ name: String, _ value: String) -> some View {
      FieldRow(name: name, value: value)
    }
  }
  private struct CompactActionsKey: EnvironmentKey { static let defaultValue = false }
  extension EnvironmentValues {
    var compactActions: Bool {
      get { self[CompactActionsKey.self] }
      set { self[CompactActionsKey.self] = newValue }
    }
  }
  /// One row when there is room, stacked lines in a narrow resource pane.
  struct AdaptiveStack<Content: View>: View {
    @Environment(\.compactActions) private var compact
    @ViewBuilder var content: Content
    var body: some View {
      let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
      layout { content }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  /// Pushes trailing items right in a row; takes no space once stacked.
  struct WideSpacer: View {
    @Environment(\.compactActions) private var compact
    var body: some View { if !compact { Spacer() } }
  }
  private struct FieldRow: View {
    @Environment(\.compactActions) private var compact
    let name: String
    let value: String
    var body: some View {
      AdaptiveStack {
        Text(name).foregroundStyle(.secondary).frame(width: compact ? nil : 65, alignment: .leading)
        HStack {
          Text(value.isEmpty ? "—" : value).textSelection(.enabled)
            .lineLimit(compact ? 3 : nil).truncationMode(.middle).help(value)
            .frame(maxWidth: .infinity, alignment: .leading)
          Spacer()
          if !value.isEmpty { CopyButton(value: value) }
        }
      }.font(.callout)
    }
  }
  private struct AdaptiveButton: View {
    @Environment(\.compactActions) private var compact
    let title: String
    let symbol: String
    let action: () -> Void
    init(_ title: String, _ symbol: String, action: @escaping () -> Void) {
      self.title = title; self.symbol = symbol; self.action = action
    }
    var body: some View {
      Button(action: action) {
        if compact { Image(systemName: symbol) } else { Text(title) }
      }.help(title).accessibilityLabel(title)
    }
  }
  /// Tests unsaved editor rows without saving or syncing.
  @MainActor private struct NiceDBConnectionTestButton: View {
    let database: DBResource
    let configuredPath: String
    let onResult: @MainActor (String, Bool) -> Void
    @State private var busy = false
    @Environment(\.compactActions) private var compact

    var body: some View {
      Button {
        guard !busy else { return }
        busy = true
        let snapshot = database
        let path = configuredPath
        Task {
          defer { busy = false }
          do {
            let report = try await Task.detached(priority: .utility) {
              let plan = try NiceDBTestPlan.make(database: snapshot)
              return try NiceDBCLI.test(plan, configuredPath: path)
            }.value
            onResult(report.message, report.failed > 0 || !report.warnings.isEmpty)
          } catch {
            onResult((error as? PMError)?.message ?? "数据库连接测试失败，请检查连接配置。", true)
          }
        }
      } label: {
        HStack(spacing: 6) {
          if busy { ProgressView().controlSize(.small) }
          else { Image(systemName: "network") }
          if !compact { Text(busy ? "测试中…" : "测试连接") }
        }
      }
      .workspaceSecondaryAction()
      .disabled(busy)
      .workspaceTooltip("临时测试当前数据库连接，不使用 TLS，不保存到 NiceDB")
      .accessibilityLabel("测试数据库连接")
    }
  }
#endif
