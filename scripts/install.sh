#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh

# 強制終了すると直前の設定・履歴の保存やキー割当の解除が走らないため、まず通常の終了を依頼する。
running='^/Applications/Facet\.app/Contents/MacOS/Facet'
if pgrep -f "$running" >/dev/null; then
    if osascript -e 'tell application id "dev.tndd.Facet" to quit' >/dev/null 2>&1; then
        for _ in $(seq 1 100); do
            pgrep -f "$running" >/dev/null || break
            sleep 0.1
        done
        if pgrep -f "$running" >/dev/null; then
            echo "❌ Facet が終了しません。未保存の確認などに応答してから再実行してください。" >&2
            exit 1
        fi
    else
        echo "⚠ 終了を依頼できないため強制終了します。"
        pkill -f "$running" || true
        sleep 0.5
    fi
fi
rm -rf /Applications/Facet.app
cp -R build/Facet.app /Applications/Facet.app
# Remove local build bundle so Alfred/Spotlight only ever index /Applications/Facet.app
rm -rf build/Facet.app

echo "✅ /Applications/Facet.app にインストールし、残存バンドルを削除しました。"
if [[ "${1:-}" != "--no-launch" ]]; then
    open /Applications/Facet.app
fi
