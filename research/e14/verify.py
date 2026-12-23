"""Compare stable research outputs across two independent runs."""
import json
import sys
from pathlib import Path


def compare(first, second, path):
    if type(first) is not type(second):
        raise ValueError(f'Type changed at {path}')
    if isinstance(first, dict):
        if first.keys() != second.keys():
            raise ValueError(f'Keys changed at {path}')
        for key in first:
            compare(first[key], second[key], f'{path}.{key}')
    elif isinstance(first, list):
        for i, (a, b) in enumerate(zip(first, second, strict=True)):
            compare(a, b, f'{path}[{i}]')
    elif isinstance(first, float):
        if abs(first-second)>1e-12:
            raise ValueError(f'Float changed at {path}')
    elif first != second:
        raise ValueError(f'Value changed at {path}')


def main(first, second):
    outputs = ['baseline.json','benchmark.json','candidate-layer.json','conditional.json',
               'interval-comparison.json','lexical-scores.json','lexical.json']
    for name in [*outputs, *['followup/'+p for p in outputs if p not in ('baseline.json','conditional.json')],
                 'acoustic-layer.json','contact-scores.json','Clips.md','controls.json']:
        paths = []
        for directory in (first,second):
            extended = directory/'controls-extended.json'
            paths.append(extended if name=='controls.json' and extended.exists() else directory/name)
        a,b = [path.read_text() for path in paths]
        if name.endswith('.json'):
            x,y = json.loads(a),json.loads(b)
            if name=='controls.json':
                for z in (x,y):
                    z.pop('extraSeconds')
                    z.pop('peakRSSBytes')
            compare(x,y,name)
        elif a!=b:
            raise ValueError(f'Text changed in {name}')
        print(name+' verified')


if __name__=='__main__':
    main(*map(Path,sys.argv[1:]))
