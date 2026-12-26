"""Explicit, local-only media test helpers; no chat adapter or engine access.

Preview bytes returned to the authenticated localhost UI only. Credentials, prompt
and generated media are not saved, logged or sent to any BotPilot server.
Only the selected upstream paid provider receives the entered test text/Key.
"""
from __future__ import annotations
import base64,binascii,io,secrets,sqlite3,struct,time,wave,zlib
from pathlib import Path
from .plugin.media_core import (
    DEFAULT_SELFIE, MediaError, AZURE_REGIONS, azure_synthesize, azure_voice_key_valid,
    generate_image,image_session_key_valid,normalize_sticker_b64,sticker_png,validate_config,image_prompt,
)
VOICE_SAMPLE='你好，我是机器人部署的语音测试。这段音频仅用于本机试听。'
IMAGE_SAMPLE='原创插画，一朵向日葵和一个蓝白马克杯，明亮的窗边，温暖色调，无任何品牌或真人'
MAX_AUDIO=2*1024*1024
MAX_IMAGE=10*1024*1024
KNOWN_ERRORS={
'语音请求不符合服务要求。','Azure Key 无效。','Azure 权限或地域不匹配。','Azure 限流或余额不足。','Azure 服务异常。','Azure 连接失败或超时。','Azure 未返回有效 WAV 语音。','Azure 音频超过安全大小。',
'请求参数或内容不符合服务政策。','百炼 Key 无效。','账号权限、内容或地域限制。','服务余额不足。','服务限流或额度不足。','生图服务暂时异常。','服务返回体积超限。','连接生图服务失败或超时。','内容不符合服务政策。','内容受版权限制。','服务限流。','生图服务返回失败。','生图未完成；为避免重复计费，请检查服务端记录。','生图服务返回未授权的下载地址。','生图服务返回格式异常。','返回文件不是有效的 PNG 图像。','生成图像尺寸不在安全范围内。',
}
class PreviewError(Exception):pass

def fail(message):return {'ok':False,'message':message,'preview_only':True}
def success(kind,data,message):
    return {'ok':True,'message':message,'preview_only':True,'media_type':kind,'media_b64':base64.b64encode(data).decode('ascii')}

