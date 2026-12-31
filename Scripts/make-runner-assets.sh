#!/usr/bin/env bash
# Build Assets.car for the XCTest Runner so iOS uses the MODERN icon channel.
#
# Why this exists: the Runner is generated from the XCTest template, which ships
# no asset catalog. Until 1.0.30 it carried plain PNGs plus CFBundleIconFiles
# only. On a device where an older build with the same display name and bundle
# id had been installed (the iCTRL Runner), SpringBoard and the notification
# service kept serving that OLD artwork to notification banners even after every
# PNG in the new package was verified to be the new wheel. CFBundleIconName wins
# over CFBundleIconFiles where both exist, so writing a real asset catalog and
# naming it forces the modern path and a fresh cache entry.
#
# Both channels ship on purpose: CFBundleIconFiles stays as the legacy
# fallback, so a failure here degrades to the previous behaviour instead of
# producing a placeholder icon.
#
# Usage: make-runner-assets.sh <Runner.app> <Info.plist>
#   exit 0 -> Assets.car installed and CFBundleIconName written
#   exit 1 -> actool missing/failed; caller keeps CFBundleIconFiles only
set -euo pipefail

APP="${1:?Runner.app path required}"
PLIST="${2:?Info.plist path required}"
SRC="Config/RunnerIcon"
WORK="$(mktemp -d)"
SET="$WORK/RunnerIcon.xcassets/AppIcon.appiconset"
mkdir -p "$SET"

python3 - "$SRC" "$SET" <<'PY'
import json, os, shutil, sys

src, dst = sys.argv[1], sys.argv[2]
# (png basename, size, scale, idiom) - mirrors the PNGs Scripts/make-runner-icons.py writes.
# The iPad 1x entries are named "~ipad" on disk exactly like the 2x ones; writing them
# without the suffix made the build report three missing icons on every run and ship a
# catalog that was three slots short, which is the kind of noise that hides a real miss.
SPEC = [
    ("AppIcon20x20~ipad",        "20x20",     "1x", "ipad"),
    ("AppIcon20x20@2x",          "20x20",     "2x", "iphone"),
    ("AppIcon20x20@2x~ipad",     "20x20",     "2x", "ipad"),
    ("AppIcon20x20@3x",          "20x20",     "3x", "iphone"),
    ("AppIcon29x29~ipad",        "29x29",     "1x", "ipad"),
    ("AppIcon29x29@2x",          "29x29",     "2x", "iphone"),
    ("AppIcon29x29@2x~ipad",     "29x29",     "2x", "ipad"),
    ("AppIcon29x29@3x",          "29x29",     "3x", "iphone"),
    ("AppIcon40x40~ipad",        "40x40",     "1x", "ipad"),
    ("AppIcon40x40@2x",          "40x40",     "2x", "iphone"),
    ("AppIcon40x40@2x~ipad",     "40x40",     "2x", "ipad"),
    ("AppIcon40x40@3x",          "40x40",     "3x", "iphone"),
    ("AppIcon60x60@2x",          "60x60",     "2x", "iphone"),
    ("AppIcon60x60@3x",          "60x60",     "3x", "iphone"),
    ("AppIcon76x76~ipad",        "76x76",     "1x", "ipad"),
    ("AppIcon76x76@2x~ipad",     "76x76",     "2x", "ipad"),
    ("AppIcon83.5x83.5@2x~ipad", "83.5x83.5", "2x", "ipad"),
]
images, missing = [], []
for base, size, scale, idiom in SPEC:
    fn = base + ".png"
    srcf = os.path.join(src, fn)
    if not os.path.exists(srcf):
        missing.append(fn)
        continue
    shutil.copyfile(srcf, os.path.join(dst, fn))
    images.append({"filename": fn, "idiom": idiom, "scale": scale, "size": size})
if missing:
    sys.stderr.write("missing icon pngs: %s\n" % ", ".join(missing))
if len(images) < 8:
    sys.stderr.write("too few icons (%d); refusing to build a partial catalog\n" % len(images))
    sys.exit(2)
with open(os.path.join(dst, "Contents.json"), "w") as f:
    json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, f, indent=2)
print("appiconset images: %d" % len(images))
PY

OUT="$WORK/out"
mkdir -p "$OUT"
if ! xcrun actool "$WORK/RunnerIcon.xcassets" \
        --compile "$OUT" \
        --platform iphoneos \
        --minimum-deployment-target 16.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "$WORK/partial.plist" >"$WORK/actool.log" 2>&1; then
    echo "actool failed:"
    tail -40 "$WORK/actool.log" || true
    exit 1
fi

if [ ! -s "$OUT/Assets.car" ]; then
    echo "actool produced no Assets.car"
    exit 1
fi

cp "$OUT/Assets.car" "$APP/Assets.car"
PB=/usr/libexec/PlistBuddy
"$PB" -c "Delete :CFBundleIconName" "$PLIST" 2>/dev/null || true
"$PB" -c "Add :CFBundleIconName string AppIcon" "$PLIST"
echo "Assets.car $(wc -c < "$APP/Assets.car") B + CFBundleIconName=AppIcon"
