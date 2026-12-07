#!/usr/bin/env bash
# Bumps the version (patch +1, build +1), builds a release IPA, and keeps a numbered copy.
#   ./build.sh          bump and build
#   ./build.sh --same   rebuild without bumping
set -euo pipefail
cd "$(dirname "$0")"
export PATH=~/.local/share/swiftly/bin:$HOME/.local/bin:$PATH
plist=Support/Info.plist
pb() { python3 -c 'import plistlib,sys;p=sys.argv[1];d=plistlib.load(open(p,"rb"))
if len(sys.argv)>2:
    d["CFBundleShortVersionString"]=sys.argv[2];d["CFBundleVersion"]=sys.argv[3];plistlib.dump(d,open(p,"wb"))
print(d["CFBundleShortVersionString"],d["CFBundleVersion"])' "$@"; }
read ver build < <(pb "$plist")
if [[ "${1:-}" != "--same" ]]; then
  IFS=. read major minor patch <<<"$ver"
  patch=$((patch + 1)); build=$((build + 1))
  ver="$major.$minor.$patch"
  pb "$plist" "$ver" "$build" >/dev/null
fi
[[ -d Vendor/build-apple ]] || ./fetch-llama.sh
echo "Building HeartSpace $ver ($build)…"
xtool dev build --ipa -c release
cp xtool/HeartSpace.ipa "xtool/HeartSpace-$ver.ipa"
echo "Wrote xtool/HeartSpace-$ver.ipa"
