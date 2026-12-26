"""Owner-only OneBot v11 loopback gate. No bundled NapCat or credentials.
Verifies actual get_login_info + get_status, server binding, then authenticates to
native AstrBot. No raw account, message body or credentials in status/log output.
"""
from __future__ import annotations
import asyncio, contextlib, hashlib, hmac, json, os, re, secrets, subprocess, sys, time
from pathlib import Path
from collections import deque
from aiohttp import web, ClientSession, ClientTimeout, WSMsgType
import psutil
from qq_reply_config import safe_write

VALID_ID=re.compile(r"^[1-9][0-9]{4,19}$")
READ_ACTIONS={"get_login_info","get_status","get_version_info","get_stranger_info","get_friend_list","get_group_list","get_group_info","get_group_member_info","get_group_member_list","get_msg","get_forward_msg","get_image","can_send_image","can_send_record","get_record","get_group_file_url","get_file"}
SEND_ACTIONS={"send_msg","send_private_msg","send_group_msg"}
class GateError(Exception):pass
def parse(m):
    if m.type!=WSMsgType.TEXT: return None
    try:
        x=json.loads(m.data)
        return x if isinstance(x,dict) else None
    except (ValueError,TypeError):return None
def ident(x):
    s=str(x)
    return s if VALID_ID.fullmatch(s) else ""
def key_echo(x):
    try:return json.dumps(x,sort_keys=True,separators=(",",":"))
    except (ValueError,TypeError):return ""
def success(x):
    return x.get("status")=="ok" and x.get("retcode")==0
def is_mentioned(x,account):
    msg=x.get("message")
    return isinstance(msg,list) and any(isinstance(seg,dict) and seg.get("type")=="at" and isinstance(seg.get("data"),dict) and str(seg["data"].get("qq"))==account for seg in msg)
def target(x):
    m=x.get("message_type")
    if m=="private":return ("private",ident(x.get("user_id")))
    if m=="group":return ("group",ident(x.get("group_id")))
    return None
def send_target(action,params):
    if action=="send_group_msg":return ("group",ident(params.get("group_id")))
    if action=="send_private_msg":return ("private",ident(params.get("user_id")))
    return target(params) or (("group",ident(params.get("group_id"))) if params.get("group_id") else ("private",ident(params.get("user_id"))))

def _license_json(raw):
    # Accept the plain JSON reply; tolerate a stray line around it.
    try:
        r=json.loads(raw)
        return r if isinstance(r,dict) else {}
    except Exception:
        pass
    for line in reversed(raw.decode("utf-8-sig","replace").splitlines()):
        line=line.strip()
        if line.startswith("{") and line.endswith("}"):
            try:
                r=json.loads(line)
                if isinstance(r,dict):return r
            except Exception:continue
    return {}
