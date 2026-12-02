import Foundation

public struct ImportResult: Sendable {
  public var draft: ProjectDraft
  public var warnings: [String]
}
public enum ScopedWebImport: String, Sendable, CaseIterable {
  case endpoints, xxlJob, jenkins
}

// Shared by the help view and parser regression tests.
public enum QuickImportExample: String, CaseIterable, Identifiable, Sendable {
  case all, git, databases, jenkins, xxlJob, endpoints
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .all: return "全量识别"
    case .git: return "Git 仓库"
    case .databases: return "数据库"
    case .jenkins: return "Jenkins"
    case .xxlJob: return "XXL-Job"
    case .endpoints: return "访问地址"
    }
  }
  public var guidance: String {
    switch self {
    case .all: return "可混合粘贴 Git、数据库、Jenkins、XXL-Job 和访问地址。全量识别须预览并确认覆盖保存。"
    case .git: return "识别所有以 -api.git 结尾的仓库；支持多个 API 和 Admin API，按实际名称动态识别。"
    case .databases: return "支持地址、账号、密码、业务库/调度库标签及 URI/JDBC。显式类型和环境优先于默认选择。Redis 可用 DB Index 指定库。"
    case .jenkins: return "仅测试环境。Job 同行可写 origin/test；多 Job 中未写分支的任务不启用分支参数。分类识别时相同根地址复用已有服务，导入的 Job 可能更新构建绑定。"
    case .xxlJob: return "填写调度中心地址及登录凭据；地址后可列出以 -api 或 -admin-api 结尾的执行器名称，保存到备注。支持测试和生产环境标题；未注明环境时使用所选默认环境。"
    case .endpoints: return "API 地址可单独填写；管理后台可附账号、密码。明确标题可减少类型推测。"
    }
  }
  public var text: String {
    switch self {
    case .all:
      return (["""
        #Git
        https://git.example.com/team/demo-api.git
        https://git.example.com/team/demo-admin-api.git
        """, Self.databases.text, Self.jenkins.text, Self.xxlJob.text, Self.endpoints.text]).joined(separator: "\n\n")
    case .git:
      return "#Git\nhttps://git.example.com/team/demo-api.git\nhttps://git.example.com/team/demo-admin-api.git"
    case .databases:
      return """
        #测试 MySQL
        192.0.2.10:53306
        reader
        demo-password
        业务库 demo
        调度库 demo_xxl_job

        #测试 Redis
        cache.example.com:6379
        DB Index: 2
        密码: demo-redis-password

        #生产 MongoDB
        mongo.example.com:27017/demo
        username: reader
        password: demo-mongo-password
        authSource: admin

        #生产 ClickHouse
        jdbc:clickhouse://ck.example.com:8123/demo
        username: default
        password: demo-ck-password
        """
    case .jenkins:
      return """
        #测试 Jenkins
        http://ci.example.com:8082/view/demo/
        demo-api origin/test
        demo-admin-api
        admin
        demo-ci-password
        """
    case .xxlJob:
      return """
        #测试 XXL-Job
        https://jobs.example.com/xxl-job-admin/
        admin
        demo-job-password
        """
    case .endpoints:
      return """
        #测试 API
        https://demo-test-api.example.com

        #测试 Admin API
        https://demo-test-admin-api.example.com

        #生产 若依
        https://demo-admin-ui.example.com/#/login
        username: admin
        password: demo-web-password
        """
    }
  }
  public var formats: [QuickImportFormat] {
    let standard = QuickImportFormat(id: "standard", title: "完整示例", text: text, note: guidance)
    switch self {
    case .all: return [standard,
      .init(id: "mixed", title: "无标题混合识别", text: "git@git.example.com:team/demo-api.git\nhttps://demo-api.example.com\nhttps://jobs.example.com/xxl-job-admin/\nusername: admin\npassword: demo-job-password\nmysql://reader:demo-password@db.example.com:3306/demo", note: "依据 Git 后缀、URL 路径、域名和数据库协议识别。"),
      .init(id: "env", title: "环境标题及覆盖", text: "项目名称: Demo\n#生产环境\n#MySQL\n192.0.2.10:53306/demo\nusername: reader\npassword: demo-password\n#测试 API\nhttps://demo-test-api.example.com\n#H5\nhttps://demo-h5.example.com\n环境: test", note: "独立环境标题影响后续资源；类型标题指定当前块，环境字段优先。")]
    case .git: return [standard,
      .init(id: "ssh", title: "SSH / SCP 地址", text: "#Git 仓库\nssh://git@git.example.com/team/demo-api.git\ngit@git.example.com:team/demo-admin-api.git", note: "支持同类型的不同名称仓库；重复地址或同名冲突提示核对。")]
    case .databases: return [standard,
      .init(id: "mysql", title: "MySQL · 多库标签", text: "#mysql\n192.0.2.10:53306\nreader\ndemo@Password#3\n业务库 demo\n调度库 demo_xxl_job", note: "显式标题指定非标准端口类型，完整保留 IPv4 与中文库名标签。"),
      .init(id: "bare", title: "裸 IP / 默认端口", text: "#MySQL\n192.0.2.10\nreader\ndemo-password", note: "使用 MySQL 默认 3306 并提示核对。"),
      .init(id: "fields", title: "键值对 · IPv6 / 分离端口", text: "【生产】 MySQL\npassword: demo@Password#3\nport=53306\n数据库=main, analytics\n用户名: reader\nhost=[2001:db8::1]", note: "字段可乱序；库名可用逗号、中文逗号、顿号分隔。"),
      .init(id: "inline", title: "同行字段 / 多连接", text: "MySQL: db.example.com:53306; user=reader; password=demo-password; database=main\ndb2.example.com:53306; user=reader; password=other-password; database=other", note: "分号或 Tab 后接字段标签时分割字段，新地址开启下一条连接。"),
      .init(id: "uri", title: "URI · 四类数据库", text: "#生产环境\nmysql://reader:a%40b@db.example.com:3306/demo\nredis://:s%23x@cache.example.com:6379/12\nmongodb://reader:p%2Bq@mongo.example.com:27017/demo?authSource=admin\nclickhouse://reader:demo-password@ck.example.com:8123/default", note: "URI 凭据按百分号解码，普通文本密码不解码。"),
      .init(id: "redis", title: "Redis · Index / 单行密码", text: "#Redis (DB Index: 2)\ncache.example.com:56379\ndemo-redis-password\n#生产 Redis\ncache2.example.com:6379/4\npassword: demo-redis-password", note: "Index 字段优先，其次 database 字段、路径、标题 Index；单行无标签凭据作为密码。"),
      .init(id: "clickhouse", title: "ClickHouse · JDBC 导出", text: "#ClickHouse\njdbc:clickhouse://ck.example.com:8123/?clickhouse_setting_network_compression_method=lz4\nck.example.com:8123\nmain\ndefault demo-password", note: "相邻同主机端口 JDBC 与裸地址在凭据前合并；完整 JDBC 原文保留。"),
      .init(id: "http", title: "ClickHouse · HTTP 地址", text: "#生产 ClickHouse\nhttp://ck.example.com:8123/main\nusername: reader\npassword: demo-password", note: "支持 HTTP/HTTPS 地址及协议字段。"),
      .init(id: "fallback", title: "仅数据库分类 · 默认类型", text: "192.0.2.10:53306\nreader\ndemo-password", note: "仅数据库分类使用所选默认类型 MYSQL 兜底；全量请加 #MySQL。")]
    case .jenkins: return [standard,
      .init(id: "multiple-no-branch", title: "多 Job · 无分支", text: "#测试 Jenkins\nhttp://ci.example.com:8082/view/demo/\ndemo-api\ndemo-admin-api\ndemo-agent-api\nadmin\nexample#P=Q&,R@7#", note: "每行一个 Job，最后两行为账号和密码；全部不传分支参数。"),
      .init(id: "labeled", title: "单 Job · 显式参数名", text: "#Jenkins 服务\nhttps://ci.example.com/view/demo/\nJob Name: folder/demo-api\n分支: origin/test\n分支参数名: git_branch\n账号: admin\n密码: demo-ci-password", note: "显式参数名优先；否则 origin/ 推测 git_branch，普通分支推测 BRANCH。"),
      .init(id: "separate", title: "多 Job · 分支分行", text: "#Jenkins\nhttps://ci.example.com/view/demo/\ndemo-api\norigin/test\ndemo-admin-api\ntest\nadmin\ndemo-ci-password", note: "Job 后可独立一行分支。"),
      .init(id: "no-branch", title: "单 Job · 不传分支", text: "#Jenkins\nhttps://ci.example.com/view/demo/\nJob Name: demo-admin-api\n分支: none\nusername: admin\npassword: demo-ci-password", note: "none 禁用分支；单 Job 省略则保留已有配置，多 Job 省略表示禁用。"),
      .init(id: "fallback", title: "仅 Jenkins 分类 · 无标题", text: "http://ci.example.com:8082\ndemo-api\ntest\nadmin\ndemo-ci-password", note: "分类识别可将未知网页归为 Jenkins；全量请加 #Jenkins。")]
    case .xxlJob: return [standard,
      .init(id: "prod", title: "生产 · 路径推断", text: "#生产环境\nhttps://jobs.example.com/xxl-job-admin/\n账号: admin\n密码: demo-job-password", note: "URL 路径含 /xxl-job-admin 自动推断。"),
      .init(id: "fallback", title: "仅 XXL-Job 分类 · 无标题", text: "https://tasks.example.com:8080/\noperator\ndemo-job-password", note: "分类默认类型只用于未知网页，不覆盖已识别的 API 等。")]
    case .endpoints: return [standard,
      .init(id: "inferred", title: "域名推断 · 五类网页", text: "https://demo-test-admin-api.example.com\nhttps://demo-test-admin-ui.example.com\nadmin\ndemo-web-password\nhttps://demo-test-admin.example.com\nadmin\ndemo-php-password\nhttps://demo-test-api.example.com\nhttps://demo-test-h5.example.com", note: "匹配顺序：-admin-api、-test-admin-ui、-test-admin、-api、-h5；域名中的 test 不改变环境。"),
      .init(id: "explicit", title: "明确标题 · 普通网页", text: "#生产 ThinkPHP\nhttps://console.example.com/#/login\nusername: admin\npassword: demo-php-password\n#访问地址\nhttps://docs.example.com\nenvironment: test\n备注: 项目文档", note: "未知普通网页归 OTHER；明确标题指定后台类型，环境字段覆盖标题。")]
    }
  }
  public var rules: String {
    let detail: String
    switch self {
    case .all: detail = "全量默认 TEST。项目名称/项目名/project name 仅在当前名称为空时采用；自定义资源保留，不自动生成。混合识别须预览并确认覆盖。"
    case .git: detail = "标题：Git、Git 地址/Git 仓库/Git URL/Git repo、代码仓库、仓库地址。仅 -api.git 后缀；-admin-api.git 分类为 Admin API，其他为 API；同类支持多个不同名称。Git 凭据不导入。"
    case .databases: detail = "标题：MySQL/MySQL 数据库/MySQL 连接、Redis/Redis 数据库/Redis 连接、MongoDB/Mongo、ClickHouse/CH。URI 协议优先于冲突标题。未标类型按主机名或端口推断：3306、6379、27017、8123/9000；分类才使用默认类型兜底。默认端口依次 3306、6379、27017、8123。地址：地址/访问地址/连接地址/url/uri；主机：host/hostname/主机/ip/服务器；端口：port/端口；库名：database/dbname/db/数据库/库名、业务库/调度库/业务数据库/调度数据库；Index：DB Index/index/库索引；authSource、protocol/协议。ClickHouse JDBC 原文保留；其他 URI 扩展参数不保证导入。MongoDB SRV 不支持完整导入，Redis TLS 未纳入资源字段。"
    case .jenkins: detail = "标题：Jenkins/Jenkins 地址/Jenkins 服务。路径 /view/、/jenkins 或主机含 jenkins 可推断；/view/ 前为根地址。Job：Job Name/job/任务名称/构建任务/构建项目；分支：git_branch/branch/分支/构建分支；参数名：branch_parameter/分支参数名。无标签 Job 必须匹配 -api 或 -admin-api；分支词 origin/…、test、master、main、develop、dev、none、无、无分支。默认构建仍为 test，仅测试环境。"
    case .xxlJob: detail = "标题：XXL-Job/XXL-Job-admin、任务管理器、任务调度、调度中心。路径 /xxl-job-admin 优先推断。支持 HTTP(S) 及账号密码，分类可选默认环境。"
    case .endpoints: detail = "标题：访问地址/访问链接/网站/URL(s)/endpoint(s)/web、API/业务API、Admin API/管理API、H5、若依/若依后台/若依管理后台/RuoYi/RuoYi-Vue-Plus、诺依/诺依后台、ThinkPHP/ThinkPHP后台/PHP Think。明确后台标题优先；无标题未知网页为 OTHER；XXL-Job、Jenkins 特征优先于域名。备注：备注/remark；HTTP(S) 网页不接受内嵌凭据。"
    }
    return detail + "\n\n" + "标题支持 #、Markdown 粗体、【】/[]、编号及同行地址；环境：测试/测试环境/test/uat、生产/生产环境/线上/prod/production；环境/env/environment 字段优先。空行不结束资源；新标题或新地址分块。字段分隔符 :、：、=；账号：账号/帐号/账户/用户名/登录名/用户/username/user/login/uid；密码：密码/口令/password/passwd/pwd/pass。地址形、标题形密码建议显式标注；同行分号、Tab 后接字段标签可能有歧义。"
  }
}

