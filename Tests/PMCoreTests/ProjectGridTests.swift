import Foundation
import XCTest
@testable import PMCore

final class ProjectGridTests: XCTestCase {
  func testAdaptiveColumns() {
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 672), 1)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 911), 1)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 912), 2)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 1002), 2)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 1376), 3)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 1840), 4)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 0), 1)
    XCTAssertEqual(ProjectGridMode.single.columnCount(contentWidth: 1840), 1)
  }
  func testCardBuildAreaReservesTwoRows() {
    XCTAssertEqual(ProjectCardLayout.buildHeight, 112)
    XCTAssertGreaterThanOrEqual(ProjectCardLayout.headerHeight, 30)
    XCTAssertGreaterThanOrEqual(ProjectCardLayout.rowHeight, 28)
    XCTAssertEqual(ProjectCardLayout.buildHeight - ProjectCardLayout.headerHeight - ProjectCardLayout.rowSpacing, 2 * ProjectCardLayout.rowHeight + ProjectCardLayout.rowSpacing)
  }
  func testDashboardLoadingAndSetup() {
    XCTAssertEqual(ProjectDashboardState.resolve(loading: true, ready: false, root: "", total: 0, matches: 0, searching: false), .loading)
    XCTAssertEqual(ProjectDashboardState.resolve(loading: false, ready: true, root: "", total: 0, matches: 0, searching: false), .setup)
    XCTAssertEqual(ProjectDashboardState.resolve(loading: false, ready: false, root: "", total: 0, matches: 0, searching: false), .unavailable)
  }
  func testDashboardEmptyAndSearch() {
    XCTAssertEqual(ProjectDashboardState.resolve(loading: false, ready: true, root: "/projects", total: 0, matches: 0, searching: true), .empty)
    XCTAssertEqual(ProjectDashboardState.resolve(loading: false, ready: true, root: "/projects", total: 10, matches: 0, searching: true), .noMatches)
    XCTAssertEqual(ProjectDashboardState.resolve(loading: true, ready: true, root: "/projects", total: 10, matches: 3, searching: true), .projects)
    XCTAssertEqual(ProjectDashboardState.resolve(loading: false, ready: true, root: "", total: 1, matches: 1, searching: false), .projects)
  }
  func testBuildIndexKeepsCrossProjectRemoteLockAndHistoryOrder() {
    var server = Server()
    server.baseURL = "https://jenkins.example"
    let binding = JenkinsBinding(id: 10, projectID: 1, serverID: 1, type: .api,
      name: "api", server: server, branchEnabled: false, branchParameter: "", parameters: [], timeouts: [:])
    func record(_ id: Int64, projectID: Int64, jobID: Int64, active: Bool, name: String = "api") -> BuildRecord {
      BuildRecord(id: id, jobID: jobID, projectID: projectID, queueID: nil, number: nil, offset: 0,
        projectName: "project", type: .api, serverURL: server.baseURL, jobName: name,
        queueURL: "", buildURL: "", branch: "", status: active ? "RUNNING" : "SUCCESS",
        logPath: "", error: "", time: "", active: active)
    }
    let records = [record(4, projectID: 2, jobID: 20, active: true),
                   record(3, projectID: 1, jobID: 10, active: false),
                   record(2, projectID: 1, jobID: 10, active: false),
                   record(1, projectID: 3, jobID: 30, active: true, name: "other")]
    let index = BuildRecordIndex(records)
    XCTAssertEqual(index.records(projectID: 1).map(\.id), [3, 2])
    XCTAssertEqual(index.blockingRecord(for: binding)?.id, 4)
    XCTAssertEqual(index.record(projectID: 1, type: .api, binding: binding),
                   BuildRecordSelection.record(projectID: 1, type: .api, binding: binding, in: records))
    XCTAssertEqual(index.record(projectID: 1, type: .api, binding: nil)?.id, 3)
    XCTAssertTrue(index.records(projectID: 99).isEmpty)
  }

  func testGridPreferencePersists() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    let initial = try await store.setting("project_grid_mode")
    XCTAssertEqual(initial, "adaptive")
    try await store.setSetting("project_grid_mode", "single")
    let reopened = try ProjectStore(directory: dir)
    let saved = try await reopened.setting("project_grid_mode")
    XCTAssertEqual(saved, "single")
  }
}
