/// A log update may follow the vertical tail, but must never recenter the horizontal axis.
/// Keep the module boundary scalar-only: Swift 6.2.3 Release SIL deserialization
/// can crash when importing this helper with CoreFoundation CGSize accessors.
public enum BuildLogViewport {
  public static func origin(previousX: Double, previousY: Double,
                            documentWidth: Double, documentHeight: Double,
                            viewportWidth: Double, viewportHeight: Double,
                            follow: Bool) -> (x: Double, y: Double) {
    let maximumX = max(0, documentWidth - viewportWidth)
    let maximumY = max(0, documentHeight - viewportHeight)
    return (x: min(max(0, previousX), maximumX),
            y: follow ? maximumY : min(max(0, previousY), maximumY))
  }
}
