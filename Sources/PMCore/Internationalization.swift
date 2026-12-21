import Foundation

public struct I18nDirectoryCandidate: Codable, Sendable, Equatable, Identifiable {
  public var id: String { relativePath }
  public let relativePath: String
  public let files: [String]
  public let localeCount: Int
  public let score: Int
  public let format: String
  public let baseLanguageFile: String?
}

public struct I18nProjectConfiguration: Codable, Sendable, Equatable {
  public var directory = ""
  public var format = "properties"
  public var baseLanguageFile = ""
  public var confirmed = false
  public init() {}
}

public enum I18nResourceDiscovery {
  private static let ignored = Set([".git", ".svn", ".hg", "node_modules", "vendor", "Pods", "build", "dist", ".build", ".idea", ".gradle", "DerivedData", "target"])
  public static func discover(in projectRoot: URL, maxDepth: Int = 8) throws -> [I18nDirectoryCandidate] {
    let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
    var grouped: [String: [URL]] = [:]
    guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    for case let url as URL in iterator {
      let relative = String(url.path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      let parts = relative.split(separator: "/").map(String.init)
      if parts.count > maxDepth || parts.contains(where: { ignored.contains($0) }) { iterator.skipDescendants(); continue }
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
      if values?.isDirectory == true { continue }
      guard values?.isRegularFile == true, url.pathExtension.lowercased() == "properties" else { continue }
      grouped[url.deletingLastPathComponent().path, default: []].append(url)
    }
    var found: [I18nDirectoryCandidate] = []
    for (path, urls) in grouped {
      let names = urls.map(\.lastPathComponent).sorted()
      let locales = names.filter { $0.range(of: "(?:^|[_-])[a-z]{2,3}[_-][A-Z]{2}(?:\\.|$)", options: .regularExpression) != nil }
      guard locales.count >= 2 else { continue }
      let relative = String(path.dropFirst(root.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      let leaf = URL(fileURLWithPath: path).lastPathComponent.lowercased()
      let preferred = ["i18n","l10n","locales","locale","lang","languages","messages","translations"]
      let base = names.first(where: { $0.lowercased().contains("zh_cn") || $0.lowercased().contains("zh-cn") })
      let score = (preferred.contains(leaf) ? 50 : 0) + min(locales.count * 4, 40) + (base == nil ? 0 : 10)
      found.append(I18nDirectoryCandidate(relativePath: relative, files: names, localeCount: locales.count, score: score, format: "properties", baseLanguageFile: base))
    }
    return found.sorted { $0.score == $1.score ? $0.relativePath < $1.relativePath : $0.score > $1.score }
  }
  public static func isInside(_ child: URL, root: URL) -> Bool {
    let base = root.standardizedFileURL.resolvingSymlinksInPath().path
    let path = child.standardizedFileURL.resolvingSymlinksInPath().path
    return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
  }
}

public enum I18nProperties {
  public static func extractValues(from content: String) -> [String] {
    content.components(separatedBy: .newlines).map { line in
      let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty, !value.hasPrefix("#"), !value.hasPrefix("!"),
        let separator = value.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return value }
      return String(value[value.index(after: separator)...])
    }
  }
  public static func assemble(base: String, translatedLines: String) throws -> String {
    let source = base.components(separatedBy: .newlines)
    let translated = translatedLines.components(separatedBy: .newlines)
    guard source.count == translated.count else {
      throw PMError("译文行数与基础文件不一致：基础文件 \(source.count) 行，译文 \(translated.count) 行。")
    }
    return source.enumerated().map { index, line in
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#"), !trimmed.hasPrefix("!"),
        let separator = line.firstIndex(where: { $0 == "=" || $0 == ":" }) else { return line }
      return String(line[...separator]) + translated[index]
    }.joined(separator: "\n")
  }
}
