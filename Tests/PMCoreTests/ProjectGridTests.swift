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
  func testCompactWindowPreservesCardWidthAndSearch() {
    let width = WorkspaceWindowLayout.minimumWidth
    let content = width - 2 * WorkspaceWindowLayout.dashboardMargin
    XCTAssertEqual(width, 560)
    XCTAssertEqual(content, 536)
    XCTAssertGreaterThanOrEqual(content, ProjectGridMode.minimumCardWidth)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: content), 1)
    XCTAssertEqual(WorkspaceWindowLayout.searchWidth(windowWidth: width), 144)
    XCTAssertEqual(WorkspaceWindowLayout.searchWidth(windowWidth: 1050), 200)
    XCTAssertEqual(ProjectGridMode.adaptive.columnCount(contentWidth: 936 - 2 * WorkspaceWindowLayout.dashboardMargin), 2)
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

  func testSearchIndexPreservesOrderingAndCounts() {
    func project(_ id: Int64, _ name: String, archived: Bool = false) -> Project {
      Project(id: id, name: name, folder: name, root: "", relativePath: "",
        state: "UNLINKED", source: "CONFIG_ONLY", remark: "", repositories: [], isArchived: archived)
    }
    let projects = [project(1, "Demo Alpha"), project(2, "Beta"), project(3, "DEMO Archive", archived: true)]
    let index = DashboardSearchIndex(projects)
    XCTAssertEqual(index.matching("  demo ").map(\.id), [1, 3])
    XCTAssertEqual(index.matching("  ").map(\.id), [1, 2, 3])
    XCTAssertTrue(index.matching("unknown").isEmpty)
    XCTAssertEqual(index.archivedCount, 1)
    XCTAssertEqual(index.repositoryCount, 0)
  }

  func testSearchRankKeepsArchivedLastAndStableTies() {
    func project(_ id: Int64, archived: Bool = false) -> Project {
      Project(id: id, name: "Demo \(id)", folder: "demo", root: "", relativePath: "", state: "UNLINKED",
        source: "CONFIG_ONLY", remark: "", repositories: [], isArchived: archived)
    }
    let index = DashboardSearchIndex([project(1), project(2), project(3, archived: true), project(4)],
      searchCounts: [1: 1, 2: 4, 3: 100, 4: 1])
    XCTAssertEqual(index.matching("").map(\.id), [2, 1, 4, 3])
    XCTAssertEqual(index.matching("demo").map(\.id), [2, 1, 4, 3])
  }
  func testSearchCountPersistsAndIsDeletedWithProject() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft(); draft.name = "Demo"; draft.folder = "Demo"
    let id = try await store.save(draft)
    try await store.recordSearch(projectID: id)
    try await store.recordSearch(projectID: id)
    let reopened = try ProjectStore(directory: dir)
    let counts = try await reopened.searchCounts()
    XCTAssertEqual(counts[id], 2)
    try await store.delete(projectID: id)
    let remaining = try await reopened.searchCounts()
    XCTAssertNil(remaining[id])
  }
  func testCardRowEqualityIgnoresLogProgressButNotStatusOrRemoteLock() {
    var server = Server()
    server.baseURL = "https://jenkins.example"
    let binding = JenkinsBinding(id: 10, projectID: 1, serverID: 1, type: .api,
      name: "demo-api", server: server, branchEnabled: false, branchParameter: "", parameters: [], timeouts: [:])
    func record(_ status: String, active: Bool, offset: Int64 = 0) -> BuildRecord {
      BuildRecord(id: 1, jobID: 10, projectID: 1, queueID: nil, number: nil, offset: offset,
        projectName: "Demo", type: .api, serverURL: server.baseURL, jobName: binding.name,
        queueURL: "", buildURL: "", branch: "", status: status, logPath: "", error: "", time: "", active: active)
    }
    func rows(_ record: BuildRecord, launching: Set<Int64> = [], failed: Set<Int64> = []) -> [DashboardBuildRow] {
      DashboardBuildRow.make(projectID: 1, repositories: [], bindings: [binding],
        index: BuildRecordIndex([record]), launching: launching, failed: failed)
    }
    let first = record("RUNNING", active: true)
    let progress = first.withLogOffset(4096)
    XCTAssertEqual(progress.offset, 4096)
    XCTAssertEqual(DashboardBuildRecord(first), DashboardBuildRecord(progress))
    XCTAssertEqual(rows(first), rows(progress))
    XCTAssertNotEqual(rows(first), rows(record("SUCCESS", active: false)))
    XCTAssertNotEqual(rows(first), rows(first, launching: [10]))
    XCTAssertNotEqual(rows(first), rows(first, failed: [10]))
    XCTAssertTrue(rows(first).first?.busy == true)
    XCTAssertFalse(rows(record("SUCCESS", active: false)).first?.busy == true)
    let hiddenIdle = DashboardBuildRow.make(projectID: 1, repositories: [], bindings: [binding],
      index: BuildRecordIndex([record("SUCCESS", active: false)]), launching: [], failed: [], hiddenRepositoryTypes: [.api])
    XCTAssertTrue(hiddenIdle.isEmpty)
    let hiddenRunning = DashboardBuildRow.make(projectID: 1, repositories: [], bindings: [binding],
      index: BuildRecordIndex([first]), launching: [], failed: [], hiddenRepositoryTypes: [.api])
    XCTAssertEqual(hiddenRunning.first?.type, .api)
    let other = DashboardBuildRow.make(projectID: 1, repositories: [], bindings: [],
      index: BuildRecordIndex([first]), launching: [], failed: [])
    XCTAssertEqual(other.first?.latest?.id, first.id)
  }

  func testTargetedBuildQuery() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft(); draft.name = "Demo"; draft.folder = "Demo"
    var server = Server(); server.baseURL = "https://jenkins.example.com"; server.username = "demo"; server.password = "fake"
    draft.servers = [server]
    let pid = try await store.save(draft)
    let servers = try await store.servers(projectID: pid)
    let sid = try XCTUnwrap(servers.first?.0)
    _ = try await store.saveBinding(projectID: pid, serverID: sid, type: .api, name: "demo-api",
      branchEnabled: false, branchParameter: "", parameters: [])
    let bindings = try await store.bindings(projectID: pid)
    let binding = try XCTUnwrap(bindings.first)
    let id = try await store.reserveBuild(binding, branch: "test", directory: dir)
    let targeted = try await store.builds(recordIDs: [id, id + 999])
    let all = try await store.builds()
    XCTAssertEqual(targeted, all)
    XCTAssertEqual(targeted.map(\.id), [id])
    let empty = try await store.builds(recordIDs: [])
    XCTAssertTrue(empty.isEmpty)
  }

  func testTargetedProjectSnapshotMatchesBulkReadAndDoesNotMixResources() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var alpha = ProjectDraft()
    alpha.name = "Alpha"; alpha.folder = "alpha"
    alpha.git[.api] = "https://git.example.com/alpha-api.git"
    let extra = try XCTUnwrap(RepoType.named("alpha-agent-api"))
    alpha.git[extra] = "https://git.example.com/alpha-agent-api.git"
    var endpoint = Endpoint(type: "API"); endpoint.name = "Alpha API"; endpoint.url = "https://alpha.example.com"
    alpha.endpoints = [endpoint]
    let alphaID = try await store.save(alpha)
    var beta = ProjectDraft()
    beta.name = "Beta"; beta.folder = "beta"; beta.git[.api] = "https://git.example.com/beta-api.git"
    let betaID = try await store.save(beta)
    try await store.setArchived(projectID: alphaID, archived: true)
    let all = try await store.projects()
    XCTAssertEqual(all.map(\.id), [betaID, alphaID])
    let targeted = try await store.project(projectID: alphaID)
    XCTAssertEqual(targeted, all.last)
    let detail = try await store.detailSnapshot(projectID: alphaID)
    XCTAssertEqual(detail.project, targeted)
    XCTAssertEqual(detail.draft.git, alpha.git)
    XCTAssertEqual(detail.draft.endpoints.map(\.url), [endpoint.url])
    let other = try await store.draft(projectID: betaID)
    XCTAssertEqual(other.git, beta.git)
    XCTAssertTrue(other.endpoints.isEmpty)
    let missing = try await store.project(projectID: -1)
    XCTAssertNil(missing)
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
