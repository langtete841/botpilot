"""AstrBot 4.30.3 native password operations. Secret via stdin only.
0=verified and ready, 10=verified with setup flag, 11=mismatch.
Never emits passwords, hashes, tokens or arbitrary exception text.
"""
import contextlib,io,json,sys,shutil,tempfile,os
from pathlib import Path
def main():
 try:
  # Silence any upstream import messages, including unknown exception text.
  with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
   import astrbot
   if astrbot.__version__ != "4.30.3": return 3
   action=sys.argv[1] if len(sys.argv)>1 else "set"
   if action=="prepare-dist": return prepare_dist()
   if action not in ("set","verify","prepare-qq","prepare-qq-personal","set-custom","verify-custom"):return 2
   from astrbot.cli.commands.cmd_conf import _load_config,_validate_dashboard_password,_set_dashboard_password
   from astrbot.core.utils.auth_password import verify_dashboard_password
   from astrbot.cli.commands.cmd_conf import get_astrbot_root
   root=Path.cwd().resolve()
   if Path(get_astrbot_root()).resolve()!=root:return 4
   cfg_path=root/"data"/"cmd_config.json"
   if not (root/".astrbot").is_file() or not cfg_path.is_file() or cfg_path.is_symlink():return 4
   if action=="prepare-qq-personal":
    from qq_reply_config import prepare
    return prepare(_load_config(),cfg_path,root/"qq-reply-settings.json")
   if action=="prepare-qq":
    cfg=_load_config()
    platforms=cfg.get("platform",[])
    if not isinstance(platforms,list):return 12
    if any(isinstance(x,dict) and x.get("type")=="aiocqhttp" for x in platforms):return 0
    cfg["platform"]=platforms+[{"id":"qq","type":"aiocqhttp","enable":True,"ws_reverse_host":"127.0.0.1","ws_reverse_port":6199,"ws_reverse_token":""}]
    # Local backup only; atomic native config replacement serialized by start.ps1 mutex.
    backup=cfg_path.with_name("cmd_config.json.bak-before-qq")
    if not backup.exists():shutil.copy2(cfg_path,backup)
    save_atomic(cfg_path,cfg)
    return 0
   raw=sys.stdin.readline().rstrip("\r\n")
   custom_username=None
   if action in ("set-custom","verify-custom"):
    from astrbot.cli.commands.cmd_conf import _validate_dashboard_username
    import re
    pair=json.loads(raw);raw=pair.get("password");custom_username=pair.get("username")
    if not isinstance(raw,str) or not isinstance(custom_username,str) or not (1<=len(custom_username)<=32) or custom_username!=custom_username.strip() or re.search(r"[\x00-\x1f\x7f]",custom_username+raw) or not (12<=len(raw)<=128):return 5
    _validate_dashboard_username(custom_username);_validate_dashboard_password(raw)
   if len(raw)<12:return 5
   cfg=_load_config()
   if action in ("set","set-custom"):
    if custom_username is not None:cfg["dashboard"]["username"]=custom_username
    raw=_validate_dashboard_password(raw)
    _set_dashboard_password(cfg,raw)
    # Same native serialization/encoding as _save_config, but crash-safe.
    save_atomic(cfg_path,cfg)
   dashboard=_load_config()["dashboard"]
   # Never fall back to MD5 if a PBKDF2 value exists.
   if custom_username is not None and dashboard.get("username")!=custom_username:return 11
   stored=dashboard.get("pbkdf2_password") or dashboard.get("password")
   if not verify_dashboard_password(stored,raw):return 11
   return 10 if dashboard.get("password_change_required") else 0
 except Exception:
  return 8

def save_atomic(cfg_path,cfg):
 fd,tmp=tempfile.mkstemp(prefix=".botpilot-config-",dir=cfg_path.parent)
 try:
  with os.fdopen(fd,"w",encoding="utf-8-sig") as f:
   json.dump(cfg,f,ensure_ascii=False,indent=2);f.flush();os.fsync(f.fileno())
  os.replace(tmp,cfg_path)
 finally:
  if os.path.exists(tmp):os.unlink(tmp)

def prepare_dist():
 # Exact version checked by caller. Never mutate a shared bundled installation or an existing custom dist.
 try:
  with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
   from astrbot.core.dashboard_assets import _get_bundled_dist_path,_is_dist_compatible,resolve_dashboard_dist
   root=Path.cwd().resolve()
   if not (root/".astrbot").is_file():return 4
   target=root/"data"/"dist"
   if target.is_symlink() or target.parent.is_symlink():return 9
   if not target.exists():
    bundled=_get_bundled_dist_path().resolve()
    if not _is_dist_compatible(bundled,"4.30.3"):return 10
    tmp=Path(tempfile.mkdtemp(prefix=".botpilot-dist-",dir=target.parent))
    try:
     staged=tmp/"dist";shutil.copytree(bundled,staged)
     if not _is_dist_compatible(staged,"4.30.3"):return 10
     if target.exists():return 9
     staged.rename(target)
    finally:shutil.rmtree(tmp,ignore_errors=True)
   if not _is_dist_compatible(target,"4.30.3"):return 9
   chosen=resolve_dashboard_dist()
   return 0 if chosen and chosen.resolve()==target.resolve() else 9
 except Exception:return 8
if __name__=="__main__":sys.exit(main())

