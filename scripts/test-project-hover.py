#!/usr/bin/env python3
"""Static wiring checks only; pointer behavior and native SwiftUI require macOS."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'Sources/ProjectManagerApp'
app = (root / 'App.swift').read_text()
design = (root / 'WorkspaceDesign.swift').read_text()
build = (root / 'BuildUI.swift').read_text()
cli = (root / 'CLILaunch.swift').read_text()
card = app.split('func card(_ p: Project)', 1)[1].split('struct SettingsView', 1)[0]
surface = design.split('private struct WorkspaceProjectHoverSurface:', 1)[1].split('private struct WorkspaceProjectGlyphHighlight:', 1)[0]
glyph = design.split('private struct WorkspaceProjectGlyphHighlight:', 1)[1].split('extension View', 1)[0]
checks = {
    'dashboard-only card wiring': app.count('.workspaceProjectHoverSurface(') == 1 and 'archived: p.isArchived' in card and 'padding: WorkspaceDesign.row' in card,
    'stable layout': '.padding(padding)' in surface and '.frame(maxWidth: .infinity, alignment: .leading)' in surface and all(x not in surface for x in ['.scaleEffect(', '.offset(', '.rotationEffect(', '.rotation3DEffect(', '.id(']),
    'pointer stored in local state': '@State private var pointer = CGPoint.zero' in surface and '.onContinuousHover(coordinateSpace: .local)' in surface and 'case .active(let location)' in surface and 'pointer = location' in surface and 'AppModel' not in surface,
    'normalized pointer center': 'pointer.x / size.width' in surface and 'pointer.y / size.height' in surface and surface.count('min(1, max(0,') == 2,
    'clipped low-opacity glow': 'shape.fill(RadialGradient(' in surface and '0.08 : 0.05' in surface and '.transaction { $0.animation = nil }' in surface,
    'fixed stroke widths and archived red': 'archived ? .systemRed : .systemBlue' in surface and 'shape.strokeBorder(Color(nsColor: .systemRed), lineWidth: 1.5)' in surface and surface.count('lineWidth: 1.5') == 2 and surface.count('lineWidth: 1)') == 2,
    'decoration ignores hit testing': surface.count('.allowsHitTesting(false)') == 2 and surface.count('.accessibilityHidden(true)') == 2,
    'hover animation and fixed shadow': 'hovering ? 0.18 : 0.20' in surface and 'radius: 8, x: 0, y: 3' in surface,
    'clears stale hover': 'case .ended:' in surface and 'hovering = false' in surface and 'pointer = nil' not in surface and '.onDisappear { hovering = false }' in surface and 'NSApplication.didResignActiveNotification' in surface and 'NSWindow.didResignKeyNotification' in surface,
    'accessibility motion and transparency': 'reduceMotion ? nil' in surface and 'if !reduceMotion && !reduceTransparency' in surface and 'if !reduceTransparency' in surface and 'guard !reduceMotion' in surface,
    'icon scope and disabled state': 'static let defaultValue = false' in design and '.environment(\\.workspaceProjectHovered, hovering)' in surface and 'hovering && enabled' in glyph,
    'semantic colors retained': 'preserveForeground: role == .destructive' in design and 'preserveForeground: !status.isEmpty' in build and '!preserveForeground' in glyph,
    'build and CLI glyphs included': build.count('.workspaceProjectActionHighlight(') == 3 and cli.count('.workspaceProjectActionHighlight(') == 1,
    'tooltip unchanged': 'tooltipDelay: Duration = .seconds(2)' in design and '.workspaceTooltip(title)' in design,
}
for name, passed in checks.items():
    assert passed, name
    print('PASS', name)
print(f'{len(checks)}/{len(checks)} static checks passed')
