#!/bin/bash
# Baut Spozfinder.app (Release, Universal: Apple-Chip + Intel) nach ./build/Spozfinder.app
# Anderer Zielordner: SPOZ_BUILD_DIR=/pfad ./scripts/build_app.sh (z. B. für Releases,
# damit die laufende App in ./build nicht ersetzt wird).
set -euo pipefail
cd "$(dirname "$0")/.."
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release --product Spozfinder "${ARCHS[@]}"
BIN="$(swift build -c release --product Spozfinder "${ARCHS[@]}" --show-bin-path)/Spozfinder"
OUT="${SPOZ_BUILD_DIR:-build}"
APP="$OUT/Spozfinder.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Spozfinder"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
mkdir -p "$APP/Contents/Resources/de.lproj"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Spozfinder</string>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>CFBundleLocalizations</key><array><string>de</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleDisplayName</key><string>Spozfinder</string>
  <key>CFBundleIdentifier</key><string>local.spozfinder.app</string>
  <key>CFBundleExecutable</key><string>Spozfinder</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.10</string>
  <key>CFBundleVersion</key><string>11</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>UTExportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>local.spozfinder.remote-item</string>
      <key>UTTypeDescription</key><string>Spozfinder-Server-Eintrag</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict>
  </array>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>local.spozfinder.bridge</string>
      <key>CFBundleURLSchemes</key><array><string>spozfinder</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
# Feste Signatur (scripts/setup_signing.sh), damit macOS-Erlaubnisse nach neuem Bauen erhalten bleiben.
SIGN_ID="Spozfinder Signatur"
if security find-identity -p codesigning 2>/dev/null | grep -q "$SIGN_ID"; then
  codesign --force --deep -s "$SIGN_ID" "$APP"
else
  echo "Hinweis: Ohne Zertifikat wird nur behelfsmäßig signiert – Erlaubnisse gehen bei jedem Bauen verloren."
  echo "         Einmalig ausführen: ./scripts/setup_signing.sh"
  codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
fi
echo "Fertig: $(cd "$OUT" && pwd)/Spozfinder.app ($(lipo -archs "$APP/Contents/MacOS/Spozfinder"))"
