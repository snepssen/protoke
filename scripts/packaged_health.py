"""Prove that the packaged app's analysis stages run, on fresh audio, with its own runtime.

Compiling, an unchanged helper checksum and passing render tests did not show
that the music model had stopped running, so this drives the backend inside the
app and reads the stage records it publishes. Every case has a private cache and
a private copy of the song; no saved analysis can stand in for a stage. The
installed models are read in place. Some cases take a part away on purpose.

    python scripts/packaged_health.py Protoke.app SONG [VOCAL_STEM] --output REPORT.json
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).parents[1]))
import acoustic_performance  # noqa: E402
import ipa_model  # noqa: E402
import lyric_sync  # noqa: E402
import lyrics_align  # noqa: E402
import track_assets  # noqa: E402

HOME = Path.home()
PILOT = HOME / "Library/Caches/protoke/acoustic-pilot-e24"
RAN, REUSED = "succeeded", "reused"
ROOT = Path(__file__).resolve().parents[1]
#: Nothing the app does may start Python.
NO_PYTHON = '(version 1)(allow default)(deny process-exec (regex #"/[Pp]ython[0-9.]*$"))'


class Service:
    """This checkout's Python service with the packaged app's tools: what the native studio is compared with."""

    def __init__(self, app, folder, **changes):
        self.folder = folder
        tools = app / "Contents/MacOS"
        environment = {k: v for k, v in os.environ.items() if not k.startswith("PROTOKE_")}
        hub = os.environ.get("HF_HUB_CACHE") or Path(os.environ.get("HF_HOME") or HOME / ".cache/huggingface") / "hub"
        environment.update(
            HOME=str(folder), HF_HUB_CACHE=str(hub), HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1",
            PYTHONDONTWRITEBYTECODE="1", PROTOKE_E24_MODELS=str(PILOT.parent), PROTOKE_E23_CLI=str(tools / "protokepilot"),
            PROTOKE_PHONETIC_CLI=str(tools / "protokealign"), PROTOKE_RENDER_CLI=str(tools / "protokerender"),
            PROTOKE_DIRECTOR_CLI=str(tools / "protoke"))
        environment.update(PROTOKE_MUSIC_MODEL_DIR=str(acoustic_performance.managed_root()),
                           PROTOKE_IPA_MODEL_DIR=str(ipa_model.managed_root()))
        environment.update({k: str(v) for k, v in changes.items()})
        self.environment = environment
        self.start(app, folder)

    def start(self, app, folder):
        ready = folder / "ready"
        self.log = (folder / "service.log").open("wb")
        self.process = subprocess.Popen(
            [sys.executable, "-B", str(ROOT / "app.py"), "--native-service", str(ready)],
            env=self.environment, stdin=subprocess.PIPE, stdout=self.log, stderr=self.log)
        limit = time.monotonic() + 30
        while not ready.is_file():
            if self.process.poll() is not None or time.monotonic() > limit:
                raise RuntimeError("The Python service did not start.")
            time.sleep(.05)
        value = json.loads(ready.read_text())
        self.url, self.token = value["url"], value["token"]

    def call(self, path, body=None):
        request = Request(f"{self.url}/api/{path}", None if body is None else json.dumps(body).encode(),
                          {"Content-Type": "application/json", "X-Protoke-Token": self.token})
        with urlopen(request, timeout=60) as reply:
            return json.load(reply)

    def prepare(self, item, **settings):
        started = time.perf_counter()
        job = self.call("studio/prepare", dict(tracks=[item], interruptible=True, recognise=True, director=False,
                                               waveform="off", format="landscape", separateVocals=False, **settings))["jobId"]
        while (state := self.call(f"status/{job}"))["status"] == "running":
            time.sleep(.1)
        if state["status"] != "review":
            raise RuntimeError(f"Preparation ended as {state['status']}: {state.get('errors')}")
        self.job = job
        track = self.call(f"studio/{job}/0/track")
        return track, {row["stage"]: row for row in track["summary"]["stages"]}, round(time.perf_counter() - started, 1)

    def close(self):
        self.process.stdin.close()
        try:
            self.process.wait(15)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            self.process.wait(10)
        self.log.close()


class Studio(Service):
    """The packaged app's own studio, forbidden to run Python."""

    def start(self, app, folder):
        self.log = (folder / "studio.log").open("wb")
        self.process = subprocess.Popen(["sandbox-exec", "-p", NO_PYTHON, str(app / "Contents/MacOS/protoke"), "studio", "--serve"],
                                        env=self.environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.log)

    def call(self, path, body=None):
        self.process.stdin.write(json.dumps({"path": f"api/{path}", **({} if body is None else {"body": body})}).encode() + b"\n")
        self.process.stdin.flush()
        row = json.loads(self.process.stdout.readline())
        if row["code"]:
            raise RuntimeError(f"{path}: {row['answer']}")
        return row["answer"]


