#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dd=${1:-build/Release}
out="$dd/replay"
mkdir -p "$out"
cp -R "$dd"/Build/Products/Release/linotype.app/Contents/Resources/{LinotypeModel.mlmodelc,vocab.json} "$out/"
model=$(find "$dd/Build/Intermediates.noindex" -name LinotypeModel.swift -print -quit)
cp "$dd/Build/Products/Release/linotype.app/Contents/Resources/lexicon.tsv" "$out/"
swiftc -O linotype/Core/Classifier.swift "$model" Tests/Replay.swift -o "$out/check"
"$out/check" | tee "$out/results.txt"
