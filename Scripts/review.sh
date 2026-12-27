#!/bin/zsh
# Render only the built-in fictional family in debug views. No desktop screenshots.
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/swift.sh build
result="$(mktemp -d "$PWD/.build/review.XXXXXXXX")"
if [[ $# -eq 0 ]]; then
    set -- home labs compare timeline documents document importer chart watch sleep medications planner family prep assistant first help about updates dark light child archive markdown study studyadd
fi
.build/debug/Mendgrove --sample --review "$result" "$@"
echo "Review images in $result"
