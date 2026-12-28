"""Download exact pinned test models; no user audio or credentials."""
from pathlib import Path
import gzip
import hashlib
import urllib.request
import sys
rev = "7a22af6ecb5b28aab96afb92be6b528b079a4d7d"
specs = [
 ("en-ru-uk.tzf", 33400935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53", "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69",45*1024*1024),
 ("silero_vad.onnx",1936861,"4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13","f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",4*1024*1024),
]
target=Path(sys.argv[1]); target.mkdir(parents=True,exist_ok=True)
for name,size,digest,expanded,maxsize in specs:
    url=f"https://huggingface.co/TelegramMessenger/TinyASR/resolve/{rev}/models/{name}.gz"
    with urllib.request.urlopen(url,timeout=60) as response:
        payload=response.read(size+1)
    if len(payload)!=size or hashlib.sha256(payload).hexdigest()!=digest:
        raise ValueError(f"{name}: download hash/size mismatch")
    with gzip.GzipFile(fileobj=__import__('io').BytesIO(payload)) as f: content=f.read(maxsize+1)
    if len(content)>maxsize or hashlib.sha256(content).hexdigest()!=expanded:
        raise ValueError(f"{name}: expanded hash/size mismatch")
    (target/name).write_bytes(content)
    print(f"{name}: verified")
