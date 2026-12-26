"""Explicit local CLI; no secrets in output, args, or logs. Pro-only."""
import argparse,json,sys
from pathlib import Path
from engine_api import login,BridgeError
from pro_addon import bridge,preview

def install_checked(api,repair=False):
    try:
        result=bridge.install(api,repair=repair)
        if result.get('ok') and result.get('installed'):
            result['message']+=' 首次仅原创表情默认开；语音/生图缺客户授权会话 Key 时关闭或文字回退。未验收账号投递。'
        return result
    except Exception:
        # Only disable our exact plugin name/author/version if it loaded but failed QA.
        # Never uninstall, touch third-party plugins or overwrite unknown version/config.
        disabled=False
        try:
            p=bridge._find(api)
            if p and p.get('author')=='BotPilot' and p.get('version')==bridge.VERSION:
                if p.get('failed') is True and p.get('activated') is True:api.req('PATCH',bridge.PATH+'/enabled',{'enabled':False})
                disabled=bridge._status(api).get('enabled') is False
        except Exception:pass
        return {'ok':False,'message':'插件安装未确认；'+('本插件已确认停用。' if disabled else '请检查本插件状态，未自动修改其他插件。')+' 文字引擎可单独继续使用。','disabled_confirmed':disabled}

def action(name,p,folder):
    if name=='test-sticker':return preview.test_sticker(p.get('config',{}))
    if name=='test-voice':return preview.test_voice(folder,p.get('config',{}),p.get('confirm'))
    if name=='test-image':return preview.test_image(folder,p.get('config',{}),p.get('confirm'))
    guard=None
    if p.get('owner_required'):
        # Called by the managed GUI; recheck before the native login and each
        # protected media request. Existing offline preview paths stay unchanged.
        import sys
        sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
        from live_auth import running_owner,SAFE_OWNERS
        def guard():
            owner,identity=running_owner()
            return owner in SAFE_OWNERS and list(identity or ())==p.get('owner_identity')
        if not guard():raise BridgeError('本机后台归属未核验，请先关闭旧后台并点①。')
    api=login(p.get('username'),p.get('password'),guard) if guard else login(p.get('username'),p.get('password'))
    if name=='status':return bridge.status(api)
    if p.get('confirm') is not True:return {'ok':False,'message':'需要确认安装、修复或应用配置。'}
    if name=='uninstall':
        item=bridge._find(api)
        if not item or item.get('author')!='BotPilot' or item.get('version')!=bridge.VERSION:raise BridgeError('未找到匹配的自带插件版本，未卸载。')
        api.req('DELETE','/plugins/by-id?plugin_id='+bridge.PLUGIN,{'delete_config':False,'delete_data':False})
        if bridge._find(api) is not None:raise BridgeError('尚未确认卸载，请检查后台状态。')
        return {'ok':True,'message':'自带媒体插件已卸载。'}
    if name in ('install','repair'):return install_checked(api,name=='repair')
    if name=='configure':return bridge.configure(api,p.get('config',{}),enabled=p.get('enabled'))
    return {'ok':False,'message':'未知操作。'}

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--action',required=True,choices=['uninstall','status','install','repair','configure','test-sticker','test-voice','test-image']);parser.add_argument('--data-dir',required=True);args=parser.parse_args()
    try:
        raw=sys.stdin.buffer.read(300*1024+1)
        if len(raw)>300*1024:raise ValueError()
        p=json.loads(raw.decode('utf-8-sig'))
        if not isinstance(p,dict):raise ValueError()
        result=action(args.action,p,Path(args.data_dir))
    except BridgeError as e:result={'ok':False,'message':str(e)}
    except Exception:result={'ok':False,'message':'本机媒体扩展操作失败；未输出密钥。'}
    print(json.dumps(result,ensure_ascii=True,allow_nan=False))
    return 0 if result.get('ok') else 1
if __name__=='__main__':sys.exit(main())
