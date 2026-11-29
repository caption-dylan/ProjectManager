import Foundation

public enum TerminalClient: String, CaseIterable, Sendable {
  case terminal = "TERMINAL", iterm = "ITERM2", ghostty = "GHOSTTY"
  public var title: String {
    switch self {
    case .terminal: return "系统终端 Terminal"
    case .iterm: return "iTerm2"
    case .ghostty: return "Ghostty"
    }
  }
  public var bundleID: String {
    switch self {
    case .terminal: return "com.apple.Terminal"
    case .iterm: return "com.googlecode.iterm2"
    case .ghostty: return "com.mitchellh.ghostty"
    }
  }
}

public enum CLIClient: String, CaseIterable, Sendable {
  case shell = "SHELL", codex = "CODEX", claude = "CLAUDE", gemini = "GEMINI", custom = "CUSTOM"
  public var title: String {
    switch self {
    case .shell: return "普通 Shell（仅打开终端）"
    case .codex: return "Codex CLI"
    case .claude: return "Claude Code"
    case .gemini: return "Gemini CLI"
    case .custom: return "自定义 CLI 命令"
    }
  }
}

public enum CLILaunchMode: String, CaseIterable, Sendable {
  case current, test, master
  public var branch: String? { self == .current ? nil : rawValue }
  public var title: String {
    switch self {
    case .current: return "进入当前位置"
    case .test: return "切换 test 并拉取后进入 CLI"
    case .master: return "切换 master 并拉取后进入 CLI"
    }
  }
}

public enum RepositoryShortcut: String, CaseIterable, Identifiable, Sendable {
  case terminal, test, master, sourceTree, idea
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .terminal: return "进入当前位置"
    case .test: return "切换 test 并拉取后进入 CLI"
    case .master: return "切换 master 并拉取后进入 CLI"
    case .sourceTree: return "打开 Sourcetree"
    case .idea: return "打开 IntelliJ IDEA"
    }
  }
  public var symbol: String {
    switch self {
    case .terminal: return "terminal"
    case .test: return "t.square"
    case .master: return "m.square"
    case .sourceTree: return "point.topleft.down.to.point.bottomright.curvepath"
    case .idea: return "chevron.left.forwardslash.chevron.right"
    }
  }
}

public struct RepositoryToolAvailability: Equatable, Sendable {
  public var gitExecutable: String?
  public var sourceTree: Bool
  public var idea: Bool
  public init(gitExecutable: String? = nil, sourceTree: Bool = false, idea: Bool = false) {
    self.gitExecutable = gitExecutable
    self.sourceTree = sourceTree
    self.idea = idea
  }
  public func shortcuts(isRepository: Bool) -> [RepositoryShortcut] {
    RepositoryShortcut.allCases.filter {
      switch $0 {
      case .terminal: return true
      case .test, .master: return isRepository && gitExecutable != nil
      case .sourceTree: return isRepository && sourceTree
      case .idea: return isRepository && idea
      }
    }
  }
}

/// Filesystem checks are performed once per dashboard refresh, never during card layout.
public struct ProjectDirectoryAvailability: Equatable, Sendable {
  public let root: Bool
  public let repositoryIDs: Set<Int64>

  public static func inspect(_ project: Project) -> Self {
    Self(root: (try? CLILaunchPlan.directory(project: project)) != nil,
         repositoryIDs: Set(project.repositories.filter {
           (try? CLILaunchPlan.directory(project: project, repository: $0)) != nil
         }.map(\.id)))
  }
}

