import Foundation
import XCTest
@testable import PMCore

final class ProjectArchiveTests: XCTestCase {
  private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }
  private func add(_ name: String, to store: ProjectStore) async throws -> Int64 {
    var d = ProjectDraft()
    d.name = name
    d.folder = name
    d.git[.api] = "https://git.example.com/\(name)-api.git"
    return try await store.save(d)
  }
  func testSortAndRestore() async throws {
    let store = try ProjectStore(directory: directory())
    let a = try await add("Alpha", to: store)
    let b = try await add("beta", to: store)
    let c = try await add("Charlie", to: store)
    var projects = try await store.projects()
    XCTAssertEqual(projects.map(\.id), [a,b,c])
    XCTAssertTrue(projects.allSatisfy { !$0.isArchived })
    try await store.setArchived(projectID: b, archived: true)
    try await store.setArchived(projectID: a, archived: true)
    projects = try await store.projects()
    XCTAssertEqual(projects.map(\.id), [c,a,b])
    XCTAssertEqual(projects.map(\.isArchived), [false,true,true])
    try await store.setArchived(projectID: a, archived: false)
    projects = try await store.projects()
    XCTAssertEqual(projects.map(\.id), [a,c,b])
  }
  func testPersistenceScanAndEdit() async throws {
    let data = try directory()
    let root = try directory()
    let store = try ProjectStore(directory: data)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Alpha/Alpha-api/.git"), withIntermediateDirectories: true)
    _ = try await store.scan(root: root)
    let initial = try await store.projects()
    let id = try XCTUnwrap(initial.first?.id)
    var draft = try await store.draft(projectID: id)
    draft.git[.api] = "https://git.example.com/alpha-api.git"
    try await store.save(draft, projectID: id)
    try await store.setArchived(projectID: id, archived: true)
    _ = try await store.scan(root: root)
    draft = try await store.draft(projectID: id)
    draft.name = "Edited"
    try await store.save(draft, projectID: id)
    let reopened = try ProjectStore(directory: data)
    let projects = try await reopened.projects()
    let p = try XCTUnwrap(projects.first)
    XCTAssertEqual(p.id, id)
    XCTAssertTrue(p.isArchived)
    XCTAssertEqual(p.name, "Edited")
    XCTAssertEqual(p.state, "PRESENT")
    XCTAssertEqual(p.repositories.first?.gitURL, draft.git[.api])
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Alpha/Alpha-api/.git").path))
  }
  func testMigrationFromV1V2AndV3() async throws {
    for version in [1,2,3] {
      let data = try directory()
      let store = try ProjectStore(directory: data)
      let id = try await add("Existing", to: store)
      let db = try SQLiteConnection(path: data.appendingPathComponent("project_manager.sqlite").path)
      try db.executeScript("ALTER TABLE project_repository DROP COLUMN is_hidden;")
      try db.executeScript("ALTER TABLE project_repository DROP COLUMN manual_path;")
      if version < 3 { try db.executeScript("DROP INDEX idx_project_archive_name; ALTER TABLE project DROP COLUMN is_archived;") }
      if version == 1 { try db.executeScript("ALTER TABLE jenkins_job DROP COLUMN branch_prefix;") }
      try db.executeScript("PRAGMA user_version=\(version);")
      let upgraded = try ProjectStore(directory: data)
      let projects = try await upgraded.projects()
      XCTAssertEqual(projects.first?.id, id)
      XCTAssertEqual(projects.first?.isArchived, false)
      XCTAssertEqual(projects.first?.repositories.first?.gitURL, "https://git.example.com/Existing-api.git")
      XCTAssertEqual(try db.rows("PRAGMA user_version").first?.n("user_version"), 6)
      XCTAssertTrue(try db.rows("PRAGMA foreign_key_check").isEmpty)
    }
  }
  func testUnknownProjectRejected() async throws {
    let store = try ProjectStore(directory: directory())
    do {
      try await store.setArchived(projectID: 999, archived: true)
      XCTFail("Missing project should be rejected")
    } catch { XCTAssertEqual(error.localizedDescription, "项目不存在") }
  }
}
