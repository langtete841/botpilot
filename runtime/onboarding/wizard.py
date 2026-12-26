"""BotPilot onboarding, stdlib only. Read exactly one UTF-8 JSON message on stdin.
No credentials in args/output/logs. No cross-provider key discovery.
"""
import copy,json,re,sys,uuid,urllib.request as ur,urllib.error as ue
LOCAL_BASE="http://127.0.0.1:6185/api/v1"
sys.modules.setdefault("wizard",sys.modules[__name__])
PROVIDERS={
 "deepseek":{"name":"DeepSeek","url":"https://api.deepseek.com/v1","models":["deepseek-flash","deepseek-v4-flash"],"help":"https://platform.deepseek.com/"},
 "qwen":{"name":"通义千问（中国内地）","url":"https://dashscope.aliyuncs.com/compatible-mode/v1","models":["qwen-turbo","qwen-plus"],"help":"https://help.aliyun.com/zh/model-studio/get-api-key"},
 "glm":{"name":"智谱","url":"https://open.bigmodel.cn/api/paas/v4","models":["glm-4-flash-250414","glm-4-flash"],"help":"https://open.bigmodel.cn/"},
 "siliconflow":{"name":"硅基流动","url":"https://api.siliconflow.cn/v1","models":["Qwen/Qwen3.5-4B","deepseek-ai/DeepSeek-V3.2"],"help":"https://cloud.siliconflow.cn/account/ak"},
 "tencent":{"name":"腾讯混元 TokenHub（中国大陆）","url":"https://tokenhub.tencentmaas.com/v1","models":["hy4-flash","hy4","hy3"],"help":"https://console.cloud.tencent.com/tokenhub"},
 "kimi":{"name":"Kimi","url":"https://api.moonshot.cn/v1","models":["moonshot-v1-8k"],"help":"https://platform.moonshot.cn/"},
}
TEMPLATES={
 "warm":("温柔陪聊","你是温柔、体贴的聊天助手。语气自然，先听对方说完，简洁回答；遇到不确定的问题诚实说明，不制造依赖，不冒充真人。"),
 "witty":("幽默损友","你是轻松幽默的聊天助手，可以善意调侃，但不人身攻击、不羞辱、不传播未证实消息。尊重对方的边界。"),
 "study":("学习助手","你是耐心的学习助手，讲清思路，先启发再给答案，给出简明例子，不编造资料。"),
 "group":("群聊助手","你是友善的群聊助手，按当前发言者回答，不泄露其他人的私密消息，不刷屏、不骚扰、不冒充管理员。"),
 "service":("客服助手","你是礼貌的客服助手，先确认问题，再逐步解释解决方式。无法确定时说清限制，勿擅自作承诺。")
}
class WizardError(Exception):
 def __init__(self,code,message):self.code=code;self.message=message
class NoRedirect(ur.HTTPRedirectHandler):
 def redirect_request(self,*args,**kwargs):return None

def error_for(status,raw=b''):
 # Classify narrowly, never return external error content, headers or credentials.
 low=raw[:8192].lower()
 if b'client has been closed' in low or b'client is closed' in low:return WizardError('E_CLIENT_CLOSED','模型连接已断开，未保存新配置。请点③重启机器人，再回④测试。')
 if status==402 or any(x in low for x in (b'insufficient_quota',b'insufficient_balance','余额不足'.encode('utf8'))):return WizardError('E_BALANCE','服务余额或额度不足，请在该官方服务商账户核对。')
 if status in (400,403,404) and any(x in low for x in (b'model_not_found',b'model_not_enabled',b'model_not_open',b'model_access_denied','模型未开通'.encode())):return WizardError('E_MODEL','请先在服务商控制台开通该模型，或选择已启用的模型。')
 if status in (401,403):return WizardError('E_KEY','该服务商不接受此 Key。请确认服务商和 Key 所属区域。')
 if status==429:return WizardError('E_RATE','服务商限流或额度限制，请稍后再试。')
 if status==404 or b'model_not_found' in low:return WizardError('E_MODEL','模型未开放给此账号，请选择该服务商支持的模型。')
 return WizardError('E_PROVIDER','该服务商暂时未完成测试，请查看官方账户状态。')

