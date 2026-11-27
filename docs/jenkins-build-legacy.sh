#!/bin/bash
# Jenkins REST API 构建工具，兼容 macOS 自带 Bash 3.2
set -eo pipefail

# 默认配置（可选）；命令行参数优先于环境变量及此处默认值。
JENKINS_USER="${JENKINS_USER:-}"
JENKINS_PASSWORD="${JENKINS_PASSWORD:-}"
JENKINS_URL="${JENKINS_URL:-}"
JOB_NAME="${JOB_NAME:-}"
QUEUE_TIMEOUT=600
BUILD_TIMEOUT=0
POLL_INTERVAL=2
CONNECT_TIMEOUT=10
REQUEST_TIMEOUT=60
ALLOW_HTTP=false
WAIT_BUILD=true
SHOW_LOGS=true
AUTH_MODE=basic
CHECK_LOGIN=false
BUILD_PARAMS=()

fail() { printf '\n错误：%s\n' "$*" >&2; exit 1; }
usage() {
    cat <<'HELP'
用法：
  ./jenkins-build.sh --url URL --user USER --password PASSWORD --job JOB [选项]

连接参数（也支持对应环境变量或脚本顶部默认配置）：
  --url URL              Jenkins 地址（含 http:// 或 https://）
  --user USER            Jenkins 账号
  --password PASSWORD    Jenkins 登录密码（建议改用环境变量 JENKINS_PASSWORD）
  --job JOB              Job 完整路径，例如 project/backend
  --auth-mode MODE       basic（默认）或 form（网页登录，需要 python3）
  --check-login          仅验证登录，不执行构建，无需 --job

构建选项：
  --param KEY=VALUE      构建参数，可重复；未指定的参数使用 Jenkins 默认值
  --queue-timeout SEC    等待队列超时（默认 600 秒，0 不限）
  --build-timeout SEC    等待构建完成超时（默认 0，不限）
  --poll-interval SEC    轮询间隔（默认 2 秒）
  --connect-timeout SEC  HTTP 连接超时（默认 10 秒）
  --request-timeout SEC  单次 HTTP 请求超时（默认 60 秒）
  --allow-http           允许非加密 HTTP（默认仅 HTTPS）
  --no-wait              仅提交构建，成功取得队列地址后退出
  --no-logs              等待最终结果，但不输出实时日志
  -h, --help             显示帮助

示例：
  ./jenkins-build.sh --url https://jenkins.example.com --user admin \
    --password 'your_password' --job project/backend \
    --param BRANCH=master --param ENV=test

退出码：0 成功（--no-wait 时表示提交成功）；1 失败；130 中断。
超时或中断不会取消远端构建。本脚本不读取交互输入。
HELP
}
need_value() { [ "$#" -ge 2 ] || fail "$1 缺少参数值"; }
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0;;
        --url) need_value "$@"; JENKINS_URL="$2"; shift 2;;
        --user) need_value "$@"; JENKINS_USER="$2"; shift 2;;
        --password) need_value "$@"; JENKINS_PASSWORD="$2"; shift 2;;
        --auth-mode) need_value "$@"; AUTH_MODE="$2"; shift 2;;
        --check-login) CHECK_LOGIN=true; shift;;
        --job) need_value "$@"; JOB_NAME="$2"; shift 2;;
        --param) need_value "$@"; BUILD_PARAMS+=("$2"); shift 2;;
        --queue-timeout) need_value "$@"; QUEUE_TIMEOUT="$2"; shift 2;;
        --build-timeout) need_value "$@"; BUILD_TIMEOUT="$2"; shift 2;;
        --poll-interval) need_value "$@"; POLL_INTERVAL="$2"; shift 2;;
        --connect-timeout) need_value "$@"; CONNECT_TIMEOUT="$2"; shift 2;;
        --request-timeout) need_value "$@"; REQUEST_TIMEOUT="$2"; shift 2;;
        --allow-http) ALLOW_HTTP=true; shift;;
        --no-wait) WAIT_BUILD=false; shift;;
        --no-logs) SHOW_LOGS=false; shift;;
        *) fail "未知参数：$1（使用 --help 查看用法）";;
    esac
done

