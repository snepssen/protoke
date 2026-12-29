using System.Text.Json;

namespace Protoke.Engine;

public enum Stage { Media, Sync, Studio, Export }

/// <summary>Plays a prepared song. The window supplies one.</summary>
public interface IPlayback : IDisposable
{
    double Position { get; }
    bool Playing { get; }
    string? Error { get; }
    void Play();
    void Pause();
    void Seek(double seconds);
    void SetRate(double rate);
}

/// <summary>
/// The workspace's state and actions, without anything drawn. The window shows it and Protoke's engine does the work.
/// It belongs to one thread: everything is called there, and the events are raised there.
/// </summary>
public sealed partial class Studio : IAsyncDisposable
{
    /// <summary>Lists and limits that <c>api/defaults</c> describes, which are not settings.</summary>
    private static readonly HashSet<string> Catalogue =
    [
        "formats", "motionDefaults", "motionOptions", "engines", "separators", "facePlacements", "faceStyles", "faceExpressions",
        "faceDials", "facePlacementRatios", "visorProfiles", "directorProfiles", "fonts", "ffmpeg", "ffmpegHint",
        "automationPresets", "acousticPilotAvailable"
    ];

    private readonly CancellationTokenSource lifetime = new();
    private readonly Func<string, double, double, double, IPlayback> openAudio;
    private RenderService? service;
    private bool closed;

    /// <summary>The panes have to be drawn again.</summary>
    public event Action? Changed;
    /// <summary>Only the running job's line changed.</summary>
    public event Action? StatusChanged;
    /// <summary>What stands around the preview changed.</summary>
    public event Action? PreviewChanged;
    public event Action? Moved;
    public event Action<PreviewFrame>? FrameReady;
    /// <summary>These project files have to be pointed out before it opens.</summary>
    public event Action<string, MissingFile[]>? FilesMissing;
    /// <summary>These could be songs or stems. Somebody has to say which.</summary>
    public event Action<string[]>? ImportUnclear;

    /// <param name="openAudio">Opens a sound file, given its length, position and rate.</param>
    public Studio(Func<string, double, double, double, IPlayback> openAudio) => this.openAudio = openAudio;

    public RenderService Api => service ?? throw new StudioException("Protoke's engine is unavailable.");
    public bool Open => service is not null;
    public WindowRules Rules { get; private set; } = new([], [], [], [], [], [], [], [], []);
    public Settings Defaults { get; private set; } = [];
    public Settings Graphics { get; private set; } = [];
    public FacePreset[] Faces { get; set; } = [];
    public SavedPreset[] SavedLooks { get; set; } = [];
    public Settings Settings { get; private set; } = [];
    public string[] Equaliser { get; private set; } = [];

    public Stage Stage { get; private set; }
    public List<Song> Songs { get; } = [];
    public string? PreviewSong { get; set; }
    public Song? Previewed => Songs.Find(song => song.Audio == PreviewSong) ?? Songs.FirstOrDefault();
    /// <summary>Songs open with the look they were saved with, unless a saved look was chosen for them.</summary>
    public bool RestoresSavedLook { get; set; } = true;
    /// <summary>The open song still carries a retired musical preset.</summary>
    public bool OlderAutomation { get; private set; }

    public StudioJob? Job { get; private set; }
    public string? JobId { get; private set; }
    public StudioTrack? Track { get; private set; }
    public int TrackIndex { get; private set; }
    public Dictionary<int, string> Choices { get; } = [];
    public bool RetryExports { get; set; }
    public bool Busy { get; private set; }
    public bool Cancelling { get; private set; }
    public string? Notice { get; private set; }
    public bool NoticeIsProblem { get; private set; }
    private bool awaitingStatus;

