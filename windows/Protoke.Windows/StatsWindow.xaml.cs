using System.Globalization;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Protoke.Engine;

namespace Protoke.Windows;

public partial class StatsWindow : Window
{
    private readonly RenderService api;
    private readonly IReadOnlyDictionary<string, string> effectLabels;
    private readonly bool allowApply;
    private RenderStatistics? statistics;
    private bool closed;

    public RecordedLook? SelectedLook { get; private set; }

    public StatsWindow(RenderService api, IReadOnlyDictionary<string, string> effectLabels, bool allowApply)
    {
        this.api = api;
        this.effectLabels = effectLabels;
        this.allowApply = allowApply;
        InitializeComponent();
        Closed += (_, _) => closed = true;
    }

    private async void LoadStats(object sender, RoutedEventArgs e) => await UpdateStatistics();

    private async Task UpdateStatistics(string? name = null, string? id = null)
    {
        if (!RefreshButton.IsEnabled)
            return;
        RefreshButton.IsEnabled = History.IsEnabled = false;
        Issue.Text = "";
        Summary.Text = name is null ? "Loading render history…" : "Saving render preset…";
        try
        {
            statistics = name is null
                ? await api.RequestAsync<RenderStatistics>("api/stats")
                : await api.RequestAsync<RenderStatistics>("api/stats/preset", new { name, look = id });
            if (!closed)
            {
                Rebuild();
                if (name is not null)
                    Issue.Text = $"Saved “{name}” in Saved presets.";
            }
        }
        catch (Exception error) when (error is StudioException or HttpRequestException or JsonException or OperationCanceledException)
        {
            if (!closed)
                Issue.Text = error.Message;
        }
        finally
        {
            if (!closed)
            {
                Summary.Text = statistics is null ? "Render history unavailable" : Exports(statistics.Total, "completed ");
                RefreshButton.IsEnabled = History.IsEnabled = true;
            }
        }
    }

    private void Rebuild()
    {
        History.Children.Clear();
        if (statistics is not { } stats)
            return;
        if (stats.Total == 0)
        {
            History.Children.Add(Copy("Complete a video export to see effect usage and save its settings as a preset."));
            return;
        }
        if (!allowApply)
            History.Children.Add(Copy("Return to an editable queue to apply a look."));
        var effects = new Grid { Margin = new Thickness(0, 6, 0, 14) };
        effects.ColumnDefinitions.Add(new ColumnDefinition());
        effects.ColumnDefinitions.Add(new ColumnDefinition());
        effects.Children.Add(EffectGroup("Selected effects", stats.Choices));
        var used = EffectGroup("Effects in exports", stats.Effects);
        Grid.SetColumn(used, 1);
        effects.Children.Add(used);
        History.Children.Add(effects);

        if (stats.Presets.Length > 0)
        {
            History.Children.Add(Heading("Saved presets"));
            foreach (var preset in stats.Presets)
                History.Children.Add(LookCard(preset.Name, preset.Settings));
        }
        History.Children.Add(Heading("Popular looks"));
        foreach (var look in stats.Popular)
            History.Children.Add(LookCard(Describe(look.Settings), look.Settings, look));
    }

    private StackPanel EffectGroup(string title, EffectCount[] effects)
    {
        var list = new StackPanel { Margin = new Thickness(0, 0, 12, 0) };
        list.Children.Add(Heading(title));
        if (effects.Length == 0)
            list.Children.Add(Copy("No effects recorded"));
        foreach (var effect in effects)
            list.Children.Add(Copy($"{EffectName(effect.Key)}  ·  {Exports(effect.Count)}"));
        return list;
    }

