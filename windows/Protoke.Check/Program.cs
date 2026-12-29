// The Windows window's own workspace code against a real engine, without the window.
//
//     dotnet run --project windows/Protoke.Check -- PROTOKE_TOOL PROJECT_FOLDER WORK_FOLDER
//
// It opens a copy of the saved project, or of a folder with a timed song, edits, saves, reopens and exports it. It runs on any system the engine runs on.
using System.Collections.Concurrent;
using System.Diagnostics;
using Protoke.Engine;

var (tool, source, work) = (Path.GetFullPath(args[0]), Path.GetFullPath(args[1]), Directory.CreateDirectory(args[2]).FullName);
var context = new OneThread();
SynchronizationContext.SetSynchronizationContext(context);
var failures = 0;
var run = Check();
_ = run.ContinueWith(_ => context.Finish(), TaskScheduler.Default);
context.Run();
await run;
Console.WriteLine(failures == 0 ? "Every step passed." : $"{failures} step(s) failed.");
return failures == 0 ? 0 : 1;

void Step(string name, bool passed, string detail = "")
{
    if (!passed) failures++;
    Console.WriteLine($"{(passed ? "ok  " : "FAIL")}  {name}{(detail.Length > 0 ? " · " + detail : "")}");
}

async Task Check()
{
    PreviewFrame? frame = null;
    var frames = 0;
    var players = new List<Silent>();
    string? manifest = null;
    MissingFile[] missing = [];

    Studio Make()
    {
        var made = new Studio((file, length, position, rate) =>
        {
            var player = new Silent(file, length, position);
            players.Add(player);
            return player;
        });
        made.FrameReady += drawn => (frame, frames) = (drawn, frames + 1);
        made.FilesMissing += (path, files) => (manifest, missing) = (path, files);
        return made;
    }

    async Task<bool> Until(Func<bool> done, double seconds = 15)
    {
        var clock = Stopwatch.StartNew();
        while (!done() && clock.Elapsed.TotalSeconds < seconds) await Task.Delay(20);
        return done();
    }

    async Task<bool> Redrawn(Studio studio, Func<Task> change)
    {
        await Until(() => !studio.PreviewBusy);
        await Task.Delay(100);
        var before = frames;
        await change();
        return await Until(() => frames > before && !studio.PreviewBusy);
    }

    var song = Path.Combine(work, "Ein Lied – 歌");
    if (Directory.Exists(song)) throw new InvalidOperationException("Choose an empty work folder.");
    Copy(source, song);

    var studio = Make();
    var opening = Stopwatch.StartNew();
    // A folder that is not a saved project can hold stems beside the song: open the one that has words.
    var timed = Directory.GetFiles(song, "*.words.json").Select(file => file[..^".words.json".Length] + ".wav").FirstOrDefault(File.Exists);
    await studio.StartAsync(tool, null, [File.Exists(Path.Combine(song, "Protoke.project.json")) || timed is null ? song : timed]);
    Step("Start and find the project", studio.Open && studio.Songs.Count == 1, $"{opening.Elapsed.TotalSeconds:0.00} s · {studio.Songs.Count} song(s) · {studio.Notice}");
    Step("Prepare is offered", studio.CanPrepare, studio.Defaults.Text("ffmpegHint") ?? "");
    await studio.PrepareAsync();
    Step("Open the prepared song", studio.Track is not null && studio.Job?.Status == "review", $"{studio.Job?.Status} · {studio.Track?.Words.Length} words · {studio.Notice}");
    if (studio.Track is null) return;
    Step("The song can be played", players.Count == 1 && File.Exists(players[0].File));
    Step("A live picture is drawn", await Until(() => frame is not null || studio.PreviewFallback is not null) && frame is not null && Varied(frame), studio.PreviewFallback ?? $"{frame?.Width}×{frame?.Height}, {frame?.Milliseconds:0.0} ms");

    var before = frame;
    Step("Another line count is drawn", await Redrawn(studio, () => { studio.Set("lineCount", studio.Settings.Number("lineCount") == 1 ? 2 : 1); return Task.CompletedTask; }));
    Step("Fixed Focus is drawn", await Redrawn(studio, () => { studio.Set("lyricDisplay", "focus"); return Task.CompletedTask; }));
    var from = new Settings(studio.Settings);
    var taken = FocusPlacement.At(.3, .74, from);
    Step("Its text can be dragged", taken == FocusPlacement.Handle.Active && FocusPlacement.At(.7, .74, from) == FocusPlacement.Handle.Next
        && await Redrawn(studio, () => { foreach (var (key, value) in FocusPlacement.Moved(taken, from, .1, -.245)) studio.Set(key, value); return Task.CompletedTask; })
        && Math.Abs(studio.Settings.Number("focusX")!.Value - .4) < .0011 && studio.Settings.Number("focusY") == .5, $"{studio.Settings.Number("focusX")}, {studio.Settings.Number("focusY")}");
    Step("A palette is drawn", await Redrawn(studio, () => studio.SelectPaletteAsync("rave")) && studio.Settings.Text("accent") == "#40FFD7" && studio.Equaliser.Length == 5);
    Step("Seeking is drawn", await Redrawn(studio, () => { studio.Scrub(studio.Duration / 2, centre: true); return Task.CompletedTask; }) && !frame!.Pixels.AsSpan().SequenceEqual(before!.Pixels));
    studio.TogglePlayback();
    var moved = frames;
    for (var tick = 0; tick < 20; tick++) { studio.Tick(); await Task.Delay(30); }
    studio.TogglePlayback();
    Step("Playing draws and pausing stops", frames > moved + 2 && studio.Playback?.Playing == false, $"{frames - moved} pictures");
    await Task.Delay(200);
    moved = frames;
    await Task.Delay(300);
    Step("Nothing is drawn while paused", frames == moved);

    studio.Set("director", true);
    await Until(() => !studio.Directing && !studio.PreviewBusy);
    await studio.RedirectAsync();
    var seed = studio.Settings.Number("directorSeed");
    await studio.RedirectAsync();
    Step("Regenerate takes a new seed", seed is not null && seed != studio.Settings.Number("directorSeed") && studio.DirectorSummary?.Length > 0, studio.DirectorSummary ?? "");
    await studio.SelectDirectorProfileAsync("gentle");
    Step("A director profile sets its axes", studio.Settings.Text("directorAesthetic") == "lovely");

    foreach (var mode in new[] { "word", "syllable", "adaptive" })
    {
        var times = studio.Track.Words.Select(word => (word.Start, word.End)).ToArray();
        await studio.SetPresentationAsync(mode);
        Step($"Highlight by {mode} without moving words", studio.Track.Words.Select(word => (word.Start, word.End)).SequenceEqual(times), studio.Notice ?? "");
    }

    var chosen = Enumerable.Range(0, studio.Track.Words.Length).First(index => index != studio.Track.Focus?.Index);
    await studio.SelectWordAsync(chosen);
    for (var next = chosen + 1; next < studio.Track.Words.Length && studio.Track.Focus is not { High: var high, Low: var low } | studio.Track.Focus?.High - studio.Track.Focus?.Low < .2; next++) await studio.SelectWordAsync(next);
    var focus = studio.Track.Focus!;
    await studio.ChangeStageAsync(Stage.Sync);
    studio.EnterTiming("nonsense", "1");
    await studio.ChangeStageAsync(Stage.Studio);
    Step("A time that is not one is refused", studio.Stage == Stage.Sync && studio.NoticeIsProblem, studio.Notice ?? "");
    var edited = new WordTiming(focus.Low + .02, focus.Low + .12);
    studio.MoveWord(edited);
    studio.Set("compositionMode", "artwork");
    var saved = Path.Combine(work, "Saved project");
    Step("Save the project with the word and look on screen", await studio.SaveProjectAsync(saved, embed: true, evidence: false) && File.Exists(Path.Combine(saved, "Protoke.project.json")), studio.Notice ?? "");
    var kept = new Settings(studio.Settings);
    await studio.DisposeAsync();
    Step("Closing ends the engine and the picture", players.All(player => player.Closed));

    // One file of the saved project has moved.
    var stray = Directory.CreateDirectory(Path.Combine(work, "Elsewhere")).FullName;
    var master = Directory.GetFiles(saved).First(file => Path.GetExtension(file) is ".wav" or ".mp3" or ".m4a" or ".flac");
    File.Move(master, Path.Combine(stray, Path.GetFileName(master)));
    studio = Make();
    await studio.StartAsync(tool, null, [saved]);
    Step("A moved file is asked for", manifest is not null && missing.Length == 1 && studio.Songs.Count == 0, string.Join(", ", missing.Select(file => file.Title)));
    if (manifest is not null)
    {
        Step("Locating it completes the project", (await studio.LocateAsync(manifest, missing[0].Id, Path.Combine(stray, Path.GetFileName(master)))).Length == 0);
        await studio.AddSongsAsync([saved]);
    }
    await studio.PrepareAsync();
    var word = studio.Track?.Words[focus.Index];
    Step("The corrected word is kept", word is not null && Math.Abs(word.Start - edited.Start) < .0011 && Math.Abs(word.End - edited.End) < .0011, $"{word?.Start:0.000}–{word?.End:0.000} · {studio.Notice}");
    var differs = new[] { "lyricDisplay", "focusX", "focusY", "focusWidth", "focusNextPlace", "focusNextY", "lineCount", "accent", "lyricPalette", "directorSeed", "directorAesthetic", "compositionMode", "faceDials", "faceExpression" }.Where(key => !studio.Settings.Same(key, kept.Find(key))).ToArray();
    Step("The look and seed are kept", studio.Track is not null && differs.Length == 0, string.Join(", ", differs));

    var stopping = studio.ExportAsync();
    await Until(() => studio.Job is { Running: true, Progress: > .05 });
    await studio.CancelAsync();
    await stopping;
    var output = studio.Job?.Review[0]?.Output;
    Step("Stopping an export publishes nothing", studio.Job?.Status == "cancelled" && output is not null && !File.Exists(output), studio.Job?.Status ?? "");
    await studio.ExportAsync();
    Step("Export after stopping", studio.Job?.Status == "done" && File.Exists(output), $"{studio.Job?.Status} · {studio.Job?.Errors.FirstOrDefault()} {studio.Notice}");
    var state = await studio.Api.RequestAsync<Settings>("api/implementations");
    var python = (state.Fields("parts") ?? []).Where(part => Settings.From(part.Value)?.Keys.Contains("python") == true).Select(part => part.Key).ToArray();
    Step("Everything ran in the native engine", python.Length == 0 && state.Fields("parts")?.Count > 0, string.Join(", ", python));
    await studio.ResetAsync(keepSongs: false);
    Step("A new queue starts empty", studio.Songs.Count == 0 && studio.Editable && studio.Stage == Stage.Media);

    // Two songs' stems in one folder: asked about, grouped, corrected and added with what lies beside them.
    var folder = Directory.CreateDirectory(Path.Combine(work, "Stems")).FullName;
    foreach (var name in new[] { "One (Lead Vocals)", "One (Drums)", "One", "Two (Lead Vocals)", "Two (Strange)" }) Tone(Path.Combine(folder, name + ".wav"), name.EndsWith("Drums)") ? 110 : 220);
    File.WriteAllText(Path.Combine(folder, "One.md"), "One written line");
    string[]? unclear = null;
    studio.ImportUnclear += paths => unclear = paths;
    await studio.AddSongsAsync([folder]);
    Step("A folder of files is asked about", unclear is [var asked] && Path.GetFullPath(asked) == folder && studio.Songs.Count == 0, string.Join(" · ", unclear ?? []));
    var import = await studio.PlanImportAsync([folder], "batch", "stems");
    string Role(string name) => import.Files.First(file => Path.GetFileNameWithoutExtension(file.Path) == name).Role;
    Step("Stems are grouped into songs", !import.CanImport && import.Songs.Length == 3 && Role("One (Drums)") == "drums" && Role("One") == "master", string.Join(" · ", import.Songs.Select(song => song.Name)));
    var strange = import.Files.First(file => file.Path.Contains("Strange")).Path;
    import = await studio.CorrectImportAsync(import, strange, role: "other");
    import = await studio.CorrectImportAsync(import, strange, song: "Two");
    Step("A part can be corrected", import.CanImport && import.Songs.Length == 2 && import.Files.First(file => file.Path == strange) is { Role: "other", Song: "Two" }, string.Join(" · ", import.Problems));
    await studio.ImportAsync(import);
    var first = studio.Songs.FirstOrDefault();
    Step("Songs come with their stems and lyrics", studio.Songs.Count == 2 && first!.Stems.Length == 2 && first.IsFound("lyrics") && studio.Songs[1].Notes.Length > 0, string.Join(" · ", studio.Songs.SelectMany(song => song.Notes)));
    first?.Choose("lyrics", null);
    Step("Found lyrics can be taken away", first is { Lyrics: null, Cleared: ["lyrics"] });
    await studio.DisposeAsync();
}