def bind_online(exe,account):
    digest=hashlib.sha256(("BotPilot:QQ:OneBot11:"+account).encode()).hexdigest()
    try:
        p=subprocess.run([str(exe),"--license","bind-robot"],cwd=str(exe.parent),input=json.dumps({"robot_hash":digest}).encode(),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=28,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        r=_license_json(p.stdout)
        if r.get("ok") is True:return True,"bound"
        return False,"robot_bound" if r.get("error_code")=="ROBOT_BOUND" else "binding_unavailable"
    except Exception:return False,"binding_unavailable"
def check_license(exe):
    try:
        # stdin MUST be DEVNULL: the license core reads stdin, and inheriting
        # the console made this call block until timeout (Opt7 gate never
        # became ready). license-guard.ps1 / bp_license.py both close stdin.
        p=subprocess.run([str(exe),"--license","status"],cwd=str(exe.parent),stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=25,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        r=_license_json(p.stdout)
        return r.get("ok") is True and r.get("active") is True and r.get("tier") in ("pro","server")
    except Exception:return False

class Bridge:
    def __init__(self,settings,state,bind,upstream="ws://127.0.0.1:6200/ws",license_check=None,owner_check=None):
        self.settings=settings;self.state=state;self.bind=bind;self.upstream=upstream;self.license_check=license_check;self.owner_check=owner_check
        self.session="";self.ack_event=0;self.lock=asyncio.Lock();self.peer=None;self.last="waiting";self.account="";self.connected=False;self.replies=0;self.events=0;self.last_event_at=0;self.last_reply_at=0;self.last_seen=0;self.bound=False;self.failures=0;self.retry_after=0
        self.state.parent.mkdir(parents=True,exist_ok=True)
    def publish(self,phase=None):
        if phase:self.last=phase
        try:safe_write(self.state,{"version":1,"session":self.session,"ack_event":self.ack_event,"pid":os.getpid(),"updated":int(time.time()),"phase":self.last,"qq_online":bool(self.account and time.monotonic()-self.last_seen<75),"account_mask":("***"+self.account[-4:]) if self.account else "","bound":self.bound,"onebot_connected":self.connected,"events_received":self.events,"reply_receipts":self.replies,"last_event_at":self.last_event_at,"last_reply_at":self.last_reply_at})
        except Exception:pass
    async def rpc(self,ws,action):
        echo="bp:"+secrets.token_hex(16)
        await ws.send_json({"action":action,"params":{},"echo":echo})
        async with asyncio.timeout(12):
            while True:
                m=await ws.receive()
                if m.type in (WSMsgType.CLOSED,WSMsgType.CLOSE,WSMsgType.ERROR):raise GateError("adapter_disconnected")
                x=parse(m)
                if x and x.get("echo")==echo:
                    if not success(x) or not isinstance(x.get("data"),dict):raise GateError("identity_unverified")
                    return x["data"]
    async def handle(self,request):
        auth=request.headers.get("Authorization","").split(" ",1)
        if len(auth)!=2 or auth[0].lower() not in ("bearer","token") or not hmac.compare_digest(auth[1],self.settings["adapter_token"]):raise web.HTTPUnauthorized()
        if request.headers.get("X-Client-Role","").lower()!="universal":raise web.HTTPBadRequest()
        if self.lock.locked():raise web.HTTPConflict()
        if time.monotonic()<self.retry_after:raise web.HTTPServiceUnavailable()
        header_id=ident(request.headers.get("X-Self-ID",""))
        if not header_id:raise web.HTTPBadRequest()
        async with self.lock:
            ws=web.WebSocketResponse(heartbeat=25,max_msg_size=2*1024*1024)
            await ws.prepare(request);self.peer=ws;self.session=secrets.token_hex(8);self.ack_event=0;self.replies=0;self.events=0;self.last_event_at=0;self.last_reply_at=0
            phase="adapter_disconnected"
            try:
                self.publish("checking_identity")
                info=await self.rpc(ws,"get_login_info")
                account=ident(info.get("user_id"))
                if not account or account!=header_id:raise GateError("identity_unverified")
                status=await self.rpc(ws,"get_status")
                if status.get("online") is not True:raise GateError("qq_offline")
                self.account=account;self.last_seen=time.monotonic();self.publish("binding")
                if self.owner_check and not await asyncio.to_thread(self.owner_check):raise GateError("engine_owner_unverified")
                bound,why=await asyncio.to_thread(self.bind,account)
                if not bound:raise GateError(why)
                self.bound=True;self.publish("connecting_engine")
                if self.owner_check and not await asyncio.to_thread(self.owner_check):raise GateError("engine_owner_unverified")
                async with ClientSession(timeout=ClientTimeout(total=15),trust_env=False) as client:
                    async with client.ws_connect(self.upstream,headers={"X-Self-ID":account,"X-Client-Role":"Universal","Authorization":"Bearer "+self.settings["engine_token"]},heartbeat=25,max_msg_size=2*1024*1024) as upstream:
                        self.connected=True;self.failures=0;self.retry_after=0;self.publish("connected")
                        await self.relay(ws,upstream,account)
            except GateError as e:phase=str(e)
            except (asyncio.TimeoutError,TimeoutError):phase="timeout"
            except Exception:phase="engine_or_adapter_error"
            finally:
                self.connected=False;self.bound=False;self.peer=None
                if phase not in ("adapter_disconnected","qq_offline"):
                    self.failures=min(5,self.failures+1);self.retry_after=time.monotonic()+min(60,3*2**self.failures)
                self.account="";self.replies=self.events=self.last_event_at=self.last_reply_at=self.ack_event=0
                self.publish(phase)
                with contextlib.suppress(Exception):await ws.close(code=1008,message=b"Reconnect BotPilot")
            return ws
    async def relay(self,peer,upstream,account):
        recent={};pending={};outgoing=deque();seen={};last_check=time.monotonic()
        async def incoming():
            async for m in peer:
                x=parse(m)
                if not x:continue
                now=time.monotonic()
                if "post_type" in x:
                    if ident(x.get("self_id"))!=account:continue
                    self.last_seen=now
                    if x.get("post_type")=="meta_event":
                        if x.get("meta_event_type")=="heartbeat":
                            status=x.get("status")
                            if isinstance(status,dict) and status.get("online") is False:raise GateError("qq_offline")
                        await upstream.send_json(x);continue
                    # Do not trigger from unmentioned groups, requests/notices, self posts or stale messages.
                    if x.get("post_type")!="message" or ident(x.get("user_id"))==account:continue
                    dst=target(x)
                    if not dst or not dst[1] or not ident(x.get("user_id")):continue
                    if dst[0]=="group" and not is_mentioned(x,account):continue
                    try:
                        if abs(time.time()-float(x["time"]))>180:continue
                    except (ValueError,TypeError,KeyError):continue
                    key=(dst,str(x.get("message_id","")))
                    for k,t in list(seen.items()):
                        if now-t>180:seen.pop(k,None)
                    if not key[1] or key in seen or len(seen)>=512:continue
                    seen[key]=now
                    for k,row in list(recent.items()):
                        if now-row[0]>180:recent.pop(k,None)
                    if len(recent)>=128 and dst not in recent:continue
                    recent[dst]=(now,min(4,recent.get(dst,(0,0))[1]+3),self.events+1);self.events+=1;self.last_event_at=int(time.time());self.publish()
                    await upstream.send_json(x)
                elif "echo" in x:
                    k=key_echo(x["echo"]);row=pending.pop(k,None)
                    if not row:continue
                    if row[0]=="send" and success(x) and now-row[1]<=185 and isinstance(x.get("data"),dict) and type(x["data"].get("message_id")) is int and x["data"]["message_id"]!=0:
                        self.ack_event=max(self.ack_event,row[2])
                        self.replies+=1;self.last_reply_at=int(time.time());self.publish()
                    await upstream.send_json(x)
        async def outgoing_loop():
            async for m in upstream:
                x=parse(m)
                if not x:continue
                action=x.get("action");params=x.get("params") or {};echo=x.get("echo")
                if not isinstance(params,dict) or not isinstance(action,str):continue
                now=time.monotonic()
                for k,row in list(pending.items()):
                    if now-row[1]>185:pending.pop(k,None)
                ok=False;kind="read"
                if action in READ_ACTIONS:ok=True
                if action in SEND_ACTIONS:
                    kind="send";dst=send_target(action,params)
                    while outgoing and now-outgoing[0]>60:outgoing.popleft()
                    if dst in recent and now-recent[dst][0]<180 and recent[dst][1]>0 and len(outgoing)<12:
                        ok=True;outgoing.append(now);recent[dst]=(recent[dst][0],recent[dst][1]-1,recent[dst][2])
                k=key_echo(echo)
                if not ok or len(pending)>=128 or echo is None or k in pending:
                    await upstream.send_json({"status":"failed","retcode":1403,"message":"BotPilot local reply safety gate","echo":echo});continue
                pending[k]=(kind,now,recent[dst][2] if kind=="send" else 0)
                await peer.send_json(x)
        async def monitor():
            nonlocal last_check
            while True:
                await asyncio.sleep(3)
                if time.monotonic()-self.last_seen>75:raise GateError("heartbeat_timeout")
                if self.license_check and time.monotonic()-last_check>300:
                    if not await asyncio.to_thread(self.license_check):raise GateError("license_required")
                    last_check=time.monotonic()
                self.publish()
        tasks=[asyncio.create_task(c()) for c in (incoming,outgoing_loop,monitor)]
        try:
            done,_=await asyncio.wait(tasks,return_when=asyncio.FIRST_COMPLETED)
            for t in done:
                if t.exception():raise t.exception()
        finally:
            for t in tasks:t.cancel()
            await asyncio.gather(*tasks,return_exceptions=True)
    def app(self):
        a=web.Application(client_max_size=2*1024*1024);a.router.add_get("/ws",self.handle);return a

def native_owner(root):
    # Same Windows redirector correction as dashboard; 6200 requires concrete
    # listener PID ownership, never accepts a dashboard-only proof.
    from live_auth import running_owner,owner_status,SAFE_OWNERS
    try:
        status,identity=running_owner(root)
        return status in SAFE_OWNERS and identity is not None and owner_status(*identity,port=6200,allow_proof=False)[0]=="owner_verified"
    except Exception:return False

async def main():
    root=Path(__file__).resolve().parent;settings_path=root/"astrbot-data"/"qq-reply-settings.json";state=root/"qq-reply-status.json";exe=root.parent/"机器人部署.exe"
    if len(sys.argv)!=3:return 2
    parent=psutil.Process(int(sys.argv[1]));stamp=float(sys.argv[2])
    if abs(parent.create_time()-stamp)>3:return 2
    if not settings_path.is_file() or settings_path.is_symlink():return 2
    settings=json.loads(settings_path.read_text(encoding="utf-8-sig"))
    if any(not re.fullmatch("[0-9a-f]{64}",str(settings.get(k,""))) for k in ("adapter_token","engine_token")):return 2
    # Publish immediately so the launcher can tell "gate alive, checking
    # license" apart from "gate dead" instead of a silent 30s timeout.
    try:Bridge(settings,state,lambda a:(False,"license_required")).publish("checking_license")
    except Exception:pass
    ok=False
    for _ in range(3):
        if await asyncio.to_thread(check_license,exe):ok=True;break
        await asyncio.sleep(2)
    if not ok:
        try:Bridge(settings,state,lambda a:(False,"license_required")).publish("license_required")
        except Exception:pass
        return 41
    bridge=Bridge(settings,state,lambda account:bind_online(exe,account),license_check=lambda:check_license(exe),owner_check=lambda:native_owner(root))
    runner=web.AppRunner(bridge.app(),access_log=None)
    try:
        await runner.setup();site=web.TCPSite(runner,"127.0.0.1",6199);await site.start();bridge.publish("waiting")
        while True:
            await asyncio.sleep(3)
            if not parent.is_running() or abs(parent.create_time()-stamp)>3:break
            bridge.publish()
    except Exception:bridge.publish("gate_port_or_process_error")
    finally:
        if bridge.peer:await bridge.peer.close()
        await runner.cleanup();bridge.account="";bridge.connected=False;bridge.bound=False;bridge.publish("stopped")
    return 0
if __name__=="__main__":
    try:sys.exit(asyncio.run(main()))
    except Exception:sys.exit(2)
