#!/usr/bin/env python3
"""Draws documents/scan.pdf: one A4 invoice page at 200 dpi with no text layer, as a scanner
writes it, for the OCR check in scripts/smoke.sh. Needs Pillow 10.1 or later (its built-in
font).   python3 scripts/make-scan.py documents/scan.pdf
"""
import random, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont
W, H = 1654, 2339
img = Image.new("L", (W, H), 255)
d = ImageDraw.Draw(img)
big, body = ImageFont.load_default(64), ImageFont.load_default(40)
d.text((150, 180), "INVOICE", font=big, fill=0)
y = 340
for left, right in [("Invoice no.", "2026-1208"), ("Vendor", "ACME Supplies"), ("Issued", "2026-12-08")]:
    d.text((150, y), left, font=body, fill=0); d.text((700, y), right, font=body, fill=0); y += 70
d.line((150, 600, 1500, 600), fill=0, width=3)
y = 640
for item, amount in [("Hosting, December", "1,200,000"), ("Support", "84,330")]:
    d.text((150, y), item, font=body, fill=0); d.text((1150, y), amount, font=body, fill=0); y += 70
d.line((150, 800, 1500, 800), fill=0, width=3)
d.text((150, 840), "Total due", font=body, fill=0); d.text((1150, 840), "1,284,330", font=body, fill=0)
# A scanner's look: paper tone, a slight tilt, blur and speckles.
img = img.point(lambda v: 232 if v > 200 else v)
img = img.rotate(-1.5, resample=Image.Resampling.BICUBIC, fillcolor=232).filter(ImageFilter.GaussianBlur(0.8))
rnd = random.Random(7); px = img.load()
for _ in range(4000):
    x, y = rnd.randrange(W), rnd.randrange(H); px[x, y] = rnd.choice((90, 150))
img.save(sys.argv[1], "PDF", resolution=200.0)

