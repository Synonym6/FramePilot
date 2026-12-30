#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ui-results dist/screenshots

# Prefer the requested models, using their newest available runtime. When
# neither is installed (common on recent macOS runners), choose an available
# iPhone from the newest installed iOS runtime, not dictionary order.
python3 - <<'PY'
import json
import re
import subprocess

def simctl(*args):
    return json.loads(subprocess.check_output(["xcrun", "simctl", "list", *args, "-j"]))

runtimes = {
    item["identifier"]: item for item in simctl("runtimes")["runtimes"]
    if item.get("isAvailable", True)
}
groups = simctl("devices", "available")["devices"]

def version(runtime_id):
    meta = runtimes.get(runtime_id, {})
    text = meta.get("version") or runtime_id.rsplit("iOS", 1)[-1]
    return tuple(int(part) for part in re.findall(r"\d+", text))

phones = [
    (runtime_id, item) for runtime_id, devices in groups.items()
    if "iOS" in runtime_id
    for item in devices
    if item.get("isAvailable", True) and item["name"].startswith("iPhone")
]
if not phones:
    raise SystemExit("No iPhone simulator available")

def rank(entry):
    runtime_id, item = entry
    model_number = re.search(r"iPhone (\d+)", item["name"])
    return (
        version(runtime_id),
        item.get("state") == "Booted",
        int(model_number.group(1)) if model_number else 0,
        "Pro" in item["name"] and "Max" not in item["name"],
        item["name"],
        item["udid"],
    )

chosen = []
for exact in ("iPhone 15 Pro", "iPhone 13"):
    matches = [entry for entry in phones if entry[1]["name"] == exact]
    if matches:
        chosen.append(max(matches, key=rank))

if not chosen:
    chosen.append(max(phones, key=rank))

with open(".build/ui-results/devices.tsv", "w", encoding="utf-8") as file:
    for runtime_id, item in chosen:
        runtime = runtimes.get(runtime_id, {}).get("name") or runtime_id
        file.write(f"{item['udid']}\t{item['name']}\t{runtime}\n")
        print(f"Simulator: {item['name']} — {runtime} (not a physical device)")
PY
cp .build/ui-results/devices.tsv dist/devices.tsv

# XCTest's full-display attachment is the primary landscape evidence.
# A focused verification can be selected without deleting the full smoke.
test_selection=()
if [[ "${FRAMEPILOT_DEMO_ONLY:-0}" == "1" ]]; then
  test_selection=(-only-testing:FramePilotUITests/FramePilotUITests/testDemoAndRotation)
elif [[ "${FRAMEPILOT_LANDSCAPE_ONLY:-0}" == "1" ]]; then
  test_selection=(-only-testing:FramePilotUITests/FramePilotUITests/testLandscapeEvidence)
fi

# Do not lose evidence when XCTest fails. Run each selected device, export
# any existing xcresult attachments, and return the first real failure.
overall=0
while IFS=$'\t' read -r device name runtime; do
  suffix=$(printf '%s' "$name" | tr ' ' '-')
  result=".build/ui-results/$suffix-$(date +%Y%m%d-%H%M%S)-$$.xcresult"
  shots="dist/screenshots/$suffix"
  mkdir -p "$shots"
  echo "Testing $name ($runtime)"
  xcrun simctl boot "$device" 2>/dev/null || true
  if xcrun simctl bootstatus "$device" -b; then
    :
  else
    code=$?
    echo "::error::Failed to boot $name (exit $code)"
    if [[ "$overall" -eq 0 ]]; then overall=$code; fi
    continue
  fi
  test_code=0
  if xcodebuild -project FramePilot.xcodeproj -scheme FramePilot -configuration Debug -destination "id=$device" -derivedDataPath .build/simulator -parallel-testing-enabled NO -resultBundlePath "$result" ${test_selection[@]+"${test_selection[@]}"} test; then
    :
  else
    test_code=$?
    echo "::error::UI smoke failed on $name (exit $test_code)"
    if [[ "$overall" -eq 0 ]]; then overall=$test_code; fi
  fi
  # DEBUG-only processing telemetry contains timing/status, never frame content.
  if ! xcrun simctl spawn "$device" log show --last 30m --info \
      --predicate 'subsystem == "FramePilot" AND category == "MonitorRender"' \
      --style compact > "$shots/monitor-render.log" 2>&1; then
    echo "::warning::Could not collect MonitorRender diagnostics for $name"
  fi
  if [[ -d "$result" ]]; then
    if xcrun xcresulttool export attachments --path "$result" --output-path "$shots"; then
      :
    else
      code=$?
      echo "::error::Attachment export failed for $name (exit $code)"
      if [[ "$overall" -eq 0 ]]; then overall=$code; fi
    fi
    # A summary is useful even for a failed test; older Xcode may not expose it.
    if xcrun xcresulttool get test-results summary --path "$result" > "$shots/test-summary.json"; then
      :
    else
      printf '%s\n' '{"summary":"Unavailable on this Xcode version"}' > "$shots/test-summary.json"
    fi
  else
    echo "::warning::No xcresult bundle was produced for $name"
    if [[ "$test_code" -eq 0 && "$overall" -eq 0 ]]; then overall=1; fi
  fi
done < .build/ui-results/devices.tsv

exit "$overall"
