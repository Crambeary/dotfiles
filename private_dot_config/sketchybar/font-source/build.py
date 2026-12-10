#!/usr/bin/env python3
"""Add custom logos to the pinned upstream SketchyBar app font.

Requires fonttools 4.60.2. See README.md for the input and build command.
"""
import hashlib
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path
from fontTools.ttLib import TTFont

source, destination = map(Path, sys.argv[1:])
expected = "77e084272e8e9f1fceb4056768664c538cc9b99fd218d1f2610b3ea5dc2e9e81"
if hashlib.sha256(source.read_bytes()).hexdigest() != expected:
    raise SystemExit("Unexpected upstream font checksum")

font = TTFont(source, recalcTimestamp=False)
# Fit each source logo inside the upstream font's 1411 x 1000 cell.
logos = [
    ("orca", 0xEFFF, 318.60232, 6.6666669, 70.666669),
    ("thincast", 0xEFFE, 256, 0, 0),
    ("woday", 0xEFFD, 768, 0, 0),
]
for name, codepoint, size, x, y in logos:
    glyph_name = f"marc_{name}"
    if codepoint in font.getBestCmap():
        raise SystemExit(f"{name} codepoint is already in use")
    path = ET.parse(Path(__file__).with_name(f"{name}.svg")).find(".//{http://www.w3.org/2000/svg}path")
    pen = TTGlyphPen(None)
    scale = 1000 / size
    transform = (scale, 0, 0, -scale, 205.5 - x * scale, 818 + y * scale)
    parse_path(path.attrib["d"], TransformPen(Cu2QuPen(pen, max_err=1, reverse_direction=True), transform))
    font.setGlyphOrder(font.getGlyphOrder() + [glyph_name])
    glyph = pen.glyph()
    if name == "woday":
        glyph.recalcBounds(font["glyf"])
        # Center the actual outline, including its side bearings and baseline.
        centered = TTGlyphPen(None)
        offset = (round((1411 - glyph.xMin - glyph.xMax) / 2),
                  round((636 - glyph.yMin - glyph.yMax) / 2) + 125)
        glyph.draw(TransformPen(centered, (1, 0, 0, 1, *offset)), font["glyf"])
        glyph = centered.glyph()
        glyph.recalcBounds(font["glyf"])
    font["glyf"][glyph_name] = glyph
    font["hmtx"][glyph_name] = (1411, glyph.xMin if name == "woday" else 205)
    for table in font["cmap"].tables:
        if table.isUnicode():
            table.cmap[codepoint] = glyph_name

names = {1: "Marc SketchyBar App Icons", 3: "Marc SketchyBar App Icons 3.0.40", 4: "Marc SketchyBar App Icons", 6: "MarcSketchyBarAppIcons"}
for record in font["name"].names:
    if record.nameID in names:
        record.string = names[record.nameID].encode(record.getEncoding())
font.save(destination)
