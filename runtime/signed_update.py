"""Private updater. The production trust anchor is pinned, with context-separated signatures.
No secrets in output, URLs/redirects must be HTTPS; never execute an unsigned ZIP.
Only managed program files are replaced. Runtime/user data is never merged.
"""
from __future__ import annotations
import argparse, base64, hashlib, io, json, os, re, shutil, stat, subprocess, sys, time, tempfile, urllib.request as u, urllib.error, zipfile
from pathlib import Path, PurePosixPath
from urllib.parse import urlsplit
PIN='YOUR_PUBLIC_KEY'
DOMAIN=b'BotPilotUpdateManifest-v1\x00'
ENDPOINT='https://example.com/your-server/api/v1/update-manifest'
MAX=1024*1024*1024
VERSION=re.compile(r'^20\d{6}-App2-Opt\d{1,3}$')
SHA=re.compile(r'^[a-f0-9]{64}$')
class UpdateError(Exception):pass
def fail(code):raise UpdateError(code)
def digest(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 return h.hexdigest()
def version(v):
 if not isinstance(v,str) or not VERSION.fullmatch(v):fail('E_VERSION')
 return (int(v[:8]),int(v.rsplit('Opt',1)[1]))
def b64(s):
 return base64.urlsafe_b64decode(s+'='*(-len(s)%4))
def safe_url(s):
 try:
  p=urlsplit(s)
  return p.scheme=='https' and p.hostname and p.port in (None,443) and not(p.username or p.password or p.fragment) and len(s)<=2048
 except Exception:return False
class Redirect(u.HTTPRedirectHandler):
 def redirect_request(self,req,fp,code,msg,headers,newurl):
  if not safe_url(newurl):fail('E_SOURCE')
  return super().redirect_request(req,fp,code,msg,headers,newurl)
def opener():return u.build_opener(Redirect())
def manifest(raw,pin=PIN):
 from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
 try:
  if len(raw)>131072:fail('E_MANIFEST')
  env=json.loads(raw)
  payload=b64(env['manifest']);sig=b64(env['signature'])
  Ed25519PublicKey.from_public_bytes(b64(pin)).verify(sig,DOMAIN+payload)
  m=json.loads(payload)
 except UpdateError:raise
 except Exception:fail('E_SIGNATURE')
 if m.get('schema')!=1:fail('E_MANIFEST')
 version(m.get('version'));version(m.get('minimum'))
 if version(m['minimum'])>version(m['version']):fail('E_VERSION')
 if type(m.get('size')) is not int or not 0<m['size']<=MAX or not SHA.fullmatch(str(m.get('sha256',''))):fail('E_MANIFEST')
 urls=m.get('urls')
 if not isinstance(urls,list) or not 2<=len(urls)<=8 or len(set(urls))!=len(urls) or not all(safe_url(x) for x in urls) or len({urlsplit(x).hostname for x in urls})<2:fail('E_SOURCE')
 if not isinstance(m.get('notes'),str) or len(m['notes'])>1500 or not isinstance(m.get('published'),str) or not re.fullmatch(r'20\d\d-\d\d-\d\d',m['published']) or type(m.get('mandatory')) is not bool:fail('E_MANIFEST')
 return m
def atomic(path,data):
 path.parent.mkdir(parents=True,exist_ok=True)
 # Unique O_EXCL sibling: do not delete a customer's similarly-named file.
 fd,name=tempfile.mkstemp(prefix='.'+path.name+'.bp-',dir=path.parent)
 temp=Path(name)
 try:
  with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())
  os.replace(temp,path)
 finally:
  if temp.exists():temp.unlink()
def read_manifest(net=None):
 net=net or opener()
 try:
  with net.open(ENDPOINT,timeout=12) as res:return res.read(131073)
 except Exception:fail('E_UPDATE_SOURCE')
def current(root):
 return (root/'VERSION.txt').read_text(encoding='utf-8-sig').splitlines()[0].strip()
def check_version(m,root,repair=False):
 v=version(current(root));n=version(m['version'])
 if v<version(m['minimum']):fail('E_MIN_VERSION')
 if n<v:fail('E_DOWNGRADE')
 if n==v and not repair:fail('I_CURRENT')
