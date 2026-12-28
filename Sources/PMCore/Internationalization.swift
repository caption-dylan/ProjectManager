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
    var grouped: [String: [String]] = [:]
    guard let iterator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
    for case let url as URL in iterator {
      let level = iterator.level
      if level > maxDepth || ignored.contains(url.lastPathComponent) {
        iterator.skipDescendants()
        continue
      }
      let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
      if values?.isDirectory == true {
        if level >= maxDepth { iterator.skipDescendants() }
        continue
      }
      guard values?.isRegularFile == true, url.pathExtension.lowercased() == "properties" else { continue }
      // The enumerator can return /private/var for /var. Use its traversal
      // depth instead of stripping a character count from every file URL.
      let relative = url.pathComponents.dropLast().suffix(max(0, level - 1)).joined(separator: "/")
      grouped[relative, default: []].append(url.lastPathComponent)
    }
    var found: [I18nDirectoryCandidate] = []
    for (relative, files) in grouped {
      let names = files.sorted()
      let locales = names.filter { $0.range(of: "(?:^|[_-])[a-z]{2,3}[_-][A-Z]{2}(?:\\.|$)", options: .regularExpression) != nil }
      guard locales.count >= 2 else { continue }
      let leaf = (relative.split(separator: "/").last.map(String.init) ?? root.lastPathComponent).lowercased()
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
  /// Decode Java-style Unicode escapes so source files such as \\u4F60\\u597D
  /// are shown and extracted as readable Chinese. Work on UTF-16 units so
  /// supplementary-plane characters represented by surrogate pairs are kept.
  public static func decodeUnicodeEscapes(from content: String) -> String {
    let input = Array(content.utf16)
    var output: [UInt16] = []
    output.reserveCapacity(input.count)
    var index = 0
    while index < input.count {
      guard input[index] == 0x5C else {
        output.append(input[index]); index += 1; continue
      }
      var slashEnd = index
      while slashEnd < input.count && input[slashEnd] == 0x5C { slashEnd += 1 }
      let slashCount = slashEnd - index
      // An odd number of backslashes means the final slash introduces an escape.
      if slashCount % 2 == 1, slashEnd < input.count, input[slashEnd] == 0x75 {
        var cursor = slashEnd
        while cursor < input.count && input[cursor] == 0x75 { cursor += 1 }
        if cursor + 4 <= input.count {
          let digits = input[cursor..<(cursor + 4)]
          let hex = String(decoding: digits, as: UTF16.self)
          if let value = UInt16(hex, radix: 16) {
            output.append(contentsOf: repeatElement(0x5C, count: slashCount - 1))
            output.append(value)
            index = cursor + 4
            continue
          }
        }
      }
      output.append(contentsOf: repeatElement(0x5C, count: slashCount))
      index = slashEnd
    }
    return String(decoding: output, as: UTF16.self)
  }

  public static func extractValues(from content: String) -> [String] {
    decodeUnicodeEscapes(from: content).components(separatedBy: .newlines).map { line in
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


public enum I18nPrompt {
  public static func formatContent(_ input: String) -> String {
    let enumPattern = #"(\w+)\s*\(\s*(?:(?:-?\d+|"(?:\\.|[^"\\])*")\s*,\s*)?"((?:\\.|[^"\\])*)"\s*\)\s*[,;]?"#
    let propertyPattern = #"^\s*\*{0,2}(\w+)\*{0,2}\s*=(.*)$"#
    guard let enumRegex = try? NSRegularExpression(pattern: enumPattern),
          let propertyRegex = try? NSRegularExpression(pattern: propertyPattern) else { return input }
    return input.components(separatedBy: .newlines).flatMap { line -> [String] in
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return [] }
      let source = trimmed as NSString
      let range = NSRange(location: 0, length: source.length)
      if let match = propertyRegex.firstMatch(in: trimmed, range: range) {
        return [source.substring(with: match.range(at: 1)) + "=" + source.substring(with: match.range(at: 2))]
      }
      let matches = enumRegex.matches(in: trimmed, range: range)
      if matches.isEmpty { return [trimmed] }
      return matches.map { source.substring(with: $0.range(at: 1)) + "=" + source.substring(with: $0.range(at: 2)) }
    }.joined(separator: "\n")
  }

  public static func languageNames(files: [String], mapping: [String: [String]]) -> [String] {
    func normalize(_ code: String) -> String {
      code.replacingOccurrences(of: "_", with: "-").lowercased()
    }
    let stems = files.filter { $0.lowercased().hasSuffix(".properties") }.map { normalize(String($0.dropLast(".properties".count))) }
    var names: [String] = []
    for stem in stems {
      let candidates = mapping.keys.sorted().filter { name in
        (mapping[name] ?? []).contains { code in
          let value = normalize(code)
          return !value.isEmpty && (stem == value || stem.hasSuffix("-" + value))
        }
      }
      if let name = candidates.max(by: { lhs, rhs in
        let a = (mapping[lhs] ?? []).map { normalize($0).count }.max() ?? 0
        let b = (mapping[rhs] ?? []).map { normalize($0).count }.max() ?? 0
        return a == b ? lhs > rhs : a < b
      }), !names.contains(name) { names.append(name) }
    }
    return names
  }

  public static func render(template: String, content: String, languages: [String]) -> String {
    let parts = template.replacingOccurrences(of: "%@", with: "%s").components(separatedBy: "%s")
    guard parts.count == 3 else { return template }
    return parts[0] + content + parts[1] + languages.joined(separator: "、") + parts[2]
  }
}
