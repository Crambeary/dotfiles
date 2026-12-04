#!/usr/bin/env python3
"""Add Orca's logo to the pinned upstream SketchyBar app font.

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
glyph_name = "marc_orca"
codepoint = 0xEFFF
if codepoint in font.getBestCmap():
    raise SystemExit("Orca codepoint is already in use")

# Fit the source logo inside the upstream font's 1411 x 1000 cell.
path = ET.parse(Path(__file__).with_name("orca.svg")).find(".//{http://www.w3.org/2000/svg}path")
pen = TTGlyphPen(None)
scale = 1000 / 318.60232
transform = (scale, 0, 0, -scale, 205.5 - 6.6666669 * scale, 818 + 70.666669 * scale)
parse_path(path.attrib["d"], TransformPen(Cu2QuPen(pen, max_err=1, reverse_direction=True), transform))
font.setGlyphOrder(font.getGlyphOrder() + [glyph_name])
font["glyf"][glyph_name] = pen.glyph()
font["hmtx"][glyph_name] = (1411, 205)
for table in font["cmap"].tables:
    if table.isUnicode():
        table.cmap[codepoint] = glyph_name

names = {1: "Marc SketchyBar App Icons", 3: "Marc SketchyBar App Icons 3.0.40", 4: "Marc SketchyBar App Icons", 6: "MarcSketchyBarAppIcons"}
for record in font["name"].names:
    if record.nameID in names:
        record.string = names[record.nameID].encode(record.getEncoding())
font.save(destination)