    public double Duration => Track?.Summary.Duration ?? 0;
    public bool Ffmpeg => Defaults.Is("ffmpeg");
    public int Pending => Job?.Pending ?? 0;
    public bool Running => awaitingStatus || Job?.Running == true;
    public bool Locked => Busy || Running;
    public bool Editable => JobId is null;
    public bool CanPrepare => Ffmpeg && Songs.Count > 0 && Editable && !Busy && Songs.All(song => FileIssue(song) is null);
    private int[] InState(params string[] states) => Job is null ? [] : [.. Enumerable.Range(0, Job.Review.Length).Where(index => Job.Review[index]?.State is { } state && states.Contains(state))];
    /// <summary>What the next export draws. Once every song has its video, they may all get another one.</summary>
    public int[] ExportIndices => RetryExports ? InState("failedRender") : InState("ready") is { Length: > 0 } waiting ? waiting : Job?.Running == true ? [] : InState("exported", "skipped");
    /// <summary>Whether the next export makes videos again that are there already.</summary>
    public bool ExportsAgain => !RetryExports && ExportIndices is { Length: > 0 } songs && songs.All(index => Job?.Review[index]?.State is "exported" or "skipped");
    /// <summary>Where a song's video goes: the folder on screen, or beside the song.</summary>
    public string? OutputPath(int index)
    {
        if (Job?.Review[index]?.Output is not { } known) return null;
        var folder = Settings.Text("outputDir") ?? (index < Songs.Count ? Path.GetDirectoryName(Songs[index].Audio) : null);
        return folder is null ? known : Path.Combine(folder, Path.GetFileName(known));
    }
    public int ExportCount => ExportIndices.Count(index => Choices.GetValueOrDefault(index) != "skip");
    public bool HasConflicts => ExportIndices.Any(index => NeedsChoice(index) && !Choices.ContainsKey(index));

    public async Task StartAsync(string tool, string? renderer, IReadOnlyList<string> paths)
    {
        await RunAsync(async () =>
        {
            service = await RenderService.StartAsync(tool, lifetime.Token);
            Rules = await Api.RequestAsync<WindowRules>("window/rules");
            Defaults = await Api.RequestAsync<Settings>("api/defaults");
            Graphics = await OptionalAsync<Settings>("api/render-capabilities") ?? [];
            Faces = (await OptionalAsync<FaceCatalogue>("api/face/presets", new { }))?.Presets ?? [];
            SavedLooks = (await OptionalAsync<RenderStatistics>("api/stats"))?.Presets ?? [];
            Settings = new(Defaults.Where(item => !Catalogue.Contains(item.Key)));
            if (renderer is not null) Settings.Put("renderer", renderer);
            var motion = Defaults.Fields("motionDefaults") ?? [];
            motion.Put("lights", false);
            Settings.Put("motionControls", motion);
            Settings.Put("reuseJson", true);
            await RecolourAsync(new { settings = Settings });
        });
        if (Open && paths.Count > 0) await AddSongsAsync(paths);
    }

    private async Task<T?> OptionalAsync<T>(string path, object? body = null) where T : class
    {
        try { return await Api.RequestAsync<T>(path, body); }
        catch (Exception error) when (error is StudioException or JsonException) { return null; }
    }

    /// <summary>Runs one action at a time and shows what became of it.</summary>
    public async Task<bool> RunAsync(Func<Task> action)
    {
        if (Busy || closed) return false;
        Busy = true;
        Notice = null;
        Changed?.Invoke();
        try
        {
            await action();
            return true;
        }
        catch (Exception error) when (!closed && Expected(error))
        {
            Cancelling = false;
            (Notice, NoticeIsProblem) = (error.GetBaseException().Message, true);
            return false;
        }
        catch (OperationCanceledException) when (closed) { return false; }
        finally
        {
            Busy = false;
            if (!closed) Changed?.Invoke();
        }
    }

    public static bool Expected(Exception error) =>
        error is StudioException or JsonException or IOException or UnauthorizedAccessException or OperationCanceledException or InvalidOperationException;

    public void Tell(string? message, bool problem = true)
    {
        (Notice, NoticeIsProblem) = (message, problem);
        StatusChanged?.Invoke();
    }

    // Songs

