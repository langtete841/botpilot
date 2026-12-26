"""Run only owned local AstrBot setup actions. Credentials/keys via stdin, never argv/output."""
import json,sys,subprocess,time,urllib.request,urllib.error
from bp_license import entitlement
from pathlib import Path
from live_auth import SAFE_OWNERS, running_owner
ORIGIN="http://127.0.0.1:6185"
class NoRedirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*a,**k):return None
opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
def output(ok,code,message,**extra):
 print(json.dumps(dict(ok=ok,code=code,message=message,**extra),ensure_ascii=True))
def owner_error(status):
 messages={
 "owner_foreign":"6185 被其他服务占用；请正常关闭旧后台，再点①启动，不需要重置密码。",
 "owner_dead":"本软件后台已退出；请点①启动。",
 "owner_time":"后台启动记录不符；请正常关闭旧后台后点①。",
 "owner_unknown":"后台监听归属未确认，未发送密码或 Key。退出旧后台后点①，仍失败请导出诊断。"}
 return output(False,"E_LOCAL_OWNER",messages.get(status,messages["owner_unknown"]))
def request(path,body=None,token=None):
 headers={"Content-Type":"application/json"}
 if token:headers["Authorization"]="Bearer "+token
 req=urllib.request.Request(ORIGIN+path,data=json.dumps(body,ensure_ascii=False).encode("utf8") if body is not None else None,headers=headers)
 with opener.open(req,timeout=15) as r:return json.loads(r.read(2<<20))
