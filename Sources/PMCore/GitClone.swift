import Foundation

public enum GitClone {
  public static func run(
    store: ProjectStore, projectID: Int64, type: RepoType,
    onOutput: @escaping @Sendable (String) -> Void
  ) async throws {
    let (target, url) = try await store.prepareClone(projectID: projectID, type: type)
    do {
      try await Task.detached(priority: .utility) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["clone", "--progress", "--", url, target.path]
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GCM_INTERACTIVE"] = "never"
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        pipe.fileHandleForWriting.closeFile()
        while true {
          let data = pipe.fileHandleForReading.availableData
          if data.isEmpty { break }
          onOutput(String(decoding: data, as: UTF8.self))
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
          throw PMError("Git Clone 失败（退出码 \(p.terminationStatus)），检查系统凭据和日志")
        }
      }.value
      try await store.finishClone(projectID: projectID, type: type, error: nil)
    } catch {
      try? await store.finishClone(
        projectID: projectID, type: type, error: error.localizedDescription)
      throw error
    }
  }
}
