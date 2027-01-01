#!/usr/bin/env python3
"""Upload missing model parts through a short-lived upload Worker.

    MODEL_UPLOAD_KEY_FILE=key.txt python3 Scripts/Models/upload.py https://<host routed to the Worker>

The Worker holds only a hash of the key and asks R2 to check every part's
SHA-256. Delete it when the upload is done: the app reads the public domain.
"""
import concurrent.futures, http.client, os, pathlib, ssl, sys, time, urllib.parse
from package import objects

host = urllib.parse.urlparse(sys.argv[1]).netloc
key = pathlib.Path(os.environ["MODEL_UPLOAD_KEY_FILE"]).read_text().strip()
# python.org builds ship without a trust store. macOS keeps one here.
trust = ssl.create_default_context(cafile="/etc/ssl/cert.pem" if os.path.exists("/etc/ssl/cert.pem") else None)


def call(method, digest, body=None):
    link = http.client.HTTPSConnection(host, timeout=300, context=trust)
    try:
        link.request(method, "/upload/" + digest, body, {"x-upload-key": key})
        reply = link.getresponse()
        return reply.status, reply.getheader("x-size"), reply.read()[:200]
    finally:
        link.close()


def send(item):
    digest, (size, path, offset) = item
    for attempt in range(5):
        try:
            status, stored, _ = call("HEAD", digest)
            if status == 200 and int(stored) == size:
                return size
            with path.open("rb") as file:
                file.seek(offset)
                status, _, text = call("PUT", digest, file.read(size))
            if status == 200:
                return size
            print(digest[:12], status, text, flush=True)
        except OSError as error:
            print(digest[:12], error, flush=True)
        time.sleep(2 << attempt)
    raise SystemExit(f"could not upload {path}")


items = sorted(objects().items(), key=lambda item: item[1][0])
total, sent, began = sum(v[0] for _, v in items), 0, time.time()
with concurrent.futures.ThreadPoolExecutor(6) as pool:
    for count, size in enumerate(pool.map(send, items), 1):
        sent += size
        if count % 25 == 0 or count == len(items):
            print(f"{count}/{len(items)} {sent / 1e6:.0f}/{total / 1e6:.0f} MB {time.time() - began:.0f}s", flush=True)
