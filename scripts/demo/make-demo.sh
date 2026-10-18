#!/bin/bash
# Records the demo video and the README preview.
#   PINECONE_DATA=<folder containing "Sample Photos"> scripts/demo/make-demo.sh
# Captures only the app's own window. Needs ffmpeg and img2webp (brew install ffmpeg webp).
# Output: dist/pinecone-gallery-demo.mp4 (upload to the release) and docs/demo.webp.
set -euo pipefail
cd "$(dirname "$0")/../.."
make harness
scripts/e2e/run.sh scripts/demo/demo.txt
frames=build/e2e/demo/frames
mkdir -p dist
ffmpeg -y -loglevel error -f concat -safe 0 -i "$frames/frames.txt" \
    -vf "crop=iw-16:ih-16:8:8,fps=30,scale=1280:-2:flags=lanczos,format=yuv420p" \
    -c:v libx264 -preset veryslow -crf 30 -movflags +faststart dist/pinecone-gallery-demo.mp4
preview=$(mktemp -d)
ffmpeg -y -loglevel error -i dist/pinecone-gallery-demo.mp4 \
    -vf "setpts=PTS/1.5,fps=10,scale=760:-2:flags=lanczos" "$preview/f%04d.png"
img2webp -loop 0 -lossy -q 50 -m 6 -d 100 "$preview"/f*.png -o docs/demo.webp >/dev/null
rm -rf "$preview"
du -h dist/pinecone-gallery-demo.mp4 docs/demo.webp
