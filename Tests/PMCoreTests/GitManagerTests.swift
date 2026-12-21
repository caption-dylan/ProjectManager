import Foundation
import XCTest
@testable import PMCore

final class GitManagerTests: XCTestCase {
  func testParsesStagedUnstagedAndUntrackedChanges() {
    let output = " M Sources/App.swift\0A  Sources/New.swift\0?? README.md\0"
    let changes = GitManager.parseStatusOutput(output)

    XCTAssertEqual(changes.count, 3)
    XCTAssertEqual(changes[0].path, "Sources/App.swift")
    XCTAssertFalse(changes[0].isStaged)
    XCTAssertTrue(changes[0].isUnstaged)

    XCTAssertEqual(changes[1].path, "Sources/New.swift")
    XCTAssertTrue(changes[1].isStaged)
    XCTAssertFalse(changes[1].isUnstaged)

    XCTAssertEqual(changes[2].path, "README.md")
    XCTAssertTrue(changes[2].isUntracked)
    XCTAssertFalse(changes[2].isStaged)
    XCTAssertTrue(changes[2].isUnstaged)
  }

  func testParsesFileNamesContainingSpaces() {
    let changes = GitManager.parseStatusOutput(" M Sources/My File.swift\0")
    XCTAssertEqual(changes.first?.path, "Sources/My File.swift")
  }

  func testConflictStatusIsIdentified() {
    let changes = GitManager.parseStatusOutput("UU Sources/Conflict.swift\0")
    XCTAssertEqual(changes.first?.statusLabel, "冲突")
    XCTAssertEqual(changes.first?.isConflict, true)
  }

  func testRenameConsumesTheFollowingOriginalPathRecord() {
    let changes = GitManager.parseStatusOutput("R  Sources/New.swift\0Sources/Old.swift\0 M README.md\0")
    XCTAssertEqual(changes.map(\.path), ["Sources/New.swift", "README.md"])
    XCTAssertEqual(changes.first?.statusLabel, "重命名")
  }
}
