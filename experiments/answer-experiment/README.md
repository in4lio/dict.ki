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