    /// <summary>Audio files, folders of them, and saved projects.</summary>
    public async Task AddSongsAsync(IEnumerable<string> paths)
    {
        if (!Open) return;
        if (!Editable) { Tell("Start a new queue in Export before adding songs."); return; }
        FoundSongs? found = null;
        await RunAsync(async () =>
        {
            found = await Api.RequestAsync<FoundSongs>("window/open", new { paths = paths.Select(Path.GetFullPath).ToArray() });
            if (found.Songs is not null) Add(found.Songs);
        });
        if (found?.Unclear is { Length: > 0 } unclear) ImportUnclear?.Invoke(unclear);
        if (found is { Manifest: { } manifest, Missing: { } missing }) FilesMissing?.Invoke(manifest, missing);
    }

    private void Add(IEnumerable<Song> found)
    {
        foreach (var song in found)
            if (Songs.All(known => known.Audio != song.Audio)) Songs.Add(song.Discovered());
        Stage = Stage.Media;
    }

    public Task<ImportPlan> PlanImportAsync(IEnumerable<string> paths, string mode, string source) =>
        Api.RequestAsync<ImportPlan>("window/import-plan", new { paths = paths.Select(Path.GetFullPath).ToArray(), mode, source });
    public Task<ImportPlan> AddToImportAsync(ImportPlan import, IEnumerable<string> paths) =>
        Api.RequestAsync<ImportPlan>("window/import-plan", new { plan = import.Plan, paths = paths.Select(Path.GetFullPath).ToArray() });
    public Task<ImportPlan> AnswerImportAsync(ImportPlan import, bool together) => Api.RequestAsync<ImportPlan>("window/import-plan", new { plan = import.Plan, together });
    public Task<ImportPlan> CorrectImportAsync(ImportPlan import, string file, string? role = null, string? song = null) =>
        Api.RequestAsync<ImportPlan>("window/import-plan", new { plan = import.Plan, file, role, song });
    public async Task ImportAsync(ImportPlan import)
    {
        var found = await Api.RequestAsync<FoundSongs>("window/import-songs", new { plan = import.Plan });
        Add(found.Songs ?? []);
        Changed?.Invoke();
    }

    /// <summary>Artwork or lyrics that somebody chose for the song on screen.</summary>
    public void ChooseAsset(string asset, string path)
    {
        if (!Editable) return;
        if (Previewed is not { } song) { Tell("Add a song first."); return; }
        song.Choose(asset, path);
        Changed?.Invoke();
    }

    /// <summary>Points a project at a file that moved. Returns what is still missing.</summary>
    public async Task<MissingFile[]> LocateAsync(string manifest, string asset, string file) =>
        (await Api.RequestAsync<FoundSongs>("window/locate", new { manifest, asset, file })).Missing ?? [];

    public void Remove(Song song)
    {
        if (!Editable) return;
        Songs.Remove(song);
        Changed?.Invoke();
    }

    public string? FileIssue(Song song)
    {
        if (!File.Exists(song.Audio)) return "Audio file unavailable";
        if ((song.Cover ?? Settings.Text("cover")) is { } art && !File.Exists(art)) return "Artwork unavailable";
        return song.Lyrics is { } lyrics && !File.Exists(lyrics) ? "Lyric sheet unavailable" : null;
    }

    // Workspaces

    public bool CanOpen(Stage stage) => Open && !Locked && stage switch
    {
        Stage.Media => true,
        Stage.Sync => Track is not null,
        Stage.Studio => Songs.Count > 0,
        _ => Job is not null
    };

    public async Task ChangeStageAsync(Stage stage)
    {
        if (Stage == stage || !CanOpen(stage)) return;
        if (Stage == Stage.Sync && !await CommitTimingAsync()) return;
        Stage = stage;
        Changed?.Invoke();
    }

    public async Task ApplyLookAsync(Settings look)
    {
        if (Locked) return;
        // The musical presets in older looks are retired: nothing in the window could change them any more.
        foreach (var (key, value) in look) if (!key.StartsWith("automation", StringComparison.Ordinal)) Settings[key] = value;
        if (look.ContainsKey("automationPreset")) RestoresSavedLook = false;
        Settings.Put("extremeMode", false);
        if (Songs.Count > 0) Stage = Stage.Studio;
        Changed?.Invoke();
        if (Track is null) return;
        if (!LiveDirection.Matches(appliedDirection)) await RedirectAsync(regenerate: false);
        else SchedulePreview();
    }

    // The queue's job

