"""E3: summarise one snippet-annotation export: lead/backing pairing, stem levels, spectral-flux onset agreement.
Usage: analyse_snippet_annotation.py <slug>.annotations.json"""
import json,sys,numpy as np,soundfile as sf,statistics as st
from scipy.signal import stft
A=json.load(open(sys.argv[1])); ev=A['events']; T0=A['start']
norm=lambda t:t.strip(" .,!?").lower()
def load(p):
    x,sr=sf.read(p,start=int(T0*48000),frames=int(75*48000),always_2d=True); return x.mean(1),sr
lead,sr=load(A['sources']['lead']['path']); back,_=load(A['sources']['backing']['path'])
def rms(x,a,b): s=x[int(a*sr):int(b*sr)]; return 20*np.log10(np.sqrt((s**2).mean())+1e-9)
L=[e for e in ev if e['source']=='lead']; B=[e for e in ev if e['source']=='backing']
pairs=[];solo=[]
for b in B:
    m=[l for l in L if min(l['end'],b['end'])-max(l['start'],b['start'])>0 and norm(l['text'])==norm(b['text'])]
    (pairs if m else solo).append((b,m[0] if m else None))
print(f"backing events {len(B)}: same word overlapping a lead event {len(pairs)}, backing-only {len(solo)}")
print("backing-only:",[(round(b['songStart'],2),b['text']) for b,_ in solo])
d=[(b['start']-l['start'])*1000 for b,l in pairs]; print(f"pair onset offset backing-lead: median {st.median(d):.0f} ms, |d| max {max(map(abs,d)):.0f} ms")
lv=[rms(lead,l['start'],l['end'])-rms(back,l['start'],l['end']) for b,l in pairs]
print(f"lead minus backing level in paired words: median {st.median(lv):.1f} dB, range {min(lv):.1f}..{max(lv):.1f}; backing louder in {sum(v<0 for v in lv)}/{len(lv)}")
for b,l in pairs: print(f"  {b['songStart']:7.2f} {b['text']:10s} lead-backing {rms(lead,l['start'],l['end'])-rms(back,l['start'],l['end']):+5.1f} dB")
# spectral flux onset check
x=(lead+back); f,t,Z=stft(x,sr,nperseg=1024,noverlap=1024-240); M=np.log1p(np.abs(Z)*50)
flux=np.r_[0,np.maximum(np.diff(M,axis=1),0).sum(0)]; flux=(flux-np.median(flux))/(np.std(flux)+1e-9)
pk=t[1:-1][(flux[1:-1]>flux[:-2])&(flux[1:-1]>=flux[2:])&(flux[1:-1]>1.0)]
near=lambda s:min(abs(pk-s))*1000
S=[e for e in L if e.get('suggestion') and e['kind']=='word']
a=[near(e['start']) for e in S]; s=[near(e['suggestion']['start']) for e in S]
rng=np.random.default_rng(0); r=[near(v) for v in rng.uniform(0,75,2000)]
print(f"distance to nearest spectral-flux peak (lead words n={len(S)}): annotated median {st.median(a):.0f} ms, Parakeet {st.median(s):.0f} ms, random times {st.median(r):.0f} ms; peaks/s {len(pk)/75:.1f}")
