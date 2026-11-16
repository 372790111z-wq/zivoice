#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
src="$root/tools/soundcore-ble-probe"
out="$root/build/soundcore-prefix-fast/SoundcoreBLEProbe.app"
mkdir -p "$out/Contents/MacOS"
chmod 700 "$root/build/soundcore-prefix-fast"
cat > "$out/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.zivoice.soundcore-ble-probe</string>
<key>CFBundleName</key><string>Soundcore BLE Probe</string>
<key>CFBundleExecutable</key><string>SoundcoreBLEProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>仅验证你指定的飞书版录音豆的 BLE 实时音频和按键事件；不解绑、不刷固件、不读取历史录音。</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -O -o "$out/Contents/MacOS/SoundcoreBLEProbe" \
  "$src/Protocol.swift" "$src/Crypto.swift" "$src/Decoder.swift" "$src/NativeOpus.swift" "$src/Tests.swift" "$src/Probe.swift" \
  -framework CoreBluetooth -framework AVFoundation -framework CryptoKit
codesign --force --sign - "$out"
codesign --verify --strict "$out"
"$out/Contents/MacOS/SoundcoreBLEProbe" self-test
printf '%s\n' "$out"
