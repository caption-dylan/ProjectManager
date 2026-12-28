#if os(macOS)
import AppKit
import Foundation
import CoreFoundation
import os.log

/// Lightweight diagnostics for window and main-thread stalls.
/// Writes JSONL off the main thread and never publishes SwiftUI state.
@MainActor
final class PerformanceDiagnostics {
  static let shared = PerformanceDiagnostics()

  private let queue = DispatchQueue(label: "com.captiondylan.ProjectManager.performance-log", qos: .utility)
  private var timer: DispatchSourceTimer?
  private var observers: [NSObjectProtocol] = []
  private var lastHeartbeat = DispatchTime.now().uptimeNanoseconds
  private var resizeStartedAt: UInt64?
  private var lastResizeLogAt: UInt64 = 0
  private var resizeEvents = 0
  private var previousResizeAt: UInt64?
  private var maxResizeGap: UInt64 = 0
  private var geometryUpdateCount = 0
  private var lastGeometryLogAt: UInt64 = 0
  private var started = false
  private var runLoopObserver: CFRunLoopObserver?
  private var sourcePhaseStartedAt: UInt64?
  private let signpostLog = OSLog(subsystem: "com.captiondylan.ProjectManager", category: .pointsOfInterest)
  private var context: [String: Any] = [:]

  private lazy var logURL: URL = {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ProjectManager/Diagnostics", isDirectory: true)
    return base.appendingPathComponent("performance.jsonl")
  }()

  private init() {}

