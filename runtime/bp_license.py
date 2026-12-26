"""Desktop runtime authorization gate using native executable signature verification.
This is a normal commercial entitlement gate, not DRM against modified source.
No invite, token, API key, or arbitrary child output is printed.
"""
from pathlib import Path
import json,os,subprocess
def entitlement(runtime=None):
    try:
        root=(Path(runtime) if runtime else Path(__file__).resolve().parent).parent
        exe=root/("机器人部署.exe" if os.name=="nt" else "BotPilot")
        if not exe.is_file():return None
        options={"creationflags":subprocess.CREATE_NO_WINDOW} if os.name=="nt" else {}
        p=subprocess.run([str(exe),"--license","status"],stdin=subprocess.DEVNULL,cwd=root,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=25,**options)
        if p.returncode!=0 or len(p.stdout)>16384:return None
        d=json.loads(p.stdout.decode("utf-8-sig"))
        if d.get("ok") is True and d.get("active") is True and d.get("tier") in ("pro","server"):return d
    except Exception:pass
    return None
def allowed(pro=False):
    d=entitlement()
    return bool(d and (not pro or d["tier"] in ("pro","server")))
