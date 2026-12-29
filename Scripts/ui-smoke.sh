#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ui-results dist/screenshots
python3 - <<'PY'
import subprocess,json
def simctl(*args):return json.loads(subprocess.check_output(["xcrun","simctl","list",*args,"-j"]))
devices=simctl("devices","available")["devices"]
phones=[x for group in devices.values() for x in group if x.get("isAvailable",True) and x["name"].startswith("iPhone")]
if not phones: raise SystemExit("No iPhone simulator available")
chosen=[]
for exact in ("iPhone 15 Pro","iPhone 13"):
    found=next((x for x in phones if x["name"]==exact),None)
    if found: chosen.append(found)
if not chosen: chosen.append(phones[0])
with open(".build/ui-results/devices.tsv","w") as f:
    for x in chosen:f.write(x["udid"]+"\t"+x["name"]+"\n")
print("Simulator tests:",[x["name"] for x in chosen],"(not physical devices)")
PY
while IFS=$'\t' read -r device name; do
  suffix=$(echo "$name" | tr ' ' '-')
  xcrun simctl boot "$device" 2>/dev/null || true
  xcrun simctl bootstatus "$device" -b
  xcodebuild -project FramePilot.xcodeproj -scheme FramePilot -configuration Debug -destination "id=$device" -derivedDataPath .build/simulator -parallel-testing-enabled NO -resultBundlePath ".build/ui-results/$suffix.xcresult" test
  mkdir -p "dist/screenshots/$suffix"
  xcrun xcresulttool export attachments --path ".build/ui-results/$suffix.xcresult" --output-path "dist/screenshots/$suffix"
done < .build/ui-results/devices.tsv
