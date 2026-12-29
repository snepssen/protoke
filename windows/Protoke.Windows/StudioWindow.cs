using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>
/// The one window: workspaces in the header, the permanent preview in the middle, what the workspace edits below it, and its
/// settings at the side. It draws what <see cref="Studio"/> holds and passes on what is chosen.
/// </summary>
public sealed partial class StudioWindow : Window
{
    private readonly Studio studio;
    private readonly PreviewView preview;
    private readonly StackPanel tabs = new() { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    private readonly ContentControl primary = new() { Focusable = false, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button activity;
    private readonly Popup activityPopup;
    private readonly Border activityBody = new() { BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(14), Width = 380 };
    private readonly Border notice = new() { Padding = new Thickness(12, 6, 12, 6), Visibility = Visibility.Collapsed };
    private readonly ScrollViewer lower = Ui.Scroll(new Grid()), inspector = Ui.Scroll(new Grid());
    private readonly Grid header = new() { Margin = new Thickness(10, 8, 10, 8) };
    private readonly GridSplitter splitter = new() { Height = 5, HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Top, Background = Brushes.Transparent };
    private readonly RowDefinition lowerRow = new() { Height = new GridLength(230), MinHeight = 0 };
    private readonly HashSet<string> opened = [];
    private readonly string[] startPaths;
    private TimingCanvas? timeline;
    private Action? showTimes;
    private string inspectorTab = "look";
    private bool focused, refreshing, following, closing;
    private WindowState before;

    public StudioWindow(IEnumerable<string> paths)
    {
        startPaths = [.. paths];
        (Title, Width, Height, MinWidth, MinHeight, AllowDrop) = ("Protoke", 1240, 800, 980, 620, true);
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        studio = new Studio((file, length, position, rate) =>
        {
            var player = new SoundPlayer(file, length, position, rate);
            player.Changed += () => studio!.PlaybackChanged();
            return player;
        });
        preview = new PreviewView(studio, () => ImportFiles(), ToggleFocus, ShowProof);
        activity = Ui.Button("", () => { });
        activityPopup = new Popup { PlacementTarget = activity, Child = activityBody, StaysOpen = false, AllowsTransparency = true };
        activity.Click += (_, _) => activityPopup.IsOpen = true;
        activityBody.SetResourceReference(Border.BackgroundProperty, "SolidBackgroundFillColorBaseBrush");
        activityBody.SetResourceReference(Border.BorderBrushProperty, "ControlStrokeColorDefaultBrush");

        header.Children.Add(Side(HorizontalAlignment.Left,
            Ui.Menu("\uE710", "Add songs", ("Add Song / Stems…", () => ImportFiles()), ("Add Artwork…", () => ChooseAsset("cover")), ("Add Lyrics…", () => ChooseAsset("lyrics")),
                ("Open Project…", ChooseProject), ("Save Portable Project…", SaveProject)), activity));
        header.Children.Add(tabs);
        header.Children.Add(Side(HorizontalAlignment.Right, primary, Ui.Menu("\uE713", "Settings",
            ("Render Settings…", ShowSettings), ("Statistics & Presets…", ShowStatistics), ("Diagnostics…", () => ShowDiagnostics()),
            ("System Appearance", () => Appearance("system")), ("Light Appearance", () => Appearance("light")), ("Dark Appearance", () => Appearance("dark")))));

        var centre = new Grid();
        centre.RowDefinitions.Add(new RowDefinition { MinHeight = 240 });
        centre.RowDefinitions.Add(lowerRow);
        Grid.SetRow(lower, 1);
        Grid.SetRow(splitter, 1);
        foreach (var item in new UIElement[] { preview, lower, splitter }) centre.Children.Add(item);
        inspector.Width = 350;
        var layout = new DockPanel();
        foreach (var (item, edge) in new (UIElement, Dock)[] { (header, Dock.Top), (notice, Dock.Top), (inspector, Dock.Right) })
        {
            DockPanel.SetDock(item, edge);
            layout.Children.Add(item);
        }
        layout.Children.Add(centre);
        Content = layout;

        studio.Changed += Refresh;
        studio.StatusChanged += () => { UpdateHeader(); ShowNotice(); };
        studio.PreviewChanged += UpdatePreview;
        studio.Moved += () => { preview.Moved(); timeline?.InvalidateVisual(); };
        studio.FilesMissing += Relink;
        studio.ImportUnclear += ImportFiles;
        Loaded += async (_, _) => await OpenAsync();
        StateChanged += (_, _) => studio.Hidden = WindowState == WindowState.Minimized;
        Closing += Leave;
        Draw();
    }

    private static StackPanel Side(HorizontalAlignment edge, params FrameworkElement[] items)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = edge };
        foreach (var item in items) row.Children.Add(Ui.Pad(item, new Thickness(0, 0, 8, 0)));
        return row;
    }

