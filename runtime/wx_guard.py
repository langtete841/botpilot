"""Guard the one BotPilot-managed native WeChat bot; never touches QQ/manual adapters.
Keep independently verified server binding on every process start and recheck
periodically. No autonomous QR fallback, no account IDs/credentials in stats.
"""
import asyncio, hashlib, json, os, re, subprocess, time
from pathlib import Path
from urllib.parse import urlsplit
BOT_ID="botpilot_wechat_personal"
HEX=re.compile(r"^[0-9a-f]{64}$")
EXE=Path(__file__).resolve().parent.parent/"微信授权辅助.exe"
def official(url):
    try:
        p=urlsplit(url)
        return p.scheme=="https" and bool(p.hostname) and (p.hostname=="weixin.qq.com" or p.hostname.endswith(".weixin.qq.com")) and not(p.username or p.password or p.query or p.fragment) and p.port in (None,443) and p.path in ("","/")
    except Exception:return False

def check(digest):
    if not isinstance(digest,str) or not HEX.fullmatch(digest):return False
    try:
        p=subprocess.run([str(EXE),"check"],input=json.dumps({"robot_hash":digest}).encode(),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=25,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        r=json.loads(p.stdout) if len(p.stdout)<16384 else {}
        return r.get("ok") is True and r.get("bound") is True and r.get("channel")=="wechat"
    except Exception:return False

def is_managed(obj):return obj.config.get("id")==BOT_ID

def install(cls,check_binding=check):
    if getattr(cls,"_bp_wx_guard_installed",False):return
    init,start,stats=cls.__init__,cls._start_login_session,cls.get_stats
    def guarded_init(self,*args,**kw):
        init(self,*args,**kw)
        if not is_managed(self):return
        self._bp_checked=False;self._bp_allowed=False;self._bp_until=0.;self._bp_last_poll=0.;self._bp_last_reply=0.; self._bp_lock=asyncio.Lock()
        native=self.client.request_json
        async def gated(method,endpoint,**kwargs):
            token=self.token
            cfg=self.config
            if cfg.get("bp_wx_owned_v1") is not True or not isinstance(token,str) or not token or cfg.get("bp_wx_token_fingerprint")!=hashlib.sha256(token.encode()).hexdigest() or not official(self.base_url):
                self._bp_checked=True;self._bp_allowed=False;self._bp_last_poll=0
                raise RuntimeError("BotPilot WX binding not verified")
            async with self._bp_lock:
                now=time.monotonic()
                if now>=self._bp_until:
                    self._bp_allowed=await asyncio.to_thread(check_binding,cfg.get("bp_wx_identity"))
                    self._bp_checked=True
                    self._bp_until=time.monotonic()+(180 if self._bp_allowed else 30)
            if not self._bp_allowed:
                self._bp_last_poll=0
                # Native adapter retries; avoid per-loop remote requests.
                raise RuntimeError("BotPilot WX independent authorization unavailable")
            try:
                result=await native(method,endpoint,**kwargs)
            except TimeoutError:
                if endpoint=="ilink/bot/getupdates":self._bp_last_poll=0
                if endpoint=="ilink/bot/sendmessage":self._bp_last_reply=0
                raise
            except Exception:
                if endpoint=="ilink/bot/getupdates":self._bp_last_poll=0
                if endpoint=="ilink/bot/sendmessage":self._bp_last_reply=0
                raise RuntimeError("BotPilot WX request failed") from None
            if endpoint=="ilink/bot/getupdates":
                self._bp_last_poll=time.monotonic() if isinstance(result,dict) and any(k in result for k in ("ret","errcode","get_updates_buf","msgs")) and self._is_successful_api_payload(result) else 0
            elif endpoint=="ilink/bot/sendmessage":
                # Match AstrBot 4.30.3: success without message_id/msg_id may be silently dropped.
                ack=str(result.get("message_id") or result.get("msg_id") or "").strip()
                self._bp_last_reply=time.monotonic() if self._is_successful_api_payload(result) and ack else 0
            return result
        self.client.request_json=gated
    async def guarded_start(self,*a,**k):
        if not is_managed(self):return await start(self,*a,**k)
        # When WeChat revokes the token, only the GUI's authorized scan can resume.
        self._bp_last_poll=0;self._bp_last_reply=0
        await self._shutdown_event.wait()
        raise asyncio.CancelledError()
    def guarded_stats(self,*a,**k):
        value=stats(self,*a,**k)
        if is_managed(self):
            now=time.monotonic()
            value["bp_wx"]={"checked":self._bp_checked,"authorized":self._bp_allowed,
                          "connected":bool(self._bp_allowed and self.token and self._bp_last_poll and now-self._bp_last_poll<75),
                          "reply":bool(self._bp_allowed and self.token and self._bp_last_reply and now-self._bp_last_reply<600)}
            # Do not expose the upstream login QR or raw account ID via the managed stats entry.
            if isinstance(value.get("weixin_oc"),dict):
                for k in ("qrcode","qrcode_img_content","qr_session_key","account_id","qr_error","last_error"):
                    value["weixin_oc"].pop(k,None)
        return value
    cls.__init__=guarded_init;cls._start_login_session=guarded_start;cls.get_stats=guarded_stats
    cls._bp_wx_guard_installed=True
