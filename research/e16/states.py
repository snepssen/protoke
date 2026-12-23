"""Estimate local continuity at multiple time scales before constructing occurrences."""
import numpy as np
from scipy.fft import dct
from scipy.ndimage import gaussian_filter1d, maximum_filter1d
from scipy.signal import find_peaks
import torch
from torch import nn
from sound_inputs import W, read, save, ORIGINAL
from sound_score import assign, valid

torch.set_num_threads(2)
RADII = np.array([6,15,30,50,90])
METHODS = ('level','short','envelope','change','state','pitchInput','hybrid')


def shift(x, lag):
    return x[np.clip(np.arange(len(x))+lag,0,len(x)-1)]


def representation(v):
    x=v['x']
    level=x[:,0]
    mel=x[:,40:60]-x[:,30:31]
    cep=dct(mel,axis=1,norm='ortho')[:,1:10]
    long=dct(x[:,70:90]-x[:,60:61],axis=1,norm='ortho')[:,1:9]
    short=np.column_stack([x[:,:6],x[:,6:10]-x[:,0:1]])
    fast=gaussian_filter1d(short,2,axis=0)
    slope=shift(fast,4)-shift(fast,-4)
    shape=gaussian_filter1d(cep,3,axis=0)
    movement=shift(shape,7)-shift(shape,-7)
    features=np.column_stack([short,slope,cep,long,movement,x[:,30:36],x[:,-4]])
    hz=x[:,-3]*500
    pitch=np.column_stack([np.log2(hz.clip(55)/110),x[:,-2:]])
    def difference(y, lag):
        return np.sqrt(np.mean((shift(y,lag)-shift(y,-lag))**2,axis=1))
    energy=np.abs(slope[:,0])/10
    spectral=np.maximum(difference(fast,4)/5,energy*.6)
    resonance=difference(shape,7)/10
    gate=np.clip((maximum_filter1d(level,17)+62)/30,0,1)
    scores={name:gaussian_filter1d((1-np.exp(-value))*gate,1.5)
            for name,value in [('level',energy),('short',spectral),('envelope',resonance),
                               ('change',.50*spectral+.50*resonance)]}
    return features.astype('f'),pitch.astype('f'),scores


def targets(v,events):
    t=v['t']
    interior=np.full(len(t),-1.)
    for event in events:
        if not event['uncertain']:
            margin=np.minimum(t-event['start'],event['end']-t)
            interior=np.maximum(interior,margin)
    mask=interior>=0
    return (interior[:,None]>=RADII*v['sr']/1000).astype('f'),mask


class Network(nn.Module):
    def __init__(self,width):
        super().__init__()
        layers=[]
        for dilation in (1,3,8,16):
            layers.extend([nn.Conv1d(width,20,5,padding=dilation*2,dilation=dilation),nn.SiLU()])
            width=20
        self.layers=nn.Sequential(*layers,nn.Conv1d(width,len(RADII),1))

    def forward(self,x):
        return self.layers(x.transpose(1,2)).transpose(1,2)


def matrix(row,pitched):
    return np.column_stack((row['features'],row['pitch'])) if pitched else row['features']


def fit(rows,pitched):
    torch.manual_seed(1616)
    # Pad the two sample rates independently to the longest local grid.
    width=max(len(row['t']) for row in rows)
    def padded(x):
        return np.pad(x,((0,width-len(x)),(0,0)))
    data=[matrix(row,pitched) for row in rows]
    raw=np.vstack(data)
    mean=raw.mean(0)
    sd=raw.std(0).clip(.01)
    x=torch.from_numpy(np.stack([padded(((v-mean)/sd).clip(-5,5)) for v in data]))
    y=torch.from_numpy(np.stack([padded(row['y']) for row in rows]))
    mask=torch.from_numpy(np.stack([padded(row['mask'][:,None]) for row in rows])).float()
    model=Network(x.shape[2])
    optimizer=torch.optim.AdamW(model.parameters(),lr=.004)
    for epoch in range(10):
        for indexes in torch.randperm(len(x)).split(9):
            optimizer.zero_grad()
            logits=model(x[indexes])
            loss=nn.functional.binary_cross_entropy_with_logits(logits,y[indexes],reduction='none')
            loss=(loss*mask[indexes]).sum()/(mask[indexes].sum()*len(RADII))
            loss.backward()
            optimizer.step()
    return model.eval(),mean,sd


