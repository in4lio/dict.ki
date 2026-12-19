# Demo word set

A small word set for the trainer: 76 units of everyday German at about level A2 to B1, each with a Russian and an
English meaning and one example sentence. With it the trainer in a copy of this repository is not empty.

- `wortschatz_unregelmaessige_verben.md`: strong verbs, two blocks of eight.
- `wortschatz_praepositionen.md`: verbs with a fixed preposition, two blocks of six.
- `wortschatz_themen.md`: everyday words in three groups (in town, at work, shopping and cooking), two blocks of eight each.
- `prepared/`: for every unit the English meaning, the sentence in three languages with the word marked, and for a verb a short sentence pair.
- `order.txt`: the order of the sets in the app. `build/`: what the build script writes. It is not kept in git.
- `namespace.txt`: the first part of the sets' ids, `demo`. The set of `wortschatz_themen.md` is `demo.themen`.
- `revisions.txt`: the revision of each set. The build script raises it when the set's file comes out different.

The content is original: the words were chosen and every sentence and translation was written for this set. Nothing
comes from a textbook or from another word list. It is free to use, change and share together with this repository.

To rebuild and check the set (the script needs the dictionary, `DictKI/Resources/dict.sqlite`):

    /usr/bin/python3 -I scripts/build-wortschatz.py --sets demo-set --report
    DictCore/.xcbuild/Build/Products/Release/dicteval --check-trainer DictKI/Resources

The first command writes one file per set, `DictKI/Resources/demo.<set>.wortschatz`. These are the files the app
ships with.

To train your own words, write them in a folder of your own in the same format, give it a `namespace.txt` of its own
and build it:

    /usr/bin/python3 -I scripts/build-wortschatz.py --sets my-sets

The files of your sets appear in `my-sets/build/app/`. Open one on the iPhone from Files or send it there by AirDrop,
and dict.ki adds the set to the trainer; Settings can add one from a file too. A newer revision of a set replaces the
older one, and the progress stays. Settings lists every set: a demo set is hidden and shown again there, a set of
yours is deleted, and the progress of its words stays.
