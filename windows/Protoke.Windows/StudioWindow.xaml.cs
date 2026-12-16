using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StudioWindow : Window
{
    private enum Stage { Files, Look, Sync, Review }

    private const string AudioFilter = "Audio|*.wav;*.mp3;*.m4a;*.flac;*.aiff;*.aif;*.ogg";
    private const string ImageFilter = "Artwork|*.png;*.jpg;*.jpeg;*.webp;*.tif;*.tiff";
    private const string LyricsFilter = "Lyrics|*.md;*.txt;*.rtf";
    private static readonly HashSet<string> AudioTypes = new(StringComparer.OrdinalIgnoreCase)
        { ".wav", ".mp3", ".m4a", ".flac", ".aiff", ".aif", ".ogg" };

    private readonly ObservableCollection<Song> songs = new();
    private readonly CancellationTokenSource lifetime = new();
    private readonly string[] initialAudio;
    private readonly Dictionary<int, string> outputPolicies = new();
    private RenderService? service;
    private RenderService Api => service ?? throw new StudioException("The render engine is unavailable.");
    private StudioDefaults? defaults;
    private Stage stage;
    private StudioJob? job;
    private string? jobId;
    private string? fallbackCover;
    private string? outputDirectory;
    private bool working;
    private bool stopping;
    private bool shuttingDown;
    private bool readyToClose;
    private bool awaitingStatus;
    private bool Editable => jobId is null;
    private bool Running => awaitingStatus || job?.Running == true;
    private bool CanEditFiles => service != null && Editable && !working && !Running;

    public StudioWindow(string[] audio)
    {
        initialAudio = audio;
        InitializeComponent();
        Queue.ItemsSource = songs;
        ConnectTimeline();
        UpdateUi();
    }

    private async void WindowLoaded(object sender, RoutedEventArgs e)
    {
        Loaded -= WindowLoaded;
        await RunAsync(async () =>
        {
            Notice.Text = "Starting the local render engine…";
            service = await RenderService.StartAsync(RenderService.FindBackend(), lifetime.Token);
            defaults = await Api.RequestAsync<StudioDefaults>("api/defaults");
            FormatPicker.SelectedValue = defaults.Format;
            SizePicker.SelectedValue = defaults.SizeMode;
            EqualiserPicker.SelectedValue = defaults.Waveform;
            Typeface.Text = defaults.Font;
            EnginePicker.ItemsSource = new[] { new EngineOption("auto", "Automatic", true) }
                .Concat(defaults.Engines.Where(engine => engine.Available)).ToArray();
            EnginePicker.SelectedValue = defaults.Engine;
            EngineHint.Text = defaults.Engines.Any(engine => engine.Available)
                ? "Automatic uses the first available engine."
                : "No transcription engine is available. You can reuse existing timed transcripts.";
            SeparateVocals.IsChecked = defaults.SeparateVocals;
            InitializeLook(defaults);
            var gpu = await Api.RequestAsync<RenderCapabilities>("api/render-capabilities");
            RendererHint.Text = gpu.Ready && gpu.Renderer is { } device
                ? $"{device.Backend} · {device.Name}" + (device.Software ? " · software Vulkan" : "")
                : gpu.Problem ?? gpu.Backend;
            if (initialAudio.Length != 0)
                await AddPathsAsync(initialAudio.Select(Path.GetFullPath));
            Notice.Text = defaults.Ffmpeg ? "" : defaults.FfmpegHint;
        });

    }

    private async Task RunAsync(Func<Task> action, bool allowRunning = false)
    {
        if (working || shuttingDown || (Running && !allowRunning))
            return;

        working = true;
        Notice.Text = "";
        UpdateUi();
        try { await action(); }
        catch (OperationCanceledException) when (shuttingDown) { }
        catch (Exception error) { if (!shuttingDown) Notice.Text = error.GetBaseException().Message; }
        finally
        {
            working = false;
            if (!shuttingDown) UpdateUi();
        }
    }

    private async void WindowClosing(object? sender, CancelEventArgs e)
    {
        if (readyToClose)
            return;
        e.Cancel = true;
        if (shuttingDown)
            return;
        shuttingDown = true;
        IsEnabled = false;
        lifetime.Cancel();
        CloseAudio();
        try { if (service != null) await service.DisposeAsync(); }
        finally
        {
            readyToClose = true;
            // Do not re-enter Closing in the original event, even when there was no service yet.
            await Dispatcher.InvokeAsync(Close, System.Windows.Threading.DispatcherPriority.Background);
        }
    }

    private async void Navigate(object sender, RoutedEventArgs e)
    {
        if (!Enum.TryParse<Stage>(((Button)sender).Tag as string, out var destination) || stage == destination)
            return;
        await RunAsync(async () =>
        {
            PausePlayback();
            if (stage == Stage.Sync)
                await PersistWordAsync(advance: false, untimed: false, onlyIfChanged: true);
            if (stage == Stage.Sync) CloseLivePreview();
            stage = destination;
            if (destination == Stage.Review) PopulateReview();
        });
    }

    private void UpdateUi()
    {
        FilesPage.Visibility = Visible(stage == Stage.Files);
        LookPage.Visibility = Visible(stage == Stage.Look);
        SyncPage.Visibility = Visible(stage == Stage.Sync);
        ReviewPage.Visibility = Visible(stage == Stage.Review);

        var navigation = service != null && !working && !Running;
        FilesTab.IsEnabled = navigation && stage != Stage.Files;
        LookTab.IsEnabled = navigation && songs.Count > 0 && stage != Stage.Look;
        SyncTab.IsEnabled = navigation && track != null && stage != Stage.Sync;
        ReviewTab.IsEnabled = navigation && jobId != null && stage != Stage.Review;
        StatsButton.IsEnabled = navigation;
        ContinueButton.IsEnabled = navigation && songs.Count > 0;
        Queue.IsEnabled = CanEditFiles;
        AddAudioButton.IsEnabled = AddFolderButton.IsEnabled = CanEditFiles;
        FallbackButton.IsEnabled = OutputButton.IsEnabled = CanEditFiles;
        EditQueueButton.Visibility = Visible(!Editable);
        LookSettings.IsEnabled = CanEditFiles;
        ProcessButton.IsEnabled = CanEditFiles && defaults?.Ffmpeg == true && songs.Count > 0;
        UpdateLookActions();
        Pages.IsEnabled = !working && !Running;
        JobPanel.Visibility = Visible(Running);
        StopButton.Content = job?.Rendering == true ? "Stop Render" : "Stop Processing";
        StopButton.IsEnabled = Running && !stopping && job?.CancelRequested != true;
        RefreshButton.Visibility = Visible(Running && !working);
        UpdateSyncButtons();
    }

    private static Visibility Visible(bool show) => show ? Visibility.Visible : Visibility.Collapsed;

    private async void AddAudio(object sender, RoutedEventArgs e)
    {
        if (!CanEditFiles)
            return;
        var dialog = new OpenFileDialog { Filter = AudioFilter, Multiselect = true };
        if (dialog.ShowDialog(this) == true)
            await RunAsync(() => AddPathsAsync(dialog.FileNames));
    }

    private async void AddFolder(object sender, RoutedEventArgs e)
    {
        if (!CanEditFiles)
            return;
        var dialog = new OpenFolderDialog { Title = "Choose a folder of songs" };
        if (dialog.ShowDialog(this) != true)
            return;
        await RunAsync(async () =>
        {
            var result = await Api.RequestAsync<ExpandedPaths>("api/expand", new { path = dialog.FolderName, kind = "audioFolder" });
            if (result.Paths.Length == 0)
                throw new StudioException(result.Error ?? "The folder has no supported audio.");
            await AddPathsAsync(result.Paths);
        });
    }

    private async Task AddPathsAsync(IEnumerable<string> selected)
    {
        var seen = songs.Select(song => song.Audio).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var paths = selected.Where(path => AudioTypes.Contains(Path.GetExtension(path)) && File.Exists(path) && seen.Add(path)).ToArray();
        if (paths.Length == 0)
        {
            Notice.Text = "No new supported audio files were found.";
            return;
        }

        var assets = await Api.RequestAsync<Assets>("api/assets", new { files = paths });
        foreach (var song in assets.Items)
            songs.Add(song);
    }

    private void RemoveSong(object sender, RoutedEventArgs e)
    {
        if (CanEditFiles && ((Button)sender).Tag is Song song)
            songs.Remove(song);
        UpdateUi();
    }

    private void SongArtwork(object sender, RoutedEventArgs e) => ChooseAttachment(sender, artwork: true);
    private void SongLyrics(object sender, RoutedEventArgs e) => ChooseAttachment(sender, artwork: false);
    private void ClearArtwork(object sender, RoutedEventArgs e) => SetAttachment(sender, null, artwork: true);
    private void ClearLyrics(object sender, RoutedEventArgs e) => SetAttachment(sender, null, artwork: false);

    private void ChooseAttachment(object sender, bool artwork)
    {
        if (CanEditFiles && PickFile(artwork ? ImageFilter : LyricsFilter) is { } path)
            SetAttachment(sender, path, artwork);
    }

    private void SetAttachment(object source, string? path, bool artwork)
    {
        if (!CanEditFiles || ((Button)source).Tag is not Song song)
            return;
        if (artwork) song.Cover = path;
        else song.Lyrics = path;
        Queue.Items.Refresh();
    }

    private string? PickFile(string filter)
    {
        var dialog = new OpenFileDialog { Filter = filter };
        return dialog.ShowDialog(this) == true ? dialog.FileName : null;
    }

    private void SharedAsset(object sender, RoutedEventArgs e)
    {
        if (!CanEditFiles)
            return;
        if (((Button)sender).Tag is "cover")
        {
            if (fallbackCover != null)
                fallbackCover = null;
            else
                fallbackCover = PickFile(ImageFilter);
            FallbackButton.Content = fallbackCover is null ? "Choose fallback artwork…" : $"Clear fallback ({Path.GetFileName(fallbackCover)})";
        }
        else
        {
            if (outputDirectory != null)
                outputDirectory = null;
            else
            {
                var dialog = new OpenFolderDialog { Title = "Choose an export folder" };
                if (dialog.ShowDialog(this) == true)
                    outputDirectory = dialog.FolderName;
            }

            OutputButton.Content = outputDirectory is null ? "Choose export folder…" : $"Use song folders instead of {Path.GetFileName(outputDirectory)}";
            OutputButton.ToolTip = outputDirectory ?? "Exports go beside each song by default.";
        }
    }

    private async void PrepareQueue(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            if (!Editable || defaults == null || !defaults.Ffmpeg)
                return;
            var missing = songs.FirstOrDefault(song => !File.Exists(song.Cover ?? fallbackCover));
            if (missing != null)
                throw new StudioException($"Choose artwork for {missing.Name} in Files.");

            var look = ReadLook(songs.ToArray()) with { Recognise = SkipWrittenLyrics.IsChecked != true };
            var response = await Api.RequestAsync<StudioJobId>("api/studio/prepare", look);
            jobId = response.JobId;
            stage = Stage.Sync;
            await MonitorJobAsync();
        });
    }

    private async Task MonitorJobAsync()
    {
        var id = jobId ?? throw new StudioException("Prepare a queue first.");
        awaitingStatus = true;
        JobMessage.Text = "Checking render status…";
        UpdateUi();
        do
        {
            job = await Api.RequestAsync<StudioJob>($"api/status/{id}");
            awaitingStatus = false;
            var total = Math.Max(1, job.Review.Length);
            JobProgress.Value = Math.Clamp((job.ItemIndex + job.Progress) / total, 0, 1);
            JobMessage.Text = $"{job.Stage} · Song {job.ItemIndex + 1} of {total} · {job.Current}";
            JobLog.Text = string.Join(Environment.NewLine, job.Log.TakeLast(3));
            UpdateUi();
            if (job.Running) await Task.Delay(350, lifetime.Token);
        } while (job.Running);

        if (job.Status == "review" && PendingSong(0) is { } next)
            await OpenTrackAsync(next);
        else
        {
            stage = Stage.Review;
            PopulateReview();
        }

        if (job.Status == "cancelled") Notice.Text = "Export stopped. Completed videos were kept.";
        if (job.Status == "prepareCancelled") Notice.Text = "Processing stopped. You can resume the queue.";
    }

    private async void StopJob(object sender, RoutedEventArgs e)
    {
        if (stopping || !Running || jobId is null)
            return;
        stopping = true;
        UpdateUi();
        try { await Api.RequestAsync<StudioJobId>("api/studio/cancel", new { jobId }); }
        catch (OperationCanceledException) when (shuttingDown) { }
        catch (Exception error) { if (!shuttingDown) Notice.Text = error.GetBaseException().Message; }
        finally
        {
            stopping = false;
            if (!shuttingDown) UpdateUi();
        }
    }

    private async void RefreshJob(object sender, RoutedEventArgs e) => await RunAsync(MonitorJobAsync, allowRunning: true);

    private async void EditQueue(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            if (jobId is null)
                return;
            CloseAudio();
            await Api.RequestAsync<JsonElement>("api/studio/discard", new { jobId });
            jobId = null;
            job = null;
            track = null;
            outputPolicies.Clear();
            stage = Stage.Files;
        });
    }

    private async void RetryPrepare(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            PausePlayback();
            await Api.RequestAsync<StudioJobId>("api/studio/retry-prepare", new { jobId });
            await MonitorJobAsync();
        });
    }

    private void PopulateReview()
    {
        foreach (var previous in ReviewRows.Items.OfType<ReviewRow>())
            outputPolicies[previous.Index] = previous.Policy;
        var rows = job?.Review.Select((summary, index) => summary is null ? null :
            new ReviewRow(index, summary) { Policy = outputPolicies.GetValueOrDefault(index) ?? "" })
            .OfType<ReviewRow>().ToArray() ?? [];
        ReviewRows.ItemsSource = rows;
        var pending = job?.Pending ?? 0;
        ReviewHint.Text = pending > 0 ? $"{pending} word(s) use untimed display. Review is optional."
            : "Check the output paths and choose how to handle any existing videos.";
        ExportReady.Visibility = Visible(rows.Any(row => row.Summary.State == "ready"));
        RetryExports.Visibility = Visible(rows.Any(row => row.Summary.State == "failedRender"));
        ExportReady.IsEnabled = RetryExports.IsEnabled = true;
        RetryPrep.Visibility = Visible(rows.Any(row => row.Summary.State is "queued" or "failedPrepare"));
    }

    private async void Export(object sender, RoutedEventArgs e) => await ExportAsync(retryFailed: false);
    private async void RetryExport(object sender, RoutedEventArgs e) => await ExportAsync(retryFailed: true);

    private Task ExportAsync(bool retryFailed) => RunAsync(async () =>
    {
        var targeted = ReviewRows.Items.OfType<ReviewRow>().Where(row =>
            row.Summary.State == (retryFailed ? "failedRender" : "ready")).ToArray();
        if (targeted.Any(row => row.HasExistingOutput && string.IsNullOrEmpty(row.Policy)))
        {
            PopulateReview();
            throw new StudioException("Choose Keep Both, Replace or Skip for each existing video.");
        }

        var outputs = targeted.Where(row => !string.IsNullOrEmpty(row.Policy)).ToDictionary(row => row.Index, row => row.Policy);
        await Api.RequestAsync<StudioJobId>("api/studio/render", new { jobId, protectOutputs = true, outputs, retryFailed });
        await MonitorJobAsync();
    });

    private async void OpenTiming(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).Tag is ReviewRow row)
            await RunAsync(() => OpenTrackAsync(row.Index));
    }

    private async void OpenVideo(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).Tag is ReviewRow { Summary.Output: { } path })
            await RunAsync(() => { OpenLocalFile(path); return Task.CompletedTask; });
    }

    private static void OpenLocalFile(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });

    private int? PendingSong(int start)
    {
        if (job == null)
            return null;
        for (var offset = 0; offset < job.Review.Length; offset++)
        {
            var index = (start + offset) % job.Review.Length;
            if (job.Review[index]?.Remaining > 0)
                return index;
        }

        return null;
    }

    private sealed class ReviewRow(int index, RenderSummary summary)
    {
        public int Index { get; } = index;
        public RenderSummary Summary { get; } = summary;
        public string Policy { get; set; } = "";
        public bool Exported => Summary.State == "exported";
        public bool CanReview => Summary.Output != null && Summary.State is "ready" or "failedRender";
        public bool Collision => CanReview && HasExistingOutput;
        public bool HasExistingOutput => Summary.Output is { } path && (File.Exists(path) || Directory.Exists(path));
        public string TimingLabel => Summary.Remaining is > 0 ? $"Review {Summary.Remaining} word(s)" : "Inspect Timing";
        public string Detail => Summary.Error ?? Summary.State switch
        {
            "ready" => $"{Summary.Format} · {(Summary.Face == true ? "Face" : $"Equaliser {Summary.Waveform}")}",
            "failedRender" => "Export failed",
            "failedPrepare" => "Processing failed",
            "exported" => "Exported",
            "skipped" => "Skipped",
            _ => "Waiting to process"
        };
    }
}
