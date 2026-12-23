"""Conservative grapheme/phone alignment over an explicitly configured language."""
from collections import Counter
from functools import lru_cache
import json
from pathlib import Path
import subprocess
import sys
import time
import unicodedata
from lattice18 import group, phones
from sound_inputs import R, read, save

RULES={
    'a':'æ eɪ ɑ ɔ ə ɐ ʌ','e':'ɛ i ɪ ə','i':'ɪ aɪ i ə','o':'ɑ oʊ ɔ ʌ ə u','u':'ʌ ə ʊ u ju',
    'y':'j ɪ i aɪ','b':'b','c':'k s','d':'d','f':'f','g':'ɡ dʒ','h':'h','j':'dʒ',
    'k':'k','l':'l ɫ','m':'m','n':'n ŋ','p':'p','q':'k','r':'ɹ ɚ ɝ','s':'s z ʃ ʒ',
    't':'t ɾ','v':'v','w':'w','x':'k+s ɡ+z z','z':'z',
    'sh':'ʃ','ch':'tʃ k ʃ','ng':'ŋ ŋ+ɡ','th':'θ ð t','ph':'f','ck':'k','qu':'k+w k',
    'wh':'w h','tch':'tʃ','dge':'dʒ','gh':'ɡ f','sc':'s','sch':'sk ʃ',
    'ee':'i ɪ','ea':'i ɛ eɪ','ei':'i eɪ aɪ','ey':'i eɪ','ie':'i aɪ','igh':'aɪ','eigh':'eɪ',
    'ai':'eɪ ɛ','ay':'eɪ','oa':'oʊ ɔ','oe':'oʊ u','oo':'u ʊ ʌ','ou':'aʊ ʌ u oʊ ʊ ə',
    'ow':'aʊ oʊ','oi':'ɔɪ','oy':'ɔɪ','au':'ɔ ɑ','aw':'ɔ ɑ','ew':'u ju','ue':'u ju',
    'ar':'ɑɹ ɑ+ɹ ɜ ɑ','er':'ɚ ɜ ɝ ɛ+ɹ ə+ɹ','ir':'ɜ ɝ ɚ','ur':'ɜ ɝ','or':'ɔɹ ɔ+ɹ ɚ ɜ',
    'ore':'ɔɹ ɔ+ɹ','air':'ɛɹ ɛ+ɹ','ear':'ɪɹ ɪ+ɹ ɜ ɝ','ire':'aɪɚ aɪ+ɚ',
    'ed':'d t ɪ+d ə+d','tion':'ʃ+ə+n','sion':'ʒ+ə+n ʃ+ə+n','le':'ə+l l',
    'ough':'u oʊ ɔ ʌ+f ɔ+f aʊ','re':'ɚ ə+ɹ','our':'aʊ+ɚ aʊɚ ɔ+ɹ','wa':'w+ɑ w+ɔ',
}
WEAK={
    'and':{'a':'ə', 'n':'n', 'd':''},
    'the':{'th':'ð','e':'ə'},
    'of':{'o':'ə','f':'v'},
    'to':{'t':'t','o':'ə'},
}
LANGUAGE_BY_CLIP={f'{i:02}':'en-US' for i in range(1,9)}
UNKNOWN_RANGES={'01':[(121.6,124.25),(178,189),(195,205)],'08':[(289,312)]}
MODES=('whole','syllable','sound','mixed')


def normal(phone):
    return phone.replace('ː','').replace('g','ɡ')


def clusters_for(texts):
    return json.loads(subprocess.run(['node',str(Path(__file__).with_name('segment22.cjs'))],
        input=json.dumps(sorted(set(texts))),capture_output=True,check=True,text=True).stdout)


def chunks(letters,i):
    for j in range(i+1,min(len(letters),i+4)+1):
        key=''.join(letters[i:j])
        values=RULES.get(key,'').split()
        if len(key)==2 and len(set(key))==1 and key[0] in 'bcdflmnprstz':
            values=RULES[key[0]].split()
        for v in values:
            penalty=0 if len(key)==1 else .05
            yield j,tuple(v.split('+')),penalty
        if key=="'" or all(not c.isalnum() for c in key) and j==i+1:
            yield j,(),0.
        if (key=='e' and (j==len(letters) or ''.join(letters[j:]) in ('s','d','ly'))) or (
            key=='gh' and i>0) or (key in ('k','w') and i==0 and letters[j:j+1] in (('n',),('r',))) or (
            key=='b' and i>0 and letters[i-1]=='m' and j==len(letters)):
            yield j,(),.15


def english_paths(letters,seq):
    @lru_cache(maxsize=None)
    def paths(i,p):
        if i==len(letters):
            return ((0.,()),) if p==len(seq) else ()
        options=[]
        for j,phones_,cost in chunks(letters,i):
            q=p+len(phones_)
            if seq[p:q]!=phones_:
                continue
            for delta,rest in paths(j,q):
                options.append((round(cost+delta,6),((i,j,p,q),*rest)))
        if not options:
            return ()
        best=min(score for score,_ in options)
        return tuple(sorted(set((n,a) for n,a in options if n<=best+.075))[:65])
    return [p for _,p in paths(0,0)]


