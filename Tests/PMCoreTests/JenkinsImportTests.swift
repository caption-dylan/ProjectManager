import XCTest
@testable import PMCore

final class JenkinsImportTests: XCTestCase {
  func testThreeUnbranchedJobsWithPunctuationCredentials() throws {
    let raw = """
    #测试 Jenkins
    http://ci.example.com:8082/view/demo/
    demo-api
    demo-admin-api
    demo-agent-api
    admin
    example#P=Q&,R@7#
    """
    let extra = try XCTUnwrap(RepoType.named("demo-agent-api"))
    for identity: [RepoType: String] in [[:], [.api: "https://git.example.com/demo-api.git", .admin: "https://git.example.com/demo-admin-api.git"], [.api: "https://git.example.com/demo-api.git", .admin: "https://git.example.com/demo-admin-api.git", extra: "https://git.example.com/demo-agent-api.git"]] {
      let result = ImportParser.parseWebResources(raw, projectName: "Demo", scope: .jenkins, repositoryIdentity: identity)
      let server = try XCTUnwrap(result.draft.servers.first)
      XCTAssertEqual(server.baseURL, "http://ci.example.com:8082")
      XCTAssertEqual(server.viewURL, "http://ci.example.com:8082/view/demo/")
      XCTAssertEqual(server.username, "admin")
      XCTAssertEqual(server.password, "example#P=Q&,R@7#")
      XCTAssertEqual(server.importedJobs.map(\.name), ["demo-api", "demo-admin-api", "demo-agent-api"])
      XCTAssertEqual(server.importedJobs.map(\.type), [.api, .admin, extra])
      XCTAssertTrue(server.importedJobs.allSatisfy { !$0.branchEnabled && !$0.preserveBranchWhenMissing })
      XCTAssertFalse(result.warnings.joined().contains(server.password))
      var draft = ProjectDraft()
      draft.repositoryNames = identity
      _ = ImportParser.appendWebResources(result, to: &draft, scope: .jenkins)
      XCTAssertEqual(draft.servers.first?.importedJobs.map(\.type), [.api, .admin, extra])
    }
  }

  func testAliasesRebindAndReopenWithoutExtraRepositoryRows() async throws {
    let raw = """
    #Git
    https://git.example.com/team/pcuu-api.git
    https://git.example.com/team/pcuu-super-admin-api.git
    https://git.example.com/team/pcuu-agent-admin-api.git
    #测试 Jenkins
    http://ci.example.com:8082/view/pcuu/
    pcuu-api
    pcuu-admin-api
    pcuu-agent-api
    admin
    fake#password=1&
    """
    let result = ImportParser.parse(raw)
    let admin = try XCTUnwrap(RepoType.matching(name: "pcuu-super-admin-api", in: result.draft.repositoryIdentity))
    let agent = try XCTUnwrap(RepoType.matching(name: "pcuu-agent-admin-api", in: result.draft.repositoryIdentity))
    let server = try XCTUnwrap(result.draft.servers.first)
    XCTAssertEqual(server.importedJobs.map(\.type), [.api, admin, agent])
    XCTAssertFalse(result.warnings.contains { $0.contains("无法唯一匹配") })
    var draft = result.draft
    draft.name = "pcuu"; draft.folder = "pcuu"
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    // Simulate a project saved by the previous standalone-slot importer.
    var legacy = draft
    legacy.servers[0].importedJobs[1].type = RepoType.named("pcuu-admin-api")
    legacy.servers[0].importedJobs[2].type = RepoType.named("pcuu-agent-api")
    let id = try await store.save(legacy)
    let oldBindings = try await store.bindings(projectID: id)
    _ = try await store.save(draft, projectID: id)
    let bindings = try await store.bindings(projectID: id)
    XCTAssertEqual(Set(bindings.map(\.id)), Set(oldBindings.map(\.id)))
    XCTAssertEqual(Set(bindings.map(\.type)), Set([.api, admin, agent]))
    let reopened = try await store.draft(projectID: id)
    XCTAssertEqual(Set(reopened.servers.flatMap(\.importedJobs).compactMap(\.type)), Set([.api, admin, agent]))
    let scoped = ImportParser.parseWebResources(String(raw[raw.range(of: "#测试 Jenkins")!.lowerBound...]), projectName: "pcuu", scope: .jenkins, repositoryIdentity: draft.repositoryIdentity)
    var existing = draft
    existing.servers = []
    _ = ImportParser.appendWebResources(scoped, to: &existing, scope: .jenkins)
    XCTAssertEqual(existing.servers.first?.importedJobs.map(\.type), [.api, admin, agent])
    _ = try await store.save(existing, projectID: id)
    let after = try await store.bindings(projectID: id)
    XCTAssertEqual(Set(after.map(\.id)), Set(bindings.map(\.id)))
  }

