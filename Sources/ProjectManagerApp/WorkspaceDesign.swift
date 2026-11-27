#if os(macOS)
import SwiftUI
import AppKit
import Foundation
import Combine
import QuartzCore
import PMCore

/// Main-window title-bar double click. No global event tap or delegate replacement.
@MainActor struct WorkspaceWindowZoomBridge: NSViewRepresentable {
  func makeNSView(context: Context) -> WindowView { WindowView(frame: .zero) }
  func updateNSView(_ nsView: WindowView, context: Context) {}
  static func dismantleNSView(_ nsView: WindowView, coordinator: ()) { nsView.detach() }

  @MainActor final class WindowView: NSView {
    private var monitor: Any?
    private weak var observedWindow: NSWindow?
    private var layout = WorkspaceWindowZoomLayout()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard observedWindow !== window || monitor == nil else { return }
      detach()
      guard let window else { return }
      observedWindow = window
      layout = WorkspaceWindowZoomLayout()
      monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
        guard let self else { return event }
        return self.handle(event)
      }
    }
    func detach() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      observedWindow = nil
    }
    private func handle(_ event: NSEvent) -> NSEvent? {
      guard event.clickCount == 2, let window = observedWindow,
            event.window === window, window.isKeyWindow, window.isVisible,
            !window.isMiniaturized, !window.styleMask.contains(.fullScreen),
            window.styleMask.contains(.resizable), window.attachedSheet == nil,
            !window.inLiveResize, let screen = window.screen else { return event }
      let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")?.lowercased()
      guard action != "minimize", action != "none" else { return event }
      let point = event.locationInWindow
      guard point.y >= window.contentLayoutRect.maxY,
            point.y < window.frame.height, point.x >= 0, point.x < window.frame.width,
            let frameView = window.contentView?.superview else { return event }
      // Leave traffic lights and toolbar items to their native handlers.
      for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
        if let button = window.standardWindowButton(kind), !button.isHiddenOrHasHiddenAncestor,
           button.bounds.contains(button.convert(point, from: nil)) { return event }
      }
      for item in window.toolbar?.visibleItems ?? [] {
        if let view = item.view, !view.isHiddenOrHasHiddenAncestor,
           view.bounds.contains(view.convert(point, from: nil)) { return event }
      }
      let hitPoint = frameView.superview?.convert(point, from: nil) ?? point
      var hit = frameView.hitTest(hitPoint)
      while let view = hit {
        if view is NSControl || view === window.contentView { return event }
        hit = view.superview
      }
      let defaultFrame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1050, height: 760))
      let target = layout.nextFrame(current: window.frame, visible: screen.visibleFrame,
                                    minimum: window.minSize, maximum: window.maxSize,
                                    defaultSize: defaultFrame.size)
      window.setFrame(target, display: true, animate: false)
      return nil // Prevent a second, competing native zoom.
    }
  }
}

/// Shared desktop design tokens and adaptive neutral action surfaces.
enum WorkspaceDesign {
  static let compact: CGFloat = 8
  static let row: CGFloat = 12
  static let group: CGFloat = 16
  static let page: CGFloat = 24
  static let radius: CGFloat = 12
  static let iconSize: CGFloat = 17
  static let iconTarget: CGFloat = 28
  static let tooltipDelay: Duration = .seconds(2)
}

/// A single transient, project-scoped message. Each presentation has its own
/// identity so a previous timeout cannot dismiss a replacement.
struct WorkspaceToastMessage: Identifiable {
  enum Source { case login, niceDB, editorSave }
  let id = UUID()
  let source: Source
  let title: String
  let message: String
  let warning: Bool
}

/// Render in an overlay, never as a row inside a VStack or ScrollView.
@MainActor struct WorkspaceToast: View {
  let message: WorkspaceToastMessage
  let dismiss: () -> Void

