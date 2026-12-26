import base64,copy,hashlib,io,json,os,sys,tempfile,unittest,zipfile,shutil
from pathlib import Path
from unittest.mock import patch
P=Path(__file__).resolve().parents[1];sys.path[:0]=[str(P),str(P/'onboarding')]
import signed_update as su, qq_webui as qq,wizard as w
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization
def enc(b):return base64.urlsafe_b64encode(b).decode().rstrip('=')
def sign(m,key):
 p=json.dumps(m,separators=(',',':')).encode();return json.dumps({'manifest':enc(p),'signature':enc(key.sign(su.DOMAIN+p))}).encode()
def fixture(root,opt):
 files={'VERSION.txt':f'20261226-App2-Opt{opt}\n'.encode(),'机器人部署.exe':b'fixture','runtime/app.ps1':f'# {opt}'.encode(),'runtime/授权核心.exe':b'fixture','runtime/install.ps1':b'# install','runtime/start.ps1':b'# start','runtime/VERSION.txt':b'20261226-R7\npro\n'}
 for name,data in files.items():
  p=root/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data)
 (root/'文件校验-SHA256.txt').write_text('\n'.join(hashlib.sha256(b).hexdigest()+'  '+p for p,b in files.items()))
def package(root,zip_):
 with zipfile.ZipFile(zip_,'w') as z:
  for p in root.rglob('*'):
   if p.is_file():z.write(p,'机器人部署/'+p.relative_to(root).as_posix())
def make_m(a):
 return dict(schema=1,version='20261226-App2-Opt5',minimum='20261226-App2-Opt3',size=a.stat().st_size,sha256=su.digest(a),urls=['https://example.invalid/a','https://mirror.invalid/a'],notes='fixture',published='2026-12-26',mandatory=False)
class Response(io.BytesIO):
 def __init__(self,b,status=200,headers=None):super().__init__(b);self.status=status;self.headers=headers or {}
