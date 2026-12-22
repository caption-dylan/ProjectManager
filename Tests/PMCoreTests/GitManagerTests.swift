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

  func testParsesUnifiedDiffIntoSideBySideLineRows() {
    let diff = """
    diff --git a/File.swift b/File.swift
    index 1111111..2222222 100644
    --- a/File.swift
    +++ b/File.swift
    @@ -1,3 +1,3 @@
     keep
    -old value
    +new value
     tail
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(rows[0].kind, .header)
    XCTAssertEqual(rows[1].kind, .context)
    XCTAssertEqual(rows[1].oldLine, 1)
    XCTAssertEqual(rows[1].newLine, 1)
    XCTAssertEqual(rows[2].kind, .change)
    XCTAssertEqual(rows[2].oldLine, 2)
    XCTAssertEqual(rows[2].newLine, 2)
    XCTAssertEqual(rows[2].leftText, "old value")
    XCTAssertEqual(rows[2].rightText, "new value")
    XCTAssertEqual(rows[3].kind, .context)
    XCTAssertEqual(rows[3].oldLine, 3)
    XCTAssertEqual(rows[3].newLine, 3)
  }

  func testDiffParserKeepsContentBeginningWithDiffHeaderCharacters() {
    let diff = """
    diff --git a/Markers.txt b/Markers.txt
    --- a/Markers.txt
    +++ b/Markers.txt
    @@ -1,2 +1,2 @@
    ---old-leading
    +++new-leading
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows[1].kind, .change)
    XCTAssertEqual(rows[1].leftText, "--old-leading")
    XCTAssertEqual(rows[1].rightText, "++new-leading")
  }

  func testDiffParserPreservesAddedAndRemovedLineNumbers() {
    let diff = """
    @@ -8,2 +8,3 @@
     same
    -removed
    +added
    +extra
    """
    let rows = GitManager.diffRows(diff)
    XCTAssertEqual(rows.count, 3)
    XCTAssertEqual(rows[1].kind, .change)
    XCTAssertEqual(rows[1].oldLine, 9)
    XCTAssertEqual(rows[1].newLine, 9)
    XCTAssertEqual(rows[2].kind, .addition)
    XCTAssertNil(rows[2].oldLine)
    XCTAssertEqual(rows[2].newLine, 10)
  }

  func testRenameConsumesTheFollowingOriginalPathRecord() {
    let changes = GitManager.parseStatusOutput("R  Sources/New.swift\0Sources/Old.swift\0 M README.md\0")
    XCTAssertEqual(changes.map(\.path), ["Sources/New.swift", "README.md"])
    XCTAssertEqual(changes.first?.statusLabel, "重命名")
  }
}
