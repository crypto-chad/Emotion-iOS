"""Makes the three small sound stickers the simulator tests use. Needs `pip install av numpy`.

Each is a 2.5 s video with a moving square and a steady tone, named after its SHA-256 the way a real
sticker is. Usage: make_test_stickers.py <output folder>
"""
import hashlib
import os
import sys
from fractions import Fraction

import av
import numpy as np

FPS, SECONDS, RATE = 25, 2.5, 44100


def make(path, width, height, color, tone):
    with av.open(path, 'w', options={'movflags': 'faststart'}) as output:
        video = output.add_stream('libx264', rate=FPS)
        video.width, video.height, video.pix_fmt = width, height, 'yuv420p'
        audio = output.add_stream('aac', rate=RATE)
        audio.layout = 'mono'
        for index in range(int(FPS * SECONDS)):
            image = np.full((height, width, 3), color, np.uint8)
            left = int((width - 80) * index / (FPS * SECONDS))
            top = height // 2 - 40
            image[top:top + 80, left:left + 80] = 255
            frame = av.VideoFrame.from_ndarray(image, format='rgb24')
            frame.pts, frame.time_base = index, Fraction(1, FPS)
            output.mux(video.encode(frame))
        output.mux(video.encode(None))
        samples = (np.sin(2 * np.pi * tone * np.arange(int(RATE * SECONDS)) / RATE) * 0.3).astype(np.float32)
        for start in range(0, len(samples), 1024):
            frame = av.AudioFrame.from_ndarray(samples[start:start + 1024].reshape(1, -1), format='fltp', layout='mono')
            frame.sample_rate, frame.pts, frame.time_base = RATE, start, Fraction(1, RATE)
            output.mux(audio.encode(frame))
        output.mux(audio.encode(None))


folder = sys.argv[1]
for name, width, height, color, tone in [
    ('a', 360, 640, (40, 90, 220), 440), ('b', 640, 360, (230, 120, 30), 550), ('c', 480, 480, (40, 160, 80), 660)]:
    temporary = os.path.join(folder, name + '.mp4')
    make(temporary, width, height, color, tone)
    with open(temporary, 'rb') as file:
        digest = hashlib.sha256(file.read()).hexdigest()
    os.replace(temporary, os.path.join(folder, digest + '.mp4'))
    print(name, digest)