def download(m,dest,net=None,clock=time.monotonic,progress=lambda *args:None):
 net=net or opener();part=dest.with_suffix('.part')
 def complete():
  if part.is_file() and part.stat().st_size==m['size']:
   if digest(part)!=m['sha256']:
    os.replace(part,part.with_name(part.name+'.bad-'+str(time.time_ns())));return False
   os.replace(part,dest);return True
  return False
 if dest.is_file() and dest.stat().st_size==m['size'] and digest(dest)==m['sha256']:return
 if dest.exists():os.replace(dest,dest.with_name(dest.name+'.bad-'+str(time.time_ns())))
 if complete():return
 ranked=[]
 for url in m['urls']:
  try:
   start=clock();req=u.Request(url,headers={'Range':'bytes=0-65535','Accept-Encoding':'identity'})
   with net.open(req,timeout=5) as r:
    b=r.read(65536)
    if r.status==206 and len(b)==min(65536,m['size']):ranked.append((len(b)/max(.001,clock()-start),url))
  except Exception:pass
 order=list(dict.fromkeys([x[1] for x in sorted(ranked,reverse=True)]+m['urls']))
 for url in order:
  for _ in range(2):
   try:
    n=part.stat().st_size if part.exists() else 0
    if n>m['size']:os.replace(part,part.with_name(part.name+'.bad-'+str(time.time_ns())));n=0
    req=u.Request(url,headers={'Accept-Encoding':'identity',**({'Range':f'bytes={n}-'} if n else {})})
    with net.open(req,timeout=10) as r:
     if n and r.status==200:
      os.replace(part,part.with_name(part.name+'.range-'+str(time.time_ns())));continue
     if (n and (r.status!=206 or r.headers.get('Content-Range')!=f'bytes {n}-{m["size"]-1}/{m["size"]}')) or (not n and r.status!=200):fail('E_RANGE')
     start=clock();window=n;window_t=start;last_report=start
     with part.open('ab' if n else 'wb') as f:
      while n<m['size']:
       b=r.read(min(65536,m['size']-n+1))
       if not b:break
       n+=len(b)
       if n>m['size']:fail('E_SIZE')
       f.write(b);now=clock()
       if now-start>600:fail('E_TIMEOUT')
       if now-last_report>=1:
        progress(n,m['size'],int((n-window)/max(.001,now-window_t)));last_report=now
       if now-window_t>=20:
        rate=(n-window)/(now-window_t)
        if rate<40960 and m['size']-n>1048576:fail('E_SLOW')
        window=n;window_t=now
      if n==m['size'] and r.read(1):fail('E_SIZE')
      f.flush();os.fsync(f.fileno())
     if complete():progress(m['size'],m['size'],0);return
   except (OSError,ValueError,UpdateError,urllib.error.URLError) as e:
    if isinstance(e,UpdateError) and str(e)=='E_SIZE' and part.exists():os.replace(part,part.with_name(part.name+'.bad-'+str(time.time_ns())))
  progress(-1,m['size'],0)
 fail('E_DOWNLOAD_HASH')
def protected(rel):
 p=PurePosixPath(rel);parts=p.parts
 if not parts or len(parts)>12 or p.is_absolute() or ':' in rel or '\\' in rel or any(x in ('','.','..') or x[-1:] in (' ','.') or re.search(r'[<>:"|?*\x00-\x1f]',x) or re.match(r'(?i)^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',x) for x in parts):return True
 if parts[0]!='runtime':return len(parts)!=1 and not (len(parts)==2 and parts[0]=='后台账号密码' and parts[1].endswith('.txt'))
 if len(parts)==2:return not (p.suffix.lower() in ('.ps1','.py','.exe','.json','.txt') and p.name not in ('bot-config.json','botpilot-running.json','qq-reply-status.json','qq-reply-stage.txt','wx-guard-ready.json','qq-reply-enable.request'))
 if parts[1]=='components':return rel not in ('runtime/components/uv-x86_64-pc-windows-msvc.zip','runtime/components/放置组件说明.txt','runtime/components/wheelhouse/放依赖文件在这里.txt')
 return parts[1] not in ('licenses','onboarding','media-onboarding','update-maintainer')
def safe_path(root,rel):
 if protected(rel):fail('E_PATH')
 p=root
 for name in PurePosixPath(rel).parts:
  p=p/name
  if p.is_symlink() or getattr(p,'is_junction',lambda:False)():fail('E_LINK')
 return p
