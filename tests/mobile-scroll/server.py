import http.server,json,os,uuid,time,threading,struct,zlib
from pathlib import Path
# Isolated fixture: one long project chat whose reply "streams" when the test calls /test/advance.
PORT=int(os.environ.get('CHATTERBOX_TEST_PORT','47410'))
CHAT='33333333-3333-3333-3333-333333333333'
# A token per server run: the app keeps images on disk between runs on the same simulator,
# so a run's image revision must be new for the tall-image test to see it load.
RUN=uuid.uuid4().hex[:8]
revision=1; long_answer=False; extra=[]; streamed=0; send_delay=0; show_image=False; portrait=False; image_requests=0
image_gate=threading.Event();image_gate.set()
IMAGE='22222222-2222-2222-2222-222222222222'
def chunk(kind,data):return struct.pack('!I',len(data))+kind+data+struct.pack('!I',zlib.crc32(kind+data))
PNG=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('!IIBBBBB',320,160,8,2,0,0,0))+chunk(b'IDAT',zlib.compress((b'\0'+bytes((30,150,180))*320)*160))+chunk(b'IEND',b'')
PORTRAIT=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('!IIBBBBB',320,960,8,2,0,0,0))+chunk(b'IDAT',zlib.compress((b'\0'+bytes((30,150,180))*320)*960))+chunk(b'IEND',b'')
send_gate=threading.Event(); send_gate.set()
def item(key,kind,text,streaming=False):
 return dict(id=str(uuid.uuid5(uuid.NAMESPACE_URL,'scroll:'+key)),kind=kind,text=text,isStreaming=streaming,isCommentary=False,isPending=False,attachments=[],isQueued=False)
def summary():return {'id':CHAT,'title':'Long chat','project':'Long chat','backend':'claude','isRunning':streamed>0 or any(i.get('toolState')=='running' or i['isStreaming'] for i in extra),'isWaitingOnYou':any(i['isPending'] for i in extra),'updatedAt':'2026-10-02T00:00:00Z'}
def items():
 out=[]
 for n in range(1,31):
  out.append(item(f'u{n}','user',f'Question {n:02d}'))
  out.append(item(f'a{n}','assistant',f'Answer {n:02d}. '+'This is a reply with enough words to wrap across a few lines on a phone. '*3))
  if n==30 and long_answer:
   out[-1]['text']='Answer 30. Start of the long reply.\n\n'+'\n\n'.join('Section %02d. '%k+'A long answer to read from the beginning. '*4 for k in range(1,15))+'\n\nEnd of the long reply.'
   out.append(dict(item('waiting','user','Queued draft'),isQueued=True))
  if n==29 and show_image:
   out[-1]['attachments']=[dict(id=IMAGE,name='Reading proof.png',mediaType='image/png',isImage=True,revision=f'portrait-{RUN}-{revision}' if portrait else f'reading-{RUN}')]
   if any(r['text']=='Image dimensions received' for r in extra):out[-1]['attachments'][0].update(width=320,height=960)
 if streamed:out.append(item('stream','assistant','Streaming reply. '+'More text arrives. '*streamed*4,True))
 return out+extra
def detail():
 options={'backend':'claude','model':'default','effort':'','mode':'default','claudeModels':[{'id':'default','name':'Default','detail':'Recommended','efforts':[]}],'codexModels':[],'modes':[{'id':'default','title':'Default','detail':'Ask before changes','systemImage':'lock','isUnrestricted':False}],'presets':[]}
 return {'revision':revision,'summary':summary(),'settings':'Claude · Opus','items':items(),'earlierCount':0,'options':options}
