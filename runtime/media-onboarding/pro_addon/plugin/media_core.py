"""Independent implementation; CPython stdlib, no third-party plugin deps."""
from __future__ import annotations
import base64, binascii, json, os, re, sqlite3, struct, subprocess, tempfile, time, urllib.request, urllib.error, urllib.parse, zlib
from pathlib import Path

DEFAULT_SELFIE = "原创虚拟小助手角色，成年、友善、自然的卡通肖像自拍，日常休闲衣着，温暖的窗边光线，不使用真人肖像或现有作品角色"
IMAGE_MODEL='wan2.6-t2i'
STICKER_MAX=128*1024
AZURE_REGIONS={"eastasia","southeastasia","japaneast","eastus","westeurope"}
DEFAULTS={'voice':False,'meme':True,'image':False,'voice_probability':0.2,'meme_probability':0.15,'image_daily_limit':5,'image_cooldown_seconds':90,'image_key':'','image_workspace':'','sticker_png_b64':'','sticker_rights_confirmed':False,'voice_provider':'azure_paid','azure_tts_region':'eastasia','azure_tts_paid_confirmed':False}
class MediaError(Exception): pass
def validate_config(cfg,old=None):
    if not isinstance(cfg,dict):raise MediaError('配置格式不正确。')
    out={**DEFAULTS,**(old or {})}
    for k in DEFAULTS:
        if k not in cfg:continue
        v=cfg[k]
        if k in ('voice','meme','image','sticker_rights_confirmed','azure_tts_paid_confirmed'):
            if type(v)!=bool:raise MediaError('开关格式不正确。')
        elif k.endswith('probability'):
            if type(v) not in (int,float) or not 0<=v<=1:raise MediaError('概率必须为 0~1。')
        elif k.endswith('limit'):
            if type(v)!=int or not 1<=v<=20:raise MediaError('每日生图上限必须为 1~20。')
        elif k.endswith('seconds'):
            if type(v)!=int or not 10<=v<=3600:raise MediaError('生图冷却必须为 10~3600 秒。')
        elif k=='image_key':
            v='' # deprecated persisted field: never use or save its old value
        elif k=='image_workspace':
            if not isinstance(v,str) or (v and not re.fullmatch(r'[a-zA-Z0-9-]{2,80}',v)):raise MediaError('百炼业务空间 ID 格式不正确。')
        elif k=='voice_provider':
            if v not in ('azure_paid','windows_private'):raise MediaError('不支持的语音服务。')
        elif k=='azure_tts_region':
            if not isinstance(v,str) or v not in AZURE_REGIONS:raise MediaError('不支持的 Azure 全球区域。')
        elif k=='sticker_png_b64':
            if not isinstance(v,str):raise MediaError('表情格式错误。')
            if v and cfg.get('sticker_rights_confirmed') is not True:raise MediaError('导入前必须确认拥有表情使用与发送权限。')
            v=normalize_sticker_b64(v) if v else ''
        out[k]=v
    if not out['sticker_png_b64']:out['sticker_rights_confirmed']=False
    elif out['sticker_rights_confirmed'] is not True:raise MediaError('缺少表情权利确认。')
    out['image_key']='' # retained empty field for verified cleanup of rc3 configuration
    return {k:out[k] for k in DEFAULTS}

