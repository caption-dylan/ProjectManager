#!/usr/bin/env python3
"""Source structure checks; native scrolling, modal latency and FPS need macOS Instruments."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = (root / "Sources/ProjectManagerApp/App.swift").read_text()
build = (root / "Sources/ProjectManagerApp/BuildUI.swift").read_text()
editor = (root / "Sources/ProjectManagerApp/Editor.swift").read_text()
design = (root / "Sources/ProjectManagerApp/WorkspaceDesign.swift").read_text()
core = (root / "Sources/PMCore/Jenkins.swift").read_text()
store = (root / "Sources/PMCore/ProjectStore.swift").read_text()
card = app.split("private struct DashboardCard: View, Equatable", 1)[1].split("struct SettingsView:", 1)[0]
grid = app.split("private struct DashboardGrid: View, Equatable", 1)[1].split("private struct DashboardCard:", 1)[0]
controls = build.split("struct BuildControlsContent: View", 1)[1].split("struct BuildLogRouteView:", 1)[0]
tooltip = design.split("private struct WorkspaceTooltipModifier:", 1)[1].split("extension View", 1)[0]
hover = design.split("private struct WorkspaceProjectHoverSurface:", 1)[1].split("extension View", 1)[0]
fast = design.split("private struct FastIconSurface:", 1)[1].split("private struct Surface:", 1)[0]
logrefresh = build.split("func scheduleBuildLogRefresh(", 1)[1].split("func recoverBuilds", 1)[0]
edit = app.split("func edit(_ p:", 1)[1].split("func save(", 1)[0]
loader = editor.split("struct ProjectEditorLoader:", 1)[1].split("struct ProjectEditor:", 1)[0]
project_reads = store.split("public func projects()", 1)[1].split("/// Reversible local status change", 1)[0]
detail_reads = store.split("public func detailSnapshot(", 1)[1].split("private func makeDraft(", 1)[0]
grid_branch = controls.split("No nested NSScrollView", 1)[1].split("private func inspectorBuildRow", 1)[0]
pages = app.split("struct WorkspacePage<", 1)[1].split("struct ProjectTabsBar:", 1)[0]
viewport = app.split("class WorkspaceViewport:", 1)[1].split("extension EnvironmentValues", 1)[0]
diagnostics = (root / "Sources/ProjectManagerApp/PerformanceDiagnostics.swift").read_text()
writer = diagnostics.split("private func record(_ event:", 1)[1].split("func exportLog()", 1)[0]
checks = {
    "hidden pages retain a fixed native frame": "autoresizesSubviews = false" in pages and "guard active, let host" in pages and "host.isHidden = !active" in pages and ".sizingOptions = []" in pages,
    "dashboard and detail have independent hosting roots": pages.count("WorkspacePage(active:") == 2 and "inactiveLayoutSize" not in pages,
    "reuse layers for zoom without intercepting mouse drags": all(s in pages for s in ["viewWillStartLiveResize()", "NSEvent.pressedMouseButtons", "CATransform3DMakeScale", "CATransaction.setDisableActions(true)"]),
    "restore exact bounds even for interrupted zoom": all(s in pages for s in ["viewDidEndLiveResize()", "pendingFit?.cancel()", "finishZoom()", "CATransform3DIdentity", "host.frame = bounds"]),
    "resize settles before responsive reflow": "pending?.cancel()" in viewport and "Task.sleep" in viewport and "guard !Task.isCancelled" in viewport and "onGeometryChange" in viewport,
    "log encoding runs on the serial writer": writer.index("queue.async") < writer.index("ISO8601Format()") < writer.index("JSONSerialization.data"),
    "resize times captured on notification": "NSWindow.willStartLiveResizeNotification" in diagnostics and "max_event_gap_ms" in diagnostics and "Task { @MainActor in self?.recordWindowEvent" not in diagnostics,
    "cancel superseded directory scans": "directoryProbe?.cancel()" in app and "if Task.isCancelled { break }" in app,

    "equatable grid and card": "lhs.bindingsRevision == rhs.bindingsRevision" in grid and "lhs.rows == rhs.rows" in card and app.count(".equatable()") >= 2,
    "no global observation in grid cards": all("@EnvironmentObject" not in part for part in [grid, card, controls]),
    "fixed column sizing": "GridItem(.fixed(cardWidth)" in grid and "LazyVGrid" in grid,
    "no nested scrolling in grid rows": "ScrollView" not in grid_branch and "Spacer(minLength: 2)" in grid_branch and "compactActions ? 62 : 84" in controls,
    "central dashboard log sheet": ".sheet(item: $buildLog)" in app and "if let onOpenLog { onOpenLog(route) }" in controls and "if inGrid {\n        content\n      } else {" in controls,
    "light icon surface for dashboard and inspector": ".workspaceFastControls()" in grid and "(fastControls || inspectorFlat) && kind == .icon" in design and ".animation(" not in fast and ".scaleEffect(" not in fast,
    "search result cache": "cachedQuery == query" in app and "searchIndex.matching(query)" in app,
    "targeted launch cache invalidation": "oldValue.symmetricDifference(launching)" in app and "failedLaunchIDs.symmetricDifference(next)" in app and "dashboardRowsCache.removeValue(forKey: projectID)" in app and "dashboardRowsCacheLaunching" not in app,
    "cached failed IDs": app.count("failed: buildLaunch.failedLaunchIDs") == 2 and "Set(buildLaunchErrors.keys)" not in app.split("func dashboardRows(projectID:", 1)[1].split("@Published var launching", 1)[0],
    "indexed build all": "let jobs = bindingsByProject[projectID] ?? []" in build,
    "build logs isolated": "let buildHistory = BuildHistoryState()" in app and "@Published var builds" not in app,
    "clone logs isolated": "let cloneHistory = CloneLogState()" in app,
    "targeted log query": "store.builds(recordIDs: ids)" in logrefresh and "b.id IN (" in store,
    "log refresh doesn't rebuild grid index": "self.buildHistory.updateLogOffsets(changed)" in logrefresh and "buildIndex =" not in logrefresh,
    "indexed build lookup": "activeBySlot[slot]" in core and "latestBySlotJob[SlotJob(" in core and "m.buildIndex" not in controls,
    "no card hover environment broadcast": ".environment(" not in hover and "LinearGradient" not in hover,
    "shared tooltip timer": ".task(" not in tooltip and ".onReceive(" not in tooltip and "private var pending: Task<Void, Never>?" in design,
    "tooltip delay and scroll cancellation": "Task.sleep(for: WorkspaceDesign.tooltipDelay)" in design and ".scrollWheel" in design,
    "editor presented before database": "editing = EditorSession(" in edit and "await" not in edit and "ProjectEditorLoader(session: s, m: m)" in app,
    "editor data loads in sheet": "try await store.draft(projectID: id)" in loader and "guard !Task.isCancelled" in loader and "if let draft" in loader,
    "job form waits for data": "if loadedConfiguration" in build and "configurationRetry" in build and ".disabled(!loadedConfiguration" in build,
    "bulk projects query": "SELECT * FROM project_repository ORDER BY project_id,type,id" in project_reads and "Dictionary(grouping: repositories)" in project_reads,
    "targeted detail/draft reads": "SELECT * FROM project WHERE id=?" in project_reads and "makeDraft(for: project)" in detail_reads and "projects().first" not in detail_reads,
}
for label, ok in checks.items():
    assert ok, label
    print("PASS", label)
print(f"{len(checks)}/{len(checks)} static checks passed")