class Handler(http.server.BaseHTTPRequestHandler):
 def log_message(self,*a):pass
 def reply(self,x,status=200):
  b=json.dumps(x).encode();self.send_response(status);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(b)));self.send_header('Cache-Control','no-store');self.end_headers()
  try:self.wfile.write(b)
  except BrokenPipeError:pass
 def do_POST(self):
  global revision,streamed,send_delay,extra,show_image,portrait,image_requests,long_answer
  body=json.loads(self.rfile.read(int(self.headers.get('Content-Length',0))) or b'{}')
  if self.path=='/v1/pair':return self.reply({'token':'fixture','macName':'Regression Mac','addresses':['127.0.0.1']})
  if self.path=='/test/advance':streamed+=1;revision+=1;return self.reply({'revision':revision})
  if self.path=='/test/respond':
   step=int(body['step'])
   reply=item('response','assistant',('More text arrives. '*8+'\n\n')*(step*10)+f'Latest line {step}',True)
   if extra[-1]['id']==reply['id']:extra[-1]=reply
   else:extra.append(reply)
   revision+=1;return self.reply({})
  if self.path=='/test/multipart':
   extra=[item('last-prompt','user','Prepare the final layout'),
          dict(item('progress','assistant','Checking the layout'),isCommentary=True),
          item('first','assistant','The layout is ready to review.'),
          item('file','image','Layout preview'),
          item('more','assistant','The next steps are below.\n\n'+'\n\n'.join('Review the layout and typography. '*5 for _ in range(8))),
          dict(item('final','assistant','End of this answer.'),workedSeconds=80),
          dict(item('queue','user','Queued draft'),isQueued=True)]
   revision+=1;return self.reply({})
  if self.path=='/test/working':
   extra=[item('working-prompt','user','Review the report'),
          dict(item('tool','tool','Read report'),toolState='running'),
          dict(item('progress','assistant','Checking the report pages'),isCommentary=True)]
   revision+=1;return self.reply({})
  if self.path=='/test/live':
   streamed=1
   extra=[dict(item('progress','assistant','Latest progress update'),isCommentary=True)]
   revision+=1;return self.reply({})
  if self.path=='/test/async':
   streamed=1
   question=dict(id='size',header='Layout',question='Which size should I use?',options=[dict(label='Large',detail=''),dict(label='Small',detail='')],multiSelect=False,isSecret=False)
   extra=[dict(item('ask','questions',question['question']),asyncQuestionState='open',questions=[question]),
          dict(item('trailing','assistant','Working on another step. '*80),isCommentary=True),item('last-progress','notice','Last progress line')]
   revision+=1;return self.reply({})
  if self.path=='/test/pending':
   extra=[dict(item('pending','approval','Review this change?'),isPending=True,approval={'state':'pending','isPlan':False}),
          item('trailing','notice','Another status update. '*80),item('last-status','notice','Last status line')]
   revision+=1;return self.reply({})
  if self.path=='/test/new-turn':
   extra+=[item('incoming','user','New prompt from another device'),item('answer','assistant','Reply from another device')]
   revision+=1;return self.reply({})
  if self.path=='/test/table':
   sample="""Monthly summary

| | Amount |
| --- | ---: |
| Income | $5,200.00 |
| Regular bills | −$1,750.00 |
| Other expenses | −$370.00 |
| **Balance after covering the remaining costs for the whole project** | **$3,080.00** |

Next period

| Category | Planned | Actual |
| --- | ---: | ---: |
| Supplies and packaging | $420.00 | $399.00 |
| Shipping | $175.00 | $182.00 |"""
   extra=[item('table','assistant',sample)]
   revision+=1;return self.reply({})
  if self.path=='/test/wide-table':
   sample="| "+' | '.join('Period %02d projection'%n for n in range(1,9))+" |\n|"+'---|'*8+"\n| "+' | '.join('$%d.00'%(n*100) for n in range(1,9))+" |"
   extra=[item('wide-table','assistant',sample)]
   revision+=1;return self.reply({})
  if self.path=='/test/code':
   fence=chr(96)*3
   extra=[item('code','assistant','Scroll this code sample.\n\n'+fence+'swift\nlet horizontalExample = "'+'wide '*60+'"\n'+fence)]
   revision+=1;return self.reply({})
  if self.path=='/test/finished':
   extra=[item('latest','user','Finish the report'),dict(item('progress','assistant','Checking the report'),isCommentary=True),
          item('result','assistant','The report is ready.'),item('file','image','Report preview'),
          item('saved','notice','Saved to the project'),dict(item('waiting','user','Queued draft'),isQueued=True)]
   revision+=1;return self.reply({})
  if self.path=='/test/long':long_answer=True;revision+=1;return self.reply({})
  if self.path=='/test/reset':
   long_answer=False
   streamed=0;extra=[];send_delay=0;show_image=False;portrait=False;image_requests=0;image_gate.set();send_gate.set();revision+=1;return self.reply({'revision':revision})
  if self.path=='/test/image':show_image=True;revision+=1;return self.reply({})
  if self.path=='/test/hold-image':show_image=True;portrait=True;image_gate.clear();revision+=1;return self.reply({})
  if self.path=='/test/image-size':
   extra.append(item('known-size','notice','Image dimensions received'));revision+=1;return self.reply({})
  if self.path=='/test/release-image':image_gate.set();return self.reply({})
  if self.path=='/test/delay':send_delay=float(body.get('seconds',0));return self.reply({})
  if self.path=='/test/hold':send_gate.clear();return self.reply({})
  if self.path=='/test/release':send_gate.set();return self.reply({})
  if self.path=='/v1/chats/'+CHAT+'/messages':
   send_gate.wait(timeout=30)
   time.sleep(send_delay)
   extra.append(item(f'sent{len(extra)}','user','Sent from the test '+str(len(extra))+'\n'+body.get('text','')));revision+=1
   return self.reply(detail())
  self.send_error(404)
 def do_GET(self):
  global image_requests
  if self.path=='/test/image-requests':return self.reply({'count':image_requests})
  if '/files/' in self.path:
   image_requests+=1;image_gate.wait(timeout=30);data=PORTRAIT if portrait else PNG
   self.send_response(200);self.send_header('Content-Type','image/png');self.send_header('Content-Length',str(len(data)));self.end_headers()
   try:self.wfile.write(data)
   except (BrokenPipeError,ConnectionResetError):pass
   return
  if self.path.split('?')[0]=='/v1/chats':return self.reply({'revision':revision,'groups':[{'id':'projects','kind':'projects','title':'Projects','chats':[summary()]}]})
  if self.path=='/v1/addresses':return self.reply({'addresses':['127.0.0.1']})
  if self.path.startswith('/v1/chats/'+CHAT):return self.reply({'unchanged':True,'revision':revision} if f'?since={revision}' in self.path else detail())
  self.send_error(404)
# The port: CHATTERBOX_TEST_PORT, or 0 for a free one (start_test_server, test-hygiene.sh);
# the one it got goes to CHATTERBOX_TEST_PORT_FILE once it's listening.
server=http.server.ThreadingHTTPServer(('127.0.0.1',PORT),Handler)
PORT=server.server_address[1]
if os.environ.get('CHATTERBOX_TEST_PORT_FILE'):
 open(os.environ['CHATTERBOX_TEST_PORT_FILE']+'.tmp','w').write(str(PORT));os.rename(os.environ['CHATTERBOX_TEST_PORT_FILE']+'.tmp',os.environ['CHATTERBOX_TEST_PORT_FILE'])
print('listening on 127.0.0.1:%d'%PORT,flush=True)
server.serve_forever()