def copy_song(folder, audio, stem, words=None):
    folder.mkdir(exist_ok=True)
    item = {"audio": str(shutil.copy2(audio, folder / f"Song{audio.suffix}"))}
    if stem:
        item["vocals"] = str(shutil.copy2(stem, folder / f"Song (Vocals){stem.suffix}"))
    if words:
        (folder / "Song.words.json").write_text(json.dumps(words))
    return item


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("app", type=Path)
    parser.add_argument("audio", type=Path)
    parser.add_argument("stem", type=Path, nargs="?")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--track", type=Path, help="save the fresh song as the app receives it, for the Swift decoding test")
    parser.add_argument("--work", type=Path, help="folder for the private caches")
    options = parser.parse_args()
    app = options.app.resolve()
    report, failures = {}, []

    def expect(case, stages, seconds, **wanted):
        got = {name: row["status"] for name, row in stages.items()}
        wrong = {name: (got.get(name), value) for name, value in wanted.items() if got.get(name) != value}
        report[case] = dict(seconds=seconds, stages=list(stages.values()), passed=not wrong)
        if wrong:
            failures.append(f"{case}: {wrong}")
        print(("ok   " if not wrong else "FAIL ") + f"{case} ({seconds} s) {got}", flush=True)

    with tempfile.TemporaryDirectory(dir=options.work, prefix="health-") as work:
        work = Path(work)

        def case(name, **changes):
            folder = work / name
            folder.mkdir()
            return folder, Studio(changes.pop("app", app), folder, **changes)

        mlx = (app / "Contents/MacOS/protokehear").is_file()

        def heard(name, stages, engine="mlx-parakeet" if mlx else "onnx-parakeet"):
            """The recogniser that was expected to found the words."""
            row = stages["recognition"]
            runtime = "native mlx-swift" if engine == "mlx-parakeet" else "native "
            if row.get("engine") != engine or not str(row.get("runtime")).startswith(runtime):
                failures.append(f"{name}: recognised by {row.get('engine')} on {row.get('runtime')}")

        def stand_in(name, *left_out):
            """The app without some of its parts: it uses the tools beside its own, whatever the environment says."""
            copy = work / "apps" / name
            shutil.copytree(app / "Contents", copy / "Contents", symlinks=True, ignore=lambda folder, names: [n for n in names if n in left_out])
            return copy

        def recognised(name, **changes):
            folder, service = case(name.replace(" ", "-"), **changes)
            try:
                _, stages, seconds = service.prepare(copy_song(folder / "song", options.audio, options.stem), reuseJson=True, experimentalAcousticPilot=False)
                expect(name, stages, seconds, recognition=RAN, music=RAN, pilot="disabled")
                return stages
            finally:
                service.close()

        folder, service = case("fresh")
        try:
            report["capabilities"] = capabilities = service.call("analysis-capabilities")
            item = copy_song(folder / "song", options.audio, options.stem)
            track, stages, seconds = service.prepare(item, reuseJson=True, experimentalAcousticPilot=True)
            expect("fresh audio", stages, seconds, recognition=RAN, music=RAN, phonemes=RAN, pilot=RAN)
            heard("fresh audio", stages)
            if capabilities["onnxRuntime"] != capabilities["qualifiedRuntime"] or stages["music"].get("runtime") != capabilities["qualifiedRuntime"]:
                failures.append(f"runtime: {capabilities}")
            if options.track:
                options.track.write_text(json.dumps(track))
            # A stage that ran but whose result never reaches the screen is lost all the same.
            shown = service.call("studio/pilot-presentation", dict(jobId=service.job, track=0, mode="sound"))["words"]
            divided = sum(len(word.get("karaokeUnits") or []) > 1 for word in shown)
            found = stages["pilot"].get("wordsWithSounds", 0)
            report["pilot words"] = dict(found=found, shown=divided)
            print(f"     pilot sounds found in {found} words, shown in {divided}", flush=True)
            if not found or divided < .75 * found:
                failures.append(f"pilot: sounds in {found} words, shown in {divided}")
            _, stages, seconds = service.prepare(item, reuseJson=True, experimentalAcousticPilot=False)
            expect("same song again, pilot off", stages, seconds, recognition=REUSED, music=REUSED, phonemes=REUSED, pilot="disabled")
        finally:
            service.close()
        words = [{key: word[key] for key in ("text", "start", "end")} for word in track["words"] if word["end"] > word["start"]]
        empty, broken = work / "empty", work / "broken"
        for path in (empty, broken):
            path.mkdir()
        garbage = broken / "libonnxruntime.dylib"
        garbage.write_bytes(b"not a library")
        changed = broken / "acoustic-pilot-e24"
        shutil.copytree(PILOT, changed)
        seal = json.loads((changed / "qualification.json").read_text())
        (changed / "qualification.json").write_text(json.dumps(dict(seal, freshAudioParity=False)))

        def reduced(name, wanted, changes):
            folder, service = case(name.replace(" ", "-"), **changes)
            try:
                _, stages, seconds = service.prepare(copy_song(folder / "song", options.audio, options.stem, words), reuseJson=True,
                                                     experimentalAcousticPilot=True)
                expect(name, stages, seconds, recognition=REUSED, **wanted)
            finally:
                service.close()

        def corrected():
            """Hand timing stays exactly as set, and the face and director still get vocal evidence."""
            folder, service = case("hand-corrected")
            try:
                item = copy_song(folder / "song", options.audio, options.stem, words)
                lyrics = folder / "song/Song.txt"
                lyrics.write_text(" ".join(word["text"] for word in words))
                lines = track_assets.clean_reference_lines(lyrics.read_text().splitlines())
                reference = [line["words"] for line in lyrics_align.corrected_json(words, lines)[0]["lines"]]
                saved = folder / "song/Song.sync.json"
                draft = lyric_sync.Draft(str(saved), reference, max(word["end"] for word in words) + 1)
                index = next(i for i, word in enumerate(draft.resolved()[0]) if word["end"] - word["start"] > .2)
                word = draft.resolved()[0][index]
                edges = [round(word["start"] + .03, 3), round(word["end"] - .03, 3)]
                saved.write_text(json.dumps({"source": draft.source, "edits": {str(index): edges}}))
                track, stages, seconds = service.prepare(dict(item, lyrics=str(lyrics)), reuseJson=True, experimentalAcousticPilot=False)
                expect("hand-corrected timing", stages, seconds, recognition=REUSED, music=RAN, pilot="disabled")
                log = "\n".join(service.call(f"status/{service.job}")["log"])
                if not any([word["start"], word["end"]] == edges for word in track["words"]):
                    failures.append("hand-corrected timing: the corrected word moved")
                if "Linked acoustic events" not in log or "Vocal events were still measured" not in stages["music"]["detail"]:
                    failures.append("hand-corrected timing: no vocal evidence reached the performers")
            finally:
                service.close()

        # One speech model at a time: each takes about 3 GB.
        if mlx:
            other = stand_in("failing", "protokehear")
            failing = other / "Contents/MacOS/protokehear"
            failing.write_text("""#!/bin/sh\nif [ "$1" = runtime ]; then echo '{"found": true, "version": "mlx-swift"}'; exit 0; fi\nexit 9\n""")
            failing.chmod(0o755)
            heard("MLX fails", recognised("MLX fails", app=other), "onnx-parakeet")

        cases = [
            ("no models", dict(music="model-absent", phonemes="model-absent", pilot="model-absent"),
             dict(HF_HUB_CACHE=empty, PROTOKE_MUSIC_MODEL_DIR=empty, PROTOKE_IPA_MODEL_DIR=empty, PROTOKE_E24_MODELS=empty)),
            ("no runtime", dict(music="runtime-absent", phonemes="runtime-absent"),
             dict(app=stand_in("no-runtime", "Frameworks"))),
            ("broken runtime", dict(music="runtime-incompatible", phonemes="runtime-incompatible"),
             dict(PROTOKE_ONNX_LIBRARY=garbage)),
            ("broken qualification", dict(pilot="qualification-mismatch"),
             dict(HF_HUB_CACHE=empty, PROTOKE_MUSIC_MODEL_DIR=empty, PROTOKE_IPA_MODEL_DIR=empty, PROTOKE_E24_MODELS=broken)),
        ]
        with ThreadPoolExecutor(2) as pool:
            running = [pool.submit(reduced, *row) for row in cases]
            running.append(pool.submit(corrected))
            for future in running:
                future.result()
    if options.output:
        options.output.write_text(json.dumps(dict(schema="protoke.packaged-health/1", passed=not failures, cases=report), indent=1))
    if failures:
        raise SystemExit("\n".join(failures))
    print("Every configured stage ran on fresh audio, and every missing part was reported.")


if __name__ == "__main__":
    main()
