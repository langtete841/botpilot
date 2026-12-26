"""Rebuild deterministic source installer and SHA256 pin after reviewed code changes."""
from pathlib import Path
import hashlib,zipfile
BASE=Path(__file__).resolve().parent
files=('_conf_schema.json','main.py','media_core.py','metadata.yaml','README.md','LICENSE-MIT.txt','LICENSE-AGPL.txt','LICENSES.md')
target=BASE/'botpilot_pro_media-0.4.3.zip'
with zipfile.ZipFile(target,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=9) as z:
    for name in sorted(files):
        zi=zipfile.ZipInfo('botpilot_pro_media/'+name,(2026,12,25,0,0,0));zi.compress_type=zipfile.ZIP_DEFLATED;zi.external_attr=0o100644<<16
        z.writestr(zi,(BASE/'plugin'/name).read_bytes(),compress_type=zipfile.ZIP_DEFLATED,compresslevel=9)
sha=hashlib.sha256(target.read_bytes()).hexdigest()
(BASE/'artifact_pin.py').write_text("ARCHIVE = %r\nSHA256 = %r\n" %(target.name,sha),encoding='utf8')
print(target.name,sha)
