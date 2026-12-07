#!/usr/bin/env bash
# Publishes the current build: GitHub release with the IPA, then the AltStore / SideStore source.
#   ./release.sh notes.md     (build first with ./build.sh)
set -euo pipefail
cd "$(dirname "$0")"
notes=${1:?usage: ./release.sh notes.md}
read ver build < <(python3 -c 'import plistlib;d=plistlib.load(open("Support/Info.plist","rb"));print(d["CFBundleShortVersionString"],d["CFBundleVersion"])')
ipa="xtool/HeartSpace-$ver.ipa"
[[ -f "$ipa" ]] || { echo "Missing $ipa: run ./build.sh first"; exit 1; }
git diff --quiet && git diff --cached --quiet || { echo "Commit your changes first"; exit 1; }
git push -q
gh release create "v$ver" "$ipa" --title "HeartSpace $ver" --notes-file "$notes"
python3 altstore/update_source.py "$ver" "$build" "$ipa" "$notes"
git add altstore/source.json
git commit -q -m "AltStore source: $ver"
git push -q
echo "Released $ver. Source: https://raw.githubusercontent.com/shotnine/heartspace/main/altstore/source.json"
