using System.Text.Json;

namespace Protoke.Engine;

/// <summary>Word timing, the live preview and the look: what changes while a song is open.</summary>
public sealed partial class Studio
{
    private WordTiming? savedTiming;
    private (string Start, string End)? entries;
    private Settings appliedLook = [];
    private Settings appliedDirection = [];
    private PreviewRenderer? renderer;
    private JsonElement? patch;
    private double aspect = 16.0 / 9;
    private int fullWidth = 1920;
    private bool software;
    private bool drawing;
    private bool previewQueued;
    private bool wantsPreview;
    private bool hidden;
    private long frameRevision;
    private long frameNumber;
    private int lookRevision;
    private int directionRevision;
    private double playbackEnd = double.PositiveInfinity;

    public IPlayback? Playback { get; private set; }
    public double Rate { get; private set; } = 1;
    public bool Vocals { get; private set; }
    public double Cursor { get; private set; }
    public double TimelineCentre { get; set; }
    public double TimelineSpan { get; set; } = 6;
    public WordTiming? Timing { get; private set; }

    public bool PreviewOpen => renderer is not null;
    public bool PreviewBusy { get; private set; }
    /// <summary>A problem while an older picture is still shown.</summary>
    public string? PreviewIssue { get; private set; }
    /// <summary>Why there is no live picture.</summary>
    public string? PreviewFallback { get; private set; }
    /// <summary>The width in pixels a frame is asked for.</summary>
    public int PreviewPixels { get; private set; } = 640;
    public double LiveIntensity { get; private set; } = 1;
    public bool Directing { get; private set; }
    public string? DirectorSummary { get; private set; }

    // Words

    private void UpdateTrack(StudioTrack updated, bool keepsWave, bool centre)
    {
        Track = keepsWave ? updated with { Visuals = Track?.Visuals } : updated;
        Timing = updated.Focus is { } focus ? new WordTiming(focus.Start, focus.End) : null;
        (savedTiming, entries) = (Timing, null);
        if (!centre || Timing is not { } word) return;
        Playback?.Pause();
        Cursor = word.Start;
        Playback?.Seek(Cursor);
        TimelineCentre = word.End - word.Start <= TimelineSpan ? (word.Start + word.End) / 2 : word.Start;
    }

    /// <summary>A word was dragged on the timeline.</summary>
    public void MoveWord(WordTiming timing)
    {
        (Timing, entries) = (timing, null);
        SchedulePreview(force: true);
    }

    /// <summary>What stands in the time fields. It counts once it is a time the word can have.</summary>
    public void EnterTiming(string start, string end)
    {
        if (Track?.Focus is not { } focus || Timing is not { } now) return;
        if (start == Seconds(now.Start) && end == Seconds(now.End)) { entries = null; return; }
        if (WordTiming.TryCreate(focus, start, end, out var timing)) MoveWord(timing);
        else entries = (start, end);
    }

    public static string Seconds(double time) => time.ToString("0.000", System.Globalization.CultureInfo.InvariantCulture);

    public void SetEdge(bool start)
    {
        if (Track?.Focus is not { } focus || Timing is not { } word || !WordTiming.CanEdit(focus)) return;
        MoveWord(start ? word with { Start = Math.Clamp(Cursor, focus.Low, Math.Max(focus.Low, word.End - WordTiming.Minimum)) }
            : word with { End = Math.Clamp(Cursor, Math.Min(focus.High, word.Start + WordTiming.Minimum), focus.High) });
    }

    private bool TimingIsValid()
    {
        if (entries is null) return true;
        Tell("Enter start and end inside the word’s available range, at least 60 ms apart.");
        return false;
    }

    private Settings? WordCommand(bool untimed)
    {
        if (Track?.Focus is not { } focus || Timing is not { } timing || !(untimed || WordTiming.CanEdit(focus))) return null;
        var command = TrackCommand();
        command.Put("word", focus.Index);
        command.Put("leaveUntimed", untimed);
        command.Put("revisit", true);
        command.Put("start", timing.Start);
        command.Put("end", timing.End);
        return command;
    }

    private Settings? EditedWordCommand()
    {
        if (Timing == savedTiming || WordCommand(false) is not { } command) return null;
        command.Put("keepSelection", true);
        return command;
    }

