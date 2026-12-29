#!/usr/bin/env python3
"""Writes ios/CraftPad/Resources/THIRD-PARTY-CRAFTPAD.txt: the licences of what CraftPad links that
SolidCraft's own THIRD-PARTY-LICENSES.txt does not list (UniFFI, versions that differ, one font).
The app shows it beside SolidCraft's list (Acerca de > Licencias).

    scripts/third-party.py           # after changing Cargo.lock or SOLIDCRAFT_REV
    scripts/third-party.py --check   # fails if the file is out of date (CI)

Needs ./solidcraft (scripts/fetch-solidcraft.sh) and cargo.
"""
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "ios/CraftPad/Resources/THIRD-PARTY-CRAFTPAD.txt"
UPSTREAM = ROOT / "solidcraft/THIRD-PARTY-LICENSES.txt"
FONT = ROOT / "solidcraft/crates/sketch/assets/fonts/drawing-symbols"
MPL = ROOT / "scripts/MPL-2.0.txt"
RULE = "=" * 80
LICENCE_FILE = re.compile(r"(licen[sc]e|copying|notice|unlicense)", re.I)


def generate():
    listed = set(re.findall(r"^(\S+) (\S+)  \(", UPSTREAM.read_text(encoding="utf-8"), re.M))
    meta = json.loads(subprocess.run(
        ["cargo", "metadata", "--format-version", "1", "--locked"],
        cwd=ROOT, check=True, stdout=subprocess.PIPE).stdout)
    crates = sorted(
        (p for p in meta["packages"] if p["source"] and (p["name"], p["version"]) not in listed),
        key=lambda p: (p["name"], p["version"]))
    out = [
        "Software de terceros en CraftPad",
        "",
        "Bibliotecas de CraftPad que no figuran en la lista de SolidCraft, que se muestra aparte.",
        "Incluye herramientas de compilación. Generado por scripts/third-party.py.",
        "",
        "Las bibliotecas con licencia MPL-2.0 (UniFFI y smartstring) se usan sin modificar. Su código",
        "fuente está en la dirección que acompaña a cada una y en https://crates.io.",
        "backtrace 0.3.77 (MIT OR Apache-2.0) lleva un cambio en src/symbolize/gimli/libs_macos.rs",
        "para compilar en iOS; está en vendor/backtrace, en https://github.com/nicoloaiza/craftpad.",
        "",
    ]
    texts, bare = {}, []
    for p in crates:
        name = f"{p['name']} {p['version']}"
        licence = p["license"] or "sin declarar"
        out.append(f"{name}  ({licence})  {p['repository'] or ''}".rstrip())
        folder = Path(p["manifest_path"]).parent
        files = sorted(f for f in folder.iterdir() if f.is_file() and LICENCE_FILE.match(f.name))
        if not files:
            bare.append(f"{name}: {licence}")
        for f in files:
            text = f.read_text(encoding="utf-8", errors="replace").replace("\r\n", "\n").strip()
            texts.setdefault(text, []).append(name)

    def section(title, body):
        out.extend(["", RULE, title, RULE, "", body])

    mpl = MPL.read_text(encoding="utf-8").strip()
    if bare:
        section("Paquetes que no incluyen el texto de su licencia",
                "\n".join(bare) + "\n\nEl texto de la MPL-2.0 está más abajo; los de MIT y Apache-2.0, en las licencias\n"
                "de SolidCraft que muestra la app.")
    for text, names in texts.items():
        title = "Mozilla Public License 2.0 (UniFFI y " + ", ".join(names) + ")" if text == mpl else ", ".join(names)
        section(title, text)
    if mpl not in texts:
        section("Mozilla Public License 2.0", mpl)
    for f in sorted(FONT.iterdir()):
        if LICENCE_FILE.match(f.name) or f.name.upper().startswith("OFL"):
            section("SolidCraftDrawingSymbols.ttf (Adwaita Fonts e Iosevka, SIL OFL 1.1)\n"
                    "https://github.com/GNOME/adwaita-fonts", f.read_text(encoding="utf-8").strip())
    return "\n".join(line.rstrip() for line in "\n".join(out).split("\n")) + "\n"


text = generate()
if "--check" in sys.argv[1:]:
    if not OUT.exists() or OUT.read_text(encoding="utf-8") != text:
        sys.exit(f"{OUT.relative_to(ROOT)} no está al día: ejecuta scripts/third-party.py")
else:
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(text, encoding="utf-8")
    print(f"{OUT.relative_to(ROOT)}: {len(text) // 1024} KB")