def extract(archive,stage,expected_version):
 with zipfile.ZipFile(archive) as z:
  paths={};total=0
  for e in z.infolist():
   if e.is_dir():continue
   if not e.filename.startswith('机器人部署/'):fail('E_ZIP')
   rel=e.filename.split('/',1)[1]
   if protected(rel) or rel.casefold() in paths or stat.S_ISLNK(e.external_attr>>16):fail('E_ZIP_PATH')
   total+=e.file_size
   if total>2*MAX or len(paths)>2000:fail('E_ZIP_SIZE')
   paths[rel.casefold()]=rel
   target=safe_path(stage,rel);target.parent.mkdir(parents=True,exist_ok=True)
   with z.open(e) as src,target.open('xb') as dst:shutil.copyfileobj(src,dst)
 manifest_path=stage/'文件校验-SHA256.txt'
 expected={}
 for line in manifest_path.read_text(encoding='utf-8-sig').splitlines():
  hash_,sep,rel=line.partition('  ');rel=rel.replace('\\','/')
  if not sep or not SHA.fullmatch(hash_.lower()) or protected(rel) or rel.casefold() in expected:fail('E_FILE_MANIFEST')
  expected[rel.casefold()]=(rel,hash_.lower())
 if set(paths)-{'文件校验-sha256.txt'}!=set(expected):fail('E_FILE_MANIFEST')
 for rel,h in expected.values():
  if digest(safe_path(stage,rel))!=h:fail('E_FILE_HASH')
 if current(stage)!=expected_version:fail('E_VERSION')
 for name in ('机器人部署.exe','runtime/app.ps1','runtime/授权核心.exe','runtime/install.ps1','runtime/start.ps1'):
  if not (stage/name).is_file():fail('E_FILE_MANIFEST')
 return sorted(paths.values(),key=lambda x:(x=='VERSION.txt',x))
def data_snapshot(root):
 # Record only hashes, not paths outside memory; never output the map.
 out={}
 for base in ('runtime/astrbot-data','runtime/.runtime','runtime/components','runtime/bot-config.json'):
  p=root/base
  if not p.exists():continue
  seq=[p] if p.is_file() else p.rglob('*')
  for q in seq:
   rel=q.relative_to(root).as_posix()
   if q.is_symlink() or getattr(q,'is_junction',lambda:False)():fail('E_DATA_LINK')
   if q.is_file() and protected(rel):out[rel]=digest(q)
 return out
def write_state(work,state):atomic(work/'journal.json',json.dumps(state,ensure_ascii=False).encode())
def recover(root,work):
 journal=work/'journal.json'
 if not journal.exists():return False
 st=json.loads(journal.read_bytes())
 if st.get('phase')=='committed':journal.unlink();return False
 if st.get('phase') not in ('prepared','applying','checking'):fail('E_JOURNAL')
 for row in reversed(st['files']):
  rel=row['path'];target=safe_path(root,rel)
  if row['old'] is None:
   if target.is_file() and digest(target)==row['new']:target.unlink()
   elif target.exists():fail('E_RECOVERY_CONFLICT')
  else:
   backup=safe_path(work/'program-backup',rel)
   if not backup.is_file() or digest(backup)!=row['old']:fail('E_BACKUP')
   if target.exists() and digest(target) not in (row['old'],row['new']):fail('E_RECOVERY_CONFLICT')
   atomic(target,backup.read_bytes())
 journal.unlink()
 return True
