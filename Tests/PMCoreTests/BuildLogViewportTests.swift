import XCTest
@testable import PMCore

final class BuildLogViewportTests: XCTestCase {
  private func assertOrigin(previousX: Double, previousY: Double,
                            documentWidth: Double, documentHeight: Double,
                            viewportWidth: Double = 800, viewportHeight: Double = 400,
                            follow: Bool, x: Double, y: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
    let actual = BuildLogViewport.origin(previousX: previousX, previousY: previousY,
      documentWidth: documentWidth, documentHeight: documentHeight,
      viewportWidth: viewportWidth, viewportHeight: viewportHeight, follow: follow)
    XCTAssertEqual(actual.x, x, file: file, line: line)
    XCTAssertEqual(actual.y, y, file: file, line: line)
  }

  func testFollowOnlyVerticalWhileLongerLinesArrive() {
    for x in [0.0, 160.0, 300.0] {
      assertOrigin(previousX: x, previousY: 100, documentWidth: 2400, documentHeight: 1200,
                   follow: true, x: x, y: 800)
    }
  }
  func testFollowOffKeepsBothAxesAndClampsShorterContent() {
    assertOrigin(previousX: 300, previousY: 200, documentWidth: 2400, documentHeight: 1200,
                 follow: false, x: 300, y: 200)
    assertOrigin(previousX: 300, previousY: 200, documentWidth: 850, documentHeight: 450,
                 follow: false, x: 50, y: 50)
    assertOrigin(previousX: 300, previousY: 200, documentWidth: 850, documentHeight: 1200,
                 follow: true, x: 50, y: 800)
  }
  func testSmallerDocumentAndNegativeOffsetsClampToZero() {
    for follow in [false, true] {
      assertOrigin(previousX: 300, previousY: 200, documentWidth: 200, documentHeight: 100,
                   follow: follow, x: 0, y: 0)
      assertOrigin(previousX: -20, previousY: -40, documentWidth: 2400, documentHeight: 1200,
                   follow: follow, x: 0, y: follow ? 800 : 0)
    }
  }
  func testFractionalCoordinatesRemainPrecise() {
    assertOrigin(previousX: 123.5, previousY: 88.25, documentWidth: 2400, documentHeight: 1200.5,
                 follow: true, x: 123.5, y: 800.5)
  }
}
