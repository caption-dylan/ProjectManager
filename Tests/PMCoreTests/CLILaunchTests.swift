import Foundation
import XCTest
@testable import PMCore

final class CLILaunchTests: XCTestCase {
  func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }
    return u
  }
  func testProjectAndRepositoryPaths() async throws {
    let root = try temp(), data = try temp()
    let store = try ProjectStore(directory: data)
    for name in ["Demo/Demo-api", "Demo/Demo-admin-api"] {
      try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    _ = try await store.scan(root: root)
    let all = try await store.projects()
    let p = try XCTUnwrap(all.first)
    XCTAssertEqual(try CLILaunchPlan.directory(project: p).path, root.appendingPathComponent("Demo").path)
    let api = try XCTUnwrap(p.repositories.first { $0.type == .api })
    let admin = try XCTUnwrap(p.repositories.first { $0.type == .admin })
    XCTAssertEqual(try CLILaunchPlan.directory(project: p, repository: api).path, root.appendingPathComponent("Demo/Demo-api").path)
    XCTAssertEqual(try CLILaunchPlan.directory(project: p, repository: admin).path, root.appendingPathComponent("Demo/Demo-admin-api").path)
    try FileManager.default.removeItem(at: root.appendingPathComponent("Demo/Demo-api"))
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: p, repository: api))
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Demo/Demo-api"), withDestinationURL: data)
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: p, repository: api))
  }
  func testRefreshSnapshotStabilityAndRealDirectoryChanges() async throws {
    let root = try temp(), data = try temp()
    let store = try ProjectStore(directory: data)
    let repoDir = root.appendingPathComponent("Demo/Demo-api")
    try FileManager.default.createDirectory(at: repoDir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let firstCandidates = try await store.scan(root: root)
    let first = try await store.projects()
    let secondCandidates = try await store.scan(root: root)
    let second = try await store.projects()
    XCTAssertEqual(firstCandidates, secondCandidates)
    XCTAssertEqual(first, second)
    let p = try XCTUnwrap(second.first)
    let repo = try XCTUnwrap(p.repositories.first)
    XCTAssertEqual(repo.status, "SUCCESS")
    XCTAssertEqual(try CLILaunchPlan.directory(project: p, repository: repo).path, repoDir.path)
    try FileManager.default.removeItem(at: repoDir)
    // An old displayed snapshot cannot open a vanished path during a refresh.
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: p, repository: repo))
    _ = try await store.scan(root: root)
    let changed = try await store.projects()
    XCTAssertNotEqual(changed, second)
    XCTAssertEqual(changed.first?.id, p.id)
    XCTAssertEqual(changed.first?.repositories.first?.status, "MISSING")
  }
  func testMissingMultipleAndConfigOnly() async throws {
    let root = try temp(), data = try temp(), anotherRoot = try temp()
    let store = try ProjectStore(directory: data)
    for name in ["Demo/Demo-api", "Demo/Another-api"] {
      try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    _ = try await store.scan(root: root)
    var draft = ProjectDraft(); draft.name = "ConfigOnly"; draft.folder = "ConfigOnly"
    _ = try await store.save(draft)
    let all = try await store.projects()
    let only = try XCTUnwrap(all.first { $0.name == "ConfigOnly" })
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: only))
    let demo = try XCTUnwrap(all.first { $0.name == "Demo" })
    let repo = try XCTUnwrap(demo.repositories.first)
    XCTAssertEqual(demo.repositories.count, 2)
    XCTAssertNoThrow(try CLILaunchPlan.directory(project: demo, repository: repo))
    _ = try await store.scan(root: anotherRoot)
    let changed = try await store.projects()
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: XCTUnwrap(changed.first { $0.id == demo.id })))
  }
  func testCommandsAndQuotedDirectory() throws {
    let base = try temp()
    let folder = base.appendingPathComponent("中文 space ' $(echo INJECTED) ; &")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let expected = "cd -- " + CLILaunchPlan.shellQuote(folder.path)
    for client in CLIClient.allCases {
      XCTAssertEqual(try CLILaunchPlan.command(directory: folder, client: client, customCommand: "echo SHOULD_NOT_RUN", mode: .current), expected)
    }
    XCTAssertEqual(try CLILaunchPlan.command(directory: folder, client: .custom), expected)
    XCTAssertThrowsError(try CLILaunchPlan.command(directory: folder, client: .custom, mode: .test))
    XCTAssertThrowsError(try CLILaunchPlan.command(directory: folder, client: .custom, customCommand: "echo x\necho y", mode: .master))
    for (client, executable) in [(CLIClient.codex,"codex"),(.claude,"claude"),(.gemini,"gemini")] {
      XCTAssertTrue(try CLILaunchPlan.command(directory: folder, client: client, mode: .test).hasSuffix("eval '\(executable)'"))
    }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c",expected + " && pwd"]
    let out = Pipe(); p.standardOutput = out; try p.run()
    let result = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0); XCTAssertEqual(result, folder.path + "\n")
  }
  func testBranchLaunchAgainstRealGitRemote() throws {
    let base = try temp()
    let remote = base.appendingPathComponent("remote.git")
    let source = base.appendingPathComponent("source")
    let work = base.appendingPathComponent("work with ' quote")
    func run(_ args: [String], at directory: URL = base, shell: Bool = false) throws -> (Int32, String) {
      let p = Process(); p.executableURL = URL(fileURLWithPath: shell ? "/bin/bash" : "/usr/bin/git")
      p.arguments = args; p.currentDirectoryURL = directory
      var env = ProcessInfo.processInfo.environment; env["GIT_TERMINAL_PROMPT"] = "0"; env["GIT_CONFIG_NOSYSTEM"] = "1"; env["GIT_CONFIG_GLOBAL"] = "/dev/null"; p.environment = env
      let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
      try p.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
      return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    func git(_ args: [String], at dir: URL = base) throws {
      let result = try run(args, at: dir); XCTAssertEqual(result.0, 0, result.1)
    }
    try git(["init", "--bare", remote.path]); try git(["init", "-b", "master", source.path])
    try git(["config", "user.name", "Test"], at: source); try git(["config", "user.email", "test@example.com"], at: source)
    try "master1".write(to: source.appendingPathComponent("value"), atomically: true, encoding: .utf8)
    try git(["add", "."], at: source); try git(["commit", "-m", "master"], at: source)
    try git(["remote", "add", "origin", remote.path], at: source); try git(["push", "-u", "origin", "master"], at: source)
    try git(["checkout", "-b", "test"], at: source); try git(["push", "-u", "origin", "test"], at: source)
    try git(["clone", "-b", "master", remote.path, work.path])
    try "test2".write(to: source.appendingPathComponent("value"), atomically: true, encoding: .utf8)
    try git(["commit", "-am", "test update"], at: source); try git(["push"], at: source)
    func launch(_ mode: CLILaunchMode, at dir: URL = work) throws -> (Int32, String) {
      let cmd = try CLILaunchPlan.command(directory: dir, client: .custom, customCommand: "echo CLI_STARTED; git branch --show-current; cat value", mode: mode)
      return try run(["-c",cmd], shell: true)
    }
    let current = try launch(.current); XCTAssertEqual(current.0, 0); XCTAssertFalse(current.1.contains("CLI_STARTED")); XCTAssertEqual(try run(["branch", "--show-current"], at: work).1.trimmingCharacters(in: .whitespacesAndNewlines), "master")
    let test = try launch(.test); XCTAssertEqual(test.0, 0, test.1); XCTAssertTrue(test.1.contains("CLI_STARTED\ntest\ntest2"))
    let master = try launch(.master); XCTAssertEqual(master.0, 0, master.1); XCTAssertTrue(master.1.contains("CLI_STARTED\nmaster\nmaster1"))
    // Checkout fails on conflicting local edits; do not pull or start CLI.
    try "local edits".write(to: work.appendingPathComponent("value"), atomically: true, encoding: .utf8)
    let blocked = try launch(.test); XCTAssertNotEqual(blocked.0, 0); XCTAssertFalse(blocked.1.contains("CLI_STARTED"))
    XCTAssertEqual(try String(contentsOf: work.appendingPathComponent("value"), encoding: .utf8), "local edits")
    try git(["restore", "value"], at: work)
    try git(["remote", "set-url", "origin", base.appendingPathComponent("missing.git").path], at: work)
    let pullFailed = try launch(.master); XCTAssertNotEqual(pullFailed.0, 0); XCTAssertFalse(pullFailed.1.contains("CLI_STARTED"))
    let child = work.appendingPathComponent("not-repo-root"); try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let wrongDirectory = try launch(.test, at: child); XCTAssertNotEqual(wrongDirectory.0, 0); XCTAssertFalse(wrongDirectory.1.contains("CLI_STARTED"))
  }
  func testTerminalAppleScriptsCreateTabsInCurrentWindow() throws {
    let terminal = CLILaunchPlan.appleScript(for: .terminal)
    XCTAssertTrue(terminal.contains("do script commandText in front window"))
    XCTAssertTrue(terminal.contains("if (count of windows) is 0 then"))
    XCTAssertFalse(terminal.contains("create window"))

    let iterm = CLILaunchPlan.appleScript(for: .iterm)
    XCTAssertTrue(iterm.contains("create tab with default profile"))
    XCTAssertTrue(iterm.contains("tell current session of newTab"))
    XCTAssertTrue(iterm.contains("create window with default profile"))
    XCTAssertTrue(iterm.contains("set newWindow to (create window with default profile)"))

    let ghostty = CLILaunchPlan.appleScript(for: .ghostty)
    XCTAssertTrue(ghostty.contains("new tab in front window"))
    XCTAssertTrue(ghostty.contains("set newWindow to new window"))
    XCTAssertTrue(ghostty.contains("focused terminal of newTab"))
    XCTAssertTrue(ghostty.contains("input text commandText to targetTerminal"))
    XCTAssertTrue(ghostty.contains("send key \"enter\" to targetTerminal"))
    XCTAssertFalse(ghostty.contains("-n"))
    XCTAssertFalse(ghostty.contains("open -b"))
  }
  func testSettingsMigrationAndPersistence() async throws {
    let data = try temp()
    let s = try ProjectStore(directory: data)
    let initial = try await s.setting("default_terminal"); XCTAssertEqual(initial, "TERMINAL")
    let db = try SQLiteConnection(path: data.appendingPathComponent("project_manager.sqlite").path)
    try db.run("DELETE FROM app_settings WHERE key IN ('default_terminal','default_cli','custom_cli_command')")
    let migrated = try ProjectStore(directory: data)
    let defaultCLI = try await migrated.setting("default_cli"); XCTAssertEqual(defaultCLI, "SHELL")
    try await migrated.setSetting("default_cli", "CLAUDE")
    try await migrated.setSetting("default_terminal", "ITERM2")
    let reopened = try ProjectStore(directory: data)
    let cli = try await reopened.setting("default_cli"), terminal = try await reopened.setting("default_terminal")
    XCTAssertEqual(cli,"CLAUDE"); XCTAssertEqual(terminal,"ITERM2")
    try await reopened.setSetting("default_terminal", "GHOSTTY")
    let ghosttyStore = try ProjectStore(directory: data)
    let ghostty = try await ghosttyStore.setting("default_terminal")
    XCTAssertEqual(ghostty, "GHOSTTY")
  }
  func testRepositoryShortcutsHideMissingTools() {
    XCTAssertEqual(RepositoryToolAvailability().shortcuts(isRepository: true), [.terminal])
    let all = RepositoryToolAvailability(gitExecutable: "/opt/homebrew/bin/git", sourceTree: true, idea: true)
    XCTAssertEqual(all.shortcuts(isRepository: true), [.terminal, .test, .master, .sourceTree, .idea])
    XCTAssertEqual(all.shortcuts(isRepository: false), [.terminal])
    XCTAssertEqual(RepositoryToolAvailability(idea: true).shortcuts(isRepository: true), [.terminal, .idea])
  }

  func testExplicitGitPathIsQuoted() throws {
    let command = try CLILaunchPlan.command(directory: URL(fileURLWithPath: "/tmp/project"), client: .shell, mode: .test, gitExecutable: "/custom path/git")
    XCTAssertTrue(command.contains("'/custom path/git' checkout 'test' --"))
    XCTAssertTrue(command.contains("'/custom path/git' pull"))
  }
}
