"""Regenerates the WEAPONS table in tools/studio/install_weapons.luau from
assets/weapons/*/manifest.json (written by build_weapons.py). Plain Python,
run from the repo root after a build:

    python tools/blender/gen_install_weapons.py
"""

import json
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
WEAPONS = ("greatsword", "battleaxe", "messer")
SCRIPT = os.path.join(ROOT, "tools", "studio", "install_weapons.luau")


def lua_list(values):
    return "{" + ", ".join(repr(v) for v in values) + "}"


def main():
    rows = []
    for file in WEAPONS:
        with open(os.path.join(ROOT, "assets", "weapons", file, "manifest.json"), encoding="utf-8") as fh:
            m = json.load(fh)
        attrs = ", ".join(f"{k} = {v!r}" for k, v in m["attributes"].items())
        rows.append(f'\t{{ name = "{m["weapon"]}", file = "{file}", primary = "{m["primary"]}", '
                    f'attributes = {{ {attrs} }}, parts = {{')
        for e in m["parts"]:
            rows.append(f'\t\t{{ name = "{e["name"]}", material = "{e["robloxMaterial"]}", color = {lua_list(e["color"])}, '
                        f'offset = {lua_list(e["offset"])}, size = {lua_list(e["size"])} }},')
        rows.append("\t} },")
    with open(SCRIPT, encoding="utf-8", newline="") as fh:
        text = fh.read()
    nl = "\r\n" if "\r\n" in text else "\n"
    block = "local WEAPONS = {" + nl + nl.join(rows) + nl + "}" + nl
    new, count = re.subn(r"local WEAPONS = \{\r?\n.*?\n\}\r?\n", lambda _: block, text, count=1, flags=re.S)
    if count != 1:
        raise SystemExit("WEAPONS table not found in " + SCRIPT)
    with open(SCRIPT, "w", encoding="utf-8", newline="") as fh:
        fh.write(new)
    print(f"{len(WEAPONS)} weapons written to tools/studio/install_weapons.luau")


if __name__ == "__main__":
    main()