def normalize_sticker_b64(value):
    """Validate and canonicalize a restricted PNG; no embedded metadata, executable or path."""
    if not isinstance(value,str) or not value or len(value)>((STICKER_MAX+2)//3)*4:
        raise MediaError('表情 PNG 最大 128 KiB。')
    try:raw=base64.b64decode(value,validate=True)
    except (ValueError,binascii.Error):raise MediaError('表情必须是有效 PNG Base64。') from None
    if len(raw)>STICKER_MAX or raw[:8]!=b'\x89PNG\r\n\x1a\n':raise MediaError('表情仅支持 128 KiB 内的 PNG。')
    off=8;header=None;idat=[];ended=False;seen_non_idat=False
    while off+12<=len(raw):
        length=struct.unpack_from('>I',raw,off)[0];kind=raw[off+4:off+8];end=off+length+12
        if end>len(raw) or not re.fullmatch(rb'[A-Za-z]{4}',kind):raise MediaError('PNG 块结构错误。')
        data=raw[off+8:end-4]
        if binascii.crc32(kind+data)&0xffffffff!=struct.unpack_from('>I',raw,end-4)[0]:raise MediaError('PNG 校验失败。')
        if header is None and kind!=b'IHDR':raise MediaError('PNG 缺少首个 IHDR。')
        if kind==b'IHDR':
            if header is not None or length!=13:raise MediaError('PNG 标头错误。')
            header=data
            w,h,depth,color,compression,filter_method,interlace=struct.unpack('>IIBBBBB',header)
            if not(1<=w<=512 and 1<=h<=512 and depth==8 and color in (2,6) and compression==filter_method==interlace==0):raise MediaError('仅支持 512×512 内的 8 位 RGB/RGBA 非交错 PNG。')
        elif kind==b'IDAT':
            if seen_non_idat:raise MediaError('PNG IDAT 块不连续。')
            idat.append(data)
        elif kind==b'IEND':
            if length or not idat or end!=len(raw):raise MediaError('PNG 结束块错误。')
            ended=True;break
        else:
            if idat:seen_non_idat=True
            # Reject animation, transparency semantics not represented by RGB/RGBA IHDR,
            # and unfamiliar critical chunks; strip all other ancillary metadata.
            if kind in (b'acTL',b'fcTL',b'fdAT',b'tRNS') or 65<=kind[0]<=90:raise MediaError('不支持动画、特殊透明度或其他关键 PNG 块。')
        off=end
    if not ended:raise MediaError('PNG 缺少结束块。')
    stride=w*(3 if color==2 else 4)+1;expected=stride*h
    try:
        dec=zlib.decompressobj();pixels=dec.decompress(b''.join(idat),expected+1)
    except zlib.error:raise MediaError('PNG 像素数据损坏。') from None
    if len(pixels)!=expected or not dec.eof or dec.unconsumed_tail or dec.unused_data or any(pixels[i]>4 for i in range(0,expected,stride)):
        raise MediaError('PNG 像素数据或过滤器异常。')
    def chunk(k,b):return struct.pack('>I',len(b))+k+b+struct.pack('>I',binascii.crc32(k+b)&0xffffffff)
    clean=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',header)+chunk(b'IDAT',zlib.compress(pixels,9))+chunk(b'IEND',b'')
    if len(clean)>STICKER_MAX:raise MediaError('规范化表情超过 128 KiB。')
    return base64.b64encode(clean).decode('ascii')

TRIGGER=r'^(?:请\s*|帮我\s*)?(?:画一张|画张|画一幅|生成一张图(?:片)?|生图[:：]?|发张自拍|发一张自拍|发自拍)(?:[\s\S]*)$'
def image_prompt(message):
    if not isinstance(message,str):return None
    m=re.fullmatch(r'(?:请\s*|帮我\s*)?(发张自拍|发一张自拍|发自拍|画一张|画张|画一幅|生成一张图(?:片)?|生图[:：]?)\s*(.*)',message.strip())
    if not m:return None
    tail=m.group(2).strip(' ：:，,。.！!')
    if m.group(1).startswith('发'):
        return (DEFAULT_SELFIE+('，'+tail if tail else ''))[:1000]
    if not tail:raise MediaError('请补充要画的画面描述。')
    if len(tail)>1000:raise MediaError('图片描述最多1000字。')
    return tail

class Budget:
    """Global attempt budget; persisted count + cooldown survive restart. No IDs or text stored."""
    def __init__(self,path):
        self.path=Path(path);self.path.parent.mkdir(parents=True,exist_ok=True)
    def reserve(self,limit,cooldown,clock=None):
        now=int(time.time() if clock is None else clock)
        day=now//86400
        with sqlite3.connect(self.path,timeout=5,isolation_level=None) as conn:
            conn.execute('CREATE TABLE IF NOT EXISTS quota (id INTEGER PRIMARY KEY CHECK(id=1), day INTEGER NOT NULL,count INTEGER NOT NULL,last INTEGER NOT NULL)')
            conn.execute('BEGIN IMMEDIATE')
            row=conn.execute('SELECT day,count,last FROM quota WHERE id=1').fetchone()
            prev,count,last=row or (day,0,0)
            if prev>day or now<last:raise MediaError('系统时间异常，暂时停止生图。')
            if prev!=day:count=0
            if count>=limit:raise MediaError('今天的生图请求已达到次数上限。')
            if last and now-last<cooldown:raise MediaError('生图正在冷却，请稍后再试。')
            conn.execute('INSERT OR REPLACE INTO quota VALUES (1,?,?,?)',(day,count+1,now))
            conn.commit()

def sticker_png():
    # Original four-color smiling flower-like face, no fonts, external artwork, or IP.
    w=h=128
    def pixel(x,y):
        d=(x-63.5)**2+(y-63.5)**2
        if d>59**2:return (0,0,0,0)
        if d>55**2:return (33,58,89,255)
        if ((x-44)**2+(y-48)**2<5**2 or (x-83)**2+(y-48)**2<5**2 or (45<x<83 and 69<y<86 and abs((x-64)**2+(y-60)**2-25**2)<65)):return (33,58,89,255)
        if ((x-31)**2+(y-68)**2<9**2 or (x-96)**2+(y-68)**2<9**2):return (247,156,133,255)
        return (254,219,99,255)
    raw=b''.join(b'\x00'+b''.join(bytes(pixel(x,y)) for x in range(w)) for y in range(h))
    def chunk(k,b):return struct.pack('>I',len(b))+k+b+struct.pack('>I',binascii.crc32(k+b)&0xffffffff)
    return b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw,9))+chunk(b'IEND',b'')