def transaction(root,work,archive,m,selfcheck=lambda root:True,inject=lambda phase:None,space=shutil.disk_usage,repair=False):
 if (work/'journal.json').exists():fail('E_RECOVER_FIRST')
 # Never treat a valid SHA as permission to overwrite an arbitrary pre-existing file.
 stage=work/'staged';backup=work/'program-backup'
 for q in (stage,backup):
  if q.is_symlink() or getattr(q,'is_junction',lambda:False)():fail('E_LINK')
  if q.exists():shutil.rmtree(q)
  q.mkdir(parents=True)
 if space(root).free<max(m['size']*5,64*1024*1024):fail('E_SPACE')
 if archive.stat().st_size!=m['size'] or digest(archive)!=m['sha256']:fail('E_HASH')
 rels=extract(archive,stage,m['version'])
 if (root/'runtime/VERSION.txt').read_bytes()!=(stage/'runtime/VERSION.txt').read_bytes():fail('E_ENGINE_VERSION')
 # Existing package manifest establishes exact old program bytes. Local edits
 # are data conflicts rather than being overwritten.
 old_manifest=root/'文件校验-SHA256.txt'
 old={'文件校验-SHA256.txt':digest(old_manifest)}
 for line in old_manifest.read_text(encoding='utf-8-sig').splitlines():
  hash_,sep,rel=line.partition('  ');rel=rel.replace('\\','/')
  if not sep or not SHA.fullmatch(hash_.lower()) or protected(rel) or rel in old:fail('E_FILE_MANIFEST')
  old[rel]=hash_.lower()
 before=data_snapshot(root);rows=[]
 for rel in rels+sorted(set(old)-set(rels)):
  target=safe_path(root,rel);src=safe_path(stage,rel)
  if target.exists():
   if not target.is_file() or rel not in old:fail('E_DATA_CONFLICT')
   if digest(target)!=old[rel] and not (repair and rel in rels and version(m['version'])==version(current(root))):fail('E_DATA_CONFLICT')
  h=digest(target) if target.exists() else None
  new=digest(src) if src.is_file() else None
  if new is None and h is None:continue
  if h:
   dest=safe_path(backup,rel);dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(target,dest)
   if digest(dest)!=h:fail('E_BACKUP')
  rows.append({'path':rel,'old':h,'new':new})
 st={'phase':'prepared','files':rows};write_state(work,st);inject('prepared')
 try:
  st['phase']='applying';write_state(work,st)
  for row in rows:
   inject('before:'+row['path'])
   target=safe_path(root,row['path'])
   if row['new'] is None:
    if target.exists():target.unlink()
   else:atomic(target,safe_path(stage,row['path']).read_bytes())
  st['phase']='checking';write_state(work,st);inject('checking')
  # Self-check receives only staging, not the live install/customer data.
  if not selfcheck(stage):fail('E_SELF_CHECK')
  if any((digest(safe_path(root,r['path'])) if safe_path(root,r['path']).is_file() else None)!=r['new'] for r in rows) or data_snapshot(root)!=before:fail('E_SELF_CHECK')
  st['phase']='committed';write_state(work,st);(work/'journal.json').unlink()
 except Exception as e:
  if isinstance(e,UpdateError) and str(e)=='E_ENGINE_STILL_RUNNING':raise
  recover(root,work);raise
