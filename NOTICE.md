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
(https://creativecommons.org/licenses/by-sa/4.0/) and the GNU Free Documentation License. The built dictionary is an
adaptation of those works and is shared under CC BY-SA 4.0. The same attribution is stored inside the database
(table `meta`).

## Content prepared by a language model

The files in `dict-build/ai/` (glosses, translations of examples and expressions, prepositions and cases) and
`dict-build/homonym-order.tsv` were written by a large language model from Wiktionary entries when the dictionary was
built. They are adaptations of Wiktionary content and are shared under CC BY-SA 4.0 as well. No person has reviewed
them line by line. The model itself marked 779 lines as unsure, with `(?)`. In the app every such text carries a
small mark that says a model prepared it.

## The demo word set

`demo-set/` was written for this repository and may be used under the same licence as the code.

## Language models

The app can use the system's on-device model or download an open model (Gemma 4 E4B, Gemma 4 E2B, Qwen 3 4B,
Qwen 3.5 2B) to the phone. No model weights are part of this repository. Each model comes under its own terms from
its publisher.

## Swift packages

`DictCore` depends on [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm),
[swift-huggingface](https://github.com/huggingface/swift-huggingface) and
[swift-transformers](https://github.com/huggingface/swift-transformers), each under its own licence.
