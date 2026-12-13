using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StudioWindow
{
    private readonly MediaPlayer player = new();
    private readonly DispatcherTimer playbackClock = new() { Interval = TimeSpan.FromMilliseconds(45) };
    private StudioTrack? track;
    private int trackIndex;
    private string? audioFile;
    private bool audioReady;
    private bool playing;
    private bool updatingPosition;
    private bool writingTiming;

    private void ConnectTimeline()
    {
        Timeline.WordSelected += async index => await RunAsync(() => SelectWordAsync(index));
        Timeline.SeekRequested += position => SetPosition(position, center: false);
        Timeline.TimingChanged += timing => WriteTiming(timing);
        Timeline.DragStarting += PausePlayback;
        playbackClock.Tick += (_, _) =>
        {
            if (audioReady && playing)
                UpdatePosition(player.Position.TotalSeconds);
        };
        player.MediaOpened += (_, _) =>
        {
            audioReady = true;
            player.Position = TimeSpan.FromSeconds(Timeline.Position);
            UpdateSyncButtons();
        };
        player.MediaEnded += (_, _) => PausePlayback();
        player.MediaFailed += (_, _) =>
        {
            PausePlayback();
            audioReady = false;
            Notice.Text = "Windows could not play the prepared audio. You can still edit the timing or render a preview.";
            UpdateSyncButtons();
        };
    }

    private async Task OpenTrackAsync(int index)
    {
        var id = jobId ?? throw new StudioException("Prepare a queue first.");
        stage = Stage.Sync;
        CloseAudio();
        track = null;
        Timeline.SetTrack(null, false);
        trackIndex = index;
        SetTrack(await Api.RequestAsync<StudioTrack>($"api/studio/{id}/{index}/track"), resetPosition: true);
        try
        {
            var isolated = track?.VocalPreview == true;
            audioFile = await Api.DownloadAsync(id, index, isolated ? "vocals" : "audio");
            AudioSource.Text = isolated ? "Isolated vocal" : "Original mix";
            player.Open(new Uri(audioFile));
        }
        catch (Exception error) when (error is IOException or HttpRequestException or StudioException)
        {
            Notice.Text = "Playback could not be loaded. The timing editor remains available. " + error.Message;
        }
    }

    private void SetTrack(StudioTrack updated, bool resetPosition = false)
    {
        track = updated;
        if (resetPosition)
        {
            updatingPosition = true;
            Playhead.Maximum = Math.Max(0.001, updated.Summary.Duration ?? 0);
            updatingPosition = false;
        }
        Timeline.SetTrack(updated, resetPosition);
        SyncTitle.Text = updated.Summary.Name;
        SyncHint.Text = updated.Focus is { } focus
            ? $"Selected word: {focus.Text} · {updated.Summary.Remaining ?? 0} pending in this song"
            : updated.CanEditWords == true
                ? "Word review is complete. Select a word on the timeline to adjust it."
                : "This song has no manual word timing queue.";
        WordFields.Visibility = Visible(updated.Focus != null);
        var editable = updated.Focus is { } range && range.High - range.Low + 1e-8 >= WordTiming.Minimum;
        StartTime.IsEnabled = EndTime.IsEnabled = editable;

        if (updated.Focus is { } selected)
        {
            WriteTiming(new WordTiming(selected.Start, selected.End));
            WordLimits.Text = editable ? $"Available range  {Seconds(selected.Low)} – {Seconds(selected.High)} s"
                : "No room between the matched words.";
            SetPosition(selected.Start, center: false);
        }
        else if (resetPosition)
            SetPosition(0, center: false);
        UpdateSyncButtons();
    }

    private void UpdateSyncButtons()
    {
        if (PlayButton is null)
            return;
        var active = track is not null && stage == Stage.Sync && !working && !Running;
        PlayButton.IsEnabled = active && audioReady;
        PlayButton.Content = playing ? "Pause" : "Play";
        ProofButton.IsEnabled = active;
        LiveButton.IsEnabled = active;
        AuditionButton.IsEnabled = active && audioReady && track?.Focus != null;
        PreviousWord.IsEnabled = active && track?.Focus is { Index: > 0 } && track.CanEditWords == true;
        NextUnreviewed.Visibility = Visible(track?.PendingWord is not null && track.PendingWord != track.Focus?.Index);
        NextUnreviewed.IsEnabled = active;
        SaveWord.IsEnabled = active && StartTime.IsEnabled && track?.Focus != null;
        LeaveUntimed.IsEnabled = active && track?.Focus != null;
        NextSong.IsEnabled = active && PendingSong(trackIndex + 1) is { } next && next != trackIndex;
    }

    private async void SelectPreviousWord(object sender, RoutedEventArgs e)
    {
        if (track?.Focus is { Index: > 0 } current)
            await RunAsync(() => SelectWordAsync(current.Index - 1));
    }

    private async void SelectPendingWord(object sender, RoutedEventArgs e)
    {
        if (track?.PendingWord is { } next)
            await RunAsync(() => SelectWordAsync(next));
    }

    private async Task SelectWordAsync(int index)
    {
        if (jobId is null || track?.CanEditWords != true || index == track.Focus?.Index)
            return;
        PausePlayback();
        await PersistWordAsync(advance: false, untimed: false, onlyIfChanged: true);
        var selected = await Api.RequestAsync<StudioTrack>("api/studio/word-focus", new { jobId, track = trackIndex, word = index });
        SetTrack(selected with { Visuals = track.Visuals });
    }

    private async void SaveTiming(object sender, RoutedEventArgs e) =>
        await RunAsync(() => PersistWordAsync(advance: true, untimed: false));

    private async void SkipWord(object sender, RoutedEventArgs e) =>
        await RunAsync(() => PersistWordAsync(advance: true, untimed: true));

    private async Task PersistWordAsync(bool advance, bool untimed, bool onlyIfChanged = false)
    {
        var focus = track?.Focus;
        if (jobId is null || focus is null || (onlyIfChanged && FieldsMatch(focus)))
            return;

        PausePlayback();
        var timing = untimed ? default : ReadTiming(focus);
        var saved = await Api.RequestAsync<StudioTrack>("api/studio/word", new
        {
            jobId,
            track = trackIndex,
            word = focus.Index,
            start = timing.Start,
            end = timing.End,
            revisit = true,
            leaveUntimed = untimed,
            keepSelection = !advance
        });
        SetTrack(saved with { Visuals = track?.Visuals });
        job = await Api.RequestAsync<StudioJob>($"api/status/{jobId}");
    }

    private async void OpenNextSong(object sender, RoutedEventArgs e)
    {
        if (PendingSong(trackIndex + 1) is not { } next || next == trackIndex)
            return;
        await RunAsync(async () =>
        {
            await PersistWordAsync(advance: false, untimed: false, onlyIfChanged: true);
            await OpenTrackAsync(next);
        });
    }

    private async void RenderProof(object sender, RoutedEventArgs e)
    {
        await RunAsync(async () =>
        {
            if (jobId is null || track == null)
                return;
            PausePlayback();
            var position = Math.Clamp(Timeline.Position, 0, track.Summary.Duration ?? 0);
            var request = new Dictionary<string, object> { ["jobId"] = jobId, ["track"] = trackIndex, ["position"] = position };
            if (track.Focus is { } focus && !FieldsMatch(focus))
            {
                var timing = ReadTiming(focus);
                request["word"] = focus.Index;
                request["start"] = timing.Start;
                request["end"] = timing.End;
                request["revisit"] = true;
            }
            Notice.Text = "Rendering a short proof…";
            await Api.RequestAsync<System.Text.Json.JsonElement>("api/studio/clip", request);
            OpenLocalFile(await Api.DownloadAsync(jobId, trackIndex, "preview"));
            Notice.Text = "";
        });
    }

    private bool FieldsMatch(WordFocus focus) => StartTime.Text == Seconds(focus.Start) && EndTime.Text == Seconds(focus.End);

    private WordTiming ReadTiming(WordFocus focus)
    {
        // Preserve the full precision of untouched times returned by the renderer.
        if (FieldsMatch(focus) && focus.End - focus.Start + 1e-8 >= WordTiming.Minimum)
            return new WordTiming(focus.Start, focus.End);
        if (!WordTiming.TryCreate(focus, StartTime.Text, EndTime.Text, out var timing))
            throw new StudioException("Enter times inside the available range, with at least 60 ms between start and end.");
        return timing;
    }

    private void WriteTiming(WordTiming timing)
    {
        writingTiming = true;
        StartTime.Text = Seconds(timing.Start);
        EndTime.Text = Seconds(timing.End);
        writingTiming = false;
    }

    private void TimingEntryChanged(object sender, TextChangedEventArgs e)
    {
        if (!writingTiming && track?.Focus is { } focus &&
            WordTiming.TryCreate(focus, StartTime.Text, EndTime.Text, out var timing))
            Timeline.SetDraft(timing);
    }

    private static string Seconds(double time) => time.ToString("0.000", CultureInfo.InvariantCulture);

    private void SeekSlider(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!updatingPosition && track != null && stage == Stage.Sync)
            SetPosition(e.NewValue, center: true);
    }

    private void SetPosition(double position, bool center)
    {
        PausePlayback();
        if (audioReady)
            player.Position = TimeSpan.FromSeconds(position);
        UpdatePosition(position);
        QueueLiveFrame(position, supersede: true);
        if (center) Timeline.CenterOn(position);
    }

    private void UpdatePosition(double position)
    {
        Timeline.SetCursor(position);
        updatingPosition = true;
        Playhead.Value = position;
        CursorReadout.Text = Seconds(position) + " s";
        updatingPosition = false;
        if (playing) QueueLiveFrame(position);
    }

    private void ChangeZoom(object sender, SelectionChangedEventArgs e)
    {
        if (Timeline is null || ZoomPicker.SelectedItem is not ComboBoxItem { Tag: string zoom })
            return;
        Timeline.SetSpan(double.TryParse(zoom, CultureInfo.InvariantCulture, out var span) ? span : double.PositiveInfinity);
    }

    private void TogglePlayback(object sender, RoutedEventArgs e)
    {
        if (playing) PausePlayback();
        else
        {
            if (Timeline.Position >= (track?.Summary.Duration ?? 0))
                SetPosition(0, center: true);
            PlayAudio();
        }
    }

    private void AuditionWord(object sender, RoutedEventArgs e)
    {
        if (track?.Focus is not { } focus)
            return;
        try
        {
            var timing = ReadTiming(focus);
            SetPosition(timing.Start, center: false);
            PlayAudio();
        }
        catch (StudioException error) { Notice.Text = error.Message; }
    }

    private void ChangeSpeed(object sender, SelectionChangedEventArgs e)
    {
        if (SpeedPicker != null && audioReady)
            player.SpeedRatio = SpeedPicker.SelectedIndex == 0 ? 0.5 : 1;
    }

    private void PlayAudio()
    {
        if (!audioReady)
            return;
        player.SpeedRatio = SpeedPicker.SelectedIndex == 0 ? 0.5 : 1;
        player.Play();
        playing = true;
        playbackClock.Start();
        UpdateSyncButtons();
    }

    private void PausePlayback()
    {
        if (!playing)
            return;
        player.Pause();
        playing = false;
        playbackClock.Stop();
        QueueLiveFrame(player.Position.TotalSeconds, supersede: true);
        UpdateSyncButtons();
    }

    private void CloseAudio()
    {
        CloseLivePreview();
        PausePlayback();
        audioReady = false;
        player.Close();
        if (audioFile != null)
        {
            try { File.Delete(audioFile); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
            audioFile = null;
        }
    }
}
