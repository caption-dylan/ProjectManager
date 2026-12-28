#if os(macOS)
import AppKit
import PMCore
import SwiftUI

private struct GitDiffCopyFrames: PreferenceKey {
  static var defaultValue: [Int: CGRect] { [:] }
  static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

private final class DiffHitMap {
  var frames: [Int: CGRect] = [:]
}

private struct GitReferenceTreeNode: Identifiable {
  let name: String
  let fullPath: String
  let children: [GitReferenceTreeNode]
  var id: String { fullPath }
}

@MainActor final class GitWorkspaceModel: ObservableObject {
  @Published var snapshot: GitRepositorySnapshot? {
    didSet {
      if oldValue?.branches != snapshot?.branches { localTree = nil }
      if oldValue?.remoteBranches != snapshot?.remoteBranches { remoteTree = nil }
    }
  }
  private var localTree: [GitReferenceTreeNode]?
  private var remoteTree: [GitReferenceTreeNode]?

  fileprivate func branchTree(remote: Bool) -> [GitReferenceTreeNode] {
    if let tree = remote ? remoteTree : localTree { return tree }
    let tree = Self.makeReferenceTree((remote ? snapshot?.remoteBranches : snapshot?.branches) ?? [])
    if remote { remoteTree = tree } else { localTree = tree }
    return tree
  }

  private static func makeReferenceTree(_ paths: [String]) -> [GitReferenceTreeNode] {
    final class BuilderNode {
      let name: String
      let fullPath: String
      var children: [String: BuilderNode] = [:]
      init(name: String, fullPath: String) { self.name = name; self.fullPath = fullPath }
    }
    let root = BuilderNode(name: "", fullPath: "")
    for path in paths {
      let parts = path.split(separator: "/").map(String.init)
      var parent = root
      var prefix = ""
      for part in parts {
        prefix = prefix.isEmpty ? part : "\(prefix)/\(part)"
        if parent.children[part] == nil {
          parent.children[part] = BuilderNode(name: part, fullPath: prefix)
        }
        parent = parent.children[part]!
      }
    }
    func convert(_ node: BuilderNode) -> GitReferenceTreeNode {
      GitReferenceTreeNode(
        name: node.name,
        fullPath: node.fullPath,
        children: node.children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(convert)
      )
    }
    return root.children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(convert)
  }

  @Published var selectedPath: String?
  @Published var selectedDiffIsStaged = false
  @Published var selectedDiffRowIDs: Set<Int> = []
  @Published var diffSelectionAnchorRowID: Int?
  @Published var diff = ""
  @Published var workingDiff = GitDiffPresentation()
  @Published var isLoadingDiff = false
  @Published var isBusy = false
  @Published var busyTitle = ""
  @Published var discardProgress: (completed: Int, total: Int)?
  @Published var bulkStageProgress: (staged: Bool, total: Int, refreshing: Bool)?
  @Published var toolbarLoadingOperation: String?
  @Published var errorMessage: String?
  @Published var commitMessage: String = ""
  @Published var pushAfterCommit: Bool = true
  @Published var showCreateBranch: Bool = false
  var createBranchCommit: String?
  @Published var newBranchName: String = ""
  @Published var selectedCommitHash: String?
  @Published var selectedCommitHashes: Set<String> = []
  @Published var commitSelectionAnchorHash: String?
  @Published var historyCommits: [GitCommit] = [] {
    didSet {
      graphRequestID &+= 1
      graph?.cancel()
      graph = nil
      searchTask?.cancel()
    }
  }
  var graph: Task<[GitCommitGraphRow], Never>?
  var searchTask: Task<[GitCommitGraphRow], Never>?
  @Published var filteredCommitGraphRows: [GitCommitGraphRow] = []
  var graphRequestID: Int = 0
  @Published var historyHasLoaded: Bool = false
  @Published var historyOffset: Int = 0
  @Published var historyCanLoadMore: Bool = true
  @Published var isLoadingMoreHistory: Bool = false
  var historyRequestID: Int = 0
  @Published var historySelectedRef: String?
  @Published var historyShowsAllBranches: Bool = true
  @Published var historyScopeInitialized: Bool = false
  @Published var pendingHistoryScrollHash: String?
  @Published var scrollToLatestAfterHistoryLoad = false
  @Published var pendingLocalBranchNavigation: String?
  @Published var pendingRemoteBranchNavigation: String?
  @Published var loadingRemoteBranchNavigation: String?
  @Published var navigatedReference: String?
  @Published var showingWorkingCopy: Bool = true
  @Published var collapsedReferenceSections: Set<String> = ["远程分支"]
  @Published var expandedReferenceFolders: Set<String> = []
  @Published var copiedSHAKey: String?
  @Published var pendingDiscardChange: GitChange?
  @Published var pendingDiscardChanges: [GitChange] = []
  @Published var selectedDiscardPaths: Set<String> = []
  var discardSelectionAnchor: String?
  @Published var workingCopyListWidth: CGFloat = 345
  @Published var workingCopyPathWidth: CGFloat = 104
  @Published var historyFileListWidth: CGFloat = 245
  @Published var pendingDeleteBranch: String?
  @Published var historicalSelectedRows: Set<Int> = []
  var historicalAnchor: Int?
  @Published var selectedCommitFiles: [GitCommitFile] = []
  @Published var selectedCommitFilePath: String?
  @Published var selectedCommitFileDiff: String = ""
  @Published var historicalDiff = GitDiffPresentation()
  @Published var isLoadingCommitDiff: Bool = false
  @Published var isLoadingSelectedCommitFileDiff: Bool = false
  @Published var historySearchText: String = ""
  @Published var historyShowRemoteBranches: Bool = true
  @Published var showConflictResolver: Bool = false
  @Published var conflictPath: String?
  @Published var conflictVersions: GitConflictVersions?
  @Published var resolvedConflictText: String = ""
  @Published var showStashPanel: Bool = false
  let stashBrowser = GitStashBrowserModel()
  @Published var showRebasePanel: Bool = false
  @Published var rebaseTarget: String = ""
  @Published var rebaseInProgress: Bool = false
  @Published var cherryPickInProgress: Bool = false
  @Published var commitOperationPhase: String?
  var refreshRequestID = 0
  var diffRequestID = 0
  var selectionRevision = 0
  var metadataInvalidated = true
  var isClosed = false

  func invalidateMetadata() { metadataInvalidated = true }
  func close() {
    isClosed = true
    refreshRequestID += 1
    diffRequestID += 1
    historyRequestID += 1
    graphRequestID += 1
    isBusy = false
    busyTitle = ""
    snapshot = nil
    selectedPath = nil
    selectedDiffRowIDs.removeAll()
    diff = ""
    workingDiff = GitDiffPresentation()
    isLoadingDiff = false
    isLoadingCommitDiff = false
    isLoadingSelectedCommitFileDiff = false
    historyCommits.removeAll()
    filteredCommitGraphRows.removeAll()
    selectedCommitFiles.removeAll()
    selectedCommitHashes.removeAll()
    commitSelectionAnchorHash = nil
    selectedCommitFileDiff = ""
    historicalDiff = GitDiffPresentation()
    showStashPanel = false
    stashBrowser.close()
  }
}

// Stash state belongs to one Git tab. Publishing here does not invalidate the
// repository history, working-copy split, or other Git tabs.
@MainActor final class GitStashBrowserModel: ObservableObject {
  struct TreeRow: Identifiable {
    let node: GitStashTreeNode
    let depth: Int
    var id: String { node.id }
  }

  @Published private(set) var stashes: [GitStash] = []
  @Published private(set) var visibleStashes: [GitStash] = []
  @Published var search = "" { didSet { filterStashes() } }
  @Published private(set) var selected: GitStash?
  @Published private(set) var details: GitStashDetails?
  @Published private(set) var rows: [TreeRow] = []
  @Published private(set) var expanded: Set<String> = []
  @Published private(set) var selectedFile: GitStashFile?
  @Published private(set) var diff = ""
  @Published private(set) var diffRows: [GitDiffRow] = []
  @Published private(set) var loadingList = false
  @Published private(set) var loadingDetails = false
  @Published private(set) var loadingDiff = false
  @Published private(set) var listError: String?
  @Published private(set) var detailError: String?
  @Published private(set) var diffError: String?
  @Published var operationError: String?
  @Published var message = ""
  @Published var includeUntracked = true
  @Published var showComposer = false

  private var listTask: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?
  private var diffTask: Task<Void, Never>?
  private var closed = false

  func close() {
    closed = true
    listTask?.cancel(); detailTask?.cancel(); diffTask?.cancel()
    stashes = []; visibleStashes = []; selected = nil
    details = nil; rows = []; expanded = []; selectedFile = nil
    diff = ""; diffRows = []
  }

  private func filterStashes() {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    visibleStashes = query.isEmpty ? stashes : stashes.filter {
      $0.message.localizedCaseInsensitiveContains(query) ||
      $0.reference.localizedCaseInsensitiveContains(query) ||
      $0.hash.localizedCaseInsensitiveContains(query)
    }
  }

  func reload(directory: URL, executable: String) {
    guard !closed else { return }
    listTask?.cancel()
    loadingList = true; listError = nil
    listTask = Task { [weak self] in
      do {
        let list = try await GitManager.stashes(directory: directory, executable: executable)
        guard !Task.isCancelled, let self, !self.closed else { return }
        self.stashes = list
        self.filterStashes()
        self.loadingList = false
        // Reflog indices change after pop/drop/save. Keep the selected object
        // by immutable SHA, preferring the exact reflog occurrence.
        let previous = self.selected
        let next = list.first { $0.reference == previous?.reference && $0.hash == previous?.hash }
          ?? list.first { $0.hash == previous?.hash } ?? list.first
        self.select(next, directory: directory, executable: executable)
      } catch {
        guard !Task.isCancelled, let self, !self.closed else { return }
        self.loadingList = false; self.listError = error.localizedDescription
      }
    }
  }

  func select(_ stash: GitStash?, directory: URL, executable: String, force: Bool = false) {
    guard !closed else { return }
    let sameObject = stash?.hash == selected?.hash
    selected = stash
    if !force, sameObject, details != nil || loadingDetails { return }
    detailTask?.cancel(); diffTask?.cancel()
    details = nil; rows = []; expanded = []; selectedFile = nil
    diff = ""; diffRows = []; diffError = nil; detailError = nil
    loadingDiff = false; loadingDetails = false
    guard let stash else { return }
    loadingDetails = true
    detailTask = Task { [weak self] in
      do {
        let result = try await GitManager.stashDetails(directory: directory, executable: executable, hash: stash.hash)
        guard !Task.isCancelled, let self, !self.closed, self.selected?.hash == stash.hash else { return }
        self.details = result
        self.expanded = Set(result.tree.filter { $0.file == nil }.map(\.id))
        self.rebuildRows()
        self.loadingDetails = false
      } catch {
        guard !Task.isCancelled, let self, !self.closed, self.selected?.hash == stash.hash else { return }
        self.loadingDetails = false; self.detailError = error.localizedDescription
      }
    }
  }

  func toggleFolder(_ id: String) {
    if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    rebuildRows()
  }

  private func rebuildRows() {
    var visible: [TreeRow] = []
    func append(_ nodes: [GitStashTreeNode], depth: Int) {
      for node in nodes {
        visible.append(TreeRow(node: node, depth: depth))
        if expanded.contains(node.id) { append(node.children, depth: depth + 1) }
      }
    }
    append(details?.tree ?? [], depth: 0)
    rows = visible
  }

  func selectFile(_ file: GitStashFile, directory: URL, executable: String, force: Bool = false) {
    guard !closed, let stash = selected, details?.files.contains(file) == true else { return }
    if !force, selectedFile == file, diffError == nil { return }
    diffTask?.cancel()
    selectedFile = file; loadingDiff = true; diffError = nil
    diff = ""; diffRows = []
    diffTask = Task { [weak self] in
      do {
        let patch = try await GitManager.stashFileDiff(directory: directory, executable: executable, hash: stash.hash, file: file)
        let parsed = await GitManager.diffRowsAsync(patch)
        guard !Task.isCancelled, let self, !self.closed,
              self.selected?.hash == stash.hash, self.selectedFile == file else { return }
        self.diff = patch
        // Binary/mode-only patches have no hunks; retain their raw metadata.
        self.diffRows = parsed.contains { $0.leftText.hasPrefix("@@") && $0.kind == .header } ? parsed : []
        self.loadingDiff = false
      } catch {
        guard !Task.isCancelled, let self, !self.closed,
              self.selected?.hash == stash.hash, self.selectedFile == file else { return }
        self.diffError = error.localizedDescription; self.loadingDiff = false
      }
    }
  }
}

@MainActor private struct GitStashBrowser: View {
  @ObservedObject var workspace: GitWorkspaceModel
  @ObservedObject var browser: GitStashBrowserModel
  let directory: URL
  let executable: String
  let onSave: (String, Bool) -> Void
  let onApply: (GitStash, Bool) -> Void
  let onDrop: (GitStash) -> Void
  let onBranch: (GitStash, String) -> Void
  let renderDiffRow: (GitDiffRow) -> AnyView

  @State private var pendingDrop: GitStash?
  @State private var pendingBranch: GitStash?
  @State private var branchName = ""
  @Environment(\.workspaceSize) private var size

  private var canMutate: Bool {
    !workspace.isBusy && !workspace.rebaseInProgress && !workspace.cherryPickInProgress
      && !browser.loadingList && browser.listError == nil && !workspace.isClosed
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      if browser.showComposer { composer; Divider() }
      HStack(spacing: 0) {
        sidebar.frame(width: size.width < 700 ? 188 : 248)
        Divider()
        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      HStack(spacing: 8) {
        Text("\(browser.stashes.count) 条储藏记录")
        if let branch = workspace.snapshot?.branch {
          Divider().frame(height: 12)
          Label(branch, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            .lineLimit(1)
        }
        Spacer()
        if workspace.isBusy {
          ProgressView().controlSize(.small)
          Text(workspace.busyTitle).lineLimit(1)
        }
      }
      .font(.caption).foregroundStyle(.secondary)
      .padding(.horizontal, 12).frame(height: 28).background(.bar)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .alert("删除此 Stash？", isPresented: Binding(
      get: { pendingDrop != nil }, set: { if !$0 { pendingDrop = nil } }
    ), presenting: pendingDrop) { stash in
      Button("删除", role: .destructive) { if canMutate { onDrop(stash) }; pendingDrop = nil }
      Button("取消", role: .cancel) { pendingDrop = nil }
    } message: { stash in
      Text("\(stash.reference) · \(stash.title)\n此操作会从储藏列表删除记录。")
    }
    .alert("从 Stash 创建分支", isPresented: Binding(
      get: { pendingBranch != nil }, set: { if !$0 { pendingBranch = nil } }
    ), presenting: pendingBranch) { stash in
      TextField("分支名称", text: $branchName)
      Button("创建并切换") {
        let name = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        if canMutate, !name.isEmpty { onBranch(stash, name) }
        pendingBranch = nil
      }.disabled(branchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("取消", role: .cancel) { pendingBranch = nil }
    } message: { stash in
      Text("从 \(stash.reference) 的原始基线创建分支并恢复变更。成功后 Git 会移除此 Stash。")
    }
    .alert("Stash 操作失败", isPresented: Binding(
      get: { browser.operationError != nil }, set: { if !$0 { browser.operationError = nil } }
    )) {
      Button("确定", role: .cancel) { browser.operationError = nil }
    } message: { Text(browser.operationError ?? "") }
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      Label("Stash 管理", systemImage: "archivebox")
        .font(.headline).lineLimit(1)
      Spacer()
      WorkspaceIconButton(symbol: "arrow.clockwise", title: "刷新储藏记录") { reload() }
        .disabled(browser.loadingList || workspace.isBusy)
      Button {
        browser.showComposer.toggle()
      } label: { Label("新建 Stash", systemImage: "plus") }
        .workspacePrimaryAction().disabled(!canMutate)
      WorkspaceCloseButton(title: "关闭 Stash 管理") { workspace.showStashPanel = false }
    }
    .controlSize(.small).padding(.horizontal, 12).frame(height: 44).background(.bar)
    .overlay(alignment: .bottom) { Divider() }
  }

  private var composer: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { composerInput; composerActions }
      VStack(alignment: .leading, spacing: 8) { composerInput; composerActions }
    }
    .controlSize(.small).padding(12)
  }

  private var composerInput: some View {
    TextField("Stash 备注（可选）", text: $browser.message)
      .workspaceLogField()
      .frame(minWidth: 140)
  }

  private var composerActions: some View {
    HStack(spacing: 8) {
      Toggle("包含未跟踪文件", isOn: $browser.includeUntracked)
        .toggleStyle(.checkbox)
        .frame(minHeight: WorkspaceDesign.logControlHeight)
      Spacer(minLength: 0)
      Button("取消") { browser.showComposer = false }
        .workspaceSecondaryAction()
      Button("保存当前工作区") { onSave(browser.message, browser.includeUntracked) }
        .workspacePrimaryAction().disabled(!canMutate)
    }.fixedSize(horizontal: true, vertical: false)
  }

