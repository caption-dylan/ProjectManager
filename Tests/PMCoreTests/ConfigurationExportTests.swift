import Foundation
import XCTest
@testable import PMCore

final class ConfigurationExportTests: XCTestCase {
  private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }
    return u
  }
  private func projects(_ data: Data, scope: ConfigurationExportScope) throws -> [[String: Any]] {
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(json["scope"] as? String, scope.rawValue)
    XCTAssertEqual(json["format"] as? String, "ProjectManager.configuration")
    XCTAssertEqual(json["version"] as? Int, 1)
    return try XCTUnwrap(json["projects"] as? [[String: Any]])
  }
  func testSavedScopesAndPortableFields() async throws {
    let dir = try temp(), store = try ProjectStore(directory: dir)
    let local = try temp().appendingPathComponent("PRIVATE_MANUAL_PATH")
    try FileManager.default.createDirectory(at: local.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try await store.setSetting("project_root_path", "/PRIVATE_SCAN_ROOT")
    try await store.setSetting("jenkins_script_path", "/PRIVATE_SCRIPT")
    var d = ProjectDraft(); d.name = "示例项目"; d.folder = "PRIVATE_FOLDER"; d.remark = "项目备注"
    d.git = [.api: "git@git.example.com:team/example-api.git", .admin: "file:///PRIVATE_GIT_URL"]
    d.manualGitPaths[.api] = local.resolvingSymlinksInPath().path
    for env in ["TEST", "PROD"] {
      var db = DBResource(); db.environment = env; db.type = "CLICKHOUSE"; db.name = "\(env) db"
      db.host = "db.example.com"; db.port = 8123; db.username = "reader"; db.password = "\(env)-DB-SECRET"
      db.jdbcURL = "jdbc:clickhouse://db.example.com:8123/demo?compress=1"
      db.extra["sshKeyPath"] = "/PRIVATE_SSH_KEY"; db.schemas = [Schema(name: "demo", label: "业务库")]
      d.databases.append(db)
      var e = Endpoint(type: "XXL_JOB"); e.environment = env; e.url = "https://\(env.lowercased()).example.com/xxl-job-admin/"
      e.password = "\(env)-ENDPOINT-SECRET"; e.login.enabled = true; e.login.path = "/login"; e.login.password = "\(env)-LOGIN-SECRET"
      d.endpoints.append(e)
      var r = CustomResource(); r.environment = env; r.name = "Notes"; r.content = "\(env)-RESOURCE\n第二行"; d.resources.append(r)
    }
    var s = Server(); s.baseURL = "https://jenkins.example.com"; s.password = "TEST-JENKINS-SECRET"
    s.login.enabled = true; s.login.path = "/login"; s.login.password = "TEST-JENKINS-LOGIN"
    d.servers = [s]
    let id = try await store.save(d)
    let servers = try await store.servers(projectID: id); let server = try XCTUnwrap(servers.first)
    try await store.saveBinding(projectID: id, serverID: server.0, type: .api, name: "folder/demo-api", branchEnabled: true,
      branchParameter: "git_branch", parameters: [JenkinsParameter(name: "ENV", type: "CHOICE", value: "test", options: ["test", "dev"])],
      timeouts: ["request_timeout": 91], branchPrefix: "origin/")
    for scope in ConfigurationExportScope.allCases {
      let data = try await store.exportConfiguration(projectID: id, scope: scope)
      let p = try XCTUnwrap(try projects(data, scope: scope).first)
      let raw = String(decoding: data, as: UTF8.self)
      XCTAssertFalse(raw.contains("PRIVATE_")); XCTAssertNil(p["folder"]); XCTAssertNil(p["root"]); XCTAssertNil(p["id"])
      let git = try XCTUnwrap(p["git"] as? [[String: Any]])
      XCTAssertEqual(git.count, 1); XCTAssertEqual(git.first?["gitURL"] as? String, d.git[.api]); XCTAssertNil(git.first?["manualPath"])
      for key in ["databases", "endpoints", "resources"] {
        let entries = try XCTUnwrap(p[key] as? [[String: Any]])
        XCTAssertEqual(entries.count, scope == .all ? 2 : 1)
        if scope != .all { XCTAssertEqual(entries.first?["environment"] as? String, scope.rawValue) }
      }
      let jenkins = try XCTUnwrap(p["jenkins"] as? [[String: Any]])
      if scope == .production {
        XCTAssertTrue(jenkins.isEmpty); XCTAssertFalse(raw.contains("TEST-"))
      } else {
        let j = try XCTUnwrap(jenkins.first); XCTAssertEqual(j["password"] as? String, s.password)
        XCTAssertEqual((j["login"] as? [String: Any])?["password"] as? String, s.login.password)
        let jobs = try XCTUnwrap(j["jobs"] as? [[String: Any]])
        XCTAssertEqual(jobs.first?["name"] as? String, "folder/demo-api")
        XCTAssertEqual(jobs.first?["branchPrefix"] as? String, "origin/")
        XCTAssertEqual((jobs.first?["timeouts"] as? [String: Int])?["request_timeout"], 91)
        XCTAssertEqual((jobs.first?["parameters"] as? [[String: Any]])?.first?["value"] as? String, "test")
      }
      if scope == .test { XCTAssertFalse(raw.contains("PROD-")) }
      XCTAssertTrue(raw.contains("jdbc:clickhouse://")); XCTAssertTrue(raw.contains("/login")); XCTAssertTrue(raw.contains("第二行"))
    }
  }
  func testAllProjectsIncludesArchivedAndMissingThrows() async throws {
    let store = try ProjectStore(directory: temp())
    do { _ = try await store.exportConfiguration(scope: .all); XCTFail("empty export") } catch {}
    var d = ProjectDraft(); d.name = "One"; d.folder = "One"; let one = try await store.save(d)
    d.name = "Two"; d.folder = "Two"; let two = try await store.save(d)
    try await store.setArchived(projectID: two, archived: true)
    let data = try await store.exportConfiguration(scope: .all)
    XCTAssertEqual(Set(try projects(data, scope: .all).compactMap { $0["name"] as? String }), ["One", "Two"])
    let single = try await store.exportConfiguration(projectID: one, scope: .test)
    XCTAssertEqual(try projects(single, scope: .test).count, 1)
    do { _ = try await store.exportConfiguration(projectID: 999, scope: .all); XCTFail("missing project") } catch {}
  }
  func testPrivateFileReplacementAndRemoteURLFiltering() throws {
    let dir = try temp(), file = dir.appendingPathComponent("config.json")
    try Data("old".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    try ConfigurationExport.write(Data("new".utf8), to: file)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
    let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)
    XCTAssertEqual(mode.intValue & 0o777, 0o600)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["config.json"])
    for path in ["/Users/demo/repo", "../repo", "file:///Users/demo/repo", "file:/Users/demo/repo", "C:/repo", "C:\\repo"] { XCTAssertFalse(ConfigurationExport.remoteGitURL(path), path) }
    for url in ["https://example.com/repo.git", "ssh://git@example.com/repo.git", "git@example.com:repo.git", "git@[2001:db8::1]:repo.git"] { XCTAssertTrue(ConfigurationExport.remoteGitURL(url), url) }
    XCTAssertEqual(ConfigurationExport.filename(projectName: "a/b:c", scope: .production), "a-b-c-配置-PROD.json")
  }
}