command -v curl >/dev/null || fail '未找到 curl'
command -v jq >/dev/null || fail '未找到 jq，请先执行 brew install jq'
[ -n "$JENKINS_URL" ] || fail '缺少 --url 或 JENKINS_URL'
[ -n "$JENKINS_USER" ] || fail '缺少 --user 或 JENKINS_USER'
[ -n "$JENKINS_PASSWORD" ] || fail '缺少 --password 或 JENKINS_PASSWORD'
[ "$CHECK_LOGIN" = true ] || [ -n "$JOB_NAME" ] || fail '缺少 --job 或 JOB_NAME'
case "$AUTH_MODE" in basic|form) ;; *) fail "--auth-mode 必须为 basic 或 form";; esac
# 仅允许规范的非负十进制整数，防止八进制及算术表达式注入。
for name in QUEUE_TIMEOUT BUILD_TIMEOUT POLL_INTERVAL CONNECT_TIMEOUT REQUEST_TIMEOUT; do
    value="${!name}"
    case "$value" in ''|*[!0-9]*|0[0-9]*) fail "$name 必须是非负十进制整数";; esac
    [ "${#value}" -le 9 ] || fail "$name 超出范围"
done
[ "$POLL_INTERVAL" -gt 0 ] && [ "$CONNECT_TIMEOUT" -gt 0 ] && [ "$REQUEST_TIMEOUT" -gt 0 ] || fail '轮询及 HTTP 超时必须大于 0'
for PARAM in "${BUILD_PARAMS[@]}"; do
    case "$PARAM" in =*) fail '构建参数名称不能为空';; *=*) ;; *) fail '构建参数必须是 KEY=VALUE';; esac
    # curl --data-urlencode 的 name=value 形式：禁止 @ 出现在参数名中，以免读取本地文件。
    case "${PARAM%%=*}" in *@*|*$'\n'*|*$'\r'*) fail '构建参数名称不能包含 @ 或换行';; esac
