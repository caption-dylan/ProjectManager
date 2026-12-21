import Foundation
import XCTest
@testable import PMCore

final class RepositoryVisibilityTests: XCTestCase {
  func testRemovalSurvivesScanReopenAndCanBeAddedAgain() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("root")
    let data = base.appendingPathComponent("data")
    for name in ["Demo-api", "second-api", "Demo-admin-api"] {
      let directory = root.appendingPathComponent("Demo/" + name)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      for args in [["init", "-q"], ["remote", "add", "origin", "https://git.example.com/" + name + ".git"]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + args
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
      }
    }
    let store = try ProjectStore(directory: data)
    _ = try await store.scan(root: root)
    let initial = try await store.projects()
    let project = try XCTUnwrap(initial.first)
    let named = try XCTUnwrap(RepoType.named("second-api"))
    var draft = try await store.draft(projectID: project.id)
    for type in [RepoType.api, named] {
      draft.git.removeValue(forKey: type)
      draft.repositoryNames.removeValue(forKey: type)
      draft.removedRepositoryTypes.insert(type)
    }
    try await store.save(draft, projectID: project.id, section: .git)
    _ = try await store.scan(root: root)
    let reopened = try ProjectStore(directory: data)
    _ = try await reopened.scan(root: root)
    let projects = try await reopened.projects()
    XCTAssertEqual(projects.first?.repositories.map(\.type), [.admin])
    XCTAssertEqual(projects.first?.hiddenRepositoryTypes, [.api, named])
    var saved = try await reopened.draft(projectID: project.id)
    XCTAssertNil(saved.git[.api])
    XCTAssertNil(saved.repositoryNames[named])
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Demo/Demo-api/.git").path))
    XCTAssertTrue(saved.addGitURL("https://git.example.com/Demo-api.git"))
    try await reopened.save(saved, projectID: project.id, section: .git)
    _ = try await reopened.scan(root: root)
    let restored = try await reopened.project(projectID: project.id)
    XCTAssertEqual(Set(restored?.repositories.map(\.type) ?? []), [.api, .admin])
    XCTAssertEqual(restored?.repositories.first { $0.type == .api }?.status, "SUCCESS")
  }

  func testGeneralSaveDoesNotRemoveRepositories() async throws {
    let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: data) }
    let store = try ProjectStore(directory: data)
    var draft = ProjectDraft()
    draft.name = "Demo"
    draft.folder = "Demo"
    draft.git[.api] = "https://git.example.com/Demo-api.git"
    let id = try await store.save(draft)
    draft.removedRepositoryTypes.insert(.api)
    draft.git.removeAll()
    try await store.save(draft, projectID: id, section: .general)
    let saved = try await store.project(projectID: id)
    XCTAssertEqual(saved?.repositories.count, 1)
  }
}