def map_word(graphemes,groups,language,linked=None,reduced=False):
    letters=tuple(unicodedata.normalize('NFC',c['text']).casefold().replace('’',"'") for c in graphemes)
    word=''.join(letters)
    seq=tuple(normal(p) for g in groups for p in g['expectedPhones'])
    if linked is None and reduced and word in WEAK:
        weak=WEAK[word]
        if word=='and' and seq==('ə','n','d'):
            weak=dict(weak,d='d')
        if word=='of' and seq==('ə',):
            weak=dict(weak,f='')
        if word=='and' and seq==('n',):
            weak=dict(weak,a='')
        linked=list(weak.items())
        basis='known reduction'
    else:
        basis='authored pronunciation mapping' if linked else 'bounded English grapheme-to-phone rules'
    if linked:
        path=[]
        i=p=0
        for grapheme,phones_ in linked:
            letters_=unicodedata.normalize('NFC',grapheme).casefold()
            j=i
            while j<len(letters) and len(''.join(letters[i:j]))<len(letters_):
                j+=1
            q=p+len(phones_.split('+')) if phones_ else p
            if (''.join(letters[i:j])!=letters_ or seq[p:q]!=tuple(
                normal(s) for s in phones_.split('+') if s)):
                break
            path.append((i,j,p,q))
            i,p=j,q
        paths=[tuple(path)] if i==len(letters) and p==len(seq) else []
    elif language=='en-US':
        paths=english_paths(letters,seq)
    else:
        paths=[]
    if not seq or len(paths)>64 or not paths:
        return dict(status='unmapped',language=language,basis=basis,graphemes=graphemes,
                    phoneTokens=seq,groups=[None]*len(groups),transitions={},silent=[],alternatives=0)
    ranges=[]
    p=0
    transitions={}
    for i,g in enumerate(groups):
        q=p+len(g['expectedPhones'])
        ranges.append([p,q])
        if i:
            cut=set()
            for path in paths:
                if any(a<p<b for _,_,a,b in path):
                    cut.add(None)
                else:
                    # An unvoiced spelling component attaches to preceding visible text.
                    cut.add(max((j for _,j,_,b in path if b<=p),default=0))
            if len(cut)==1 and None not in cut and 0<next(iter(cut))<len(letters):
                transitions[i]=next(iter(cut))
        p=q
    mapping=[]
    for p,q in ranges:
        alternatives=sorted({tuple((i,j) for i,j,a,b in path if max(a,p)<min(b,q)) for path in paths})
        mapping.append(dict(status='mapped' if len(alternatives)==1 else 'ambiguous',
            graphemes=alternatives[0] if len(alternatives)==1 else None,
            alternatives=alternatives))
    silent=sorted(set.intersection(*(set((i,j) for i,j,a,b in path if a==b) for path in paths)))
    return dict(status='mapped' if len(paths)==1 else 'ambiguous',language=language,basis=basis,
                graphemes=graphemes,phoneTokens=seq,groups=mapping,transitions=transitions,
                silent=silent,alternatives=len(paths))


def mode_segments(word,orthography):
    p=word['publishedWord']
    start,end=p['startSample'],p['endSample']
    clusters=orthography['graphemes']
    if not clusters:
        return {m:[] for m in MODES}
    group_cuts=orthography['transitions']
    syllable_starts={s['groupIds'][0] for s in word['syllableHypotheses'] if s['anyEvidence']}
    observed=[(q['expectedGroups'][0],q['startSample']) for q in word['presentation']
              if q['startKind']=='observed-internal' and q['expectedGroups']
              and q['expectedGroups'][0] in group_cuts]
    sound=[(i,s) for i,s in observed if all(orthography['groups'][n]['status']=='mapped' for n in (i-1,i))]
    syll=[(i,s) for i,s in observed if i in syllable_starts]
    out={}
    for mode,cuts in [('whole',[]),('syllable',syll),('sound',sound),('mixed',observed)]:
        coordinates=[(0,start,'published-word')]
        for g,s in cuts:
            c=group_cuts[g]
            if c>coordinates[-1][0] and s>coordinates[-1][1] and s<end:
                coordinates.append((c,s,'observed-internal'))
        coordinates.append((len(clusters),end,'published-word'))
        out[mode]=[dict(graphemeRange=[a,b],utf16Range=[clusters[a]['utf16'][0],clusters[b-1]['utf16'][1]],
            startSample=s,endSample=t,startKind=k,endKind=l,interpolation=None)
            for (a,s,k),(b,t,l) in zip(coordinates,coordinates[1:])]
    return out


