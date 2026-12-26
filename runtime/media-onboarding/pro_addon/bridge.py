"""Verified upload and transactional configuration of a single bundled AstrBot plugin."""
import base64, copy, hashlib, json, uuid, urllib.request, urllib.error
from pathlib import Path
from engine_api import LocalAPI, BridgeError
from .artifact_pin import ARCHIVE,SHA256
from .plugin.media_core import DEFAULTS,MediaError,validate_config,normalize_sticker_b64,azure_voice_key_valid,image_session_key_valid
PLUGIN='botpilot_pro_media'
VERSION='0.4.3'
PRIOR_VERSION='0.4.1'
BASE=Path(__file__).resolve().parent
PATH='/plugins/'+PLUGIN
KEY_PATH='/plugins/extensions/'+PLUGIN+'/azure-key'
IMAGE_KEY_PATH='/plugins/extensions/'+PLUGIN+'/image-key'

def _api(engine_key):
    return engine_key if hasattr(engine_key,'req') else LocalAPI(engine_key)

def _find(api):
    rows=api.req('GET','/plugins')
    if not isinstance(rows,list):raise BridgeError('插件列表格式不兼容。')
    rows=[p for p in rows if isinstance(p,dict) and p.get('name')==PLUGIN]
    if len(rows)>1:raise BridgeError('发现重名插件；请在官方后台检查。')
    return rows[0] if rows else None

def _status(api):
    p=_find(api)
    if p is None:return {'ok':True,'installed':False,'enabled':False,'failed':False,'version':'','config':{},'image_key_set':False,'sticker_imported':False,'sticker_bytes':0,'voice_key_set':False,'voice_session_available':False,'message':'尚未安装 机器人部署 Pro 原创媒体插件。'}
    failed=bool(p.get('failed'))
    version=p.get('version','')
    expected=version==VERSION and p.get('author')=='BotPilot'
    active=p.get('activated') is True and not failed
    if failed or not expected:
        return {'ok':False,'installed':True,'enabled':active,'failed':True,'version':version,'config':{},'image_key_set':False,'sticker_imported':False,'sticker_bytes':0,'voice_key_set':False,'voice_session_available':False,'message':'插件未加载或版本/来源不匹配，请核对或补装。'}
    cfg=api.req('GET',PATH+'/config').get('config')
    if not isinstance(cfg,dict):raise BridgeError('无法读取插件实际配置。')
    public={k:cfg.get(k,d) for k,d in DEFAULTS.items() if k not in ('image_key','sticker_png_b64','sticker_rights_confirmed')}
    size=0
    try:
        raw=cfg.get('sticker_png_b64','')
        if raw and cfg.get('sticker_rights_confirmed') is True:
            size=len(base64.b64decode(normalize_sticker_b64(raw),validate=True))
    except (ValueError,MediaError):pass
    voice_key_set=False;voice_session_available=False;image_key_set=False;image_session_available=False
    if active:
        try:
            key_status=api.req('GET',KEY_PATH)
            voice_key_set=key_status.get('voice_key_set') is True
            voice_session_available=True
        except (BridgeError,AttributeError):pass
        try:
            key_status=api.req('GET',IMAGE_KEY_PATH)
            image_key_set=key_status.get('image_key_set') is True
            image_session_available=True
        except (BridgeError,AttributeError):pass
    return {'ok':True,'installed':True,'enabled':active,'failed':False,'version':version,'config':public,'image_key_set':image_key_set,'image_session_available':image_session_available,'sticker_imported':size>0,'sticker_bytes':size,'voice_key_set':voice_key_set,'voice_session_available':voice_session_available,'message':'已读回插件真实安装/配置状态；媒体发送及供应商余额仍须真实账号验收。'}

def status(engine_key):
    """Return only state and non-secret config; never return raw upstream body/Key."""
    return _status(_api(engine_key))

