#!/usr/bin/env python3
"""Adds a release to altstore/source.json (the AltStore / SideStore source).

    update_source.py <version> <build> <ipa path> <notes file>

The download URL points at the GitHub release asset HeartSpace-<version>.ipa under tag v<version>.
"""
import datetime, json, os, sys

REPO = "shotnine/heartspace"
here = os.path.dirname(os.path.abspath(__file__))
path = os.path.join(here, "source.json")

version, build, ipa, notes_file = sys.argv[1:5]
notes = open(notes_file).read().strip()
src = json.load(open(path))
app = src["apps"][0]
app["versions"] = [v for v in app["versions"] if v["version"] != version]
app["versions"].insert(0, {
    "version": version,
    "buildVersion": build,
    "date": datetime.date.today().isoformat(),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/{REPO}/releases/download/v{version}/HeartSpace-{version}.ipa",
    "size": os.path.getsize(ipa),
    "minOSVersion": "17.0",
})
src["news"] = [n for n in src.get("news", []) if n.get("identifier") != f"release-{version}"]
src["news"].insert(0, {
    "title": f"HeartSpace {version}",
    "identifier": f"release-{version}",
    "caption": notes.splitlines()[0].lstrip("-*# ").strip()[:120] if notes else "New version",
    "date": datetime.date.today().isoformat(),
    "tintColor": app["tintColor"],
    "appID": app["bundleIdentifier"],
    "notify": True,
    "url": f"https://github.com/{REPO}/releases/tag/v{version}",
})
src["news"] = src["news"][:10]
json.dump(src, open(path, "w"), indent=2, ensure_ascii=False)
open(path, "a").write("\n")
print(f"source.json: added {version} ({build})")
