"""Clock-addressed character cues shared by the ASS and native visor paths."""

from bisect import bisect_right
from dataclasses import dataclass
import math
import random

import face_expression
from face_shapes import Mouth, VISEMES
import face_visemes


FPS = 48
PROFILES = {
    "classic": (0., 0., 0., 0.),
    "relaxed": (.45, .40, .40, .45),
    "performer": (.70, .69, .66, .72),
    "theatrical": (.93, 1., .96, .86),
    "party": (.77, .87, 1., 1.),
}
INTERPRETATIONS = ("low resonance", "narrow tone", "frication", "register", "pulses", "retrigger")
LOCKS = {"manuallyLocked", "manuallyVerified", "deliberatelyUntimed"}
VOWELS = {"ah", "oh", "oo", "eh", "ee"}


def clamp(value, lo=0.0, hi=1.0):
    return min(hi, max(lo, value))


def number(value, default, lo=0., hi=1.):
    return clamp(float(value), lo, hi) if type(value) in (float, int) and math.isfinite(value) else default


def smooth(value):
    t = clamp(value)
    return t * t * (3 - 2 * t)


def filter_step(old, value, seconds):
    return old + (value - old) * (1-math.exp(-1/(FPS*seconds)))


def controls(settings):
    preset = settings.get("visorPerformance")
    profile = PROFILES.get(preset, PROFILES["classic"])
    raw = settings.get("visorControls")
    raw = raw if isinstance(raw, dict) else {}
    result = {k: number(raw.get(k), value) for k,value in zip(("expression","head","rhythm","glow"),profile)}
    result.update(articulation=number(raw.get("articulation"),.55),
                  eyes=number(raw.get("eyes"),.70), shell=number(raw.get("shell"),.58),
                  reflectivity=number(raw.get("reflectivity"),.32),
                  curvature=number(raw.get("curvature"),.72,.25,1.),
                  verticalCurvature=number(raw.get("verticalCurvature"),.66,.25,1.),
                  brightnessMin=number(raw.get("brightnessMin"),.63,.32,1.),
                  brightnessMax=number(raw.get("brightnessMax"),.98,.45,1.),
                  reduceMotion=raw.get("reduceMotion") is True or settings.get("directorReducedMotion") is True
                               or settings.get("automationPreset") == "reduced-motion",
                  reduceFlashing=raw.get("reduceFlashing") is not False,
                  hue=raw.get("hue") is True,
                  interpretations=[k for k in INTERPRETATIONS if raw.get(k) is not False])
    result["brightnessMax"] = max(result["brightnessMin"],result["brightnessMax"])
    return result


def locked(w):
    return w.get("manual") or w.get("manualUntimed") or w.get("timingStatus",w.get("status")) in LOCKS


def mouth_parts(projection, entry):
    """The finest division of a word: the mouth follows every sound that was found, also where the lyrics are not divided that far."""
    shown = entry["presentation"]
    finest = "sound" if projection.get("schema") == "protoke.word-sounds.projection/2" else "adaptive"
    return shown.get(finest, shown.get("adaptive",[]))


def articulation(words, projection=None):
    """Reuse lyric and measured-phone visemes, selecting only nearby qualified cuts."""
    observed = {}
    if projection:
        rate = projection["masterRate"]
        for entry in projection["words"]:
            cuts = [p["startSample"]/rate for p in mouth_parts(projection,entry)[1:]]
            observed[(entry["text"],entry["startSample"],entry["endSample"])] = cuts
    result = []
    for word in words:
        if not word.get("timing_reliable",True) or word.get("manualUntimed") or word.get("status") == "deliberatelyUntimed":
            continue
        a,b = word["start"],word["end"]
        if b <= a:
            continue
        spans = face_visemes.viseme_timeline([word])
        # Exact authored overrides stay inside the word, ahead of any inferred phone.
        authored = [(v["start"],v["end"],v["shape"]) for v in word.get("visemes",[])
                    if isinstance(v,dict) and v.get("shape") in VISEMES and
                    type(v.get("start")) in (float,int) and type(v.get("end")) in (float,int) and
                    a <= v["start"] < v["end"] <= b]
        if authored:
            spans = authored
        elif observed and not locked(word) and not word.get("acousticPhones") and len(spans)>1:
            cuts = observed.get((word["text"],round(a*rate),round(b*rate)),[])
            coords = [s for s,_,_ in spans]+[b]
            used = set()
            for i in range(1,len(coords)-1):
                nearby = [(abs(c-coords[i]),c) for c in cuts if c not in used and
                          coords[i-1]+.030 <= c <= coords[i+1]-.030 and abs(c-coords[i])<=.075]
                if nearby:
                    _,coords[i] = min(nearby)
                    used.add(coords[i])
            spans = [(l,r,s[2]) for l,r,s in zip(coords,coords[1:],spans)]
        result.extend((s,min(e,b),v,bool(locked(word) or authored)) for s,e,v in spans if s < min(e,b))
    return sorted(result,key=lambda r:(r[0],r[1]))


