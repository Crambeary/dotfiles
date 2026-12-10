# SketchyBar app font

`MarcSketchyBarAppIcons.ttf` is based on [sketchybar-app-font v3.0.40](https://github.com/kvndrsslr/sketchybar-app-font/releases/tag/v3.0.40) (CC0), with Orca's logo at U+EFFF, the Thincast Client heartbeat at U+EFFE, and a Woday mascot silhouette at U+EFFD. The separate family name avoids conflicts with the upstream font.

To rebuild, download that release's `sketchybar-app-font.ttf` and run `python3 build.py <downloaded-font> <output.ttf>` with fonttools 4.60.2 installed. The script checks the upstream font's SHA-256 before building. `orca.svg` is the logo distributed with Orca; `thincast.svg` traces the heartbeat in the Thincast Client app icon.

`woday-favicon.webp` is the [official website favicon](https://framerusercontent.com/images/nPT05p7fGZHvLAjGddpyWcMw.webp). `woday.svg` traces its red mascot and eye cutouts. Regenerate it with `uv run --no-project --with pillow==11.3.0 --with opencv-python-headless==4.12.0.88 python trace-woday.py` before rebuilding the font.
