#if canImport(CoreGraphics)
import CoreGraphics
#else
import Foundation
#endif

/// Store the normal frame separately from AppKit's computed zoom state.
public struct WorkspaceWindowZoomLayout {
  public private(set) var normalFrame: CGRect?
  public init() {}
  public mutating func nextFrame(current: CGRect, visible: CGRect, minimum: CGSize,
                                maximum: CGSize, defaultSize: CGSize) -> CGRect {
    guard visible.width > 0, visible.height > 0 else { return current }
    let expanded = fitted(visible, in: visible, minimum: minimum, maximum: maximum)
    let tolerance: CGFloat = 16
    let filled = abs(current.minX - expanded.minX) <= tolerance &&
      abs(current.minY - expanded.minY) <= tolerance &&
      abs(current.maxX - expanded.maxX) <= tolerance &&
      abs(current.maxY - expanded.maxY) <= tolerance
    if filled {
      let previous = normalFrame
      normalFrame = nil
      if let previous {
        let restored = fitted(previous, in: visible, minimum: minimum, maximum: maximum)
        if restored.width < expanded.width - tolerance || restored.height < expanded.height - tolerance {
          return restored
        }
      }
      // Already filled without a saved frame, or restored on a smaller display.
      let size = CGSize(width: min(defaultSize.width, expanded.width * 0.8),
                        height: min(defaultSize.height, expanded.height * 0.8))
      return fitted(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height), in: visible,
                    minimum: minimum, maximum: maximum)
    }
    normalFrame = current
    return expanded
  }
  private func fitted(_ frame: CGRect, in visible: CGRect, minimum: CGSize, maximum: CGSize) -> CGRect {
    let width = max(minimum.width, min(frame.width, maximum.width, visible.width))
    let height = max(minimum.height, min(frame.height, maximum.height, visible.height))
    return CGRect(x: max(visible.minX, min(frame.minX, visible.maxX - width)),
                  y: max(visible.minY, min(frame.minY, visible.maxY - height)), width: width, height: height)
  }
}