done
while [ "${JENKINS_URL%/}" != "$JENKINS_URL" ]; do JENKINS_URL="${JENKINS_URL%/}"; done
case "$JENKINS_URL" in https://*|http://*) ;; *) fail '需要完整 Jenkins 地址';; esac
case "$JENKINS_URL" in *\?*|*\#*|*\\*|*[[:space:]]*) fail 'Jenkins 地址不能包含查询参数、片段、反斜杠或空白';; esac
URL_AUTHORITY="${JENKINS_URL#*://}"; URL_AUTHORITY="${URL_AUTHORITY%%/*}"
case "$URL_AUTHORITY" in ''|*@*) fail 'Jenkins 地址不能缺少主机或包含用户名密码';; esac
case "$JENKINS_URL" in http://*) [ "$ALLOW_HTTP" = true ] || fail 'HTTP 不加密账号密码，如确需使用，请传入 --allow-http'; printf '%s\n' '警告：正在通过未加密 HTTP 连接 Jenkins。' >&2;; esac
case "$JOB_NAME" in /*|*/|*//* ) fail '项目名称不能包含空路径段';; esac
case "/$JOB_NAME/" in */./*|*/../*) fail '项目名称不能包含 . 或 .. 路径段';; esac

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT
trap 'printf "\n已停止本地监控，远程构建不会自动取消。\n" >&2; exit 130' INT
trap 'exit 143' TERM
COOKIE_FILE="$TMP_DIR/cookies"
HEADER_FILE="$TMP_DIR/headers"
BODY_FILE="$TMP_DIR/body"
AUTH_CONFIG="$TMP_DIR/auth.conf"
umask 077
# curl 配置文件转义，避免把密码直接传入 curl 的命令行参数
case "$JENKINS_USER:$JENKINS_PASSWORD" in *$'\n'*|*$'\r'*) fail '账号密码不能包含换行';; esac
case "$JENKINS_USER" in *:*) fail 'Basic Auth 账号不能包含冒号';; esac
AUTH_VALUE="$JENKINS_USER:$JENKINS_PASSWORD"
AUTH_VALUE=${AUTH_VALUE//\\/\\\\}
AUTH_VALUE=${AUTH_VALUE//\"/\\\"}
printf 'user = "%s"\n' "$AUTH_VALUE" > "$AUTH_CONFIG"
unset AUTH_VALUE
AUTH_ARGS=(--config "$AUTH_CONFIG")

request() {
    curl --disable "${AUTH_ARGS[@]}" --silent --show-error \
        --connect-timeout "$CONNECT_TIMEOUT" --max-time "$REQUEST_TIMEOUT" --globoff \
        -b "$COOKIE_FILE" -c "$COOKIE_FILE" "$@"
}
get_json() { request --fail "$1"; }
header_value() {
    awk -v field="$1" 'tolower($1)==tolower(field ":") {sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); value=$0} END {print value}' "$HEADER_FILE"
}
# 仅向同一个 Jenkins 基础地址发送认证信息；支持绝对地址和根相对地址。
normalize_url() {
    local target="$1" origin
    origin=$(printf '%s\n' "$JENKINS_URL" | sed -E 's#^(https?://[^/]+).*$#\1#')
    case "$target" in
        "$JENKINS_URL/"*) ;;
        /*) target="$origin$target" ;;
        *) return 1 ;;
    esac
    case "$target" in "$JENKINS_URL/"*) printf '%s\n' "${target%/}";; *) return 1;; esac
}

# 登录诊断：不打印 Cookie、认证头或响应正文，避免泄露凭据。
login_status() {
    LOGIN_HTTP=$(request -D "$HEADER_FILE" -o "$BODY_FILE" -w '%{http_code}' "$JENKINS_URL/whoAmI/api/json") || fail '连接 Jenkins 失败，请检查上方 curl 错误'
    printf '身份验证 HTTP: %s\n' "$LOGIN_HTTP"
    if [ "$LOGIN_HTTP" = 200 ] && jq -e '.authenticated == true and .anonymous == false' "$BODY_FILE" >/dev/null 2>&1; then
        printf '登录成功：%s\n' "$(jq -r '.name' "$BODY_FILE")"
        return 0
    fi
    case "$LOGIN_HTTP" in
        401) printf '%s\n' 'HTTP 401：认证被拒绝，可能不允许密码 Basic Auth。' >&2;;
        403) printf '%s\n' 'HTTP 403：认证或访问被拒绝，请检查认证配置和反向代理。' >&2;;
        301|302|303|307|308) printf '%s\n' '请求被重定向，请检查 Jenkins 根地址、登录方式或反向代理。' >&2;;
        404) printf '%s\n' 'HTTP 404：检查 Jenkins 根地址及 /jenkins 等上下文路径。' >&2;;
        200) printf '%s\n' 'HTTP 200，但未验证为已登录用户（可能返回匿名 JSON 或 HTML）。' >&2;;
    esac
    return 1
}

printf '\n验证 Jenkins 账号密码（%s）...\n' "$AUTH_MODE"
if [ "$AUTH_MODE" = form ]; then
    command -v python3 >/dev/null || fail '表单登录需要 python3'
    AUTH_ARGS=()
    # 不跟随重定向，避免把登录凭据发送到其它站点。
    LOGIN_HTTP=$(request -D "$HEADER_FILE" -o "$BODY_FILE" -w '%{http_code}' "$JENKINS_URL/login") || fail '无法读取登录页面'
    printf '登录页面 HTTP: %s\n' "$LOGIN_HTTP"
    [ "$LOGIN_HTTP" = 200 ] || fail '登录页面不可用，请检查根地址或 SSO 配置'
    FORM_INFO=$(python3 - "$BODY_FILE" <<'PYFORM'
import json, sys
from html.parser import HTMLParser
class Parser(HTMLParser):
    def __init__(self):
        super().__init__(); self.forms=[]; self.current=None
    def handle_starttag(self, tag, attrs):
        a=dict(attrs)
        if tag=='form':
            self.current={'action':a.get('action',''), 'method':a.get('method','get').lower(), 'fields':[], 'names':[]}
        elif tag=='input' and self.current is not None and a.get('name'):
            self.current['names'].append(a['name'])
            if a.get('type','').lower()=='hidden':
                self.current['fields'].append([a['name'],a.get('value','') or ''])
    def handle_endtag(self, tag):
        if tag=='form' and self.current is not None:
            self.forms.append(self.current); self.current=None
p=Parser()
with open(sys.argv[1],encoding='utf-8',errors='replace') as f: p.feed(f.read())
for form in p.forms:
    if form['method']=='post' and {'j_username','j_password'} <= set(form['names']):
        print(json.dumps(form)); break
else: sys.exit(1)
PYFORM
    ) || fail '未识别 Jenkins 标准账号密码表单，可能使用 SSO 或自定义认证'
    FORM_ACTION=$(printf '%s' "$FORM_INFO" | jq -r '.action')
    case "$FORM_ACTION" in
        j_spring_security_check|j_security_check) FORM_URL="$JENKINS_URL/$FORM_ACTION";;
        *) FORM_URL=$(normalize_url "$FORM_ACTION") || fail '登录表单地址不属于当前 Jenkins';;
    esac
    case "$FORM_URL" in "$JENKINS_URL/j_spring_security_check"|"$JENKINS_URL/j_security_check") ;; *) fail '非标准 Jenkins 表单认证地址';; esac
    # 使用文件传递密码，不把密码放进 curl 的参数。
    printf '%s' "$JENKINS_USER" > "$TMP_DIR/form-user"
    printf '%s' "$JENKINS_PASSWORD" > "$TMP_DIR/form-password"
    FORM_ARGS=(--data-urlencode "j_username@$TMP_DIR/form-user" --data-urlencode "j_password@$TMP_DIR/form-password" --data-urlencode 'from=/' --data-urlencode 'Submit=Sign in')
    # 保留登录表单中的隐藏字段（包括新版 Jenkins 登录 CSRF crumb）。
    while IFS= read -r FIELD; do
        KEY=$(printf '%s' "$FIELD" | jq -r '.[0]')
        VAL=$(printf '%s' "$FIELD" | jq -r '.[1]')
        case "$KEY" in from|Submit|j_username|j_password|remember_me) continue;; esac
        case "$KEY" in ''|*[@=]*|*$'\n'*|*$'\r'*) fail '登录表单包含无效字段名';; esac
        FORM_ARGS+=(--data-urlencode "$KEY=$VAL")
    done < <(printf '%s' "$FORM_INFO" | jq -c '.fields[]')
    LOGIN_HTTP=$(request -D "$HEADER_FILE" -o "$BODY_FILE" -w '%{http_code}' -X POST "${FORM_ARGS[@]}" "$FORM_URL") || fail '提交登录表单失败'
    rm -f "$TMP_DIR/form-user" "$TMP_DIR/form-password" "$AUTH_CONFIG"
    unset JENKINS_PASSWORD FORM_ARGS VAL FORM_INFO
    printf '表单登录 HTTP: %s\n' "$LOGIN_HTTP"
    case "$LOGIN_HTTP" in 200|302|303) ;; *) fail "表单登录失败，HTTP $LOGIN_HTTP";; esac
    login_status || fail '表单登录未成功，请检查登录配置或是否需要额外认证'
else
    unset JENKINS_PASSWORD
    login_status || fail 'Basic Auth 验证失败；若网页账号密码正常，请尝试 --auth-mode form --check-login'
fi
[ "$CHECK_LOGIN" = false ] || exit 0

JOB_PATH=$(printf '%s' "$JOB_NAME" | jq -Rr 'split("/") | map(@uri) | join("/job/")')
JOB_URL="$JENKINS_URL/job/$JOB_PATH"
JOB_INFO=$(get_json "$JOB_URL/api/json") || fail '项目不存在或没有读取权限'
printf '%s' "$JOB_INFO" | jq -e '.buildable == true' >/dev/null || fail '项目不可构建（可能是文件夹、已禁用或没有构建配置）'

# 有参数定义时，即使未显式传参，也使用 buildWithParameters 采用默认值。
PARAM_COUNT=$(printf '%s' "$JOB_INFO" | jq '[.property[]? | .parameterDefinitions[]?] | length')
BUILD_ENDPOINT="$JOB_URL/build"
PARAMS=()
if [ "$PARAM_COUNT" -gt 0 ] || [ "${#BUILD_PARAMS[@]}" -gt 0 ]; then
    BUILD_ENDPOINT="$JOB_URL/buildWithParameters"
    for PARAM in "${BUILD_PARAMS[@]}"; do
        case "$PARAM" in *=*) PARAMS+=(--data-urlencode "$PARAM");; *) fail "参数必须是 KEY=VALUE：$PARAM";; esac
    done
    if [ "${#BUILD_PARAMS[@]}" -eq 0 ]; then
        printf '\n项目存在构建参数，将使用 Jenkins 默认值：\n'
        printf '%s' "$JOB_INFO" | jq -r '.property[]? | .parameterDefinitions[]? | "  - " + .name'
    fi
fi

printf '\n获取 CSRF Crumb...\n'
CRUMB_HTTP=$(request -o "$BODY_FILE" -w '%{http_code}' "$JENKINS_URL/crumbIssuer/api/json") || fail '获取 CSRF Crumb 失败'
CRUMB_ARGS=()
case "$CRUMB_HTTP" in
    200)
        CRUMB_FIELD=$(jq -er '.crumbRequestField' "$BODY_FILE") || fail '无效的 Crumb 响应'
        CRUMB_VALUE=$(jq -er '.crumb' "$BODY_FILE") || fail '无效的 Crumb 响应'
        CRUMB_ARGS=(-H "$CRUMB_FIELD: $CRUMB_VALUE")
        ;;
    404) printf '未找到 Crumb 接口，将尝试直接提交（可能未启用 CSRF）。\n';;
    *) fail "获取 Crumb 失败，HTTP $CRUMB_HTTP";;
esac

printf '\n服务器：%s\n项目：%s\n' "$JENKINS_URL" "$JOB_NAME"
# 不自动重试 POST，避免网络故障时重复触发构建。
HTTP_CODE=$(request -X POST "${CRUMB_ARGS[@]}" "${PARAMS[@]}" \
    -D "$HEADER_FILE" -o "$BODY_FILE" -w '%{http_code}' "$BUILD_ENDPOINT") || fail '提交请求失败；远程可能已收到请求，请先检查 Jenkins 队列再重试'
case "$HTTP_CODE" in 201) ;; *) cat "$BODY_FILE" >&2; fail "提交构建返回 HTTP $HTTP_CODE，请检查 Jenkins 队列及权限";; esac
QUEUE_LOCATION=$(header_value Location)
[ -n "$QUEUE_LOCATION" ] || fail '已提交，但未返回队列地址；请在 Jenkins 查看队列'
QUEUE_URL=$(normalize_url "$QUEUE_LOCATION") || fail "已提交，但队列地址与配置不匹配：$QUEUE_LOCATION"
printf '已提交，队列地址：%s\n' "$QUEUE_URL"

[ "$WAIT_BUILD" = true ] || exit 0

BUILD_URL=''
BUILD_NUMBER=''
QUEUE_DEADLINE=$((SECONDS + QUEUE_TIMEOUT))
while [ "$QUEUE_TIMEOUT" -eq 0 ] || [ "$SECONDS" -lt "$QUEUE_DEADLINE" ]; do
    QUEUE_JSON=$(get_json "$QUEUE_URL/api/json") || fail "无法读取队列，构建可能仍在执行：$QUEUE_URL"
    [ "$(printf '%s' "$QUEUE_JSON" | jq -r '.cancelled // false')" != true ] || fail '队列任务已取消'
    BUILD_LOCATION=$(printf '%s' "$QUEUE_JSON" | jq -r '.executable.url // empty')
    if [ -n "$BUILD_LOCATION" ]; then
        BUILD_URL=$(normalize_url "$BUILD_LOCATION") || fail '构建地址与配置不匹配'
        BUILD_NUMBER=$(printf '%s' "$QUEUE_JSON" | jq -r '.executable.number // empty')
        break
    fi
    WHY=$(printf '%s' "$QUEUE_JSON" | jq -r '.why // "等待构建节点"')
    printf '等待构建：%s\n' "$WHY"
    sleep "$POLL_INTERVAL"
done
[ -n "$BUILD_URL" ] || fail "等待构建开始超时（${QUEUE_TIMEOUT} 秒），远程任务不会自动取消：$QUEUE_URL"
printf '\n构建编号：%s\n构建地址：%s\n' "$BUILD_NUMBER" "$BUILD_URL"

START=0
BUILD_DEADLINE=$((SECONDS + BUILD_TIMEOUT))
if [ "$SHOW_LOGS" = true ]; then printf '========== 实时日志 ==========\n'; fi
while :; do
    if [ "$BUILD_TIMEOUT" -gt 0 ] && [ "$SECONDS" -ge "$BUILD_DEADLINE" ]; then
        fail "等待构建完成超时（${BUILD_TIMEOUT} 秒），远程构建不会自动取消：$BUILD_URL"
    fi
    MORE_DATA=false
    if [ "$SHOW_LOGS" = true ]; then
        request --fail -D "$HEADER_FILE" -o "$BODY_FILE" "$BUILD_URL/logText/progressiveText?start=$START" || fail "读取日志失败，构建可能仍在执行：$BUILD_URL"
        cat "$BODY_FILE"
        NEXT_START=$(header_value X-Text-Size)
        MORE_DATA=$(header_value X-More-Data)
        case "$NEXT_START" in ''|*[!0-9]*) fail '日志响应没有有效的 X-Text-Size';; esac
        START="$NEXT_START"
    fi
    if [ "$MORE_DATA" != true ]; then
        BUILD_JSON=$(get_json "$BUILD_URL/api/json") || fail '获取构建结果失败'
        if printf '%s' "$BUILD_JSON" | jq -e '.building == false and .result != null' >/dev/null; then
            RESULT=$(printf '%s' "$BUILD_JSON" | jq -r '.result')
            break
        fi
    fi
    sleep "$POLL_INTERVAL"
done
printf '\n========== 构建结果 ==========\n项目：%s\n编号：%s\n结果：%s\n地址：%s\n' "$JOB_NAME" "$BUILD_NUMBER" "$RESULT" "$BUILD_URL"
[ "$RESULT" = SUCCESS ]
