"""Owned loopback authentication; never send credentials to an unproved listener.
Opt6: multi-socket / redirector aware, Windows netstat fallback, private
per-launch challenge for permissions-related uncertainty. No remote requests.
"""
from __future__ import annotations
import argparse, hashlib, hmac, json, os, re, secrets, sys, urllib.request, urllib.error
from pathlib import Path
ORIGIN="http://127.0.0.1:6185"
PROOF_PATH="/api/v1/botpilot-owner-proof"
PROOF_FILE=Path(__file__).resolve().parent/"astrbot-data"/".botpilot-owner-proof"
SAFE_OWNERS={"owner_verified","owner_probable"}
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw):return None
def opener():
    return urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
def parse_netstat(raw,port=6185):
    # -ano (without -p tcp) includes IPv4 and IPv6; state word may be localized.
    result=[]
    for line in raw.splitlines():
        row=line.split()
        if len(row)<5 or row[0].upper()!="TCP" or row[2] not in ("0.0.0.0:0","[::]:0",":::0"):continue
        addr,sep,port_text=row[1].rpartition(":")
        if sep and port_text==str(port) and row[-1].isdigit():
            result.append((addr.strip("[]"),int(row[-1]) or None))
    return result
def windows_listeners(port=6185):
    import subprocess
    exe=os.path.join(os.environ.get("SystemRoot",r"C:\Windows"),"System32","netstat.exe")
    raw=subprocess.run([exe,"-ano"],capture_output=True,timeout=5,check=True,
                       creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0)).stdout.decode("ascii","ignore")
    return parse_netstat(raw,port)
def normalize_exe(path):
    p=os.path.normcase(os.path.realpath(path))
    if os.name=="nt":
        try:
            import ctypes
            buf=ctypes.create_unicode_buffer(32768)
            n=ctypes.windll.kernel32.GetLongPathNameW(p,buf,len(buf))
            if 0<n<len(buf):p=os.path.normcase(buf.value)
        except Exception:pass
        p=re.sub(r"pythonw\.exe$","python.exe",p,flags=re.I)
    return p
def proof_mac(key,nonce):
    return hmac.new(bytes.fromhex(key),("BotPilotOwner-v1:"+nonce).encode("ascii"),hashlib.sha256).hexdigest()
def read_proof_marker(path):
    raw=path.read_text(encoding="utf-8-sig")
    if len(raw)>65536:raise ValueError("proof marker too large")
    if os.name!="nt":
        if path.stat().st_mode & 0o077:raise ValueError("proof marker permissions")
        return json.loads(raw)
    # Same Windows CurrentUser DPAPI as the original credential store;
    # no clear proof key on disk and no acceptance of another user's blob.
    prefix="dpapi-proof-v1:"
    if not raw.startswith(prefix):raise ValueError("proof marker not protected")
    import ctypes
    from ctypes import wintypes
    class DATA_BLOB(ctypes.Structure):
        _fields_=[("cbData",wintypes.DWORD),("pbData",ctypes.POINTER(ctypes.c_ubyte))]
    data=bytes.fromhex(raw[len(prefix):])
    arr=(ctypes.c_ubyte*len(data)).from_buffer_copy(data)
    source=DATA_BLOB(len(data),arr);dest=DATA_BLOB()
    fn=ctypes.windll.crypt32.CryptUnprotectData
    fn.argtypes=[ctypes.POINTER(DATA_BLOB),ctypes.c_void_p,ctypes.c_void_p,ctypes.c_void_p,ctypes.c_void_p,wintypes.DWORD,ctypes.POINTER(DATA_BLOB)]
    fn.restype=wintypes.BOOL
    if not fn(ctypes.byref(source),None,None,None,None,1,ctypes.byref(dest)):raise OSError("DPAPI failed")
    try:return json.loads(ctypes.string_at(dest.pbData,dest.cbData).decode("utf-16-le"))
    finally:
        if dest.pbData:
            ctypes.memset(dest.pbData,0,dest.cbData)
            free=ctypes.windll.kernel32.LocalFree
            free.argtypes=[ctypes.c_void_p];free.restype=ctypes.c_void_p;free(dest.pbData)
def prove_owner(pid,started):
    """This probe carries only a nonce, not a password or secret.
    The private marker is created by the launcher with current-user ACL.
    The HMAC must come from the dashboard instance using that launch key.
    """
    try:
        if PROOF_FILE.is_symlink() or not PROOF_FILE.is_file():return False
        record=read_proof_marker(PROOF_FILE)
        if record.get("pid")!=pid or abs(float(record["started"])-started)>2:return False
        key=record["key"]
        if not isinstance(key,str) or not re.fullmatch(r"[0-9a-f]{64}",key):return False
        nonce=secrets.token_hex(32)
        req=urllib.request.Request(ORIGIN+PROOF_PATH,headers={"X-BotPilot-Challenge":nonce},method="GET")
        with opener().open(req,timeout=3) as r:
            data=json.loads(r.read(4096))
        return data.get("version")=="4.30.3" and hmac.compare_digest(str(data.get("proof","")),proof_mac(key,nonce))
    except Exception:return False
