#!/bin/bash
# Build PiraticTests for one simulator platform and run it with the kino.pub API hosts
# blocked. Usage: .codemagic/unit-tests.sh tvOS|iOS
set -euo pipefail

platform="$1"
mkdir -p build
dd="$PWD/build/dd-$platform"
log="build/unit-$platform.log"

# By udid, newest runtime first, as in ci.yml: image refreshes rename devices.
pick() {
  xcrun simctl list devices available -j | python3 -c "
import json, sys
devices = json.load(sys.stdin)['devices']
for runtime in sorted(devices, reverse=True):
    if 'SimRuntime.$platform' in runtime and devices[runtime]:
        print(devices[runtime][0]['udid'])
        break
"
}
udid=$(pick)
if [ -z "$udid" ]; then
  echo "No $platform simulator on this image; downloading the platform"
  xcodebuild -downloadPlatform "$platform"
  udid=$(pick)
fi
[ -n "$udid" ] || { echo "No $platform simulator"; xcrun simctl list runtimes; exit 1; }
echo "Using $udid"

xcodebuild -project Piratic.xcodeproj -scheme Piratic \
  -destination "id=$udid" -derivedDataPath "$dd" \
  -only-testing:PiraticTests -skipMacroValidation CODE_SIGNING_ALLOWED=NO \
  build-for-testing > "build/build-$platform.log" 2>&1 \
  || { tail -60 "build/build-$platform.log"; exit 1; }

xctestrun=$(ls -t "$dd"/Build/Products/*.xctestrun | head -1)
python3 - "$xctestrun" <<'PY'
import plistlib, sys
path = sys.argv[1]
plist = plistlib.load(open(path, "rb"))
block = ["-KINOPUBFailAPIHost", "api.service-kp.com,api.srvkp.com,kino.watch"]
for config in plist.get("TestConfigurations", []):
    for target in config["TestTargets"]:
        target["CommandLineArguments"] = target.get("CommandLineArguments", []) + block
plistlib.dump(plist, open(path, "wb"))
PY

if ! xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$udid" \
  -only-testing:PiraticTests -test-timeouts-enabled YES \
  -maximum-test-execution-time-allowance 180 > "$log" 2>&1; then
  grep -E "error:|failed \(" "$log" | sort -u | head -20
  tail -5 "$log"
  exit 1
fi
grep -E "Executed [0-9]+ tests" "$log" | tail -1
