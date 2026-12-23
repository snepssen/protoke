using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>The face's geometry, colour and performance strengths, with an animated preview of the shapes.</summary>
internal sealed class FaceEditorWindow
{
    private readonly StudioWindow owner;
    private readonly Studio studio;
    private readonly Window window;
    private readonly FacePreview canvas = new();
    private readonly ScrollViewer body = Ui.Scroll(new Grid());
    private readonly TextBlock issue = Ui.Note("", warning: true);
    private readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private string page = "appearance";
    private int revision;
    private bool isOpen = true;

    public FaceEditorWindow(StudioWindow owner, Studio studio)
    {
        (this.owner, this.studio) = (owner, studio);
        window = Ui.Panel(owner, "Face Editor", 820, 660);
        var portrait = studio.Settings.Text("format") == "portrait";
        canvas.Initialize(studio.Previewed?.Cover ?? studio.Settings.Text("cover"), portrait);
        canvas.Height = portrait ? 292 : 172;
        Ui.Named(canvas, "Animated face preview");
        var done = Ui.Button("Done", window.Close, primary: true);
        done.IsCancel = true;
        done.HorizontalAlignment = HorizontalAlignment.Right;
        DockPanel.SetDock(done, Dock.Bottom);
        var left = Ui.Column(10, Ui.Heading("Animated preview"), canvas, issue, Ui.Note("Performance settings never change the face preset."));
        left.Width = 300;
        DockPanel.SetDock(left, Dock.Left);
        window.Content = new DockPanel { Margin = new Thickness(16), Children = { done, left, body } };
        settle.Tick += (_, _) => { settle.Stop(); Animate(); };
        window.Closed += (_, _) =>
        {
            isOpen = false;
            settle.Stop();
            canvas.Stop();
        };
    }

    public void ShowDialog()
    {
        Build();
        Paint();
        Animate();
        window.ShowDialog();
    }

    private Settings Settings => studio.Settings;
    private FacePreset? Preset => studio.Faces.FirstOrDefault(face => face.Name == Settings.Text("faceExpression"));
    private Settings Dials => Settings.Fields("faceDials") ?? Preset?.Dials ?? studio.Faces.FirstOrDefault()?.Dials ?? [];
    private string Colour => Settings.Text("faceColor") is { Length: > 0 } own ? own : Settings.Text("accent") ?? "#FFD400";

    /// <summary>A click that rebuilds the page finishes first.</summary>
    private void Rebuild() => window.Dispatcher.BeginInvoke(Build);

    private void Paint() => canvas.SetAppearance(Ui.Parse(Colour), Settings.Is("faceGlow"), Settings.Number("faceScale") ?? 0.62,
        studio.Defaults.Fields("facePlacementRatios")?.Number(Settings.Text("facePlacement") ?? "upper") ?? 0.34);

    private void Settle()
    {
        settle.Stop();
        settle.Start();
    }

    private async void Animate()
    {
        var asked = ++revision;
        if (Dials.Count == 0) return;
        try
        {
            var animation = await studio.Api.RequestAsync<FaceAnimation>("api/face/preview", new
            {
                dials = Dials, style = Settings.Text("faceStyle") ?? "solid", columns = Settings.Number("faceColumns") ?? 36, motion = Settings.Number("faceMotion") ?? 1
            });
            if (!isOpen || asked != revision) return;
            canvas.SetAnimation(animation);
            issue.Text = "";
        }
        catch (Exception error) when (Studio.Expected(error)) { if (isOpen && asked == revision) issue.Text = error.Message; }
    }

    private async void Store(string action, object body, string? select)
    {
        try
        {
            studio.Faces = (await studio.Api.RequestAsync<FaceCatalogue>($"api/face/{action}", body)).Presets;
            if ((studio.Faces.FirstOrDefault(face => face.Name == select) ?? studio.Faces.FirstOrDefault()) is { } chosen) studio.ApplyFace(chosen);
            if (!isOpen) return;
            Build();
            Paint();
            Animate();
        }
        catch (Exception error) when (Studio.Expected(error)) { if (isOpen) issue.Text = error.Message; }
    }

    private void Save()
    {
        if (Ui.AskName(window, "Save Face Preset") is not { } name) return;
        if (studio.Faces.Any(face => !face.Builtin && face.Name == name) && Ui.Ask(window, "Replace Face Preset?", $"Save these face settings over “{name}”?", "Replace") is null) return;
        var saved = new Settings(Dials);
        saved.Put("motion", Settings.Number("faceMotion") ?? 1);
        Store("save", new { name, dials = saved }, name);
    }

