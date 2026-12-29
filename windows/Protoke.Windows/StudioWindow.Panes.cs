using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>Media, Sync and Export: the list below the preview and the settings beside it.</summary>
public sealed partial class StudioWindow
{
    // Media

    private StackPanel QueueList()
    {
        var list = Ui.Column(12, studio.Songs.Count == 0 ? Ui.Note("No songs yet. Use Add, or drop audio, a folder or a project onto the window.") : null);
        for (var number = 0; number < studio.Songs.Count; number++)
        {
            var (index, song) = (number, studio.Songs[number]);
            var problem = studio.FileIssue(song);
            var state = studio.Job?.Review.ElementAtOrDefault(index) is { } item ? StateTitle(item) : "";
            var title = Ui.Spread(Ui.Row(Ui.Heading(song.Name), Ui.Note(problem ?? state, problem is not null)),
                studio.Songs.Count > 1 && studio.Previewed != song ? Ui.Button("Show", () =>
                {
                    if (studio.Job is not null) { _ = studio.OpenTrackAsync(index, Stage.Media); return; }
                    studio.PreviewSong = song.Audio;
                    Refresh();
                }) : null,
                Ui.Hint(Ui.Enable(Ui.Toggle("Character", song.Face, face => song.Face = face), studio.Editable), "Let Automatic composition include the protogen for this song"),
                Ui.Enable(Ui.Icon("\uE74D", $"Remove {song.Name} from the queue", () => studio.Remove(song)), studio.Editable));
            var pasted = song.LyricsText is { Length: > 0 };
            var files = Ui.Enable(Ui.Row(
                FileRow(song.IsFound("cover") ? "Artwork (found)" : "Artwork", song.Cover, Ui.Images, studio.Settings.Text("cover") is null ? "Add Artwork…" : "Shared", path => song.Choose("cover", path)),
                FileRow(song.IsFound("lyrics") ? "Lyrics (found)" : "Lyrics", song.Lyrics, Ui.Lyrics, pasted ? "Pasted" : studio.Settings.Text("lyricsFile") is null ? "Add Lyrics…" : "Shared", path => song.Choose("lyrics", path)),
                song.Stems.Length == 0 ? FileRow("Vocal stem", song.Vocals, Ui.Audio, "Find or separate", path => song.Choose("vocals", path))
                    : Ui.Hint(Ui.Button("Use Only the Master", () => { (song.Stems, song.Notes) = ([], []); Refresh(); }), "Leave the supplied stems out"),
                Ui.Button(pasted ? "Edit Lyrics…" : "Paste Lyrics…", () => WriteLyrics(song))), studio.Editable);
            list.Children.Add(Ui.Pad(Ui.Column(6, [title, files,
                song.Stems.Length > 0 ? Ui.Note("Stems · " + string.Join(" · ", song.Stems.Select(stem => studio.Rules.StemRole(stem.Role)))) : null,
                .. song.Notes.Select(text => Ui.Note(text)), Alternatives(song), new Separator()]), new Thickness(0, 0, 0, 6)));
        }
        return list;
    }

    private StackPanel? Alternatives(Song song)
    {
        if (!studio.Editable || song.Alternatives is null) return null;
        Grid? Row(string key, string title, string? chosen, Action<string?> change) =>
            song.Alternatives.TryGetValue(key, out var files) && files.Length > 0
                ? Ui.Field(title, Ui.Choice([("", "None"), .. files.Select(file => (file, Path.GetFileName(file)))], chosen ?? "", file => { change(file.Length == 0 ? null : file); Refresh(); }))
                : null;
        UIElement?[] rows =
        [
            Row("cover", "Artwork", song.Cover, path => song.Choose("cover", path)), Row("lyrics", "Written lyrics", song.Lyrics, path => song.Choose("lyrics", path)),
            Row("vocals", "Isolated vocals", song.Vocals, path => song.Choose("vocals", path))
        ];
        if (rows.All(row => row is null)) return null;
        var found = Ui.Column(4, [Ui.Note("More than one file could belong to this song."), .. rows]);
        found.MaxWidth = 460;
        found.HorizontalAlignment = HorizontalAlignment.Left;
        return found;
    }

