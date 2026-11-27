import XCTest
@testable import PMCore

final class IPv4ImportTests: XCTestCase {
  private let input = """
    #mysql
    234.6.154.3:53306
    root
    demo@Password#3
    业务库 test_deepseekr
    调度库 deepseekr_xxl_job
    """

  func testReportedFormatInBothImportEntrypoints() throws {
    for result in [ImportParser.parse(input), ImportParser.parseDatabases(input, projectName: "Demo")] {
      XCTAssertEqual(result.draft.databases.count, 1)
      let db = try XCTUnwrap(result.draft.databases.first)
      XCTAssertEqual(db.host, "234.6.154.3")
      XCTAssertEqual(db.port, 53306)
      XCTAssertEqual(db.username, "root")
      XCTAssertEqual(db.password, "demo@Password#3")
      XCTAssertEqual(db.schemas.map(\.name), ["test_deepseekr", "deepseekr_xxl_job"])
      XCTAssertEqual(db.schemas.map(\.label), ["业务库", "调度库"])
      XCTAssertTrue(result.warnings.isEmpty)
    }
  }

  func testLiteralHostInDifferentAddressForms() throws {
    for address in ["234.6.154.3:53306", "1. 234.6.154.3:53306", "地址: 234.6.154.3:53306", "主机: 234.6.154.3\n端口: 53306", "mysql://234.6.154.3:53306", "jdbc:mysql://234.6.154.3:53306"] {
      let db = try XCTUnwrap(ImportParser.parse("#mysql\n\(address)\nroot\ndemo-password").draft.databases.first)
      XCTAssertEqual(db.host, "234.6.154.3")
      XCTAssertEqual(db.port, 53306)
    }
  }

  func testReportedLeadingOctetWithAndWithoutPort() throws {
    let host = "156.234.6.154"
    for (address, port) in [(host, 3306), (host + ":53306", 53306),
      ("1. " + host + ":53306", 53306), ("- " + host, 3306),
      (host + "\n端口: 53306", 53306), ("主机: " + host, 3306),
      ("地址: " + host + ":53306", 53306)] {
      let input = "#mysql\n\(address)\nroot\ndemo-password\n业务库 demo"
      for result in [ImportParser.parse(input), ImportParser.parseDatabases(input, projectName: "Demo")] {
        XCTAssertEqual(result.draft.databases.count, 1, address)
        let db = try XCTUnwrap(result.draft.databases.first, address)
        XCTAssertEqual(db.host, host, address)
        XCTAssertEqual(db.port, port, address)
        XCTAssertEqual(db.schemas.map(\.name), ["demo"])
      }
    }
  }

  func testUnlabelledBareIPv4InScopedImport() throws {
    let result = ImportParser.parseDatabases("156.234.6.154\nroot\ndemo-password", projectName: "Demo", defaultType: "MYSQL")
    let db = try XCTUnwrap(result.draft.databases.first)
    XCTAssertEqual(db.host, "156.234.6.154")
    XCTAssertEqual(db.port, 3306)
    XCTAssertEqual(db.password, "demo-password")
    XCTAssertFalse(result.warnings.isEmpty)
  }

  func testBareIPShapedPasswordRemainsCredential() throws {
    let db = try XCTUnwrap(ImportParser.parse("#mysql\n156.234.6.154:53306\nroot\n192.0.2.123").draft.databases.first)
    XCTAssertEqual(db.host, "156.234.6.154")
    XCTAssertEqual(db.password, "192.0.2.123")
  }

  func testIPv4URIWithCredentialsAndPath() throws {
    let db = try XCTUnwrap(ImportParser.parseDatabases("mysql://demo:pw%40x@192.0.2.3:53306/main", projectName: "Demo").draft.databases.first)
    XCTAssertEqual(db.host, "192.0.2.3")
    XCTAssertEqual(db.port, 53306)
    XCTAssertEqual(db.password, "pw@x")
    XCTAssertEqual(db.schemas.map(\.name), ["main"])
  }

  func testIPv6AndDomainAreNotChanged() throws {
    for (address, host) in [("[2001:db8::3]:53306", "2001:db8::3"), ("192.0.2.3.example.com:53306", "192.0.2.3.example.com"), ("db.example.com:53306", "db.example.com")] {
      let db = try XCTUnwrap(ImportParser.parseDatabases("#mysql\n\(address)\nroot\ndemo-password", projectName: "Demo").draft.databases.first)
      XCTAssertEqual(db.host, host)
      XCTAssertEqual(db.port, 53306)
    }
  }

  func testSavedHostAndSchemaLabelsArePreserved() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try ProjectStore(directory: dir)
    var draft = ImportParser.parse(input).draft
    draft.name = "Demo"; draft.folder = "Demo"
    let id = try await store.save(draft)
    let loaded = try await store.draft(projectID: id)
    let db = try XCTUnwrap(loaded.databases.first)
    XCTAssertEqual(db.host, "234.6.154.3")
    XCTAssertEqual(db.port, 53306)
    XCTAssertEqual(db.schemas.map(\.label), ["业务库", "调度库"])
    XCTAssertTrue(db.copyText.hasPrefix("234.6.154.3:53306\n"))
  }
}
