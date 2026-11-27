import Foundation
import XCTest
@testable import PMCore

final class BrowserAutomationTests: XCTestCase {
  func testJenkinsViewFirstAndContextFallback() throws {
    let plan = try BrowserLoginPlan(target: "https://ci.example.com/jenkins/view/demo/?x=a%26b", base: "https://ci.example.com/jenkins/", type: "JENKINS", user: "admin", password: "test-secret", config: LoginConfig())
    XCTAssertEqual(plan.login, plan.target)
    let fallback = try XCTUnwrap(plan.fallbackLogin)
    XCTAssertEqual(fallback.path, "/jenkins/login")
    XCTAssertEqual(URLComponents(url: fallback, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "/jenkins/view/demo/?x=a%26b")
    XCTAssertEqual(BrowserLoginPlan.origin(fallback), BrowserLoginPlan.origin(plan.target))
    XCTAssertTrue(plan.fillScript.contains("LOGIN_REQUIRED"))
    XCTAssertTrue(plan.fillScript.contains("setTimeout"))
    XCTAssertTrue(plan.probeScript.contains("LOGIN_REJECTED"))
    XCTAssertFalse(plan.probeScript.contains("test-secret"))
  }
  func testCustomPathDisablesFallback() throws {
    var config = LoginConfig()
    config.enabled = true
    config.path = "/jenkins/custom-login"
    let plan = try BrowserLoginPlan(target: "https://ci.example.com/jenkins/view/demo/", base: "https://ci.example.com/jenkins/", type: "JENKINS", user: "admin", password: "test-secret", config: config)
    XCTAssertEqual(plan.login.path, "/jenkins/custom-login")
    XCTAssertNil(plan.fallbackLogin)
  }
  func testBrowserErrorsAreClassifiedWithoutCredentials() {
    let secret = "private-test-secret"
    let permission = BrowserAutomationDiagnostic.message(stderr: "script \(secret): Not authorized (-1743)\n", exitCode: 1)
    XCTAssertTrue(permission.contains("自动化权限"))
    XCTAssertTrue(permission.contains("-1743"))
    XCTAssertFalse(permission.contains(secret))
    let js = BrowserAutomationDiagnostic.message(stderr: "\(secret): JavaScript from Apple Events is disabled. (8)", exitCode: 1)
    XCTAssertTrue(js.contains("JavaScript"))
    XCTAssertFalse(js.contains(secret))
    XCTAssertFalse(BrowserAutomationDiagnostic.message(stderr: secret, exitCode: 1).contains(secret))
  }
}

extension BrowserAutomationTests {
  func testOrdinaryEndpointDoesNotOfferAutomaticLogin() {
    for type in ["API", "ADMIN_API", "H5", "OTHER"] {
      var endpoint = Endpoint(type: type)
      endpoint.username = "demo"
      endpoint.password = "test-secret"
      XCTAssertFalse(BrowserLoginPlan.canAutoLogin(endpoint), type)
      endpoint.login.enabled = true
      XCTAssertTrue(BrowserLoginPlan.canAutoLogin(endpoint), type)
    }
  }
  func testSupportedLoginNeedsBothCredentials() {
    for type in ["RUOYI_ADMIN", "THINKPHP_ADMIN", "XXL_JOB"] {
      var endpoint = Endpoint(type: type)
      XCTAssertFalse(BrowserLoginPlan.canAutoLogin(endpoint), type)
      endpoint.username = "demo"
      XCTAssertFalse(BrowserLoginPlan.canAutoLogin(endpoint), type)
      endpoint.password = "test-secret"
      XCTAssertTrue(BrowserLoginPlan.canAutoLogin(endpoint), type)
      endpoint.username = ""
      XCTAssertFalse(BrowserLoginPlan.canAutoLogin(endpoint), type)
    }
  }
  func testWebAddressPreservesPathQueryAndFragment() throws {
    let address = "https://example.com:8443/view/demo/?a=x%26y#/login"
    let url = try XCTUnwrap(BrowserLoginPlan.webAddress("  \(address)\n"))
    XCTAssertEqual(url.absoluteString, address)
    XCTAssertEqual(BrowserLoginPlan.webAddress("http://127.0.0.1:8080/path")?.port, 8080)
  }
  func testWebAddressRejectsUnsafeOrIncompleteAddresses() {
    for address in ["", "https://", "https:///path", "example.com/path", "file:///tmp/example", "javascript:alert(1)", "https://user:secret@example.com/"] {
      XCTAssertNil(BrowserLoginPlan.webAddress(address), address)
    }
  }
}


extension BrowserAutomationTests {
  func testSuccessfulLoginDoesNotProduceFeedback() {
    XCTAssertNil(BrowserAutomationDiagnostic.loginFailureMessage(result: "OPENED"))
    XCTAssertNil(BrowserAutomationDiagnostic.loginFailureMessage(result: "FORM_ABSENT"))
  }
  func testLoginFailuresProduceSafeActionableFeedback() throws {
    let cases = ["VERIFICATION": "人工验证", "LOGIN_REJECTED": "登录被拒绝",
                 "WRONG_ORIGIN": "其他来源", "INVALID_FORM": "登录表单",
                 "TAB_CLOSED": "标签页已关闭", "MANUAL": "手动完成"]
    for (result, expected) in cases {
      XCTAssertTrue(try XCTUnwrap(BrowserAutomationDiagnostic.loginFailureMessage(result: result)).contains(expected))
    }
    let secret = "arbitrary-private-result"
    let unknown = try XCTUnwrap(BrowserAutomationDiagnostic.loginFailureMessage(result: secret))
    XCTAssertFalse(unknown.contains(secret))
    XCTAssertTrue(unknown.contains("手动完成"))
  }
}


extension BrowserAutomationTests {
  func testEOFIsNotReportedAsAuthorizationFailure() {
    let cases = [
      ("PM_STAGE_SCRIPT_READ (-39)", "读取本地登录脚本失败"),
      ("PM_STAGE_TEST_JS (-39)", "JavaScript 检测未能读取完整返回值"),
      ("PM_STAGE_FILL_JS (-39)", "登录脚本返回数据不完整"),
      ("PM_STAGE_PROBE_JS (-39)", "登录脚本返回数据不完整"),
      ("End of file error. (-39)", "文件或返回数据读取异常"),
    ]
    for (stderr, expected) in cases {
      let message = BrowserAutomationDiagnostic.message(stderr: "fake-private-value " + stderr, exitCode: 1)
      XCTAssertTrue(message.contains(expected), message)
      XCTAssertTrue(message.contains("-39"))
      XCTAssertFalse(message.contains("未授予浏览器自动化权限"))
      XCTAssertFalse(message.contains("fake-private-value"))
      XCTAssertFalse(message.contains("PM_STAGE_"))
    }
  }
  func testLocalScriptReadFailureDoesNotSuggestBrowserPermission() {
    let message = BrowserAutomationDiagnostic.message(stderr: "PM_STAGE_SCRIPT_READ (-43)", exitCode: 1)
    XCTAssertTrue(message.contains("尚未执行浏览器自动化"))
    XCTAssertFalse(message.contains("系统设置"))
  }
}
