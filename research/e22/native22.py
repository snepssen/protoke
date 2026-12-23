"""Small interface vectors and absolute-lock regressions using known synthetic truth."""
from copy import deepcopy
from pathlib import Path
import subprocess
import sys
import numpy as np
from fusion22 import accepted, physical_support, resolve
from groups19 import Evidence, Window
from sound_inputs import save


def synthetic():
    rate=48000
    t=np.arange(0,48000,120,dtype=int)
    x=np.zeros((len(t),94),dtype='f')
    x[:,0]=np.where(t<24000,-16,-52)
    x[:,-4]=np.where(t<24000,.91,.05)
    x[:,-3]=np.where(t<24000,180/500,0)
    x[:,40:60]=np.linspace(-55,-20,20)+x[:,0:1]
    p=np.zeros((len(t),5),dtype='f')
    co=np.tile(np.where(t<23880,.81,.24)[:,None],(1,5))
    curves=np.zeros((len(t),2),dtype='f')
    curves[:,1]=np.where(abs(t-24000)<240,.91,.20)
    evidence=Evidence(t,x,p,co,curves,p,np.zeros(len(t)))
    items=[dict(id=i,start=a,end=b,sound={'probability':{f:.85}},score=.78)
           for i,a,b,f in [(1,16200,20040,'vowel'),(2,16200,24000,'vowel'),
                           (3,26760,30240,'noise'),(4,24480,29300,'noise')]]
    w=Window(items,rate,48000,evidence)
    g=[dict(expectedFamily=f,expectedPhones=[ph]) for f,ph in [('vowel','a'),('noise','s'),('closure','t')]]
    def edge(i,side,sample,candidate,score):
        return dict(group=i,side=side,sample=sample,occurrenceIds=[candidate],transition=i+(side=='release'),
                    withinWord=True,directionAgreement=True,timedEvidence=True,boundarySupport=score,
                    uncontested=True,familySupport=.85,accepted=True)
    old=edge(0,'release',20040,1,.41)
    neighbour=edge(1,'onset',26760,3,.65)
    correct=edge(0,'release',24000,2,.66)
    candidate=dict(publishedWord=dict(startSample=12000,endSample=37800,manualLock=False),
                   phoneticPath=dict(source='recognised',groups=g),landmarks=[old,neighbour])
    newly=deepcopy(candidate)
    newly['landmarks']=[correct,neighbour]
    return w,candidate,newly


def regressions():
    w,base,trial=synthetic()
    def test(b,t,mode):
        selected,changes,dropped=resolve([b],[t],w,0,mode)
        return dict(samples={str(key):e['sample'] for key,e in selected[0].items()},
                    changes=changes,reasons=[q['reason'] for q in dropped])
    strict=test(base,trial,'additive')
    corrected=test(base,trial,'conflict')
    assert strict['samples']["(0, 'release')"]==20040
    assert corrected['samples']["(0, 'release')"]==24000
    assert corrected['samples']["(1, 'onset')"]==26760
    locked=deepcopy(base)
    locked['publishedWord']['manualLock']=True
    a=test(locked,trial,'conflict')
    hard=deepcopy(base)
    hard['landmarks'][0]['manualLock']=True
    b=test(hard,trial,'conflict')
    for lock in (a,b):
        assert lock['samples']==strict['samples'] and 'manual-lock' in lock['reasons']
    edge=deepcopy(trial['landmarks'][0])
    edge.update(group=1,transition=2,sample=24480,occurrenceIds=[4])
    inversion=deepcopy(base)
    inversion['landmarks']=trial['landmarks']+[edge]
    out=test(base,inversion,'conflict')
    assert 'inverted-articulation' in out['reasons']
    return dict(knownRelease=24000,nearbyOnset=26760,strictAdditive=strict,conflictAware=corrected,
                wordManualLock=a,landmarkManualLock=b,inversion=out,
                qualification='Constructed feature and observation rows with known clock truth.')


def vectors():
    matrix=[]
    basic=dict(directAttack=.20,directRelease=.70,dipDb=0.,shapeMotionDb=0.,
               fricationLoss=0.,highBandDb=0.,levelTaperDb=0.,
               continuity50=.4,voicingLoss=0.,continuityLoss=0.)
    for label,f,side,change in [
        ('pitch-only','vowel','release',dict(continuity50=.92,pitchStep=5.0)),
        ('vowel-voicing-loss','vowel','release',dict(voicingLoss=.35)),
        ('voiced-shape-change','vowel','release',dict(shapeMotionDb=7.1,directAttack=.49)),
        ('echo-tail','vowel','release',dict(levelTaperDb=7.5,continuity50=.95)),
        ('frication-end','noise','release',dict(fricationLoss=.16)),
        ('following-closure','closure','release',dict(dipDb=9.,directAttack=.39)),
        ('weak-direct-cue','vowel','release',dict(directRelease=.34,voicingLoss=.50)),
        ('renewed-attack','vowel','onset',dict(directAttack=.45,dipDb=8.)),
    ]:
        d=basic|change
        matrix.append(dict(tag=label,family=f,role=side,descriptors=d,expected=physical_support(d,f,side)))
    return dict(clock=[
        dict(masterRate=48000,origin=1968000,localSample=120,masterSample=1968120),
        dict(masterRate=44100,origin=172329,localSample=3962,masterSample=176291),
        dict(masterRate=96000,origin=0,localSample=17,masterSample=17),
        dict(masterRate=48000,origin=345600000,localSample=7200,masterSample=345607200),
    ],release=matrix,qualification='Little interface vectors. They verify deterministic decisions, not model scores.')


def main(out):
    save(out/'native-vectors.json',vectors())
    save(out/'lock-regression.json',regressions())
    subprocess.run(['swift',str(Path(__file__).with_name('NativeVectors22.swift')),
                    str(out/'native-vectors.json')],check=True)


if __name__=='__main__':
    main(Path(sys.argv[1]))
