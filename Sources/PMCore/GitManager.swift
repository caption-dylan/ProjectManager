import Foundation

public struct GitChange: Identifiable, Hashable, Sendable {
  public let path: String
  public let indexStatus: String
  public let workTreeStatus: String
  public let isUntracked: Bool
  public var id: String { path }
  public var isStaged: Bool { indexStatus != " " && indexStatus != "?" }
  public var isUnstaged: Bool { workTreeStatus != " " || isUntracked }
  public var isConflict: Bool {
    indexStatus == "U" || workTreeStatus == "U" ||
      (indexStatus == "A" && workTreeStatus == "A") ||
      (indexStatus == "D" && workTreeStatus == "D")
  }
  public var statusLabel: String {
    if isConflict { return "冲突" }
    if isUntracked { return "未跟踪" }
    if indexStatus == "A" || workTreeStatus == "A" { return "新增" }
    if indexStatus == "D" || workTreeStatus == "D" { return "删除" }
    if indexStatus == "R" || workTreeStatus == "R" { return "重命名" }
    return "修改"
  }
}

public struct GitCommit: Identifiable, Hashable, Sendable {
  public let hash: String
  public let shortHash: String
  public let message: String
  public let author: String
  public let date: String
  public var id: String { hash }
}

public struct GitRepositorySnapshot: Sendable {
  public let branch: String
  public let upstream: String?
  public let ahead: Int
  public let behind: Int
  public let remoteURL: String?
  public let staged: [GitChange]
  public let unstaged: [GitChange]
  public let branches: [String]
  public let commits: [GitCommit]
  public var isClean: Bool { staged.isEmpty && unstaged.isEmpty }
  public var changeCount: Int { Set(staged.map(\.path) + unstaged.map(\.path)).count }
}

/// Git CLI adapter. Commands are passed as argv (never through a shell) and run off the UI thread.
public enum GitManager {
  private struct CommandResult {
    let output: String
    let status: Int32
  }

  public static func snapshot(directory: URL, executable: String) async throws -> GitRepositorySnapshot {
    try await Task.detached(priority: .utility) {
      let statusOutput = try run(directory, executable, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]).output
      let branchResult = try run(directory, executable, ["rev-parse", "--abbrev-ref", "HEAD"])
      let branch = branchResult.output.isEmpty ? "HEAD" : branchResult.output
      let upstreamResult = try run(directory, executable, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"], allowFailure: true)
      let upstream = upstreamResult.status == 0 && !upstreamResult.output.isEmpty ? upstreamResult.output : nil
      var ahead = 0
      var behind = 0
      if upstream != nil {
        let counts = try run(directory, executable, ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"]).output
          .split(whereSeparator: \.isWhitespace)
        if counts.count == 2 {
          ahead = Int(counts[0]) ?? 0
          behind = Int(counts[1]) ?? 0
        }
      }
      let remoteResult = try run(directory, executable, ["remote", "get-url", "origin"], allowFailure: true)
      let branches = try run(directory, executable, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]).output
        .split(separator: "\n").map(String.init)
      let log = try run(directory, executable, ["log", "-n", "30", "--date=short", "--pretty=format:%H%x1f%h%x1f%s%x1f%an%x1f%ad"], allowFailure: true)
      let commits = log.output.split(separator: "\n").compactMap { line -> GitCommit? in
        let fields = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5 else { return nil }
        return GitCommit(hash: fields[0], shortHash: fields[1], message: fields[2], author: fields[3], date: fields[4])
      }
      let changes = parseStatusOutput(statusOutput)
      return GitRepositorySnapshot(
        branch: branch, upstream: upstream, ahead: ahead, behind: behind,
        remoteURL: remoteResult.status == 0 && !remoteResult.output.isEmpty ? sanitized(remoteResult.output) : nil,
        staged: changes.filter(\.isStaged), unstaged: changes.filter(\.isUnstaged),
        branches: branches, commits: commits
      )
    }.value
  }

  public static func diff(directory: URL, executable: String, path: String, staged: Bool) async throws -> String {
    try validatePath(path)
    return try await Task.detached(priority: .utility) {
      if !staged {
        let tracked = try run(directory, executable, ["ls-files", "--error-unmatch", "--", literalPath(path)], allowFailure: true)
        if tracked.status != 0 {
          return try run(directory, executable, ["diff", "--no-index", "--no-ext-diff", "--no-color", "--", "/dev/null", path],
                         allowFailure: true).output
        }
      }
      var arguments = ["diff", "--no-ext-diff", "--no-color"]
      if staged { arguments.append("--cached") }
      arguments += ["--", literalPath(path)]
      return try run(directory, executable, arguments).output
    }.value
  }

  public static func stage(directory: URL, executable: String, paths: [String]) async throws {
    guard !paths.isEmpty else { return }
    try paths.forEach(validatePath)
    try await perform(directory, executable, ["add", "--"] + paths.map(literalPath))
  }

