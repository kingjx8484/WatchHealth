#!/usr/bin/env python3
"""Decode the bundled app icon (base64 text, so it can live in git) into the asset catalog."""
import base64
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "scripts", "icon_b64.txt")
DST = os.path.join(
    ROOT,
    "WatchHealth",
    "Assets.xcassets",
    "AppIcon.appiconset",
    "AppIcon1024.png",
)


def main() -> None:
    with open(SRC, "r", encoding="ascii") as fh:
        data = base64.b64decode(fh.read())
    os.makedirs(os.path.dirname(DST), exist_ok=True)
    with open(DST, "wb") as fh:
        fh.write(data)
    print(f"wrote {DST} ({len(data)} bytes)")


if __name__ == "__main__":
    main()
