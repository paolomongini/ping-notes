#!/usr/bin/env python3
"""Makes the fixtures of readme_images_test.dart: a drawing of a cell
(cell.png, needs Inkscape) and words as pen strokes (words.json).

The words follow the single-line font EMS Tech, by Sheldon B. Michaels, from
Architects Daughter by Kimberly Geswein (SIL Open Font License), which comes
with Inkscape.
"""

import json
import math
import random
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).parent
FONT = "/usr/share/inkscape/extensions/svg_fonts/EMSTech.svg"
WORDS = [
    "Nucleus", "Nucleolus", "Mitochondrion", "Membrane", "Cytoplasm", "Ribosomes",
    "DNA", "RNA", "Protein", "damped", "ideal",
    "crest", "trough", "on the exam!", "why?", "ask in class", "buy a rope", "do this first",
    "Inclined plane", "N", "mg", "friction", "energy, not matter", "node", "same speed",
    "My examples", "loose rope: slow", "tight rope: fast",
    "leg", "hypotenuse", "Light", "it is a wave too", "it travels in a vacuum",
    "300 000 km every second", "from the book",
]
random.seed(4)


def cell():
    parts = []
    add = parts.append

    def blob(cx, cy, rx, ry, wobble, n=9):
        """A closed smooth outline, a bit irregular."""
        points = []
        for i in range(n):
            angle = 2 * math.pi * i / n
            k = 1 + random.uniform(-wobble, wobble)
            points.append((cx + rx * k * math.cos(angle), cy + ry * k * math.sin(angle)))
        path = ""
        for i in range(n):
            a, b, c, d = (points[(i + j - 1) % n] for j in range(4))
            if not path:
                path = f"M{b[0]:.1f},{b[1]:.1f}"
            path += (
                f" C{b[0] + (c[0] - a[0]) / 6:.1f},{b[1] + (c[1] - a[1]) / 6:.1f}"
                f" {c[0] - (d[0] - b[0]) / 6:.1f},{c[1] - (d[1] - b[1]) / 6:.1f}"
                f" {c[0]:.1f},{c[1]:.1f}"
            )
        return path + "Z"

    outline = blob(435, 320, 262, 212, 0.045)
    add(f'<path d="{outline}" fill="url(#body)" stroke="#c2577f" stroke-width="11"/>')
    add(f'<path d="{outline}" fill="none" stroke="#f7c1d4" stroke-width="4"/>')
    for x, y, turn in [(290, 215, -28), (300, 415, 35), (590, 235, 55)]:
        add(f'<g transform="translate({x},{y}) rotate({turn})">'
            '<ellipse rx="50" ry="25" fill="#f59e5b" stroke="#b45309" stroke-width="4"/>'
            '<path d="M-38,0 q6,-22 12,0 t12,0 t12,0 t12,0 t12,0 t12,0" fill="none"'
            ' stroke="#b45309" stroke-width="4" stroke-linecap="round"/></g>')
    for i in range(5):
        r = 122 + i * 12
        add(f'<path d="M{455 + r * math.cos(0.55):.1f},{310 + r * math.sin(0.55):.1f}'
            f' A{r},{r} 0 0 1 {455 + r * math.cos(1.45):.1f},{310 + r * math.sin(1.45):.1f}"'
            ' fill="none" stroke="#7c9fd6" stroke-width="6" stroke-linecap="round"/>')
    add('<circle cx="455" cy="300" r="98" fill="url(#nucleus)" stroke="#5b3a93" stroke-width="7"/>')
    add('<circle cx="478" cy="280" r="33" fill="#5b3a93"/><circle cx="469" cy="271" r="10" fill="#8b6cc0"/>')
    placed = 0
    while placed < 46:
        angle, r = random.uniform(0, 2 * math.pi), random.uniform(0.5, 0.86)
        x, y = 435 + 250 * r * math.cos(angle), 320 + 200 * r * math.sin(angle)
        if math.dist((x, y), (455, 300)) < 112:
            continue
        add(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="4.5" fill="#0f766e"/>')
        placed += 1
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" width="870" height="640">
<defs><radialGradient id="body"><stop offset="0" stop-color="#fff4f7"/>
<stop offset="1" stop-color="#fbd3e0"/></radialGradient>
<radialGradient id="nucleus" cx="0.4" cy="0.35"><stop offset="0" stop-color="#d9c8f5"/>
<stop offset="1" stop-color="#a58ad6"/></radialGradient></defs>
<rect width="870" height="640" rx="14" fill="#f8fafc"/>{"".join(parts)}</svg>'''
    with tempfile.NamedTemporaryFile("w", suffix=".svg") as file:
        file.write(svg)
        file.flush()
        subprocess.run(["inkscape", file.name, "-w", "1305", "-o", HERE / "cell.png"], check=True)


def flatten(path):
    """The strokes of a glyph, as lists of points."""
    strokes, at = [], (0, 0)
    for command, numbers in re.findall(r"([MLC])([^MLCZ]*)", path):
        n = [float(v) for v in re.findall(r"-?[\d.]+", numbers)]
        points = list(zip(n[::2], n[1::2]))
        if command == "M":
            strokes.append([points[0]])
            strokes[-1] += points[1:]
        elif command == "L":
            strokes[-1] += points
        else:
            for i in range(0, len(points), 3):
                b, c, d = points[i : i + 3]
                for k in range(1, 9):
                    t, u = k / 8, 1 - k / 8
                    strokes[-1].append(tuple(
                        u**3 * at[j] + 3 * u * u * t * b[j] + 3 * u * t * t * c[j] + t**3 * d[j]
                        for j in (0, 1)))
                at = d
        at = strokes[-1][-1]
    return strokes


def words():
    glyphs = {}
    for glyph in ET.parse(FONT).iter("{http://www.w3.org/2000/svg}glyph"):
        glyphs[glyph.get("unicode")] = (float(glyph.get("horiz-adv-x", 378)), glyph.get("d", ""))
    result = {}
    for word in WORDS:
        x, strokes = 0.0, []
        for letter in word:
            advance, path = glyphs[letter]
            up = random.uniform(-14, 14)  # hands do not keep a straight line
            for stroke in flatten(path):
                strokes.append([[round((x + px) / 1000, 3), round((-py + up) / 1000, 3)] for px, py in stroke])
            x += advance
        result[word] = {"width": round(x / 1000, 3), "strokes": strokes}
    (HERE / "words.json").write_text(json.dumps(result, separators=(",", ":")) + "\n")


cell()
words()
