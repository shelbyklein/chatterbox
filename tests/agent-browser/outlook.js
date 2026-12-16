'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const vm=require('node:vm');
const {spawnSync}=require('node:child_process');
const source=fs.readFileSync('bin/agent-browser','utf8');
const helpers=source.slice(source.indexOf('function watcherTab'),source.indexOf('async function cmdTabs'));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'mail-readback-'));
const expected={subject:'Re: Preview',body:'Please review the attached proof.',recipients:['editor@example.org'],attachments:['v5.pdf']};
async function verify({empty=false,missing=false,wrong=false,duplicate=false,quoted=false}={}) {
  let clicked=false;
  const row={querySelectorAll:()=>[{textContent:expected.subject}],getAttribute:()=>null,click:()=>{clicked=true;}};
  const chip=(label,title)=>({getAttribute:k=>k==='aria-label'?label:k==='title'?title:null, title, closest:()=>null,hasAttribute:()=>false,getClientRects:()=>[1]});
  const editor={getClientRects:()=>[1],closest:()=>null,contains:()=>false,
    cloneNode:()=>({querySelectorAll:()=>[],textContent:empty?'':quoted?'Earlier discussion '+expected.body:expected.body})};
  const dom={
    querySelector:s=>s.includes('subject')?{value:expected.subject}:null,
    querySelectorAll:s=>{
      if(s.includes('data-convid'))return duplicate?[row,row]:[row];
      if(s.includes('contenteditable'))return clicked?[editor]:[];
      return [chip('Remove recipient',wrong?'wrong@example.org':expected.recipients[0]),...missing?[]:[chip('Remove attachment','v5.pdf')]];
    }
  };
  const context=vm.createContext({URL,fs,path,BROWSER_ROOT:root,location:new URL('https://outlook.office.com/mail/0/drafts'),document:dom,setTimeout:fn=>fn()});
  vm.runInContext(helpers,context);
  const got=await context.reopenOutlookDraft(expected.subject);
  assert.ok(clicked);
  return context.compareDraft(expected,got);
}
(async()=>{
  try {
    assert.equal((await verify()).verified,true);
    for(const opt of ['empty','missing','wrong','duplicate','quoted'])await assert.rejects(verify({[opt]:true}),undefined,opt);
    const ctx=vm.createContext({URL,fs,path,BROWSER_ROOT:root});
    vm.runInContext(helpers,ctx);
    fs.mkdirSync(path.join(root,'watcher-tabs'));
    fs.writeFileSync(path.join(root,'watcher-tabs','watch'),'inbox');
    const tab={id:'watch',url:'https://outlook.office.com/mail/inbox'};
    assert.equal(ctx.mailAccess(tab,'arch','chat'),'watcher-read-only');
    tab.id='own';
    assert.equal(ctx.mailAccess(tab,'chat','chat'),'session-owned');
    assert.equal(ctx.mailAccess(tab,'someone-else','chat'),'other-session');
    assert.equal(ctx.outlookURL('https://outlook.office.com.evil.example/'),null);
    const broken=path.join(root,'node');
    fs.writeFileSync(broken,'#!/bin/sh\necho "dyld: Library not loaded: libsimdjson.dylib" >&2\nexit 1\n',{mode:0o700});
    const wrapper=source.split('\n').slice(0,2).join('\n').replaceAll('/opt/homebrew/bin/node',broken);
    const result=spawnSync('/bin/sh',['-c',wrapper],{encoding:'utf8'});
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/brew upgrade node/);
    assert.match(result.stderr,/brew reinstall node/);
    console.log('PASS Outlook reopen and readback, blank or quoted body, missing attachment, wrong recipient, duplicate drafts, watcher tab roles and Node diagnosis');
  } finally {
    fs.rmSync(root,{recursive:true,force:true});
  }
})().catch(e=>{console.error(e);process.exitCode=1;});
