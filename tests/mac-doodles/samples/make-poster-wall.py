#!/usr/bin/env python3
"""A larger page (about 3 MB, pictures inside), to see one arrive from the other Mac in pieces."""
import base64, random, struct, sys, zlib

def png(w, h, pixel):
    rows = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(w)) for y in range(h))
    def chunk(kind, data): return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b"")

random.seed(7)
pairs = [((240, 178, 122), (165, 105, 189)), ((143, 183, 216), (47, 72, 88)), ((6, 214, 160), (17, 138, 178)), ((239, 71, 111), (255, 209, 102)),
         ((123, 97, 255), (27, 31, 59)), ((200, 85, 61), (255, 230, 200))]
cards = []
for n, (a, b) in enumerate(pairs):
    w, h = 420, 560
    grain = lambda: random.randint(-9, 9)
    def pixel(x, y):
        t = y / h
        return [max(0, min(255, int(a[i] * (1 - t) + b[i] * t) + grain())) for i in range(3)]
    cards.append(f'<figure><img alt="Poster {n + 1}" src="data:image/png;base64,{base64.b64encode(png(w, h, pixel)).decode()}"><figcaption>Poster {n + 1}</figcaption></figure>')
open(sys.argv[1], "w").write("""<!doctype html><html><head><meta charset="utf-8"><title>Poster Wall</title><style>body{margin:0;padding:44px 56px;background:#f4f1ec;font:17px -apple-system,sans-serif}
h1{margin:0 0 24px;font-size:36px}.g{display:grid;grid-template-columns:repeat(3,1fr);gap:24px}figure{margin:0}img{width:100%;border-radius:12px;display:block}figcaption{color:#666;margin-top:8px}</style></head><body><h1>Poster Wall</h1><div class="g">""" + "".join(cards) + "</div></body></html>")
