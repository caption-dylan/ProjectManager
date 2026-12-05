import Foundation

/// Build folded search keys and counters only when project metadata changes.
/// Rank by local search frequency; preserve store order for equal counts.
public struct DashboardSearchIndex: Sendable {
  private let projects: [Project]
  private let names: [String]
  public let archivedCount: Int
  public let repositoryCount: Int

  public init(_ projects: [Project] = [], searchCounts: [Int64: Int64] = [:]) {
    let ordered = projects.enumerated().sorted { lhs, rhs in
      let a = lhs.element, b = rhs.element
      if a.isArchived != b.isArchived { return !a.isArchived }
      let ac = searchCounts[a.id, default: 0], bc = searchCounts[b.id, default: 0]
      return ac == bc ? lhs.offset < rhs.offset : ac > bc
    }.map(\.element)
    self.projects = ordered
    names = ordered.map { Self.key($0.name) }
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
