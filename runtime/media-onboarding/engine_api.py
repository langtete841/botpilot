"""Minimal local authenticated native AstrBot 4.30.3 API for the supplied addon."""
import json,urllib.request,urllib.error,time
class BridgeError(Exception):pass
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**k):return None
ORIGIN='http://127.0.0.1:6185'
class LocalAPI:
    def __init__(self,key,owner_check=None):
        if not isinstance(key,str) or not key or len(key)>8192:raise BridgeError('本机授权无效。')
        self.owner_check=owner_check;self.key=key;self.origin=ORIGIN;self.opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
    def req(self,method,path,body=None,timeout=25):
        if self.owner_check and not self.owner_check():raise BridgeError('本机后台已变化，停止本次插件操作。')
        if path=='/version-check':url=ORIGIN+'/api/stat/version'
        elif path.startswith('/plugins'):url=ORIGIN+'/api/v1'+path
        else:raise BridgeError('不支持的接口。')
        try:
            req=urllib.request.Request(url,data=None if body is None else json.dumps(body).encode(),headers={'Authorization':'Bearer '+self.key,'Content-Type':'application/json','Accept':'application/json'},method=method)
            with self.opener.open(req,timeout=timeout) as r:b=r.read(8*1024*1024+1)
            if len(b)>8*1024*1024:raise BridgeError('后台响应超限。')
            o=json.loads(b)
            if o.get('status')!='ok' or 'data' not in o:raise BridgeError('后台未确认该操作。')
            return o['data']
        except urllib.error.HTTPError as e:raise BridgeError(f'后台操作未完成（HTTP {e.code}）。请在本机检查授权。') from None
        except (OSError,TypeError,ValueError,AttributeError):raise BridgeError('无法读取本机后台。') from None

def login(username,password,owner_check=None):
    if not isinstance(username,str) or not 1<=len(username)<=100 or not isinstance(password,str) or not 1<=len(password)<=512:raise BridgeError('请验证本机后台凭据。')
    try:
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
        req=urllib.request.Request(ORIGIN+'/api/v1/auth/login',data=json.dumps({'username':username,'password':password}).encode(),headers={'Content-Type':'application/json'},method='POST')
        for attempt in range(2):
            if owner_check and not owner_check():raise BridgeError('本机后台归属未核验，请重启。')
            try:
                with opener.open(req,timeout=12) as r:o=json.loads(r.read(1024*1024))
                break
            except urllib.error.HTTPError as e:
                if e.code!=429:raise
                if attempt:raise BridgeError('后台原生登录限流，请稍等几秒再试。') from None
                time.sleep(2)
        d=o.get('data') or {}
        if o.get('status')!='ok' or d.get('change_pwd_hint') or d.get('password_upgrade_required') or d.get('totp_required'):raise BridgeError('请先完成后台首次设置或安全验证。')
        api=LocalAPI(d.get('token'),owner_check)
        v=api.req('GET','/version-check')
        if not isinstance(v,dict) or str(v.get('version','')).lstrip('v')!='4.30.3':raise BridgeError('插件只支持已核验的 AstrBot 4.30.3。')
        return api
    except urllib.error.HTTPError:raise BridgeError('本机后台登录未通过，未修改插件。') from None
    except (OSError,TypeError,AttributeError,ValueError):raise BridgeError('本机后台连接失败。') from None
