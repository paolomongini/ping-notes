#!/usr/bin/env python3
"""Draws the Ping Notes icon and puts it in every platform's place.

The icon: a P (bar + post-it) holding an i (a pen standing upright, whose
dot is an ink blot on the post-it). White with the light theme, satin dark
grey with the dark one and where only one icon is possible.

Usage, from anywhere: docs/pin/icon/make_icon.py
Needs inkscape and ImageMagick. Plain shapes and gradients only in the SVG
shown by the app: flutter_svg does not draw filters.
"""
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
ICONS = ROOT / 'assets/icon'

SATIN = (('#4a4a50', '#26262a'), ('#ffffff', '#dcdce0'))
LIGHT = (('#ffffff', '#e9e9ec'), ('#2a2a2e', '#0b0b0d'))
INK, INK_LIGHT = '#16255c', '#2f49a8'

# The i stands on the baseline of the P, its nib just inside the post-it.
TOP, BASE = 164, 860
BAR_X, BAR_W = 246, 128
NOTE_X, SIDE = 374, 404
PEN_X, PEN_W = 604, 112
NIB_TIP = 446

RIGHT, BOTTOM = NOTE_X + SIDE, TOP + SIDE
FOLD = 92
PEN_L, PEN_R = PEN_X - PEN_W / 2, PEN_X + PEN_W / 2
SHOULDER = BOTTOM + 34


def defs(background, bar):
    return f'''<defs>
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
  </defs>'''


def bars(fill='url(#bar)', ring='#ffc107'):
    ring = f'<rect x="{PEN_L}" y="{SHOULDER + 44}" width="{PEN_W}" height="12" fill="{ring}"/>' if ring else ''
    return f'''<g id="bars">
    <rect x="{BAR_X}" y="{TOP}" width="{BAR_W}" height="{BASE - TOP}" rx="10" fill="{fill}"/>
    <path d="M{PEN_L} {SHOULDER}q0 -14 14 -14h{PEN_W - 28}q14 0 14 14V{BASE - 10}q0 10 -10 10H{PEN_L + 10}q-10 0 -10 -10Z" fill="{fill}"/>
    {ring}
  </g>'''


NOTE_SHAPE = f'M{NOTE_X} {TOP}H{RIGHT}V{BOTTOM - FOLD}L{RIGHT - FOLD} {BOTTOM}H{NOTE_X}Z'


def note():
    return f'''<g id="postit">
    <path d="{NOTE_SHAPE}" fill="url(#note)"/>
    <path d="M{RIGHT} {BOTTOM - FOLD}L{RIGHT - FOLD} {BOTTOM}Q{RIGHT - FOLD + 6} {BOTTOM - FOLD + 14} {RIGHT} {BOTTOM - FOLD}Z" fill="url(#fold)"/>
    <rect x="{NOTE_X}" y="{TOP}" width="26" height="{SIDE}" fill="#000" opacity="0.10"/>
  </g>'''


def ink(fill=INK, light=INK_LIGHT, slit='#ffcb1a'):
    detail = f'''<path d="M{PEN_X} {NIB_TIP + 22}V{BOTTOM - 34}" stroke="{slit}" stroke-width="7"/>
    <circle cx="{PEN_X}" cy="{BOTTOM - 28}" r="11" fill="{slit}"/>
    <ellipse cx="{PEN_X - 26}" cy="296" rx="19" ry="11" transform="rotate(-35 {PEN_X - 26} 296)" fill="{light}"/>''' if slit else ''
    return f'''<g id="ink" fill="{fill}">
    <path d="M{PEN_X} {NIB_TIP}C{PEN_X + 12} {NIB_TIP + 42} {PEN_R - 8} {BOTTOM - 50} {PEN_R - 8} {BOTTOM}V{SHOULDER - 12}H{PEN_L + 8}V{BOTTOM}C{PEN_L + 8} {BOTTOM - 50} {PEN_X - 12} {NIB_TIP + 42} {PEN_X} {NIB_TIP}Z"/>
    <path d="M{PEN_X} 250c30 -8 58 6 68 30c9 20 25 24 23 46c-2 21 -20 25 -28 42c-10 22 -34 32 -60 27c-20 -4 -31 8 -49 -3c-17 -11 -13 -27 -23 -43c-11 -18 -16 -34 -6 -52c8 -15 24 -15 34 -27c11 -13 24 -16 41 -20Z"/>
    <circle cx="{PEN_X + 104}" cy="266" r="13"/>
    <circle cx="{PEN_X - 92}" cy="384" r="10"/>
    {detail}
  </g>'''


def svg(body, head=''):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" '
            f'viewBox="0 0 1024 1024">\n  {head}\n  {body}\n</svg>\n')


def full(theme, *, rounded=False, scale=1.0):
    """The whole icon; [scale] < 1 leaves a transparent edge around it."""
    corners = ' rx="230"' if rounded else ''
    body = (f'<rect width="1024" height="1024"{corners} fill="url(#bg)"/>\n  '
            f'{note()}\n  {ink()}\n  {bars()}')
    if scale != 1:
        shift = 512 * (1 - scale)
        body = f'<g transform="translate({shift:g} {shift:g}) scale({scale:g})">{body}</g>'
    return svg(body, defs(*theme))


# Android cuts the icon to a circle or another shape: inside the safe zone.
SAFE = 'translate(133 133) scale(0.74)'