def _upload(api,data):
    boundary='BotPilotBoundary'+uuid.uuid4().hex
    head=(f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="{ARCHIVE}"\r\nContent-Type: application/zip\r\n\r\n').encode('ascii')
    payload=head+data+f'\r\n--{boundary}--\r\n'.encode('ascii')
    req=urllib.request.Request(api.origin+'/api/v1/plugins/install/upload',data=payload,method='POST',headers={'Authorization':'Bearer '+api.key,'Content-Type':'multipart/form-data; boundary='+boundary,'Accept':'application/json'})
    try:
        with api.opener.open(req,timeout=75) as res:b=res.read(2*1024*1024+1)
        if len(b)>2*1024*1024 or json.loads(b).get('status')!='ok':raise BridgeError('安装未获后台确认；检查插件列表。')
    except urllib.error.HTTPError as e:raise BridgeError(f'插件上传 HTTP {e.code}；检查权限或版本。') from None
    except (OSError,TypeError,ValueError,AttributeError):raise BridgeError('插件上传未确认；请刷新后台，不自动重复安装。') from None

def install(engine_key,repair=False,upload=_upload):
    """Call only after explicit approval; repair reinstalls same-name matching plugin only."""
    api=_api(engine_key); existing=_find(api);old=None;upgrading=False
    if existing is not None:
        if existing.get('author')!='BotPilot' or existing.get('version') not in (VERSION,PRIOR_VERSION,'0.4.2'):
            raise BridgeError('发现名称冲突或未知版本，已停止覆盖。请在后台核对。')
        upgrading=existing.get('version')!=VERSION
        if not upgrading and not repair and not existing.get('failed'):return _status(api)
        if not existing.get('failed'):
            old=api.req('GET',PATH+'/config').get('config')
            if not isinstance(old,dict):raise BridgeError('未能读取旧插件配置，停止覆盖。')
            old={**old,'image_key':''}
            if upgrading:
                # Do not continue an rc3 Windows voice setting as an allegedly licensed paid resource.
                old={**old,'image_key':''}
        elif upgrading:
            raise BridgeError('旧版插件已异常、未能确认配置安全；请先修复旧版或备份。')
    try:
        artifact=BASE/ARCHIVE
        if artifact.stat().st_size>512000:raise ValueError()
        data=artifact.read_bytes()
        if not hashlib.sha256(data).hexdigest()==SHA256:raise ValueError()
    except (OSError,ValueError):raise BridgeError('本机 Pro 插件包校验失败，未执行安装；重新下载完整 Pro 包。') from None
    upload(api,data)
    s=_status(api)
    if not s['installed'] or s['failed'] or not s['ok']:raise BridgeError('后台未读回正确插件版本；请检查引擎插件错误状态。')
    # Confirm existing schema values survived upgrade or reinstall; restore if needed.
    if old is not None:
        actual=api.req('GET',PATH+'/config').get('config')
        if not isinstance(actual,dict):raise BridgeError('插件已替换，未确认旧配置；请查看官方后台。')
        if any(actual.get(k)!=v for k,v in old.items() if k in DEFAULTS):
            restored=validate_config({k:v for k,v in old.items() if k!='sticker_png_b64'},old=old)
            api.req('PUT',PATH+'/config',{'config':restored},timeout=45)
            check=api.req('GET',PATH+'/config').get('config')
            if not isinstance(check,dict) or any(check.get(k)!=v for k,v in old.items() if k in DEFAULTS):raise BridgeError('旧配置恢复未确认，请检查官方后台。')
        if s['enabled']!=(existing.get('activated') is True):
            api.req('PATCH',PATH+'/enabled',{'enabled':existing.get('activated') is True},timeout=45)
        s=_status(api)
    # Effects default disabled; migration disables old unlicensed voice until user opts in.
    return s

def configure(engine_key,config,enabled=None):
    """Validate then actual PUT/hot-reload and GET readback; restore previous config on failure."""
    api=_api(engine_key);start=_status(api)
    if not start['installed'] or start['failed']:raise BridgeError('先安装并确认正确插件版本。')
    if enabled is not None and type(enabled)!=bool:raise BridgeError('插件开关格式错误。')
    oldraw=api.req('GET',PATH+'/config').get('config')
    if not isinstance(oldraw,dict):raise BridgeError('未取得旧配置，不写入。')
    old=copy.deepcopy(oldraw);old['image_key']='' # never restore plaintext from old config
    if not isinstance(config,dict):raise BridgeError('配置格式不正确。')
    cfg=copy.deepcopy(config)
    transient=cfg.pop('azure_tts_key',None)
    image_transient=cfg.pop('image_key',None)
    if image_transient not in (None,'') and (not image_session_key_valid(image_transient) or enabled is False):raise BridgeError('百炼会话 Key 格式错误或插件被停用。')
    if transient is not None and transient!='' and not azure_voice_key_valid(transient):raise BridgeError('Azure Key 格式错误。')
    try:new=validate_config(cfg,old)
    except MediaError as e:raise BridgeError(str(e)) from None
    if transient not in (None,'') and (enabled is False or new['voice_provider']!='azure_paid' or not new['azure_tts_paid_confirmed']):
        raise BridgeError('请先确认 Azure 付费层、数据授权及费用，再保存在本次进程内。')
    # Only our schema keys may be changed, preserve any extra fields for rollback.
    desired={**old,**new}
    try:
        changed=desired!=oldraw
        if changed:api.req('PUT',PATH+'/config',{'config':desired},timeout=45)
        if enabled is not None and enabled!=start['enabled']:api.req('PATCH',PATH+'/enabled',{'enabled':enabled},timeout=45)
        actual=api.req('GET',PATH+'/config').get('config')
        if not isinstance(actual,dict) or any(actual.get(k)!=new[k] for k in DEFAULTS):raise BridgeError('配置读回不一致。')
        if transient is not None:
            if transient=='' and not (enabled is True or (start['enabled'] and enabled is not False)):
                pass # disabled plugin retains no session
            else:
                key_result=api.req('POST',KEY_PATH,{'key':transient})
                if key_result.get('voice_key_set')!=(transient!=''):raise BridgeError('Azure 会话未确认。')
        if image_transient is not None:
            if image_transient=='' and not (enabled is True or (start['enabled'] and enabled is not False)):pass
            else:
                key_result=api.req('POST',IMAGE_KEY_PATH,{'key':image_transient})
                if key_result.get('image_key_set')!=(image_transient!=''):raise BridgeError('百炼会话未确认。')
        final=_status(api)
        if not final['ok'] or final['failed'] or (enabled is not None and final['enabled']!=enabled):raise BridgeError('插件状态未确认。')
        if new['voice'] and new['voice_provider']=='azure_paid' and not final['voice_key_set']:
            final['message']+=' Azure 会话 Key 未设置（热重载或重启会清除），当前将保持文字。'
        if new['image'] and not final['image_key_set']:
            final['message']+=' 百炼会话 Key 未设置（重启或热重载会清除）。'
        return final
    except Exception:
        rollback=True
        try:
            api.req('PUT',PATH+'/config',{'config':old},timeout=45)
            current=_status(api)
            if current['enabled']!=start['enabled']:api.req('PATCH',PATH+'/enabled',{'enabled':start['enabled']},timeout=45)
            actual=api.req('GET',PATH+'/config').get('config')
            rollback=actual==old and _status(api)['enabled']==start['enabled']
        except Exception:rollback=False
        raise BridgeError('配置失败，已读回确认恢复原配置；语音和生图会话 Key 可能需重新输入。' if rollback else '配置失败，回滚未确认，请到官方后台停用并核对；没有输出密钥。') from None