    private void WriteLyrics(Song song)
    {
        var input = Ui.Named(new TextBox { Text = song.LyricsText ?? "", AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Width = 440, Height = 280, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, "Written lyrics");
        if (Ui.Ask(this, "Written Lyrics", input, "Use Lyrics") is null) return;
        song.LyricsText = input.Text.Trim().Length == 0 ? null : input.Text;
        Refresh();
    }

    private StackPanel MediaInspector()
    {
        var settings = studio.Settings;
        var pane = Ui.Column(8);
        if (studio.Job is { } job)
        {
            var rows = job.Review.OfType<RenderSummary>().Select(item => (UIElement?)Ui.Text($"{item.Name} · {StateTitle(item)}")).ToList();
            if (job.Review.Any(item => item?.State is "failedPrepare" or "queued")) rows.Add(Ui.Button("Retry Unfinished Preparation", () => _ = studio.RetryPreparationAsync()));
            rows.Add(Ui.Button("Edit Queue and Prepare Again…", () => _ = studio.ResetAsync(keepSongs: true)));
            pane.Children.Add(Ui.Section("Preparation", rows, "Prepared. Sync and Studio edits reuse this analysis. Preparing again reuses matching transcripts and evidence."));
        }
        else if (studio.JobId is not null) pane.Children.Add(Ui.Button("Refresh Status", () => _ = studio.FollowAsync()));

        var tempo = settings.Number("bpm") ?? 0;
        var parts = Ui.Column(4,
            Ui.Section("Shared files",
            [
                FileRow("Artwork", settings.Text("cover"), Ui.Images, "Choose…", path => settings.Put("cover", path)),
                FileRow("Lyrics", settings.Text("lyricsFile"), Ui.Lyrics, "Choose…", path => settings.Put("lyricsFile", path))
            ], "Used by songs that have none of their own."),
            Ui.Section("Analysis",
            [
                Ui.Text(Available("engines") ?? "No recogniser is set up. Choose Set Up in Render Settings, or use written timing."),
                Flag("Separate vocals when no stem is supplied", "separateVocals", rebuild: true),
                settings.Is("separateVocals") ? Ui.Note(Available("separators") ?? "The separation model is not set up. The original mix is used.") : null,
                Group("Analysis options",
                    Pick("Stem sources", "stemMode", [("automatic", "Automatic · supplied stems"), ("master", "Master only"), ("supplied", "Supplied stems"), ("two-stem", "Separate vocals and accompaniment")]),
                    Pick("Musical analysis", "acousticQuality", [("standard", "Standard · 20 ms"), ("detailed", "Detailed · 10 ms")]),
                    Ui.Toggle("Detect tempo automatically", tempo == 0, on => { settings.Put("bpm", on ? 0 : 120); Refresh(); }),
                    tempo > 0 ? Ui.Field("Tempo (BPM)", Ui.Number(tempo, 40, 240, "0", value => settings.Put("bpm", value))) : null,
                    Flag("Keep the isolated vocal beside the song", "keepVocalStem"), Flag("Reuse existing word-timed transcripts", "reuseJson")),
                EffectRules.CanSkipLyrics(settings)
                    ? Ui.Button("Prepare Without Recognising Lyrics", () => _ = studio.PrepareAsync(recognise: false), enabled: studio.CanPrepare) : null
            ], "Prepare recognises and aligns lyrics, then analyses music, stems and artwork."));
        pane.Children.Add(Ui.Enable(parts, studio.Editable));
        if (studio.Open && !studio.Ffmpeg) pane.Children.Add(Ui.Note(studio.Defaults.Text("ffmpegHint") ?? "Install FFmpeg with libass support.", warning: true));
        return pane;
    }

    private string? Available(string key) => studio.Defaults.Rows(key).FirstOrDefault(tool => tool.Is("available"))?.Text("label") is { } label ? $"Available · {label}" : null;

    // Sync

    private StackPanel SyncEditor()
    {
        if (studio.Track is not { } track) return Ui.Column(8, Ui.Note("Prepare the queue in Media to review the performed lyric timeline."));
        var focus = track.Focus;
        var words = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        if (focus is not null)
        {
            words.Inlines.Add($"{focus.Previous}  ");
            words.Inlines.Add(new Bold(new Run(focus.Text)));
            words.Inlines.Add($"  {focus.Next}");
        }
        var next = studio.NextPending(studio.TrackIndex);
        var canSave = focus is not null && WordTiming.CanEdit(focus);
        var actions = new DockPanel();
        var left = Ui.Row(
            focus is null ? null : Ui.Hint(Ui.Button("Audition Word", () => studio.TogglePlayback(word: true)), "Play the selected word with a little context (Alt+L)"),
            track.VocalPreview ? Ui.Toggle("Isolated vocal", studio.Vocals, on => _ = studio.SetVocalsAsync(on)) : null);
        var right = focus is not null ? Ui.Row(
                Ui.Button("Previous", () => _ = studio.SelectWordAsync(focus.Index - 1), enabled: focus.Index > 0),
                track.PendingWord is { } pending && pending != focus.Index ? Ui.Button("Next Unreviewed", () => _ = studio.SelectWordAsync(pending)) : null,
                Ui.Button("Leave Untimed", () => _ = studio.SaveWordAsync(untimed: true)),
                Ui.Button(focus.Index == track.PendingWord ? "Save & Next" : "Save Timing", () => _ = studio.SaveWordAsync(untimed: false), primary: true, enabled: canSave))
            : Ui.Row(next is { } song && song != studio.TrackIndex ? Ui.Button("Next Song", () => _ = studio.OpenTrackAsync(song), primary: true) : null);
        DockPanel.SetDock(right, Dock.Right);
        foreach (var item in new UIElement[] { left, right, words }) actions.Children.Add(item);

        var canvas = timeline = new TimingCanvas(studio);
        var length = Math.Max(0.001, studio.Duration);
        var editor = Ui.Column(8, actions, canvas, Ui.Row(Ui.Text("Visible span"),
            Ui.Named(Ui.Number(Math.Min(studio.TimelineSpan, length), Math.Min(1, length), length, "0.##", span => { studio.TimelineSpan = span; canvas.InvalidateVisual(); }), "Visible span in seconds"),
            Ui.Text("s"), Ui.Button("Show Playhead", () => { studio.TimelineCentre = studio.Cursor; canvas.InvalidateVisual(); })));
        if (focus is null || studio.Timing is null)
        {
            if (track.CanEditWords == true) editor.Children.Add(Ui.Note("Word review is complete. Select a word to adjust it."));
            return editor;
        }

        TextBox start = new() { Width = 90, IsEnabled = canSave }, end = new() { Width = 90, IsEnabled = canSave };
        var showing = false;
        void Times()
        {
            if (studio.Timing is not { } timing) return;
            showing = true;
            (start.Text, end.Text) = (Studio.Seconds(timing.Start), Studio.Seconds(timing.End));
            showing = false;
        }
        void Entered(object sender, TextChangedEventArgs e)
        {
            if (showing) return;
            studio.EnterTiming(start.Text, end.Text);
            canvas.InvalidateVisual();
        }
        Times();
        start.TextChanged += Entered;
        end.TextChanged += Entered;
        canvas.Edited += Times;
        void Edge(bool isStart)
        {
            studio.SetEdge(isStart);
            Times();
            canvas.InvalidateVisual();
        }
        editor.Children.Add(Ui.Row(Ui.Text("Word start"), Ui.Named(start, "Word start"), Ui.Text("Word end"), Ui.Named(end, "Word end"),
            Ui.Button("Set Start at Playhead", () => Edge(true), enabled: canSave), Ui.Button("Set End at Playhead", () => Edge(false), enabled: canSave)));
        editor.Children.Add(Ui.Row(Ui.Note($"Available range   {Studio.Seconds(focus.Low)} – {Studio.Seconds(focus.High)}"),
            focus.LeftAnchor is { } previous ? Ui.Button("Edit Previous Match", () => _ = studio.SelectWordAsync(previous)) : null,
            focus.RightAnchor is { } following ? Ui.Button("Edit Next Match", () => _ = studio.SelectWordAsync(following)) : null));
        return editor;
    }

    private StackPanel SyncInspector()
    {
        if (studio.Track is not { } track) return Ui.Column(8, Ui.Note(studio.Running ? "Preparation is running." : "Timing appears after preparation."));
        List<UIElement?> song = [];
        if (studio.Job is { Review.Length: > 1 } job)
            song.Add(Ui.Named(Ui.Choice(job.Review.Select((item, index) => (item, index)).Where(row => row.item is { Error: null, Output: not null })
                .Select(row => (row.index.ToString(), $"{row.item!.Name} · {row.item.Remaining ?? 0} pending")), studio.TrackIndex.ToString(), key => _ = studio.OpenTrackAsync(int.Parse(key))), "Song"));
        if (track.Summary.Performance is { } summary)
        {
            song.Add(Ui.Text(summary.Analysis));
            song.Add(Ui.Note($"{summary.Unresolved} uncertain or absent · {summary.Added ?? 0} added · {summary.Repeated ?? 0} repeated · {summary.Fragments ?? 0} vocal fragments"));
            if (summary.Lyrics is { IsDoubtful: true }) song.Add(Ui.Note(LyricCheck.Doubt, warning: true));
            else if (summary.Lyrics?.Text is { } check) song.Add(Ui.Note(check));
        }
        else song.Add(Ui.Text($"{track.Summary.Remaining ?? 0} {(track.Summary.Remaining == 1 ? "word" : "words")} to review"));
        if (track.CanCompareSource == true)
        {
            var original = track.TimingSource == "observation";
            song.Add(Ui.Button(original ? "Use Reconstructed Performance" : "Use Original Recognised Timings", () => _ = studio.SetTimingSourceAsync(original ? "performance" : "observation")));
        }
        var pane = Ui.Column(8, Ui.Section(track.Summary.Name, song),
            Ui.Section("Highlighting", [Highlighting(track)], "Finer resolution falls back to the next supported level when it is not available for this song."));

        (string, Func<LyricWord, bool>)[] passages =
        [
            ("Heard differently", word => word.Heard is not null), ("Without timing", word => word.TimingReliable == false),
            ("Provisional timings", word => word.TimingStatus == "provisional"), ("Added words", word => word.Kind == "added"),
            ("Repetitions", word => word.Kind == "repeated"), ("Word-only highlighting", word => word.Presentation == "word")
        ];
        List<UIElement?> review = [];
        foreach (var (title, belongs) in passages)
        {
            var found = Enumerable.Range(0, track.Words.Length).Where(index => belongs(track.Words[index])).ToArray();
            if (found.Length == 0) continue;
            review.Add(Group($"{title} ({found.Length})", [.. found.Take(24).Select(index => Ui.Button($"{track.Words[index].Text}{(track.Words[index].Heard is { } heard ? $" · heard “{heard}”" : "")} · {Ui.Clock(track.Words[index].Start)}", () => _ = studio.SelectWordAsync(index))),
                found.Length > 24 ? Ui.Note("The first 24 are listed.") : null]));
        }
        if (track.Summary.Performance?.Lyrics?.Unwritten is { Length: > 0 } unwritten)
            review.Add(Group($"Heard, but not in the lyrics ({unwritten.Length})", [.. unwritten.Take(24).Select(word => Ui.Button($"{word.Text} · {Ui.Clock(word.Start)}", () => studio.Scrub(word.Start)))]));
        if (track.Summary.Performance?.Lyrics?.Omitted is { Length: > 0 } omitted)
            review.Add(Group($"Lines not found in the recording ({omitted.Length})", [.. omitted.Take(24).Select(line => Ui.Note(line))]));
        if (review.Count > 0) pane.Children.Add(Ui.Section("Review passages", review));

        List<UIElement?> inspection = [];
        foreach (var stage in track.Summary.Stages ?? [])
        {
            inspection.Add(Ui.Text($"{stage.Title} · {studio.Rules.Status.GetValueOrDefault(stage.Status, stage.Status)}"));
            var detail = string.Join(" · ", new[] { stage.Detail, stage.Words is { } words ? $"{words} words" : null, stage.WordsWithSounds is { } sounds ? $"{sounds} with sounds" : null, stage.Events is { } events ? $"{events} events" : null }
                .Where(text => !string.IsNullOrEmpty(text)));
            if (detail.Length > 0) inspection.Add(Ui.Note(detail, studio.Rules.FellShort.Contains(stage.Status)));
        }
        if (track.Summary.AcousticSources is { Length: > 0 } sources) inspection.Add(Ui.Note("Sources · " + string.Join(" · ", sources.Select(source => $"{source.Id} ({source.Origin})"))));
        if (track.Summary.AcousticWarnings is { Length: > 0 } warnings) inspection.Add(Group("Review stem sources", warnings.Select(warning => Ui.Note(warning, warning: true))));
        if (inspection.Count > 0) pane.Children.Add(Ui.Section("Inspection", inspection, track.Summary.StageSummary));
        return pane;
    }

    /// <summary>How finely the prepared song highlights. The timing below it stays as it is.</summary>
    private FrameworkElement Highlighting(StudioTrack track)
    {
        (string, string)[] modes;
        string selected;
        if (track.AcousticPilot is { Status: "ready" } pilot)
            (modes, selected) = ([("word", "Word"), ("syllable", "Syllable"), ("sound", "Sound group"), ("adaptive", "Automatic adaptive")], pilot.Mode ?? "adaptive");
        else if (track.GeneratedTimeline == true)
            (modes, selected) = ([.. new[] { "adaptive", "phrase", "word", "syllable", "progressive" }.Select(mode => (mode, Ui.Title(mode)))], track.KaraokeMode ?? "adaptive");
        else return Ui.Text($"Highlighting · {Ui.Title(track.KaraokeMode ?? "word")}");
        return Ui.Field("Highlighting", Ui.Choice(modes, selected, mode => _ = studio.SetPresentationAsync(mode)));
    }

    // Export

    private StackPanel ExportInspector()
    {
        var device = studio.Graphics.Is("ready") ? studio.Graphics.Fields("renderer") : null;
        var hardware = device is null ? null : $"{device.Text("backend")} · {device.Text("name")}{(device.Is("software") ? " · software" : "")}";
        return Ui.Column(8,
            Ui.Section("Video", [Ui.Enable(Pick("Format", "format", [("landscape", "Landscape"), ("portrait", "Portrait")]), studio.Editable)],
                studio.Editable ? null : "Format is part of preparation. Choose it before preparing a queue."),
            Ui.Section("Rendering",
            [
                Ui.Field("Renderer", Ui.Choice([("automatic", "Automatic"), ("native", "Native GPU"), ("compatibility", "Compatibility (FFmpeg)")], studio.Settings.Text("renderer") ?? "automatic", renderer =>
                {
                    studio.Settings.Put("renderer", renderer);
                    Preferences.Set("renderer", renderer);
                    _ = studio.RefreshPreviewAsync();
                })),
                Ui.Note(hardware ?? studio.Graphics.Text("problem") ?? "No native renderer was found. Videos export through Compatibility.")
            ], "Native GPU renders exactly what the preview shows, with every effect. Compatibility is slower: it uses FFmpeg, without the director and with the flat face."),
            Ui.Section("Destination", [Ui.Enable(FileRow("Folder", studio.Settings.Text("outputDir"), null, "Beside each song", path => { studio.Settings.Put("outputDir", path); Refresh(); }), !studio.Running),
                studio.ExportIndices is { Length: > 0 } waiting && studio.OutputPath(waiting[0]) is { } place ? Ui.Note(place) : null],
                "Existing files are never overwritten without a choice in the queue."),
            Ui.Section("",
            [
                studio.Job is null ? Ui.Note("Prepare the queue in Media first.") : null,
                studio.Job is not null && (studio.ExportIndices.Length == 0 || studio.ExportsAgain) ? Ui.Button("Start a New Queue", () => _ = studio.ResetAsync(keepSongs: false)) : null,
                studio.HasConflicts ? Ui.Note("Choose what to do with existing files in the queue.", warning: true) : null,
                Ui.Hint(Ui.Button("Save Portable Project…", SaveProject, enabled: studio.Track is not null), "Save the song, timing, look, direction and seeds as a project that reopens exactly")
            ]));
    }

    private StackPanel ExportQueue()
    {
        if (studio.Job is not { } job) return Ui.Column(8);
        var list = Ui.Column(10,
            job.Status == "cancelled" ? Ui.Text("Render stopped. Completed videos were kept.") : null,
            job.Review.Any(item => item?.State is "queued" or "failedPrepare") ? Ui.Button("Resume or Retry Preparation", () => _ = studio.RetryPreparationAsync()) : null,
            job.Review.Any(item => item?.State == "failedRender") ? Ui.Toggle("Retry failed exports", studio.RetryExports, on => { studio.RetryExports = on; Refresh(); }) : null);
        for (var number = 0; number < job.Review.Length; number++)
        {
            if (job.Review[number] is not { } item) continue;
            var index = number;
            var exported = item.State == "exported";
            var output = item.Output;
            list.Children.Add(Ui.Pad(Ui.Column(5,
                Ui.Spread(Ui.Row(Ui.Heading(item.Name), Ui.Note(StateTitle(item), item.Error is not null)),
                    output is not null && exported ? Ui.Button("Open Video", () => Launch(output)) : null,
                    output is not null && exported ? Ui.Button("Show in Explorer", () => Reveal(output)) : null,
                    output is not null && !exported ? Ui.Button(item.Remaining > 0 ? "Review Words" : "Inspect Timing", () => _ = studio.OpenTrackAsync(index)) : null),
                item.Error is { } error ? Ui.Text(error) : null,
                item is { State: "failedPrepare", Error: { } reason } && reason.Contains("artwork", StringComparison.OrdinalIgnoreCase) ? Ui.Button("Choose Artwork & Retry…", () =>
                {
                    if (Ui.PickFiles(this, "Choose artwork", Ui.Images).FirstOrDefault() is { } cover) _ = studio.RetryPreparationAsync(index, cover);
                }) : null,
                output is null ? null : Ui.Note(output),
                studio.ExportIndices.Contains(index) && studio.NeedsChoice(index) ? Ui.Field("Existing video", Ui.Choice([("", "Choose…"), ("keep", "Keep Both"), ("replace", "Replace"), ("skip", "Skip")],
                    studio.Choices.GetValueOrDefault(index, ""), choice =>
                    {
                        if (choice.Length == 0) studio.Choices.Remove(index); else studio.Choices[index] = choice;
                        Refresh();
                    })) : null,
                new Separator()), new Thickness(0, 0, 0, 6)));
        }
        return list;
    }

    private void Launch(string file)
    {
        try { Process.Start(new ProcessStartInfo(file) { UseShellExecute = true })?.Dispose(); }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or FileNotFoundException) { studio.Tell(error.Message); }
    }

    private void Reveal(string file)
    {
        try { Process.Start("explorer.exe", $"/select,\"{file}\"")?.Dispose(); }
        catch (System.ComponentModel.Win32Exception error) { studio.Tell(error.Message); }
    }
}
