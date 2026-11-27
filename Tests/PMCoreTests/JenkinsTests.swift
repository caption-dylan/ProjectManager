import Foundation
import XCTest

@testable import PMCore

final class JenkinsTests: XCTestCase {
  func testBranchDetectionAndNoBranchArguments() throws {
    let env = JenkinsParameter(name: "ENV", value: "test")
    let branch = JenkinsParameter(name: "BRANCH")
    XCTAssertNil(JenkinsBranchDetection.parameterName([] , preferred: "BRANCH"))
    XCTAssertNil(JenkinsBranchDetection.parameterName([env], preferred: "BRANCH"))
    XCTAssertEqual(JenkinsBranchDetection.parameterName([env, branch]), "BRANCH")
    XCTAssertEqual(JenkinsBranchDetection.parameterName([.init(name: "REF")], preferred: "REF"), "REF")
    XCTAssertNil(JenkinsBranchDetection.parameterName([branch, .init(name: "other_branch")]))
    var server = Server()
    server.baseURL = "https://jenkins.example.com"
    server.username = "demo"
    server.password = "fake"
    func arguments(_ enabled: Bool, _ parameters: [JenkinsParameter]) -> [String] {
      let binding = JenkinsBinding(id: 1, projectID: 1, serverID: 1, type: .api,
        name: "demo-api", server: server, branchEnabled: enabled, branchParameter: "BRANCH",
        parameters: parameters, timeouts: [:])
      return JenkinsProcess(script: URL(fileURLWithPath: "/tmp/script"),
        helper: URL(fileURLWithPath: "/tmp/helper"), binding: binding, branch: "test").invocationArguments
    }
    XCTAssertFalse(arguments(false, []).contains("--param"))
    XCTAssertFalse(arguments(false, [env]).contains("BRANCH=test"))
    XCTAssertTrue(arguments(false, [env]).contains("ENV=test"))
    XCTAssertTrue(arguments(true, []).contains("BRANCH=test"))
  }
  func testRemoteBranchFormatAndMigration() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // Fresh initialization runs the version-1 schema and upgrades it to version 2.
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft()
    draft.name = "Demo"
    draft.folder = "Demo"
    var server = Server()
    server.baseURL = "https://jenkins.example.com"
    server.username = "demo"
    server.password = "fake"
    draft.servers = [server]
    let pid = try await store.save(draft)
    let servers = try await store.servers(projectID: pid)
    let sid = try XCTUnwrap(servers.first?.0)
    _ = try await store.saveBinding(projectID: pid, serverID: sid, type: .api, name: "demo-api", branchEnabled: true, branchParameter: "git_branch", parameters: [], branchPrefix: "origin/")
    let reopened = try ProjectStore(directory: dir)
    let bindings = try await reopened.bindings()
    let b = try XCTUnwrap(bindings.first)
    XCTAssertEqual(b.branchPrefix, "origin/")
    XCTAssertEqual(b.wireBranch("test"), "origin/test")
    XCTAssertEqual(b.wireBranch("origin/test"), "origin/test")
    XCTAssertEqual(b.wireBranch("fn_statistics"), "origin/fn_statistics")
    let process = JenkinsProcess(script: URL(fileURLWithPath: "/tmp/script"), helper: URL(fileURLWithPath: "/tmp/helper"), binding: b, branch: "test")
    XCTAssertTrue(process.invocationArguments.contains("git_branch=origin/test"))
    _ = try await reopened.reserveBuild(b, branch: "test", directory: dir)
    let records = try await reopened.builds()
    XCTAssertEqual(records.first?.branch, "origin/test")
    let defs = JenkinsClient.definitions(["property": [["parameterDefinitions": [["name": "git_branch", "_class": "net.uaznia.lukanus.hudson.plugins.gitparameter.GitParameterDefinition", "defaultParameterValue": ["value": "origin/test"]]]]]])
    XCTAssertEqual(defs.first?.branchPrefixHint, "origin/")
    XCTAssertEqual(JenkinsBranchDetection.parameterName(defs), "git_branch")
    XCTAssertEqual(JenkinsBranchDetection.prefixHint(defaultValue: "", choices: ["origin/test", "origin/master"]), "origin/")
    XCTAssertNil(JenkinsBranchDetection.prefixHint(defaultValue: "", choices: []))
    XCTAssertEqual(JenkinsBranchDetection.wireValue("test", prefix: ""), "test")
  }

  func testFormAndCrossOrigin() throws {
    let form = try JenkinsForm.parse(
      "<form action='other'><input name='a'></form><form action='/jenkins/j_spring_security_check'><input name='j_username'><input name='j_password'><input type='hidden' name='from' value='a&amp;b&#x2F;c'></form>"
    )
    XCTAssertEqual(form.action, "/jenkins/j_spring_security_check")
    XCTAssertEqual(form.fields.first?.1, "a&b/c")
    XCTAssertThrowsError(try JenkinsForm.parse("<form action='/bad'><input name='x'></form>"))
    var s = Server()
    s.baseURL = "https://jenkins.example.com/jenkins"
    s.username = "admin"
    s.password = "fake"
    let c = try JenkinsClient(s)
    XCTAssertEqual(
      try c.jobURL("folder/a b").absoluteString,
      "https://jenkins.example.com/jenkins/job/folder/job/a%20b/")
    XCTAssertThrowsError(try c.trusted("https://evil.example.com/jenkins"))
    XCTAssertThrowsError(try c.trusted("https://jenkins.example.com/other"))
  }
  func testManualBuildVerificationAgainstMock() throws {
    guard let root = ProcessInfo.processInfo.environment["PM_MOCK_JENKINS"], let password = ProcessInfo.processInfo.environment["JENKINS_PASSWORD"] else { throw XCTSkip("mock required") }
    var server = Server(); server.baseURL = root; server.username = "admin"; server.password = password; server.allowHTTP = true
    let client = try JenkinsClient(server)
    try client.authenticate()
    XCTAssertEqual(try client.verifiedManualBuild(job: "folder/demo-api", number: 128).absoluteString, root + "/job/folder/job/demo-api/128")
    XCTAssertThrowsError(try client.verifiedManualBuild(job: "folder/demo-api", number: 129))
    XCTAssertThrowsError(try client.verifiedManualBuild(job: "other", number: 128))
  }
  func testJSONLineSplitUTF8AndInvalid() throws {
    var e = JenkinsEvent("log")
    e.message = "中文\nabc"
    e.startOffset = 0
    e.offset = 10
    let d = try JSONEncoder().encode(e) + Data([10])
    var p = JSONLineDecoder()
    var received: [JenkinsEvent] = []
    for byte in d { received += try p.append(Data([byte])) }
    try p.finish()
    XCTAssertEqual(received.count, 1)
    XCTAssertEqual(received.first?.message, e.message)
    XCTAssertThrowsError(try p.append(Data("invalid\n".utf8)))
  }
  func testBrowserPlans() throws {
    for t in ["RUOYI_ADMIN", "THINKPHP_ADMIN", "JENKINS", "XXL_JOB"] {
      let plan = try BrowserLoginPlan(
        target: "https://demo.example.com/admin", type: t, user: "admin", password: "fake$'\"\\\n#",
        config: LoginConfig())
      XCTAssertTrue(plan.fillScript.contains("location.origin"))
      XCTAssertTrue(plan.fillScript.contains("SUBMITTED"))
      XCTAssertFalse(plan.probeScript.contains("fake"))
    }
    var config = LoginConfig()
    config.enabled = true
    config.path = "https://evil.example.com/login"
    config.username = "input"
    config.password = "input"
    config.submit = "button"
    XCTAssertThrowsError(
      try BrowserLoginPlan(
        target: "https://demo.example.com", type: "OTHER", user: "admin", password: "fake",
        config: config))
  }
  func testBindingLogAndRecoveryPersistence() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var d = ProjectDraft()
    d.name = "Demo"
    d.folder = "Demo"
    var s = Server()
    s.baseURL = "https://jenkins.example.com"
    s.username = "demo"
    s.password = "fake"
    d.servers = [s]
    var ep = Endpoint()
    ep.url = "https://example.com"
    ep.login.enabled = true
    ep.login.username = "#account"
    d.endpoints = [ep]
    let pid = try await store.save(d)
    let servers = try await store.servers(projectID: pid)
    let sid = try XCTUnwrap(servers.first?.0)
    let jid = try await store.saveBinding(
      projectID: pid, serverID: sid, type: .api, name: "folder/demo-api", branchEnabled: true,
      branchParameter: "BRANCH", parameters: [.init(name: "ENV", value: "test")])
    let bindings = try await store.bindings()
    let b = try XCTUnwrap(bindings.first)
    XCTAssertEqual(b.id, jid)
    let id = try await store.reserveBuild(b, branch: "feature/demo", directory: dir)
    do {
      _ = try await store.reserveBuild(b, branch: "test", directory: dir)
      XCTFail("重复提交")
    } catch {}
    var q = JenkinsEvent("queued")
    q.queueId = 11
    q.queueUrl = "https://jenkins.example.com/queue/item/11/"
    try await store.event(id, q)
    var started = JenkinsEvent("started")
    started.buildNumber = 22
    started.buildUrl = "https://jenkins.example.com/job/folder/job/demo-api/22/"
    try await store.event(id, started)
    var l = JenkinsEvent("log")
    l.message = "第一段\n"
    l.startOffset = 0
    l.offset = 100
    try await store.event(id, l)
    try await store.event(id, l)
    let active = try await store.builds(activeOnly: true)
    let row = try XCTUnwrap(active.first)
    XCTAssertEqual(row.offset, 100)
    XCTAssertEqual(row.number, 22)
    XCTAssertEqual(row.branch, "feature/demo")
    XCTAssertEqual(try String(contentsOfFile: row.logPath, encoding: .utf8), "第一段\n")
    var unknown = JenkinsEvent("error")
    unknown.code = "NETWORK_ERROR"
    unknown.message = "network"
    try await store.event(id, unknown)
    let reopened = try ProjectStore(directory: dir)
    let recover = try await reopened.builds(activeOnly: true)
    XCTAssertEqual(recover.first?.status, "UNKNOWN")
    XCTAssertEqual(recover.first?.queueID, 11)
    var final = JenkinsEvent("finished")
    final.result = "SUCCESS"
    try await reopened.event(id, final)
    let terminal = try await reopened.builds()
    XCTAssertEqual(terminal.first?.status, "SUCCESS")
    XCTAssertEqual(terminal.first?.active, false)
    let draft = try await reopened.draft(projectID: pid)
    XCTAssertEqual(draft.endpoints.first?.login.username, "#account")
    try await reopened.delete(projectID: pid)
    XCTAssertFalse(FileManager.default.fileExists(atPath: row.logPath))
  }
  func testHistoryRetention() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var d = ProjectDraft()
    d.name = "Retention"
    d.folder = "Retention"
    var s = Server()
    s.baseURL = "https://jenkins.example.com"
    s.username = "admin"
    s.password = "fake"
    d.servers = [s]
    let pid = try await store.save(d)
    let servers = try await store.servers(projectID: pid)
    let sid = try XCTUnwrap(servers.first?.0)
    _ = try await store.saveBinding(
      projectID: pid, serverID: sid, type: .api, name: "demo-api", branchEnabled: false,
      branchParameter: "", parameters: [])
    let bindings = try await store.bindings()
    let b = try XCTUnwrap(bindings.first)
    var oldest: Int64 = 0
    for i in 0..<103 {
      let id = try await store.reserveBuild(b, branch: "test", directory: dir)
      if i == 0 { oldest = id }
      var e = JenkinsEvent("error")
      e.code = "AUTH_FAILED"
      e.message = "test"
      try await store.event(id, e)
    }
    let records = try await store.builds()
    XCTAssertEqual(records.count, 100)
    XCTAssertFalse(records.contains { $0.id == oldest })
  }
  func testMockProcessBridge() async throws {
    guard let base = ProcessInfo.processInfo.environment["PM_MOCK_JENKINS"],
      let helper = ProcessInfo.processInfo.environment["PM_JENKINS_HELPER"],
      let script = JenkinsResources.script
    else { throw XCTSkip("需要本地模拟 Jenkins") }
    var s = Server()
    s.baseURL = base
    s.allowHTTP = true
    s.username = "admin"
    s.password = "Fake$'\"+%@#\\"
    let b = JenkinsBinding(
      id: 1, projectID: 1, serverID: 1, type: .api, name: "folder/demo-api", server: s,
      branchEnabled: false, branchParameter: "", parameters: [], timeouts: ["poll_interval": 1])
    let p = JenkinsProcess(
      script: script, helper: URL(fileURLWithPath: helper), binding: b, branch: "test")
    var events: [JenkinsEvent] = []
    for try await e in p.events() { events.append(e) }
    XCTAssertEqual(events.last?.result, "SUCCESS")
    XCTAssertEqual(events.filter { $0.event == "log" }.first?.message, "开始\n完成\n")
  }
  func testMockDiscoveryIfConfigured() throws {
    guard let url = ProcessInfo.processInfo.environment["PM_MOCK_JENKINS"] else {
      throw XCTSkip("由 scripts/test-jenkins-mock.py 提供本地服务器")
    }
    var s = Server()
    s.baseURL = url
    s.viewURL = url + "/view/demo/"
    s.username = "admin"
    s.password = "Fake$'\"+%@#\\"
    s.allowHTTP = true
    let c = try JenkinsClient(s)
    try c.authenticate()
    let jobs = try c.jobs()
    XCTAssertEqual(jobs.map(\.name), ["folder/demo-api"])
    let p = try c.parameters("folder/demo-api")
    XCTAssertTrue(p.contains { $0.name == "BRANCH" && $0.options.isEmpty })
    XCTAssertTrue(p.contains { $0.name == "ENV" && $0.options == ["test", "dev"] })
    try c.stop(queue: 123, buildURL: "")
    try c.stop(queue: 123, buildURL: url + "/job/folder/job/demo-api/128/")
    let record = BuildRecord(id: 1, jobID: 1, projectID: 1, queueID: 123, number: nil, offset: 0,
      projectName: "Demo", type: .api, serverURL: url, jobName: "folder/demo-api", queueURL: "", buildURL: "", branch: "test", status: "UNKNOWN", logPath: "", error: "", time: "", active: true)
    try c.stop(record: record)

  }
}
