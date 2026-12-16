# Demo word set

A small word set for the trainer: 76 units of everyday German at about level A2 to B1, each with a Russian and an
English meaning and one example sentence. With it the trainer in a copy of this repository is not empty.

- `wortschatz_unregelmaessige_verben.md`: strong verbs, two blocks of eight.
- `wortschatz_praepositionen.md`: verbs with a fixed preposition, two blocks of six.
- `wortschatz_themen.md`: everyday words in three groups (in town, at work, shopping and cooking), two blocks of eight each.
- `prepared/`: for every unit the English meaning, the sentence in three languages with the word marked, and for a verb a short sentence pair.
- `order.txt`: the order of the sets in the app. `build/`: what the build script writes. It is not kept in git.

The content is original: the words were chosen and every sentence and translation was written for this set. Nothing
comes from a textbook or from another word list. It is free to use, change and share together with this repository.

To rebuild and check the set (the script needs the dictionary, `DictKI/Resources/dict.sqlite`):

    /usr/bin/python3 -I scripts/build-wortschatz.py --sets demo-set --report
    DictCore/.xcbuild/Build/Products/Release/dicteval --check-trainer DictKI/Resources/wortschatz-demo.json

The first command writes `DictKI/Resources/wortschatz-demo.json`, the file the app ships with.

To train your own words, write them in a folder of your own in the same format and build them into
`DictKI/Resources/wortschatz.json`. The app reads that file instead of the demo set when it is there, and git ignores
it:

    /usr/bin/python3 -I scripts/build-wortschatz.py --sets my-sets --app DictKI/Resources/wortschatz.json
