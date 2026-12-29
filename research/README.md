# Development notes

- [Roadmap](ROADMAP.md) and [backlog](BACKLOG.md): what is done, what comes next, and known problems.
- [Acoustic capability ledger](ACOUSTIC_CAPABILITY_LEDGER.md) and [architecture](ACOUSTIC_ARCHITECTURE.md): what listens to a song, and how far each part is trusted.
- [Native orchestration](NATIVE_ORCHESTRATION.md): how the application works without Python.
- E58 and E59 performance looks, and every effect native, live and adjustable. In the app
- E55 to E57 effect studies. Not in the app
- E54 director, lyrics and import after the owner's first use · E53 Fixed Focus lyrics · E52 the hosted release candidate
- E51 release engineering · handover · separation model. The Mac app brings its own tools. Not published
- E50 confirmed on one unseen singer, and an optional model · protocol · handover for E51 · [what is left before 2.0](RELEASE-2.0.md). Not published
- E49 which sounds were really made (handover). A learned judgement of cuts, much better on speech, not adopted. Better highlighting rules, adopted. Its singing test was used by E50.
- E48 confirmed on unseen speech
- E47 sound timing in the Mac app · E45 which evidence matters · E46 performed pronunciation · handover and provenance. Checked by ear on 100 words from eight songs. Experimental and off by default.
- E43 and E44 sounds inside known words · protocols E43, E44 · handover and provenance. Local research; first clear gain for karaoke timing.
- E42 unified acoustic event model · protocol · model cards · handover. Local research only.
- E41 layer edges in the joint choice · protocol · handover. Private research; not qualified.
- E40 voice and hiss as two layers · protocol · handover and provenance. Private research; promising, not qualified.
- E39 alternatives and joint choice · protocol · provenance · handover with architectural questions. Private research; nothing qualified.
- E38 acoustic occurrence ownership · results and handover. Private research.
- E37 independent boundaries · orientation and reuse map · gates · provenance · handover. Private research only.
- E36 licensed acoustic models · component provenance · handover. Real-3 is optional and disabled by default.
- `e9` to `e35`: the notes, scripts and results of each development pass. The folders of E36 to E59 are not published; the lines above and the ledger sum them up.

Twenty-two older files are not here, mostly handovers and reports from passes E13 to E25, because they name folders on
the maintainer's computer. Frozen manifests hold checksums of them, so they were left out rather than changed. A few
scripts and manifests still refer to them. Those passes cannot be repeated from this repository alone.

The recordings, datasets and model weights are not published either, except the [sound timing model](https://github.com/snepssen/protoke/releases/tag/sound-timing-1.0.0). Some acoustic models were trained on NUS-48E, which
is licensed for research only. The experimental pilot that uses them is not part of any package.

In commands, `$R` is the maintainer's folder of recordings and results.
