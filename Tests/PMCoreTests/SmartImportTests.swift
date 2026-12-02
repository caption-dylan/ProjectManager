import XCTest

@testable import PMCore

final class SmartImportTests: XCTestCase {
  func testNumericHostsAndNumberedAddressLines() {
    let result = ImportParser.parse("""
      #mysql
      192.0.2.10:3306
      username: reader
      password: example
      2. 192.0.2.11:3306
      username: reader
      password: example
      #访问地址
      3.https://demo-api.example.com
      """)
    XCTAssertEqual(result.draft.databases.map(\.host), ["192.0.2.10", "192.0.2.11"])
    XCTAssertEqual(result.draft.endpoints.first?.url, "https://demo-api.example.com")
  }

  func testNoHeadersMixedResources() {
    let r = ImportParser.parse(
      """
      git@git.example.com:team/demo-admin-api.git
      https://git.example.com/team/demo-api.git
      https://demo-api.example.com
      https://demo-test-admin-ui.example.com
      password: a$%+@#'?
      username: admin
      http://jenkins.example.com:8080/view/demo/
      用户名：admin
      密码： x%2F#
      https://demo.example.com/xxl-job-admin
      user=admin
      pwd=job-secret
      db.example.com:3306/demo
      user=root
      pass=raw%23
      redis.example.com:56379
      db index: 10
      password: redis-secret
      """)
    XCTAssertEqual(r.draft.git.count, 2)
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["API", "RUOYI_ADMIN", "XXL_JOB"])
    guard r.draft.endpoints.count == 3 else { return }
    XCTAssertEqual(r.draft.endpoints[1].password, "a$%+@#'?")
    XCTAssertEqual(r.draft.servers.first?.baseURL, "http://jenkins.example.com:8080")
    XCTAssertEqual(r.draft.servers.first?.password, "x%2F#")
    XCTAssertEqual(r.draft.databases.map(\.type), ["MYSQL", "REDIS"])
    XCTAssertEqual(r.draft.databases.first?.password, "raw%23")
    XCTAssertEqual(r.draft.databases.last?.index, 10)
    XCTAssertTrue(r.warnings.contains { $0.contains("推测") })
  }
  func testUnorderedLabeledFieldsAndEnvironments() {
    let r = ImportParser.parse(
      """
      项目名称: Demo
      【生产】 MySQL
      密码: abc#%2B
      port=53306
      数据库=main, analytics
      用户名: cap
      host=db.example.com
      Redis (test): redis.example.com:56379
      DB Index=10
      密码: #mysql
      # production mongodb
      password=p@ss
      host: [2001:db8::1]
      port: 27017
      db: business
      username: admin
      authSource: admin
      """)
    XCTAssertEqual(r.draft.name, "Demo")
    XCTAssertEqual(r.draft.databases.map(\.environment), ["PROD", "TEST", "PROD"])
    guard r.draft.databases.count == 3 else { return }
    XCTAssertEqual(r.draft.databases[0].schemas.map(\.name), ["main", "analytics"])
    XCTAssertEqual(r.draft.databases[0].password, "abc#%2B")
    XCTAssertEqual(r.draft.databases[1].password, "#mysql")
    XCTAssertEqual(r.draft.databases[1].index, 10)
    XCTAssertEqual(r.draft.databases[2].host, "2001:db8::1")
    XCTAssertEqual(r.draft.databases[2].extra["authSource"], "admin")
  }
  func testURIsAndMultipleInstances() {
    let r = ImportParser.parse(
      """
      #生产环境
      mysql://root:a%40b@db.example.com:3306/business
      mysql://root:second@db2.example.com:3307/other
      redis://:s%23x@cache.example.com:6379/12
      mongodb://admin:p%2Bq@mongo.example.com:27017/business?authSource=admin
      clickhouse://cap:secret@ck.example.com:8123/default
      """)
    XCTAssertEqual(
      r.draft.databases.map(\.type), ["MYSQL", "MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"])
    guard r.draft.databases.count == 5 else { return }
    XCTAssertTrue(r.draft.databases.allSatisfy { $0.environment == "PROD" })
    XCTAssertEqual(r.draft.databases[0].password, "a@b")
    XCTAssertEqual(r.draft.databases[2].index, 12)
    XCTAssertEqual(r.draft.databases[2].password, "s#x")
    XCTAssertEqual(r.draft.databases[3].extra["authSource"], "admin")
  }
  func testInlineAndRepeatedSameType() {
    let r = ImportParser.parse(
      """
      MySQL: db.example.com:53306; user=root; password=a; database=main
      db2.example.com:53306; user=reader; password=b; database=other
      Redis cache.example.com:56379
      密码:  leading and trailing  
      db: 10
      """)
    XCTAssertEqual(r.draft.databases.count, 3)
    guard r.draft.databases.count == 3 else { return }
    XCTAssertEqual(r.draft.databases[0].schemas.first?.name, "main")
    XCTAssertEqual(r.draft.databases[1].password, "b")
    XCTAssertEqual(r.draft.databases[2].password, " leading and trailing  ")
    XCTAssertEqual(r.draft.databases[2].index, 10)
  }
  func testAmbiguityDoesNotLeakCredentialsOrInventType() {
    let r = ImportParser.parse(
      """
      192.0.2.10:55555
      user: demo
      password: private#secret
      #git地址
      https://git.example.com/demo-api.git
      https://git.example.com/other-api.git
      https://git.example.com/other-api.git
      #mysql
      192.0.2.11:3306
      user: root
      password: a%23
      """)
    XCTAssertEqual(r.draft.databases.count, 1)
    guard r.draft.databases.count == 1 else { return }
    XCTAssertEqual(r.draft.git[.api], "https://git.example.com/demo-api.git")
    XCTAssertEqual(r.draft.git.count, 2)
    XCTAssertEqual(r.draft.git[RepoType.named("other-api")!], "https://git.example.com/other-api.git")
    XCTAssertTrue(r.warnings.contains { $0.contains("第 1 行") })
    XCTAssertTrue(r.warnings.contains { $0.contains("重复仓库") })
    XCTAssertFalse(r.warnings.joined().contains("private#secret"))
    XCTAssertEqual(r.draft.databases[0].password, "a%23")
  }
  func testPreserveExistingMetadata() {
    var old = ProjectDraft()
    old.name = "Existing"
    old.folder = "Local"
    var e = Endpoint()
    e.type = "RUOYI_ADMIN"
    e.url = "https://demo-test-admin-ui.example.com"
    e.browser = "SAFARI"
    e.login.enabled = true
    old.endpoints = [e]
    var j = Server()
    j.baseURL = "https://jenkins.example.com"
    j.auth = "form"
    old.servers = [j]
    var c = CustomResource()
    c.name = "keep"
    old.resources = [c]
    let r = ImportParser.parse(
      """
      https://demo-test-admin-ui.example.com
      user: a
      pass: b
      https://jenkins.example.com/view/demo/
      user: admin
      password: new
      """, preserving: old)
    XCTAssertEqual(r.draft.name, "Existing")
    XCTAssertEqual(r.draft.folder, "Local")
    XCTAssertEqual(r.draft.endpoints.first?.browser, "SAFARI")
    XCTAssertEqual(r.draft.endpoints.first?.login.enabled, true)
    XCTAssertEqual(r.draft.servers.first?.auth, "form")
    XCTAssertEqual(r.draft.resources.first?.name, "keep")
  }
}
