#!/usr/bin/env python3
# SPDX-License-Identifier: LicenseRef-Akroa
"""Tiny helpers to drive the emulator screen by what is written on it.

    ui.py tap "Continue"        taps the element whose text or description contains it
    ui.py has "Recording"       exit code 0 when it is on screen
    ui.py dump                  prints every text and description on screen
"""
import os, re, subprocess, sys, time, xml.etree.ElementTree as ET

ADB = [os.environ.get("ADB", "adb"), "-s", os.environ.get("SERIAL", "emulator-5580")]

def dump():
    for _ in range(4):
        try:
            out = subprocess.run(ADB + ["exec-out", "uiautomator", "dump", "/dev/tty"], capture_output=True, text=True, timeout=20).stdout
        except subprocess.TimeoutExpired:
            out = ""
        i = out.find("<?xml")
        if i >= 0:
            return ET.fromstring(out[i:out.rfind(">") + 1].replace("UI hierchary dumped to: /dev/tty", ""))
        time.sleep(0.5)
    sys.exit("could not read the screen")

def nodes(root):
    for n in root.iter("node"):
        yield n.get("text") or "", n.get("content-desc") or "", n.get("bounds") or "", n

def find(root, needle):
    best = None
    for text, desc, bounds, n in nodes(root):
        if needle.lower() in text.lower() or needle.lower() in desc.lower():
            m = re.findall(r"\d+", bounds)
            if len(m) == 4:
                x1, y1, x2, y2 = map(int, m)
                area = (x2 - x1) * (y2 - y1)
                exact = needle.lower() in (text.lower(), desc.lower())
                key = (not exact, area)
                if best is None or key < best[0]:
                    best = (key, ((x1 + x2) // 2, (y1 + y2) // 2))
    return best[1] if best else None

def main():
    cmd, arg = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "")
    root = dump()
    if cmd == "dump":
        for text, desc, bounds, _ in nodes(root):
            if text or desc:
                print(f"{bounds:28} text={text!r} desc={desc!r}")
    elif cmd == "has":
        sys.exit(0 if find(root, arg) else 1)
    elif cmd == "tap":
        deadline = time.time() + 8
        pos = find(root, arg)
        while pos is None and time.time() < deadline:
            time.sleep(0.5)
            pos = find(dump(), arg)
        if pos is None:
            sys.exit(f"not on screen: {arg}")
        subprocess.run(ADB + ["shell", "input", "tap", str(pos[0]), str(pos[1])], check=True)

if __name__ == "__main__":
    main()
