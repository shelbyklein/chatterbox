#!/usr/bin/python3 -I
"""Deterministic local app-server. Never calls a model or another service."""
import json,sys,time
history = []
def emit(**payload):
 print(json.dumps(payload),flush=True)
for line in sys.stdin:
 m=json.loads(line)
 method=m.get('method')
 p=m.get('params') or {}
 rid=m.get('id')
 if method=='fixture/emit':
  for event in p['events']: emit(**event)
  emit(id=rid,result={})
 elif method=='turn/steer':
  history.append(p)
  time.sleep(.3)
  if p['expectedTurnId']=='lost':
   emit(id=rid,error={'code':-32000,'message':'lost response'})
  else:emit(id=rid,result={'turnId':p['expectedTurnId']})
 elif method=='thread/turns/list':
  emit(id=rid,result={'data':[{'id':'lost','items':[{'type':'userMessage','clientId':history[-1]['clientUserMessageId']}]}]})
 elif method=='fixture/history':emit(id=rid,result={'sent':history})
 elif method=='model/list':emit(id=rid,result={'data':[],'nextCursor':None})
 elif rid is not None:emit(id=rid,result={})