    private async Task OpenAsync()
    {
        try { await studio.StartAsync(RenderService.FindTool(), Preferences.Get("renderer"), startPaths); }
        catch (StudioException error) { studio.Tell(error.Message); }
        if (!studio.Open || closing) return;
        // Only a release check asks for this. The engine reports what it really is.
        try { await studio.Api.RequestAsync<Settings>("window/opened"); }
        catch (Exception error) when (Studio.Expected(error)) { }
    }

    private async void Leave(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (closing) return;
        e.Cancel = true;
        if (studio.Running && Ui.Ask(this, "Stop and Close Protoke?", "The queue is still running. Finished videos are kept.", "Stop and Close") is null) return;
        closing = true;
        CompositionTarget.Rendering -= Follow;
        await studio.DisposeAsync();
        // Closing again from inside this event is not allowed.
        _ = Dispatcher.BeginInvoke(Close);
    }

    // Drawing the state

    /// <summary>Draws the panes again once, after what is happening now, and not under a control that is being dragged.</summary>
    private void Refresh()
    {
        if (refreshing) return;
        refreshing = true;
        Dispatcher.BeginInvoke(async () =>
        {
            while (Mouse.Captured is Visual held && (held.IsDescendantOf(inspector) || held.IsDescendantOf(lower))) await Task.Delay(60);
            refreshing = false;
            if (!closing) Draw();
        }, DispatcherPriority.Background);
    }

    private void Draw()
    {
        UpdateHeader();
        ShowNotice();
        UpdatePreview();
        (timeline, showTimes) = (null, null);
        var hasLower = !focused && studio.Stage != Stage.Studio;
        lower.Visibility = splitter.Visibility = hasLower ? Visibility.Visible : Visibility.Collapsed;
        if (!hasLower) lowerRow.Height = new GridLength(0);
        else if ((string?)lower.Tag != studio.Stage.ToString() || lowerRow.Height.Value == 0) lowerRow.Height = new GridLength(studio.Stage == Stage.Sync ? 320 : 230);
        inspector.Visibility = header.Visibility = focused ? Visibility.Collapsed : Visibility.Visible;
        Show(lower, studio.Stage.ToString(), studio.Stage switch
        {
            Stage.Media => QueueList(), Stage.Sync => SyncEditor(), Stage.Export => ExportQueue(), _ => new Grid()
        });
        Show(inspector, $"{studio.Stage}-{inspectorTab}", studio.Stage switch
        {
            Stage.Media => MediaInspector(), Stage.Sync => SyncInspector(), Stage.Export => ExportInspector(), _ => StudioInspector()
        });
        lower.IsEnabled = inspector.IsEnabled = !studio.Locked && studio.Open;
    }

    /// <summary>Keeps how far a pane was scrolled in the same workspace.</summary>
    private static void Show(ScrollViewer pane, string key, FrameworkElement content)
    {
        if ((string?)pane.Tag != key) pane.ScrollToTop();
        pane.Tag = key;
        pane.Content = Ui.Pad(content, new Thickness(14));
    }

