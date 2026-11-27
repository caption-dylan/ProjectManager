import XCTest
@testable import PMCore

final class XXLJobEditorTests: XCTestCase {
  func testImportSeparatesXXLJobFromOtherEndpoints() throws {
    let draft = ImportParser.parse("""
    #XXL-Job
    https://jobs.example.com/xxl-job-admin/
    admin
    demo-password
    #API
    https://demo-test-api.example.com
    """).draft
    let jobs = draft.endpoints.filter(\.isXXLJob)
    let addresses = draft.endpoints.filter { !$0.isXXLJob }
    XCTAssertEqual(jobs.count, 1)
    XCTAssertEqual(addresses.count, 1)
    let job = try XCTUnwrap(jobs.first)
    XCTAssertEqual(job.username, "admin")
    XCTAssertEqual(job.password, "demo-password")
    XCTAssertEqual(addresses.first?.type, "API")
    XCTAssertNoThrow(try BrowserLoginPlan(target: job.url, type: job.type, user: job.username, password: job.password, config: job.login))
  }

  func testSeparateEditingPreservesBothEndpointGroups() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft()
    draft.name = "Demo"; draft.folder = "Demo"
    var api = Endpoint(type: "API")
    api.url = "https://api.example.com"
    var job = Endpoint(type: "XXL_JOB")
    job.name = "调度中心"; job.url = "https://jobs.example.com/xxl-job-admin/"
    job.environment = "PROD"; job.username = "admin"; job.password = "demo-password"
    job.browser = "SAFARI"; job.login.enabled = true; job.login.path = "/xxl-job-admin/toLogin"
    draft.endpoints = [api, job]
    let id = try await store.save(draft)
    var loaded = try await store.draft(projectID: id)
    XCTAssertEqual(loaded.endpoints.filter(\.isXXLJob).count, 1)
    XCTAssertEqual(loaded.endpoints.filter { !$0.isXXLJob }.count, 1)
    let index = try XCTUnwrap(loaded.endpoints.firstIndex(where: \.isXXLJob))
    loaded.endpoints[index].password = "new-password"
    _ = try await store.save(loaded, projectID: id)
    loaded = try await store.draft(projectID: id)
    let updated = try XCTUnwrap(loaded.endpoints.first(where: \.isXXLJob))
    XCTAssertEqual(updated.password, "new-password")
    XCTAssertEqual(updated.environment, "PROD")
    XCTAssertEqual(updated.browser, "SAFARI")
    XCTAssertEqual(updated.login, job.login)
    XCTAssertEqual(loaded.endpoints.first(where: { !$0.isXXLJob })?.url, api.url)
    loaded.endpoints.removeAll(where: \.isXXLJob)
    _ = try await store.save(loaded, projectID: id)
    let final = try await store.draft(projectID: id)
    XCTAssertEqual(final.endpoints.map(\.type), ["API"])
  }
}
