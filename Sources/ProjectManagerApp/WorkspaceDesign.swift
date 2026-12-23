#if os(macOS)
import SwiftUI
import AppKit
import Foundation
import Combine
import PMCore

/// Shared desktop design tokens and adaptive neutral action surfaces.
enum WorkspaceDesign {
  static let compact: CGFloat = 8
  static let row: CGFloat = 12
  static let group: CGFloat = 16
  static let page: CGFloat = 24
  static let radius: CGFloat = 12
  static let shortcutHitSpacing: CGFloat = 3
  static let shortcutDividerHeight: CGFloat = 16
  static let shortcutDividerWidth: CGFloat = 1
  static let logControlHeight: CGFloat = 30
  static let controlRadius: CGFloat = 8
  static let borderWidth: CGFloat = 1
  static var separator: Color { Color.primary.opacity(0.10) }
  static var shortcutSelected: Color { Color.primary.opacity(0.16) }
  static var shortcutBorder: Color { Color.primary.opacity(0.22) }
  static let iconSize: CGFloat = 14
  static let iconTarget: CGFloat = 28
  static let tooltipDelay: Duration = .seconds(2)
}

/// A single transient, project-scoped message. Each presentation has its own
/// identity so a previous timeout cannot dismiss a replacement.
struct WorkspaceToastMessage: Identifiable {
  enum Source { case login, niceDB, niceDBTest, editorSave }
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

/// Static dashboard context: it never changes on hover or during scrolling.
private struct WorkspaceFastControlsKey: EnvironmentKey {
  static let defaultValue = false
}
private extension EnvironmentValues {
  var workspaceFastControls: Bool {
    get { self[WorkspaceFastControlsKey.self] }
    set { self[WorkspaceFastControlsKey.self] = newValue }
  }
}
private struct WorkspaceInspectorFlatActionsKey: EnvironmentKey {
  static let defaultValue = false
}
extension EnvironmentValues {
  var workspaceInspectorFlatActions: Bool {
    get { self[WorkspaceInspectorFlatActionsKey.self] }
    set { self[WorkspaceInspectorFlatActionsKey.self] = newValue }
  }
}

extension View {
  @MainActor func workspaceFastControls() -> some View {
    environment(\.workspaceFastControls, true)
  }

  // A scroll can move a view under the pointer without another enter event.
  // Continuous tracking re-evaluates hover on the next pointer movement.
  // Callers only write state when the inside/outside value actually changes.
  @MainActor fileprivate func workspacePointerHover(_ action: @escaping (Bool) -> Void) -> some View {
    onContinuousHover(coordinateSpace: .local) { phase in
      switch phase {
      case .active: action(true)
      case .ended: action(false)
      }
    }
  }
}

/// Quiet desktop controls; accent is reserved for primary actions and selection.
/// Hover and press change paint only, never the geometry of the workspace.
@MainActor struct WorkspaceActionStyle: ButtonStyle {
  enum Kind { case primary, secondary, danger, icon }
  var kind: Kind
  var selected = false
  @Environment(\.workspaceFastControls) private var fastControls
  @Environment(\.workspaceInspectorFlatActions) private var inspectorFlat
  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    if (fastControls || inspectorFlat) && kind == .icon {
      FastIconSurface(configuration: configuration, selected: selected, flat: inspectorFlat)
    } else {
      Surface(configuration: configuration, kind: kind, selected: selected)
    }
  }

  /// The dense dashboard has dozens of controls on screen at once. Keep a
  /// single paint layer, same hit target and local hover, without animated
  /// scaling or an invisible outline for every button.
  @MainActor private struct FastIconSurface: View {
    let configuration: ButtonStyle.Configuration
    let selected: Bool
    let flat: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    var body: some View {
      let ink: Color = configuration.role == .destructive ? Color(nsColor: .systemRed) : .primary
      let idleFill = flat ? 0.0 : 0.025
      let fill: Double = !enabled ? idleFill : configuration.isPressed || selected ? 0.17 : hovered ? 0.10 : idleFill
      let shape = RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
      configuration.label
        .foregroundStyle(ink)
        .frame(minHeight: WorkspaceDesign.logControlHeight)
        .background((selected ? Color.accentColor : ink).opacity(fill), in: shape)
        .contentShape(shape)
        .opacity(enabled ? 1 : 0.45)
        .workspacePointerHover { inside in
          if hovered != inside { hovered = inside }
        }
        .onDisappear { hovered = false }
    }
  }

