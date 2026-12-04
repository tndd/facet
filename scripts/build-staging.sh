#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

echo "▶ Building Facet Staging Preview (release)..."
swift build -c release --product Facet

bin_path="$(swift build -c release --show-bin-path)/Facet"
mkdir -p build
app_dir="build/Facet-Staging.app"
rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources/Notices"

cp "$bin_path" "$app_dir/Contents/MacOS/Facet"
cp Resources/Facet.icns "$app_dir/Contents/Resources/Facet.icns"
cp LICENSE "$app_dir/Contents/Resources/Notices/LICENSE"
cp THIRD_PARTY.md "$app_dir/Contents/Resources/Notices/"
cp THIRD_PARTY/Ice-GPL-3.0.txt "$app_dir/Contents/Resources/Notices/"

cat > "$app_dir/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>dev.tndd.Facet.staging</string>
    <key>CFBundleName</key>
    <string>Facet Staging</string>
    <key>CFBundleDisplayName</key>
    <string>Facet Staging</string>
    <key>CFBundleExecutable</key>
    <string>Facet</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0-staging</string>
    <key>CFBundleIconFile</key>
    <string>Facet</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

signing_identity="${FACET_SIGNING_IDENTITY:-}"
if [[ -z "$signing_identity" ]]; then
    signing_identity=$(security find-identity -v -p codesigning 2>/dev/null | awk '/"MenuDrawer Local Signing"/ {print $2; exit}' || true)
fi
if [[ -z "$signing_identity" ]]; then
    signing_identity="-"
    echo "⚠ ローカル固定証明書が見つからないためアドホック署名を使用します。"
else
    echo "▶ ローカル固定証明書で署名します: $signing_identity"
fi

codesign --force --deep --sign "$signing_identity" --identifier dev.tndd.Facet.staging "$app_dir"
codesign --verify --deep --strict "$app_dir"

echo "✅ ステージング版ビルド完了: $PWD/$app_dir"
