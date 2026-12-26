"""Generate local frequency data and a disjoint, reproducible evaluation split."""
from collections import Counter
from itertools import islice
from pathlib import Path
import re
root = Path(__file__).resolve().parents[1]
out = root / 'build/evaluation'
out.mkdir(parents=True, exist_ok=True)
with (root/'linotype/Model/lexicon.tsv').open('w') as lex, (out/'words.tsv').open('w') as words, (out/'phrases.tsv').open('w') as phrases:
    for lang, chars in [('ru','а-яё'), ('en','a-z')]:
        pattern = re.compile(rf'\b[{chars}]{{2,24}}\b')
        with next((root/'scripts/corpora').glob(lang+'*_news*.txt')).open() as f:
            counts = Counter(w for line in islice(f, 300000) for w in pattern.findall(line.lower()))
            for w,n in counts.most_common(100000):
                if n >= 3: print(w,n,sep='\t',file=lex)
            for _ in islice(f,400000): pass
            test = Counter()
            n = 0
            for line in f:
                items = pattern.findall(line.lower())
                test.update(w for w in items if 4 <= len(w) <= 15)
                if n < 5000 and len(items)>=6:
                    print(lang,' '.join(items[:6]),sep='\t',file=phrases)
                    n += 1
            cases = test.most_common(50000)
            assert len(cases)==50000 and n==5000
            for w,_ in cases: print(lang,w,sep='\t',file=words)