@dataclass(frozen=True)
class Pose:
    mouth: Mouth
    eyes: tuple
    gaze: tuple
    angles: tuple
    position: tuple
    lighting: tuple
    activity: float
    energy: float
    pitch: float
    cue: str


class Cues:
    def __init__(self, vocals=None, music=None, native=None, evidence=None):
        self.vocals, self.music = vocals, music
        self.native = native or {}
        self.rate = self.native.get("rate") or getattr(vocals,"rate",48000)
        self.trace = self.native.get("trajectory",[])
        self.trace_samples = [v["sample"] for v in self.trace]
        self.onsets = [e["sample"] for e in self.native.get("events",[]) if e["role"]=="onset"]
        self.releases = [e["sample"] for e in self.native.get("events",[]) if e["role"]=="release"]
        self.stems = []
        self.step = (evidence or {}).get("stepUs",40000)
        if evidence:
            self.stems = [v for v in evidence["sources"].values() if v["role"] in ("drums","bass")]

    def at(self,time):
        vocals = self.vocals
        level = vocals.level_at(time) if vocals else 0.
        activity = vocals.singing_at(time) if vocals else False
        attack = 0.
        release = 0.
        continuity = 0.
        pitch = 0.
        fric = 0.
        tag = "activity"
        if vocals and hasattr(vocals,"timeline"):
            i = vocals._index(time)
            if 0 <= i < len(vocals.classes):
                tag = vocals.classes[i]
                ch = vocals.timeline["channels"]
                pitch = ch["f0"][i] or 0.
                continuity = vocals.continuity[i]
                attack = vocals.attack[i]
                release = vocals.release[i]
                fric = .8 if tag=="frication" else 0.
        if self.trace:
            sample = round(time*self.rate)
            i = max(0,bisect_right(self.trace_samples,sample)-1)
            row = self.trace[i]
            pitch = row.get("pitchHz") or pitch
            continuity = row.get("continuity",continuity)
            fric = row.get("frication",fric)
            # A bright instrumental frame is not vocal evidence. Only a
            # qualified lead lane can independently admit these observations.
            if self.native.get("lane") == "lead":
                activity |= bool(row.get("voiced") and row["relativeLevelDB"]>-46
                                 or fric>.73 and row["relativeLevelDB"]>-34)
                steady = row.get("pitchStrength",0)>.69 and row.get("upwardShape",0)<2.6 and row.get("downwardShape",0)<2.6
                if tag in ("unknown","activity","voiced") and steady and fric<.32:
                    tag = "low resonance" if 0<pitch<230 else "narrow tone" if pitch>870 else tag
            l = bisect_right(self.onsets,sample)-1
            r = bisect_right(self.releases,sample)-1
            if (l>=0 and 0<=sample-self.onsets[l]<.038*self.rate and row.get("renewal",0)>.27):
                attack = max(.65,attack)
            if r>=0 and 0<=sample-self.releases[r]<.038*self.rate:
                release = max(.55,release)
        elif vocals and activity and not hasattr(vocals,"timeline"):
            attack = clamp(9*(level-vocals.level_at(time-.055)))
        wave = self.music.waveform if self.music else []
        i = 0
        if self.music:
            import audio_visuals
            i = int((time-self.music.origin)*audio_visuals.WAVE_FPS)
        energy = clamp(wave[i]/100) if 0<=i<len(wave) else 0.
        impact = 0.
        if self.music and self.music.bands:
            j = int((time-self.music.origin)*audio_visuals.BAND_FPS)
            if 0<j<len(self.music.bands) and self.music.bands[j]:
                low = self.music.bands[j][:4]
                prior = self.music.bands[j-1][:4]
                impact = clamp(sum(max(0,a-b) for a,b in zip(low,prior))/120)
        for stem in self.stems:
            samples = stem["features"].get("intensity")
            if samples is not None and len(samples):        # stem features are arrays
                j = int((time*1e6-stem.get("offsetUs",0))/self.step)
                if 0<j<len(samples):
                    impact = max(impact,clamp((float(samples[j])-float(samples[j-1]))*2))
        return level,activity,attack,release,continuity,pitch,fric,tag,energy,impact