@torch.no_grad()
def infer(row,trained,pitched):
    model,mean,sd=trained
    x=torch.from_numpy(((matrix(row,pitched)-mean)/sd).clip(-5,5))
    coherence=model(x[None])[0].sigmoid().numpy()
    change=1-coherence@np.array([.24,.4,.24,.09,.03])
    gate=np.clip((maximum_filter1d(row['x'][:,0],17)+62)/30,0,1)
    return coherence,gaussian_filter1d(change*gate,1.5)


def process(row,models):
    scores=dict(row['scores'])
    coherence,scores['state']=infer(row,models[0],False)
    _,scores['pitchInput']=infer(row,models[1],True)
    prior=gaussian_filter1d(np.max(row['p'][:,:2],axis=1),1.6)
    scores['hybrid']=.72*scores['state']+.28*prior
    return coherence,scores


def cuts(row,score,spacing):
    t=row['t']
    sr=row['sr']
    idx=find_peaks(score,distance=max(1,spacing*.001*sr/t[1]))[0]
    return idx[(t[idx]>.025*sr)&(t[idx]<row['frames']-.025*sr)]


def decode(row,score,ids,hybrid=False):
    t=row['t']
    rate=row['sr']
    def refine(i,axis):
        if not hybrid:
            return int(t[i])
        j=np.arange(max(0,i-8),min(len(t),i+9))
        val=row['p'][j,axis]-.035*abs(j-i)
        return int(t[j[val.argmax()]]) if val.max()>.30 else int(t[i])
    starts=[refine(i,0) for i in ids]
    ends=[refine(i,1) for i in ids]
    pairs=[]
    for a,b,i,j in zip(starts[:-1],ends[1:],ids[:-1],ids[1:]):
        if b<=a+.010*rate:
            a,b=int(t[i]),int(t[j])
        pairs.append((a,b))
    return dict(edges=[starts,ends],pairs=pairs)


def calibrate(rows,models):
    # Inner split only. No test annotation or held-out prediction enters this grid.
    results={name:{} for name in METHODS}
    for r in rows:
        _,scores=process(r,models)
        for tag,score in scores.items():
            for spacing in (42,68,95):
                idx=cuts(r,score,spacing)
                for threshold in (.16,.24,.32,.40,.48,.56,.64,.72):
                    selected=idx[score[idx]>=threshold]
                    spans=decode(r,score,selected,tag=='hybrid')['pairs']
                    hit=len(assign(spans,r['reference'],.03*r['sr']))
                    counts=results[tag].setdefault((spacing,threshold),[0,0,0])
                    counts[0]+=hit
                    counts[1]+=len(spans)
                    counts[2]+=len(r['reference'])
    def objective(k):
        h,p,n=results[tag][k]
        return 2*h/max(1,p+n),-p
    return {tag:max(results[tag],key=objective) for tag in METHODS}


def track(row,scores,config,budget):
    result={}
    for tag in METHODS:
        score=scores[tag]
        spacing,threshold=config[tag]
        peaks=cuts(row,score,spacing)
        natural=peaks[score[peaks]>=threshold]
        info=decode(row,score,natural,tag=='hybrid')
        # The budget sweep ranks actual cuts by strength. We need K+1 cuts for K spans.
        ranked=list(sorted(peaks,key=lambda i:-score[i]))
        fine=cuts(row,score,24)
        ranked.extend(i for i in sorted(fine,key=lambda i:-score[i]) if i not in ranked)
        def select(n):
            return decode(row,score,sorted(ranked[:n+1]),tag=='hybrid')['pairs'] if n else []
        info['budgets']={pct:select(round(budget*pct/100)) for pct in (50,75,100,125,150)}
        info['alternatives']=[int(row['t'][i]) for i in ranked]
        result[tag]=info
    return result


def make_row(v):
    features,pitch,scores=representation(v)
    return dict(v,features=features,pitch=pitch,scores=scores)


def load_rows():
    rows={}
    quota=read(W/'acoustic.json')
    for item in read(ORIGINAL/'master.json'):
        k=item['clip']
        with np.load(W/f'{k}.npz') as f:
            v={n:f[n] for n in ('x','p','t','sr','frames','lane')}
        v.update(sr=int(v['sr']),frames=int(v['frames']),lane=str(v['lane']))
        y,mask=targets(v,item['events'])
        eligible=[e for e in item['events'] if valid(e,v['sr'],'start') and valid(e,v['sr'],'end')]
        rows[k]=dict(make_row(v),name=k,song=item['song'],offset=item['offset'],events=item['events'],
                     y=y,mask=mask,reference=[(e['start'],e['end']) for e in eligible],eligible=eligible,
                     quota=sum(u['end'] is not None for u in quota[k]['units']))
    return rows
