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

  extension AppModel {
    func openCLI(_ project: Project, repository: Repository? = nil, mode: CLILaunchMode = .current) {
      do {
        if mode.branch != nil && repository?.status != "SUCCESS" { throw PMError("切换分支需要有效的 Git 仓库") }
        let directory = try CLILaunchPlan.directory(project: project, repository: repository)
        let terminal = TerminalClient(rawValue: terminalClient) ?? .terminal
        let client = CLIClient(rawValue: cliClient) ?? .shell
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleID) != nil else {
          throw PMError("未安装 \(terminal.title)，请在系统设置中选择已安装的终端")
        }
        let command = try CLILaunchPlan.command(directory: directory, client: client, customCommand: customCLICommand, mode: mode)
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

    private var showsBranchButtons: Bool {
      if repositoryOnly { return true }
      return repository != nil
    }

    private var canOpenDirectory: Bool {
      // A scan publishes a committed project snapshot on completion. Keep
      // valid shortcuts usable while refreshing; openCLI revalidates the path.
      if repositoryOnly && repository == nil { return false }
      do {
        _ = try CLILaunchPlan.directory(project: project, repository: repository)
        return true
      } catch {
        return false
      }
    }

    private var repositoryTitle: String {
      if let repository { return repository.type.title }
      return "项目根目录"
    }

    var body: some View {
      let canOpen = canOpenDirectory
      let canSwitchBranch: Bool = canOpen && repository?.status == "SUCCESS"
      return HStack(spacing: 4) {
        actionButton(mode: .current, enabled: canOpen)
        if showsBranchButtons {
          actionButton(mode: .test, enabled: canSwitchBranch)
          actionButton(mode: .master, enabled: canSwitchBranch)
        }
      }
      .fixedSize()
    }

    private func actionButton(mode: CLILaunchMode, enabled: Bool) -> some View {
      let symbol: String = iconName(for: mode)
      let title: String = mode.title + " · " + repositoryTitle
      return Button(action: {
        m.openCLI(project, repository: repository, mode: mode)
      }, label: {
        Image(systemName: symbol)
          .workspaceIconGlyph()
          .workspaceProjectActionHighlight()
      })
      .workspaceIconAction()
      .disabled(!enabled)
      .workspaceTooltip(title)
      .accessibilityLabel(Text(title))
    }

    private func iconName(for mode: CLILaunchMode) -> String {
      switch mode {
      case .current: return "terminal"
      case .test: return "t.square"
      case .master: return "m.square"
      }
    }
  }
#endif