  private var tint: Color { message.warning ? .orange : .green }
  private var symbol: String { message.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill" }

  var body: some View {
    HStack(alignment: .top, spacing: WorkspaceDesign.row) {
      Image(systemName: symbol)
        .font(.system(size: 18, weight: .medium))
        .foregroundStyle(tint)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 5) {
        Text(message.title).font(.callout.weight(.semibold))
        Text(message.message).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }.frame(maxWidth: .infinity, alignment: .leading)
      WorkspaceIconButton(symbol: "xmark", title: "关闭提示", action: dismiss)
    }
    .padding(WorkspaceDesign.row)
    .frame(maxWidth: 420, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: WorkspaceDesign.radius))
    .overlay { RoundedRectangle(cornerRadius: WorkspaceDesign.radius).strokeBorder(tint.opacity(0.35), lineWidth: 1) }
    .shadow(color: .black.opacity(0.16), radius: 12, x: 0, y: 5)
    .accessibilityElement(children: .contain)
  }
}

/// Neutral desktop controls. Keep the action hierarchy without using the system
/// accent as a full background. Hover and press only change paint, never geometry.
@MainActor struct WorkspaceActionStyle: ButtonStyle {
  enum Kind { case primary, secondary, danger, icon }
  var kind: Kind
  func makeBody(configuration: Configuration) -> some View {
    Surface(configuration: configuration, kind: kind)
  }
  @MainActor private struct Surface: View {
    let configuration: ButtonStyle.Configuration
    let kind: Kind
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false
    private var danger: Bool { kind == .danger || configuration.role == .destructive }
    private var ink: Color { danger ? Color(nsColor: .systemRed) : .primary }
    private var fill: Double {
      if kind == .icon { return !enabled ? 0 : configuration.isPressed ? 0.15 : hovered ? 0.08 : 0 }
      let base: Double = kind == .primary ? 0.12 : danger ? 0.045 : 0.04
      return base + (enabled ? (configuration.isPressed ? 0.09 : hovered ? 0.045 : 0) : 0)
    }
    var body: some View {
      let shape = RoundedRectangle(cornerRadius: 7)
      configuration.label
        .font(kind == .icon ? nil : .system(size: 13, weight: kind == .primary ? .semibold : .medium))
        .foregroundStyle(ink)
        .padding(.horizontal, kind == .icon ? 0 : 12)
        .frame(minHeight: kind == .icon ? WorkspaceDesign.iconTarget : 30)
        .background((danger ? ink : Color.primary).opacity(fill), in: shape)
        .overlay {
          shape.strokeBorder(ink.opacity(kind == .icon ? 0 : (contrast == .increased ? 0.48 : kind == .primary ? 0.22 : danger ? 0.27 : 0.12)), lineWidth: 1)
            .allowsHitTesting(false)
        }
        .contentShape(shape)
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
  }
}

extension View {
  @MainActor func workspacePrimaryAction() -> some View {
    self.buttonStyle(WorkspaceActionStyle(kind: .primary))
  }
  @MainActor func workspaceSecondaryAction() -> some View {
    self.buttonStyle(WorkspaceActionStyle(kind: .secondary))
  }
  @MainActor func workspaceDangerAction() -> some View {
    self.buttonStyle(WorkspaceActionStyle(kind: .danger))
  }
  @MainActor func workspaceIconAction() -> some View {
    self.buttonStyle(WorkspaceActionStyle(kind: .icon))
  }

  @MainActor func workspaceContentSurface(
    padding: CGFloat = WorkspaceDesign.group, borderColor: Color? = nil
  ) -> some View {
    let shape = RoundedRectangle(cornerRadius: WorkspaceDesign.radius)
    return self.padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: shape)
      .overlay {
        if let borderColor {
          shape.strokeBorder(borderColor, lineWidth: 1.5)
        } else {
          shape.strokeBorder(.quaternary)
        }
      }
  }
}
/// Dashboard-only hover context. Other resource cards and controls keep their normal styles.
private struct WorkspaceProjectHoveredKey: EnvironmentKey {
  static let defaultValue = false
}

private extension EnvironmentValues {
  var workspaceProjectHovered: Bool {
    get { self[WorkspaceProjectHoveredKey.self] }
    set { self[WorkspaceProjectHoveredKey.self] = newValue }
  }
}