class Update(unittest.TestCase):
 def setUp(self):
  self.temp=tempfile.TemporaryDirectory();self.d=Path(self.temp.name);self.root=self.d/'旧 测试';self.new=self.d/'新';self.work=self.d/'work';self.work.mkdir()
  fixture(self.root,4);fixture(self.new,5);self.zip=self.d/'new.zip';package(self.new,self.zip);self.m=make_m(self.zip)
  self.data=self.root/'runtime/astrbot-data/data/cmd_config.json';self.data.parent.mkdir(parents=True);self.data.write_text('fixture-data')
 def tearDown(self):self.temp.cleanup()
 def test_signature(self):
  k=Ed25519PrivateKey.generate();pin=enc(k.public_key().public_bytes(serialization.Encoding.Raw,serialization.PublicFormat.Raw));raw=sign(self.m,k)
  self.assertEqual(su.manifest(raw,pin),self.m)
  with self.assertRaisesRegex(su.UpdateError,'E_SIGNATURE'):su.manifest(raw,su.PIN)
  d=json.loads(raw);d['manifest']=enc(b'{}')
  with self.assertRaisesRegex(su.UpdateError,'E_SIGNATURE'):su.manifest(json.dumps(d).encode(),pin)
 def test_success(self):
  su.transaction(self.root,self.work,self.zip,self.m)
  self.assertEqual(su.current(self.root),self.m['version']);self.assertEqual(self.data.read_text(),'fixture-data')
 def test_selfcheck_rollback(self):
  with self.assertRaisesRegex(su.UpdateError,'E_SELF_CHECK'):su.transaction(self.root,self.work,self.zip,self.m,lambda _:False)
  self.assertEqual(su.current(self.root),'20261226-App2-Opt4');self.assertEqual((self.root/'runtime/app.ps1').read_bytes(),b'# 4')
 def test_failed_selfcheck_is_isolated(self):
  def fail_isolated(stage):
   self.assertNotEqual(stage,self.root)
   # Simulate exactly the 6.2 reviewer defect: a native startup writes data.
   q=stage/'runtime/astrbot-data/data/cmd_config.json'
   q.parent.mkdir(parents=True);q.write_text('changed test profile')
   return False
  with self.assertRaisesRegex(su.UpdateError,'E_SELF_CHECK'):su.transaction(self.root,self.work,self.zip,self.m,fail_isolated)
  self.assertEqual(self.data.read_text(),'fixture-data');self.assertEqual(su.current(self.root),'20261226-App2-Opt4')
 def test_old_modified_conflict(self):
  (self.root/'runtime/app.ps1').write_text('local customization')
  with self.assertRaisesRegex(su.UpdateError,'E_DATA_CONFLICT'):su.transaction(self.root,self.work,self.zip,self.m)
  self.assertEqual((self.root/'runtime/app.ps1').read_text(),'local customization')
 def test_confirmed_same_version_repair(self):
  fixture(self.root,5)
  (self.root/'runtime/app.ps1').write_text('accidentally damaged program')
  with self.assertRaisesRegex(su.UpdateError,'E_DATA_CONFLICT'):su.transaction(self.root,self.work,self.zip,self.m)
  su.transaction(self.root,self.work,self.zip,self.m,repair=True)
  self.assertEqual((self.root/'runtime/app.ps1').read_text(),'# 5')
  self.assertEqual((self.work/'program-backup/runtime/app.ps1').read_text(),'accidentally damaged program')
 def test_retired_file_rollback(self):
  extra=self.root/'runtime/obsolete.py';extra.write_text('old program')
  man=self.root/'文件校验-SHA256.txt';man.write_text(man.read_text()+'\n'+su.digest(extra)+'  runtime/obsolete.py')
  with self.assertRaisesRegex(su.UpdateError,'E_SELF_CHECK'):su.transaction(self.root,self.work,self.zip,self.m,lambda _:False)
  self.assertEqual(extra.read_text(),'old program')
  su.transaction(self.root,self.work,self.zip,self.m)
  self.assertFalse(extra.exists())
 def test_abrupt_recovery(self):
  class Crash(BaseException):pass
  def inject(p):
   if p=='checking':raise Crash()
  with self.assertRaises(Crash):su.transaction(self.root,self.work,self.zip,self.m,inject=inject)
  self.assertTrue(su.recover(self.root,self.work));self.assertEqual(su.current(self.root),'20261226-App2-Opt4');self.assertEqual(self.data.read_text(),'fixture-data')
 def test_recovery_persists_resume(self):
  import contextlib
  work=self.root/'.bp-update';work.mkdir()
  (work/'resume.json').write_text('{"resume":true}')
  class Crash(BaseException):pass
  with self.assertRaises(Crash):
   su.transaction(self.root,work,self.zip,self.m,inject=lambda p: (_ for _ in ()).throw(Crash()) if p=='checking' else None)
  with patch.object(sys,'argv',['signed_update.py','recover','--root',str(self.root)]), patch('socket.socket') as sock,contextlib.redirect_stdout(io.StringIO()):
   sock.return_value.__enter__.return_value.connect_ex.return_value=111
   su.main()
  self.assertEqual(su.current(self.root),'20261226-App2-Opt4')
  self.assertTrue(json.loads((work/'result.json').read_text())['resume'])
 def test_lock_loser_does_not_clobber_result(self):
  import contextlib
  if os.name=='nt':self.skipTest('Linux fcntl fixture only')
  import fcntl
  work=self.root/'.bp-update';work.mkdir()
  result=work/'result.json';result.write_text('original')
  with (work/'lock').open('a+b') as owner:
   fcntl.flock(owner,fcntl.LOCK_EX|fcntl.LOCK_NB)
   with patch.object(sys,'argv',['signed_update.py','apply','--root',str(self.root),'--expected',self.m['sha256']]),contextlib.redirect_stdout(io.StringIO()):
    su.main()
  self.assertEqual(result.read_text(),'original')
 def test_hash_and_space(self):
  with self.assertRaisesRegex(su.UpdateError,'E_HASH'):su.transaction(self.root,self.work,self.zip,dict(self.m,sha256='0'*64))
  with self.assertRaisesRegex(su.UpdateError,'E_SPACE'):su.transaction(self.root,self.work,self.zip,self.m,space=lambda _:shutil._ntuple_diskusage(10,9,1))
 def test_data_conflict(self):
  extra=self.new/'runtime/new.py';extra.write_text('new');man=self.new/'文件校验-SHA256.txt';man.write_text(man.read_text()+'\n'+su.digest(extra)+'  runtime/new.py')
  (self.root/'runtime/new.py').write_text('old customer');package(self.new,self.zip)
  with self.assertRaisesRegex(su.UpdateError,'E_DATA_CONFLICT'):su.transaction(self.root,self.work,self.zip,make_m(self.zip))
 def test_path(self):
  self.assertTrue(su.protected('runtime/astrbot-data/data/cmd_config.json'))
  self.assertTrue(su.protected('runtime/../outside'))
  with zipfile.ZipFile(self.zip,'a') as z:z.writestr('机器人部署/runtime/astrbot-data/data/x','bad')
  with self.assertRaisesRegex(su.UpdateError,'E_ZIP_PATH'):su.transaction(self.root,self.work,self.zip,make_m(self.zip))
 def test_download_resume(self):
  b=self.zip.read_bytes();dest=self.work/'download.zip';dest.with_suffix('.part').write_bytes(b[:100])
  calls=[]
  class Net:
   def open(_,r,timeout):
    rg=r.headers.get('Range');calls.append(rg)
    if rg=='bytes=0-65535':return Response(b,206)
    if rg=='bytes=100-':return Response(b[100:],206,{'Content-Range':f'bytes 100-{len(b)-1}/{len(b)}'})
    return Response(b)
  su.download(self.m,dest,Net());self.assertEqual(dest.read_bytes(),b);self.assertIn('bytes=100-',calls)
 def test_slow_mirror(self):
  b=b'x'*1500000;dest=self.work/'d.zip';m=dict(self.m,size=len(b),sha256=hashlib.sha256(b).hexdigest())
  calls=[]
  class Net:
   def open(_,r,timeout):
    calls.append((r.full_url,r.headers.get('Range')))
    rg=r.headers.get('Range')
    if rg=='bytes=0-65535':return Response(b[:65536],206)
    if rg:
     n=int(rg.split('=')[1].split('-')[0]);return Response(b[n:],206,{'Content-Range':f'bytes {n}-{len(b)-1}/{len(b)}'})
    return Response(b)
  # Explicit slow 20s after first bytes then continue; fixture time values only.
  tick=[0]
  def clock():tick[0]+=25;return tick[0]
  # every mirror is slow in this fixture; should preserve partial; first call may finish with retries
  try:su.download(m,dest,Net(),clock=clock)
  except su.UpdateError:self.assertTrue(dest.with_suffix('.part').exists())
  self.assertGreaterEqual(len(calls),3)
 def test_missing_source(self):
  class Net:
   def open(self,*a,**kw):raise OSError
  with self.assertRaisesRegex(su.UpdateError,'E_UPDATE_SOURCE'):su.read_manifest(Net())
 def test_no_downgrade(self):
  with self.assertRaisesRegex(su.UpdateError,'E_DOWNGRADE'):su.check_version(dict(self.m,version='20261226-App2-Opt3'),self.root)