def secret(value,kind):
 if not isinstance(value,str) or not re.fullmatch(r'[!-~]{12,2048}',value):raise WizardError('E_INPUT',kind+'格式无效。')
 return value

def req_json(opener,url,method,key=None,body=None,local=False):
 headers={'Accept':'application/json'}
 if key:headers['Authorization']='Bearer '+key
 if body is not None:headers['Content-Type']='application/json'
 try:
  req=ur.Request(url,data=json.dumps(body,ensure_ascii=False).encode('utf-8') if body is not None else None,headers=headers,method=method)
  with opener.open(req,timeout=25) as res:data=res.read(8*1024*1024+1)
  if len(data)>8*1024*1024:raise WizardError('E_RESPONSE','接口响应过大。')
  value=json.loads(data)
  if not isinstance(value,dict):raise WizardError('E_RESPONSE','接口响应不兼容。')
  return value
 except ue.HTTPError as exc:
  if local:raise WizardError('E_LOCAL_HTTP_'+str(exc.code),'本机后台拒绝请求，请重新连接后台。') from None
  try:raw=exc.read(8192)
  except Exception:raw=b''
  raise error_for(exc.code,raw) from None
 except (OSError,ValueError,TypeError):raise WizardError('E_NETWORK','连接失败或响应不兼容；Key 未发送到其他服务商。') from None

class LocalAPI:
 def __init__(self,token,owner_identity=None):
  self.owner_identity=owner_identity
  self.token=secret(token,'本机后台凭据')
  self.opener=ur.build_opener(ur.ProxyHandler({}),NoRedirect())
 def req(self,method,path,body=None):
  if self.owner_identity is not None:
   from pathlib import Path
   sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
   from live_auth import running_owner,SAFE_OWNERS
   owner,identity=running_owner()
   if owner not in SAFE_OWNERS or list(identity or ())!=self.owner_identity:raise WizardError('E_LOCAL_OWNER','本机后台已变化或归属未确认，停止本次配置。请正常重启后重试。')
  r=req_json(self.opener,LOCAL_BASE+path,method,self.token,body,True)
  if r.get('status')!='ok' or 'data' not in r:raise WizardError('E_LOCAL','本机后台返回失败，请查看连接状态。')
  return r['data']

def custom_endpoint(url,model):
 import socket,ipaddress
 from urllib.parse import urlsplit
 if not isinstance(url,str) or len(url)>240 or not re.fullmatch(r'https://[a-z0-9.-]+[.][a-z]{2,63}(/[A-Za-z0-9._~-]+)*/?',url) or '..' in url or not isinstance(model,str) or not re.fullmatch(r'[A-Za-z0-9_./:-]{1,128}',model):
  raise WizardError('E_ADDRESS','请确认官方 HTTPS 地址和模型 ID，不接受端口、参数或登录信息。')
 try:ips=[ipaddress.ip_address(x[4][0]) for x in socket.getaddrinfo(urlsplit(url).hostname,443,type=socket.SOCK_STREAM)]
 except OSError:raise WizardError('E_ADDRESS','域名无法解析，请检查官方地址和网络。') from None
 if not ips or any(not ip.is_global or ip.is_multicast for ip in ips):raise WizardError('E_ADDRESS','请使用可公开解析的服务商地址。')
 return {'url':url.rstrip('/'),'models':[model]}

def select_and_test(provider,key,model=None,opener=None,endpoint=None):
 p=endpoint or PROVIDERS[provider]
 o=opener or ur.build_opener(ur.ProxyHandler({}),NoRedirect())
 candidates=p['models']
 if model is not None and model not in candidates:raise WizardError('E_MODEL','请选择所列的已核准文字模型。')
 # Model listing is read-only on the chosen provider; unsupported list route
 # may fall back only to its documented default, never another provider.
 try:
  listing=req_json(o,p['url']+'/models','GET',key)
  vals={x.get('id') for x in listing.get('data',[]) if isinstance(x,dict) and isinstance(x.get('id'),str)}
  if vals:
   candidates=[x for x in candidates if x in vals]
   if not candidates:raise WizardError('E_MODEL','账户没有返回本向导支持的低成本文字模型。')
 except WizardError as e:
  if e.code!='E_MODEL':raise
  if '账户没有' in e.message:raise
  # Only /models route 404; model test validates documented preference.
  candidates=p['models']
 chosen=model or candidates[0]
 if chosen not in candidates:raise WizardError('E_MODEL','该账号未返回所选模型。')
 # Explicit confirmation upstream is mandatory; fixed probe text, max 8 tokens.
 r=req_json(o,p['url']+'/chat/completions','POST',key,{'model':chosen,'messages':[{'role':'user','content':'Reply OK.'}],'max_tokens':8,'stream':False})
 choices=r.get('choices')
 if not isinstance(choices,list) or not choices or not isinstance(choices[0],dict) or not isinstance(choices[0].get('message'),dict) or not isinstance(choices[0]['message'].get('content'),str) or not choices[0]['message']['content'].strip():
  raise WizardError('E_TEST','没有收到有效文字回复，未写入配置。')
 return chosen