def owner_status(pid:int,started:float,port=6185,allow_proof=True):
    """(status, fixed, secret-free event codes). Uncertain ownership requires
    a positive same-instance proof; a public version/banner alone is forgeable.
    Explicit conflicting listeners are never accepted even with a proof.
    """
    import psutil
    codes=set();time_known=True;p=None
    try:
        p=psutil.Process(pid)
        delta=abs(p.create_time()-started)
        if delta>10:return "owner_time",["W_OWNER_TIME"]
        if delta>2:codes.add("I_OWNER_TIME_TOLERATED")
        if not p.is_running():return "owner_dead",["W_OWNER_DEAD"]
    except psutil.NoSuchProcess:return "owner_dead",["W_OWNER_DEAD"]
    except (psutil.AccessDenied,OSError):
        if not psutil.pid_exists(pid):return "owner_dead",["W_OWNER_DEAD"]
        time_known=False;codes.add("W_OWNER_ACCESS")
    pids={pid};tree_complete=True
    try:
        if p is None:raise psutil.AccessDenied(pid)
        pids.update(c.pid for c in p.children(recursive=True))
    except (psutil.AccessDenied,OSError):tree_complete=False;codes.add("W_OWNER_ACCESS")
    except psutil.NoSuchProcess:return "owner_dead",["W_OWNER_DEAD"]
    listeners=set()
    system_table=False
    try:
        for c in psutil.net_connections(kind="tcp"):
            if c.status==psutil.CONN_LISTEN and c.laddr and c.laddr.port==port:
                listeners.add((c.laddr.ip,c.pid))
        system_table=True
    except (psutil.AccessDenied,OSError):codes.add("W_OWNER_ACCESS")
    # System-wide table may hide PIDs; per-owner records can fill these in.
    for k in pids:
        try:
            for c in psutil.Process(k).net_connections(kind="tcp"):
                if c.status==psutil.CONN_LISTEN and c.laddr and c.laddr.port==port:
                    listeners.add((c.laddr.ip,k))
        except (psutil.AccessDenied,OSError):codes.add("W_OWNER_ACCESS")
        except psutil.NoSuchProcess:pass
    if os.name=="nt" and (not system_table or not listeners or any(k is None for _,k in listeners) or "W_OWNER_ACCESS" in codes):
        try:
            listeners.update(windows_listeners(port));system_table=True;codes.add("I_OWNER_NETSTAT")
        except Exception:codes.add("W_OWNER_TABLE")
    # Unknown entries may be the exact same socket a more authoritative table identified.
    listeners={(a,k) for a,k in listeners if k is not None or not any(b==a and q is not None for b,q in listeners)}
    if len(listeners)>1:codes.add("I_OWNER_MULTI")
    if any(a!="127.0.0.1" for a,_ in listeners):codes.add("I_OWNER_BIND_OTHER")
    # All relevant addresses which could receive a request to 127.0.0.1.
    # An IPv6 wildcard can be dual-stack. ::1 alone cannot receive IPv4.
    relevant={(a,k) for a,k in listeners if a in ("127.0.0.1","0.0.0.0","::","::ffff:127.0.0.1","::ffff:0.0.0.0")}
    own=set();unknown=False
    for a,k in relevant:
        if k is None:unknown=True;continue
        if k in pids:own.add(k);continue
        # An inaccessible child enumeration is uncertain, not a foreign verdict.
        try:
            if any(parent.pid==pid for parent in psutil.Process(k).parents()):
                own.add(k);continue
            return "owner_foreign",sorted(codes|{"W_OWNER_FOREIGN"})
        except (psutil.AccessDenied,OSError):unknown=True;codes.add("W_OWNER_ACCESS")
        except psutil.NoSuchProcess:unknown=True;codes.add("W_OWNER_TABLE")
    expected={normalize_exe(sys.executable),normalize_exe(getattr(sys,"_base_executable",sys.executable))}
    for k in own:
        try:
            if normalize_exe(psutil.Process(k).exe()) not in expected:codes.add("I_OWNER_EXE_DIFFER")
        except (psutil.AccessDenied,OSError):codes.add("W_OWNER_ACCESS")
        except psutil.NoSuchProcess:unknown=True
    try:
        if p is None:raise psutil.AccessDenied(pid)
        if not p.is_running() or abs(p.create_time()-started)>10:return "owner_dead",sorted(codes|{"W_OWNER_DEAD"})
    except psutil.NoSuchProcess:return "owner_dead",sorted(codes|{"W_OWNER_DEAD"})
    except (psutil.AccessDenied,OSError):
        if not psutil.pid_exists(pid):return "owner_dead",sorted(codes|{"W_OWNER_DEAD"})
        time_known=False;codes.add("W_OWNER_ACCESS")
    if own and system_table and not unknown and time_known:
        return "owner_verified",sorted(codes)
    if allow_proof and port==6185 and prove_owner(pid,started):
        return "owner_probable",sorted(codes|{"W_OWNER_PROBABLE"})
    return "owner_unknown",sorted(codes|{"W_OWNER_TABLE"})