    /// <summary>One request that answers with the changed song. A word edited before it is saved first.</summary>
    private async Task<bool> ChangeAsync(string route, Settings values, bool centre = false)
    {
        if (JobId is null || Track is null || !TimingIsValid()) return false;
        var done = await RunAsync(async () =>
        {
            if (route != "word" && EditedWordCommand() is { } edit) await Api.RequestAsync<StudioTrack>("api/studio/word", edit);
            var changed = await Api.RequestAsync<StudioTrack>($"api/studio/{route}", TrackCommand().With(values));
            Job = await Api.RequestAsync<StudioJob>($"api/status/{JobId}");
            UpdateTrack(changed, keepsWave: true, centre);
        });
        if (done) await RefreshPreviewAsync();
        return done;
    }

    /// <summary>Saves the word being timed. False when it cannot be saved as it is.</summary>
    public async Task<bool> CommitTimingAsync() =>
        TimingIsValid() && (EditedWordCommand() is not { } command || await ChangeAsync("word", command));

    public Task SelectWordAsync(int index)
    {
        if (Track is not { CanEditWords: true } track || index < 0 || index >= track.Words.Length || index == track.Focus?.Index) return Task.CompletedTask;
        var word = new Settings();
        word.Put("word", index);
        return ChangeAsync("word-focus", word, centre: true);
    }

    public Task SaveWordAsync(bool untimed)
    {
        if (untimed) entries = null;
        return WordCommand(untimed) is { } command ? ChangeAsync("word", command, centre: true) : Task.CompletedTask;
    }

    public Task SetPresentationAsync(string mode)
    {
        var values = new Settings { ["word"] = Settings.Value(Track?.Focus?.Index) };
        values.Put("mode", mode);
        return ChangeAsync(Track?.AcousticPilot?.Status == "ready" ? "pilot-presentation" : "presentation", values);
    }

    public Task SetTimingSourceAsync(string source)
    {
        var values = new Settings();
        values.Put("source", source);
        return ChangeAsync("timing-source", values);
    }

    // Playback

    /// <summary>Follows the sound. While nothing plays, nothing is drawn.</summary>
    public void Tick()
    {
        if (Playback is not { } player) return;
        var playing = player.Playing;
        if (playing && player.Position >= playbackEnd) player.Pause();
        if (playing && player.Position != Cursor)
        {
            Cursor = Math.Clamp(player.Position, 0, Duration);
            if (Math.Abs(Cursor - TimelineCentre) > TimelineSpan / 2) TimelineCentre = Cursor;
            Moved?.Invoke();
            RequestFrame();
        }
        if (playing != player.Playing) PreviewChanged?.Invoke();
    }

    public void PlaybackChanged()
    {
        if (Playback?.Error is { } error) Tell(error);
        PreviewChanged?.Invoke();
    }

    public void TogglePlayback(bool word = false)
    {
        if (Playback is not { Error: null } player || Job?.Running == true) return;
        if (player.Playing) player.Pause();
        else
        {
            playbackEnd = double.PositiveInfinity;
            if (word && Timing is { } timing)
            {
                player.Seek(Math.Max(0, timing.Start - 0.4));
                playbackEnd = timing.End + 0.5;
            }
            else if (Cursor >= Duration - 0.02) player.Seek(0);
            player.Play();
        }
        PreviewChanged?.Invoke();
    }

    public void SetRate(double rate)
    {
        Rate = rate;
        Playback?.SetRate(rate);
    }

    public void Scrub(double time, bool centre = false)
    {
        Playback?.Pause();
        Cursor = Math.Clamp(time, 0, Duration);
        Playback?.Seek(Cursor);
        if (centre) TimelineCentre = Cursor;
        Moved?.Invoke();
        PreviewChanged?.Invoke();
        RequestFrame(supersede: true);
    }

    public Task SetVocalsAsync(bool on)
    {
        Vocals = on;
        return ReplaceAudioAsync();
    }

    /// <summary>The song's own sound, or its isolated voice. Keeps the position.</summary>
    private async Task ReplaceAudioAsync()
    {
        Playback?.Dispose();
        Playback = null;
        if (JobId is not { } id || Track is null) return;
        var (index, kind) = (TrackIndex, Vocals ? "vocals" : "audio");
        try
        {
            var file = await Api.DownloadAsync(id, index, kind);
            if (closed || JobId != id || TrackIndex != index || Track is null || kind != (Vocals ? "vocals" : "audio")) return;
            Playback = openAudio(file, Duration, Cursor, Rate);
        }
        catch (Exception error) when (Expected(error)) { if (!closed) Tell("The song cannot be played here. " + error.Message); }
        PreviewChanged?.Invoke();
    }