def synthesize(text):
    if os.name!='nt':raise MediaError('本地语音仅支持 Windows。')
    if not isinstance(text,str) or not 0<len(text)<=500:raise MediaError('文本过长或为空，已保留文字。')
    ps=Path(os.environ.get('SystemRoot',r'C:\Windows'))/'System32/WindowsPowerShell/v1.0/powershell.exe'
    if not ps.is_file():raise MediaError('未找到 Windows 系统语音组件。')
    # Only fixed executable and fixed command; untrusted message is UTF-8 through file, never code.
    with tempfile.TemporaryDirectory(prefix='bp-voice-') as tmp:
        inp=Path(tmp)/'text.txt';out=Path(tmp)/'audio.wav'
        inp.write_text('合成语音。'+text,encoding='utf-8')
        cmd="$ErrorActionPreference='Stop'; Add-Type -AssemblyName System.Speech; $s=New-Object System.Speech.Synthesis.SpeechSynthesizer; try { $t=[IO.File]::ReadAllText($env:BP_TEXT,[Text.Encoding]::UTF8); $s.SetOutputToWaveFile($env:BP_WAV); $s.Speak($t) } finally { $s.Dispose() }"
        try:
            result=subprocess.run([str(ps),'-NoProfile','-NonInteractive','-Command',cmd],env={**os.environ,'BP_TEXT':str(inp),'BP_WAV':str(out)},stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=30,check=False,creationflags=0x08000000)
            if result.returncode or not out.is_file() or out.stat().st_size>8*1024*1024:raise MediaError('本地语音合成失败。')
            b=out.read_bytes()
            if b[:4]!=b'RIFF' or b[8:12]!=b'WAVE' or len(b)<44:raise MediaError('本地语音格式不正确。')
            return b
        except (OSError,subprocess.TimeoutExpired):raise MediaError('本地语音组件异常。') from None

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**k):return None
def request_bytes(url,body=None,key=None,limit=2*1024*1024,timeout=65):
    headers={'Accept':'application/json' if body is not None else 'image/png'}
    if body is not None:headers['Content-Type']='application/json'
    if key:headers['Authorization']='Bearer '+key
    req=urllib.request.Request(url,data=None if body is None else json.dumps(body,ensure_ascii=False).encode(),headers=headers)
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(req,timeout=timeout) as res:
            if int(res.headers.get('Content-Length',0))>limit:raise MediaError('服务返回体积超限。')
            b=res.read(limit+1)
        if len(b)>limit:raise MediaError('服务返回体积超限。')
        return b
    except urllib.error.HTTPError as e:
        raise MediaError({400:'请求参数或内容不符合服务政策。',401:'百炼 Key 无效。',403:'账号权限、内容或地域限制。',402:'服务余额不足。',429:'服务限流或额度不足。'}.get(e.code,'生图服务暂时异常。')) from None
    except (OSError,ValueError):raise MediaError('连接生图服务失败或超时。') from None

def image_url_allowed(url):
    try:
        p=urllib.parse.urlsplit(url)
        return p.scheme=='https' and p.hostname is not None and re.fullmatch(r'dashscope-result-[a-z0-9-]+\.oss-cn-[a-z0-9-]+\.aliyuncs\.com',p.hostname) is not None and p.port in (None,443) and p.username is None and p.password is None and not p.fragment
    except ValueError:return False

def image_session_key_valid(key):
    return isinstance(key,str) and re.fullmatch(r'[!-~]{8,2048}',key) is not None

