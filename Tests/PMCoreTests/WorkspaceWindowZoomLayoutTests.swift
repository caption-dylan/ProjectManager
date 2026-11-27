import XCTest
#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif
@testable import PMCore

final class WorkspaceWindowZoomLayoutTests: XCTestCase {
  private let screen = CGRect(x: 0, y: 40, width: 1440, height: 900)
  private let minimum = CGSize(width: 720, height: 550)
  private let maximum = CGSize(width: 10000, height: 10000)
  private let defaultSize = CGSize(width: 1050, height: 790)
  private func toggle(_ state: inout WorkspaceWindowZoomLayout, _ current: CGRect, _ visible: CGRect? = nil) -> CGRect {
    state.nextFrame(current: current, visible: visible ?? screen, minimum: minimum, maximum: maximum, defaultSize: defaultSize)
  }
  func testRepeatedToggleRestoresExactFrame() {
    var state = WorkspaceWindowZoomLayout()
    let original = CGRect(x: 110, y: 120, width: 900, height: 700)
    for _ in 0..<3 {
      XCTAssertEqual(toggle(&state, original), screen)
      XCTAssertEqual(state.normalFrame, original)
      XCTAssertEqual(toggle(&state, screen), original)
      XCTAssertNil(state.normalFrame)
    }
  }
  func testManualResizeReplacesRestorePoint() {
    var state = WorkspaceWindowZoomLayout()
    _ = toggle(&state, CGRect(x: 30, y: 70, width: 850, height: 620))
    let resized = CGRect(x: 210, y: 170, width: 950, height: 720)
    XCTAssertEqual(toggle(&state, resized), screen)
    XCTAssertEqual(toggle(&state, screen), resized)
  }
  func testAlreadyFilledWithNoSavedFrameGetsSmallerDefault() {
    var state = WorkspaceWindowZoomLayout()
    let restored = toggle(&state, screen.insetBy(dx: 8, dy: 8))
    XCTAssertLessThan(restored.width, screen.width)
    XCTAssertLessThan(restored.height, screen.height)
    XCTAssertEqual(restored.midX, screen.midX)
    XCTAssertEqual(restored.midY, screen.midY)
  }
  func testRestoreOnAnotherDisplayClampsPosition() {
    var state = WorkspaceWindowZoomLayout()
    let original = CGRect(x: 300, y: 100, width: 880, height: 620)
    _ = toggle(&state, original)
    let other = CGRect(x: -1280, y: 40, width: 1280, height: 800)
    let restored = toggle(&state, other, other)
    XCTAssertTrue(other.contains(restored))
    XCTAssertEqual(restored.size, original.size)
  }
  func testSmallerDisplayUsesFallbackIfPreviousFillsIt() {
    var state = WorkspaceWindowZoomLayout()
    _ = toggle(&state, CGRect(x: 20, y: 80, width: 1300, height: 850))
    let other = CGRect(x: 0, y: 40, width: 1000, height: 700)
    let restored = toggle(&state, other, other)
    XCTAssertTrue(other.contains(restored))
    XCTAssertLessThan(restored.width, other.width)
    XCTAssertGreaterThanOrEqual(restored.height, minimum.height)
  }
}
