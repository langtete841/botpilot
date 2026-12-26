"""Opt6 targeted tests. Run only with 6185 free, on disposable profile."""
import contextlib,io,importlib,sys,os,subprocess,time,unittest,psutil,json,tempfile
from pathlib import Path
from unittest.mock import patch,Mock
R=Path(__file__).resolve().parents[1];sys.path[:0]=[str(R),str(R/'onboarding')]
import live_auth as a, local_actions as la, wizard
class Owner(unittest.TestCase):
 def socket_process(self,code):
  p=subprocess.Popen([sys.executable,'-c',code],stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  self.addCleanup(lambda:(p.terminate() if p.poll() is None else None,p.wait(),p.stdout.close(),p.stderr.close()))
  self.assertEqual(p.stdout.readline().strip(),b'ready')
  return p,psutil.Process(p.pid).create_time()
 def test_wildcard(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('0.0.0.0',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  s,c=a.owner_status(p.pid,t);self.assertEqual(s,'owner_verified');self.assertIn('I_OWNER_BIND_OTHER',c)
 def test_dual(self):
  if not __import__('socket').has_ipv6:self.skipTest('no IPv6')
  p,t=self.socket_process("import socket,time;a=socket.socket();a.bind(('127.0.0.1',6185));a.listen();b=socket.socket(socket.AF_INET6);b.bind(('::1',6185));b.listen();print('ready',flush=True);time.sleep(30)")
  status,codes=a.owner_status(p.pid,t);self.assertEqual(status,'owner_verified');self.assertIn('I_OWNER_MULTI',codes)
 def test_clock_tolerance(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  self.assertEqual(a.owner_status(p.pid,t+5)[0],'owner_verified');self.assertEqual(a.owner_status(p.pid,t+30)[0],'owner_time')
 def test_redirector_descendant(self):
  code="import subprocess,sys;subprocess.run([sys.executable,'-c',\"import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)\"])"
  p,t=self.socket_process(code)
  children=psutil.Process(p.pid).children(recursive=True)
  # Explicitly clean child before parent (disposable synthetic processes).
  self.addCleanup(lambda:[x.terminate() for x in children if x.is_running()])
  with patch.object(a,'normalize_exe',side_effect=lambda path:'EXPECTED' if path==sys.executable else 'OTHER'):
   self.assertEqual(a.owner_status(p.pid,t)[0],'owner_verified')
 def test_exe_mismatch_no_veto(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  with patch.object(psutil.Process,'exe',return_value='/different/venv/pythonw.exe'):
   status,codes=a.owner_status(p.pid,t);self.assertEqual(status,'owner_verified');self.assertIn('I_OWNER_EXE_DIFFER',codes)
 def test_foreign_no_credentials(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  other=subprocess.Popen([sys.executable,'-c','import time;time.sleep(30)']);self.addCleanup(lambda:(other.terminate(),other.wait()))
  with patch.object(a,'opener') as op:
   self.assertEqual(a.native_login(other.pid,psutil.Process(other.pid).create_time(),'synthetic','synthetic'),'owner_foreign');op.assert_not_called()
 def test_dead_no_credentials(self):
  listener,_=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  p=subprocess.Popen([sys.executable,'-c','pass']);pid=p.pid;p.wait()
  with patch.object(a,'opener') as op:
   self.assertEqual(a.native_login(pid,time.time(),'synthetic','synthetic'),'owner_dead');op.assert_not_called()
 def test_access_denied_proof_or_stop(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  with patch.object(psutil,'net_connections',side_effect=psutil.AccessDenied()),patch.object(psutil.Process,'net_connections',side_effect=psutil.AccessDenied()):
   with patch.object(a,'prove_owner',return_value=True):self.assertEqual(a.owner_status(p.pid,t)[0],'owner_probable')
   with patch.object(a,'prove_owner',return_value=False):self.assertEqual(a.owner_status(p.pid,t)[0],'owner_unknown')
 def test_netstat_fallback_owner_pids(self):
  p,t=self.socket_process("import socket,time;s=socket.socket();s.bind(('127.0.0.1',6185));s.listen();print('ready',flush=True);time.sleep(30)")
  with patch.object(psutil,'net_connections',side_effect=psutil.AccessDenied()),patch.object(psutil.Process,'net_connections',side_effect=psutil.AccessDenied()),patch.object(a.os,'name','nt'),patch.object(a,'windows_listeners',return_value=[('127.0.0.1',p.pid),('::1',p.pid)]):
   status,codes=a.owner_status(p.pid,t)
   self.assertEqual(status,'owner_verified');self.assertIn('I_OWNER_NETSTAT',codes)
 def test_netstat_localized_v6_and_ipv4(self):
  raw='TCP 0.0.0.0:6185 0.0.0.0:0 LISTENING 123\nTCP [::]:6185 [::]:0 正在侦听 123\nTCP 127.0.0.1:6185 127.0.0.1:42111 ESTABLISHED 123\nTCP 127.0.0.1:6200 0.0.0.0:0 LISTENING 42'
  self.assertEqual(a.parse_netstat(raw),[('0.0.0.0',123),('::',123)]);self.assertEqual(a.parse_netstat(raw,6200),[('127.0.0.1',42)])
 def test_hmac_not_public_version(self):
  with tempfile.TemporaryDirectory() as d:
   f=Path(d)/'proof';f.write_text(json.dumps(dict(pid=7,started=123,key='a'*64)));f.chmod(0o600)
   class Resp(io.BytesIO):pass
   op=Mock();op.open.return_value=Resp(b'{"version":"4.30.3","proof":"forged"}')
   with patch.object(a,'PROOF_FILE',f),patch.object(a,'opener',return_value=op):
    self.assertFalse(a.prove_owner(7,123));req=op.open.call_args.args[0];self.assertNotIn('a'*64,str(req.headers));op.reset_mock()
    self.assertFalse(a.prove_owner(8,123));op.open.assert_not_called()
class Actions(unittest.TestCase):
 def call(self,owner,req,reply=True):
  s=io.StringIO();payload=dict(action='wizard',request=req,username='fixture',password='not-real-secret')
  fake_state=('owner_probable',(12,345))
  return_obj={'ok':True,'config_applied':True,'model_verified':True}
  values=[{'status':'ok','data':{'token':'synthetic-token','username':'fixture'}},{'status':'ok','data':{'version':'4.30.3'}}]
  with patch.object(la,'entitlement',return_value={'tier':'pro'}),patch.object(la,'running_owner',return_value=(owner,(12,345))),patch.object(la,'request',side_effect=values) as api,patch.object(la.subprocess,'run',return_value=Mock(stdout=json.dumps(return_obj).encode())) as child,patch.object(la.sys,'stdin',Mock(buffer=io.BytesIO(json.dumps(payload).encode()))),contextlib.redirect_stdout(s):
   la.main()
  return json.loads(s.getvalue()),api,child
 def test_probable_config(self):
  r,api,child=self.call('owner_probable',{'op':'configure','api_key':'fake-synthetic-only','confirm_test':True})
  self.assertTrue(r['ok']);self.assertEqual(api.call_count,2);self.assertEqual(child.call_count,1)
  message=json.loads(child.call_args.kwargs['input']);self.assertEqual(message['owner_identity'],[12,345])
 def test_foreign_config_stops_before_password(self):
  r,api,child=self.call('owner_foreign',{'op':'configure','api_key':'fake-synthetic-only'})
  self.assertFalse(r['ok']);self.assertEqual(r['code'],'E_LOCAL_OWNER');api.assert_not_called();child.assert_not_called()
if __name__=='__main__':unittest.main(verbosity=2)