public enum CLILaunchPlan {
  // All terminal clients reuse the front window and create a new tab when one exists.
  // If the terminal has no windows, the AppleScript creates the first window.
  // Commands are passed as argv to osascript rather than interpolated into script source.
  public static func appleScript(for terminal: TerminalClient) -> String {
    switch terminal {
    case .terminal:
      return #"""
        on run argv
          set commandText to item 1 of argv
          tell application id "com.apple.Terminal"
            activate
            if (count of windows) is 0 then
              do script commandText
            else
              do script commandText in front window
            end if
          end tell
        end run
        """#
    case .iterm:
      return #"""
        on run argv
          set commandText to item 1 of argv
          tell application id "com.googlecode.iterm2"
            activate
            if (count of windows) is 0 then
              set newWindow to (create window with default profile)
              tell current session of newWindow
                write text commandText
              end tell
            else
              tell front window
                set newTab to (create tab with default profile)
              end tell
              tell current session of newTab
                write text commandText
              end tell
            end if
          end tell
        end run
        """#
    case .ghostty:
      return #"""
        on run argv
          set commandText to item 1 of argv
          tell application id "com.mitchellh.ghostty"
            activate
            if (count of windows) > 0 then
              set newTab to new tab in front window
            else
              set newWindow to new window
              set newTab to selected tab of newWindow
            end if
            set targetTerminal to focused terminal of newTab
            input text commandText to targetTerminal
            send key "enter" to targetTerminal
          end tell
        end run
        """#
    }
  }

  // Never use the display name or the current root to guess an old project's location.
  public static func directory(project: Project, repository: Repository? = nil) throws -> URL {
    if let repository, !repository.manualPath.isEmpty {
      guard project.repositories.contains(where: { $0.id == repository.id && $0.manualPath == repository.manualPath }),
        repository.status == "SUCCESS", ProjectPaths.manualRepositoryStatus(repository.manualPath) == "SUCCESS"
      else { throw PMError("手动绑定的 Git 目录无效或已不存在，请重新绑定") }
      return URL(fileURLWithPath: repository.manualPath, isDirectory: true)
    }
    guard !project.root.isEmpty, !project.relativePath.isEmpty,
      ["PRESENT", "CONFLICT"].contains(project.state)
    else { throw PMError("项目尚未关联有效本地目录，请先扫描或拉取代码") }
    let root = URL(fileURLWithPath: project.root, isDirectory: true)
    let relative: String
    if let repository {
      guard project.repositories.contains(where: { $0.id == repository.id && $0.path == repository.path && $0.manualPath.isEmpty }),
        ["SUCCESS", "NOT_GIT"].contains(repository.status),
        repository.path.hasPrefix(project.relativePath + "/"),
        repository.path.split(separator: "/").count == project.relativePath.split(separator: "/").count + 1
      else { throw PMError("仓库尚未关联、目录缺失或存在冲突，请先修正仓库配置") }
      relative = repository.path
    } else { relative = project.relativePath }
    let url = try ProjectPaths.inside(root: root, relative: relative)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue
    else { throw PMError("本地目录已不存在，请刷新项目") }
    guard !url.path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw PMError("目录名称包含无法安全传递的控制字符") }
    return url
  }
  // Quote paths for the default macOS zsh / POSIX-compatible shell; no interpolation of imported commands.
  public static func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
  public static func command(directory: URL, client: CLIClient, customCommand: String = "", mode: CLILaunchMode = .current, gitExecutable: String? = nil) throws -> String {
    let path = directory.path
    guard directory.isFileURL, path.hasPrefix("/"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw PMError("CLI 工作目录无效") }
    var cd = "cd -- " + shellQuote(path)
    if mode == .current { return cd }
    if let branch = mode.branch {
      // Verify the exact working tree root; never switch an ancestor repository by accident.
      // && is intentional: do not pull or launch the CLI when checkout fails.
      let git = gitExecutable.map(shellQuote) ?? "git"
      cd += " && test \"$(" + git + " rev-parse --is-inside-work-tree)\" = true"
      cd += " && test -z \"$(" + git + " rev-parse --show-prefix)\""
      cd += " && " + git + " checkout " + shellQuote(branch) + " --"
      cd += " && test \"$(" + git + " branch --show-current)\" = " + shellQuote(branch) + " && " + git + " pull"
    }
    let command: String
    switch client {
    case .shell: return cd
    case .codex: command = "codex"
    case .claude: command = "claude"
    case .gemini: command = "gemini"
    case .custom:
      command = customCommand.trimmingCharacters(in: .whitespaces)
      guard !command.isEmpty, !command.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      else { throw PMError("请在设置中填写单行自定义 CLI 命令") }
    }
    // Evaluate only the explicitly user-authored command, and only after cd succeeds.
    return cd + " && eval " + shellQuote(command)
  }
}