    // The look

    private Settings LiveLook => Settings.Only(Rules.Redraw);
    private Settings LiveDirection => Settings.Only(Rules.Redirect);

    /// <summary>The look on screen, for a request about the open song.</summary>
    private Settings LiveCommand()
    {
        var command = LiveLook;
        command.Put("renderer", Settings.Text("renderer") ?? "automatic");
        command.Put("automationIntensity", LiveIntensity);
        return command;
    }

    /// <summary>Changes one setting, and does only the work it needs. Nothing here analyses a song again.</summary>
    public void Set(string key, object? value, bool rebuild = false)
    {
        if (!Settings.Put(key, value)) return;
        if (Track is null) PreviewChanged?.Invoke();
        else if (Rules.Redirect.Contains(key)) ScheduleDirection();
        else if (Rules.Redraw.Contains(key)) SchedulePreview();
        if (rebuild) Changed?.Invoke();
    }

    /// <summary>Shows settings again that were changed outside the controls.</summary>
    public void Refreshed() => Changed?.Invoke();

    public void SetField(string setting, string key, object? value, bool rebuild = false)
    {
        var fields = Settings.Fields(setting) ?? [];
        fields.Put(key, value);
        Set(setting, fields, rebuild);
    }

    public Task SelectPaletteAsync(string name) => RecolouredAsync(new { settings = Settings, name });
    public Task VaryColoursAsync(bool vary) => RecolouredAsync(new { settings = Settings, vary });

    public Task SetColourAsync(string key, string colour)
    {
        Settings.Put(key, colour);
        return SelectPaletteAsync("custom");
    }

    private async Task RecolouredAsync(object change)
    {
        try { await RecolourAsync(change); }
        catch (Exception error) when (Expected(error)) { if (!closed) Tell(error.Message); }
        if (Track is not null) SchedulePreview();
        Changed?.Invoke();
    }

    /// <summary>A palette changes several settings at once. The engine knows which.</summary>
    private async Task RecolourAsync(object change)
    {
        var answer = await Api.RequestAsync<Recoloured>("window/palette", change);
        foreach (var key in new[] { "accent", "active", "inactive", "lyricPalette", "effectColors", "activeColors" }) Settings.Put(key, answer.Settings.Find(key));
        Equaliser = answer.Equaliser;
    }

    /// <summary>Applies a saved face exactly as stored: its dials replace the current ones whole.</summary>
    public void ApplyFace(FacePreset preset)
    {
        Settings.Put("faceExpression", preset.Name);
        if (preset.Dials.Find("motion") is { } motion) Settings.Put("faceMotion", motion);
        Settings.Put("faceDials", preset.Dials);
        if (Track is not null) SchedulePreview();
        Changed?.Invoke();
    }

    // The live preview

    /// <summary>Dragging a slider asks for one composition, when it settles.</summary>
    /// <param name="force">For a word's time, which is not part of the look.</param>
    public async void SchedulePreview(bool force = false)
    {
        var revision = ++lookRevision;
        wantsPreview |= force;
        await Task.Delay(220);
        if (closed || revision != lookRevision || Track is null || !(wantsPreview || !LiveLook.Matches(appliedLook))) return;
        wantsPreview = false;
        await RefreshPreviewAsync();
    }

    private async void ScheduleDirection()
    {
        var revision = ++directionRevision;
        await Task.Delay(200);
        if (!closed && revision == directionRevision && Track is not null && !LiveDirection.Matches(appliedDirection)) await RedirectAsync(regenerate: false);
    }

    /// <summary>A composition or direction chosen a moment ago is planned before the song is saved, exported or left.</summary>
    private async Task SettleDirectionAsync()
    {
        while (!closed && Track is not null && (Directing || !LiveDirection.Matches(appliedDirection)))
        {
            if (Directing) await Task.Delay(20);
            else await RedirectAsync(regenerate: false);
        }
    }

