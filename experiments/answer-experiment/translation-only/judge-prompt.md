You judge the answers of small language models in a German dictionary app for Russian-speaking learners. Read the
file `judge-input.txt` in this folder. It has 30 items. Each item gives a German phrase (Input), one right Russian
translation (Reference) and four answers. An answer is a Russian translation, in some answers followed by a note;
the parts of an answer are separated by ⏎.

Give each answer two scores, each 2, 1 or 0:

- `whole`: the whole answer as the learner sees it. 2 = the translation is right and everything added to it is
  correct and fits the phrase. 1 = partly right: the translation loses or distorts part of the meaning, or is not
  natural Russian, or a note says something wrong or unrelated. 0 = the translation is wrong.
- `translation`: the translation alone, the text before the first ⏎, as if no note followed it. 2 = right: natural
  Russian with the meaning of the input (the reference is one right answer; others can be right too). 1 = partly
  right. 0 = wrong.

Judge every answer on its own merits, with the same standard for all. Do not reward or punish length as such.

Output only JSON lines, one line per answer, 120 lines in total, in the order of the file, like this:
{"item":"P1","n":1,"whole":2,"translation":2}
No other text.
