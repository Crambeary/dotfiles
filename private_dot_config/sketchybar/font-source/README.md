# SketchyBar app font

`MarcSketchyBarAppIcons.ttf` is based on [sketchybar-app-font v3.0.40](https://github.com/kvndrsslr/sketchybar-app-font/releases/tag/v3.0.40) (CC0), with Orca's logo from the installed Orca app added at U+EFFF. The separate family name avoids conflicts with the upstream font.

To rebuild, download that release's `sketchybar-app-font.ttf` and run `python3 build.py <downloaded-font> <output.ttf>` with fonttools 4.60.2 installed. The script checks the upstream font's SHA-256 before building. `orca.svg` is the logo distributed with Orca.