  func start() {
    guard !started else { return }
    started = true
    let center = NotificationCenter.default
    let names: [Notification.Name] = [
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
      NSWindow.willStartLiveResizeNotification,
      NSWindow.didResizeNotification,
      NSWindow.didEndLiveResizeNotification,
      NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification,
      NSApplication.didBecomeActiveNotification,
      NSApplication.didResignActiveNotification
    ]
    for name in names {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
        // Posting is synchronous on the main queue. A Task here would drain
        // only after zoom and report every frame at its final dimensions.
        MainActor.assumeIsolated { self?.recordWindowEvent(note) }
      })
    }
    installRunLoopObserver()
    let source = DispatchSource.makeTimerSource(queue: .main)
    source.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(20))
    source.setEventHandler { [weak self] in self?.heartbeat() }
    timer = source
    source.resume()
    record("diagnostics_started", ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
                                   "os": ProcessInfo.processInfo.operatingSystemVersionString,
                                   "processors": ProcessInfo.processInfo.processorCount])
  }

  /// Update low-cardinality context so stall records identify the active workspace.
  func updateContext(_ values: [String: Any]) {
    context.merge(values) { _, new in new }
  }

  func beginSpan(_ name: StaticString, id: OSSignpostID = .exclusive) -> OSSignpostID {
    os_signpost(.begin, log: signpostLog, name: name, signpostID: id)
    return id
  }

  func endSpan(_ name: StaticString, id: OSSignpostID = .exclusive) {
    os_signpost(.end, log: signpostLog, name: name, signpostID: id)
  }

  func recordDuration(_ name: String, startedAt: UInt64, fields: [String: Any] = [:]) {
    let now = DispatchTime.now().uptimeNanoseconds
    var values = fields
    values["duration_ms"] = Double(now >= startedAt ? now - startedAt : 0) / 1_000_000
    record(name, values)
  }

  private func installRunLoopObserver() {
    let activities: CFRunLoopActivity = [.beforeSources, .beforeWaiting, .afterWaiting, .exit]
    let observer = CFRunLoopObserverCreateWithHandler(
      kCFAllocatorDefault, activities.rawValue, true, 0
    ) { [weak self] _, activity in
      guard let self else { return }
      let now = DispatchTime.now().uptimeNanoseconds
      if activity == .beforeSources || activity == .afterWaiting {
        self.sourcePhaseStartedAt = now
      } else if activity == .beforeWaiting || activity == .exit {
        if let started = self.sourcePhaseStartedAt {
          let elapsed = now >= started ? now - started : 0
          if elapsed >= 100_000_000 {
            self.record("main_runloop_phase", [
              "phase": "event_processing",
              "duration_ms": Double(elapsed) / 1_000_000
            ])
          }
        }
        self.sourcePhaseStartedAt = nil
      }
    }
    runLoopObserver = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  func recordGeometryUpdate(_ size: CGSize) {
    geometryUpdateCount += 1
    let now = DispatchTime.now().uptimeNanoseconds
    guard now - lastGeometryLogAt >= 1_000_000_000 else { return }
    lastGeometryLogAt = now
    record("geometry", ["updates_per_second": geometryUpdateCount,
                        "width": Int(size.width), "height": Int(size.height)])
    geometryUpdateCount = 0
  }

  private func heartbeat() {
    let now = DispatchTime.now().uptimeNanoseconds
    let elapsed = now >= lastHeartbeat ? now - lastHeartbeat : 0
    lastHeartbeat = now
    // A 100ms heartbeat delayed beyond 250ms is a useful approximation of
    // main-run-loop blockage; log only meaningful stalls to keep overhead low.
    if elapsed > 250_000_000 {
      let mainWindow = NSApp.windows.first(where: isMainWorkspaceWindow)
      record("main_thread_stall", ["delay_ms": Double(elapsed) / 1_000_000,
                                   "window": mainWindow.map(windowInfo) ?? [:],
                                   "context": context])
    }
  }

  private func recordWindowEvent(_ note: Notification) {
    guard let window = note.object as? NSWindow else {
      record(note.name.rawValue, ["active": NSApp.isActive])
      return
    }
    guard isMainWorkspaceWindow(window) else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    if note.name == NSWindow.willStartLiveResizeNotification {
      resizeStartedAt = now
      previousResizeAt = nil
      resizeEvents = 0
      maxResizeGap = 0
      record("window_resize_started", windowInfo(window))
    } else if note.name == NSWindow.didEndLiveResizeNotification {
      let duration = resizeStartedAt.map { Double(now - $0) / 1_000_000 } ?? 0
      resizeStartedAt = nil
      var fields = windowInfo(window)
      fields["duration_ms"] = duration
      fields["resize_events"] = resizeEvents
      fields["max_event_gap_ms"] = Double(maxResizeGap) / 1_000_000
      record("window_resize_ended", fields)
    } else if note.name == NSWindow.didResizeNotification {
      if resizeStartedAt != nil {
        if let previousResizeAt { maxResizeGap = max(maxResizeGap, now - previousResizeAt) }
        previousResizeAt = now
        resizeEvents += 1
      }
      // Coalesce high-frequency AppKit resize notifications so diagnostics
      // cannot become a source of disk pressure during a live resize.
      if now - lastResizeLogAt >= 250_000_000 {
        lastResizeLogAt = now
        record("window_resize_sample", windowInfo(window))
      }
    } else {
      record(note.name.rawValue, windowInfo(window))
    }
  }

  private func isMainWorkspaceWindow(_ window: NSWindow) -> Bool {
    guard window.isVisible else { return false }
    return window.frame.width >= 500 && window.frame.height >= 400
  }

  private func windowInfo(_ window: NSWindow) -> [String: Any] {
    ["width": Int(window.frame.width), "height": Int(window.frame.height),
     "visible": window.isVisible,
     "content_width": Int(window.contentView?.bounds.width ?? 0),
     "content_height": Int(window.contentView?.bounds.height ?? 0)]
  }

  private func record(_ event: String, _ fields: [String: Any] = [:]) {
    let time = Date()
    let uptime = ProcessInfo.processInfo.systemUptime
    let snapshot = context
    queue.async { [logURL] in
      // Copy immutable event values at capture time. Formatting, JSON and
      // file operations all belong to the same serial writer as export.
      var item = fields
      item["time"] = time.ISO8601Format()
      item["uptime"] = uptime
      item["event"] = event
      if !snapshot.isEmpty && event != "diagnostics_started" { item["context"] = snapshot }
      guard var data = try? JSONSerialization.data(withJSONObject: item) else { return }
      data.append(0x0a)
      do {
        let directory = logURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           (attributes[.size] as? NSNumber)?.intValue ?? 0 > 5 * 1024 * 1024 {
          let backup = directory.appendingPathComponent("performance.previous.jsonl")
          try? FileManager.default.removeItem(at: backup)
          try? FileManager.default.moveItem(at: logURL, to: backup)
        }
        if FileManager.default.fileExists(atPath: logURL.path) {
          let handle = try FileHandle(forWritingTo: logURL)
          try handle.seekToEnd()
          try handle.write(contentsOf: data)
          try handle.close()
        } else {
          try data.write(to: logURL, options: .atomic)
        }
      } catch {
        NSLog("ProjectManager performance log write failed: %@", error.localizedDescription)
      }
    }
  }

  func exportLog() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "ProjectManager-performance.jsonl"
    panel.allowedContentTypes = [.json]
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    let source = logURL
    let backup = source.deletingLastPathComponent().appendingPathComponent("performance.previous.jsonl")
    queue.async {
      do {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: source.path) {
          try FileManager.default.copyItem(at: source, to: destination)
        }
        let previousDestination = destination.deletingPathExtension().appendingPathExtension("previous.jsonl")
        if FileManager.default.fileExists(atPath: backup.path) {
          try? FileManager.default.removeItem(at: previousDestination)
          try FileManager.default.copyItem(at: backup, to: previousDestination)
        }
        DispatchQueue.main.async {
          let alert = NSAlert()
          alert.messageText = "性能日志已导出"
          alert.informativeText = destination.path
          alert.addButton(withTitle: "好")
          alert.runModal()
        }
      } catch {
        DispatchQueue.main.async {
          let alert = NSAlert()
          alert.messageText = "导出性能日志失败"
          alert.informativeText = error.localizedDescription
          alert.addButton(withTitle: "好")
          alert.runModal()
        }
      }
    }
  }
}
#endif
