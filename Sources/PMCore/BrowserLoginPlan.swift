import Foundation

public struct BrowserLoginPlan: Sendable {
  public let target: URL, login: URL, fillScript: String, probeScript: String
  public let fallbackLogin: URL?
  public static func canAutoLogin(_ endpoint: Endpoint) -> Bool {
    !endpoint.username.isEmpty && !endpoint.password.isEmpty
      && (["RUOYI_ADMIN", "THINKPHP_ADMIN", "XXL_JOB"].contains(endpoint.type) || endpoint.login.enabled)
  }
  public static func webAddress(_ address: String) -> URL? {
    guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
      origin(url) != nil else { return nil }
    return url
  }
  public static func origin(_ u: URL) -> String? {
    guard let c = URLComponents(url: u, resolvingAgainstBaseURL: false),
      let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.password == nil
    else { return nil }
    let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    return "\(scheme)://\(h)"
      + ((c.port != nil && c.port != (scheme == "https" ? 443 : 80)) ? ":\(c.port!)" : "")
  }
  public init(
    target: String, base: String? = nil, type: String, user: String, password: String,
    config: LoginConfig
  ) throws {
    guard let targetURL = Self.webAddress(target), let expected = Self.origin(targetURL),
      let baseURL = Self.webAddress(base ?? target), Self.origin(baseURL) == expected
    else { throw PMError("浏览器地址无效或跨来源") }
    self.target = targetURL
    let selectors: (String, String, String)
    switch type {
    case "RUOYI_ADMIN":
      selectors = (
        "input[name='username'],input[autocomplete='username'],input[placeholder='账号'],input[placeholder='用户名'],input[placeholder='请输入账号'],input[placeholder='请输入用户名'],input[placeholder='账户'],input[placeholder='请输入账户'],.login-form input[type='text']:not([name='code']):not([placeholder*='验证码'])",
        "input[type='password']",
        "button[type='submit'],.login-form button.el-button--primary,.login-form button[type='button'].el-button--primary"
      )
    case "THINKPHP_ADMIN":
      selectors = (
        "input[name='username'],input[name='admin_name'],input[name='account']",
        "input[type='password']", "button[type='submit'],input[type='submit'],#login-btn,.login-btn"
      )
    case "JENKINS":
      selectors = (
        "input[name='j_username']", "input[name='j_password']",
        "button[name='Submit'],button[type='submit'],input[type='submit']"
      )
    case "XXL_JOB":
      selectors = (
        "input[name='userName'],input[name='username']",
        "input[name='password'],input[type='password']", "button[type='submit'],#loginBtn"
      )
    default: selectors = ("", "", "")
    }
    if config.enabled && !config.path.isEmpty {
      guard let u = URL(string: config.path, relativeTo: baseURL)?.absoluteURL,
        Self.origin(u) == expected
      else { throw PMError("自定义登录路径跨来源") }
      login = u
    } else {
      login = targetURL
    }
    // The configured View is visited first, preserving the existing browser session.
    // Only a recognized Jenkins login link triggers this same-origin fallback.
    if type == "JENKINS" && !(config.enabled && !config.path.isEmpty) && base != nil {
      var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
      let context = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      components?.path = (context.isEmpty ? "" : "/" + context) + "/login"
      let destination = URLComponents(url: targetURL, resolvingAgainstBaseURL: false)
      let path = destination?.percentEncodedPath ?? ""
      let from = (path.isEmpty ? "/" : path)
        + (destination?.percentEncodedQuery.map { "?" + $0 } ?? "")
      components?.queryItems = [URLQueryItem(name: "from", value: from)]
      components?.fragment = nil
      fallbackLogin = components?.url
    } else { fallbackLogin = nil }
    let a = config.enabled && !config.username.isEmpty ? config.username : selectors.0
    let b = config.enabled && !config.password.isEmpty ? config.password : selectors.1
    let c = config.enabled && !config.submit.isEmpty ? config.submit : selectors.2
    guard !a.isEmpty, !b.isEmpty, !c.isEmpty else { throw PMError("请配置登录表单选择器") }
    var whoAmI = ""
    if type == "JENKINS", base != nil {
      var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
      let context = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      components?.path = (context.isEmpty ? "" : "/" + context) + "/whoAmI/api/json"
      components?.query = nil
      components?.fragment = nil
      whoAmI = components?.url?.absoluteString ?? ""
    }
    // JSON serialization protects all literal values, including quotes/newlines, from JS injection.
    let data = try JSONEncoder().encode([
      "origin": expected, "kind": type, "whoAmI": whoAmI, "fallback": fallbackLogin == nil ? "" : "yes", "user": user, "password": password, "usernameSelector": a,
      "passwordSelector": b, "submitSelector": c,
    ])
    let probe = try JSONEncoder().encode([
      "origin": expected, "kind": type, "whoAmI": whoAmI, "usernameSelector": a, "passwordSelector": b,
    ])
    fillScript = "(function(p){" + Self.authProbe + Self.fill + "})(" + String(decoding: data, as: UTF8.self) + ")"
    probeScript =
      "(function(p){" + Self.authProbe + Self.probe + "})(" + String(decoding: probe, as: UTF8.self) + ")"
  }
  private static let authProbe = #"""
    function jenkinsAuthenticated(p){
      if(!p.whoAmI||location.origin!==p.origin)return false;
      const old=window.__pmJenkinsAuth;
      if(old?.authenticated===true)return true;
      if(!old||(!old.pending&&Date.now()-old.time>1000)){
        const state={pending:true,time:Date.now(),authenticated:false};window.__pmJenkinsAuth=state;
        fetch(p.whoAmI,{credentials:'same-origin',redirect:'error',cache:'no-store'})
          .then(r=>r.ok?r.json():null).then(j=>{state.authenticated=j?.authenticated===true&&j?.anonymous===false;})
          .catch(()=>{}).finally(()=>{state.pending=false;});
      }
      return false;
    }
    """# + "\n"
  private static let fill = #"""
    if(location.href==='about:blank')return 'WAIT';
    if(location.origin!==p.origin)return 'WRONG_ORIGIN';
    if(document.readyState!=='complete')return 'WAIT';
    const visible=e=>!!e&&e.getClientRects().length>0;
    const find=s=>Array.from(document.querySelectorAll(s)).find(visible);
    try {
      const u=find(p.usernameSelector),w=find(p.passwordSelector),b=find(p.submitSelector);
      const loggedIn=()=>Array.from(document.querySelectorAll('a[href],button[data-action="logout"]')).some(e=>{
        if(e.getAttribute('data-action')==='logout')return true;
        try{const x=new URL(e.getAttribute('href'),location.href);return x.origin===p.origin&&/\/logout\/?$/i.test(x.pathname);}catch(_){return false;}
      });
      if(window.__pmLoginSubmitted)return 'SUBMITTED';
      if(p.kind==='JENKINS'&&/\/loginError\/?$/i.test(location.pathname))return 'LOGIN_REJECTED';
      if(!u||!w||(!b&&p.kind!=='RUOYI_ADMIN')){
        if(p.kind==='JENKINS'){
          if(loggedIn()||jenkinsAuthenticated(p))return 'ALREADY';
          if(p.fallback&&Array.from(document.querySelectorAll('a[href]')).some(e=>{try{const x=new URL(e.href,location.href);return x.origin===p.origin&&/\/login\/?$/i.test(x.pathname);}catch(_){return false;}}))return 'LOGIN_REQUIRED';
        }else if(document.querySelector('a[href*="logout" i],button[data-action="logout"]'))return 'ALREADY';
        return 'WAIT';
      }
      const verify=Array.from(document.querySelectorAll('input[name*="captcha" i],input[name*="verify" i],input[name*="otp" i],input[autocomplete="one-time-code"],input[placeholder*="验证码"],iframe[src*="captcha" i]')).some(visible);
      const set=(e,v)=>{const setter=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value')?.set;if(setter)setter.call(e,v);else e.value=v;e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));};
      if(!(u instanceof HTMLInputElement)||!(w instanceof HTMLInputElement)||w.type!=='password')return 'INVALID_FORM';
      const form=w.form||u.form;
      if(form){let action=new URL(b?.getAttribute('formaction')||form.action||location.href,location.href);if(action.origin!==p.origin)return 'WRONG_ORIGIN';}
      if(u.value!==p.user)set(u,p.user);if(w.value!==p.password)set(w,p.password);if(verify)return 'VERIFICATION';
      if(!b||b.disabled)return 'WAIT';
      if(location.origin!==p.origin)return 'WRONG_ORIGIN';
      // Let the Apple Event return before any login form navigates away.
      // Never submit twice in one document, even if the reply was interrupted.
      window.__pmLoginSubmitted=true;
      setTimeout(()=>{if(location.origin===p.origin&&b.isConnected)b.click();},150);
      return 'SUBMITTED';
    }catch(e){return 'INVALID_FORM';}
    """#
  private static let probe = #"""
    if(location.href==='about:blank')return 'WAIT';
    if(location.origin!==p.origin)return 'WRONG_ORIGIN';
    if(document.readyState!=='complete')return 'WAIT';
    try{const exists=s=>Array.from(document.querySelectorAll(s)).some(e=>e.getClientRects().length>0);
    if(p.kind==='JENKINS'){
      if(/\/loginError\/?$/i.test(location.pathname))return 'LOGIN_REJECTED';
      if(exists(p.usernameSelector)||exists(p.passwordSelector))return 'WAIT';
      const authenticated=Array.from(document.querySelectorAll('a[href],button[data-action="logout"]')).some(e=>{if(e.getAttribute('data-action')==='logout')return true;try{const x=new URL(e.getAttribute('href'),location.href);return x.origin===p.origin&&/\/logout\/?$/i.test(x.pathname);}catch(_){return false;}});
      return (authenticated||jenkinsAuthenticated(p))?'FORM_ABSENT':'WAIT';
    }
    if(exists(p.usernameSelector)||exists(p.passwordSelector))return 'WAIT';if(document.querySelector('a[href*="logout" i],button[data-action="logout"]'))return 'FORM_ABSENT';const route=location.pathname+location.hash;return /(?:^|[\/#])login(?:[\/?#]|$)/i.test(route)?'WAIT':'FORM_ABSENT';}catch(e){return 'INVALID_FORM';}
    """#
}

// Never echo osascript stderr: it can contain portions of the credential-bearing JavaScript.
public enum BrowserAutomationDiagnostic {
  /// Browser result codes are controlled by the adapter; never echo arbitrary output.
  public static func loginFailureMessage(result: String) -> String? {
    switch result {
    case "OPENED", "FORM_ABSENT": return nil
    case "VERIFICATION": return "请在浏览器完成验证码或其他人工验证。"
    case "LOGIN_REJECTED": return "登录被拒绝，请检查账号、密码或登录策略。页面已保留。"
    case "WRONG_ORIGIN": return "登录页面跳转到了其他来源，已停止自动填写。"
    case "INVALID_FORM": return "无法匹配登录表单，请检查自定义登录选择器。"
    case "TAB_CLOSED": return "浏览器标签页已关闭。"
    default: return "未能确认自动登录，请在浏览器手动完成。"
    }
  }
  public static func message(stderr: String, exitCode: Int32) -> String {
    let code = stderr.range(of: #"\(-?\d+\)\s*$"#, options: .regularExpression)
      .map { String(stderr[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    let lower = stderr.lowercased()
    let reason: String
    if code == "(-1743)" || code == "(-1744)" {
      reason = "macOS 未授予浏览器自动化权限，请检查系统设置 → 隐私与安全性 → 自动化。"
    } else if lower.contains("javascript") && (lower.contains("apple events") || lower.contains("apple 事件")) {
      reason = "浏览器拒绝 Apple Events JavaScript，请开启浏览器开发者菜单中的对应权限。"
    } else if stderr.contains("PM_STAGE_SCRIPT_READ") {
      reason = "读取本地登录脚本失败，尚未执行浏览器自动化。请重试或检查应用版本。"
    } else if code == "(-39)" {
      if stderr.contains("PM_STAGE_TEST_JS") {
        reason = "浏览器 JavaScript 检测未能读取完整返回值（EOF），不代表自动化权限未开启。请在浏览器加载完成后重试。"
      } else if stderr.contains("PM_STAGE_FILL_JS") || stderr.contains("PM_STAGE_PROBE_JS") {
        reason = "浏览器登录脚本返回数据不完整（EOF），可能与页面加载或跳转有关。请查看已打开的网页，确认登录状态。"
      } else {
        reason = "自动化脚本遇到文件或返回数据读取异常（EOF），并非自动化授权错误。"
      }
    } else if code == "(-1728)" || code == "(-1719)" {
      reason = "浏览器窗口或标签页已不可用。"
    } else if code == "(-1712)" {
      reason = "浏览器响应超时。"
    } else if code == "(-2741)" || code == "(-2740)" {
      reason = "AppleScript 语法错误，请检查应用版本。"
    } else {
      reason = "浏览器自动化执行异常，请在系统设置中测试浏览器。"
    }
    return "\(reason)\n错误编号：\(code.isEmpty ? "退出状态 \(exitCode)" : code)。已打开的页面会保留；原始输出可能包含凭据，未直接显示。"
  }
}