    private void UpdatePreview()
    {
        preview.Update(focused);
        var playing = studio.Playback?.Playing == true;
        if (playing == following) return;
        following = playing;
        // Following the screen keeps it awake, so only while something plays.
        if (playing) CompositionTarget.Rendering += Follow;
        else CompositionTarget.Rendering -= Follow;
    }

    private void Follow(object? sender, EventArgs e) => studio.Tick();

    private void ShowNotice()
    {
        notice.Visibility = studio.Notice is null ? Visibility.Collapsed : Visibility.Visible;
        if (studio.Notice is not { } text) return;
        var message = new TextBox { Text = text, IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0), Background = Brushes.Transparent, MaxHeight = 140, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        if (studio.NoticeIsProblem) message.SetResourceReference(ForegroundProperty, "SystemFillColorCriticalBrush");
        notice.Child = Ui.Spread(Ui.Named(message, studio.NoticeIsProblem ? "Problem" : "Message"), Ui.Icon("\uE711", "Dismiss", () => studio.Tell(null)));
    }

    private void UpdateHeader()
    {
        tabs.Children.Clear();
        foreach (var stage in Enum.GetValues<Stage>())
        {
            var tab = new ToggleButton { Content = stage.ToString(), IsChecked = stage == studio.Stage, IsEnabled = stage == studio.Stage || studio.CanOpen(stage), Padding = new Thickness(16, 5, 16, 5), Margin = new Thickness(1, 0, 1, 0) };
            tab.Click += async (_, _) => { await studio.ChangeStageAsync(stage); UpdateHeader(); };
            tabs.Children.Add(tab);
        }
        primary.Content = studio.Editable
            ? Ui.Button(studio.Songs.Count > 1 ? $"Prepare {studio.Songs.Count} Songs" : "Prepare", () => _ = studio.PrepareAsync(), primary: true, enabled: studio.CanPrepare)
            : studio.ExportIndices.Length > 0 ? Ui.Button(ExportTitle, () => _ = studio.ExportAsync(), primary: true, enabled: !studio.Locked && !studio.HasConflicts) : null;
        var status = StatusText;
        activity.Visibility = status.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        activity.Content = status;
        Ui.Named(activity, status);
        activityBody.Child = Activity();
    }

    private string ExportTitle => studio.ExportCount == 0 ? "Skip Conflicts"
        : $"{(studio.Job?.Status == "cancelled" ? "Resume" : studio.ExportsAgain ? "Export Again" : "Export")} {studio.ExportCount} {(studio.ExportCount == 1 ? "Video" : "Videos")}";

    /// <summary>The one line that says where the queue stands.</summary>
    private string StatusText
    {
        get
        {
            if (!studio.Open) return studio.Busy ? "Opening the studio" : "The studio could not start";
            if (studio.Cancelling) return "Stopping…";
            if (studio.Job is { Running: true } job)
                return $"{StageName(job.Stage)} {Ui.Percent(job.Progress)}{(job.Review.Length > 1 ? $" · {job.ItemIndex + 1} of {job.Review.Length}" : "")}";
            if (studio.Running) return "Checking the queue";
            if (!studio.Ffmpeg) return "FFmpeg needed";
            var issues = studio.Songs.Count(song => studio.FileIssue(song) is not null);
            if (issues > 0) return $"{issues} file {(issues == 1 ? "issue" : "issues")}";
            return studio.Job?.Status switch
            {
                null => studio.Songs.Count == 0 ? "" : "Not prepared",
                "review" => studio.Pending > 0 ? $"{studio.Pending} {(studio.Pending == 1 ? "word" : "words")} to review" : "Prepared",
                "done" => "Exported",
                "cancelled" or "prepareCancelled" => "Stopped",
                "failed" or "partial" => "Finished with problems",
                var other => Ui.Title(other)
            };
        }
    }

