#if os(macOS)
  import AppKit
  import Darwin
  import PMCore
  import SwiftTerm
  import SwiftUI

  @MainActor final class ProjectTerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    let title: String
    var workspaceTabID: String { "terminal:\(ObjectIdentifier(self))" }
    let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    @Published private(set) var exited = false

    init(title: String, directory: URL, command: String? = nil) {
      self.title = title
      super.init()
      configureTerminalAppearance()
      view.processDelegate = self
      let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
      let args = command.map { ["-l", "-c", $0 + "\nexec " + CLILaunchPlan.shellQuote(shell) + " -l"] } ?? ["-l"]
      view.startProcess(executable: shell, args: args, currentDirectory: directory.path)
      exited = !view.process.running
    }

    // Ghostty ANSI palette with its opaque default background, applied once so that
    // remounting a tab does not reset application-controlled terminal colors.
    private func configureTerminalAppearance() {
      func nativeColor(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
      }
      let background = nativeColor(0x282C34)
      let foreground = nativeColor(0xFFFFFF)
      view.font = NSFont(name: "JetBrainsMono-Regular", size: 13)
        ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
      view.nativeBackgroundColor = background
      view.backgroundOpacity = 1
      view.nativeForegroundColor = foreground
      view.caretColor = foreground
      view.caretTextColor = background
      // Match the user's Ghostty cursor: blinking vertical bar when focused.
      view.setCursorStyle(.blinkBar)
      view.caretViewTracksFocus = true
      view.cursorBlinkResetsOnInput = true
      view.selectedTextBackgroundColor = foreground
      view.selectedTextForegroundColor = background
      view.scrollerStyle = .overlay
      let palette: [UInt32] = [
        0x1D1F21, 0xCC6666, 0xB5BD68, 0xF0C674,
        0x81A2BE, 0xB294BB, 0x8ABEB7, 0xC5C8C6,
        0x666666, 0xD54E53, 0xB9CA4A, 0xE7C547,
        0x7AA6DA, 0xC397D8, 0x70C0B1, 0xEAEAEA
      ]
      view.installColors(palette.map { rgb in
        SwiftTerm.Color(red8: UInt16((rgb >> 16) & 255),
                        green8: UInt16((rgb >> 8) & 255),
                        blue8: UInt16(rgb & 255))
      })
    }

    func stop() {
      guard view.process.running else { return }
      let pid = view.process.shellPid
      guard pid > 0 else { return }
      // Interactive shells ignore SIGTERM, so hang up the whole group first.
      killpg(pid, SIGHUP)
      view.terminate()
      Task.detached {
        var status: Int32 = 0
        for _ in 0..<20 {
          if waitpid(pid, &status, WNOHANG) != 0 { return }
          try? await Task.sleep(for: .milliseconds(100))
        }
        killpg(pid, SIGKILL)
        waitpid(pid, &status, 0)
      }
    }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
      Task { @MainActor in self.exited = true }
    }
  }

  // The view lives on ProjectTerminalSession, so tab switches only re-mount it.
  private struct TerminalHost: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    final class FocusContainer: NSView {
      weak var terminal: LocalProcessTerminalView?
      private var focusGeneration = 0

      override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if terminal?.frame.size != newSize { needsLayout = true }
      }

      override func layout() {
        super.layout()
        guard let terminal, terminal.superview === self, bounds.width > 0, bounds.height > 0,
              terminal.frame != bounds else { return }
        terminal.frame = bounds
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusGeneration += 1
        guard let window else { return }
        let generation = focusGeneration
        DispatchQueue.main.async { [weak self, weak window] in
          guard let self, let window, self.window === window,
                self.focusGeneration == generation,
                let terminal = self.terminal, terminal.window === window,
                !self.isHiddenOrHasHiddenAncestor, window.isKeyWindow else { return }
          window.makeFirstResponder(terminal)
        }
      }
    }

    func makeNSView(context: Context) -> FocusContainer {
      let container = FocusContainer()
      container.terminal = terminal
      terminal.removeFromSuperview()
      // Do not resize a running PTY to zero while moving it between tabs.
      container.autoresizesSubviews = false
      terminal.autoresizingMask = []
      container.addSubview(terminal)
      return container
    }

    func updateNSView(_ nsView: FocusContainer, context: Context) {}
  }

  extension ProjectDetailSession {
    func openTerminal(project: Project, repository: Repository?, mode: CLILaunchMode = .current,
                      codex: Bool = false, gitExecutable: String?) throws {
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        if mode.branch != nil {
          guard repository?.status == "SUCCESS", let gitExecutable,
            FileManager.default.isExecutableFile(atPath: gitExecutable) else {
            throw PMError("切换分支需要有效的 Git 仓库及可用 Git")
          }
        }
        let command = mode == .current ? nil : try CLILaunchPlan.command(directory: directory,
          client: codex ? .codex : .shell, mode: mode, gitExecutable: gitExecutable)
        let base = (repository?.displayName ?? project.name) + " · " + (mode.branch ?? "Shell") + (codex ? " · Codex" : "")
        var title = base
        var number = 2
        while terminals.contains(where: { $0.title == title }) {
          title = base + " \(number)"
          number += 1
        }
        let session = ProjectTerminalSession(title: title, directory: directory, command: command)
        terminals.append(session)
        activeTerminal = session
        recordWorkspaceTab(session.workspaceTabID)
    }
  }

  struct ProjectInternationalizationTab: Identifiable, Hashable {
    let id: String
    let name: String
    let rootPath: String
  }

  struct ProjectGitTab: Identifiable {
    let id: String
    let repositoryID: Int64
    let repositoryName: String
    let directoryPath: String
    let model: GitWorkspaceModel

    @MainActor init(repository: Repository, directory: URL, model: GitWorkspaceModel? = nil) {
      id = "git:\(repository.id)"
      repositoryID = repository.id
      repositoryName = repository.displayName
      directoryPath = directory.path
      self.model = model ?? GitWorkspaceModel()
    }

    static func == (lhs: ProjectGitTab, rhs: ProjectGitTab) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
  }

  // Shared by the terminal plus menu and each repository's quick-access row.
  enum ProjectWorkspaceShortcut: CaseIterable, Hashable {
    case git, shell, testCodex, masterCodex

    var title: String {
      switch self {
      case .git: return "Git 管理"
      case .shell: return "打开 Shell"
      case .testCodex: return "测试 · test → 拉取 → Codex"
      case .masterCodex: return "生产 · master → 拉取 → Codex"
      }
    }

    var symbol: String {
      switch self {
      case .git: return "point.3.connected.trianglepath.dotted"
      case .shell: return "terminal"
      case .testCodex: return "t.square.fill"
      case .masterCodex: return "m.square.fill"
      }
    }

    func isEnabled(repository: Repository, gitExecutable: String?) -> Bool {
      self == .shell || (repository.status == "SUCCESS" && gitExecutable != nil)
    }

    @MainActor func open(project: Project, repository: Repository, session: ProjectDetailSession,
                         gitTabs: inout [ProjectGitTab], gitExecutable: String?) throws -> String {
      guard isEnabled(repository: repository, gitExecutable: gitExecutable) else {
        throw PMError("需要有效的 Git 仓库及可用 Git")
      }
      if self == .git {
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        let id = "git:\(repository.id)"
        if let index = gitTabs.firstIndex(where: { $0.id == id }) {
          if gitTabs[index].directoryPath != directory.path {
            gitTabs[index].model.close()
            gitTabs[index] = ProjectGitTab(repository: repository, directory: directory)
          }
        } else {
          gitTabs.append(ProjectGitTab(repository: repository, directory: directory))
        }
        session.recordWorkspaceTab(id)
        return id
      }

      let mode: CLILaunchMode = self == .testCodex ? .test : self == .masterCodex ? .master : .current
      try session.openTerminal(project: project, repository: repository, mode: mode,
        codex: self != .shell, gitExecutable: gitExecutable)
      return session.activeTerminal?.workspaceTabID ?? "terminal-home"
    }
  }

  @MainActor struct TerminalPanel: View {
    private struct GitPageRevision: Equatable {
      let projectName: String
      let repository: Repository
      let gitExecutable: String
      let directoryPath: String
      let modelID: ObjectIdentifier
      let size: CGSize
    }

    @Environment(\.workspaceSize) private var workspaceSize
    @ObservedObject var tab: ProjectDetailSession
    let repositoryTools: RepositoryToolAvailability
    let project: Project?
    @Binding var internationalizationTabs: [ProjectInternationalizationTab]
    @Binding var selectedWorkspaceTabID: String
    @Binding var gitTabs: [ProjectGitTab]
    let projectID: Int64
    let store: ProjectStore?
    private var sessions: [ProjectTerminalSession] { tab.terminals }
    private var active: ProjectTerminalSession? { tab.activeTerminal }
    @State private var failure: String?

    var body: some View {
      VStack(spacing: 0) {
        HStack(spacing: 4) {
          if let project {
            Menu {
              Button("项目目录") { open(project, nil) }
              ForEach(project.repositories) { repository in
                Menu(repository.displayName) {
                  ForEach(ProjectWorkspaceShortcut.allCases, id: \.self) { shortcut in
                    Button(shortcut.title, systemImage: shortcut.symbol) {
                      openShortcut(shortcut, project: project, repository: repository)
                    }
                    .disabled(!shortcut.isEnabled(repository: repository, gitExecutable: repositoryTools.gitExecutable))
                  }
                }
              }
            } label: {
              Image(systemName: "plus")
                .font(.callout.weight(.regular))
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
            }
              .menuStyle(.borderlessButton)
              .fixedSize().help("新建终端或 Git 工作区").accessibilityLabel("新建终端或 Git 工作区")
          }
          if project != nil {
            WorkspaceActionDivider()
          }
          if !tab.workspaceTabOrder.isEmpty {
            GeometryReader { viewport in
            ScrollViewReader { reader in
              ScrollView(.horizontal) {
                HStack(spacing: 4) {
                  ForEach(tab.workspaceTabOrder, id: \.self) { id in
                    workspaceChip(id, viewportWidth: viewport.size.width).id(id)
                  }
                }
              }
              .coordinateSpace(name: "workspaceTabViewport")
              .scrollIndicators(.hidden)
              .task(id: selectedWorkspaceTabID) {
                let id = selectedWorkspaceTabID
                // Allow SwiftUI to insert the new chip before scrolling to it.
                await Task.yield()
                guard !Task.isCancelled, selectedWorkspaceTabID == id,
                      tab.workspaceTabOrder.contains(id) else { return }
                reader.scrollTo(id, anchor: id == tab.workspaceTabOrder.last ? .trailing : .center)
              }
            }
            }
          } else {
            Spacer(minLength: 0)
          }
        }
        .frame(height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(3)
        .background(Color.primary.opacity(0.025), in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WorkspaceDesign.compact)
        .background(.bar)
        if let failure { Text(failure).font(.callout).foregroundStyle(.orange) }
        ZStack {
          ForEach(gitTabs) { gitTab in
            if let project,
               let gitExecutable = repositoryTools.gitExecutable,
               let repository = project.repositories.first(where: { $0.id == gitTab.repositoryID }) {
              let selected = selectedWorkspaceTabID == gitTab.id
              let revision = GitPageRevision(projectName: project.name, repository: repository,
                gitExecutable: gitExecutable, directoryPath: gitTab.directoryPath,
                modelID: ObjectIdentifier(gitTab.model), size: workspaceSize)
              WorkspacePage(active: selected, revision: revision) {
                GitWorkspace(
                  projectName: project.name,
                  repository: repository,
                  directory: URL(fileURLWithPath: gitTab.directoryPath, isDirectory: true),
                  gitExecutable: gitExecutable,
                  isActive: selected,
                  model: gitTab.model
                )
                .environment(\.workspaceSize, workspaceSize)
                .id(ObjectIdentifier(gitTab.model))
              }
              .id(gitTab.id)
              .allowsHitTesting(selected)
              .accessibilityHidden(!selected)
            } else {
              WorkspaceEmptySection(
                title: "Git 仓库不可用",
                detail: "当前项目中已找不到对应仓库，或 Git 可执行文件不可用。",
                symbol: "point.3.connected.trianglepath.dotted"
              )
              .opacity(selectedWorkspaceTabID == gitTab.id ? 1 : 0)
              .allowsHitTesting(selectedWorkspaceTabID == gitTab.id)
              .accessibilityHidden(selectedWorkspaceTabID != gitTab.id)
            }
          }

          if !gitTabs.contains(where: { $0.id == selectedWorkspaceTabID }) {
            if let selectedI18nTab = internationalizationTabs.first(where: { $0.id == selectedWorkspaceTabID }) {
              if selectedI18nTab.rootPath.isEmpty {
                WorkspaceEmptySection(
                  title: "未找到项目本地目录",
                  detail: "当前仓库没有可用的本地目录路径。",
                  symbol: "globe"
                )
              } else {
                InternationalizationWorkspace(
                  projectID: projectID,
                  projectName: selectedI18nTab.name,
                  projectRoot: URL(fileURLWithPath: selectedI18nTab.rootPath, isDirectory: true),
                  store: store
                )
                .id(selectedI18nTab.id)
              }
            } else if let active, selectedWorkspaceTabID == terminalTabID(active) {
              TerminalHost(terminal: active.view)
                .background(SwiftUI.Color(red: 40.0 / 255, green: 44.0 / 255, blue: 52.0 / 255))
                .id(ObjectIdentifier(active))
            } else {
              VStack(spacing: 16) {
                Image(systemName: "terminal").font(.system(size: 32)).foregroundStyle(.secondary)
                Text("项目终端").font(.title3.weight(.semibold))
                Text("选择工作目录，或切换分支后启动 Codex")
                  .font(.callout).foregroundStyle(.secondary)
                if let project {
                  Button("打开项目 Shell") { open(project, nil) }.workspaceSecondaryAction()
                  ForEach(project.repositories) { repository in
                    VStack(spacing: 8) {
                      Text(repository.displayName).font(.callout.weight(.medium)).lineLimit(1)
                      HStack {
                        Button("测试 Codex") { open(project, repository, mode: .test, codex: true) }
                        Button("生产 Codex") { open(project, repository, mode: .master, codex: true) }
                      }.workspaceSecondaryAction().disabled(repository.status != "SUCCESS")
                    }
                  }
                }
              }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .onAppear {
        if selectedWorkspaceTabID == "terminal-home", let active {
          selectedWorkspaceTabID = terminalTabID(active)
        }
      }
    }

    @ViewBuilder private func workspaceChip(_ id: String, viewportWidth: CGFloat) -> some View {
      if let session = sessions.first(where: { $0.workspaceTabID == id }) {
        workspaceChip(id: id, viewportWidth: viewportWidth, title: session.exited ? session.title + "（已退出）" : session.title,
          symbol: "terminal", closeLabel: "关闭 " + session.title,
          select: { show(session) }, close: { close(session) })
      } else if let gitTab = gitTabs.first(where: { $0.id == id }) {
        workspaceChip(id: id, viewportWidth: viewportWidth, title: "Git · \(gitTab.repositoryName)",
          symbol: "point.3.connected.trianglepath.dotted",
          closeLabel: "关闭 \(gitTab.repositoryName) Git 标签") {
          gitTab.model.close()
          gitTabs.removeAll { $0.id == id }
          tab.removeWorkspaceTab(id)
          if selectedWorkspaceTabID == id {
            selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home"
          }
        }
      } else if let i18nTab = internationalizationTabs.first(where: { $0.id == id }) {
        workspaceChip(id: id, viewportWidth: viewportWidth, title: i18nTab.name, symbol: "globe",
          closeLabel: "关闭 \(i18nTab.name) 国际化标签") {
          internationalizationTabs.removeAll { $0.id == id }
          tab.removeWorkspaceTab(id)
          if selectedWorkspaceTabID == id {
            selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home"
          }
        }
      }
    }

    private func workspaceChip(id: String, viewportWidth: CGFloat, title: String, symbol: String,
                               closeLabel: String, select: (() -> Void)? = nil, close: @escaping () -> Void) -> some View {
      return HStack(spacing: 3) {
        Button { if let select { select() } else { selectedWorkspaceTabID = id } } label: {
          Label(title, systemImage: symbol)
            .font(.callout.weight(selectedWorkspaceTabID == id ? .semibold : .regular))
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedWorkspaceTabID == id ? .isSelected : [])
        Button(action: close) {
          Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
            .frame(width: 22, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(closeLabel)
      }
      .padding(.horizontal, 7)
      .frame(width: min(220, max(126, ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width) + 88)), height: 28)
      .modifier(WorkspaceChipEdgeStyle(
        selected: selectedWorkspaceTabID == id,
        first: project == nil && id == tab.workspaceTabOrder.first,
        last: id == tab.workspaceTabOrder.last,
        viewportWidth: viewportWidth))
      .contentShape(Rectangle())
      .contextMenu {
        Button("关闭") { close() }
        Button("关闭其他") { closeWorkspaceTabs(keeping: id) }
          .disabled(tab.workspaceTabOrder.count <= 1)
        Button("关闭全部") { closeWorkspaceTabs(keeping: nil) }
      }
      .workspaceTooltip(title)
    }

    private func closeWorkspaceTabs(keeping id: String?) {
      let closing = tab.workspaceTabOrder.filter { $0 != id }
      for target in closing {
        if let session = sessions.first(where: { $0.workspaceTabID == target }) {
          close(session)
        } else if let gitTab = gitTabs.first(where: { $0.id == target }) {
          gitTab.model.close()
          gitTabs.removeAll { $0.id == target }
          tab.removeWorkspaceTab(target)
        } else {
          internationalizationTabs.removeAll { $0.id == target }
          tab.removeWorkspaceTab(target)
        }
      }
      if let id {
        if let session = sessions.first(where: { $0.workspaceTabID == id }) {
          show(session)
        } else {
          selectedWorkspaceTabID = id
        }
      } else {
        selectedWorkspaceTabID = "terminal-home"
      }
    }

    private struct WorkspaceChipEdgeStyle: ViewModifier {
      let selected: Bool
      let first: Bool
      let last: Bool
      let viewportWidth: CGFloat
      @State private var touchesTrailingEdge = false

      func body(content: Content) -> some View {
        let trailing: CGFloat = last && touchesTrailingEdge ? 14 : 7
        let shape = UnevenRoundedRectangle(
          topLeadingRadius: first ? 14 : 7,
          bottomLeadingRadius: first ? 14 : 7,
          bottomTrailingRadius: trailing,
          topTrailingRadius: trailing)
        content
          .background(selected ? Color.accentColor.opacity(0.15) : Color.clear, in: shape)
          .workspaceTabHover(selected: selected, in: shape)
          .onGeometryChange(for: Bool.self) { geometry in
            last && abs(geometry.frame(in: .named("workspaceTabViewport")).maxX - viewportWidth) <= 1
          } action: { touchesTrailingEdge = $0 }
      }
    }

    private func terminalTabID(_ session: ProjectTerminalSession) -> String {
      session.workspaceTabID
    }
    private func show(_ session: ProjectTerminalSession?) {
      tab.activeTerminal = session
      selectedWorkspaceTabID = session.map(terminalTabID) ?? "terminal-home"
    }
    private func close(_ session: ProjectTerminalSession) {
      let id = terminalTabID(session)
      session.stop()
      tab.terminals.removeAll { $0 === session }
      tab.removeWorkspaceTab(id)
      if session === active { tab.activeTerminal = sessions.last }
      if selectedWorkspaceTabID == id {
        selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home"
      }
    }
    private func openShortcut(_ shortcut: ProjectWorkspaceShortcut, project: Project, repository: Repository) {
      do {
        selectedWorkspaceTabID = try shortcut.open(project: project, repository: repository,
          session: tab, gitTabs: &gitTabs, gitExecutable: repositoryTools.gitExecutable)
        failure = nil
      } catch {
        failure = error.localizedDescription
      }
    }

    private func open(_ project: Project, _ repository: Repository?, mode: CLILaunchMode = .current, codex: Bool = false) {
      do {
        try tab.openTerminal(project: project, repository: repository, mode: mode, codex: codex,
          gitExecutable: repositoryTools.gitExecutable)
        if let active { selectedWorkspaceTabID = terminalTabID(active) }
        failure = nil
      } catch { failure = error.localizedDescription }
    }
  }
#endif
