#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Makes the iPhone app's words from the Android app's, so both say the same thing in English and Arabic.

Reads android/app/src/main/res/values{,-ar}/strings.xml, then lays ios/strings/{en,ar}.json on top:
the few lines that name Android, a fingerprint or anything else an iPhone does not have, and the
lines only the iPhone app needs. Writes Akroa/{en,ar}.lproj/Localizable.strings.
A plural becomes one line per form: "name.one", "name.other" and so on. Run it after changing either source."""
import json
import re
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
RES = HERE.parent / "android/app/src/main/res"


def words(text: str) -> str:
    text = text.replace("\\'", "'").replace('\\"', '"').replace("\\n", "\n")
    text = re.sub(r"%(\d+\$)?s", lambda m: f"%{m.group(1) or ''}@", text)
    return text


def read(folder: str) -> dict[str, str]:
    out: dict[str, str] = {}
    root = ET.parse(RES / folder / "strings.xml").getroot()
    for node in root:
        if node.tag == "string":
            out[node.attrib["name"]] = words("".join(node.itertext()))
        elif node.tag == "plurals":
            for item in node:
                out[f'{node.attrib["name"]}.{item.attrib["quantity"]}'] = words("".join(item.itertext()))
    return out


def write(lang: str, folder: str) -> int:
    table = read(folder)
    table.update(json.loads((HERE / "strings" / f"{lang}.json").read_text(encoding="utf-8")))
    quote = lambda s: s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    lines = ["/* Made by scripts/strings.py from the Android app's words. Do not edit by hand. */"]
    lines += [f'"{quote(k)}" = "{quote(v)}";' for k, v in sorted(table.items())]
    target = HERE / "Akroa" / f"{lang}.lproj"
    target.mkdir(parents=True, exist_ok=True)
    (target / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return len(table)


if __name__ == "__main__":
    print("en", write("en", "values"), "ar", write("ar", "values-ar"))
