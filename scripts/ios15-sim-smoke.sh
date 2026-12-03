#!/usr/bin/env bash
# Exercise the bundled NodeMobile engine and chat page on a clean iPhone simulator.
set -euo pipefail

app="${1:?usage: ios15-sim-smoke.sh <app bundle> <diagnostics directory>}"
out="${2:?usage: ios15-sim-smoke.sh <app bundle> <diagnostics directory>}"
bundle="com.wsw.dsh-ios.legacy15"
mkdir -p "$out"

# Use an available iOS runtime and an iPhone type already paired with it.
# Create a fresh simulator so an old install or saved data cannot affect the check.
xcrun simctl list --json > "$out/inventory.json"
selection=$(node --input-type=module - "$out/inventory.json" <<'NODE'
import { readFileSync } from 'node:fs';

const inventory = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const candidates = inventory.runtimes
  .filter((runtime) => runtime.isAvailable && runtime.identifier.startsWith('com.apple.CoreSimulator.SimRuntime.iOS-'))
  .sort((left, right) => right.version.localeCompare(left.version, 'en', { numeric: true }));
for (const runtime of candidates) {
  const device = (inventory.devices[runtime.identifier] ?? []).find((entry) =>
    entry.isAvailable && entry.deviceTypeIdentifier?.startsWith('com.apple.CoreSimulator.SimDeviceType.iPhone-'));
  const type = device?.deviceTypeIdentifier ?? runtime.supportedDeviceTypes?.find((entry) =>
    entry.identifier.startsWith('com.apple.CoreSimulator.SimDeviceType.iPhone-'))?.identifier;
  if (!type) continue;
  console.log(`${runtime.identifier} ${type}`);
  process.exit(0);
}
console.error('Xcode has no available iOS runtime with a compatible iPhone simulator.');
process.exit(1);
NODE
)
read -r simulator_runtime simulator_type <<< "$selection"
echo "$simulator_runtime $simulator_type" | tee "$out/simulator.txt"
device=$(xcrun simctl create "Fish Pocket Smoke" "$simulator_type" "$simulator_runtime")
container=''
state=''

startup_log() {
  xcrun simctl spawn "$device" log show --last 5m --style compact --info \
    --predicate "subsystem == \"$bundle\"" > "$out/startup.log"
}

collect() {
  if xcrun simctl io "$device" screenshot "$out/startup.png" > "$out/screenshot.log" 2>&1; then
    echo "Simulator screenshot captured."
  fi
  startup_log || true
  if [[ -n "$container" ]]; then
    # The engine log redacts the one-time access token before writing. The URL
    # and settings files can contain credentials and are excluded.
    local engine_log="$container/Library/Application Support/dsh-ios/root/home/dsh/.ios/engine.log"
    if [[ -f "$engine_log" ]]; then cp "$engine_log" "$out/engine.log" || true; fi
    if [[ -f "$state" ]]; then cp "$state" "$out/startup.json" || true; fi
  fi
  xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
  xcrun simctl delete "$device" >/dev/null 2>&1 || true
}
trap collect EXIT

xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b 2>&1 | tee "$out/boot.log"
xcrun simctl status_bar "$device" override --time '09:41' --dataNetwork wifi --wifiMode active --wifiBars 3 --batteryState unplugged --batteryLevel 100 || true
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle" 2>&1 | tee "$out/launch.log"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
state="$container/Library/Caches/FishPocket-startup.json"

# Navigation can finish while JavaScript still leaves a blank page. The app
# publishes chat-ready after checking the rendered input and model selector.
for ((attempt = 0; attempt < 25; attempt++)); do
  sleep 3
  [[ -f "$state" ]] || continue
  stage=$(node -e 'console.log(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).stage)' "$state")
  case "$stage" in
    chat-ready)
      echo "Fish Pocket rendered the chat screen."
      exit 0
      ;;
    chat-failed)
      cat "$state"
      printf '\n'
      exit 1
      ;;
  esac
done
echo "Timed out waiting for Fish Pocket to render the chat screen." >&2
exit 1
