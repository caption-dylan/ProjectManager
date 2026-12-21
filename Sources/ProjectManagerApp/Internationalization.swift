#if os(macOS)
import SwiftUI
import AppKit
import PMCore

@MainActor struct InternationalizationWorkspace: View {
  let projectID: Int64
  let projectName: String
  let projectRoot: URL
  let store: ProjectStore?
  @State private var config = I18nProjectConfiguration()
  @State private var candidates: [I18nDirectoryCandidate] = []
  @State private var page = "translation"
  @State private var loading = true
  @State private var applying = false
  @State private var status = "正在识别…"
  @State private var content = ""
  @State private var prompt = ""
  @State private var translationJSON = ""
  @State private var base = ""
  @State private var extracted = ""
  @State private var translated = ""
  @State private var assembled = ""
  @State private var logs: [String] = []
  @State private var choosingCandidate = false
  @State private var pendingWrites: [String: String] = [:]
  @State private var previewSummary: [String] = []
  @State private var promptTemplate = ""
  @State private var targetLanguages = ""

  private var directoryURL: URL { projectRoot.appendingPathComponent(config.directory).standardizedFileURL }
  private var isBound: Bool { !config.directory.isEmpty && I18nResourceDiscovery.isInside(directoryURL, root: projectRoot) && FileManager.default.fileExists(atPath: directoryURL.path) }
  private var languageFileCount: Int { (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "properties" }.count) ?? 0 }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("国际化").font(.title2.weight(.semibold))
          Text(projectName).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if loading { ProgressView().controlSize(.small) }
        Button { Task { await identify(force: true) } } label: { Image(systemName: "arrow.clockwise") }
          .workspaceIconAction().help("重新识别目录").disabled(loading || applying)
        Button { chooseDirectory() } label: { Image(systemName: "folder") }
          .workspaceIconAction().help("手动绑定目录").disabled(applying)
      }.padding(WorkspaceDesign.group)
      Divider()
      if loading {
        VStack(spacing: 10) { ProgressView(); Text(status).font(.callout).foregroundStyle(.secondary) }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if !isBound {
        VStack(spacing: 12) {
          Image(systemName: "globe").font(.system(size: 30)).foregroundStyle(.secondary)
          Text("尚未找到国际化目录").font(.headline)
          Text(status).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("选择项目内目录") { chooseDirectory() }.workspaceSecondaryAction()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 0) {
          HStack(spacing: 8) {
            Image(systemName: "folder.badge.checkmark").foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
              Text(config.directory).font(.callout.weight(.medium)).lineLimit(1)
              Text("Properties · \(languageFileCount) 个语言文件")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text("已自动绑定").font(.caption).foregroundStyle(.secondary)
          }.padding(.horizontal, WorkspaceDesign.group).padding(.vertical, 10)
          Divider()
          HStack(spacing: 4) {
            segment("项目翻译", "translation")
            segment("提取合成", "assembly")
          }.padding(WorkspaceDesign.group)
          ScrollView {
            VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
              if page == "translation" { translationPage } else { assemblyPage }
              if !logs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                  Text("执行记录").font(.headline)
                  ForEach(Array(logs.enumerated()), id: \.offset) { _, line in Text(line).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                }.workspaceContentSurface()
              }
            }.padding(WorkspaceDesign.group).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
    }
    .task(id: projectID) { await identify(force: false) }
    .confirmationDialog("选择国际化目录", isPresented: $choosingCandidate, titleVisibility: .visible) {
      ForEach(candidates) { candidate in
        Button("\(candidate.relativePath) · \(candidate.localeCount) 个语言文件") {
          Task { await bind(candidate.relativePath, baseFile: candidate.baseLanguageFile ?? "") }
        }
      }
      Button("取消", role: .cancel) {}
    } message: { Text("发现多个候选目录，请选择当前项目实际使用的目录。") }
  }

  private func segment(_ title: String, _ id: String) -> some View {
    Button { page = id } label: {
      Text(title).font(.callout.weight(page == id ? .semibold : .medium))
        .frame(maxWidth: .infinity).frame(height: 32)
        .background(page == id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.plain)
  }

  private var translationPage: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("待翻译内容").font(.headline)
      TextEditor(text: $content).font(.system(.body, design: .monospaced)).frame(minHeight: 110)
        .padding(6).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
      HStack {
        Button("生成提示词") { generatePrompt() }.workspacePrimaryAction().disabled(content.isEmpty)
        Button("复制提示词") { copy(prompt) }.workspaceSecondaryAction().disabled(prompt.isEmpty)
      }
      if !prompt.isEmpty {
        Text("生成的提示词").font(.headline)
        TextEditor(text: $prompt).font(.system(.body, design: .monospaced)).frame(minHeight: 100)
      }
      Text("翻译结果 JSON").font(.headline)
      TextEditor(text: $translationJSON).font(.system(.body, design: .monospaced)).frame(minHeight: 110)
      Button { prepareTranslation() } label: {
        Label(applying ? "处理中…" : "校验并预览", systemImage: "checkmark.shield")
      }.workspacePrimaryAction().disabled(applying || translationJSON.isEmpty)
      if !previewSummary.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("写入预览").font(.headline)
          ForEach(previewSummary, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
          Button("确认写入文件") { commitTranslation() }.workspacePrimaryAction().disabled(pendingWrites.isEmpty || applying)
        }.workspaceContentSurface()
      }
    }.workspaceContentSurface()
  }

  private var assemblyPage: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("提取合成").font(.headline)
      HStack {
        Text(config.baseLanguageFile.isEmpty ? "未识别基础语言文件" : config.baseLanguageFile)
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        Spacer()
        Button("重新读取") { loadBaseFile() }.workspaceSecondaryAction()
      }
      Text("基础文件").font(.headline)
      TextEditor(text: $base).font(.system(.body, design: .monospaced)).frame(minHeight: 120)
      Button("提取配置值") { extracted = I18nProperties.extractValues(from: base).joined(separator: "\n") }
        .workspacePrimaryAction().disabled(base.isEmpty)
      if !extracted.isEmpty {
        Text("提取结果").font(.headline)
        TextEditor(text: $extracted).font(.system(.body, design: .monospaced)).frame(minHeight: 100)
        Button("复制提取结果") { copy(extracted) }.workspaceSecondaryAction()
      }
      Text("粘贴翻译后的文本").font(.headline)
      TextEditor(text: $translated).font(.system(.body, design: .monospaced)).frame(minHeight: 100)
      Button("合成预览") {
        do { assembled = try I18nProperties.assemble(base: base, translatedLines: translated) }
        catch { logs.append(error.localizedDescription) }
      }.workspacePrimaryAction().disabled(base.isEmpty || translated.isEmpty)
      if !assembled.isEmpty {
        Text("合成结果").font(.headline)
        TextEditor(text: $assembled).font(.system(.body, design: .monospaced)).frame(minHeight: 120)
        HStack {
          Button("复制结果") { copy(assembled) }.workspaceSecondaryAction()
          Button("保存到文件") { saveAssembly() }.workspacePrimaryAction()
        }
      }
    }.workspaceContentSurface()
  }

  private func identify(force: Bool) async {
    loading = true
    defer { loading = false }
    guard let store else { status = "项目存储尚未就绪。"; return }
    do {
      promptTemplate = try await store.setting("i18n.prompt_template")
      targetLanguages = try await store.setting("i18n.target_languages")
      if !force, let raw = try? await store.setting("i18n.project.\(projectID)"),
         let data = raw.data(using: .utf8), let saved = try? JSONDecoder().decode(I18nProjectConfiguration.self, from: data) {
        config = saved
        if isBound {
          status = "已加载项目保存的目录绑定。"
          await loadBaseIfAvailable()
          return
        }
      }
      status = "正在扫描当前项目目录…"
      let root = projectRoot
      let found = try await Task.detached(priority: .utility) { try I18nResourceDiscovery.discover(in: root) }.value
      candidates = found
      if found.count == 1 || (found.count > 1 && found[0].score >= found[1].score + 15) {
        await bind(found[0].relativePath, baseFile: found[0].baseLanguageFile ?? "")
      } else if !found.isEmpty {
        status = "发现多个候选目录，等待确认。"
        choosingCandidate = true
      } else {
        status = "未发现包含多个语言文件的 Properties 目录。"
      }
    } catch { status = "目录识别失败：" + error.localizedDescription }
  }

  private func bind(_ relative: String, baseFile: String) async {
    guard let store else { status = "项目存储尚未就绪。"; return }
    let url = projectRoot.appendingPathComponent(relative).standardizedFileURL
    guard I18nResourceDiscovery.isInside(url, root: projectRoot), FileManager.default.fileExists(atPath: url.path) else {
      status = "目录无效或超出当前项目范围。"; return
    }
    config.directory = relative; config.format = "properties"; config.baseLanguageFile = baseFile; config.confirmed = true
    do {
      let data = try JSONEncoder().encode(config)
      try await store.setSetting("i18n.project.\(projectID)", String(decoding: data, as: UTF8.self))
      status = "已绑定国际化目录。"
      await loadBaseIfAvailable()
    } catch { status = "保存目录绑定失败：" + error.localizedDescription }
  }

  private func readBaseFileContents() throws -> String {
    let url = directoryURL.appendingPathComponent(config.baseLanguageFile).standardizedFileURL
    guard I18nResourceDiscovery.isInside(url, root: projectRoot) else {
      throw PMError("基础语言文件超出当前项目目录范围。")
    }
    let data = try Data(contentsOf: url)
    // Java .properties files may be ASCII/ISO-8859-1 with \\uXXXX escapes;
    // modern projects may instead store Chinese directly as UTF-8.
    let decoded = String(data: data, encoding: .utf8)
      ?? String(data: data, encoding: .isoLatin1)
    guard let decoded else { throw PMError("基础语言文件编码无法识别。") }
    return I18nProperties.decodeUnicodeEscapes(from: decoded)
  }

  private func loadBaseIfAvailable() async {
    guard !config.baseLanguageFile.isEmpty else { return }
    do { base = try readBaseFileContents() }
    catch { logs.append("读取基础文件失败：" + error.localizedDescription) }
  }

  private func loadBaseFile() {
    guard !config.baseLanguageFile.isEmpty else { logs.append("尚未识别基础语言文件。"); return }
    do { base = try readBaseFileContents() }
    catch { logs.append("读取失败：" + error.localizedDescription) }
  }
  private func generatePrompt() {
    let languages = (try? JSONSerialization.jsonObject(with: Data(targetLanguages.utf8)) as? [String: [String]]) ?? [:]
    let languageNames = languages.keys.sorted().joined(separator: "、")
    let fallback = "%s\n\n请将以上内容翻译为：%s"
    let template = promptTemplate.isEmpty ? fallback : promptTemplate
    var result = template.replacingOccurrences(of: "%s", with: "%@", options: [], range: nil)
    result = result.replacingOccurrences(of: "%@", with: content, range: result.range(of: "%@"))
    result = result.replacingOccurrences(of: "%@", with: languageNames, range: result.range(of: "%@"))
    prompt = result
  }
  private func prepareTranslation() {
    applying = true
    defer { applying = false }
    struct Entry: Decodable { let key: String; let value: [String: String] }
    do {
      let entries = try JSONDecoder().decode([Entry].self, from: Data(translationJSON.utf8))
      var seen = Set<String>()
      for entry in entries where !seen.insert(entry.key).inserted { throw PMError("JSON 存在重复 Key：\(entry.key)") }
      let languageMap = try JSONDecoder().decode([String: [String]].self, from: Data(targetLanguages.utf8))
      let files = try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil).filter { $0.pathExtension == "properties" }
      let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, $0) })
      var writes: [String: String] = [:]
      var skipped = 0
      for entry in entries {
        for (language, message) in entry.value {
          for code in languageMap[language] ?? [] {
            let normalizedCode = code.replacingOccurrences(of: "-", with: "_").lowercased()
            guard let file = files.first(where: { $0.lastPathComponent.lowercased().replacingOccurrences(of: "-", with: "_").contains(normalizedCode) }) else { continue }
            let name = file.lastPathComponent
            guard I18nResourceDiscovery.isInside(file, root: projectRoot) else { continue }
            var existing = writes[name] ?? ((try? String(contentsOf: file, encoding: .utf8)) ?? "")
            if existing.components(separatedBy: .newlines).contains(where: { $0.hasPrefix(entry.key + "=") || $0.hasPrefix(entry.key + ":") }) { skipped += 1; continue }
            existing += (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + entry.key + "=" + message
            writes[name] = existing
          }
        }
      }
      pendingWrites = writes
      previewSummary = writes.keys.sorted().map { "\($0)：准备更新" } + ["已存在 Key 跳过：\(skipped)"]
      if writes.isEmpty { logs.append("没有可写入的文件，请检查语言名称与文件名配置。") }
    } catch { logs.append("校验失败：" + error.localizedDescription) }
  }
  private func commitTranslation() {
    applying = true
    defer { applying = false }
    var backups: [URL: Data] = [:]
    do {
      for name in pendingWrites.keys.sorted() {
        let target = directoryURL.appendingPathComponent(name)
        backups[target] = try Data(contentsOf: target)
      }
      for name in pendingWrites.keys.sorted() {
        let target = directoryURL.appendingPathComponent(name)
        try pendingWrites[name]!.write(to: target, atomically: true, encoding: .utf8)
      }
      logs.append("翻译写入成功：\(pendingWrites.count) 个文件。")
      pendingWrites = [:]; previewSummary = []
    } catch {
      for (url, data) in backups { try? data.write(to: url, options: .atomic) }
      logs.append("写入失败，已尝试恢复原文件：" + error.localizedDescription)
    }
  }
  private func saveAssembly() {
    guard !config.baseLanguageFile.isEmpty else { logs.append("没有基础语言文件，无法确定保存目标。"); return }
    let panel = NSSavePanel()
    panel.directoryURL = directoryURL
    panel.nameFieldStringValue = config.baseLanguageFile.replacingOccurrences(of: "zh_CN", with: "en_US")
    panel.allowedContentTypes = [.plainText]
    if panel.runModal() == .OK, let url = panel.url {
      guard I18nResourceDiscovery.isInside(url, root: projectRoot) else { logs.append("只能保存到当前项目目录内。"); return }
      do { try assembled.write(to: url, atomically: true, encoding: .utf8); logs.append("已保存：\(url.lastPathComponent)") }
      catch { logs.append("保存失败：" + error.localizedDescription) }
    }
  }
  private func chooseDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
      guard I18nResourceDiscovery.isInside(url, root: projectRoot) else { status = "只能选择当前项目内的目录。"; return }
      let relative = String(url.standardizedFileURL.path.dropFirst(projectRoot.standardizedFileURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      Task { await bind(relative, baseFile: "") }
    }
  }
  private func copy(_ value: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string) }
}

