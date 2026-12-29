#!/bin/bash
# Сборка RadiaCode Monitor.app (нативный macOS app: SwiftUI + CoreBluetooth)
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$DIR/RadiaCodeMonitor"
APP="$DIR/RadiaCodeMonitor.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"

rm -rf "$APP"
mkdir -p "$MACOS" "$RES"

echo "Компиляция…"
swiftc -O -swift-version 5 \
  -framework SwiftUI -framework AppKit -framework CoreBluetooth -framework Combine \
  -o "$MACOS/RadiaCodeMonitor" \
  "$SRC/Protocol.swift" \
  "$SRC/Isotopes.swift" \
  "$SRC/RadiaCodeManager.swift" \
  "$SRC/ContentView.swift" \
  "$SRC/App.swift"

# База изотопов (ISOTOPES_10x.csv) — в ресурсы бандла
if [ -d "$SRC/Resources" ]; then
  cp "$SRC/Resources/"* "$RES/" 2>/dev/null || true
fi

cat > "$APP/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>RadiaCodeMonitor</string>
    <key>CFBundleIdentifier</key>
    <string>ru.lab.RadiaCodeMonitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>RadiaCode Monitor</string>
    <key>CFBundleDisplayName</key>
    <string>RadiaCode Monitor</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>RadiaCode Monitor использует Bluetooth для поиска, подключения и приёма данных дозиметров RadiaCode.</string>
    <key>NSBluetoothPeripheralUsageDescription</key>
    <string>RadiaCode Monitor использует Bluetooth для поиска, подключения и приёма данных дозиметров RadiaCode.</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 && echo "Подписано (ad-hoc)" || echo "codesign не удался"

echo "Готово: $APP"
