"""Full Linux PowerShell start.ps1 entry point, native AstrBot and mock license.
No actual Windows, no real external model/platform account.
"""
import sys,pathlib,tempfile,shutil,subprocess,os,json,psutil,time,secrets,urllib.request
src=pathlib.Path(sys.argv[1]).resolve();root=pathlib.Path(tempfile.mkdtemp(prefix='Opt6 入口 (中文)',dir='/tmp'));app=root/'机器人部署';rt=app/'runtime'
shutil.copytree(src,app,ignore=shutil.ignore_patterns('__pycache__','astrbot-data'))
(app/'BotPilot').write_text('#!/bin/sh\necho \'{"ok":true,"active":true,"tier":"pro"}\'\n');(app/'BotPilot').chmod(0o700)
bin=root/'bin';bin.mkdir();(bin/'astrbot').symlink_to(os.environ.get('OPT6_ASTRBOT_CLI') or shutil.which('astrbot') or '/tmp/opt6deps/native/bin/astrbot');(bin/'python').symlink_to(sys.executable)
profile=rt/'astrbot-data';state=rt/'botpilot-running.json';cred=profile/'.botpilot-local-credential'
home=root/'pshome';home.mkdir();[(home/n).mkdir() for n in ('cache','config','data')]
env=dict(os.environ,PATH=str(bin)+os.pathsep+os.environ['PATH'],PYTHONDONTWRITEBYTECODE='1',ASTRBOT_DISABLE_METRICS='1',HOME=str(home),XDG_CACHE_HOME=str(home/'cache'),XDG_CONFIG_HOME=str(home/'config'),XDG_DATA_HOME=str(home/'data'),POWERSHELL_TELEMETRY_OPTOUT='1',DOTNET_CLI_TELEMETRY_OPTOUT='1')
pwsh=os.environ.get('OPT6_PWSH') or shutil.which('pwsh') or '/tmp/opt6ps/pwsh';log=(root/'entry.log').open('wb')
sys.path.insert(0,str(rt));import live_auth
def load():
 raw=cred.read_text();assert raw.startswith('posix-test-v1:');return json.loads(raw[14:])
def wait(p,previous=None,limit=120):
 for _ in range(limit*4):
  if p.poll() is not None:raise RuntimeError(f'start exited {p.returncode} log {root}')
  try:
   st=json.loads(state.read_text());c=load()
   if st['auth']=='authenticated' and st['stamp']==c['nativeStamp'] and (previous is None or c['password']!=previous):
    return st,c
  except (OSError,KeyError,ValueError,AssertionError):pass
  time.sleep(.25)
 raise RuntimeError(f'auth timeout {root}')
def start(*args):return subprocess.Popen([pwsh,'-NoProfile','-File',str(rt/'start.ps1'),'-NoPause','-NoBrowser',*args],cwd=rt,env=env,stdout=log,stderr=log)
def stop(p):
 if p.poll() is not None:return
 (rt/'botpilot-control.request').write_text('stop')
 try:p.wait(timeout=25)
 except subprocess.TimeoutExpired:
  # Only the exact disposable test tree, never production or another service.
  for c in reversed(psutil.Process(p.pid).children(recursive=True)):
   if c.is_running():c.terminate()
  p.terminate();p.wait(timeout=10)
def ui_check(expected_user):
 # Execute the genuine credential function and GUI refresh function using
 # simple PowerShell control objects, no WinForms claims.
 cmd=f'''
 $ErrorActionPreference='Stop'
 $dataDir=Join-Path $pwd.Path 'astrbot-data';$base=$pwd.Path
 . ./credentials.ps1
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $base app.ps1),[ref]$null,[ref]$null)
 foreach($n in 'Refresh-CredentialView','Get-CredentialChangeBusy','Begin-CredentialChange'){{Invoke-Expression ($ast.Find({{param($x)$x -is [Management.Automation.Language.FunctionDefinitionAst] -and $x.Name -eq $n}},$true).Extent.Text)}}
 function Get-OwnerRunning {{return $false}}
 $txtDashUser=@{{Text=''}};$txtDashPassword=@{{Text=''}};$btnCopyUser=@{{Enabled=$false}};$btnCopyDash=@{{Enabled=$false}};$btnResetDash=@{{Enabled=$true}};$btnCustomDash=@{{Enabled=$true}};$lblPassword=@{{Text=''}};$restoreInitial=@{{Enabled=$true}}
 $script:credentialChangeUntil=[DateTime]::MinValue;$script:credentialChangeStamp='';$script:launchProcess=$null
 $script:localCred=$null;$script:lastCredStamp=''
 Refresh-CredentialView -Force
 if($txtDashUser.Text -cne '{expected_user}' -or !$txtDashPassword.Text -or !$btnCopyUser.Enabled -or !$btnCopyDash.Enabled){{throw 'disk view failed'}}
 Begin-CredentialChange
 if(!(Get-CredentialChangeBusy) -or $btnResetDash.Enabled){{throw 'duplicate guard failed'}}
 "PASS GUI function disk display, copy enabled, reset busy guard (mock controls)"
 '''
 p=subprocess.run([pwsh,'-NoProfile','-Command',cmd],cwd=rt,env=env,capture_output=True,timeout=30)
 assert p.returncode==0,p.stderr.decode(errors='replace')
 print(p.stdout.decode().strip(),flush=True)
print('fixture',root,flush=True)
p=start()
try:
 st,old=wait(p);print('PASS actual start.ps1 fresh init → disk seal → native live auth',flush=True)
 old_value=old['password']
 # Force stale/failed live status only; actual service remains owned; UI must show disk value.
 state.write_text(json.dumps(dict(st,auth='owner_unverified',stamp='')))
 ui_check(old['username'])
 # Direct local action requires disk credential, not last run auth status
 request=dict(action='wizard',request=dict(op='inspect'),username=old['username'],password=old_value)
 q=subprocess.run([sys.executable,str(rt/'local_actions.py')],cwd=rt,env=env,input=json.dumps(request).encode(),capture_output=True,timeout=25)
 assert json.loads(q.stdout)['ok'];print('PASS real local_actions with stale prior live-auth state',flush=True)
 # Original Windows UI recovery is mocked; actual process control and native
 # credential reset via explicit Reset mode are exercised below.
 stop(p);assert p.returncode==0
 ui_check(old['username'])
 p=start();st,c=wait(p);assert c['password']==old_value;print('PASS stop/restart preserves same disk password',flush=True)
 stop(p);assert p.returncode==0
 p=start('-Mode','Reset','-ConfirmedReset');st,c=wait(p,previous=old_value)
 assert c['username']==old['username'] and c['password']!=old_value;print('PASS actual confirmed Reset once, new native login and checked stored value',flush=True)
 ui_check(c['username'])
 p2=psutil.Process(st['child']);proof=profile/'.botpilot-owner-proof';assert proof.is_file()
 print('PASS launcher created private proof marker',flush=True)
 # Ordinary config/data remains intact (fresh profile; add synthetic data before final stop/restart)
 (profile/'data'/'fixture-preserved.txt').write_text('user data')
 current=c['password'];stop(p);assert p.returncode==0
 p=start();st,c=wait(p)
 assert c['password']==current and (profile/'data'/'fixture-preserved.txt').read_text()=='user data'
 print('PASS restart after reset retains credential and user file',flush=True)
finally:
 stop(p);log.close()
 print('fixture log retained locally',root,flush=True)
