"""AstrBot 4.30.3 hook integration; actual adapters and provider need seller QA."""
import asyncio, base64, random, json, os, subprocess, time
from pathlib import Path
from astrbot.api.event import AstrMessageEvent, filter, MessageChain
from astrbot.api.message_components import Image, Plain, Record
from astrbot.api.star import Star, StarTools, Context
from astrbot.core.utils.media_utils import MediaResolver
from astrbot.api.web import request
from .media_core import Budget, MediaError, TRIGGER, validate_config, image_prompt, generate_image, synthesize, sticker_png, azure_synthesize, azure_voice_key_valid, image_session_key_valid
IMAGE_PLATFORMS={'qq_official','qq_official_webhook','qqofficial','qqofficial_webhook','weixin_oc'}
VOICE_PLATFORMS={'qq_official','qq_official_webhook','qqofficial','qqofficial_webhook'}
class BotPilotProMedia(Star):
    def __init__(self,context:Context,config=None):
        super().__init__(context,config)
        self.cfg=validate_config(dict(config or {}))
        self.budget=Budget(StarTools.get_data_dir('botpilot_pro_media')/'image_budget.sqlite3')
        self.image_lock=asyncio.Lock()
        self.voice_lock=asyncio.Lock()
        self.sticker=self.cfg['sticker_png_b64'] or base64.b64encode(sticker_png()).decode('ascii')
        self.voice_budget=Budget(StarTools.get_data_dir('botpilot_pro_media')/'azure_voice_budget.sqlite3')
        self._license_at=0.;self._license_ok=False
        self._azure_key=''
        self._image_key=''
        if context is not None:
            context.register_web_api('/botpilot_pro_media/azure-key',self.azure_key_get,['GET'],'Azure paid voice session state')
            context.register_web_api('/botpilot_pro_media/azure-key',self.azure_key_set,['POST'],'Set Azure paid voice key in memory')
            context.register_web_api('/botpilot_pro_media/image-key',self.image_key_get,['GET'],'Image session state')
            context.register_web_api('/botpilot_pro_media/image-key',self.image_key_set,['POST'],'Set image key in memory')
    def _verify_entitlement(self):
        try:
            root=Path(os.environ.get('ASTRBOT_ROOT','')).resolve().parent.parent
            exe=root/('机器人部署.exe' if os.name=='nt' else 'BotPilot')
            if not exe.is_file():return False
            opt={'creationflags':subprocess.CREATE_NO_WINDOW} if os.name=='nt' else {}
            proc=subprocess.run([str(exe),'--license','status'],cwd=root,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=25,**opt)
            data=json.loads(proc.stdout.decode('utf-8-sig'))
            return data.get('ok') is True and data.get('active') is True and data.get('tier') in ('pro','server')
        except Exception:return False
    async def _entitled(self):
        if time.monotonic()-self._license_at>30 or self._license_at==0:
            self._license_ok=await asyncio.to_thread(self._verify_entitlement)
            self._license_at=time.monotonic()
        if not self._license_ok:
            self._azure_key='';self._image_key=''
        return self._license_ok
    def _local_key_route(self,route='azure-key'):
        return request.client_host in ('127.0.0.1','::1') and request.path=='/api/v1/plugins/extensions/botpilot_pro_media/'+route and request.headers.get('host') in ('127.0.0.1:6185','localhost:6185','[::1]:6185')
    async def azure_key_get(self):
        if not await self._entitled():return {'status':'error','message':'需要升级版授权','data':{}}
        if not self._local_key_route():return {'status':'error','message':'仅允许本机管理请求','data':{}}
        return {'status':'ok','data':{'voice_key_set':bool(self._azure_key)}}
    async def azure_key_set(self):
        if not await self._entitled():return {'status':'error','message':'需要升级版授权','data':{}}
        if not self._local_key_route():return {'status':'error','message':'仅允许本机管理请求','data':{}}
        try:
            n=int(request.headers.get('content-length','0'))
            if not 0<n<=1024:raise ValueError()
            obj=await request.json()
            if not isinstance(obj,dict) or set(obj)!= {'key'}:raise ValueError()
            key=obj['key']
            if key=='':
                self._azure_key=''
            elif azure_voice_key_valid(key) and self.cfg['voice_provider']=='azure_paid' and self.cfg['azure_tts_paid_confirmed']:
                self._azure_key=key
            else:raise ValueError()
            return {'status':'ok','data':{'voice_key_set':bool(self._azure_key)}}
        except Exception:return {'status':'error','message':'Azure Key 格式或付费授权确认不满足','data':{}}
    async def image_key_get(self):
        if not await self._entitled():return {'status':'error','message':'需要升级版授权','data':{}}
        if not self._local_key_route('image-key'):return {'status':'error','message':'仅允许本机管理请求','data':{}}
        return {'status':'ok','data':{'image_key_set':bool(self._image_key)}}
    async def image_key_set(self):
        if not await self._entitled():return {'status':'error','message':'需要升级版授权','data':{}}
        if not self._local_key_route('image-key'):return {'status':'error','message':'仅允许本机管理请求','data':{}}
        try:
            n=int(request.headers.get('content-length','0'))
            if not 0<n<=4096:raise ValueError()
            obj=await request.json()
            if not isinstance(obj,dict) or set(obj)!={'key'}:raise ValueError()
            key=obj['key']
            if key=='' or image_session_key_valid(key):self._image_key=key
            else:raise ValueError()
            return {'status':'ok','data':{'image_key_set':bool(self._image_key)}}
        except Exception:return {'status':'error','message':'百炼会话 Key 格式错误','data':{}}
    async def terminate(self):
        self._azure_key=''
        self._image_key=''
    @filter.regex(TRIGGER)
    async def draw(self,event:AstrMessageEvent):
        if not await self._entitled():return
        if not self.cfg['image'] or event.get_platform_name() not in IMAGE_PLATFORMS:return
        if not (event.is_private_chat() or event.is_at_or_wake_command):return
        # Only explicit user-triggered requests; no background image creation.
        try:
            prompt=image_prompt(event.get_message_str())
            if prompt is None:return
            event.should_call_llm(False)
            if not self._image_key:
                yield event.plain_result('百炼会话 Key 未设置或重启后已清除，请在机器人部署中重新输入。');return
            if self.image_lock.locked():
                yield event.plain_result('已有生图请求正在处理，请稍后。');return
            async with self.image_lock:
                await asyncio.to_thread(self.budget.reserve,self.cfg['image_daily_limit'],self.cfg['image_cooldown_seconds'])
                try:await event.send(MessageChain().message('正在生成一张 AI 图片，请稍候。'))
                except Exception:pass
                raw=await asyncio.to_thread(generate_image,prompt,self.cfg,session_key=self._image_key)
                yield event.chain_result([Image.fromBase64(base64.b64encode(raw).decode('ascii'))])
        except MediaError as e:
            event.should_call_llm(False);yield event.plain_result(str(e))
        except Exception:
            event.should_call_llm(False);yield event.plain_result('生图扩展异常，未重复提交请求。')
    @filter.on_decorating_result()
    async def decorate(self,event:AstrMessageEvent):
        if not await self._entitled():return
        result=event.get_result()
        if result is None or not result.is_llm_result() or not result.chain:return
        if event.get_platform_name() not in IMAGE_PLATFORMS:return
        if not (event.is_private_chat() or event.is_at_or_wake_command):return
        if not all(isinstance(c,Plain) for c in result.chain):return
        if event.get_extra('bp_media_decorated'):return
        event.set_extra('bp_media_decorated',True)
        text=result.get_plain_text()
        if self.cfg['voice'] and event.get_platform_name() in VOICE_PLATFORMS and 0<len(text)<=500 and random.random()<self.cfg['voice_probability'] and not self.voice_lock.locked():
            try:
                async with self.voice_lock:
                    if self.cfg['voice_provider']=='azure_paid':
                        if not self._azure_key or not self.cfg['azure_tts_paid_confirmed']:raise MediaError('未设置付费语音会话。')
                        await asyncio.to_thread(self.voice_budget.reserve,20,10)
                        wav=await asyncio.to_thread(azure_synthesize,text,self.cfg['azure_tts_region'],self._azure_key)
                    else:
                        wav=await asyncio.to_thread(synthesize,text)
                    # Convert first using the exact upstream QQ adapter format; if missing codec, preserve original text.
                    path=await MediaResolver('base64://'+base64.b64encode(wav).decode('ascii'),media_type='audio',default_suffix='.wav').to_path(target_format='tencent_silk')
                    event.track_temporary_local_file(path)
                    result.chain=[Record.fromFileSystem(path,text=text)]
                    return # voice OR text; never add a sticker to a voice-only result
            except Exception:pass # don't log customer text/secret; preserve ordinary reply
        if self.cfg['meme'] and random.random()<self.cfg['meme_probability']:
            try:result.chain.append(Image.fromBase64(self.sticker))
            except Exception:pass
