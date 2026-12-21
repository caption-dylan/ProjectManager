import Foundation
import XCTest
@testable import PMCore

final class GitPullTests: XCTestCase {
  func testBranchFeedbackIsIndependentAndSerializesOneRepository() {
    var progress = GitPullProgress()
    XCTAssertTrue(progress.begin(repositoryID: 1, mode: .test))
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .test), .running)
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .master), .idle)
    XCTAssertFalse(progress.begin(repositoryID: 1, mode: .master))
    XCTAssertTrue(progress.begin(repositoryID: 2, mode: .master))
    progress.finish(repositoryID: 1, mode: .test, succeeded: true)
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .test), .success)
    XCTAssertFalse(progress.isRunning(repositoryID: 1))
    XCTAssertTrue(progress.begin(repositoryID: 1, mode: .master))
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .test), .success)
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .master), .running)
    progress.finish(repositoryID: 1, mode: .master, succeeded: false)
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .master), .failure)
    XCTAssertEqual(progress.status(repositoryID: 2, mode: .master), .running)
    XCTAssertTrue(progress.begin(repositoryID: 1, mode: .master))
    XCTAssertEqual(progress.status(repositoryID: 1, mode: .master), .running)
    XCTAssertFalse(progress.begin(repositoryID: 3, mode: .current))
  }

  func testDirectPullBothBranchesAndFailureStops() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    func git(_ args: [String], at directory: URL) throws -> String {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      process.currentDirectoryURL = directory
      process.arguments = args
      let output = Pipe()
      process.standardOutput = output
      process.standardError = output
      try process.run()
      output.fileHandleForWriting.closeFile()
      let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      process.waitUntilExit()
      XCTAssertEqual(process.terminationStatus, 0, result)
      return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let remote = base.appendingPathComponent("remote.git")
    let source = base.appendingPathComponent("source")
    let root = base.appendingPathComponent("root")
    let work = root.appendingPathComponent("Demo/Demo-api")
    _ = try git(["init", "--bare", remote.path], at: base)
    _ = try git(["clone", remote.path, source.path], at: base)
    _ = try git(["config", "user.name", "Test"], at: source)
    _ = try git(["config", "user.email", "test@example.com"], at: source)
    _ = try git(["checkout", "-b", "master"], at: source)
    try "master".write(to: source.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    _ = try git(["add", "."], at: source)
    _ = try git(["commit", "-m", "initial"], at: source)
    _ = try git(["push", "-u", "origin", "master"], at: source)
    _ = try git(["checkout", "-b", "test"], at: source)
    try "test".write(to: source.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    _ = try git(["commit", "-am", "test"], at: source)
    _ = try git(["push", "-u", "origin", "test"], at: source)
    try FileManager.default.createDirectory(at: work.deletingLastPathComponent(), withIntermediateDirectories: true)
    _ = try git(["clone", remote.path, work.path], at: base)
    let store = try ProjectStore(directory: base.appendingPathComponent("data"))
    _ = try await store.scan(root: root)
    let projects = try await store.projects()
    let project = try XCTUnwrap(projects.first)
    let repository = try XCTUnwrap(project.repositories.first)
    try GitPull.run(project: project, repository: repository, mode: .test, executable: "/usr/bin/git")
    XCTAssertEqual(try git(["branch", "--show-current"], at: work), "test")
    // Advance the remote after cloning to verify the shortcut actually pulls.
    try "test updated".write(to: source.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    _ = try git(["commit", "-am", "update"], at: source)
    _ = try git(["push"], at: source)
    try GitPull.run(project: project, repository: repository, mode: .test, executable: "/usr/bin/git")
    XCTAssertEqual(try String(contentsOf: work.appendingPathComponent("version")), "test updated")
    try GitPull.run(project: project, repository: repository, mode: .master, executable: "/usr/bin/git")
    XCTAssertEqual(try git(["branch", "--show-current"], at: work), "master")
    try "uncommitted".write(to: work.appendingPathComponent("version"), atomically: true, encoding: .utf8)
    XCTAssertThrowsError(try GitPull.run(project: project, repository: repository, mode: .test, executable: "/usr/bin/git"))
    XCTAssertEqual(try git(["branch", "--show-current"], at: work), "master")
    XCTAssertEqual(try String(contentsOf: work.appendingPathComponent("version")), "uncommitted")
    XCTAssertThrowsError(try GitPull.run(project: project, repository: repository, mode: .current, executable: "/usr/bin/git"))
  }
}
