// swift-tools-version: 5.9
import PackageDescription

// macOS uses SQLite provided by the SDK; pkg-config is not required there.
#if os(macOS)
let sqlitePkgConfig: String? = nil
#else
let sqlitePkgConfig: String? = "sqlite3"
#endif

let package = Package(
  name: "ProjectManager", platforms: [.macOS(.v14)],
  products: [
    .library(name: "PMCore", targets: ["PMCore"]),
    .executable(name: "ProjectManagerApp", targets: ["ProjectManagerApp"]),
    .executable(name: "JenkinsHelper", targets: ["JenkinsHelper"]),
  ],
  targets: [
    .systemLibrary(name: "CSQLite", pkgConfig: sqlitePkgConfig),
    .target(name: "PMCore", dependencies: ["CSQLite"], resources: [.process("Resources")]),
    .executableTarget(name: "ProjectManagerApp", dependencies: ["PMCore"], exclude: ["Assets.xcassets"]),
    .executableTarget(name: "JenkinsHelper", dependencies: ["PMCore"]),
    .testTarget(name: "PMCoreTests", dependencies: ["PMCore"]),
  ])
