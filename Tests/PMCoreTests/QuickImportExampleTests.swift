import XCTest
@testable import PMCore

final class QuickImportExampleTests: XCTestCase {
  func testDatabaseExample() {
    let r = ImportParser.parseDatabases(QuickImportExample.databases.text, projectName: "Demo")
    let dbs = r.draft.databases
    XCTAssertEqual(dbs.map(\.type), ["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"])
    XCTAssertEqual(dbs.map(\.environment), ["TEST", "TEST", "PROD", "PROD"])
    XCTAssertEqual(dbs.first?.host, "192.0.2.10")
    XCTAssertEqual(dbs.first?.schemas.map(\.name), ["demo", "demo_xxl_job"])
    XCTAssertEqual(dbs.first?.password, "demo-password")
    XCTAssertEqual(dbs.dropFirst().first?.index, 2)
    XCTAssertEqual(dbs.last?.jdbcURL, "jdbc:clickhouse://ck.example.com:8123/demo")
  }
  func testJenkinsExample() throws {
    let r = ImportParser.parseWebResources(QuickImportExample.jenkins.text, projectName: "Demo", scope: .jenkins)
    let server = try XCTUnwrap(r.draft.servers.first)
    XCTAssertEqual(r.draft.servers.count, 1)
    XCTAssertEqual(server.baseURL, "http://ci.example.com:8082")
    XCTAssertEqual(server.password, "demo-ci-password")
    XCTAssertEqual(server.importedJobs.map(\.name), ["demo-api", "demo-admin-api"])
    XCTAssertEqual(server.importedJobs.map(\.branchEnabled), [true, false])
  }
  func testXXLJobExample() throws {
    let r = ImportParser.parseWebResources(QuickImportExample.xxlJob.text, projectName: "Demo", scope: .xxlJob)
    let endpoint = try XCTUnwrap(r.draft.endpoints.first)
    XCTAssertEqual(r.draft.endpoints.count, 1)
    XCTAssertTrue(endpoint.isXXLJob)
    XCTAssertEqual(endpoint.environment, "TEST")
    XCTAssertEqual(endpoint.password, "demo-job-password")
  }
  func testEndpointExample() {
    let r = ImportParser.parseWebResources(QuickImportExample.endpoints.text, projectName: "Demo", scope: .endpoints)
    XCTAssertEqual(r.draft.endpoints.map(\.type), ["API", "ADMIN_API", "RUOYI_ADMIN"])
    XCTAssertEqual(r.draft.endpoints.map(\.environment), ["TEST", "TEST", "PROD"])
    XCTAssertEqual(r.draft.endpoints.last?.password, "demo-web-password")
  }
  func testAllExample() {
    let r = ImportParser.parse(QuickImportExample.all.text)
    XCTAssertEqual(r.draft.git.count, 2)
    XCTAssertEqual(r.draft.databases.count, 4)
    XCTAssertEqual(r.draft.servers.count, 1)
    XCTAssertEqual(r.draft.endpoints.count, 4)
    XCTAssertEqual(r.draft.servers.first?.importedJobs.map(\.branchEnabled), [true, false])
    XCTAssertEqual(r.draft.endpoints.map(\.environment), ["TEST", "TEST", "TEST", "PROD"])
  }
}