    /// <summary>Asks for the composition of the settings now. Requests made meanwhile become one more.</summary>
    public async Task RefreshPreviewAsync()
    {
        if (PreviewBusy) { previewQueued = true; return; }
        do
        {
            previewQueued = false;
            if (JobId is null || Track is null || Job?.Running == true) return;
            var command = TrackCommand().With(LiveCommand());
            command.Put("position", Math.Clamp(Cursor, 0, Duration));
            if (WordCommand(false) is { } word) command = command.With(word.Only(["word", "revisit", "start", "end"]));
            appliedLook = LiveLook;
            PreviewBusy = true;
            PreviewChanged?.Invoke();
            var about = (JobId, TrackIndex);
            try
            {
                var answer = await Api.RequestAsync<Settings>("api/studio/portable-preview", command);
                if (!closed && about == (JobId, TrackIndex) && Track is not null) Install(answer);
            }
            catch (Exception error) when (Expected(error))
            {
                if (closed) return;
                if (about == (JobId, TrackIndex) && Track is not null)
                {
                    PreviewIssue = error.Message;
                    if (renderer is null) PreviewFallback = $"The live preview could not open. {error.Message}";
                }
            }
            finally { PreviewBusy = false; }
            PreviewChanged?.Invoke();
        } while (previewQueued);
    }

    private void Install(Settings answer)
    {
        PreviewIssue = null;
        if (answer.Text("fallback") is { } reason)
        {
            ClosePreview();
            PreviewFallback = reason;
            return;
        }
        if (answer.Text("executable") is not { } program || answer.Text("recipe") is not { } recipe || answer.Number("width") is not { } width || answer.Number("height") is not { } height)
            return;
        // The last picture stays until the new composition has drawn one.
        var next = new PreviewRenderer(program, recipe);
        renderer?.Dispose();
        renderer = next;
        PreviewFallback = null;
        (aspect, fullWidth, software) = (width / height, (int)width, answer.Is("software"));
        RequestFrame(supersede: true);
    }

    public void SetPreviewPixels(int pixels)
    {
        if (PreviewPixels == pixels) return;
        PreviewPixels = pixels;
        RequestFrame(supersede: true);
    }

    /// <summary>Nothing is drawn while the window cannot be seen.</summary>
    public bool Hidden
    {
        get => hidden;
        set
        {
            if (hidden == value) return;
            hidden = value;
            RequestFrame(supersede: true);
        }
    }

    public void SetIntensity(double value)
    {
        LiveIntensity = value;
        RequestFrame(supersede: true);
    }

    private async void RequestFrame(bool supersede = false)
    {
        if (supersede) frameRevision++;
        if (drawing || hidden) return;
        drawing = true;
        try
        {
            while (renderer is { } current && Duration > 0 && Job?.Running != true)
            {
                var (revision, change) = (frameRevision, patch);
                patch = null;
                var width = Math.Min(Math.Min(software ? 640 : aspect < 1 ? 1080 : 1920, fullWidth), Math.Max(160, PreviewPixels));
                var height = Math.Max(1, (int)Math.Round(width / aspect));
                var time = Math.Clamp((long)Math.Round(Cursor * 1_000_000), 0, Math.Max(0, (long)Math.Round(Duration * 1_000_000) - 1));
                try
                {
                    var frame = await current.RenderAsync(++frameNumber, time, width, height, LiveIntensity, change);
                    if (current == renderer) FrameReady?.Invoke(frame);
                }
                catch (Exception error) when (Expected(error) || error is ObjectDisposedException)
                {
                    if (closed) return;
                    if (current != renderer) continue;
                    ClosePreview();
                    PreviewFallback = "The live preview stopped (PREVIEW.RENDER_FAILED).";
                    PreviewChanged?.Invoke();
                    await OptionalAsync<Settings>("api/diagnostics/event", new { code = "PREVIEW.RENDER_FAILED" });
                    return;
                }
                if (current == renderer && revision == frameRevision) return;
            }
        }
        finally { drawing = false; }
    }

    private void ClosePreview()
    {
        renderer?.Dispose();
        renderer = null;
        patch = null;
        frameRevision++;
    }

    public Task<bool> RenderProofAsync(Action<string> show) => RunAsync(async () =>
    {
        if (JobId is null || Track is null) return;
        Playback?.Pause();
        var command = TrackCommand().With(LiveCommand());
        command.Put("position", Math.Min(Cursor, Math.Max(0, Duration - 0.001)));
        command.Put("portableFallback", PreviewFallback is not null);
        await Api.RequestAsync<Settings>("api/studio/clip", command);
        show(await Api.DownloadAsync(JobId, TrackIndex, "preview"));
    });

    // Direction