  private var sidebar: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索储藏记录", text: $browser.search).textFieldStyle(.plain)
        if !browser.search.isEmpty {
          Button { browser.search = "" } label: { Image(systemName: "xmark.circle.fill") }
            .buttonStyle(.plain).accessibilityLabel("清除搜索")
        }
      }
      .padding(8).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
      .padding(8)
      if browser.loadingList && browser.stashes.isEmpty {
        ProgressView("正在读取 Stash…").controlSize(.small).frame(maxHeight: .infinity)
      } else if let error = browser.listError {
        messageState("读取失败", symbol: "exclamationmark.triangle", detail: error, retry: reload)
      } else if browser.visibleStashes.isEmpty {
        messageState(browser.search.isEmpty ? "没有 Stash" : "没有匹配记录",
                     symbol: browser.search.isEmpty ? "archivebox" : "magnifyingglass",
                     detail: browser.search.isEmpty ? "保存工作区后将在这里显示" : nil)
      } else {
        ScrollView {
          LazyVStack(spacing: 4) {
            ForEach(browser.visibleStashes) { stash in stashRow(stash) }
          }.padding(.horizontal, 8).padding(.bottom, 8)
        }
      }
    }
    .frame(maxHeight: .infinity).background(Color(nsColor: .underPageBackgroundColor))
  }

  private func stashRow(_ stash: GitStash) -> some View {
    let selected = browser.selected?.reference == stash.reference && browser.selected?.hash == stash.hash
    return Button {
      browser.select(stash, directory: directory, executable: executable)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(stash.title.isEmpty ? stash.message : stash.title).font(.callout.weight(.medium))
          .lineLimit(2)
        Text(stash.reference + (stash.branch.map { " · " + $0 } ?? ""))
          .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
        Text(stash.date.replacingOccurrences(of: "T", with: " "))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(8).frame(maxWidth: .infinity, alignment: .leading)
      .background(selected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    .help(stash.message)
    .contextMenu { actions(stash); Divider(); copyActions(stash) }
  }

  @ViewBuilder private var detail: some View {
    if let stash = browser.selected {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
          Text(stash.title.isEmpty ? stash.message : stash.title)
            .font(.title3.weight(.semibold)).lineLimit(2).textSelection(.enabled)
          HStack(spacing: 8) {
            Text(stash.reference).font(.caption.monospaced())
            if let branch = stash.branch { Text(branch).font(.caption) }
            Text(String(stash.hash.prefix(8))).font(.caption.monospaced())
            Spacer(minLength: 0)
            Menu { copyActions(stash) } label: { Image(systemName: "doc.on.doc") }
              .menuStyle(.borderlessButton).fixedSize().help("复制 Stash 信息")
          }.foregroundStyle(.secondary)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions(stash) }.fixedSize(horizontal: true, vertical: false)
            Menu("Stash 操作") { actions(stash) }.fixedSize()
          }.controlSize(.small)
        }.padding(12)
        Divider()
        VSplitView {
          filePane.frame(minHeight: 86, idealHeight: 152)
          diffPane.frame(minHeight: 92)
        }
      }
    } else {
      messageState("未选择 Stash", symbol: "archivebox", detail: "选择左侧记录查看变更")
    }
  }

  @ViewBuilder private func actions(_ stash: GitStash) -> some View {
    Button("应用", systemImage: "arrow.uturn.backward") { onApply(stash, false) }
      .help("应用 Stash，保留储藏记录").disabled(!canMutate)
    Button("弹出", systemImage: "tray.and.arrow.down") { onApply(stash, true) }
      .help("恢复变更，成功后删除 Stash").disabled(!canMutate)
    Button("创建分支", systemImage: "arrow.triangle.branch") {
      branchName = ""; pendingBranch = stash
    }.disabled(!canMutate)
    Button("删除", systemImage: "trash", role: .destructive) { pendingDrop = stash }
      .tint(.red).disabled(!canMutate)
  }

  @ViewBuilder private func copyActions(_ stash: GitStash) -> some View {
    Button("复制 Stash SHA", systemImage: "doc.on.doc") { copy(stash.hash) }
    Button("复制 Stash 引用", systemImage: "doc.on.doc") { copy(stash.reference) }
  }

  private var filePane: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("变更文件").font(.callout.weight(.semibold))
        if let detail = browser.details {
          Text("\(detail.files.count)").foregroundStyle(.secondary)
          Spacer(minLength: 4)
          Text("+\(detail.additions)").foregroundStyle(.green)
          Text("−\(detail.deletions)").foregroundStyle(.red)
          if detail.binaryFiles > 0 { Text("\(detail.binaryFiles) 个二进制文件").foregroundStyle(.secondary) }
        } else { Spacer() }
      }.font(.caption.monospacedDigit()).padding(.horizontal, 12).frame(height: 30).background(.bar)
      Divider()
      if browser.loadingDetails {
        ProgressView("正在读取文件…").controlSize(.small).frame(maxHeight: .infinity)
      } else if let error = browser.detailError {
        messageState("文件读取失败", symbol: "exclamationmark.triangle", detail: error) {
          browser.select(browser.selected, directory: directory, executable: executable, force: true)
        }
      } else if browser.rows.isEmpty {
        messageState("没有变更文件", symbol: "doc", detail: nil)
      } else {
        ScrollView {
          LazyVStack(spacing: 1) {
            ForEach(browser.rows) { row in fileRow(row) }
          }.padding(4)
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func fileRow(_ row: GitStashBrowserModel.TreeRow) -> some View {
    let node = row.node
    let selected = node.file != nil && node.file == browser.selectedFile
    return Button {
      if let file = node.file { browser.selectFile(file, directory: directory, executable: executable) }
      else { browser.toggleFolder(node.id) }
    } label: {
      HStack(spacing: 6) {
        Image(systemName: node.file == nil ? (browser.expanded.contains(node.id) ? "chevron.down" : "chevron.right") : "doc")
          .font(.caption).foregroundStyle(.secondary).frame(width: 12)
        if let file = node.file {
          Text(file.untracked ? "?" : String(file.file.status.prefix(1)))
            .font(.caption.monospaced().weight(.medium))
            .foregroundStyle(file.untracked || file.file.status.hasPrefix("A") ? Color.green :
                             file.file.status.hasPrefix("D") ? Color.red : .orange)
            .frame(width: 14)
        } else {
          Image(systemName: "folder").foregroundStyle(.secondary).frame(width: 14)
        }
        Text(node.name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
      }
      .font(.callout).padding(.leading, CGFloat(row.depth) * 14)
      .padding(.horizontal, 6).frame(height: 26)
      .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .help(node.file?.path ?? node.name)
  }

  private var diffPane: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(browser.selectedFile?.path ?? "文件 Diff")
          .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if !browser.diff.isEmpty {
          Button { copy(browser.diff) } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless).help("复制 Diff").accessibilityLabel("复制 Diff")
        }
      }.padding(.horizontal, 12).frame(height: 30).background(.bar)
      Divider()
      if browser.loadingDiff {
        ProgressView("正在读取 Diff…").controlSize(.small).frame(maxHeight: .infinity)
      } else if let error = browser.diffError {
        messageState("Diff 读取失败", symbol: "exclamationmark.triangle", detail: error) {
          if let file = browser.selectedFile {
            browser.selectFile(file, directory: directory, executable: executable, force: true)
          }
        }
      } else if !browser.diffRows.isEmpty {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(browser.diffRows) { row in renderDiffRow(row) }
          }.textSelection(.enabled)
        }.id(browser.selectedFile?.id)
      } else if !browser.diff.isEmpty {
        ScrollView([.horizontal, .vertical]) {
          Text(browser.diff).font(.caption.monospaced()).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }.id(browser.selectedFile?.id)
      } else {
        messageState(browser.selectedFile == nil ? "选择文件查看 Diff" : "没有文本差异",
                     symbol: "doc.text.magnifyingglass", detail: nil)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func messageState(_ title: String, symbol: String, detail: String?, retry: (() -> Void)? = nil) -> some View {
    VStack(spacing: 6) {
      Image(systemName: symbol).foregroundStyle(.secondary).font(.title3)
      Text(title).font(.callout.weight(.medium))
      if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).help(detail) }
      if let retry { Button("重试", action: retry).controlSize(.small) }
    }.multilineTextAlignment(.center).padding(8).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func reload() { browser.reload(directory: directory, executable: executable) }
  private func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }
}

@MainActor struct GitWorkspace: View {
  let projectName: String
  let repository: Repository
  let directory: URL
  let gitExecutable: String
  let isActive: Bool

  @ObservedObject var model: GitWorkspaceModel
  @FocusState private var unstagedListFocused: Bool
  @FocusState private var commitMessageFocused: Bool
  @FocusState private var historySearchFocused: Bool
  @Environment(\.colorSchemeContrast) private var inputContrast
  @State private var commitDetailHeight: CGFloat = 260
  @State private var diffHitMap = DiffHitMap()
  @State private var diffCopyAnchor: Int?
  @State private var diffCopyEnd: Int?
  @State private var diffCopyDragging = false
  private var snapshot: GitRepositorySnapshot? {
    get { model.snapshot }
    set { model.snapshot = newValue }
  }
  private var selectedPath: String? {
    get { model.selectedPath }
    set { model.selectedPath = newValue }
  }
  private var selectedDiffIsStaged: Bool {
    get { model.selectedDiffIsStaged }
    set { model.selectedDiffIsStaged = newValue }
  }
  private var selectedDiffRowIDs: Set<Int> {
    get { model.selectedDiffRowIDs }
    set { model.selectedDiffRowIDs = newValue }
  }
  private var diff: String {
    get { model.diff }
    set { model.diff = newValue }
  }
  private var isLoadingDiff: Bool {
    get { model.isLoadingDiff }
    set { model.isLoadingDiff = newValue }
  }
  private var commitMessage: String {
    get { model.commitMessage }
    set { model.commitMessage = newValue }
  }
  private var showCreateBranch: Bool {
    get { model.showCreateBranch }
    set { model.showCreateBranch = newValue }
  }
  private var newBranchName: String {
    get { model.newBranchName }
    set { model.newBranchName = newValue }
  }
  private var selectedCommitHash: String? {
    get { model.selectedCommitHash }
    set { model.selectedCommitHash = newValue }
  }
  private var filteredCommitGraphRows: [GitCommitGraphRow] {
    get { model.filteredCommitGraphRows }
    set { model.filteredCommitGraphRows = newValue }
  }
  private var historyHasLoaded: Bool {
    get { model.historyHasLoaded }
    set { model.historyHasLoaded = newValue }
  }
  private var historyOffset: Int {
    get { model.historyOffset }
    set { model.historyOffset = newValue }
  }
  private var historyCanLoadMore: Bool {
    get { model.historyCanLoadMore }
    set { model.historyCanLoadMore = newValue }
  }
  private var isLoadingMoreHistory: Bool {
    get { model.isLoadingMoreHistory }
    set { model.isLoadingMoreHistory = newValue }
  }
  private var historySelectedRef: String? {
    get { model.historySelectedRef }
    set { model.historySelectedRef = newValue }
  }
  private var showingWorkingCopy: Bool {
    get { model.showingWorkingCopy }
    set { model.showingWorkingCopy = newValue }
  }
  private var collapsedReferenceSections: Set<String> {
    get { model.collapsedReferenceSections }
    set { model.collapsedReferenceSections = newValue }
  }
  private var copiedSHAKey: String? {
    get { model.copiedSHAKey }
    set { model.copiedSHAKey = newValue }
  }
  private var pendingDiscardChange: GitChange? {
    get { model.pendingDiscardChange }
    set { model.pendingDiscardChange = newValue }
  }
  private var pendingDeleteBranch: String? {
    get { model.pendingDeleteBranch }
    set { model.pendingDeleteBranch = newValue }
  }
  private var selectedCommitFiles: [GitCommitFile] {
    get { model.selectedCommitFiles }
    set { model.selectedCommitFiles = newValue }
  }
  private var selectedCommitFilePath: String? {
    get { model.selectedCommitFilePath }
    set { model.selectedCommitFilePath = newValue }
  }
  private var selectedCommitFileDiff: String {
    get { model.selectedCommitFileDiff }
    set { model.selectedCommitFileDiff = newValue }
  }
  private var isLoadingCommitDiff: Bool {
    get { model.isLoadingCommitDiff }
    set { model.isLoadingCommitDiff = newValue }
  }
  private var isLoadingSelectedCommitFileDiff: Bool {
    get { model.isLoadingSelectedCommitFileDiff }
    set { model.isLoadingSelectedCommitFileDiff = newValue }
  }
  private var historySearchText: String {
    get { model.historySearchText }
    set { model.historySearchText = newValue }
  }
  private var historyShowRemoteBranches: Bool {
    get { model.historyShowRemoteBranches }
    set { model.historyShowRemoteBranches = newValue }
  }
  private var showConflictResolver: Bool {
    get { model.showConflictResolver }
    set { model.showConflictResolver = newValue }
  }
  private var conflictPath: String? {
    get { model.conflictPath }
    set { model.conflictPath = newValue }
  }
  private var conflictVersions: GitConflictVersions? {
    get { model.conflictVersions }
    set { model.conflictVersions = newValue }
  }
  private var resolvedConflictText: String {
    get { model.resolvedConflictText }
    set { model.resolvedConflictText = newValue }
  }
  private var showRebasePanel: Bool {
    get { model.showRebasePanel }
    set { model.showRebasePanel = newValue }
  }
  private var rebaseTarget: String {
    get { model.rebaseTarget }
    set { model.rebaseTarget = newValue }
  }
  private var rebaseInProgress: Bool {
    get { model.rebaseInProgress }
    set { model.rebaseInProgress = newValue }
  }
  private var cherryPickInProgress: Bool {
    get { model.cherryPickInProgress }
    set { model.cherryPickInProgress = newValue }
  }

  private var diffRows: [GitDiffRow] { model.workingDiff.rows }
  private var selectedCommit: GitCommit? {
    (!model.historyHasLoaded && model.historySelectedRef == nil ? model.snapshot?.commits : model.historyCommits)?
      .first { $0.hash == model.selectedCommitHash }
  }
  private func formattedCommitDate(_ value: String) -> String {
    guard let date = Self.commitDateParser.date(from: value) else { return value }
    return Self.commitDateFormatter.string(from: date)
  }