extension QuickImportExampleTests {
  func testEveryDisplayedFormatMatchesExpectedResources() throws {
    // [Git, database, Jenkins, endpoint] counts, checked against actual scope.
    let counts: [String: [Int]] = [
      "all/standard": [2,4,1,4], "all/mixed": [1,1,0,2], "all/env": [0,1,0,2],
      "git/standard": [2,0,0,0], "git/ssh": [2,0,0,0],
      "databases/standard": [0,4,0,0], "databases/mysql": [0,1,0,0],
      "databases/bare": [0,1,0,0], "databases/fields": [0,1,0,0],
      "databases/inline": [0,2,0,0], "databases/uri": [0,4,0,0],
      "databases/redis": [0,2,0,0], "databases/clickhouse": [0,1,0,0],
      "databases/http": [0,1,0,0], "databases/fallback": [0,1,0,0],
      "jenkins/multiple-no-branch": [0,0,1,0], "jenkins/standard": [0,0,1,0], "jenkins/labeled": [0,0,1,0],
      "jenkins/separate": [0,0,1,0], "jenkins/no-branch": [0,0,1,0], "jenkins/fallback": [0,0,1,0],
      "xxlJob/standard": [0,0,0,1], "xxlJob/prod": [0,0,0,1], "xxlJob/fallback": [0,0,0,1],
      "endpoints/standard": [0,0,0,3], "endpoints/inferred": [0,0,0,5], "endpoints/explicit": [0,0,0,2]
    ]
    var checked = Set<String>()
    for category in QuickImportExample.allCases {
      XCTAssertFalse(category.rules.isEmpty)
      for format in category.formats {
        let key = category.rawValue + "/" + format.id
        XCTAssertTrue(checked.insert(key).inserted, key)
        let r: ImportResult
        switch category {
        case .all, .git: r = ImportParser.parse(format.text)
        case .databases: r = ImportParser.parseDatabases(format.text, projectName: "Demo")
        case .jenkins: r = ImportParser.parseWebResources(format.text, projectName: "Demo", scope: .jenkins)
        case .xxlJob: r = ImportParser.parseWebResources(format.text, projectName: "Demo", scope: .xxlJob)
        case .endpoints: r = ImportParser.parseWebResources(format.text, projectName: "Demo", scope: .endpoints)
        }
        let d = r.draft
        XCTAssertEqual([d.git.count,d.databases.count,d.servers.count,d.endpoints.count], counts[key], key)
        XCTAssertFalse(r.warnings.contains { $0.contains("无法判断") || $0.contains("凭据不完整") || $0.contains("未能明确归属") || $0.contains("未识别的内容") }, key + ": " + r.warnings.joined(separator: "; "))
        switch key {
        case "all/env": XCTAssertEqual(d.databases.first?.environment, "PROD"); XCTAssertEqual(d.endpoints.map(\.environment), ["TEST","TEST"]); XCTAssertEqual(d.name,"Demo")
        case "databases/mysql": XCTAssertEqual(d.databases.first?.host,"192.0.2.10"); XCTAssertEqual(d.databases.first?.schemas.map(\.label),["业务库","调度库"]); XCTAssertEqual(d.databases.first?.password,"demo@Password#3")
        case "databases/bare": XCTAssertEqual(d.databases.first?.port,3306)
        case "databases/fields": XCTAssertEqual(d.databases.first?.host,"2001:db8::1"); XCTAssertEqual(d.databases.first?.port,53306); XCTAssertEqual(d.databases.first?.schemas.map(\.name),["main","analytics"])
        case "databases/inline": XCTAssertEqual(d.databases.map(\.password),["demo-password","other-password"])
        case "databases/uri": XCTAssertEqual(d.databases.map(\.password),["a@b","s#x","p+q","demo-password"]); XCTAssertEqual(d.databases.dropFirst().first?.index,12); XCTAssertEqual(d.databases.dropFirst(2).first?.extra["authSource"],"admin")
        case "databases/redis": XCTAssertEqual(d.databases.map(\.index),[2,4]); XCTAssertEqual(d.databases.map(\.password),["demo-redis-password","demo-redis-password"])
        case "databases/clickhouse": XCTAssertEqual(d.databases.first?.schemas.map(\.name),["main"]); XCTAssertEqual(d.databases.first?.username,"default"); XCTAssertEqual(d.databases.first?.password,"demo-password"); XCTAssertTrue(d.databases.first?.jdbcURL.contains("network_compression_method=lz4") == true)
        case "databases/http": XCTAssertEqual(d.databases.first?.extra["protocol"],"http")
        case "jenkins/labeled": XCTAssertEqual(d.servers.first?.importedJobs.first?.name,"folder/demo-api"); XCTAssertEqual(d.servers.first?.importedJobs.first?.branchParameter,"git_branch")
        case "jenkins/separate": XCTAssertEqual(d.servers.first?.importedJobs.map(\.branchPrefix),["origin/",""]); XCTAssertEqual(d.servers.first?.importedJobs.map(\.branchEnabled),[true,true])
        case "jenkins/no-branch": XCTAssertEqual(d.servers.first?.importedJobs.first?.branchEnabled,false); XCTAssertEqual(d.servers.first?.importedJobs.first?.preserveBranchWhenMissing,false)
        case "jenkins/fallback": XCTAssertEqual(d.servers.first?.importedJobs.first?.branchEnabled,true)
        case "xxlJob/prod": XCTAssertEqual(d.endpoints.first?.environment,"PROD"); XCTAssertEqual(d.endpoints.first?.type,"XXL_JOB")
        case "endpoints/inferred": XCTAssertEqual(d.endpoints.map(\.type),["ADMIN_API","RUOYI_ADMIN","THINKPHP_ADMIN","API","H5"])
        case "endpoints/explicit": XCTAssertEqual(d.endpoints.map(\.type),["THINKPHP_ADMIN","OTHER"]); XCTAssertEqual(d.endpoints.map(\.environment),["PROD","TEST"])
        default: break
        }
      }
    }
    XCTAssertEqual(checked,Set(counts.keys))
  }
}