def fixtures():
    regular=[
        ('ship',[(0,2)]),('chat',[(0,2)]),('sing',[(2,4)]),('thing',[(0,2),(3,5)]),
        ('this',[(0,2)]),('knight',[(0,1),(2,5)]),('box',[(2,3)]),('no',[(1,2)]),
        ('Clocked',[(3,5),(5,7)]),('strengths',[(4,6),(6,8)]),('through',[(0,2),(3,7)]),
        ('bake',[(3,4)]),('ring',[(2,4)]),('phoneme',[(0,2)]),
    ]
    supplied=[
        ('and','en-US',('ə','n'),None),('and','en-US',('n',),None),
        ('the','en-US',('ð','ə'),None),('of','en-US',('ə',),None),('to','en-US',('t','ə'),None),
        ('ár','hu',('aː','r'),[('á','aː'),('r','r')]),
        ('śpiew','pl',('ɕ','p','j','ɛ','f'),[('ś','ɕ'),('p','p'),('i','j'),('e','ɛ'),('w','f')]),
        ('schip','nl',('s','x','ɪ','p'),[('s','s'),('ch','x'),('i','ɪ'),('p','p')]),
        ('sjø','nb',('ʂ','ø'),[('sj','ʂ'),('ø','ø')]),
        ('a\u0301','authored',('aː',),[('á','aː')]),
        ('⟆lýnn','unknown',('l','i','n'),None),
        ('n-no','en-US',('n','n','oʊ'),None),
    ]
    segmented=clusters_for([w for w,_ in regular]+[w for w,_,_,_ in supplied]+['👩🏽‍🎤','🇵🇱'])
    results=[]
    for word,expected in regular:
        seq=phones(word)
        one=[dict(expectedPhones=[p]) for p in seq]
        actual=map_word(segmented[word],one,'en-US')
        spans={tuple(p) for g in actual['groups'] if g and g['graphemes'] for p in g['graphemes']}
        spans.update(actual['silent'])
        results.append(dict(word=word,expected=expected,correct=all(p in spans for p in expected),
                            evidence=actual))
    for word,language,seq,linked in supplied:
        one=[dict(expectedPhones=[p]) for p in seq]
        actual=map_word(segmented[word],one,language,linked,reduced=word in WEAK)
        correct=(actual['status']=='unmapped') if language=='unknown' else all(
            g and g['status']=='mapped' for g in actual['groups'])
        results.append(dict(word=word,correct=correct,evidence=actual))
    assert len(segmented['a\u0301'])==len(segmented['👩🏽‍🎤'])==len(segmented['🇵🇱'])==1
    return results


def main(out):
    start=time.perf_counter()
    fusion=read(out/'fusion.json')['clips']
    texts=clusters_for([w['text'] for c in fusion.values() for w in c['words']])
    baseline=read(R/'runs/e20/adaptive.json')['clips']
    result={}
    total=Counter()
    for k,c in fusion.items():
        words=[]
        coverage=Counter()
        for w,source in zip(c['words'],baseline[k]['words']):
            a=w['publishedWord']['startSample']/c['masterRate']
            b=w['publishedWord']['endSample']/c['masterRate']
            language=None if any(a<hi and b>lo for lo,hi in UNKNOWN_RANGES.get(k,[])) else LANGUAGE_BY_CLIP[k]
            same_text=source['phoneticPath']['text']
            if same_text is not None and same_text.casefold()!=w['text'].casefold():
                language=None
            chosen=map_word(texts[w['text']],w['groups'],language,
                            reduced=source['phoneticPath']['source'].startswith(('reduction','reduced')))
            per_mode=mode_segments(w,chosen)
            coverage[chosen['status']+'Words']+=1
            for q in chosen['groups']:
                coverage[(q['status'] if q else 'unmapped')+'Groups']+=1
            coverage['silentLetterSpans']+=sum(any(any(ch.isalpha() for ch in q['text'])
                for q in chosen['graphemes'][i:j]) for i,j in chosen['silent'])
            coverage['mixedWholeWordFallbacks']+=len(per_mode['mixed'])<=1
            coverage['completeDisplayPaths']+=len(per_mode['mixed'])>=len(w['groups'])>1 and all(
                q is not None and q['status']=='mapped' for q in chosen['groups'])
            coverage['partialDisplayPaths']+=1<len(per_mode['mixed'])<len(w['groups'])
            coverage['interpolatedPaths']+=0
            coverage['syllablePaths']+=len(per_mode['syllable'])>1
            coverage['soundPaths']+=len(per_mode['sound'])>1
            coverage['mixedPaths']+=len(per_mode['mixed'])>1
            words.append(dict(id=w['id'],text=w['text'],publishedWord=w['publishedWord'],
                             orthographic=chosen,presentation=per_mode))
        result[k]=dict(words=words,coverage=coverage)
        total.update(coverage)
    cases=fixtures()
    save(out/'orthography.json',dict(schema='protoke.research.display/1',clips=result,totals=total,
         fixtures=cases,qualification='Mapping accuracy and acoustic timing are separate. Glyph shaping is downstream.'))
    save(out/'orthography-cost.json',dict(seconds=time.perf_counter()-start))
    print('Orthography coverage',dict(total), 'fixtures',sum(q['correct'] for q in cases),'/',len(cases))


if __name__=='__main__':
    main(Path(sys.argv[1]))