def profile_path(id):
 if not isinstance(id,str) or not re.fullmatch(r'[a-zA-Z0-9_-]{1,80}',id):raise WizardError('E_PROFILE','后台方案 ID 无效。')
 return '/config-profiles/'+id

def check(api,path):
 try:
  c=api.req('GET',path)['config']
  if c['agent']['runtime']!='astrbot' or not isinstance(c['agent']['config']['model'],dict) or not isinstance(c['agent']['config']['persona'],dict):raise ValueError()
  return c
 except (TypeError,KeyError,ValueError):raise WizardError('E_SCHEMA','当前后台方案不是支持的原生运行时；未修改配置。') from None

def selection(c):return c['agent']['config']['model'].get('provider_id',''),c['agent']['config']['persona'].get('persona_id','')
def changed(c,m,p):
 c=copy.deepcopy(c);c['agent']['config']['model']['provider_id']=m;c['agent']['config']['persona']['persona_id']=p;return c

def prompt_for(req):
 tid=req.get('template','warm')
 if tid not in TEMPLATES:raise WizardError('E_TEMPLATE','请选择有效人设模板。')
 value=req.get('persona',TEMPLATES[tid][1])
 if not isinstance(value,str) or not 1<=len(value.strip())<=8000:raise WizardError('E_TEMPLATE','自定义人设需为 1–8000 个字符。')
 return tid,value.strip()

def apply_config(api,path,persona,provider=None,model=None,key=None,endpoint=None):
 old=check(api,path);original=selection(old);nonce='botpilot-'+uuid.uuid4().hex[:16]
 pid=nonce+'-persona';sid=nonce+'-source';mid=nonce+'-model' if provider else original[0]
 created=[];committing=False
 if provider and not mid:raise WizardError('E_PROFILE','请先保存可用模型。')
 try:
  if provider:
   src={'id':sid,'provider':'openai','type':'openai_chat_completion','provider_type':'chat_completion','enable':True,'key':[key],'api_base':(endpoint or PROVIDERS[provider])['url'],'timeout':120,'proxy':'','custom_headers':{}}
   mod={'id':mid,'provider_source_id':sid,'model':model,'enable':True,'provider_type':'chat_completion','type':'openai_chat_completion'}
   for ep,data,id_ in [('/provider-sources',{'config':src},sid),('/providers',{'config':mod},mid)]:
    created.append(ep+'/'+id_);api.req('POST',ep,data)
  if provider and original[1]:pid=original[1]
  else:
   persona_endpoint='/personas/'+pid;created.append(persona_endpoint)
   api.req('POST','/personas',{'persona_id':pid,'system_prompt':persona,'begin_dialogs':[]})
   detail=api.req('GET',persona_endpoint)
   if detail.get('system_prompt')!=persona:raise WizardError('E_READBACK','人设读回不一致。')
  if provider:
   # Verify provider and source identity. Do not compare/output secret-bearing fields.
   source=api.req('GET','/provider-sources/'+sid)['provider_source']
   prov=api.req('GET','/providers/'+mid)['provider']
   if source.get('id')!=sid or source.get('api_base')!=(endpoint or PROVIDERS[provider])['url'] or prov.get('id')!=mid or prov.get('model')!=model or prov.get('provider_source_id')!=sid:
    raise WizardError('E_READBACK','模型配置读回不一致。')
  latest=check(api,path)
  if selection(latest)!=original:raise WizardError('E_CONFLICT','后台设置同时发生变化，本次停止。')
  committing=True;api.req('PUT',path,changed(latest,mid,pid))
  if selection(check(api,path))!=(mid,pid):raise WizardError('E_READBACK','方案选择读回不一致。')
  return True
 except Exception:
  safe=True
  if committing:
   try:
    current=check(api,path)
    if selection(current)==(mid,pid):api.req('PUT',path,changed(current,*original))
    if selection(check(api,path))!=original:safe=False
   except Exception:safe=False
  if safe:
   for endpoint in reversed(created):
    try:api.req('DELETE',endpoint)
    except WizardError as e:
     if e.code!='E_LOCAL_HTTP_404':safe=False
    except Exception:safe=False
  raise WizardError('E_APPLY','写入失败，已尝试恢复原设置并清理本次创建项。' if safe else '写入失败，回滚未全部确认；请检查本机后台设置。') from None

