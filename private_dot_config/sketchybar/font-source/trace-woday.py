#!/usr/bin/env python3
"""Trace the red mascot from Woday's official favicon into a font outline.

Requires Pillow 11.3.0 and opencv-python-headless 4.12.0.88.
"""
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

directory = Path(__file__).parent
image = np.array(Image.open(directory / "woday-favicon.webp").convert("RGB"))
red, green, blue = (image[:, :, i].astype(np.int16) for i in range(3))
mask = ((red > 80) & (red > green * 1.4) & (red > blue * 1.4)).astype(np.uint8) * 255
contours, _ = cv2.findContours(mask, cv2.RETR_CCOMP, cv2.CHAIN_APPROX_SIMPLE)
paths = []
for contour in contours:
    if abs(cv2.contourArea(contour)) < 500:
        continue
    points = cv2.approxPolyDP(contour, 1.5, True).reshape(-1, 2)
    paths.append("M" + " L".join(f"{x} {y}" for x, y in points) + " Z")
(directory / "woday.svg").write_text(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 768 768">\n'
    f'  <path d="{" ".join(paths)}"/>\n</svg>\n'
)
