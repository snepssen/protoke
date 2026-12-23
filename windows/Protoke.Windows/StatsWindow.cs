using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Controls;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>Which looks were exported, and saving one as a preset.</summary>
internal sealed partial class StatsWindow
{
    private readonly Studio studio;
    private readonly Window window;
    private readonly ScrollViewer body = Ui.Scroll(new Grid());
    private readonly TextBlock summary = Ui.Text(""), issue = Ui.Note("", warning: true);
    private bool isOpen = true;

    public StatsWindow(Window owner, Studio studio)
    {
        this.studio = studio;
        window = Ui.Panel(owner, "Statistics & Presets", 750, 640);
        var done = Ui.Button("Done", window.Close, primary: true);
        done.IsCancel = true;
        var foot = Ui.Column(6, issue, Ui.Row(Ui.Button("Refresh", () => Load()), done));
        DockPanel.SetDock(foot, Dock.Bottom);
        DockPanel.SetDock(summary, Dock.Top);
        window.Content = new DockPanel { Margin = new Thickness(16), Children = { summary, foot, body } };
        window.Closed += (_, _) => isOpen = false;
    }

    public void ShowDialog()
    {
        Load();
        window.ShowDialog();
    }

    private async void Load(string? name = null, string? look = null)
    {
        body.IsEnabled = false;
        issue.Text = "";
        try
        {
            var stats = name is null ? await studio.Api.RequestAsync<RenderStatistics>("api/stats") : await studio.Api.RequestAsync<RenderStatistics>("api/stats/preset", new { name, look });
            if (!isOpen) return;
            studio.SavedLooks = stats.Presets;
            Build(stats);
        }
        catch (Exception error) when (Studio.Expected(error)) { if (isOpen) issue.Text = error.Message; }
        body.IsEnabled = true;
    }

    private static string Exports(int count) => $"{count} {(count == 1 ? "export" : "exports")}";
    private string Effect(string key) => studio.Defaults.Fields("motionOptions")?.Text(key) ?? Ui.Title(key);

    private void Build(RenderStatistics stats)
    {
        summary.Text = $"{stats.Total} completed {(stats.Total == 1 ? "export" : "exports")}";
        var effects = new Grid();
        foreach (var (title, counts) in new[] { ("Selected effects", stats.Choices), ("Effects in exports", stats.Effects) })
        {
            var list = Ui.Column(4, [Ui.Heading(title), .. counts.Select(effect => Ui.Text($"{Effect(effect.Key)} · {Exports(effect.Count)}")), counts.Length == 0 ? Ui.Note("No effects recorded") : null]);
            Grid.SetColumn(list, effects.ColumnDefinitions.Count);
            effects.ColumnDefinitions.Add(new ColumnDefinition());
            effects.Children.Add(list);
        }
        body.Content = Ui.Column(12,
            [stats.Total == 0 ? Ui.Text("Complete a video export to see usage and save its settings as a preset.") : effects,
             stats.Presets.Length > 0 ? Ui.Section("Saved presets", stats.Presets.Select(preset => Look(preset.Name, preset.Settings, null))) : null,
             stats.Popular.Length > 0 ? Ui.Section("Popular looks", stats.Popular.Select(look => Look(Describe(look.Settings), look.Settings, look))) : null]);
    }

    private UIElement Look(string title, Settings look, PopularLook? popular) => Ui.Column(4,
        Ui.Spread(Ui.Heading(title), popular is null ? null : Ui.Note(Exports(popular.Count)),
            Ui.Named(Ui.Button("Apply", () =>
            {
                window.Close();
                _ = studio.ApplyLookAsync(look);
            }, enabled: !studio.Locked), $"Apply {title}"),
            popular is null ? null : Ui.Named(Ui.Button("Save Preset…", () => { if (Ui.AskName(window, "Save Render Preset") is { } name) Load(name, popular.Id); }), $"Save preset for {title}")),
        Ui.Disclosure("Settings", false, _ => { }, look.Where(item => item.Value.ValueKind != JsonValueKind.Null).OrderBy(item => item.Key, StringComparer.Ordinal).Select(item => Ui.Note($"{Name(item.Key)}  {Value(item.Value)}"))),
        new Separator());

    private string Describe(Settings look)
    {
        var motion = look.Fields("motionControls");
        var effect = motion?.Is("frame") == true || motion is null && look.Text("visualMode") == "party" ? Effect(look.Text("partyEffect") ?? "shuffle")
            : motion is null && look.Text("visualMode") is { } mode ? Ui.Title(mode) : null;
        var labels = new[] { look.Text("lyricPalette"), look.Text("format") }.OfType<string>().Select(Ui.Title).Append(effect).OfType<string>().ToArray();
        return labels.Length == 0 ? "Render look" : string.Join(" · ", labels);
    }

    private static string Name(string key) => Ui.Title(Capitals().Replace(key, "$1 $2"));

    private static string Value(JsonElement value) => value.ValueKind switch
    {
        JsonValueKind.True => "On", JsonValueKind.False => "Off", JsonValueKind.Number => value.GetDouble().ToString("0.##"),
        JsonValueKind.String => value.GetString() is { Length: > 0 } text ? text : "Default",
        JsonValueKind.Array => string.Join(", ", value.EnumerateArray().Select(Value)),
        JsonValueKind.Object => string.Join(" · ", value.EnumerateObject().Select(field => $"{Name(field.Name)} {Value(field.Value)}")),
        _ => "Default"
    };

    [GeneratedRegex("([a-z])([A-Z])")]
    private static partial Regex Capitals();
}