  private static let commitDateParser: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static let commitDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 8 * 60 * 60)
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter
  }()

  private func visibleDecorations(for commit: GitCommit) -> [String] {
    model.historyShowRemoteBranches
      ? commit.decorations
      : commit.decorations.filter { !$0.hasPrefix("origin/") && !$0.contains("origin/") }
  }

  private func trackingDescription(for decoration: String) -> String? {
    let branch: String
    if decoration.hasPrefix("HEAD -> ") {
      branch = String(decoration.dropFirst("HEAD -> ".count))
    } else {
      branch = decoration
    }
    guard model.snapshot?.branches.contains(branch) == true else { return nil }
    return model.snapshot?.branchTracking[branch]?.description
  }
  private var selectedCommitFileDiffRows: [GitDiffRow] { model.historicalDiff.rows }
  private var rebaseTargets: [String] {
    Array(Set((model.snapshot?.branches ?? []) + (model.snapshot?.remoteBranches ?? [])))
      .sorted().filter { $0 != model.snapshot?.branch }
  }
  private var hasTextConflict: Bool {
    model.conflictVersions?.working != nil || model.conflictVersions?.ours != nil ||
      model.conflictVersions?.theirs != nil || model.conflictVersions?.base != nil
  }

  private var selectedChange: GitChange? {
    guard let selectedPath = model.selectedPath else { return nil }
    // Never resolve a selection from the opposite status bucket. Doing so
    // makes an unstaged file look selected as staged and requests the wrong diff.
    let source = model.selectedDiffIsStaged ? model.snapshot?.staged : model.snapshot?.unstaged
    return source?.first { $0.path == selectedPath }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
        .simultaneousGesture(TapGesture().onEnded { clearUnstagedSelection(); clearAllDiffSelections() })
      Divider()
      if let snapshot = model.snapshot {
        VStack(spacing: 0) {
          HStack(spacing: 0) {
            referenceSidebar(snapshot)
              .frame(width: 230)
              .simultaneousGesture(TapGesture().onEnded { clearUnstagedSelection(); clearAllDiffSelections() })
            Rectangle().fill(.quaternary).frame(width: 1)
            if model.showingWorkingCopy {
              VStack(spacing: 0) {
                NativeWorkingCopySplit(
                  width: model.workingCopyListWidth,
                  onResize: { model.workingCopyListWidth = $0 },
                  leading: workingCopyFileList(snapshot)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { clearAllDiffSelections() }),
                  trailing: fileStatusWorkspace(snapshot)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { clearUnstagedSelection() })
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                commitBar(snapshot)
                  .fixedSize(horizontal: false, vertical: true)
                  .simultaneousGesture(TapGesture().onEnded { clearUnstagedSelection(); clearAllDiffSelections() })
              }
              .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
              commitHistoryWorkspace(snapshot)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)

        }
      } else if model.isBusy {
        ProgressView(model.busyTitle.isEmpty ? "正在读取 Git 状态…" : model.busyTitle)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          "无法读取 Git 仓库",
          systemImage: "folder.badge.questionmark",
          description: Text(model.errorMessage ?? "请检查本地仓库目录和 Git 配置。")
        )
        Button("重新加载") { refresh() }
          .workspaceSecondaryAction()
          .padding(.bottom, WorkspaceDesign.page)
      }
    }
    .task(id: directory.path) {
      if isActive && model.snapshot == nil { refresh(forceFull: true) }
    }
    .onChange(of: isActive) { _, active in
      guard active, !model.isClosed else { return }
      if model.snapshot == nil { refresh(forceFull: true) } else { refresh() }
    }
    .onChange(of: unstagedListFocused) { _, focused in
      if !focused { clearUnstagedSelection() }
    }
    .onChange(of: model.showingWorkingCopy) { _, showing in
      clearAllDiffSelections()
      if !showing { clearUnstagedSelection() }
    }
    .onChange(of: model.historySearchText) { _, _ in rebuildCommitGraphCache(debounce: true) }
    .sheet(isPresented: Binding(
      get: { model.errorMessage != nil },
      set: { if !$0 { model.errorMessage = nil } }
    )) {
      WorkspaceSheet(width: 560, height: 420) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.red)
            Text("Git 操作失败")
              .font(.headline)
            Spacer()
            Button("关闭") { model.errorMessage = nil }
              .keyboardShortcut(.cancelAction)
          }
          .padding(16)
          Divider()
          ScrollView {
            Text(model.errorMessage ?? "")
              .font(.system(.callout, design: .monospaced))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(16)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider()
          HStack {
            Spacer()
            Button("确定") { model.errorMessage = nil }
              .keyboardShortcut(.defaultAction)
              .workspacePrimaryAction()
          }
          .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .confirmationDialog(
      !model.pendingDiscardChanges.isEmpty ? (model.pendingDiscardChanges.allSatisfy { $0.isUntracked } ? "移除所选的 \(model.pendingDiscardChanges.count) 个文件？" : "丢弃所选的 \(model.pendingDiscardChanges.count) 个文件？") : (model.pendingDiscardChange != nil ? "丢弃未暂存的文件更改？" : "删除本地分支？"),
      isPresented: Binding(
        get: { model.pendingDiscardChange != nil || !model.pendingDiscardChanges.isEmpty || model.pendingDeleteBranch != nil },
        set: { if !$0 { model.pendingDiscardChange = nil; model.pendingDiscardChanges = []; model.pendingDeleteBranch = nil } }
      ),
      titleVisibility: .visible
    ) {
      if !model.pendingDiscardChanges.isEmpty {
        Button(model.pendingDiscardChanges.allSatisfy { $0.isUntracked } ? "移除所选 \(model.pendingDiscardChanges.count) 个文件" : "丢弃所选 \(model.pendingDiscardChanges.count) 个文件", role: .destructive) {
          let changes = model.pendingDiscardChanges
          model.pendingDiscardChanges = []
          run("批量丢弃文件更改") {
            model.discardProgress = (0, changes.count)
            var lastUpdate = ContinuousClock.now
            for (index, change) in changes.enumerated() {
              try await GitManager.discardWorktreeChanges(
                directory: directory, executable: gitExecutable, path: change.path, untracked: change.isUntracked
              )
              if index + 1 == changes.count || lastUpdate.duration(to: .now) >= .milliseconds(50) {
                model.discardProgress = (index + 1, changes.count)
                lastUpdate = .now
              }
            }
            model.selectedDiscardPaths.subtract(changes.map(\.path))
          }
        }
      } else if let change = model.pendingDiscardChange {
        Button("丢弃更改", role: .destructive) {
          let path = change.path
          let untracked = change.isUntracked
          model.pendingDiscardChange = nil
          run("丢弃文件更改") {
            try await GitManager.discardWorktreeChanges(
              directory: directory, executable: gitExecutable, path: path, untracked: untracked
            )
          }
        }
      } else if let branch = model.pendingDeleteBranch {
        Button("删除本地分支", role: .destructive) {
          model.pendingDeleteBranch = nil
          run("删除分支") {
            try await GitManager.deleteBranch(directory: directory, executable: gitExecutable, branch: branch)
          }
        }
      }
      Button("取消", role: .cancel) {
        model.pendingDiscardChange = nil
        model.pendingDeleteBranch = nil
      }
    } message: {
      VStack(alignment: .leading, spacing: 8) {
        if !model.pendingDiscardChanges.isEmpty {
          Text("新增的未跟踪文件将被删除，其他选中文件的未暂存修改将被丢弃。此操作无法撤销。")
          ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 5) {
              ForEach(Array(model.pendingDiscardChanges.enumerated()), id: \.offset) { _, change in
                HStack(spacing: 10) {
                  Text(URL(fileURLWithPath: change.path).lastPathComponent)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                  Text(change.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
              }
            }
            .padding(.vertical, 3)
          }
          .frame(width: 420, height: min(180, max(54, CGFloat(model.pendingDiscardChanges.count) * 22)))
          .scrollIndicators(.visible)
        } else if let change = model.pendingDiscardChange {
          VStack(alignment: .leading, spacing: 5) {
            Text(URL(fileURLWithPath: change.path).lastPathComponent)
              .font(.system(size: 12, weight: .semibold))
            ScrollView(.horizontal) {
              Text(change.path)
                .font(.system(size: 11, design: .monospaced))
                .fixedSize(horizontal: true, vertical: false)
            }
            .scrollIndicators(.visible)
          }
          .frame(width: 420, alignment: .leading)
        } else {
          Text(model.pendingDeleteBranch ?? "此操作无法撤销。")
        }
      }
    }
    .sheet(isPresented: $model.showConflictResolver) {
      conflictResolverSheet
    }
    .sheet(isPresented: $model.showStashPanel) {
      WorkspaceSheet(width: 1000, height: 660) { stashSheet }
    }
    .sheet(isPresented: $model.showRebasePanel) {
      rebaseSheet
    }
    .sheet(isPresented: $model.showCreateBranch) {
      VStack(alignment: .leading, spacing: 14) {
        Text("新建分支").font(.title3.weight(.semibold))
        Text("将在提交 \(model.createBranchCommit.map { String($0.prefix(8)) } ?? "HEAD") 创建新分支，并立即切换。")
          .font(.callout).foregroundStyle(.secondary)
        TextField("分支名称", text: $model.newBranchName)
          .textFieldStyle(.roundedBorder)
        HStack {
          Spacer()
          Button("取消") { model.newBranchName = ""; model.showCreateBranch = false }
            .keyboardShortcut(.cancelAction)
          Button("创建并切换") {
            let name = model.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            let commit = model.createBranchCommit
            model.showCreateBranch = false
            run("创建分支") {
              try await GitManager.createBranch(directory: directory, executable: gitExecutable, branch: name, commit: commit)
              model.newBranchName = ""
            }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(model.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(20)
      .frame(width: 380)
    }
  }

  private var header: some View {
    ViewThatFits(in: .horizontal) {
      ZStack {
        HStack {
          gitHeaderIdentity.frame(maxWidth: 250, alignment: .leading)
          Spacer(minLength: 0)
        }
        HStack(spacing: 0) {
          Color.clear.frame(width: 260, height: 1)
          Spacer(minLength: 0)
          gitToolbar
          Spacer(minLength: 0)
          Color.clear.frame(width: 260, height: 1)
        }
      }
      gitToolbar.frame(maxWidth: .infinity)
      ScrollView(.horizontal, showsIndicators: false) { gitToolbar }
    }
    .padding(.horizontal, WorkspaceDesign.page)
    .padding(.vertical, WorkspaceDesign.row)
    .background(.bar)
  }

  private var gitHeaderIdentity: some View {
    HStack(spacing: 8) {
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .frame(width: 38, height: 38)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
      VStack(alignment: .leading, spacing: 3) {
        Text(repository.displayName).font(.headline).lineLimit(1)
        Text(directory.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
    }
    .help(directory.path)
  }

  private func gitToolbarLabel(_ title: String, symbol: String, loading: Bool = false) -> some View {
    VStack(spacing: 3) {
      Group {
        if loading { ProgressView().controlSize(.small).tint(.white) }
        else { Image(systemName: symbol).font(.system(size: 16, weight: .medium)) }
      }.frame(width: 22, height: 20)
      Text(title).font(.caption2).lineLimit(1)
    }
    .frame(width: 48, height: 40)
    .contentShape(Rectangle())
  }

  private func gitToolbarButton(_ title: String, symbol: String, help: String, disabled: Bool, operation: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      gitToolbarLabel(title, symbol: symbol, loading: operation != nil && model.toolbarLoadingOperation == operation)
    }
    .buttonStyle(.plain)
    .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 10))
    .disabled(disabled)
    .workspaceTooltip(help)
    .accessibilityLabel(help)
  }

  private var gitToolbar: some View {
    HStack(spacing: 3) {
      gitToolbarButton("获取", symbol: "arrow.down.to.line", help: "获取远程更新", disabled: model.isBusy, operation: "Fetch") {
        run("Fetch") { try await GitManager.fetch(directory: directory, executable: gitExecutable) }
      }
      gitToolbarButton("拉取", symbol: "arrow.down.circle", help: "拉取远程更新", disabled: model.isBusy || model.rebaseInProgress || model.cherryPickInProgress, operation: "Pull") {
        run("Pull") { try await GitManager.pull(directory: directory, executable: gitExecutable) }
      }
      gitToolbarButton("推送", symbol: "arrow.up.to.line", help: "推送提交", disabled: model.isBusy || model.rebaseInProgress || model.cherryPickInProgress, operation: "Push") {
        run("Push") { try await GitManager.push(directory: directory, executable: gitExecutable) }
      }
      gitToolbarButton("刷新", symbol: "arrow.clockwise", help: "刷新 Git 状态", disabled: model.isBusy) {
        refresh(forceFull: true)
      }
      gitToolbarButton("储藏", symbol: "archivebox", help: "保存储藏", disabled: model.isBusy || model.rebaseInProgress || model.cherryPickInProgress) {
        saveStash()
      }
      gitToolbarButton("管理", symbol: "tray.full", help: "管理储藏", disabled: model.isBusy || model.rebaseInProgress || model.cherryPickInProgress) {
        // Entering the management view must reset the composer state left by
        // the quick-save entry point.
        model.stashBrowser.showComposer = false
        loadStashes()
        model.showStashPanel = true
      }
      gitToolbarButton("变基", symbol: "arrow.trianglehead.branch", help: "变基", disabled: model.isBusy || model.cherryPickInProgress) {
        model.rebaseTarget = model.snapshot?.branches.first(where: { $0 != model.snapshot?.branch })
          ?? model.snapshot?.remoteBranches.first ?? ""
        model.showRebasePanel = true
      }
      if model.rebaseInProgress {
        Menu {
          Button("继续变基") {
            run("继续 Rebase") { try await GitManager.rebaseContinue(directory: directory, executable: gitExecutable) }
          }
          Button("跳过当前提交") {
            run("跳过 Rebase 提交") { try await GitManager.rebaseSkip(directory: directory, executable: gitExecutable) }
          }
          Button("终止变基", role: .destructive) {
            run("终止 Rebase") { try await GitManager.rebaseAbort(directory: directory, executable: gitExecutable) }
          }
        } label: { gitToolbarLabel("变基", symbol: "exclamationmark.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 10))
        .disabled(model.isBusy)
      }
      if model.cherryPickInProgress {
        Menu {
          Button("继续遴选") {
            run("继续 Cherry-pick") { try await GitManager.cherryPickContinue(directory: directory, executable: gitExecutable) }
          }
          Button("终止遴选", role: .destructive) {
            run("终止 Cherry-pick") {
              try await GitManager.cherryPickAbort(directory: directory, executable: gitExecutable)
              model.selectionRevision += 1
              model.diffRequestID += 1
              model.selectedPath = nil
              model.selectedDiscardPaths.removeAll()
              model.discardSelectionAnchor = nil
              model.selectedDiffRowIDs.removeAll()
              model.diff = ""
              model.workingDiff = GitDiffPresentation()
              model.isLoadingDiff = false
              model.cherryPickInProgress = false
              model.showingWorkingCopy = true
            }
          }
        } label: { gitToolbarLabel("遴选", symbol: "exclamationmark.circle") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .workspaceTabHover(selected: false, in: RoundedRectangle(cornerRadius: 10))
        .disabled(model.isBusy)
      }
    }
    .padding(3)
    .background(Color.primary.opacity(0.025), in: Capsule())
    .clipShape(Capsule())
    .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1).allowsHitTesting(false) }
    .fixedSize(horizontal: true, vertical: false)
  }


  /// SourceTree-style working copy: changed files on the left, selected file model.diff on the right.
  private func fileStatusWorkspace(_ value: GitRepositorySnapshot) -> some View {
    Group {
      if model.selectedPath != nil {
        diffPanel
      } else {
        ContentUnavailableView(
          value.isClean ? "工作区干净" : "选择一个文件查看差异",
          systemImage: value.isClean ? "checkmark.circle" : "doc.text.magnifyingglass",
          description: Text(value.isClean
            ? "当前没有待提交的文件更改。"
            : "从中间的已暂存文件或未暂存文件列表中选择文件。")
        )
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity,
           minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
  }

  /// SourceTree-style working-copy file navigator: staged and unstaged changes
  /// are independent, vertically balanced lists in the middle column.
  private func workingCopyFileList(_ value: GitRepositorySnapshot) -> some View {
    VStack(spacing: 0) {
      changeSection("已暂存文件", changes: value.staged, staged: true)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { clearUnstagedSelection(); clearAllDiffSelections() })
      Divider()
      changeSection("未暂存文件", changes: value.unstaged, staged: false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)

    }
    .background(Color(nsColor: .controlBackgroundColor).opacity(0.42))
  }

  private func commitHistoryWorkspace(_ value: GitRepositorySnapshot) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(.secondary)
        TextField("搜索提交说明、作者或 SHA", text: $model.historySearchText)
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .focused($historySearchFocused)
          .font(.body)
        if !model.historySearchText.isEmpty {
          Button { model.historySearchText = "" } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }.buttonStyle(.plain)
        }
        Divider().frame(height: 22)
        Menu {
          Button {
            model.showingWorkingCopy = false
            loadHistory(ref: nil)
          } label: {
            if model.historyShowsAllBranches {
              Label("所有分支", systemImage: "checkmark")
            } else {
              Text("所有分支")
            }
          }
          Divider()
          Button {
            model.showingWorkingCopy = false
            loadHistory(ref: "refs/heads/\(value.branch)")
          } label: {
            if !model.historyShowsAllBranches,
               model.historySelectedRef == "refs/heads/\(value.branch)" {
              Label("当前分支（\(value.branch)）", systemImage: "checkmark")
            } else {
              Text("当前分支（\(value.branch)）")
            }
          }
        } label: {
          Label(historyScopeTitle, systemImage: "point.3.connected.trianglepath.dotted")
            .font(.caption)
        }
        .menuStyle(.borderlessButton)
        Divider().frame(height: 22)
        Toggle("远程分支", isOn: $model.historyShowRemoteBranches)
          .toggleStyle(.checkbox).font(.caption)
          .onChange(of: model.historyShowRemoteBranches) { _, _ in
            loadHistory(ref: model.historySelectedRef)
          }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
      .overlay {
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(historySearchFocused ? Color.accentColor : Color.primary.opacity(inputContrast == .increased ? 0.48 : 0.18), lineWidth: 1)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 9)

      HStack(spacing: 8) {
        Text("图形").frame(width: commitGraphColumnWidth, alignment: .leading)
        Text("提交说明").frame(maxWidth: .infinity, alignment: .leading)
        Text("Commit").frame(width: 78, alignment: .leading)
        Text("作者").frame(width: 110, alignment: .leading)
        Text("日期 / 时间 (+08:00)").frame(width: 158, alignment: .leading)
      }
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 8)
      .padding(.horizontal, 8).padding(.vertical, 6)
      Divider()

      NativeHistoryDetailSplit(
        detailHeight: commitDetailHeight,
        onResize: { commitDetailHeight = $0 },
        top: ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 0) {
            ForEach(Array(model.filteredCommitGraphRows.enumerated()), id: \.element.commit.hash) { index, row in
              commitGraphItem(
                row,
                previousRow: index > 0 ? model.filteredCommitGraphRows[index - 1] : nil,
                isFirstRow: index == 0,
                isLastRow: index == model.filteredCommitGraphRows.count - 1 && !model.historyCanLoadMore
              )
                .id(row.commit.hash)
                .onAppear {
                  guard model.historySearchText.isEmpty,
                        index >= max(0, model.filteredCommitGraphRows.count - 25) else { return }
                  loadMoreHistoryIfNeeded()
                }
            }
            if model.isLoadingMoreHistory {
              HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载更早的提交…").font(.caption).foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity).padding(12)
            } else if model.historyCanLoadMore && model.historySearchText.isEmpty {
              Color.clear.frame(height: 1).onAppear { loadMoreHistoryIfNeeded() }
            } else if model.historyHasLoaded && !model.historyCanLoadMore {
              Text("已加载全部提交记录")
                .font(.caption2).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity).padding(10)
            }
          }
            .padding(.horizontal, 8)
              .onChange(of: model.pendingHistoryScrollHash, initial: true) { _, hash in
                guard let hash else { return }
                // LazyVStack may not have laid out the destination row yet.
                // Defer scrolling until the updated graph has completed a
                // layout pass, then retry once to make navigation reliable.
                Task { @MainActor in
                  await Task.yield()
                  guard model.selectedCommitHash == hash,
                        model.filteredCommitGraphRows.contains(where: { $0.commit.hash == hash }) else { return }
                  // Match SourceTree: only reveal the target if it is
                  // outside the viewport; do not force it to the center.
                  withAnimation(.easeInOut(duration: 0.18)) {
                    proxy.scrollTo(hash, anchor: nil)
                  }
                  if model.pendingHistoryScrollHash == hash {
                    model.pendingHistoryScrollHash = nil
                  }
                }
              }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { clearAllDiffSelections() }),
        bottom: Group {
          if selectedChange != nil {
            diffPanel
          } else {
            selectedCommitDetail
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear {
      // Initialize the scope only once. Returning from the working-copy view or
      // refreshing history must not silently reset a manually selected branch.
      if !model.historyScopeInitialized {
        loadHistory(ref: nil)
      }
    }
  }

  private func referenceSidebar(_ value: GitRepositorySnapshot) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      referenceSidebarHeader(value)
      ScrollView {
        referenceSidebarSections(value)
      }
    }
    .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
  }

  private func referenceSidebarHeader(_ value: GitRepositorySnapshot) -> some View {
    HStack {
      Label("仓库", systemImage: "externaldrive")
        .font(.headline)
      Spacer()
      Text("\(value.changeCount) 变更")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .padding(WorkspaceDesign.row)
  }

  private func referenceSidebarSections(_ value: GitRepositorySnapshot) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      workingCopyReferenceSection(value)
      localBranchReferenceSection(value)
      remoteBranchReferenceSections
      tagReferenceSection(value)
    }
    .padding(.horizontal, 8)
    .padding(.bottom, WorkspaceDesign.page)
  }

  private func workingCopyReferenceSection(_ value: GitRepositorySnapshot) -> some View {
    referenceSection("工作副本", symbol: "tray.full") {
      referenceItem(
        "文件状态",
        symbol: "doc.text.magnifyingglass",
        detail: value.changeCount == 0 ? nil : "\(value.changeCount)",
        selected: model.showingWorkingCopy
      ) {
        model.showingWorkingCopy = true
      }
      .padding(.leading, 22)
    }
  }

  private func localBranchReferenceSection(_ value: GitRepositorySnapshot) -> some View {
    referenceSection("本地分支", symbol: "arrow.triangle.branch") {
      ForEach(model.branchTree(remote: false), id: \.id) { node in
        referenceTreeNode(node, depth: 1) { branch in
          AnyView(localBranchReferenceItem(branch, snapshot: value))
        }
      }
    }
  }

  private func referenceTreeNode(
    _ node: GitReferenceTreeNode,
    depth: Int,
    displaysRemoteNames: Bool = false,
    leaf: @escaping (String) -> AnyView
  ) -> AnyView {
    if node.children.isEmpty {
      return AnyView(
        leaf(node.fullPath)
          .padding(.leading, CGFloat(depth) * 22)
          .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
          .contentShape(Rectangle())
      )
    }

    let expanded = model.expandedReferenceFolders.contains(node.fullPath)
    return AnyView(
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 0) {
          Button {
            if expanded {
              model.expandedReferenceFolders.remove(node.fullPath)
            } else {
              model.expandedReferenceFolders.insert(node.fullPath)
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
                .frame(width: 10)
              Image(systemName: displaysRemoteNames && depth == 0 ? "cloud" : (expanded ? "folder.fill" : "folder"))
                .foregroundStyle(.secondary)
                .frame(width: 15)
              Text(displaysRemoteNames && node.name == "origin" ? "远端分支" : node.name)
                .font(.system(.caption, weight: .medium))
              Spacer(minLength: 0)
              Text("\(node.children.count)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(depth) * 22)

        if expanded {
          ForEach(node.children) { child in
            referenceTreeNode(child, depth: depth + 1, displaysRemoteNames: displaysRemoteNames, leaf: leaf)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    )
  }

  private func localBranchReferenceItem(_ branch: String, snapshot value: GitRepositorySnapshot) -> some View {
    referenceItem(
      branch,
      symbol: branch == value.branch ? "checkmark.circle.fill" : "arrow.branch",
      detail: value.branchTracking[branch]?.sidebarLabel ?? (branch == value.branch ? "当前" : nil),
      selected: !model.showingWorkingCopy && (model.navigatedReference == "refs/heads/\(branch)" || (model.navigatedReference == nil && model.historySelectedRef == nil && branch == value.branch)),
      selectedColor: branch == value.branch ? branchGraphColor(branch) : .accentColor,
      action: {
        model.showingWorkingCopy = false
        let ref = "refs/heads/\(branch)"
        model.navigatedReference = ref
        model.pendingRemoteBranchNavigation = nil
        model.loadingRemoteBranchNavigation = nil
        if let row = model.filteredCommitGraphRows.first(where: { $0.commit.decorations.contains { $0 == branch || $0 == "HEAD -> \(branch)" } }) {
          model.pendingLocalBranchNavigation = nil
          selectAndNavigateToCommit(row.commit.hash)
        } else {
          model.pendingLocalBranchNavigation = branch
          loadHistory(ref: model.historySelectedRef, preservingExisting: true)
        }
      },
      doubleClick: {
        run("切换分支 \(branch)") {
          try await GitManager.checkout(directory: directory, executable: gitExecutable, branch: branch)
          model.showingWorkingCopy = false
          model.navigatedReference = "refs/heads/\(branch)"
          model.pendingRemoteBranchNavigation = nil
          model.loadingRemoteBranchNavigation = nil
          model.pendingLocalBranchNavigation = branch
        }
      }
    )
    .contextMenu {
      Button("切换到此分支", systemImage: "arrow.triangle.branch") {
        run("切换分支") {
          try await GitManager.checkout(directory: directory, executable: gitExecutable, branch: branch)
          model.showingWorkingCopy = false
          model.navigatedReference = "refs/heads/\(branch)"
          model.pendingRemoteBranchNavigation = nil
          model.loadingRemoteBranchNavigation = nil
          model.pendingLocalBranchNavigation = branch
        }
      }
      .disabled(model.isBusy || branch == value.branch || model.rebaseInProgress || model.cherryPickInProgress)
      Button("合并到当前分支", systemImage: "arrow.triangle.merge") {
        run("合并分支 \(branch)") {
          try await GitManager.merge(directory: directory, executable: gitExecutable, branch: branch)
        }
      }
      .disabled(model.isBusy || branch == value.branch || model.rebaseInProgress || model.cherryPickInProgress)
      Divider()
      Button("复制分支名称", systemImage: "doc.on.doc") { copyToPasteboard(branch) }
      if branch != value.branch {
        Divider()
        Button("删除本地分支…", systemImage: "trash", role: .destructive) {
          model.pendingDeleteBranch = branch
        }
        .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      }
    }
  }

  private var remoteBranchReferenceSections: some View {
    ForEach(model.branchTree(remote: true), id: \.id) { remoteNode in
      referenceTreeNode(remoteNode, depth: 0, displaysRemoteNames: true) { branch in
        let remote = String(branch.split(separator: "/", maxSplits: 1).first ?? Substring(branch))
        return AnyView(remoteBranchReferenceItem(branch, remote: remote))
      }
    }
  }

  private func remoteBranchReferenceItem(_ branch: String, remote: String) -> some View {
    referenceItem(
      branch.replacingOccurrences(of: "\(remote)/", with: ""),
      symbol: "arrow.branch",
      detail: nil,
      selected: !model.showingWorkingCopy && model.navigatedReference == "refs/remotes/\(branch)",
      isLoading: model.loadingRemoteBranchNavigation == branch,
      action: {
        model.showingWorkingCopy = false
        let ref = "refs/remotes/\(branch)"
        model.pendingLocalBranchNavigation = nil
        model.navigatedReference = ref
        if let row = model.filteredCommitGraphRows.first(where: { $0.commit.decorations.contains { $0 == branch || $0.contains(branch) } }) {
          selectAndNavigateToCommit(row.commit.hash)
        } else {
          model.loadingRemoteBranchNavigation = branch
          model.pendingRemoteBranchNavigation = branch
          // Keep the current all-branches graph visible while refreshing its
          // data and resolving this remote ref's tip commit.
          loadHistory(ref: nil, preservingExisting: true)
        }
      },
      doubleClick: {
        run("检出远程分支 \(branch)") {
          try await GitManager.checkoutRemoteBranch(
            directory: directory, executable: gitExecutable, remoteBranch: branch
          )
        }
      }
    )
    .contextMenu {
      Button("检出远程分支", systemImage: "arrow.down.to.branch") {
        run("检出远程分支") {
          try await GitManager.checkoutRemoteBranch(
            directory: directory, executable: gitExecutable, remoteBranch: branch
          )
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button("合并到当前分支", systemImage: "arrow.triangle.merge") {
        run("合并分支 \(branch)") {
          try await GitManager.merge(directory: directory, executable: gitExecutable, branch: branch)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Divider()
      Button("复制远程分支名称", systemImage: "doc.on.doc") { copyToPasteboard(branch) }
    }
  }

  private func tagReferenceSection(_ value: GitRepositorySnapshot) -> some View {
    referenceSection("标签", symbol: "tag") {
      if value.tags.isEmpty {
        Text("暂无标签")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .padding(.leading, 26)
      } else {
        ForEach(value.tags, id: \.self) { tag in
          tagReferenceItem(tag)
        }
      }
    }
  }

  private func tagReferenceItem(_ tag: String) -> some View {
    referenceItem(
      tag,
      symbol: "tag",
      detail: nil,
      selected: !model.showingWorkingCopy && model.navigatedReference == "refs/tags/\(tag)",
      action: {
        model.showingWorkingCopy = false
        model.navigatedReference = "refs/tags/\(tag)"
        loadHistory(ref: "refs/tags/\(tag)")
      }
    )
    .contextMenu {
      Button("检出此标签（分离 HEAD）", systemImage: "tag") {
        run("检出标签") {
          try await GitManager.checkoutTag(directory: directory, executable: gitExecutable, tag: tag)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button("复制标签名称", systemImage: "doc.on.doc") { copyToPasteboard(tag) }
    }
  }

  private func referenceSection<Content: View>(
    _ title: String, symbol: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Button {
        if title == "工作副本" {
          model.showingWorkingCopy = true
          model.selectedCommitHashes.removeAll()
          model.commitSelectionAnchorHash = nil
        }
        if model.collapsedReferenceSections.contains(title) {
          model.collapsedReferenceSections.remove(title)
        } else {
          model.collapsedReferenceSections.insert(title)
        }
      } label: {
        HStack(spacing: 7) {
          Image(systemName: model.collapsedReferenceSections.contains(title) ? "chevron.right" : "chevron.down")
            .font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).frame(width: 10)
          Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.secondary)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
      }
      .buttonStyle(GitReferenceHoverStyle(radius: 5))
      if !model.collapsedReferenceSections.contains(title) { content() }
    }
  }

  private func referenceItem(
    _ title: String, symbol: String, detail: String?, selected: Bool,
    selectedColor: Color = .accentColor,
    isLoading: Bool = false,
    action: @escaping () -> Void, doubleClick: (() -> Void)? = nil
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 7) {
        if isLoading {
          ProgressView().controlSize(.small).tint(.white)
            .frame(width: 20, height: 20)
            .accessibilityLabel("正在加载")
        } else {
          Image(systemName: symbol).frame(width: 20, height: 20)
        }
        Text(title).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 2)
        if isLoading {
          Text("加载中…").font(.caption2.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .fixedSize()
        } else if let detail {
          Text(detail)
            .font(.caption2.weight(.medium))
            .foregroundStyle(selected ? selectedColor : Color.primary.opacity(0.85))
        }
      }
      .font(.system(.caption, weight: selected ? .semibold : .regular))
      .padding(.horizontal, 7)
      .padding(.vertical, 6)
      .foregroundStyle(selected ? selectedColor : Color.primary)
      .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
       .background(isLoading ? Color.accentColor.opacity(0.12) : (selected ? selectedColor.opacity(0.14) : .clear),
                  in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(GitReferenceHoverStyle(radius: 6))
    .onTapGesture(count: 2) { doubleClick?() }
  }

  private struct GitReferenceHoverStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
      HoverSurface(configuration: configuration, radius: radius)
    }

    private struct HoverSurface: View {
      let configuration: ButtonStyle.Configuration
      let radius: CGFloat
      @Environment(\.isEnabled) private var enabled
      @State private var hovered = false

      var body: some View {
        configuration.label
          .overlay {
            RoundedRectangle(cornerRadius: radius)
              .fill(Color.primary.opacity(enabled ? (configuration.isPressed ? 0.10 : hovered ? 0.055 : 0) : 0))
              .allowsHitTesting(false)
          }
          .onHover { inside in
            if hovered != inside { hovered = inside }
          }
          .onDisappear { hovered = false }
      }
    }
  }

  private func commitGraphItem(
    _ row: GitCommitGraphRow,
    previousRow: GitCommitGraphRow?,
    isFirstRow: Bool = false,
    isLastRow: Bool = false
  ) -> some View {
    let commit = row.commit
    return Button {
      selectCommit(row)
    } label: {
      HStack(spacing: 8) {
        commitGraph(row, previousRow: previousRow, isFirstRow: isFirstRow, isLastRow: isLastRow)
          .frame(width: commitGraphColumnWidth, height: 40, alignment: .leading)
        HStack(spacing: 6) {
          Text(commit.message)
            .font(.system(.callout, weight: model.selectedCommitHash == commit.hash ? .semibold : .regular))
            .lineLimit(1)
          if commit.isMerge {
            Text("MERGE")
              .font(.system(size: 8, weight: .bold))
              .padding(.horizontal, 4).padding(.vertical, 2)
              .background(Color.purple.opacity(0.12), in: Capsule())
              .foregroundStyle(.purple)
          }
          ForEach(visibleDecorations(for: commit), id: \.self) { decoration in
            let decorationColor: Color = decoration.contains("HEAD")
              ? .green
              : (decoration.hasPrefix("tag:") ? .orange : graphColor(row.laneColor))
            HStack(spacing: 4) {
              Image(systemName: decoration.hasPrefix("tag:") ? "tag" : "arrow.triangle.branch")
                .font(.system(size: 8, weight: .semibold))
              Text(decoration)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
              if let tracking = trackingDescription(for: decoration) {
                Text(tracking)
                  .font(.system(size: 9, weight: .medium))
                  .foregroundStyle(decorationColor.opacity(0.82))
                  .lineLimit(1)
              }
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(decorationColor.opacity(0.14), in: Capsule())
            .foregroundStyle(decorationColor)
            .fixedSize(horizontal: true, vertical: false)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Text(commit.shortHash)
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.secondary)
          .frame(width: 78, alignment: .leading)
        Text(commit.author)
          .font(.caption2).foregroundStyle(.secondary)
          .lineLimit(1).frame(width: 110, alignment: .leading)
        Text(formattedCommitDate(commit.date))
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.secondary).lineLimit(1)
          .frame(width: 158, alignment: .leading)
      }
      .padding(.horizontal, 8)
      .frame(height: 40)
      .background((model.selectedCommitHash == commit.hash || model.selectedCommitHashes.contains(commit.hash))
                    ? Color.accentColor.opacity(0.16) : .clear,
                  in: RoundedRectangle(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(GitReferenceHoverStyle(radius: 6))
    .contextMenu {
      Button("检出此提交（分离 HEAD）", systemImage: "arrow.down.to.line") {
        run("检出提交 \\(commit.shortHash)") {
          try await GitManager.checkoutCommit(directory: directory, executable: gitExecutable, commit: commit.hash)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button("合并到当前分支", systemImage: "arrow.triangle.merge") {
        run("合并提交 \\(commit.shortHash)") {
          try await GitManager.mergeCommit(directory: directory, executable: gitExecutable, commit: commit.hash)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button("变基到此提交…", systemImage: "arrow.trianglehead.branch") {
        guard confirmGitAction("将当前分支变基到提交 \\(commit.shortHash)。此操作会重写当前分支后续提交历史。") else { return }
        run("变基到提交 \\(commit.shortHash)") {
          try await GitManager.rebaseCommit(directory: directory, executable: gitExecutable, commit: commit.hash)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Divider()
      Button("在此提交创建分支…", systemImage: "arrow.triangle.branch") {
        model.createBranchCommit = commit.hash
        model.newBranchName = ""
        model.showCreateBranch = true
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button("在此提交创建标签…", systemImage: "tag") {
        guard let name = promptForGitName(title: "创建标签", message: "输入标签名称") else { return }
        run("创建标签 \\(name)") {
          try await GitManager.createTag(directory: directory, executable: gitExecutable, name: name, commit: commit.hash)
        }
      }
      .disabled(model.isBusy)
      Button("在此提交创建书签…", systemImage: "bookmark") {
        guard let name = promptForGitName(title: "创建书签", message: "输入本地分支名称") else { return }
        run("创建书签 \\(name)") {
          try await GitManager.createBookmark(directory: directory, executable: gitExecutable, name: name, commit: commit.hash)
        }
      }
      .disabled(model.isBusy)
      Button("回滚此提交（Revert）…", systemImage: "arrow.uturn.backward", role: .destructive) {
        guard !commit.isMerge else {
          model.errorMessage = "合并提交暂不支持直接回滚，请先选择主线父提交策略。"
          return
        }
        guard confirmGitAction("将创建一个新提交，反向撤销 \\(commit.shortHash) 的更改，不会删除原提交。") else { return }
        run("回滚提交 \\(commit.shortHash)") {
          try await GitManager.revertCommit(directory: directory, executable: gitExecutable, commit: commit.hash)
        }
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Button(model.selectedCommitHashes.count > 1
             ? "为所选 \\(model.selectedCommitHashes.count) 个提交创建补丁…"
             : "创建补丁…", systemImage: "doc.badge.plus") {
        exportCommitPatches(for: commit)
      }
      .disabled(model.isBusy)
      Divider()
      Button(model.selectedCommitHashes.contains(commit.hash) && model.selectedCommitHashes.count > 1
             ? "遴选所选 \\(model.selectedCommitHashes.count) 个提交…"
             : "遴选此提交…", systemImage: "arrow.turn.down.right") {
        presentCherryPickDialog(for: commit)
      }
      .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
      Divider()
      Button("复制 Commit SHA", systemImage: "doc.on.doc") { copyToPasteboard(commit.hash) }
      Button("复制提交说明", systemImage: "text.quote") { copyToPasteboard(commit.message) }
      if let parent = commit.parents.first {
        Button("复制父提交 SHA", systemImage: "doc.on.doc") { copyToPasteboard(parent) }
      }
    }
    .disabled(model.isBusy)
  }

  private func presentCherryPickDialog(for contextCommit: GitCommit) {
    let commits: [GitCommit] = model.selectedCommitHashes.contains(contextCommit.hash)
      ? model.historyCommits.filter { model.selectedCommitHashes.contains($0.hash) }.reversed().map { $0 }
      : [contextCommit]
    guard !commits.isEmpty else { return }

    let preview = commits.prefix(10).map { "• \($0.shortHash)  \($0.message)" }.joined(separator: "\n")
    let remainder = commits.count > 10 ? "\n…以及另外 \(commits.count - 10) 个提交" : ""
    let autoCommitOption = NSButton(checkboxWithTitle: "遴选成功后自动创建提交", target: nil, action: nil)
    autoCommitOption.state = .on
    let includeCommitIDOption = NSButton(checkboxWithTitle: "自动提交时，在提交说明中附加原始 Commit SHA", target: nil, action: nil)
    includeCommitIDOption.state = .off

    let accessory = NSStackView()
    accessory.orientation = .vertical
    accessory.alignment = .leading
    accessory.spacing = 9
    accessory.translatesAutoresizingMaskIntoConstraints = false
    accessory.addArrangedSubview(autoCommitOption)
    accessory.addArrangedSubview(includeCommitIDOption)

    var parentSelectors: [(commit: GitCommit, popup: NSPopUpButton)] = []
    for mergeCommit in commits where mergeCommit.isMerge {
      let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 26), pullsDown: false)
      for (index, parent) in mergeCommit.parents.enumerated() {
        popup.addItem(withTitle: "父提交 \(index + 1) · \(String(parent.prefix(8)))")
      }
      popup.selectItem(at: 0)
      let row = NSStackView(views: [
        NSTextField(labelWithString: "\(mergeCommit.shortHash) 主线父提交"),
        popup
      ])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8
      accessory.addArrangedSubview(row)
      parentSelectors.append((mergeCommit, popup))
    }

    let accessoryHeight = 58 + CGFloat(parentSelectors.count) * 36
    accessory.frame = NSRect(x: 0, y: 0, width: 450, height: accessoryHeight)
    accessory.widthAnchor.constraint(equalToConstant: 450).isActive = true

    let alert = NSAlert()
    alert.messageText = "遴选提交"
    alert.informativeText = "将按从旧到新的顺序，把以下 \(commits.count) 个提交应用到当前分支。\n\n\(preview)\(remainder)"
    alert.accessoryView = accessory
    alert.addButton(withTitle: "遴选")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    let mainlineParents = Dictionary(uniqueKeysWithValues: parentSelectors.map {
      ($0.commit.hash, $0.popup.indexOfSelectedItem + 1)
    })
    let hashes = commits.map(\.hash)
    let autoCommit = autoCommitOption.state == .on
    let includeCommitIDs = autoCommit && includeCommitIDOption.state == .on
    let title = autoCommit ? "遴选 \(commits.count) 个提交" : "遴选 \(commits.count) 个提交（保留在暂存区）"
    run(title) {
      try await GitManager.cherryPickSelection(
        directory: directory,
        executable: gitExecutable,
        commits: hashes,
        mainlineParents: mainlineParents,
        autoCommit: autoCommit,
        includeCommitIDs: includeCommitIDs
      )
    }
  }

  private func selectCommit(_ row: GitCommitGraphRow) {
    let commit = row.commit
    let modifiers = NSEvent.modifierFlags
    let visibleHashes = model.filteredCommitGraphRows.map(\.commit.hash)
    if modifiers.contains(.shift),
       let anchor = model.commitSelectionAnchorHash,
       let anchorIndex = visibleHashes.firstIndex(of: anchor),
       let targetIndex = visibleHashes.firstIndex(of: commit.hash) {
      let lower = min(anchorIndex, targetIndex)
      let upper = max(anchorIndex, targetIndex)
      model.selectedCommitHashes = Set(visibleHashes[lower...upper])
    } else if modifiers.contains(.command) {
      if model.selectedCommitHashes.contains(commit.hash) {
        model.selectedCommitHashes.remove(commit.hash)
      } else {
        model.selectedCommitHashes.insert(commit.hash)
      }
      model.commitSelectionAnchorHash = commit.hash
    } else {
      model.selectedCommitHashes = [commit.hash]
      model.commitSelectionAnchorHash = commit.hash
    }
    model.selectionRevision += 1
    model.selectedPath = nil
    model.diff = ""
    model.workingDiff = GitDiffPresentation()
    model.isLoadingDiff = false
    model.selectedCommitHash = commit.hash
    loadSelectedCommitDiff()
  }

  private func exportCommitPatches(for contextCommit: GitCommit) {
    let commits: [GitCommit] = model.selectedCommitHashes.contains(contextCommit.hash)
      ? model.historyCommits.filter { model.selectedCommitHashes.contains($0.hash) }.reversed().map { $0 }
      : [contextCommit]
    guard !commits.isEmpty else { return }

    let preview = commits.prefix(8).map { "• \($0.shortHash)  \($0.message)" }.joined(separator: "\n")
    let remainder = commits.count > 8 ? "\n…以及另外 \(commits.count - 8) 个提交" : ""
    let separateOption = NSButton(checkboxWithTitle: "每个提交单独生成补丁（按顺序编号）", target: nil, action: nil)
    separateOption.state = .off

    let alert = NSAlert()
    alert.messageText = "创建补丁"
    alert.informativeText = "已选择 \(commits.count) 个提交。\n\n\(preview)\(remainder)\n\n选择生成方式："
    alert.accessoryView = separateOption
    alert.addButton(withTitle: "继续")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }

    if separateOption.state == .on {
      let panel = NSOpenPanel()
      panel.title = "选择补丁保存文件夹"
      panel.prompt = "保存补丁"
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let folder = panel.url else { return }
      run("生成 \(commits.count) 个独立补丁") {
        for (index, commit) in commits.enumerated() {
          let patch = try await GitManager.commitPatches(
            directory: directory, executable: gitExecutable, commits: [commit.hash]
          )
          let filename = String(format: "patch%04d-%@.patch", index + 1, commit.shortHash)
          let destination = folder.appendingPathComponent(filename)
          try Data(patch.utf8).write(to: destination, options: .atomic)
        }
      }
    } else {
      let panel = NSSavePanel()
      panel.title = "保存合并补丁"
      panel.nameFieldStringValue = commits.count == 1 ? "\(commits[0].shortHash).patch" : "selected-commits.patch"
      panel.allowedFileTypes = ["patch"]
      guard panel.runModal() == .OK, let url = panel.url else { return }
      run("生成 \(commits.count) 个提交的补丁") {
        let patch = try await GitManager.commitPatches(
          directory: directory, executable: gitExecutable, commits: commits.map(\.hash)
        )
        try Data(patch.utf8).write(to: url, options: .atomic)
      }
    }
  }

  private func confirmGitAction(_ message: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "确认 Git 操作"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "继续")
    alert.addButton(withTitle: "取消")
    return alert.runModal() == .alertFirstButtonReturn
  }

  private func promptForGitName(title: String, message: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.placeholderString = "输入名称"
    alert.accessoryView = field
    alert.addButton(withTitle: "创建")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  private func exportCommitPatch(_ commit: GitCommit) {
    let panel = NSSavePanel()
    panel.title = "导出提交补丁"
    panel.nameFieldStringValue = "\(commit.shortHash).patch"
    panel.allowedFileTypes = ["patch"]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    run("导出补丁 \\(commit.shortHash)") {
      let patch = try await GitManager.commitPatch(directory: directory, executable: gitExecutable, commit: commit.hash)
      try Data(patch.utf8).write(to: url, options: .atomic)
    }
  }

  private func commitGraph(
    _ row: GitCommitGraphRow,
    previousRow: GitCommitGraphRow?,
    isFirstRow: Bool = false,
    isLastRow: Bool = false
  ) -> some View {
    let isSelected = model.selectedCommitHash == row.commit.hash ||
      model.selectedCommitHashes.contains(row.commit.hash)
    return Canvas { context, size in
      let laneSpacing: CGFloat = 14
      let centerY = size.height / 2
      func laneX(_ lane: Int) -> CGFloat { 8 + CGFloat(lane) * laneSpacing }

      let lanesBefore = row.laneHashesBefore
      let lanesAfter = row.laneHashesAfter

      // Every lane that survives this commit is mapped by commit hash from
      // its exact top position to its exact bottom position. This keeps
      // unrelated branches continuous even while lanes are inserted or shifted.
      for (beforeIndex, laneHash) in lanesBefore.enumerated() where beforeIndex != row.lane {
        guard let afterIndex = lanesAfter.firstIndex(of: laneHash),
              beforeIndex < row.laneColorsBefore.count else { continue }

        let start = CGPoint(x: laneX(beforeIndex), y: isFirstRow ? centerY : 0)
        let end = CGPoint(x: laneX(afterIndex), y: isLastRow ? centerY : size.height)
        var path = Path()
        if beforeIndex == afterIndex {
          path.move(to: start)
          path.addLine(to: end)
        } else {
          path.move(to: start)
          path.addCurve(
            to: end,
            control1: CGPoint(x: start.x, y: centerY * 0.72),
            control2: CGPoint(x: end.x, y: centerY + (size.height - centerY) * 0.28)
          )
        }
        context.stroke(path, with: .color(graphColor(row.laneColorsBefore[beforeIndex])),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
      }

      // Draw an incoming segment only when this commit's lane was active
      // after the immediately preceding row. Newly introduced branch heads
      // must not receive a dangling cap above their node.
      let hasIncomingLane = previousRow?.laneHashesAfter.contains(row.commit.hash) == true
      if !isFirstRow && hasIncomingLane {
        var incoming = Path()
        incoming.move(to: CGPoint(x: laneX(row.lane), y: 0))
        incoming.addLine(to: CGPoint(x: laneX(row.lane), y: centerY))
        context.stroke(incoming, with: .color(graphColor(row.laneColor)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
      }

      // Each parent edge leaves the node and reaches the parent's lane at the
      // next row boundary. Merge commits therefore draw every parent edge.
      if !isLastRow {
        for (index, parentLane) in row.parentLanes.enumerated() {
          let color = index < row.parentLaneColors.count
            ? row.parentLaneColors[index] : row.laneColor
          let start = CGPoint(x: laneX(row.lane), y: centerY)
          let end = CGPoint(x: laneX(parentLane), y: size.height)
          var outgoing = Path()
          outgoing.move(to: start)
          if parentLane == row.lane {
            outgoing.addLine(to: end)
          } else {
            outgoing.addCurve(
              to: end,
              control1: CGPoint(x: start.x, y: centerY + 7),
              control2: CGPoint(x: end.x, y: size.height - 7)
            )
          }
          context.stroke(outgoing, with: .color(graphColor(color)),
                         style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
      }

      let radius: CGFloat = 4.2
      let node = CGRect(x: laneX(row.lane) - radius, y: centerY - radius,
                        width: radius * 2, height: radius * 2)
      context.fill(Path(ellipseIn: node), with: .color(graphColor(row.laneColor)))
      context.stroke(Path(ellipseIn: node.insetBy(dx: -1, dy: -1)),
                     with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1.4)
      if isSelected {
        context.stroke(Path(ellipseIn: node.insetBy(dx: -3, dy: -3)),
                       with: .color(Color.accentColor), lineWidth: 1.8)
      }
    }
    .accessibilityLabel(row.commit.isMerge ? "合并提交图形" : "提交图形")
  }

  private var commitGraphColumnWidth: CGFloat {
    // Keep the graph gutter stable while older history pages are appended.
    // This prevents the description column from shifting when laneCount grows.
    144
  }

  private func branchGraphColor(_ branch: String) -> Color {
    let matchingRow = model.filteredCommitGraphRows.first { row in
      row.commit.decorations.contains { decoration in
        decoration == branch || decoration.hasSuffix("-> \(branch)")
      }
    }
    return graphColor(matchingRow?.laneColor ?? 0)
  }

  private func graphColor(_ laneColor: Int) -> Color {
    let colors: [Color] = [.blue, .orange, .purple, .green, .pink, .cyan, .brown, .mint, .indigo]
    return colors[abs(laneColor) % colors.count]
  }

  private var selectedCommitDetail: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(selectedCommit?.message ?? "选择一条提交记录")
              .font(.callout.weight(.semibold))
              .lineLimit(1)
              .textSelection(.enabled)
            if let commit = selectedCommit {
              Button {
                copyWithFeedback(commit.message, key: "message")
              } label: {
                Image(systemName: model.copiedSHAKey == "message" ? "checkmark" : "doc.on.doc")
                  .font(.caption2)
                  .foregroundStyle(model.copiedSHAKey == "message" ? .green : .secondary)
                  .frame(width: 24, height: 24)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .help(model.copiedSHAKey == "message" ? "已复制提交说明" : "复制提交说明")
              .accessibilityLabel("复制提交说明")
            }
          }
          if let commit = selectedCommit {
            HStack(spacing: 5) {
              Text("Commit").foregroundStyle(.secondary)
              Text(commit.hash).font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled).lineLimit(1)
              Button { copyWithFeedback(commit.hash, key: "commit") } label: {
                Image(systemName: model.copiedSHAKey == "commit" ? "checkmark" : "doc.on.doc")
                  .font(.caption2).foregroundStyle(model.copiedSHAKey == "commit" ? .green : .secondary)
              }
              .buttonStyle(.plain).help("复制 Commit SHA")
            }
            ForEach(Array(commit.parents.enumerated()), id: \.offset) { index, parent in
              HStack(spacing: 5) {
                Text(index == 0 ? "父提交" : "合并父提交 \(index + 1)")
                  .foregroundStyle(.secondary)
                Text(parent).font(.system(.caption2, design: .monospaced))
                  .textSelection(.enabled).lineLimit(1)
                Button { copyWithFeedback(parent, key: "parent-\(index)") } label: {
                  Image(systemName: model.copiedSHAKey == "parent-\(index)" ? "checkmark" : "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(model.copiedSHAKey == "parent-\(index)" ? .green : .secondary)
                }
                .buttonStyle(.plain).help("复制父提交 SHA")
              }
            }
            Text("\(commit.author)  ·  \(commit.date.replacingOccurrences(of: "T", with: " "))")
              .font(.caption2).foregroundStyle(.secondary)
          }
        }
        Spacer()
        if let commit = selectedCommit {
          Button {
            run("Cherry-pick \(commit.shortHash)") {
              try await GitManager.cherryPick(directory: directory, executable: gitExecutable, commit: commit.hash)
            }
          } label: {
            Label("Cherry-pick", systemImage: "arrow.turn.down.right")
          }
          .buttonStyle(.bordered)
          .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress)
        }
      }
      .padding(.horizontal, WorkspaceDesign.page)
      .padding(.vertical, 8)
      Divider()
      if model.isLoadingCommitDiff {
        ProgressView("正在读取提交文件…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if model.selectedCommitFiles.isEmpty {
        ContentUnavailableView("该提交没有文件变更", systemImage: "doc.text")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        NativeWorkingCopySplit(
          width: model.historyFileListWidth,
          onResize: { model.historyFileListWidth = $0 },
          autosaveKey: "ProjectManager.HistoryFiles",
          leading:
          VStack(alignment: .leading, spacing: 0) {
            HStack {
              Text("变更文件").font(.caption.weight(.semibold))
              Spacer()
              Text("\(model.selectedCommitFiles.count)")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            ScrollView {
              LazyVStack(spacing: 2) {
                ForEach(model.selectedCommitFiles) { file in
                  Button {
                    loadSelectedCommitFileDiff(file.path)
                  } label: {
                    HStack(spacing: 7) {
                      Text(file.status.first.map(String.init) ?? "M")
                        .font(.system(.caption2, design: .monospaced).weight(.bold))
                        .foregroundStyle(commitFileStatusColor(file.status))
                        .frame(width: 16)
                      VStack(alignment: .leading, spacing: 2) {
                        Text(file.path)
                          .font(.system(.caption, design: .monospaced))
                          .lineLimit(1).truncationMode(.middle)
                        if let old = file.previousPath {
                          Text("来自 \(old)")
                            .font(.caption2).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.middle)
                        }
                      }
                      Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(model.selectedCommitFilePath == file.path
                                ? Color.accentColor.opacity(0.13) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(GitReferenceHoverStyle(radius: 5))
                  .contextMenu {
                    Button("回滚此文件", systemImage: "arrow.uturn.backward") { rollbackHistoricalFile(file.path) }
                      .disabled(model.isBusy)
                    Button("复制相对路径", systemImage: "doc.on.doc") { copyToPasteboard(file.path) }
                    Button("复制绝对路径", systemImage: "folder") {
                      copyToPasteboard(directory.appendingPathComponent(file.path).standardizedFileURL.path)
                    }
                    Button("在 Finder 中显示", systemImage: "folder.badge.magnifyingglass") {
                      revealInFinder(file.path)
                    }
                    .disabled(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(file.path).path))
                  }
                }
              }
              .padding(5)
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .contentShape(Rectangle())
          .simultaneousGesture(TapGesture().onEnded { clearAllDiffSelections() }),
          trailing: VStack(alignment: .leading, spacing: 0) {
            HStack {
              Text(model.selectedCommitFilePath ?? "选择文件查看差异")
                .font(.caption.weight(.medium))
                .lineLimit(1).truncationMode(.middle)
              Spacer()
              WorkspaceIconButton(symbol: "doc.on.doc", title: "复制所选内容") {
                copyDraggedDiffRows(historical: true)
              }
              .keyboardShortcut("c", modifiers: .command)
              .disabled(diffCopyAnchor == nil || diffCopyEnd == nil)
              if let file = model.selectedCommitFiles.first(where: { $0.path == model.selectedCommitFilePath }) {
                Text(file.statusLabel)
                  .font(.caption2).foregroundStyle(commitFileStatusColor(file.status))
                Button("回滚此文件") { rollbackHistoricalFile(file.path) }
                  .buttonStyle(.borderless)
                  .fixedSize()
                  .disabled(model.isBusy || model.isLoadingSelectedCommitFileDiff)
              }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            if model.isLoadingSelectedCommitFileDiff {
              ProgressView("正在读取文件差异…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !selectedCommitFileDiffRows.isEmpty {
              GeometryReader { geometry in
                ScrollView(.vertical) {
                  LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(selectedCommitFileDiffRows) { row in
                      historicalDiffLine(row)
                        .overlay {
                          if row.kind != .header && isDiffCopySelected(row.id) {
                            Rectangle().fill(Color.accentColor.opacity(0.23)).allowsHitTesting(false)
                          }
                        }
                        .background {
                          if row.kind != .header {
                            GeometryReader { proxy in
                              Color.clear.preference(key: GitDiffCopyFrames.self,
                                value: [row.id: proxy.frame(in: .named("gitHistoricalDiffCopy"))])
                            }
                          }
                        }
                    }
                  }
                  .frame(width: max(1, geometry.size.width), alignment: .leading)
                  .frame(minHeight: geometry.size.height, alignment: .topLeading)
                  .background(Color.clear.contentShape(Rectangle()).onTapGesture {
                    clearHistoricalSelection()
                    clearDiffCopySelection()
                  })
                  .coordinateSpace(name: "gitHistoricalDiffCopy")
                  .onPreferenceChange(GitDiffCopyFrames.self) { diffHitMap.frames = $0 }
                  .simultaneousGesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("gitHistoricalDiffCopy"))
                    .onChanged { value in updateDiffCopyDrag(start: value.startLocation, end: value.location, historical: true) }
                    .onEnded { _ in diffCopyDragging = false })
                  .onChange(of: model.selectedCommitFilePath) { _, _ in clearDiffCopySelection() }
                  .onChange(of: model.selectedCommitFileDiff) { _, _ in clearDiffCopySelection() }
                  .onChange(of: model.selectedCommitHash) { _, _ in clearDiffCopySelection() }
                  .onDisappear { clearDiffCopySelection(); diffHitMap.frames = [:] }
                }
              }
            } else if !model.selectedCommitFileDiff.isEmpty {
              ScrollView([.vertical, .horizontal]) {
                Text(model.selectedCommitFileDiff)
                  .font(.system(.caption, design: .monospaced))
                  .textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(WorkspaceDesign.row)
              }
            } else {
              ContentUnavailableView("选择一个变更文件", systemImage: "doc.text.magnifyingglass")
            }
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
      }
    }
  }

  private func clearHistoricalSelection() {
    model.historicalSelectedRows.removeAll()
    model.historicalAnchor = nil
  }

  private func selectHistoricalRow(_ row: GitDiffRow) {
    guard row.kind == .addition || row.kind == .deletion else { clearHistoricalSelection(); return }
    let flags = NSEvent.modifierFlags
    if flags.contains(.shift), let anchor = model.historicalAnchor {
      let range = min(anchor, row.id)...max(anchor, row.id)
      model.historicalSelectedRows = Set(selectedCommitFileDiffRows.lazy.filter {
        range.contains($0.id) && ($0.kind == .addition || $0.kind == .deletion)
      }.map(\.id))
    } else if flags.contains(.command) {
      if model.historicalSelectedRows.contains(row.id) { model.historicalSelectedRows.remove(row.id) }
      else { model.historicalSelectedRows.insert(row.id) }
      model.historicalAnchor = row.id
    } else {
      model.historicalSelectedRows = [row.id]
      model.historicalAnchor = row.id
    }
  }

  private func historicalDiffLine(_ row: GitDiffRow) -> some View {
    if row.kind == .header {
      let selected = model.historicalSelectedRows
      let presentation = model.historicalDiff
      let path = model.selectedCommitFilePath
      let hash = model.selectedCommitHash
      return AnyView(HStack {
        Text("代码块").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button(selected.isEmpty ? "回滚区块" : (selected.count == 1 ? "回滚行" : "回滚所选行")) {
          guard let path, model.selectedCommitFilePath == path, model.selectedCommitHash == hash,
                selected == model.historicalSelectedRows else { return }
          let actionRows = presentation.changes(inHunk: row.id, selection: selected)
          guard !actionRows.isEmpty else { return }
          rollbackHistoricalFile(path, rows: actionRows)
        }
        .buttonStyle(.borderless)
        .disabled(model.isBusy || (selected.isEmpty && !presentation.hasChanges(inHunk: row.id)))
      }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.secondary.opacity(0.08)))
    }
    return AnyView(diffLine(row)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(model.historicalSelectedRows.contains(row.id) ? Color.accentColor.opacity(0.28) : Color.clear)
      .contentShape(Rectangle())
      .onTapGesture {
        clearDiffCopySelection()
        selectHistoricalRow(row)
      }
      .contextMenu {
        Button("复制内容", systemImage: "doc.on.doc") {
          if isDiffCopySelected(row.id) { copyDraggedDiffRows(historical: true) }
          else { copyToPasteboard(diffCopyText(row)) }
        }
      })
  }

  private func rollbackHistoricalFile(_ path: String, rows: [GitDiffRow]? = nil) {
    guard let hash = model.selectedCommitHash, !model.isBusy else { return }
    let expected = path == model.selectedCommitFilePath ? model.selectedCommitFileDiff : nil
    let alert = NSAlert()
    alert.messageText = rows == nil ? "回滚此文件？" : "回滚指定变更？"
    alert.informativeText = "将历史提交的指定变更反向应用到当前工作区，不会自动提交。"
    alert.addButton(withTitle: "回滚")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    run("回滚历史文件变更", preserveHistory: true) {
      try await GitManager.rollbackCommitFile(directory: directory, executable: gitExecutable,
        commit: hash, path: path, rows: rows, expectedDiff: expected)
    }
  }

  private func commitFileStatusColor(_ status: String) -> Color {
    switch status.first {
    case "A": return .green
    case "D": return .red
    case "R", "C": return .blue
    default: return .orange
    }
  }

  private func selectAndNavigateToCommit(_ hash: String) {
    model.selectedCommitHash = hash
    model.selectedCommitHashes = [hash]
    model.commitSelectionAnchorHash = hash
    model.pendingHistoryScrollHash = hash
    loadSelectedCommitDiff()
  }

  private var historyScopeTitle: String {
    if model.historyShowsAllBranches { return "所有分支" }
    guard let ref = model.historySelectedRef else { return "所有分支" }
    if ref.hasPrefix("refs/heads/") { return String(ref.dropFirst("refs/heads/".count)) }
    if ref.hasPrefix("refs/remotes/") { return String(ref.dropFirst("refs/remotes/".count)) }
    if ref.hasPrefix("refs/tags/") { return String(ref.dropFirst("refs/tags/".count)) }
    return "指定引用"
  }

  private func loadHistory(ref: String?, preservingExisting: Bool = false) {
    model.historyRequestID += 1
    let requestID = model.historyRequestID
    model.historyScopeInitialized = true
    let sameScope = model.historySelectedRef == ref
    let existingOffset = preservingExisting && sameScope ? model.historyOffset : 0
    let existingSelectedHash = preservingExisting && sameScope ? model.selectedCommitHash : nil
    model.isLoadingMoreHistory = false
    model.historySelectedRef = ref
    model.historyShowsAllBranches = ref == nil
    if !preservingExisting || !sameScope {
      model.historyCommits = []
      model.filteredCommitGraphRows = []
      model.historyHasLoaded = false
      model.historyOffset = 0
      model.historyCanLoadMore = true
      model.isLoadingMoreHistory = false
      model.selectedCommitHash = nil
      model.selectedCommitHashes.removeAll()
      model.commitSelectionAnchorHash = nil
      model.isLoadingCommitDiff = true
      model.selectedCommitFiles = []
      model.selectedCommitFilePath = nil
      setSelectedCommitFileDiff("")
    }
    let diagnosticsStartedAt = DispatchTime.now().uptimeNanoseconds
    let signpostID = PerformanceDiagnostics.shared.beginSpan("Git History")
    PerformanceDiagnostics.shared.updateContext(["screen": "git", "operation": "history", "repository": directory.lastPathComponent])
    Task {
      defer {
        PerformanceDiagnostics.shared.recordDuration("git_history_completed", startedAt: diagnosticsStartedAt, fields: ["repository": directory.lastPathComponent])
        PerformanceDiagnostics.shared.endSpan("Git History", id: signpostID)
      }
      do {
        var commits = try await GitManager.commitHistoryPage(
          directory: directory, executable: gitExecutable, ref: ref,
          offset: 0, limit: 100,
          includeRemoteBranches: model.historyShowRemoteBranches || model.pendingRemoteBranchNavigation != nil
        )
        guard model.historyRequestID == requestID, model.historySelectedRef == ref else { return }
        var pageOffset = commits.count
        var canLoadMore = commits.count == 100
        let pendingBranch = model.pendingRemoteBranchNavigation
        let pendingLocal = model.pendingLocalBranchNavigation
        let targetReference = pendingBranch.map { "refs/remotes/\($0)" }
          ?? pendingLocal.map { "refs/heads/\($0)" }
        var targetHash: String?
        if let targetReference {
          targetHash = try await GitManager.resolveCommitHash(
            directory: directory, executable: gitExecutable, reference: targetReference
          )
          guard model.historyRequestID == requestID, model.historySelectedRef == ref else { return }
        }
        let includeRemote = model.historyShowRemoteBranches || pendingBranch != nil
        var known = Set(commits.map(\.hash))
        while canLoadMore && (pageOffset < existingOffset ||
          (ref == nil && targetHash.map { !known.contains($0) } == true)) {
          let page = try await GitManager.commitHistoryPage(
            directory: directory, executable: gitExecutable, ref: ref,
            offset: pageOffset, limit: 100, includeRemoteBranches: includeRemote
          )
          guard model.historyRequestID == requestID, model.historySelectedRef == ref else { return }
          commits.append(contentsOf: page.filter { known.insert($0.hash).inserted })
          pageOffset += page.count
          canLoadMore = page.count == 100
        }
        model.historyCommits = commits
        model.historyHasLoaded = true
        model.historyOffset = pageOffset
        model.historyCanLoadMore = canLoadMore
        let targetCommit = commits.first(where: { $0.hash == targetHash })
        rebuildCommitGraphCache()
        if model.scrollToLatestAfterHistoryLoad, let latest = commits.first {
          model.scrollToLatestAfterHistoryLoad = false
          model.selectedCommitHash = latest.hash
          model.selectedCommitHashes = [latest.hash]
          model.commitSelectionAnchorHash = latest.hash
          model.pendingHistoryScrollHash = latest.hash
        } else if let pendingBranch {
          model.pendingRemoteBranchNavigation = nil
          model.loadingRemoteBranchNavigation = nil
          if let targetCommit {
            model.navigatedReference = "refs/remotes/\(pendingBranch)"
            model.selectedCommitHash = targetCommit.hash
            model.selectedCommitHashes = [targetCommit.hash]
            model.commitSelectionAnchorHash = targetCommit.hash
            model.pendingHistoryScrollHash = targetCommit.hash
          } else {
            model.errorMessage = "已解析远端分支，但其提交不在当前历史结果中：\(pendingBranch)。请刷新仓库状态后重试。"
          }
        } else if pendingLocal != nil {
          model.pendingLocalBranchNavigation = nil
          if let target = targetCommit {
            model.selectedCommitHash = target.hash
            model.selectedCommitHashes = [target.hash]
            model.commitSelectionAnchorHash = target.hash
            model.pendingHistoryScrollHash = target.hash
          } else {
            model.selectedCommitHash = existingSelectedHash ?? commits.first?.hash
          }
        } else if let existingSelectedHash,
                  commits.contains(where: { $0.hash == existingSelectedHash }) {
          model.selectedCommitHash = existingSelectedHash
        } else {
          model.selectedCommitHash = commits.first?.hash
        }
        model.isLoadingCommitDiff = false
        loadSelectedCommitDiff()
      } catch {
        guard model.historyRequestID == requestID, model.historySelectedRef == ref else { return }
        model.historyHasLoaded = true
        if !preservingExisting {
          model.historyCommits = []
          rebuildCommitGraphCache()
        }
        model.historyCanLoadMore = false
        model.isLoadingCommitDiff = false
        model.pendingLocalBranchNavigation = nil
        model.pendingRemoteBranchNavigation = nil
        model.loadingRemoteBranchNavigation = nil
        model.errorMessage = error.localizedDescription
      }
    }
  }

  private func loadMoreHistoryIfNeeded() {
    guard model.historyHasLoaded, model.historyCanLoadMore, !model.isLoadingMoreHistory,
          model.historySearchText.isEmpty else { return }
    let requestID = model.historyRequestID
    let ref = model.historySelectedRef
    let offset = model.historyOffset
    model.isLoadingMoreHistory = true
    Task {
      do {
        let commits = try await GitManager.commitHistoryPage(
          directory: directory, executable: gitExecutable, ref: ref,
          offset: offset, limit: 100, includeRemoteBranches: model.historyShowRemoteBranches
        )
        guard model.historyRequestID == requestID, model.historySelectedRef == ref,
              model.historyOffset == offset else { return }
        if commits.isEmpty {
          model.historyCanLoadMore = false
        } else {
          var known = Set(model.historyCommits.map(\.hash))
          model.historyCommits.append(contentsOf: commits.filter { known.insert($0.hash).inserted })
          rebuildCommitGraphCache()
          model.historyOffset += commits.count
          model.historyCanLoadMore = commits.count == 100
        }
        model.isLoadingMoreHistory = false
      } catch {
        guard model.historyRequestID == requestID else { return }
        model.isLoadingMoreHistory = false
        model.errorMessage = error.localizedDescription
      }
    }
  }

  private func copyToPasteboard(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
  }

  private func revealInFinder(_ relativePath: String) {
    let root = directory.standardizedFileURL
    let url = root.appendingPathComponent(relativePath).standardizedFileURL
    guard url.path.hasPrefix(root.path + "/"),
          FileManager.default.fileExists(atPath: url.path) else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private func copyWithFeedback(_ value: String, key: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    model.copiedSHAKey = key
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
      if model.copiedSHAKey == key { model.copiedSHAKey = nil }
    }
  }

  private func setSelectedCommitFileDiff(_ value: String) {
    model.selectedCommitFileDiff = value
    model.historicalDiff = GitDiffPresentation()
  }

  private func rebuildCommitGraphCache(debounce: Bool = false) {
    model.graphRequestID &+= 1
    let requestID = model.graphRequestID
    let query = model.historySearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    let showRemote = model.historyShowRemoteBranches
    let graph = model.graph ?? Task.detached(priority: .userInitiated) { [commits = model.historyCommits] in
      GitManager.commitGraphRows(commits)
    }
    model.graph = graph
    model.searchTask?.cancel()
    let search = Task.detached(priority: .userInitiated) { () -> [GitCommitGraphRow] in
      if debounce && !query.isEmpty {
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return [] }
      }
      let rows = await graph.value
      guard !query.isEmpty else { return rows }
      var matches: [GitCommitGraphRow] = []
      for row in rows {
        if Task.isCancelled { return [] }
        let commit = row.commit
        if commit.message.localizedCaseInsensitiveContains(query) ||
          commit.author.localizedCaseInsensitiveContains(query) ||
          commit.hash.localizedCaseInsensitiveContains(query) ||
          commit.decorations.contains(where: {
            (showRemote || !$0.contains("origin/")) && $0.localizedCaseInsensitiveContains(query)
          }) {
          matches.append(row)
        }
      }
      return matches
    }
    model.searchTask = search
    Task {
      let rows = await search.value
      guard !model.isClosed, model.graphRequestID == requestID, !search.isCancelled,
            model.historySearchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
      model.searchTask = nil
      model.filteredCommitGraphRows = rows
      if let selectedHash = model.selectedCommitHash,
         model.filteredCommitGraphRows.contains(where: { $0.commit.hash == selectedHash }) {
        if model.pendingHistoryScrollHash == selectedHash {
          model.pendingHistoryScrollHash = nil
          await Task.yield()
          guard model.graphRequestID == requestID, model.selectedCommitHash == selectedHash else { return }
        }
        model.pendingHistoryScrollHash = selectedHash
      }
    }
  }

  private func loadSelectedCommitDiff() {
    clearHistoricalSelection()
    guard let commit = selectedCommit else {
      model.selectedCommitFiles = []
      model.selectedCommitFilePath = nil
      setSelectedCommitFileDiff("")
      return
    }
    let hash = commit.hash
    model.isLoadingCommitDiff = true
    model.selectedCommitFiles = []
    model.selectedCommitFilePath = nil
    setSelectedCommitFileDiff("")
    Task {
      do {
        let files = try await GitManager.commitFiles(
          directory: directory, executable: gitExecutable, commit: hash
        )
        guard model.selectedCommitHash == hash else { return }
        model.selectedCommitFiles = files
        model.isLoadingCommitDiff = false
        if let first = files.first { loadSelectedCommitFileDiff(first.path) }
      } catch {
        guard model.selectedCommitHash == hash else { return }
        model.selectedCommitFiles = []
        setSelectedCommitFileDiff(error.localizedDescription)
        model.isLoadingCommitDiff = false
      }
    }
  }

  private func loadSelectedCommitFileDiff(_ path: String) {
    clearHistoricalSelection()
    guard let hash = model.selectedCommitHash else { return }
    model.selectedCommitFilePath = path
    setSelectedCommitFileDiff("")
    model.isLoadingSelectedCommitFileDiff = true
    Task {
      do {
        let value = try await GitManager.commitFileDiff(
          directory: directory, executable: gitExecutable, commit: hash, path: path
        )
        guard model.selectedCommitHash == hash, model.selectedCommitFilePath == path else { return }
        let rows = await GitDiffPresentation.parse(value)
        guard model.selectedCommitHash == hash, model.selectedCommitFilePath == path else { return }
        model.selectedCommitFileDiff = value
        model.historicalDiff = rows
        model.isLoadingSelectedCommitFileDiff = false
      } catch {
        guard model.selectedCommitHash == hash, model.selectedCommitFilePath == path else { return }
        setSelectedCommitFileDiff(error.localizedDescription)
        model.isLoadingSelectedCommitFileDiff = false
      }
    }
  }

  private func changeStatusSymbol(_ change: GitChange) -> String {
    if change.isConflict { return "!" }
    if change.isUntracked || change.indexStatus == "A" || change.workTreeStatus == "A" { return "A" }
    if change.indexStatus == "D" || change.workTreeStatus == "D" { return "D" }
    if change.indexStatus == "R" || change.workTreeStatus == "R" { return "R" }
    if change.indexStatus == "C" || change.workTreeStatus == "C" { return "C" }
    return "M"
  }

  private func changeStatusColor(_ change: GitChange) -> Color {
    if change.isConflict { return .orange }
    switch changeStatusSymbol(change) {
    case "A": return .green
    case "D": return .red
    case "R", "C": return .blue
    default: return .orange
    }
  }

  private func changeSection(_ title: String, changes: [GitChange], staged: Bool) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 7) {
        Button {
          run(staged ? "取消全部暂存" : "暂存全部") {
            model.bulkStageProgress = (staged, changes.count, false)
            if staged {
              try await GitManager.unstageAll(directory: directory, executable: gitExecutable)
            } else {
              try await GitManager.stageAll(directory: directory, executable: gitExecutable)
            }
            model.bulkStageProgress = (staged, changes.count, true)
          }
        } label: {
          Image(systemName: staged ? "checkmark.square.fill" : "square")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(staged ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .disabled(changes.isEmpty || model.isBusy)
        Text(title).font(.caption.weight(.semibold))
        Spacer()
        Text("\(changes.count)")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(.secondary)
        if !staged && !model.selectedDiscardPaths.isEmpty {
          Button("丢弃所选 \(model.selectedDiscardPaths.count) 个") {
            model.pendingDiscardChanges = changes.filter { model.selectedDiscardPaths.contains($0.path) && !$0.isConflict }
          }
          .font(.caption2)
          .foregroundStyle(.red)
          .disabled(model.isBusy)
        }
        Button(staged ? "全部取消" : "全部暂存") {
          run(staged ? "取消全部暂存" : "暂存全部") {
            model.bulkStageProgress = (staged, changes.count, false)
            if staged {
              try await GitManager.unstageAll(directory: directory, executable: gitExecutable)
            } else {
              try await GitManager.stageAll(directory: directory, executable: gitExecutable)
            }
            model.bulkStageProgress = (staged, changes.count, true)
          }
        }
        .font(.caption2)
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(changes.isEmpty || model.isBusy)
      }
      .padding(.horizontal, 9)
      .frame(height: 30)
      .background(Color(nsColor: .controlBackgroundColor).opacity(0.95))
      .contentShape(Rectangle())
      .onTapGesture { clearWorkingCopyFileSelection() }

      HStack(spacing: 0) {
        Text("文件名").frame(maxWidth: .infinity, alignment: .leading)
        WorkingCopyColumnHandle(width: $model.workingCopyPathWidth, maximum: max(44, model.workingCopyListWidth - 125))
        Text("路径").frame(width: min(model.workingCopyPathWidth, max(44, model.workingCopyListWidth - 125)), alignment: .leading)
        Color.clear.frame(width: 17)
      }
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 10)
      .frame(height: 25)
      .background(Color.secondary.opacity(0.055))
      Divider()

      if changes.isEmpty {
        ContentUnavailableView(
          staged ? "没有已暂存文件" : "没有未暂存文件",
          systemImage: staged ? "checkmark.circle" : "doc",
          description: Text(staged ? "暂存的文件会显示在这里。" : "工作区中的修改和新增文件会显示在这里。")
        )
        .font(.caption)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(changes) { change in
              let components = change.path.split(separator: "/")
              let fileName = components.last.map(String.init) ?? change.path
              let parentPath = components.dropLast().joined(separator: "/")
              HStack(spacing: 5) {
                Button {
                  run(staged ? "取消暂存文件" : "暂存文件") {
                    if staged {
                      try await GitManager.unstage(directory: directory, executable: gitExecutable, paths: [change.path])
                    } else {
                      try await GitManager.stage(directory: directory, executable: gitExecutable, paths: [change.path])
                    }
                  }
                } label: {
                  Image(systemName: staged ? "checkmark.square.fill" : "square")
                    .foregroundStyle(staged ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(model.isBusy)
                Button {
                  if staged {
                    model.selectedDiscardPaths.removeAll()
                    model.discardSelectionAnchor = nil
                    unstagedListFocused = false
                  } else {
                    unstagedListFocused = true
                    let flags = NSEvent.modifierFlags
                    let paths = changes.filter { !$0.isConflict }.map(\.path)
                    if flags.contains(.shift), let anchor = model.discardSelectionAnchor,
                       let first = paths.firstIndex(of: anchor), let last = paths.firstIndex(of: change.path) {
                      let range = Set(paths[min(first, last)...max(first, last)])
                      model.selectedDiscardPaths = flags.contains(.command) ? model.selectedDiscardPaths.union(range) : range
                    } else if flags.contains(.command) {
                      if !change.isConflict {
                        if model.selectedDiscardPaths.contains(change.path) { model.selectedDiscardPaths.remove(change.path) }
                        else { model.selectedDiscardPaths.insert(change.path) }
                        model.discardSelectionAnchor = change.path
                      }
                    } else {
                      model.selectedDiscardPaths = change.isConflict ? [] : [change.path]
                      model.discardSelectionAnchor = change.path
                    }
                  }
                  select(change, staged: staged)
                } label: {
                  HStack(spacing: 0) {
                    HStack(spacing: 7) {
                      Text(changeStatusSymbol(change))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(changeStatusColor(change))
                        .frame(width: 15)
                      Text(fileName)
                        .font(.system(.caption, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                      Spacer(minLength: 3)

                    }
                  }
                  .padding(.horizontal, 7)
                  .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                  // The whole file row owns the selection background.
                  // Keep this inner button transparent to avoid split-color bands.
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                  Button("查看差异", systemImage: "doc.text.magnifyingglass") {
                    select(change, staged: staged)
                  }
                  Divider()
                  if staged {
                    Button("取消暂存", systemImage: "minus.circle") {
                      run("取消暂存文件") {
                        try await GitManager.unstage(directory: directory, executable: gitExecutable, paths: [change.path])
                      }
                    }
                  } else {
                    Button("暂存此文件", systemImage: "plus.circle") {
                      run("暂存文件") {
                        try await GitManager.stage(directory: directory, executable: gitExecutable, paths: [change.path])
                      }
                    }
                    Button(model.selectedDiscardPaths.contains(change.path) ? "取消批量丢弃选择" : "加入批量丢弃选择",
                           systemImage: "checkmark.circle") {
                      if model.selectedDiscardPaths.contains(change.path) {
                        model.selectedDiscardPaths.remove(change.path)
                      } else {
                        model.selectedDiscardPaths.insert(change.path)
                      }
                    }
                    .disabled(model.isBusy || change.isConflict)
                    if model.selectedDiscardPaths.contains(change.path) && model.selectedDiscardPaths.count > 1 {
                      Button(changes.filter { model.selectedDiscardPaths.contains($0.path) && !$0.isConflict }.allSatisfy { $0.isUntracked } ? "移除所选文件…" : "丢弃所选文件…", systemImage: "trash", role: .destructive) {
                        model.pendingDiscardChanges = changes.filter { model.selectedDiscardPaths.contains($0.path) && !$0.isConflict }
                      }
                      .disabled(model.isBusy)
                    }
                    Button(change.isUntracked ? "移除此文件…" : "丢弃此文件…", systemImage: "trash", role: .destructive) {
                      model.pendingDiscardChange = change
                    }
                    .disabled(model.isBusy || change.isConflict)
                  }
                  Button("在 Finder 中显示", systemImage: "folder") { revealInFinder(change.path) }
                  Button("复制相对路径", systemImage: "doc.on.doc") { copyToPasteboard(change.path) }
                }
                Text(parentPath.isEmpty ? "—" : parentPath)
                  .font(.system(size: 9, design: .monospaced))
                  .foregroundStyle(.tertiary)
                  .lineLimit(1)
                  .truncationMode(.middle)
                  .frame(width: min(model.workingCopyPathWidth, max(44, model.workingCopyListWidth - 125)), alignment: .leading)
                  Button {
                    run(staged ? "取消暂存文件" : "暂存文件") {
                      if staged {
                        try await GitManager.unstage(directory: directory, executable: gitExecutable, paths: [change.path])
                      } else {
                        try await GitManager.stage(directory: directory, executable: gitExecutable, paths: [change.path])
                      }
                    }
                  } label: {
                    Image(systemName: staged ? "minus.circle" : "plus.circle")
                      .font(.system(size: 11))
                      .foregroundStyle(.secondary)
                      .frame(width: 22, height: 28)
                  }
                  .buttonStyle(.plain)
                  .disabled(model.isBusy)
                  .help(staged ? "取消暂存" : "暂存")
                }
                .padding(.horizontal, 5)
                .background(
                  (staged ? (model.selectedPath == change.path && model.selectedDiffIsStaged) : model.selectedDiscardPaths.contains(change.path))
                    ? Color.accentColor.opacity(0.16) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 5)
                )
                .workspaceTabHover(
                  selected: staged ? (model.selectedPath == change.path && model.selectedDiffIsStaged) : model.selectedDiscardPaths.contains(change.path),
                  in: RoundedRectangle(cornerRadius: 5))
            }
          }
          .padding(5)
        }
        .modifier(UnstagedSelectionKeyboard(enabled: !staged, focused: $unstagedListFocused, selectAll: {
          guard !model.isBusy else { return }
          model.selectedDiscardPaths = Set(changes.filter { !$0.isConflict }.map(\.path))
          model.discardSelectionAnchor = changes.first(where: { !$0.isConflict })?.path
        }))
        .background(
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture { clearWorkingCopyFileSelection() }
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .bottom) {
      if model.isBusy {
        if staged, let phase = model.commitOperationPhase {
          bulkFileProgress(
            title: phase,
            detail: "请稍候",
            fraction: nil
          )
        } else if !staged, let progress = model.discardProgress, progress.total >= 10 {
          bulkFileProgress(
            title: progress.completed == progress.total ? "正在刷新文件状态…" : "正在丢弃文件…",
            detail: "\(progress.completed) / \(progress.total)",
            fraction: Double(progress.completed) / Double(max(1, progress.total))
          )
        } else if let progress = model.bulkStageProgress, progress.staged == staged, progress.total >= 10 {
          bulkFileProgress(
            title: progress.refreshing ? "正在刷新文件状态…" : staged ? "正在取消全部暂存…" : "正在暂存全部文件…",
            detail: "\(progress.total) 个文件",
            fraction: nil
          )
        }
      }
    }
  }

  private func bulkFileProgress(title: String, detail: String, fraction: Double?) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        if fraction == nil {
          ProgressView().controlSize(.small)
        }
        Text(title).font(.caption.weight(.medium)).lineLimit(1)
        Spacer(minLength: 4)
        Text(detail).font(.caption2).foregroundStyle(.secondary).monospacedDigit().fixedSize()
      }
      if let fraction {
        ProgressView(value: fraction).progressViewStyle(.linear).controlSize(.small)
      }
    }
    .padding(12)
    .frame(maxWidth: 320)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
    .shadow(radius: 5, y: 2)
    .padding(8)
    .allowsHitTesting(false)
    .accessibilityLabel(title)
    .accessibilityValue(detail)
  }

  private var diffPanel: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
        Text(model.selectedPath ?? "选择文件查看差异")
          .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
        Spacer()
        WorkspaceIconButton(symbol: "doc.on.doc", title: "复制所选内容") { copyDraggedDiffRows() }
          .keyboardShortcut("c", modifiers: .command)
          .disabled(diffCopyAnchor == nil || diffCopyEnd == nil)
        if selectedChange != nil {
          Text(model.selectedDiffIsStaged ? "暂存区 Diff" : "工作区 Diff")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(WorkspaceDesign.row)
      Divider()
      // Give the diff renderer the complete area below its fixed header.
      // The scroll content is at least viewport-sized and explicitly anchored
      // to the top, avoiding an intrinsic-height gap inside NSHostingView.
      GeometryReader { geometry in
        Group {
          if model.isLoadingDiff {
            ProgressView("正在读取文件差异…")
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else if !diffRows.isEmpty {
            ScrollView([.vertical, .horizontal]) {
              LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(diffRows) { row in
                  diffLine(row)
                    .background(model.selectedDiffRowIDs.contains(row.id) ? Color.accentColor.opacity(0.18) : .clear)
                    .overlay {
                      if isDiffCopySelected(row.id) {
                        Rectangle().fill(Color.accentColor.opacity(0.23)).allowsHitTesting(false)
                      }
                    }
                    .background {
                      if row.kind != .header {
                        GeometryReader { proxy in
                          Color.clear.preference(key: GitDiffCopyFrames.self,
                            value: [row.id: proxy.frame(in: .named("gitDiffCopy"))])
                        }
                      }
                    }
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                      TapGesture().onEnded {
                        clearDiffCopySelection()
                        if row.kind == .addition || row.kind == .deletion || row.kind == .change {
                          selectDiffRow(row)
                        } else if row.kind != .header {
                          clearDiffRowSelection()
                        }
                      },
                      including: row.kind == .header ? .subviews : .all
                    )
                    .contextMenu {
                      if row.kind != .header {
                        Button("复制内容", systemImage: "doc.on.doc") {
                          if isDiffCopySelected(row.id) { copyDraggedDiffRows() }
                          else { copyToPasteboard(diffCopyText(row)) }
                        }
                        Divider()
                        Button(model.selectedDiffIsStaged ? "取消暂存此行" : "暂存此行",
                               systemImage: model.selectedDiffIsStaged ? "minus.circle" : "plus.circle") {
                          let rows = model.selectedDiffRowIDs.contains(row.id)
                            ? diffRows.filter { model.selectedDiffRowIDs.contains($0.id) && $0.kind != .header }
                            : [row]
                          stageDiffRows(rows)
                        }
                        .disabled(model.isBusy)
                        if !model.selectedDiffIsStaged {
                          Button(model.selectedDiffRowIDs.contains(row.id) ? "放弃所选行" : "放弃此行",
                                 systemImage: "trash") {
                            let rows = model.selectedDiffRowIDs.contains(row.id)
                              ? diffRows.filter { model.selectedDiffRowIDs.contains($0.id) && $0.kind != .header }
                              : [row]
                            discardDiffRows(rows)
                          }
                          .tint(.red)
                          .disabled(model.isBusy)
                        }
                      }
                      if !model.selectedDiffRowIDs.isEmpty {
                        Button(model.selectedDiffIsStaged ? "取消暂存所选行" : "暂存所选行",
                               systemImage: "checkmark.circle") {
                          stageDiffRows(diffRows.filter { model.selectedDiffRowIDs.contains($0.id) && $0.kind != .header })
                        }
                        .disabled(model.isBusy)
                        if !model.selectedDiffIsStaged {
                          Button("放弃所选行", systemImage: "trash") {
                            discardDiffRows(diffRows.filter { model.selectedDiffRowIDs.contains($0.id) && $0.kind != .header })
                          }
                          .tint(.red)
                          .disabled(model.isBusy)
                        }
                      }
                    }
                }
              }
              .padding(WorkspaceDesign.row)
              .frame(minWidth: geometry.size.width,
                     minHeight: geometry.size.height,
                     alignment: .topLeading)
              .background(Color.clear.contentShape(Rectangle()).onTapGesture {
                clearDiffRowSelection()
                clearDiffCopySelection()
              })
              .coordinateSpace(name: "gitDiffCopy")
              .onPreferenceChange(GitDiffCopyFrames.self) { diffHitMap.frames = $0 }
              .simultaneousGesture(DragGesture(minimumDistance: 5, coordinateSpace: .named("gitDiffCopy"))
                .onChanged { value in updateDiffCopyDrag(start: value.startLocation, end: value.location) }
                .onEnded { _ in diffCopyDragging = false })
              .onChange(of: model.selectedPath) { _, _ in clearDiffCopySelection() }
              .onChange(of: model.diff) { _, _ in clearDiffCopySelection() }
              .onDisappear { clearDiffCopySelection(); diffHitMap.frames = [:] }
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height,
                   alignment: .topLeading)
          } else if !model.diff.isEmpty {
            ScrollView([.vertical, .horizontal]) {
              Text(model.diff)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(WorkspaceDesign.row)
                .frame(minWidth: geometry.size.width,
                       minHeight: geometry.size.height,
                       alignment: .topLeading)
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height,
                   alignment: .topLeading)
          } else if let selectedChange {
            ContentUnavailableView(
              "Git 已报告文件变更，但补丁为空",
              systemImage: "exclamationmark.triangle",
              description: Text("文件：\(selectedChange.path)\n状态：\(selectedChange.statusLabel)\n视图：\(model.selectedDiffIsStaged ? "已暂存" : "未暂存")\n\n请刷新状态；如果仍出现此提示，请检查 Git 属性、文件模式或合并冲突。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            ContentUnavailableView(
              model.selectedPath == nil ? "选择一个文件" : "文件状态已变化",
              systemImage: "doc.text.magnifyingglass",
              description: Text(model.selectedPath == nil
                ? "从中间的已暂存文件或未暂存文件列表中选择文件。"
                : "当前文件已不在所选状态列表中，请重新选择文件。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .frame(width: geometry.size.width,
               height: geometry.size.height,
               alignment: .topLeading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipped()
    }
    .frame(minWidth: 0, maxWidth: .infinity,
           minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    .contextMenu {
      if let selectedPath = model.selectedPath {
        Button("复制文件路径", systemImage: "doc.on.doc") { copyToPasteboard(selectedPath) }
        Button("在 Finder 中显示", systemImage: "folder") { revealInFinder(selectedPath) }
          .disabled(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(selectedPath).path))
        Divider()
      }
      if !model.diff.isEmpty {
        Button("复制 Diff 内容", systemImage: "doc.on.doc") { copyToPasteboard(model.diff) }
      }
    }
  }

  private func commitBar(_ value: GitRepositorySnapshot) -> some View {
    let committing = model.commitOperationPhase != nil && model.isBusy
    return VStack(spacing: 7) {
      if model.cherryPickInProgress {
        Label("遴选进行中：解决冲突并暂存后，点击继续遴选。", systemImage: "info.circle")
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      TextField("输入 Commit Message…", text: $model.commitMessage, axis: .vertical)
        .textFieldStyle(.plain)
        .focusEffectDisabled()
        .focused($commitMessageFocused)
        .lineLimit(2...2)
        .padding(WorkspaceDesign.compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius))
        .overlay {
          RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
            .strokeBorder(commitMessageFocused ? Color.accentColor : Color.primary.opacity(inputContrast == .increased ? 0.48 : 0.18), lineWidth: 1)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .disabled(model.isBusy || model.rebaseInProgress || model.cherryPickInProgress || value.staged.isEmpty)
      HStack(spacing: 8) {
        Button {
          if model.cherryPickInProgress {
            run("继续 Cherry-pick") {
              model.commitOperationPhase = "正在遴选…"
              try await GitManager.cherryPickContinue(directory: directory, executable: gitExecutable)
              model.commitOperationPhase = "正在刷新…"
            }
          } else {
          run(model.pushAfterCommit ? "提交并推送" : "Commit") {
            model.commitOperationPhase = "正在提交…"
            try await GitManager.commit(directory: directory, executable: gitExecutable, message: model.commitMessage)
            model.commitMessage = ""
            if model.pushAfterCommit {
              model.commitOperationPhase = "正在推送…"
              try await GitManager.push(directory: directory, executable: gitExecutable)
            }
            model.commitOperationPhase = "正在刷新…"
          }
          }
        } label: {
          HStack(spacing: 5) {
            Group {
              if committing { ProgressView().controlSize(.small).tint(.white) }
              else { Image(systemName: "checkmark.circle") }
            }.frame(width: 16, height: 16)
            Text(committing ? (model.commitOperationPhase ?? "正在提交…") : (model.cherryPickInProgress ? "继续遴选" : "Commit"))
              .lineLimit(1)
          }
          .frame(minWidth: 100)
          .accessibilityLabel(committing ? (model.commitOperationPhase ?? "正在提交") : "提交")
        }
        .workspacePrimaryAction()
        .disabled(model.isBusy || model.rebaseInProgress || (!model.cherryPickInProgress && (value.staged.isEmpty ||
                  model.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
        Toggle("立即推送变更到远端", isOn: $model.pushAfterCommit)
          .toggleStyle(.checkbox)
          .font(.caption)
          .help("提交成功后立即执行 Git Push")
          .disabled(model.cherryPickInProgress || model.rebaseInProgress || model.isBusy)
        Spacer()
        Label(value.upstream ?? "未关联远程分支", systemImage: "arrow.triangle.branch")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if value.ahead > 0 {
          Label("\(value.ahead) 待推送", systemImage: "arrow.up")
            .font(.caption).foregroundStyle(.secondary)
        }
        if value.behind > 0 {
          Label("\(value.behind) 待拉取", systemImage: "arrow.down")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, WorkspaceDesign.page)
    .padding(.vertical, WorkspaceDesign.row)
    .background(.bar)
  }

  /// SourceTree-style unified diff: changed lines are rendered as deletion
  /// followed by addition, with old/new line-number gutters instead of two panes.
  private func diffLine(_ row: GitDiffRow, allowActions: Bool = true) -> some View {
    if row.kind == .header {
      return AnyView(
        HStack(spacing: 8) {
          Image(systemName: "rectangle.3.group")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
          Text(allowActions ? "代码块" : row.leftText).lineLimit(1)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Spacer()
          if allowActions && selectedChange != nil {
            let selected = model.selectedDiffRowIDs
            let hasLineSelection = !selected.isEmpty
            let presentation = model.workingDiff
            let request = model.diffRequestID
            let disabled = model.isBusy || model.isLoadingDiff ||
              (!hasLineSelection && !presentation.hasChanges(inHunk: row.id))
            Button(
              hasLineSelection
                ? (model.selectedDiffIsStaged ? "取消暂存所选行" : "暂存所选行")
                : (model.selectedDiffIsStaged ? "取消暂存区块" : "暂存区块"),
              systemImage: model.selectedDiffIsStaged ? "minus.circle" : "plus.circle"
            ) {
              guard request == model.diffRequestID, selected == model.selectedDiffRowIDs else { return }
              let actionRows = presentation.changes(inHunk: row.id, selection: selected)
              guard !actionRows.isEmpty else { return }
              stageDiffRows(actionRows)
            }
            .buttonStyle(.borderless)
            .disabled(disabled)
            if !model.selectedDiffIsStaged {
              Button(hasLineSelection ? "放弃所选行" : "放弃区块", systemImage: "trash") {
                guard request == model.diffRequestID, selected == model.selectedDiffRowIDs else { return }
                let actionRows = presentation.changes(inHunk: row.id, selection: selected)
                guard !actionRows.isEmpty else { return }
                discardDiffRows(actionRows)
              }
              .buttonStyle(.borderless)
              .tint(.red)
              .disabled(disabled)
            }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.08))
      )
    }

    switch row.kind {
    case .change:
      return AnyView(
        VStack(spacing: 0) {
          unifiedDiffLine(
            oldLine: row.oldLine,
            newLine: nil,
            marker: "−",
            text: row.leftText,
            kind: .deletion
          )
          unifiedDiffLine(
            oldLine: nil,
            newLine: row.newLine,
            marker: "+",
            text: row.rightText,
            kind: .addition
          )
        }
      )
    case .deletion:
      return AnyView(
        unifiedDiffLine(
          oldLine: row.oldLine,
          newLine: nil,
          marker: "−",
          text: row.leftText,
          kind: .deletion
        )
      )
    case .addition:
      return AnyView(
        unifiedDiffLine(
          oldLine: nil,
          newLine: row.newLine,
          marker: "+",
          text: row.rightText,
          kind: .addition
        )
      )
    case .context:
      return AnyView(
        unifiedDiffLine(
          oldLine: row.oldLine,
          newLine: row.newLine,
          marker: " ",
          text: row.leftText,
          kind: .context
        )
      )
    case .header:
      // Handled above.
      return AnyView(EmptyView())
    }
  }

  private func unifiedDiffLine(
    oldLine: Int?,
    newLine: Int?,
    marker: String,
    text: String,
    kind: GitDiffRow.Kind
  ) -> some View {
    let background: Color
    let markerColor: Color
    switch kind {
    case .deletion:
      background = Color.red.opacity(0.19)
      markerColor = .red
    case .addition:
      background = Color.green.opacity(0.19)
      markerColor = .green
    default:
      background = .clear
      markerColor = .secondary
    }

    return HStack(spacing: 0) {
      Text(oldLine.map(String.init) ?? "")
        .foregroundStyle(.tertiary)
        .frame(width: 38, alignment: .trailing)
        .padding(.trailing, 7)
      Text(newLine.map(String.init) ?? "")
        .foregroundStyle(.tertiary)
        .frame(width: 38, alignment: .trailing)
        .padding(.trailing, 7)
      Text(marker)
        .foregroundStyle(markerColor)
        .fontWeight(.bold)
        .frame(width: 16, alignment: .center)
      Text(text.isEmpty ? " " : text)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.system(.caption, design: .monospaced))
    .padding(.horizontal, 5)
    .padding(.vertical, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(background)
    .overlay(alignment: .leading) {
      if kind == .deletion || kind == .addition {
        Rectangle()
          .fill(markerColor.opacity(0.75))
          .frame(width: 2)
      }
    }
  }

  private var conflictResolverSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("解决文件冲突").font(.title3.weight(.semibold))
          Text(model.conflictPath ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Spacer()
        Button("关闭") { model.showConflictResolver = false }
      }
      HStack(alignment: .top, spacing: 8) {
        conflictVersionCard("当前分支 · ours", content: model.conflictVersions?.ours)
        conflictVersionCard("目标分支 · theirs", content: model.conflictVersions?.theirs)
        conflictVersionCard("共同基线 · base", content: model.conflictVersions?.base)
      }
      Text("合并结果（可直接编辑）").font(.headline)
      if hasTextConflict {
        TextEditor(text: $model.resolvedConflictText)
          .font(.system(.body, design: .monospaced))
          .border(Color.secondary.opacity(0.2))
          .frame(minHeight: 260)
      } else {
        ContentUnavailableView("暂不支持图形化编辑此二进制冲突",
                               systemImage: "doc.zipper",
                               description: Text("请使用外部工具解决文件冲突，再回到这里刷新 Git 状态。"))
          .frame(minHeight: 260)
      }
      HStack {
        Text("保存后会自动执行 git add，将文件标记为已解决。")
          .font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("保存并标记已解决") {
          guard let conflictPath = model.conflictPath else { return }
          run("保存冲突解决结果") {
            try await GitManager.writeConflictResolution(
              directory: directory, executable: gitExecutable,
              path: conflictPath, content: model.resolvedConflictText
            )
            model.showConflictResolver = false
          }
        }
        .workspacePrimaryAction()
        .disabled(!hasTextConflict || model.isBusy)
      }
    }
    .padding(18)
    .frame(minWidth: 760, minHeight: 470)
  }

  private func conflictVersionCard(_ title: String, content: String?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption.weight(.semibold))
      ScrollView {
        Text(content ?? "此版本不存在")
          .font(.system(.caption2, design: .monospaced))
          .foregroundStyle(content == nil ? Color.secondary : Color.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .textSelection(.enabled)
      }
      .frame(height: 104)
      .padding(6)
      .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
      Button("采用此版本") {
        if let content { model.resolvedConflictText = content }
      }
      .buttonStyle(.bordered)
      .disabled(content == nil)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var stashSheet: some View {
    GitStashBrowser(workspace: model, browser: model.stashBrowser, directory: directory, executable: gitExecutable,
      onSave: { message, include in
        runStash("保存 Stash") {
          try await GitManager.stashSave(directory: directory, executable: gitExecutable, message: message, includeUntracked: include)
          model.stashBrowser.message = ""
          model.stashBrowser.showComposer = false
        }
      },
      onApply: { stash, pop in
        runStash(pop ? "恢复并删除 Stash" : "应用 Stash") {
          try await GitManager.stashApply(directory: directory, executable: gitExecutable,
            reference: stash.reference, pop: pop, expectedHash: stash.hash)
        }
      },
      onDrop: { stash in
        runStash("删除 Stash") {
          try await GitManager.stashDrop(directory: directory, executable: gitExecutable,
            reference: stash.reference, expectedHash: stash.hash)
        }
      },
      onBranch: { stash, branch in
        runStash("创建分支（Stash）") {
          try await GitManager.stashBranch(directory: directory, executable: gitExecutable,
            reference: stash.reference, expectedHash: stash.hash, branch: branch)
        }
      },
      renderDiffRow: { AnyView(diffLine($0, allowActions: false)) })
  }

  private func runStash(_ title: String, action: @escaping () async throws -> Void) {
    guard !model.isClosed, !model.isBusy, !model.rebaseInProgress, !model.cherryPickInProgress,
          !model.stashBrowser.loadingList, model.stashBrowser.listError == nil else { return }
    run(title, onFailure: { model.stashBrowser.operationError = $0 }) {
      defer { loadStashes() }
      try await action()
    }
  }

  private var rebaseSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Rebase").font(.title3.weight(.semibold))
      Text(model.rebaseInProgress ? "检测到正在进行的 Rebase。解决冲突并暂存文件后，可继续或跳过当前提交。" :
           "选择目标分支，将当前分支的提交依次变基到目标分支之上。")
        .font(.callout).foregroundStyle(.secondary)
      if !model.rebaseInProgress {
        Picker("目标分支", selection: $model.rebaseTarget) {
          ForEach(rebaseTargets, id: \.self) { branch in
            Text(branch).tag(branch)
          }
        }
        .frame(maxWidth: .infinity)
      }
      HStack {
        Spacer()
        Button("关闭") { model.showRebasePanel = false }
        if model.rebaseInProgress {
          Button("跳过当前提交") {
            run("跳过 Rebase 提交") {
              try await GitManager.rebaseSkip(directory: directory, executable: gitExecutable)
            }
          }
          Button("终止 Rebase", role: .destructive) {
            run("终止 Rebase") {
              try await GitManager.rebaseAbort(directory: directory, executable: gitExecutable)
              model.showRebasePanel = false
            }
          }
          Button("继续 Rebase") {
            run("继续 Rebase") {
              try await GitManager.rebaseContinue(directory: directory, executable: gitExecutable)
            }
          }
          .workspacePrimaryAction()
        } else {
          Button("开始 Rebase") {
            let target = model.rebaseTarget
            run("开始 Rebase") {
              try await GitManager.rebaseStart(directory: directory, executable: gitExecutable, onto: target)
            }
            model.showRebasePanel = false
          }
          .workspacePrimaryAction()
          .disabled(model.rebaseTarget.isEmpty || model.isBusy)
        }
      }
    }
    .padding(20)
    .frame(width: 520)
  }

  private func openConflictResolver(_ path: String) {
    Task {
      do {
        model.conflictVersions = try await GitManager.conflictVersions(
          directory: directory, executable: gitExecutable, path: path
        )
        model.conflictPath = path
        model.resolvedConflictText = model.conflictVersions?.working
          ?? model.conflictVersions?.ours
          ?? model.conflictVersions?.theirs
          ?? ""
        model.showConflictResolver = true
      } catch {
        model.errorMessage = error.localizedDescription
      }
    }
  }

  private func loadStashes() {
    model.stashBrowser.reload(directory: directory, executable: gitExecutable)
  }

  private func saveStash() {
    model.stashBrowser.showComposer = true
    model.showStashPanel = true
    loadStashes()
  }

  private func clearAllDiffSelections() {
    clearDiffRowSelection()
    if !model.historicalSelectedRows.isEmpty || model.historicalAnchor != nil {
      clearHistoricalSelection()
    }
  }

  private func clearDiffCopySelection() {
    diffCopyAnchor = nil
    diffCopyEnd = nil
    diffCopyDragging = false
  }

  private func updateDiffCopyDrag(start: CGPoint, end: CGPoint, historical: Bool = false) {
    if !diffCopyDragging {
      guard let anchor = diffHitMap.frames.first(where: { $0.value.contains(start) })?.key else { return }
      diffCopyDragging = true
      diffCopyAnchor = anchor
      diffCopyEnd = anchor
      if historical { clearHistoricalSelection() }
      else { clearDiffRowSelection() }
    }
    guard let target = diffHitMap.frames.min(by: {
      abs($0.value.midY - end.y) < abs($1.value.midY - end.y)
    })?.key else { return }
    if diffCopyEnd != target { diffCopyEnd = target }
  }

  private func isDiffCopySelected(_ id: Int) -> Bool {
    guard let anchor = diffCopyAnchor, let end = diffCopyEnd else { return false }
    return (min(anchor, end)...max(anchor, end)).contains(id)
  }

  private func diffCopyText(_ row: GitDiffRow) -> String {
    switch row.kind {
    case .change: return row.leftText + "\n" + row.rightText
    case .addition: return row.rightText
    case .deletion, .context: return row.leftText
    case .header: return ""
    }
  }

  private func copyDraggedDiffRows(historical: Bool = false) {
    let rows = (historical ? selectedCommitFileDiffRows : diffRows).filter { $0.kind != .header && isDiffCopySelected($0.id) }
    guard !rows.isEmpty else { return }
    copyToPasteboard(rows.map(diffCopyText).joined(separator: "\n"))
  }

  private func clearDiffRowSelection() {
    guard !model.selectedDiffRowIDs.isEmpty || model.diffSelectionAnchorRowID != nil else { return }
    model.selectedDiffRowIDs.removeAll()
    model.diffSelectionAnchorRowID = nil
  }

  private func selectDiffRow(_ row: GitDiffRow) {
    guard row.kind == .addition || row.kind == .deletion || row.kind == .change else { return }
    let modifiers = NSEvent.modifierFlags
    let commandPressed = modifiers.contains(.command)
    if modifiers.contains(.shift), let anchorID = model.diffSelectionAnchorRowID {
      let range = min(anchorID, row.id)...max(anchorID, row.id)
      model.selectedDiffRowIDs = Set(diffRows.lazy.filter {
        range.contains($0.id) && ($0.kind == .addition || $0.kind == .deletion || $0.kind == .change)
      }.map(\.id))
    } else if commandPressed {
      if model.selectedDiffRowIDs.contains(row.id) {
        model.selectedDiffRowIDs.remove(row.id)
      } else {
        model.selectedDiffRowIDs.insert(row.id)
      }
      model.diffSelectionAnchorRowID = row.id
    } else {
      model.selectedDiffRowIDs = [row.id]
      model.diffSelectionAnchorRowID = row.id
    }
  }

  private func stageDiffRows(_ rows: [GitDiffRow]) {
    guard let selectedPath = model.selectedPath, !rows.isEmpty, !model.isBusy else { return }
    let path = selectedPath
    let staged = model.selectedDiffIsStaged
    let expectedDiff = model.diff
    model.selectedDiffRowIDs.removeAll()
    model.diffSelectionAnchorRowID = nil
    run(staged ? "取消暂存所选代码" : "暂存所选代码") {
      try await GitManager.stageDiffRows(
        directory: directory, executable: gitExecutable, path: path,
        rows: rows, reverse: staged, expectedDiff: expectedDiff
      )
    }
  }

  private func discardDiffRows(_ rows: [GitDiffRow]) {
    guard let selectedPath = model.selectedPath, !rows.isEmpty, !model.isBusy,
          !model.selectedDiffIsStaged else { return }
    let path = selectedPath
    let expectedDiff = model.diff
    model.selectedDiffRowIDs.removeAll()
    model.diffSelectionAnchorRowID = nil
    run("放弃所选代码") {
      try await GitManager.stageDiffRows(
        directory: directory, executable: gitExecutable, path: path,
        rows: rows, discard: true, expectedDiff: expectedDiff
      )
    }
  }

  private func clearUnstagedSelection() {
    if !model.selectedDiscardPaths.isEmpty { model.selectedDiscardPaths.removeAll() }
    model.discardSelectionAnchor = nil
    unstagedListFocused = false
  }

  private func clearWorkingCopyFileSelection() {
    // A secondary click opens the row's context menu; it must not be treated
    // as a blank-area click that clears the current staged/unstaged selection.
    if let event = NSApp.currentEvent,
       event.type == .rightMouseDown || event.type == .rightMouseUp {
      return
    }
    clearUnstagedSelection()
    guard model.selectedPath != nil else { return }
    model.selectionRevision += 1
    model.selectedPath = nil
    model.selectedDiffRowIDs.removeAll()
    model.diffSelectionAnchorRowID = nil
    model.diff = ""
    model.workingDiff = GitDiffPresentation()
    model.isLoadingDiff = false
  }

  private func select(_ change: GitChange, staged: Bool) {
    model.selectionRevision += 1
    model.selectedPath = change.path
    let existsInStaged = model.snapshot?.staged.contains { $0.path == change.path } ?? false
    let existsInUnstaged = model.snapshot?.unstaged.contains { $0.path == change.path } ?? false
    // A file may legitimately exist in both buckets when it has staged and
    // additional unstaged edits. In that case preserve the exact clicked list.
    // Otherwise derive the state from the current Git snapshot, not stale UI state.
    model.selectedDiffIsStaged = existsInStaged && existsInUnstaged
      ? staged
      : existsInStaged
    model.selectedDiffRowIDs.removeAll()
    model.diffSelectionAnchorRowID = nil
    loadDiff()
  }

  private func loadDiff() {
    guard let path = model.selectedPath else {
      model.diff = ""
      model.workingDiff = GitDiffPresentation()
      model.isLoadingDiff = false
      return
    }
    let requestedStage = model.selectedDiffIsStaged
    let existsInStaged = model.snapshot?.staged.contains { $0.path == path } ?? false
    let existsInUnstaged = model.snapshot?.unstaged.contains { $0.path == path } ?? false
    guard existsInStaged || existsInUnstaged else {
      model.diffRequestID += 1
      model.diff = "该文件已不在当前 Git 变更列表中，请刷新状态后重新选择。"
      model.workingDiff = GitDiffPresentation()
      model.isLoadingDiff = false
      return
    }
    // Self-heal stale selection flags after refresh/reopen. Keep the user's
    // explicit bucket only when Git reports the same path in both buckets.
    let staged = existsInStaged && existsInUnstaged
      ? requestedStage
      : existsInStaged
    if model.selectedDiffIsStaged != staged {
      model.selectedDiffIsStaged = staged
    }
    model.diffRequestID += 1
    let requestID = model.diffRequestID
    model.diff = ""
    model.workingDiff = GitDiffPresentation()
    model.isLoadingDiff = true
    let diagnosticsStartedAt = DispatchTime.now().uptimeNanoseconds
    let signpostID = PerformanceDiagnostics.shared.beginSpan("Git Diff")
    PerformanceDiagnostics.shared.updateContext(["screen": "git", "operation": "diff", "repository": directory.lastPathComponent, "path": path])
    Task {
      defer {
        PerformanceDiagnostics.shared.recordDuration("git_diff_completed", startedAt: diagnosticsStartedAt, fields: ["repository": directory.lastPathComponent])
        PerformanceDiagnostics.shared.endSpan("Git Diff", id: signpostID)
      }
      do {
        let value = try await GitManager.diff(
          directory: directory, executable: gitExecutable,
          path: path, staged: staged
        )
        guard !model.isClosed, model.diffRequestID == requestID,
              self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        let rows = await GitDiffPresentation.parse(value)
        guard !model.isClosed, model.diffRequestID == requestID,
              self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        model.diff = value
        model.workingDiff = rows
        model.isLoadingDiff = false
      } catch {
        guard !model.isClosed, model.diffRequestID == requestID,
              self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        model.diff = error.localizedDescription
        model.workingDiff = GitDiffPresentation()
        model.isLoadingDiff = false
      }
    }
  }

  private func refresh(forceFull: Bool = false, preserveHistory: Bool = false) {
    guard !model.isBusy, !model.isClosed else { return }
    model.refreshRequestID += 1
    let requestID = model.refreshRequestID
    let selectionRevision = model.selectionRevision
    let selectedPathAtStart = model.selectedPath
    let selectedStageAtStart = model.selectedDiffIsStaged
    let existingSnapshot = model.snapshot
    let shouldLoadMetadata = forceFull || existingSnapshot == nil || model.metadataInvalidated

    model.isBusy = true
    model.busyTitle = shouldLoadMetadata ? "正在读取仓库信息…" : "正在刷新文件状态…"
    let diagnosticsStartedAt = DispatchTime.now().uptimeNanoseconds
    let signpostID = PerformanceDiagnostics.shared.beginSpan("Git Refresh")
    PerformanceDiagnostics.shared.updateContext(["screen": "git", "operation": shouldLoadMetadata ? "repository-snapshot" : "working-tree-refresh", "repository": directory.lastPathComponent])
    Task {
      defer {
        PerformanceDiagnostics.shared.recordDuration("git_refresh_completed", startedAt: diagnosticsStartedAt, fields: ["repository": directory.lastPathComponent, "full": shouldLoadMetadata])
        PerformanceDiagnostics.shared.endSpan("Git Refresh", id: signpostID)
      }
      do {
        let fresh: GitRepositorySnapshot
        if shouldLoadMetadata {
          fresh = try await GitManager.snapshot(
            directory: directory, executable: gitExecutable, includeHistory: false
          )
        } else if let existingSnapshot {
          let changes = try await GitManager.workingTreeChanges(
            directory: directory, executable: gitExecutable
          )
          fresh = existingSnapshot.replacingChanges(changes)
        } else {
          return
        }

        let operation = try await GitManager.operationState(directory: directory, executable: gitExecutable)
        guard !model.isClosed, model.refreshRequestID == requestID else { return }
        model.snapshot = fresh
        model.selectedDiscardPaths.formIntersection(Set(fresh.unstaged.map(\.path)))
        if shouldLoadMetadata { model.metadataInvalidated = false }
        model.rebaseInProgress = operation.rebase
        model.cherryPickInProgress = operation.cherryPick
        if !model.showingWorkingCopy && !preserveHistory { loadHistory(ref: model.historySelectedRef, preservingExisting: true) }
        model.discardProgress = nil
        model.bulkStageProgress = nil
        model.commitOperationPhase = nil
        model.isBusy = false
        model.busyTitle = ""
        model.toolbarLoadingOperation = nil

        // A refresh may update repository data, but it must never replace a newer
        // user selection made while the background Git commands were running.
        guard model.selectionRevision == selectionRevision,
              model.selectedPath == selectedPathAtStart,
              let path = selectedPathAtStart else { return }
        let existsInStaged = fresh.staged.contains { $0.path == path }
        let existsInUnstaged = fresh.unstaged.contains { $0.path == path }
        if selectedStageAtStart && !existsInStaged {
          // When the selected staged file is unstaged, select the file now
          // occupying its old position in the staged list.
          let previousIndex = existingSnapshot?.staged.firstIndex { $0.path == path } ?? 0
          if !fresh.staged.isEmpty {
            let next = fresh.staged[min(previousIndex, fresh.staged.count - 1)]
            model.selectionRevision += 1
            model.selectedPath = next.path
            model.selectedDiffIsStaged = true
            model.selectedDiffRowIDs.removeAll()
            model.diffSelectionAnchorRowID = nil
            loadDiff()
          } else {
            model.selectionRevision += 1
            model.selectedPath = nil
            model.diffRequestID += 1
            model.selectedDiffRowIDs.removeAll()
            model.diffSelectionAnchorRowID = nil
            model.diff = ""
            model.workingDiff = GitDiffPresentation()
            model.isLoadingDiff = false
          }
        } else if existsInStaged || existsInUnstaged {
          // Refresh may update a file's bucket. Reconcile selection against the
          // new porcelain status before requesting its diff.
          let resolvedStage = existsInStaged && existsInUnstaged
            ? selectedStageAtStart
            : existsInStaged
          model.selectedDiffIsStaged = resolvedStage
          loadDiff()
        } else {
          model.diffRequestID += 1
          model.diff = "此文件已不在 Git 变更列表中。请刷新后重新选择文件。"
          model.workingDiff = GitDiffPresentation()
          model.isLoadingDiff = false
        }
      } catch {
        guard !model.isClosed, model.refreshRequestID == requestID else { return }
        model.discardProgress = nil
        model.bulkStageProgress = nil
        model.commitOperationPhase = nil
        model.isBusy = false
        model.busyTitle = ""
        model.toolbarLoadingOperation = nil
        model.errorMessage = error.localizedDescription
      }
    }
  }

  private func run(_ title: String, preserveHistory: Bool = false,
                   onFailure: ((String) -> Void)? = nil, action: @escaping () async throws -> Void) {
    guard !model.isBusy else { return }
    let invalidatesMetadata = [
      "Fetch", "Pull", "Push", "Commit", "提交并推送", "检出提交", "切换分支", "检出远程分支",
      "创建分支", "创建书签", "创建标签", "删除分支", "合并分支", "合并提交",
      "变基到提交", "回滚提交", "遴选", "Rebase", "Cherry-pick"
    ].contains { title.localizedCaseInsensitiveContains($0) }
    model.isBusy = true
    model.busyTitle = title
    let toolbarOperation = ["Fetch", "Pull", "Push"].contains(title) ? title : nil
    model.toolbarLoadingOperation = toolbarOperation
    Task {
      do {
        try await action()
        model.isBusy = false
        model.busyTitle = ""
        if invalidatesMetadata { model.invalidateMetadata() }
        refresh(forceFull: invalidatesMetadata, preserveHistory: preserveHistory)
        // Push changes refs shown in the commit graph. Refresh history even
        // while the user remains on Working Copy, so History is current on return.
        if title == "Push" || title == "提交并推送" {
          // Only an explicit toolbar Push follows the user's request to jump
          // to the newest commit. Commit-and-push refreshes history quietly.
          if title == "Push" {
            model.scrollToLatestAfterHistoryLoad = true
          }
          loadHistory(ref: model.historySelectedRef, preservingExisting: true)
        }
        if toolbarOperation == nil {
          model.toolbarLoadingOperation = nil
        }
      } catch {
        model.discardProgress = nil
        model.bulkStageProgress = nil
        model.commitOperationPhase = nil
        model.isBusy = false
        model.busyTitle = ""
        if let onFailure { onFailure(error.localizedDescription) }
        else { model.errorMessage = error.localizedDescription }
        if invalidatesMetadata { model.invalidateMetadata() }
        refresh(forceFull: invalidatesMetadata, preserveHistory: preserveHistory)
      }
    }
  }
}
#endif


/// Keeps high-frequency divider drag state out of GitWorkspace so resizing the
/// working-copy file list does not invalidate the repository sidebar, header,
/// commit bar, and other expensive workspace content on every mouse event.
private struct WorkingCopyColumnHandle: View {
  @Binding var width: CGFloat
  let maximum: CGFloat
  @State private var startWidth: CGFloat?
  var body: some View {
    Rectangle().fill(Color.secondary.opacity(0.35))
      .frame(width: 1)
      .padding(.horizontal, 4)
      .contentShape(Rectangle())
      .onHover { hovering in
        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .onChanged { value in
          if startWidth == nil { startWidth = min(width, maximum) }
          width = min(maximum, max(44, (startWidth ?? width) - value.translation.width))
        }
        .onEnded { _ in startWidth = nil })
  }
}

private struct UnstagedSelectionKeyboard: ViewModifier {
  let enabled: Bool
  let focused: FocusState<Bool>.Binding
  let selectAll: () -> Void

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      content.focusable().focusEffectDisabled().focused(focused)
        .onKeyPress("a") {
          guard NSEvent.modifierFlags.contains(.command) else { return .ignored }
          selectAll()
          return .handled
        }
    } else { content }
  }
}

private final class NativeWorkingCopyNSSplitView: NSSplitView {
  var onDividerDragEnded: (() -> Void)?
  var pendingInitialPosition: CGFloat?
  var didApplyInitialPosition = false

  override func layout() {
    super.layout()
    guard !didApplyInitialPosition,
          bounds.width > 0,
          let initialPosition = pendingInitialPosition else { return }
    // Wait until AppKit has assigned the real split-view bounds. Applying the
    // divider position from makeNSView can be clamped against a zero-width view.
    setPosition(initialPosition, ofDividerAt: 0)
    didApplyInitialPosition = true
    pendingInitialPosition = nil
  }

  override func mouseDown(with event: NSEvent) {
    super.mouseDown(with: event)
    onDividerDragEnded?()
  }
}

private struct NativeWorkingCopySplit<Leading: View, Trailing: View>: NSViewRepresentable {
  let width: CGFloat
  let onResize: (CGFloat) -> Void
  var autosaveKey: String = "ProjectManager.WorkingCopy"
  let leading: Leading
  let trailing: Trailing

  func makeCoordinator() -> Coordinator {
    Coordinator(onResize: onResize)
  }

  func makeNSView(context: Context) -> NativeWorkingCopyNSSplitView {
    let splitView = NativeWorkingCopyNSSplitView()
    splitView.isVertical = true
    splitView.dividerStyle = .thin
    splitView.delegate = context.coordinator
    splitView.autosaveName = NSSplitView.AutosaveName(autosaveKey)

    let leadingHost = NSHostingView(rootView: leading)
    let trailingHost = NSHostingView(rootView: trailing)
    leadingHost.sizingOptions = []
    trailingHost.sizingOptions = []
    splitView.addArrangedSubview(leadingHost)
    splitView.addArrangedSubview(trailingHost)
    splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
    splitView.pendingInitialPosition = width

    context.coordinator.splitView = splitView
    context.coordinator.leadingHost = leadingHost
    context.coordinator.trailingHost = trailingHost
    splitView.onDividerDragEnded = { [weak coordinator = context.coordinator, weak splitView] in
      guard let splitView, let leadingWidth = splitView.arrangedSubviews.first?.frame.width else { return }
      coordinator?.onResize(leadingWidth)
    }
    return splitView
  }

  func updateNSView(_ splitView: NativeWorkingCopyNSSplitView, context: Context) {
    let coordinator = context.coordinator
    coordinator.onResize = onResize
    coordinator.leadingHost?.rootView = leading
    coordinator.trailingHost?.rootView = trailing

    if abs(coordinator.lastAppliedWidth - width) > 0.5,
       !splitView.inLiveResize,
       splitView.bounds.width > 0 {
      coordinator.lastAppliedWidth = width
      splitView.setPosition(width, ofDividerAt: 0)
      splitView.didApplyInitialPosition = true
      splitView.pendingInitialPosition = nil
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSSplitViewDelegate {
    var onResize: (CGFloat) -> Void
    weak var splitView: NativeWorkingCopyNSSplitView?
    weak var leadingHost: NSHostingView<Leading>?
    weak var trailingHost: NSHostingView<Trailing>?
    var lastAppliedWidth: CGFloat = -1

    init(onResize: @escaping (CGFloat) -> Void) {
      self.onResize = onResize
    }

    func splitView(_ splitView: NSSplitView,
                   constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
      guard dividerIndex == 0 else { return proposedPosition }
      let maximum = min(620, max(240, splitView.bounds.width - 320))
      return min(maximum, max(240, proposedPosition))
    }
  }
}

/// Native horizontal split for the commit history list and its selected-commit
/// note/diff pane. NSSplitView owns live divider tracking; SwiftUI only receives
/// the final detail height after the drag completes.
private final class NativeHistoryDetailNSSplitView: NSSplitView {
  var onDividerDragEnded: (() -> Void)?

  private func dividerCoordinate() -> CGFloat? {
    guard arrangedSubviews.count >= 2 else { return nil }
    let first = arrangedSubviews[0].frame
    let second = arrangedSubviews[1].frame
    if isVertical {
      if first.maxX <= second.minX { return (first.maxX + second.minX) / 2 }
      if second.maxX <= first.minX { return (second.maxX + first.minX) / 2 }
    } else {
      if first.maxY <= second.minY { return (first.maxY + second.minY) / 2 }
      if second.maxY <= first.minY { return (second.maxY + first.minY) / 2 }
    }
    return nil
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    guard let initialPosition = dividerCoordinate() else {
      super.mouseDown(with: event)
      return
    }
    let pointerCoordinate = isVertical ? point.x : point.y
    let tolerance: CGFloat = max(5, dividerThickness / 2 + 3)
    guard (pointerCoordinate - initialPosition <= tolerance) &&
          (initialPosition - pointerCoordinate <= tolerance) else {
      super.mouseDown(with: event)
      return
    }
    // Do not allow AppKit to collapse the note/diff pane on divider double-click.
    guard event.clickCount == 1 else { return }
    super.mouseDown(with: event)
    guard let finalPosition = dividerCoordinate() else { return }
    let movement: CGFloat = finalPosition - initialPosition
    if movement > 0.5 || movement < -0.5 {
      onDividerDragEnded?()
    }
  }
}

private struct NativeHistoryDetailSplit<Top: View, Bottom: View>: NSViewRepresentable {
  let detailHeight: CGFloat
  let onResize: (CGFloat) -> Void
  let top: Top
  let bottom: Bottom

  func makeCoordinator() -> Coordinator {
    Coordinator(onResize: onResize)
  }

  func makeNSView(context: Context) -> NativeHistoryDetailNSSplitView {
    let splitView = NativeHistoryDetailNSSplitView()
    splitView.isVertical = false
    splitView.dividerStyle = .thin
    splitView.delegate = context.coordinator

    let topHost = NSHostingView(rootView: top)
    let bottomHost = NSHostingView(rootView: bottom)
    topHost.sizingOptions = []
    bottomHost.sizingOptions = []
    splitView.addArrangedSubview(topHost)
    splitView.addArrangedSubview(bottomHost)
    splitView.setHoldingPriority(.defaultHigh, forSubviewAt: 0)

    context.coordinator.splitView = splitView
    context.coordinator.topHost = topHost
    context.coordinator.bottomHost = bottomHost
    splitView.onDividerDragEnded = { [weak coordinator = context.coordinator, weak splitView] in
      guard let splitView, let bottomHost = coordinator?.bottomHost else { return }
      coordinator?.onResize(bottomHost.frame.height)
    }
    return splitView
  }

  func updateNSView(_ splitView: NativeHistoryDetailNSSplitView, context: Context) {
    let coordinator = context.coordinator
    coordinator.onResize = onResize
    coordinator.topHost?.rootView = top
    coordinator.bottomHost?.rootView = bottom

    guard !splitView.inLiveResize, splitView.bounds.height > 0,
          abs(coordinator.lastAppliedDetailHeight - detailHeight) > 0.5 else { return }
    coordinator.lastAppliedDetailHeight = detailHeight
    splitView.setPosition(splitView.bounds.height - detailHeight, ofDividerAt: 0)
  }

  @MainActor
  final class Coordinator: NSObject, NSSplitViewDelegate {
    var onResize: (CGFloat) -> Void
    weak var splitView: NativeHistoryDetailNSSplitView?
    weak var topHost: NSHostingView<Top>?
    weak var bottomHost: NSHostingView<Bottom>?
    var lastAppliedDetailHeight: CGFloat = -1

    init(onResize: @escaping (CGFloat) -> Void) {
      self.onResize = onResize
    }

    func splitView(_ splitView: NSSplitView,
                   canCollapseSubview subview: NSView) -> Bool {
      // Neither the commit list nor the note/diff pane should collapse.
      false
    }

    func splitView(_ splitView: NSSplitView,
                   constrainSplitPosition proposedPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
      guard dividerIndex == 0 else { return proposedPosition }
      let minimumTopHeight: CGFloat = 140
      let minimumDetailHeight: CGFloat = 120
      let maximumPosition = max(minimumDetailHeight, splitView.bounds.height - minimumTopHeight)
      return min(maximumPosition, max(minimumDetailHeight, proposedPosition))
    }
  }
}

