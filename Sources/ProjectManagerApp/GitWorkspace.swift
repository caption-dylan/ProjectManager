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
  @State private var isLoadingDiff = false
  @State private var commitMessage = ""
  @State private var isBusy = false
  @State private var busyTitle = ""
  @State private var errorMessage: String?
  @State private var showCreateBranch = false
  @State private var newBranchName = ""
  @State private var showHistory = false
  @State private var showConflictResolver = false
  @State private var conflictPath: String?
  @State private var conflictVersions: GitConflictVersions?
  @State private var resolvedConflictText = ""
  @State private var showStashPanel = false
  @State private var stashes: [GitStash] = []
  @State private var stashMessage = ""
  @State private var stashIncludeUntracked = true
  @State private var showRebasePanel = false
  @State private var rebaseTarget = ""
  @State private var rebaseInProgress = false
  @State private var cherryPickInProgress = false
  private var diffRows: [GitDiffRow] { GitManager.diffRows(diff) }
  private var rebaseTargets: [String] {
    Array(Set((snapshot?.branches ?? []) + (snapshot?.remoteBranches ?? [])))
      .sorted().filter { $0 != snapshot?.branch }
  }
  private var hasTextConflict: Bool {
    conflictVersions?.working != nil || conflictVersions?.ours != nil ||
      conflictVersions?.theirs != nil || conflictVersions?.base != nil
  }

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
    .sheet(isPresented: $showConflictResolver) {
      conflictResolverSheet
    }
    .sheet(isPresented: $showStashPanel) {
      stashSheet
    }
    .sheet(isPresented: $showRebasePanel) {
      rebaseSheet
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
            .disabled(isBusy || rebaseInProgress || cherryPickInProgress || branch == snapshot.branch)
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
        Button("保存 Stash…", systemImage: "archivebox") {
          saveStash()
        }
        .disabled(rebaseInProgress || cherryPickInProgress)
        Button("管理 Stash…", systemImage: "tray.full") {
          loadStashes()
          showStashPanel = true
        }
        .disabled(rebaseInProgress || cherryPickInProgress)
        Button("Rebase…", systemImage: "arrow.trianglehead.branch") {
          rebaseTarget = snapshot?.branches.first(where: { $0 != snapshot?.branch })
            ?? snapshot?.remoteBranches.first ?? ""
          showRebasePanel = true
        }
        .disabled(cherryPickInProgress)
        if rebaseInProgress {
          Divider()
          Button("继续 Rebase", systemImage: "arrow.right.circle") {
            run("继续 Rebase") { try await GitManager.rebaseContinue(directory: directory, executable: gitExecutable) }
          }
          Button("跳过当前提交", systemImage: "forward.end") {
            run("跳过 Rebase 提交") { try await GitManager.rebaseSkip(directory: directory, executable: gitExecutable) }
          }
          Button("终止 Rebase", systemImage: "xmark.circle", role: .destructive) {
            run("终止 Rebase") { try await GitManager.rebaseAbort(directory: directory, executable: gitExecutable) }
          }
        }
        if cherryPickInProgress {
          Divider()
          Button("继续 Cherry-pick") {
            run("继续 Cherry-pick") { try await GitManager.cherryPickContinue(directory: directory, executable: gitExecutable) }
          }
          Button("终止 Cherry-pick", role: .destructive) {
            run("终止 Cherry-pick") { try await GitManager.cherryPickAbort(directory: directory, executable: gitExecutable) }
          }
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
                HStack(alignment: .top, spacing: 6) {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(commit.message).font(.caption.weight(.medium)).lineLimit(2)
                    HStack {
                      Text(commit.shortHash).font(.system(.caption2, design: .monospaced))
                      Spacer()
                      Text("\(commit.author) · \(commit.date)").font(.caption2)
                    }.foregroundStyle(.secondary)
                  }
                  Spacer(minLength: 0)
                  Button {
                    run("Cherry-pick \(commit.shortHash)") {
                      try await GitManager.cherryPick(directory: directory, executable: gitExecutable, commit: commit.hash)
                    }
                  } label: {
                    Image(systemName: "arrow.turn.down.right")
                      .font(.system(size: 12, weight: .medium))
                      .frame(width: 26, height: 26)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .help("Cherry-pick 此提交")
                  .disabled(isBusy || rebaseInProgress || cherryPickInProgress)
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
            if change.isConflict {
              Button {
                openConflictResolver(change.path)
              } label: {
                Image(systemName: "wrench.and.screwdriver")
                  .font(.system(size: 12))
                  .foregroundStyle(.orange)
                  .frame(width: 22, height: 26)
              }
              .buttonStyle(.plain)
              .help("解决冲突")
              .disabled(isBusy)
            }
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
      if isLoadingDiff {
        ProgressView("正在读取文件差异…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if !diffRows.isEmpty {
        ScrollView([.vertical, .horizontal]) {
          VStack(spacing: 1) {
            ForEach(diffRows) { row in
              diffLine(row)
            }
          }
          .textSelection(.enabled)
          .padding(WorkspaceDesign.row)
        }
      } else if !diff.isEmpty {
        ScrollView([.vertical, .horizontal]) {
          Text(diff)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(WorkspaceDesign.row)
        }
      } else {
        ContentUnavailableView(
          selectedPath == nil ? "选择一个文件" : "该文件没有可显示的文本差异",
          systemImage: "doc.text.magnifyingglass",
          description: Text(selectedPath == nil
            ? "选择左侧文件，查看具体修改内容。"
            : "可能是二进制文件、空文件，或当前暂存区没有差异。")
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func commitBar(_ value: GitRepositorySnapshot) -> some View {
    VStack(spacing: 9) {
      HStack(spacing: 8) {
        TextField("输入 Commit Message…", text: $commitMessage)
          .textFieldStyle(.roundedBorder)
          .disabled(isBusy || rebaseInProgress || cherryPickInProgress || value.staged.isEmpty)
        Button {
          run("Commit") {
            try await GitManager.commit(directory: directory, executable: gitExecutable, message: commitMessage)
            commitMessage = ""
          }
        } label: {
          Label("Commit", systemImage: "checkmark.circle")
        }
        .workspacePrimaryAction()
        .disabled(isBusy || rebaseInProgress || cherryPickInProgress || value.staged.isEmpty ||
                  commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

  private func diffLine(_ row: GitDiffRow) -> some View {
    if row.kind == .header {
      return AnyView(
        Text(row.leftText)
          .font(.system(.caption2, design: .monospaced).weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 4)
          .background(Color.secondary.opacity(0.08))
      )
    }
    let leftBackground: Color = row.kind == .deletion || row.kind == .change ? Color.red.opacity(0.12) : .clear
    let rightBackground: Color = row.kind == .addition || row.kind == .change ? Color.green.opacity(0.12) : .clear
    return AnyView(
      HStack(spacing: 1) {
        diffCell(number: row.oldLine, text: row.leftText, background: leftBackground)
        diffCell(number: row.newLine, text: row.rightText, background: rightBackground)
      }
    )
  }

  private func diffCell(number: Int?, text: String, background: Color) -> some View {
    HStack(alignment: .top, spacing: 7) {
      Text(number.map(String.init) ?? "")
        .foregroundStyle(.tertiary)
        .frame(width: 38, alignment: .trailing)
      Text(text.isEmpty ? " " : text)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.system(.caption, design: .monospaced))
    .padding(.horizontal, 5)
    .padding(.vertical, 2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(background)
  }

  private var conflictResolverSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("解决文件冲突").font(.title3.weight(.semibold))
          Text(conflictPath ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Spacer()
        Button("关闭") { showConflictResolver = false }
      }
      HStack(alignment: .top, spacing: 8) {
        conflictVersionCard("当前分支 · ours", content: conflictVersions?.ours)
        conflictVersionCard("目标分支 · theirs", content: conflictVersions?.theirs)
        conflictVersionCard("共同基线 · base", content: conflictVersions?.base)
      }
      Text("合并结果（可直接编辑）").font(.headline)
      if hasTextConflict {
        TextEditor(text: $resolvedConflictText)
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
          guard let conflictPath else { return }
          run("保存冲突解决结果") {
            try await GitManager.writeConflictResolution(
              directory: directory, executable: gitExecutable,
              path: conflictPath, content: resolvedConflictText
            )
            showConflictResolver = false
          }
        }
        .workspacePrimaryAction()
        .disabled(!hasTextConflict || isBusy)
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
        if let content { resolvedConflictText = content }
      }
      .buttonStyle(.bordered)
      .disabled(content == nil)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var stashSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Stash 管理").font(.title3.weight(.semibold))
        Spacer()
        Button("刷新") { loadStashes() }
        Button("关闭") { showStashPanel = false }
      }
      HStack {
        TextField("Stash 备注（可选）", text: $stashMessage)
          .textFieldStyle(.roundedBorder)
        Toggle("包含未跟踪文件", isOn: $stashIncludeUntracked)
          .toggleStyle(.checkbox)
      }
      Button("保存当前工作区") {
        let message = stashMessage
        let include = stashIncludeUntracked
        run("保存 Stash") {
          try await GitManager.stashSave(directory: directory, executable: gitExecutable,
                                         message: message, includeUntracked: include)
          stashMessage = ""
          loadStashes()
        }
      }
      .workspacePrimaryAction()
      .disabled(isBusy || rebaseInProgress || cherryPickInProgress)
      Divider()
      if stashes.isEmpty {
        ContentUnavailableView("没有 Stash", systemImage: "archivebox",
                               description: Text("保存工作区后会显示在这里。"))
      } else {
        List(stashes) { stash in
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text(stash.message).font(.callout.weight(.medium)).lineLimit(2)
              Text("\(stash.reference) · \(stash.hash.prefix(8))")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Apply") {
              run("应用 Stash") {
                try await GitManager.stashApply(directory: directory, executable: gitExecutable,
                                                reference: stash.reference)
              }
            }.disabled(isBusy || rebaseInProgress || cherryPickInProgress)
            Button("Pop") {
              run("恢复并删除 Stash") {
                try await GitManager.stashApply(directory: directory, executable: gitExecutable,
                                                reference: stash.reference, pop: true)
                loadStashes()
              }
            }.disabled(isBusy || rebaseInProgress || cherryPickInProgress)
            Button(role: .destructive) {
              run("删除 Stash") {
                try await GitManager.stashDrop(directory: directory, executable: gitExecutable,
                                               reference: stash.reference)
                loadStashes()
              }
            } label: { Image(systemName: "trash") }
              .buttonStyle(.plain)
              .disabled(isBusy || rebaseInProgress || cherryPickInProgress)
          }
          .padding(.vertical, 4)
        }
      }
    }
    .padding(18)
    .frame(minWidth: 720, minHeight: 430)
  }

  private var rebaseSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Rebase").font(.title3.weight(.semibold))
      Text(rebaseInProgress ? "检测到正在进行的 Rebase。解决冲突并暂存文件后，可继续或跳过当前提交。" :
           "选择目标分支，将当前分支的提交依次变基到目标分支之上。")
        .font(.callout).foregroundStyle(.secondary)
      if !rebaseInProgress {
        Picker("目标分支", selection: $rebaseTarget) {
          ForEach(rebaseTargets, id: \.self) { branch in
            Text(branch).tag(branch)
          }
        }
        .frame(maxWidth: .infinity)
      }
      HStack {
        Spacer()
        Button("关闭") { showRebasePanel = false }
        if rebaseInProgress {
          Button("跳过当前提交") {
            run("跳过 Rebase 提交") {
              try await GitManager.rebaseSkip(directory: directory, executable: gitExecutable)
            }
          }
          Button("终止 Rebase", role: .destructive) {
            run("终止 Rebase") {
              try await GitManager.rebaseAbort(directory: directory, executable: gitExecutable)
              showRebasePanel = false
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
            let target = rebaseTarget
            run("开始 Rebase") {
              try await GitManager.rebaseStart(directory: directory, executable: gitExecutable, onto: target)
            }
            showRebasePanel = false
          }
          .workspacePrimaryAction()
          .disabled(rebaseTarget.isEmpty || isBusy)
        }
      }
    }
    .padding(20)
    .frame(width: 520)
  }

  private func openConflictResolver(_ path: String) {
    Task {
      do {
        conflictVersions = try await GitManager.conflictVersions(
          directory: directory, executable: gitExecutable, path: path
        )
        conflictPath = path
        resolvedConflictText = conflictVersions?.working
          ?? conflictVersions?.ours
          ?? conflictVersions?.theirs
          ?? ""
        showConflictResolver = true
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func loadStashes() {
    Task {
      do {
        stashes = try await GitManager.stashes(directory: directory, executable: gitExecutable)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func saveStash() {
    showStashPanel = true
    loadStashes()
  }

  private func select(_ change: GitChange, staged: Bool) {
    selectedPath = change.path
    selectedDiffIsStaged = staged
    loadDiff()
  }

  private func loadDiff() {
    guard let selectedPath else {
      diff = ""
      isLoadingDiff = false
      return
    }
    let path = selectedPath
    let staged = selectedDiffIsStaged
    diff = ""
    isLoadingDiff = true
    Task {
      do {
        let value = try await GitManager.diff(
          directory: directory, executable: gitExecutable,
          path: path, staged: staged
        )
        guard self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        diff = value
        isLoadingDiff = false
      } catch {
        guard self.selectedPath == path, self.selectedDiffIsStaged == staged else { return }
        diff = error.localizedDescription
        isLoadingDiff = false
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
        let operation = try await GitManager.operationState(directory: directory, executable: gitExecutable)
        rebaseInProgress = operation.rebase
        cherryPickInProgress = operation.cherryPick
        isBusy = false
        busyTitle = ""
        if let selectedPath {
          let hasUnstaged = snapshot?.unstaged.contains(where: { $0.path == selectedPath }) == true
          let hasStaged = snapshot?.staged.contains(where: { $0.path == selectedPath }) == true
          if selectedDiffIsStaged && hasStaged {
            loadDiff()
          } else if hasUnstaged {
            selectedDiffIsStaged = false
            loadDiff()
          } else if hasStaged {
            selectedDiffIsStaged = true
            loadDiff()
          } else {
            self.selectedPath = nil
            diff = ""
            isLoadingDiff = false
          }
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
        refresh()
      }
    }
  }
}
#endif
