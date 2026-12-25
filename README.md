# dict.ki

**A German study companion that knows when not to use AI.** Offline, on iPhone.

A dictionary for the facts. An on-device model for the nuance. A trainer for the words that don’t stick.
German ↔ English and Russian so far. The code is open, so you~~r agent~~ can add your own language.

I type “*Arbiet*”. My phone finds “*die Arbeit*”. One of the translations is “job”. But German already has
“*der Job*”. So do I say “*Ich suche Arbeit*” or “*Ich suche einen Job*”? This is where I usually want to ask
my dictionary a question.

I built dict.ki for my German class — no reception needed. Look up a word, ask a question right on its card,
and the on-device model answers with that exact entry in front of it. Grammar from the dictionary, no cloud.

<p>
  <img src="docs/screenshots/search-typo.gif" width="24%" alt="Typing Arbiet opens die Arbeit and its table of forms">
  <img src="docs/screenshots/question.gif" width="24%" alt="Asking about the difference between Arbeit and Job on the word card">
  <img src="docs/screenshots/sentence.gif" width="24%" alt="The translation of Ich rufe dich morgen an with anrufen in the word list">
  <img src="docs/screenshots/trainer.gif" width="24%" alt="Five exercises on strong verbs in the trainer">
</p>

## What happens when I type “*essen*”?

My first idea was to let a language model look up every word. For “*essen*”, the built-in model on my
iPhone picked the verb, “*essen*” (to eat). A perfectly good answer, unless I’d skipped the capital in “*das Essen*”
(the meal). The dictionary offered both.

On an iPhone, on the inputs I’d set aside for testing, the model and the dictionary each got 85% right.
The median lookup took 618 ms with the model and under 1 ms with the dictionary alone.

Asking the model only when the search was unsure did better, at 94%. But often I’d wait for the model to
give me the same list the dictionary already had. In class, I’d rather tap the word and get back to the
conversation.

So I took the model out of word lookup.

## Where did the verb go?

“*Ich rufe dich morgen an.*” I’ll call you tomorrow. The verb I want to look up is “*anrufen*”. Try copying
and pasting it from that sentence.

Type the whole sentence and dict.ki puts “*rufe*” and “*an*” back together. The model translates the
sentence once. The app uses that translation to choose a meaning for each German word. If it’s unsure,
it shows up to three.

## A textbook full of words

Every chapter brings dozens of new words. I keep the chapter’s list one tap away in class and practise it
later with spaced repetition.

Every word is practised in a sentence — first I pick its meaning, then the German word itself. The wrong
options are look-alikes from the same set, the same chapter first, so guessing doesn’t help, and anything I miss
comes back before the session ends.

The app comes with word sets for level A1, and Settings downloads new sets and updates from my server. The sets
aren't in this repository, so an app built from it starts with an empty trainer and gets them there.

<p>
  <img src="docs/screenshots/word-card.png" width="19%" alt="The word card for die Arbeit with its meanings and forms">
  <img src="docs/screenshots/sentence.png" width="19%" alt="A translated sentence and the words in it">
  <img src="docs/screenshots/trainer-sets.png" width="19%" alt="Progress through the A1 word sets">
  <img src="docs/screenshots/look-sapporo.png" width="19%" alt="The red article in the Sapporo theme">
  <img src="docs/screenshots/look-munich-dark.png" width="19%" alt="The word card in the dark appearance">
</p>

Two themes, both in light and dark. Munich 72 uses an orange background to tell you “*Arbeit*” is feminine.
Sapporo 72 keeps the card quiet and lets a little red “*die*” do the job.

## What’s behind the word card?

You don’t need the infinitive, the right article, or even the right spelling — type “*gegangen*” or
“*hängt ab*” and search still lands on the entry. Behind it sit over 225,000 Wiktionary entries, with many of
their gaps filled in once at build time by a large model. You always know who’s speaking: a book icon for the
dictionary, sparkles for anything a model wrote.

<details>
<summary>How dict.ki handles a query and where it can go wrong</summary>

```mermaid
flowchart LR
    I[What you typed] --> S[Dictionary search]
    S -->|one clear match| C[Word card]
    S -->|several candidates| L[List to choose from]
    S -->|a sentence| M[Model on the phone]
    S -->|not in the dictionary| M
    C --> Q[Free question] --> M
```

About 31% of entries have neither an English nor a Russian translation. I haven’t checked every
model-generated addition by hand, and the model on the phone can get the grammar wrong.

See the [experiments, test results and known limits](docs/decisions.md).

</details>

## Licences

The code is under the [MIT licence](LICENSE). The dictionary data is derived from Wiktionary and shared
under CC BY-SA 4.0: the built dictionary is in the [release](https://github.com/in4lio/dict.ki/releases/tag/dictionary-2026-12-11).
See [NOTICE.md](NOTICE.md) for sources and attribution.
