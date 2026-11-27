import XCTest

@testable import PMCore

final class CoreTests: XCTestCase {
  func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }
    return u
  }
  func testSchemaAndSettings() async throws {
    let dir = try temp()
    let store = try ProjectStore(directory: dir)
    let initial = try await store.setting("appearance_mode")
    XCTAssertEqual(initial, "system")
    try await store.setSetting("appearance_mode", "dark")
    let reopened = try ProjectStore(directory: dir)
    let value = try await reopened.setting("appearance_mode")
    XCTAssertEqual(value, "dark")
    let c = try SQLiteConnection(path: dir.appendingPathComponent("project_manager.sqlite").path)
    let count = try c.rows(
      "SELECT COUNT(*) AS n FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'"
    ).first?.n("n")
    XCTAssertEqual(count, 13)
    XCTAssertTrue(try c.rows("PRAGMA foreign_key_check").isEmpty)
  }
  func testScanConflictExcludeAndPreserve() async throws {
    let root = try temp()
    let data = try temp()
    let store = try ProjectStore(directory: data)
    for path in ["Agent/Agent-api/.git", "Agent/Agent-admin-api", "Agent/Other-api", "Ignore/docs"]
    {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    let found = try await store.scan(root: root)
    XCTAssertEqual(found.count, 1)
    var projects = try await store.projects()
    let p = try XCTUnwrap(projects.first)
    XCTAssertEqual(p.state, "CONFLICT")
    XCTAssertEqual(p.repositories.first { $0.type == .api }?.status, "CONFLICT")
    XCTAssertEqual(p.repositories.first { $0.type == .admin }?.status, "NOT_GIT")
    try await store.chooseRepository(projectID: p.id, type: .api, relative: "Agent/Agent-api")
    projects = try await store.projects()
    XCTAssertEqual(projects[0].state, "PRESENT")
    var d = try await store.draft(projectID: p.id)
    d.name = "Renamed"
    d.git[.api] = "https://git.example.com/new-api.git"
    try await store.save(d, projectID: p.id)
    _ = try await store.scan(root: root)
    projects = try await store.projects()
    XCTAssertEqual(projects[0].name, "Renamed")
    XCTAssertEqual(projects[0].repositories.first { $0.type == .api }?.gitURL, d.git[.api])
    XCTAssertEqual(projects[0].repositories.first { $0.type == .api }?.path, "Agent/Agent-api")
    try await store.delete(projectID: p.id)
    _ = try await store.scan(root: root)
    projects = try await store.projects()
    XCTAssertTrue(projects.isEmpty)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("Agent/Agent-api").path))
    var new = ProjectDraft()
    new.name = "Agent"
    new.folder = "Agent"
    try await store.save(new)
    _ = try await store.scan(root: root)
    projects = try await store.projects()
    XCTAssertEqual(projects.count, 1)
  }
  func testConfigOnlyAndRootChange() async throws {
    let data = try temp()
    let root = try temp()
    let other = try temp()
    let store = try ProjectStore(directory: data)
    _ = try await store.scan(root: root)
    var d = ProjectDraft()
    d.name = "Display"
    d.folder = "Actual"
    let id = try await store.save(d)
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("Actual").path))
    try FileManager.default.createDirectory(
      at: other.appendingPathComponent("Actual/Actual-api"), withIntermediateDirectories: true)
    _ = try await store.scan(root: other)
    let all = try await store.projects()
    XCTAssertEqual(all.first?.id, id)
    XCTAssertEqual(all.first?.name, "Display")
    XCTAssertEqual(all.first?.root, other.path)
  }
  func testImportAndCopy() throws {
    let raw = """
      #git地址
      https://git.example.com/demo-api.git
      https://git.example.com/demo-admin-api.git
      #访问地址
      https://demo-api.example.com
      https://demo-test-admin-ui.example.com
      admin
      Test$%+@#'?
      https://demo-test-admin.example.com
      user
      #NotAHeading
      #Jenkins
      http://jenkins.example.com:8082/jenkins/view/test-demo/
      admin
      abc$xyz
      #mysql
      db.example.com:53306
      root
      pass
      业务库 demo_db
      调度库 demo_job
      #redis（database: 10)
      redis.example.com:56379
      +pass
      #生产 mongodb
      mongo.example.com:27017/business
      admin
      abc@@#
      """
    let r = ImportParser.parse(raw)
    XCTAssertTrue(r.warnings.isEmpty)
    XCTAssertEqual(r.draft.git.count, 2)
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["API", "RUOYI_ADMIN", "THINKPHP_ADMIN"])
    XCTAssertEqual(r.draft.endpoints[1].password, "Test$%+@#'?")
    XCTAssertEqual(r.draft.endpoints[2].password, "#NotAHeading")
    XCTAssertEqual(r.draft.servers.first?.baseURL, "http://jenkins.example.com:8082/jenkins")
    XCTAssertEqual(
      r.draft.databases[0].copyText, "db.example.com:53306\nroot\npass\n业务库 demo_db\n调度库 demo_job")
    XCTAssertEqual(
      r.draft.databases[1].copyText, "#redis（database: 10）\nredis.example.com:56379\n+pass")
    XCTAssertEqual(r.draft.databases[2].copyText, "mongo.example.com:27017/business\nadmin\nabc@@#")
  }
  func testOverwriteAndTransaction() async throws {
    let store = try ProjectStore(directory: temp())
    var d = ProjectDraft()
    d.name = "Demo"
    d.folder = "Demo"
    var r = CustomResource()
    r.name = "keep"
    d.resources = [r]
    var e = Endpoint()
    e.url = "https://example.com"
    e.name = "old"
    d.endpoints = [e]
    let id = try await store.save(d)
    var next = ImportParser.parse("#mysql\ndb.example.com:3306\nroot\npwd", preserving: d).draft
    try await store.save(next, projectID: id)
    var saved = try await store.draft(projectID: id)
    XCTAssertTrue(saved.endpoints.isEmpty)
    XCTAssertEqual(saved.resources.first?.name, "keep")
    XCTAssertEqual(saved.databases.count, 1)
    next.name = "Should rollback"
    next.databases[0].schemas = [Schema(name: "duplicate"), Schema(name: "duplicate")]
    do {
      try await store.save(next, projectID: id)
      XCTFail("Expected constraint failure")
    } catch {}
    saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.name, "Demo")
    XCTAssertEqual(saved.databases.count, 1)
  }
  func testPathTraversalAndSymlink() throws {
    let root = try temp()
    let outside = try temp()
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("escape"), withDestinationURL: outside)
    XCTAssertThrowsError(try ProjectPaths.inside(root: root, relative: "../bad"))
    XCTAssertThrowsError(try ProjectPaths.inside(root: root, relative: "escape"))
    XCTAssertThrowsError(try ProjectPaths.validateName("../bad"))
  }
  func testRealLocalGitClone() async throws {
    let root = try temp()
    let source = try temp()
    let data = try temp()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["init", "--bare", source.path]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
    let store = try ProjectStore(directory: data)
    _ = try await store.scan(root: root)
    var d = ProjectDraft()
    d.name = "Demo"
    d.folder = "Demo"
    d.git[.api] = source.path
    let id = try await store.save(d)
    try await GitClone.run(store: store, projectID: id, type: .api) { _ in }
    let projects = try await store.projects()
    XCTAssertEqual(projects.first?.repositories.first?.status, "SUCCESS")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: root.appendingPathComponent("Demo/Demo-api/.git").path)
    )
  }
  func testJenkinsIdentityAndActiveProtection() async throws {
    let dir = try temp()
    let store = try ProjectStore(directory: dir)
    var d = ProjectDraft()
    d.name = "Demo"
    d.folder = "Demo"
    var server = Server()
    server.baseURL = "https://jenkins.example.com"
    server.username = "demo"
    server.password = "demo"
    d.servers = [server]
    let id = try await store.save(d)
    let c = try SQLiteConnection(path: dir.appendingPathComponent("project_manager.sqlite").path)
    let sid = try XCTUnwrap(c.rows("SELECT id FROM jenkins_server").first?.n("id"))
    let jid = try c.run(
      "INSERT INTO jenkins_job(server_id,repository_type,job_name) VALUES(?,'API','demo-api')",
      [.integer(sid)])
    try c.run(
      "INSERT INTO jenkins_job_parameter(job_id,name,value) VALUES(?,'EXAMPLE','true')",
      [.integer(jid)])
    d.servers[0].password = "new-password"
    try await store.save(d, projectID: id)
    XCTAssertEqual(try c.rows("SELECT id FROM jenkins_job WHERE retired=0").first?.n("id"), jid)
    XCTAssertEqual(try c.rows("SELECT value FROM jenkins_job_parameter").first?.s("value"), "true")
    let bid = try c.run(
      "INSERT INTO jenkins_build_record(job_id,project_name_snapshot,repository_type_snapshot,server_url_snapshot,job_name_snapshot,status,log_path) VALUES(?,'Demo','API','https://jenkins.example.com','demo-api','SUBMITTING','build.log')",
      [.integer(jid)])
    do {
      try await store.delete(projectID: id)
      XCTFail("active deletion must fail")
    } catch {}
    XCTAssertThrowsError(
      try c.run(
        "INSERT INTO jenkins_build_record(job_id,project_name_snapshot,repository_type_snapshot,server_url_snapshot,job_name_snapshot,status,log_path) VALUES(?,'Demo','API','https://jenkins.example.com','demo-api','SUBMITTING','build2.log')",
        [.integer(jid)]))
    try c.run(
      "UPDATE jenkins_build_record SET status='SUCCESS',is_active=0 WHERE id=?", [.integer(bid)])
    d.servers[0].baseURL = "https://other.example.com"
    try await store.save(d, projectID: id)
    XCTAssertEqual(
      try c.rows("SELECT retired FROM jenkins_job WHERE id=?", [.integer(jid)]).first?.n("retired"),
      1)
    try await store.delete(projectID: id)
    XCTAssertTrue(try c.rows("SELECT id FROM jenkins_build_record").isEmpty)
  }
}
