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

# Optional independent Simulator framebuffer evidence. The UI test writes
# a unique timestamp/token in its own sandbox ONLY after landscape geometry
# settles. Until then this observer does not take arbitrary screenshots.
capture_landscape_framebuffer() {
  local device="$1" output="$2" started="$3"
  local container marker token stamp bundle ack
  while :; do
    for bundle in org.framepilot.monitor.uitests.xctrunner org.framepilot.monitor.uitests; do
      container=$(xcrun simctl get_app_container "$device" "$bundle" data 2>/dev/null || true)
      [[ -n "$container" && -d "$container" ]] || continue
      marker="$container/tmp/FramePilot-landscape-ready.txt"
      [[ -f "$marker" ]] || continue
      token=$(cat "$marker" 2>/dev/null || true)
      stamp="${token%% *}"
      [[ "$stamp" =~ ^[0-9]+$ && "$stamp" -ge "$started" ]] || continue
      # Check the token is STILL current just before capturing.
      [[ "$(cat "$marker" 2>/dev/null || true)" == "$token" ]] || continue
      if xcrun simctl io "$device" screenshot "$output"; then
        ack="$container/tmp/FramePilot-landscape-captured.txt"
        printf '%s' "$token" > "$ack"
      else
        echo "::warning::Optional landscape framebuffer capture failed"
      fi
      return 0
    done
    sleep 0.5
  done
}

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
  hostshot="${result%.xcresult}-landscape-framebuffer.png"
  capture_landscape_framebuffer "$device" "$hostshot" "$(date +%s)" &
  capture_pid=$!
  test_code=0
  if xcodebuild -project FramePilot.xcodeproj -scheme FramePilot -configuration Debug -destination "id=$device" -derivedDataPath .build/simulator -parallel-testing-enabled NO -resultBundlePath "$result" test; then
    :
  else
    test_code=$?
    echo "::error::UI smoke failed on $name (exit $test_code)"
    if [[ "$overall" -eq 0 ]]; then overall=$test_code; fi
  fi
  # Stop an unused observer without changing the test's exit status.
  kill "$capture_pid" 2>/dev/null || true
  wait "$capture_pid" 2>/dev/null || true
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
  if [[ -s "$hostshot" ]]; then
    cp "$hostshot" "$shots/03-landscape-simctl-framebuffer.png"
    echo "Independent synchronized Simulator framebuffer saved for $name"
  else
    echo "::warning::Optional synchronized Simulator framebuffer unavailable for $name; inspect the full-screen XCTest attachment"
  fi
done < .build/ui-results/devices.tsv

exit "$overall"
