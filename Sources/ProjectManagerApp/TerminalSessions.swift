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
      view.processDelegate = self
      let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
      let args = command.map { ["-l", "-c", $0 + "\nexec " + CLILaunchPlan.shellQuote(shell) + " -l"] } ?? ["-l"]
      view.startProcess(executable: shell, args: args, currentDirectory: directory.path)
      exited = !view.process.running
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
    func makeNSView(context: Context) -> LocalProcessTerminalView { terminal }
    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {}
  }

  @MainActor private struct TerminalChip: View {
    @ObservedObject var session: ProjectTerminalSession
    let selected: Bool
    let select: () -> Void
    let close: () -> Void
    var body: some View {
      HStack(spacing: 4) {
        Button(session.exited ? session.title + "（已退出）" : session.title, action: select).lineLimit(1)
        Button(action: close) { Image(systemName: "xmark") }.accessibilityLabel("关闭 " + session.title)
      }
      .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 4)
      .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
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
        return id
      }

      let mode: CLILaunchMode = self == .testCodex ? .test : self == .masterCodex ? .master : .current
      try session.openTerminal(project: project, repository: repository, mode: mode,
        codex: self != .shell, gitExecutable: gitExecutable)
      return session.activeTerminal?.workspaceTabID ?? "terminal-home"
    }
  }

  @MainActor struct TerminalPanel: View {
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
        HStack {
          ScrollView(.horizontal) {
            HStack(spacing: 4) {
              ForEach(sessions, id: \.self) { session in
                TerminalChip(session: session, selected: selectedWorkspaceTabID == terminalTabID(session),
                  select: { show(session) }, close: { close(session) })
              }
              ForEach(gitTabs) { gitTab in
                HStack(spacing: 3) {
                  Button {
                    selectedWorkspaceTabID = gitTab.id
                  } label: {
                    Label("Git · \(gitTab.repositoryName)", systemImage: "point.3.connected.trianglepath.dotted")
                      .lineLimit(1)
                  }
                  .buttonStyle(.plain)
                  Button {
                    gitTab.model.close()
                    gitTabs.removeAll { $0.id == gitTab.id }
                    if selectedWorkspaceTabID == gitTab.id {
                      selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home"
                    }
                  } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel("关闭 \(gitTab.repositoryName) Git 标签")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(selectedWorkspaceTabID == gitTab.id ? Color.accentColor.opacity(0.18) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
              }
              ForEach(internationalizationTabs) { i18nTab in
                HStack(spacing: 3) {
                  Button {
                    selectedWorkspaceTabID = i18nTab.id
                  } label: {
                    Label(i18nTab.name, systemImage: "globe")
                      .lineLimit(1)
                  }
                  .buttonStyle(.plain)
                  Button {
                    internationalizationTabs.removeAll { $0.id == i18nTab.id }
                    if selectedWorkspaceTabID == i18nTab.id {
                      selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home"
                    }
                  } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel("关闭 \(i18nTab.name) 国际化标签")
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(selectedWorkspaceTabID == i18nTab.id ? Color.accentColor.opacity(0.18) : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
              }
            }
          }.scrollIndicators(.hidden)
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
            } label: { Image(systemName: "plus") }
              .fixedSize().help("新建终端或 Git 工作区").accessibilityLabel("新建终端或 Git 工作区")
          }
        }.padding(WorkspaceDesign.compact)
        if let failure { Text(failure).font(.callout).foregroundStyle(.orange) }
        ZStack {
          ForEach(gitTabs) { gitTab in
            if let project,
               let gitExecutable = repositoryTools.gitExecutable,
               let repository = project.repositories.first(where: { $0.id == gitTab.repositoryID }) {
              GitWorkspace(
                projectName: project.name,
                repository: repository,
                directory: URL(fileURLWithPath: gitTab.directoryPath, isDirectory: true),
                gitExecutable: gitExecutable,
                isActive: selectedWorkspaceTabID == gitTab.id,
                model: gitTab.model
              )
              .id(gitTab.id)
              .opacity(selectedWorkspaceTabID == gitTab.id ? 1 : 0)
              .allowsHitTesting(selectedWorkspaceTabID == gitTab.id)
              .accessibilityHidden(selectedWorkspaceTabID != gitTab.id)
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
              TerminalHost(terminal: active.view).id(ObjectIdentifier(active))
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

    private func terminalTabID(_ session: ProjectTerminalSession) -> String {
      session.workspaceTabID
    }
    private func show(_ session: ProjectTerminalSession?) {
      tab.activeTerminal = session
      selectedWorkspaceTabID = session.map(terminalTabID) ?? "terminal-home"
    }
    private func close(_ session: ProjectTerminalSession) {
      session.stop()
      tab.terminals.removeAll { $0 === session }
      if session === active { show(sessions.last) }
      else if selectedWorkspaceTabID == terminalTabID(session) { selectedWorkspaceTabID = active.map(terminalTabID) ?? "terminal-home" }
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
