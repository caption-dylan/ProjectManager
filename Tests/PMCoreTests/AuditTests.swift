import Foundation
import XCTest
@testable import PMCore

final class AuditTests: XCTestCase {
  func testParameterIdentityStableAndCodable() throws {
    var p = JenkinsParameter(name: "ENV", value: "test")
    let id = p.id
    p.name = "TARGET_ENV"
    XCTAssertEqual(p.id, id)
    let decoded = try JSONDecoder().decode(JenkinsParameter.self, from: JSONEncoder().encode(p))
    XCTAssertEqual(decoded, p)
  }
  func testWrapperFindsBundledHelperAndEmitsMissingDependency() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let resource = dir.appendingPathComponent("ProjectManager.app/Contents/Resources/PMCore.bundle/Contents/Resources")
    let helpers = dir.appendingPathComponent("ProjectManager.app/Contents/Helpers")
    try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
    let script = resource.appendingPathComponent("jenkins-build.sh")
    try FileManager.default.copyItem(at: XCTUnwrap(JenkinsResources.script), to: script)
    let helper = helpers.appendingPathComponent("JenkinsHelper")
    try Data("#!/bin/bash\nprintf '%s\\n' \"$@\"\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    func call(_ args: [String], override: String? = nil) throws -> (Int32, String) {
      let p = Process(), pipe = Pipe()
      p.executableURL = URL(fileURLWithPath: "/bin/bash")
      p.arguments = [script.path] + args
      var env = ProcessInfo.processInfo.environment
      env.removeValue(forKey: "PM_JENKINS_HELPER")
      if let override { env["PM_JENKINS_HELPER"] = override }
      p.environment = env
      p.standardOutput = pipe
      try p.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
    let ok = try call(["--param", "git_branch=origin/test"])
    XCTAssertEqual(ok.0, 0)
    XCTAssertEqual(ok.1, "--param\ngit_branch=origin/test\n")
    let fail = try call(["--output-mode", "jsonl"], override: "/nonexistent/helper")
    XCTAssertEqual(fail.0, 1)
    XCTAssertEqual(try JSONDecoder().decode(JenkinsEvent.self, from: Data(fail.1.utf8)).code, "DEPENDENCY_MISSING")
  }
  func testRejectStaleBindingAfterConfigurationChange() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ProjectDraft()
    draft.name = "Demo"; draft.folder = "Demo"
    var server = Server()
    server.baseURL = "https://jenkins.example.com"; server.username = "demo"; server.password = "fake"
    draft.servers = [server]
    let pid = try await store.save(draft)
    let servers = try await store.servers(projectID: pid)
    let sid = try XCTUnwrap(servers.first?.0)
    _ = try await store.saveBinding(projectID: pid, serverID: sid, type: .api, name: "demo-api", branchEnabled: true, branchParameter: "BRANCH", parameters: [])
    let before = try await store.bindings()
    let old = try XCTUnwrap(before.first)
    _ = try await store.saveBinding(projectID: pid, serverID: sid, type: .api, name: "demo-api", branchEnabled: true, branchParameter: "git_branch", parameters: [], branchPrefix: "origin/")
    do {
      _ = try await store.reserveBuild(old, branch: "test", directory: dir)
      XCTFail("stale configuration accepted")
    } catch { XCTAssertTrue(error.localizedDescription.contains("变更")) }
    let current = try await store.bindings()
    _ = try await store.reserveBuild(XCTUnwrap(current.first), branch: "test", directory: dir)
  }
}
