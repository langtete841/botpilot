"""Pinned v4.18.42 local WebUI, no account password, no third-party QR.
Only stdio to the owning GUI; credentials and QR sessions stay in memory."""
import base64, hashlib, io, json, os, re, sys, threading, time, urllib.request as u
from pathlib import Path
from urllib.parse import urlsplit
HOST='http://127.0.0.1:6099/api'
PIN='77397ac38d66f46383e48f08f35d5f9d37ec575c22069f62d6c600e73b4521ed'
class NoRedirect(u.HTTPRedirectHandler):
 def redirect_request(self,*a,**kw):return None
class LocalWebUI:
 def __init__(self,opener=None):
  self.opener=opener or u.build_opener(u.ProxyHandler({}),NoRedirect())
  self.cred=None
 def call(self,route,body=None):
  if route not in ('/auth/login','/QQLogin/CheckLoginStatus','/QQLogin/GetQQLoginQrcode','/QQLogin/RefreshQRcode'):raise ValueError()
  headers={'Content-Type':'application/json'}
  if self.cred:headers['Authorization']='Bearer '+self.cred
  with self.opener.open(u.Request(HOST+route,data=json.dumps(body or {}).encode(),headers=headers,method='POST'),timeout=3) as r:
   data=json.loads(r.read(131073))
  if type(data.get('code')) is not int or data['code']!=0:raise ValueError('webui rejected')
  return data.get('data') or {}
 def authenticate(self,token):
  d=self.call('/auth/login',{'hash':hashlib.sha256((token+'.napcat').encode()).hexdigest()})
  if d.get('require2FA') is True:raise PermissionError('2fa')
  c=d.get('Credential')
  if not isinstance(c,str) or not re.fullmatch(r'[A-Za-z0-9+/=]{16,8192}',c):raise ValueError()
  self.cred=c
 def status(self):return self.call('/QQLogin/CheckLoginStatus')
 def refresh(self):return self.call('/QQLogin/RefreshQRcode')
 def qr(self):return self.call('/QQLogin/GetQQLoginQrcode').get('qrcode')
def make_png(url):
 p=urlsplit(url)
 if p.scheme!='https' or not p.hostname or not (p.hostname=='qq.com' or p.hostname.endswith('.qq.com')) or p.username or p.password or p.port not in (None,443) or len(url)>2048:raise ValueError('invalid qr host')
 import qrcode
 img=qrcode.make(url,box_size=7,border=4).convert('RGB')
 out=io.BytesIO();img.save(out,'PNG')
 return base64.b64encode(out.getvalue()).decode()
def owned(root,stamp):
 import psutil
 proc=psutil.Process(root)
 if abs(proc.create_time()-stamp)>2:return False
 script=Path(__file__).resolve().parent/'napcat-qr-personal.ps1'
 if not any(os.path.normcase(os.path.abspath(x))==os.path.normcase(str(script)) for x in proc.cmdline() if x.lower().endswith('.ps1')):return False
 children={c.pid for c in proc.children(recursive=True) if c.create_time()>=proc.create_time()}
 # Reject foreign listeners, wildcard listeners and ambiguous ownership.
 rows=[c for c in psutil.net_connections('tcp') if c.status==psutil.CONN_LISTEN and c.laddr.port==6099]
 return bool(rows) and all(c.laddr.ip=='127.0.0.1' and c.pid in children for c in rows)
def local_token():
 root=Path(__file__).resolve().parent/'components'/'napcat-qr-personal'
 for p in (root,root/'napcat',root/'napcat'/'config',root/'napcat'/'config'/'webui.json'):
  if p.is_symlink() or getattr(p,'is_junction',lambda:False)():raise ValueError()
 if (root/'.bp-approved-sha256').read_text().strip()!=PIN:raise ValueError()
 cfg=json.loads((root/'napcat'/'config'/'webui.json').read_text(encoding='utf-8-sig'))
 if cfg.get('host')!='127.0.0.1' or cfg.get('port')!=6099:raise ValueError()
 token=cfg.get('token')
 if not isinstance(token,str) or not 20<=len(token)<=256:raise ValueError()
 return token
def message(state,qr=None):
 print(json.dumps({'state':state,'qr':qr},ensure_ascii=True),flush=True)
class QRState:
 def __init__(self):
  self.last=None;self.born=0;self.requested=0;self.refresh_count=0;self.stale=None
 def step(self,api,now,manual=False):
  d=api.status();phase=d.get('loginPhase')
  if d.get('isLogin') is True and d.get('coreReady') is True:
   self.__init__();return 'login',None
  if phase in ('qrcode_scanned','initializing') or d.get('qrLoginAccepted') is True:return 'confirm',None
  qr=d.get('qrcodeurl') or (api.qr() if phase=='waiting_qrcode' and not d.get('loginError') else None)
  if d.get('loginError') or phase=='offline':
   if qr:self.stale=qr
   self.last=None
   if manual or (now-self.requested>30 and self.refresh_count<2):
    self.requested=now;self.refresh_count+=1;api.refresh();return 'refresh',None
   return ('error' if self.refresh_count>=2 else 'preparing'),None
  if qr and qr!=self.last and qr!=self.stale:
   self.last=qr;self.born=now;self.requested=0;self.refresh_count=0;self.stale=None;return 'waiting',make_png(qr)
  if manual or ((d.get('loginError') or (self.born and now-self.born>90) or phase=='offline') and now-self.requested>30 and self.refresh_count<2):
   self.requested=now;self.stale=self.last or self.stale;self.last=None;self.refresh_count+=1
   api.refresh();return 'refresh',None
  if self.stale and self.refresh_count>=2:return 'error',None
  return ('waiting' if self.last else 'preparing'),None
def clear_native_qr():
 # Upstream writes its own cache screenshot. Only delete the known owned PNG
 # after login (not while the user may need the genuine native fallback).
 p=Path(__file__).resolve().parent/'components'/'napcat-qr-personal'/'napcat'/'cache'/'qrcode.png'
 try:
  if p.is_file() and not any(x.is_symlink() or getattr(x,'is_junction',lambda:False)() for x in (p,p.parent,p.parent.parent,p.parent.parent.parent)):
   p.unlink()
 except OSError:pass
def main(root,stamp):
 refresh=threading.Event()
 def commands():
  for line in sys.stdin:
   if line.strip()=='refresh':refresh.set()
  os._exit(0)
 threading.Thread(target=commands,daemon=True).start()
 api=LocalWebUI();state=QRState();failures=0
 while True:
  try:
   import psutil
   if abs(psutil.Process(root).create_time()-stamp)>2:break
   if not owned(root,stamp):message('owner');time.sleep(4);continue
   if not api.cred:api.authenticate(local_token())
   manual=refresh.is_set();refresh.clear()
   phase,png=state.step(api,time.monotonic(),manual)
   if phase=='login':clear_native_qr()
   message(phase,png)
   failures=0
  except PermissionError:message('2fa');break
  except Exception:
   failures+=1;api.cred=None
   message('error' if failures>=3 else 'preparing')
   if failures>=3:break
  time.sleep(3)
if __name__=='__main__':
 try:main(int(sys.argv[1]),float(sys.argv[2]))
 except Exception:message('error')
