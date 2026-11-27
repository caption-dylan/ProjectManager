import XCTest
@testable import PMCore

final class ScopedDatabaseImportTests: XCTestCase {
  func testNonstandardMySQLPortWithSchemaAndLiteralCredentials() throws {
    let result = ImportParser.parseDatabases("""
      4.13.16.309:53306/wquant
      wquant_cap_ro
      demo(^.Nsk*7
      """, projectName: "WQuant")
    XCTAssertEqual(result.draft.databases.count, 1)
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.type, "MYSQL")
    XCTAssertEqual(db.host, "4.13.16.309")
    XCTAssertEqual(db.port, 53306)
    XCTAssertEqual(db.schemas.map(\.name), ["wquant"])
    XCTAssertEqual(db.username, "wquant_cap_ro")
    XCTAssertEqual(db.password, "demo(^.Nsk*7")
    XCTAssertEqual(db.name, "WQuant-mysql-test")
    XCTAssertEqual(db.environment, "TEST")
  }

  func testProductionAndFallbackType() throws {
    let result = ImportParser.parseDatabases("cache.example.com:56379/2\ndemo-password", projectName: "Demo", defaultType: "REDIS", environment: "PROD")
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.name, "Demo-redis")
    XCTAssertEqual(db.type, "REDIS")
    XCTAssertEqual(db.environment, "PROD")
    XCTAssertEqual(db.index, 2)
    XCTAssertEqual(db.password, "demo-password")
  }

  func testExplicitTypeAndEnvironmentOverrideDefaults() throws {
    let jdbc = "jdbc:clickhouse://ck.example.com:8123/?clickhouse_setting_network_compression_method=lz4"
    let result = ImportParser.parseDatabases("#生产 ClickHouse\n\(jdbc)\nck.example.com:8123\nmain\ndefault demo-password", projectName: "Demo")
    XCTAssertEqual(result.draft.databases.count, 1)
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.jdbcURL, jdbc)
    XCTAssertEqual(db.username, "default")
    XCTAssertEqual(db.password, "demo-password")
    XCTAssertEqual(db.name, "Demo-clickhouse")
  }

  func testKnownPortAndMultipleConnections() {
    let result = ImportParser.parseDatabases("db.example.com:53306/main\nuser\npw\ncache.example.com:6379/1\nredis-password", projectName: "Demo")
    XCTAssertEqual(result.draft.databases.map(\.type), ["MYSQL", "REDIS"])
    XCTAssertEqual(result.draft.databases.map(\.name), ["Demo-mysql-test", "Demo-redis-test"])
  }

  func testNonDatabaseResourcesAreIgnoredAndGlobalParserUnchanged() {
    let result = ImportParser.parseDatabases("https://git.example.com/demo-api.git\nhttps://demo-api.example.com\n", projectName: "Demo")
    XCTAssertTrue(result.draft.databases.isEmpty)
    XCTAssertTrue(result.draft.git.isEmpty)
    XCTAssertTrue(result.draft.endpoints.isEmpty)
    XCTAssertTrue(result.draft.servers.isEmpty)
    XCTAssertTrue(result.warnings.contains(where: { $0.contains("忽略非数据库") }))
    XCTAssertTrue(ImportParser.parse("db.example.com:53306/main\nuser\npw").draft.databases.isEmpty)
  }

  func testAppendAndDelayedNamingLeaveExistingResourcesUntouched() {
    var draft = ProjectDraft()
    var existing = DBResource()
    existing.host = "existing.example.com"
    draft.databases.append(existing)
    let result = ImportParser.parseDatabases("db.example.com:53306/main\nuser\npw", projectName: "")
    XCTAssertEqual(result.draft.databases.count, 1)
    let ids = Set(result.draft.databases.map(\.id))
    draft.databases.append(contentsOf: result.draft.databases)
    draft.name = "Demo"
    draft.fillMissingDatabaseNames(for: ids)
    XCTAssertEqual(draft.databases.first, existing)
    XCTAssertEqual(draft.databases.last?.name, "Demo-mysql-test")
  }
}
