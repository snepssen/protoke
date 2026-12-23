"""Fresh native cancellation/restart and cross-rate audio checks."""
from pathlib import Path
import subprocess
import sys
import time
import numpy as np
from scipy.signal import resample_poly
import soundfile as sf
from sound_inputs import R, read, save
from parity23 import BIN, deviation, invoke


def main(out):
    trial=out/'native-regression'
    trial.mkdir(exist_ok=True)
    mid=trial/'cancelled.json'
    cache=trial/'cache'
    mix=read(out/'full-song.json')['05']['source']
    path=out/'private-weights.json'
    command=[BIN,mix,mid,'--weights',path,'--cache',cache,'--chunk','1024']
    child=subprocess.Popen(command,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    time.sleep(.65)
    assert child.poll() is None
    child.terminate()
    child.communicate(timeout=10)
    atomic=not mid.exists() and not list(cache.glob('*.json'))
    assert atomic
    restart=invoke(Path(mix),trial/'restarted.json',path,1024,('--cache',str(cache)))
    warm=invoke(Path(mix),trial/'cached.json',path,1011,('--cache',str(cache)))
    assert not restart['cacheHit'] and warm['cacheHit'] and restart['analysis']==warm['analysis']
    cold=read(out/'full-song-native/05-main.json')['analysis']
    # Previous full-song primary used the supplied lane, so compare clock geometry separately.
    assert cold['sampleCount']==restart['analysis']['sampleCount'] and cold['rate']==restart['analysis']['rate']

    source=out/'vectors/sustained.wav'
    pcm,sr=sf.read(source,dtype='float32')
    voice=resample_poly(pcm,147,160)
    converted=trial/'44.1k-stem.wav'
    sf.write(converted,voice,44100,subtype='FLOAT')
    result=invoke(source,trial/'cross-rate.json',path,1024,('--voice',str(converted),'--diagnostic'))
    native=np.array(result['diagnostic']['sourcePCM'])
    reference=resample_poly(voice,160,147)[:len(pcm)]
    start=300
    signal=reference[start:-start]
    errors={d:deviation(signal,native[start+d:len(reference)-start+d])['median'] for d in range(-4,5)}
    save(out/'native-regression.json',dict(cancellation=dict(returnCode=child.returncode,
             noCommittedResult=atomic,successfulRestart=restart['seconds'],cachedReplay=warm['seconds'],
             sameEvidence=restart['analysis']==warm['analysis']),
         crossRate=dict(sourceSamples=len(voice),referenceSamples=len(reference),
                        actualSamples=len(native),closestIntegerLag=min(errors,key=errors.get),
                        centralPCM=deviation(signal,native[start:len(reference)-start]),
                        reference='SciPy Kaiser polyphase compared with AVAudioConverter')),
    )
    print('Native cancellation was atomic, restart and cache matched, resampling compared.',flush=True)


if __name__=='__main__':
    main(Path(sys.argv[1]))