def mono():
    """One color: the ink is a hole in the post-it."""
    mask = (f'<mask id="holes" maskUnits="userSpaceOnUse" x="0" y="0" width="1024" height="1024">'
            f'<rect width="1024" height="1024" fill="#fff"/>{ink("#000", slit=None)}</mask>')
    return svg(f'<g transform="{SAFE}"><path d="{NOTE_SHAPE}" fill="#fff" mask="url(#holes)"/>'
               f'{bars("#fff", ring=None)}</g>', f'<defs>{mask}</defs>')


SVGS = {
    'icon': full(SATIN, rounded=True),
    'icon_linux': full(SATIN, rounded=True, scale=0.92),
    'icon_macos': full(SATIN, rounded=True, scale=0.8),
    'icon_opaque': full(LIGHT),
    'icon_ios_dark': full(SATIN),
    'icon_ios_tintable': full((('#2c2c2e', '#000000'), ('#ffffff', '#ffffff')))
        .replace('#ffd42e', '#b4b4b4').replace('#ffc107', '#a0a0a0')
        .replace('#fff0ab', '#e0e0e0').replace('#f0ad00', '#909090')
        .replace('#ffcb1a', '#a8a8a8').replace(INK, '#1c1c1c').replace(INK_LIGHT, '#5a5a5a'),
    'icon_maskable': svg(f'<g transform="{SAFE}">{note()}{ink()}{bars()}</g>', defs(*SATIN)),
    'icon_monochrome': mono(),
}


def run(*args):
    subprocess.run([str(a) for a in args], check=True, stderr=subprocess.DEVNULL)


def resize(name, size, to, *, opaque=False):
    run('magick', ICONS / f'{name}.png', '-filter', 'Lanczos', '-resize', f'{size}x{size}',
        *(('-alpha', 'off') if opaque else ()), '-strip', to)


def apple_icon(folder):
    """The layered icon of iOS and macOS 26: the bars change color with the theme."""
    assets = folder / 'Assets'
    for old in assets.glob('*.svg'):
        old.unlink()
    (assets / 'bars.svg').write_text(svg(bars('#fff', ring=None)))
    (assets / 'ink.svg').write_text(svg(ink(slit=None)))
    (assets / 'postit.svg').write_text(svg(note(), defs(*LIGHT)))

    def fills(light, dark, tinted=None):
        result = [{'value': {'automatic-gradient': light}},
                  {'appearance': 'dark', 'value': {'automatic-gradient': dark}}]
        if tinted:
            result.append({'appearance': 'tinted', 'value': {'automatic-gradient': tinted}})
        return result

    def layer(name, fill=None):
        result = {'glass': False, 'image-name': f'{name}.svg', 'name': name,
                  'position': {'scale': 1, 'translation-in-points': [0, 0]}}
        if fill:
            result = {'fill-specializations': fill, **result}
        return result

    white, black = 'srgb:1.00000,1.00000,1.00000,1.00000', 'srgb:0.08000,0.08000,0.09000,1.00000'
    file = folder / 'icon.json'
    icon = json.loads(file.read_text())
    icon['fill-specializations'] = fills(white, 'srgb:0.22000,0.22000,0.24000,1.00000')
    icon['groups'][0]['layers'] = [
        layer('bars', fills(black, white, 'extended-gray:1.00000,1.00000')),
        layer('ink'),
        layer('postit'),
    ]
    icon['groups'][0]['translucency']['enabled'] = False
    file.write_text(json.dumps(icon, indent=2) + '\n')


def main():
    for name, text in SVGS.items():
        (ICONS / f'{name}.svg').write_text(text)
        # One at a time: inkscape crashes when started more than once.
        run('inkscape', ICONS / f'{name}.svg', '-w', 1024, '-h', 1024, '-o', ICONS / f'{name}.png')
    for file in (ICONS / 'resized').glob('icon-*.png'):
        resize('icon_linux', int(re.search(r'-(\d+)x', file.name)[1]), file)
    res = ROOT / 'android/app/src/main/res'
    for density, size in (('mdpi', 48), ('hdpi', 72), ('xhdpi', 96), ('xxhdpi', 144), ('xxxhdpi', 192)):
        folder = res / f'mipmap-{density}'
        resize('icon', size, folder / 'ic_launcher.png')
        resize('icon_maskable', size * 9 // 4, folder / 'ic_launcher_foreground.png')
        resize('icon_monochrome', size * 9 // 4, folder / 'ic_launcher_monochrome.png')
    for system, prefix in (('ios', 'Icon-App-'), ('macos', 'app_icon-')):
        for file in (ROOT / system / 'Runner/Assets.xcassets/AppIcon.appiconset').glob('*.png'):
            size, scale = re.search(r'([\d.]+)x[\d.]+@(\d)x', file.name).groups()
            name = ('icon_macos' if system == 'macos' else 'icon_ios_dark' if 'Dark' in file.name
                    else 'icon_ios_tintable' if 'Tinted' in file.name else 'icon_opaque')
            # The App Store refuses an iOS icon with an alpha channel.
            resize(name, round(float(size) * int(scale)), file, opaque=system == 'ios')
    run('magick', ICONS / 'icon.png', '-define', 'icon:auto-resize=256,128,96,64,48,32,24,16',
        ROOT / 'windows/runner/resources/app_icon.ico')
    apple_icon(ROOT / 'ios/Runner/AppIcon.icon')
    apple_icon(ROOT / 'macos/AppIcon.icon')
    shown = ['icon_opaque', 'icon_ios_dark', 'icon_linux', 'icon_ios_tintable', 'icon_maskable', 'icon_monochrome']
    run('magick', 'montage', *(ICONS / f'{n}.png' for n in shown), '-tile', '3x2',
        '-geometry', '320x320+24+24', '-background', '#8fa3b8', HERE / 'preview.png')


main()
