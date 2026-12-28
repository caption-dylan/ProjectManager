#!/usr/bin/env python3
"""Source-level regression contracts; native interaction requires macOS.

Manual matrix: open Git A, Shell A, i18n A, Git B, Shell B; select Git A,
then open another Shell A from the plus menu. It must appear at the far
right and be visible even when the Tab bar overflows. Reopen Git A without
moving it; verify its selected file/history scope and the original Shell
sessions survive switching project tabs. Close a background Shell while
Git is selected, then reopen Git B after closing it; only the reopened
Tab should move to the end. Repeat at widths above/below 800 points and
verify project B's order is independent of project A's.
"""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "Sources/ProjectManagerApp"
app = (root / "App.swift").read_text()
terminal = (root / "TerminalSessions.swift").read_text()
editor = (root / "Editor.swift").read_text()

session = app.split("final class ProjectDetailSession:", 1)[1].split("final class ProjectDetailTabs:", 1)[0]
record = session.split("func recordWorkspaceTab(", 1)[1].split("func removeWorkspaceTab(", 1)[0]
create = terminal.split("func openTerminal(", 1)[1].split("struct ProjectInternationalizationTab:", 1)[0]
shortcut = terminal.split("enum ProjectWorkspaceShortcut:", 1)[1].split("struct TerminalPanel:", 1)[0]
panel = terminal.split("struct TerminalPanel:", 1)[1]
strip = panel.split("ScrollViewReader", 1)[1].split("if let failure", 1)[0]
chips = panel.split("private func workspaceChip(_ id:", 1)[1].split("private func workspaceChip(id:", 1)[0]
close = panel.split("private func close(_ session:", 1)[1].split("private func openShortcut(", 1)[0]
detail = editor.split("struct ProjectDetail: View", 1)[1]
i18n = detail.split("private func openInternationalization(", 1)[1].split("private func loginFailureHandler", 1)[0]
branch = detail.split("private func launchBranch(", 1)[1].split("private func environmentResources", 1)[0]

checks = {
    "background Git tabs do not resize with the active terminal": "WorkspacePage(active: selected, revision: revision)" in panel and ".id(ObjectIdentifier(gitTab.model))" in panel,
    "terminal waits for nonzero layout": "bounds.width > 0, bounds.height > 0" in terminal and "terminal.frame != bounds" in terminal,

    "order is owned by each project session": "@Published private(set) var workspaceTabOrder: [String] = []" in session and "static var workspaceTabOrder" not in session,
    "record is idempotent and appends only": "guard !workspaceTabOrder.contains(id) else { return }" in record and "workspaceTabOrder.append(id)" in record and "insert(" not in record,
    "closing removes its identity without sorting": "workspaceTabOrder.removeAll { $0 == id }" in session,
    "all terminal launches append a unique session after successful creation": "terminals.append(session)" in create and "activeTerminal = session" in create and create.index("terminals.append(session)") < create.index("recordWorkspaceTab(session.workspaceTabID)") and "ObjectIdentifier(self)" in terminal and "while terminals.contains" in create,
    "Git de-duplicates and retains model for unchanged path": "gitTabs.firstIndex(where: { $0.id == id })" in shortcut and "if gitTabs[index].directoryPath != directory.path" in shortcut and "gitTabs.append(ProjectGitTab" in shortcut and "session.recordWorkspaceTab(id)" in shortcut,
    "i18n registers or reuses the same chronological slot": "internationalizationTabs.firstIndex" in i18n and "session.recordWorkspaceTab(tabID)" in i18n and "selectedWorkspaceTabID = tabID" in i18n,
    "one mixed strip uses stable identities, not type groups": strip.count("ForEach(") == 1 and "ForEach(tab.workspaceTabOrder" in strip and "workspaceChip(id, viewportWidth: viewport.size.width).id(id)" in strip and all(x in chips for x in ["sessions.first", "gitTabs.first", "internationalizationTabs.first"]),
    "selection scrolls to new rightmost slot or existing slot": ".task(id: selectedWorkspaceTabID)" in strip and "await Task.yield()" in strip and "!Task.isCancelled" in strip and "reader.scrollTo(id, anchor: id == tab.workspaceTabOrder.last ? .trailing : .center)" in strip,
    "both shortcut entry points select the returned identity": "selectedWorkspaceTabID = try shortcut.open" in panel and "selectedWorkspaceTabID = try shortcut.open" in detail,
    "direct terminal and branch launches select the active terminal": "if let active { selectedWorkspaceTabID = terminalTabID(active) }" in panel and "if let active = session.activeTerminal { selectedWorkspaceTabID = active.workspaceTabID }" in branch,
    "closing each workspace clears its order entry": chips.count("tab.removeWorkspaceTab(id)") == 2 and "tab.removeWorkspaceTab(id)" in close and "gitTab.model.close()" in chips and "session.stop()" in close,
    "closing background Shell does not change the selected Git or i18n": "if session === active { tab.activeTerminal = sessions.last }" in close and "if selectedWorkspaceTabID == id {" in close and "show(sessions.last)" not in close,
    "Git workspaces and terminal views retain their original identity": "ForEach(gitTabs) { gitTab in" in panel and "model: gitTab.model" in panel and ".id(gitTab.id)" in panel and "TerminalHost(terminal: active.view)" in panel and ".id(ObjectIdentifier(active))" in panel,
}
for name, ok in checks.items():
    assert ok, name
    print("PASS", name)
print(f"{len(checks)}/{len(checks)} static checks passed")
