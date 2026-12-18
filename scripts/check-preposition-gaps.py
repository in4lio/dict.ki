"""Builder checks for cases and sibling prepositions absent from the demo. Run with /usr/bin/python3 -I."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile


SCRIPT = Path(__file__).resolve().with_name('build-wortschatz.py')
builder = runpy.run_path(str(SCRIPT))


def gap(gov, sentence):
    return builder['case_gap']({'gov': gov, 'sDe': sentence})


def check_cases():
    for table in builder['DECLENSIONS']:
        forms = {word for row in table for word in row}
        for column, case in enumerate(('Akk', 'Dat', 'Gen'), 1):
            for row in table:
                right = row[column]
                wrong = builder['case_options'](right, case, standalone=table is builder['PERSONAL'])
                assert len(wrong) == 3 and len({w.lower() for w in wrong + [right]}) == 4, (case, right)
                assert set(wrong) <= forms, (case, right, wrong)
    for prep in 'an auf in über unter vor hinter neben zwischen'.split():
        for case, form, other in [('Akk', 'die', 'der'), ('Dat', 'der', 'die')]:
            gov = prep + ' + ' + case + '.'
            result = gap(gov, '{%s %s} Tür' % (prep, form))
            assert result['right'] == form and other in result['wrong'] and form not in result['wrong']
            assert gap(gov, '{%s %s} Tür' % (prep, other)) is None
    for text in ['{zum} Haus', '{zur} Schule', '{zu} Fuß', '{zu} kaltem Wasser', '{zu} Berlin']:
        assert gap('zu + Dat.', text) is None
    assert 'ich' in gap('wegen + Gen.', 'Sie [blieb] {wegen meiner}.')['wrong']
    assert 'ich' not in gap('wegen + Gen.', 'Sie [blieb] {wegen meiner} Arbeit.')['wrong']
    assert gap('an + Akk. / an + Dat.', 'Wir [arbeiten] {an der} Lösung.') is None
    gov = 'mit + Dat. / über + Akk.'
    assert gap(gov, 'Ich [rede] {mit} Freunden {über das} Haus.') is None
    assert gap(gov, 'Ich [rede] {mit ihm} {über das} Haus.')['sentence'] == 'Ich [rede] {mit ___} {über das} Haus.'


def check_siblings(folder):
    def build():
        subprocess.run([sys.executable, '-I', str(SCRIPT), '--sets', str(folder), '--gap-tasks'],
                       check=True, stdout=subprocess.PIPE)
        tasks = (folder / 'build/gap-tasks.tsv').read_text(encoding='utf-8').splitlines()
        document = json.loads((folder / 'build/app/praepositionen.wortschatz').read_text(encoding='utf-8'))
        return [s.split('\t') for s in tasks if not s.startswith('#')], {u['prep']: u for u in document['units']}

    prepared = folder / 'prepared'
    (prepared / 'praepositionen').mkdir(parents=True)
    # no namespace: the ids in the file for the app are the ids in the build, which gaps.tsv is keyed by
    (folder / 'namespace.txt').write_text('-\n', encoding='utf-8')
    (folder / 'wortschatz_praepositionen.md').write_text(
        '## Verben\n### Mit Akkusativ\n- sich freuen · auf + Akk. — предвкушать\n- sich freuen · über + Akk. — радоваться\n',
        encoding='utf-8')
    (prepared / 'praepositionen/01-01.tsv').write_text(
        'sich freuen | sich freuen · auf + Akk.\tto look forward to\tWir [freuen uns] {auf das} Wochenende.\t'
        'Мы [ждём] выходных.\tWe [look forward to] the weekend.\tN\tЯ жду лета.\tIch freue mich auf den Sommer.\n'
        'sich freuen | sich freuen · über + Akk.\tto be glad about\tIch [freue mich] {über deinen} Anruf von gestern.\t'
        'Я [рад] твоему вчерашнему звонку.\tI [am glad] you called yesterday.\tN\tЯ рад победе.\tIch freue mich über den Sieg.\n',
        encoding='utf-8')
    tasks, units = build()
    assert len(tasks) == 2 and all('gap' not in u and 'caseGap' not in u for u in units.values())
    for _, _, _, _, right, candidates, sibling in tasks:
        assert {right, sibling} == {'auf', 'über'} and candidates.split(', ')[0] == sibling
        assert right not in candidates.split(', ') and candidates.split(', ').count(sibling) == 1
    old = units['auf']['id'] + '\tsich freuen\tauf\tan, in, vor'
    reviewed = units['über']['id'] + '\tsich freuen\tüber\tan, in, vor, auf\n'
    (prepared / 'gaps.tsv').write_text(old + '\n' + reviewed, encoding='utf-8')
    tasks, units = build()
    assert len(tasks) == 1 and tasks[0][4] == 'auf' and 'über' not in units['auf']['gap']['wrong']
    assert units['über']['gap']['siblings'] == ['auf']
    (prepared / 'gaps.tsv').write_text(old + '\tüber\n' + reviewed, encoding='utf-8')
    tasks, units = build()
    assert not tasks and 'siblings' not in units['auf']['gap'] and 'über' not in units['auf']['gap']['wrong']


if __name__ == '__main__':
    check_cases()
    out = SCRIPT.parents[1] / '.build'
    out.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out, prefix='preposition-') as folder:
        check_siblings(Path(folder))
    print('preposition builder checks passed')