@MainActor struct InternationalizationSettingsSection: View {
  let store: ProjectStore?
  @State private var template = ""
  @State private var languages = ""
  @State private var loaded = false
  @State private var saveTask: Task<Void, Never>?
  var body: some View {
    Form {
      Section("提示词模板") {
        TextEditor(text: $template).font(.system(.body, design: .monospaced)).frame(minHeight: 150)
        Text("使用两个 %s 占位符，分别代表待翻译内容和目标语言。").font(.caption).foregroundStyle(.secondary)
      }
      Section("目标语言") {
        TextEditor(text: $languages).font(.system(.body, design: .monospaced)).frame(minHeight: 180)
        Text("JSON 格式：语言名称映射到语言代码数组。").font(.caption).foregroundStyle(.secondary)
      }
    }.formStyle(.grouped).textFieldStyle(.roundedBorder)
      .task {
        guard let store else { return }
        template = (try? await store.setting("i18n.prompt_template")) ?? ""
        languages = (try? await store.setting("i18n.target_languages")) ?? ""
        loaded = true
      }
      .onChange(of: template) { _, value in save("i18n.prompt_template", value) }
      .onChange(of: languages) { _, value in save("i18n.target_languages", value) }
  }
  private func save(_ key: String, _ value: String) {
    guard loaded, let store else { return }
    saveTask?.cancel()
    saveTask = Task {
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      try? await store.setSetting(key, value)
    }
  }
}
#endif
