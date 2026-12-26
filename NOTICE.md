# Sources, licences and attribution

The code of this repository and the data it works with have different licences.

## Code

The Swift and Python code and the documentation written for this project are under the MIT licence, see `LICENSE`.

## Dictionary data

The dictionary the app uses (`dict.sqlite`, built by `dict-build/build_dict.py` and not stored in git) is an adaptation
of these works:

| Source | What is taken | Licence |
|---|---|---|
| German Wiktionary (de.wiktionary.org), German entries | headwords, forms, senses, examples and quotations, expressions, prepositions and cases | CC BY-SA 4.0 |
| English Wiktionary (en.wiktionary.org), German entries | English glosses, forms, examples and quotations with their translations, derived words, prepositions and cases | CC BY-SA 4.0 |
| Russian Wiktionary (ru.wiktionary.org), German entries | Russian glosses, forms, examples with their translations, phrases, prepositions and cases | CC BY-SA 4.0 |
| FrequencyWords by Hermit Dave, German 50k list built from OpenSubtitles 2018 of the OPUS corpus (opus.nlpl.eu) | word frequencies (`dict-build/raw/frequencywords-de/de_50k.txt`) | CC BY-SA 4.0 (content) |

The Wiktionary entries are read from the machine-readable extracts published at [kaikki.org](https://kaikki.org),
made with Wiktextract: Tatu Ylonen, "Wiktextract: Wiktionary as Machine-Readable Structured Data", Proceedings of
the 13th Conference on Language Resources and Evaluation (LREC), pp. 1317-1325, Marseille, 20-25 June 2022.

We use Wiktionary text under the Creative Commons Attribution-ShareAlike 4.0 licence
(https://creativecommons.org/licenses/by-sa/4.0/). Much of it is also available under the GNU Free Documentation
License, but not all of it, and we do not rely on that. Its entries were written by Wiktionary's contributors. Each
entry of the dictionary is made from the Wiktionary entries of the same title in one, two or all three Wiktionaries,
such as `https://de.wiktionary.org/wiki/Arbeit`. Some forms and spellings come from the pages of those forms. The
history of each page lists its authors. The built dictionary is an adaptation of those works and is shared under
CC BY-SA 4.0. A shorter attribution is stored inside the database (table `meta`).

Many examples are quotations from books, newspapers and other works that Wiktionary's contributors cited with their
source. Rights to the quoted works remain with their holders. Each card in the app has a button "Sources".
It opens a screen that names the Wiktionary pages the entry is made of and, for every example, where it comes from:
the Wiktionary, the sense it illustrates and the reference of a quotation, where the Wiktionary data has one. Some
quotations have no reference in that data, and the screen then says that it has none. The screen reads a file inside
the app and needs no network. The same index is published with the database (`dict-sources-<release>.zip`, built by
`dict-build/build_dict.py` and `dict-build/sources_release.py`).

To ask for the removal of a quotation, write to the address in the project's
[legal notice](https://mobiusprompt.com/dict.ki/impressum.html) or open an issue in this repository. What happens then
is written down in `dict-build/README.md`, under "Takedown". The app says the same on Settings, "Licences and sources".

Wiktionary is a trademark of the Wikimedia Foundation. dict.ki is not affiliated with or endorsed by the Wikimedia
Foundation.

The built database, as the app ships it, is published under CC BY-SA 4.0 as the release
[dictionary-2026-12-11](https://github.com/in4lio/dict.ki/releases/tag/dictionary-2026-12-11) of this repository
(`dict.sqlite.zip`). The dictionary data and the built-in A1 word sets are licensed separately under CC BY-SA 4.0,
and we impose no additional restrictions on their reuse.

## Content prepared by a language model

The data files `dict-build/ai/*.tsv` (glosses, translations of examples and expressions, prepositions and cases) and
`dict-build/homonym-order.tsv` were written by a large language model from Wiktionary entries when the dictionary was
built. They are adaptations of Wiktionary content and are shared under CC BY-SA 4.0 as well. No person has reviewed
them line by line. The model itself marked 779 lines as unsure, with `(?)`. The model's translations of quotations are
not kept in this repository: they belong with the quotations, inside the dictionary. That holds for examples and
for expressions such as "Sein oder Nichtsein, das ist hier die Frage". Which ones are quotations is decided by
Wiktionary's own marks, by a few rules and by a list we reviewed by hand (`dict-build/README.md`). If you find one we
missed, tell us. In the app every text a model
prepared carries a small mark. The answers of the model on the phone stand in blocks headed "Model", and a translation
it writes into a dictionary block carries the same mark, while the line under the question field names the model in
use.

## Word sets

The word sets the app ships with, five A1 sets, are not part of this repository since 25 December 2026. The words were
chosen and the sentences and translations written for dict.ki with the help of language models, without textbooks or
published word lists. Some fields, such as word forms, spelling variants and wrong answers, are taken from the
dictionary above, that is from Wiktionary and FrequencyWords. The sets are licensed under CC BY-SA 4.0, and each file
says so. The files, as the app ships them, are published as the release
[word-sets-a1-2026-12-26](https://github.com/in4lio/dict.ki/releases/tag/word-sets-a1-2026-12-26).

## Language models

The app can use the system's on-device model or, when you ask for it, download an open model to the phone from
Hugging Face: Gemma 4 E4B and E2B by Google, Qwen 3 4B and Qwen 3.5 2B by Alibaba Cloud, all under Apache 2.0 on their
publishers' model cards. The app downloads their MLX versions made by the mlx-community:
[gemma-4-e4b-it-4bit](https://huggingface.co/mlx-community/gemma-4-e4b-it-4bit),
[gemma-4-e2b-it-4bit](https://huggingface.co/mlx-community/gemma-4-e2b-it-4bit),
[Qwen3-4B-4bit](https://huggingface.co/mlx-community/Qwen3-4B-4bit) and
[Qwen3.5-2B-4bit](https://huggingface.co/mlx-community/Qwen3.5-2B-4bit). The cards of the two Gemma conversions name
the licence "gemma", while Google publishes Gemma 4 under Apache 2.0 and the conversions add no terms of their own; we
follow Google. No model weights are part of this repository or of the app. Each model comes under its own terms from
its publisher.

## Swift packages

`DictCore` depends on [mlx-swift](https://github.com/ml-explore/mlx-swift),
[mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm),
[swift-huggingface](https://github.com/huggingface/swift-huggingface) and
[swift-transformers](https://github.com/huggingface/swift-transformers), and through them on further packages, under
MIT, Apache 2.0, BSD and zlib licences. The page lists every package the build resolves, including two that put no code
into the app: swift-syntax runs at build time for macros, and swift-asn1 serves swift-crypto. Some of them carry code of
other projects inside: MLX in mlx-swift has PocketFFT, {fmt}, JSON for Modern C++, metal-cpp and smaller pieces from V8,
Thrust and others, and mlx-swift-lm has XGrammar with picojson and DLPack. JSON for Modern C++ carries a piece of Google
Abseil under Apache 2.0. Some code is adapted from PyTorch, NumPy, opt_einsum, fastermath, Julien Pommier's NEON math
and mlx-vlm, whose licences the packages do not carry; fastermath and the NEON math took their algorithms from the
Cephes Math Library. Their texts are in `scripts/third-party/`. The app's page "Licences and sources" shows their
licence and notice texts in full. `scripts/make-licenses.py` collects them from the packages before every scripted
release build and stops when a notice is not where it was.

## App icon

The letter of the app icon is drawn from [Inter](https://rsms.me/inter/) SemiBold, under the SIL Open Font License
1.1 (`scripts/make-icon.swift`).