  @MainActor private struct Surface: View {
    let configuration: ButtonStyle.Configuration
    let kind: Kind
    let selected: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false
    private var danger: Bool { kind == .danger || configuration.role == .destructive }
    private var ink: Color { danger ? Color(nsColor: .systemRed) : .primary }
    private var fill: Double {
      if kind == .icon { return !enabled ? 0.025 : configuration.isPressed || selected ? 0.17 : hovered ? 0.10 : 0.025 }
      let base: Double = kind == .primary ? 0.19 : danger ? 0.045 : 0.04
      return base + (enabled ? (configuration.isPressed ? 0.09 : hovered ? 0.045 : 0) : 0)
    }
    var body: some View {
      let shape = RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
      configuration.label
        .font(kind == .icon ? nil : .system(size: 13, weight: kind == .primary ? .semibold : .medium))
        .foregroundStyle(ink)
        .padding(.horizontal, kind == .icon ? 0 : 12)
        .frame(minHeight: WorkspaceDesign.logControlHeight)
        .background((kind == .primary || selected ? Color.accentColor : ink).opacity(fill), in: shape)
        .overlay {
          shape.strokeBorder((kind == .primary || selected ? Color.accentColor : ink).opacity(kind == .icon ? (selected ? 0.35 : 0) : (contrast == .increased ? 0.65 : kind == .primary ? 0.45 : danger ? 0.27 : 0.16)), lineWidth: 1)
            .allowsHitTesting(false)
        }
        .contentShape(shape)
        .opacity(enabled ? 1 : 0.45)
        .workspacePointerHover { inside in
          if hovered != inside { hovered = inside }
        }
        .onDisappear { hovered = false }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
  }
}

/// Give native menu and checkbox controls the same visual surface as toolbar
/// buttons, without replacing their native menu, toggle or keyboard behavior.
@MainActor private struct WorkspaceBorderedControl: ViewModifier {
  let iconOnly: Bool
  let showsBorder: Bool
  @Environment(\.workspaceFastControls) private var fastControls
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovered = false

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
    content
      .font(.callout.weight(.medium))
      .padding(.horizontal, iconOnly ? 0 : WorkspaceDesign.compact)
      .frame(minWidth: iconOnly ? WorkspaceDesign.iconTarget : nil,
             minHeight: WorkspaceDesign.logControlHeight)
      .background(Color.primary.opacity(showsBorder
        ? (enabled && hovered ? 0.10 : 0.04)
        : (!enabled ? 0.025 : hovered ? 0.10 : 0.025)), in: shape)
      .overlay {
        if showsBorder {
          shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.48 : enabled && hovered ? 0.28 : 0.18),
                             lineWidth: WorkspaceDesign.borderWidth)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .contentShape(shape)
      .workspacePointerHover { inside in
        let next = enabled && inside
        if hovered != next { hovered = next }
      }
      .onDisappear { hovered = false }
      .animation(reduceMotion || fastControls ? nil : .easeOut(duration: 0.12), value: hovered)
  }
}

