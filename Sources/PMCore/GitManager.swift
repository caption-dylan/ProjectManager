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
  public let parents: [String]
  public let shortHash: String
  public let message: String
  public let author: String
  public let date: String
  public let decorations: [String]
  public let graphLines: [String]
  public var id: String { hash }
  public var isMerge: Bool { parents.count > 1 }

  public init(
    hash: String,
    parents: [String],
    shortHash: String,
    message: String,
    author: String,
    date: String,
    decorations: [String],
    graphLines: [String] = []
  ) {
    self.hash = hash
    self.parents = parents
    self.shortHash = shortHash
    self.message = message
    self.author = author
    self.date = date
    self.decorations = decorations
    self.graphLines = graphLines
  }
}

public struct GitCommitGraphRow: Identifiable, Hashable, Sendable {
  public let commit: GitCommit
  public let lane: Int
  public let laneColor: Int
  public let lanesBefore: Int
  public let laneColorsBefore: [Int]
  public let laneHashesBefore: [String]
  public let parentLanes: [Int]
  public let parentLaneColors: [Int]
  public let laneHashesAfter: [String]
  public let laneCount: Int
  public var id: String { commit.hash }
}

public struct GitBranchTrackingStatus: Sendable, Hashable {
  public let upstream: String?
  public let ahead: Int
  public let behind: Int
  public let isGone: Bool

  public var hasDivergence: Bool { ahead > 0 || behind > 0 }
  public var sidebarLabel: String? {
    guard !isGone, hasDivergence else { return nil }
    return [ahead > 0 ? "\(ahead)↑" : nil, behind > 0 ? "\(behind)↓" : nil]
      .compactMap { $0 }
      .joined(separator: " ")
  }
  public var description: String? {
    guard !isGone, hasDivergence else { return nil }
    let parts = [
      ahead > 0 ? "领先 \(ahead) 个版本" : nil,
      behind > 0 ? "落后 \(behind) 个版本" : nil
    ].compactMap { $0 }
    return parts.joined(separator: "，")
  }
}

public struct GitRepositorySnapshot: Sendable {
  public let branch: String
  public let upstream: String?
  public let ahead: Int
  public let behind: Int
  public let branchTracking: [String: GitBranchTrackingStatus]
  public let remoteURL: String?
  public let staged: [GitChange]
  public let unstaged: [GitChange]
  public let branches: [String]
  public let remoteBranches: [String]
  public let tags: [String]
  public let commits: [GitCommit]
  public var isClean: Bool { staged.isEmpty && unstaged.isEmpty }
  public var changeCount: Int { Set(staged.map(\.path) + unstaged.map(\.path)).count }

  public func replacingChanges(_ changes: [GitChange]) -> GitRepositorySnapshot {
    GitRepositorySnapshot(
      branch: branch, upstream: upstream, ahead: ahead, behind: behind,
      branchTracking: branchTracking,
      remoteURL: remoteURL, staged: changes.filter(\.isStaged),
      unstaged: changes.filter(\.isUnstaged), branches: branches,
      remoteBranches: remoteBranches, tags: tags, commits: commits
    )
  }
}

public struct GitCommitFile: Identifiable, Hashable, Sendable {
  public let status: String
  public let path: String
  public let previousPath: String?
  public var id: String { "\(status):\(path)" }
  public var statusLabel: String {
    switch status.first {
    case "A": return "新增"
    case "D": return "删除"
    case "R": return "重命名"
    case "C": return "复制"
    case "T": return "类型变更"
    default: return "修改"
    }
  }
}

public struct GitDiffRow: Identifiable, Hashable, Sendable {
  public enum Kind: String, Hashable, Sendable { case context, addition, deletion, change, header }
  public let id: Int
  public let oldLine: Int?
  public let newLine: Int?
  public let leftText: String
  public let rightText: String
  public let kind: Kind
}

/// Prepared once with the diff, off the main thread. Row IDs are the original
/// patch offsets, including any hidden file headers. Never renumber them.
public struct GitDiffPresentation: Sendable {
  public let rows: [GitDiffRow]
  private let hunks: [Int: Range<Int>]

  public init(_ parsed: [GitDiffRow] = []) {
    var visible: [GitDiffRow] = []
    var ranges: [Int: Range<Int>] = [:]
    var header: (id: Int, start: Int)?
    var hasChanges = false
    visible.reserveCapacity(parsed.count)
    for row in parsed {
      if row.kind == .header {
        if let header, hasChanges { ranges[header.id] = header.start..<visible.count }
        header = nil
        hasChanges = false
        guard row.leftText.hasPrefix("@@") else { continue }
        header = (row.id, visible.count + 1)
      } else if row.kind != .context {
        hasChanges = true
      }
      visible.append(row)
    }
    if let header, hasChanges { ranges[header.id] = header.start..<visible.count }
    rows = visible
    hunks = ranges
  }

  public func hasChanges(inHunk id: Int) -> Bool { hunks[id] != nil }

  /// Resolve a cross-hunk selection only when an action is invoked. An
  /// invalid selection must never fall back to applying an entire hunk.
  public func changes(inHunk id: Int, selection: Set<Int> = []) -> [GitDiffRow] {
    if !selection.isEmpty {
      let changes = rows.filter { row in
        row.kind != .header && row.kind != .context && selection.contains(row.id)
      }
      return changes.count == selection.count ? changes : []
    }
    guard let range = hunks[id] else { return [] }
    return rows[range].filter { $0.kind != .context }
  }

  public static func parse(_ patch: String) async -> Self {
    await Task.detached(priority: .userInitiated) {
      Self(GitManager.diffRows(patch))
    }.value
  }
}

public struct GitConflictVersions: Sendable {
  public let base: String?
  public let ours: String?
  public let theirs: String?
  public let working: String?
}

public struct GitStash: Identifiable, Hashable, Sendable {
  public let reference: String
  public let hash: String
  public let message: String
  public let date: String
  public var id: String { reference }

  // Git's default subject is "WIP on branch: ..." or "On branch: ...".
  public var branch: String? {
    guard let separator = message.range(of: ": ") else { return nil }
    let prefix = String(message[..<separator.lowerBound])
    if prefix.hasPrefix("WIP on ") { return String(prefix.dropFirst(7)) }
    if prefix.hasPrefix("On ") { return String(prefix.dropFirst(3)) }
    return nil
  }

