import XCTest
@testable import PMCore

final class ProjectSectionSaveTests: XCTestCase {
  private func fixture() throws -> (URL, ProjectStore, ProjectDraft) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try ProjectStore(directory: dir)
    var d = ProjectDraft(); d.name = "Demo"; d.folder = "Demo"; d.remark = "original"
    d.git[.api] = "https://git.example.com/demo-api.git"
    var api = Endpoint(type: "API"); api.url = "https://api.example.com"
    var job = Endpoint(type: "XXL_JOB"); job.url = "https://jobs.example.com/xxl-job-admin/"
    job.environment = "PROD"; job.login.enabled = true; job.login.path = "/login"
    d.endpoints = [api, job]
    var database = DBResource(); database.host = "db.example.com"; database.schemas = [Schema(name: "demo")]
    d.databases = [database]
    var server = Server(); server.baseURL = "https://jenkins.example.com"; server.password = "demo-password"
    var binding = ImportedJenkinsJob(); binding.name = "demo-api"; binding.type = .api
    server.importedJobs = [binding]; d.servers = [server]
    var resource = CustomResource(); resource.name = "Notes"; resource.content = "original"
    d.resources = [resource]
    return (dir, store, d)
  }
  func testAllSevenSectionsWriteOnlyTheirTables() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let db = try SQLiteConnection(path: dir.appendingPathComponent("project_manager.sqlite").path)
    let tables: [ProjectEditSection: [String]] = [
      .general: ["project"], .git: ["project_repository"],
      .endpoints: ["project_endpoint", "project_endpoint_login_config"],
      .xxlJob: ["project_endpoint", "project_endpoint_login_config"],
      .databases: ["project_database", "project_database_schema"],
      .jenkins: ["jenkins_server", "jenkins_job", "jenkins_job_parameter", "project_endpoint_login_config"],
      .resources: ["project_resource"]
    ]
    let all = Set(tables.values.flatMap { $0 })
    var d = try await store.draft(projectID: id)
    d.name = "Renamed"; d.remark = "changed"; d.git[.api] = "https://git.example.com/new-api.git"
    d.endpoints[0].username = "api-user"; d.endpoints[1].username = "job-user"
    d.databases[0].host = "new-db.example.com"; d.servers[0].password = "new-demo-password"
    d.resources[0].content = "changed"
    for section in ProjectEditSection.allCases {
      let before = try all.subtracting(tables[section] ?? []).map { ($0, try db.rows("SELECT * FROM \($0) ORDER BY id")) }
      _ = try await store.save(d, projectID: id, section: section)
      for (table, rows) in before { XCTAssertEqual(try db.rows("SELECT * FROM \(table) ORDER BY id"), rows, "\(section) changed \(table)") }
    }
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.name, d.name); XCTAssertEqual(saved.remark, d.remark); XCTAssertEqual(saved.git, d.git)
    XCTAssertEqual(saved.endpoints.first(where: { !$0.isXXLJob })?.username, "api-user")
    XCTAssertEqual(saved.endpoints.first(where: \.isXXLJob)?.username, "job-user")
    XCTAssertEqual(saved.databases.first?.host, d.databases[0].host)
    XCTAssertEqual(saved.servers.first?.password, d.servers[0].password)
    XCTAssertEqual(saved.resources.first?.content, d.resources[0].content)
  }
  func testDetailSnapshotReadsLatestResourceOnlyAndFullSaves() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let original = try await store.detailSnapshot(projectID: id)
    var edited = original.draft
    edited.databases[0].host = "new-db.example.com"
    edited.databases[0].port = 53306
    edited.databases[0].username = "new-user"
    edited.databases[0].password = "new-password"
    edited.databases[0].schemas = [Schema(name: "new-schema")]
    edited.resources[0].content = "unsaved content"
    _ = try await store.save(edited, projectID: id, section: .databases)
    let refreshed = try await store.detailSnapshot(projectID: id)
    XCTAssertEqual(original.project, refreshed.project)
    XCTAssertEqual(refreshed.draft.databases[0].host, "new-db.example.com")
    XCTAssertEqual(refreshed.draft.databases[0].port, 53306)
    XCTAssertEqual(refreshed.draft.databases[0].username, "new-user")
    XCTAssertEqual(refreshed.draft.databases[0].password, "new-password")
    XCTAssertEqual(refreshed.draft.databases[0].schemas.map(\.name), ["new-schema"])
    XCTAssertEqual(refreshed.draft.resources[0].content, "original")
    let plan = try NiceDBImportPlan.make(projectName: refreshed.draft.name,
      databases: refreshed.draft.databases, environment: "TEST")
    let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: plan.payload) as? [[String: Any]])
    XCTAssertEqual(rows[0]["host"] as? String, "new-db.example.com")
    XCTAssertEqual(rows[0]["password"] as? String, "new-password")
    edited.name = "Renamed"
    edited.endpoints[0].url = "https://new-api.example.com"
    edited.servers[0].password = "new-jenkins-password"
    _ = try await store.save(edited, projectID: id)
    let full = try await store.detailSnapshot(projectID: id)
    XCTAssertEqual(full.project.name, "Renamed")
    XCTAssertEqual(full.draft.name, "Renamed")
    XCTAssertEqual(full.draft.endpoints[0].url, "https://new-api.example.com")
    XCTAssertEqual(full.draft.servers[0].password, "new-jenkins-password")
    XCTAssertEqual(full.draft.resources[0].content, "unsaved content")
  }

  func testEndpointDeletionAndUnrelatedInvalidDrafts() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let db = try SQLiteConnection(path: dir.appendingPathComponent("project_manager.sqlite").path)
    let before = try db.rows("SELECT * FROM project_endpoint WHERE type='XXL_JOB'")
    var d = try await store.draft(projectID: id)
    d.endpoints.removeAll { !$0.isXXLJob }; d.endpoints[0].url = "invalid"; d.databases[0].host = ""
    _ = try await store.save(d, projectID: id, section: .endpoints)
    XCTAssertEqual(try db.rows("SELECT * FROM project_endpoint"), before)
    d.endpoints = [Endpoint(type: "API")]
    _ = try await store.save(d, projectID: id, section: .xxlJob)
    XCTAssertTrue(try db.rows("SELECT * FROM project_endpoint").isEmpty)
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.databases.first?.host, initial.databases.first?.host)
  }
  func testNewProjectOnlyBasicThenSameID() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    do { _ = try await store.save(initial, section: .databases); XCTFail("Expected rejection") } catch {}
    let empty = try await store.projects(); XCTAssertTrue(empty.isEmpty)
    var d = initial; d.endpoints[0].url = "invalid"
    let id = try await store.save(d, section: .general)
    let base = try await store.draft(projectID: id)
    XCTAssertTrue(base.git.isEmpty && base.endpoints.isEmpty && base.databases.isEmpty && base.servers.isEmpty && base.resources.isEmpty)
    let same = try await store.save(d, projectID: id, section: .databases); XCTAssertEqual(same, id)
    let projects = try await store.projects(); XCTAssertEqual(projects.count, 1)
    let saved = try await store.draft(projectID: id); XCTAssertEqual(saved.databases.first?.host, d.databases[0].host)
  }
  func testActiveBuildAllowsDatabaseAndJenkinsSave() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let bindings = try await store.bindings(projectID: id); let binding = try XCTUnwrap(bindings.first)
    _ = try await store.reserveBuild(binding, branch: "test", directory: dir)
    var d = try await store.draft(projectID: id)
    d.servers[0].password = "pending-change"; d.databases[0].host = "updated.example.com"
    _ = try await store.save(d, projectID: id, section: .databases)
    _ = try await store.save(d, projectID: id, section: .jenkins)
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.databases.first?.host, "updated.example.com")
    XCTAssertEqual(saved.servers.first?.password, "pending-change")
    let after = try await store.bindings(projectID: id); XCTAssertEqual(after.first?.id, binding.id)
  }
  func testReplaceJobAndServerWhileUnknownThenRecoverOriginal() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let before = try await store.bindings(projectID: id)
    let original = try XCTUnwrap(before.first)
    let record = try await store.reserveBuild(original, branch: "test", directory: dir)
    var q = JenkinsEvent("queued"); q.queueId = 12; q.queueUrl = original.server.baseURL + "/queue/item/12/"
    try await store.event(record, q)
    var error = JenkinsEvent("error"); error.code = "NETWORK_ERROR"; error.message = "拒绝不可信 Jenkins 地址"
    try await store.event(record, error)
    _ = try await store.saveBinding(projectID: id, serverID: original.serverID, type: .api, name: "replacement-api", branchEnabled: false, branchParameter: "", parameters: [])
    let oldRecovery = try await store.recoveryBinding(recordID: record)
    XCTAssertEqual(oldRecovery.name, original.name)
    var draft = try await store.draft(projectID: id)
    draft.servers[0].baseURL = "https://new.example.com"
    var job = ImportedJenkinsJob(); job.name = "new-api"; job.type = .api
    draft.servers[0].importedJobs = [job]
    _ = try await store.save(draft, projectID: id, section: .jenkins)
    let replacement = try await store.bindings(projectID: id)
    XCTAssertEqual(replacement.first?.name, "new-api")
    _ = try await store.reserveBuild(XCTUnwrap(replacement.first), branch: "test", directory: dir)
    do { _ = try await store.recoveryBinding(recordID: record); XCTFail("Must not use new server credentials") } catch {}
    draft.servers.append(initial.servers[0]); draft.servers[1].importedJobs = []
    _ = try await store.save(draft, projectID: id)
    let restored = try await store.recoveryBinding(recordID: record)
    XCTAssertEqual(restored.server.baseURL, original.server.baseURL)
    XCTAssertEqual(restored.name, original.name)
    let records = try await store.builds(projectID: id)
    XCTAssertEqual(records.first(where: { $0.id == record })?.queueID, 12)
    XCTAssertEqual(records.first(where: { $0.id == record })?.status, "UNKNOWN")
  }
  func testReleaseUnknownWithRemoteIDWithoutFakingRemoteResult() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    let bindings = try await store.bindings(projectID: id)
    let binding = try XCTUnwrap(bindings.first)
    let record = try await store.reserveBuild(binding, branch: "test", directory: dir)
    var q = JenkinsEvent("queued"); q.queueId = 12; q.queueUrl = binding.server.baseURL + "/queue/item/12/"
    try await store.event(record, q)
    var e = JenkinsEvent("error"); e.code = "NETWORK_ERROR"; e.message = "拒绝不可信 Jenkins 地址"
    try await store.event(record, e)
    try await store.releaseBuildLock(record)
    let rows = try await store.builds(projectID: id)
    let released = try XCTUnwrap(rows.first)
    XCTAssertFalse(released.active); XCTAssertEqual(released.status, "UNKNOWN"); XCTAssertEqual(released.queueID, 12)
    XCTAssertTrue(released.error.contains("远程状态未确认"))
    let notifications = try await store.pendingNotifications(); XCTAssertFalse(notifications.contains(record))
    _ = try await store.reserveBuild(binding, branch: "test", directory: dir)
    var finished = JenkinsEvent("finished"); finished.result = "SUCCESS"
    try await store.event(record, finished)
    let after = try await store.builds(projectID: id)
    XCTAssertEqual(after.first(where: { $0.id == record })?.status, "UNKNOWN")
  }
  func testInvalidSelectedSectionDoesNotSaveAnything() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    var d = try await store.draft(projectID: id); d.name = "Not saved"; d.databases[0].port = 0
    do { _ = try await store.save(d, projectID: id, section: .databases); XCTFail("Expected rejection") } catch {}
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.name, initial.name); XCTAssertEqual(saved.databases.first?.port, 3306)
  }
  func testPendingJobCleanupKeepsEditsMadeDuringSave() throws {
    let (dir, _, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    // A second pending job is part of the same submitted snapshot.
    var snapshot = initial
    var second = ImportedJenkinsJob(); second.name = "demo-admin-api"; second.type = .admin
    snapshot.servers[0].importedJobs.append(second)
    var live = snapshot
    live.servers[0].importedJobs[1].name = "changed-after-click"
    var newJob = ImportedJenkinsJob(); newJob.name = "added-after-click"
    live.servers[0].importedJobs.append(newJob)
    live.name = "still editing"
    live.discardCommittedJenkinsJobs(from: snapshot)
    XCTAssertEqual(live.servers[0].importedJobs.map(\.name), ["changed-after-click", "added-after-click"])
    XCTAssertEqual(live.name, "still editing")
  }

  func testPendingJobCleanupKeepsChangedServerAndNewIdentity() {
    var job = ImportedJenkinsJob(); job.name = "demo-api"; job.type = .api
    var server = Server(); server.baseURL = "https://old.example.com"; server.importedJobs = [job]
    var snapshot = ProjectDraft(); snapshot.servers = [server]
    var live = snapshot
    live.servers[0].baseURL = "https://new.example.com"
    var added = server; added.id = UUID(); live.servers.append(added)
    live.discardCommittedJenkinsJobs(from: snapshot)
    XCTAssertEqual(live.servers[0].importedJobs, [job])
    XCTAssertEqual(live.servers[1].importedJobs, [job])
  }

  func testPendingJobCleanupDoesNotReplaceUnrelatedDraft() async throws {
    let (dir, store, initial) = try fixture()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.save(initial)
    var live = try await store.draft(projectID: id)
    live.databases[0].host = "submitted.example.com"
    let snapshot = live
    live.databases[0].host = "later-edit.example.com"
    live.resources[0].content = "unsaved resource"
    _ = try await store.save(snapshot, projectID: id, section: .databases)
    let saved = try await store.draft(projectID: id)
    XCTAssertEqual(saved.databases[0].host, "submitted.example.com")
    XCTAssertEqual(live.databases[0].host, "later-edit.example.com")
    XCTAssertEqual(saved.resources[0].content, "original")
    XCTAssertEqual(live.resources[0].content, "unsaved resource")
  }

}
