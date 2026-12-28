import Foundation
import XCTest
@testable import PMCore

final class GitManagerTests: XCTestCase {
  func testStashBrowserReadsWorktreeAndUntrackedSnapshotsAndRejectsMovedReference() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = "/usr/bin/git"
    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: executable)
      process.arguments = ["-C", root.path] + arguments
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw PMError(String(decoding: output, as: UTF8.self))
      }
    }
    func write(_ text: String, _ path: String) throws {
      let url = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    try git(["init", "-q"])
    try git(["config", "user.name", "Stash Test"])
    try git(["config", "user.email", "stash@example.invalid"])
    try write("base\n", "src/a.txt")
    try write("removed\n", "src/removed.txt")
    try git(["add", "."])
    try git(["commit", "-qm", "base"])
    try write("staged\n", "src/a.txt")
    try git(["add", "src/a.txt"])
    try write("final\n", "src/a.txt")
    try FileManager.default.removeItem(at: root.appendingPathComponent("src/removed.txt"))
    let untracked = "src/nested/[new] 文件.txt"
    try write("new\n", untracked)
    try await GitManager.stashSave(directory: root, executable: executable, message: "mixed", includeUntracked: true)
    let initial = try await GitManager.stashes(directory: root, executable: executable)
    let stash = try XCTUnwrap(initial.first)
    XCTAssertEqual(stash.title, "mixed")
    XCTAssertFalse(stash.date.isEmpty)
    XCTAssertNotNil(stash.branch)
    let details = try await GitManager.stashDetails(directory: root, executable: executable, hash: stash.hash)
    XCTAssertEqual(Set(details.files.map(\.path)), Set(["src/a.txt", "src/removed.txt", untracked]))
    XCTAssertEqual(details.additions, 2)
    XCTAssertEqual(details.deletions, 2)
    XCTAssertEqual(details.tree.first?.name, "src")
    let nested = try XCTUnwrap(details.tree.first?.children.first { $0.name == "nested" })
    XCTAssertEqual(nested.children.first?.file?.path, untracked)
    let trackedFile = try XCTUnwrap(details.files.first { $0.path == "src/a.txt" })
    let patch = try await GitManager.stashFileDiff(directory: root, executable: executable, hash: stash.hash, file: trackedFile)
    XCTAssertTrue(patch.contains("-base"))
    XCTAssertTrue(patch.contains("+final"))
    XCTAssertFalse(patch.contains("+staged"))
    let newFile = try XCTUnwrap(details.files.first { $0.path == untracked })
    XCTAssertTrue(newFile.untracked)
    let newPatch = try await GitManager.stashFileDiff(directory: root, executable: executable, hash: stash.hash, file: newFile)
    XCTAssertTrue(newPatch.contains("+new"))

    try write("second\n", "src/a.txt")
    try await GitManager.stashSave(directory: root, executable: executable, message: "second", includeUntracked: false)
    do {
      try await GitManager.stashDrop(directory: root, executable: executable, reference: stash.reference, expectedHash: stash.hash)
      XCTFail("Must not drop a different stash after the reflog index moves")
    } catch {}
    let shifted = try await GitManager.stashes(directory: root, executable: executable)
    XCTAssertEqual(shifted.count, 2)
    let original = try XCTUnwrap(shifted.first { $0.hash == stash.hash })
    try await GitManager.stashBranch(directory: root, executable: executable,
      reference: original.reference, expectedHash: original.hash, branch: "recovered")
    let remaining = try await GitManager.stashes(directory: root, executable: executable)
    XCTAssertEqual(remaining.count, 1)
    XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(untracked), encoding: .utf8), "new\n")
  }

  func testSnapshotCanSkipCommitHistoryForFastWorkingCopyOpen() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitSnapshot-Lightweight-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    try git(["config", "user.name", "ProjectManager Test"])
    try git(["config", "user.email", "pm-test@example.invalid"])
    try "initial\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"])
    try git(["commit", "-q", "-m", "initial commit"])

    let lightweight = try await GitManager.snapshot(
      directory: root, executable: "/usr/bin/git", includeHistory: false
    )
    XCTAssertTrue(lightweight.commits.isEmpty)

    let withHistory = try await GitManager.snapshot(
      directory: root, executable: "/usr/bin/git", includeHistory: true
    )
    XCTAssertEqual(withHistory.commits.count, 1)
    XCTAssertEqual(withHistory.commits.first?.message, "initial commit")
  }

  func testWorkingTreeChangesPreservesPorcelainStatusWhitespace() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitStatus-Whitespace-\\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    try git(["config", "user.name", "ProjectManager Test"])
    try git(["config", "user.email", "pm-test@example.invalid"])
    try "original\\n".write(to: root.appendingPathComponent("Activity.java"), atomically: true, encoding: .utf8)
    try git(["add", "Activity.java"])
    try git(["commit", "-q", "-m", "initial"])

    // The first porcelain record starts with a space in the X column.
    // Trimming command output used to remove it and shift the XY columns.
    try "unstaged content\\n".write(to: root.appendingPathComponent("Activity.java"), atomically: true, encoding: .utf8)
    var changes = try await GitManager.workingTreeChanges(directory: root, executable: "/usr/bin/git")
    XCTAssertEqual(changes.count, 1)
    XCTAssertEqual(changes[0].path, "Activity.java")
    XCTAssertFalse(changes[0].isStaged)
    XCTAssertTrue(changes[0].isUnstaged)

    try git(["add", "Activity.java"])
    changes = try await GitManager.workingTreeChanges(directory: root, executable: "/usr/bin/git")
    XCTAssertEqual(changes.count, 1)
    XCTAssertTrue(changes[0].isStaged)
    XCTAssertFalse(changes[0].isUnstaged)

    try "additional unstaged content\\n".write(to: root.appendingPathComponent("Activity.java"), atomically: true, encoding: .utf8)
    changes = try await GitManager.workingTreeChanges(directory: root, executable: "/usr/bin/git")
    XCTAssertEqual(changes.count, 1)
    XCTAssertTrue(changes[0].isStaged)
    XCTAssertTrue(changes[0].isUnstaged)
  }

  func testDiffShowsStagedAndUnstagedChangesForSameFile() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitDiff-Staged-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    try git(["config", "user.name", "ProjectManager Test"])
    try git(["config", "user.email", "pm-test@example.invalid"])
    let file = root.appendingPathComponent("Activity.java")
    try "original\n".write(to: file, atomically: true, encoding: .utf8)
    try git(["add", "Activity.java"])
    try git(["commit", "-q", "-m", "initial"])
    try "staged content\n".write(to: file, atomically: true, encoding: .utf8)
    try git(["add", "Activity.java"])
    try "unstaged content\n".write(to: file, atomically: true, encoding: .utf8)

    let staged = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "Activity.java", staged: true
    )
    let unstaged = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "Activity.java", staged: false
    )
    XCTAssertFalse(staged.isEmpty, "Staged file diff must not be empty")
    XCTAssertFalse(unstaged.isEmpty, "Unstaged file diff must not be empty")
    XCTAssertTrue(staged.contains("diff --git"), staged)
    XCTAssertTrue(unstaged.contains("diff --git"), unstaged)
    XCTAssertTrue(staged.contains("+staged content"), staged)
    XCTAssertTrue(unstaged.contains("-staged content"), unstaged)
    XCTAssertTrue(unstaged.contains("+unstaged content"), unstaged)
    XCTAssertFalse(GitManager.diffRows(staged).isEmpty, "Staged patch must produce visible diff rows")
    XCTAssertFalse(GitManager.diffRows(unstaged).isEmpty, "Unstaged patch must produce visible diff rows")
  }
  func testPartialStageAndUnstageOnlySelectedDiffRow() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitPartialStage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    try git(["config", "user.name", "ProjectManager Test"])
    try git(["config", "user.email", "pm-test@example.invalid"])
    let file = root.appendingPathComponent("New File.txt")
    try "first\nsecond\nthird\n".write(to: file, atomically: true, encoding: .utf8)
    try git(["add", "--", "New File.txt"])
    try git(["commit", "-q", "-m", "initial"])
    try "FIRST\nsecond\nTHIRD\n".write(to: file, atomically: true, encoding: .utf8)

    let originalDiff = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "New File.txt", staged: false
    )
    let changedRows = GitManager.diffRows(originalDiff).filter { $0.kind == .addition }
    XCTAssertEqual(changedRows.count, 2, originalDiff)

    try await GitManager.stageDiffRows(
      directory: root, executable: "/usr/bin/git", path: "New File.txt", rows: [try XCTUnwrap(changedRows.first)]
    )
    var stagedDiff = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "New File.txt", staged: true
    )
    let worktreeDiff = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "New File.txt", staged: false
    )
    XCTAssertTrue(stagedDiff.contains("+FIRST"), stagedDiff)
    XCTAssertFalse(stagedDiff.contains("-first"), stagedDiff)
    XCTAssertTrue(worktreeDiff.contains("-first"), worktreeDiff)
    XCTAssertFalse(stagedDiff.contains("+THIRD"), stagedDiff)
    XCTAssertTrue(worktreeDiff.contains("+THIRD"), worktreeDiff)

    let stagedRows = GitManager.diffRows(stagedDiff).filter { $0.kind == .addition }
    XCTAssertEqual(stagedRows.count, 1, stagedDiff)
    try await GitManager.stageDiffRows(
      directory: root, executable: "/usr/bin/git", path: "New File.txt",
      rows: [try XCTUnwrap(stagedRows.first)], reverse: true
    )
    stagedDiff = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "New File.txt", staged: true
    )
    XCTAssertFalse(stagedDiff.contains("+FIRST"), stagedDiff)
    XCTAssertTrue(stagedDiff.isEmpty, stagedDiff)
  }
  func testUntrackedFileDiffIncludesAddedLines() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitDiff-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let git = URL(fileURLWithPath: "/usr/bin/git")
    let initProcess = Process()
    initProcess.executableURL = git
    initProcess.arguments = ["init", "-q", root.path]
    try initProcess.run()
    initProcess.waitUntilExit()
    XCTAssertEqual(initProcess.terminationStatus, 0)

    let file = root.appendingPathComponent("New File.txt")
    try "first line\nsecond line\n".write(to: file, atomically: true, encoding: .utf8)

    let patch = try await GitManager.diff(
      directory: root, executable: git.path, path: "New File.txt", staged: false
    )
    XCTAssertTrue(patch.contains("diff --git"), patch)
    XCTAssertTrue(patch.contains("+first line"), patch)
    XCTAssertTrue(patch.contains("+second line"), patch)
    XCTAssertFalse(GitManager.diffRows(patch).isEmpty, patch)
  }

  func testUntrackedEmptyFileHasExplicitDiffState() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitDiff-Empty-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let git = URL(fileURLWithPath: "/usr/bin/git")
    let initProcess = Process()
    initProcess.executableURL = git
    initProcess.arguments = ["init", "-q", root.path]
    try initProcess.run()
    initProcess.waitUntilExit()
    XCTAssertEqual(initProcess.terminationStatus, 0)

    _ = FileManager.default.createFile(atPath: root.appendingPathComponent("Empty.txt").path, contents: Data())
    let patch = try await GitManager.diff(
      directory: root, executable: git.path, path: "Empty.txt", staged: false
    )
    XCTAssertTrue(patch.contains("新增空文件"), patch)
  }

  func testDiscardWorktreeChangesRestoresTrackedAndRemovesUntrackedFiles() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitDiscard-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    let tracked = root.appendingPathComponent("tracked file.txt")
    try "original\n".write(to: tracked, atomically: true, encoding: .utf8)
    try git(["add", "--", "tracked file.txt"])
    try git(["commit", "-q", "-m", "initial"])
    try "modified\n".write(to: tracked, atomically: true, encoding: .utf8)
    let untracked = root.appendingPathComponent("new file.txt")
    try "untracked\n".write(to: untracked, atomically: true, encoding: .utf8)

    try await GitManager.discardWorktreeChanges(
      directory: root, executable: "/usr/bin/git", path: "tracked file.txt", untracked: false
    )
    try await GitManager.discardWorktreeChanges(
      directory: root, executable: "/usr/bin/git", path: "new file.txt", untracked: true
    )

    XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "original\n")
    XCTAssertFalse(FileManager.default.fileExists(atPath: untracked.path))
  }

  func testParsesStagedUnstagedAndUntrackedChanges() {
    let output = " M Sources/App.swift\0A  Sources/New.swift\0?? README.md\0"
    let changes = GitManager.parseStatusOutput(output)

    XCTAssertEqual(changes.count, 3)
    XCTAssertEqual(changes[0].path, "Sources/App.swift")
    XCTAssertFalse(changes[0].isStaged)
    XCTAssertTrue(changes[0].isUnstaged)

    XCTAssertEqual(changes[1].path, "Sources/New.swift")
    XCTAssertTrue(changes[1].isStaged)
    XCTAssertFalse(changes[1].isUnstaged)

    XCTAssertEqual(changes[2].path, "README.md")
    XCTAssertTrue(changes[2].isUntracked)
    XCTAssertFalse(changes[2].isStaged)
    XCTAssertTrue(changes[2].isUnstaged)
  }

  func testParsesFileNamesContainingSpaces() {
    let changes = GitManager.parseStatusOutput(" M Sources/My File.swift\0")
    XCTAssertEqual(changes.first?.path, "Sources/My File.swift")
  }

  func testConflictStatusIsIdentified() {
    let changes = GitManager.parseStatusOutput("UU Sources/Conflict.swift\0")
    XCTAssertEqual(changes.first?.statusLabel, "冲突")
    XCTAssertEqual(changes.first?.isConflict, true)
  }

  func testParsesUnifiedDiffIntoIndependentLineRows() {
    let diff = """
    diff --git a/File.swift b/File.swift
    index 1111111..2222222 100644
    --- a/File.swift
    +++ b/File.swift
    @@ -1,3 +1,3 @@
     keep
    -old value
    +new value
     tail
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.count, 6)
    XCTAssertEqual(rows[0].kind, .header)
    XCTAssertTrue(rows[0].leftText.hasPrefix("diff --git"))
    XCTAssertEqual(rows[1].kind, .header)
    XCTAssertTrue(rows[1].leftText.hasPrefix("@@"))
    XCTAssertEqual(rows[2].kind, .context)
    XCTAssertEqual(rows[2].oldLine, 1)
    XCTAssertEqual(rows[2].newLine, 1)
    XCTAssertEqual(rows[3].kind, .deletion)
    XCTAssertEqual(rows[3].oldLine, 2)
    XCTAssertNil(rows[3].newLine)
    XCTAssertEqual(rows[3].leftText, "old value")
    XCTAssertEqual(rows[4].kind, .addition)
    XCTAssertNil(rows[4].oldLine)
    XCTAssertEqual(rows[4].newLine, 2)
    XCTAssertEqual(rows[4].rightText, "new value")
    XCTAssertEqual(rows[5].kind, .context)
    XCTAssertEqual(rows[5].oldLine, 3)
    XCTAssertEqual(rows[5].newLine, 3)
  }

  func testDiffParserKeepsContentBeginningWithDiffHeaderCharacters() {
    let diff = """
    diff --git a/Markers.txt b/Markers.txt
    --- a/Markers.txt
    +++ b/Markers.txt
    @@ -1,2 +1,2 @@
    ---old-leading
    +++new-leading
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows[0].kind, .header)
    XCTAssertEqual(rows[1].kind, .header)
    XCTAssertEqual(rows[2].kind, .deletion)
    XCTAssertEqual(rows[2].leftText, "--old-leading")
    XCTAssertEqual(rows[3].kind, .addition)
    XCTAssertEqual(rows[3].rightText, "++new-leading")
  }

  func testDiffParserPreservesAddedAndRemovedLineNumbers() {
    let diff = """
    @@ -8,2 +8,3 @@
     same
    -removed
    +added
    +extra
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.map(\.kind), [.header, .context, .deletion, .addition, .addition])
    XCTAssertEqual(rows.map(\.oldLine), [nil, 8, 9, nil, nil])
    XCTAssertEqual(rows.map(\.newLine), [nil, 8, nil, 9, 10])
  }

  func testDiffPresentationPreservesPatchIDsAndHunkBoundaries() async {
    let patch = """
    diff --git a/file b/file
    @@ -10,2 +10,2 @@
     same
    -removed
    +added
    @@ -80 +80,0 @@
    -last
    diff --git a/other b/other
    @@ -0,0 +1 @@
    +new
    """
    let view = await GitDiffPresentation.parse(patch)
    XCTAssertEqual(view.rows.map(\.id), [1, 2, 3, 4, 5, 6, 8, 9])
    XCTAssertEqual(view.changes(inHunk: 1).map(\.id), [3, 4])
    XCTAssertEqual(view.changes(inHunk: 5).map(\.id), [6])
    XCTAssertEqual(view.changes(inHunk: 8).map(\.id), [9])
    XCTAssertTrue(view.changes(inHunk: 0).isEmpty)
    XCTAssertTrue(view.changes(inHunk: 2).isEmpty)
    XCTAssertTrue(view.hasChanges(inHunk: 1))
    XCTAssertFalse(view.hasChanges(inHunk: 2))
    XCTAssertEqual(view.changes(inHunk: 5, selection: [4, 6]).map(\.id), [4, 6])
    XCTAssertTrue(view.changes(inHunk: 1, selection: [3, 900]).isEmpty)
    XCTAssertTrue(view.changes(inHunk: 1, selection: [1, 2]).isEmpty)
    XCTAssertTrue(GitDiffPresentation().changes(inHunk: 1).isEmpty)
  }

  func testLargeDiffPresentationIndexesEveryHunk() async {
    let patch = (1...2000).map { "@@ -\($0) +\($0) @@\n-old\n+new\n" }.joined()
    let view = await GitDiffPresentation.parse(patch)
    XCTAssertEqual(view.rows.count, 6000)
    for id in stride(from: 0, to: 6000, by: 3) {
      XCTAssertEqual(view.changes(inHunk: id).map(\.id), [id + 1, id + 2])
    }
  }

  func testParsesCommitFileListIncludingRenames() {
    let output = ["M", "Sources/App.swift", "A", "Sources/New.swift",
                  "R100", "Sources/Old.swift", "Sources/Renamed.swift", "D", "README.md"]
      .joined(separator: "\0") + "\0"
    let files = GitManager.parseCommitFiles(output)
    XCTAssertEqual(files.count, 4)
    XCTAssertEqual(files[0].statusLabel, "修改")
    XCTAssertEqual(files[1].statusLabel, "新增")
    XCTAssertEqual(files[2].statusLabel, "重命名")
    XCTAssertEqual(files[2].previousPath, "Sources/Old.swift")
    XCTAssertEqual(files[2].path, "Sources/Renamed.swift")
    XCTAssertEqual(files[3].statusLabel, "删除")
  }

  func testCommitHistoryPagesLoadBeyondFirstBatchAndKeepFullTimestamp() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitHistory-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let output = Pipe()
      process.standardOutput = output
      process.standardError = output
      try process.run()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: data, as: UTF8.self))
      return String(decoding: data, as: UTF8.self)
    }

    _ = try git(["init", "-q"])
    _ = try git(["config", "user.name", "ProjectManager Test"])
    _ = try git(["config", "user.email", "pm-test@example.invalid"])
    for index in 1...3 {
      try "revision \(index)\n".write(
        to: root.appendingPathComponent("history.txt"), atomically: true, encoding: .utf8
      )
      _ = try git(["add", "history.txt"])
      _ = try git(["commit", "-q", "-m", "revision \(index)"])
    }

    let first = try await GitManager.commitHistoryPage(
      directory: root, executable: "/usr/bin/git", ref: nil,
      offset: 0, limit: 2, includeRemoteBranches: false
    )
    let second = try await GitManager.commitHistoryPage(
      directory: root, executable: "/usr/bin/git", ref: nil,
      offset: 2, limit: 2, includeRemoteBranches: false
    )

    XCTAssertEqual(first.count, 2)
    XCTAssertEqual(second.count, 1)
    XCTAssertNotEqual(first.last?.hash, second.first?.hash)
    XCTAssertTrue(first[0].date.contains("T"), first[0].date)
    XCTAssertTrue(first[0].date.contains("+") || first[0].date.hasSuffix("Z"), first[0].date)
    let combined = GitManager.commitGraphRows(first + second)
    XCTAssertEqual(combined.count, 3)
    XCTAssertEqual(combined[0].parentLanes.first, combined[1].lane)
  }

  func testParsesCommitHistoryDecorationsAndParents() {
    let output = [
      "merge\u{1f}left right\u{1f}merge\u{1f}Merge feature\u{1f}Dylan\u{1f}2026-12-22\u{1f}HEAD -> main, origin/main",
      "left\u{1f}root\u{1f}left\u{1f}Feature work\u{1f}Dylan\u{1f}2026-12-21\u{1f}",
      "right\u{1f}root\u{1f}right\u{1f}Other work\u{1f}Alex\u{1f}2026-12-20\u{1f}",
      "root\u{1f}\u{1f}root\u{1f}Initial commit\u{1f}Dylan\u{1f}2026-12-19\u{1f}"
    ].joined(separator: "\n")
    let commits = GitManager.parseCommitLog(output)
    XCTAssertEqual(commits.count, 4)
    XCTAssertEqual(commits[0].parents, ["left", "right"])
    XCTAssertEqual(commits[0].decorations, ["HEAD -> main", "origin/main"])
    XCTAssertTrue(commits[0].isMerge)
  }

  func testBuildsCommitGraphWithMergeLanes() {
    let commits = [
      GitCommit(hash: "merge", parents: ["left", "right"], shortHash: "merge",
                message: "Merge feature", author: "Dylan", date: "2026-12-22", decorations: ["HEAD -> main"]),
      GitCommit(hash: "left", parents: ["root"], shortHash: "left",
                message: "Feature work", author: "Dylan", date: "2026-12-21", decorations: []),
      GitCommit(hash: "right", parents: ["root"], shortHash: "right",
                message: "Other work", author: "Alex", date: "2026-12-20", decorations: []),
      GitCommit(hash: "root", parents: [], shortHash: "root",
                message: "Initial commit", author: "Dylan", date: "2026-12-19", decorations: [])
    ]
    let rows = GitManager.commitGraphRows(commits)
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows[0].parentLanes, [0, 1])
    XCTAssertEqual(rows[0].laneCount, 2)
    XCTAssertEqual(rows[1].lane, 0)
    XCTAssertEqual(rows[2].lane, 1)
  }

  func testRenameConsumesTheFollowingOriginalPathRecord() {
    let changes = GitManager.parseStatusOutput("R  Sources/New.swift\0Sources/Old.swift\0 M README.md\0")
    XCTAssertEqual(changes.map(\.path), ["Sources/New.swift", "README.md"])
    XCTAssertEqual(changes.first?.statusLabel, "重命名")
  }

  func testUnstagedModificationIsNotClassifiedAsStaged() {
    let changes = GitManager.parseStatusOutput(" M Activity.java\0")
    XCTAssertEqual(changes.count, 1)
    XCTAssertEqual(changes[0].path, "Activity.java")
    XCTAssertFalse(changes[0].isStaged)
    XCTAssertTrue(changes[0].isUnstaged)
    XCTAssertEqual(GitManager.parseStatusOutput("M  Activity.java\0").first?.isStaged, true)
  }
  func testIncrementalWorkingTreeRefreshPreservesRepositoryMetadata() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitIncremental-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: [String]) throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.arguments = ["-C", root.path] + arguments
      process.environment = ProcessInfo.processInfo.environment.merging([
        "GIT_AUTHOR_NAME": "ProjectManager Test",
        "GIT_AUTHOR_EMAIL": "pm-test@example.invalid",
        "GIT_COMMITTER_NAME": "ProjectManager Test",
        "GIT_COMMITTER_EMAIL": "pm-test@example.invalid"
      ]) { _, new in new }
      let pipe = Pipe()
      process.standardOutput = pipe
      process.standardError = pipe
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
    }

    try git(["init", "-q"])
    try git(["config", "user.name", "ProjectManager Test"])
    try git(["config", "user.email", "pm-test@example.invalid"])
    try "base\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try git(["add", "README.md"])
    try git(["commit", "-q", "-m", "initial"])

    let original = try await GitManager.snapshot(
      directory: root, executable: "/usr/bin/git", includeHistory: false
    )
    try "new content\n".write(
      to: root.appendingPathComponent("new file.txt"), atomically: true, encoding: .utf8
    )
    let changes = try await GitManager.workingTreeChanges(directory: root, executable: "/usr/bin/git")
    let refreshed = original.replacingChanges(changes)

    XCTAssertEqual(refreshed.branch, original.branch)
    XCTAssertEqual(refreshed.remoteURL, original.remoteURL)
    XCTAssertEqual(refreshed.branches, original.branches)
    XCTAssertTrue(refreshed.unstaged.contains { $0.path == "new file.txt" && $0.isUntracked })
  }

  func testDiffShowsUntrackedFileWithSpacesInPath() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProjectManager-GitUntrackedDiff-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path, "init", "-q"]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0)

    try "line one\nline two\n".write(
      to: root.appendingPathComponent("new file.txt"), atomically: true, encoding: .utf8
    )
    let patch = try await GitManager.diff(
      directory: root, executable: "/usr/bin/git", path: "new file.txt", staged: false
    )
    XCTAssertTrue(patch.contains("+line one"), patch)
    XCTAssertTrue(patch.contains("+line two"), patch)
  }

}