def dispatch(q,api_factory=LocalAPI,provider_opener=None):
 if not isinstance(q,dict):raise WizardError('E_INPUT','请求格式无效。')
 action=q.get('op')
 if action=='catalog':
  return {'ok':True,'providers':[{'id':k,'name':p['name'],'models':p['models'],'help':p['help']} for k,p in PROVIDERS.items()],
   'templates':[{'id':k,'name':v[0],'persona':v[1]} for k,v in TEMPLATES.items()]}
 if action not in ('inspect','configure','persona','wechat-preflight','wechat-start','wechat-poll','wechat-status','wechat-disable'):raise WizardError('E_INPUT','请求类型无效。')
 path=profile_path(q.get('config_id','default'))
 api=LocalAPI(q.get('token'),q.get('owner_identity')) if api_factory is LocalAPI else api_factory(q.get('token'))
 if action=='wechat-preflight':
  from wechat_prepare import check as wx_check
  return wx_check(api,check(api,path))
 if action.startswith('wechat-'):
  from wx_native import dispatch as wx_dispatch
  return wx_dispatch(api,q,check(api,path))
 if action=='inspect':
  m,p=selection(check(api,path));return {'ok':True,'model_configured':bool(m),'persona_configured':bool(p),'model_verified':False,'config_applied':False,'message':'已读取后台选择。未验证账号、余额或实际回复。'}
 tid,persona=prompt_for(q)
 if action=='persona':
  apply_config(api,path,persona);return {'ok':True,'config_applied':True,'model_verified':False,'template':tid,'message':'人设已写入并读回，未删除聊天记录；实际对话效果需验证。'}
 provider=q.get('provider')
 if provider!='custom' and provider not in PROVIDERS:raise WizardError('E_PROVIDER_SELECT','请选择 API Key 所属的服务商；不会用 Key 轮询其他服务商。')
 if q.get('confirm_test') is not True:raise WizardError('E_CONFIRM','请确认用该服务商做一次可能计费的最小文字请求。')
 key=secret(q.get('api_key'),'API Key')
 # Ensure local backend schema is recognized before performing paid test.
 check(api,path)
 endpoint=custom_endpoint(q.get('custom_url'),q.get('model')) if provider=='custom' else None
 model=select_and_test(provider,key,q.get('model'),provider_opener,endpoint)
 apply_config(api,path,persona,provider,model,key,endpoint)
 return {'ok':True,'config_applied':True,'model_verified':True,'provider':provider,'model':model,'template':tid,
         'message':'已从指定服务商收到测试文字，已写入并读回后台配置；尚未验证机器人实际聊天。'}

def main():
 try:
  data=sys.stdin.buffer.read(131073)
  if len(data)>131072:raise WizardError('E_INPUT','请求过大。')
  out=dispatch(json.loads(data.decode('utf-8-sig')))
  code=0
 except WizardError as e:out={'ok':False,'code':e.code,'message':e.message};code=1
 except Exception:out={'ok':False,'code':'E_INTERNAL','message':'本机向导遇到错误；未输出私密内容。'};code=1
 sys.stdout.buffer.write((json.dumps(out,ensure_ascii=False)+'\n').encode('utf8'));return code
if __name__=='__main__':sys.exit(main())
