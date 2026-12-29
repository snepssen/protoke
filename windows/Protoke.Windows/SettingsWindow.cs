using System.Windows;
using System.Windows.Controls;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>Recognition, the downloaded models, what ran, and the evidence cache.</summary>
internal sealed class SettingsWindow
{
    private readonly Studio studio;
    private readonly Window window;
    private readonly ScrollViewer body = Ui.Scroll(new Grid());
    private readonly TextBlock issue = Ui.Note("", warning: true);
    private Settings components = [], stages = [], work = [], cache = [];
    private bool following, isOpen = true;

    public SettingsWindow(Window owner, Studio studio)
    {
        this.studio = studio;
        window = Ui.Panel(owner, "Render Settings", 600, 700);
        var done = Ui.Button("Done", window.Close, primary: true);
        done.IsCancel = true;
        done.HorizontalAlignment = HorizontalAlignment.Right;
        var foot = Ui.Column(6, issue, done);
        DockPanel.SetDock(foot, Dock.Bottom);
        window.Content = new DockPanel { Margin = new Thickness(16), Children = { foot, body } };
        window.Closed += (_, _) => isOpen = false;
    }

    public void ShowDialog()
    {
        Build();
        Load();
        Follow();
        window.ShowDialog();
    }

    private bool Working => components.Keys.Any(key => components.Fields(key)?.Is("running") == true);

    private async Task Try(Func<Task> action)
    {
        try { await action(); }
        catch (Exception error) when (Studio.Expected(error)) { if (isOpen) issue.Text = error.Message; }
        if (isOpen) Build();
    }

    private async void Load() => await Try(async () =>
    {
        stages = await studio.Api.RequestAsync<Settings>("api/analysis-capabilities");
        work = await studio.Api.RequestAsync<Settings>("api/implementations");
        cache = await studio.Api.RequestAsync<Settings>("api/studio/acoustic-cache", new { clear = false });
        var defaults = await studio.Api.RequestAsync<Settings>("api/defaults");
        foreach (var key in new[] { "engines", "separators" }) studio.Defaults.Put(key, defaults.Find(key));
    });

    /// <summary>Asks for the components, and again while one of them is at work.</summary>
    private async void Follow()
    {
        if (following) return;
        following = true;
        var worked = false;
        await Try(async () =>
        {
            while (isOpen)
            {
                components = await studio.Api.RequestAsync<Settings>("api/studio/component-status", new { });
                if (!Working || !isOpen) break;
                worked = true;
                Build();
                await Task.Delay(1000);
            }
        });
        following = false;
        if (worked && isOpen) Load();
    }

    private async void Change(string name, string action)
    {
        issue.Text = "";
        await Try(async () => components.Put(name, await studio.Api.RequestAsync<Settings>($"api/studio/{action}", new { component = name, confirmed = true })));
        Follow();
        if (action == "component-remove") Load();
    }

