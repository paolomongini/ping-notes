#!/usr/bin/env python3
"""Draws the Ping Notes icon: a P (bar + post-it) holding an i (a pen
standing upright, whose dot is an ink blot on the post-it).

Usage: make_icon.py OUT_DIR   writes one SVG per variant.
Plain shapes and gradients only: flutter_svg does not draw filters.
"""
import sys
from pathlib import Path

VARIANTS = {
    # name: background (top, bottom), bar and pen (light side, dark side)
    'black': (('#0b0b0d', '#000000'), ('#ffffff', '#dcdce0')),
    'satin': (('#4a4a50', '#26262a'), ('#ffffff', '#dcdce0')),
    'light': (('#ffffff', '#e9e9ec'), ('#2a2a2e', '#0b0b0d')),
}
INK, INK_LIGHT = '#16255c', '#2f49a8'

# The i stands on the baseline of the P, its nib just inside the post-it.
BASE, TOP = 860, 164
BAR = (246, 128)          # x, width
NOTE = (374, TOP, 404)    # x, y, side
PEN_X, PEN_W = 604, 112
NIB_TIP = 446


def icon(background, bar):
    x, y, side = NOTE
    right, bottom = x + side, y + side
    fold = 92
    left_pen, right_pen = PEN_X - PEN_W / 2, PEN_X + PEN_W / 2
    shoulder = bottom + 34
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0.35" y2="1">
      <stop offset="0" stop-color="{background[0]}"/><stop offset="1" stop-color="{background[1]}"/>
    </linearGradient>
    <linearGradient id="bar" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="{bar[0]}"/><stop offset="1" stop-color="{bar[1]}"/>
    </linearGradient>
    <linearGradient id="note" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#ffd42e"/><stop offset="1" stop-color="#ffc107"/>
    </linearGradient>
    <linearGradient id="fold" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#fff0ab"/><stop offset="1" stop-color="#f0ad00"/>
    </linearGradient>
  </defs>
  <rect id="background" width="1024" height="1024" fill="url(#bg)"/>
  <rect id="stem" x="{BAR[0]}" y="{TOP}" width="{BAR[1]}" height="{BASE - TOP}" rx="10" fill="url(#bar)"/>
  <g id="postit">
    <path d="M{x} {y}H{right}V{bottom - fold}L{right - fold} {bottom}H{x}Z" fill="url(#note)"/>
    <path d="M{right} {bottom - fold}L{right - fold} {bottom}Q{right - fold + 6} {bottom - fold + 14} {right} {bottom - fold}Z" fill="url(#fold)"/>
    <rect x="{x}" y="{y}" width="26" height="{side}" fill="#000" opacity="0.10"/>
  </g>
  <g id="pen">
    <path d="M{PEN_X} {NIB_TIP}C{PEN_X + 12} {NIB_TIP + 42} {right_pen - 8} {bottom - 50} {right_pen - 8} {bottom}V{shoulder}H{left_pen + 8}V{bottom}C{left_pen + 8} {bottom - 50} {PEN_X - 12} {NIB_TIP + 42} {PEN_X} {NIB_TIP}Z" fill="{INK}"/>
    <path d="M{PEN_X} {NIB_TIP + 22}V{bottom - 34}" stroke="#ffcb1a" stroke-width="7"/>
    <circle cx="{PEN_X}" cy="{bottom - 28}" r="11" fill="#ffcb1a"/>
    <path d="M{left_pen} {shoulder}q0 -14 14 -14h{PEN_W - 28}q14 0 14 14V{BASE - 10}q0 10 -10 10H{left_pen + 10}q-10 0 -10 -10Z" fill="url(#bar)"/>
    <rect x="{left_pen}" y="{shoulder + 44}" width="{PEN_W}" height="12" fill="#ffc107"/>
  </g>
  <g id="blot" fill="{INK}">
    <path d="M{PEN_X} 250c30 -8 58 6 68 30c9 20 25 24 23 46c-2 21 -20 25 -28 42c-10 22 -34 32 -60 27c-20 -4 -31 8 -49 -3c-17 -11 -13 -27 -23 -43c-11 -18 -16 -34 -6 -52c8 -15 24 -15 34 -27c11 -13 24 -16 41 -20Z"/>
    <circle cx="{PEN_X + 104}" cy="266" r="13"/>
    <circle cx="{PEN_X - 92}" cy="384" r="10"/>
    <ellipse cx="{PEN_X - 26}" cy="296" rx="19" ry="11" transform="rotate(-35 {PEN_X - 26} 296)" fill="{INK_LIGHT}"/>
  </g>
</svg>
'''


out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
for name, colors in VARIANTS.items():
    (out / f'ping_{name}.svg').write_text(icon(*colors))