/// The card itself never moves, scales, or changes its padding or stroke width.
/// Pointer coordinates are local visual state, not part of AppModel or project data.
@MainActor private struct WorkspaceProjectHoverSurface: ViewModifier {
  let padding: CGFloat
  let archived: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @State private var pointer = CGPoint.zero
  @State private var hovering = false

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: WorkspaceDesign.radius) }
  private var tint: Color { Color(nsColor: archived ? .systemRed : .systemBlue) }
  private var transition: Animation? { reduceMotion ? nil : .easeInOut(duration: hovering ? 0.18 : 0.20) }

  func body(content: Content) -> some View {
    content
      .environment(\.workspaceProjectHovered, hovering)
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { surface }
      .overlay { outline }
      .contentShape(shape)
      .onContinuousHover(coordinateSpace: .local) { phase in
        switch phase {
        case .active(let location):
          // A static highlight suffices when motion is reduced; avoid per-event updates.
          if !reduceMotion && !reduceTransparency && pointer != location {
            pointer = location
          }
          if !hovering { hovering = true }
        case .ended:
          // Keep the last light position while its opacity fades out.
          hovering = false
        }
      }
      .onDisappear { hovering = false }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
        hovering = false
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
        hovering = false
      }
  }

  private var surface: some View {
    shape.fill(Color(nsColor: .controlBackgroundColor))
      .overlay {
        shape.fill(tint.opacity(colorScheme == .dark ? 0.045 : 0.035))
          .opacity(hovering ? 1 : 0)
          .animation(transition, value: hovering)
      }
      .overlay {
        if !reduceTransparency {
          GeometryReader { geometry in
            let center = lightCenter(in: geometry.size)
            let radius = max(geometry.size.width, geometry.size.height) * 0.72
            shape.fill(RadialGradient(
              colors: [tint.opacity(colorScheme == .dark ? 0.08 : 0.05), .clear],
              center: center, startRadius: 0, endRadius: max(1, radius)
            ))
            // Cursor movement is immediate; only entering/leaving fades.
            .transaction { $0.animation = nil }
            .opacity(hovering ? 1 : 0)
            .animation(transition, value: hovering)
          }
        }
      }
      .shadow(color: .black.opacity(hovering ? (colorScheme == .dark ? 0.20 : 0.10) : 0), radius: 8, x: 0, y: 3)
      .animation(transition, value: hovering)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private var outline: some View {
    ZStack {
      if archived {
        // A red status border is always visible, including while hovering.
        shape.strokeBorder(Color(nsColor: .systemRed), lineWidth: 1.5)
        shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.10), lineWidth: 1.5)
          .opacity(hovering ? 1 : 0)
      } else {
        shape.strokeBorder(.quaternary, lineWidth: 1)
        shape.strokeBorder(tint.opacity(colorScheme == .dark ? 0.55 : 0.42), lineWidth: 1)
          .opacity(hovering ? 1 : 0)
      }
    }
    .animation(transition, value: hovering)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func lightCenter(in size: CGSize) -> UnitPoint {
    guard !reduceMotion, size.width > 0, size.height > 0 else { return .top }
    return UnitPoint(x: min(1, max(0, pointer.x / size.width)),
                     y: min(1, max(0, pointer.y / size.height)))
  }
}

/// Subtle emphasis for enabled action glyphs; semantic build colors and destructive roles
/// are retained. No additional click targets or padding are introduced.
@MainActor private struct WorkspaceProjectGlyphHighlight: ViewModifier {
  @Environment(\.workspaceProjectHovered) private var hovering
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let preserveForeground: Bool

  func body(content: Content) -> some View {
    let emphasized = hovering && enabled
    return content
      .brightness(emphasized && !preserveForeground ? (colorScheme == .dark ? 0.07 : -0.035) : 0)
      .background {
        RoundedRectangle(cornerRadius: 5)
          .fill(Color.accentColor.opacity(emphasized ? 0.07 : 0))
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .animation(reduceMotion ? nil : .easeInOut(duration: emphasized ? 0.18 : 0.20), value: emphasized)
  }
}

extension View {
  @MainActor func workspaceProjectHoverSurface(padding: CGFloat, archived: Bool) -> some View {
    modifier(WorkspaceProjectHoverSurface(padding: padding, archived: archived))
  }

  @MainActor func workspaceProjectActionHighlight(preserveForeground: Bool = false) -> some View {
    modifier(WorkspaceProjectGlyphHighlight(preserveForeground: preserveForeground))
  }
}

/// Mouse-transparent tooltip window; never changes a grid card's geometry.
@MainActor private final class WorkspaceTooltipPresenter {
  static let shared = WorkspaceTooltipPresenter()
  private var panel: NSPanel?
  private var owner: UUID?
  private var eventMonitor: Any?

