# dict.ki

An offline German dictionary for iPhone with an on-device language model and a word trainer. Read `README.md` first,
then `docs/decisions.md` and `DESIGN.md`.

## This repository is public

Whatever is committed here is visible to anyone at once and stays in the history. Treat every commit as published.

- Private material lives in `private/`, a separate private repository that this one ignores: the owner's own word
  sets, the demo word sets the app ships with, working notes, research on a learner's material, data derived from copyrighted word lists, signing data. The
  app builds and runs without it.
- Never commit here: anything from `private/`; word lists taken from textbooks or from other copyrighted lists;
  personal data (e-mail addresses, device or account identifiers, home paths, names of people other than the author's
  in `LICENSE`); secrets; notes about the state of the owner's phone or accounts; screenshots of anything but the
  app itself. One exception for names: the cited authors in the two bibliographic lists
  `dict-build/reference-fixes.tsv` and `dict-build/recovered-references.tsv`.
- `DictKI/Resources/dict.sqlite` is ignored and must stay untracked. The word sets that ship in the app are the demo
  sets, `DictKI/Resources/demo.*.wortschatz`, built from `private/demo-set/` and ignored here too: no file of a word
  set is committed in this repository. Everything in `DictKI/Resources/` ships, so no other set goes there: the
  owner's sets are built into `private/wortschatz/build/app/` and reach the phone as files.
- The Apple developer team is not in the project file. `scripts/install-on-iphone.sh` reads it from
  `private/signing.env` or from the environment.
- Documentation here is written in English. Working notes in another language go to `private/docs/`.
- Before every push run `scripts/check-public.sh`. After `scripts/install-hooks.sh` git runs it by itself and refuses
  the push when it finds something. Fix what it reports. Do not go around it.
- When it is not clear whether something may be public, put it in `private/` and ask the owner.

The working rules that are not public are in @private/CLAUDE.md, when that repository is mounted.
