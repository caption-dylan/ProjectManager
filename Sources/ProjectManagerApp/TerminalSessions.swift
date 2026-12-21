#if os(macOS)
  import AppKit
  import Darwin
  import PMCore
  import SwiftTerm
  import SwiftUI

  @MainActor final class ProjectTerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    let title: String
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

  @MainActor struct TerminalPanel: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var tab: ProjectDetailSession
    let project: Project?
    private var sessions: [ProjectTerminalSession] { tab.terminals }
    private var active: ProjectTerminalSession? { tab.activeTerminal }
    @State private var failure: String?

    var body: some View {
      VStack(spacing: 0) {
        HStack {
          ScrollView(.horizontal) {
            HStack(spacing: 4) {
              ForEach(sessions, id: \.self) { session in
                TerminalChip(session: session, selected: session === active,
                  select: { show(session) }, close: { close(session) })
              }
            }
          }.scrollIndicators(.hidden)
          if let project {
            Menu {
              Button("项目目录") { open(project, nil) }
              ForEach(project.repositories) { repository in
                Menu(repository.displayName) {
                  Button("打开 Shell") { open(project, repository) }
                  Button("测试 · test → 拉取 → Codex") { open(project, repository, mode: .test, codex: true) }
                    .disabled(repository.status != "SUCCESS")
                  Button("生产 · master → 拉取 → Codex") { open(project, repository, mode: .master, codex: true) }
                    .disabled(repository.status != "SUCCESS")
                }
              }
            } label: { Image(systemName: "plus") }
              .fixedSize().help("新建终端").accessibilityLabel("新建终端")
          }
        }.padding(WorkspaceDesign.compact)
        if let failure { Text(failure).font(.callout).foregroundStyle(.orange) }
        // Only the selected terminal is mounted; the others keep running off screen.
        if let active {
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

    private func show(_ session: ProjectTerminalSession?) {
      tab.activeTerminal = session
    }
    private func close(_ session: ProjectTerminalSession) {
      session.stop()
      tab.terminals.removeAll { $0 === session }
      if session === active { show(sessions.last) }
    }
    private func open(_ project: Project, _ repository: Repository?, mode: CLILaunchMode = .current, codex: Bool = false) {
      do {
        try tab.openTerminal(project: project, repository: repository, mode: mode, codex: codex,
          gitExecutable: m.repositoryTools.gitExecutable)
        failure = nil
      } catch { failure = error.localizedDescription }
    }
  }
#endif
