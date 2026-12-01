import XCTest
@testable import PMCore

final class MixedProjectImportRegressionTests: XCTestCase {
  // Reproduce the structure of the reported input with documentation-only
  // addresses and synthetic credentials. Never commit customer credentials.
  func testMixedProjectWithRepeatedEndpointsAndExecutors() throws {
    var seed = ProjectDraft()
    seed.name = "demo"
    let result = ImportParser.parse("""
      #Git
      http://git.example.com:8093/demo/demo-super-admin-api.git
      http://git.example.com:8093/demo/demo-api.git
      http://git.example.com:8093/demo/demo-agent-admin-api.git

      #测试 admin api
      https://test-demo-agent-api.example.com
      #测试 若依
      https://test-demo-agent-ui.example.com
      admin
      fake-web-agent
      #测试 admin api
      https://test-demo-admin-api.example.com
      #测试 若依
      https://test-demo-admin-ui.example.com
      admin
      fake-web-admin
      #测试 h5
      https://test-demo-h5.example.com
      #测试 api
      https://test-demo-api.example.com
      #测试 api
      https://test-demo-lottery-api.example.com/
      #测试 若依
      https://test-demo-lottery-admin.example.com/
      admin
      fake-web-lottery

      #测试 Jenkins
      http://192.0.2.10:8082/view/demo/
      admin
      Fake#Pwd=#P&,K2@7#

      #测试 XXL-Job
      https://jobs.example.com/xxl-job-admin
      demo-api
      demo-admin-api
      demo-agent-api
      admin
      Fake&Dtr6#3N94R

      #测试 mysql
      192.0.2.10:53306
      root
      Fake@mysql^w%
      业务数据库：test_demo
      调度数据库：demo_xxl_job

      #测试 redis
      192.0.2.10:56379
      Index: 2
      Fake+redis@#ER

      #测试 clickhouse
      192.0.2.10:8123/demo_default
      default
      fake-clickhouse
      """, preserving: seed)
    let d = result.draft
    XCTAssertEqual(d.git.count, 3)
    XCTAssertEqual(d.git[.admin], "http://git.example.com:8093/demo/demo-super-admin-api.git")
    let agent = try XCTUnwrap(RepoType.named("demo-agent-admin-api"))
    XCTAssertEqual(d.git[agent], "http://git.example.com:8093/demo/demo-agent-admin-api.git")
    XCTAssertEqual(d.endpoints.map(\.type), ["ADMIN_API", "RUOYI_ADMIN", "ADMIN_API", "RUOYI_ADMIN", "H5", "API", "API", "RUOYI_ADMIN", "XXL_JOB"])
    XCTAssertTrue(d.endpoints.allSatisfy { $0.environment == "TEST" })
    XCTAssertEqual(Set(d.endpoints.filter { !$0.isXXLJob }.map(\.name)).count, 8)
    XCTAssertEqual(d.endpoints.filter { $0.type == "RUOYI_ADMIN" }.map(\.password), ["fake-web-agent", "fake-web-admin", "fake-web-lottery"])
    let jenkins = try XCTUnwrap(d.servers.first)
    XCTAssertEqual(d.servers.count, 1)
    XCTAssertEqual(jenkins.baseURL, "http://192.0.2.10:8082")
    XCTAssertEqual(jenkins.viewURL, "http://192.0.2.10:8082/view/demo/")
    XCTAssertEqual(jenkins.username, "admin")
    XCTAssertEqual(jenkins.password, "Fake#Pwd=#P&,K2@7#")
    XCTAssertTrue(jenkins.importedJobs.isEmpty)
    let job = try XCTUnwrap(d.endpoints.first(where: \.isXXLJob))
    XCTAssertEqual(job.username, "admin")
    XCTAssertEqual(job.password, "Fake&Dtr6#3N94R")
    XCTAssertEqual(job.remark, "执行器：demo-api、demo-admin-api、demo-agent-api")
    XCTAssertEqual(d.databases.map(\.type), ["MYSQL", "REDIS", "CLICKHOUSE"])
    guard d.databases.count == 3 else { return }
    XCTAssertEqual(d.databases.map(\.port), [53306, 56379, 8123])
    XCTAssertEqual(d.databases[0].schemas.map(\.name), ["test_demo", "demo_xxl_job"])
    XCTAssertEqual(d.databases[0].schemas.map(\.label), ["业务库", "调度库"])
    XCTAssertEqual(d.databases[0].password, "Fake@mysql^w%")
    XCTAssertEqual(d.databases[1].index, 2)
    XCTAssertEqual(d.databases[1].username, "")
    XCTAssertEqual(d.databases[1].password, "Fake+redis@#ER")
    XCTAssertEqual(d.databases[2].schemas.map(\.name), ["demo_default"])
    XCTAssertEqual(d.databases[2].username, "default")
    XCTAssertEqual(d.databases[2].password, "fake-clickhouse")
    XCTAssertTrue(result.warnings.isEmpty, result.warnings.joined(separator: "\n"))
  }

  func testXXLJobExecutorsWithLabeledCredentialsAndExistingRemark() throws {
    let result = ImportParser.parseWebResources("""
      https://jobs.example.com/xxl-job-admin/
      demo-api
      demo-agent-api
      username: operator
      password: fake-secret
      备注: test scheduler
      """, projectName: "Demo", scope: .xxlJob)
    let job = try XCTUnwrap(result.draft.endpoints.first)
    XCTAssertEqual(job.username, "operator")
    XCTAssertEqual(job.password, "fake-secret")
    XCTAssertEqual(job.remark, "test scheduler\n执行器：demo-api、demo-agent-api")
    XCTAssertTrue(result.warnings.isEmpty)
  }

  func testXXLJobExecutorsWithoutCredentialsAreNotUsedAsCredentials() throws {
    let result = ImportParser.parse("""
      #XXL-Job
      https://jobs.example.com/xxl-job-admin/
      demo-api
      demo-admin-api
      demo-agent-api
      """)
    let job = try XCTUnwrap(result.draft.endpoints.first)
    XCTAssertTrue(job.username.isEmpty)
    XCTAssertTrue(job.password.isEmpty)
    XCTAssertTrue(job.remark.contains("demo-agent-api"))
    XCTAssertTrue(result.warnings.contains { $0.contains("凭据不完整") })
  }

  func testLongSchemaLabelsWithoutColon() throws {
    let result = ImportParser.parseDatabases("""
      #MySQL
      db.example.com:53306
      root
      fake-secret
      业务数据库 main
      调度数据库 scheduler
      """, projectName: "Demo")
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.schemas.map(\.name), ["main", "scheduler"])
    XCTAssertEqual(db.schemas.map(\.label), ["业务库", "调度库"])
    XCTAssertEqual(db.password, "fake-secret")
    XCTAssertTrue(result.warnings.isEmpty)
  }
}
