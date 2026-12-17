#!/usr/bin/python3
import json,os,sys,time
root=os.environ['CHATTERBOX_DATA_DIR']
def out(v): print(json.dumps(v),flush=True)
for line in sys.stdin:
    r=json.loads(line); method=r.get('method'); p=r.get('params') or {}
    profile='Fixture standing rule' in line and 'Codex fixture agent' in line
    with open(root+'/codex-requests.jsonl','a') as f:
        f.write(json.dumps({'method':method,'profile':profile,'threadId':p.get('threadId'),'turnId':p.get('turnId'),'model':p.get('model'),'window':(p.get('config') or {}).get('model_context_window')})+'\n')
    if 'id' not in r:continue
    if method=='thread/resume' and p['threadId']=='fail':
        out({'id':r['id'],'error':{'code':-32000,'message':'Original thread unavailable'}}); continue
    if method=='thread/resume':
        time.sleep(.12)
        result={'thread':{'id':p['threadId']}}
    elif method in ('thread/start','thread/fork'):
        result={'thread':{'id':'fresh' if method=='thread/start' else 'branch'}}
    elif method=='turn/start':
        out({'id':r['id'],'result':{'turn':{'id':'test-turn'}}})
        out({'method':'turn/completed','params':{'threadId':p['threadId'],'turn':{'id':'test-turn','status':'completed'}}})
        continue
    elif method=='thread/unsubscribe':
        result={'status':'unsubscribed'}
    elif method=='turn/interrupt':
        if p['threadId']!='never-stops':
            out({'method':'turn/completed','params':{'threadId':p['threadId'],'turn':{'id':p['turnId'],'status':'interrupted'}}})
        result={}
    elif method=='thread/read':
        status='unknown' if p['threadId']=='unknown-state' else ('active' if p['threadId']=='missing-active' else 'idle')
        turns=[{'id':'recovered-turn','status':'inProgress'}] if status=='active' else []
        result={'thread':{'id':p['threadId'],'status':{'type':status},'turns':turns}}
    elif method=='model/list':result={'data':[]}
    elif method=='test/slow':time.sleep(.3);result={}
    else:result={}
    out({'id':r['id'],'result':result})