    public Task PrepareAsync(bool recognise = true)
    {
        if (!CanPrepare) return Task.CompletedTask;
        var command = new Settings(Settings);
        command.Put("tracks", Songs.Select(song => new
        {
            audio = song.Audio, cover = song.Cover, lyrics = song.Lyrics, vocals = song.Vocals, lyricsText = song.LyricsText, face = song.Face, project = song.Project,
            stems = song.Stems, cleared = song.Cleared
        }));
        command.Put("interruptible", true);
        command.Put("visualOverride", !RestoresSavedLook);
        command.Put("recognise", recognise);
        return BeginAsync("prepare", command);
    }

    private async Task BeginAsync(string action, Settings command)
    {
        Playback?.Pause();
        var started = await RunAsync(async () =>
        {
            JobId = (await Api.RequestAsync<StudioJobId>($"api/studio/{action}", command)).JobId;
            awaitingStatus = true;
        });
        if (started) await FollowAsync();
    }

    /// <summary>Follows the job until it ends.</summary>
    public async Task FollowAsync()
    {
        if (JobId is not { } id) return;
        try
        {
            while (!closed)
            {
                var status = await Api.RequestAsync<StudioJob>($"api/status/{id}");
                if (JobId != id) return;
                var began = Job?.Running != true;
                (Job, awaitingStatus) = (status, false);
                if (!status.Running) break;
                if (began) Changed?.Invoke();
                else StatusChanged?.Invoke();
                await Task.Delay(350, lifetime.Token);
            }
        }
        catch (Exception error) when (Expected(error))
        {
            if (closed || JobId != id) return;
            awaitingStatus = false;
            Tell(error.GetBaseException().Message);
            Changed?.Invoke();
            return;
        }
        if (closed || Job is not { } job) return;
        Cancelling = false;
        // Uncertain words go to Sync first; otherwise the song is ready for the creative stage.
        if (job.Status == "review" && (NextPending(-1) ?? First(job, "ready")) is { } next)
            await OpenTrackAsync(next, Pending > 0 ? Stage.Sync : Stage.Studio);
        else Stage = job.Rendering == true || job.Preparing != true ? Stage.Export : Stage.Media;
        Changed?.Invoke();
    }

    private static int? First(StudioJob job, string state) => Array.FindIndex(job.Review, item => item?.State == state) is >= 0 and var index ? index : null;

    public int? NextPending(int after)
    {
        if (Job is null) return null;
        var pending = Enumerable.Range(0, Job.Review.Length).Where(index => Job.Review[index]?.Remaining > 0).ToArray();
        return pending.Length == 0 ? null : pending.Cast<int?>().FirstOrDefault(index => index > after) ?? pending[0];
    }

    public async Task CancelAsync()
    {
        if (JobId is null || Cancelling) return;
        Cancelling = true;
        StatusChanged?.Invoke();
        try { await Api.RequestAsync<StudioJobId>("api/studio/cancel", new { jobId = JobId }); }
        catch (Exception error) when (Expected(error))
        {
            Cancelling = false;
            if (!closed) Tell(error.GetBaseException().Message);
        }
    }

    public Task RetryPreparationAsync(int? index = null, string? cover = null)
    {
        if (JobId is null) return Task.CompletedTask;
        var command = Settings.Only(["engine", "mwCmd", "reuseJson"]);
        command.Put("jobId", JobId);
        command.Put("track", index);
        command.Put("cover", cover);
        if (cover is not null && index is { } song && song < Songs.Count) Songs[song].Choose("cover", cover);
        return BeginAsync("retry-prepare", command);
    }

    public async Task ResetAsync(bool keepSongs)
    {
        if (JobId is not { } id || Running) return;
        await RunAsync(async () =>
        {
            // A queue that is gone already must not hold the window.
            await OptionalAsync<Settings>("api/studio/discard", new { jobId = id });
            LeaveTrack();
            (Job, JobId, RetryExports, Stage) = (null, null, false, Stage.Media);
            Choices.Clear();
            if (keepSongs) return;
            Songs.Clear();
            RestoresSavedLook = true;
        });
    }

    // The open song

