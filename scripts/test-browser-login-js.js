// Development-only verification of the actual JS bodies; no browser or network required.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const source = fs.readFileSync(require('node:path').join(__dirname,'../Sources/PMCore/BrowserLoginPlan.swift'),'utf8');
function body(name) {
  const match = source.match(new RegExp('private static let '+name+' = #"""([\\s\\S]*?)"""#'));
  assert.ok(match, name); return match[1];
}
const p={origin:'https://ci.example.com',kind:'JENKINS',whoAmI:'https://ci.example.com/jenkins/whoAmI/api/json',fallback:'yes',user:'demo',password:'fake-secret',usernameSelector:'u',passwordSelector:'w',submitSelector:'b'};
function scenario({kind='JENKINS',url='https://ci.example.com/jenkins/view/demo/',ready='complete',form=false,captcha=false,links=[],authenticated=false,action='/jenkins/j_spring_security_check'}={}) {
  const window={}; let clicks=0, fetches=0; const timers=[];
  class Input {constructor(type){this.type=type;this.value='';}getClientRects(){return [1]}dispatchEvent(){} }
  const u=new Input('text'),w=new Input('password'); w.form={action};
  const b={isConnected:true,getClientRects:()=>[1],getAttribute:()=>null,click:()=>{clicks++}};
  const document={readyState:ready,querySelectorAll(s){
    if(s==='u')return form?[u]:[];if(s==='w')return form?[w]:[];if(s==='b')return form?[b]:[];
    if(s.includes('captcha'))return captcha?[u]:[];
    if(s.includes('a[href'))return links.map(href=>({href,getAttribute:k=>k==='href'?href:null}));return [];
  }};
  const ctx=vm.createContext({window,location:new URL(url),document,URL,HTMLInputElement:Input,Event:class{},setTimeout:f=>timers.push(f),fetch:async (url,options)=>{fetches++;assert.equal(url,p.whoAmI);assert.equal(options.redirect,'error');assert.equal(options.credentials,'same-origin');return {ok:true,json:async()=>({authenticated,anonymous:!authenticated})};}});
  const run=bodyName=>vm.runInContext('(function(p){'+body('authProbe')+body(bodyName)+'})('+JSON.stringify({...p,kind})+')',ctx);
  return {run,u,w,timers,clicks:()=>clicks,fetches:()=>fetches};
}
(async()=>{
  let s=scenario({form:true}); assert.equal(s.run('fill'),'SUBMITTED');assert.equal(s.u.value,'demo');assert.equal(s.w.value,'fake-secret');assert.equal(s.clicks(),0);assert.equal(s.run('fill'),'SUBMITTED');assert.equal(s.timers.length,1);s.timers[0]();assert.equal(s.clicks(),1);console.log('PASS credentials filled, deferred submit, no duplicate submit');
  for(const kind of ['RUOYI_ADMIN','THINKPHP_ADMIN','XXL_JOB','OTHER']){s=scenario({kind,form:true});assert.equal(s.run('fill'),'SUBMITTED');assert.equal(s.clicks(),0);assert.equal(s.run('fill'),'SUBMITTED');assert.equal(s.timers.length,1);s.timers[0]();assert.equal(s.clicks(),1);}console.log('PASS all login types defer navigation and prevent duplicate submissions');
  s=scenario({form:true,captcha:true});assert.equal(s.run('fill'),'VERIFICATION');assert.equal(s.timers.length,0);console.log('PASS CAPTCHA requires manual verification');
  s=scenario({form:true,action:'https://other.example.com/login'});assert.equal(s.run('fill'),'WRONG_ORIGIN');assert.equal(s.w.value,'');console.log('PASS cross-origin form rejected');
  s=scenario({url:'https://other.example.com/login',form:true});assert.equal(s.run('fill'),'WRONG_ORIGIN');assert.equal(s.w.value,'');console.log('PASS cross-origin page rejected');
  s=scenario({url:'about:blank'});assert.equal(s.run('fill'),'WAIT');assert.equal(s.run('probe'),'WAIT');s=scenario({ready:'loading'});assert.equal(s.run('probe'),'WAIT');console.log('PASS loading / blank page is retried');
  s=scenario({links:['https://ci.example.com/jenkins/login']});assert.equal(s.run('fill'),'LOGIN_REQUIRED');console.log('PASS Jenkins login link detected');
  s=scenario({links:['https://ci.example.com/jenkins/logout']});assert.equal(s.run('fill'),'ALREADY');assert.equal(s.run('probe'),'FORM_ABSENT');console.log('PASS logged-in session reused');
  s=scenario({authenticated:true});assert.equal(s.run('probe'),'WAIT');await new Promise(r=>setImmediate(r));assert.equal(s.run('probe'),'FORM_ABSENT');assert.equal(s.fetches(),1);console.log('PASS whoAmI confirms session without logout link');
  s=scenario({authenticated:false});assert.equal(s.run('probe'),'WAIT');await new Promise(r=>setImmediate(r));assert.equal(s.run('probe'),'WAIT');console.log('PASS anonymous session does not count as success');
  s=scenario({url:'https://ci.example.com/jenkins/loginError'});assert.equal(s.run('probe'),'LOGIN_REJECTED');console.log('PASS rejected login detected');
})().catch(err=>{console.error(err);process.exitCode=1;});