    private Border LookCard(string title, RecordedLook look, PopularLook? popular = null)
    {
        var content = new StackPanel();
        content.Children.Add(Heading(title));
        content.Children.Add(Copy(popular is null ? Describe(look) : Exports(popular.Count)));
        var details = new StackPanel { Margin = new Thickness(10, 4, 0, 4) };
        foreach (var line in DescribeSettings(look))
            details.Children.Add(Copy(line));
        content.Children.Add(new Expander { Header = "Settings", Content = details, Margin = new Thickness(0, 5, 0, 6) });
        var actions = new WrapPanel();
        var apply = new Button { Content = "Apply", IsEnabled = allowApply };
        AutomationProperties.SetName(apply, $"Apply {title}");
        apply.Click += (_, _) =>
        {
            SelectedLook = look;
            DialogResult = true;
        };
        actions.Children.Add(apply);
        if (popular is not null)
        {
            var save = new Button { Content = "Save Preset…" };
            AutomationProperties.SetName(save, $"Save preset for {title}");
            save.Click += async (_, _) =>
            {
                if (PresetNameDialog.Ask(this, "Save Render Preset") is { } name)
                    await UpdateStatistics(name, popular.Id);
            };
            actions.Children.Add(save);
        }
        content.Children.Add(actions);
        var card = new Border
        {
            Child = content, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(5),
            Margin = new Thickness(0, 0, 0, 10), Padding = new Thickness(12, 8, 12, 10)
        };
        card.SetResourceReference(Border.BorderBrushProperty, SystemColors.ActiveBorderBrushKey);
        return card;
    }

    private string Describe(RecordedLook look)
    {
        var palette = LyricPalette.Themes.FirstOrDefault(theme => theme.Key == look.LyricPalette)?.Name ?? "Custom";
        var motion = look.MotionControls?.Frame == true || (look.MotionControls is null && look.VisualMode == "party")
            ? EffectName(look.PartyEffect ?? "shuffle")
            : look.MotionControls is null ? Label(look.VisualMode ?? "still") : "Frame motion off";
        return $"{palette} · {Label(look.Format ?? "landscape")} · {motion}";
    }

    private IEnumerable<string> DescribeSettings(RecordedLook look)
    {
        yield return $"Lyrics · {look.Font ?? "Default font"} · {Label(look.SizeMode ?? "default")} · {look.Active ?? "Default colour"}";
        if (look.ActiveColors is { Length: > 0 })
            yield return $"Randomised lyric colours · {string.Join(", ", look.ActiveColors)}";
        if (look.MotionControls is { } motion)
        {
            yield return Channel("Frame motion", motion.Frame, motion.FrameSpeed, motion.FrameStrength);
            yield return Channel("Edge lighting", motion.Lights, motion.LightsSpeed, motion.LightsStrength);
            yield return Channel("Hue shifts", motion.Hue, motion.HueSpeed, motion.HueStrength);
            if (look.PartyEffect == "shuffle" && motion.Frame)
                yield return motion.Enabled.Length == 0 ? "Shuffle · No effects selected"
                    : $"Shuffle · {string.Join(", ", motion.Enabled.Select(EffectName))}";
        }
        yield return look.Bpm is > 0 ? $"Tempo · {look.Bpm} BPM" : "Tempo · Automatic";
        yield return $"Equaliser · {Label(look.Waveform ?? "default")}";
        if (look.FaceExpression is { } expression)
            yield return $"Face · {Label(expression)} · {Label(look.FaceStyle ?? "solid")} · {Label(look.FacePlacement ?? "upper")}";
        if (look.ExtremeMode == true)
            yield return "Extreme Strobe was enabled for this export.";
    }

    private static string Channel(string label, bool enabled, double speed, double strength) =>
        enabled ? $"{label} · {speed:0.##}× · {strength:0%}" : $"{label} · Off";

    private string EffectName(string key) => effectLabels.TryGetValue(key, out var label) ? label : Label(key);
    internal static string Label(string key) => CultureInfo.CurrentCulture.TextInfo.ToTitleCase(key.Replace('-', ' '));
    private static string Exports(int count, string qualifier = "") =>
        $"{count} {qualifier}{(count == 1 ? "export" : "exports")}";
    private static TextBlock Heading(string text) => new()
    {
        Text = text, FontSize = 15, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap,
        Margin = new Thickness(0, 0, 0, 4)
    };
    private static TextBlock Copy(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap };
}