    private StackPanel Activity()
    {
        var body = Ui.Column(8, Ui.Heading("Activity"));
        void Add(FrameworkElement item) => body.Children.Add(Ui.Pad(item, new Thickness(0, 0, 0, 8)));
        if (studio.Job is not { } job)
        {
            Add(Ui.Note(studio.Open && !studio.Ffmpeg ? studio.Defaults.Text("ffmpegHint") ?? "Install FFmpeg with libass support." : "Nothing is running."));
            return body;
        }
        if (job.Running)
        {
            Add(Ui.Text($"{StageName(job.Stage)} · {job.Current}"));
            Add(Ui.Named(new ProgressBar { Maximum = 1, Value = (job.ItemIndex + job.Progress) / Math.Max(1, job.Review.Length), Height = 5 }, "Progress"));
            Add(Ui.Button(studio.Cancelling ? "Stopping…" : "Stop", () => _ = studio.CancelAsync(), enabled: !studio.Cancelling));
        }
        for (var index = 0; index < job.Review.Length; index++)
            if (job.Review[index] is { } item) Add(Ui.Text($"{item.Name} · {(job.Running && index == job.ItemIndex ? StageName(job.Stage) : StateTitle(item))}"));
        if (job.Log.Length > 0) Add(Ui.Note(string.Join("\n", job.Log.TakeLast(6))));
        return body;
    }

    private static string StateTitle(RenderSummary item) => item.Remaining is > 0 and var count ? $"{count} to review" : item.State switch
    {
        "queued" => "Waiting", "preparing" => "Preparing", "failedPrepare" => "Couldn’t prepare", "failedRender" => "Export failed",
        "exporting" => "Exporting", "exported" => "Exported", "skipped" => "Skipped", _ => "Ready"
    };

    private static string StageName(string stage) => stage switch
    {
        "queued" or "preparingAudio" => "Preparing audio", "separating" => "Isolating vocals", "transcribing" => "Recognising vocals",
        "matching" => "Matching lyrics", "acoustic" => "Listening to the performance", "direction" => "Planning visual direction",
        "articulation" => "Analysing articulation", "reconstructing" => "Reconstructing the performance", "refining" => "Refining timing",
        "karaoke" => "Preparing karaoke", _ => Ui.Title(stage)
    };

