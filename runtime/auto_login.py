"""Browser login using AstrBot's actual password API, a temporary same-origin bridge
and a short-lived, single-use loopback broker. Stdlib only. No auth bypass."""
from __future__ import annotations
import argparse,base64,hmac,http.server,json,os,re,secrets,subprocess,sys,threading,time,urllib.request,webbrowser
from pathlib import Path
ORIGIN='http://127.0.0.1:6185'
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**k): return None
class Broker(http.server.ThreadingHTTPServer):
    daemon_threads=True
    def __init__(self,username,password,ttl,owner_check):
        super().__init__(('127.0.0.1',0),Handler)
        self.secret=secrets.token_urlsafe(32);self.ack=secrets.token_urlsafe(32)
        self.owner_check=owner_check;self.credentials=(username,password);self.deadline=time.monotonic()+ttl
        self.guard=threading.Lock();self.complete=threading.Event();self.result='timeout'
    def clear(self):
        with self.guard:self.credentials=None
class Handler(http.server.BaseHTTPRequestHandler):
    server_version='BotPilotLocal';sys_version=''
    def log_message(self,*a):pass
    def valid(self):
        return self.client_address[0]=='127.0.0.1' and self.headers.get('Host')==f'127.0.0.1:{self.server.server_port}' and self.headers.get('Origin')==ORIGIN and time.monotonic()<self.server.deadline
    def respond(self,status,obj=None):
        b=b'' if obj is None else json.dumps(obj,ensure_ascii=False).encode('utf8')
        self.send_response(status);self.send_header('Content-Type','application/json')
        self.send_header('Cache-Control','no-store, max-age=0');self.send_header('Referrer-Policy','no-referrer')
        self.send_header('X-Content-Type-Options','nosniff');self.send_header('Content-Length',str(len(b)))
        if self.valid():
            self.send_header('Access-Control-Allow-Origin',ORIGIN)
            self.send_header('Access-Control-Allow-Methods','POST, OPTIONS')
            self.send_header('Access-Control-Allow-Headers','Content-Type')
            self.send_header('Access-Control-Allow-Private-Network','true')
            self.send_header('Vary','Origin')
        self.end_headers()
        if b:
            try:self.wfile.write(b)
            except OSError:pass
    def do_GET(self):self.respond(405)
    def do_OPTIONS(self):
        self.respond(204 if self.valid() and self.path in ('/claim','/report') and self.headers.get('Access-Control-Request-Method')=='POST' else 403)
    def do_POST(self):
        if not self.valid():return self.respond(403)
        try:
            size=int(self.headers.get('Content-Length','0'))
            if not 0<size<=1024 or self.headers.get_content_type()!='application/json':return self.respond(400)
            self.connection.settimeout(3)
            obj=json.loads(self.rfile.read(size))
            if not isinstance(obj,dict):return self.respond(400)
        except (ValueError,OSError):return self.respond(400)
        with self.server.guard:
            if time.monotonic()>=self.server.deadline:return self.respond(403)
            if self.path=='/claim':
                if not self.server.owner_check():return self.respond(403)
                nonce=obj.get('nonce')
                if not isinstance(nonce,str) or not hmac.compare_digest(nonce,self.server.secret) or self.server.credentials is None:return self.respond(403)
                name,pwd=self.server.credentials;self.server.credentials=None
                return self.respond(200,{'username':name,'password':pwd})
            if self.path=='/report':
                nonce=obj.get('nonce');state=obj.get('state')
                if self.server.credentials is not None or not isinstance(nonce,str) or not hmac.compare_digest(nonce,self.server.ack) or state not in ('authenticated','setup_required','totp_required','failed') or self.server.complete.is_set():return self.respond(403)
                self.server.result=state
                self.respond(200,{'ok':True});self.server.complete.set();return
        self.respond(404)

def bridge_bytes(server):
    # Only ephemeral capabilities for this broker; never actual user/password/JWT.
    script=f"""(async()=>{{
const base='http://127.0.0.1:{server.server_port}', claim={json.dumps(server.secret)},ack={json.dumps(server.ack)};
const post=(path,obj)=>fetch(base+path,{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify(obj),credentials:'omit',cache:'no-store',referrerPolicy:'no-referrer',signal:AbortSignal.timeout(10000)}});
let state='failed',target='/#/auth/login',stored=false;
try{{
 const r=await post('/claim',{{nonce:claim}});if(!r.ok)throw 0;
 const credentials=await r.json();
 const resp=await fetch('/api/v1/auth/login',{{method:'POST',headers:{{'Content-Type':'application/json'}},body:JSON.stringify({{username:credentials.username,password:credentials.password}}),credentials:'same-origin',cache:'no-store',signal:AbortSignal.timeout(12000)}});
 credentials.password='';const result=await resp.json(),d=result.data||{{}};
 if(resp.status===401&&d.totp_required===true)state='totp_required';
 else if(resp.ok&&result.status==='ok'&&typeof d.token==='string'&&d.token&&typeof d.username==='string'){{
   localStorage.setItem('user',d.username);localStorage.setItem('token',d.token);stored=true;
   ['change_pwd_hint','md5_pwd_hint','password_upgrade_required'].forEach(k=>localStorage.removeItem(k));
   const upgrade=d.password_upgrade_required===true,md5=d.md5_pwd_hint===true,change=d.change_pwd_hint===true||(md5&&!upgrade);
   if(change)localStorage.setItem('change_pwd_hint','true');
   if(md5&&!upgrade)localStorage.setItem('md5_pwd_hint','true');
   if(upgrade)localStorage.setItem('password_upgrade_required','true');
   if(change||upgrade){{state='setup_required';target='/#/auth/setup';}}
   else{{
      const probe=await fetch('/api/stat/version',{{headers:{{Authorization:'Bearer '+d.token}},credentials:'same-origin',cache:'no-store',signal:AbortSignal.timeout(8000)}});
      const version=await probe.json();
      if(probe.ok&&version.status==='ok'&&String((version.data||{{}}).version||'').replace(/^v/,'')==='4.30.3'){{state='authenticated';target='/#/welcome';}}
      else{{['user','token','change_pwd_hint','md5_pwd_hint','password_upgrade_required'].forEach(k=>localStorage.removeItem(k));}}
   }}
 }}
}}catch(_e){{if(stored&&state==='failed'){{try{{['user','token','change_pwd_hint','md5_pwd_hint','password_upgrade_required'].forEach(k=>localStorage.removeItem(k));}}catch(_x){{}}}}}}
try{{await post('/report',{{nonce:ack,state}});}}catch(_e){{}}
location.replace(target);
}})();"""
    # Inline CSP hashes allow only our exact short-lived script, loopback API endpoints.
    import hashlib
    sha=base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
    html=f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="referrer" content="no-referrer"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'sha256-{sha}'; connect-src 'self' http://127.0.0.1:{server.server_port}; base-uri 'none'; form-action 'none'"><title>正在登录机器人后台</title><p>正在安全登录机器人后台，请稍候。如果没有跳转，请重新打开后台。</p><script>{script}</script></html>"""
    return html.encode('utf-8')