static void Tone(string path, double pitch)
{
    const int rate = 22050, count = rate * 2;
    using var file = new BinaryWriter(File.Create(path));
    file.Write("RIFF"u8); file.Write(36 + count * 2); file.Write("WAVEfmt "u8); file.Write(16); file.Write((short)1); file.Write((short)1);
    file.Write(rate); file.Write(rate * 2); file.Write((short)2); file.Write((short)16); file.Write("data"u8); file.Write(count * 2);
    for (var index = 0; index < count; index++) file.Write((short)(9000 * Math.Sin(index * pitch * 2 * Math.PI / rate) * (index % (rate / 2) < rate / 4 ? 1 : .1)));
}

static bool Varied(PreviewFrame frame) => frame.Pixels.Chunk(4).Select(pixel => BitConverter.ToInt32(pixel)).Distinct().Take(20).Count() == 20;

static void Copy(string from, string to)
{
    Directory.CreateDirectory(to);
    foreach (var file in Directory.GetFiles(from)) File.Copy(file, Path.Combine(to, Path.GetFileName(file)));
    foreach (var folder in Directory.GetDirectories(from)) Copy(folder, Path.Combine(to, Path.GetFileName(folder)));
}

/// <summary>Stands in for the sound card: time passes, nothing is heard.</summary>
internal sealed class Silent(string file, double length, double position) : IPlayback
{
    private readonly Stopwatch clock = new();
    private double from = position;
    public string File { get; } = file;
    public bool Closed { get; private set; }
    public double Position => Math.Min(length, from + clock.Elapsed.TotalSeconds);
    public bool Playing => clock.IsRunning;
    public string? Error => null;
    public void Play() => clock.Start();
    public void Pause() => clock.Stop();
    public void Seek(double seconds) { from = seconds; if (clock.IsRunning) clock.Restart(); else clock.Reset(); }
    public void SetRate(double rate) { }
    public void Dispose() { clock.Stop(); Closed = true; }
}

/// <summary>Runs everything on one thread, as a window does.</summary>
internal sealed class OneThread : SynchronizationContext
{
    private readonly BlockingCollection<(SendOrPostCallback, object?)> queue = [];
    public override void Post(SendOrPostCallback action, object? state) { if (!queue.IsAddingCompleted) queue.Add((action, state)); }
    public void Finish() => queue.CompleteAdding();
    public void Run() { foreach (var (action, state) in queue.GetConsumingEnumerable()) action(state); }
}
