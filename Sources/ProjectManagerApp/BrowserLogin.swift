#if os(macOS)
  import AppKit
  import Foundation
  import PMCore

  // All browser scripts are executed in a dedicated newly created tab. Sensitive JS is passed via a private temporary file, not command arguments.
  enum BrowserLoginService {
    static func open(address: String, browser: String, plan: BrowserLoginPlan? = nil, diagnostic: Bool = false) throws
      -> String
    {
      guard let u = diagnostic ? (address == "about:blank" ? URL(string: address) : nil) : BrowserLoginPlan.webAddress(address) else {
        throw PMError("访问地址无效")
      }
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }
      func write(_ name: String, _ content: String) throws -> URL {
        let f = dir.appendingPathComponent(name)
        try Data(content.utf8).write(to: f)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
        return f
      }
      let mode = diagnostic ? "test" : (plan == nil ? "open" : "login")
      // Diagnostic/open modes have no credential script and must never read an empty file.
      var fillPath = "", probePath = ""
      if mode == "login", let plan {
        guard !plan.fillScript.isEmpty, !plan.probeScript.isEmpty else {
          throw PMError("登录脚本为空，无法执行自动登录。")
        }
        fillPath = try write("fill.js", plan.fillScript).path
        probePath = try write("probe.js", plan.probeScript).path
      }
      let script = try write("browser.applescript", browser == "SAFARI" ? safari : chrome)
      let p = Process()
      let errorFile = try write("stderr.txt", "")
      let err = try FileHandle(forWritingTo: errorFile)
      defer { try? err.close() }
      let out = Pipe()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      p.arguments = [
        script.path, (plan?.login ?? u).absoluteString, u.absoluteString, fillPath, probePath,
        mode,
        plan?.fallbackLogin?.absoluteString ?? "",
      ]
      p.standardOutput = out
      p.standardError = err
      p.standardInput = FileHandle.nullDevice
      try p.run()
      let data = out.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      guard p.terminationStatus == 0 else {
        let detail = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
        throw PMError(BrowserAutomationDiagnostic.message(stderr: detail, exitCode: p.terminationStatus))
      }
      return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // Separate AppleScript dialects; no interpolation of credentials or user-controlled script source.
    private static let chrome = #"""
      on run argv
        set startURL to item 1 of argv
        set targetURL to item 2 of argv
        set modeValue to item 5 of argv
        if modeValue is "login" then
          try
            set fillJS to read (POSIX file (item 3 of argv)) as «class utf8»
            set probeJS to read (POSIX file (item 4 of argv)) as «class utf8»
          on error number errCode
            error "PM_STAGE_SCRIPT_READ" number errCode
          end try
        end if
        set fallbackURL to item 6 of argv
        set lastError to 0
        tell application "Google Chrome"
          activate
          if (count of windows) = 0 then make new window
          set w to front window
          set t to make new tab at end of tabs of w with properties {URL:startURL}
          set active tab index of w to (count of tabs of w)
          if modeValue is "open" then return "OPENED"
          if modeValue is "test" then
            repeat 6 times
              delay 0.5
              try
                set testResult to execute t javascript "1+1"
                set lastError to 0
                if testResult is not missing value then
                  if (testResult as text) is "2" then return "TEST_OK"
                end if
              on error errText number errCode
                if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
                set lastError to errCode
              end try
            end repeat
            if lastError is not 0 then error "PM_STAGE_TEST_JS" number lastError
            return "TEST_FAILED"
          end if
          set tabID to id of t
          repeat 30 times
            delay 0.5
            set matches to every tab of w whose id is tabID
            if (count of matches) is not 1 then return "TAB_CLOSED"
            set t to item 1 of matches
            try
              set answer to execute t javascript fillJS
              set lastError to 0
            on error errText number errCode
              if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
              set lastError to errCode
              set answer to "WAIT"
            end try
            if answer is "LOGIN_REQUIRED" and fallbackURL is not "" then
              set URL of t to fallbackURL
              set fallbackURL to ""
              set answer to "WAIT"
            end if
            if answer is "ALREADY" then
              set URL of t to targetURL
              return "FORM_ABSENT"
            end if
            if answer is "SUBMITTED" then exit repeat
            if answer is not "WAIT" and answer is not missing value then return answer
          end repeat
          if answer is not "SUBMITTED" then
            if lastError is not 0 then error "PM_STAGE_FILL_JS" number lastError
            return "MANUAL"
          end if
          delay 1
          set absentCount to 0
          repeat 20 times
            delay 0.5
            set matches to every tab of w whose id is tabID
            if (count of matches) is not 1 then return "TAB_CLOSED"
            set t to item 1 of matches
            try
              set answer to execute t javascript probeJS
              set lastError to 0
            on error errText number errCode
              if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
              set lastError to errCode
              set answer to "WAIT"
            end try
            if answer is "FORM_ABSENT" then
              set absentCount to absentCount + 1
              if absentCount is greater than or equal to 3 then
                set URL of t to targetURL
                return "FORM_ABSENT"
              end if
            else
              set absentCount to 0
            end if
            if answer is "WRONG_ORIGIN" or answer is "LOGIN_REJECTED" or answer is "INVALID_FORM" then return answer
          end repeat
          if lastError is not 0 then error "PM_STAGE_PROBE_JS" number lastError
          return "MANUAL"
        end tell
      end run
      """#
    private static let safari = #"""
      on run argv
        set startURL to item 1 of argv
        set targetURL to item 2 of argv
        set modeValue to item 5 of argv
        if modeValue is "login" then
          try
            set fillJS to read (POSIX file (item 3 of argv)) as «class utf8»
            set probeJS to read (POSIX file (item 4 of argv)) as «class utf8»
          on error number errCode
            error "PM_STAGE_SCRIPT_READ" number errCode
          end try
        end if
        set fallbackURL to item 6 of argv
        set lastError to 0
        tell application "Safari"
          activate
          if (count of windows) = 0 then make new document
          set w to front window
          set t to make new tab at end of tabs of w with properties {URL:startURL}
          set current tab of w to t
          if modeValue is "open" then return "OPENED"
          if modeValue is "test" then
            repeat 6 times
              delay 0.5
              try
                set testResult to do JavaScript "1+1" in t
                set lastError to 0
                if testResult is not missing value then
                  if (testResult as text) is "2" then return "TEST_OK"
                end if
              on error errText number errCode
                if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
                set lastError to errCode
              end try
            end repeat
            if lastError is not 0 then error "PM_STAGE_TEST_JS" number lastError
            return "TEST_FAILED"
          end if
          repeat 30 times
            delay 0.5
            try
              set answer to do JavaScript fillJS in t
              set lastError to 0
            on error errText number errCode
              if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
              set lastError to errCode
              set answer to "WAIT"
            end try
            if answer is "LOGIN_REQUIRED" and fallbackURL is not "" then
              set URL of t to fallbackURL
              set fallbackURL to ""
              set answer to "WAIT"
            end if
            if answer is "ALREADY" then
              set URL of t to targetURL
              return "FORM_ABSENT"
            end if
            if answer is "SUBMITTED" then exit repeat
            if answer is not "WAIT" and answer is not missing value then return answer
          end repeat
          if answer is not "SUBMITTED" then
            if lastError is not 0 then error "PM_STAGE_FILL_JS" number lastError
            return "MANUAL"
          end if
          delay 1
          set absentCount to 0
          repeat 20 times
            delay 0.5
            try
              set answer to do JavaScript probeJS in t
              set lastError to 0
            on error errText number errCode
              if errCode is -1743 or errCode is -1744 or (errText contains "Apple Events" and errText contains "JavaScript") then error errText number errCode
              set lastError to errCode
              set answer to "WAIT"
            end try
            if answer is "FORM_ABSENT" then
              set absentCount to absentCount + 1
              if absentCount is greater than or equal to 3 then
                set URL of t to targetURL
                return "FORM_ABSENT"
              end if
            else
              set absentCount to 0
            end if
            if answer is "WRONG_ORIGIN" or answer is "LOGIN_REJECTED" or answer is "INVALID_FORM" then return answer
          end repeat
          if lastError is not 0 then error "PM_STAGE_PROBE_JS" number lastError
          return "MANUAL"
        end tell
      end run
      """#
  }
#endif
