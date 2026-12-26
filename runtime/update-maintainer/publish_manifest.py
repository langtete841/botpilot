"""Maintainer only: create signed manifest from owner-held 32-byte Ed25519 seed.
Never writes or exposes the seed, no network upload. Run outside customer install.
"""
import argparse,base64,hashlib,json,os,sys
from datetime import date
from pathlib import Path
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding,PublicFormat
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
import signed_update as s
def b64(data):return base64.urlsafe_b64encode(data).decode().rstrip('=')
def main():
 p=argparse.ArgumentParser();p.add_argument('--seed',required=True,type=Path);p.add_argument('--zip',required=True,type=Path);p.add_argument('--version',required=True);p.add_argument('--minimum',required=True);p.add_argument('--url',action='append',required=True);p.add_argument('--notes',required=True);p.add_argument('--output',required=True,type=Path);p.add_argument('--mandatory',action='store_true');a=p.parse_args()
 if a.seed.resolve().is_relative_to(Path(__file__).resolve().parents[2]):raise SystemExit('私钥不能位于客户软件目录。')
 key=Ed25519PrivateKey.from_private_bytes(a.seed.read_bytes())
 pub=b64(key.public_key().public_bytes(Encoding.Raw,PublicFormat.Raw))
 if pub!=s.PIN:raise SystemExit('私钥对应公钥与客户更新信任根不一致。')
 m=dict(schema=1,version=a.version,minimum=a.minimum,urls=a.url,size=a.zip.stat().st_size,sha256=s.digest(a.zip),notes=a.notes,published=date.today().isoformat(),mandatory=a.mandatory)
 payload=json.dumps(m,ensure_ascii=False,separators=(',',':')).encode()
 raw=json.dumps(dict(manifest=b64(payload),signature=b64(key.sign(s.DOMAIN+payload))),separators=(',',':')).encode()
 s.manifest(raw)
 s.atomic(a.output,raw)
 print('签名清单已生成；仅上传 ZIP 与清单，绝不上传私钥。')
if __name__=='__main__':main()
