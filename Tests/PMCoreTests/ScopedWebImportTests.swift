import XCTest
@testable import PMCore

final class ScopedWebImportTests: XCTestCase {
  func testEndpointsFilterAndEnvironment() throws {
    let r = ImportParser.parseWebResources("""
      https://demo-admin-api.example.com
      #若依
      https://demo-test-admin-ui.example.com/#/login
      admin
      demo-password
      #XXL-Job
      https://jobs.example.com/xxl-job-admin/
      admin
      demo-password
      #mysql
      db.example.com:3306/main
      user
      pw
      """, projectName: "Demo", scope: .endpoints, environment: "PROD")
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["ADMIN_API", "RUOYI_ADMIN"])
    XCTAssertTrue(r.draft.endpoints.allSatisfy { $0.environment == "PROD" })
    XCTAssertEqual(r.draft.endpoints.last?.username, "admin")
    XCTAssertEqual(r.draft.endpoints.last?.password, "demo-password")
    XCTAssertTrue(r.draft.databases.isEmpty)
    XCTAssertTrue(r.draft.servers.isEmpty)
    XCTAssertTrue(r.warnings.contains { $0.contains("忽略其他分类") })
  }

  func testXXLJobUnlabelledURLAndExplicitEnvironment() throws {
    let r = ImportParser.parseWebResources("""
      https://tasks.example.com:8080/
      operator
      demo%$!password
      #生产 XXL-Job
      https://prod.example.com/xxl-job-admin/
      username: admin
      password: demo-password
      """, projectName: "Demo", scope: .xxlJob)
    XCTAssertEqual(r.draft.endpoints.count, 2)
    XCTAssertTrue(r.draft.endpoints.allSatisfy(\.isXXLJob))
    XCTAssertEqual(r.draft.endpoints.map(\.environment), ["TEST", "PROD"])
    XCTAssertEqual(r.draft.endpoints.first?.password, "demo%$!password")
  }

  func testXXLJobDoesNotAbsorbKnownAPI() {
    let r = ImportParser.parseWebResources("https://demo-admin-api.example.com", projectName: "Demo", scope: .xxlJob)
    XCTAssertTrue(r.draft.endpoints.isEmpty)
    XCTAssertTrue(r.warnings.contains { $0.contains("忽略其他分类") })
  }

  func testJenkinsMixedJobsAndCredentials() throws {
    let r = ImportParser.parseWebResources("""
      http://ci.example.com:8082/view/demo/
      demo-api origin/test
      demo-admin-api
      admin
      demo%$!password
      """, projectName: "Demo", scope: .jenkins)
    let server = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(r.draft.servers.count, 1)
    XCTAssertEqual(server.baseURL, "http://ci.example.com:8082")
    XCTAssertEqual(server.username, "admin")
    XCTAssertEqual(server.password, "demo%$!password")
    XCTAssertEqual(server.importedJobs.map(\.type), [.api, .admin])
    XCTAssertEqual(server.importedJobs.map(\.branchEnabled), [true, false])
    XCTAssertEqual(server.importedJobs.first?.branchPrefix, "origin/")
    XCTAssertEqual(server.importedJobs.first?.branchParameter, "git_branch")
    XCTAssertFalse(server.importedJobs.last?.preserveBranchWhenMissing ?? true)
  }

  func testJenkinsUnlabelledRootAndSeparateTestBranch() throws {
    let r = ImportParser.parseWebResources("http://ci.example.com:8082\ndemo-api\ntest\nadmin\npw", projectName: "Demo", scope: .jenkins)
    let server = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(server.importedJobs.first?.branchEnabled, true)
    XCTAssertEqual(server.username, "admin")
    XCTAssertEqual(server.password, "pw")
  }

  func testScopedAppendPreservesOtherResources() {
    var draft = ProjectDraft()
    draft.name = "Demo"
    draft.git[.api] = "https://git.example.com/demo-api.git"
    draft.databases = [DBResource()]
    draft.resources = [CustomResource()]
    draft.servers = [Server()]
    draft.endpoints = [Endpoint(type: "XXL_JOB")]
    let before = draft
    let r = ImportParser.parseWebResources("https://demo-api.example.com", projectName: draft.name, scope: .endpoints)
    XCTAssertTrue(ImportParser.appendWebResources(r, to: &draft, scope: .endpoints).isEmpty)
    XCTAssertEqual(draft.endpoints.count, 2)
    XCTAssertEqual(draft.endpoints.first, before.endpoints.first)
    XCTAssertEqual(draft.git, before.git)
    XCTAssertEqual(draft.databases, before.databases)
    XCTAssertEqual(draft.resources, before.resources)
    XCTAssertEqual(draft.servers, before.servers)
  }

  func testSameJenkinsRootPreservesExistingSettingsAndMergesJobs() throws {
    var draft = ProjectDraft()
    var existing = Server()
    existing.baseURL = "http://ci.example.com:8082/"
    existing.username = "saved"
    existing.password = "saved-password"
    existing.browser = "SAFARI"
    var job = ImportedJenkinsJob()
    job.name = "demo-admin-api"
    job.type = .admin
    existing.importedJobs = [job]
    draft.servers = [existing]
    let r = ImportParser.parseWebResources("http://ci.example.com:8082/view/demo/\ndemo-api origin/test\nadmin\npw", projectName: "Demo", scope: .jenkins)
    let warnings = ImportParser.appendWebResources(r, to: &draft, scope: .jenkins)
    XCTAssertEqual(draft.servers.count, 1)
    XCTAssertEqual(draft.servers[0].id, existing.id)
    XCTAssertEqual(draft.servers[0].username, existing.username)
    XCTAssertEqual(draft.servers[0].password, existing.password)
    XCTAssertEqual(draft.servers[0].browser, "SAFARI")
    XCTAssertEqual(draft.servers[0].importedJobs.map(\.type), [.admin, .api])
    XCTAssertTrue(warnings.contains { $0.contains("保留原服务配置") })
    _ = ImportParser.appendWebResources(r, to: &draft, scope: .jenkins)
    XCTAssertEqual(draft.servers[0].importedJobs.count, 2)
  }

  func testConflictingStagedJobsAreNotSilentlyOverwritten() {
    var draft = ProjectDraft()
    let a = ImportParser.parseWebResources("http://ci.example.com/view/demo/\ndemo-api origin/test\nadmin\npw", projectName: "Demo", scope: .jenkins)
    _ = ImportParser.appendWebResources(a, to: &draft, scope: .jenkins)
    let b = ImportParser.parseWebResources("http://other.example.com/view/demo/\nother-api origin/test\nadmin\npw", projectName: "Demo", scope: .jenkins)
    let warnings = ImportParser.appendWebResources(b, to: &draft, scope: .jenkins)
    XCTAssertEqual(draft.servers.flatMap(\.importedJobs).map(\.name), ["demo-api"])
    XCTAssertTrue(warnings.contains { $0.contains("同类型 Job") })
  }
  func testScopedJenkinsSaveKeepsExistingOtherJobAndCredentials() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ImportParser.parse("#Jenkins\nhttps://ci.example.com/view/demo/\ndemo-admin-api\nadmin\noriginal-password").draft
    draft.name = "Demo"; draft.folder = "Demo"
    let id = try await store.save(draft)
    let before = try await store.bindings(projectID: id)
    let admin = try XCTUnwrap(before.first)
    draft = try await store.draft(projectID: id)
    let r = ImportParser.parseWebResources("https://ci.example.com/view/demo/\ndemo-api origin/test\nadmin\nnew-password", projectName: "Demo", scope: .jenkins)
    _ = ImportParser.appendWebResources(r, to: &draft, scope: .jenkins)
    _ = try await store.save(draft, projectID: id)
    let after = try await store.bindings(projectID: id)
    XCTAssertEqual(after.count, 2)
    XCTAssertEqual(after.first { $0.type == .admin }?.id, admin.id)
    XCTAssertEqual(after.first { $0.type == .api }?.wireBranch("test"), "origin/test")
    XCTAssertTrue(after.allSatisfy { $0.server.password == "original-password" })
  }

}
