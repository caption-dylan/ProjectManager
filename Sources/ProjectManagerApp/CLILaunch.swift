#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import PMCore

  enum TerminalLauncher {
    static func open(terminal: TerminalClient, command: String) throws {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }
      let scriptURL = dir.appendingPathComponent("launch.applescript")
      try CLILaunchPlan.appleScript(for: terminal).write(to: scriptURL, atomically: true, encoding: .utf8)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      p.arguments = [scriptURL.path, command]
      p.standardInput = FileHandle.nullDevice
      p.standardOutput = FileHandle.nullDevice
      let err = Pipe()
      p.standardError = err
      try p.run()
      let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      p.waitUntilExit()
      guard p.terminationStatus == 0 else {
        if message.contains("-1743") || message.localizedCaseInsensitiveContains("not authorized") {
          throw PMError("未授予终端自动化权限，请在系统设置 → 隐私与安全性 → 自动化中允许 ProjectManager 控制所选终端")
        }
        if terminal == .ghostty && (message.contains("-1708") || message.localizedCaseInsensitiveContains("can't continue")) {
          throw PMError("Ghostty AppleScript 不可用，请升级至 Ghostty 1.3.0 或更高版本，并确认已启用 AppleScript")
        }
        throw PMError("无法在当前终端窗口打开新标签，请检查终端版本及自动化权限")
      }
    }
  }

  enum RepositoryToolProbe {
    // Finder-launched apps may not inherit Homebrew's shell PATH. Probe
    // executable candidates once per activation, not from each card's body.
    nonisolated static func gitExecutable() -> String? {
      let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
        .split(separator: ":").map(String.init)
        + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
      for directory in paths where directory.hasPrefix("/") {
        let path = URL(fileURLWithPath: directory).appendingPathComponent("git").path
        guard FileManager.default.isExecutableFile(atPath: path) else { continue }
        // Apple's /usr/bin/git is a shim and may prompt to install CLT.
        if path == "/usr/bin/git", ProcessInfo.processInfo.environment["DEVELOPER_DIR"] == nil,
           !succeeds("/usr/bin/xcode-select", ["-p"]) { continue }
        if succeeds(path, ["--version"]) { return path }
      }
      return nil
    }
    nonisolated private static func succeeds(_ path: String, _ args: [String]) -> Bool {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = args
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do { try process.run(); process.waitUntilExit(); return process.terminationStatus == 0 }
      catch { return false }
    }
    @MainActor static func application(_ shortcut: RepositoryShortcut) -> URL? {
      let ids: [String]
      switch shortcut {
      case .sourceTree: ids = ["com.torusknot.SourceTreeNotMAS", "com.torusknot.SourceTree"]
      case .idea: ids = ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]
      default: return nil
      }
      return ids.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }
  }

  extension AppModel {
    func openRepositoryTool(_ shortcut: RepositoryShortcut, project: Project, repository: Repository) {
      do {
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        guard let app = RepositoryToolProbe.application(shortcut) else {
          throw PMError("未安装所选应用，请重新刷新工具状态")
        }
        // Equivalent to open -a <application> <directory>; Launch Services
        // handles custom install paths, Toolbox and spaces without shell quoting.
        NSWorkspace.shared.open([directory], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { application, failure in
          if failure != nil || application == nil {
            Task { @MainActor in self.error = "无法打开所选应用，请检查安装状态及目录权限" }
          }
        }
      } catch { self.error = error.localizedDescription }
    }
    func openCLI(_ project: Project, repository: Repository? = nil, mode: CLILaunchMode = .current) {
      do {
        if mode.branch != nil {
          guard repository?.status == "SUCCESS" else { throw PMError("切换分支需要有效的 Git 仓库") }
          guard let git = repositoryTools.gitExecutable, FileManager.default.isExecutableFile(atPath: git) else { throw PMError("未找到可用 Git，请安装后重新激活应用") }
        }
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        let terminal = TerminalClient(rawValue: terminalClient) ?? .terminal
        let client = CLIClient(rawValue: cliClient) ?? .shell
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleID) != nil else {
          throw PMError("未安装 \(terminal.title)，请在系统设置中选择已安装的终端")
        }
        let command = try CLILaunchPlan.command(directory: directory, client: client, customCommand: customCLICommand, mode: mode, gitExecutable: repositoryTools.gitExecutable)
        Task {
          do { try await Task.detached { try TerminalLauncher.open(terminal: terminal, command: command) }.value }
          catch { self.error = error.localizedDescription }
        }
      } catch { self.error = error.localizedDescription }
    }
  }

  @MainActor struct CustomCLICommandField: View {
    @EnvironmentObject var m: AppModel
    @State private var command = ""
    var body: some View {
      HStack {
        TextField("例如 aider --model sonnet", text: $command)
          .textFieldStyle(.roundedBorder)
          .onSubmit { m.update("custom_cli_command", command) }
        Button("保存") { m.update("custom_cli_command", command) }
          .workspacePrimaryAction()
          .disabled(command == m.customCLICommand)
      }.onAppear { command = m.customCLICommand }
      Text("自定义命令仅由你在此设置，点击 T/M 并成功拉取后会在终端执行；不会从项目导入文本中读取命令。").font(.caption).foregroundStyle(.secondary)
    }
  }

  @MainActor struct CLIOpenButton: View {
    @EnvironmentObject var m: AppModel
    let project: Project
    var repository: Repository? = nil
    var repositoryOnly = false
    // Dashboard supplies a background-validated snapshot; action handlers still
    // validate the real filesystem immediately before opening anything.
    var directoryAvailable: Bool? = nil

    private var canOpenDirectory: Bool {
      if repositoryOnly && repository == nil { return false }
      if let directoryAvailable { return directoryAvailable }
      return (try? CLILaunchPlan.directory(project: project, repository: repository)) != nil
    }

    var body: some View {
      RepositoryShortcutControl(m: m, project: project, repository: repository,
        tools: m.repositoryTools, available: canOpenDirectory)
    }
  }

  @MainActor struct RepositoryShortcutControl: View {
    let m: AppModel
    let project: Project
    var repository: Repository? = nil
    let tools: RepositoryToolAvailability
    let available: Bool
    var directPull = false
    var body: some View {
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
      if directPull, let repository {
        RepositoryPullControl(state: m.repositoryPulls, project: project, repository: repository,
          gitExecutable: tools.gitExecutable, available: available)
      }
      RepositoryShortcutStrip(
        shortcuts: tools.shortcuts(isRepository: repository != nil),
        context: repository?.displayName ?? "项目根目录",
        canOpen: available,
        canSwitch: available && repository?.status == "SUCCESS"
      ) { shortcut in
        switch shortcut {
        case .terminal: m.openCLI(project, repository: repository)
        case .test: m.openCLI(project, repository: repository, mode: .test)
        case .master: m.openCLI(project, repository: repository, mode: .master)
        case .sourceTree, .idea:
          if let repository { m.openRepositoryTool(shortcut, project: project, repository: repository) }
        }
      }
      }
    }
  }

  @MainActor final class RepositoryPullState: ObservableObject {
    @Published private(set) var progress = GitPullProgress()

    func pull(project: Project, repository: Repository, mode: CLILaunchMode, gitExecutable: String) {
      guard progress.begin(repositoryID: repository.id, mode: mode) else { return }
      Task {
        do {
          try await Task.detached(priority: .userInitiated) {
            try GitPull.run(project: project, repository: repository, mode: mode, executable: gitExecutable)
          }.value
          progress.finish(repositoryID: repository.id, mode: mode, succeeded: true)
        } catch {
          progress.finish(repositoryID: repository.id, mode: mode, succeeded: false)
        }
      }
    }
  }

  @MainActor struct RepositoryPullControl: View {
    @ObservedObject var state: RepositoryPullState
    let project: Project
    let repository: Repository
    let gitExecutable: String?
    let available: Bool
    var inspectorMatrix = false
    var body: some View {
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        if inspectorMatrix {
          Color.clear.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
          Color.clear.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
        }
        pullButton(.test)
        pullButton(.master)
        if inspectorMatrix {
          Color.clear.frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
        }
      }
    }
    private func pullButton(_ mode: CLILaunchMode) -> some View {
      let title = "直接拉取 " + mode.rawValue + " · " + repository.displayName
      let status = state.progress.status(repositoryID: repository.id, mode: mode)
      let symbol = status == .success ? "checkmark.circle.fill" : status == .failure ? "xmark.circle.fill" : "arrow.down.to.line"
      let statusText = status == .success ? "拉取成功" : status == .failure ? "拉取失败" : status == .running ? "正在拉取" : "待拉取"
      return Button {
        guard let gitExecutable else { return }
        state.pull(project: project, repository: repository, mode: mode, gitExecutable: gitExecutable)
      } label: {
        Group {
          if status == .running {
            Color.clear.frame(width: WorkspaceDesign.iconSize, height: WorkspaceDesign.iconSize)
          } else {
            Image(systemName: symbol)
              .foregroundStyle(status == .success ? Color.green : status == .failure ? Color.red : Color.primary)
          }
        }
        .workspaceIconGlyph()
        .overlay(alignment: .bottomTrailing) {
          Text(mode == .test ? "T" : "M").font(.system(size: 8, weight: .bold))
            .padding(1).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 2))
            .offset(x: 5, y: 3)
        }
      }.workspaceIconAction()
        .disabled(!available || repository.status != "SUCCESS" || gitExecutable == nil || state.progress.isRunning(repositoryID: repository.id))
        .overlay {
          if status == .running {
            RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
              .fill(Color.accentColor.opacity(0.16))
              .overlay {
                ProgressView().controlSize(.regular).tint(Color.accentColor)
              }
              .allowsHitTesting(false).accessibilityHidden(true)
          }
        }
        .workspaceTooltip(title + " · " + statusText)
        .accessibilityLabel(title).accessibilityValue(statusText)
    }
  }

  @MainActor struct RepositoryShortcutStrip: View {
    let shortcuts: [RepositoryShortcut]
    let context: String
    var canOpen = true
    var canSwitch = true
    var selected: Set<RepositoryShortcut> = []
    let action: (RepositoryShortcut) -> Void
    @State private var feedback = 0

    private var terminalActions: [RepositoryShortcut] {
      shortcuts.filter { $0 == .terminal || $0 == .test || $0 == .master }
    }
    private var applicationActions: [RepositoryShortcut] {
      shortcuts.filter { $0 == .sourceTree || $0 == .idea }
    }

    var body: some View {
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        ForEach(terminalActions) { shortcut in shortcutButton(shortcut) }
        if !terminalActions.isEmpty && !applicationActions.isEmpty {
          WorkspaceActionDivider()
        }
        ForEach(applicationActions) { shortcut in shortcutButton(shortcut) }
      }
      .fixedSize(horizontal: true, vertical: false)
      .sensoryFeedback(.selection, trigger: feedback)
    }

    private func shortcutButton(_ shortcut: RepositoryShortcut) -> some View {
      let title = shortcut.title + " · " + context
      return Button {
        feedback += 1
        action(shortcut)
      } label: {
        Image(systemName: shortcut.symbol)
          .workspaceIconGlyph()
      }
      .buttonStyle(WorkspaceActionStyle(kind: .icon, selected: selected.contains(shortcut)))
      .disabled(!canOpen || ((shortcut == .test || shortcut == .master) && !canSwitch))
      .workspaceTooltip(title)
      .accessibilityLabel(Text(title))
      .accessibilityValue(Text(selected.contains(shortcut) ? "已选中" : "未选中"))
      .accessibilityAddTraits(selected.contains(shortcut) ? .isSelected : [])
    }
  }

  @MainActor private struct RepositoryShortcutPreview: View {
    @State var selected: Set<RepositoryShortcut> = []
    var multiple = false
    var body: some View {
      VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
        Text("AccGn").font(.caption.weight(.semibold))
        Divider()
        ForEach(multiple ? RepoType.allCases : [.api]) { type in
          ViewThatFits(in: .horizontal) {
            HStack(spacing: WorkspaceDesign.row) {
              Text(type.title).font(.subheadline).foregroundStyle(.secondary)
              Spacer(minLength: 0)
              strip
            }
            VStack(alignment: .leading, spacing: WorkspaceDesign.compact) {
              Text(type.title).font(.subheadline).foregroundStyle(.secondary)
              ScrollView(.horizontal) { strip }.scrollIndicators(.hidden)
            }
          }
        }
      }
      .padding(WorkspaceDesign.group)
      .frame(width: 360)
      .workspaceProjectHoverSurface(padding: 0, archived: false)
      .padding(WorkspaceDesign.group)
    }
    private var strip: some View {
      HStack(spacing: WorkspaceDesign.shortcutHitSpacing) {
        WorkspaceIconButton(symbol: "hammer", title: "构建") {}
        WorkspaceIconButton(symbol: "doc.text", title: "构建日志") {}
        WorkspaceActionDivider()
        RepositoryShortcutStrip(shortcuts: RepositoryShortcut.allCases, context: "预览", selected: selected) {
          if selected.contains($0) { selected.remove($0) } else { selected.insert($0) }
        }
      }.fixedSize(horizontal: true, vertical: false)
    }
  }

  #Preview("默认") { RepositoryShortcutPreview() }
  #Preview("部分选中") { RepositoryShortcutPreview(selected: [.test, .idea]) }
  #Preview("深色") { RepositoryShortcutPreview().preferredColorScheme(.dark) }
  #Preview("浅色") { RepositoryShortcutPreview().preferredColorScheme(.light) }
  #Preview("最大字号") { RepositoryShortcutPreview(multiple: true).environment(\.dynamicTypeSize, .accessibility5) }
  #Preview("多行多列") {
    HStack { RepositoryShortcutPreview(multiple: true); RepositoryShortcutPreview(multiple: true) }
  }
#endif
