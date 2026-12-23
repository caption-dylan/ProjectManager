import XCTest
import Foundation
@testable import PMCore

final class NiceDBSyncTests: XCTestCase {
  private func db(_ type: String = "MYSQL", environment: String = "TEST") -> DBResource {
    var d = DBResource()
    d.type = type; d.environment = environment; d.host = "db.example.com"; d.port = 53306
    d.username = "test_ro"; d.password = "  EXAMPLE_$'\"@#中文\n "
    return d
  }
  private func rows(_ plan: NiceDBImportPlan) throws -> [[String: Any]] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: plan.payload) as? [[String: Any]])
  }
  func testEnvironmentAndMultipleSchemas() throws {
    var a = db(); a.schemas = [Schema(name: "shop"), Schema(name: "admin"), Schema(name: "shop")]
    var b = db(environment: "PROD"); b.schemas = [Schema(name: "shop")]; b.port = 3306
    let plan = try NiceDBImportPlan.make(projectName: "商城", databases: [a,b], environment: "TEST")
    let r = try rows(plan)
    XCTAssertEqual(plan.group, "商城"); XCTAssertEqual(plan.count, 2)
    XCTAssertEqual(r.map { $0["name"] as? String }, ["商城-mysql-test-shop", "商城-mysql-test-admin"])
    XCTAssertEqual(r.map { $0["database"] as? String }, ["shop", "admin"])
    XCTAssertEqual(r[0]["environment"] as? String, "development")
    XCTAssertEqual(r[0]["password"] as? String, a.password)
    XCTAssertEqual(r[0]["port"] as? Int, 53306)
    let prod = try rows(NiceDBImportPlan.make(projectName: "商城", databases: [a,b], environment: "PROD"))
    XCTAssertEqual(prod[0]["environment"] as? String, "production")
    XCTAssertEqual(prod[0]["name"] as? String, "商城-mysql")
  }
  func testCombinedEnvironmentSyncPreservesScopeAndStableLabels() throws {
    var test = db(); test.name = "Shared"; test.schemas = [Schema(name: "shop")]
    var production = db(environment: "PROD"); production.name = "Shared"
    production.port = 3306; production.schemas = [Schema(name: "shop")]
    let resources = [test, production]
    let batch = try rows(NiceDBImportPlan.make(projectName: "p", databases: resources, environment: "ALL"))
    let testOnly = try rows(NiceDBImportPlan.make(projectName: "p", databases: resources, environment: "TEST"))
    let productionOnly = try rows(NiceDBImportPlan.make(projectName: "p", databases: resources, environment: "PROD"))
    XCTAssertEqual(batch.count, 2)
    XCTAssertEqual(batch.map { $0["environment"] as? String }, ["development", "production"])
    XCTAssertEqual(batch[0]["name"] as? String, testOnly[0]["name"] as? String)
    XCTAssertEqual(batch[1]["name"] as? String, productionOnly[0]["name"] as? String)
    XCTAssertNotEqual(batch[0]["name"] as? String, batch[1]["name"] as? String)
    XCTAssertEqual(batch[0]["password"] as? String, test.password)
    XCTAssertEqual(batch[1]["port"] as? Int, production.port)
    var invalid = db(environment: "INVALID")
    invalid.name = "invalid"
    XCTAssertThrowsError(try NiceDBImportPlan.make(projectName: "p", databases: [test, invalid], environment: "ALL"))
  }

  func testSingleAndBatchStableLabels() throws {
    var a = db(); a.name = "Same"; var b = db(); b.name = "Same"; b.port = 3307
    let all = try rows(NiceDBImportPlan.make(projectName: "p", databases: [a,b], environment: "TEST"))
    let single = try rows(NiceDBImportPlan.make(projectName: "p", databases: [a,b], environment: "TEST", only: b.id))
    XCTAssertNotEqual(all[0]["name"] as? String, all[1]["name"] as? String)
    XCTAssertEqual(all[1]["name"] as? String, single[0]["name"] as? String)
  }
  func testRedisMongoAndClickHouse() throws {
    var a = db("REDIS"); a.index = 3; a.host = "[2001:db8::10]"; a.username = ""; a.password = ""
    var b = db("MONGODB"); b.extra["authSource"] = "admin"; b.schemas = [Schema(name: "shop")]
    var c = db("CLICKHOUSE"); c.extra["protocol"] = "http"; c.jdbcURL = "jdbc:clickhouse://db.example.com:8123/shop?socket_timeout=1"; c.port = 8123
    let plan = try NiceDBImportPlan.make(projectName: "p", databases: [a,b,c], environment: "TEST")
    let r = try rows(plan)
    let redis = try XCTUnwrap(r[0]["target"] as? [String: Any])
    XCTAssertEqual(redis["database"] as? Int, 3); XCTAssertEqual(redis["host"] as? String, "2001:db8::10")
    XCTAssertEqual(r[0]["password"] as? String, ""); XCTAssertEqual(redis["user"] as? String, ""); XCTAssertEqual(redis["tls"] as? String, "disable")
    let mongo = try XCTUnwrap(r[1]["target"] as? [String: Any])
    XCTAssertEqual(mongo["auth_source"] as? String, "admin"); XCTAssertEqual(mongo["driver"] as? String, "mongodb")
    XCTAssertEqual(r[2]["tls"] as? String, "disable"); XCTAssertNil(r[2]["uri"])
    XCTAssertEqual(plan.warnings.count, 1)
    XCTAssertFalse(String(decoding: plan.payload, as: UTF8.self).contains("socket_timeout"))
  }
  func testAllDriversDisableTLSInBothEnvironmentsAndSingleSync() throws {
    for (environment, expected) in [("TEST", "development"), ("PROD", "production")] {
      var resources = [db("MYSQL", environment: environment), db("REDIS", environment: environment),
                       db("MONGODB", environment: environment), db("MONGODB", environment: environment),
                       db("CLICKHOUSE", environment: environment), db("CLICKHOUSE", environment: environment)]
      resources[3].extra["authSource"] = "admin"
      resources[4].extra["protocol"] = "https"; resources[4].port = 8443
      resources[5].extra["protocol"] = "http"; resources[5].port = 8123
      let plan = try NiceDBImportPlan.make(projectName: "p", databases: resources, environment: environment)
      let batch = try rows(plan)
      XCTAssertEqual(batch.count, resources.count)
      XCTAssertTrue(plan.warnings.contains { $0.contains("HTTPS") })
      for (index, resource) in resources.enumerated() {
        let single = try rows(NiceDBImportPlan.make(projectName: "p", databases: resources, environment: environment, only: resource.id))
        XCTAssertEqual(single.count, 1)
        for row in [batch[index], single[0]] {
          let target = (row["target"] as? [String: Any]) ?? row
          XCTAssertEqual(row["environment"] as? String, expected)
          XCTAssertEqual(target["tls"] as? String, "disable")
          XCTAssertEqual(target["port"] as? Int, resource.port)
        }
      }
    }
  }
  func testMongoAuthSourceDefaultsToEachDatabaseForSyncAndTest() throws {
    for environment in ["TEST", "PROD"] {
      for explicit in [nil, "", "  ", " admin "] as [String?] {
        var resource = db("MONGODB", environment: environment)
        resource.schemas = [Schema(name: "one"), Schema(name: "two")]
        resource.extra["authSource"] = explicit
        let sync = try rows(NiceDBImportPlan.make(projectName: "p", databases: [resource], environment: environment))
        let temporary = try NiceDBTestPlan.make(database: resource)
        XCTAssertEqual(sync.count, 2)
        XCTAssertEqual(temporary.entries.count, 2)
        for (index, schema) in ["one", "two"].enumerated() {
          let tested = try XCTUnwrap(JSONSerialization.jsonObject(with: temporary.entries[index].payload) as? [String: Any])
          for row in [sync[index], tested] {
            let target = try XCTUnwrap(row["target"] as? [String: Any])
            XCTAssertEqual(target["database"] as? String, schema)
            XCTAssertEqual(target["auth_source"] as? String, explicit == " admin " ? "admin" : schema)
          }
        }
      }
    }
  }
  func testInvalidFieldsAndEnvironment() throws {
    var a = db(); a.port = 0
    XCTAssertThrowsError(try NiceDBImportPlan.make(projectName: "p", databases: [a], environment: "TEST"))
    a.port = 3306; a.host = "user:password@host"
    XCTAssertThrowsError(try NiceDBImportPlan.make(projectName: "p", databases: [a], environment: "TEST"))
    XCTAssertThrowsError(try NiceDBImportPlan.make(projectName: "p", databases: [a], environment: "PROD"))
    XCTAssertThrowsError(try NiceDBCLI.executable(configuredPath: "/does/not/exist"))
  }
  private func mock(_ mode: String, body: (String) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("nicedb cli")
    // Test executable intentionally emits a synthetic secret in stderr; it must not reach the UI.
    let script = """
    #!/usr/bin/env python3
    import json, sys
    mode = \(String(reflecting: mode))
    def result(data, success=True, code='OK', version=1, status=0):
        print(json.dumps(dict(protocolVersion=version,success=success,code=code,data=data)))
        sys.exit(status)
    if sys.argv[1:] == ['version','--json']:
        result(dict(protocolVersion=2 if mode=='version' else 1,version='demo'))
    ids=['11111111-1111-4111-8111-111111111111','22222222-2222-4222-8222-222222222222']
    existing=mode in ['update','foreign','duplicate']
    def summary(i,name):
        return dict(id=ids[i],name=name,folder='other' if mode=='foreign' else 'group',environment='development',driver='mysql')
    if sys.argv[1:] == ['folder','list','--json']:
        if mode=='busy': result({},False,'CONFIG_BUSY',status=5)
        result([dict(id='group',name='商城',parent=None)])
    if sys.argv[1:] == ['connection','list','--json']:
        result([summary(0,'商城-mysql-test-one'),summary(1,'商城-mysql-test-two')] if existing else [])
    args=['connection','import','--stdin','--group','商城','--conflict','update','--json']
    if sys.argv[1:] not in [args,args+['--dry-run']]:
        sys.exit(2)
    rows=json.load(sys.stdin)
    assert len(rows)==2 and all(r['environment']=='development' and r['tls']=='disable' for r in rows)
    assert rows[0]['password']==\(String(reflecting: db().password))
    if '--dry-run' in sys.argv:
        action='updated' if existing else 'created'
        results=[dict(index=i,action=action,connection=summary(0 if mode=='duplicate' else i,r['name'])) for i,r in enumerate(rows)]
        result(dict(created=0 if existing else 2,updated=2 if existing else 0,skipped=0,failed=0,results=results))
    assert mode not in ['foreign','duplicate']
    assert [r['id'] for r in rows]==ids
    print('EXAMPLE_SECRET_SHOULD_NOT_LEAK',file=sys.stderr)
    if mode=='bad':
        print('EXAMPLE_SECRET_SHOULD_NOT_LEAK');sys.exit(0)
    if mode=='recovery': result({},False,'RECOVERY_REQUIRED',status=8)
    if mode=='partial': result(dict(created=1,updated=0,skipped=0,failed=1),False,'PARTIAL',status=9)
    if mode=='update': result(dict(created=0,updated=2,skipped=0,failed=0))
    result(dict(created=2,updated=0,skipped=0,failed=0))
    """
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    try body(url.path)
  }
  private func mockPlan() throws -> NiceDBImportPlan {
    var a = db(); a.schemas = [Schema(name: "one"), Schema(name: "two")]
    return try NiceDBImportPlan.make(projectName: "商城", databases: [a], environment: "TEST")
  }
  func testTemporaryPlansReuseTLSDisabledMapping() throws {
    for type in ["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"] {
      var resource = db(type, environment: "PROD")
      resource.schemas = [Schema(name: "one"), Schema(name: "two"), Schema(name: "one")]
      if type == "REDIS" { resource.index = 3 }
      if type == "MONGODB" { resource.extra["authSource"] = "admin" }
      let plan = try NiceDBTestPlan.make(database: resource)
      XCTAssertEqual(plan.entries.count, type == "REDIS" ? 1 : 2)
      for entry in plan.entries {
        let row = try XCTUnwrap(JSONSerialization.jsonObject(with: entry.payload) as? [String: Any])
        let target = (row["target"] as? [String: Any]) ?? row
        XCTAssertEqual(target["tls"] as? String, "disable")
        XCTAssertEqual(row["password"] as? String, resource.password)
        XCTAssertNil(row["id"]); XCTAssertNil(row["folder"]); XCTAssertNil(row["session"])
        if type == "REDIS" { XCTAssertEqual(target["database"] as? Int, 3) }
        if type == "MONGODB" { XCTAssertEqual(target["auth_source"] as? String, "admin") }
      }
    }
    var invalid = db(); invalid.host = ""
    XCTAssertThrowsError(try NiceDBTestPlan.make(database: invalid))
  }

  func testTemporaryCLIProtocolAndRedaction() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("nicedb-cli")
    let script = """
    #!/usr/bin/env python3
    import json, sys
    def emit(data, success=True, code='OK', status=0):
        print(json.dumps(dict(protocolVersion=1,success=success,code=code,data=data)))
        sys.exit(status)
    if sys.argv[1:] == ['version','--json']:
        emit(dict(protocolVersion=1))
    assert sys.argv[1:] == ['connection','test','--stdin','--timeout','15','--json']
    row=json.load(sys.stdin)
    assert row['tls']=='disable' and row['password']==\(String(reflecting: db().password))
    assert 'id' not in row and 'folder' not in row
    print('EXAMPLE_SECRET_SHOULD_NOT_LEAK',file=sys.stderr)
    if row['database']=='two':
        emit(dict(total=1,failed=1,results=[dict(id='temp',success=False,code='AUTH_FAILED',message='EXAMPLE_SECRET_SHOULD_NOT_LEAK')]),False,'TEST_FAILED',7)
    if row['database']=='bad':
        emit(dict(total=1,failed=0,results=[]))
    emit(dict(total=1,failed=0,results=[dict(id='temp',success=True,code='OK')]))
    """
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    var resource = db()
    resource.schemas = [Schema(name: "one"), Schema(name: "two")]
    let report = try NiceDBCLI.test(NiceDBTestPlan.make(database: resource), configuredPath: url.path)
    XCTAssertEqual(report.items.map { $0.success }, [true, false])
    XCTAssertEqual(report.failed, 1)
    XCTAssertTrue(report.message.contains("AUTH_FAILED"))
    XCTAssertFalse(report.message.contains("EXAMPLE_SECRET"))
    resource.schemas = [Schema(name: "bad")]
    XCTAssertThrowsError(try NiceDBCLI.test(NiceDBTestPlan.make(database: resource), configuredPath: url.path))
  }

  func testImportSuccessAndUpdate() throws {
    let plan = try mockPlan()
    try mock("success") { path in
      try NiceDBCLI.check(configuredPath: path)
      XCTAssertEqual(try NiceDBCLI.sync(plan, configuredPath: path).created, 2)
    }
    try mock("update") { path in
      let report = try NiceDBCLI.sync(plan, configuredPath: path)
      XCTAssertEqual(report.updated, 2); XCTAssertEqual(report.created, 0)
      XCTAssertEqual(report.skipped, 0)
    }
  }
  func testUnsafeUpdatePreviewIsRejected() throws {
    let plan = try mockPlan()
    for mode in ["foreign", "duplicate"] {
      try mock(mode) { path in
        XCTAssertThrowsError(try NiceDBCLI.sync(plan, configuredPath: path))
      }
    }
  }
  func testChangedEndpointAndEmptyCredentialsAreExplicit() throws {
    var resource = db()
    let before = try rows(NiceDBImportPlan.make(projectName: "p", databases: [resource], environment: "TEST"))
    resource.host = "new.example.com"; resource.port = 3307
    resource.username = ""; resource.password = ""
    let after = try rows(NiceDBImportPlan.make(projectName: "p", databases: [resource], environment: "TEST"))
    XCTAssertEqual(before[0]["name"] as? String, after[0]["name"] as? String)
    XCTAssertEqual(after[0]["host"] as? String, "new.example.com")
    XCTAssertEqual(after[0]["port"] as? Int, 3307)
    XCTAssertEqual(after[0]["user"] as? String, "")
    XCTAssertEqual(after[0]["password"] as? String, "")
    XCTAssertEqual(after[0]["tls"] as? String, "disable")
  }
  func testPartialBatchAndRecovery() throws {
    let plan = try mockPlan()
    try mock("partial") { path in
      let report = try NiceDBCLI.sync(plan, configuredPath: path)
      XCTAssertEqual(report.created, 1); XCTAssertEqual(report.failed, 1)
    }
    try mock("recovery") { path in
      XCTAssertThrowsError(try NiceDBCLI.sync(plan, configuredPath: path)) { e in
        XCTAssertTrue(e.localizedDescription.contains("RECOVERY_REQUIRED"))
        XCTAssertFalse(e.localizedDescription.contains("EXAMPLE_SECRET"))
      }
    }
  }
  func testBusyMalformedAndIncompatibleVersion() throws {
    let plan = try mockPlan()
    for (mode, expected) in [("busy", "CONFIG_BUSY"), ("bad", "无法确认"), ("version", "协议不兼容")] {
      try mock(mode) { path in
        XCTAssertThrowsError(try NiceDBCLI.sync(plan, configuredPath: path)) { e in
          XCTAssertTrue(e.localizedDescription.contains(expected), e.localizedDescription)
          XCTAssertFalse(e.localizedDescription.contains("EXAMPLE_SECRET"))
        }
      }
    }
  }
}
