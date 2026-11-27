import Foundation
import XCTest
@testable import PMCore

final class ConfigurationImportTests: XCTestCase {
  private func temp() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: u) }; return u
  }
  private func sample(_ name: String, _ git: String, marker: String) -> ProjectDraft {
    var d = ProjectDraft(); d.name = name; d.folder = name; d.remark = marker; d.git[.api] = git
    for env in ["TEST", "PROD"] {
      var db = DBResource(); db.environment = env; db.type = "CLICKHOUSE"; db.host = "db.example.com"; db.port = 8123; db.name = marker
      db.username = "reader"; db.password = "\(marker)-\(env)"; db.schemas = [Schema(name: "demo", label: "业务库")]; db.jdbcURL = "jdbc:clickhouse://db.example.com:8123/demo"; d.databases.append(db)
      var e = Endpoint(type: "XXL_JOB"); e.environment = env; e.name = marker; e.url = "https://\(env.lowercased()).example.com/xxl-job-admin/"; e.login.enabled = true; e.login.path = "/login"; e.login.password = "#password"; e.password = marker; d.endpoints.append(e)
      var r = CustomResource(); r.environment = env; r.name = marker; r.content = marker; d.resources.append(r)
    }
    var server = Server(); server.baseURL = "https://jenkins.example.com"; server.username = "demo"; server.password = marker; server.login.enabled = true; server.login.path = "/login"; d.servers = [server]
    return d
  }
  private func bind(_ store: ProjectStore, _ id: Int64, _ marker: String, name: String = "demo-api") async throws {
    let servers = try await store.servers(projectID: id)
    _ = try await store.saveBinding(projectID: id, serverID: XCTUnwrap(servers.first?.0), type: .api, name: name, branchEnabled: true, branchParameter: "git_branch", parameters: [.init(name: "ENV", type: "CHOICE", value: marker, options: [marker, "other"])], timeouts: ["request_timeout": 91], branchPrefix: "origin/")
  }
  private func importFile(_ data: Data, to store: ProjectStore) async throws -> ConfigurationImportPreview {
    let file = try ConfigurationImport.decode(data)
    let preview = try await store.previewConfigurationImport(file)
    return try await store.importConfiguration(file, confirmed: preview)
  }
  func testRoundTripAllMatchesGitNotNameAndPreservesLocalAndHistory() async throws {
    let src = try ProjectStore(directory: temp()), dir = try temp(), dst = try ProjectStore(directory: dir)
    let git = "git@example.com:team/demo-api.git"
    var incoming = sample("NewName", git, marker: "new"); incoming.git[.admin] = "https://example.com/admin.git"
    let srcID = try await src.save(incoming); try await bind(src, srcID, "new")
    var old = sample("OldName", git, marker: "old")
    let local = try temp(); try FileManager.default.createDirectory(at: local.appendingPathComponent(".git"), withIntermediateDirectories: true)
    old.manualGitPaths[.api] = local.resolvingSymlinksInPath().path
    let id = try await dst.save(old); try await bind(dst, id, "old")
    try await dst.setArchived(projectID: id, archived: true)
    try await dst.setSetting("project_root_path", "/local-only")
    let oldBindings = try await dst.bindings(projectID: id); let b = try XCTUnwrap(oldBindings.first)
    let build = try await dst.reserveBuild(b, branch: "test", directory: dir)
    var other = ProjectDraft(); other.name = "NewName"; other.folder = "unrelated"; other.git[.api] = "https://example.com/unrelated.git"; _ = try await dst.save(other)
    let data = try await src.exportConfiguration(scope: .all)
    let result = try await importFile(data, to: dst)
    XCTAssertEqual(result.overwriteCount, 1); XCTAssertEqual(result.createCount, 0); XCTAssertEqual(result.rows.first?.existingID, id)
    let p = try await dst.projects(); XCTAssertEqual(p.count, 2); XCTAssertTrue(p.first { $0.id == id }!.isArchived)
    let d = try await dst.draft(projectID: id)
    XCTAssertEqual(d.name, incoming.name); XCTAssertEqual(d.folder, old.folder); XCTAssertEqual(d.manualGitPaths, old.manualGitPaths); XCTAssertEqual(d.git, incoming.git)
    let root = try await dst.setting("project_root_path"); XCTAssertEqual(root, "/local-only")
    let jobs = try await dst.bindings(projectID: id); XCTAssertEqual(jobs.first?.id, b.id); XCTAssertEqual(jobs.first?.parameters.first?.value, "new")
    XCTAssertEqual(jobs.first?.timeouts["request_timeout"], 91); XCTAssertEqual(jobs.first?.branchPrefix, "origin/")
    let builds = try await dst.builds(projectID: id); XCTAssertEqual(builds.first?.id, build); XCTAssertEqual(builds.first?.active, true)
    let exported = try await dst.exportConfiguration(projectID: id, scope: .all); XCTAssertEqual(exported, data)
    let again = try await importFile(data, to: dst); XCTAssertEqual(again.overwriteCount, 1)
  }
  func testScopedReplacementClearsEmptyAndPreservesOtherEnvironmentAndJobs() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let git = "https://example.com/project.git"
    let id = try await dst.save(sample("Old", git, marker: "old")); try await bind(dst, id, "old")
    var incoming = sample("New", git, marker: "new"); incoming.resources = []; incoming.servers = []
    let srcID = try await src.save(incoming)
    _ = try await importFile(try await src.exportConfiguration(scope: .production), to: dst)
    var d = try await dst.draft(projectID: id)
    XCTAssertEqual(d.databases.first { $0.environment == "PROD" }?.password, "new-PROD")
    XCTAssertEqual(d.databases.first { $0.environment == "TEST" }?.password, "old-TEST")
    XCTAssertEqual(d.resources.map(\.environment), ["TEST"]); XCTAssertEqual(d.servers.count, 1)
    let oldJobs = try await dst.bindings(projectID: id); XCTAssertEqual(oldJobs.count, 1)
    incoming.databases = []; incoming.endpoints = []; try await src.save(incoming, projectID: srcID)
    _ = try await importFile(try await src.exportConfiguration(scope: .test), to: dst)
    d = try await dst.draft(projectID: id)
    XCTAssertEqual(d.databases.map(\.environment), ["PROD"]); XCTAssertEqual(d.endpoints.map(\.environment), ["PROD"])
    XCTAssertTrue(d.resources.isEmpty); XCTAssertTrue(d.servers.isEmpty)
    let jobs = try await dst.bindings(projectID: id); XCTAssertTrue(jobs.isEmpty)
  }
  func testNewSameNameDifferentGitAndNoGitWarning() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    _ = try await dst.save(sample("Same", "https://example.com/old.git", marker: "old"))
    var n = sample("Same", "https://example.com/new.git", marker: "new"); _ = try await src.save(n)
    n.name = "NoGit"; n.folder = "NoGit"; n.git = [:]; _ = try await src.save(n)
    let result = try await importFile(try await src.exportConfiguration(scope: .all), to: dst)
    XCTAssertEqual(result.createCount, 2); XCTAssertEqual(result.noGitCount, 1)
    let p = try await dst.projects(); XCTAssertEqual(p.count, 3); XCTAssertEqual(Set(p.map(\.folder)).count, 3)
    XCTAssertTrue(p.allSatisfy { $0.relativePath.isEmpty && $0.repositories.allSatisfy { $0.manualPath.isEmpty } })
  }
  func testAmbiguousAndStalePreviewRejectWithoutWrites() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let a = "https://example.com/a.git", b = "https://example.com/b.git"
    var d = sample("Incoming", a, marker: "new"); d.git[.admin] = b; _ = try await src.save(d)
    let file = try ConfigurationImport.decode(try await src.exportConfiguration(scope: .all))
    let preview = try await dst.previewConfigurationImport(file)
    _ = try await dst.save(sample("First", a, marker: "old"))
    do { _ = try await dst.importConfiguration(file, confirmed: preview); XCTFail("stale") } catch {}
    _ = try await dst.save(sample("Second", b, marker: "old"))
    do { _ = try await dst.previewConfigurationImport(file); XCTFail("ambiguous") } catch {}
    let p = try await dst.projects(); XCTAssertEqual(Set(p.map(\.name)), ["First", "Second"])
  }
  func testInvalidSecondProjectRollsBackWholeFileAndRejectsScope() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let a = "https://example.com/a.git", b = "https://example.com/b.git"
    let id = try await dst.save(sample("Old", a, marker: "old"))
    _ = try await src.save(sample("A", a, marker: "new")); _ = try await src.save(sample("B", b, marker: "new"))
    let data = try await src.exportConfiguration(scope: .all)
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var ps = try XCTUnwrap(json["projects"] as? [[String: Any]])
    var dbs = try XCTUnwrap(ps[1]["databases"] as? [[String: Any]]); dbs[0]["port"] = 0; ps[1]["databases"] = dbs; json["projects"] = ps
    let bad = try ConfigurationImport.decode(JSONSerialization.data(withJSONObject: json))
    let preview = try await dst.previewConfigurationImport(bad)
    do { _ = try await dst.importConfiguration(bad, confirmed: preview); XCTFail("invalid port") } catch {}
    let p = try await dst.projects(); XCTAssertEqual(p.count, 1); XCTAssertEqual(p.first?.id, id); XCTAssertEqual(p.first?.name, "Old")
    let d = try await dst.draft(projectID: id); XCTAssertEqual(d.databases.first?.password, "old-TEST")
    json["scope"] = "PROD"
    XCTAssertThrowsError(try ConfigurationImport.decode(JSONSerialization.data(withJSONObject: json)))
  }
  func testDuplicateInputIdentityAndUnknownLocalFields() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let git = "https://example.com/same.git"
    _ = try await src.save(sample("First", git, marker: "one")); _ = try await src.save(sample("Second", git, marker: "two"))
    let data = try await src.exportConfiguration(scope: .all)
    let file = try ConfigurationImport.decode(data)
    do { _ = try await dst.previewConfigurationImport(file); XCTFail("duplicate input") } catch {}
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var rows = try XCTUnwrap(json["projects"] as? [[String: Any]])
    rows = [rows[0]]; rows[0]["folder"] = "INJECTED"; rows[0]["manualGitPaths"] = ["API": "/injected"]
    var repos = try XCTUnwrap(rows[0]["git"] as? [[String: Any]]); repos[0]["manualPath"] = "/injected"; rows[0]["git"] = repos
    json["projects"] = rows
    _ = try await importFile(JSONSerialization.data(withJSONObject: json), to: dst)
    let p = try await dst.projects(); XCTAssertEqual(p.count, 1); XCTAssertEqual(p.first?.folder, "First")
    XCTAssertTrue(p.first!.repositories.allSatisfy { $0.manualPath.isEmpty && $0.path.isEmpty })
    repos[0]["gitURL"] = "file:///injected"; rows[0]["git"] = repos; json["projects"] = rows
    XCTAssertThrowsError(try ConfigurationImport.decode(JSONSerialization.data(withJSONObject: json)))
  }

  func testManualBindingDifferentGitPreservesLocalAndEnvironment() async throws {
    let src = try ProjectStore(directory: temp()), dir = try temp(), dst = try ProjectStore(directory: dir)
    var old = sample("Scanned", "https://example.com/old.git", marker: "old")
    let local = try temp(); try FileManager.default.createDirectory(at: local.appendingPathComponent(".git"), withIntermediateDirectories: true)
    old.manualGitPaths[.api] = local.resolvingSymlinksInPath().path
    let id = try await dst.save(old); try await dst.setArchived(projectID: id, archived: true)
    try await bind(dst, id, "old")
    let bindings = try await dst.bindings(projectID: id)
    let build = try await dst.reserveBuild(try XCTUnwrap(bindings.first), branch: "test", directory: dir)
    let incoming = sample("Renamed", "git@example.com:team/new.git", marker: "new")
    _ = try await src.save(incoming); try await src.setSetting("project_root_path", "/unused")
    let file = try ConfigurationImport.decode(try await src.exportConfiguration(scope: .production))
    let base = try await dst.previewConfigurationImport(file)
    XCTAssertEqual(base.createCount, 1); XCTAssertEqual(base.candidates.first?.id, id)
    let chosen = try base.applyingManualBindings([0: id])
    XCTAssertEqual(chosen.overwriteCount, 1); XCTAssertEqual(chosen.createCount, 0)
    XCTAssertEqual(chosen.rows.first?.existingName, "Scanned")
    XCTAssertEqual(try base.applyingManualBindings([:]), base)
    _ = try await dst.importConfiguration(file, confirmed: chosen)
    let result = try await dst.draft(projectID: id)
    XCTAssertEqual(result.name, "Renamed"); XCTAssertEqual(result.folder, old.folder)
    XCTAssertEqual(result.manualGitPaths, old.manualGitPaths); XCTAssertEqual(result.git, incoming.git)
    XCTAssertEqual(result.databases.first { $0.environment == "TEST" }?.password, "old-TEST")
    XCTAssertEqual(result.databases.first { $0.environment == "PROD" }?.password, "new-PROD")
    let projects = try await dst.projects(); XCTAssertEqual(projects.count, 1); XCTAssertTrue(projects[0].isArchived)
    let builds = try await dst.builds(projectID: id); XCTAssertEqual(builds.first?.id, build); XCTAssertTrue(builds.first?.active == true)
    let again = try await dst.previewConfigurationImport(file)
    XCTAssertEqual(again.rows.first?.existingID, id); XCTAssertTrue(again.manualBindings.isEmpty)
  }
  func testManualBindingRejectsOccupiedMissingAndAutomaticTargets() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let autoGit = "https://example.com/auto.git"
    let automatic = try await dst.save(sample("LocalAuto", autoGit, marker: "old"))
    let manual = try await dst.save(sample("LocalOther", "https://example.com/local.git", marker: "old"))
    _ = try await src.save(sample("Auto", autoGit, marker: "new"))
    _ = try await src.save(sample("Manual", "https://example.com/new.git", marker: "new"))
    var noGit = sample("NoGit", "https://example.com/unused.git", marker: "new"); noGit.git = [:]; _ = try await src.save(noGit)
    let file = try ConfigurationImport.decode(try await src.exportConfiguration(scope: .all))
    let preview = try await dst.previewConfigurationImport(file)
    let a = try XCTUnwrap(preview.rows.first { $0.importedName == "Auto" }?.id)
    let m = try XCTUnwrap(preview.rows.first { $0.importedName == "Manual" }?.id)
    let n = try XCTUnwrap(preview.rows.first { $0.importedName == "NoGit" }?.id)
    XCTAssertThrowsError(try preview.applyingManualBindings([m: automatic]))
    XCTAssertThrowsError(try preview.applyingManualBindings([m: manual, n: manual]))
    XCTAssertThrowsError(try preview.applyingManualBindings([a: manual]))
    XCTAssertThrowsError(try preview.applyingManualBindings([m: -1]))
    XCTAssertThrowsError(try preview.applyingManualBindings([999: manual]))
    let bound = try preview.applyingManualBindings([n: manual])
    XCTAssertEqual(bound.overwriteCount, 2); XCTAssertEqual(bound.createCount, 1)
    _ = try await dst.importConfiguration(file, confirmed: bound)
    let projects = try await dst.projects(); XCTAssertEqual(projects.count, 3)
    XCTAssertEqual(projects.first { $0.id == manual }?.name, "NoGit")
  }
  func testManualBindingStaleTargetOrNewAutomaticMatchRejectsBeforeWrites() async throws {
    let src = try ProjectStore(directory: temp()), dst = try ProjectStore(directory: temp())
    let git = "https://example.com/new.git"
    let id = try await dst.save(sample("Local", "https://example.com/old.git", marker: "old"))
    _ = try await src.save(sample("Incoming", git, marker: "new"))
    let file = try ConfigurationImport.decode(try await src.exportConfiguration(scope: .all))
    let preview = try await dst.previewConfigurationImport(file).applyingManualBindings([0: id])
    let other = try await dst.save(sample("NewAuto", git, marker: "old"))
    do { _ = try await dst.importConfiguration(file, confirmed: preview); XCTFail("new auto match") } catch {}
    try await dst.delete(projectID: other)
    try await dst.delete(projectID: id)
    do { _ = try await dst.importConfiguration(file, confirmed: preview); XCTFail("deleted target") } catch {}
    let projects = try await dst.projects(); XCTAssertTrue(projects.isEmpty)
  }

}
