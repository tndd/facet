#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh

pkill -x Facet 2>/dev/null || true
sleep 0.5
rm -rf /Applications/Facet.app
cp -R build/Facet.app /Applications/Facet.app
# Remove local build bundle so Alfred/Spotlight only ever index /Applications/Facet.app
rm -rf build/Facet.app

echo "✅ /Applications/Facet.app にインストールし、残存バンドルを削除しました。"
if [[ "${1:-}" != "--no-launch" ]]; then
    open /Applications/Facet.app
fi
