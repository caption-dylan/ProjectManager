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

    init(title: String, directory: URL) {
      self.title = title
      super.init()
      view.processDelegate = self
      let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
      view.startProcess(executable: shell, args: ["-l"], currentDirectory: directory.path)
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

  @MainActor struct TerminalPanel: View {
    let tab: ProjectDetailSession
    let project: Project?
    @State private var sessions: [ProjectTerminalSession]
    @State private var active: ProjectTerminalSession?
    @State private var failure: String?

    init(tab: ProjectDetailSession, project: Project?) {
      self.tab = tab
      self.project = project
      _sessions = State(initialValue: tab.terminals)
      _active = State(initialValue: tab.activeTerminal)
    }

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
                Button(repository.displayName) { open(project, repository) }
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
          Text("点 + 新建终端").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
    }

    private func show(_ session: ProjectTerminalSession?) {
      active = session
      tab.activeTerminal = session
    }
    private func close(_ session: ProjectTerminalSession) {
      session.stop()
      sessions.removeAll { $0 === session }
      tab.terminals = sessions
      if session === active { show(sessions.last) }
    }
    private func open(_ project: Project, _ repository: Repository?) {
      do {
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        let base = project.name + " · " + (repository?.displayName ?? "Shell")
        var title = base
        var number = 2
        while sessions.contains(where: { $0.title == title }) {
          title = base + " \(number)"
          number += 1
        }
        let session = ProjectTerminalSession(title: title, directory: directory)
        sessions.append(session)
        tab.terminals = sessions
        show(session)
        failure = nil
      } catch { failure = error.localizedDescription }
    }
  }
#endif
