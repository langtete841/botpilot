"""Read-only setup readiness for personal WeChat; never logs into or contacts WeChat.

Only the authenticated, owned local AstrBot dashboard is queried. The reviewed
third-party route has not cleared asset/licence/dual-binding checks. A local
configuration plan is derived without sending private config outside this process.
"""
import re
import importlib.metadata
from urllib.parse import quote

ID=re.compile(r"^[A-Za-z0-9_./:-]{1,120}$")
def path_id(s):
    return quote(s,safe="") if isinstance(s,str) and ID.fullmatch(s) else None

def check(api,config):
    out=dict(ok=True,code="I_WX_PREFLIGHT",message="微信环境检查已完成；扫码须由使用者主动选择。",wx_profile_ready=False,
             wx_model_assigned=False,wx_model_enabled=False,wx_provider_enabled=False,wx_persona_ready=False,
             wx_backup_present=False,wx_backup_registered=False,wx_personal_existing=False,wx_native_qq_preserved=False,wx_native_schema=False,
             wx_plan_ready=False,wx_route_approved=False,wx_binding_ready=False,wx_qr_ready=False,wx_login=False,
             wx_connected=False,wx_reply=False)
    try:
        model=config["agent"]["config"]["model"]
        persona=config["agent"]["config"]["persona"]
        out["wx_profile_ready"]=config["agent"]["runtime"]=="astrbot" and isinstance(model,dict) and isinstance(persona,dict)
        mid=path_id(model.get("provider_id"))
        if mid:
            out["wx_model_assigned"]=True
            try:
                p=api.req("GET","/providers/"+mid)["provider"]
                out["wx_model_enabled"]=p.get("enable") is True and p.get("provider_type")=="chat_completion" and bool(p.get("model"))
                sid=path_id(p.get("provider_source_id"))
                if sid:
                    try:
                        src=api.req("GET","/provider-sources/"+sid)["provider_source"]
                        # Do not read/display/export key values; existence of URL and enabled state is enough for readiness.
                        out["wx_provider_enabled"]=src.get("enable") is True and bool(src.get("api_base"))
                    except Exception:pass
            except Exception:pass
        pid=path_id(persona.get("persona_id"))
        if pid:
            try:
                detail=api.req("GET","/personas/"+pid)
                out["wx_persona_ready"]=bool(detail.get("system_prompt"))
            except Exception:pass
    except (TypeError,KeyError,ValueError):pass
    try:
        types=api.req("GET","/bot-types")["bot_types"]
        if isinstance(types,list):
            out["wx_native_schema"]=True
            out["wx_backup_registered"]=any(isinstance(x,dict) and x.get("type")=="weixin_oc" for x in types)
    except Exception:pass
    try:
        dist=importlib.metadata.distribution("astrbot")
        rel="astrbot/core/platform/sources/weixin_oc/weixin_oc_adapter.py"
        out["wx_backup_present"]=dist.version=="4.30.3" and any(str(f).replace("\\","/")==rel for f in (dist.files or [])) and dist.locate_file(rel).is_file()
    except Exception:pass
    # Fetch only type-filtered lists; never return name, id, token or existing configuration.
    try:
        qq=api.req("GET","/bots?type=aiocqhttp")["bots"]
        out["wx_native_qq_preserved"]=any(isinstance(x,dict) and x.get("type")=="aiocqhttp" and x.get("enable") is True for x in qq)
    except Exception:pass
    try:
        wx=api.req("GET","/bots?type=weixin_oc")["bots"]
        out["wx_personal_existing"]=any(isinstance(x,dict) and x.get("type")=="weixin_oc" for x in wx)
    except Exception:pass
    out["wx_plan_ready"]=all(out[k] for k in ("wx_profile_ready","wx_model_assigned","wx_model_enabled","wx_provider_enabled","wx_persona_ready","wx_native_schema"))
    # Crucial: these gates are intentionally false regardless of local config or official adapter presence.
    # Local inspection never certifies remote binding capabilities.
    if not out["wx_plan_ready"]:
        gaps=[label for k,label in (("wx_profile_ready","后台配置"),("wx_model_assigned","④模型选择"),("wx_model_enabled","④模型启用"),("wx_provider_enabled","④服务商"),("wx_persona_ready","⑤人设"),("wx_native_schema","平台接口")) if not out[k]]
        out["message"]="尚未确认："+ "、".join(gaps)+"。请检查对应设置后重试。请先完成设置再主动扫码。"
    elif out["wx_personal_existing"]:
        out["message"]="已有个人微信平台配置，未核验登录且不会接管或覆盖。模型、人设配置已读回；扫码、授权和回复需要单独确认。"
    else:
        out["message"]="默认模型、启用来源与人设已读回，可复用，不需要重填。尚未调用真实服务商或接入微信；扫码、授权和回复需要单独确认。"
    return out
