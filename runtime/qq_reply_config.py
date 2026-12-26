"""Personal OneBot bridge: fixed localhost endpoints and independent random secrets.
Called only under the native engine's existing data-directory mutex while stopped.
"""
import json, os, secrets, tempfile, shutil
from pathlib import Path

def safe_write(path:Path,obj):
    if path.is_symlink() or path.parent.is_symlink(): raise ValueError("unsafe path")
    fd,tmp=tempfile.mkstemp(prefix=".bpqq-",dir=path.parent)
    try:
        with os.fdopen(fd,"w",encoding="utf-8") as f:
            json.dump(obj,f,ensure_ascii=False,indent=2);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)

def prepare(cfg,path:Path,settings:Path):
    platforms=cfg.get("platform",[])
    if not isinstance(platforms,list):return 12
    qq=[x for x in platforms if isinstance(x,dict) and x.get("type")=="aiocqhttp"]
    if len(qq)>1:return 13
    if settings.exists():
        if settings.is_symlink():return 14
        s=json.loads(settings.read_text(encoding="utf-8-sig"))
        if s.get("version")!=1 or any(not isinstance(s.get(k),str) or len(s[k])!=64 or any(c not in "0123456789abcdef" for c in s[k]) for k in ("adapter_token","engine_token")):return 14
    else:
        s={"version":1,"adapter_token":secrets.token_hex(32),"engine_token":secrets.token_hex(32)}
    if any(isinstance(x,dict) and x.get("id")=="qq-napcat" and x.get("type")!="aiocqhttp" for x in platforms):return 13
    if qq:
        old=qq[0]
        host=old.get("ws_reverse_host");port=old.get("ws_reverse_port");tok=old.get("ws_reverse_token","")
        # Reuse exact old simple3 local profile or our own previously prepared instance;
        # refuse to silently hijack another manually configured QQ platform.
        if old.get("id") not in ("qq","qq-napcat") or host!="127.0.0.1" or not ((port in (6199,"6199") and not tok) or (port in (6200,"6200") and tok==s["engine_token"])):return 13
        new=dict(old)
    else:
        new={"id":"qq-napcat","type":"aiocqhttp"}
    new.update(enable=True,type="aiocqhttp",ws_reverse_host="127.0.0.1",ws_reverse_port=6200,ws_reverse_token=s["engine_token"])
    if not settings.exists():safe_write(settings,s)
    updated=[new if x is qq[0] else x for x in platforms] if qq else platforms+[new]
    if updated!=platforms:
        backup=path.with_name("cmd_config.json.bak-before-private-reply")
        if not backup.exists():shutil.copy2(path,backup)
        cfg=dict(cfg,platform=updated);safe_write(path,cfg)
    return 0
