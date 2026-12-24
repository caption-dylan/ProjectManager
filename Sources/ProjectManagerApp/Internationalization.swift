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
  @State private var baseFiles: [String] = []
  @State private var extracted = ""
  @State private var translated = ""
  @State private var assembled = ""
  @State private var logs: [String] = []
  @State private var pendingKeyFiles: [String: Set<String>] = [:]
  @State private var choosingCandidate = false
  @State private var pendingWrites: [String: String] = [:]
  @State private var previewSummary: [String] = []
  @State private var validatedJSON = ""
  @State private var validatedContent = ""
  @State private var promptTemplate = ""
  @State private var targetLanguages = ""
  @State private var copiedTarget: String?

  private var directoryURL: URL { projectRoot.appendingPathComponent(config.directory).standardizedFileURL }
  private var isBound: Bool { !config.directory.isEmpty && I18nResourceDiscovery.isInside(directoryURL, root: projectRoot) && FileManager.default.fileExists(atPath: directoryURL.path) }
  private var languageFileCount: Int { (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "properties" }.count) ?? 0 }

  var body: some View {
    GeometryReader { geometry in
      if geometry.size.width >= 800 {
        HStack(alignment: .top, spacing: 0) {
          operationPane
            .frame(minWidth: 400, maxWidth: 980, maxHeight: .infinity)
          executionLog
            .frame(width: 360)
            .padding(.vertical, WorkspaceDesign.page)
            .padding(.trailing, WorkspaceDesign.page)
        }
        .frame(maxWidth: 1360, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
            if loading && !isBound {
              ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else if !isBound {
              discoveryEmptyState
            } else {
              directoryOverview
              HStack(spacing: 8) {
                segment("项目翻译", "translation", symbol: "character.book.closed")
                segment("提取合成", "assembly", symbol: "arrow.triangle.merge")
              }
              if page == "translation" { translationPage } else { assemblyPage }
            }
            executionLog.frame(height: 320)
          }
          .padding(WorkspaceDesign.page)
          .frame(maxWidth: 980, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

  private var operationPane: some View {
    VStack(alignment: .leading, spacing: 0) {
      if loading && !isBound {
        VStack(spacing: 12) {
          ProgressView()
          Text(status).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if !isBound {
        ScrollView {
          discoveryEmptyState.padding(WorkspaceDesign.page)
        }
      } else {
        VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
          directoryOverview
          HStack(spacing: 8) {
            segment("项目翻译", "translation", symbol: "character.book.closed")
            segment("提取合成", "assembly", symbol: "arrow.triangle.merge")
          }
        }
        .padding(WorkspaceDesign.page)
        .frame(maxWidth: 980, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .top)
        ScrollView {
          VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
            if page == "translation" { translationPage } else { assemblyPage }
          }
          .padding(.horizontal, WorkspaceDesign.page)
          .padding(.bottom, WorkspaceDesign.page)
          .frame(maxWidth: 980, alignment: .leading)
          .frame(maxWidth: .infinity, alignment: .top)
        }
        .id(page)
        .frame(maxHeight: .infinity, alignment: .top)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var discoveryEmptyState: some View {
    VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
      HStack(spacing: 12) {
        Image(systemName: "folder.badge.questionmark")
          .font(.system(size: 28))
          .foregroundStyle(.secondary)
          .frame(width: 52, height: 52)
          .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        VStack(alignment: .leading, spacing: 4) {
          Text("尚未绑定国际化目录").font(.headline)
          Text("已扫描当前仓库，暂时没有找到符合条件的 Properties 语言目录。")
            .font(.callout).foregroundStyle(.secondary)
        }
      }
      Divider()
      Label(status, systemImage: "info.circle")
        .font(.callout).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button {
          Task { await identify(force: true) }
        } label: {
          Label("重新扫描", systemImage: "arrow.clockwise")
        }.workspaceSecondaryAction().disabled(loading || applying)
        Button {
          chooseDirectory()
        } label: {
          Label("选择目录", systemImage: "folder")
        }.workspacePrimaryAction().disabled(applying)
      }
    }
    .workspaceContentSurface(padding: WorkspaceDesign.page)
  }

  private var directoryOverview: some View {
    HStack(spacing: 14) {
      ZStack(alignment: .bottomTrailing) {
        RoundedRectangle(cornerRadius: 12)
          .fill(Color.green.opacity(0.10))
          .frame(width: 48, height: 48)
        Image(systemName: "folder.fill")
          .font(.system(size: 21, weight: .medium))
          .foregroundStyle(.green)
          .frame(width: 48, height: 48)
        Image(systemName: "character.bubble.fill")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(Color.accentColor)
          .padding(4)
          .background(Color(nsColor: .windowBackgroundColor), in: Circle())
          .offset(x: 3, y: 3)
      }
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 7) {
          Text("资源目录").font(.caption).foregroundStyle(.secondary)
          Text("已绑定").font(.caption2.weight(.semibold)).foregroundStyle(.green)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color.green.opacity(0.10), in: Capsule())
        }
        Text(config.directory).font(.callout.weight(.semibold)).lineLimit(1).textSelection(.enabled)
        Text("Properties · \(languageFileCount) 个语言文件")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 4)
      HStack(spacing: 6) {
        ProgressView().controlSize(.small).opacity(loading || applying ? 1 : 0).accessibilityHidden(!(loading || applying))
        WorkspaceIconButton(symbol: "arrow.clockwise", title: "重新扫描国际化目录") {
          Task { await identify(force: true) }
        }
        .disabled(loading || applying)
        WorkspaceIconButton(symbol: "folder", title: "更换资源目录") { chooseDirectory() }
          .disabled(applying)
      }
    }
    .workspaceContentSurface(padding: WorkspaceDesign.row)
  }

  private var executionLog: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Label("执行记录", systemImage: "text.alignleft").font(.callout.weight(.semibold))
        Text("\(logs.count)").font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        WorkspaceIconButton(symbol: "doc.on.doc", title: "复制全部记录") { copy(logs.joined(separator: "\n"), target: "executionLog") }.disabled(logs.isEmpty)
        WorkspaceIconButton(symbol: "trash", title: "清空记录") { logs.removeAll() }.disabled(logs.isEmpty)
      }
      Divider()
      if logs.isEmpty {
        Text("暂无执行记录").font(.caption).foregroundStyle(.secondary)
        Spacer()
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
              ForEach(Array(logs.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .top, spacing: 6) {
                  Image(systemName: line.hasPrefix("已写入") ? "checkmark.circle" : line.hasPrefix("待写入") ? "clock" : line.hasPrefix("跳过") ? "minus.circle" : line.contains("失败") ? "exclamationmark.circle" : "circle.fill")
                    .font(.caption2)
                    .foregroundStyle(line.hasPrefix("已写入") ? Color.green : line.hasPrefix("待写入") ? Color.orange : line.contains("失败") ? Color.red : Color.secondary)
                    .frame(width: 14, height: 17, alignment: .center)
                  let parts = line.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                  let titleColor: Color = line.hasPrefix("已写入") ? .green : line.hasPrefix("待写入") ? .orange : line.contains("失败") ? .red : line.hasPrefix("跳过") ? .secondary : .primary
                  VStack(alignment: .leading, spacing: 3) {
                    Text(String(parts.first ?? ""))
                      .font(.callout.weight(.medium))
                      .foregroundStyle(titleColor)
                    if parts.count > 1 {
                      Text(String(parts[1]))
                        .font(.caption)
                        .foregroundStyle(.primary)
                    }
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 6))
                .contextMenu {
                  Button("复制此记录") { copy(line, target: "executionLog") }
                }
                .id(index)
              }
            }
          }
          .onChange(of: logs.count, initial: true) { _, count in
            if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .workspaceContentSurface(padding: 12)
  }

  private func segment(_ title: String, _ id: String, symbol: String) -> some View {
    Button {
      guard page != id else { return }
      var transaction = Transaction(animation: nil)
      transaction.disablesAnimations = true
      withTransaction(transaction) { page = id }
    } label: {
      Label(title, systemImage: symbol)
        .font(.callout.weight(.medium))
        .frame(maxWidth: .infinity).frame(height: 38)
        .foregroundStyle(page == id ? Color.accentColor : Color.secondary)
        .background(page == id ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(page == id ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12)) }
        // Make the complete tab surface clickable, not only the text and symbol.
        .contentShape(Rectangle())
    }
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
    .buttonStyle(.plain)
  }

  private func editorCard(
    title: String,
    detail: String,
    text: Binding<String>,
    minHeight: CGFloat,
    symbol: String,
    maxHeight: CGFloat? = nil
  ) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Image(systemName: symbol).foregroundStyle(.secondary)
        Text(title).font(.callout.weight(.semibold))
      }
      Text(detail).font(.caption).foregroundStyle(.secondary)
      I18nPlainEditor(text: text)
        .font(.system(.body, design: .monospaced))
        .scrollContentBackground(.hidden)
        .padding(8)
        .frame(minHeight: minHeight, maxHeight: maxHeight ?? .infinity)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary) }
    }
    .workspaceContentSurface()
  }

  private var translationPage: some View {
    VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 4) {
          Text("项目翻译").font(.headline)
          Text("准备待翻译内容，生成提示词，再校验翻译 JSON 并预览文件变更。")
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if applying { ProgressView().controlSize(.small) }
      }
      editorCard(
        title: "待翻译内容",
        detail: "粘贴需要翻译的文本或项目文案。",
        text: $content,
        minHeight: 130,
        symbol: "text.alignleft"
      )
      HStack(spacing: 8) {
        Button { generatePrompt() } label: {
          Label("生成提示词", systemImage: "wand.and.stars")
        }.workspacePrimaryAction().disabled(content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button { copy(prompt, target: "prompt") } label: {
          Label(copiedTarget == "prompt" ? "已复制" : "复制提示词",
                systemImage: copiedTarget == "prompt" ? "checkmark" : "doc.on.doc")
        }
        .workspaceSecondaryAction()
        .tint(copiedTarget == "prompt" ? .green : nil)
        .disabled(prompt.isEmpty)
      }
      if !prompt.isEmpty {
        editorCard(
          title: "生成的提示词",
          detail: "可以按需修改后复制到翻译模型。",
          text: $prompt,
          minHeight: 120,
          symbol: "text.quote"
        )
      }
      editorCard(
        title: "翻译结果 JSON",
        detail: "粘贴翻译结果。写入前会校验 JSON、重复 Key 和目标语言映射。",
        text: $translationJSON,
        minHeight: 170,
        symbol: "curlybraces"
      )
      HStack {
        Spacer()
        Button {
          prepareTranslation()
        } label: {
          Label(applying ? "正在校验…" : "校验并预览", systemImage: "checkmark.shield")
        }
        .workspacePrimaryAction()
        .disabled(applying || translationJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if !previewSummary.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Label("写入预览", systemImage: "doc.text.magnifyingglass").font(.headline)
          ForEach(previewSummary, id: \.self) { line in
            HStack(spacing: 8) {
              Image(systemName: line.contains("跳过") ? "minus.circle" : "doc.text")
                .foregroundStyle(.secondary)
              Text(line).font(.callout).foregroundStyle(.secondary)
            }
          }
          Divider()
          HStack {
            Text("确认后将修改对应语言文件").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("确认写入") { commitTranslation() }
              .workspacePrimaryAction()
              .disabled(pendingWrites.isEmpty || applying || validatedJSON != translationJSON || validatedContent != content)
          }
        }
        .workspaceContentSurface(borderColor: Color.orange.opacity(0.35))
      }
    }
  }

  private var assemblyPage: some View {
    VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
      VStack(alignment: .leading, spacing: 4) {
        Text("提取与合成").font(.headline)
        Text("从基础语言文件提取原文行，再将翻译后的文本按行合并，保留原始 Key 和分隔符。")
          .font(.caption).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 10) {
        Label("基础语言文件", systemImage: "doc.text").font(.callout.weight(.semibold))
        HStack(spacing: 8) {
          Picker("基础语言文件", selection: Binding(
            get: { config.baseLanguageFile },
            set: { selectBaseFile($0) }
          )) {
            if config.baseLanguageFile.isEmpty { Text("尚未识别基础文件").tag("") }
            ForEach(baseFiles, id: \.self) { name in
              Text(name).tag(name)
            }
          }
          .labelsHidden()
          .pickerStyle(.menu)
          .frame(maxWidth: .infinity, alignment: .leading)
          .disabled(baseFiles.isEmpty)
          Button("重新读取") { loadBaseFile() }.workspaceSecondaryAction()
            .disabled(config.baseLanguageFile.isEmpty)
        }
        Text("选择基准文件后自动读取并解码 Unicode 转义。")
          .font(.caption).foregroundStyle(.secondary)
      }.workspaceContentSurface()
      editorCard(
        title: "基础文件内容",
        detail: "原始语言文件内容，中文 Unicode 转义会自动转换为可读文本。",
        text: $base,
        minHeight: 180,
        symbol: "doc.text",
        maxHeight: 180
      )
      HStack {
        Button { extracted = I18nProperties.extractValues(from: base).joined(separator: "\n") } label: {
          Label("提取配置值", systemImage: "arrow.down.doc")
        }.workspacePrimaryAction().disabled(base.isEmpty)
        if !extracted.isEmpty {
          Button { copy(extracted, target: "extracted") } label: {
            Label(copiedTarget == "extracted" ? "已复制" : "复制提取结果",
                  systemImage: copiedTarget == "extracted" ? "checkmark" : "doc.on.doc")
          }
          .workspaceSecondaryAction()
          .tint(copiedTarget == "extracted" ? .green : nil)
        }
      }
      if !extracted.isEmpty {
        editorCard(
          title: "提取结果",
          detail: "仅包含配置值，顺序与基础文件一致。",
          text: $extracted,
          minHeight: 140,
          symbol: "list.bullet.rectangle",
          maxHeight: 140
        )
      }
      editorCard(
        title: "翻译后的文本",
        detail: "将翻译结果粘贴到这里。请保持行数与基础文件一致。",
        text: $translated,
        minHeight: 160,
        symbol: "character.bubble",
        maxHeight: 160
      )
      HStack {
        Spacer()
        Button {
          do {
            assembled = try I18nProperties.assemble(base: base, translatedLines: translated)
            logs.append("合成预览已生成。")
          } catch {
            logs.append(error.localizedDescription)
            assembled = ""
          }
        } label: {
          Label("生成合成预览", systemImage: "arrow.triangle.merge")
        }
        .workspacePrimaryAction()
        .disabled(base.isEmpty || translated.isEmpty)
      }
      if !assembled.isEmpty {
        editorCard(
          title: "合成结果",
          detail: "确认结果无误后保存为新的语言文件。",
          text: $assembled,
          minHeight: 200,
          symbol: "doc.badge.gearshape",
          maxHeight: 200
        )
        HStack {
          Button { copy(assembled, target: "assembled") } label: {
            Label(copiedTarget == "assembled" ? "已复制" : "复制结果",
                  systemImage: copiedTarget == "assembled" ? "checkmark" : "doc.on.doc")
          }
          .workspaceSecondaryAction()
          .tint(copiedTarget == "assembled" ? .green : nil)
          Spacer()
          Button { saveAssembly() } label: {
            Label("保存到文件", systemImage: "square.and.arrow.down")
          }.workspacePrimaryAction()
        }
      }
    }
  }

  private func identify(force: Bool) async {
    guard !loading || !force else { return }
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
        status = "未发现符合条件的 Properties 语言目录。可重新扫描，或绑定已知目录。"
      }
    } catch { status = "目录识别失败：" + error.localizedDescription }
  }

  private func bind(_ relative: String, baseFile: String) async {
    guard let store else { status = "项目存储尚未就绪。"; return }
    let url = projectRoot.appendingPathComponent(relative).standardizedFileURL
    guard I18nResourceDiscovery.isInside(url, root: projectRoot), FileManager.default.fileExists(atPath: url.path) else {
      status = "目录无效或超出当前项目范围。"; return
    }
    let sameDirectory = config.directory == relative && isBound
    config.directory = relative; config.format = "properties"; config.confirmed = true
    if !sameDirectory { config.baseLanguageFile = baseFile }
    do {
      let data = try JSONEncoder().encode(config)
      try await store.setSetting("i18n.project.\(projectID)", String(decoding: data, as: UTF8.self))
      status = "已绑定国际化目录。"
      await loadBaseIfAvailable(preserveSelection: sameDirectory)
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

  private func loadBaseIfAvailable(preserveSelection: Bool = false) async {
    let previousFile = config.baseLanguageFile
    do {
      baseFiles = try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        .filter { $0.pathExtension.lowercased() == "properties" && I18nResourceDiscovery.isInside($0, root: projectRoot) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        .map(\.lastPathComponent).sorted()
      config.baseLanguageFile = (preserveSelection && baseFiles.contains(previousFile) ? previousFile : nil) ?? baseFiles.first(where: {
        $0.lowercased().replacingOccurrences(of: "-", with: "_").hasSuffix("zh_cn.properties")
      }) ?? (baseFiles.contains(config.baseLanguageFile) ? config.baseLanguageFile : baseFiles.first ?? "")
      if !preserveSelection || previousFile != config.baseLanguageFile || base.isEmpty { loadBaseFile() }
    } catch {
      baseFiles = []
      config.baseLanguageFile = ""
      base = ""; extracted = ""; translated = ""; assembled = ""
      logs.append("读取语言文件列表失败：" + error.localizedDescription)
    }
  }

  private func selectBaseFile(_ name: String) {
    guard baseFiles.contains(name), name != config.baseLanguageFile else { return }
    config.baseLanguageFile = name
    loadBaseFile()
  }

  private func loadBaseFile() {
    base = ""; extracted = ""; translated = ""; assembled = ""
    guard !config.baseLanguageFile.isEmpty else { logs.append("尚未识别基础语言文件。"); return }
    do {
      base = try readBaseFileContents()
      logs.append("已读取基础语言文件：" + config.baseLanguageFile)
    } catch { logs.append("读取失败：" + error.localizedDescription) }
  }

  private func generatePrompt() {
    prompt = ""
    do {
      let mapping = try JSONDecoder().decode([String: [String]].self, from: Data(targetLanguages.utf8))
      let files = try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        .map(\.lastPathComponent)
      let names = I18nPrompt.languageNames(files: files, mapping: mapping)
      guard !names.isEmpty else { throw PMError("当前项目没有匹配的语言资源文件，请检查国际化目录和语言映射。") }
      let formatted = I18nPrompt.formatContent(content)
      guard !formatted.isEmpty else { throw PMError("请输入待翻译内容。") }
      let fallback = "将 “%s” 双引号中的内容按换行符分割，每行一条，并将=号右边的中文翻译为 %s 语言. 如果存在 {0}、{1} 这些占位符则保留. 只输出结果. 以JSON数组格式输出，示例：[{\"key\":\"EXAMPLE_ONE\",\"value\":{\"中文繁体\":\"测试1\",\"中文简体\":\"测试1\"}}]"
      let template = promptTemplate.isEmpty ? fallback : promptTemplate.replacingOccurrences(of: "按、号分割", with: "按换行符分割，每行一条")
      guard template.replacingOccurrences(of: "%@", with: "%s").components(separatedBy: "%s").count == 3 else { throw PMError("提示词模板需要两个 %s 占位符。") }
      prompt = I18nPrompt.render(template: template, content: formatted, languages: names)
    } catch { logs.append("生成提示词失败：" + error.localizedDescription) }
  }
  private func prepareTranslation() {
    applying = true
    defer { applying = false }
    pendingWrites = [:]; previewSummary = []; pendingKeyFiles = [:]
    struct Entry: Decodable { let key: String; let value: [String: String] }
    do {
      let decoder = JSONDecoder()
      let entries: [Entry]
      do {
        entries = try decoder.decode([Entry].self, from: Data(translationJSON.utf8))
      } catch {
        var source = translationJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        let fence = String(repeating: String(UnicodeScalar(96)!), count: 3)
        if source.hasPrefix(fence), source.hasSuffix(fence), let newline = source.firstIndex(of: "\n") {
          source = String(source[source.index(after: newline)...].dropLast(3))
        }
        let chars = Array(source)
        var repaired = ""
        var inside = false
        var escaped = false
        for i in chars.indices {
          let c = chars[i]
          let next = chars.dropFirst(i + 1).first { !$0.isWhitespace }
          if inside {
            if escaped { repaired.append(c); escaped = false; continue }
            if c == "\\" { repaired.append(c); escaped = true; continue }
            if c == "\"" || (c == "”" && next.map { ",:}]".contains($0) } == true) {
              repaired.append("\""); inside = false
            } else { repaired.append(c) }
          } else if c == "\"" || c == "“" {
            repaired.append("\""); inside = true
          } else if c == "," && (next == "}" || next == "]") {
            continue
          } else { repaired.append(c) }
        }
        if (try? decoder.decode([Entry].self, from: Data(repaired.utf8))) != nil {
          translationJSON = repaired
          logs.append("已修复 JSON 格式，请检查输入框内容，再次点击校验并预览。")
          return
        }
        do { _ = try JSONSerialization.jsonObject(with: Data(translationJSON.utf8)) }
        catch {
          let info = (error as NSError).userInfo
          let detail = info["NSDebugDescription"] as? String ?? error.localizedDescription
          throw PMError("JSON 格式错误：" + detail)
        }
        throw PMError("JSON 结构错误：\(error)")
      }
      let expected = Set(I18nPrompt.formatContent(content).components(separatedBy: .newlines).compactMap { line -> String? in
        guard let separator = line.firstIndex(of: "=") else { return nil }
        return String(line[..<separator]).trimmingCharacters(in: .whitespaces)
      })
      if !expected.isEmpty {
        let actual = Set(entries.map(\.key))
        guard expected == actual else {
          throw PMError("Key 不一致：缺少 \(expected.subtracting(actual).sorted().joined(separator: "、"))；多余 \(actual.subtracting(expected).sorted().joined(separator: "、"))")
        }
      }
      var seen = Set<String>()
      for entry in entries where !seen.insert(entry.key).inserted { throw PMError("JSON 存在重复 Key：\(entry.key)") }
      let languageMap = try JSONDecoder().decode([String: [String]].self, from: Data(targetLanguages.utf8))
      let files = try FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil).filter { $0.pathExtension == "properties" }
      var writes: [String: String] = [:]
      var skipped = 0
      var keyFiles: [String: Set<String>] = [:]
      var skippedFiles: [String: Set<String>] = [:]
      var missingLanguages: [String: Set<String>] = [:]
      for entry in entries {
        for (language, message) in entry.value {
          let aliases = ["印尼语": "印度尼西亚语", "印度尼西亚语": "印尼语", "简体中文": "中文简体", "繁体中文": "中文繁体"]
          let codes = languageMap[language] ?? aliases[language].flatMap { languageMap[$0] } ?? []
          if codes.isEmpty { missingLanguages[entry.key, default: []].insert(language + "（无语言映射）") }
          var matched = false
          for code in codes {
            let normalizedCode = code.replacingOccurrences(of: "-", with: "_").lowercased()
            guard let file = files.first(where: { $0.lastPathComponent.lowercased().replacingOccurrences(of: "-", with: "_").contains(normalizedCode) }) else { continue }
            let name = file.lastPathComponent
            guard I18nResourceDiscovery.isInside(file, root: projectRoot) else { continue }
            matched = true
            var existing: String
            if let staged = writes[name] { existing = staged } else { existing = try String(contentsOf: file, encoding: .utf8) }
            if existing.components(separatedBy: .newlines).contains(where: { $0.hasPrefix(entry.key + "=") || $0.hasPrefix(entry.key + ":") }) { skipped += 1; skippedFiles[entry.key, default: []].insert(name); continue }
            existing += (existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n") + entry.key + "=" + message
            writes[name] = existing
            keyFiles[entry.key, default: []].insert(name)
          }
          if !matched && !codes.isEmpty { missingLanguages[entry.key, default: []].insert(language + "（无匹配文件）") }
        }
      }
      validatedJSON = translationJSON; validatedContent = content
      pendingWrites = writes
      pendingKeyFiles = keyFiles
      previewSummary = writes.keys.sorted().map { "\($0)：准备更新" } + ["已存在 Key 跳过：\(skipped)"]
      logs.append("校验完成：\(keyFiles.count) 个 Key 待写入，\(writes.count) 个文件，\(skipped) 项已存在。")
      for key in keyFiles.keys.sorted() {
        logs.append("待写入 \(key)\n" + keyFiles[key, default: []].sorted().joined(separator: "\n"))
      }
      for key in skippedFiles.keys.sorted() {
        logs.append("跳过 \(key)（已存在）\n" + skippedFiles[key, default: []].sorted().joined(separator: "\n"))
      }
      for key in missingLanguages.keys.sorted() {
        logs.append("跳过 \(key)\n" + missingLanguages[key, default: []].sorted().joined(separator: "\n"))
      }
      if writes.isEmpty { logs.append("没有可写入的文件，请检查语言名称与文件名配置。") }
    } catch { logs.append("校验失败：" + error.localizedDescription) }
  }
  private func commitTranslation() {
    guard validatedJSON == translationJSON, validatedContent == content else { return }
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
      for key in pendingKeyFiles.keys.sorted() {
        logs.append("已写入 \(key)\n" + pendingKeyFiles[key, default: []].sorted().joined(separator: "\n"))
      }
      logs.append("翻译写入成功：\(pendingKeyFiles.count) 个 Key，\(pendingWrites.count) 个文件。")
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
  private func copy(_ value: String, target: String) {
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(value, forType: .string) else {
      logs.append("复制失败，请检查系统剪贴板权限。")
      return
    }
    copiedTarget = target
    logs.append("内容已复制到剪贴板。")
    Task {
      try? await Task.sleep(for: .seconds(1.6))
      if copiedTarget == target { copiedTarget = nil }
    }
  }
}

@MainActor struct InternationalizationSettingsSection: View {
  let store: ProjectStore?
  @State private var template = ""
  @State private var languages = ""
  @State private var loaded = false
  @State private var saveTask: Task<Void, Never>?
  @State private var saveStatus = "正在加载设置…"
  @State private var showingFormatError = false
  @State private var formatError = ""

  private var languageMap: [String: [String]]? {
    guard let data = languages.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode([String: [String]].self, from: data)
  }
  private var languageCount: Int { languageMap?.count ?? 0 }
  private var languageCodeCount: Int { languageMap?.values.reduce(0) { $0 + $1.count } ?? 0 }
  private var templatePlaceholderCount: Int { template.components(separatedBy: "%s").count - 1 }
  private var isLanguageJSONValid: Bool { languageMap != nil }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Image(systemName: "character.bubble.fill")
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(Color.accentColor)
          .frame(width: 42, height: 42)
          .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        VStack(alignment: .leading, spacing: 3) {
          Text("国际化设置").font(.title2.weight(.semibold))
          Text("配置翻译提示词与目标语言，供所有项目的国际化工作区共用。")
            .font(.callout).foregroundStyle(.secondary)
        }
        Spacer()
        HStack(spacing: 6) {
          Circle()
            .fill(saveStatus == "设置已保存" ? Color.green : Color.secondary)
            .frame(width: 7, height: 7)
          Text(saveStatus).font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(WorkspaceDesign.page)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.bar)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: WorkspaceDesign.group) {
          HStack(spacing: 10) {
            settingsMetric("目标语言", value: "\(languageCount)", detail: "种语言", symbol: "globe")
            settingsMetric("语言代码", value: "\(languageCodeCount)", detail: "个映射", symbol: "character.textbox")
            settingsMetric("提示词变量", value: "\(templatePlaceholderCount) / 2", detail: "个 %s 占位符", symbol: "curlybraces")
          }
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
              Image(systemName: "text.quote").foregroundStyle(Color.accentColor)
              VStack(alignment: .leading, spacing: 3) {
                Text("翻译提示词模板").font(.headline)
                Text("生成翻译提示词时，会将两个 %s 依次替换为待翻译内容和目标语言。")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            I18nPlainEditor(text: $template)
              .font(.system(.body, design: .monospaced))
              .scrollContentBackground(.hidden)
              .padding(9)
              .frame(minHeight: 170)
              .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
              .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary) }
            HStack {
              Label(templatePlaceholderCount == 2 ? "占位符配置正确" : "需要两个 %s 占位符",
                    systemImage: templatePlaceholderCount == 2 ? "checkmark.circle" : "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(templatePlaceholderCount == 2 ? Color.green : Color.orange)
              Spacer()
              Text("自动保存").font(.caption).foregroundStyle(.tertiary)
            }
          }
          .workspaceContentSurface(padding: WorkspaceDesign.page)
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
              Image(systemName: "globe.americas.fill").foregroundStyle(Color.accentColor)
              VStack(alignment: .leading, spacing: 3) {
                Text("目标语言映射").font(.headline)
                Text("左侧为提示词中显示的语言名称，右侧为对应资源文件名使用的语言代码。")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            I18nPlainEditor(text: $languages)
              .font(.system(.body, design: .monospaced))
              .scrollContentBackground(.hidden)
              .padding(9)
              .frame(minHeight: 220)
              .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
              .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary) }
            HStack(spacing: 8) {
              Label(
                isLanguageJSONValid ? "JSON 格式有效 · \(languageCount) 种语言" : "JSON 格式无效，请检查语言映射",
                systemImage: isLanguageJSONValid ? "checkmark.circle" : "exclamationmark.triangle"
              )
              .font(.caption)
              .foregroundStyle(isLanguageJSONValid ? Color.green : Color.orange)
              Spacer()
              Button {
                formatLanguages()
              } label: {
                Label("格式化 JSON", systemImage: "text.alignleft")
              }
              .workspaceSecondaryAction()
              .disabled(!isLanguageJSONValid)
            }
          }
          .workspaceContentSurface(padding: WorkspaceDesign.page)
          HStack(alignment: .top, spacing: 9) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            Text("这些设置在当前 ProjectManager 中全局生效。修改后会自动保存；项目各自的国际化目录绑定仍独立保存，不受此处设置影响。")
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 4)
        }
        .padding(WorkspaceDesign.page)
        .frame(maxWidth: 920, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .background(Color(nsColor: .windowBackgroundColor))
    }
    .task {
      guard let store else { saveStatus = "项目存储尚未就绪"; return }
      do {
        template = try await store.setting("i18n.prompt_template")
        languages = try await store.setting("i18n.target_languages")
        loaded = true
        saveStatus = "设置已加载"
      } catch {
        saveStatus = "读取设置失败"
      }
    }
    .onChange(of: template) { _, value in save("i18n.prompt_template", value) }
    .onChange(of: languages) { _, value in save("i18n.target_languages", value) }
    .alert("JSON 格式化失败", isPresented: $showingFormatError) {
      Button("确定", role: .cancel) {}
    } message: {
      Text(formatError)
    }
  }

  private func settingsMetric(_ title: String, value: String, detail: String, symbol: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Image(systemName: symbol).font(.callout).foregroundStyle(Color.accentColor)
      Text(value).font(.title2.weight(.semibold).monospacedDigit())
      Text(title).font(.callout.weight(.medium))
      Text(detail).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .workspaceContentSurface(padding: WorkspaceDesign.row)
  }

  private func formatLanguages() {
    do {
      let data = try JSONSerialization.data(
        withJSONObject: languageMap ?? [:],
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      )
      guard let formatted = String(data: data, encoding: .utf8) else {
        throw PMError("无法将 JSON 转换为 UTF-8 文本。")
      }
      languages = formatted
    } catch {
      formatError = error.localizedDescription
      showingFormatError = true
    }
  }

  private func save(_ key: String, _ value: String) {
    guard loaded, let store else { return }
    saveTask?.cancel()
    saveStatus = "等待保存…"
    saveTask = Task {
      do {
        try await Task.sleep(for: .milliseconds(450))
        try await store.setSetting(key, value)
        saveStatus = "设置已保存"
      } catch is CancellationError {
        return
      } catch {
        saveStatus = "保存失败"
      }
    }
  }
}

private struct I18nPlainEditor: NSViewRepresentable {
  @Binding var text: String
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let editor = NSTextView(frame: scroll.contentView.bounds)
    editor.isRichText = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    editor.drawsBackground = false
    editor.isVerticallyResizable = true
    editor.isHorizontallyResizable = false
    editor.autoresizingMask = [.width]
    editor.textContainer?.widthTracksTextView = true
    editor.string = text
    editor.delegate = context.coordinator
    scroll.documentView = editor
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let editor = scroll.documentView as? NSTextView else { return }
    if editor.string != text && !editor.hasMarkedText() { editor.string = text }
  }
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: I18nPlainEditor
    init(_ parent: I18nPlainEditor) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      guard let editor = notification.object as? NSTextView else { return }
      parent.text = editor.string
    }
  }
}
#endif
