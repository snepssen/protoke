#!/usr/bin/env python3
"""Move a project between checkouts or systems, then prepare and render it."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

import ci_check

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "tests")]
import lyrics_align
import lyric_sync
import platform_support
import stem_evidence
from test_visual_automation import fixture


def author(directory):
    directory.mkdir(parents=True, exist_ok=True)
    master = fixture(directory)
    words = [{"text": "écho", "start": .51, "end": .8}, {"text": "żółć", "start": 2.5, "end": 2.91},
             {"text": "ősz", "start": 3.75, "end": 4.3}]
    lines = ["écho żółć ősz"]
    master.with_suffix(".md").write_text("Fixture\n\n" + lines[0] + "\n", encoding="utf-8")
    ci_check.png(master.with_suffix(".png"))
    lyric_sync.write_json(master.with_suffix(".words.json"), words)
    aligned, _ = lyrics_align.corrected_json(words, [lines[0]])
    draft = lyric_sync.Draft(master.with_suffix(".sync.json"), [line["words"] for line in aligned["lines"]], 5)
    draft.save(0, (.54, .79), revisit=True)
    draft.save(1, None, revisit=True)
    lyric_sync.write_json(master.with_suffix(".visual.json"),
        {"version":1,"masterSHA256":stem_evidence.identity(master),
         "settings":{"automationPreset":"electronic","stemMode":"supplied","acousticQuality":"standard",
                     "automationIntensity":.66,"automationRoutes":[
                         {"source":"drums","feature":"event:transient","layer":"image","parameter":"scale","amount":.09,"offset":-.12},
                         {"source":"bass","feature":"energy","layer":"image","parameter":"distortion","amount":1.3},
                         {"source":"voice","feature":"activity","layer":"visor","parameter":"glow","amount":.6}]}})
    return master


def check(args, folder):
    source = folder / "Moved project — ő ż"
    shutil.copytree(args.project, source)
    master = source / "Fixture.wav"
    env = ci_check.offline_environment(folder)
    env.update(PROTOKE_PORTABLE_RENDER=str(args.cli), PROTOKE_GPU_SOFTWARE="1")
    env.pop("PROTOKE_RENDER_CLI", None)
    ready = folder / "ready.json"
    app_path = args.backend / "app.py"
    with ci_check.process([sys.executable, "-B", app_path, "--native-service", ready], env) as proc:
        ci_check.ready_file(proc, folder)
        backend = ci_check.api(ready, "api/render-capabilities")
        assert backend["ready"] and backend["backend"] == "webgpu", backend
        settings = {"tracks":[{"audio":str(master), "face": True}], "waveform":"off", "visualMode":"still",
                    "format":"landscape", "separateVocals":False, "engine":"auto", "reuseJson":True}
        batch = ci_check.api(ready, "api/studio/prepare", settings)["jobId"]
        ci_check.result(ready, batch, {"review"})
        command = {"jobId":batch,"track":0,"position":1.5}
        track = ci_check.api(ready, f"api/studio/{batch}/0/track")
        state = ci_check.api(ready, "api/studio/automation-state", command)
        assert state["automationIntensity"] == .66 and state["stemMode"] == "supplied", state
        assert state["automationRoutes"][0]["offset"] == -.12, state
        sources = {item["id"]:item for item in track["summary"]["acousticSources"]}
        assert set(sources) == {"master","bass","drums","voice"}, sources
        assert sources["voice"]["origin"] == "classified", sources
        words = track["words"]
        assert any(w["text"] == "écho" and abs(w["start"]-.54) < .001 for w in words), words
        assert any(w["text"] == "żółć" and not w.get("timing_reliable", True) for w in words), words
        recipe = ci_check.api(ready, "api/studio/gpu-preview", command)["composition"]
        assert {item["stemID"] for item in recipe["signals"]} == {"bass","drums","voice"}, recipe
        live = ci_check.api(ready, "api/studio/portable-preview", command)
        assert Path(live["recipe"]).is_file() and live["intensity"] == .66, live
        cinema = ci_check.api(ready, "api/studio/automation-switch", {**command, "preset": "cinematic"})
        assert cinema["settings"]["automationPreset"] == "cinematic"
        assert cinema["settings"]["automationRoutes"] is None
        cinema_recipe = ci_check.api(ready, "api/studio/gpu-preview", command)["composition"]
        assert cinema_recipe["layers"][0]["ambient"]
        ci_check.api(ready, "api/studio/automation-switch", {**command, "preset": "electronic"})
        ci_check.api(ready, "api/studio/automation", {**command, "automationRoutes": state["automationRoutes"]})
        saved = args.out / "Portable fixture – ż"
        ci_check.api(ready, "api/studio/project-save", {**command, "destination": str(saved), "includeEvidence": True})
        portable = json.loads((saved / "Protoke.project.json").read_bytes())
        assert portable["mode"] == "portable" and not any(row["external"] for row in portable["assets"].values())
        moved = folder / "Imported – ę"
        shutil.copytree(saved, moved)
        ref = ci_check.api(ready, "api/expand", {"kind": "audioFolder", "path": str(moved)})["paths"]
        assert len(ref) == 1
        reopened = ci_check.api(ready, "api/studio/prepare", {"tracks": [{"audio": ref[0]}]})["jobId"]
        ci_check.result(ready, reopened, {"review"})
        restored = ci_check.api(ready, f"api/studio/{reopened}/0/track")
        assert restored["words"] == words, restored["words"]
        reopened_state = ci_check.api(ready, "api/studio/automation-state", {"jobId": reopened, "track": 0})
        assert reopened_state["automationIntensity"] == .66, reopened_state
        ci_check.api(ready, "api/studio/clip", command)
        visible = Path(next(folder.rglob("preview.mp4")))
        shutil.copy2(visible, args.out / "portable-preview.mp4")
        ci_check.api(ready, "api/studio/render", {"jobId":batch,"renderer":"native","protectOutputs":True})
        status = ci_check.result(ready, batch, {"done"})
        assert any("Rendering with WebGPU" in line for line in status["log"]), status
        clip = args.out / "portable-export.mp4"
        shutil.copy2(status["results"][0], clip)
        ffmpeg = platform_support.find_ffmpeg()
        ffprobe = platform_support.find_ffprobe(ffmpeg)
        probe = json.loads(subprocess.check_output([ffprobe,"-v","error","-show_streams","-of","json",clip]))
        media = {track["codec_type"]:track for track in probe["streams"]}
        assert int(media["video"]["nb_frames"]) == 300, media["video"]
        assert abs(float(media["audio"]["duration"])-float(media["video"]["duration"])) <= .017, media
        # The portable effects path never drops a legacy warp to preserve eligibility.
        legacy = ci_check.api(ready, "api/studio/prepare", {**settings,"visualOverride":True,
                                                          "automationPreset":"off","visualMode":"party"})["jobId"]
        ci_check.result(ready, legacy, {"review"})
        unsupported = ci_check.api(ready, "api/studio/gpu-preview", {**command,"jobId":legacy})
        assert "Compatibility" in unsupported["fallback"], unsupported
        cancellation = None
        if args.cancel:
            retry_folder = folder / "Restart"
            retry_folder.mkdir()
            retry = ci_check.api(ready, "api/studio/prepare", {**settings, "outputDir":str(retry_folder)})["jobId"]
            ci_check.result(ready, retry, {"review"})
            ci_check.api(ready, "api/studio/render", {"jobId":retry,"renderer":"native","protectOutputs":True})
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                running = ci_check.api(ready, f"api/status/{retry}")
                if running["status"] == "running" and running["stage"] == "rendering":
                    break
                time.sleep(.025)
            else:
                raise RuntimeError("The export completed before the cancellation check.")
            then = time.monotonic()
            ci_check.api(ready, "api/studio/cancel", {"jobId":retry})
            ci_check.result(ready, retry, {"cancelled"})
            cancellation = time.monotonic() - then
            assert not list(retry_folder.glob("*.mp4")) and not list(retry_folder.glob(".protoke-gpu-*"))
            ci_check.api(ready, "api/studio/render", {"jobId":retry,"renderer":"native","protectOutputs":True})
            ci_check.result(ready, retry, {"done"})
        diagnostics = ci_check.api(ready, "api/diagnostics")
        assert diagnostics["report"]["version"] == 1 and str(folder) not in diagnostics["reportJSON"]
        bundle = args.out / "support.zip"
        ci_check.api(ready, "api/diagnostics/save", {"snapshot": diagnostics["snapshot"], "path": str(bundle)})
        from zipfile import ZipFile
        with ZipFile(bundle) as archive:
            assert archive.read("diagnostic.json").decode() == diagnostics["reportJSON"]
        accepted = ci_check.api(ready, "api/diagnostics/fixture", {})["report"]["fixture"]
        assert set(accepted.values()) == {"passed"}, accepted
        report = {"backend":backend,"audioSeconds":float(media["audio"]["duration"]),
                  "videoSeconds":float(media["video"]["duration"]),"frames":300,"renderLog":status["log"],
                  "restoredRoute":state["automationRoutes"][0],"restoredIntensity":state["automationIntensity"],
                  "manifestRoundTrip":True,"diagnosticFixture":accepted,
                  "cancelAndCleanupSeconds":cancellation,
                  "sources":list(sources.values()),"legacyFallback":unsupported["fallback"]}
        (args.out / "portable-studio.json").write_text(json.dumps(report,indent=2))
        print("Moved project restored manual and untimed words, offset stems, intensity and routes. GPU preview, export and compatibility selection passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--author", type=Path)
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--project", type=Path)
    parser.add_argument("--backend", type=Path, default=ROOT)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--cancel", action="store_true")
    args = parser.parse_args()
    if args.author:
        author(args.author.resolve())
        return
    if not (args.cli and args.project and args.out):
        parser.error("Provide --cli, --project and --out to validate a moved folder.")
    args.cli = args.cli.resolve()
    args.out = args.out.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="protoke-moved-") as path:
        check(args, Path(path).resolve())


if __name__ == "__main__":
    main()
