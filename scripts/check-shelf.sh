#!/bin/bash
# 二段収納を、ダミーアイコンだけで実機検証する。稼働中の Facet は終了させず、本物のアイコンにも触れない。
# Facet に与えたアクセシビリティの許可を使うため、同じ証明書で署名した一時バンドルから起動する。
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --quiet --disable-index-store -Xswiftc -gnone --product Facet
work=$(mktemp -d)
app="$work/FacetCheck.app"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$lsregister" -u "$app" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

mkdir -p "$app/Contents/MacOS"
cp .build/debug/Facet "$app/Contents/MacOS/Facet"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.tndd.Facet</string>
<key>CFBundleExecutable</key><string>Facet</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign "${FACET_SIGNING_IDENTITY:-MenuDrawer Local Signing}" --identifier dev.tndd.Facet "$app" 2>/dev/null

open -n -g -W "$app" --args --check-shelf "$work/result.log" || true
cat "$work/result.log"
grep -q '^終了$' "$work/result.log" && ! grep -q '失敗' "$work/result.log"