    public Settings TrackCommand()
    {
        var command = new Settings();
        command.Put("jobId", JobId);
        command.Put("track", TrackIndex);
        return command;
    }

    /// <summary>Opens a prepared song with its own look. The song left behind keeps its edits.</summary>
    public async Task OpenTrackAsync(int index, Stage reveal = Stage.Sync)
    {
        if (JobId is not { } id || Busy || !TimingIsValid()) return;
        Playback?.Pause();
        await SettleDirectionAsync();
        var opened = await RunAsync(async () =>
        {
            if (EditedWordCommand() is { } edit) await Api.RequestAsync<StudioTrack>("api/studio/word", edit);
            if (Track is not null) await Api.RequestAsync<Settings>("api/studio/look", TrackCommand().With(LiveCommand()));
            var track = await Api.RequestAsync<StudioTrack>($"api/studio/{id}/{index}/track");
            var status = await Api.RequestAsync<StudioJob>($"api/status/{id}");
            LeaveTrack();
            (Job, TrackIndex) = (status, index);
            LiveIntensity = track.Settings.Number("automationIntensity") ?? 1;
            OlderAutomation = EffectRules.HasOlderAutomation(track.Settings);
            foreach (var key in Rules.Song) Settings.Put(key, track.Settings.Find(key));
            (appliedLook, appliedDirection) = (LiveLook, LiveDirection);
            Vocals = track.VocalPreview && Vocals;
            (Cursor, TimelineCentre) = (0, 0);
            UpdateTrack(track, keepsWave: false, centre: true);
            Stage = reveal;
            await RecolourAsync(new { settings = Settings });
        });
        if (!opened) return;
        await ReplaceAudioAsync();
        await RefreshPreviewAsync();
    }

    private void LeaveTrack()
    {
        Playback?.Dispose();
        Playback = null;
        ClosePreview();
        (Track, Timing, savedTiming, entries) = (null, null, null, null);
        (PreviewIssue, PreviewFallback, DirectorSummary) = (null, null, null);
    }

    // Export

    public bool NeedsChoice(int index) => OutputPath(index) is { } output && (File.Exists(output) || Directory.Exists(output) || new FileInfo(output).LinkTarget is not null);

    public async Task ExportAsync()
    {
        if (JobId is null || ExportIndices.Length == 0 || HasConflicts || Busy) return;
        await SettleDirectionAsync();
        var command = new Settings();
        // The look on screen, whether or not its preview has been drawn.
        if (Track is not null) command = TrackCommand().With(LiveCommand());
        command.Put("jobId", JobId);
        command.Put("protectOutputs", true);
        command.Put("outputs", ExportIndices.Where(Choices.ContainsKey).ToDictionary(index => index.ToString(), index => Choices[index]));
        command.Put("retryFailed", RetryExports);
        command.Put("outputDir", Settings.Text("outputDir"));
        command.Put("again", ExportsAgain);
        command.Put("renderer", Settings.Text("renderer") ?? "automatic");
        RetryExports = false;
        Choices.Clear();
        await BeginAsync("render", command);
    }

    public Task<bool> SaveProjectAsync(string destination, bool embed, bool evidence) => RunAsync(async () =>
    {
        if (Track is null) return;
        await SettleDirectionAsync();
        // The project keeps the word being timed and the look on screen, drawn or not.
        if (EditedWordCommand() is { } edit) UpdateTrack(await Api.RequestAsync<StudioTrack>("api/studio/word", edit), keepsWave: true, centre: false);
        var command = TrackCommand().With(LiveCommand());
        command.Put("destination", destination);
        command.Put("referenceMedia", !embed);
        command.Put("includeEvidence", evidence);
        await Api.RequestAsync<Settings>("api/studio/project-save", command);
        (Notice, NoticeIsProblem) = ($"Project saved to {destination}", false);
    });

    public async ValueTask DisposeAsync()
    {
        if (closed) return;
        closed = true;
        Playback?.Dispose();
        ClosePreview();
        // The engine ends with this window, and stops what still runs. Waiting requests end with it.
        lifetime.Cancel();
        if (service is not null) await service.DisposeAsync();
    }
}