extension View {
  @MainActor func workspaceBorderedControl(iconOnly: Bool = false, showsBorder: Bool = true) -> some View {
    modifier(WorkspaceBorderedControl(iconOnly: iconOnly, showsBorder: showsBorder))
  }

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
          shape.strokeBorder(borderColor, lineWidth: 1.5).allowsHitTesting(false).accessibilityHidden(true)
        } else {
          shape.strokeBorder(.quaternary).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
  }
}
/// Keep hover feedback local to the card's paint. Do not broadcast a changing
/// environment value to every button, or animate gradients and nested layers
/// while a scroll is moving multiple cards beneath a stationary pointer.
@MainActor private struct WorkspaceProjectHoverSurface: ViewModifier {
  let padding: CGFloat
  let archived: Bool
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovering = false
  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: WorkspaceDesign.radius) }
  private var tint: Color { archived ? Color(nsColor: .systemRed) : .accentColor }

  func body(content: Content) -> some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background {
        shape.fill(Color(nsColor: .controlBackgroundColor))
          .overlay {
            if hovering { shape.fill(tint.opacity(colorScheme == .dark ? 0.055 : 0.035)) }
          }
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .overlay {
        shape.strokeBorder(archived ? Color(nsColor: .systemRed) : (hovering ? tint.opacity(0.55) : Color.primary.opacity(contrast == .increased ? 0.42 : 0.15)),
                           lineWidth: archived ? 1.5 : 1)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
      .contentShape(shape)
      .workspacePointerHover { inside in
        if hovering != inside { hovering = inside }
      }
      .onDisappear { hovering = false }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in hovering = false }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in hovering = false }
  }
}

extension View {
  @MainActor func workspaceProjectHoverSurface(padding: CGFloat, archived: Bool) -> some View {
    modifier(WorkspaceProjectHoverSurface(padding: padding, archived: archived))
  }

}

/// Mouse-transparent tooltip window; never changes a grid card's geometry.
@MainActor private final class WorkspaceTooltipPresenter {
  static let shared = WorkspaceTooltipPresenter()
  private var panel: NSPanel?
  private var owner: UUID?
  private var pending: Task<Void, Never>?
  private var eventMonitor: Any?
   private var resignObservers: [NSObjectProtocol] = []

  private init() {
    // Cancel stale tooltips during scrolling or clicking, never suppress the
    // actual pointer feedback or consume the original AppKit event.
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .rightMouseDown]) { [weak self] event in
      MainActor.assumeIsolated {
        if let self, self.owner != nil { self.cancelAll() }
      }
      return event
    }
    for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
      resignObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.cancelAll() }
      })
    }
  }

  func request(_ title: String, owner: UUID) {
    guard NSApp.isActive, !title.isEmpty, self.owner != owner else { return }
    // Continuous hover produces many active events. Do not restart the same
    // two-second delay on every move; a wheel event clears the owner so the
    // next active event can arm a fresh tooltip even inside the same control.
    cancelAll()
    self.owner = owner
    pending = Task { [weak self] in
      do { try await Task.sleep(for: WorkspaceDesign.tooltipDelay) } catch { return }
      guard !Task.isCancelled, let self, self.owner == owner else { return }
      self.pending = nil
      self.show(title, owner: owner)
    }
  }

  private func show(_ title: String, owner: UUID) {
    guard NSApp.isActive, self.owner == owner, !title.isEmpty else { return }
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
    panel = window
    window.orderFrontRegardless()
  }

  func update(_ title: String, owner: UUID) {
    guard self.owner == owner else { return }
    cancelAll()
    request(title, owner: owner)
  }

  func hide(owner: UUID) {
    guard self.owner == owner else { return }
    cancelAll()
  }

  private func cancelAll() {
    pending?.cancel()
    pending = nil
    panel?.orderOut(nil)
    panel = nil
    owner = nil
  }
}

@MainActor private struct WorkspaceTooltipModifier: ViewModifier {
  let title: String
  @State private var owner = UUID()

  func body(content: Content) -> some View {
    content
      .workspacePointerHover { inside in
        if inside { WorkspaceTooltipPresenter.shared.request(title, owner: owner) }
        else { WorkspaceTooltipPresenter.shared.hide(owner: owner) }
      }
      .onChange(of: title) { _, value in WorkspaceTooltipPresenter.shared.update(value, owner: owner) }
      .onDisappear { WorkspaceTooltipPresenter.shared.hide(owner: owner) }
  }
}

