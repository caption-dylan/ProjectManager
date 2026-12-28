import Foundation

public final class JenkinsProcess: @unchecked Sendable {
  private let process = Process()
  private let lock = NSLock()
  private var stopped = false
  public init(
    script: URL, helper: URL, binding: JenkinsBinding, branch: String, resume: BuildRecord? = nil
  ) {
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    var args = [
      script.path, "--output-mode", "jsonl", "--url", binding.server.baseURL, "--user",
      binding.server.username, "--job", binding.name, "--auth-mode", binding.server.auth,
    ]
    if binding.server.allowHTTP { args.append("--allow-http") }
    for (k, v) in binding.timeouts.sorted(by: { $0.key < $1.key }) {
      args += ["--" + k.replacingOccurrences(of: "_", with: "-"), String(v)]
    }
    if let resume {
      if let n = resume.number { args += ["--resume-build", String(n)] }
      if let q = resume.queueID { args += ["--resume-queue", String(q)] }
      args += ["--log-offset", String(resume.offset)]
    } else {
      if binding.branchEnabled { args += ["--param", binding.branchParameter + "=" + binding.wireBranch(branch)] }
      for p in binding.parameters { args += ["--param", p.name + "=" + p.value] }
    }
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["JENKINS_PASSWORD"] = binding.server.password
    env["PM_JENKINS_HELPER"] = helper.path
    process.environment = env
    process.standardInput = FileHandle.nullDevice
  }
  // Exposed internally for verifying exact invocation arguments without a network call.
  var invocationArguments: [String] { process.arguments ?? [] }
  public func stop() {
    lock.lock()
    defer { lock.unlock() }
    stopped = true
    if process.isRunning { process.terminate() }
  }
  public func events() -> AsyncThrowingStream<JenkinsEvent, Error> {
    AsyncThrowingStream { continuation in
      continuation.onTermination = { [weak self] _ in self?.stop() }
      DispatchQueue.global(qos: .utility).async { [self] in
        let pipe = Pipe()
        let err = Pipe()
        process.standardOutput = pipe
        process.standardError = err
        // Drain stderr concurrently, without retaining potentially sensitive content.
        err.fileHandleForReading.readabilityHandler = { handle in
          if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        defer { err.fileHandleForReading.readabilityHandler = nil }
        do {
          lock.lock()
          if stopped {
            lock.unlock()
            continuation.finish()
            return
          }
          do {
            try process.run()
            lock.unlock()
          } catch {
            lock.unlock()
            throw PMError("无法启动构建脚本")
          }
          var parser = JSONLineDecoder()
          while true {
            let data = pipe.fileHandleForReading.availableData
            if data.isEmpty { break }
            for e in try parser.append(data) { continuation.yield(e) }
          }
          process.waitUntilExit()
          try parser.finish()
          continuation.finish()
        } catch {
          stop()
          continuation.finish(throwing: error)
        }
      }
    }
  }
}
public struct JSONLineDecoder {
  private var buffer = Data()
  public init() {}
  public mutating func append(_ bytes: Data) throws -> [JenkinsEvent] {
    buffer.append(bytes)
    var out: [JenkinsEvent] = []
    while let n = buffer.firstIndex(of: 10) {
      let line = Data(buffer[..<n])
      buffer.removeSubrange(...n)
      if line.isEmpty { continue }
      do { out.append(try JSONDecoder().decode(JenkinsEvent.self, from: line)) } catch {
        throw PMError("脚本 JSON Lines 协议不兼容")
      }
    }
    if buffer.count > 32 * 1024 * 1024 { throw PMError("事件行过大") }
    return out
  }
  public func finish() throws { guard buffer.isEmpty else { throw PMError("脚本输出存在未完成事件") } }
}
public enum JenkinsResources {
  public static var script: URL? {
    // Bundle.module traps when SwiftPM's resource bundle is absent.
    // Resolve only installed resources and let callers handle a missing script.
    let fm = FileManager.default
    var candidates: [URL] = []
    if let resources = Bundle.main.resourceURL {
      candidates.append(resources.appendingPathComponent("jenkins-build.sh"))
      candidates.append(resources.appendingPathComponent("ProjectManager_PMCore.bundle/Contents/Resources/jenkins-build.sh"))
      candidates.append(resources.appendingPathComponent("ProjectManager_PMCore.resources/jenkins-build.sh"))
    }
    let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
    for root in [Bundle.main.bundleURL, executableDirectory, executableDirectory?.deletingLastPathComponent()].compactMap({ $0 }) {
      candidates.append(root.appendingPathComponent("ProjectManager_PMCore.bundle/Contents/Resources/jenkins-build.sh"))
      candidates.append(root.appendingPathComponent("ProjectManager_PMCore.resources/jenkins-build.sh"))
      candidates.append(root.appendingPathComponent("Resources/jenkins-build.sh"))
    }
    // Native SwiftPM on macOS emits a flat resource bundle beside the
    // executable or test bundle, without a Contents/Resources directory.
    #if SWIFT_PACKAGE && os(macOS)
    final class ResourceLocator {}
    let bundle = Bundle(for: ResourceLocator.self).bundleURL
    if bundle.pathExtension == "xctest" {
      candidates.append(bundle.deletingLastPathComponent().appendingPathComponent("ProjectManager_PMCore.bundle/jenkins-build.sh"))
    } else if bundle.pathExtension != "app", let executableDirectory {
      candidates.append(executableDirectory.appendingPathComponent("ProjectManager_PMCore.bundle/jenkins-build.sh"))
    }
    #endif
    return candidates.first { fm.isReadableFile(atPath: $0.path) }
  }
}
