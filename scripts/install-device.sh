#!/bin/bash
set -euo pipefail

usage() {
    echo "Usage: $0 --device 'Exact Apple TV name' [--dry-run]"
}

device_name=""
dry_run=false
while (($#)); do
    case "$1" in
        --device)
            if (($# < 2)) || [[ -z "$2" || "$2" == --* || -n "$device_name" ]]; then
                usage >&2; exit 2
            fi
            device_name="$2"; shift 2 ;;
        --dry-run) dry_run=true; shift ;;
        --help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [[ -z "$device_name" ]]; then
    usage >&2; exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/lyngview-install.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

xcrun devicectl list devices --json-output "$work_dir/devices.json" --quiet
udid="$(python3 - "$work_dir/devices.json" "$device_name" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as source:
    devices = json.load(source)["result"]["devices"]
if not isinstance(devices, list):
    sys.exit("Invalid Xcode device list")

matches = []
for device in devices:
    properties = device.get("properties") or {}
    state = properties.get("state") or device.get("deviceProperties") or {}
    hardware = properties.get("hardware") or device.get("hardwareProperties") or {}
    connection = properties.get("connection") or device.get("connectionProperties") or {}
    if state.get("name") == sys.argv[2] and hardware.get("platform") == "tvOS":
        matches.append((device, hardware, connection))

if len(matches) != 1:
    sys.exit(f"Expected exactly one Apple TV named {sys.argv[2]!r}; found {len(matches)}")
device, hardware, connection = matches[0]
if hardware.get("reality") != "physical":
    sys.exit("The selected device is not a physical Apple TV")
if not str(hardware.get("productType", "")).startswith("AppleTV"):
    sys.exit("Cannot establish that the selected device is a physical Apple TV")
if connection.get("pairingState") != "paired":
    sys.exit("The selected Apple TV is not paired with this Mac")
udid = hardware.get("udid")
if not isinstance(udid, str) or not udid or any(c.isspace() for c in udid):
    sys.exit("The selected Apple TV has no usable UDID")
print(udid)
PY
)"
printf 'Selected Apple TV: %s\n' "$device_name"
if $dry_run; then
    echo 'Dry run: no build, provisioning or installation.'
    exit 0
fi

xcodebuild -project LyngView.xcodeproj -scheme LyngView \
    -configuration Release -destination "platform=tvOS,id=$udid" \
    -derivedDataPath "$work_dir/build" -allowProvisioningUpdates build

app="$work_dir/build/Build/Products/Release-appletvos/LyngView.app"
profile="$app/embedded.mobileprovision"
if [[ ! -f "$app/Info.plist" || ! -f "$profile" ]]; then
    echo 'The signed app or its embedded provisioning profile is missing.' >&2
    exit 1
fi
security cms -D -i "$profile" -o "$work_dir/profile.plist"
python3 - "$app/Info.plist" "$work_dir/profile.plist" "$udid" <<'PY'
import datetime
import plistlib
import sys

with open(sys.argv[1], "rb") as source:
    info = plistlib.load(source)
with open(sys.argv[2], "rb") as source:
    profile = plistlib.load(source)
for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
    if not isinstance(info.get(key), str) or not info[key]:
        sys.exit(f"Built app is missing {key}")
expiry = profile.get("ExpirationDate")
if not isinstance(expiry, datetime.datetime):
    sys.exit("Provisioning profile has no expiry date")
expiry = expiry.replace(tzinfo=datetime.timezone.utc)
if expiry <= datetime.datetime.now(datetime.timezone.utc):
    sys.exit(f"Provisioning profile expired at {expiry.isoformat()}")
if sys.argv[3] not in profile.get("ProvisionedDevices", []):
    sys.exit("The provisioning profile does not include the selected Apple TV")
print(f"Bundle: {info['CFBundleIdentifier']} {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})")
print(f"Provisioning profile expires: {expiry.isoformat()}")
PY

agent-device install com.lyngview.app "$app" --platform ios --target tv --udid "$udid" --session "lyng-install-$$"
xcrun devicectl device info apps --device "$udid" --bundle-id com.lyngview.app --json-output "$work_dir/apps.json"
python3 - "$app/Info.plist" "$work_dir/apps.json" <<'PY'
import json
import plistlib
import sys

with open(sys.argv[1], "rb") as source:
    info = plistlib.load(source)
with open(sys.argv[2], encoding="utf-8") as source:
    apps = json.load(source)["result"]["apps"]
if not isinstance(apps, list):
    sys.exit("Invalid installed-app list")
matches = [app for app in apps if app.get("bundleIdentifier") == info["CFBundleIdentifier"]]
if len(matches) != 1:
    sys.exit("Could not verify the installed bundle identifier")
installed = matches[0]
if (installed.get("version") != info["CFBundleShortVersionString"] or
        installed.get("bundleVersion") != info["CFBundleVersion"]):
    sys.exit("Installed app version does not match the built app")
print(f"Verified installed: {info['CFBundleIdentifier']} {installed['version']} ({installed['bundleVersion']})")
PY
