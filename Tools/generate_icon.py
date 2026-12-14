#!/usr/bin/env python3
"""Generate the app icon PNG using only the Python standard library.

The repository intentionally does not store the binary icon. GitHub Actions
runs this script before xcodebuild so the asset catalog has its 1024px icon.
"""
import math
import os
import struct
import zlib

S = 1024
pixels = bytearray(S * S * 3)

def set_pixel(x, y, color):
    if 0 <= x < S and 0 <= y < S:
        i = (y * S + x) * 3
        pixels[i:i + 3] = bytes(color)

def fill_rect(x0, y0, x1, y1, color):
    for y in range(max(0, y0), min(S, y1)):
        for x in range(max(0, x0), min(S, x1)):
            set_pixel(x, y, color)

def fill_rounded_rect(x0, y0, x1, y1, radius, color):
    for y in range(y0, y1):
        for x in range(x0, x1):
            dx = max(x0 + radius - x, 0, x - (x1 - radius - 1))
            dy = max(y0 + radius - y, 0, y - (y1 - radius - 1))
            if dx * dx + dy * dy <= radius * radius:
                set_pixel(x, y, color)

def fill_circle(cx, cy, radius, color):
    for y in range(cy - radius, cy + radius + 1):
        for x in range(cx - radius, cx + radius + 1):
            if (x - cx) ** 2 + (y - cy) ** 2 <= radius * radius:
                set_pixel(x, y, color)

def thick_line(x0, y0, x1, y1, width, color):
    min_x = min(x0, x1) - width
    max_x = max(x0, x1) + width
    min_y = min(y0, y1) - width
    max_y = max(y0, y1) + width
    length_sq = (x1 - x0) ** 2 + (y1 - y0) ** 2
    for y in range(min_y, max_y + 1):
        for x in range(min_x, max_x + 1):
            t = max(0.0, min(1.0, ((x - x0) * (x1 - x0) + (y - y0) * (y1 - y0)) / length_sq))
            px = x0 + t * (x1 - x0)
            py = y0 + t * (y1 - y0)
            if math.hypot(x - px, y - py) <= width / 2:
                set_pixel(x, y, color)

# Background gradient.
for y in range(S):
    for x in range(S):
        t = (x + y) / (2 * S)
        set_pixel(x, y, (int(20 * t), int(165 - 45 * t), int(170 - 20 * t)))

# Receipt.
fill_rounded_rect(282, 150, 742, 874, 42, (255, 255, 255))
fill_rounded_rect(282, 150, 742, 268, 42, (255, 193, 7))
fill_rect(282, 226, 742, 268, (255, 193, 7))
for y in (360, 452, 544):
    fill_rounded_rect(360, y, 664, y + 34, 17, (210, 225, 228))
fill_rounded_rect(360, 650, 540, 684, 17, (210, 225, 228))

# Yen symbol drawn with strokes.
teal = (0, 140, 150)
thick_line(405, 505, 512, 635, 52, teal)
thick_line(619, 505, 512, 635, 52, teal)
thick_line(512, 620, 512, 760, 52, teal)
thick_line(410, 650, 614, 650, 42, teal)
thick_line(410, 715, 614, 715, 42, teal)

# Check badge.
fill_circle(775, 775, 140, (255, 255, 255))
fill_circle(775, 775, 118, (35, 190, 110))
thick_line(716, 778, 768, 830, 42, (255, 255, 255))
thick_line(768, 830, 850, 716, 42, (255, 255, 255))

# Encode PNG.
raw = bytearray()
for y in range(S):
    raw.append(0)
    raw.extend(pixels[y * S * 3:(y + 1) * S * 3])

def chunk(kind, data):
    return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)

png = b'\x89PNG\r\n\x1a\n'
png += chunk(b'IHDR', struct.pack('>IIBBBBB', S, S, 8, 2, 0, 0, 0))
png += chunk(b'IDAT', zlib.compress(bytes(raw), 9))
png += chunk(b'IEND', b'')

out = os.path.join(
    os.path.dirname(__file__),
    '..',
    'ExpenseClaim',
    'Assets.xcassets',
    'AppIcon.appiconset',
    'AppIcon1024.png',
)
out = os.path.normpath(out)
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, 'wb') as f:
    f.write(png)
print(out)
