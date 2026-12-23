"""Install a local qualification only for profiles with exact discrete parity."""
from pathlib import Path
import shutil
import sys

from parity24 import BIN, E23, OUT, digest, read, save


def exact_counts(row):
    return row["native"]==row["reference"]==row["same"]


def exact_fresh(row):
    return (all(exact_counts(row[k]) for k in ("inventory","baseline","temporal","accepted","display"))
            and all(row["independent"].values()) and row["inventory"]["selectedDifferences"]==0
            and all(row["inventory"][k] < 2e-5 for k in ("scoreMax","familyMax","temporalMax")))


def qualify(root,helper):
    archived=read(OUT/"archive-parity.json")
    fresh=read(OUT/"fresh-parity.json")
    identities=dict(helper=digest(helper),ownership=digest(OUT/"ownership.json"),
                    spectral=digest(E23/"private-weights.json"),espeak=digest(Path(shutil.which("espeak-ng"))))
    assert archived["build"]=={k:identities[k] for k in ("helper","ownership")}
    assert fresh["build"]==identities
    assert list(archived["cases"])==[f"{i:02}" for i in range(1,9)]
    assert sum(q["baseline"]["rows"] for q in archived["cases"].values())==1616
    for case in archived["cases"].values():
        assert case["ownershipMatches"]==case["baseline"]["rows"]
        assert all(exact_counts(case[k]) for k in ("baseline","strict","display"))
    passes={}
    for result in fresh["cases"].values():
        p=result["profile"]
        key=(p["rate"],p["inputRate"],p["lane"])
        passes.setdefault(key,[]).append(exact_fresh(result["audioToDisplay"]) and
                                        exact_fresh(result["sameNativeFeatures"]) and exact_fresh(result["samePythonFeatures"]))
    profiles=[dict(rate=r,inputRate=i,lane=lane) for (r,i,lane),values in passes.items() if all(values)]
    assert profiles and any(p["lane"]=="lead" for p in profiles)
    assert sum(q["audioToDisplay"]["display"]["same"] for q in fresh["cases"].values())>0
    destination=root/"acoustic-pilot-e24"
    destination.mkdir(parents=True,exist_ok=True)
    for source,name in [(OUT/"ownership.json","ownership.json"),(E23/"private-weights.json","e9-e10.json")]:
        temp=destination/(name+".tmp")
        shutil.copyfile(source,temp)
        temp.replace(destination/name)
    seal=dict(schema="protoke.e24.qualification/1",projection="protoke.e24.native-projection/1",
              policy="E22-strict-additive",identities=identities,archiveParity=True,freshAudioParity=True,
              profiles=profiles,reportIdentities={name:digest(OUT/name)
                  for name in ("fresh-parity.json","archive-parity.json")})
    temp=destination/"qualification.tmp"
    save(temp,seal)
    temp.replace(destination/"qualification.json")
    print(destination,profiles)


if __name__=="__main__":
    qualify(Path(sys.argv[1]),Path(sys.argv[2]) if len(sys.argv)>2 else BIN)
