"""Regenerates the PIECES table in tools/studio/install_armor.luau from
assets/armor/manifest.json (written by build_armor.py). Plain Python, run
from the repo root after a build:

    python tools/blender/gen_install.py
"""

import json
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MANIFEST = os.path.join(ROOT, "assets", "armor", "manifest.json")
SCRIPT = os.path.join(ROOT, "tools", "studio", "install_armor.luau")


def lua_list(values):
    return "{" + ", ".join(repr(v) for v in values) + "}"


def main():
    with open(MANIFEST, encoding="utf-8") as fh:
        manifest = json.load(fh)
    rows = []
    for set_name, entries in manifest["sets"].items():
        for e in entries:
            rows.append(
                f'\t{{ set = "{set_name}", name = "{e["name"]}", limb = "{e["limb"]}", material = "{e["robloxMaterial"]}", '
                f'color = {lua_list(e["color"])}, offset = {lua_list(e["offset"])}, size = {lua_list(e["size"])} }},'
            )
    with open(SCRIPT, encoding="utf-8", newline="") as fh:
        text = fh.read()
    nl = "\r\n" if "\r\n" in text else "\n"
    block = "local PIECES = {" + nl + nl.join(rows) + nl + "}" + nl
    new, count = re.subn(r"local PIECES = \{\r?\n.*?\n\}\r?\n", lambda _: block, text, count=1, flags=re.S)
    if count != 1:
        raise SystemExit("PIECES table not found in " + SCRIPT)
    with open(SCRIPT, "w", encoding="utf-8", newline="") as fh:
        fh.write(new)
    print(f"{len(rows)} pieces written to tools/studio/install_armor.luau")


if __name__ == "__main__":
    main()