  func show(_ title: String, owner: UUID) {
    guard NSApp.isActive, !title.isEmpty else { return }
    if let previous = self.owner { hide(owner: previous) }
    let point = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
    let font = NSFont.systemFont(ofSize: 12)
    let attrs: [NSAttributedString.Key: Any] = [.font: font]
    let textWidth = min(CGFloat(320), max(CGFloat(32), ceil((title as NSString).size(withAttributes: attrs).width)))
    let measured = (title as NSString).boundingRect(with: NSSize(width: textWidth, height: 1000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
    let size = NSSize(width: textWidth + 20, height: max(30, ceil(measured.height) + 14))
    let visible = screen.visibleFrame
    let x = min(max(point.x + 10, visible.minX + 4), max(visible.minX + 4, visible.maxX - size.width - 4))
    let below = point.y - size.height - 18
    let y = min(max(below < visible.minY ? point.y + 18 : below, visible.minY + 4), max(visible.minY + 4, visible.maxY - size.height - 4))
    let window = NSPanel(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = true
    window.isFloatingPanel = true
    window.becomesKeyOnlyIfNeeded = true
    window.level = .popUpMenu
    window.appearance = NSApp.keyWindow?.effectiveAppearance
    let surface = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    surface.material = .toolTip
    surface.blendingMode = .behindWindow
    surface.state = .active
    surface.wantsLayer = true
    surface.layer?.cornerRadius = 7
    surface.layer?.masksToBounds = true
    let label = NSTextField(wrappingLabelWithString: title)
    label.font = font
    label.textColor = .labelColor
    label.frame = NSRect(x: 10, y: 7, width: textWidth, height: size.height - 14)
    surface.addSubview(label)
    window.contentView = surface
    self.owner = owner
    panel = window
    window.orderFrontRegardless()
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
      MainActor.assumeIsolated { self?.hide(owner: owner) }
      return event
    }
  }

  func hide(owner: UUID) {
    guard self.owner == owner else { return }
    if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    eventMonitor = nil
    panel?.orderOut(nil)
    panel = nil
    self.owner = nil
  }
}

@MainActor private struct WorkspaceTooltipModifier: ViewModifier {
  let title: String
  @State private var owner = UUID()
  @State private var hovering = false

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        hovering = inside
        if !inside { WorkspaceTooltipPresenter.shared.hide(owner: owner) }
      }
      .task(id: hovering ? title : nil) {
        guard hovering, !title.isEmpty else { return }
        WorkspaceTooltipPresenter.shared.hide(owner: owner)
        do { try await Task.sleep(for: WorkspaceDesign.tooltipDelay) } catch { return }
        guard !Task.isCancelled, hovering else { return }
        WorkspaceTooltipPresenter.shared.show(title, owner: owner)
      }
      .onDisappear {
        hovering = false
        WorkspaceTooltipPresenter.shared.hide(owner: owner)
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
        hovering = false
        WorkspaceTooltipPresenter.shared.hide(owner: owner)
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
        hovering = false
        WorkspaceTooltipPresenter.shared.hide(owner: owner)
      }
  }
}

extension View {
  @MainActor func workspaceTooltip(_ title: String) -> some View {
    modifier(WorkspaceTooltipModifier(title: title))
  }
  @MainActor func workspaceIconGlyph() -> some View {
    self.font(.system(size: WorkspaceDesign.iconSize, weight: .medium))
      .frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
      .contentShape(Rectangle())
  }
}

/// Shared icon-only actions: larger targets and localized hover explanations.
@MainActor struct WorkspaceIconButton: View {
  let symbol: String
  let title: String
  var role: ButtonRole? = nil
  let action: () -> Void

  var body: some View {
    Button(role: role, action: action) {
      Image(systemName: symbol).workspaceIconGlyph()
        .workspaceProjectActionHighlight(preserveForeground: role == .destructive)
    }
    .workspaceIconAction()
    .workspaceTooltip(title)
    .accessibilityLabel(Text(title))
  }
}

/// A single, window-local cancel action for custom sheets and popovers.
/// Native alerts and file panels keep their own cancel handling. No global key monitor.
@MainActor struct WorkspaceCloseButton: View {
  var title: String = "关闭"
  let action: () -> Void

