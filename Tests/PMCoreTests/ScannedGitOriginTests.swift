import Foundation
import XCTest
@testable import PMCore

final class ScannedGitOriginTests: XCTestCase {
  private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }; return u
  }
  private func git(_ dir: URL, _ args: [String]) throws {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", dir.path] + args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit(); guard p.terminationStatus == 0 else { throw PMError("test git failed") }
  }
  private func repo(_ dir: URL, _ origin: String? = nil) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try git(dir, ["init", "-q"]); if let origin { try git(dir, ["remote", "add", "origin", origin]) }
  }
  private func file(_ origin: String) throws -> ConfigurationImport {
    var d = ProjectDraft(); d.name = "Imported"; d.git[.api] = origin
    var r = DBResource(); r.host = "db.example.com"; r.port = 3306; d.databases = [r]
    return try ConfigurationImport.decode(ConfigurationExport.encode([ConfigurationExport.project(d, bindings: [], scope: .test)], scope: .test))
  }
  func testScanAndImportDifferentNames() async throws {
    let root = try temp(), store = try ProjectStore(directory: temp())
    let api = "git@git.example.com:team/remote-api.git", admin = "https://git.example.com/team/remote-admin-api.git"
    try repo(root.appendingPathComponent("LocalFolder/unrelated-api"), api)
    try repo(root.appendingPathComponent("LocalFolder/other-admin-api"), admin)
    _ = try await store.scan(root: root)
    let before = try await store.projects(); let p = try XCTUnwrap(before.first)
    let d = try await store.draft(projectID: p.id); XCTAssertEqual(d.git, [.api: api, .admin: admin])
    let f = try file(api), preview = try await store.previewConfigurationImport(f)
    XCTAssertEqual(preview.overwriteCount, 1); XCTAssertEqual(preview.createCount, 0)
    _ = try await store.importConfiguration(f, confirmed: preview)
    let after = try await store.projects(); XCTAssertEqual(after.count, 1); XCTAssertEqual(after.first?.id, p.id)
    XCTAssertEqual(after.first?.name, "Imported"); XCTAssertEqual(after.first?.folder, "LocalFolder")
    XCTAssertEqual(after.first?.repositories.first { $0.type == .api }?.path, "LocalFolder/unrelated-api")
  }
  func testLegacyFallbackAndStalePreview() async throws {
    let root = try temp(), store = try ProjectStore(directory: temp())
    let path = root.appendingPathComponent("Legacy/demo-api"), origin = "https://git.example.com/team/demo-api.git"
    try repo(path); _ = try await store.scan(root: root)
    let before = try await store.projects(); let id = try XCTUnwrap(before.first?.id)
    XCTAssertEqual(before.first?.repositories.first?.gitURL, "")
    try git(path, ["remote", "add", "origin", origin])
    let f = try file(origin), preview = try await store.previewConfigurationImport(f)
    XCTAssertEqual(preview.rows.first?.existingID, id)
    let d = try await store.draft(projectID: id); XCTAssertTrue(d.git.isEmpty)
    try git(path, ["remote", "set-url", "origin", "https://git.example.com/different-api.git"])
    do { _ = try await store.importConfiguration(f, confirmed: preview); XCTFail("stale") } catch {}
    try git(path, ["remote", "set-url", "origin", origin]); _ = try await store.importConfiguration(f, confirmed: preview)
    let after = try await store.projects(); XCTAssertEqual(after.count, 1); XCTAssertEqual(after.first?.id, id)
  }
  func testWorktreeAndSavedAddressPrecedence() async throws {
    let root = try temp(), outside = try temp(), store = try ProjectStore(directory: temp())
    let origin = "https://git.example.com/team/worktree-api.git"
    try repo(outside, origin); try git(outside, ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "initial"])
    let parent = root.appendingPathComponent("Worktree"); try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let wt = parent.appendingPathComponent("local-api"); try git(outside, ["worktree", "add", "--detach", wt.path])
    var isDir: ObjCBool = false; XCTAssertTrue(FileManager.default.fileExists(atPath: wt.appendingPathComponent(".git").path, isDirectory: &isDir)); XCTAssertFalse(isDir.boolValue)
    _ = try await store.scan(root: root)
    let ps = try await store.projects(); let id = try XCTUnwrap(ps.first?.id)
    var d = try await store.draft(projectID: id); XCTAssertEqual(d.git[.api], origin)
    d.git[.api] = "https://git.example.com/explicit-api.git"; try await store.save(d, projectID: id, section: .git)
    _ = try await store.scan(root: root); let after = try await store.draft(projectID: id); XCTAssertEqual(after.git, d.git)
    let preview = try await store.previewConfigurationImport(file(origin)); XCTAssertEqual(preview.createCount, 1)
  }
  func testLocalOriginNoOriginAndMultipleRepositoryDiscovery() async throws {
    let root = try temp(), store = try ProjectStore(directory: temp())
    let origin = "https://git.example.com/second-api.git"
    try repo(root.appendingPathComponent("Demo/first-api"), "/local/only.git"); try repo(root.appendingPathComponent("Demo/second-api"), origin)
    try repo(root.appendingPathComponent("Demo/no-origin-admin-api")); _ = try await store.scan(root: root)
    let ps = try await store.projects(); let id = try XCTUnwrap(ps.first?.id)
    let before = try await store.draft(projectID: id)
    let second = try XCTUnwrap(RepoType.named("second-api"))
    XCTAssertEqual(before.git, [second: origin])
    XCTAssertEqual(before.repositoryNames.count, 3)
    XCTAssertEqual(ps.first?.state, "PRESENT")
    XCTAssertEqual(ps.first?.repositories.first { $0.type == .api }?.path, "Demo/first-api")
    XCTAssertEqual(ps.first?.repositories.first { $0.type == second }?.path, "Demo/second-api")
    do {
      try await store.chooseRepository(projectID: id, type: .api, relative: "Demo/second-api")
      XCTFail("A working tree already assigned to another slot must not be reused")
    } catch {}
    _ = try await store.scan(root: root)
    let after = try await store.draft(projectID: id)
    XCTAssertEqual(after.git, before.git)
  }
  func testAmbiguousDiscoveredOriginsRejected() async throws {
    let root = try temp(), store = try ProjectStore(directory: temp()), origin = "https://git.example.com/shared-api.git"
    try repo(root.appendingPathComponent("A/a-api"), origin); try repo(root.appendingPathComponent("B/b-api"), origin)
    _ = try await store.scan(root: root)
    do { _ = try await store.previewConfigurationImport(file(origin)); XCTFail("ambiguous") } catch {}
    let after = try await store.projects(); XCTAssertEqual(after.count, 2)
  }
}