def owner_alive(pid:int,started:float)->bool:
    # Existing updater / browser callers retain the original boolean contract.
    return owner_status(pid,started)[0] in SAFE_OWNERS
def running_owner(root=None):
    """Validate the original launcher/child stamps, then prove the listener.
    Used independently of the previous auth result by config helpers.
    """
    import psutil
    try:
        root=Path(root) if root is not None else Path(__file__).resolve().parent
        state_file=root/"botpilot-running.json"
        if state_file.is_symlink():return "owner_unknown",None
        state=json.loads(state_file.read_text(encoding="utf-8-sig"))
        if state.get("release")!="20261226-R7":return "owner_unknown",None
        stamps=[];uncertain=False
        for pfield,tfield in (("pid","started"),("child","childTicks")):
            pid=int(state[pfield]);started=(int(state[tfield])-621355968000000000)/10000000
            try:
                proc=psutil.Process(pid)
                if not proc.is_running():return "owner_dead",None
                if abs(proc.create_time()-started)>10:return "owner_time",None
            except psutil.AccessDenied:
                if not psutil.pid_exists(pid):return "owner_dead",None
                uncertain=True
            stamps.append((pid,started))
        # When available, additionally ensure the recorded engine is a child of
        # the recorded launcher. Do not silently trust an unrelated live PID.
        parent,child=stamps
        try:
            if not any(x.pid==parent[0] for x in psutil.Process(child[0]).parents()):
                return "owner_foreign",None
        except psutil.AccessDenied:uncertain=True
        status,_=owner_status(*child)
        if uncertain and status in SAFE_OWNERS:
            status="owner_probable" if prove_owner(*child) else "owner_unknown"
        return status,child
    except psutil.NoSuchProcess:return "owner_dead",None
    except Exception:return "owner_unknown",None
def native_login(pid,started,username,password)->str:
    status,_=owner_status(pid,started)
    if status not in SAFE_OWNERS:return status
    if not isinstance(username,str) or not username or not isinstance(password,str) or not password:return "credential_missing"
    op=opener()
    try:
        req=urllib.request.Request(ORIGIN+"/api/v1/auth/login",data=json.dumps({"username":username,"password":password},ensure_ascii=False).encode("utf-8"),headers={"Content-Type":"application/json; charset=utf-8"},method="POST")
        try:r=op.open(req,timeout=12)
        except urllib.error.HTTPError as e:r=e
        with r:status=r.code;body=json.loads(r.read(1<<20))
        current,_=owner_status(pid,started)
        if current not in SAFE_OWNERS:return current
        d=body.get("data") or {}
        if status==401 and d.get("totp_required") is True:return "totp_required"
        if status==429:return "auth_rate_limited"
        if status==401:return "auth_rejected"
        token=d.get("token")
        if status!=200 or body.get("status")!="ok" or not isinstance(token,str) or not token or d.get("username")!=username:return "auth_unconfirmed"
        if d.get("change_pwd_hint") or d.get("password_upgrade_required"):return "setup_required"
        req=urllib.request.Request(ORIGIN+"/api/stat/version",headers={"Authorization":"Bearer "+token})
        with op.open(req,timeout=10) as res:data=json.loads(res.read(1<<20))
        if data.get("status")=="ok" and str((data.get("data") or {}).get("version","")).lstrip("v")=="4.30.3":
            current,_=owner_status(pid,started)
            return "authenticated" if current in SAFE_OWNERS else current
        return "auth_unconfirmed"
    except Exception:return "auth_unconfirmed"
def main():
    a=argparse.ArgumentParser();a.add_argument("action",choices=["owner","login","owner-details"]);a.add_argument("--pid",type=int,required=True);a.add_argument("--started",type=float,required=True);args=a.parse_args()
    try:
        result,codes=owner_status(args.pid,args.started)
        if args.action=="owner-details":
            # No IDs, paths or credentials; fixed codes only.
            print(json.dumps({"status":result,"codes":codes}));return 0
        if args.action=="login" and result in SAFE_OWNERS:
            obj=json.loads(sys.stdin.buffer.read(65537));result=native_login(args.pid,args.started,obj.get("username"),obj.get("password"))
    except Exception:result="owner_unknown"
    print(result)
    return 0 if result in SAFE_OWNERS|{"authenticated","totp_required","setup_required"} else 1
if __name__=="__main__":sys.exit(main())