def main():
 try:
  license=entitlement()
  if not license:return output(False,"E_LICENSE_REQUIRED","请先激活软件。")
  payload=json.loads(sys.stdin.buffer.read(131073).decode("utf-8-sig"))
  username,password=payload.get("username"),payload.get("password")
  if not isinstance(username,str) or not isinstance(password,str):return output(False,"E_LOCAL_AUTH","没有与本机磁盘配置相符的凭据，请查看②或完成原生安全设置。")
  action=payload.get("action"); data=payload.get("request")
  if not isinstance(data,dict):return output(False,"E_ACTION","操作数据格式错误。")
  root=Path(__file__).resolve().parent
  # Disk credential supplied via stdin is sufficient; do not rely on the
  # previous live auth result. Prove the actual local recipient immediately.
  owner,identity=running_owner(root)
  if owner not in SAFE_OWNERS:return owner_error(owner)
  if action=="wizard":
   for attempt in range(2):
    try:
     r=request("/api/v1/auth/login",dict(username=username,password=password));break
    except urllib.error.HTTPError as e:
     if e.code==401:return output(False,"E_LOCAL_AUTH","后台拒绝当前已保存账密或需要双重验证，请用②显示的账密在本机后台核对；不要反复重置。")
     if e.code==429:
      if attempt:return output(False,"E_LOCAL_RATE","后台原生登录限流，请稍等几秒再点保存；未调用外部模型、无需重置。")
      time.sleep(2)
      owner,now=running_owner(root)
      if owner not in SAFE_OWNERS or now!=identity:return owner_error(owner if owner not in SAFE_OWNERS else "owner_unknown")
      continue
     raise
   owner,now=running_owner(root)
   if owner not in SAFE_OWNERS or now!=identity:return owner_error(owner if owner not in SAFE_OWNERS else "owner_unknown")
   d=r.get("data") or {}; token=d.get("token")
   if r.get("status")!="ok" or not token or d.get("change_pwd_hint") or d.get("password_upgrade_required"):return output(False,"E_LOCAL_SETUP","后台未完成原生安全设置，先登录后台。")
   ver=request("/api/stat/version",token=token)
   if ver.get("status")!="ok" or str((ver.get("data") or {}).get("version","")).lstrip("v")!="4.30.3":return output(False,"E_LOCAL_VERSION","本机后台版本无法验证。")
   if data.get("op") in ("wechat-start","wechat-poll","wechat-status","wechat-disable"):
    try:
     marker=json.loads((root/"wx-guard-ready.json").read_text(encoding="utf-8-sig"))
     import psutil
     actual=marker.get("pid")
     if marker.get("ok") is not True or type(actual) is not int:raise ValueError()
     if actual!=identity[0]:
      proc=psutil.Process(actual)
      if not any(x.pid==identity[0] for x in proc.parents()) or proc.create_time()<identity[1]-2:raise ValueError()
    except Exception:return output(False,"E_WX_ENGINE","微信安全组件尚未加载。请关闭旧后台并重新启动；若仍失败请联系售后，QQ 不受影响。")
   owner,now=running_owner(root)
   if owner not in SAFE_OWNERS or now!=identity:return owner_error(owner if owner not in SAFE_OWNERS else "owner_unknown")
   data=dict(data,token=token,owner_identity=list(identity))
   script=root/"onboarding"/"wizard.py"
   args=[sys.executable,str(script)]
  elif action=="media":
   if license["tier"] not in ("pro","server"):return output(False,"E_PRO_REQUIRED","此功能需要升级版授权。")
   script=root/"media-onboarding"/"media_onboarding.py"
   op=data.pop("action",None)
   if op not in ("install","repair","uninstall","status","configure","test-sticker","test-voice","test-image"):return output(False,"E_ACTION","未知媒体操作。")
   args=[sys.executable,str(script),"--action",op,"--data-dir",str(root/"astrbot-data")]
   data=dict(data,username=username,password=password,owner_required=True,owner_identity=list(identity))
  else:return output(False,"E_ACTION","未知操作。")
  if not script.is_file():return output(False,"E_MODULE","对应组件未安装。")
  p=subprocess.run(args,input=json.dumps(data,ensure_ascii=False).encode("utf8"),stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=100,cwd=root)
  # Only known module JSON result; never print raw stderr or error text.
  try:r=json.loads(p.stdout.decode("utf8"))
  except Exception:return output(False,"E_MODULE_RESPONSE","设置组件未返回可识别结果。")
  # Do not echo unrestricted data because provider errors can contain URLs or keys.
  allowed={"ok","code","message","provider","model","template","model_verified","config_applied","configured","persona_configured","provider_configured","model_configured","media","status","installed","enabled","sticker","voice","image","preview","warnings","state","media_type","media_b64","preview_only","disabled_confirmed","model_configured","persona_configured","config"}
  if action=="wizard" and data.get("op")=="wechat-preflight":
   wx_fields={"wx_profile_ready","wx_model_assigned","wx_model_enabled","wx_provider_enabled","wx_persona_ready","wx_backup_present","wx_backup_registered","wx_personal_existing","wx_native_qq_preserved","wx_native_schema","wx_plan_ready","wx_route_approved","wx_binding_ready","wx_qr_ready","wx_login","wx_connected","wx_reply"}
   r={k:v for k,v in r.items() if k in {"ok","code","message"} or (k in wx_fields and type(v) is bool)}
  elif action=="wizard" and data.get("op") in ("wechat-start","wechat-poll","wechat-status","wechat-disable"):
   # QR image and transient registration code are only returned to the owned GUI via stdout pipe.
   r={k:v for k,v in r.items() if k in {"ok","code","message","wx_state","wx_reply"} or (k=="wx_registration" and isinstance(v,str) and len(v)<=2048) or (k=="wx_qr_png" and isinstance(v,str) and len(v)<=270000)}
  else:r={k:v for k,v in r.items() if k in allowed}
  # defense in depth: don't propagate exact secrets even if module returns error strings.
  secrets=[password,payload.get("request",{}).get("api_key"),locals().get("token")]
  media_cfg=payload.get("request",{}).get("config",{})
  if isinstance(media_cfg,dict):secrets.extend([media_cfg.get("azure_tts_key"),media_cfg.get("image_key")])
  def scrub(x):
   if isinstance(x,str):
    for secret in secrets:
     if isinstance(secret,str) and secret:x=x.replace(secret,"[已隐藏]")
    return x
   if isinstance(x,list):return [scrub(i) for i in x]
   if isinstance(x,dict):return {k:scrub(v) for k,v in x.items()}
   return x
  print(json.dumps(scrub(r),ensure_ascii=True))
 except Exception:output(False,"E_LOCAL_ACTION","操作未完成，请检查后台是否仍在运行，或导出脱敏诊断。")
if __name__=="__main__":main()