class PreviewBudget:
    """Separate capped preview quota; counts attempts, rejects parallel calls, never stores prompts/Key."""
    def __init__(self,folder):
        # Caller chooses managed BotPilot profile folder; user input never supplies path.
        self.path=Path(folder)/'media-preview-quota.sqlite3'
        self.path.parent.mkdir(parents=True,exist_ok=True)
    def reserve(self,kind,limit,cooldown,clock=None):
        if kind not in ('voice','image'):raise PreviewError('未知媒体测试。')
        now=int(time.time() if clock is None else clock);day=now//86400
        lease=secrets.token_hex(16)
        with sqlite3.connect(self.path,timeout=5,isolation_level=None) as c:
            c.execute('CREATE TABLE IF NOT EXISTS quotas(kind TEXT PRIMARY KEY, day INTEGER, attempts INTEGER,last INTEGER,lease TEXT,expires INTEGER)')
            c.execute('BEGIN IMMEDIATE')
            row=c.execute('SELECT day,attempts,last,lease,expires FROM quotas WHERE kind=?',(kind,)).fetchone()
            prev,count,last,old_lease,expires=row or (day,0,0,'',0)
            if prev>day or now<last:raise PreviewError('系统时间异常，已停止付费测试。')
            if old_lease and expires>now:raise PreviewError('已有同类测试正在处理，请稍后。')
            if prev!=day:count=0
            if count>=limit:raise PreviewError('今日该媒体本机付费测试次数已达到上限。')
            if last and now-last<cooldown:raise PreviewError('测试正在冷却，请稍后再试。')
            c.execute('INSERT OR REPLACE INTO quotas VALUES(?,?,?,?,?,?)',(kind,day,count+1,now,lease,now+180))
            c.commit()
        return lease
    def release(self,kind,lease):
        with sqlite3.connect(self.path,timeout=5) as c:
            c.execute('UPDATE quotas SET lease="",expires=0 WHERE kind=? AND lease=?',(kind,lease))
    def counts(self):
        # Intended only for tests and optional future sanitized status; no lease/client identifiers.
        if not self.path.is_file():return {}
        try:
            with sqlite3.connect(self.path) as c:return dict(c.execute('SELECT kind,attempts FROM quotas WHERE day=?',(int(time.time())//86400,)))
        except sqlite3.Error:return {}

def test_sticker(config=None):
    """Return actual PNG bytes, not a filesystem path. Doesn't install or enable the plugin."""
    try:
        cfg=config if config is not None else {}
        if not isinstance(cfg,dict):raise PreviewError('表情配置格式错误。')
        b64=cfg.get('sticker_png_b64','')
        if not isinstance(b64,str):raise PreviewError('表情格式错误。')
        if b64:
            if cfg.get('sticker_rights_confirmed') is not True:raise PreviewError('请先确认拥有素材使用与发送权。')
            try:data=base64.b64decode(normalize_sticker_b64(b64),validate=True)
            except (MediaError,ValueError):raise PreviewError('素材不符合安全静态 PNG 规则。请使用导入转换功能或重新导出。') from None
            return success('image/png',data,'自备表情预览完成（本机，未安装、未发送）。')
        return success('image/png',sticker_png(),'原创表情预览完成（本机，未安装、未发送）。')
    except PreviewError as e:return fail(str(e))
    except Exception:return fail('本机表情预览失败。')

def normalize_wav(raw):
    """Decode only bounded PCM WAV and discard non-audio chunks/metadata."""
    if not isinstance(raw,bytes) or not 44<=len(raw)<=MAX_AUDIO:raise PreviewError('接收的试听音频体积或格式异常。')
    try:
        with wave.open(io.BytesIO(raw),'rb') as r:
            channels,width,rate,frames=r.getnchannels(),r.getsampwidth(),r.getframerate(),r.getnframes()
            if channels!=1 or width!=2 or rate!=16000 or not 0<frames<=rate*60 or r.getcomptype()!='NONE':
                raise PreviewError('试听仅接收 1 分钟内的 16kHz 单声道 PCM。')
            pcm=r.readframes(frames)
        if len(pcm)!=frames*channels*width:raise PreviewError('试听音频数据不完整。')
        out=io.BytesIO()
        with wave.open(out,'wb') as w:
            w.setnchannels(channels);w.setsampwidth(width);w.setframerate(rate);w.writeframes(pcm)
        return out.getvalue()
    except (wave.Error,EOFError,struct.error):raise PreviewError('试听音频不是有效 WAV。') from None

def normalize_preview_png(raw):
    """Read provider PNG structurally; bounded decompression, strip metadata and animation."""
    if not isinstance(raw,bytes) or not 45<=len(raw)<=MAX_IMAGE or raw[:8]!=b'\x89PNG\r\n\x1a\n':raise PreviewError('生成图的 PNG 格式或体积异常。')
    pos=8;header=None;chunks=[];seen_end=False;seen_non_idat=False
    while pos+12<=len(raw):
        n=struct.unpack_from('>I',raw,pos)[0];kind=raw[pos+4:pos+8];end=pos+n+12
        if end>len(raw):raise PreviewError('生成图 PNG 块异常。')
        b=raw[pos+8:end-4]
        if binascii.crc32(kind+b)&0xffffffff!=struct.unpack_from('>I',raw,end-4)[0]:raise PreviewError('生成图 PNG 校验失败。')
        if header is None and kind!=b'IHDR':raise PreviewError('生成图缺少标头。')
        if kind==b'IHDR':
            if header is not None or n!=13:raise PreviewError('生成图标头异常。')
            header=b;w,h,depth,color,comp,filt,interlace=struct.unpack('>IIBBBBB',b)
            if not (1<=w<=2048 and 1<=h<=2048 and depth==8 and color in (2,6) and comp==filt==interlace==0):
                raise PreviewError('生成图不符合本机安全预览格式；请查看供应商账单，不自动重试。')
        elif kind==b'IDAT':
            if seen_non_idat:raise PreviewError('生成图数据块不连续。')
            chunks.append(b)
        elif kind==b'IEND':
            if n or not chunks or end!=len(raw):raise PreviewError('生成图结束块异常。')
            seen_end=True;break
        else:
            if chunks:seen_non_idat=True
            if kind in (b'acTL',b'fcTL',b'fdAT',b'tRNS') or 65<=kind[0]<=90:raise PreviewError('生成图不支持动画或扩展关键块。')
        pos=end
    if not seen_end:raise PreviewError('生成图缺少结束块。')
    stride=w*(3 if color==2 else 4)+1;expected=stride*h
    try:
        d=zlib.decompressobj();pixels=d.decompress(b''.join(chunks),expected+1)
    except zlib.error:raise PreviewError('生成图压缩数据损坏。') from None
    if len(pixels)!=expected or not d.eof or d.unconsumed_tail or d.unused_data or any(pixels[i]>4 for i in range(0,expected,stride)):
        raise PreviewError('生成图像素异常。')
    def chunk(k,b):return struct.pack('>I',len(b))+k+b+struct.pack('>I',binascii.crc32(k+b)&0xffffffff)
    clean=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',header)+chunk(b'IDAT',zlib.compress(pixels,7))+chunk(b'IEND',b'')
    if len(clean)>MAX_IMAGE:raise PreviewError('生成图规范化后体积超过预览上限。')
    return clean

def _paid_test(kind,folder,limit,cooldown,fn):
    budget=None;lease=None
    try:
        budget=PreviewBudget(folder);lease=budget.reserve(kind,limit,cooldown)
        result=fn()
        return result
    except PreviewError as e:return fail(str(e))
    except MediaError as e:
        # Never return arbitrary exception/response bodies: specific upstream errors only.
        return fail((str(e) if str(e) in KNOWN_ERRORS else '媒体服务测试失败。')+' 未自动重试；供应商可能已按请求计费，请核对账单。')
    except Exception:return fail('本机媒体测试未完成。未自动重试；如请求已发送，请核对供应商账单。')
    finally:
        if budget and lease:
            try:budget.release(kind,lease)
            except Exception:pass # lease expires safely; no follow-up external request

def _text(value,default,max_len):
    if value is None or value=='':return default
    if not isinstance(value,str) or not 1<=len(value.strip())<=max_len or any(ord(c)<32 and c not in '\t\r\n' for c in value):raise PreviewError('测试文本格式或长度不正确。')
    return value.strip()

def test_voice(data_dir,config,confirm,*,synthesize=azure_synthesize):
    """One billed Azure S0 synthesis only after explicit user consent. Return canonical WAV."""
    if confirm is not True:return fail('请先确认本次 Azure 语音试听可能产生费用。')
    try:
        if not isinstance(config,dict):raise PreviewError('语音测试参数错误。')
        if config.get('azure_tts_paid_confirmed') is not True:raise PreviewError('需明确确认 Azure 全球 S0 付费资源、数据权限与费用。')
        key=config.get('azure_tts_key');region=config.get('azure_tts_region','eastasia')
        if not azure_voice_key_valid(key) or not isinstance(region,str) or region not in AZURE_REGIONS:raise PreviewError('Azure 付费会话 Key 或资源区域不正确。')
        t=_text(config.get('text'),VOICE_SAMPLE,120)
    except PreviewError as e:return fail(str(e))
    def run():
        wav=normalize_wav(synthesize(t,region,key))
        return success('audio/wav',wav,'Azure 返回试听音频；仅本机播放，不代表 QQ/微信语音发送已验证。')
    return _paid_test('voice',data_dir,5,15,run)

def test_image(data_dir,config,confirm,*,generate=generate_image):
    """One billed image request; same provider contract as Pro plugin but separate test quota."""
    if confirm is not True:return fail('请先确认本次百炼生图预览可能按一张图片计费。')
    try:
        if not isinstance(config,dict):raise PreviewError('生图测试参数错误。')
        key=config.get('image_key')
        if not image_session_key_valid(key):raise PreviewError('百炼会话 Key 格式错误。')
        try:cfg=validate_config({'image':True,'image_workspace':config.get('image_workspace',''),'image_daily_limit':config.get('image_daily_limit',3),'image_cooldown_seconds':config.get('image_cooldown_seconds',60)})
        except MediaError:raise PreviewError('百炼工作空间、次数或冷却参数不正确。') from None
        t=_text(config.get('text'),IMAGE_SAMPLE,500)
        try:prompt=image_prompt(t) or t
        except MediaError:raise PreviewError('请填写要生成的图像描述。') from None
        if len(prompt)>500:raise PreviewError('测试提示词最多500字。')
    except PreviewError as e:return fail(str(e))
    def run():
        png=normalize_preview_png(generate(prompt,cfg,session_key=key))
        return success('image/png',png,'百炼返回一张 AI 标识图；仅本机预览，不代表 QQ/微信图片发送已验证。')
    return _paid_test('image',data_dir,min(cfg['image_daily_limit'],3),max(cfg['image_cooldown_seconds'],60),run)
