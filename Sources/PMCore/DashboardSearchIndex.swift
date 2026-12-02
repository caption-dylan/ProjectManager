import Foundation

/// Build folded search keys and counters only when project metadata changes.
/// Preserve the store's ordering (including archived projects at the end).
public struct DashboardSearchIndex: Sendable {
  private let projects: [Project]
  private let names: [String]
  public let archivedCount: Int
  public let repositoryCount: Int

  public init(_ projects: [Project] = []) {
    self.projects = projects
    names = projects.map { Self.key($0.name) }
    archivedCount = projects.reduce(0) { $0 + ($1.isArchived ? 1 : 0) }
    repositoryCount = projects.reduce(0) { $0 + $1.repositories.count }
  }
  private static func key(_ text: String) -> String {
    text.folding(options: [.caseInsensitive], locale: Locale.current)
  }
  public func matching(_ query: String) -> [Project] {
    let needle = Self.key(query.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !needle.isEmpty else { return projects }
    return projects.indices.compactMap { names[$0].contains(needle) ? projects[$0] : nil }
  }
}
