#!/usr/bin/env python3
"""Regression checks for hover recovery after scrolling; native events require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "Sources/ProjectManagerApp"
app = (root / "App.swift").read_text()
design = (root / "WorkspaceDesign.swift").read_text()
card = app.split("private struct DashboardCard: View, Equatable", 1)[1].split("struct SettingsView:", 1)[0]
surface = design.split("private struct WorkspaceProjectHoverSurface:", 1)[1].split("extension View", 1)[0]
fast = design.split("private struct FastIconSurface:", 1)[1].split("private struct Surface:", 1)[0]
presenter = design.split("private final class WorkspaceTooltipPresenter", 1)[1].split("private struct WorkspaceTooltipModifier", 1)[0]
tooltip = design.split("private struct WorkspaceTooltipModifier:", 1)[1].split("extension View", 1)[0]
checks = {
    "card wiring and lazy grid": ".workspaceProjectHoverSurface(" in card and "LazyVGrid" in app and ".workspaceFastControls()" in app,
    "continuous pointer tracking": "onContinuousHover(coordinateSpace: .local)" in design and "case .active: action(true)" in design and "case .ended: action(false)" in design,
    "no scroll suppression": "isScrolling" not in design and "lastScrollTime" not in design,
    "local card state changes only on transition": "if hovering != inside { hovering = inside }" in surface and ".onDisappear { hovering = false }" in surface and ".environment(" not in surface,
    "fast controls remain animation-free": "if hovered != inside { hovered = inside }" in fast and ".animation(" not in fast and ".scaleEffect(" not in fast,
    "native menu hover respects enabled state": "let next = enabled && inside" in design,
    "tooltip re-arms after scroll": ".workspacePointerHover" in tooltip and "self.owner != owner" in presenter and "owner = nil" in presenter,
    "single timer and delay": "private var pending: Task<Void, Never>?" in presenter and "Task.sleep(for: WorkspaceDesign.tooltipDelay)" in presenter and "tooltipDelay: Duration = .seconds(2)" in design,
    "wheel and click cancel without consuming input": "[.scrollWheel, .leftMouseDown, .rightMouseDown]" in presenter and "if let self, self.owner != nil { self.cancelAll() }" in presenter and "return event" in presenter,
    "tooltip title changes re-arm": "cancelAll()\n    request(title, owner: owner)" in presenter,
    "decoration does not capture clicks": ".allowsHitTesting(false).accessibilityHidden(true)" in surface and "window.ignoresMouseEvents = true" in presenter,
    "resign and disappear clear stale feedback": "NSApplication.didResignActiveNotification" in surface and "NSWindow.didResignKeyNotification" in surface and ".onDisappear" in tooltip,
}
for name, passed in checks.items():
    assert passed, name
    print("PASS", name)
print(f"{len(checks)}/{len(checks)} static checks passed")
