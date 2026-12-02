import Foundation
import XCTest
@testable import PMCore

final class MultipleRepositoryTests: XCTestCase {
  private let urls = [
    "https://git.example.com/team/demo-api.git",
    "https://git.example.com/team/demo-agent-api.git",
    "https://git.example.com/team/demo-super-admin-api.git",
    "git@git.example.com:team/demo-agent-admin-api.git",
  ]

  private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }
    return u
  }

  private func raw(_ addresses: [String]) -> String {
    "#Git\n" + addresses.joined(separator: "\n")
  }

  func testDynamicSlotsAndReorderedImport() throws {
    let first = ImportParser.parse(raw(urls))
    XCTAssertTrue(first.warnings.isEmpty)
    XCTAssertEqual(Set(first.draft.git.values), Set(urls))
    XCTAssertEqual(first.draft.git.keys.filter { $0.category == .api }.count, 2)
    XCTAssertEqual(first.draft.git.keys.filter { $0.category == .admin }.count, 2)
    for slot in first.draft.git.keys { XCTAssertEqual(RepoType(rawValue: slot.rawValue), slot) }
    let next = ImportParser.parse(raw(Array(urls.reversed())), preserving: first.draft)
    XCTAssertEqual(next.draft.git, first.draft.git)
    XCTAssertTrue(next.warnings.isEmpty)
    var draft = next.draft
    for n in 1...20 {
      XCTAssertTrue(draft.addGitURL("https://git.example.com/team/backend-\(n)-api.git", preserving: draft.repositoryIdentity))
    }
    XCTAssertEqual(draft.git.count, 24)
    XCTAssertFalse(draft.addGitURL(urls[0], preserving: draft.repositoryIdentity))
    XCTAssertFalse(draft.addGitURL("https://another.example.com/team/demo-api.git", preserving: draft.repositoryIdentity))
    XCTAssertEqual(ProjectCardLayout.buildHeight(rows: 4), 192)
  }

  func testSaveCloneTargetsExportAndJenkinsBindings() async throws {
    let root = try temp()
    let store = try ProjectStore(directory: try temp())
    _ = try await store.scan(root: root)
    let jenkins = """

      #Jenkins
      https://ci.example.com/view/demo/
      demo-api origin/test
      demo-agent-api
      demo-super-admin-api
      demo-agent-admin-api
      admin
      fake-ci-password
      """
    var d = ImportParser.parse(raw(urls) + "\n" + jenkins).draft
    d.name = "Demo"; d.folder = "Demo"
    let id = try await store.save(d)
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.git, d.git)
    let bindings = try await store.bindings(projectID: id)
    XCTAssertEqual(bindings.count, 4)
    for b in bindings {
      XCTAssertEqual(RepoType.name(from: try XCTUnwrap(saved.git[b.type])), b.name)
    }
    let p = try await store.projects()
    XCTAssertEqual(p.first?.repositories.count, 4)
    var targets = Set<String>()
    for (type, url) in d.git {
      let (target, savedURL) = try await store.prepareClone(projectID: id, type: type)
      XCTAssertEqual(savedURL, url)
      XCTAssertEqual(target.lastPathComponent, RepoType.name(from: url))
      XCTAssertTrue(targets.insert(target.path).inserted)
      try await store.finishClone(projectID: id, type: type, error: "synthetic test; no network")
    }
    let configuration = try await store.exportConfiguration(projectID: id, scope: .all)
    let portable = try ConfigurationImport.decode(configuration)
    let destination = try ProjectStore(directory: try temp())
    let preview = try await destination.previewConfigurationImport(portable)
    _ = try await destination.importConfiguration(portable, confirmed: preview)
    let newProjects = try await destination.projects()
    let otherID = try XCTUnwrap(newProjects.first?.id)
    let restored = try await destination.draft(projectID: otherID)
    XCTAssertEqual(restored.git, d.git)
    let restoredBindings = try await destination.bindings(projectID: otherID)
    XCTAssertEqual(Set(restoredBindings.map(\.type)), Set(bindings.map(\.type)))
  }

  func testScopedJenkinsMatchingDoesNotGuessAmbiguousRepository() throws {
    let d = ImportParser.parse(raw(urls)).draft
    let r = ImportParser.parseWebResources("""
      #Jenkins
      https://ci.example.com/view/demo/
      demo-agent-api
      demo-api
      admin
      fake-password
      """, projectName: "Demo", scope: .jenkins, repositoryIdentity: d.repositoryIdentity)
    let jobs = try XCTUnwrap(r.draft.servers.first).importedJobs
    XCTAssertEqual(Set(jobs.compactMap(\.type)).count, 2)
    XCTAssertEqual(jobs.first?.type, RepoType.named("demo-agent-api"))
    XCTAssertEqual(jobs.last?.type, .api)
    XCTAssertNil(RepoType.jobSlot(name: "unrelated-api", git: d.repositoryIdentity))
  }
}
