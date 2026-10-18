#!/bin/bash
# Runs end-to-end scenarios against the harness build (make harness).
#
#   scripts/e2e/run.sh                     all scenarios in scripts/e2e/*.txt
#   scripts/e2e/run.sh scripts/e2e/x.txt   just one
#
# PINECONE_DATA points at test photos (default build/e2e-data, generated on
# first run). Each scenario gets a fresh copy of the edge-case folder in $WORK,
# so destructive steps (Trash, Move) never touch the shared data.
# Results: build/e2e/<scenario>/log.txt and screenshots next to it.
set -u
cd "$(dirname "$0")/../.."
APP="build/harness/Pinecone Gallery.app/Contents/MacOS/PineconeGallery"
DOMAIN="io.github.hemkum.pinecone-gallery.harness"
DATA="${PINECONE_DATA:-build/e2e-data}"
OUT="build/e2e"

[ -x "$APP" ] || { echo "Build the harness first: make harness"; exit 1; }
if [ ! -d "$DATA/synthetic" ]; then
    echo "Generating test photos in $DATA…"
    python3 -I scripts/make-test-photos.py "$DATA" || exit 1
fi
DATA="$(cd "$DATA" && pwd)"

if [ $# -gt 0 ]; then scenarios=("$@"); else scenarios=(scripts/e2e/*.txt); fi
failures=0
for scenario in "${scenarios[@]}"; do
    name="$(basename "$scenario" .txt)"
    dir="$OUT/$name"
    rm -rf "$dir"
    mkdir -p "$dir/work"
    cp -R "$DATA/edge/." "$dir/work/"
    defaults delete "$DOMAIN" >/dev/null 2>&1
    pkill -x PineconeGallery >/dev/null 2>&1
    PINECONE_SCRIPT="$scenario" PINECONE_OUT="$dir" DATA="$DATA" WORK="$(cd "$dir/work" && pwd)" \
        "$APP" > "$dir/stdout.txt" 2>&1
    if [ ! -f "$dir/log.txt" ]; then
        echo "[$name] CRASHED — see $dir/stdout.txt"
        failures=$((failures + 1))
        continue
    fi
    grep -E "^(FAIL|WARN|PERF|LOAD|SUMMARY)" "$dir/log.txt" | sed "s/^/[$name] /"
    if grep -q "^FAIL" "$dir/log.txt"; then failures=$((failures + 1)); fi
done
defaults delete "$DOMAIN" >/dev/null 2>&1
echo
if [ "$failures" -eq 0 ]; then echo "E2E: all scenarios passed"; else echo "E2E: $failures scenario(s) failed"; fi
exit $(( failures > 0 ))
