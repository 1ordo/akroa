#!/bin/bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Builds the app, signs it with your Apple ID's team and puts it on the iPhone that is plugged in.
#   ios/scripts/install.sh
# Before the first run: sign in to Xcode with an Apple ID (Xcode, Settings, Accounts), plug the
# iPhone in, trust this Mac on it and turn Developer Mode on (Settings, Privacy & Security).
# TEAM=ABCDE12345 picks a team when you have more than one. BUNDLE_ID=... changes the app id,
# for when Apple says the id is taken.
set -euo pipefail
cd "$(dirname "$0")/.."

team="${TEAM:-}"
if [ -z "$team" ]; then
  # The team is the "OU" of the Apple Development certificate Xcode made for you.
  team=$(security find-certificate -a -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject -nameopt multiline 2>/dev/null \
    | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')
fi
if [ -z "$team" ]; then
  echo "No Apple signing certificate on this Mac yet."
  echo "Open Xcode, Settings, Accounts, add your Apple ID, then press Manage Certificates"
  echo "and add an Apple Development certificate. Then run this again."
  exit 1
fi

list=$(mktemp)
trap 'rm -f "$list"' EXIT
xcrun devicectl list devices --json-output "$list" >/dev/null 2>&1 || true
phone=$(python3 - "$list" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devices = []
for d in devices:
    hardware, link = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hardware.get("deviceType") == "iPhone" and hardware.get("reality") == "physical" \
            and link.get("tunnelState") != "unavailable":
        print(hardware.get("udid", ""), d.get("identifier", ""), d.get("deviceProperties", {}).get("name", "iPhone"), sep="\t")
        break
PY
)
if [ -z "$phone" ]; then
  echo "No iPhone found. Plug it in with a cable, unlock it and press Trust."
  echo "If it is plugged in: Settings, Privacy & Security, Developer Mode, on, then restart the phone."
  exit 1
fi
IFS=$'\t' read -r udid device name <<<"$phone"
if ! security find-identity -v -p codesigning | grep -q "Apple Development"; then
  echo "Your Apple Development certificate is missing or has run out. Xcode makes a new one"
  echo "during this build if your Apple ID is signed in (Xcode, Settings, Accounts)."
fi
echo "Installing on $name with team $team"

xcodegen >/dev/null
build=build
xcodebuild -project Akroa.xcodeproj -scheme Akroa -configuration Release \
  -destination "platform=iOS,id=$udid" -derivedDataPath "$build" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" \
  ${BUNDLE_ID:+PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID"} build | grep -E "error:|BUILD" || true
app="$build/Build/Products/Release-iphoneos/Akroa.app"
[ -d "$app" ] || { echo "The build did not make an app. Run the xcodebuild line by hand to see why."; exit 1; }

xcrun devicectl device install app --device "$device" "$app"
echo "Installed. The first time, on the phone: Settings, General, VPN & Device Management,"
echo "your Apple ID, Trust. Then open Akroa."
