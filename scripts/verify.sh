#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode=${1:-all}
if (( $# )); then shift; fi
flags=(--disable-index-store -Xswiftc -gnone)

case "$mode" in
    all)
        if (( $# )); then
            echo "all はテスト名を指定できません" >&2
            exit 2
        fi
        swift build "${flags[@]}"
        .build/debug/FacetTests
        .build/debug/Facet --regression-tests
        ;;
    core)
        swift build "${flags[@]}" --product FacetTests
        .build/debug/FacetTests "$@"
        ;;
    app)
        swift build "${flags[@]}" --product Facet
        .build/debug/Facet --regression-tests "$@"
        ;;
    *)
        echo "Usage: $0 [all | core [suite ...] | app [suite ...]]" >&2
        exit 2
        ;;
esac
