#!/usr/bin/env bash
# Exercise the bundled NodeMobile engine, device bridge, and chat page on a clean simulator.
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
SIMCTL_CHILD_DSH_IOS_DEBUG=1 xcrun simctl launch "$device" "$bundle" 2>&1 | tee "$out/launch.log"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
state="$container/Library/Caches/FishPocket-startup.json"

verify_device_bridge() {
  local inbox="$container/Library/Application Support/dsh-ios/root/home/dsh/.ios/debug"
  local result="$inbox/device-smoke.mjs.out"

  mkdir -p "$inbox"
  cat > "$inbox/device-smoke.tmp" <<'NODE'
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import { capabilities, describe, invoke } from '/opt/dsh/nodejs-project/plugins/ios-native/binding.mjs';
import { COMMANDS, shell } from '/opt/dsh/nodejs-project/runtime/shell.mjs';

async function verifyLocalTools() {
  for (const command of ['git', 'python3', 'pip', 'ffmpeg', 'ffprobe']) {
    assert.ok(COMMANDS.has(command), `The shell did not register ${command}`);
  }
  const cwd = await fs.mkdtemp('/home/dsh/.ios/debug/tool-smoke-');
  async function run(command) {
    const result = await shell().exec(command, { cwd });
    assert.equal(result.exitCode, 0, `${command}: ${result.stderr}`);
    return result.stdout.trim();
  }

  try {
    await fs.writeFile(`${cwd}/sample.pcm`, Buffer.alloc(800));
    await run('git init -q');
    await run('git add sample.pcm');
    assert.equal(await run('git status --short'), 'A  sample.pcm');
    await run('git -c user.name=Smoke -c user.email=smoke@example.invalid commit -q -m "test commit"');
    assert.equal(await run('git log -1 --format=%s'), 'test commit');

    const python = await run(`python3 -c 'import json, sqlite3, ssl; print(json.dumps({"sqlite": sqlite3.connect(":memory:").execute("select 6*7").fetchone()[0], "ssl": ssl.OPENSSL_VERSION}))'`);
    assert.equal(JSON.parse(python).sqlite, 42);
    assert.match(JSON.parse(python).ssl, /OpenSSL/i);
    assert.match(await run('pip --version'), /pip .+ \(python 3\.15\)/);

    await run('ffmpeg -nostdin -v error -f s16le -ar 8000 -ac 1 -i sample.pcm -c:a pcm_s16le sample.wav');
    const probe = await run('ffprobe -v error -show_entries stream=codec_name,sample_rate -of json sample.wav');
    assert.deepEqual(JSON.parse(probe).streams, [{ codec_name: 'pcm_s16le', sample_rate: '8000' }]);
  } finally {
    await fs.rm(cwd, { recursive: true, force: true });
  }
}

async function probeLiveWeather() {
  const coordinates = { latitude: 31.23, longitude: 121.47 };
  const checks = [
    ['current', coordinates, null],
    ['hourly', { ...coordinates, hours: 2 }, 'hours'],
    ['daily', { ...coordinates, days: 2 }, 'days'],
  ];
  const results = await Promise.all(checks.map(async ([operation, args, key]) => {
    try {
      const forecast = await invoke('weather', operation, args);
      assert.equal(forecast.attribution.service, 'Open-Meteo');
      if (key) assert.equal(forecast[key].length, 2);
      else assert.equal(typeof forecast.current.temperature, 'number');
      return { operation, status: 'passed' };
    } catch (error) {
      return { operation, status: 'failed', message: error.message };
    }
  }));
  await fs.writeFile('/home/dsh/.ios/debug/weather-live.json', JSON.stringify(results, null, 2));
}

export default async function verifyDeviceBridge() {
  const catalog = capabilities();
  assert.ok(catalog, 'The worker could not load dsh_ios_native');
  assert.ok(COMMANDS.has('device'), 'The shell did not register the device command');
  assert.ok(COMMANDS.has('browser'), 'The shell did not register the browser command');
  const required = {
    device: 'info', calendar: 'list', reminders: 'list', photos: 'list',
    location: 'current', contacts: 'search', clipboard: 'get',
  };
  for (const [capability, operation] of Object.entries(required)) {
    assert.ok(catalog[capability]?.includes(operation), `Missing ${capability}.${operation}`);
  }
  const restored = {
    files: ['pick', 'pick-folder', 'export'],
    open: ['url'],
    browser: ['open', 'read', 'click', 'type', 'scroll', 'screenshot'],
    compose: ['mail', 'message'],
    transcribe: ['file', 'languages'],
    music: ['search', 'playlists', 'now', 'play', 'pause', 'next', 'previous'],
    weather: ['current', 'hourly', 'daily'],
  };
  for (const [capability, operations] of Object.entries(restored)) {
    for (const operation of operations) {
      assert.ok(catalog[capability]?.includes(operation), `Missing ${capability}.${operation}`);
    }
  }
  assert.deepEqual(describe('browser').actions.map(action => action.name), catalog.browser);

  const speech = await invoke('transcribe', 'languages');
  assert.ok(Array.isArray(speech.languages));
  assert.equal(speech.total, speech.languages.length);
  await assert.rejects(invoke('transcribe', 'file', { path: '/home/dsh' }), /speech recognition/i);
  await assert.rejects(invoke('music', 'playlists'), /music (library|access)/i);
  await assert.rejects(invoke('files', 'pick', { types: ['public.folder'] }), /folder type/i);
  await assert.rejects(invoke('files', 'pick-folder', { path: '/home/dsh' }), /no (flags|arguments|parameters)/i);
  await assert.rejects(invoke('open', 'url', { url: 'file:///unavailable' }), /opens only/i);
  await assert.rejects(invoke('open', 'url', { url: 'https://example.org/a b' }), /without spaces/i);
  await assert.rejects(invoke('browser', 'open', { session: 'sim-smoke', url: 'file:///fixture' }), /https?/i);
  await assert.rejects(invoke('files', 'export', { paths: [] }), /export needs 'paths'/i);
  await assert.rejects(invoke('compose', 'mail'), /mail needs at least one/i);
  await assert.rejects(invoke('compose', 'message'), /message needs at least one/i);
  await assert.rejects(invoke('weather', 'current', { latitude: 91, longitude: 0 }), /latitude.*between/);
  await assert.rejects(invoke('weather', 'daily', { latitude: 0, longitude: 0, days: 11 }), /days.*from 1 to 10/);

  const info = await invoke('device', 'info');
  assert.match(info.model, /iPhone/);
  assert.match(info.systemVersion, /^\d+\.\d+/);
  await verifyLocalTools();
  await probeLiveWeather();
  return 'device bridge verified';
}
NODE
  mv "$inbox/device-smoke.tmp" "$inbox/device-smoke.mjs"

  for ((attempt = 0; attempt < 120; attempt++)); do
    if [[ -s "$result" ]]; then
      cp "$result" "$out/device-bridge.txt"
      if grep -Fxq "'device bridge verified'" "$out/device-bridge.txt"; then
        echo "Fish Pocket verified device capabilities, a local Git commit, Python SSL and SQLite, pip, and FFmpeg WAV conversion and probing."
        cp "$inbox/weather-live.json" "$out/weather-live.json"
        cat "$out/weather-live.json"
        return 0
      fi
      cat "$out/device-bridge.txt" >&2
      return 1
    fi
    sleep 1
  done
  echo "Timed out waiting for the native device bridge probe." >&2
  return 1
}

# The engine can recover after publishing chat-failed. Wait for the rendered
# input and model selector within the full startup window.
for ((attempt = 0; attempt < 45; attempt++)); do
  sleep 3
  [[ -f "$state" ]] || continue
  stage=$(node -e 'console.log(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).stage)' "$state")
  if [[ "$stage" == chat-ready ]]; then
    echo "Fish Pocket rendered the chat screen."
    verify_device_bridge
    exit 0
  fi
done
if [[ -f "$state" ]]; then
  cat "$state"
  printf '\n'
fi
echo "Timed out waiting for Fish Pocket to render the chat screen." >&2
exit 1
