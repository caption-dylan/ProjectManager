import Foundation
import XCTest
@testable import PMCore

final class InternationalizationTests: XCTestCase {
  private func temporaryDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return root
  }

  func testDiscoversPropertiesDirectoryWithoutAssumingProjectLanguage() throws {
    let root = try temporaryDirectory()
    let directory = root.appendingPathComponent("web/assets/i18n", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try "hello=你好\n".write(to: directory.appendingPathComponent("message_zh_CN.properties"), atomically: true, encoding: .utf8)
    try "hello=Hello\n".write(to: directory.appendingPathComponent("message_en_US.properties"), atomically: true, encoding: .utf8)
    let ignored = root.appendingPathComponent("node_modules/package/i18n", isDirectory: true)
    try FileManager.default.createDirectory(at: ignored, withIntermediateDirectories: true)
    try "hello=Hola".write(to: ignored.appendingPathComponent("message_es_ES.properties"), atomically: true, encoding: .utf8)
    try "hello=Salut".write(to: ignored.appendingPathComponent("message_fr_FR.properties"), atomically: true, encoding: .utf8)
    let results = try I18nResourceDiscovery.discover(in: root)
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results.first?.relativePath, "web/assets/i18n")
    XCTAssertEqual(results.first?.localeCount, 2)
    XCTAssertEqual(results.first?.baseLanguageFile, "message_zh_CN.properties")
  }

  func testDiscoveryPrunesDeepDirectoriesAndHandlesRootFiles() throws {
    let root = try temporaryDirectory()
    let child = root.appendingPathComponent("translations", isDirectory: true)
    let deep = child.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    for directory in [root, child, deep] {
      for name in ["message_en_US.properties", "message_zh_CN.properties"] {
        try "key=value".write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
      }
    }
    XCTAssertTrue(try I18nResourceDiscovery.discover(in: root, maxDepth: 0).isEmpty)
    XCTAssertEqual(try I18nResourceDiscovery.discover(in: root, maxDepth: 1).map(\.relativePath), [""])
    XCTAssertEqual(try I18nResourceDiscovery.discover(in: root, maxDepth: 2).map(\.relativePath), ["translations", ""])
  }

  func testExtractsValuesAndAssemblesByOriginalLinePosition() throws {
    let base = "# header\nhello=你好\n\nbye=再见"
    XCTAssertEqual(I18nProperties.extractValues(from: base), ["# header", "你好", "", "再见"])
    let result = try I18nProperties.assemble(base: base, translatedLines: "# header\nHello\n\nGoodbye")
    XCTAssertEqual(result, "# header\nhello=Hello\n\nbye=Goodbye")
  }

  func testDecodesJavaUnicodeEscapesToReadableChinese() {
    XCTAssertEqual(
      I18nProperties.decodeUnicodeEscapes(from: #"greeting=\u4F60\u597D\uD83D\uDE00"#),
      "greeting=你好😀"
    )
    XCTAssertEqual(
      I18nProperties.decodeUnicodeEscapes(from: #"literal=\\u4F60"#),
      #"literal=\\u4F60"#
    )
    XCTAssertEqual(
      I18nProperties.extractValues(from: #"greeting=\u4F60\u597D"#).first,
      "你好"
    )
  }

  func testAssemblyRejectsDifferentLineCount() {
    XCTAssertThrowsError(try I18nProperties.assemble(base: "a=1\nb=2", translatedLines: "one"))
  }
  func testPromptUsesProjectLanguagesAndNormalizesEnums() {
    XCTAssertEqual(I18nPrompt.formatContent(#"SIGN_ERROR(999, "签名错误"), OTHER(1, "参数{0}错误");"#), "SIGN_ERROR=签名错误\nOTHER=参数{0}错误")
    XCTAssertEqual(I18nPrompt.formatContent("A=你好\nB=再见"), "A=你好\nB=再见")
    XCTAssertEqual(I18nPrompt.languageNames(files: ["message_es_ES.properties", "message_zh_CN.properties", "message.properties"], mapping: ["西班牙语": ["es-ES"], "中文简体": ["zh-CN"], "英语": ["en-US"]]), ["西班牙语", "中文简体"])
    XCTAssertEqual(I18nPrompt.render(template: "%s / %s", content: "A=%s", languages: ["英语"]), "A=%s / 英语")
  }
  func testMixedPromptInputFormats() {
    let input = """
    SIGN_ERROR(999, "签名错误"),
    NETWORK_ERROR=网络异常
    NO_CODE("参数{0}错误")
    RMD_REGISTER("RMD_REGISTER","邀请注册任务"),
    *OTHER_ERROR*=其他、异常
    **LOGIN_ERROR**=登录异常
    """
    XCTAssertEqual(I18nPrompt.formatContent(input), """
    SIGN_ERROR=签名错误
    NETWORK_ERROR=网络异常
    NO_CODE=参数{0}错误
    RMD_REGISTER=邀请注册任务
    OTHER_ERROR=其他、异常
    LOGIN_ERROR=登录异常
    """)
  }
}
