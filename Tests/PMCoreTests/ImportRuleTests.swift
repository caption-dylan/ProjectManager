import XCTest
@testable import PMCore

final class ImportRuleTests: XCTestCase {
  func testOnlyExactGitSuffixes() {
    let r = ImportParser.parse("""
    #Git
    https://git.example.com/demo-h5.git
    https://git.example.com/demo-api
    ssh://git@git.example.com/team/demo-admin-api
    git@git.example.com:team/demo-other.git
    https://git.example.com/team/demo-api.git?ref=test
    https://git.example.com/team/demo-api.git
    git@git.example.com:team/demo-admin-api.git
    #API
    https://git.example.com/unrelated.git
    #访问地址
    https://demo-api.example.com
    https://git.example.com/demo-ui.git
    """)
    XCTAssertEqual(r.draft.git.count, 2)
    XCTAssertEqual(r.draft.git[.api], "https://git.example.com/team/demo-api.git")
    XCTAssertEqual(r.draft.git[.admin], "git@git.example.com:team/demo-admin-api.git")
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["API"])
    XCTAssertTrue(r.warnings.isEmpty)
  }

  func testAdminAPIWinsOverThinkPHP() {
    let r = ImportParser.parse("""
    https://demo-test-admin-api.example.com
    https://demo-admin-api.example.com
    https://demo-api.example.com
    https://demo-test-admin.example.com
    admin
    secret
    https://demo-test-admin-ui.example.com
    admin
    secret
    """)
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["ADMIN_API", "ADMIN_API", "API", "THINKPHP_ADMIN", "RUOYI_ADMIN"])
  }

  private let multiJobText = """
    #jenkins
    http://jenkins.example.com:8082/view/agentquant/
    agentquant-api  origin/test
    agentquant-admin-api
    admin
    demo%5Ysecret$
    """

  func testInlineBranchAndNoBranchJob() throws {
    let r = ImportParser.parse(multiJobText)
    XCTAssertEqual(r.draft.servers.count, 1)
    let server = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(server.username, "admin")
    XCTAssertEqual(server.password, "demo%5Ysecret$")
    XCTAssertEqual(server.importedJobs.map(\.name), ["agentquant-api", "agentquant-admin-api"])
    XCTAssertEqual(server.importedJobs.map(\.type), [.api, .admin])
    XCTAssertEqual(server.importedJobs.map(\.branchEnabled), [true, false])
    XCTAssertEqual(server.importedJobs.map(\.preserveBranchWhenMissing), [false, false])
    XCTAssertEqual(server.importedJobs[0].branchParameter, "git_branch")
    XCTAssertEqual(server.importedJobs[0].branchPrefix, "origin/")
    XCTAssertFalse(r.warnings.joined().contains(server.password))
  }

  func testInlineBranchWithTabAndSeparateBranch() throws {
    let r = ImportParser.parse("""
    #Jenkins
    https://jenkins.example.com/view/demo/
    demo-api\torigin/test
    demo-admin-api
    test
    admin
    secret
    """)
    let jobs = try XCTUnwrap(r.draft.servers.first?.importedJobs)
    XCTAssertEqual(jobs.map(\.branchEnabled), [true, true])
    XCTAssertEqual(jobs.map(\.branchPrefix), ["origin/", ""])
    XCTAssertEqual(jobs.map(\.branchParameter), ["git_branch", "BRANCH"])
  }

  func testReimportMixedJobsExplicitlyDisablesPreviousBranch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var initial = ImportParser.parse("""
    #Jenkins
    http://jenkins.example.com:8082/view/agentquant/
    agentquant-api
    origin/test
    agentquant-admin-api
    origin/test
    admin
    secret
    """).draft
    initial.name = "Demo"; initial.folder = "Demo"
    let id = try await store.save(initial)
    let before = try await store.bindings(projectID: id)
    XCTAssertEqual(before.count, 2)
    XCTAssertTrue(before.allSatisfy(\.branchEnabled))
    let old = try await store.draft(projectID: id)
    let revised = ImportParser.parse(multiJobText, preserving: old).draft
    _ = try await store.save(revised, projectID: id)
    let bindings = try await store.bindings(projectID: id)
    let api = try XCTUnwrap(bindings.first { $0.type == .api })
    let admin = try XCTUnwrap(bindings.first { $0.type == .admin })
    XCTAssertEqual(Set(bindings.map(\.id)), Set(before.map(\.id)))
    XCTAssertTrue(api.branchEnabled)
    XCTAssertFalse(admin.branchEnabled)
    let script = URL(fileURLWithPath: "/tmp/script")
    let helper = URL(fileURLWithPath: "/tmp/helper")
    XCTAssertTrue(JenkinsProcess(script: script, helper: helper, binding: api, branch: "test").invocationArguments.contains("git_branch=origin/test"))
    XCTAssertFalse(JenkinsProcess(script: script, helper: helper, binding: admin, branch: "test").invocationArguments.contains("--param"))
  }
}