  public var title: String {
    guard branch != nil, let separator = message.range(of: ": ") else { return message }
    return String(message[separator.upperBound...])
  }
}

public struct GitStashFile: Identifiable, Hashable, Sendable {
  public let file: GitCommitFile
  public let untracked: Bool
  public var id: String { (untracked ? "untracked:" : "tracked:") + file.path }
  public var path: String { file.path }
}

public struct GitStashTreeNode: Identifiable, Sendable {
  public let id: String
  public let name: String
  public let file: GitStashFile?
  public let children: [GitStashTreeNode]

  public static func tree(_ files: [GitStashFile]) -> [GitStashTreeNode] {
    func nodes(_ files: [GitStashFile], prefix: String) -> [GitStashTreeNode] {
      var folders: [String: [GitStashFile]] = [:]
      var leaves: [GitStashTreeNode] = []
      for file in files {
        let relative = String(file.path.dropFirst(prefix.count))
        if let slash = relative.firstIndex(of: "/") {
          folders[String(relative[..<slash]), default: []].append(file)
        } else {
          leaves.append(GitStashTreeNode(id: file.id, name: relative, file: file, children: []))
        }
      }
      let directories = folders.keys.sorted().map { name in
        let path = prefix + name + "/"
        return GitStashTreeNode(id: "directory:" + path, name: name, file: nil,
                                children: nodes(folders[name] ?? [], prefix: path))
      }
      return directories + leaves.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
    return nodes(files, prefix: "")
  }
}

public struct GitStashDetails: Sendable {
  public let files: [GitStashFile]
  public let tree: [GitStashTreeNode]
  public let additions: Int
  public let deletions: Int
  public let binaryFiles: Int
}


/// Git CLI adapter. Commands are passed as argv (never through a shell) and run off the UI thread.
public enum GitManager {
  private struct CommandResult {
    let output: String
    let status: Int32
    let data: Data
  }

  public static func snapshot(
    directory: URL, executable: String, includeHistory: Bool = true
  ) async throws -> GitRepositorySnapshot {
    try await Task.detached(priority: .utility) {
      // Porcelain status uses leading/trailing spaces as the two XY state
      // columns. Never trim this output: trimming corrupts the first/last entry
      // and can classify an unstaged file as staged.
      let statusOutput = try run(
        directory, executable,
        ["-c", "core.untrackedCache=true", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
        trimOutput: false
      ).output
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
      let branchTrackingOutput = try run(
        directory, executable,
        ["for-each-ref", "--format=%(refname:short)%09%(upstream:short)%09%(upstream:track)", "refs/heads"]
      ).output
      var branchTracking: [String: GitBranchTrackingStatus] = [:]
      for line in branchTrackingOutput.split(separator: "\n") {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard let name = fields.first else { continue }
        let upstreamName = fields.count > 1 && !fields[1].isEmpty ? fields[1] : nil
        let track = fields.count > 2 ? fields[2] : ""
        branchTracking[name] = GitBranchTrackingStatus(
          upstream: upstreamName,
          ahead: trackingCount("ahead", in: track),
          behind: trackingCount("behind", in: track),
          isGone: track.contains("[gone]")
        )
      }
      let branches = try run(directory, executable, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]).output
        .split(separator: "\n").map(String.init)
      let remoteBranches = try run(directory, executable, ["for-each-ref", "--format=%(refname:short)", "refs/remotes"]).output
        .split(separator: "\n").map(String.init).filter { !$0.hasSuffix("/HEAD") }
      let commits: [GitCommit]
      if includeHistory {
        let log = try run(directory, executable, ["log", "--all", "--topo-order", "-n", "50", "--date=iso-strict", "--decorate=short", "--pretty=format:%H%x1f%P%x1f%h%x1f%s%x1f%an%x1f%aI%x1f%D"], allowFailure: true)
        commits = parseCommitLog(log.output)
      } else {
        commits = []
      }
      let tags = try run(directory, executable, ["for-each-ref", "--format=%(refname:short)", "refs/tags"]).output
        .split(separator: "\n").map(String.init)
      let changes = parseStatusOutput(statusOutput)
      return GitRepositorySnapshot(
        branch: branch, upstream: upstream, ahead: ahead, behind: behind,
        branchTracking: branchTracking,
        remoteURL: remoteResult.status == 0 && !remoteResult.output.isEmpty ? sanitized(remoteResult.output) : nil,
        staged: changes.filter(\.isStaged), unstaged: changes.filter(\.isUnstaged),
        branches: branches, remoteBranches: remoteBranches, tags: tags, commits: commits
      )
    }.value
  }

  /// Lightweight working-copy refresh. It avoids re-reading branch refs, remotes,
  /// tags and commit metadata on every status refresh.
  public static func workingTreeChanges(directory: URL, executable: String) async throws -> [GitChange] {
    try await Task.detached(priority: .utility) {
      let output = try run(
        directory, executable,
        ["-c", "core.untrackedCache=true", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
        trimOutput: false
      ).output
      return parseStatusOutput(output)
    }.value
  }

  private static func trackingCount(_ key: String, in value: String) -> Int {
    guard let range = value.range(of: key + " ") else { return 0 }
    let digits = value[range.upperBound...].prefix(while: \.isNumber)
    return Int(digits) ?? 0
  }

  public static func parseCommitLog(_ output: String) -> [GitCommit] {
    output.split(separator: "\n").compactMap { line -> GitCommit? in
      let fields = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 7 else { return nil }
      let parents = fields[1].split(whereSeparator: \.isWhitespace).map(String.init)
      let decorations = fields[6].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      return GitCommit(hash: fields[0], parents: parents, shortHash: fields[2],
                       message: fields[3], author: fields[4], date: fields[5],
                       decorations: decorations, graphLines: [])
    }
  }

  /// Parses the graph layout emitted by Git itself, preserving its exact lane topology.
  public static func parseCommitGraphLog(_ output: String) -> [GitCommit] {
    let marker = "\u{1e}"
    var result: [GitCommit] = []
    var current: GitCommit?
    var graphLines: [String] = []
    var pendingLines: [String] = []

    func makeCommit(_ payload: String, prefix: String) -> GitCommit? {
      let fields = payload.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 7 else { return nil }
      let parents = fields[1].split(whereSeparator: \.isWhitespace).map(String.init)
      let decorations = fields[6].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      return GitCommit(hash: fields[0], parents: parents, shortHash: fields[2],
                       message: fields[3], author: fields[4], date: fields[5],
                       decorations: decorations, graphLines: [prefix])
    }

    for line in output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      guard let markerRange = line.range(of: marker) else {
        if current != nil && !line.isEmpty { pendingLines.append(line) }
        continue
      }

      if let previous = current {
        graphLines.append(contentsOf: pendingLines)
        result.append(GitCommit(
          hash: previous.hash, parents: previous.parents, shortHash: previous.shortHash,
          message: previous.message, author: previous.author, date: previous.date,
          decorations: previous.decorations, graphLines: graphLines
        ))
      }

      let prefix = String(line[..<markerRange.lowerBound])
      let payload = String(line[markerRange.upperBound...])
      current = makeCommit(payload, prefix: prefix)
      graphLines = current == nil ? [] : [prefix]
      pendingLines.removeAll(keepingCapacity: true)
    }

    if let last = current {
      graphLines.append(contentsOf: pendingLines)
      result.append(GitCommit(
        hash: last.hash, parents: last.parents, shortHash: last.shortHash,
        message: last.message, author: last.author, date: last.date,
        decorations: last.decorations, graphLines: graphLines
      ))
    }
    return result
  }

