import Foundation
import XCTest
@testable import PMCore

final class ManualGitBindingTests: XCTestCase {
  private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }
    return u.resolvingSymlinksInPath()
  }
  private func git(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["init", "-q", url.path]; p.standardOutput = FileHandle.nullDevice
    try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
  }
  func testConfigOnlyExternalBindingAndReopen() async throws {
    let data = try temp(), outside = try temp(), root = try temp()
    let api = outside.appendingPathComponent("unrelated 名称 ' backend")
    let admin = outside.appendingPathComponent("different admin checkout")
    try git(api); try git(admin)
    let store = try ProjectStore(directory: data)
    var d = ProjectDraft(); d.name = "显示名称"; d.folder = "local-project"
    d.git[.api] = "https://git.example.com/different-api.git"
    d.manualGitPaths = [.api: api.path, .admin: admin.path]
    let id = try await store.save(d)
    _ = try await store.scan(root: root)
    let reopened = try ProjectStore(directory: data)
    let all = try await reopened.projects(); let p = try XCTUnwrap(all.first { $0.id == id })
    XCTAssertEqual(p.state, "UNLINKED")
    XCTAssertEqual(p.repositories.count, 2)
    for (type, url) in [(RepoType.api, api), (.admin, admin)] {
      let r = try XCTUnwrap(p.repositories.first { $0.type == type })
      XCTAssertEqual(r.manualPath, url.path); XCTAssertEqual(r.status, "SUCCESS")
      XCTAssertEqual(try CLILaunchPlan.directory(project: p, repository: r).path, url.path)
    }
    let loaded = try await reopened.draft(projectID: id)
    XCTAssertEqual(loaded.manualGitPaths, d.manualGitPaths)
    let imported = ImportParser.parse("#Git\nhttps://git.example.com/new-api.git", preserving: loaded).draft
    XCTAssertEqual(imported.manualGitPaths, d.manualGitPaths)
    XCTAssertEqual(imported.git[.api], "https://git.example.com/new-api.git")
    try await reopened.save(imported, projectID: id)
    let after = try await reopened.draft(projectID: id)
    XCTAssertEqual(after.manualGitPaths, d.manualGitPaths)
  }
  func testManualPrecedenceClearAndMissingNeverClone() async throws {
    let data = try temp(), root = try temp(), outside = try temp()
    let auto = root.appendingPathComponent("Demo/Demo-api"), manual = outside.appendingPathComponent("different")
    try git(auto); try git(manual)
    let store = try ProjectStore(directory: data); _ = try await store.scan(root: root)
    let initial = try await store.projects(); let id = try XCTUnwrap(initial.first?.id)
    var d = try await store.draft(projectID: id); d.git[.api] = "https://git.example.com/other-api.git"
    d.manualGitPaths[.api] = manual.path
    try await store.save(d, projectID: id, section: .git)
    _ = try await store.scan(root: root)
    let bound = try await store.projects(); XCTAssertEqual(bound.first?.repositories.first?.effectivePath, manual.path)
    try FileManager.default.removeItem(at: manual)
    _ = try await store.scan(root: root)
    let missing = try await store.projects(); let p = try XCTUnwrap(missing.first); let r = try XCTUnwrap(p.repositories.first)
    XCTAssertEqual(r.manualPath, manual.path); XCTAssertEqual(r.status, "MISSING")
    XCTAssertThrowsError(try CLILaunchPlan.directory(project: p, repository: r))
    do { _ = try await store.prepareClone(projectID: id, type: .api); XCTFail("must not clone") } catch {}
    // Unchanged unavailable path can be saved, even when other fields are edited.
    try await store.save(d, projectID: id, section: .git)
    d.manualGitPaths.removeAll(); try await store.save(d, projectID: id, section: .git)
    _ = try await store.scan(root: root)
    let cleared = try await store.projects(); let cp = try XCTUnwrap(cleared.first); let cr = try XCTUnwrap(cp.repositories.first)
    XCTAssertTrue(cr.manualPath.isEmpty); XCTAssertEqual(try CLILaunchPlan.directory(project: cp, repository: cr).path, auto.path)
  }
  func testInvalidBindingAndScopedSave() async throws {
    let data = try temp(), root = try temp(), repo = root.appendingPathComponent("repo")
    try git(repo)
    let child = repo.appendingPathComponent("child"); try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    XCTAssertThrowsError(try ProjectPaths.manualRepositoryPath(child.path))
    XCTAssertThrowsError(try ProjectPaths.manualRepositoryPath("relative/path"))
    let store = try ProjectStore(directory: data)
    var d = ProjectDraft(); d.name = "Demo"; d.folder = "Demo"; d.manualGitPaths[.api] = repo.path
    let id = try await store.save(d)
    d.manualGitPaths[.admin] = repo.path
    do { try await store.save(d, projectID: id, section: .git); XCTFail("duplicate") } catch {}
    d.manualGitPaths = [.api: child.path]
    do { try await store.save(d, projectID: id, section: .git); XCTFail("invalid") } catch {}
    try await store.save(d, projectID: id, section: .general)
    let after = try await store.draft(projectID: id); XCTAssertEqual(after.manualGitPaths, [.api: repo.path])
    try FileManager.default.removeItem(at: repo)
    let replacement = try temp(); try git(replacement)
    try FileManager.default.createSymbolicLink(at: repo, withDestinationURL: replacement)
    XCTAssertEqual(ProjectPaths.manualRepositoryStatus(repo.path), "MISSING")
  }
}
