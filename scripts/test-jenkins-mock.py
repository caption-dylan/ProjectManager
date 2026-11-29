#!/usr/bin/env python3
"""Development-only local mock. No Python requirement for the distributed app."""
import base64, json, os, pathlib, subprocess, threading, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
ROOT=pathlib.Path(__file__).resolve().parents[1]
PASSWORD="Fake$'\"+%@#\\"
AUTH="Basic "+base64.b64encode(("admin:"+PASSWORD).encode()).decode()
state={"posts":0,"queue_cancel":0,"stop":0,"form":0,"missing":False,"bad_location":False,"bad_path":False,"bad_executable":False,"wrong_queue":False,"wrong_number":False,"build_result":"SUCCESS","rewrite_build_path":False,"location_mode":"normal"}
class H(BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def output(self,code=200,body=None,headers=None):
        data=json.dumps(body).encode() if isinstance(body,(dict,list)) else (body or b"")
        self.send_response(code)
        for k,v in (headers or {}).items():self.send_header(k,v)
        self.send_header("Content-Length",str(len(data)));self.end_headers();self.wfile.write(data)
    def logged(self):return self.headers.get("Authorization")==AUTH or "SID=auth" in self.headers.get("Cookie","")
    def do_GET(self):
        p=urllib.parse.urlparse(self.path); path=p.path
        if path=="/jenkins/login":return self.output(body=b'''<form method="post" action="j_spring_security_check"><input type="hidden" name="from" value="a&amp;b"><input name="j_username"><input name="j_password" type="password"></form>''',headers={"Set-Cookie":"SID=pre; Path=/jenkins"})
        if not self.logged():return self.output(401)
        if path=="/jenkins/whoAmI/api/json":return self.output(body={"authenticated":True,"anonymous":False,"name":"admin"})
        if path=="/jenkins/crumbIssuer/api/json":return self.output(body={"crumbRequestField":"Jenkins-Crumb","crumb":"test-crumb"},headers={"Set-Cookie":"SID=auth; Path=/jenkins"})
        if path=="/jenkins/view/demo/api/json":return self.output(body={"jobs":[{"name":"folder","url":base+"/job/folder/"}]})
        if path=="/jenkins/job/folder/api/json":return self.output(body={"jobs":[{"name":"demo-api","fullName":"folder/demo-api","buildable":True,"url":base+"/job/folder/job/demo-api/"}]})
        advertised=("https://proxy.invalid/internal" if state["rewrite_build_path"] else ("https://untrusted.invalid/jenkins" if state["bad_executable"] else base))+"/job/folder/job/demo-api/128/"
        if path=="/jenkins/job/folder/job/demo-api/api/json":return self.output(body={"buildable":True,"property":[{"parameterDefinitions":[{"name":"BRANCH","type":"GitParameterDefinition","choices":["test","prod"]},{"name":"ENV","type":"ChoiceParameterDefinition","choices":["test","dev"],"defaultParameterValue":{"value":"test"}}]}],"builds":[{"number":128,"url":advertised,"queueId":123}]})
        if path=="/jenkins/job/origin-branch/api/json":return self.output(body={"buildable":True,"property":[{"parameterDefinitions":[{"name":"git_branch","type":"GitParameterDefinition","defaultParameterValue":{"value":"origin/test"}}]}]})
        if path=="/jenkins/job/no-branch/api/json":return self.output(body={"buildable":True,"property":[]})
        if path=="/jenkins/job/env-only/api/json":return self.output(body={"buildable":True,"property":[{"parameterDefinitions":[{"name":"ENV","type":"StringParameterDefinition"}]}]})
        if path=="/jenkins/queue/item/123/api/json":
            if state['missing']:return self.output(404)
            return self.output(body={"id":123,"executable":{"number":128,"url":advertised}})
        if path=="/jenkins/job/folder/job/demo-api/128/api/json":return self.output(body={"number":129 if state["wrong_number"] else 128,"building":False,"result":state["build_result"],"queueId":999 if state["wrong_queue"] else 123})
        if path=="/jenkins/job/folder/job/demo-api/128/logText/progressiveText":
            start=int(urllib.parse.parse_qs(p.query)["start"][0]);data="开始\n完成\n".encode();return self.output(body=data[start:],headers={"X-Text-Size":str(len(data))})
        return self.output(404)
    def do_POST(self):
        p=urllib.parse.urlparse(self.path);path=p.path;data=self.rfile.read(int(self.headers.get("Content-Length","0")));fields=urllib.parse.parse_qs(data.decode(),keep_blank_values=True)
        if path=="/jenkins/j_spring_security_check":
            if fields.get("j_username")!=["admin"] or fields.get("j_password")!=[PASSWORD] or fields.get("from")!=["a&b"] or "SID=pre" not in self.headers.get("Cookie",""):return self.output(403)
            state["form"]+=1;return self.output(302,headers={"Set-Cookie":"SID=auth; Path=/jenkins","Location":base+"/"})
        if not self.logged() or self.headers.get("Jenkins-Crumb")!="test-crumb" or "SID=auth" not in self.headers.get("Cookie",""):return self.output(403)
        if path.startswith("/jenkins/job/origin-branch/"):
            if path!="/jenkins/job/origin-branch/buildWithParameters" or fields!={"git_branch":["origin/test"]}:return self.output(400)
            state["posts"]+=1;return self.output(201,headers={"Location":base+"/queue/item/123/"})
        if path.startswith("/jenkins/job/no-branch/"):
            if path!="/jenkins/job/no-branch/build" or fields:return self.output(400)
            state["posts"]+=1;return self.output(201,headers={"Location":base+"/queue/item/123/"})
        if path.startswith("/jenkins/job/env-only/"):
            if path!="/jenkins/job/env-only/buildWithParameters" or fields!={"ENV":["test"]}:return self.output(400)
            state["posts"]+=1;return self.output(201,headers={"Location":base+"/queue/item/123/"})
        if path.endswith("/buildWithParameters"):
            if fields and fields!={"BRANCH":["test"],"ENV":["a+b@#%=中"]}:return self.output(400)
            state["posts"]+=1
            mode=state["location_mode"]
            if mode=="missing":return self.output(201)
            if mode=="relative":return self.output(302,headers={"Location":"queue/item/123/"})
            if mode=="proxy":return self.output(201,headers={"Location":"https://proxy.invalid/jenkins/queue/item/123/"})
            if mode=="job_redirect":return self.output(302,headers={"Location":base+"/job/folder/job/demo-api/"})
            return self.output(201,headers={"Location":"https://evil.example.com/unexpected/queue/item/123/" if state["bad_location"] else base+("/unexpected" if state["bad_path"] else "")+"/queue/item/123/"})
        if path=="/jenkins/queue/cancelItem":state["queue_cancel"]+=1;return self.output(200)
        if path.endswith("/128/stop"):state["stop"]+=1;return self.output(302)
        return self.output(404)
server=ThreadingHTTPServer(("127.0.0.1",0),H);base=f"http://127.0.0.1:{server.server_port}/jenkins";threading.Thread(target=server.serve_forever,daemon=True).start()
env=dict(os.environ,JENKINS_PASSWORD=PASSWORD,PM_MOCK_JENKINS=base)
try:
    subprocess.run(["swift","build","--product","JenkinsHelper"],cwd=ROOT,check=True)
    binpath=subprocess.check_output(["swift","build","--show-bin-path"],cwd=ROOT,text=True).strip();env["PM_JENKINS_HELPER"]=str(pathlib.Path(binpath)/"JenkinsHelper")
    script=ROOT/"Sources/PMCore/Resources/jenkins-build.sh"
    def call(*args,expected=0):
        result=subprocess.run(["/bin/bash",str(script),"--url",base,"--user","admin","--allow-http","--output-mode","jsonl","--poll-interval","1",*args],env=env,capture_output=True,text=True,timeout=20)
        events=[json.loads(l) for l in result.stdout.splitlines()];assert result.returncode==expected,(result.returncode,result.stdout,result.stderr);assert PASSWORD not in result.stdout;return events
    a=call("--job","folder/demo-api","--param","BRANCH=test","--param","ENV=a+b@#%=中");assert [e["event"] for e in a]==["authenticated","submitting","queued","started","log","finished"];assert a[-1]["result"]=="SUCCESS" and a[-2]["message"]=="开始\n完成\n"; print("PASS Basic + CSRF + parameters + queue + incremental log + result",flush=True)
    a=call("--auth-mode","form","--job","folder/demo-api","--no-wait");assert a[-1]["event"]=="queued" and state["form"]==1;print("PASS Form Auth + relative action + hidden field + session + no-wait",flush=True)
    a=call("--job","no-branch","--no-wait");assert a[-1]["event"]=="queued";print("PASS no-branch non-parameterized Job: POST /build, no fields",flush=True)
    a=call("--job","env-only","--param","ENV=test","--no-wait");assert a[-1]["event"]=="queued";print("PASS no-branch parameterized Job: POST /buildWithParameters, ENV only",flush=True)
    a=call("--job","origin-branch","--param","git_branch=origin/test","--no-wait");assert a[-1]["event"]=="queued";print("PASS exact git_branch=origin/test",flush=True)
    a=call("--check-login");assert a[-1]["event"]=="authenticated";print("PASS check-login",flush=True)
    n=state["posts"];state["missing"]=True;a=call("--job","folder/demo-api","--resume-queue","123","--log-offset","7");assert a[-1]["result"]=="SUCCESS" and state["posts"]==n and a[-2]["message"]=="完成\n"; print("PASS queue recovery + queueId matching + log offset + no resubmit",flush=True)
    a=call("--job","folder/demo-api","--resume-build","128","--no-logs");assert a[-1]["result"]=="SUCCESS" and state["posts"]==n;print("PASS build-number recovery + no-logs",flush=True)
    state["missing"]=False
    for mode in ("relative","proxy"):
        state["location_mode"]=mode;n=state["posts"];a=call("--job","folder/demo-api");assert a[-1]["result"]=="SUCCESS" and state["posts"]==n+1 and next(e for e in a if e["event"]=="queued")["queueUrl"].startswith(base);print("PASS verified queue location "+mode,flush=True)
    for mode in ("missing","job_redirect"):
        state["location_mode"]=mode;n=state["posts"];a=call("--job","folder/demo-api",expected=1);assert a[-1]["code"]=="SUBMIT_UNKNOWN" and state["posts"]==n+1 and not any(e["event"]=="queued" for e in a);print("PASS no inferred identity or resubmit "+mode,flush=True)
    state["location_mode"]="proxy";state["wrong_queue"]=True;n=state["posts"];a=call("--job","folder/demo-api",expected=1);assert a[-1]["code"]=="SUBMIT_UNKNOWN" and state["posts"]==n+1;print("PASS proxy queue verification rejects mismatch",flush=True)
    state["location_mode"]="normal";state["wrong_queue"]=False
    state["bad_location"]=True;a=call("--job","folder/demo-api",expected=1);assert a[-1]["code"]=="SUBMIT_UNKNOWN";print("PASS cross-origin Location rejected",flush=True)
    state["bad_location"]=False;state["bad_path"]=True;a=call("--job","folder/demo-api",expected=1);assert a[-1]["code"]=="SUBMIT_UNKNOWN";print("PASS same-origin wrong queue path rejected",flush=True)
    state["bad_path"]=False;state["missing"]=False;state["bad_executable"]=True
    n=state["posts"];a=call("--job","folder/demo-api","--resume-queue","123","--no-logs");assert a[-1]["result"]=="SUCCESS" and state["posts"]==n and next(e for e in a if e["event"]=="started")["buildUrl"].startswith(base);print("PASS alternate advertised origin verified via configured server queueId",flush=True)
    state["wrong_queue"]=True;a=call("--job","folder/demo-api","--resume-queue","123",expected=1);assert "拒绝不可信" in a[-1]["message"] and state["posts"]==n;print("PASS mismatched queueId rejected",flush=True)
    state["wrong_queue"]=False;state["bad_executable"]=False
    state["build_result"]="FAILURE";state["rewrite_build_path"]=True
    for missing in (False,True):
        state["missing"]=missing;n=state["posts"]
        a=call("--job","folder/demo-api","--resume-queue","123",expected=1)
        assert a[-1]["event"]=="finished" and a[-1]["result"]=="FAILURE" and not any(e["event"]=="error" for e in a)
        assert next(e for e in a if e["event"]=="started")["buildUrl"]==base+"/job/folder/job/demo-api/128"
        assert any(e["event"]=="log" for e in a) and state["posts"]==n
        print("PASS real FAILURE with rewritten build path, queue missing="+str(missing),flush=True)
    for mismatch in ("wrong_queue","wrong_number"):
        state[mismatch]=True
        a=call("--job","folder/demo-api","--resume-queue","123",expected=1)
        assert a[-1]["event"]=="error" and not any(e["event"]=="started" for e in a) and state["posts"]==n
        state[mismatch]=False
        print("PASS rewritten path requires both identifiers: "+mismatch,flush=True)
    state["missing"]=False
    a=call("--job","folder/demo-api",expected=1)
    assert a[-1]["event"]=="finished" and a[-1]["result"]=="FAILURE" and state["posts"]==n+1
    print("PASS new build returns actual FAILURE without resubmission",flush=True)
    state["build_result"]="SUCCESS";state["rewrite_build_path"]=False
    subprocess.run(["swift","test"],cwd=ROOT,env=env,check=True);assert state["queue_cancel"]==1 and state["stop"]==2;print("PASS discovery + parameters + cancel + stop",flush=True)
finally:server.shutdown();server.server_close()
