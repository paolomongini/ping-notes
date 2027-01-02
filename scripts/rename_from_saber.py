#!/usr/bin/env python3
"""Gives the code that comes from Saber the names of Ping Notes.

It can be run again at any time. To merge a new version of Saber, run it first
on a branch with that version and commit, then merge that branch: otherwise
every import is a conflict.

Left alone on purpose: credits and licenses, links to Saber's issues, the code
that imports Saber's notes, and the names inside files (.sbn2): changing those
would lose people's notes.
"""

import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_ID = "io.github.paolomongini.pingnotes"

MOVES = {
    "lib/components/theming/saber_theme.dart": "lib/components/theming/ping_theme.dart",
    "lib/data/saber_version.dart": "lib/data/ping_version.dart",
    "lib/data/nextcloud/saber_syncer.dart": "lib/data/nextcloud/ping_syncer.dart",
    "android/app/src/main/kotlin/com/adilhanney/saber/MainActivity.kt":
        "android/app/src/main/kotlin/io/github/paolomongini/pingnotes/MainActivity.kt",
    "flatpak/com.adilhanney.saber.desktop": f"flatpak/{APP_ID}.desktop",
    "flatpak/com.adilhanney.saber.metainfo.xml": f"flatpak/{APP_ID}.metainfo.xml",
}

# What only speaks of Saber: its descriptions and pictures for the stores, and
# the prices of its server.
REMOVED = re.compile(
    r"^metadata/(?!en-US/)[^/]+/(images/|(title|short_description|full_description)\.txt$)"
    r"|^pricing(-cs)?\.md$"
)

SKIP = re.compile(
    r"^(submodules|metadata|docs|test/samples|test/sbn_examples|packages/onyxsdk_pen)/"
    r"|^(README|CONTRIBUTING|LICENSE|CLAUDE)\.md$|^scripts/rename_from_saber\.py$"
    # They look for the files of when the app had the old name.
    r"|(^|/)old_names(_test)?\.dart$"
    r"|\.g\.dart$|\.(png|jpg|svg|ico|sbn2?|sba|pdf|ttf|json)$"
)

RULES = [
    (r"package:saber/", "package:ping_notes/"),
    (r"\bsaber_(theme|version|syncer)\b", r"ping_\1"),
    (r"\bSaber(Theme\w*|Version|Sync\w*|LoginFlow|QuillStyles)\b", r"Ping\1"),
    (r"\bsaber(\w+FontFallbacks)\b", r"ping\1"),
    (r"\bkSaber([A-Z]\w+)\b", r"kPing\1"),
    (r"\bnewToSaber\b", "newToPing"),
    (r"com\.adilhanney\.saber", APP_ID),
    (r"saber-notes/saber/blob/main\b", "paolomongini/ping-notes/blob/pin"),
    (r"(raw\.githubusercontent\.com)/saber-notes/saber/main\b", r"\1/paolomongini/ping-notes/pin"),
    # Not its issues, the image of its tests and the link that thanks it (#readme).
    (
        r"saber-notes/saber(?!/(issues|pull|tree|commits)\b|_test_env|#readme)",
        "paolomongini/ping-notes",
    ),
]

# Texts only about Saber's own server, which Ping does not offer.
ITS_SERVER = re.compile(
    r"^ +(signup|saberNcServer|otherNcServer|loginWithSaber|sponsorButton)(\([^:]*\))?: .*\n"
    r"|^(?! +a: ).*adilhanney@disroot\.org.*\n"
    # In Japanese the whole answer is one line.
    r"|(?<=。)Saber公式[^。]*。|(?<=。)[^。\n]*adilhanney@disroot\.org[^。]*。",
    re.MULTILINE,
)

# The name in the texts, also with the endings of other languages, but not where
# they name its author.
TEXTS = (r"Saber[A-Za-zÀ-ž]*|سابر|세이버", "Ping Notes")
ABOUT_SABER = re.compile(r"©")


def main():
    for old, new in MOVES.items():
        if (ROOT / old).exists():
            (ROOT / new).parent.mkdir(parents=True, exist_ok=True)
            subprocess.run(["git", "mv", old, new], cwd=ROOT, check=True)
    files = subprocess.run(
        ["git", "ls-files"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout.splitlines()
    removed = [name for name in files if REMOVED.search(name)]
    for start in range(0, len(removed), 200):
        part = removed[start : start + 200]
        subprocess.run(["git", "rm", "-q", "--", *part], cwd=ROOT, check=True)
    for name in files:
        path = ROOT / name
        if SKIP.search(name) or not path.is_file():
            continue
        try:
            before = path.read_bytes().decode()
        except UnicodeDecodeError:
            continue
        text = before
        for pattern, new in RULES:
            text = re.sub(pattern, new, text)
        if re.search(r"^lib/i18n/.*\.yaml$", name):
            text = ITS_SERVER.sub("", text)
            text = "".join(
                line if ABOUT_SABER.search(line) else re.sub(*TEXTS, line)
                for line in text.splitlines(keepends=True)
            )
        if text != before:
            path.write_bytes(text.encode())


if __name__ == "__main__":
    main()
