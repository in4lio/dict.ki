# The words of a sentence: which entry, which meaning

Under a translated sentence the app lists the words of the sentence, each with the meaning it has there. These sets
measure the two decisions behind that card: which dictionary entry a word of the sentence belongs to, and which of
the entry's meanings fits. The second decision uses the translation the model on the phone has already written.

## Files

- `sentences.tsv`: 48 sentences with ambiguous words, used for tuning (74 expected entries, 59 expected meanings).
- `control.tsv`: 22 more sentences, run blind the first time (37 entries, 24 meanings).
- `sentences-en.tsv`: 24 sentences checked against English meanings (33 entries, 26 meanings).
- `fixed.tsv`: sentences with a fixed translation, so that the check needs no model and always gives the same
  result.
- `runs/`: the output of each run. The control runs kept here were made after the three fixes that the first, blind
  run led to.

The format of a line is described at the top of `DictCore/Sources/dicteval/WordSensesEval.swift`.

## Running it

```bash
dicteval <dict.sqlite> <model|none> ru --word-senses experiments/word-senses/sentences.tsv --verbose
dicteval <dict.sqlite> none ru --word-senses experiments/word-senses/fixed.tsv --strict   # exits 1 on a regression
```

## Results

| 48 sentences: 74 entries, 59 meanings | Right entry | Meaning narrowed: right / wrong / left open |
|---|---|---|
| The earlier list (most frequent entry per word) | 35 | not narrowed |
| The rules, without a translation | 73 | 0 / 0 / 59 |
| With the translation of Gemma 4 E2B | 74 | 46 / 1 / 12 |
| With the translation of Gemma 4 E4B | 74 | 42 / 0 / 17 |
| With the translation of Qwen 3 4B | 74 | 35 / 0 / 24 |
| With the translation of Qwen 3.5 2B | 74 | 37 / 0 / 22 |

Control set, first run: the earlier list 20 of 37 entries, the rules 34, Gemma 4 E2B and E4B 35, both Qwen models
34. The system's model of the iPhone was not measured.