  public static func stageAll(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["add", "--all"])
  }

  public static func unstage(directory: URL, executable: String, paths: [String]) async throws {
    guard !paths.isEmpty else { return }
    try paths.forEach(validatePath)
    try await Task.detached(priority: .userInitiated) {
      let head = try run(directory, executable, ["rev-parse", "--verify", "HEAD"], allowFailure: true)
      if head.status == 0 {
        _ = try run(directory, executable, ["reset", "-q", "HEAD", "--"] + paths.map(literalPath))
      } else {
        _ = try run(directory, executable, ["rm", "--cached", "--"] + paths.map(literalPath))
      }
    }.value
  }

  public static func unstageAll(directory: URL, executable: String) async throws {
    try await Task.detached(priority: .userInitiated) {
      let head = try run(directory, executable, ["rev-parse", "--verify", "HEAD"], allowFailure: true)
      if head.status == 0 {
        _ = try run(directory, executable, ["reset", "-q", "HEAD", "--", "."])
      } else {
        _ = try run(directory, executable, ["rm", "-r", "--cached", "--ignore-unmatch", "--", ":(literal)."])
      }
    }.value
  }

  public static func commit(directory: URL, executable: String, message: String) async throws {
    let value = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { throw PMError("请输入 Commit Message") }
    try await perform(directory, executable, ["commit", "-m", value])
  }

  public static func fetch(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["fetch", "--prune"])
  }

  public static func pull(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["pull", "--ff-only"])
  }

  public static func push(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["push"])
  }

  public static func checkout(directory: URL, executable: String, branch: String) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateBranch(branch, directory: directory, executable: executable)
      _ = try run(directory, executable, ["switch", branch])
    }.value
  }

  public static func createBranch(directory: URL, executable: String, branch: String) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateBranch(branch, directory: directory, executable: executable)
      _ = try run(directory, executable, ["switch", "-c", branch])
    }.value
  }

  static func parseStatusOutput(_ output: String) -> [GitChange] {
    let entries = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    var result: [GitChange] = []
    var index = 0
    while index < entries.count {
      let entry = entries[index]
      index += 1
      guard entry.count >= 3 else { continue }
      let chars = Array(entry.prefix(2))
      guard chars.count == 2 else { continue }
      let path = String(entry.dropFirst(3))
      guard !path.isEmpty else { continue }
      let untracked = chars[0] == "?" && chars[1] == "?"
      result.append(GitChange(path: path, indexStatus: String(chars[0]), workTreeStatus: String(chars[1]), isUntracked: untracked))
      if chars.contains("R") || chars.contains("C") { index += 1 }
    }
    return result
  }

  private static func literalPath(_ path: String) -> String { ":(literal)\(path)" }

  private static func sanitized(_ output: String) -> String {
    output.replacingOccurrences(
      of: #"(?i)(https?://)[^/\s@]+@"#,
      with: "$1***@",
      options: .regularExpression
    )
  }

  private static func validatePath(_ path: String) throws {
    guard !path.isEmpty, !path.hasPrefix("/"),
      !path.split(separator: "/", omittingEmptySubsequences: false).contains(".."),
      !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { throw PMError("Git 文件路径无效") }
  }

  private static func validateBranch(_ branch: String, directory: URL, executable: String) throws {
    guard !branch.isEmpty, !branch.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
      throw PMError("分支名称无效")
    }
    _ = try run(directory, executable, ["check-ref-format", "--branch", branch])
  }

  private static func perform(_ directory: URL, _ executable: String, _ arguments: [String]) async throws {
    try await Task.detached(priority: .userInitiated) {
      _ = try run(directory, executable, arguments)
    }.value
  }

  private static func run(
    _ directory: URL, _ executable: String, _ arguments: [String], allowFailure: Bool = false
  ) throws -> CommandResult {
    guard directory.isFileURL, directory.path.hasPrefix("/"),
      FileManager.default.fileExists(atPath: directory.path),
      FileManager.default.isExecutableFile(atPath: executable)
    else { throw PMError("Git 可执行文件或仓库目录不可用") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.currentDirectoryURL = directory
    process.arguments = ["-C", directory.path] + arguments
    var environment = ProcessInfo.processInfo.environment
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GCM_INTERACTIVE"] = "never"
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
      try process.run()
      pipe.fileHandleForWriting.closeFile()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if process.terminationStatus != 0 && !allowFailure {
        throw PMError(output.isEmpty ? "Git 操作失败（退出码 \(process.terminationStatus)）" : sanitized(output))
      }
      return CommandResult(output: output, status: process.terminationStatus)
    } catch let error as PMError {
      throw error
    } catch {
      throw PMError("无法启动 Git：\(error.localizedDescription)")
    }
  }
}