def _personalise(rest,target):
    # Closed and narrow shapes retain geometry from this face. A fully open
    # vowel can relax the corner lift while retaining its direction.
    trait = .20+.55*(1-clamp(target.aperture))
    return Mouth(rest.width*trait+target.width*(1-trait),target.aperture,
                 rest.curve*trait+target.curve*(1-trait),rest.skew*trait,
                 rest.jag*trait,rest.weight)


class Performance:
    def __init__(self, resting, words, duration, settings, cues, tempo=(100,0,1.),
                 projection=None, checkpoint=None, intent=None):
        self.resting = resting
        self.duration = max(0.,duration)
        self.settings = settings
        self.rate = cues.rate
        self.config = c = controls(settings)
        self.seed = int(number(settings.get("visorSeed"),1729,0,2**31-1))
        rng = random.Random(self.seed)
        phase, glance = rng.uniform(0,math.tau), rng.uniform(0,math.tau)
        blinks = face_expression.EyePerformance(duration,seed=self.seed,
            blink_every=number(settings.get("faceBlink"),5.,2.,14.))
        spans = articulation(words,projection)
        starts = [s[0] for s in spans]
        envelopes = [0.]*10
        rest = resting.mouth
        mouth = rest
        activity_age = 0.
        last_pulse = -10.
        last_restart = -10.
        pulse_train = 0.
        reference_pitch = 0.
        resonance = None
        self.poses = []
        if intent:
            from director_inputs import character_intent
        bpm,beat_phase,confidence = tempo
        bpm = number(bpm,100.,40.,240.)
        rhythmic = clamp((confidence-.55)/1.45)
        for i in range(math.ceil(duration*FPS)+1):
            if checkpoint and i % FPS == 0:
                checkpoint()
            time = round(i*self.rate/FPS)/self.rate
            level,active,on,off,cont,pitch,fric,tag,energy,impact = cues.at(time)
            j = bisect_right(starts,time)-1
            s = spans[j] if j>=0 and time<spans[j][1] else None
            if j>0 and (s is None or not s[3]):
                known = spans[j-1]
                if known[3] and known[0]<=time<known[1]:
                    s=known
            on = on if active or s else 0.
            if on>.52 and time-last_pulse>.078:
                pulse_train = min(3.,pulse_train+1) if time-last_pulse<.28 else 1.
                last_pulse = time
            elif time-last_pulse>.31:
                pulse_train = 0.
            # A renewed vowel can compact briefly without entering idle.
            # Require interruption evidence as well as an attack. Pitch and
            # raw amplitude alone cannot schedule this transition.
            if on >= .70 and cont < .44 and off > .45 and time-last_restart>.08:
                last_restart=time
            cue = "rest"
            target = rest
            if s:
                target = _personalise(rest,VISEMES[s[2]]) if s[2]!="rest" else rest
                cue = "locked" if s[3] else "pronunciation"
                if not s[3] and s[2] in VOWELS and 0<=time-last_restart<.11:
                    aperture = target.aperture*(.76+.24*smooth((time-last_restart)/.11))
                    target = Mouth(target.width,aperture,target.curve,target.skew,target.jag,target.weight)
                    cue = "observed restart"
            elif active and settings.get("faceVocals",True):
                tag = tag if tag in c["interpretations"] else ""
                if not resonance or on>.68:
                    resonance = tag if tag in ("low resonance","narrow tone") else "continuous"
                if tag != "frication":
                    tag = resonance
                if tag=="low resonance":
                    shape = Mouth(.76,.035,.40)
                elif tag=="narrow tone":
                    shape = Mouth(.36,.34,.15)
                elif tag=="frication" or fric>.60 and "frication" in c["interpretations"]:
                    shape,tag = VISEMES["ff"],"frication"
                elif pulse_train>=2 and "pulses" in c["interpretations"]:
                    shape,tag = Mouth(.73,.19+.25*math.exp(-(time-last_pulse)/.065),.53),"pulses"
                elif pitch>0 or cont>.54:
                    shape,tag = Mouth(.77,.42,.31),"continuous resonance"
                else:
                    shape,tag = Mouth(.73,.16,.34),"activity"
                cue = tag
                target = _personalise(rest,shape)
            if target is rest:
                resonance = None
            if pitch>0:
                reference_pitch = reference_pitch or pitch
                reference_pitch += (pitch-reference_pitch)*.015
            bend = clamp(math.log2(pitch/reference_pitch)*2.1,-1,1) if pitch>0 and reference_pitch else 0.
            if target is not rest and (not s or (not s[3] and s[2] in VOWELS)):
                expressive = bend*.028*c["expression"] if "register" in c["interpretations"] else 0.
                target = Mouth(target.width,clamp(target.aperture+expressive),target.curve,
                               target.skew,target.jag,target.weight)
            if target is rest and max(abs(a-b) for a,b in zip(mouth.values(),rest.values()))<.002:
                mouth = rest
            else:
                tau = (.072 if target is rest else .044-.019*c["articulation"])
                if target is rest and off>.4:
                    tau *= .78
                mouth = mouth.blended(target,1-math.exp(-1/(FPS*tau)))
            activity_age = activity_age+1/FPS if target is not rest else 0.
            vocal = float(active or s is not None)
            sustained = smooth((activity_age-.45)/1.25) * (.55+.45*math.sin(time*.66+phase)**2)
            move = (.08+.92*smooth(energy))*c["head"]*number(settings.get("faceMotion"),1.,0.,2.)
            reduced = c["reduceMotion"]
            move *= .25 if reduced else 1.
            scene = character_intent(intent,time) if intent else None
            if scene:
                move *= scene["movement"]
            beat = math.tau*(time-beat_phase)*bpm/60
            slow = time*.63+phase
            retrigger = on if "retrigger" in c["interpretations"] else 0.
            musical = clamp(.72*energy+.18*impact+.10*rhythmic)
            aims = [
                vocal, musical, bend, .50*energy+.30*level*vocal+.20*retrigger,
                clamp(.26*c["eyes"]+.23*c["eyes"]*sustained-.17*energy*c["eyes"],-.28,.65),
                move*(.72*math.sin(slow)+.20*math.sin(time*.32+glance)),
                move*(.42*math.cos(slow*.76)+.14*bend),
                move*math.sin(slow*.91+glance),
                move, .14*retrigger+.36*impact
            ]
            taus = [.095,.40,.115,.22 if c["reduceFlashing"] else .13,.34,.29,.26,.38,.55,.18]
            for k,(v,tau) in enumerate(zip(aims,taus)):
                envelopes[k] = filter_step(envelopes[k],v,tau)
            vocal_sm,energy_sm,pitch_sm,light,eye,yaw,pitch_lean,roll,travel,accent = envelopes
            blink = blinks.openness_at(time)
            squint = eye*c["expression"]*(.45+.55*vocal_sm) + .13*sustained*c["eyes"]*c["expression"]
            asym = .065*math.sin(slow*.48)*c["eyes"]*c["expression"]
            eyes = (clamp((1-squint+asym)*blink,0,1.14),
                    clamp((1-squint-asym)*blink,0,1.14))
            nod = math.cos(beat)**3 * rhythmic * c["rhythm"] * energy_sm
            glancing = c["eyes"]*c["expression"]*(.25 if reduced else 1.)
            gaze = (2.9*glancing*(.69*math.sin(slow*.58+glance)-.30*yaw),
                    1.9*glancing*(.60*math.cos(slow*.67)+.25*pitch_sm))
            if scene:
                gaze = (gaze[0]+scene["gaze"]*glancing,gaze[1])
            angles = (clamp(23*yaw,-28,28),clamp(16*pitch_lean+2.6*nod*travel,-19,19),clamp(5*roll,-7,7))
            pulses = .009*math.exp(-(time-last_pulse)/.1) if cue=="pulses" else 0.
            position = (.034*travel*math.sin(slow),.019*travel*math.sin(2*slow)+.012*nod*travel+pulses*travel)
            low,high = c["brightnessMin"],c["brightnessMax"]
            amount = c["glow"]*(.48 if c["reduceFlashing"] else .87)*(scene["light"] if scene else 1.)
            lips = clamp(low+(high-low)*(.26+amount*(light+accent*.36)),low,high)
            lids = clamp(low+(high-low)*(.45+amount*(energy_sm*.36+accent*.15)),low,high)
            hue = pitch_sm*.13*c["glow"] if c["hue"] else 0.
            self.poses.append(Pose(mouth,eyes,gaze,angles,position,(lips,lids,hue),vocal_sm,energy_sm,pitch,cue))

    @property
    def count(self):
        return len(self.poses)

    def pose_at(self,time):
        return self.poses[min(len(self.poses)-1,max(0,round(time*FPS)))]

    def summary(self):
        return f"Visor 2.0 · {len(self.poses)} clocked poses"
