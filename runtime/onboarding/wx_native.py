"""Opt3: explicitly selected personal WeChat (official AstrBot ClawBot adapter).
No unknown protocol binary, remote QR image service, account password, or raw
WeChat identity in licensing requests. QR session lives in UI memory only.
"""
import hashlib, io, json, re, subprocess, os, base64
from pathlib import Path
from urllib.parse import urlsplit
from wizard import WizardError
BOT_ID="botpilot_wechat_personal"
BASE="https://ilinkai.weixin.qq.com"
MARK="bp_wx_owned_v1"
ROOT=Path(__file__).resolve().parents[2]
HASH=re.compile(r"^[0-9a-f]{64}$")
EP="/bot-types/weixin_oc/registration"
CFG={"id":BOT_ID,"type":"weixin_oc","enable":True,"weixin_oc_base_url":BASE,
     "weixin_oc_bot_type":"3","weixin_oc_qr_poll_interval":2,
     "weixin_oc_long_poll_timeout_ms":15000,"weixin_oc_api_timeout_ms":20000}

def err(code,message):
    raise WizardError("E_WX_"+code,message)

def valid_base(url):
    try:
        p=urlsplit(url)
        return p.scheme=="https" and bool(p.hostname) and (p.hostname=="weixin.qq.com" or p.hostname.endswith(".weixin.qq.com")) and not (p.username or p.password or p.query or p.fragment) and p.port in (None,443) and p.path in ("","/")
    except (ValueError,TypeError):return False

def clean_text(v,maxlen):
    return isinstance(v,str) and 0<len(v)<=maxlen and all(32<ord(c)<127 for c in v)

def digest_user(v):
    return hashlib.sha256(("BotPilot:WeChat:ClawBot:"+v).encode()).hexdigest()

def digest_token(v):
    return hashlib.sha256(v.encode()).hexdigest()

def authorize(op,digest):
    if op not in ("bind","check") or not HASH.fullmatch(digest or ""):err("BIND_INPUT","微信账号摘要无效。")
    exe=ROOT/"微信授权辅助.exe"
    if not exe.is_file():err("HELPER","微信授权辅助组件未完整解压。")
    try:
        p=subprocess.run([str(exe),op],input=json.dumps({"robot_hash":digest}).encode(),stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=25,creationflags=getattr(subprocess,"CREATE_NO_WINDOW",0))
        result=json.loads(p.stdout) if len(p.stdout)<16384 else {}
    except Exception:err("SERVER","微信独立授权校验失败，请检查网络。")
    if result.get("ok") is True and result.get("bound") is True and result.get("channel")=="wechat":return True
    codes={"CHANNEL_REFRESH_REQUIRED":"请到首页刷新授权，再重新扫码。",
           "WECHAT_BOUND":"已绑定另一微信，请联系售后独立解绑（QQ 不变）。",
           "WECHAT_NOT_BOUND":"微信账号未绑定，请重新扫码。",
           "LICENSE_REQUIRED":"请先联网刷新软件授权。",
           "CHANNEL_UNAVAILABLE":"此授权服务尚未支持独立微信绑定。"}
    code=result.get("error_code")
    err("BIND",codes.get(code,"微信独立授权没有通过，请稍后重试。"))

def owned(api):
    """Never take over existing manual/third-party WeChat bots or the QQ bot."""
    bots=api.req("GET","/bots")["bots"]
    if not isinstance(bots,list):err("SCHEMA","无法确认本机平台列表。")
    wx=[b for b in bots if isinstance(b,dict) and b.get("type")=="weixin_oc"]
    other=[b for b in wx if b.get("id")!=BOT_ID or b.get(MARK) is not True]
    if other:err("EXISTING","发现其他个人微信配置；为避免覆盖，请在原后台管理，不自动接管。")
    matches=[b for b in bots if isinstance(b,dict) and b.get("id")==BOT_ID]
    if len(matches)>1 or (matches and (matches[0].get("type")!="weixin_oc" or matches[0].get(MARK) is not True)):err("CONFLICT","微信平台 ID 被占用，不修改现有配置。")
    return matches[0] if matches else None

def png_for(value):
    if not isinstance(value,str) or not 0<len(value)<=100000:err("QR_FORMAT","微信返回的二维码格式异常。")
    try:
        if value.startswith("data:image/png;base64,"):
            from PIL import Image
            data=base64.b64decode(value.split(",",1)[1],validate=True)
            img=Image.open(io.BytesIO(data))
            if img.format!="PNG" or max(img.size)>1024 or min(img.size)<64:raise ValueError()
            img.load()
        else:
            # Upstream renders the URL as a QR; it is never fetched or sent to another service.
            p=urlsplit(value)
            official_https=p.scheme=="https" and bool(p.hostname) and (p.hostname=="weixin.qq.com" or p.hostname.endswith(".weixin.qq.com") or p.hostname=="wechat.com" or p.hostname.endswith(".wechat.com")) and p.port in (None,443)
            official_deep_link=p.scheme=="weixin" and bool(p.netloc) and p.port is None
            if not (official_https or official_deep_link) or p.username or p.password or len(value)>2048:raise ValueError()
            import qrcode
            img=qrcode.make(value,box_size=7,border=4).convert("RGB")
        out=io.BytesIO();img.save(out,format="PNG")
        if out.tell()>200000:raise ValueError()
        return base64.b64encode(out.getvalue()).decode("ascii")
    except Exception:err("QR_FORMAT","二维码格式不兼容，未生成假码；请稍后重新申请。")

