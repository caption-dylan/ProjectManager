import XCTest
@testable import PMCore

final class WorkspaceSheetLayoutTests: XCTestCase {
  func testDefaultWindow() {
    let s = WorkspaceSheetLayout.size(parentWidth: 1050, parentHeight: 760, preferredWidth: 960, preferredHeight: 680)
    XCTAssertEqual(s.width, 960)
    XCTAssertEqual(s.height, 680)
  }
  func testMinimumWindowAndNestedSheet() {
    let s = WorkspaceSheetLayout.size(parentWidth: 720, parentHeight: 520, preferredWidth: 960, preferredHeight: 680)
    XCTAssertEqual(s.width, 688)
    XCTAssertEqual(s.height, 472)
    let nested = WorkspaceSheetLayout.size(parentWidth: s.width, parentHeight: s.height, preferredWidth: 920, preferredHeight: 640)
    XCTAssertEqual(nested.width, 656)
    XCTAssertEqual(nested.height, 424)
  }
  func testCompactWindowAndNestedSheet() {
    let s = WorkspaceSheetLayout.size(parentWidth: WorkspaceWindowLayout.minimumWidth, parentHeight: 520, preferredWidth: 960, preferredHeight: 680)
    XCTAssertEqual(s.width, 536)
    XCTAssertEqual(s.height, 472)
    let nested = WorkspaceSheetLayout.size(parentWidth: s.width, parentHeight: s.height, preferredWidth: 920, preferredHeight: 640)
    XCTAssertEqual(nested.width, 512)
    XCTAssertEqual(nested.height, 424)
    XCTAssertEqual(WorkspaceWindowLayout.sidebarWidth(contentWidth: s.width), 136)
    XCTAssertEqual(WorkspaceWindowLayout.pagePadding(contentWidth: s.width), 12)
  }
  func testLargeWindowKeepsPreferredSize() {
    let s = WorkspaceSheetLayout.size(parentWidth: 1920, parentHeight: 1080, preferredWidth: 960, preferredHeight: 680)
    XCTAssertEqual(s.width, 960)
    XCTAssertEqual(s.height, 680)
  }
}