  var body: some View {
    Button(role: .cancel, action: action) {
      Image(systemName: "xmark").workspaceIconGlyph()
    }
    .workspaceIconAction()
    .keyboardShortcut(.cancelAction)
    .workspaceTooltip(title + "（Esc）")
    .accessibilityLabel(Text(title))
  }
}

/// A shared, vertically scrolling menu for all page-level navigation.
struct WorkspaceMenuItem: Identifiable {
  let id: String
  let title: String
  let symbol: String
  var count: Int? = nil
}

@MainActor struct WorkspaceSidebar: View {
  let title: String
  let items: [WorkspaceMenuItem]
  @Binding var selection: String
  var width: CGFloat = 184

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
          .padding(.horizontal, 8).padding(.bottom, 6)
        ForEach(items) { item in
          menuButton(item)
        }
      }.padding(WorkspaceDesign.row)
    }.frame(width: width).frame(maxHeight: .infinity)
      .background(Color(nsColor: .controlBackgroundColor))
      .accessibilityLabel(Text(title))
  }

  private func menuButton(_ item: WorkspaceMenuItem) -> some View {
    let selected = selection == item.id
    return Button { selection = item.id } label: {
      HStack(spacing: 8) {
        Image(systemName: item.symbol).font(.system(size: WorkspaceDesign.iconSize)).frame(width: 22).accessibilityHidden(true)
        Text(item.title).lineLimit(1)
        Spacer(minLength: 0)
        if let count = item.count {
          Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }.padding(.horizontal, 8).frame(height: 36)
        .background(selected ? Color.accentColor.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .workspaceTooltip(item.title)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Reusable compact placeholder for sections; no fake fields or disabled controls.
@MainActor struct WorkspaceEmptySection: View {
  let title: String
  let detail: String
  let symbol: String
  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
        .frame(width: 30).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.callout.weight(.medium))
        Text(detail).font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
  }
}

@MainActor struct WorkspaceEmptyPage<Actions: View>: View {
  let title: String
  let detail: String
  let symbol: String
  let actions: Actions
  init(title: String, detail: String, symbol: String, @ViewBuilder actions: () -> Actions) {
    self.title = title; self.detail = detail; self.symbol = symbol; self.actions = actions()
  }
  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: symbol).font(.system(size: 42, weight: .light))
        .foregroundStyle(.secondary).accessibilityHidden(true)
        .frame(height: 60)
      VStack(spacing: 8) {
        Text(title).font(.title2.weight(.semibold))
        Text(detail).font(.callout).foregroundStyle(.secondary)
          .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 12) { actions }.controlSize(.large)
    }.frame(maxWidth: 380).padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Resource headers stay visible; expanding a resource never changes its draft.
@MainActor struct WorkspaceResourceEditor<Content: View>: View {
  let title: String
  let subtitle: String
  let symbol: String
  let removeTitle: String
  let onRemove: () -> Void
  let content: Content
  @State private var expanded: Bool

  init(title: String, subtitle: String, symbol: String, initiallyExpanded: Bool,
       removeTitle: String, onRemove: @escaping () -> Void, @ViewBuilder content: () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.symbol = symbol
    self.removeTitle = removeTitle
    self.onRemove = onRemove
    self.content = content()
    _expanded = State(initialValue: initiallyExpanded)
  }

  private var header: some View {
    HStack(alignment: .center, spacing: WorkspaceDesign.row) {
      Image(systemName: symbol).font(.system(size: WorkspaceDesign.iconSize)).foregroundStyle(.secondary).frame(width: 22)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.headline).lineLimit(1)
        if !subtitle.isEmpty {
          Text(subtitle).font(.callout).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
        }
      }
      Spacer(minLength: WorkspaceDesign.compact)
    }.padding(.vertical, 4)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkspaceDesign.row) {
      HStack(spacing: WorkspaceDesign.compact) {
        Button {
          expanded.toggle()
        } label: {
          HStack(spacing: WorkspaceDesign.compact) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
              .frame(width: 16)
            header
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).workspaceTooltip((expanded ? "折叠 " : "展开 ") + title)
          .accessibilityLabel(Text((expanded ? "折叠 " : "展开 ") + title))
        WorkspaceIconButton(symbol: "trash", title: removeTitle, role: .destructive, action: onRemove)
      }
      if expanded {
        Divider()
        content
      }
    }.workspaceContentSurface()
  }
}

#endif