extension View {
  @MainActor func workspaceTooltip(_ title: String) -> some View {
    modifier(WorkspaceTooltipModifier(title: title))
  }
  @MainActor func workspaceIconGlyph() -> some View {
    self.font(.system(size: WorkspaceDesign.iconSize, weight: .regular))
      .frame(width: WorkspaceDesign.iconTarget, height: WorkspaceDesign.iconTarget)
      .contentShape(Rectangle())
  }
}

/// A thin vertical separator; used only between nonempty action groups.
@MainActor struct WorkspaceActionDivider: View {
  var body: some View {
    Rectangle()
      .fill(Color.secondary.opacity(0.38))
      .frame(width: WorkspaceDesign.shortcutDividerWidth, height: WorkspaceDesign.shortcutDividerHeight)
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}

extension View {
  @MainActor func workspaceLogField() -> some View {
    self.textFieldStyle(.plain)
      .font(.callout)
      .padding(.horizontal, WorkspaceDesign.compact)
      .frame(minHeight: WorkspaceDesign.logControlHeight)
      .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius))
      .overlay {
        RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius).strokeBorder(.quaternary, lineWidth: WorkspaceDesign.borderWidth).allowsHitTesting(false)
      }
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
  private var compactWidth: Bool { width < 152 }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hoveredItem: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          .padding(.horizontal, compactWidth ? 6 : WorkspaceDesign.row).padding(.top, 4).padding(.bottom, 6)
        ForEach(items) { item in
          menuButton(item)
        }
      }.padding(compactWidth ? WorkspaceDesign.compact : WorkspaceDesign.row)
    }.frame(width: width).frame(maxHeight: .infinity)
      .background(Color(nsColor: .underPageBackgroundColor))
      .accessibilityLabel(Text(title))
  }

  private func menuButton(_ item: WorkspaceMenuItem) -> some View {
    let selected = selection == item.id
    return Button { selection = item.id } label: {
      HStack(spacing: compactWidth ? 6 : 8) {
        Image(systemName: item.symbol).font(.system(size: WorkspaceDesign.iconSize)).frame(width: compactWidth ? 18 : 22).accessibilityHidden(true)
        Text(item.title).font(.callout.weight(selected ? .semibold : .regular)).lineLimit(1)
        Spacer(minLength: 0)
        if let count = item.count {
          Text(String(count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
      }.padding(.horizontal, compactWidth ? 6 : WorkspaceDesign.row).frame(height: 36)
        .background {
          RoundedRectangle(cornerRadius: WorkspaceDesign.controlRadius)
            .fill(selected ? Color.accentColor.opacity(contrast == .increased ? 0.24 : 0.15)
                  : Color.primary.opacity(hoveredItem == item.id ? 0.055 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: selected)
        }
        .overlay(alignment: .leading) {
          Capsule().fill(Color.accentColor).frame(width: 3, height: 18)
            .opacity(selected ? 1 : 0).padding(.leading, 3)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
        .foregroundStyle(Color.primary)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .onHover { inside in
        if inside { hoveredItem = item.id }
        else if hoveredItem == item.id { hoveredItem = nil }
      }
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
      Image(systemName: symbol).font(.system(size: 30, weight: .regular))
        .foregroundStyle(Color.accentColor).accessibilityHidden(true)
        .frame(width: 64, height: 64)
        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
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

/// Local, paint-only hover feedback for all three workspace tab bars.
@MainActor private struct WorkspaceTabHover<Outline: Shape>: ViewModifier {
  let outline: Outline
  let selected: Bool
  @State private var hovered = false
  func body(content: Content) -> some View {
    content
      .overlay {
        outline.fill(Color.primary.opacity(hovered ? (selected ? 0.045 : 0.075) : 0))
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      }
      .workspacePointerHover { inside in
        if hovered != inside { hovered = inside }
      }
      .onDisappear { hovered = false }
  }
}

extension View {
  @MainActor func workspaceTabHover<Outline: Shape>(selected: Bool, in outline: Outline) -> some View {
    modifier(WorkspaceTabHover(outline: outline, selected: selected))
  }
}

#endif