    /// <summary>Plans the scenes again from the analysis that is there.</summary>
    /// <param name="regenerate">Takes a new seed.</param>
    public async Task RedirectAsync(bool regenerate = true, string? profile = null)
    {
        if (JobId is null || Track is null)
        {
            if (!regenerate) return;
            Settings.Put("director", true);
            Settings.Put("directorSeed", Random.Shared.Next(1, int.MaxValue));
            DirectorSummary = "A new arrangement will be made when the song is prepared.";
            Changed?.Invoke();
            return;
        }
        if (Directing) { ScheduleDirection(); return; }
        var sent = Settings.Only(Rules.Director);
        var command = TrackCommand().With(sent);
        command.Put("regenerate", regenerate);
        command.Put("applyProfile", profile);
        Directing = true;
        appliedDirection = LiveDirection;
        var about = (JobId, TrackIndex);
        var planned = false;
        Changed?.Invoke();
        try
        {
            var answer = await Api.RequestAsync<Settings>("api/studio/director", command);
            if (closed || about != (JobId, TrackIndex) || Track is null) return;
            foreach (var (key, value) in answer.Fields("settings") ?? [])
            {
                // A control moved meanwhile keeps its newer value, and asks again by itself.
                if (!Rules.Director.Contains(key) || !Settings.Same(key, sent.Find(key))) continue;
                Settings.Put(key, value);
                if (Rules.Redirect.Contains(key)) appliedDirection.Put(key, value);
            }
            DirectorSummary = answer.Text("plan");
            planned = true;
        }
        catch (Exception error) when (Expected(error)) { DirectorSummary = error.Message; }
        finally
        {
            Directing = false;
            if (!closed) Changed?.Invoke();
        }
        if (planned) await RefreshPreviewAsync();
    }

    public async Task SelectDirectorProfileAsync(string name)
    {
        var sent = new Settings(Settings);
        try
        {
            foreach (var (key, value) in await Api.RequestAsync<Settings>("window/director-profile", new { settings = sent, name }))
                if (!sent.Same(key, value)) Settings.Put(key, value);
        }
        catch (Exception error) when (Expected(error)) { if (!closed) Tell(error.Message); return; }
        if (Track is not null) await RedirectAsync(regenerate: false, name);
        else Changed?.Invoke();
    }

    /// <param name="path">None for a generated background.</param>
    public async Task ReplaceArtworkAsync(string? path)
    {
        if (Track is null) return;
        var done = await RunAsync(async () =>
        {
            var command = TrackCommand();
            command["cover"] = Settings.Value(path);
            DirectorSummary = (await Api.RequestAsync<Settings>("api/studio/artwork", command)).Text("plan");
        });
        if (done) await RefreshPreviewAsync();
    }

    // Musical automation

    public async Task<Settings?> AutomationAsync()
    {
        Settings? state = null;
        await RunAsync(async () =>
        {
            state = await Api.RequestAsync<Settings>("api/studio/automation-state", TrackCommand());
            if (state.Find("automationRoutes") is not { ValueKind: JsonValueKind.Array })
                state.Put("automationRoutes", (await Api.RequestAsync<Settings>("api/studio/automation-defaults", TrackCommand())).Find("routes"));
        });
        return state;
    }

    public async Task SwitchMusicPresetAsync(string preset)
    {
        var done = await RunAsync(async () =>
        {
            var command = TrackCommand();
            command.Put("preset", preset);
            var answer = await Api.RequestAsync<Settings>("api/studio/automation-switch", command);
            if (answer.Fields("settings") is { } changed) Settings = Settings.With(changed);
        });
        if (done) await RefreshPreviewAsync();
    }

    public Task ApplyRoutesAsync(IReadOnlyList<Settings> routes, double intensity, bool save) => RunAsync(async () =>
    {
        var command = TrackCommand();
        command.Put("automationRoutes", routes);
        command.Put("automationIntensity", intensity);
        var answer = await Api.RequestAsync<Settings>(save ? "api/studio/automation-save" : "api/studio/automation", command);
        var missing = answer.Fields("patch")?.Texts("unavailable") ?? [];
        if (missing.Length > 0) (Notice, NoticeIsProblem) = ($"Unavailable routes: {string.Join(", ", missing)}", true);
        if (renderer is null) return;
        patch = answer.Find("patch") is { ValueKind: JsonValueKind.Object } change ? change : null;
        LiveIntensity = intensity;
        RequestFrame(supersede: true);
    });
}