def static_check(root):
 import ast
 for p in (root/'runtime').glob('*.py'):
  ast.parse(p.read_text(encoding='utf-8-sig'))
 for p in (root/'runtime'/'onboarding').glob('*.py'):ast.parse(p.read_text(encoding='utf-8-sig'))
 if os.name=='nt':
  ps=Path(os.environ['SystemRoot'])/'System32/WindowsPowerShell/v1.0/powershell.exe'
  script="$ErrorActionPreference='Stop';Get-ChildItem -LiteralPath . -Filter *.ps1 | ForEach-Object {$e=$null;$t=$null;[Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$t,[ref]$e)|Out-Null;if($e.Count){exit 2}};exit 0"
  r=subprocess.run([str(ps),'-NoProfile','-NonInteractive','-Command',script],cwd=root/'runtime',timeout=30,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
  if r.returncode:return False
 return True
def live_check(staged):
 # Run exact native engine against a freshly initialized synthetic profile,
 # never with customer API, plugins, chat or login state.
 if not static_check(staged):return False
 if os.name!='nt':return True
 import secrets,socket,psutil,importlib.util
 with socket.socket() as sock:
  sock.settimeout(.3)
  if sock.connect_ex(('127.0.0.1',6185))==0:return False
 profile=staged.parent/'selfcheck-profile'
 if profile.exists():shutil.rmtree(profile)
 profile.mkdir()
 credential='Bp1!'+secrets.token_hex(24)
 env=dict(os.environ,ASTRBOT_ROOT=str(profile),ASTRBOT_DISABLE_METRICS='1',ASTRBOT_DASHBOARD_INITIAL_PASSWORD=credential,DASHBOARD_HOST='127.0.0.1',DASHBOARD_PORT='6185')
 env.pop('ASTRBOT_RESET_DASHBOARD_PASSWORD',None)
 opts=dict(cwd=profile,env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 try:
  init=subprocess.run([sys.executable,'-m','astrbot.cli','init','--yes'],stdin=subprocess.DEVNULL,timeout=60,**opts)
  if init.returncode:return False
  cfg=json.loads((profile/'data/cmd_config.json').read_text(encoding='utf-8-sig'))
  # Fresh profile only; assert no configured external platforms/accounts.
  if any(isinstance(x,dict) and x.get('enable') for x in cfg.get('platform',[])) or cfg.get('provider'):return False
  username=cfg.get('dashboard',{}).get('username','astrbot')
  # Use native password setup to clear the first-run change-password gate
  # on this synthetic profile only; never send real credentials.
  env.pop('ASTRBOT_DASHBOARD_INITIAL_PASSWORD',None)
  native=subprocess.run([sys.executable,str(staged/'runtime'/'set_dashboard_password.py'),'set-custom'],input=json.dumps({'username':username,'password':credential}).encode()+b'\n',timeout=45,**opts)
  if native.returncode!=0:return False
  spec=importlib.util.spec_from_file_location('bp_update_live_auth',staged/'runtime'/'live_auth.py')
  auth=importlib.util.module_from_spec(spec);spec.loader.exec_module(auth)
  engine=subprocess.Popen([sys.executable,str(staged/'runtime'/'bp_engine.py')],stdin=subprocess.PIPE,**opts)
  started=None
  try:
   started=psutil.Process(engine.pid).create_time()
   deadline=time.monotonic()+90
   while time.monotonic()<deadline and engine.poll() is None:
    if auth.owner_alive(engine.pid,started):
     if auth.native_login(engine.pid,started,username,credential)=='authenticated':return True
    time.sleep(2)
   return False
  finally:
   if engine.poll() is None:
    try:engine.stdin.write(b'STOP\n');engine.stdin.flush();engine.wait(timeout=25)
    except (OSError,subprocess.TimeoutExpired):
     # This is a known disposable test process, not a customer engine.
     try:
      parent=psutil.Process(engine.pid)
      if started is not None and abs(parent.create_time()-started)<2:
       owned=[(x,x.create_time()) for x in parent.children(recursive=True)]
       for x,stamp in reversed(owned):
        if x.is_running() and abs(x.create_time()-stamp)<.01:x.terminate()
       if parent.is_running():parent.terminate()
       engine.wait(timeout=10)
     except (psutil.Error,subprocess.TimeoutExpired):raise UpdateError('E_ENGINE_STILL_RUNNING')
 except (OSError,ValueError,KeyError,subprocess.SubprocessError):return False
 finally:
  # Isolated profile contains only fresh synthetic credentials/config.
  try:shutil.rmtree(profile)
  except OSError:pass
def backup_space(root,m):
 total=0
 for cur,dirs,names in os.walk(root,followlinks=False):
  if Path(cur)==root:dirs[:]=[x for x in dirs if x!='.bp-update']
  for name in dirs+names:
   p=Path(cur)/name
   if p.is_symlink() or getattr(p,'is_junction',lambda:False)():fail('E_DATA_LINK')
  total+=sum((Path(cur)/n).stat().st_size for n in names)
 if shutil.disk_usage(root).free<total+m['size']*5+64*1024*1024:fail('E_SPACE')
def main():
 a=argparse.ArgumentParser();a.add_argument('action',choices=('check','prepare','apply','recover'));a.add_argument('--root',required=True);a.add_argument('--repair',action='store_true');a.add_argument('--expected',default='');a.add_argument('--resume',action='store_true');q=a.parse_args()
 root=Path(q.root).resolve();work=root/'.bp-update';safe_work=False;lock_owned=False
 try:
  work.mkdir(exist_ok=True)
  if work.is_symlink() or getattr(work,'is_junction',lambda:False)():fail('E_LINK')
  if any(x.is_symlink() or getattr(x,'is_junction',lambda:False)() for x in work.rglob('*')):fail('E_LINK')
  safe_work=True
  # Cross-process lock, retained by kernel through script lifetime; crash releases it.
  lock=(work/'lock').open('a+b')
  if os.name=='nt':
   import msvcrt
   lock.write(b'0');lock.flush();lock.seek(0);msvcrt.locking(lock.fileno(),msvcrt.LK_NBLCK,1)
  else:
   import fcntl
   fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
  lock_owned=True
  def resume_intent():
   try:return json.loads((work/'resume.json').read_bytes()).get('resume') is True
   except (OSError,ValueError,AttributeError):return False
  if q.action=='recover':
   # Do not restore program files while a local backend remains alive.
   import socket
   with socket.socket() as sock:
    sock.settimeout(.3)
    if sock.connect_ex(('127.0.0.1',6185))==0:fail('E_RUNNING')
   had=(work/'journal.json').exists();restored=recover(root,work)
   if had or (work/'resume.json').exists():atomic(work/'result.json',json.dumps({'ok':False,'code':'I_RECOVERED','resume':resume_intent()}).encode())
   print(json.dumps({'ok':True,'recovered':restored}));return
  if (work/'journal.json').exists():fail('E_RECOVER_FIRST')
  raw=read_manifest() if q.action in ('check','prepare') else (work/'manifest.json').read_bytes()
  m=manifest(raw);check_version(m,root,q.repair)
  if q.action=='check':
   print(json.dumps({'ok':True,'version':m['version'],'size':m['size'],'notes':m['notes'],'sha256':m['sha256']},ensure_ascii=True));return
  if q.expected!=m['sha256']:fail('E_CHANGED')
  if q.action=='prepare':
   atomic(work/'progress.json',json.dumps({'bytes':0,'total':m['size'],'speed':0}).encode())
   atomic(work/'manifest.json',raw)
   download(m,work/'update.zip',progress=lambda n,total,speed:atomic(work/'progress.json',json.dumps({'bytes':n,'total':total,'speed':speed}).encode()))
   print(json.dumps({'ok':True,'sha256':m['sha256']}));return
  # Production deployment is gated on explicit user confirmation in GUI. Stop active
  # GUI/engine before applying; never close a foreign process; see maintenance SOP.
  import psutil
  deadline=time.monotonic()+40
  while True:
   busy=False
   for proc in psutil.process_iter(['pid','exe','cmdline']):
    if proc.pid==os.getpid():continue
    try:
     exe=proc.info['exe'] or '';cmd=proc.info['cmdline'] or []
     if any(str(root).lower() in str(x).lower() for x in [exe]+cmd) and not any('signed_update.py' in str(x) for x in cmd):
      busy=True;break
    except (psutil.Error,TypeError):continue
   if not busy:break
   if time.monotonic()>deadline:fail('E_RUNNING')
   time.sleep(1)
  target=work/'update.zip'
  download(m,target,progress=lambda n,total,speed:atomic(work/'progress.json',json.dumps({'bytes':n,'total':total,'speed':speed}).encode()))
  # Snapshot for full local, private backup using the existing protected PowerShell
  # entry before changing anything. If this fails no program bytes are touched.
  if os.name=='nt':
   backup_space(root,m)
   ps=Path(os.environ['SystemRoot'])/'System32/WindowsPowerShell/v1.0/powershell.exe'
   r=subprocess.run([str(ps),'-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',str(root/'runtime'/'upgrade-backup.ps1')],cwd=root/'runtime',timeout=1800,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
   if r.returncode:fail('E_BACKUP')
  atomic(work/'recovery.py',Path(__file__).read_bytes())
  transaction(root,work,target,m,live_check,repair=q.repair)
  atomic(work/'result.json',json.dumps({'ok':True,'code':'I_UPDATED','resume':q.resume}).encode())
  print(json.dumps({'ok':True,'code':'I_UPDATED'}))
 except (UpdateError,OSError,ValueError,KeyError,zipfile.BadZipFile,subprocess.SubprocessError) as e:
  code=str(e) if isinstance(e,UpdateError) and re.fullmatch(r'[EI]_[A-Z_]+',str(e)) else 'E_UPDATE'
  if q.action=='apply' and safe_work and lock_owned:
   try:atomic(work/'result.json',json.dumps({'ok':False,'code':code,'resume':q.resume and not (work/'journal.json').exists()}).encode())
   except OSError:pass
  print(json.dumps({'ok':False,'code':code}))
 finally:
  if 'lock' in locals():lock.close()
  if q.action=='apply' and os.name=='nt' and lock_owned:
   try:subprocess.Popen([str(root/'机器人部署.exe')],cwd=root,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
   except OSError:pass
if __name__=='__main__':main()
