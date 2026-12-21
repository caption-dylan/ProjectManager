#if os(macOS)
import AppKit
import PMCore
import SwiftUI

@MainActor struct GitWorkspace: View {
  let projectName: String
  let repository: Repository
  let directory: URL
  let gitExecutable: String

  @State private var snapshot: GitRepositorySnapshot?
  @State private var selectedPath: String?
  @State private var selectedDiffIsStaged = false
  @State private var diff = ""
  @State private var commitMessage = ""
  @State private var isBusy = false
  @State private var busyTitle = ""
  @State private var errorMessage: String?
  @State private var showCreateBranch = false
  @State private var newBranchName = ""
  @State private var showHistory = false

  private var selectedChange: GitChange? {
    guard let selectedPath else { return nil }
    return (snapshot?.unstaged.first { $0.path == selectedPath })
      ?? (snapshot?.staged.first { $0.path == selectedPath })
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let snapshot {
        HStack(spacing: 0) {
          changeSidebar(snapshot)
            .frame(width: 270)
          Rectangle().fill(.quaternary).frame(width: 1)
          diffPanel
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        Divider()
        commitBar(snapshot)
      } else if isBusy {
        ProgressView(busyTitle.isEmpty ? "正在读取 Git 状态…" : busyTitle)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView(
          "无法读取 Git 仓库",
          systemImage: "folder.badge.questionmark",
          description: Text(errorMessage ?? "请检查本地仓库目录和 Git 配置。")
        )
        Button("重新加载") { refresh() }
          .workspaceSecondaryAction()
          .padding(.bottom, WorkspaceDesign.page)
      }
    }
    .task(id: directory.path) { refresh() }
    .alert("Git 操作失败", isPresented: Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )) {
      Button("确定", role: .cancel) { errorMessage = nil }
    } message: {
      Text(errorMessage ?? "")
    }
    .sheet(isPresented: $showCreateBranch) {
      VStack(alignment: .leading, spacing: 14) {
        Text("新建分支").font(.title3.weight(.semibold))
        Text("将在当前 HEAD 创建新分支，并立即切换。")
          .font(.callout).foregroundStyle(.secondary)
        TextField("分支名称", text: $newBranchName)
          .textFieldStyle(.roundedBorder)
        HStack {
          Spacer()
          Button("取消") { newBranchName = ""; showCreateBranch = false }
            .keyboardShortcut(.cancelAction)
          Button("创建并切换") {
            let name = newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            showCreateBranch = false
            run("创建分支") {
              try await GitManager.createBranch(directory: directory, executable: gitExecutable, branch: name)
              newBranchName = ""
            }
          }
          .keyboardShortcut(.defaultAction)
          .disabled(newBranchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(20)
      .frame(width: 380)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .frame(width: 38, height: 38)
        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
      VStack(alignment: .leading, spacing: 3) {
        Text("\(projectName) · \(repository.displayName)").font(.headline).lineLimit(1)
        Text(directory.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer()
      if let snapshot {
        Menu {
          ForEach(snapshot.branches, id: \.self) { branch in
            Button {
              run("切换分支") {
                try await GitManager.checkout(directory: directory, executable: gitExecutable, branch: branch)
              }
            } label: {
              if branch == snapshot.branch {
                Label(branch, systemImage: "checkmark")
              } else {
                Text(branch)
              }
            }
            .disabled(isBusy || branch == snapshot.branch)
          }
          Divider()
          Button("新建分支…", systemImage: "plus") { showCreateBranch = true }
            .disabled(isBusy)
        } label: {
          Label(snapshot.branch, systemImage: "arrow.triangle.branch")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.secondary.opacity(0.09), in: Capsule())
        }
        .disabled(isBusy)
      }
      if isBusy { ProgressView().controlSize(.small) }
      WorkspaceIconButton(symbol: "arrow.clockwise", title: "刷新 Git 状态") { refresh() }
        .disabled(isBusy)
      Menu {
        Button("Fetch", systemImage: "arrow.down.to.line") {
          run("Fetch") { try await GitManager.fetch(directory: directory, executable: gitExecutable) }
        }
        Button("Pull（仅快进）", systemImage: "arrow.down.circle") {
          run("Pull") { try await GitManager.pull(directory: directory, executable: gitExecutable) }
        }
        Button("Push", systemImage: "arrow.up.to.line") {
          run("Push") { try await GitManager.push(directory: directory, executable: gitExecutable) }
        }
        Divider()
        Button(showHistory ? "隐藏提交历史" : "查看提交历史", systemImage: "clock.arrow.circlepath") {
          showHistory.toggle()
        }
      } label: {
        Image(systemName: "ellipsis.circle")
          .font(.system(size: 16, weight: .medium))
          .frame(width: 30, height: 30)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .disabled(isBusy)
    }
    .padding(.horizontal, WorkspaceDesign.page)
    .padding(.vertical, WorkspaceDesign.row)
    .background(.bar)
  }

  private func changeSidebar(_ value: GitRepositorySnapshot) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Label("文件变更", systemImage: "doc.badge.ellipsis").font(.headline)
        Spacer()
        Text("\(value.changeCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      .padding(WorkspaceDesign.row)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          changeSection("暂存区", changes: value.staged, staged: true)
          changeSection("未暂存", changes: value.unstaged, staged: false)
          if value.isClean {
            ContentUnavailableView("工作区干净", systemImage: "checkmark.circle",
                                   description: Text("当前没有待提交的文件变更。"))
              .padding(.top, 24)
          }
          if showHistory {
            Divider().padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 8) {
              Label("最近提交", systemImage: "clock").font(.headline)
              ForEach(value.commits) { commit in
                VStack(alignment: .leading, spacing: 3) {
                  Text(commit.message).font(.caption.weight(.medium)).lineLimit(2)
                  HStack {
                    Text(commit.shortHash).font(.system(.caption2, design: .monospaced))
                    Spacer()
                    Text(commit.date).font(.caption2)
                  }.foregroundStyle(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
              }
            }
          }
        }
        .padding(.horizontal, WorkspaceDesign.row)
        .padding(.bottom, WorkspaceDesign.page)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
  }

  private func changeSection(_ title: String, changes: [GitChange], staged: Bool) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        Spacer()
        if !changes.isEmpty {
          Text("\(changes.count)").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
        }
        Button(staged ? "全部取消" : "全部暂存") {
          run(staged ? "取消全部暂存" : "暂存全部") {
            if staged {
              try await GitManager.unstageAll(directory: directory, executable: gitExecutable)
            } else {
              try await GitManager.stageAll(directory: directory, executable: gitExecutable)
            }
          }
        }
        .font(.caption)
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(changes.isEmpty || isBusy)
      }
      if changes.isEmpty {
        Text("无文件").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 5)
      } else {
        ForEach(changes) { change in
          HStack(spacing: 5) {
            Button {
              select(change, staged: staged)
            } label: {
              HStack(spacing: 7) {
                Image(systemName: change.isConflict ? "exclamationmark.triangle.fill" : (change.isUntracked ? "plus.circle" : "doc.text"))
                  .foregroundStyle(change.isConflict ? Color.orange : (change.isUntracked ? Color.green : Color.secondary))
                  .frame(width: 16)
                Text(change.path)
                  .font(.system(.caption, design: .monospaced))
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer(minLength: 0)
                Text(change.statusLabel)
                  .font(.system(size: 9, weight: .medium))
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 7).padding(.vertical, 7)
              .background(selectedPath == change.path && selectedDiffIsStaged == staged
                          ? Color.accentColor.opacity(0.13) : .clear,
                          in: RoundedRectangle(cornerRadius: 6))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help(staged ? "取消暂存" : "暂存")
          }
        }
      }
    }
  }

  private var diffPanel: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
        Text(selectedPath ?? "选择文件查看差异")
          .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
        Spacer()
        if selectedChange != nil {
          Text(selectedDiffIsStaged ? "暂存区 Diff" : "工作区 Diff")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(WorkspaceDesign.row)
      Divider()
      if diff.isEmpty {
        ContentUnavailableView(
          selectedPath == nil ? "选择一个文件" : "没有可显示的文本差异",
          systemImage: "doc.text.magnifyingglass",
          description: Text("选择左侧文件，查看具体修改内容。二进制文件可能没有文本 Diff。")
        )
      } else {
        ScrollView([.vertical, .horizontal]) {
          Text(diff)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(WorkspaceDesign.row)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func commitBar(_ value: GitRepositorySnapshot) -> some View {
    VStack(spacing: 9) {
      HStack(spacing: 8) {
        TextField("输入 Commit Message…", text: $commitMessage)
          .textFieldStyle(.roundedBorder)
          .disabled(isBusy || value.staged.isEmpty)
        Button {
          run("Commit") {
            try await GitManager.commit(directory: directory, executable: gitExecutable, message: commitMessage)
            commitMessage = ""
          }
        } label: {
          Label("Commit", systemImage: "checkmark.circle")
        }
        .workspacePrimaryAction()
        .disabled(isBusy || value.staged.isEmpty || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      HStack(spacing: 8) {
        Label(value.upstream ?? "未关联远程分支", systemImage: "arrow.triangle.branch")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        Spacer()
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

  private func select(_ change: GitChange, staged: Bool) {
    selectedPath = change.path
    selectedDiffIsStaged = staged
    loadDiff()
  }

  private func loadDiff() {
    guard let selectedPath else { diff = ""; return }
    let path = selectedPath
    let staged = selectedDiffIsStaged
    Task {
      do {
        let value = try await GitManager.diff(
          directory: directory, executable: gitExecutable,
          path: path, staged: staged
        )
        guard self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        diff = value
      } catch {
        guard self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        diff = error.localizedDescription
      }
    }
  }

  private func refresh() {
    guard !isBusy else { return }
    isBusy = true
    busyTitle = "正在读取 Git 状态…"
    Task {
      do {
        snapshot = try await GitManager.snapshot(directory: directory, executable: gitExecutable)
        isBusy = false
        busyTitle = ""
        if let selectedPath,
           snapshot?.unstaged.contains(where: { $0.path == selectedPath }) == true {
          selectedDiffIsStaged = false
          loadDiff()
        } else if let selectedPath,
                  snapshot?.staged.contains(where: { $0.path == selectedPath }) == true {
          selectedDiffIsStaged = true
          loadDiff()
        } else {
          self.selectedPath = nil
          diff = ""
        }
      } catch {
        isBusy = false
        busyTitle = ""
        snapshot = nil
        errorMessage = error.localizedDescription
      }
    }
  }

  private func run(_ title: String, action: @escaping () async throws -> Void) {
    guard !isBusy else { return }
    isBusy = true
    busyTitle = title
    Task {
      do {
        try await action()
        isBusy = false
        busyTitle = ""
        refresh()
      } catch {
        isBusy = false
        busyTitle = ""
        errorMessage = error.localizedDescription
      }
    }
  }
}
#endif