public struct QuickImportFormat: Identifiable, Sendable {
  public let id: String
  public let title: String
  public let text: String
  public let note: String
}

public enum ImportParser {
  public static func canonicalRoot(_ raw: String) throws -> String {
    guard var c = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = c.host,
      !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil
    else { throw PMError("Jenkins 根地址无效") }
    c.scheme = scheme
    c.host = host.lowercased()
    if (scheme == "http" && c.port == 80) || (scheme == "https" && c.port == 443) { c.port = nil }
    while c.percentEncodedPath.hasSuffix("/") { c.percentEncodedPath.removeLast() }
    guard let s = c.string else { throw PMError("Jenkins 地址无效") }
    return s
  }
  // The lexer separates structural syntax from credential values. No network or AI calls.
  private static func trim(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private static func match(_ s: String, _ pattern: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
      let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    else { return nil }
    return (0..<m.numberOfRanges).map { i in
      Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
    }
  }
  private struct Context {
    var kind = ""
    var environment = "TEST"
    var index: Int? = nil
  }
  private struct Block {
    var context: Context
    var line: Int
    var address = ""
    var fields: [String: String] = [:]
    var loose: [(Int, String)] = []
    var schemas: [Schema] = []
    var hasContent: Bool {
      !address.isEmpty || !fields.isEmpty || !loose.isEmpty || !schemas.isEmpty
    }
  }
  private static let dbTypes = ["MYSQL", "REDIS", "MONGODB", "CLICKHOUSE"]
  private static let fieldPattern =
    #"^(账号|帐号|账户|用户名|登录名|用户|username|user|login|uid|密码|口令|password|passwd|pwd|pass|地址|访问地址|连接地址|url|uri|host|hostname|主机|ip|服务器|port|端口|database|dbname|db|数据库|库名|db\s*index|index|库索引|业务数据库|调度数据库|业务库|调度库|authsource|protocol|协议|环境|environment|env|项目名称|项目名|project\s*name|备注|remark|job\s*name|job|任务名称|构建任务|构建项目|git[_ -]?branch|branch|分支|构建分支|分支参数名|branch[_ ]?parameter)\s*[:：=]\s?([\s\S]*)$"#
  private static func field(_ s: String) -> (String, String)? {
    guard let m = match(s, fieldPattern) else { return nil }
    let k = m[1].lowercased().replacingOccurrences(of: " ", with: "")
    let key: String
    switch k {
    case "账号", "帐号", "账户", "用户名", "登录名", "用户", "username", "user", "login", "uid": key = "user"
    case "密码", "口令", "password", "passwd", "pwd", "pass": key = "pass"
    case "地址", "访问地址", "连接地址", "url", "uri": key = "address"
    case "host", "hostname", "主机", "ip", "服务器": key = "host"
    case "port", "端口": key = "port"
    case "database", "dbname", "db", "数据库", "库名": key = "database"
    case "dbindex", "index", "库索引": key = "index"
    case "业务数据库", "业务库": key = "业务库"
    case "调度数据库", "调度库": key = "调度库"
    case "协议", "protocol": key = "protocol"
    case "环境", "environment", "env": key = "environment"
    case "项目名称", "项目名", "projectname": key = "project"
    case "备注", "remark": key = "remark"
    case "jobname", "job", "任务名称", "构建任务", "构建项目": key = "job"
    case "git_branch", "git-branch", "gitbranch": key = "git_branch"
    case "branch", "分支", "构建分支": key = "branch"
    case "分支参数名", "branch_parameter", "branchparameter": key = "branch_parameter"
    default: key = k
    }
    return (key, m[2])
  }
  private static func header(_ s: String, environment: String) -> (Context, String)? {
    // Recognize a constrained set of headings, not arbitrary # prefixed passwords.
    var h = trim(s).replacingOccurrences(of: #"^[#*\s]+"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"[*]+$"#, with: "", options: .regularExpression)
    // A complete IPv4 is an address, never a numbered heading.
    if literalIPv4Host(h) != nil { return nil }
    h = h.replacingOccurrences(of: #"^\d+[.)、]\s*"#, with: "", options: .regularExpression)
    h = h.replacingOccurrences(
      of: #"^[【\[]([^】\]]+)[】\]]\s*"#, with: "$1 ", options: .regularExpression)
    if let m = match(h, #"^(.+?)\s*[（(](生产|生产环境|线上|prod|production|测试|test)[）)]\s*(.*)$"#) {
      h = m[2] + " " + m[1] + m[3]
    }
    guard match(h, #"^(?:jdbc:)?[a-z][a-z0-9+.-]*://"#) == nil else { return nil }
    guard
      let m = match(
        h,
        #"^(?:(生产环境|生产|线上|prod(?:uction)?|测试环境|测试|test|uat)\s*[-_ /：:]?\s*)?(git(?:\s*(?:地址|仓库|url|repo(?:sitory)?))?|代码仓库|仓库地址|访问地址|访问链接|网站|urls?|endpoints?|web|jenkins(?:\s*(?:地址|服务))?|xxl[-_ ]?job(?:[-_ ]?admin)?|任务管理器|任务调度|调度中心|mysql(?:\s*(?:数据库|连接))?|redis(?:\s*(?:数据库|连接))?|mongodb|mongo|clickhouse|ch|ruoyi(?:[-_ ]?vue[-_ ]?plus)?|若依(?:管理后台|后台)?|诺依(?:后台)?|thinkphp(?:后台)?|php\s*think|管理api|admin[-_ ]?api|业务api|api|h5)(?:\s*[（(]\s*(?:database|db\s*index|db|index)\s*[:：=]\s*(\d+)\s*[）)])?\s*(?:[:：=]\s*(.*))?$"#
      )
    else { return nil }
    let rawKind = m[2].lowercased().replacingOccurrences(of: " ", with: "")
    let kind: String
    if rawKind.hasPrefix("git") || ["代码仓库", "仓库地址"].contains(rawKind) {
      kind = "GIT"
    } else if rawKind.hasPrefix("mysql") {
      kind = "MYSQL"
    } else if rawKind.hasPrefix("redis") {
      kind = "REDIS"
    } else if rawKind.hasPrefix("mongo") {
      kind = "MONGODB"
    } else if ["clickhouse", "ch"].contains(rawKind) {
      kind = "CLICKHOUSE"
    } else if rawKind.hasPrefix("jenkins") {
      kind = "JENKINS"
    } else if rawKind.hasPrefix("xxl") || ["任务管理器", "任务调度", "调度中心"].contains(rawKind) {
      kind = "XXL_JOB"
    } else if rawKind.hasPrefix("ruoyi") || rawKind.hasPrefix("若依") || rawKind.hasPrefix("诺依") {
      kind = "RUOYI_ADMIN"
    } else if rawKind.hasPrefix("thinkphp") || rawKind == "phpthink" {
      kind = "THINKPHP_ADMIN"
    } else if ["admin-api", "admin_api", "adminapi", "管理api"].contains(rawKind) {
      kind = "ADMIN_API"
    } else if ["api", "业务api"].contains(rawKind) {
      kind = "API"
    } else if rawKind == "h5" {
      kind = "H5"
    } else {
      kind = "WEB"
    }
    let env = m[1].isEmpty ? environment : (isProduction(m[1]) ? "PROD" : "TEST")
    return (Context(kind: kind, environment: env, index: Int(m[3])), m[4])
  }
  private static func isProduction(_ s: String) -> Bool {
    ["生产", "生产环境", "线上", "prod", "production"].contains(trim(s).lowercased())
  }
  private static func environment(_ s: String) -> String? {
    let v = trim(s).trimmingCharacters(in: CharacterSet(charactersIn: "#* :：[]【】")).lowercased()
    if isProduction(v) { return "PROD" }
    if ["test", "测试", "测试环境", "uat"].contains(v) { return "TEST" }
    return nil
  }
  private static func webURL(_ s: String) -> URLComponents? {
    guard !s.contains(where: { $0.isWhitespace }), let c = URLComponents(string: s),
      let scheme = c.scheme?.lowercased(),
      ["http", "https"].contains(scheme), let host = c.host, !host.isEmpty
    else { return nil }
    return c
  }
  private static func isGit(_ s: String) -> Bool {
    let v = s.lowercased()
    return ((v.hasSuffix(".git") || webURL(s)?.path.lowercased().hasSuffix(".git") == true) && (v.contains("://") || v.contains(":")))
      || v.hasPrefix("ssh://") || v.hasPrefix("git://")
      || match(s, #"^[^\s@:/]+@[^\s:/]+:[^\s]+$"#) != nil
  }
  private static func endpointType(_ raw: String) -> String {
    let c = webURL(raw)
    let h = c?.host?.lowercased() ?? ""
    let p = c?.path.lowercased() ?? ""
    if p.contains("/xxl-job-admin") { return "XXL_JOB" }
    if p.contains("/view/") || p.contains("/jenkins") || h.contains("jenkins") { return "JENKINS" }
    for (suffix, type) in [
      ("-admin-api", "ADMIN_API"), ("-test-admin-ui", "RUOYI_ADMIN"),
      ("-test-admin", "THINKPHP_ADMIN"), ("-api", "API"), ("-h5", "H5"),
    ] where h.contains(suffix) { return type }
    return "OTHER"
  }
  private static func dbType(_ c: URLComponents) -> String? {
    let scheme = c.scheme?.lowercased() ?? ""
    if ["mysql", "mariadb"].contains(scheme) { return "MYSQL" }
    if ["redis", "rediss"].contains(scheme) { return "REDIS" }
    if scheme == "mongodb" || scheme == "mongodb+srv" { return "MONGODB" }
    if scheme == "clickhouse" { return "CLICKHOUSE" }
    // Conventional ports are hints, not a guess for arbitrary addresses.
    let host = c.host?.lowercased() ?? ""
    let tokens = host.components(separatedBy: CharacterSet(charactersIn: ".-_"))
    if tokens.contains("mysql") || tokens.contains("mariadb") { return "MYSQL" }
    if tokens.contains("redis") { return "REDIS" }
    if tokens.contains("mongodb") || tokens.contains("mongo") { return "MONGODB" }
    if tokens.contains("clickhouse") { return "CLICKHOUSE" }
    switch c.port {
    case 3306: return "MYSQL"
    case 6379: return "REDIS"
    case 27017: return "MONGODB"
    case 8123, 9000: return "CLICKHOUSE"
    default: return nil
    }
  }
  // Preserve the literal four-part numeric host instead of relying on Foundation's
  // platform-specific URL host representation. This is lexical, not IP validation:
  // legacy numeric host strings remain editable, and the port/path are still parsed
  // and validated by the existing URLComponents logic.
  private static func literalIPv4Host(_ raw: String) -> String? {
    match(raw, #"^(?:(?:jdbc:)?[a-z][a-z0-9+.-]*://)?(?:[^/?#@\s]*@)?([0-9]+(?:\.[0-9]+){3})(?=[:/?#]|$)"#)?[1]
  }
  private static func bareIPv4(_ raw: String) -> Bool {
    literalIPv4Host(raw) == raw
  }
  private static func structuralAddress(_ raw: String) -> String {
    // Preserve the entire literal address before any list-marker processing.
    if literalIPv4Host(raw) != nil { return raw }
    return raw.replacingOccurrences(
      of: #"^(?:[-*]\s+|\d+[)、]\s*|\d+\.\s+|\d+\.(?=(?:jdbc:)?[A-Za-z][A-Za-z0-9+.-]*://))"#,
      with: "", options: .regularExpression)
  }
  private static func dbAddress(_ s: String) -> URLComponents? {
    guard !s.contains(where: { $0.isWhitespace }) else { return nil }
    let v = s.lowercased().hasPrefix("jdbc:") ? String(s.dropFirst(5)) : s
    guard let c = URLComponents(string: v.contains("://") ? v : "tcp://" + v),
      let host = c.host, !host.isEmpty, !host.contains(" "),
      c.port != nil
        || ["mysql", "mariadb", "redis", "rediss", "mongodb", "clickhouse"].contains(
          c.scheme?.lowercased() ?? "")
    else { return nil }
    return c
  }
  public static func parse(_ text: String, preserving old: ProjectDraft = ProjectDraft()) -> ImportResult {
    parse(text, preserving: old, defaultDatabaseType: nil, defaultEnvironment: "TEST")
  }

  /// Database-only import. The caller appends these candidates after preview; no existing resources are replaced.
  /// The chosen type is a fallback for unlabelled nonstandard ports, not an override of explicit types.
  public static func parseDatabases(_ text: String, projectName: String,
                                    defaultType: String = "MYSQL", environment: String = "TEST") -> ImportResult {
    var seed = ProjectDraft()
    seed.name = projectName
    let type = defaultType.uppercased()
    let result = parse(text, preserving: seed,
                       defaultDatabaseType: dbTypes.contains(type) ? type : "MYSQL",
                       defaultEnvironment: environment == "PROD" ? "PROD" : "TEST")
    var draft = ProjectDraft()
    draft.name = projectName
    draft.databases = result.draft.databases
    draft.fillMissingDatabaseNames()
    var warnings = result.warnings
    if !result.draft.git.isEmpty || !result.draft.endpoints.isEmpty || !result.draft.servers.isEmpty {
      warnings.append("已忽略非数据库资源；现有项目配置不受影响")
    }
    return ImportResult(draft: draft, warnings: warnings)
  }

  /// Scoped imports never replace unrelated project resources.
  public static func parseWebResources(_ text: String, projectName: String,
                                       scope: ScopedWebImport, environment: String = "TEST",
                                       repositoryIdentity: [RepoType: String] = [:]) -> ImportResult {
    var seed = ProjectDraft()
    seed.name = projectName
    if scope == .jenkins { seed.repositoryNames = repositoryIdentity }
    let fallback = scope == .jenkins ? "JENKINS" : scope == .xxlJob ? "XXL_JOB" : nil
    let result = parse(text, preserving: seed, defaultDatabaseType: nil,
                       defaultEnvironment: environment == "PROD" ? "PROD" : "TEST", defaultWebKind: fallback)
    var draft = ProjectDraft()
    draft.name = projectName
    if scope == .jenkins { draft.servers = result.draft.servers }
    else { draft.endpoints = result.draft.endpoints.filter { $0.isXXLJob == (scope == .xxlJob) } }
    var warnings = result.warnings
    if !result.draft.git.isEmpty || !result.draft.databases.isEmpty ||
      result.draft.endpoints.count != draft.endpoints.count || result.draft.servers.count != draft.servers.count {
      warnings.append("已忽略其他分类资源；现有项目配置不受影响")
    }
    return ImportResult(draft: draft, warnings: warnings)
  }

  /// Apply scoped web candidates to a draft. Existing Jenkins roots keep their settings;
  /// imported Job candidates are staged only once per repository type.
  public static func appendWebResources(_ result: ImportResult, to draft: inout ProjectDraft,
                                        scope: ScopedWebImport) -> [String] {
    guard scope == .jenkins else {
      draft.endpoints += result.draft.endpoints.filter { $0.isXXLJob == (scope == .xxlJob) }
      return []
    }
    var warnings: [String] = []
    for incoming in result.draft.servers {
      let root = (try? canonicalRoot(incoming.baseURL)) ?? incoming.baseURL
      let existing = draft.servers.firstIndex { ((try? canonicalRoot($0.baseURL)) ?? $0.baseURL) == root }
      var server = existing.map { draft.servers[$0] } ?? incoming
      if existing == nil { server.importedJobs = [] }
      else { warnings.append("同根地址 Jenkins 服务已存在：保留原服务配置，仅合并本次 Job") }
      for original in incoming.importedJobs {
        var job = original
        if let category = RepoType.match(job.name), draft.repositoryIdentity.keys.contains(where: { $0.category == category }) {
          let exact = RepoType.matching(name: job.name, in: draft.repositoryIdentity)
          // Preserve independent named Jobs unless an exact Git identity exists.
          if let exact { job.type = exact }
          else if job.type.map({ draft.repositoryIdentity[$0] != nil }) == true { /* Keep batch alias mapping. */ }
          else if job.type?.repositoryName == nil {
            job.type = RepoType.jobSlot(name: job.name, git: draft.repositoryIdentity)
              ?? job.name.split(separator: "/").last.flatMap { RepoType.named(String($0)) }
          }
          if job.type == nil { warnings.append("Jenkins Job 无法唯一匹配仓库，请手动选择") }
        }
        // An identical staged Job may be refreshed; a different staged Job for the same slot is not silently replaced.
        if let index = server.importedJobs.firstIndex(where: { $0.name == job.name }) {
          var updated = job
          if job.preserveBranchWhenMissing {
            let previous = server.importedJobs[index]
            updated.branchEnabled = previous.branchEnabled
            updated.branchParameter = previous.branchParameter
            updated.branchPrefix = previous.branchPrefix
          }
          server.importedJobs[index] = updated
          continue
        }
        if let type = job.type, server.importedJobs.contains(where: { $0.type == type }) ||
          draft.servers.contains(where: { $0.id != server.id && $0.importedJobs.contains(where: { $0.type == type }) }) {
          warnings.append("已有待保存的同类型 Job，未重复添加；请在 Jenkins 表单手动调整")
          continue
        }
        server.importedJobs.append(job)
      }
      if let existing { draft.servers[existing] = server }
      else { draft.servers.append(server) }
    }
    return warnings
  }

  private static func parse(_ text: String, preserving old: ProjectDraft,
                            defaultDatabaseType: String?, defaultEnvironment: String,
                            defaultWebKind: String? = nil) -> ImportResult {
    var d = ProjectDraft()
    d.name = old.name
    d.folder = old.folder
    d.remark = old.remark
    d.resources = old.resources
    d.manualGitPaths = old.manualGitPaths
    d.repositoryNames = old.repositoryNames
    var warnings: [String] = []
    var gitCandidates: [(Int, String)] = []
    var globalEnv = defaultEnvironment
    var context = Context(environment: defaultEnvironment)
    var block = Block(context: context, line: 1)
    func warn(_ line: Int, _ message: String) { warnings.append("第 \(line) 行：\(message)") }
    func flush() {
      let b = block
      block = Block(context: context, line: b.line)
      guard b.hasContent else { return }
      let f = b.fields
      var addr = trim(b.address)
      if addr.isEmpty, let host = f["host"] {
        let h = trim(host)
        let port = trim(f["port"] ?? "")
        addr =
          (h.contains(":") && !h.hasPrefix("[") && !h.contains("://") ? "[\(h)]" : h)
          + (port.isEmpty ? "" : ":\(port)")
      }
      let originalNumericHost = literalIPv4Host(addr)
      if !addr.isEmpty, !addr.lowercased().hasPrefix("jdbc:"), let port = f["port"],
        let u = URLComponents(string: addr.contains("://") ? addr : "tcp://" + addr), u.port == nil,
        let p = Int(trim(port))
      {
        var c = u
        c.port = p
        addr = c.string ?? addr
      }
      let env = f["environment"].flatMap(environment) ?? b.context.environment
      if f["environment"] != nil && f["environment"].flatMap(environment) == nil {
        warn(b.line, "环境无法识别，请确认测试或生产")
      }
      var kind = b.context.kind
      // A bare IPv4 in a database-only import has an explicit type fallback.
      // Default port selection remains in the database branch below.
      if kind.isEmpty, bareIPv4(addr), let fallback = defaultDatabaseType { kind = fallback }
      let inferred = dbAddress(addr)
      if let c = inferred,
        ["mysql", "mariadb", "redis", "rediss", "mongodb", "mongodb+srv", "clickhouse"].contains(
          c.scheme?.lowercased() ?? ""), let explicit = dbType(c)
      {
        if dbTypes.contains(kind) && kind != explicit { warn(b.line, "数据库标题与连接协议不同，按连接协议识别，请核对") }
        kind = explicit
      }
      if kind == "GIT", !isGit(addr), webURL(addr) != nil, endpointType(addr) != "OTHER",
        RepoType.match(webURL(addr)?.path ?? "") == nil
      {
        kind = "WEB"
        warn(b.line, "Git 区发现网页地址，按访问地址识别，请核对")
      }
      if isGit(addr) || kind == "GIT" {
        // Only repository URLs ending in -api.git or -admin-api.git are imported.
        // A heading never overrides this suffix rule; ignore other repositories entirely.
        guard isGit(addr), addr.lowercased().hasSuffix(".git"),
          RepoType.name(from: addr) != nil else { return }
        gitCandidates.append((b.line, addr))
        if !b.loose.isEmpty || f["user"] != nil || f["pass"] != nil {
          warn(b.line, "Git 额外凭据未导入，使用系统 Git 凭据")
        }
        if !b.schemas.isEmpty
          || f.keys.contains(where: { !["user", "pass", "address"].contains($0) })
        {
          warn(b.line, "Git 区含额外字段，请核对原文")
        }
        return
      }
      if dbTypes.contains(kind), webURL(addr) != nil, kind != "CLICKHOUSE" {
        kind = "WEB"
        warn(b.line, "数据库区出现网页地址，按访问地址识别，请核对")
      }
      if !dbTypes.contains(kind) {
        if let u = webURL(addr) {
          if kind.isEmpty || kind == "WEB" { kind = endpointType(addr) }
          if kind == "OTHER", let db = inferred, dbType(db) == "CLICKHOUSE", u.port != nil {
            kind = "CLICKHOUSE"
            warn(b.line, "根据端口推测 ClickHouse，请核对")
          } else if kind == "OTHER", let fallback = defaultWebKind, b.context.kind.isEmpty {
            kind = fallback
          }
        } else if let c = inferred, let t = dbType(c) {
          kind = t
          if c.scheme == "tcp" { warn(b.line, "根据主机名或常用端口推测 \(t)，请核对") }
        } else if kind.isEmpty, let c = inferred, c.scheme == "tcp", let fallback = defaultDatabaseType {
          kind = fallback
          warn(b.line, "非标准端口，按所选默认数据库类型 \(fallback) 识别，请核对")
        }
      }
      var user = f["user"]
      var pass = f["pass"]
      var loose = b.loose
      func fillCredentials(redis: Bool = false, expects: Bool = false) {
        if redis && user == nil && pass == nil && loose.count == 1 {
          pass = loose.removeFirst().1
        } else if !loose.isEmpty {
          if user == nil && (pass != nil || loose.count >= 2 || expects) {
            user = loose.removeFirst().1
          }
          if pass == nil && !loose.isEmpty && (user != nil || redis) {
            pass = loose.removeFirst().1
          }
        }
        if expects && (pass == nil || (!redis && user == nil)) { warn(b.line, "凭据不完整，请核对") }
      }
      if dbTypes.contains(kind) {
        let defaults = ["MYSQL": 3306, "REDIS": 6379, "MONGODB": 27017, "CLICKHOUSE": 8123]
        // A labeled host may omit a port; the default is explicit in the preview.
        var c = inferred
        if c == nil, !addr.isEmpty, !addr.contains(":"), let p = defaults[kind] {
          c = dbAddress(addr + ":\(p)")
          if c != nil { warn(b.line, "未填写端口，使用 \(kind) 常用端口 \(p)，请核对") }
        }
        guard let c, let host = c.host, let port = c.port ?? defaults[kind],
          (1...65535).contains(port),
          ["tcp", "http", "https", "mysql", "mariadb", "redis", "rediss", "mongodb", "clickhouse"]
            .contains(c.scheme?.lowercased() ?? ""), !host.contains(",")
        else {
          warn(b.line, "数据库连接地址无法解析，请手动补充")
          return
        }
        var e = DBResource()
        e.type = kind
        e.environment = env
        e.host = originalNumericHost ?? host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        e.port = port
        // URI userinfo is decoded by URLComponents according to URI syntax; raw passwords are never decoded.
        if c.fragment != nil { warn(b.line, "连接 URI 含片段或未编码的 #，请核对完整凭据") }
        if c.scheme?.lowercased() == "rediss" { warn(b.line, "Redis TLS 连接协议未纳入现有资源字段，请核对连接信息") }
        if c.user != nil || c.password != nil {
          if user == nil { user = c.user }
          if pass == nil { pass = c.password }
          warn(b.line, "连接 URI 中的凭据按 URI 编码解析，请核对")
        }
        let isClickHouseJDBC = kind == "CLICKHOUSE" && addr.lowercased().hasPrefix("jdbc:clickhouse://")
        if isClickHouseJDBC { e.jdbcURL = addr }
        if let q = c.queryItems {
          for item in q {
            if item.name.lowercased() == "authsource" {
              e.extra["authSource"] = item.value
            } else if !isClickHouseJDBC {
              warn(b.line, "连接 URI 含额外参数，请核对")
            }
          }
        }
        let path = String(c.path.drop(while: { $0 == "/" }))
        if kind == "REDIS" {
          let rawIndex = f["index"] ?? f["database"] ?? (path.isEmpty ? nil : path)
          e.index = rawIndex.flatMap { Int(trim($0)) } ?? b.context.index
          if let rawIndex, Int(trim(rawIndex)) == nil { warn(b.line, "Redis DB Index 无法识别") }
          if let n = e.index, n < 0 {
            e.index = nil
            warn(b.line, "Redis DB Index 不能为负数")
          }
        } else {
          if !path.isEmpty { e.schemas.append(Schema(name: path)) }
          e.schemas.append(contentsOf: b.schemas)
          if let names = f["database"] {
            for name in names.components(separatedBy: CharacterSet(charactersIn: ",，、"))
            where !trim(name).isEmpty { e.schemas.append(Schema(name: trim(name))) }
          }
          var seen = Set<String>()
          e.schemas = e.schemas.filter { seen.insert($0.name).inserted }
        }
        if let source = f["authsource"] { e.extra["authSource"] = trim(source) }
        if kind == "CLICKHOUSE", let scheme = c.scheme?.lowercased(),
          ["http", "https"].contains(scheme)
        {
          e.extra["protocol"] = scheme
        }
        if let p = f["protocol"] { e.extra["protocol"] = trim(p) }
        e.remark = f["remark"] ?? ""
        if kind == "CLICKHOUSE" {
          // A ClickHouse export commonly places the database before the credential pair.
          // Only consume a schema when the remaining credential shape is unambiguous.
          if e.schemas.isEmpty, user == nil, pass == nil, loose.count >= 2,
            let first = loose.first, match(trim(first.1), #"^[^\s]+$"#) != nil,
            (loose.count == 3 || (loose.count == 2 && match(trim(loose[1].1), #"^(\S+)\s+(.+)$"#) != nil))
          {
            e.schemas.append(Schema(name: trim(loose.removeFirst().1)))
          }
          if user == nil, pass == nil, loose.count == 1,
            let pair = match(trim(loose[0].1), #"^(\S+)\s+(.+)$"#)
          {
            user = pair[1]
            pass = pair[2]
            loose.removeFirst()
          }
          // A JDBC URL can also be followed by a lone schema and explicitly labeled credentials.
          if e.schemas.isEmpty, user != nil, pass != nil, loose.count == 1 {
            e.schemas.append(Schema(name: trim(loose.removeFirst().1)))
          }
        }
        fillCredentials(redis: kind == "REDIS", expects: true)
        // Only trim unlabelled ClickHouse usernames; separate passwords and explicitly
        // labelled credentials retain their original text.
        e.username = kind == "CLICKHOUSE" && f["user"] == nil && c.user == nil
          ? trim(user ?? "") : (user ?? "")
        e.password = pass ?? ""
        d.databases.append(e)
      } else if let u = webURL(addr), u.user == nil, u.password == nil {
        if kind == "JENKINS" {
          // Reserve trailing positional credentials before interpreting job/branch pairs.
          // Never treat the job name as a username merely because it follows the URL.
          var jobs: [ImportedJenkinsJob] = []
          func addJob(_ name: String, _ branch: String?, parameter: String? = nil,
            explicitNoBranch: Bool = false) {
            var j = ImportedJenkinsJob()
            j.name = trim(name)
            j.type = RepoType.match(j.name)
            if j.type == nil { warn(b.line, "Jenkins Job 类型无法确定，请选择 API 或 Admin API") }
            if explicitNoBranch { j.preserveBranchWhenMissing = false }
            if let branch {
              let value = trim(branch)
              j.preserveBranchWhenMissing = false
              j.branchEnabled = !["", "无", "无分支", "none", "false"].contains(value.lowercased())
              j.branchPrefix = j.branchEnabled && value.hasPrefix("origin/") ? "origin/" : ""
              j.branchParameter = parameter ?? (j.branchPrefix.isEmpty ? "BRANCH" : "git_branch")
              if j.branchEnabled && parameter == nil { warn(b.line, "分支参数名为推测值，请核对 Jenkins 参数定义") }
              if j.branchEnabled && !["test", "origin/test"].contains(value) { warn(b.line, "已识别分支格式；按规则每次构建仍默认 test，其他分支请在构建前临时填写") }
            }
            if !j.name.isEmpty { jobs.append(j) }
          }
          // Accept Job and branch on one line, or on consecutive lines. Never split credentials.
          func branchToken(_ value: String) -> Bool {
            match(value, #"^(?:origin/[^\s]+|test|master|main|develop|dev|none|无|无分支)$"#) != nil
          }
          func positionalJob(_ raw: String) -> (String, String?)? {
            let value = trim(raw)
            if let pair = match(value, #"^(\S+)\s+(\S+)$"#),
              RepoType.match(pair[1]) != nil, branchToken(pair[2]) {
              return (pair[1], pair[2])
            }
            if !value.contains(where: { $0.isWhitespace }), RepoType.match(value) != nil {
              return (value, nil)
            }
            return nil
          }
          if let name = f["job"] {
            let branch = f["git_branch"] ?? f["branch"]
            addJob(name, branch, parameter: f["branch_parameter"] ?? (f["git_branch"] != nil ? "git_branch" : nil))
          } else {
            let credentialCount = (user == nil ? 1 : 0) + (pass == nil ? 1 : 0)
            // Recognize only a confident positional Job prefix; generic two-line credentials remain unchanged.
            if loose.count > credentialCount,
              positionalJob(loose[0].1) != nil {
              var metadata = Array(loose.prefix(loose.count - credentialCount))
              var parsed: [(String, String?)] = []
              var valid = true
              while !metadata.isEmpty {
                guard let (job, inlineBranch) = positionalJob(metadata.removeFirst().1) else {
                  valid = false; break
                }
                var branch = inlineBranch
                if let next = metadata.first, positionalJob(next.1) == nil {
                  let v = trim(next.1)
                  if branch == nil, branchToken(v) {
                    branch = v; metadata.removeFirst()
                  } else { valid = false; break }
                }
                parsed.append((job, branch))
              }
              if valid {
                for (job, branch) in parsed {
                  let labeled = parsed.count == 1 ? (f["git_branch"] ?? f["branch"]) : nil
                  addJob(job, labeled ?? branch, parameter: f["branch_parameter"] ?? (f["git_branch"] != nil ? "git_branch" : nil),
                    explicitNoBranch: parsed.count > 1 && branch == nil)
                }
                loose.removeFirst(loose.count - credentialCount)
              } else {
                warn(b.line, "Jenkins Job、分支与凭据归属不明确，请使用 Job Name、分支、账号、密码标签")
                // Avoid saving the first two metadata lines as credentials.
                loose = []
              }
            } else if loose.count > credentialCount {
              warn(b.line, "Jenkins 额外字段无法确定，请使用 Job Name、分支标签")
              // Do not guess credentials from an ambiguous unlabelled block.
              loose = []
            }
          }
          fillCredentials(expects: true)
          var e = Server()
          e.importedJobs = jobs
          e.viewURL = addr
          e.username = user ?? ""
          e.password = pass ?? ""
          e.allowHTTP = u.scheme?.lowercased() == "http"
          let root =
            addr.range(of: "/view/", options: .caseInsensitive).map {
              String(addr[..<$0.lowerBound])
            } ?? addr
          do {
            e.baseURL = try canonicalRoot(root)
            if let saved = old.servers.first(where: { $0.baseURL == e.baseURL }) {
              e.login = saved.login
              e.browser = saved.browser
              e.auth = saved.auth
              e.allowHTTP = saved.allowHTTP
            }
            if let i = d.servers.firstIndex(where: { $0.baseURL == e.baseURL }) {
              if d.servers[i].username == e.username && d.servers[i].password == e.password {
                d.servers[i].importedJobs += e.importedJobs
                if d.servers[i].viewURL != e.viewURL { warn(b.line, "同一 Jenkins 服务有多个 View，保留首个 View，请核对") }
              } else { warn(b.line, "同一 Jenkins 服务凭据不一致，请手动核对；未合并此段任务") }
            } else { d.servers.append(e) }
          } catch { warn(b.line, "Jenkins 根地址无法识别") }
        } else {
          var executorNames: [String] = []
          if kind == "XXL_JOB" {
            // The endpoint model has no executor field. Preserve a confident prefix
            // of executor names in its remark, never in the login credential fields.
            let credentialCount = (user == nil ? 1 : 0) + (pass == nil ? 1 : 0)
            func executorName(_ raw: String) -> String? {
              let value = trim(raw)
              guard match(value, #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#) != nil,
                    RepoType.match(value) != nil else { return nil }
              return value
            }
            if loose.count > credentialCount {
              let prefix = Array(loose.prefix(loose.count - credentialCount))
              let names = prefix.compactMap { executorName($0.1) }
              if names.count == prefix.count,
                 credentialCount == 0 || !loose.suffix(credentialCount).allSatisfy({ executorName($0.1) != nil }) {
                executorNames = names
                loose.removeFirst(prefix.count)
              } else {
                // Ambiguous metadata must not become the username or password.
                if loose.allSatisfy({ executorName($0.1) != nil }) {
                  executorNames = loose.compactMap { executorName($0.1) }
                }
                warn(b.line, "XXL-Job 执行器与登录凭据归属不明确，请使用账号、密码标签")
                loose = []
              }
            } else if !loose.isEmpty, user == nil, pass == nil,
                      loose.allSatisfy({ executorName($0.1) != nil }) {
              executorNames = loose.compactMap { executorName($0.1) }
              loose = []
            }
          }
          fillCredentials(expects: ["XXL_JOB", "RUOYI_ADMIN", "THINKPHP_ADMIN"].contains(kind))
          var e = Endpoint()
          e.url = addr
          e.type = kind.isEmpty || kind == "WEB" ? endpointType(addr) : kind
          e.name = e.type
          e.environment = env
          e.username = user ?? ""
          e.password = pass ?? ""
          e.remark = f["remark"] ?? ""
          if !executorNames.isEmpty {
            let detail = "执行器：" + executorNames.joined(separator: "、")
            e.remark = [e.remark, detail].filter { !$0.isEmpty }.joined(separator: "\n")
          }
          if let saved = old.endpoints.first(where: {
            $0.url == e.url && $0.type == e.type && $0.environment == e.environment
          }) {
            e.login = saved.login
            e.browser = saved.browser
          }
          d.endpoints.append(e)
        }
      } else {
        warn(b.line, "无法判断资源类型或地址不完整，请手动补充（内容未写入日志）")
        return
      }
      for (n, _) in loose { warn(n, "未能明确归属的额外内容，请核对原文") }
      if !dbTypes.contains(kind)
        && (!b.schemas.isEmpty
          || f.keys.contains(where: {
            ["database", "index", "authsource", "protocol", "port"].contains($0)
          }))
      {
        warn(b.line, "存在不适用于网页资源的字段，请核对原文")
      }
    }
    func begin(_ ctx: Context, line: Int) {
      flush()
      context = ctx
      block = Block(context: ctx, line: line)
    }
    // Merge only two adjacent representations of the same ClickHouse connection,
    // before positional credentials begin. Never deduplicate independent JDBC URLs,
    // completed blocks, or different ports merely because their hosts match.
    func mergeClickHouseAddress(_ incoming: String) -> Bool {
      guard block.loose.isEmpty, block.schemas.isEmpty,
        block.fields["user"] == nil, block.fields["pass"] == nil,
        let current = dbAddress(block.address), let next = dbAddress(incoming)
      else { return false }
      let currentJDBC = block.address.lowercased().hasPrefix("jdbc:clickhouse://")
      let nextJDBC = incoming.lowercased().hasPrefix("jdbc:clickhouse://")
      guard currentJDBC != nextJDBC else { return false }
      let jdbc = currentJDBC ? current : next
      let bare = currentJDBC ? next : current
      guard bare.scheme == "tcp", bare.path.isEmpty || bare.path == "/",
        bare.query == nil, bare.fragment == nil, bare.user == nil, bare.password == nil,
        (literalIPv4Host(currentJDBC ? block.address : incoming) ?? jdbc.host)?.lowercased()
          == (literalIPv4Host(currentJDBC ? incoming : block.address) ?? bare.host)?.lowercased(),
        (jdbc.port ?? 8123) == bare.port
      else { return false }
      if nextJDBC { block.address = incoming }
      return true
    }
    func put(_ key: String, _ value: String, line: Int) {
      if !block.hasContent { block.line = line }
      if key == "project" {
        if old.name.isEmpty {
          d.name = trim(value)
          if d.folder.isEmpty { d.folder = d.name }
        } else if old.name != trim(value) {
          warn(line, "原文项目名称与当前项目不同，保留当前项目名称")
        }
        return
      }
      if key == "address" || key == "host" {
        if mergeClickHouseAddress(trim(value)) { return }
        if !block.address.isEmpty || block.fields["host"] != nil {
          flush()
          block.line = line
        }
        if key == "address" { block.address = trim(value) } else { block.fields[key] = trim(value) }
      } else if ["业务库", "调度库"].contains(key) {
        block.schemas.append(Schema(name: trim(value), label: key))
      } else if key == "database", block.fields[key] != nil, (block.context.kind == "MYSQL" || block.context.kind == "CLICKHOUSE" || block.address.lowercased().hasPrefix("jdbc:clickhouse://")) {
        block.fields[key] = block.fields[key]! + "," + value
      } else if block.fields[key] != nil {
        warn(line, "重复字段，请核对；保留首次识别的值")
      } else {
        block.fields[key] = value
      }
    }
    func consume(_ raw: String, line: Int) {
      let s = trim(raw)
      guard !s.isEmpty else { return }
      // Do not trim the right side of explicitly labeled credential fields.
      let leftTrimmed = String(raw.drop(while: { $0 == " " || $0 == "\t" }))
      if let (k, v) = field(leftTrimmed),
        k != "address" || header(s, environment: globalEnv) == nil
          || !context.kind.isEmpty && context.kind != "WEB" && context.kind != "GIT"
      {
        put(k, v, line: line)
        return
      }
      if let m = match(s, #"^(业务数据库|调度数据库|业务库|调度库)\s+(.+)$"#) {
        put(m[1].hasPrefix("业务") ? "业务库" : "调度库", m[2], line: line)
        return
      }
      // Bare `test` immediately after a positional Jenkins Job is a branch, not an environment heading.
      if s.lowercased() == "test", (block.context.kind == "JENKINS" || endpointType(block.address) == "JENKINS" || (defaultWebKind == "JENKINS" && block.context.kind.isEmpty && endpointType(block.address) == "OTHER")),
        let last = block.loose.last, RepoType.match(trim(last.1)) != nil {
        block.loose.append((line, raw)); return
      }
      if let env = environment(s) {
        if block.hasContent && block.fields["pass"] == nil
          && (block.loose.count == 1 || block.context.kind == "REDIS")
        {
          warn(line, "环境标题可能是未标注密码，请使用密码: 明确标注")
        }
        begin(Context(environment: env), line: line)
        globalEnv = env
        return
      }
      let candidateHeader =
        header(s, environment: globalEnv)
        ?? {
          guard
            let m = match(
              s,
              #"^(.+?)\s+((?:https?://|ssh://|git://|jdbc:|mysql://|redis://|mongodb://|clickhouse://|(?:[A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\]):\d+)[^\s]*)$"#
            ), let (ctx, _) = header(m[1], environment: globalEnv)
          else { return nil }
          return (ctx, m[2])
        }()
      if let (ctx, inline) = candidateHeader {
        if block.hasContent && block.loose.count == 1 && block.fields["pass"] == nil
          && block.context.kind != "REDIS"
        {
          warn(line, "标题与未标注密码存在歧义，请使用密码: 明确标注")
        }
        begin(ctx, line: line)
        if !inline.isEmpty { consume(inline, line: line) }
        return
      }
      // Strip list markers only from structural address lines, never from raw passwords.
      let clean = structuralAddress(s)
      let web = webURL(clean)
      let db = dbAddress(clean)
      // A portless IPv4 can be the first address in a DB block; once an
      // address exists, do not reinterpret an IP-shaped password or schema.
      let bareDBHost = bareIPv4(clean) && block.address.isEmpty && block.fields["host"] == nil
        && block.loose.isEmpty && (dbTypes.contains(context.kind)
          || (context.kind.isEmpty && defaultDatabaseType != nil))
      let candidate =
        bareDBHost || isGit(clean) || web != nil
        || (db.map { dbTypes.contains(context.kind) || dbType($0) != nil || clean.contains(":") }
          ?? false)
      if candidate {
        if mergeClickHouseAddress(clean) { return }
        if !block.address.isEmpty || block.fields["host"] != nil {
          if block.fields["pass"] == nil
            && ((block.loose.count == 1 && block.context.kind != "REDIS")
              || (block.context.kind == "REDIS" && block.loose.isEmpty))
          {
            warn(line, "新地址与未标注密码存在歧义，请核对")
          }
          flush()
        }
        if !block.hasContent { block.line = line }
        block.address = clean
      } else if block.hasContent {
        block.loose.append((line, raw))
      } else {
        warn(line, "未识别的内容，请手动补充")
      }
    }
    func consumeLine(_ raw: String, line: Int) {
      // Common copied key/value lines and connection summaries. Split only when
      // a delimiter is followed by a recognized field label; otherwise keep literal text.
      let separators = CharacterSet(charactersIn: ";；\t")
      var pieces: [String] = []
      var current = ""
      for ch in raw {
        if ch.unicodeScalars.allSatisfy({ separators.contains($0) }) {
          pieces.append(current)
          current = ""
          pieces.append(String(ch))
        } else {
          current.append(ch)
        }
      }
      pieces.append(current)
      var combined = pieces[0]
      var split = false
      var i = 1
      while i + 1 < pieces.count {
        if field(trim(pieces[i + 1])) != nil {
          if field(trim(combined))?.0 == "pass" { warn(line, "密码与行内字段分隔符可能有歧义，请核对") }
          consume(combined, line: line)
          combined = String(pieces[i + 1].drop(while: { $0 == " " }))
          split = true
        } else {
          combined += pieces[i] + pieces[i + 1]
        }
        i += 2
      }
      if split { consume(combined, line: line) } else { consume(raw, line: line) }
    }
    for (i, raw) in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
      of: "\r", with: "\n"
    ).components(separatedBy: "\n").enumerated() {
      // Recognize common Markdown bullets and code fences, preserving credential text otherwise.
      if ["```", "```text", "```txt", "```markdown", "```ini", "```conf"].contains(trim(raw)) {
        continue
      }
      let cleaned = raw.replacingOccurrences(
        of: #"^\s*[-*]\s+"#, with: "", options: .regularExpression)
      if cleaned != raw, field(cleaned) != nil || header(cleaned, environment: globalEnv) != nil {
        consumeLine(cleaned, line: i + 1)
      } else {
        consumeLine(raw, line: i + 1)
      }
    }
    flush()
    // Resolve repository identities after reading all blocks; existing names keep their slots.
    let orderedGit = gitCandidates.sorted { lhs, rhs in
      let a = RepoType.name(from: lhs.1).flatMap { RepoType.matching(name: $0, in: old.repositoryIdentity) } != nil
      let b = RepoType.name(from: rhs.1).flatMap { RepoType.matching(name: $0, in: old.repositoryIdentity) } != nil
      return a == b ? lhs.0 < rhs.0 : a
    }
    for (line, url) in orderedGit {
      // A legacy one-to-one replacement retains its existing local binding.
      // With multiple names in the category, only exact matches reuse old slots.
      if let name = RepoType.name(from: url), let category = RepoType.match(name),
        ConfigurationExport.remoteGitURL(url),
        old.repositoryIdentity[category] != nil,
        old.repositoryIdentity.keys.filter({ $0.category == category }).count == 1,
        Set(gitCandidates.compactMap { RepoType.name(from: $0.1) }.filter { RepoType.match($0) == category }).count == 1,
        d.git[category] == nil {
        d.git[category] = url
      } else if !d.addGitURL(url, preserving: old.repositoryIdentity) {
        warn(line, "Git 地址存在重复仓库或同名冲突，请核对")
      }
    }
    let jobGit = d.git.isEmpty ? old.repositoryIdentity : d.repositoryIdentity
    // Exact repository identities always win. For projects without a repository
    // of a category, allocate independent named slots for additional Jobs.
    // Prefer the conventional project-api / project-admin-api Job for the legacy slot,
    // rather than depending on paste order when an agent or other extra Job comes first.
    let jobNames = d.servers.flatMap(\.importedJobs).map(\.name)
    var standaloneSlots: [String: RepoType] = [:]
    for category in RepoType.allCases where !jobGit.keys.contains(where: { $0.category == category }) {
      let names = Array(Set(jobNames.filter { RepoType.match($0) == category })).sorted {
        let lhs = $0.split(separator: "/").last.map(String.init) ?? $0
        let rhs = $1.split(separator: "/").last.map(String.init) ?? $1
        return lhs.count == rhs.count ? $0 < $1 : lhs.count < rhs.count
      }
      for (index, name) in names.enumerated() {
        if index == 0 { standaloneSlots[name] = category }
        else if let last = name.split(separator: "/").last.map(String.init),
          let slot = RepoType.named(last) { standaloneSlots[name] = slot }
      }
    }
    // When a single configured repository is already claimed by its exact
    // Job, keep a distinct extra Job instead of assigning the same slot twice.
    for category in RepoType.allCases {
      let candidates = jobGit.keys.filter { $0.category == category }
      guard candidates.count == 1, let slot = candidates.first,
        jobNames.contains(where: { RepoType.matching(name: $0, in: jobGit) == slot }) else { continue }
      for name in jobNames where RepoType.match(name) == category && RepoType.matching(name: name, in: jobGit) == nil {
        if let last = name.split(separator: "/").last.map(String.init), let extra = RepoType.named(last) {
          standaloneSlots[name] = extra
        }
      }
    }
    // Match aliases only after exact matches, without creating extra dashboard
    // rows for an existing repository. The remote Job name stays unchanged.
    var claimed = Set(jobNames.compactMap { RepoType.matching(name: $0, in: jobGit) })
    var aliasSlots: [String: RepoType] = [:]
    for name in Set(jobNames).sorted() where RepoType.matching(name: name, in: jobGit) == nil {
      let last = name.split(separator: "/").last.map(String.init) ?? name
      let matches = jobGit.keys.filter { slot in
        guard !claimed.contains(slot), let repo = RepoType.name(from: jobGit[slot] ?? "") else { return false }
        return repo.hasSuffix("-admin-api") && String(repo.dropLast("-admin-api".count)) + "-api" == last
          || repo.hasSuffix("-super-admin-api") && String(repo.dropLast("-super-admin-api".count)) + "-admin-api" == last
      }
      if matches.count == 1, let slot = matches.first {
        aliasSlots[name] = slot
        claimed.insert(slot)
      }
    }
    for i in d.servers.indices {
      for j in d.servers[i].importedJobs.indices {
        let name = d.servers[i].importedJobs[j].name
        // A Job can exist without a matching Git repository. Give it its own
        // named slot rather than guessing among several configured repositories.
        let independent = name.split(separator: "/").last.flatMap { RepoType.named(String($0)) }
        d.servers[i].importedJobs[j].type = aliasSlots[name] ?? standaloneSlots[name] ?? RepoType.jobSlot(name: name, git: jobGit) ?? independent
        if d.servers[i].importedJobs[j].type == nil { warnings.append("Jenkins Job 无法唯一匹配仓库，请在预览中选择") }
      }
    }
    // Repeated endpoint types are separate services. Give them distinct, readable
    // labels without changing their explicit type or URL.
    let groups = Dictionary(grouping: d.endpoints.indices) { i in
      d.endpoints[i].environment + ":" + d.endpoints[i].type
    }
    for indices in groups.values where indices.count > 1 {
      for i in indices {
        if let host = webURL(d.endpoints[i].url)?.host {
          d.endpoints[i].name = host
        }
      }
    }
    // The project name may occur after the database blocks in the pasted text.
    d.fillMissingDatabaseNames()
    let slots = d.servers.flatMap(\.importedJobs).compactMap(\.type)
    if Set(slots).count != slots.count { warnings.append("多个 Jenkins Job 匹配同一仓库类型，请在预览中修正后保存") }
    return ImportResult(draft: d, warnings: warnings)
  }
}
