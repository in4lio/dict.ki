# Sources, licences and attribution

The code of this repository and the data it works with have different licences.

## Code

The Swift and Python code and the documentation written for this project are under the MIT licence, see `LICENSE`.

## Dictionary data

The dictionary the app uses (`dict.sqlite`, built by `dict-build/build_dict.py` and not stored in git) is an adaptation
of these works:

| Source | What is taken | Licence |
|---|---|---|
| German Wiktionary (de.wiktionary.org), German entries | headwords, forms, senses, examples, expressions | CC BY-SA 4.0 and GFDL |
| English Wiktionary (en.wiktionary.org), German entries | English glosses, forms, examples | CC BY-SA 4.0 and GFDL |
| Russian Wiktionary (ru.wiktionary.org), German entries | Russian glosses | CC BY-SA 4.0 and GFDL |
| FrequencyWords by Hermit Dave, German 50k list from OpenSubtitles 2018 | word frequencies (`dict-build/raw/frequencywords-de/de_50k.txt`) | CC BY-SA 4.0 (content) |

The Wiktionary entries are read from the machine-readable extracts published at [kaikki.org](https://kaikki.org),
made with Wiktextract: Tatu Ylonen, "Wiktextract: Wiktionary as Machine-Readable Structured Data", Proceedings of
the 13th Conference on Language Resources and Evaluation (LREC), pp. 1317-1325, Marseille, 20-25 June 2022.

Wiktionary text is available under the Creative Commons Attribution-ShareAlike 4.0 licence
(https://creativecommons.org/licenses/by-sa/4.0/) and the GNU Free Documentation License. Its entries were written by
Wiktionary's contributors. Each entry of the dictionary is made from the Wiktionary entries of the same title in one,
two or all three Wiktionaries, such as `https://de.wiktionary.org/wiki/Arbeit`. Some forms and spellings come from the
pages of those forms. The history of each page lists its authors. The
built dictionary is an adaptation of those works and is shared under CC BY-SA 4.0. A shorter attribution is stored
inside the database (table `meta`).

The built database, as the app ships it, is published under CC BY-SA 4.0 as the release
[dictionary-2026-12-11](https://github.com/in4lio/dict.ki/releases/tag/dictionary-2026-12-11) of this repository
(`dict.sqlite.zip`). The dictionary data and the built-in A1 word sets are licensed separately under CC BY-SA 4.0,
and we impose no additional restrictions on their reuse.

## Content prepared by a language model

The files in `dict-build/ai/` (glosses, translations of examples and expressions, prepositions and cases) and
`dict-build/homonym-order.tsv` were written by a large language model from Wiktionary entries when the dictionary was
built. They are adaptations of Wiktionary content and are shared under CC BY-SA 4.0 as well. No person has reviewed
them line by line. The model itself marked 779 lines as unsure, with `(?)`. In the app every such text carries a
small mark that says a model prepared it.

## Word sets

The word sets the app ships with, five A1 sets, are not part of this repository since 25 December 2026. They were
written for dict.ki, without textbooks or published word lists, and are licensed under CC BY-SA 4.0. Some of their
fields, word forms and wrong answers among them, are taken from the dictionary.

## Language models

The app can use the system's on-device model or download an open model to the phone from Hugging Face: Gemma 4 E4B
and E2B by Google, Qwen 3 4B and Qwen 3.5 2B by Alibaba Cloud, all under Apache 2.0 on their publishers' model cards.
The app downloads their MLX versions made by the mlx-community. No model weights are part of this repository or of the
app. Each model comes under its own terms from its publisher.

## Swift packages

`DictCore` depends on [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm),
[swift-huggingface](https://github.com/huggingface/swift-huggingface) and
[swift-transformers](https://github.com/huggingface/swift-transformers), and through them on further packages, under
MIT, Apache 2.0, BSD and zlib licences. Some of them carry code of other projects inside: MLX in mlx-swift has
PocketFFT, {fmt}, JSON for Modern C++, metal-cpp and smaller pieces from V8, Thrust and others, and mlx-swift-lm has
XGrammar with picojson and DLPack. Some code is adapted from PyTorch, NumPy, opt_einsum, fastermath, Julien Pommier's
NEON math and mlx-vlm, whose licences the packages do not carry. Their texts are in `scripts/third-party/`. The app's
page "Licences and sources" shows their licence and notice texts in full. `scripts/make-licenses.py` collects them
from the packages before each build and stops when a notice is not where it was.

## App icon

The letter of the app icon is drawn from [Inter](https://rsms.me/inter/) SemiBold, under the SIL Open Font License
1.1 (`scripts/make-icon.swift`).