    private void Build()
    {
        var chosen = studio.Settings.Text("engine") ?? "auto";
        var engines = studio.Defaults.Rows("engines");
        List<(string, string)> choices = [("auto", "Automatic"), .. engines.Where(engine => engine.Text("name") is not null)
            .Select(engine => (engine.Text("name")!, (engine.Text("label") ?? engine.Text("name")) + (engine.Is("available") ? "" : " · Unavailable")))];
        if (choices.All(choice => choice.Item1 != chosen)) choices.Add((chosen, $"{chosen} · Unavailable"));
        var selected = engines.FirstOrDefault(engine => chosen == "auto" ? engine.Is("available") : engine.Text("name") == chosen);
        var explanation = chosen != "auto" ? selected?.Text("reason") : selected?.Text("label") is { } label ? $"Automatic will use {label}."
            : "No recogniser is set up. Existing transcripts can still be reused.";
        List<UIElement?> sections =
        [
            Ui.Section("Transcription",
            [
                Ui.Field("Engine", Ui.Choice(choices, chosen, engine => { studio.Settings.Put("engine", engine); window.Dispatcher.BeginInvoke(Build); })),
                Ui.Toggle("Reuse existing word-timed transcripts", studio.Settings.Is("reuseJson"), on => studio.Settings.Put("reuseJson", on))
            ], explanation),
            Ui.Section("Recognition components",
            [
                Component("speech", "Speech recognition", $"Words are recognised locally with {components.Fields("speech")?.Text("engine") ?? "Parakeet"}.", "Downloads the pinned 2.5 GB speech model once.",
                    "Protoke downloads the pinned 2.5 GB Parakeet model (CC BY 4.0) from Hugging Face."),
                components.ContainsKey("speechBackup") ? Component("speechBackup", "Second speech recogniser", "Takes over when the first recogniser fails.", "Optional. Downloads another pinned 2.5 GB model.",
                    "Protoke downloads the pinned 2.5 GB Parakeet model for ONNX Runtime (CC BY 4.0) from Hugging Face.") : null,
                Component("acoustic", "Acoustic recognition", "Music-aware word timing and vocal activity run after every recognition. Some words also get the sounds inside them.",
                    "Downloads the 588 MB music-lyrics model and the 318 MB phoneme model once. Sounds inside words also need eSpeak NG for Windows.",
                    "Protoke downloads the pinned 318 MB phoneme model and the 588 MB music-lyrics model (MIT licence) from Hugging Face."),
                Component("separation", "Vocal separation", "Voices are separated from the mix with MDX-Net.",
                    "Optional. Downloads the pinned 67 MB MDX-Net model once. Without it, supplied stems or the full mix are used.",
                    "Protoke downloads the pinned 67 MB MDX-Net model of Ultimate Vocal Remover from GitHub. Its developers let other apps use their models with credit, but state no licence for this one.")
            ], "Downloaded parts are kept and reused offline. A download that stops continues where it was.")
        ];
        var analysis = new[] { ("music", "Music-aware timing"), ("phonemes", "Sounds inside words") }.Where(stage => stages.Text(stage.Item1) is not null)
            .Select(stage => (UIElement?)Ui.Note($"{stage.Item2} · {studio.Rules.Status.GetValueOrDefault(stages.Text(stage.Item1)!, stages.Text(stage.Item1)!)}", stages.Text(stage.Item1) != "ready")).ToArray();
        if (analysis.Length > 0) sections.Add(Ui.Section("Analysis stages", analysis));
        if (work.Fields("parts") is { Count: > 0 } parts)
            sections.Add(Ui.Section("How this session ran", parts.Keys.Order(StringComparer.Ordinal).Select(part => (UIElement?)Ui.Note($"{part} · {string.Join(", ", (parts.Fields(part) ?? []).Keys.Order(StringComparer.Ordinal).Select(Ui.Title))}"))));
        sections.Add(Ui.Section("FFmpeg", [Ui.Note(studio.Ffmpeg ? "Available" : studio.Defaults.Text("ffmpegHint") ?? "Setup required", !studio.Ffmpeg)]));
        sections.Add(Ui.Section("Musical evidence cache",
        [
            Ui.Note(string.Join(" · ", cache.Keys.Order(StringComparer.Ordinal).Select(key => $"{Ui.Title(key)} {Size(cache.Number(key))}"))),
            Ui.Button("Clear Recomputable Evidence…", async () =>
            {
                if (Ui.Ask(window, "Clear Evidence?", "Clear decoded audio, observations, events and curves? Protoke makes them again when a song needs them.", "Clear Evidence") is not null)
                    await Try(async () => cache = await studio.Api.RequestAsync<Settings>("api/studio/acoustic-cache", new { clear = true }));
            })
        ]));
        body.Content = Ui.Column(8, sections);
    }

    private static string Size(double? bytes) => (bytes ?? 0) switch { >= 1e9 and var size => $"{size / 1e9:0.0} GB", >= 1e6 and var size => $"{size / 1e6:0} MB", var size => $"{size / 1000:0} kB" };

    private StackPanel Component(string key, string title, string ready, string missing, string ask)
    {
        if (components.Fields(key) is not { } state) return Ui.Column(4, Ui.Text(title), Ui.Note("Checking…"));
        bool isReady = state.Is("ready"), running = state.Is("running"), absent = key == "acoustic" && state.Flag("musicRuntime") == false;
        var removable = state.Number("removable") ?? 0;
        List<UIElement?> rows =
        [
            Ui.Spread(Ui.Text(title),
                running && state.Number("progress") is not null ? Ui.Button("Stop", () => Change(key, "component-stop")) : null,
                !running && (isReady || removable > 0) ? Ui.Button("Check Files", () => Change(key, "component-check")) : null,
                !running && removable > 0 ? Ui.Button("Remove…", () =>
                {
                    if (Ui.Ask(window, "Remove the Downloaded Files?", $"This frees {Size(removable)}. Prepared songs keep their timing. Set Up downloads the files again.", "Remove") is not null) Change(key, "component-remove");
                }) : null,
                !running && !isReady && !absent ? Ui.Button("Set Up…", () =>
                {
                    if (Ui.Ask(window, $"Set Up {title}?", ask, "Download and Install") is not null) Change(key, "component-setup");
                }, primary: true) : null)
        ];
        if (running)
        {
            rows.Add(Ui.Named(new ProgressBar { Maximum = 1, Value = state.Number("progress") ?? 0, IsIndeterminate = state.Number("progress") is null, Height = 5 }, $"{title} progress"));
            rows.Add(Ui.Note(state.Text("message") ?? state.Texts("log").LastOrDefault() ?? "Working"));
        }
        else if (absent) rows.Add(Ui.Note("Acoustic inference is not part of this build. Lyrics use the speech recogniser.", warning: true));
        else if (state.Text("error") is { } error) rows.Add(Ui.Note(error, warning: true));
        else
        {
            rows.Add(Ui.Note(isReady ? ready : missing));
            if (state.Number("partial") is > 0 and var partial) rows.Add(Ui.Note($"{Size(partial)} of an unfinished download is kept."));
            if (state.Text("note") is { } extra) rows.Add(Ui.Note(extra));
        }
        return Ui.Column(4, rows);
    }
}
