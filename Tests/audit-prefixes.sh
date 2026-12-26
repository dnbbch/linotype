#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dd="${1:-build/Release}"
out="$dd/check"
mkdir -p "$out"
cp -R "$dd"/Build/Products/Release/linotype.app/Contents/Resources/{LinotypeModel.mlmodelc,vocab.json,lexicon.tsv} "$out/"
model=$(find "$dd/Build/Intermediates.noindex" -name LinotypeModel.swift -print -quit)
swiftc -O linotype/Core/Classifier.swift "$model" Tests/PrefixAudit.swift -o "$out/audit"
python3 - <<'PY' | "$out/audit"
from pathlib import Path
from collections import Counter
import re,itertools
for lang,letters in [('ru','а-яё'),('en','a-z')]:
    words=Counter()
    with next(Path('scripts/corpora').glob(lang+'*_news*.txt')).open() as f:
        for line in itertools.islice(f,50000):
            words.update(re.findall(rf'\b[{letters}]{{4,15}}\b',line.lower()))
    for w,_ in words.most_common(5000):
        print(lang,w,sep='\t')
PY