  public static func commitGraphRows(_ commits: [GitCommit]) -> [GitCommitGraphRow] {
    var lanes: [String] = []
    var laneColors: [Int] = []
    var nextLaneColor = 0
    var rows: [GitCommitGraphRow] = []
    rows.reserveCapacity(commits.count)

    for commit in commits {
      let lane: Int
      if let existing = lanes.firstIndex(of: commit.hash) {
        lane = existing
      } else {
        lane = lanes.count
        lanes.append(commit.hash)
        laneColors.append(nextLaneColor)
        nextLaneColor += 1
      }

      let laneColor = laneColors[lane]
      let lanesBefore = lanes.count
      let laneColorsBefore = laneColors
      let laneHashesBefore = lanes
      lanes.remove(at: lane)
      laneColors.remove(at: lane)

      var parentHashes: [String] = []
      var parentLaneColors: [Int] = []
      for (parentIndex, parent) in commit.parents.enumerated() {
        if let existing = lanes.firstIndex(of: parent) {
          parentHashes.append(parent)
          parentLaneColors.append(laneColors[existing])
        } else {
          let insertion = min(lane + parentIndex, lanes.count)
          let inheritedColor = parentIndex == 0 ? laneColor : nextLaneColor
          if parentIndex > 0 { nextLaneColor += 1 }
          lanes.insert(parent, at: insertion)
          laneColors.insert(inheritedColor, at: insertion)
          parentHashes.append(parent)
          parentLaneColors.append(inheritedColor)
        }
      }
      // Resolve positions only after every parent lane has been inserted.
      // Later insertions can shift lanes that were discovered earlier.
      let parentLanes = parentHashes.compactMap { lanes.firstIndex(of: $0) }

      rows.append(GitCommitGraphRow(
        commit: commit,
        lane: lane,
        laneColor: laneColor,
        lanesBefore: lanesBefore,
        laneColorsBefore: laneColorsBefore,
        laneHashesBefore: laneHashesBefore,
        parentLanes: parentLanes,
        parentLaneColors: parentLaneColors,
        laneHashesAfter: lanes,
        laneCount: max(lanesBefore, lanes.count)
      ))
    }
    return rows
  }

  public static func commitHistoryPage(
    directory: URL, executable: String, ref: String?, offset: Int,
    limit: Int = 100, includeRemoteBranches: Bool = true
  ) async throws -> [GitCommit] {
    guard offset >= 0, (1...300).contains(limit) else {
      throw PMError("Git 历史分页参数无效")
    }
    return try await Task.detached(priority: .utility) {
      if let ref {
        guard !ref.isEmpty, !ref.hasPrefix("-"),
              !ref.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
          throw PMError("Git 历史引用无效")
        }
        _ = try run(directory, executable,
                    ["rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}"])
      }
      var arguments = ["log", "--graph", "--no-color", "--topo-order", "--skip=\(offset)", "-n", "\(limit)",
                       "--date=iso-strict", "--decorate=short",
                       "--pretty=format:%x1e%H%x1f%P%x1f%h%x1f%s%x1f%an%x1f%aI%x1f%D"]
      if let ref {
        arguments.append(ref)

        // SourceTree's local-branch history includes commits reachable from
        // both the local branch and its configured upstream. Without the
        // upstream revision, commits that exist only on origin/<branch> are
        // invisible when the user selects "Current branch (<branch>)".
        if includeRemoteBranches, ref.hasPrefix("refs/heads/") {
          let upstreamResult = try run(
            directory, executable,
            ["for-each-ref", "--format=%(upstream:short)", ref],
            allowFailure: true
          )
          let upstream = upstreamResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
          if upstreamResult.status == 0, !upstream.isEmpty, upstream != ref {
            arguments.append(upstream)
          }
        }
      } else if includeRemoteBranches {
        arguments.insert("--all", at: 1)
      } else {
        arguments.insert(contentsOf: ["--branches", "--tags"], at: 1)
      }
      let output = try run(directory, executable, arguments, allowFailure: true).output
      return parseCommitGraphLog(output)
    }.value
  }

