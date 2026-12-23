"""Private playback and export probes against real packaged services, using scratch copies."""

from pathlib import Path
import os, json, time, subprocess, sys, shutil
import face_presets
from ci_check import api, offline_environment, process, ready_file

U = Path(os.environ["E11_DIR"])
R = Path(os.environ["PROTOKE_RESEARCH_ROOT"])
root = Path(__file__).resolve().parents[2]


def profile():
    name, dials = next(
        (k, v) for k, v in face_presets.load().items() if k.casefold() == "for posting"
    )
    assert dials["mouth"]["skew"] > 0
    return name, dials


def save(path, data):
    path.write_text(json.dumps(data, indent=1))


def session(tag, exe, mode):
    out = U / tag
    out.mkdir(exist_ok=True)
    source = R / "renders/protoke2-fidelity/verification/final-production/project"
    folder = U / "studio-input"
    folder.mkdir(exist_ok=True)
    for f in source.iterdir():
        if f.suffix in (".md", ".wav", ".png") and not (folder / f.name).exists():
            shutil.copy2(f, folder)
    audio = folder / "Maybe One More.wav"
    env = offline_environment(out)
    pointer = out / "pointer"
    pointer.unlink(missing_ok=True)
    env.update(
        PROTOKE_CI_READY_POINTER=str(pointer),
        HF_HUB_CACHE=str(Path.home() / ".cache/huggingface/hub"),
    )
    env.pop("PROTOKE_BACKEND", None)
    stats = {}
    name, dials = profile()
    with process([exe], env, cwd=out) as proc:
        ready = ready_file(proc, out, pointer)

        def call(route, data=None):
            return api(ready, "api/" + route, data)

        existing = call("face/presets", {})["presets"]
        assert next(row for row in existing if row["name"] == name)["dials"] == dials
        print(tag, "profile verified", flush=True)
        if mode == "profile":
            return
        options = dict(
            reuseJson=mode == "prepare",
            face=True,
            faceStyle="matrix",
            faceColumns=54,
            faceDials=dials,
            faceMotion=dials["motion"],
            faceGlow=True,
            faceVocals=True,
            faceSound=True,
            facePlacement="upper",
            faceScale=0.43,
            faceColor="#39DAE5",
            director=True,
            directorSeed=11,
            directorIntensity="high",
            directorCreativity="high",
            directorAesthetic="lovely",
            renderer="native",
            separateVocals=False,
            waveform="off",
        )
        request = dict(
            options,
            tracks=[
                dict(
                    face=True,
                    audio=str(audio),
                    lyrics=str(audio.with_suffix(".md")),
                    cover=str(audio.with_suffix(".png")),
                )
            ],
        )

        def wait(job):
            end = time.monotonic() + 500
            while time.monotonic() < end:
                status = call("status/" + job)
                if status["status"] != "running":
                    return status
                time.sleep(0.25)
            raise TimeoutError(job)

        start = time.monotonic()
        job = call("studio/prepare", request)["jobId"]
        report = wait(job)
        stats["prepare"] = time.monotonic() - start
        save(out / "prepare.json", report)
        assert report["status"] == "review", report["log"][-8:]
        command = dict(jobId=job, track=0)
        track = call(f"studio/{job}/0/track")
        save(out / "track.json", track)
        print(stats, len(track["words"]), flush=True)
        start = time.monotonic()
        preview = call("studio/gpu-preview", dict(command, position=62, **options))
        stats["preview"] = time.monotonic() - start
        assert "composition" in preview, preview.get("fallback")
        for i, layer in enumerate(preview["composition"]["layers"]):
            if layer.get("asset") and Path(layer["asset"]).suffix == ".ass":
                dest = out / (str(i) + "-" + layer["kind"] + ".ass")
                shutil.copyfile(layer["asset"], dest)
                layer["asset"] = str(dest)
        save(out / "recipe.json", preview["composition"])
        assert any(l["kind"] == "visor" for l in preview["composition"]["layers"])
        if mode == "verify":
            cache = R / "cache/recognition/performance"

            def snapshot():
                return {f.name: f.stat().st_mtime_ns for f in cache.glob("*.json")}

            frozen = snapshot()
            call("studio/director", dict(command, directorSeed=12))
            changed = call(
                "studio/gpu-preview",
                dict(command, position=33),
            )
            assert changed["composition"]["seed"] == 12
            call("studio/director", dict(command, directorSeed=11))
            assert (
                track["evidence"] and track["evidence"] == call(f"studio/{job}/0/track")["evidence"]
            )
            assert snapshot() == frozen
            stats["changedSeedAndRestoredWithoutCacheWrites"] = True
            call("studio/render", dict(command, protectOutputs=True, **options))
            time.sleep(1.0)
            call("studio/cancel", command)
            assert wait(job)["status"] == "cancelled"
            print("Cancelled export", flush=True)
        if mode != "prepare":
            before = set(folder.glob("*.mp4"))
            start = time.monotonic()
            call("studio/render", dict(command, protectOutputs=True, **options))
            status = wait(job)
            save(out / "export.json", status)
            stats["export"] = time.monotonic() - start
            assert status["status"] == "done", status["log"][-8:]
            (video,) = set(folder.glob("*.mp4")) - before
            shutil.move(video, out / "full.mp4")
            save(
                out / "streams.json",
                json.loads(
                    subprocess.check_output(
                        ["ffprobe", "-v", "error", "-show_streams", "-of", "json", out / "full.mp4"]
                    )
                ),
            )
        save(out / "summary.json", stats)
        print(stats, flush=True)


if __name__ == "__main__":
    session(*sys.argv[1:])