def private_write(path,data):
    # The file contains a one-use capability, so restrict owner access before writing it.
    fd=os.open(path,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o600)
    try:
        if os.name=='nt':
            system=Path(os.environ.get('SystemRoot',r'C:\Windows'))/'System32'
            sid_result=subprocess.run([str(system/'whoami.exe'),'/user','/fo','csv','/nh'],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,check=True,timeout=5)
            m=re.search(rb'S-1-\d+(?:-\d+)+',sid_result.stdout)
            if not m:raise PermissionError('sid unavailable')
            sid=m.group(0).decode('ascii')
            subprocess.run([str(system/'icacls.exe'),str(path),'/inheritance:r','/grant:r','*'+sid+':(F)'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,check=True,timeout=8)
        else:os.fchmod(fd,0o600)
        with os.fdopen(fd,'wb') as f:
            fd=-1;f.write(data)
    except Exception:
        if fd!=-1:os.close(fd);fd=-1
        try:
            if path.is_file() and path.stat().st_size==0:path.unlink()
        except OSError:pass
        raise
    finally:
        if fd!=-1:os.close(fd)
def open_dashboard(dist,owned_root,username,password,ttl=35,opener=webbrowser.open,owner_check=lambda:False):
    """Return one enum; caller shows password copy fallback; no credentials in output.
    dist must be beneath owned_root, owned_root must be the private distribution directory.
    R5 caller verifies owned engine PID + 127.0.0.1 binding before calling."""
    if not isinstance(username,str) or not username or len(username)>100 or not isinstance(password,str) or not password or len(password)>512:return 'failed'
    try:
        dist=Path(dist).resolve(strict=True);root=Path(owned_root).resolve(strict=True)
        if not dist.is_relative_to(root) or dist==root or not (dist/'index.html').is_file():return 'unavailable'
    except OSError:return 'unavailable'
    if not owner_check():return 'unavailable'
    server=Broker(username,password,min(max(int(ttl),5),60),owner_check);path=dist/('bp-login-'+secrets.token_hex(24)+'.html')
    data=bridge_bytes(server);thread=threading.Thread(target=server.serve_forever,daemon=True)
    opened=False;created=False
    try:
        # Create new file only, no modifying any existing dashboard asset; content has no credentials.
        private_write(path,data);created=True
        url=ORIGIN+'/'+path.name
        # Ensure the selected engine serves exactly this same-origin temporary page before launching.
        request=urllib.request.Request(url,headers={'Cache-Control':'no-store'})
        with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(request,timeout=3) as response:
            if response.read(len(data)+1)!=data:return 'unavailable'
        thread.start()
        opened=bool(opener(url))
        if not opened:return 'browser_failed'
        server.complete.wait(max(0,server.deadline-time.monotonic()))
        return server.result
    except Exception:return 'failed' if opened else 'unavailable'
    finally:
        server.clear()
        if thread.is_alive():server.shutdown();thread.join(timeout=2)
        server.server_close()
        try:
            if created and path.is_file() and path.read_bytes()==data:path.unlink()
        except OSError:pass

def main():
    from live_auth import owner_alive
    p=argparse.ArgumentParser();p.add_argument('--dist',required=True);p.add_argument('--owned-root',required=True);p.add_argument('--ttl',type=int,default=35);p.add_argument('--pid',type=int,required=True);p.add_argument('--started',type=float,required=True);a=p.parse_args()
    try:
        # Password only on stdin, not argument or environment. Never echo payload.
        raw=sys.stdin.buffer.read(4097)
        if len(raw)>4096:raise ValueError()
        c=json.loads(raw.decode('utf-8-sig'))
        result=open_dashboard(a.dist,a.owned_root,c.get('username'),c.get('password'),a.ttl,owner_check=lambda:owner_alive(a.pid,a.started))
    except Exception:result='failed'
    print(result)
    return 0 if result=='authenticated' else 1
if __name__=='__main__':sys.exit(main())
