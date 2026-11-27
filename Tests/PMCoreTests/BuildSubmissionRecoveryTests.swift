import Foundation
import XCTest
@testable import PMCore

final class BuildSubmissionRecoveryTests: XCTestCase {
  private func fixture() async throws -> (URL, ProjectStore, Int64, JenkinsBinding) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft(); draft.name = "Demo"; draft.folder = "Demo"
    var server = Server(); server.baseURL = "https://jenkins.example.com"; server.username = "demo"; server.password = "fake"
    draft.servers = [server]
    let pid = try await store.save(draft)
    let servers = try await store.servers(projectID: pid)
    _ = try await store.saveBinding(projectID: pid, serverID: XCTUnwrap(servers.first?.0), type: .api, name: "demo-api", branchEnabled: false, branchParameter: "", parameters: [])
    let bindings = try await store.bindings(projectID: pid)
    return (dir, store, pid, try XCTUnwrap(bindings.first))
  }
  func testSubmissionTimeoutRemainsUnknownUntilExplicitRelease() async throws {
    let (dir, store, pid, binding) = try await fixture(); defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.reserveBuild(binding, branch: "test", directory: dir)
    let marked = try await store.markSubmissionUnknownIfPending(id, message: "超时")
    XCTAssertTrue(marked)
    let rows = try await store.builds(projectID: pid)
    XCTAssertEqual(rows.first?.status, "UNKNOWN"); XCTAssertEqual(rows.first?.active, true)
    XCTAssertNil(rows.first?.queueID); XCTAssertNil(rows.first?.number)
    let repeated = try await store.markSubmissionUnknownIfPending(id, message: "再次超时")
    XCTAssertFalse(repeated)
    do { _ = try await store.reserveBuild(binding, branch: "test", directory: dir); XCTFail("未核实任务不能重复提交") } catch {}
    try await store.releaseBuildLock(id)
    let released = try await store.builds(projectID: pid)
    XCTAssertEqual(released.first?.status, "UNKNOWN"); XCTAssertEqual(released.first?.active, false)
    // Late remote events cannot change a released record.
    var q = JenkinsEvent("queued"); q.queueId = 7; q.queueUrl = "https://jenkins.example.com/queue/item/7/"
    try await store.event(id, q)
    let late = try await store.builds(projectID: pid)
    XCTAssertNil(late.first?.queueID); XCTAssertEqual(late.first?.active, false)
    _ = try await store.reserveBuild(binding, branch: "test", directory: dir)
  }
  func testManualAttachmentPersistsAndClearsUnknownWithoutResubmission() async throws {
    let (dir, store, pid, binding) = try await fixture(); defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.reserveBuild(binding, branch: "test", directory: dir)
    _ = try await store.markSubmissionUnknownIfPending(id, message: "missing Location")
    do {
      _ = try await store.attachManualBuild(id, number: 42, url: "https://wrong.example.com/job/demo-api/42/")
      XCTFail("wrong origin")
    } catch {}
    let attached = try await store.attachManualBuild(id, number: 42, url: "https://jenkins.example.com/job/demo-api/42/")
    XCTAssertEqual(attached.number, 42); XCTAssertEqual(attached.status, "RUNNING"); XCTAssertEqual(attached.error, "")
    let args = JenkinsProcess(script: URL(fileURLWithPath: "/tmp/script"), helper: URL(fileURLWithPath: "/tmp/helper"), binding: binding, branch: "test", resume: attached).invocationArguments
    XCTAssertTrue(args.contains("--resume-build")); XCTAssertFalse(args.contains("--param"))
    let reopened = try ProjectStore(directory: dir)
    let persisted = try await reopened.builds(projectID: pid)
    XCTAssertEqual(persisted.first?.number, 42)
    try await store.releaseBuildLock(id)
    let other = try await store.reserveBuild(binding, branch: "test", directory: dir)
    _ = try await store.markSubmissionUnknownIfPending(other, message: "missing Location")
    do {
      _ = try await store.attachManualBuild(other, number: 42, url: "https://jenkins.example.com/job/demo-api/42/")
      XCTFail("duplicate association")
    } catch {}
  }
  func testWatchdogCannotOverwriteKnownRemoteTaskOrTerminalState() async throws {
    let (dir, store, pid, binding) = try await fixture(); defer { try? FileManager.default.removeItem(at: dir) }
    let id = try await store.reserveBuild(binding, branch: "test", directory: dir)
    var q = JenkinsEvent("queued"); q.queueId = 7; q.queueUrl = "https://jenkins.example.com/queue/item/7/"
    try await store.event(id, q)
    let marked = try await store.markSubmissionUnknownIfPending(id, message: "超时")
    XCTAssertFalse(marked)
    let queued = try await store.builds(projectID: pid)
    XCTAssertEqual(queued.first?.status, "QUEUED"); XCTAssertEqual(queued.first?.queueID, 7)
    var end = JenkinsEvent("finished"); end.result = "SUCCESS"; try await store.event(id, end)
    let terminal = try await store.markSubmissionUnknownIfPending(id, message: "超时")
    XCTAssertFalse(terminal)
    let final = try await store.builds(projectID: pid); XCTAssertEqual(final.first?.status, "SUCCESS")
  }
  func testRetiredBindingAndCrossProjectRemoteLockRemainDiscoverable() async throws {
    let (dir, store, pid, binding) = try await fixture(); defer { try? FileManager.default.removeItem(at: dir) }
    let old = try await store.reserveBuild(binding, branch: "test", directory: dir)
    _ = try await store.saveBinding(projectID: pid, serverID: binding.serverID, type: .api, name: "replacement-api", branchEnabled: false, branchParameter: "", parameters: [])
    let bindings = try await store.bindings(projectID: pid)
    let replacement = try XCTUnwrap(bindings.first)
    let rows = try await store.builds()
    XCTAssertNil(BuildRecordSelection.blockingRecord(for: replacement, in: rows))
    XCTAssertEqual(BuildRecordSelection.record(projectID: pid, type: .api, binding: replacement, in: rows)?.id, old)
    XCTAssertEqual(BuildRecordSelection.record(projectID: pid, type: .api, binding: nil, in: rows)?.id, old)
    // Different binding/project ID, same remote identity (database lock is global).
    let other = JenkinsBinding(id: 999, projectID: 999, serverID: 999, type: .api, name: binding.name, server: binding.server, branchEnabled: false, branchParameter: "", parameters: [], timeouts: [:])
    XCTAssertEqual(BuildRecordSelection.blockingRecord(for: other, in: rows)?.id, old)
    XCTAssertEqual(BuildRecordSelection.record(projectID: 999, type: .api, binding: other, in: rows)?.id, old)
    // An unrelated active record never supplies a blocker to another job.
    XCTAssertNil(BuildRecordSelection.record(projectID: 999, type: .api, binding: replacement, in: rows))
  }
  func testSubmissionDeadlineIsBoundedAndRespectsRequestTimeout() {
    XCTAssertEqual(BuildRecordSelection.submissionWaitSeconds(requestTimeout: 60, connectTimeout: 10), 290)
    XCTAssertEqual(BuildRecordSelection.submissionWaitSeconds(requestTimeout: 1, connectTimeout: 1), 120)
    XCTAssertEqual(BuildRecordSelection.submissionWaitSeconds(requestTimeout: Int.max, connectTimeout: Int.max), 21630)
  }
}
