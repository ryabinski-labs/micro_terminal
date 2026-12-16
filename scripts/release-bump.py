#!/usr/bin/env python3
"""Record a release version in the files the release pipeline reads.

Moves the Unreleased CHANGELOG entries under a new `## [X.Y.Z] - date` heading and
updates the APP_VERSION/APP_BUILD defaults in scripts/build-app.sh plus the same
defaults named in the scripts/make-dmg.sh comment. Called by tag-release.yml when
a merge to main did not bump the version itself, so plain app merges automatically
get a patch release PR that is merged through the required checks and tagged.
"""

import datetime
import pathlib
import re
import sys


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: release-bump.py X.Y.Z BUILD", file=sys.stderr)
        return 2
    version, build = sys.argv[1], sys.argv[2]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        print(f"invalid version: {version}", file=sys.stderr)
        return 2
    if not re.fullmatch(r"[0-9]+", build):
        print(f"invalid build: {build}", file=sys.stderr)
        return 2

    script = pathlib.Path("scripts/build-app.sh")
    text = script.read_text()
    bumped = re.sub(r'^APP_VERSION="\$\{APP_VERSION:-[0-9]+\.[0-9]+\.[0-9]+\}"$',
                    f'APP_VERSION="${{APP_VERSION:-{version}}}"', text, count=1, flags=re.M)
    bumped = re.sub(r'^APP_BUILD="\$\{APP_BUILD:-[0-9]+\}"$',
                    f'APP_BUILD="${{APP_BUILD:-{build}}}"', bumped, count=1, flags=re.M)
    if bumped == text:
        print("scripts/build-app.sh version lines did not change", file=sys.stderr)
        return 1
    script.write_text(bumped)

    dmg = pathlib.Path("scripts/make-dmg.sh")
    text = dmg.read_text()
    bumped = re.sub(r"defaults [0-9]+\.[0-9]+\.[0-9]+ / [0-9]+",
                    f"defaults {version} / {build}", text, count=1)
    if bumped == text:
        print("scripts/make-dmg.sh defaults comment did not change", file=sys.stderr)
        return 1
    dmg.write_text(bumped)

    changelog = pathlib.Path("CHANGELOG.md")
    text = changelog.read_text()
    unreleased = "## [Unreleased]\n"
    if unreleased not in text:
        print("CHANGELOG.md has no ## [Unreleased] section", file=sys.stderr)
        return 1
    if f"## [{version}]" not in text:
        date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
        entry = (f"## [{version}] - {date}\n\n"
                 "Signed, notarized, stapled universal DMG published by the tag-driven Release workflow.\n")
        changelog.write_text(text.replace(unreleased, unreleased + "\n" + entry, 1))
    print(f"recorded {version} ({build})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
