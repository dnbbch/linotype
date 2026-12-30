#!/bin/bash
# Compile the production handlers with an in-memory text target. No event tap,
# pasteboard, TIS switching or keyboard event posting is used in this process.
#
# The mixed-layout scenario uses real keycodes and the real UCKeyTranslate
# tables of the enabled Russian/ABC sources: the keystroke→char translation
# itself is production code, driven by the stub LayoutSwitcher state.
set -euo pipefail
cd "$(dirname "$0")/.."
dd="${1:-build/Release}"
out="$dd/input-smoke"
mkdir -p "$out"
res="$dd/Build/Products/Release/linotype.app/Contents/Resources"
cp -R "$res/LinotypeModel.mlmodelc" "$res/vocab.json" "$res/lexicon.tsv" "$res/yo_dict.json" "$out/"
model=$(find "$dd/Build/Intermediates.noindex" -name LinotypeModel.swift -print -quit)
swiftc -parse-as-library -D INPUT_TESTS Tests/InputSmoke.swift Tests/ReviewFieldTests.swift \
    linotype/App/{LinotypeApp,UpdatePanel,ClipboardSnapshot,ParagraphReview,SettingsWindowController,OnboardingWindowController}.swift \
    linotype/Core/{EventTap,DiagnosticLog,Personalization,Settings,Classifier,TextBuffer,Typography,ParagraphFormatter,Yoficator,PlainPaste}.swift \
    "$model" -o "$out/InputSmoke"
"$out/InputSmoke" "${2:-}"
