#!/usr/bin/env python3
"""Capture unchanged alignment inputs for projects with or without verified Sync edits."""
import argparse
from contextlib import redirect_stdout
import json
import os
from pathlib import Path
import sys
import tempfile

from benchmark_protoke_projects import (
    app, baseline_ranges, compare_audio, dump, load_ipa_model, lyrics_align,
    lyrics_engine, lyric_sync, prepare_lyrics, track_assets, transcribe, words,
)


def capture(args, session, labels, mix):
    lyrics = track_assets.parse_track_lyrics(mix.with_suffix(".md"))
    lines = track_assets.clean_reference_lines(lyrics["lines"])
    archived = lyrics_engine.load_words(mix.with_suffix(".words.json"))
    corrected, _ = lyrics_align.corrected_json(archived, lines)
    legacy = words(corrected)
    stem = Path(args.stems[mix.stem]) if mix.stem in args.stems else track_assets.find_vocal_stem(mix)
    if not stem or not Path(stem).is_file():
        raise ValueError(f"{mix.name}: supply an existing, sample-aligned vocal stem.")
    duration = app.audio_duration(mix)
    if abs(duration - app.audio_duration(stem)) > 0.02:
        raise ValueError(f"{mix.name}: stem and mix clocks differ by more than 20 ms.")
    path = mix.with_suffix(".sync.json")
    reference, unverified, untimed = {}, 0, 0
    sync_status = "absent"
    if path.is_file():
        saved = json.loads(path.read_text())
        draft = lyric_sync.Draft(path, [line["words"] for line in corrected["lines"]], duration)
        unverified = len(saved["edits"])
        untimed = sum(span is None for span in saved["edits"].values())
        sync_status = "source-mismatch"
        if saved["source"] == draft.source and saved["edits"] == draft.edits:
            reference = {int(i): span for i, span in draft.edits.items() if span is not None}
            sync_status = "matched-saved-draft"
            unverified = 0
    destination = args.output / mix.stem / "stem"
    with tempfile.TemporaryDirectory(prefix="protoke-corpus-") as temp:
        scratch = Path(temp)
        groups = prepare_lyrics(args.binary, lines, legacy, scratch, args.espeak)
        compare_audio(session, labels, args.binary, Path(stem), mix, lines, legacy, groups,
                      reference, scratch, True, destination)
    context = json.loads((destination / "context.json").read_text())
    context.update(name=mix.stem, durationSeconds=duration, sourceWords=len(legacy),
                   archivedASRWords=len(archived), sync=sync_status, unmatchedEdits=unverified,
                   untimedEdits=untimed, asrEngine=transcribe.resolve().name,
                   archivedRanges=baseline_ranges(legacy),
                   correctedExportPresent=mix.with_suffix(".corrected.json").is_file())
    dump(destination / "context.json", context)
    return {key: context[key] for key in ("durationSeconds", "sourceWords", "archivedASRWords", "sync",
                                          "unmatchedEdits", "untimedEdits", "correctedExportPresent", "asrEngine")}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("projects", "output", "binary", "espeak", "model", "vocab"):
        parser.add_argument(f"--{arg}", type=Path, required=True)
    parser.add_argument("--stems", type=Path, help="JSON mapping mix names to existing aligned stem paths.")
    args = parser.parse_args()
    args.binary, args.espeak = args.binary.resolve(), args.espeak.resolve()
    args.stems = json.loads(args.stems.read_text()) if args.stems else {}
    os.environ["HF_HUB_OFFLINE"] = "1"
    args.output.mkdir(mode=0o700)
    cases = {}
    with redirect_stdout(sys.stderr):
        session, labels = load_ipa_model(args.model, args.vocab)
        for mix in sorted(args.projects.glob("*.wav")):
            if mix.with_suffix(".md").is_file() and mix.with_suffix(".words.json").is_file():
                cases[mix.stem] = capture(args, session, labels, mix)
                print(f"{mix.stem}: captured", file=sys.stderr, flush=True)
    if not cases:
        parser.error("No mix with companion lyrics and archived word timestamps.")
    print(json.dumps(cases, indent=2))


if __name__ == "__main__":
    main()
