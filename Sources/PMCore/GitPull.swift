import Foundation

/// 按仓库及分支保存拉取状态，同一仓库同时只允许一个分支操作。
public struct GitPullProgress: Sendable {
  public enum Status: Sendable { case idle, running, success, failure }
  /// 各仓库分支的独立状态，切换界面后仍可读取结果。
  private var statuses: [Int64: [CLILaunchMode: Status]] = [:]

  public init() {}

  public func status(repositoryID: Int64, mode: CLILaunchMode) -> Status {
    statuses[repositoryID]?[mode] ?? .idle
  }

  public func isRunning(repositoryID: Int64) -> Bool {
    statuses[repositoryID]?.values.contains(.running) == true
  }

  @discardableResult public mutating func begin(repositoryID: Int64, mode: CLILaunchMode) -> Bool {
    guard mode.branch != nil, !isRunning(repositoryID: repositoryID) else { return false }
    statuses[repositoryID, default: [:]][mode] = .running
    return true
  }

  public mutating func finish(repositoryID: Int64, mode: CLILaunchMode, succeeded: Bool) {
    guard status(repositoryID: repositoryID, mode: mode) == .running else { return }
    statuses[repositoryID, default: [:]][mode] = succeeded ? .success : .failure
  }
}

/// 后台切换并拉取分支，不启动 Shell、终端或 CLI。
public enum GitPull {
  public static func run(project: Project, repository: Repository, mode: CLILaunchMode,
                         executable: String) throws {
    guard let branch = mode.branch, repository.status == "SUCCESS" else {
      throw PMError("请选择有效仓库及测试或生产分支")
    }
    let directory = try CLILaunchPlan.directory(project: project, repository: repository)
    func git(_ arguments: [String]) throws -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.currentDirectoryURL = directory
      process.arguments = ["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=30"] + arguments
      var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
      environment["GIT_TERMINAL_PROMPT"] = "0"
      environment["GCM_INTERACTIVE"] = "never"
      environment["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=15"
      process.environment = environment
      process.standardInput = FileHandle.nullDevice
      let output = Pipe()
      process.standardOutput = output
      process.standardError = output
      try process.run()
      output.fileHandleForWriting.closeFile()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      guard process.terminationStatus == 0 else {
        // Git output may contain remote credentials; report an actionable local message.
        throw PMError("Git \(arguments.first ?? "") 失败（退出码 \(process.terminationStatus)）。请检查分支、未提交修改、网络和 Git 凭据；后续步骤已停止。")
      }
      return text
    }
    guard try git(["rev-parse", "--is-inside-work-tree"]) == "true",
      try git(["rev-parse", "--show-prefix"]).isEmpty else {
      throw PMError("本地目录不是 Git 工作区根目录")
    }
    _ = try git(["checkout", branch, "--"])
    guard try git(["branch", "--show-current"]) == branch else {
      throw PMError("分支切换未成功，已停止拉取")
    }
    _ = try git(["pull", "--ff-only"])
  }
}
