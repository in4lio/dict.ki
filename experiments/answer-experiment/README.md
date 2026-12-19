# The answer test: what is left to the model on the phone

Thirty German phrases to translate (P1 to P30) and twelve questions about German words (Q1 to Q12). Every model the
app offers answered them in Russian, with the prompts the app uses. A large model then judged all answers blind:
2 points for a right answer, 1 for a partly right one, 0 for a wrong one, 84 at most.

| Model | Phrases: right / partly / wrong | Questions: right / partly / wrong | Score |
|---|---|---|---|
| Gemma 4 E4B (Mac) | 21 / 9 / 0 | 11 / 1 / 0 | 74 |
| Gemma 4 E2B (Mac) | 21 / 8 / 1 | 5 / 3 / 4 | 63 |
| Qwen 3 4B (Mac) | 12 / 12 / 6 | 9 / 0 / 3 | 54 |
| The system's model (iPhone 17 Pro) | 10 / 17 / 3 | 6 / 1 / 5 | 50 |
| Qwen 3.5 2B (Mac) | 7 / 15 / 8 | 3 / 4 / 5 | 39 |

## Files

- `reference.tsv`: the expected answer for each item.
- `runs/<model>.tsv`: the item, the input, the model's answer (`⏎` stands for a line break) and the time in
  milliseconds. `gemma4_e4b-iphone.tsv` is the run of Gemma 4 E4B on the phone. It was not judged.
- `runs/<model>.time`: the time and the peak memory of the whole run on the Mac.
- `judge-input.txt`: all answers as the judge saw them, without the models' names and in a shuffled order.
- `judge-key.json`: for each item, the order in which the models' answers were shown to the judge.
- `judge-scores.tsv`: the judge's points, one row per item.

The runs were made with the `--answers` mode of `dicteval` (see `DictCore/Sources/dicteval/main.swift`).

## 19 December 2026: the translation alone

The prompt for a phrase asked for the translation and then one short note on grammar or usage, and the small models
often made the note up. Since 19 December the model gives the translation only. Gemma 4 E2B and Gemma 4 E4B
translated the 30 phrases again on the Mac with the new prompt (`runs/<model>-translation-only.tsv`). Another large
model judged the old and the new answers of both models together, in a shuffled order and without the models' names,
on two scales: the whole answer as the learner sees it, and the translation alone, as if no note followed it. Each
scale gives 2, 1 or 0 points per phrase, 60 at most.

| Model | Whole answer: before → after | Translation alone: before → after |
|---|---|---|
| Gemma 4 E4B (Mac) | 48 → 55 | 54 → 55 |
| Gemma 4 E2B (Mac) | 45 → 54 | 50 → 54 |

The notes cost the old answers 6 and 5 points. The translations did not get worse: the answers vary from run to run
(the temperature is 0.3), and a few phrases came out better and a few worse. This judge is not the one of the first
table, so its points for the old answers differ a little from those above.

The files of this judgment are in `translation-only/`: the prompt the judge got, its input, the key (for each phrase,
the order of the answers: `old` is `runs/<model>.tsv`, `new` is `runs/<model>-translation-only.tsv`) and its scores,
one line per answer.