class QQ(unittest.TestCase):
 def test_routes_and_auth(self):
  calls=[]
  class Net:
   def open(_,r,timeout):
    calls.append((r.full_url,r.get_method(),r.headers,json.loads(r.data)))
    path=r.full_url.rsplit('/',1)[1]
    d={'login':{'Credential':'YWJjZGVmZ2hpamtsbW5vcA==','require2FA':False},'CheckLoginStatus':{'loginPhase':'waiting_qrcode','qrcodeurl':'https://txz.qq.com/p?fixture'},'GetQQLoginQrcode':{'qrcode':'https://txz.qq.com/p?fixture'},'RefreshQRcode':{'qrcodeurl':'https://txz.qq.com/p?new'}}[path]
    return Response(json.dumps({'code':0,'data':d}).encode())
  api=qq.LocalWebUI(Net());api.authenticate('synthetic-token');self.assertEqual(api.status()['loginPhase'],'waiting_qrcode');self.assertIn('fixture',api.qr());self.assertIn('new',api.refresh()['qrcodeurl'])
  self.assertTrue(all(x[0].startswith(qq.HOST) and x[1]=='POST' for x in calls))
  self.assertEqual(calls[0][3]['hash'],hashlib.sha256(b'synthetic-token.napcat').hexdigest())
  self.assertTrue(qq.make_png('https://txz.qq.com/p?fixture').startswith('iVBOR'))
  with self.assertRaises(ValueError):qq.make_png('https://qq.com.evil.invalid/p')
 def test_2fa(self):
  class Net:
   def open(_,r,timeout):return Response(b'{"code":0,"data":{"require2FA":true}}')
  with self.assertRaises(PermissionError):qq.LocalWebUI(Net()).authenticate('synthetic')
 def test_first_poll_expired_old_url(self):
  class API:
   calls=0
   def status(self):return {'loginPhase':'waiting_qrcode','loginError':'expired','qrcodeurl':'https://txz.qq.com/p?old'}
   def refresh(self):self.calls+=1
  a=API();state=qq.QRState()
  self.assertEqual(state.step(a,100),('refresh',None))
  self.assertEqual(state.step(a,101),('preparing',None))
  self.assertEqual(a.calls,1)
 def test_qr_expiry_stale_refresh_and_scan(self):
  class API:
   data={'loginPhase':'waiting_qrcode','qrcodeurl':'https://txz.qq.com/p?old'}
   count=0
   def status(self):return self.data
   def qr(self):return self.data.get('qrcodeurl')
   def refresh(self):self.count+=1
  a=API();q=qq.QRState()
  self.assertEqual(q.step(a,100)[0],'waiting')
  self.assertEqual(q.step(a,200),('refresh',None))
  self.assertEqual(q.step(a,201),('preparing',None))
  a.data={'loginPhase':'waiting_qrcode','qrcodeurl':'https://txz.qq.com/p?new'}
  self.assertIsNotNone(q.step(a,202)[1])
  a.data={'loginPhase':'qrcode_scanned'};self.assertEqual(q.step(a,203),('confirm',None))
  a.data={'isLogin':True,'coreReady':True};self.assertEqual(q.step(a,204),('login',None))
  self.assertEqual(a.count,1)
class Api(unittest.TestCase):
 def test_all_providers(self):
  for id,p in w.PROVIDERS.items():
   with patch.object(w,'req_json',side_effect=[{'data':[{'id':p['models'][-1]}]},{'choices':[{'message':{'content':'OK'}}]}]) as fn:
    self.assertEqual(w.select_and_test(id,'synthetic'),p['models'][-1])
    self.assertTrue(all(c.args[1].startswith(p['url']+'/') for c in fn.call_args_list))
 def test_errors(self):
  for status,code in [(401,'E_KEY'),(402,'E_BALANCE'),(404,'E_MODEL'),(429,'E_RATE')]:
   self.assertEqual(w.error_for(status).code,code)
if __name__=='__main__':unittest.main(verbosity=2)
