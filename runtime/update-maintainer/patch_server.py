"""Apply to a verified copy of the existing Python HTTP server, not production.
Writes a new server.py; refuses unexpected anchors. Backup and deploy separately.
"""
import argparse
from pathlib import Path
def patch(src):
 old="        with self.db() as c:\n            c.execute('BEGIN IMMEDIATE')"
 # target the dispatch block only (other methods may have identical anchors).
 at=src.index('    def dispatch(');i=src.index(old,at)
 patchtext="""        if path=='/api/v1/update-manifest':
            if method!='GET':raise Api(405,'METHOD','请求方法不支持')
            try:
                path0=Path(os.environ['BP_UPDATE_MANIFEST'])
                with path0.open('rb') as f:raw=f.read(131073)
                if len(raw)>131072:raise ValueError()
                d0=json.loads(raw)
                payload=unb(d0['manifest']);sig=unb(d0['signature'])
                self.key.public_key().verify(sig,b'BotPilotUpdateManifest-v1\\x00'+payload)
                return {'manifest':d0['manifest'],'signature':d0['signature']}
            except Exception:raise Api(404,'UPDATE_UNAVAILABLE','暂无签名更新')
"""
 src=src[:i]+patchtext+src[i:]
 old="'support/delete','public/config']"
 if src.count(old)!=1:raise ValueError('Route anchor not unique')
 return src.replace(old,"'support/delete','public/config','update-manifest']")
if __name__=='__main__':
 p=argparse.ArgumentParser();p.add_argument('source',type=Path);p.add_argument('output',type=Path);a=p.parse_args()
 if a.source.resolve()==a.output.resolve():raise SystemExit('必须输出新文件，不覆盖原服务器')
 out=patch(a.source.read_text());compile(out,str(a.output),'exec')
 with a.output.open('x',encoding='utf8') as f:f.write(out)
