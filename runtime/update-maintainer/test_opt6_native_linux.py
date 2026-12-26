"""Actual native 4.30.3 local dashboard, synthetic license only in disposable fixture.
No real QQ/WeChat account or model key. Mock external provider selectively in-process.
"""
import sys,pathlib,tempfile,shutil,subprocess,os,json,psutil,time,secrets,urllib.request,io,contextlib
from unittest.mock import patch
src=pathlib.Path(sys.argv[1]).resolve()
root=pathlib.Path(tempfile.mkdtemp(prefix='Opt6 原生 空格(',dir='/tmp'))
print('DISPOSABLE profile; native dependencies 4.30.3',flush=True)
app=root/'机器人部署';rt=app/'runtime';shutil.copytree(src/'runtime',rt,ignore=shutil.ignore_patterns('__pycache__','astrbot-data'))
(app/'BotPilot').write_text('#!/bin/sh\necho \'{"ok":true,"active":true,"tier":"pro"}\'\n');(app/'BotPilot').chmod(0o700)
profile=rt/'astrbot-data';profile.mkdir()
key=secrets.token_hex(32);pair={'username':'Opt6Tester','password':'Bp1!'+secrets.token_hex(24)}
env=dict(os.environ,ASTRBOT_ROOT=str(profile),ASTRBOT_DISABLE_METRICS='1',DASHBOARD_HOST='127.0.0.1',DASHBOARD_PORT='6185',ASTRBOT_DASHBOARD_INITIAL_PASSWORD=pair['password'],PYTHONDONTWRITEBYTECODE='1')
log=(root/'native.log').open('wb')
def run(cmd,inp=None):
 p=subprocess.run(cmd,input=inp,env=env,cwd=profile,stdout=log,stderr=log,timeout=90)
 assert p.returncode==0,(cmd[-1],p.returncode,root)
run([sys.executable,'-m','astrbot.cli','init','--yes'])
env.pop('ASTRBOT_DASHBOARD_INITIAL_PASSWORD',None)
run([sys.executable,str(rt/'set_dashboard_password.py'),'set-custom'],json.dumps(pair).encode())
run([sys.executable,str(rt/'set_dashboard_password.py'),'verify-custom'],json.dumps(pair).encode())
run([sys.executable,str(rt/'set_dashboard_password.py'),'prepare-dist'])
print('PASS native disk set/verify; native dist prepared',flush=True)
proc=subprocess.Popen([sys.executable,str(rt/'bp_engine.py')],stdin=subprocess.PIPE,cwd=profile,env=dict(env,BP_OWNER_PROOF_KEY=key),stdout=log,stderr=log)
started=psutil.Process(proc.pid).create_time()
marker=profile/'.botpilot-owner-proof';marker.write_text(json.dumps(dict(pid=proc.pid,started=started,key=key)));marker.chmod(0o600)
def ticks(p):return str(round((psutil.Process(p).create_time()+62135596800)*10000000))
(rt/'botpilot-running.json').write_text(json.dumps(dict(release='20261226-R7',pid=os.getpid(),started=ticks(os.getpid()),child=proc.pid,childTicks=ticks(proc.pid),auth='owner_unverified',stamp='',python=sys.executable)))
sys.path.insert(0,str(rt));import live_auth
try:
 for i in range(55):
  if proc.poll() is not None:raise RuntimeError('native engine early exit '+str(proc.returncode)+' '+str(root))
  try:
   with live_auth.opener().open(live_auth.ORIGIN+'/',timeout=1) as rr:
    if rr.status==200:break
  except Exception:time.sleep(1)
 else:raise RuntimeError('native startup timeout '+str(root))
 assert live_auth.prove_owner(proc.pid,started)
 print('PASS actual native server proof endpoint (private nonce/HMAC)',flush=True)
 result=live_auth.native_login(proc.pid,started,pair['username'],pair['password']);print('native auth:',result,flush=True);assert result=='authenticated'
 assert live_auth.running_owner()[0]=='owner_verified'
 # Force incomplete socket introspection while real native server proves identity.
 with patch.object(psutil,'net_connections',side_effect=psutil.AccessDenied()),patch.object(psutil.Process,'net_connections',side_effect=psutil.AccessDenied()):
  assert live_auth.owner_status(proc.pid,started)[0]=='owner_probable'
  assert live_auth.native_login(proc.pid,started,pair['username'],pair['password'])=='authenticated'
 print('PASS native probable/permissions fallback authenticates actual server',flush=True)
 # real local_actions entrypoint with no live-auth state prior approval, real native APIs
 def action(op,**kw):
  req=dict(action='wizard',request=dict(op=op,**kw),**pair)
  q=subprocess.run([sys.executable,str(rt/'local_actions.py')],input=json.dumps(req).encode(),cwd=rt,env=env,capture_output=True,timeout=45)
  assert pair['password'].encode() not in q.stdout+q.stderr
  o=json.loads(q.stdout);print('native local action',op,o['ok'],o.get('code',''),flush=True);return o
 assert action('inspect')['ok']
 assert action('persona',template='warm',persona='Synthetic persona only')['ok']
 # Native local action full configure through its actual subprocess protocol.
 # Replace only the external-provider probe in the DISPOSABLE test copy.
 wp=rt/'onboarding'/'wizard.py'
 (wp.parent/'wizard_real.py').write_bytes(wp.read_bytes())
 wp.write_text("import wizard_real as w\nw.select_and_test=lambda *a,**k: 'deepseek-flash'\nraise SystemExit(w.main())\n")
 out=action('configure',provider='deepseek',api_key='sk-SYNTHETIC-NEVER-TRANSMIT',template='warm',persona='fixture',confirm_test=True)
 assert out['ok'] and out['config_applied'] and out['model_verified']
 assert action('inspect')['model_configured']
 print('PASS local_actions configure → simulated external probe → actual native model save/readback; no real external key',flush=True)
 # Media inspection uses same disk credential and fresh owner guard.
 q=subprocess.run([sys.executable,str(rt/'local_actions.py')],input=json.dumps(dict(action='media',request=dict(action='status'),**pair)).encode(),cwd=rt,env=env,capture_output=True,timeout=45)
 result=json.loads(q.stdout);print('native media status',result.get('ok'),result.get('code',''),flush=True);assert 'installed' in result or 'status' in result or result.get('ok') is True

finally:
 if proc.poll() is None:
  proc.stdin.write(b'STOP\n');proc.stdin.flush()
  try:proc.wait(timeout=25)
  except subprocess.TimeoutExpired:proc.terminate();proc.wait(timeout=10)
 log.close()
 print('native exit',proc.returncode,'fixture log retained locally',root,flush=True)