    // Shortcuts, dropping and full screen

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || !studio.Open) return;
        var alt = Keyboard.Modifiers == ModifierKeys.Alt;
        var key = alt ? e.SystemKey : e.Key;
        var control = Keyboard.Modifiers == ModifierKeys.Control;
        var word = studio.Stage == Stage.Sync && !studio.Locked ? studio.Track?.Focus : null;
        e.Handled = true;
        switch (key)
        {
            case Key.Space when !alt && !control && Keyboard.FocusedElement is not (TextBoxBase or ComboBox or ComboBoxItem): studio.TogglePlayback(); break;
            case Key.F11: ToggleFocus(); break;
            case Key.Escape when focused: ToggleFocus(); break;
            case Key.O when control: ImportFiles(); break;
            case Key.S when control: SaveProject(); break;
            case >= Key.D1 and <= Key.D4 when control: _ = studio.ChangeStageAsync((Stage)(key - Key.D1)); break;
            case Key.L when alt: studio.TogglePlayback(word: true); break;
            case Key.Left when alt && word is not null: _ = studio.SelectWordAsync(word.Index - 1); break;
            case Key.Right when alt && word is not null: _ = studio.SaveWordAsync(untimed: false); break;
            default: e.Handled = false; break;
        }
    }

    protected override void OnDragOver(DragEventArgs e)
    {
        base.OnDragOver(e);
        e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) && studio.Open && !studio.Locked ? DragDropEffects.Copy : DragDropEffects.None;
        e.Handled = true;
    }

    protected override void OnDrop(DragEventArgs e)
    {
        base.OnDrop(e);
        if (studio.Locked || e.Data.GetData(DataFormats.FileDrop) is not string[] paths) return;
        // Artwork and lyrics alone go to the song on screen.
        string Kind(string path) => Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        if (studio is { Editable: true, Previewed: not null } && paths.All(path => Ui.Images.Contains(Kind(path)) || Ui.Lyrics.Contains(Kind(path))))
            foreach (var path in paths) studio.ChooseAsset(Ui.Images.Contains(Kind(path)) ? "cover" : "lyrics", path);
        else _ = studio.AddSongsAsync(paths);
    }

    private void ToggleFocus()
    {
        if (!focused && !studio.PreviewOpen) return;
        focused = !focused;
        if (focused)
        {
            before = WindowState;
            WindowState = WindowState.Normal; // A maximised window would keep the taskbar.
            (WindowStyle, WindowState) = (WindowStyle.None, WindowState.Maximized);
        }
        else (WindowStyle, WindowState) = (WindowStyle.SingleBorderWindow, before);
        Refresh();
    }

    private static void Appearance(string choice)
    {
        Preferences.Set("appearance", choice);
        Preferences.Apply();
    }

    // Controls shared by the inspectors

    private UIElement Group(string title, params IEnumerable<UIElement?> rows) =>
        Ui.Disclosure(title, opened.Contains(title), open => { if (open) opened.Add(title); else opened.Remove(title); }, rows);

    private Grid Pick(string label, string key, IEnumerable<(string, string)> values, bool rebuild = false) =>
        Ui.Field(label, Ui.Choice(values, studio.Settings.Text(key), value => studio.Set(key, value, rebuild)));

    private CheckBox Flag(string label, string key, bool rebuild = false) => Ui.Toggle(label, studio.Settings.Is(key), on => studio.Set(key, on, rebuild));

    private StackPanel Amount(string label, string key, double fallback, double low = 0, double high = 1) =>
        Ui.Range(label, studio.Settings.Number(key) ?? fallback, low, high, Ui.Percent, value => studio.Set(key, value));

    /// <summary>A file or folder that can be chosen and cleared.</summary>
    private FrameworkElement FileRow(string label, string? path, string[]? kinds, string empty, Action<string?> change)
    {
        var choose = Ui.Button("", () =>
        {
            var file = kinds is null ? Ui.PickFolder(this, label) : Ui.PickFiles(this, label, kinds).FirstOrDefault();
            if (file is null) return;
            change(file);
            Refresh();
        });
        choose.Content = new TextBlock { Text = path is null ? empty : Path.GetFileName(path), TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 150 };
        if (path is not null) choose.ToolTip = path;
        Ui.Named(choose, $"{label}: {(path is null ? empty : Path.GetFileName(path))}");
        return Ui.Row(Ui.Text(label), choose, path is null ? null : Ui.Icon("\uE711", $"Clear {label.ToLowerInvariant()}", () => { change(null); Refresh(); }));
    }

    /// <summary>Asks what files are before they become songs.</summary>
    private void ImportFiles(params string[] paths)
    {
        if (!studio.Open || studio.Locked) return;
        if (!studio.Editable) studio.Tell("Start a new queue in Export before adding songs.");
        else new ImportWindow(this, studio, paths).ShowDialog();
    }

    private void ChooseAsset(string asset)
    {
        if (studio.Locked || !studio.Editable) return;
        if (Ui.PickFiles(this, asset == "cover" ? "Add artwork" : "Add lyrics", asset == "cover" ? Ui.Images : Ui.Lyrics) is [var file, ..]) studio.ChooseAsset(asset, file);
    }

    private void ChooseProject()
    {
        if (!studio.Locked && Ui.PickFolder(this, "Open a saved project") is { } folder) _ = studio.AddSongsAsync([folder]);
    }
}
