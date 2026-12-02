#!/usr/bin/env python3
"""Structural dashboard performance regressions; Instruments/native UI still required."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = (root / "Sources/ProjectManagerApp/App.swift").read_text()
build = (root / "Sources/ProjectManagerApp/BuildUI.swift").read_text()
design = (root / "Sources/ProjectManagerApp/WorkspaceDesign.swift").read_text()
core = (root / "Sources/PMCore/Jenkins.swift").read_text()
store = (root / "Sources/PMCore/ProjectStore.swift").read_text()
card = app.split("private struct DashboardCard: View, Equatable", 1)[1].split("struct SettingsView:", 1)[0]
controls = build.split("struct BuildControlsContent: View", 1)[1].split("struct BuildLogRouteView:", 1)[0]
tooltip = design.split("private struct WorkspaceTooltipModifier:", 1)[1].split("extension View", 1)[0]
hover = design.split("private struct WorkspaceProjectHoverSurface:", 1)[1].split("extension View", 1)[0]
logrefresh = build.split("func scheduleBuildLogRefresh(", 1)[1].split("func recoverBuilds", 1)[0]
checks = {
    "cards explicitly equatable": ".equatable()" in app and "lhs.rows == rhs.rows" in card,
    "card controls don't observe global model": "@EnvironmentObject" not in card and "@EnvironmentObject" not in controls,
    "search results cached": "cachedQuery == query" in app and "searchIndex.matching(query)" in app,
    "logs separately published": "let buildHistory = BuildHistoryState()" in app and "@Published var builds" not in app,
    "clone logs separately published": "let cloneHistory = CloneLogState()" in app,
    "targeted log fetch": "store.builds(recordIDs: ids)" in logrefresh and "b.id IN (" in store,
    "log offsets don't rebuild dashboard index": "self.buildHistory.updateLogOffsets(changed)" in logrefresh and "buildIndex =" not in logrefresh,
    "record selection indexed": "activeBySlot[slot]" in core and "latestBySlotJob[SlotJob(" in core,
    "no full history scan in card": "records.first" not in controls and "m.buildIndex" not in controls,
    "no duplicated dashboard layouts": "if compactActions" in controls,
    "hover doesn't broadcast environment": ".environment(" not in hover and "LinearGradient" not in hover,
    "one tooltip scheduler": ".task(" not in tooltip and ".onReceive(" not in tooltip and "private var pending: Task<Void, Never>?" in design,
    "tooltip remains delayed and scroll cancels it": "Task.sleep(for: WorkspaceDesign.tooltipDelay)" in design and ".scrollWheel" in design,
}
for label, ok in checks.items():
    assert ok, label
    print("PASS", label)
print(f"{len(checks)}/{len(checks)} static checks passed")
