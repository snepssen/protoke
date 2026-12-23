using System.IO;
using System.Windows;
using System.Windows.Controls;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>What opens over the workspace: missing files, saving, diagnostics, statistics and musical automation.</summary>
public sealed partial class StudioWindow
{
    private void ShowSettings()
    {
        if (!studio.Open) return;
        new SettingsWindow(this, studio).ShowDialog();
        Refresh();
    }

    private void ShowStatistics()
    {
        if (studio.Open) new StatsWindow(this, studio).ShowDialog();
    }

    /// <summary>The files a project cannot open without, and a way to point out where they are now.</summary>
    private void Relink(string manifest, MissingFile[] missing)
    {
        var window = Ui.Panel(this, "Locate Missing Files", 500, 340);
        var rows = new ContentControl { Focusable = false };
        var issue = Ui.Note("", warning: true);
        void Build() => rows.Content = Ui.Column(10, missing.Select(file => (UIElement?)Ui.Spread(
            Ui.Column(2, Ui.Text(file.Title), Ui.Note(file.Changed ? $"{file.Name} has changed" : file.Name)), Ui.Button("Locate…", () => Locate(file)))));
        async void Locate(MissingFile file)
        {
            var kind = Path.GetExtension(file.Name).TrimStart('.').ToLowerInvariant();
            if (Ui.PickFiles(window, $"Locate {file.Title}", kind.Length == 0 ? [] : [kind]).FirstOrDefault() is not { } path) return;
            rows.IsEnabled = false;
            try
            {
                missing = await studio.LocateAsync(manifest, file.Id, path);
                issue.Text = "";
                Build();
            }
            catch (Exception error) when (Studio.Expected(error)) { issue.Text = error.Message; }
            rows.IsEnabled = true;
            if (missing.Length == 0) window.Close();
        }
        Build();
        window.Content = Ui.Pad(Ui.Column(12, Ui.Text($"Some files of “{Path.GetFileName(Path.GetDirectoryName(manifest))}” have moved or changed. "
            + "Show Protoke where one is now, and it looks for the others beside it."), rows, issue), new Thickness(18));
        window.Closed += (_, _) => { if (missing.Length == 0) _ = studio.AddSongsAsync([Path.GetDirectoryName(manifest)!]); };
        window.ShowDialog();
    }

    private async void SaveProject()
    {
        if (studio.Track is null || studio.Locked) return;
        if (Ui.PickFolder(this, "Choose the destination folder") is not { } folder) return;
        var (embed, evidence) = (true, false);
        var options = Ui.Column(4, Ui.Toggle("Include copies of the master, artwork and stems", true, on => embed = on),
            Ui.Hint(Ui.Toggle("Include available acoustic analysis evidence", false, on => evidence = on), "Adds the saved acoustic timing analysis. It may contain lyrics and timings."));
        if (Ui.AskName(this, "Save Portable Project", "Protoke Project", options) is not { } name) return;
        if (name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name is "." or "..") studio.Tell("Choose a project name without \\ / : * ? \" < > |");
        else await studio.SaveProjectAsync(Path.Combine(folder, name), embed, evidence);
    }