def status(api):
    old=owned(api)
    if not old:return {"ok":True,"wx_state":"unbound","message":"未绑定微信。请点击真实扫码绑定。"}
    if not old.get("enable"):return {"ok":True,"wx_state":"paused","message":"微信收发已暂停，原授权保留；可重新扫码。"}
    if not old.get("weixin_oc_token"):return {"ok":True,"wx_state":"expired","message":"微信登录态已失效，请重新扫码。"}
    rows=api.req("GET","/bots/stats").get("platforms",[])
    stat=next((r for r in rows if isinstance(r,dict) and r.get("id")==BOT_ID),{})
    wx=stat.get("bp_wx") or {}
    if wx.get("authorized") is False and wx.get("checked") is True:
        return {"ok":True,"wx_state":"license","message":"微信单独授权未通过，已暂停收发；请刷新授权。"}
    active=wx.get("connected") is True
    reply=wx.get("reply") is True
    if active:return {"ok":True,"wx_state":"connected","wx_reply":reply,"message":"微信接口最近一次长轮询成功；"+("已经收到发送成功回执。" if reply else "请本人在微信发测试消息验证回复。")}
    return {"ok":True,"wx_state":"configured","wx_reply":False,"message":"已保存独立微信配置，正在等待接口真实连接；若失败请重新扫码。"}

def dispatch(api,q,config):
    op=q["op"]
    if op=="wechat-status":return status(api)
    old=owned(api)
    if op=="wechat-disable":
        if q.get("confirm") is not True:err("CONFIRM","请确认暂停微信收发。")
        if old and old.get("enable"):
            api.req("PATCH","/bots/"+BOT_ID+"/enabled",{"enabled":False})
        return status(api)
    if q.get("confirm") is not True:err("CONFIRM","请先确认使用本人微信小号及官方备选路线。")
    if op=="wechat-start":
        # Only begin when installed engine and selected model/persona are ready.
        from wechat_prepare import check
        checked=check(api,config)
        if not checked.get("wx_plan_ready"):err("PROFILE","请先在④⑤完成模型和人设配置。")
        if not checked.get("wx_backup_present"):err("ADAPTER","未核验 AstrBot 4.30.3 原生微信组件。")
        try:r=api.req("POST",EP,{"action":"start","platform_config":CFG})
        except Exception:err("QR_NETWORK","未能从微信官方接口取得二维码。请检查本机网络和微信服务状态，不关闭系统防护。")
        code=r.get("registration_code")
        if r.get("status")!="pending" or not clean_text(code,2048):err("QR","微信未返回有效扫码会话，请检查网络。")
        return {"ok":True,"wx_state":"pending","wx_registration":code,"wx_qr_png":png_for(r.get("qrcode_img_content")),"message":"请用本人微信扫描并在手机上确认。二维码只在本窗口显示。"}
    if op!="wechat-poll":err("ACTION","微信操作无效。")
    code=q.get("registration")
    if not clean_text(code,2048):err("SESSION","二维码会话无效，请重新获取。")
    try:r=api.req("POST",EP,{"action":"poll","platform_config":CFG,"registration_code":code})
    except Exception:err("QR_POLL","扫码状态查询失败，请刷新状态或重新获取二维码。")
    state=r.get("status")
    if state=="pending":
        qr=r.get("qr_status")
        if qr not in ("wait","scaned","scanned","pending",None):
            return {"ok":True,"wx_state":"challenge","message":"手机微信可能要求额外验证；请按官方提示操作。此固定版本不能代办验证，请重新扫码或更新适配器。"}
        return {"ok":True,"wx_state":"pending","message":"已扫码，请在手机上确认。" if qr in ("scaned","scanned") else "等待手机扫码和确认。"}
    if state in ("expired","denied"):return {"ok":True,"wx_state":state,"message":"二维码已过期或手机取消，请重新获取。"}
    if state!="created":err("QR_STATE","微信未确认登录，请重新扫码。")
    user,token,account,base=(r.get(k) for k in ("weixin_oc_user_id","weixin_oc_token","weixin_oc_account_id","weixin_oc_base_url"))
    if not all((clean_text(user,512),clean_text(token,4096),clean_text(account,512),valid_base(base))):err("IDENTITY","微信没有返回完整可验证账号信息，未保存登录。")
    digest=digest_user(user)
    authorize("bind",digest)
    # Re-read under the local GUI's single-operation gate before any write.
    latest=owned(api)
    if bool(latest)!=bool(old) or (latest and (latest.get("bp_wx_identity"),latest.get("bp_wx_token_fingerprint"))!=(old.get("bp_wx_identity"),old.get("bp_wx_token_fingerprint"))):
        err("CONFLICT","本机微信配置同时发生变化，未覆盖。")
    cfg=dict(CFG,weixin_oc_base_url=base.rstrip("/"),weixin_oc_token=token,weixin_oc_account_id=account,
       weixin_oc_long_poll_timeout_ms=35000,weixin_oc_api_timeout_ms=120000,
       weixin_oc_sync_buf="",weixin_oc_context_tokens={},
       bp_wx_owned_v1=True,bp_wx_identity=digest,bp_wx_token_fingerprint=digest_token(token))
    try:
        if latest:api.req("PUT","/bots/"+BOT_ID,{"config":cfg})
        else:api.req("POST","/bots",{"config":cfg})
        read=owned(api)
        if not read or read.get("bp_wx_identity")!=digest or read.get("weixin_oc_account_id")!=account or read.get("bp_wx_token_fingerprint")!=digest_token(token):err("READBACK","独立绑定已确认，但本机配置读回不一致；请检查后重试。")
    except Exception:err("CONFIG","微信服务端绑定已确认，但本机配置写入未全部确认。请检查状态，不会覆盖 QQ。")
    return {"ok":True,"wx_state":"bound","message":"微信扫码已确认且独立授权绑定通过；已保存个人微信平台。正在等待真实消息连接。"}
