#!/bin/bash
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -n "${PM_JENKINS_HELPER:-}" ]]; then
    if [[ -x "$PM_JENKINS_HELPER" ]]; then exec "$PM_JENKINS_HELPER" "$@"; fi
else
    for helper in "$DIR/JenkinsHelper" "$DIR/../Helpers/JenkinsHelper" "$DIR/../MacOS/JenkinsHelper" "$DIR/../../Helpers/JenkinsHelper"; do
        if [[ -x "$helper" ]]; then exec "$helper" "$@"; fi
    done
    # SwiftPM resources may be inside an additional .bundle/Contents/Resources.
    ancestor="$DIR"
    while [[ "$ancestor" != / ]]; do
        if [[ "$ancestor" == *.app ]]; then
            helper="$ancestor/Contents/Helpers/JenkinsHelper"
            if [[ -x "$helper" ]]; then exec "$helper" "$@"; fi
            break
        fi
        ancestor="$(dirname "$ancestor")"
    done
fi
# Keep machine-readable errors compatible with the App's pre-submission state machine.
mode=text
while [[ $# -gt 0 ]]; do
    if [[ "$1" == --output-mode && $# -gt 1 ]]; then mode="$2"; shift; fi
    shift
done
if [[ "$mode" == jsonl ]]; then
    printf '%s\n' '{"event":"error","code":"DEPENDENCY_MISSING","message":"JenkinsHelper 不存在或不可执行"}'
else
    printf '%s\n' 'JenkinsHelper 不存在或不可执行，请使用完整 App 或编译辅助工具。' >&2
fi
exit 1
