#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dd="${1:-build/Release}"
out="$dd/check"
mkdir -p "$out"
cp -R "$dd"/Build/Products/Release/linotype.app/Contents/Resources/{LinotypeModel.mlmodelc,vocab.json,lexicon.tsv,yo_dict.json} "$out/"
model=$(find "$dd/Build/Intermediates.noindex" -name LinotypeModel.swift -print -quit)
for suite in WordEditTests LetterTests Stage2Tests EngineTests TypographyTests ParagraphTests PlainPasteTests; do
    swiftc linotype/Core/{TextBuffer,Classifier,Settings,Typography,ParagraphFormatter,Personalization,Yoficator,PlainPaste}.swift "$model" "Tests/$suite.swift" -o "$out/$suite"
    "$out/$suite"
done
swiftc linotype/Core/LayoutSwitcher.swift Tests/LayoutTests.swift -o "$out/LayoutTests"
"$out/LayoutTests"