    private void ShowProof(string file)
    {
        var window = Ui.Panel(this, "Proof Clip", 860, 540);
        var player = new MediaElement { Source = new Uri(file), LoadedBehavior = MediaState.Manual, UnloadedBehavior = MediaState.Close };
        var issue = Ui.Text("");
        player.MediaEnded += (_, _) => { player.Position = TimeSpan.Zero; player.Play(); };
        player.MediaFailed += (_, e) => issue.Text = $"The clip cannot be played here. {e.ErrorException?.Message}";
        window.Loaded += (_, _) => player.Play();
        window.Closed += (_, _) =>
        {
            player.Close();
            try { File.Delete(file); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // The engine's folder goes with it.
        };
        window.Background = System.Windows.Media.Brushes.Black;
        window.Content = new Grid { Children = { player, issue } };
        window.ShowDialog();
    }

    private async void ShowDiagnostics(bool checks = false)
    {
        Settings? report = null;
        if (!studio.Open || !await studio.RunAsync(async () => report = await studio.Api.RequestAsync<Settings>(checks ? "api/diagnostics/fixture" : "api/diagnostics", checks ? new { } : null)) || report is null) return;
        var text = Ui.Named(new TextBox { Text = report.Text("summary"), IsReadOnly = true, Width = 640, Height = 320, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, "Report");
        var results = report.Fields("report")?.Fields("fixture");
        List<string> actions = ["Copy Summary", "Save Bundle…", "Run Built-in Checks"];
        if (studio.Editable && report.Is("recoveryAvailable")) actions.Add("Reopen Last Project");
        var action = Ui.Ask(this, "Diagnostics", Ui.Column(9,
            Ui.Text("Review the local report before sharing. The bundle contains both views and a blank reproduction form."),
            Ui.Named(Ui.Choice([("summary", "Summary"), ("reportJSON", "Complete JSON")], "summary", key => text.Text = report.Text(key)), "View"), text,
            results is null ? null : Ui.Text(string.Join("  ·  ", results.OrderBy(item => item.Key, StringComparer.Ordinal).Select(item => $"{item.Key} · {results.Text(item.Key)}")))), [.. actions]);
        switch (action)
        {
            case 0:
                try { Clipboard.SetText(report.Text("summary") ?? ""); }
                catch (System.Runtime.InteropServices.ExternalException error) { studio.Tell(error.Message); } // Another program holds it.
                break;
            case 1:
                var dialog = new Microsoft.Win32.SaveFileDialog { Title = "Save Diagnostic Bundle", FileName = "Protoke Diagnostics.zip", Filter = "ZIP archive|*.zip" };
                if (dialog.ShowDialog(this) == true && await studio.RunAsync(() => studio.Api.RequestAsync<Settings>("api/diagnostics/save", new { snapshot = report.Find("snapshot"), path = dialog.FileName })))
                    studio.Tell("Diagnostic bundle saved.", problem: false);
                break;
            case 2: ShowDiagnostics(checks: true); break;
            case 3:
                string[] paths = [];
                if (await studio.RunAsync(async () => paths = (await studio.Api.RequestAsync<Settings>("api/diagnostics/recover", new { })).Texts("paths"))) await studio.AddSongsAsync(paths);
                break;
        }
    }

    private async void ChangeMusicPreset()
    {
        if (await studio.AutomationAsync() is not { } state) return;
        var chosen = state.Text("automationPreset") ?? "off";
        if (Ui.Ask(this, "Music Preset", Ui.Field("Preset", Ui.Choice(Presets.Select(name => (name, Ui.Title(name))), chosen, name => chosen = name)), "Apply") is not null)
            await studio.SwitchMusicPresetAsync(chosen);
    }

    private async void EditRoutes()
    {
        if (await studio.AutomationAsync() is not { } state) return;
        var routes = state.Rows("automationRoutes");
        if (routes.Length == 0) { studio.Tell("This look has no modulation routes."); return; }
        var overall = state.Number("automationIntensity") ?? 1;
        var editor = new ContentControl { Focusable = false };
        void Show(int index)
        {
            var route = routes[index];
            editor.Content = Ui.Column(8, Ui.Field("Strength", Ui.Number(route.Number("amount") ?? 1, -8, 8, "0.###", value => route.Put("amount", value))),
                Ui.Toggle("Enabled", route.Flag("enabled") ?? true, on => route.Put("enabled", on)));
        }
        Show(0);
        var action = Ui.Ask(this, "Edit Modulation", Ui.Column(9,
            Ui.Field("Route", Ui.Choice(routes.Select((route, index) => (index.ToString(), $"{route.Text("source")} · {route.Text("feature")} → {route.Text("parameter")}")), "0", key => Show(int.Parse(key)))),
            editor, Ui.Field("Overall intensity", Ui.Number(overall, 0, 1.5, "0.##", value => overall = value))), "Apply", "Save with Song");
        if (action is { } chosen) await studio.ApplyRoutesAsync(routes, overall, save: chosen == 1);
    }
}
