#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode="${1:-production}"
if [[ "$mode" == "staging" ]]; then
    label="Facet Staging Preview"
    app_dir="build/Facet-Staging.app"
    bundle_id="dev.tndd.Facet.staging"
    bundle_name="Facet Staging"
    short_version="0.1.0-staging"
    done_msg="ステージング版ビルド完了"
else
    label="Facet"
    app_dir="build/Facet.app"
    bundle_id="dev.tndd.Facet"
    bundle_name="Facet"
    short_version="0.1.0"
    done_msg="ビルド完了"
fi

echo "▶ Building ${label} (release)..."
swift build -c release --product Facet

bin_path="$(swift build -c release --show-bin-path)/Facet"
mkdir -p build
rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources/Notices"

cp "$bin_path" "$app_dir/Contents/MacOS/Facet"
cp Resources/Facet.icns "$app_dir/Contents/Resources/Facet.icns"
cp LICENSE "$app_dir/Contents/Resources/Notices/LICENSE"
cp THIRD_PARTY.md "$app_dir/Contents/Resources/Notices/"
cp THIRD_PARTY/Ice-GPL-3.0.txt "$app_dir/Contents/Resources/Notices/"

cat > "$app_dir/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>${bundle_id}</string>
    <key>CFBundleName</key>
    <string>${bundle_name}</string>
    <key>CFBundleDisplayName</key>
    <string>${bundle_name}</string>
    <key>CFBundleExecutable</key>
    <string>Facet</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleShortVersionString</key>
    <string>${short_version}</string>
    <key>CFBundleIconFile</key>
    <string>Facet</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>アプリ別の音量とイコライザを適用するために、再生中の音声を読み取ります。音声は保存も送信もしません。</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Stamp the build from git so the running build can be told apart:
# CFBundleVersion becomes "<commit count>.<short hash>" (e.g. "128.eacd4b4"),
# with "+dirty" appended when the working tree has uncommitted changes.
build_stamp="dev"
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    build_stamp="$(git rev-list --count HEAD).$(git rev-parse --short HEAD)"
    if [[ -n "$(git status --porcelain)" ]]; then
        build_stamp="${build_stamp}+dirty"
    fi
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_stamp" "$app_dir/Contents/Info.plist"
echo "▶ バージョン刻印: $build_stamp"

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

codesign --force --deep --sign "$signing_identity" --identifier "$bundle_id" "$app_dir"
codesign --verify --deep --strict "$app_dir"

echo "✅ ${done_msg}: $PWD/$app_dir"
