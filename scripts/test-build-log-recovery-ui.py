#!/usr/bin/env python3
from pathlib import Path
s=(Path(__file__).resolve().parents[1]/'Sources/ProjectManagerApp/BuildUI.swift').read_text()
v=s.split('struct BuildLogView: View',1)[1].split('struct BuildLogTextView',1)[0]
a=s.split('func attachManualBuild(',1)[1].split('func monitor(',1)[0]
checks={
 'no stretchy error scroll': 'ScrollView {' not in v and 'compactMessage(r.error)' in v,
 'bounded error text': '.lineLimit(3).fixedSize(horizontal: false, vertical: true)' in v,
 'log takes available space': '.layoutPriority(1)' in v,
 'manual attach only unresolved active': 'r.active, r.status == "UNKNOWN", r.queueID == nil, r.number == nil' in v,
 'explicit confirmation': '.alert("确认关联已有构建"' in v and 'm.attachManualBuild(r, number: number)' in v,
 'remote identity verified before persistence': a.index('verifiedManualBuild') < a.index('store.attachManualBuild'),
 'resume existing number not submit': 'resume: repaired' in a and 'startBuild(' not in a,
 'existing stop/release controls': '停止远程任务' in v and '解除本地锁定' in v,
}
for k,ok in checks.items():
 assert ok,k
 print('PASS',k)
print(f'{len(checks)}/{len(checks)} passed')
