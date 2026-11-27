import XCTest
@testable import PMCore

final class ClickHouseImportTests: XCTestCase {
  private let url = "jdbc:clickhouse://ck.example.com:8123/?clickhouse_setting_network_compression_method=lz4"
  private let password = "a%2B@#secret"

  // Use synthetic credentials rather than a pasted secret.
  func testHeadingWithNumericHostAndBothCredentialLayouts() throws {
    let address = "3.23.6.334:8123"
    let jdbc = "jdbc:clickhouse://" + address + "/?clickhouse_setting_network_compression_method=lz4"
    for credentials in ["default demo-password", "default \n\ndemo-password", "default\tdemo-password"] {
      let result = ImportParser.parse("#clickhouse\n\(jdbc)\n\(address)\nagentquant_default\n\(credentials)")
      XCTAssertEqual(result.draft.databases.count, 1)
      let db = try XCTUnwrap(result.draft.databases.first)
      XCTAssertEqual(db.host, "3.23.6.334")
      XCTAssertEqual(db.port, 8123)
      XCTAssertEqual(db.type, "CLICKHOUSE")
      XCTAssertEqual(db.schemas.map(\.name), ["agentquant_default"])
      XCTAssertEqual(db.username, "default")
      XCTAssertEqual(db.password, "demo-password")
      XCTAssertEqual(db.jdbcURL, jdbc)
      XCTAssertTrue(result.warnings.isEmpty)
    }
  }

  func testDuplicateAddressWithSlashAndLabeledAddress() throws {
    for address in ["ck.example.com:8123/", "地址: ck.example.com:8123", "host: ck.example.com:8123"] {
      let result = ImportParser.parse("#clickhouse\n\(url)\n\(address)\nmain\ndefault demo-password")
      XCTAssertEqual(result.draft.databases.count, 1)
      let db = try XCTUnwrap(result.draft.databases.first)
      XCTAssertEqual(db.jdbcURL, url)
      XCTAssertEqual(db.schemas.map(\.name), ["main"])
      XCTAssertEqual(db.username, "default")
      XCTAssertEqual(db.password, "demo-password")
      XCTAssertTrue(result.warnings.isEmpty)
    }
  }

  func testReverseAddressOrderAndRepeatedHost() throws {
    let result = ImportParser.parse("#clickhouse\nck.example.com:8123\n\(url)\nck.example.com:8123\nck.example.com:8123\nmain\ndefault demo-password")
    XCTAssertEqual(result.draft.databases.count, 1)
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.jdbcURL, url)
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
    XCTAssertEqual(db.username, "default")
    XCTAssertEqual(db.password, "demo-password")
    XCTAssertTrue(result.warnings.isEmpty)
  }

  func testClickHouseWithoutJDBCPair() throws {
    let result = ImportParser.parse("#clickhouse\nck.example.com:8123\nmain\ndefault demo-password")
    XCTAssertEqual(result.draft.databases.count, 1)
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
    XCTAssertEqual(db.username, "default")
    XCTAssertEqual(db.password, "demo-password")
  }

  func testDifferentPortsRemainSeparate() throws {
    let result = ImportParser.parse("#clickhouse\n\(url)\nck.example.com:8123\nmain\ndefault demo-password\nck.example.com:9000\nother\nreader another")
    XCTAssertEqual(result.draft.databases.count, 2)
    XCTAssertEqual(result.draft.databases.map(\.port), [8123, 9000])
    XCTAssertEqual(result.draft.databases.map(\.username), ["default", "reader"])
    XCTAssertEqual(result.draft.databases.map(\.password), ["demo-password", "another"])
  }

  func testIndependentSameAddressConnectionsRemainSeparate() throws {
    let result = ImportParser.parse("#测试 ClickHouse\n\(url)\nmain\ndefault demo-password\n#生产 ClickHouse\n\(url)\nother\nreader other-password")
    XCTAssertEqual(result.draft.databases.count, 2)
    XCTAssertEqual(result.draft.databases.map(\.environment), ["TEST", "PROD"])
    XCTAssertEqual(result.draft.databases.map(\.username), ["default", "reader"])
    XCTAssertEqual(result.draft.databases.map(\.password), ["demo-password", "other-password"])
  }

  func testJDBCExportWithDuplicateAddressAndCombinedCredentials() throws {
    let result = ImportParser.parse("\(url)\nck.example.com:8123\nagentquant_default\ndefault \(password)  ")
    XCTAssertEqual(result.draft.databases.count, 1)
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.type, "CLICKHOUSE")
    XCTAssertEqual(db.host, "ck.example.com")
    XCTAssertEqual(db.port, 8123)
    XCTAssertEqual(db.schemas.map(\.name), ["agentquant_default"])
    XCTAssertEqual(db.username, "default")
    XCTAssertEqual(db.password, password)
    XCTAssertEqual(db.jdbcURL, url)
    XCTAssertTrue(result.warnings.isEmpty)
    XCTAssertTrue(db.copyText.hasPrefix(url + "\n"))
    let again = ImportParser.parse(db.copyText)
    XCTAssertEqual(again.draft.databases.count, 1)
    XCTAssertEqual(again.draft.databases.first?.jdbcURL, url)
    XCTAssertEqual(again.draft.databases.first?.schemas.map(\.name), ["agentquant_default"])
    XCTAssertEqual(again.draft.databases.first?.password, password)
  }

  func testSeparateCredentialsAndExactQueryPreservation() throws {
    let rawURL = url + "&custom=a%2Bb&custom=x%20y"
    let result = ImportParser.parse("#生产 ClickHouse\n\(rawURL)\nck.example.com:8123\nmain\nreader\n\(password)")
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(result.draft.databases.count, 1)
    XCTAssertEqual(db.environment, "PROD")
    XCTAssertEqual(db.jdbcURL, rawURL)
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
    XCTAssertEqual(db.username, "reader")
    XCTAssertEqual(db.password, password)
  }

  func testDistinctJDBCResourcesAndOtherDatabases() throws {
    let second = "jdbc:clickhouse://ck.example.com:8123/other?custom=b"
    let result = ImportParser.parse("\(url)\nck.example.com:8123\nmain\nreader secret\n\(second)\nreader another\nmysql://root:pw@mysql.example.com:3306/db")
    XCTAssertEqual(result.draft.databases.map(\.type), ["CLICKHOUSE", "CLICKHOUSE", "MYSQL"])
    guard result.draft.databases.count == 3 else { return }
    XCTAssertEqual(result.draft.databases[1].jdbcURL, second)
    XCTAssertEqual(result.draft.databases[1].schemas.map(\.name), ["other"])
    XCTAssertEqual(result.draft.databases[1].password, "another")
  }

  func testJDBCPersistenceAndCopy() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ImportParser.parse("\(url)\nck.example.com:8123\nmain\ndefault \(password)").draft
    draft.name = "Demo"; draft.folder = "Demo"
    let id = try await store.save(draft)
    let reopened = try ProjectStore(directory: dir)
    let loaded = try await reopened.draft(projectID: id)
    let db = try XCTUnwrap(loaded.databases.first)
    XCTAssertEqual(loaded.databases.count, 1)
    XCTAssertEqual(db.jdbcURL, url)
    XCTAssertEqual(db.password, password)
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
    XCTAssertTrue(db.copyText.contains(url))
  }
}