  func testPositionalJobAndOriginBranch() throws {
    let r = ImportParser.parse("""
    #Jenkins
    http://jenkins.example.com:8082/view/test-demo/
    test-demo-api
    origin/test
    admin
    x%5Y@secret
    """)
    let s = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(s.baseURL, "http://jenkins.example.com:8082")
    XCTAssertEqual(s.viewURL, "http://jenkins.example.com:8082/view/test-demo/")
    XCTAssertEqual(s.username, "admin")
    XCTAssertEqual(s.password, "x%5Y@secret")
    let j = try XCTUnwrap(s.importedJobs.first)
    XCTAssertEqual(j.name, "test-demo-api")
    XCTAssertEqual(j.type, .api)
    XCTAssertTrue(j.branchEnabled)
    XCTAssertEqual(j.branchParameter, "git_branch")
    XCTAssertEqual(j.branchPrefix, "origin/")
    XCTAssertFalse(r.warnings.joined().contains(s.password))
  }
  func testLegacyNoBranchAndMultipleJobs() throws {
    let legacy = ImportParser.parse("#Jenkins\nhttps://jenkins.example.com/view/demo/\nadmin\nsecret")
    XCTAssertEqual(legacy.draft.servers.first?.username, "admin")
    XCTAssertTrue(legacy.draft.servers.first?.importedJobs.isEmpty == true)
    let r = ImportParser.parse("""
    #Jenkins
    https://jenkins.example.com/view/demo/
    folder/demo-api
    test
    folder/demo-admin-api
    admin
    x%5Y@secret
    """)
    let s = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(s.importedJobs.map(\.type), [.api, .admin])
    XCTAssertEqual(s.importedJobs.map(\.branchEnabled), [true, false])
    XCTAssertEqual(s.username, "admin")
    XCTAssertEqual(s.password, "x%5Y@secret")
    XCTAssertEqual(s.importedJobs[0].branchParameter, "BRANCH")
  }
  func testLabeledAndAmbiguousJob() throws {
    let r = ImportParser.parse("""
    Jenkins: https://jenkins.example.com/view/demo/
    password: x%2B
    git_branch: origin/test
    Job Name: deploy-custom
    username: admin
    """)
    let j = try XCTUnwrap(r.draft.servers.first?.importedJobs.first)
    XCTAssertNil(j.type)
    XCTAssertEqual(j.branchParameter, "git_branch")
    XCTAssertEqual(j.branchPrefix, "origin/")
    XCTAssertTrue(r.warnings.contains { $0.contains("类型无法确定") })
    let ambiguous = ImportParser.parse("#Jenkins\nhttps://jenkins.example.com\ndemo-api\nunknown value\nadmin\nsecret")
    XCTAssertEqual(ambiguous.draft.servers.first?.username, "")
    XCTAssertTrue(ambiguous.draft.servers.first?.importedJobs.isEmpty == true)
  }
  func testPersistAndPreserveExistingJob() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var d = ImportParser.parse("#Jenkins\nhttps://jenkins.example.com/view/demo/\ndemo-api\norigin/test\nadmin\nsecret").draft
    d.name = "Demo"; d.folder = "Demo"
    let id = try await store.save(d)
    let rows = try await store.bindings(projectID: id)
    let b = try XCTUnwrap(rows.first)
    XCTAssertEqual(b.wireBranch("test"), "origin/test")
    let process = JenkinsProcess(script: URL(fileURLWithPath: "/tmp/script"), helper: URL(fileURLWithPath: "/tmp/helper"), binding: b, branch: "test")
    XCTAssertTrue(process.invocationArguments.contains("git_branch=origin/test"))
    _ = try await store.saveBinding(projectID: id, serverID: b.serverID, type: .api, name: b.name, branchEnabled: true, branchParameter: "git_branch", parameters: [JenkinsParameter(name: "ENV", value: "test")], branchPrefix: "origin/")
    let old = try await store.draft(projectID: id)
    let reimport = ImportParser.parse("#Jenkins\nhttps://jenkins.example.com/view/new/\ndemo-api\nadmin\nnew%secret", preserving: old).draft
    _ = try await store.save(reimport, projectID: id)
    let after = try await store.bindings(projectID: id)
    XCTAssertEqual(after.first?.id, b.id)
    XCTAssertEqual(after.first?.parameters.first?.name, "ENV")
    XCTAssertEqual(after.first?.wireBranch("test"), "origin/test")
    XCTAssertEqual(after.first?.server.password, "new%secret")
    var invalid = reimport
    invalid.name = "Should rollback"
    invalid.servers[0].importedJobs.append(invalid.servers[0].importedJobs[0])
    do { _ = try await store.save(invalid, projectID: id); XCTFail("Expected duplicate rejection") } catch {}
    let p = try await store.projects()
    XCTAssertEqual(p.first?.name, "Demo")
  }
}