    private void Build()
    {
        var chooser = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var (key, title) in new[] { ("appearance", "Appearance"), ("performance", "Performance"), ("shape", "Advanced shape") })
        {
            var tab = new RadioButton { Content = title, IsChecked = page == key, GroupName = "face", Margin = new Thickness(0, 0, 16, 0) };
            tab.Checked += (_, _) => { page = key; Rebuild(); };
            chooser.Children.Add(tab);
        }
        body.Content = Ui.Pad(Ui.Column(10, [chooser, .. page switch { "performance" => Performance(), "shape" => Shape(), _ => Appearance() }]), new Thickness(18, 0, 12, 0));
    }

    private StackPanel Amount(string label, string key, double fallback, double low, double high, Func<double, string> format, bool moves = false) =>
        Ui.Range(label, Settings.Number(key) ?? fallback, low, high, format, value =>
        {
            studio.Set(key, value);
            Paint();
            if (moves) Settle();
        });

    private UIElement?[] Appearance() =>
    [
        Ui.Field("Expression", Ui.Choice(owner.FaceChoices(" · Render look"), Settings.Text("faceExpression"), name =>
        {
            if (studio.Faces.FirstOrDefault(face => face.Name == name) is not { } preset) return;
            studio.ApplyFace(preset);
            Rebuild();
            Settle();
        })),
        Ui.Row(Ui.Button("Save Face Preset…", Save), Preset is { Builtin: false } own ? Ui.Button("Delete Preset…", () =>
        {
            if (Ui.Ask(window, "Delete Face Preset?", $"Remove “{own.Label}” from saved expressions?", "Delete") is not null) Store("delete", new { name = own.Name }, null);
        }) : null),
        Ui.Field("Placement", Ui.Choice(studio.Defaults.Texts("facePlacements").Select(name => (name, Ui.Title(name))), Settings.Text("facePlacement"), name => { studio.Set("facePlacement", name); Paint(); })),
        Ui.Field("Style", Ui.Choice(owner.FaceStyles, Settings.Text("faceStyle"), style => { studio.Set("faceStyle", style); Rebuild(); Settle(); })),
        Settings.Text("faceStyle") == "matrix" ? Ui.Field("LED columns", Ui.Number(Settings.Number("faceColumns") ?? 36, 20, 160, "0", columns => { studio.Set("faceColumns", Math.Round(columns)); Settle(); })) : null,
        Ui.Field("Face colour", Ui.Colour("Face colour", Colour, colour => { studio.Set("faceColor", colour); Paint(); })),
        Ui.Button("Use Sung-word Colour", () => { studio.Set("faceColor", ""); Paint(); Rebuild(); }),
        Ui.Toggle("Glow", Settings.Is("faceGlow"), on => { studio.Set("faceGlow", on); Paint(); }),
        Amount("Size", "faceScale", 0.62, 0.2, 1.1, Ui.Percent), Amount("Head motion", "faceMotion", 1, 0, 2, value => $"{value:0.00}×", moves: true),
        Ui.Hint(Amount("Blink interval", "faceBlink", 5, 2, 14, value => $"{value:0.0} s"), "Time between blinks in exported videos")
    ];

    private UIElement?[] Performance()
    {
        List<UIElement?> rows = [owner.VisorProfile(Rebuild)];
        if (owner.HasPerformance)
            rows.AddRange(
            [
                owner.VisorAmount("Eyes", "eyes", 0.70), owner.VisorAmount("Articulation", "articulation", 0.55), owner.VisorAmount("Expression", "expression", 0.70),
                owner.VisorAmount("Rhythmic motion", "rhythm", 0.66), owner.VisorAmount("Glow response", "glow", 0.72),
                owner.VisorFlag("Reduced motion", "reduceMotion", false), owner.VisorFlag("Reduced flashing", "reduceFlashing", true), owner.VisorFlag("Pitch colour", "hue", false),
                Ui.Disclosure("Acoustic interpretations", false, _ => { }, new[]
                {
                    ("Low resonance", "low resonance"), ("Narrow tones", "narrow tone"), ("Frication", "frication"),
                    ("Pitch-register response", "register"), ("Rhythmic pulses", "pulses"), ("Retrigger light accents", "retrigger")
                }.Select(row => owner.VisorFlag(row.Item1, row.Item2, true)))
            ]);
        if (Settings.Text("faceStyle") != "matrix" || Settings.Text("faceVisor") != "curved") return [.. rows];
        rows.AddRange(
        [
            Ui.Heading("Curved visor"), owner.VisorAmount("Muzzle depth", "muzzleDepth", 0.45, 0.22, 0.72), owner.VisorAmount("Horizontal curve", "curvature", 0.72, 0.25),
            owner.VisorAmount("Vertical curve", "verticalCurvature", 0.66, 0.25), owner.VisorFlag("Show visor shell", "showShell", false, Rebuild)
        ]);
        if (Settings.Fields("visorControls")?.Is("showShell") == true) rows.AddRange([owner.VisorAmount("Shell opacity", "shell", 0.58), owner.VisorAmount("Reflectivity", "reflectivity", 0.32)]);
        return [.. rows];
    }

    private UIElement?[] Shape() => [.. new[] { ("Eyes", "eye"), ("Mouth", "mouth"), ("Contours", "face") }.Select(group =>
    {
        var (title, key) = group;
        var limits = studio.Defaults.Fields("faceDials")?.Fields(key) ?? [];
        var values = key == "face" ? Dials : Dials.Fields(key) ?? [];
        return (UIElement?)Ui.Section(title, limits.Keys.Where(name => name != "motion").Order(StringComparer.Ordinal).Select(name =>
        {
            var range = limits.List(name);
            if (range.Length != 2) return null;
            return (UIElement?)Ui.Range(Ui.Title(name), values.Number(name) ?? 0, range[0].GetDouble(), range[1].GetDouble(), value => $"{value:0.00}", value =>
            {
                var dials = new Settings(Dials);
                if (key == "face") dials.Put(name, value);
                else
                {
                    var part = dials.Fields(key) ?? [];
                    part.Put(name, value);
                    dials.Put(key, part);
                }
                studio.Set("faceDials", dials);
                Settle();
            });
        }));
    })];
}
