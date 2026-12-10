#!/usr/bin/env python3
"""Add the current MARKETING_VERSION to Piratic/Resources/WhatsNew/versions.json.

What's New entries carry no version: AppChangelog and Fastlane read it from the entry's
date and versions.json (the first day of each marketing version). This script adds the
missing line after a bump, with the day of the commit that bumped the version. Run by
.github/workflows/whats-new-versions.yml on every push to main that touches the project;
also safe to run by hand. Prints the version it added, or nothing.
"""
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
PBXPROJ = ROOT / "Piratic.xcodeproj/project.pbxproj"
VERSIONS = ROOT / "Piratic/Resources/WhatsNew/versions.json"


def main() -> int:
    match = re.search(r'MARKETING_VERSION = "?([^";]+)"?;', PBXPROJ.read_text())
    if not match:
        print("MARKETING_VERSION not found", file=sys.stderr)
        return 1
    version = match.group(1).strip()
    payload = json.loads(VERSIONS.read_text())
    versions = payload["versions"]
    if any(item["version"] == version for item in versions):
        return 0

    # The day of the last commit that changed MARKETING_VERSION (the bump itself).
    since = subprocess.run(
        ["git", "log", "-1", "--format=%cs", "-G", "MARKETING_VERSION", "--", str(PBXPROJ)],
        cwd=ROOT, capture_output=True, text=True, check=True,
    ).stdout.strip()
    if not since:
        print("no commit changes MARKETING_VERSION", file=sys.stderr)
        return 1

    versions.append({"version": version, "since": since})
    versions.sort(key=lambda item: item["since"])
    lines = ",\n".join(f'    {{"version": "{v["version"]}", "since": "{v["since"]}"}}' for v in versions)
    VERSIONS.write_text('{\n  "versions": [\n' + lines + "\n  ]\n}\n")
    print(version)
    return 0


if __name__ == "__main__":
    sys.exit(main())
