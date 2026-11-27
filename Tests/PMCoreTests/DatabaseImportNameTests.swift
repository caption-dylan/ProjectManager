import XCTest
@testable import PMCore

final class DatabaseImportNameTests: XCTestCase {
  func testAllTypesInBothEnvironments() {
    var old = ProjectDraft()
    old.name = "AgentQuant"
    old.folder = "DifferentFolder"
    let result = ImportParser.parse("""
      #测试环境
      mysql://root:pw@db.example.com:3306/business
      redis://:pw@cache.example.com:6379/10
      mongodb://user:pw@mongo.example.com:27017/business
      clickhouse://default:pw@ck.example.com:8123/default
      #生产环境
      mysql://root:pw@db.example.com:3306/business
      redis://:pw@cache.example.com:6379/10
      mongodb://user:pw@mongo.example.com:27017/business
      clickhouse://default:pw@ck.example.com:8123/default
      """, preserving: old)
    XCTAssertEqual(result.draft.databases.map(\.name), [
      "AgentQuant-mysql-test", "AgentQuant-redis-test", "AgentQuant-mongodb-test", "AgentQuant-clickhouse-test",
      "AgentQuant-mysql", "AgentQuant-redis", "AgentQuant-mongodb", "AgentQuant-clickhouse"
    ])
    XCTAssertEqual(result.draft.databases.first?.schemas.map(\.name), ["business"])
    XCTAssertEqual(result.draft.databases[1].index, 10)
  }
  func testProjectNameAfterDatabaseAndDefaultEnvironment() {
    let result = ImportParser.parse("""
      mysql://root:pw@db.example.com:3306/main
      项目名称: Demo
      """)
    XCTAssertEqual(result.draft.databases.first?.name, "Demo-mysql-test")
    XCTAssertEqual(result.draft.databases.first?.schemas.first?.name, "main")
  }
  func testDelayedNameAndManualLabel() {
    var draft = ImportParser.parse("""
      mysql://root:pw@db.example.com:3306/main
      mysql://root:pw@db2.example.com:3306/other
      """).draft
    XCTAssertEqual(draft.databases.map(\.name), ["", ""])
    guard draft.databases.count == 2 else { return }
    draft.databases[0].name = "custom"
    draft.name = "Demo"
    draft.fillMissingDatabaseNames()
    XCTAssertEqual(draft.databases.map(\.name), ["custom", "Demo-mysql-test"])
    draft.name = "Renamed"
    draft.fillMissingDatabaseNames()
    XCTAssertEqual(draft.databases.map(\.name), ["custom", "Demo-mysql-test"])
  }
  func testEnvironmentSwitchKeepsNameBaseAndAllConnectionFields() {
    for type in ["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"] {
      var db = DBResource()
      db.type = type; db.name = "Demo-\(type.lowercased())-test"
      db.host = "156.234.6.154"; db.port = 53306; db.username = "demo"; db.password = "demo@pw"
      db.schemas = [Schema(name: "test_main")]; db.index = 2; db.extra = ["protocol": "http"]
      let original = db
      db.changeEnvironment(to: "PROD", projectName: "Demo")
      XCTAssertEqual(db.name, "Demo-\(type.lowercased())")
      XCTAssertEqual(db.environment, "PROD")
      db.changeEnvironment(to: "TEST", projectName: "Demo")
      XCTAssertEqual(db, original)
    }
  }

  func testEnvironmentSwitchWithCustomOrMissingNames() {
    var db = DBResource(); db.name = "Reporting-test-TEST"
    db.changeEnvironment(to: "PROD", projectName: "Demo")
    XCTAssertEqual(db.name, "Reporting")
    db.changeEnvironment(to: "TEST", projectName: "Demo")
    db.changeEnvironment(to: "TEST", projectName: "Demo")
    XCTAssertEqual(db.name, "Reporting-test")
    db.name = ""; db.type = "REDIS"
    db.changeEnvironment(to: "PROD", projectName: "Demo")
    XCTAssertEqual(db.name, "Demo-redis")
    db.changeEnvironment(to: "TEST", projectName: "Demo")
    XCTAssertEqual(db.name, "Demo-redis-test")
    db.changeEnvironment(to: "UNKNOWN", projectName: "Demo")
    XCTAssertEqual(db.environment, "TEST")
  }

  func testChangedEnvironmentAndNamePersistTogether() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ImportParser.parseDatabases("#mysql\n156.234.6.154:53306\nroot\ndemo-password\n业务库 main", projectName: "Demo").draft
    draft.folder = "Demo"
    let id = try await store.save(draft)
    draft.databases[0].changeEnvironment(to: "PROD", projectName: draft.name)
    _ = try await store.save(draft, projectID: id, section: .databases)
    let loaded = try await store.draft(projectID: id)
    let db = try XCTUnwrap(loaded.databases.first)
    XCTAssertEqual(db.environment, "PROD")
    XCTAssertEqual(db.name, "Demo-mysql")
    XCTAssertEqual(db.host, "156.234.6.154")
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
  }

  func testPersistenceAndJDBCUnchanged() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    let url = "jdbc:clickhouse://ck.example.com:8123/?clickhouse_setting_network_compression_method=lz4"
    var old = ProjectDraft()
    old.name = "Demo"; old.folder = "Demo"
    let draft = ImportParser.parse("#生产 ClickHouse\n\(url)\nck.example.com:8123\nmain\ndefault demo-password", preserving: old).draft
    let id = try await store.save(draft)
    let loaded = try await store.draft(projectID: id)
    let db = try XCTUnwrap(loaded.databases.first)
    XCTAssertEqual(db.name, "Demo-clickhouse")
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
    XCTAssertEqual(db.jdbcURL, url)
    XCTAssertEqual(db.password, "demo-password")
  }
}
