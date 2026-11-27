#if !os(macOS)
  import Foundation
  @main struct PlatformMain {
    static func main() { print("ProjectManager UI requires macOS 14 or later.") }
  }
#endif
