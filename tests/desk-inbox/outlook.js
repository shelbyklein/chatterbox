// Run the shipped expression against synthetic mailbox rows. Never connects to a mailbox.
const assert = require('node:assert/strict');
const vm = require('node:vm');
const src = require('node:fs').readFileSync('Core/Chatterbox/Engine/DeskWatchers.swift','utf8');
const script = src.split('static let inboxScrapeJS: String = #"""')[1].split('"""#')[0];
async function read({sent=false, compose=false, unread=false, reply='Hi', mailbox='inbox', loaded=true, body=''}={}) {
  let selected=0;
  const row = {
    getAttribute: k => ({'data-convid':'same-thread', 'aria-label':unread?'Unread Ann Lee':'Ann Lee'})[k],
    querySelector:()=>null,querySelectorAll:()=>['Ann Lee','Posters for National Events',selected?'Weekend':reply,'7:46 AM'].map(textContent=>({textContent,children:[]}))
  };
  const tabs = ['Focused','Other'].map((innerText,n)=>({innerText,getAttribute:()=>n===selected?'true':'false',click:()=>{selected=n;}}));
  const location = new URL('https://outlook.cloud.microsoft/mail/'+(sent?'sentitems':mailbox));
  const document={body:{innerText:body},querySelector:s=>s.includes('listbox')?{}:compose && s.includes('contenteditable')?{}:null,
    querySelectorAll:s=>s.includes('data-convid')?(loaded?[row]:[]):s.includes('role="tab"')?tabs:[]};
  const result=JSON.parse(await vm.runInNewContext(script,{window:{location},location,document,setTimeout:f=>f()}));
  assert.equal(selected,0);
  return result.messages;
}
(async()=>{
  const initial=await read();
  assert.equal(initial.length,2);
  assert.equal(initial[0].id,(await read({unread:true}))[0].id);
  assert.notEqual(initial[0].id,(await read({reply:'Second reply'}))[0].id);
  assert.equal((await read({sent:true}))[0].source,'sent');
  await assert.rejects(read({loaded:false}), /Mailbox did not load/);
  assert.equal((await read({loaded:false,body:'This folder is empty'})).length,0);
  await assert.rejects(read({compose:true}));
  await assert.rejects(read({mailbox:'drafts'}));
  console.log('PASS Focused and Other, Sent, reply identity, unread changes and draft exclusion');
})().catch(err=>{console.error(err);process.exitCode=1;});
