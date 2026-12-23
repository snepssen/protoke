"""Private per-clip audit. Never distribute with masked listening material."""
from sound_inputs import W,read
from html import escape


def cell(s):
    return escape(str(s),quote=False).replace('|','&#124;').replace('\n',' ')


def main():
    c = read(W/'candidate-layer.json')
    ref = read(W/'reference-layer.json')
    spans = read(W/'span-links.json')
    oracle = read(W/'oracle.json')
    phrases = read(W/'phrases.json')
    matches = read(W/'matches.json')
    lines = ['# E13 • 63 recording-held-out predictions', '',
             'Private research comparison. Each time is local to the 2.4 s clip in milliseconds. '
             'Reference IDs and candidate IDs are separate. A dash means unresolved or outside the '
             'primary scoring mask. Start and end matches are independent at 30 ms. The span column '
             'requires one candidate with both endpoints. Class tests on reference spans use the '
             'listener’s timing. Candidate scores are uncalibrated. Literal annotations remain intact in reference-layer.json.', '']
    for name,r in sorted(c.items()):
        truth = ref[name]
        sr = r['rate']
        def ms(s):
            return '–' if s is None else str(round(s*1000/sr,1))
        lines.extend([f"## {name} · {cell(truth['song'])} · {truth['offset']/sr:g} s · {r['lane']}",''])
        passage = r['passage']
        tokens = passage['words']
        for title,field in [('ASR','word'),('Sheet context','contextual'),('Sound-supported','reconstruction'),
                            ('Exploratory splits','alternative')]:
            text = ' '.join(' '.join(t[field]) if field=='alternative' else t[field] for t in tokens)
            lines.extend([f"**{title}**  {cell(text) or 'No words'}",''])
        if name in phrases:
            lines.extend(['**Derived comparison phrase**  '+cell(phrases[name]),''])
        if truth['note']:
            lines.extend(['**Listener note**  '+cell(truth['note']),''])
        for key,title in [('possibleSkips','Unresolved sheet skips'),('alternativeSkips','After alternative splits')]:
            if passage[key]:
                lines.extend(['**'+title+'**  '+cell(' · '.join(x['token'] for x in passage[key])),''])
        lines.extend(['|Ref ID|Span ms|Heard|Source|Cue → prediction at reference span|Start match|End match|Candidate ID|',
                      '|---|---|---|---|---|---:|---:|---:|'])
        edges = [{e['event']:ms(e['sample']) for e in matches[name]['learned'][key]} for key in ('start','end')]
        for e,q in zip(truth['events'],oracle[name],strict=True):
            i = e['id']
            cue = q['anchor']+' → '+q['coarse'] if q['anchor']!='open' else 'open'
            lines.append(f"|{i}|{ms(e['start'])}–{ms(e['end'])}|{cell(e['label'])}|{e['source']}{' (unsure)' if e['uncertain'] else ''}|{cue}|{edges[0].get(i,'–')}|{edges[1].get(i,'–')}|{spans[name].get(str(i),'–')}|")
        lines.extend(['','|Candidate ID|Start ms|End ms|Highest closed-class vote|Pitch Δ, semitones|Reset cue|ASR link|',
                      '|---|---:|---:|---|---:|---|---|'])
        for u in r['occurrences']:
            s = u.get('sound')
            q = s['coarse']+' %.2f'%max(s['probability'].values()) if s else '–'
            shift = u['motion'].get('semitones')
            link = ' '.join(t['word'] for t in tokens if u['id'] in t['occurrenceIds'])
            lines.append(f"|{u['id']}|{ms(u['start'])}|{ms(u['end'])}|{q}|{'–' if shift is None else round(shift,2)}|{u['evidence']['resetCue']}|{cell(link) or '–'}|")
        if not r['occurrences']:
            lines.append('|–|–|–|No detected starts|–|–|–|')
        lines.append('')
    (W/'Clips.md').write_text('\n'.join(lines)+'\n')


if __name__=='__main__':
    main()
