"""Launch exact verified AstrBot interpreter with native lifecycle under its native lock.
Only parent-owned redirected stdin can request a graceful, native shutdown.
No new network endpoint or password transport is introduced.
"""
import asyncio, os, sys, threading
from pathlib import Path
from bp_license import allowed

def install_owner_proof(key):
    if not key:return
    import re
    if not re.fullmatch(r"[0-9a-f]{64}",key):return
    from live_auth import PROOF_PATH,proof_mac
    from astrbot.dashboard.server import AstrBotDashboard
    from starlette.responses import JSONResponse
    original=AstrBotDashboard.__init__
    def init(self,*a,**k):
        original(self,*a,**k)
        @self.asgi_app.middleware("http")
        async def botpilot_owner_proof(request,call_next):
            if request.url.path!=PROOF_PATH:return await call_next(request)
            nonce=request.headers.get("X-BotPilot-Challenge","")
            if request.method!="GET" or not request.client or request.client.host not in ("127.0.0.1","::1") or not re.fullmatch(r"[0-9a-f]{64}",nonce):
                return JSONResponse({"error":"not_found"},status_code=404)
            return JSONResponse({"version":"4.30.3","proof":proof_mac(key,nonce)},headers={"Cache-Control":"no-store"})
    AstrBotDashboard.__init__=init
def main():
    if not allowed():return 41
    root=Path.cwd().resolve()
    env_root=Path(os.environ.get("ASTRBOT_ROOT","")).resolve()
    if root!=env_root or not (root/".astrbot").is_file():
        return 4
    import astrbot
    if astrbot.__version__!="4.30.3":return 3
    # Secret is inherited only by this child, removed before native lifecycle.
    proof_key=os.environ.pop("BP_OWNER_PROOF_KEY","")
    install_owner_proof(proof_key)
    from filelock import FileLock,Timeout
    os.environ["ASTRBOT_CLI"]="1"
    os.environ["DASHBOARD_HOST"]="127.0.0.1"
    os.environ["DASHBOARD_PORT"]="6185"
    os.environ.pop("ASTRBOT_RESET_DASHBOARD_PASSWORD",None)
    os.environ.pop("ASTRBOT_DASHBOARD_INITIAL_PASSWORD",None)
    sys.path.insert(0,str(root))
    try:
        with FileLock(root/"astrbot.lock",timeout=5):
            # Native run_astrbot carries original dashboard, database, plugin lifecycle.
            from astrbot.cli.commands.cmd_run import run_astrbot
            async def go():
                loop=asyncio.get_running_loop();task=asyncio.current_task()
                def control():
                    try:
                        while True:
                            line=sys.stdin.buffer.readline(64)
                            if not line or line.strip()==b"STOP":
                                loop.call_soon_threadsafe(task.cancel);return
                    except (OSError,RuntimeError):return
                threading.Thread(target=control,daemon=True).start()
                # Guard only the managed official WeChat adapter; no QR auto-rebind.
                from qq_reply_config import safe_write
                from astrbot.core.platform.manager import PlatformManager
                wx_available=False
                try:
                    from astrbot.core.platform.sources.weixin_oc.weixin_oc_adapter import WeixinOCAdapter
                    from wx_guard import install as install_wx_guard
                    install_wx_guard(WeixinOCAdapter)
                    wx_available=True
                except Exception:
                    # Failure of optional WeChat module must not stop QQ or the dashboard.
                    original_load=PlatformManager.load_platform
                    async def load_without_wx(self,config):
                        if config.get("id")=="botpilot_wechat_personal":return
                        return await original_load(self,config)
                    PlatformManager.load_platform=load_without_wx
                try:safe_write(Path(__file__).parent/"wx-guard-ready.json",{"pid":os.getpid(),"ok":wx_available})
                except Exception:pass
                try:await run_astrbot(root)
                except asyncio.CancelledError:pass
            try:asyncio.run(go())
            except KeyboardInterrupt:pass
        return 0
    except Timeout:return 6
    except Exception:return 8
if __name__=="__main__":sys.exit(main())