def generate_image(prompt,cfg,transport=request_bytes,*,session_key):
    if not image_session_key_valid(session_key):raise MediaError('请先填写本次进程的百炼 API Key。')
    cfg=validate_config(cfg)
    if not cfg['image']:raise MediaError('生图未启用。')
    host=cfg['image_workspace']+'.cn-beijing.maas.aliyuncs.com' if cfg['image_workspace'] else 'dashscope.aliyuncs.com'
    request={'model':IMAGE_MODEL,'input':{'messages':[{'role':'user','content':[{'text':prompt}]}]},'parameters':{'size':'1280*1280','n':1,'watermark':True,'prompt_extend':False}}
    raw=transport('https://'+host+'/api/v1/services/aigc/multimodal-generation/generation',request,session_key)
    try:
        obj=json.loads(raw)
        if obj.get('code'):
            code=obj.get('code')
            reason={'InvalidApiKey':'百炼 Key 无效。','DataInspectionFailed':'内容不符合服务政策。','IPInfringementSuspect':'内容受版权限制。','Arrearage':'服务余额不足。','Throttling':'服务限流。'}.get(code,'生图服务返回失败。')
            raise MediaError(reason)
        output=obj['output']
        if output.get('finished') is False:raise MediaError('生图未完成；为避免重复计费，请检查服务端记录。')
        link=output['choices'][0]['message']['content'][0]['image']
        if not isinstance(link,str) or not image_url_allowed(link):raise MediaError('生图服务返回未授权的下载地址。')
    except (KeyError,IndexError,TypeError,ValueError,AttributeError):raise MediaError('生图服务返回格式异常。') from None
    # No Authorization header or Key to the object-storage URL.
    image=transport(link,None,None,limit=10*1024*1024,timeout=40)
    if len(image)<24 or image[:8]!=b'\x89PNG\r\n\x1a\n' or image[12:16]!=b'IHDR':raise MediaError('返回文件不是有效的 PNG 图像。')
    w,h=struct.unpack('>II',image[16:24])
    if not 1<=w<=4096 or not 1<=h<=4096:raise MediaError('生成图像尺寸不在安全范围内。')
    return image

def azure_voice_key_valid(key):
    return isinstance(key,str) and re.fullmatch(r'[A-Za-z0-9_-]{16,256}',key) is not None

def azure_transport(url,body,headers):
    req=urllib.request.Request(url,data=body,method='POST',headers=headers)
    try:
        with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(req,timeout=30) as res:
            if int(res.headers.get('Content-Length',0))>8*1024*1024:raise MediaError('Azure 音频超过安全大小。')
            raw=res.read(8*1024*1024+1)
        if len(raw)>8*1024*1024:raise MediaError('Azure 音频超过安全大小。')
        return raw
    except urllib.error.HTTPError as e:raise MediaError({400:'语音请求不符合服务要求。',401:'Azure Key 无效。',403:'Azure 权限或地域不匹配。',429:'Azure 限流或余额不足。'}.get(e.code,'Azure 服务异常。')) from None
    except (OSError,ValueError):raise MediaError('Azure 连接失败或超时。') from None

def azure_synthesize(text,region,session_key,transport=azure_transport):
    """Azure global paid resource, fixed Microsoft prebuilt voice, no cloning or SSML injection."""
    import xml.sax.saxutils
    if not azure_voice_key_valid(session_key) or region not in AZURE_REGIONS:raise MediaError('请先设置有效付费 Azure 语音会话。')
    if not isinstance(text,str) or not 1<=len(text)<=500 or any(ord(c)<32 and c not in '\t\r\n' for c in text):raise MediaError('语音文本不符合要求。')
    # Fixed prebuilt neural voice and explicit disclosure; customer content is escaped literal text.
    xml=('<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="zh-CN"><voice name="zh-CN-XiaoxiaoNeural">'+xml.sax.saxutils.escape('AI合成语音。'+text)+'</voice></speak>').encode('utf-8')
    raw=transport('https://'+region+'.tts.speech.microsoft.com/cognitiveservices/v1',xml,{'Ocp-Apim-Subscription-Key':session_key,'Content-Type':'application/ssml+xml','X-Microsoft-OutputFormat':'riff-16khz-16bit-mono-pcm','User-Agent':'BotPilot-Pro-Voice'})
    if not isinstance(raw,bytes) or not 44<=len(raw)<=8*1024*1024 or raw[:4]!=b'RIFF' or raw[8:12]!=b'WAVE':raise MediaError('Azure 未返回有效 WAV 语音。')
    return raw