  public static func resolveCommitHash(directory: URL, executable: String, reference: String) async throws -> String {
    guard !reference.isEmpty, !reference.hasPrefix("-"),
          !reference.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
      throw PMError("Git 引用无效")
    }
    return try await Task.detached(priority: .utility) {
      let result = try run(directory, executable, ["rev-parse", "--verify", "--end-of-options", reference + "^{commit}"])
      return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }.value
  }
  public static func commitFiles(directory: URL, executable: String, commit: String) async throws -> [GitCommitFile] {
    try validateCommit(commit)
    return try await Task.detached(priority: .utility) {
      let result = try run(directory, executable,
                           ["diff-tree", "--root", "--no-commit-id", "-r", "-m", "-M",
                            "--name-status", "-z", commit],
                           trimOutput: false)
      return parseCommitFiles(result.output)
    }.value
  }

  public static func parseCommitFiles(_ output: String) -> [GitCommitFile] {
    let fields = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
    var files: [GitCommitFile] = []
    var seen = Set<String>()
    var index = 0
    while index < fields.count {
      let status = fields[index]
      index += 1
      guard let code = status.first, index < fields.count else { break }
      let previousPath: String?
      let path: String
      if code == "R" || code == "C" {
        previousPath = fields[index]
        index += 1
        guard index < fields.count else { break }
        path = fields[index]
        index += 1
      } else {
        previousPath = nil
        path = fields[index]
        index += 1
      }
      guard !path.isEmpty, seen.insert(path).inserted else { continue }
      files.append(GitCommitFile(status: status, path: path, previousPath: previousPath))
    }
    return files
  }

  public static func commitFileDiff(
    directory: URL, executable: String, commit: String, path: String
  ) async throws -> String {
    try validateCommit(commit)
    try validatePath(path)
    return try await Task.detached(priority: .utility) {
      let result = try run(directory, executable,
                           ["show", "-m", "--format=", "--no-ext-diff", "--no-color",
                            "--binary", "--text", "--find-renames", commit, "--", literalPath(path)],
                           allowFailure: true, trimOutput: false)
      return result.output
    }.value
  }

  public static func rollbackCommitFile(
    directory: URL, executable: String, commit: String, path: String,
    rows: [GitDiffRow]? = nil, expectedDiff: String? = nil
  ) async throws {
    let original = try await commitFileDiff(directory: directory, executable: executable, commit: commit, path: path)
    guard !original.isEmpty, expectedDiff == nil || expectedDiff == original,
          original.components(separatedBy: "\n").filter({ $0.hasPrefix("diff --git ") }).count == 1 else {
      throw PMError("历史差异为空、已变化或包含多个补丁")
    }
    guard !original.contains("\nrename from "), !original.contains("\ncopy from ") else {
      throw PMError("暂不支持重命名或复制文件回滚")
    }
    let patch: String
    if let rows {
      guard !original.contains("\nnew file mode "), !original.contains("\ndeleted file mode "),
            !original.contains("\nold mode ") else {
        throw PMError("文件结构变化请使用整个文件回滚")
      }
      patch = try partialPatch(original, rows: rows, reversed: true)
    } else { patch = original }
    try await Task.detached(priority: .userInitiated) {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("ProjectManager-Rollback-\(UUID().uuidString).patch")
      defer { try? FileManager.default.removeItem(at: url) }
      try patch.write(to: url, atomically: true, encoding: .utf8)
      let status = try run(directory, executable, ["--literal-pathspecs", "status", "--porcelain", "--", path]).output
      guard status.isEmpty else { throw PMError("目标文件存在本地变更，请先处理后再回滚") }
      var args = ["apply"]
      if rows == nil { args.append("--reverse") }
      _ = try run(directory, executable, args + ["--check", url.path])
      _ = try run(directory, executable, args + [url.path])
    }.value
  }

  /// Returns the staged or working-tree diff for one path.
  public static func diff(
    directory: URL, executable: String, path: String, staged: Bool
  ) async throws -> String {
    try validatePath(path)
    return try await Task.detached(priority: .utility) {
      // Use Git's literal-pathspec mode. This avoids path interpretation bugs
      // for names containing brackets, colons, wildcard characters or spaces.
      let tracked = try run(
        directory, executable,
        ["--literal-pathspecs", "ls-files", "--error-unmatch", "--", path],
        allowFailure: true
      )

      if tracked.status != 0 {
        if staged {
          throw PMError("该文件尚未进入 Git 暂存区，无法读取已暂存差异：\(path)")
        }
        return try untrackedFileDiff(directory: directory, executable: executable, path: path)
      }

      var diffArguments = ["--literal-pathspecs", "diff"]
      if staged { diffArguments.append("--cached") }
      diffArguments += [
        "--no-ext-diff", "--no-textconv", "--no-color",
        "--text", "--binary", "--no-renames", "--submodule=diff",
        "--unified=3", "--", path
      ]
      let primary = try run(
        directory, executable, diffArguments,
        allowFailure: false, trimOutput: false
      )
      if !primary.output.isEmpty { return primary.output }

      // A status entry without a patch can occur for mode-only changes,
      // submodules, conflicts, or index/worktree edge cases. Ask Git's lower
      // level diff commands and preserve their diagnostics rather than
      // silently treating command failures as "no differences".
      let fallbackArguments = staged
        ? ["--literal-pathspecs", "diff-index", "--cached", "--patch", "--no-ext-diff",
           "--no-textconv", "--no-color", "--text", "--binary", "HEAD", "--", path]
        : ["--literal-pathspecs", "diff-files", "--patch", "--no-ext-diff",
           "--no-textconv", "--no-color", "--text", "--binary", "--", path]
      let fallback = try run(
        directory, executable, fallbackArguments,
        allowFailure: true, trimOutput: false
      )
      if !fallback.output.isEmpty {
        guard fallback.status == 0 || fallback.status == 1 else {
          throw PMError("Git 获取文件差异失败（退出码 \(fallback.status)）：\(sanitized(fallback.output))")
        }
        return fallback.output
      }
      guard fallback.status == 0 || fallback.status == 1 else {
        throw PMError("Git 获取文件差异失败（退出码 \(fallback.status)）")
      }

      let rawArguments = staged
        ? ["--literal-pathspecs", "diff", "--cached", "--raw", "--no-ext-diff", "--no-color", "--", path]
        : ["--literal-pathspecs", "diff", "--raw", "--no-ext-diff", "--no-color", "--", path]
      let raw = try run(directory, executable, rawArguments, allowFailure: false)
      if !raw.output.isEmpty {
        return """
        Git 检测到文件元数据变化，但没有生成行级补丁。

        文件：\(path)
        当前视图：\(staged ? "已暂存" : "未暂存")
        Git 原始差异：\(raw.output)

        如果这是子模块或文件权限变化，可能只有元数据发生变化。
        """
      }

      // Conflicted files need the combined diff mode; the ordinary diff may
      // legitimately return an empty patch for unmerged index entries.
      if !staged {
        let conflict = try run(
          directory, executable,
          ["--literal-pathspecs", "diff", "--cc", "--no-ext-diff", "--no-textconv",
           "--no-color", "--text", "--", path],
          allowFailure: false, trimOutput: false
        )
        if !conflict.output.isEmpty { return conflict.output }
      }

      return ""
    }.value
  }

  /// Produces a patch for an untracked file. Git's --no-index exits with status 1
  /// when it successfully finds differences, so output (not exit status) is authoritative.
  private static func untrackedFileDiff(directory: URL, executable: String, path: String) throws -> String {
    let fileURL = directory.appendingPathComponent(path).standardizedFileURL
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDirectory),
          !isDirectory.boolValue else {
      return "新增文件暂时无法读取：文件不存在或不是普通文件。\n\n文件：\(path)"
    }

    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
    if size == 0 {
      return "新增空文件（0 bytes），没有文本行可展示。\n\n文件：\(path)"
    }

    let gitResult = try run(
      directory, executable,
      ["diff", "--no-index", "--no-ext-diff", "--no-color", "--binary", "--text",
       "--", "/dev/null", path],
      allowFailure: true, trimOutput: false
    )
    if !gitResult.output.isEmpty { return gitResult.output }

    // Fallback to the system unified-diff implementation if Git returned no patch.
    // This also gives a useful result for files whose path contains unusual characters.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/diff")
    process.arguments = ["-u", "-L", "/dev/null", "-L", "b/\(path)", "/dev/null", fileURL.path]
    process.currentDirectoryURL = directory
    let outputPipe = Pipe()
    process.standardOutput = outputPipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    outputPipe.fileHandleForWriting.closeFile()
    let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let fallback = String(decoding: data, as: UTF8.self)
    if !fallback.isEmpty {
      return "diff --git a/\(path) b/\(path)\nnew file mode 100644\n" + fallback
    }

    return "新增文件已识别，但 Git 和系统 Diff 均未能生成补丁。\n\n文件：\(path)\n大小：\(size) bytes"
  }

  /// Applies only the selected changed lines to the index. `reverse` unstages the selected lines.
  /// Rebuild selected hunks against the original source, retaining unselected
  /// deletions as context and omitting unselected additions.
  public static func partialPatch(_ diff: String, rows: [GitDiffRow], reversed: Bool) throws -> String {
    let parsed = diffRows(diff)
    let selected = Set(rows)
    guard !selected.isEmpty, selected.isSubset(of: Set(parsed)),
          selected.allSatisfy({ $0.kind == .addition || $0.kind == .deletion }) else {
      throw PMError("差异已变化，请刷新后重新选择")
    }
    guard !diff.contains("\\ No newline at end of file"),
          !diff.contains("GIT binary patch"), !diff.contains("Subproject commit") else {
      throw PMError("此差异暂不支持安全的部分操作")
    }
    var output = ""
    var delta = 0
    var index = 0
    var processed = 0
    let regex = try NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#)
    for line in diff.components(separatedBy: "\n") {
      if line.hasPrefix("diff --git ") {
        guard output.isEmpty else { throw PMError("不支持跨文件部分补丁") }
        output = line + "\n"
        continue
      }
      if line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
        // File creation/deletion metadata is handled separately by the caller.
        continue
      }
    }
    guard !output.isEmpty else { throw PMError("无有效文件差异") }
    let headers = diff.components(separatedBy: "\n")
    guard let oldHeader = headers.first(where: { $0.hasPrefix("--- ") }),
          let newHeader = headers.first(where: { $0.hasPrefix("+++ ") }) else {
      throw PMError("缺少补丁文件头")
    }
    let source = reversed ? String(newHeader.dropFirst(4)) : String(oldHeader.dropFirst(4))
    let target = reversed ? String(oldHeader.dropFirst(4)) : String(newHeader.dropFirst(4))
    // A partial deletion must not delete the file itself.
    let sourcePath = source
    let targetPath = target == "/dev/null" ? source : target
    if sourcePath == "/dev/null" { output += "new file mode 100644\n" }
    output += "--- \(sourcePath)\n+++ \(targetPath)\n"
    while index < parsed.count {
      let header = parsed[index]
      index += 1
      guard header.kind == .header, header.leftText.hasPrefix("@@") else { continue }
      let text = header.leftText
      guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
        throw PMError("无法解析补丁区块")
      }
      func number(_ group: Int, fallback: Int = 1) -> Int {
        guard let range = Range(match.range(at: group), in: text) else { return fallback }
        return Int(text[range]) ?? fallback
      }
      let start = number(reversed ? 3 : 1)
      let count = number(reversed ? 4 : 2)
      let before = count == 0 ? start : start - 1
      var body = ""
      var oldCount = 0
      var newCount = 0
      var changed = false
      while index < parsed.count && parsed[index].kind != .header {
        let row = parsed[index]
        index += 1
        let chosen = selected.contains(row)
        if chosen { processed += 1; changed = true }
        switch row.kind {
        case .context:
          body += " \(row.leftText)\n"; oldCount += 1; newCount += 1
        case .deletion, .addition:
          let removal = reversed ? row.kind == .addition : row.kind == .deletion
          let value = row.kind == .deletion ? row.leftText : row.rightText
          if removal {
            oldCount += 1
            if chosen { body += "-\(value)\n" }
            else { body += " \(value)\n"; newCount += 1 }
          } else if chosen {
            body += "+\(value)\n"; newCount += 1
          }
        default: throw PMError("不支持的差异行")
        }
      }
      guard oldCount == count else { throw PMError("补丁源行数不一致") }
      if changed {
        let oldStart = before + (oldCount == 0 ? 0 : 1)
        let newStart = before + delta + (newCount == 0 ? 0 : 1)
        output += "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n" + body
        delta += newCount - oldCount
      }
    }
    guard processed == selected.count else { throw PMError("选中行未完整匹配") }
    return output
  }

  public static func stageDiffRows(
    directory: URL, executable: String, path: String, rows: [GitDiffRow],
    reverse: Bool = false, discard: Bool = false, expectedDiff: String? = nil
  ) async throws {
    try validatePath(path)
    let current = try await diff(directory: directory, executable: executable, path: path, staged: reverse)
    guard expectedDiff == nil || expectedDiff == current else {
      throw PMError("文件差异已变化，请刷新后重新选择")
    }
    let patch = try partialPatch(current, rows: rows, reversed: reverse || discard)
    try await Task.detached(priority: .userInitiated) {
      let temporaryPatch = FileManager.default.temporaryDirectory
        .appendingPathComponent("ProjectManager-PartialStage-\(UUID().uuidString).patch")
      defer { try? FileManager.default.removeItem(at: temporaryPatch) }
      try patch.write(to: temporaryPatch, atomically: true, encoding: .utf8)
      var arguments = ["apply", "--unidiff-zero"]
      if !discard { arguments.append("--cached") }
      _ = try run(directory, executable, arguments + ["--check", temporaryPatch.path])
      _ = try run(directory, executable, arguments + [temporaryPatch.path])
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

  public static func discardWorktreeChanges(
    directory: URL, executable: String, path: String, untracked: Bool
  ) async throws {
    try validatePath(path)
    try await Task.detached(priority: .userInitiated) {
      if untracked {
        _ = try run(directory, executable, ["clean", "-f", "--", literalPath(path)])
      } else {
        _ = try run(directory, executable, ["restore", "--worktree", "--", literalPath(path)])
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
    // SourceTree-style Pull: fetch the upstream refs, then merge without
    // rebasing or squashing. --no-ff keeps the merge topology explicit and
    // preserves both sides' original commits in the history graph.
    try await perform(directory, executable, ["pull", "--no-rebase"])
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

  public static func deleteBranch(directory: URL, executable: String, branch: String) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateBranch(branch, directory: directory, executable: executable)
      _ = try run(directory, executable, ["branch", "-d", "--", branch])
    }.value
  }

  public static func checkoutRemoteBranch(directory: URL, executable: String, remoteBranch: String) async throws {
    guard let separator = remoteBranch.firstIndex(of: "/") else {
      throw PMError("远程分支名称无效")
    }
    let localBranch = String(remoteBranch[remoteBranch.index(after: separator)...])
    try validateBranch(localBranch, directory: directory, executable: executable)
    try await Task.detached(priority: .userInitiated) {
      let localRef = try run(directory, executable,
                             ["show-ref", "--verify", "--quiet", "refs/heads/\(localBranch)"],
                             allowFailure: true)
      if localRef.status == 0 {
        _ = try run(directory, executable, ["switch", localBranch])
      } else {
        _ = try run(directory, executable, ["switch", "--track", "-c", localBranch, remoteBranch])
      }
    }.value
  }

  public static func merge(directory: URL, executable: String, branch: String) async throws {
    try validateBranch(branch, directory: directory, executable: executable)
    try await perform(directory, executable, ["merge", "--no-edit", branch])
  }

  public static func checkoutTag(directory: URL, executable: String, tag: String) async throws {
    guard !tag.isEmpty, !tag.contains(".."), !tag.hasPrefix("-"),
          !tag.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
      throw PMError("标签名称无效")
    }
    try await Task.detached(priority: .userInitiated) {
      _ = try run(directory, executable, ["check-ref-format", "refs/tags/\(tag)"])
      _ = try run(directory, executable, ["rev-parse", "--verify", "refs/tags/\(tag)"])
      _ = try run(directory, executable, ["switch", "--detach", tag])
    }.value
  }

  public static func checkoutCommit(directory: URL, executable: String, commit: String) async throws {
    try validateCommit(commit)
    try await perform(directory, executable, ["switch", "--detach", commit])
  }

  public static func mergeCommit(directory: URL, executable: String, commit: String) async throws {
    try validateCommit(commit)
    try await perform(directory, executable, ["merge", "--no-edit", commit])
  }

  public static func rebaseCommit(directory: URL, executable: String, commit: String) async throws {
    try validateCommit(commit)
    try await perform(directory, executable, ["-c", "core.editor=true", "rebase", commit])
  }

  public static func createTag(directory: URL, executable: String, name: String, commit: String) async throws {
    try validateCommit(commit)
    guard !name.isEmpty else { throw PMError("请输入标签名称") }
    try await perform(directory, executable, ["check-ref-format", "refs/tags/\(name)"])
    try await perform(directory, executable, ["tag", "-a", name, commit, "-m", name])
  }

  public static func createBookmark(directory: URL, executable: String, name: String, commit: String) async throws {
    try validateCommit(commit)
    guard !name.isEmpty else { throw PMError("请输入书签名称") }
    try await perform(directory, executable, ["check-ref-format", "refs/heads/\(name)"])
    try await perform(directory, executable, ["branch", name, commit])
  }

  public static func revertCommit(directory: URL, executable: String, commit: String) async throws {
    try validateCommit(commit)
    try await perform(directory, executable, ["-c", "core.editor=true", "revert", "--no-edit", commit])
  }

  public static func commitPatch(directory: URL, executable: String, commit: String) async throws -> String {
    try validateCommit(commit)
    return try await Task.detached(priority: .userInitiated) {
      try run(directory, executable, ["format-patch", "-1", "--stdout", commit], trimOutput: false).output
    }.value
  }

  public static func commitPatches(directory: URL, executable: String, commits: [String]) async throws -> String {
    guard !commits.isEmpty else { throw PMError("请至少选择一个提交") }
    for commit in commits { try validateCommit(commit) }
    return try await Task.detached(priority: .userInitiated) {
      var patches: [String] = []
      for commit in commits {
        let patch = try run(
          directory, executable,
          ["format-patch", "--root", "--stdout", "--no-numbered", "--no-signature", "\(commit)^!"],
          trimOutput: false
        ).output
        if !patch.isEmpty { patches.append(patch.hasSuffix("\n") ? patch : patch + "\n") }
      }
      return patches.joined()
    }.value
  }

  public static func createBranch(directory: URL, executable: String, branch: String, commit: String? = nil) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateBranch(branch, directory: directory, executable: executable)
      if let commit { try validateCommit(commit) }
      _ = try run(directory, executable, ["switch", "-c", branch] + (commit.map { [$0] } ?? []))
    }.value
  }

  public static func diffRowsAsync(_ diff: String) async -> [GitDiffRow] {
    await Task.detached(priority: .userInitiated) {
      diffRows(diff)
    }.value
  }

  private static let hunkHeader = try? NSRegularExpression(
    pattern: #"@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@"#
  )

  public static func diffRows(_ diff: String) -> [GitDiffRow] {
    var rows: [GitDiffRow] = []
    var oldLine = 0
    var newLine = 0
    var inHunk = false
    var deletions: [(Int, String)] = []
    var additions: [(Int, String)] = []
    func flushChanges() {
      guard !deletions.isEmpty || !additions.isEmpty else { return }
      // Keep every changed source line independent. Pairing a deletion and an
      // addition into one synthetic .change row makes a click select both.
      for old in deletions {
        rows.append(GitDiffRow(
          id: rows.count, oldLine: old.0, newLine: nil,
          leftText: old.1, rightText: "", kind: .deletion
        ))
      }
      for new in additions {
        rows.append(GitDiffRow(
          id: rows.count, oldLine: nil, newLine: new.0,
          leftText: "", rightText: new.1, kind: .addition
        ))
      }
      deletions.removeAll(keepingCapacity: true)
      additions.removeAll(keepingCapacity: true)
    }
    for line in diff.components(separatedBy: "\n") {
      if line.hasPrefix("diff --git ") {
        flushChanges()
        inHunk = false
        rows.append(GitDiffRow(id: rows.count, oldLine: nil, newLine: nil,
                               leftText: line, rightText: line, kind: .header))
        continue
      }
      if line.hasPrefix("@@") {
        flushChanges()
        inHunk = true
        if let regex = hunkHeader,
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let oldRange = Range(match.range(at: 1), in: line),
           let newRange = Range(match.range(at: 2), in: line) {
          oldLine = Int(line[oldRange]) ?? 1
          newLine = Int(line[newRange]) ?? 1
        }
        rows.append(GitDiffRow(id: rows.count, oldLine: nil, newLine: nil,
                               leftText: line, rightText: line, kind: .header))
        continue
      }
      guard inHunk, let marker = line.first else { continue }
      let value = String(line.dropFirst())
      switch marker {
      case "+":
        additions.append((newLine, value))
        newLine += 1
      case "-":
        deletions.append((oldLine, value))
        oldLine += 1
      case " ":
        flushChanges()
        rows.append(GitDiffRow(id: rows.count, oldLine: oldLine, newLine: newLine,
                               leftText: value, rightText: value, kind: .context))
        oldLine += 1
        newLine += 1
      case "\\":
        continue
      default:
        continue
      }
    }
    flushChanges()
    return rows
  }

  public static func conflictVersions(directory: URL, executable: String, path: String) async throws -> GitConflictVersions {
    try validatePath(path)
    return try await Task.detached(priority: .utility) {
      func stage(_ number: Int) -> String? {
        let result = try? run(directory, executable, ["show", ":\(number):\(path)"], allowFailure: true, trimOutput: false)
        guard let result, result.status == 0 else { return nil }
        return String(data: result.data, encoding: .utf8)
      }
      let fileURL = directory.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
      let root = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
      guard fileURL.path.hasPrefix(root) else { throw PMError("冲突文件路径无效") }
      let working = try? String(contentsOf: fileURL, encoding: .utf8)
      return GitConflictVersions(base: stage(1), ours: stage(2), theirs: stage(3), working: working)
    }.value
  }

  public static func writeConflictResolution(directory: URL, executable: String, path: String, content: String) async throws {
    try validatePath(path)
    try await Task.detached(priority: .userInitiated) {
      let fileURL = directory.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
      let root = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
      guard fileURL.path.hasPrefix(root) else { throw PMError("冲突文件路径无效") }
      try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try content.write(to: fileURL, atomically: true, encoding: .utf8)
      _ = try run(directory, executable, ["add", "--", literalPath(path)])
    }.value
  }

  public static func stashes(directory: URL, executable: String) async throws -> [GitStash] {
    try await Task.detached(priority: .utility) {
      let output = try run(directory, executable, ["stash", "list", "--format=%gd%x1f%H%x1f%cI%x1f%gs"]).output
      return output.split(separator: "\n").compactMap { line in
        let fields = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4 else { return nil }
        return GitStash(reference: fields[0], hash: fields[1], message: fields[3], date: fields[2])
      }
    }.value
  }

  public static func stashSave(directory: URL, executable: String, message: String, includeUntracked: Bool) async throws {
    var arguments = ["stash", "push"]
    if includeUntracked { arguments.append("-u") }
    let value = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.isEmpty { arguments += ["-m", value] }
    try await perform(directory, executable, arguments)
  }

  /// Stash is a merge commit. Compare its worktree to the original HEAD,
  /// not to every parent (which double-counts staged changes). The optional
  /// third parent contains the independent untracked-files snapshot.
  public static func stashDetails(directory: URL, executable: String, hash: String) async throws -> GitStashDetails {
    try validateCommit(hash)
    return try await Task.detached(priority: .utility) {
      let tracked = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv"]
      let untracked = ["diff-tree", "--root", "--no-commit-id", "-r", "--no-renames", "--no-ext-diff"]
      let hasUntracked = try run(directory, executable,
        ["rev-parse", "--verify", "--quiet", hash + "^3"], allowFailure: true).status == 0
      var files: [GitStashFile] = []
      var additions = 0, deletions = 0, binaryFiles = 0
      func collect(_ arguments: [String], revisions: [String], isUntracked: Bool) throws {
        let names = try run(directory, executable, arguments + ["--name-status", "-z"] + revisions,
                            trimOutput: false).output
        files += parseCommitFiles(names).map { GitStashFile(file: $0, untracked: isUntracked) }
        let stats = try run(directory, executable, arguments + ["--numstat", "-z"] + revisions,
                            trimOutput: false).output
        for line in stats.split(separator: "\0") {
          let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
          guard fields.count == 3 else { continue }
          if let added = Int(fields[0]), let deleted = Int(fields[1]) {
            additions += added; deletions += deleted
          } else if fields[0] == "-", fields[1] == "-" {
            binaryFiles += 1
          }
        }
      }
      try collect(tracked, revisions: [hash + "^1", hash], isUntracked: false)
      if hasUntracked { try collect(untracked, revisions: [hash + "^3"], isUntracked: true) }
      return GitStashDetails(files: files, tree: GitStashTreeNode.tree(files),
                             additions: additions, deletions: deletions, binaryFiles: binaryFiles)
    }.value
  }

  public static func stashFileDiff(directory: URL, executable: String, hash: String, file: GitStashFile) async throws -> String {
    try validateCommit(hash)
    try validatePath(file.path)
    return try await Task.detached(priority: .utility) {
      let flags = ["--patch", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", "--binary"]
      let arguments = file.untracked
        ? ["diff-tree", "--root", "--no-commit-id", "-r"] + flags + [hash + "^3"]
        : ["diff"] + flags + [hash + "^1", hash]
      return try run(directory, executable, arguments + ["--", literalPath(file.path)], trimOutput: false).output
    }.value
  }

  // The reflog index can change when another Git client adds or drops a stash.
  // Revalidate the selected identity before any operation that uses that index.
  private static func validateStashIdentity(_ reference: String, expectedHash: String?,
                                            directory: URL, executable: String) throws {
    try validateStashReference(reference)
    guard let expectedHash else { return }
    try validateCommit(expectedHash)
    let current = try run(directory, executable, ["rev-parse", "--verify", reference]).output
    guard current == expectedHash else { throw PMError("Stash 列表已变更，请刷新后重试") }
  }

  public static func stashApply(directory: URL, executable: String, reference: String, pop: Bool = false,
                                expectedHash: String? = nil) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateStashIdentity(reference, expectedHash: expectedHash, directory: directory, executable: executable)
      _ = try run(directory, executable, ["stash", pop ? "pop" : "apply", reference])
    }.value
  }

  public static func stashDrop(directory: URL, executable: String, reference: String, expectedHash: String? = nil) async throws {
    try await Task.detached(priority: .userInitiated) {
      try validateStashIdentity(reference, expectedHash: expectedHash, directory: directory, executable: executable)
      _ = try run(directory, executable, ["stash", "drop", reference])
    }.value
  }

  public static func stashBranch(directory: URL, executable: String, reference: String, expectedHash: String, branch: String) async throws {
    try await Task.detached(priority: .userInitiated) {
      guard !branch.hasPrefix("-") else { throw PMError("分支名称无效") }
      try validateBranch(branch, directory: directory, executable: executable)
      try validateStashIdentity(reference, expectedHash: expectedHash, directory: directory, executable: executable)
      _ = try run(directory, executable, ["stash", "branch", branch, reference])
    }.value
  }

  public static func cherryPick(directory: URL, executable: String, commit: String) async throws {
    try await cherryPickSelection(
      directory: directory, executable: executable, commits: [commit],
      mainlineParents: [:], autoCommit: true, includeCommitIDs: false
    )
  }

  public static func cherryPickSelection(
    directory: URL,
    executable: String,
    commits: [String],
    mainlineParents: [String: Int],
    autoCommit: Bool,
    includeCommitIDs: Bool
  ) async throws {
    guard !commits.isEmpty else { throw PMError("请至少选择一个提交") }
    for commit in commits { try validateCommit(commit) }
    for (commit, parent) in mainlineParents {
      guard commits.contains(commit), parent > 0 else {
        throw PMError("合并提交的主线父提交选择无效")
      }
    }
    try await Task.detached(priority: .userInitiated) {
      for commit in commits {
        var arguments = ["cherry-pick"]
        if !autoCommit { arguments.append("--no-commit") }
        if includeCommitIDs { arguments.append("-x") }
        if let parent = mainlineParents[commit] {
          arguments.append(contentsOf: ["-m", String(parent)])
        }
        arguments.append(commit)
        _ = try run(directory, executable, arguments)
      }
    }.value
  }

  public static func cherryPickContinue(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["-c", "core.editor=true", "cherry-pick", "--continue"])
  }

  public static func cherryPickAbort(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["cherry-pick", "--abort"])
  }

  public static func rebaseStart(directory: URL, executable: String, onto: String) async throws {
    try validateBranch(onto, directory: directory, executable: executable)
    try await perform(directory, executable, ["-c", "core.editor=true", "rebase", onto])
  }

  public static func rebaseContinue(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["-c", "core.editor=true", "rebase", "--continue"])
  }

  public static func rebaseSkip(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["rebase", "--skip"])
  }

  public static func rebaseAbort(directory: URL, executable: String) async throws {
    try await perform(directory, executable, ["rebase", "--abort"])
  }

  public static func operationState(directory: URL, executable: String) async throws -> (rebase: Bool, cherryPick: Bool) {
    try await Task.detached(priority: .utility) {
      let gitDirectory = try run(directory, executable, ["rev-parse", "--absolute-git-dir"]).output
      let gitURL = URL(fileURLWithPath: gitDirectory, isDirectory: true)
      func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: gitURL.appendingPathComponent(name).path)
      }
      let rebase = exists("rebase-merge") || exists("rebase-apply")
      let todoURL = gitURL.appendingPathComponent("sequencer/todo")
      let todo = (try? String(contentsOf: todoURL, encoding: .utf8)) ?? ""
      let hasPick = todo.split(whereSeparator: \.isNewline).contains {
        let line = $0.trimmingCharacters(in: .whitespaces)
        return line.hasPrefix("pick ") || line.hasPrefix("p ")
      }
      return (rebase, !rebase && (exists("CHERRY_PICK_HEAD") || hasPick))
    }.value
  }

  private static func validateStashReference(_ reference: String) throws {
    guard reference.range(of: #"^stash@\{\d+\}$"#, options: .regularExpression) != nil else {
      throw PMError("Stash 引用无效")
    }
  }

  private static func validateCommit(_ commit: String) throws {
    guard commit.range(of: #"^[0-9a-fA-F]{7,40}$"#, options: .regularExpression) != nil else {
      throw PMError("Commit SHA 无效")
    }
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
    _ directory: URL, _ executable: String, _ arguments: [String],
    allowFailure: Bool = false, trimOutput: Bool = true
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
      let decoded = String(decoding: data, as: UTF8.self)
      let output = trimOutput ? decoded.trimmingCharacters(in: .whitespacesAndNewlines) : decoded
      if process.terminationStatus != 0 && !allowFailure {
        throw PMError(output.isEmpty ? "Git 操作失败（退出码 \(process.terminationStatus)）" : sanitized(output))
      }
      return CommandResult(output: output, status: process.terminationStatus, data: data)
    } catch let error as PMError {
      throw error
    } catch {
      throw PMError("无法启动 Git：\(error.localizedDescription)")
    }
  }
}
