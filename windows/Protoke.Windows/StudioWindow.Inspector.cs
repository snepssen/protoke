using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media;
using Protoke.Engine;

namespace Protoke.Windows;

/// <summary>
/// Studio: everything about how the video looks. Before preparation the settings travel with Prepare; after it they change
/// the preview from the analysis that is there.
/// </summary>
public sealed partial class StudioWindow
{
    private string Mode => studio.Settings.Text("compositionMode") ?? "auto";
    private bool Directed => studio.Settings.Is("director");

    private StackPanel StudioInspector()
    {
        var chooser = new System.Windows.Controls.Primitives.UniformGrid { Columns = 3 };
        foreach (var (key, title) in new[] { ("look", "Look"), ("character", "Character"), ("effects", "Effects") })
        {
            var tab = new RadioButton { Content = title, IsChecked = inspectorTab == key, GroupName = "inspector", HorizontalAlignment = HorizontalAlignment.Center };
            tab.Checked += (_, _) => { inspectorTab = key; Refresh(); };
            chooser.Children.Add(tab);
        }
        return Ui.Column(12, [chooser, .. inspectorTab switch
        {
            "character" => CharacterSections(), "effects" => EffectSections(), _ => LookSections()
        }]);
    }

    // Look

    private UIElement?[] LookSections()
    {
        var settings = studio.Settings;
        var footer = Mode switch
        {
            "artwork" => "The artwork fills the frame and the lyrics sit over it. No character is added.",
            "protogen" => "The face is the subject on black or a dark atmosphere, with the lyrics below.",
            "hybrid" => "The artwork and the face share the frame. Place the face in Character.",
            "legacy" => "A layout saved before E27. Choose a mode to use the current composition.",
            _ => "Artwork when the song has artwork; the character joins for songs marked Character in Media."
        };
        (string, string)[] modes = [("auto", "Automatic"), ("artwork", "Artwork"), ("protogen", "Protogen"), ("hybrid", "Hybrid")];
        var fonts = studio.Defaults.Texts("fonts");
        var font = settings.Text("font") ?? "";
        var focus = FocusPlacement.IsOn(settings);
        if (font.Length > 0 && !fonts.Contains(font)) fonts = [font, .. fonts];
        var custom = new TextBox { Text = font };
        custom.KeyDown += (_, e) => { if (e.Key == System.Windows.Input.Key.Enter) studio.Set("font", custom.Text.Trim(), rebuild: true); };
        FrameworkElement Swatch(string label, string key) =>
            Ui.Enable(Ui.Field(label, Ui.Colour(label, settings.Text(key) ?? "#FFFFFF", colour => _ = studio.SetColourAsync(key, colour))), !Directed);

        List<UIElement?> sections =
        [
            Ui.Section("Composition",
            [
                Pick("Composition", "compositionMode", Mode == "legacy" ? [.. modes, ("legacy", "Saved layout")] : modes, rebuild: true),
                Mode is "protogen" or "legacy" ? null : Pick("Artwork framing", "artworkFraming", [("auto", "Automatic"), ("cover", "Cover"), ("fit", "Fit")])
            ], footer),
            ArtworkSection(),
            Ui.Section("Lyrics",
            [
                Pick("Display", "lyricDisplay", [("lines", "Lines"), ("focus", "Fixed Focus")], rebuild: true),
                focus ? null : Ui.Field("Visible lines", Ui.Choice([("1", "One"), ("2", "Two"), ("3", "Three"), ("4", "Four"), ("5", "Five")], $"{settings.Number("lineCount") ?? 2:0}", lines => studio.Set("lineCount", int.Parse(lines)))),
                Pick("Typeface", "font", fonts.Select(name => (name, name))),
                focus ? null : Pick("Size", "sizeMode", [("big", "Large"), ("default", "Standard"), ("dense", "Compact")]),
                focus ? null : Pick("Position", "lyricPosition", [("lower", "Lower third"), ("center", "Centre")]),
                .. focus ? FocusControls() : [],
                studio.Track is { } track ? Highlighting(track) : null,
                Swatch("Highlight colour", "accent"),
                Directed ? Ui.Note("Auto Director chooses the lyric colours to suit the artwork. Turn it off in Effects to set your own.") : null,
                Group("More lyric options",
                    Ui.Enable(Ui.Field("Colour theme", Ui.Choice(studio.Rules.Palettes.Select(name => (name, Ui.Title(name))), settings.Text("lyricPalette") ?? "custom", name => _ = studio.SelectPaletteAsync(name))), !Directed),
                    Swatch(focus ? "Lingering text" : "Active line", "active"), Swatch(focus ? "Upcoming text" : "Inactive lines", "inactive"),
                    Ui.Enable(Ui.Toggle(focus ? "Vary the highlight by line" : "Vary the active line colour", settings.List("activeColors").Length > 0, on => _ = studio.VaryColoursAsync(on)), !Directed),
                    focus ? null : Pick("Spacing", "spacing", [("tight", "Tight"), ("normal", "Normal"), ("wide", "Wide")]),
                    focus ? null : Flag("Smart size", "smartSize"), Ui.Hint(Ui.Field("Custom typeface", custom), "Type a name and press Enter"))
            ])
        ];
        if (studio.SavedLooks is { Length: > 0 } looks)
        {
            var chosen = 0;
            sections.Add(Ui.Section("Saved looks",
            [
                Ui.Field("Look", Ui.Choice(looks.Select((look, index) => (index.ToString(), look.Name)), "0", key => chosen = int.Parse(key))),
                Ui.Button("Apply Saved Look", () => _ = studio.ApplyLookAsync(looks[chosen].Settings))
            ]));
        }
        return [.. sections];
    }

    /// <summary>The controls of Fixed Focus: where the active text stands and what is shown beside it.</summary>
    private UIElement?[] FocusControls()
    {
        List<UIElement?> controls =
        [
            Ui.Hint(Amount("Size", "focusSize", .12, .04, .4), "One size for the whole song."),
            Ui.Hint(Amount("Box width", "focusWidth", .44, .1, .95), "The space kept for the active text. Upcoming text starts after it, whatever the word."),
            Ui.Note("The longest word has to fit its box. A wider box allows larger text."),
            Pick("Alignment", "focusAlign", [("left", "Left"), ("center", "Centre"), ("right", "Right")]),
            Amount("Horizontal", "focusX", .3, .05, .95), Amount("Vertical", "focusY", .74, .05, .95),
            Ui.Note("You can also drag the text in the preview."),
            Ui.Named(Ui.Button("Reset", () =>
            {
                foreach (var (key, value) in FocusPlacement.Standard) studio.Set(key, value);
                Refresh();
            }), "Reset lyric position"),
            Ui.Hint(Ui.Range("Linger", studio.Settings.Number("focusLinger") ?? 0, 0, 2, value => $"{value:0.0} s", value => studio.Set("focusLinger", value)),
                "How long text stays after its sound ends. The next text always starts on time."),
            Pick("Upcoming text", "focusAhead", [("none", "None"), ("segments", "Segments"), ("words", "Words")], rebuild: true)
        ];
        if (FocusPlacement.ShowsUpcoming(studio.Settings))
            controls.AddRange(
            [
                Ui.Field("How many", Ui.Choice(Enumerable.Range(1, 5).Select(count => ($"{count}", $"{count}")), $"{studio.Settings.Number("focusCount") ?? 3:0}", count => studio.Set("focusCount", int.Parse(count)))),
                Pick("Position", "focusNextPlace", [("right", "Right of the active text"), ("below", "Below the active text")]),
                Pick("Arrangement", "focusFlow", [("horizontal", "Row"), ("vertical", "Stack")]),
                Group("Upcoming text style", Amount("Size", "focusNextSize", .42, .2, .9), Amount("Opacity", "focusOpacity", .7, .1, 1), Amount("Spacing", "focusSpacing", .3, 0, 1.5),
                    Amount("Across", "focusNextX", 0, -.9, .9), Amount("Down", "focusNextY", 0, -.9, .9))
            ]);
        return [.. controls];
    }

    // The director

    private List<UIElement?> DirectorSections()
    {
        var prepared = studio.Track is not null;
        List<UIElement?> appearance = [Flag("Auto Director", "director", rebuild: true)];
        if (Directed)
            appearance.AddRange(
            [
                Ui.Field("Profile", Ui.Choice([("precision", "Precision Karaoke"), ("gentle", "Gentle Motion"), ("cinematic", "Cinematic"), ("electronic", "Electronic"), ("party", "Party Hard")],
                    studio.Settings.Text("directorProfile") ?? "cinematic", name => _ = studio.SelectDirectorProfileAsync(name))),
                Ui.Hint(Pick("Intensity", "directorIntensity", [("low", "Low · steady"), ("moderate", "Moderate · musical"), ("high", "High · energetic"), ("maximum", "Maximum · dense")]), "How dramatic the execution is"),
                Ui.Hint(Pick("Creativity", "directorCreativity", [("low", "Low · stable picture"), ("moderate", "Moderate · shapes"), ("high", "High · evolving scenes"), ("maximum", "Maximum · experimental")]), "How adventurous the interpretation is"),
                Ui.Hint(Pick("Aesthetic", "directorAesthetic", [("simple", "Simple"), ("elegant", "Elegant"), ("lovely", "Lovely"), ("wild", "Wild")]), "The visual style of the treatment"),
                Ui.Hint(Ui.Button("Regenerate", () => _ = studio.RedirectAsync(), enabled: !studio.Directing), "A new seeded arrangement from the same analysis. Nothing is recognised again."),
                Ui.Note(studio.DirectorSummary ?? (!prepared ? "The arrangement is made when the song is prepared."
                    : studio.Settings.Text("directorGeneration") is "e54" or "e27" ? "This song keeps the arrangement it was saved with. Regenerate it, or choose a performance, for the new one."
                    : "The arrangement stays with the song until you regenerate it."))
            ]);
        if (Directed)
            appearance.AddRange([Flag("Reduced motion", "directorReducedMotion"), Flag("Reduced flashing", "directorReducedFlashing"), Group("Direction details",
                Pick("Lyric pitch", "directorPitch", [("off", "Off"), ("subtle", "Subtle"), ("expressive", "Expressive")]),
                Keep("Keep palette when regenerating", "palette"), Keep("Keep layout when regenerating", "layout"), Keep("Keep character direction when regenerating", "character"))]);
        List<UIElement?> sections = [Ui.Section("Auto Director", appearance)];
        if (Directed && Mode != "legacy") sections.Add(Ui.Section("Director's effects", PerformanceControls()));
        sections.Add(Ui.Section("", [Ui.Hint(Amount("Absurdity", "directorAbsurdity", 0, 0, 1),
            "How far past good taste everything goes: the picture bends, figures wobble, ribbons and bars overreach. Lyrics stay where they are.")]));
        return sections;
    }

    private UIElement ArtworkSection()
    {
        var prepared = studio.Track is not null;
        var replace = Ui.Enable(Ui.Row(
            Ui.Button("Replace Artwork…", () => { if (Ui.PickFiles(this, "Choose artwork", Ui.Images).FirstOrDefault() is { } path) _ = studio.ReplaceArtworkAsync(path); }),
            Ui.Hint(Ui.Button("Procedural", () => _ = studio.ReplaceArtworkAsync(null)), "Use a generated background instead of the artwork")), prepared);
        return Ui.Section("Artwork", [replace], prepared ? null : "Choose artwork for a song in Media before preparing.");
    }

    /// <summary>Only for songs saved with a preset that Auto Director has replaced.</summary>
    private UIElement? OlderAutomationSection() => studio.Track is null || !studio.OlderAutomation || studio.Settings.Is("director") ? null :
        Ui.Section("Older musical preset", [Ui.Button("Remove", () => _ = studio.RemoveOlderAutomationAsync())], "This song keeps its look until you remove the preset.");

    private CheckBox Keep(string label, string key) => Ui.Toggle(label, studio.Settings.Texts("directorLocks")?.Contains(key) == true, on =>
    {
        var locks = (studio.Settings.Texts("directorLocks") ?? []).Where(name => name != key);
        studio.Set("directorLocks", (on ? locks.Append(key) : locks).Order().ToArray());
    });

    /// <summary>The director's effects: a switch for each, and what can be set about it.</summary>
    private IEnumerable<UIElement?> PerformanceControls()
    {
        var settings = studio.Settings;
        var hasArtwork = (studio.Previewed?.Cover ?? settings.Text("cover")) is not null;
        foreach (var effect in EffectRules.Shown(studio.Rules.Effects, settings, hasArtwork))
        {
            var isOn = EffectRules.IsOn(effect.Id, settings);
            yield return Ui.Hint(Ui.Toggle(effect.Title, isOn, on => studio.Change(changed => EffectRules.Turn(effect.Id, on, changed))), effect.About);
            if (!isOn) continue;
            List<UIElement?> inside = [Ui.Range(effect.Strength, EffectRules.Amount(effect.Id, settings), 0, 2, Ui.Percent, amount =>
            {
                var changed = new Settings().With(settings);
                EffectRules.SetAmount(effect.Id, amount, changed);
                studio.Set("directorEffects", changed.Fields("directorEffects"));
            })];
            if (effect.Id == "bars")
            {
                var stems = (studio.Track?.Summary.AcousticSources ?? []).Where(stem => stem.Role is not ("master" or "vocals" or "backing-vocals")).ToArray();
                (string, string)[] sounds = [("master", "Whole song"), .. stems.Length > 1 ? new[] { ("instruments", "All instruments") } : [], .. stems.Select(stem => (stem.Id, Ui.Title(stem.Id)))];
                inside.AddRange([
                    Ui.Hint(Amount("Height", "directorBarHeight", .48, .05, 1.5), "How tall the loudest bar wants to be, of the picture's height"),
                    Ui.Hint(Amount("Baseline", "directorBarBaseline", .661, .05, .98), "Where the bars stand, from the top of the picture"),
                    Ui.Hint(Amount("Maximum reach", "directorBarReach", .351, .05, 1.5), "No bar goes further than this. Large values let them leave the picture."),
                    Pick("Left side", "directorBankLeft", sounds), Pick("Right side", "directorBankRight", sounds)]);
            }
            if (effect.Id == "subjects") inside.Add(Pick("Together or apart", "directorSubjects", [("independent", "Each to their own voice"), ("collective", "Together")]));
            yield return Group($"{effect.Title}: settings", [.. inside]);
        }
        if (!EffectRules.ShowsArtwork(settings, hasArtwork) || Mode == "hybrid")
            yield return Ui.Hint(Pick("Head movement", "directorDance", [("automatic", "Automatic"), ("infinity", "Figure eight"), ("sway", "Sway"), ("nod", "Nod"), ("still", "Still")]),
                "On the song's beat. It rests where the beat is unsure. Mouth and eyes stay as they are.");
        if (EffectRules.KeepsOlderArrangement(settings)) yield return Ui.Note("This song keeps an earlier arrangement. Regenerate it to choose its effects one by one.");
        else if (settings.Text("directorArtwork") == "static")
        {
            yield return Ui.Note("This profile keeps the artwork still.");
            yield return Ui.Button("Let the Artwork Move", () => studio.Set("directorArtwork", "depth", rebuild: true));
        }
    }

    // Character

    private UIElement?[] CharacterSections()
    {
        var settings = studio.Settings;
        if (!(Mode is "protogen" or "hybrid" or "legacy" || Mode == "auto" && studio.Songs.Any(song => song.Face)))
            return
            [
                Ui.Section("Character",
                [
                    Ui.Button("Use Protogen", () => studio.Set("compositionMode", "protogen", rebuild: true)), Ui.Button("Use Hybrid", () => studio.Set("compositionMode", "hybrid", rebuild: true))
                ], Mode == "artwork" ? "Artwork mode shows the artwork without a character." : "Automatic composition adds the character only to songs marked Character in Media.")
            ];

        var expression = settings.Text("faceExpression") ?? "";
        var preset = studio.Faces.FirstOrDefault(face => face.Name == expression);
        var isCustom = settings.Fields("faceDials") is { } dials && preset?.Dials.Matches(dials) != true;
        var matrix = settings.Text("faceStyle") == "matrix";
        return
        [
            Ui.Section("Character",
            [
                Ui.Toggle("Show character", settings.Flag("compositionFace") ?? true, on => studio.Set("compositionFace", on)),
                Ui.Field("Face preset", Ui.Choice(FaceChoices(" · Saved look"), expression, name =>
                {
                    if (studio.Faces.FirstOrDefault(face => face.Name == name) is { } chosen) studio.ApplyFace(chosen);
                })),
                isCustom ? Ui.Note("Custom dials, edited in the Face Editor.") : null,
                Pick("Style", "faceStyle", FaceStyles, rebuild: true),
                matrix ? Ui.Hint(Pick("Visor", "faceVisor", [("flat", "Flat"), ("curved", "Curved")]), "Curved projects the LEDs on an invisible visor surface in the native renderer. Compatibility uses the flat face.") : null,
                Amount("Size", "faceScale", 0.62, 0.2, 1.1),
                Pick("Position", "facePlacement", studio.Defaults.Texts("facePlacements").Select(name => (name, Ui.Title(name)))),
                Mode == "hybrid" ? Pick("Side", "compositionSide", [("auto", "Automatic"), ("left", "Left"), ("right", "Right")]) : null
            ]),
            Ui.Section("Performance",
            [
                VisorProfile(Refresh), Flag("Glow", "faceGlow"),
                HasPerformance ? VisorAmount("Glow response", "glow", 0.72) : null,
                HasPerformance ? VisorFlag("Reduced motion", "reduceMotion", false) : null,
                Ui.Hint(Flag("Follow acoustic events", "faceSound"), "Use vocal activity for articulation and light, and musical structure for movement. Lyric timing is unchanged."),
                Ui.Button("Regenerate Performance", () => studio.Set("visorSeed", Random.Shared.Next(1, int.MaxValue)), enabled: studio.Track is not null)
            ], "Performance settings never change the face preset."),
            Ui.Hint(Ui.Button("Face Editor…", () => { if (!studio.Locked) new FaceEditorWindow(this, studio).ShowDialog(); Refresh(); }),
                "Geometry dials, colour, LED columns, visor shape and shell, channel strengths and presets")
        ];
    }

    internal IEnumerable<(string, string)> FaceStyles =>
        (studio.Defaults.Texts("faceStyles") is { Length: > 0 } styles ? styles : ["solid", "matrix"]).Select(style => (style, style == "solid" ? "Smooth" : Ui.Title(style)));

    internal IEnumerable<(string, string)> FaceChoices(string suffix)
    {
        var expression = studio.Settings.Text("faceExpression") ?? "";
        var known = studio.Faces.Select(face => (face.Name, face.Label));
        return expression.Length == 0 || studio.Faces.Any(face => face.Name == expression) ? known : known.Prepend((expression, expression + suffix));
    }

    internal bool HasPerformance => studio.Settings.Text("visorPerformance") is not (null or "classic");

    internal Grid VisorProfile(Action changed) => Ui.Field("Profile", Ui.Choice((studio.Defaults.Texts("visorProfiles") is { Length: > 0 } names ? names : ["classic"]).Select(name => (name, Ui.Title(name))),
        studio.Settings.Text("visorPerformance") ?? "classic", profile => { studio.Set("visorPerformance", profile); changed(); }));

    internal StackPanel VisorAmount(string label, string key, double fallback, double low = 0, double high = 1) =>
        Ui.Range(label, studio.Settings.Fields("visorControls")?.Number(key) ?? fallback, low, high, Ui.Percent, value => studio.SetField("visorControls", key, value));

    internal CheckBox VisorFlag(string label, string key, bool fallback, Action? changed = null) =>
        Ui.Toggle(label, studio.Settings.Fields("visorControls")?.Flag(key) ?? fallback, on => { studio.SetField("visorControls", key, on); changed?.Invoke(); });

    // Effects

    private Settings Motion
    {
        get
        {
            if (studio.Settings.Fields("motionControls") is { } configured) return configured;
            // A look saved before the channels had their own controls.
            var channels = studio.Defaults.Fields("motionDefaults") ?? [];
            if (!studio.Settings.ContainsKey("motionControls")) return channels;
            var mode = studio.Settings.Text("visualMode");
            channels.Put("frame", mode == "party");
            channels.Put("lights", mode is "party" or "ambient");
            channels.Put("hue", mode == "party");
            return channels;
        }
    }

    private void SetMotion(string key, object value, bool rebuild = false)
    {
        var channels = Motion;
        channels.Put(key, value);
        studio.Set("motionControls", channels, rebuild);
    }

    private UIElement?[] EffectSections()
    {
        var motion = Motion;
        var names = studio.Defaults.Fields("motionOptions") ?? [];
        string[] order = ["shuffle", "bounce", "pulse", "bloom", "crest", "roll", "wave", "stretch", "vhs"];
        string[] effects = [.. order.Where(names.ContainsKey), .. names.Keys.Except(order).Order()];
        string Name(string effect) => names.Text(effect) ?? effect;
        CheckBox Channel(string label, string key) => Ui.Toggle(label, motion.Is(key), on => SetMotion(key, on, rebuild: true));
        StackPanel Slide(string label, string key, double fallback, double low = 0, double high = 1, bool times = false) =>
            Ui.Range(label, motion.Number(key) ?? fallback, low, high, times ? value => $"{value:0.00}×" : Ui.Percent, value => SetMotion(key, value));

        var shows = EffectRules.ShowsMotion(studio.Settings);
        List<UIElement?> movement = Directed ? [Ui.Hint(Flag("Use with the director", "directorMotion", rebuild: true), "Bends and lights everything behind the character and the lyrics, on top of the director's effects")] : [];
        if (shows) movement.Add(Channel("Frame motion", "frame"));
        if (shows && motion.Is("frame"))
        {
            movement.Add(Pick("Effect", "partyEffect", effects.Select(effect => (effect, Name(effect))), rebuild: true));
            if (studio.Settings.Text("partyEffect") == "shuffle")
                movement.Add(Group("In the shuffle", [.. effects.Where(effect => effect != "shuffle").Select(effect => Ui.Toggle(Name(effect), motion.Texts("enabled").Contains(effect), on =>
                {
                    var selected = Motion.Texts("enabled").ToHashSet();
                    if (on) selected.Add(effect); else selected.Remove(effect);
                    SetMotion("enabled", effects.Where(selected.Contains).ToArray());
                }))]));
            movement.Add(Ui.Field("Speed", Ui.Choice([("0.5", "½×"), ("1", "1×"), ("2", "2×")], (motion.Number("frameSpeed") ?? 1).ToString(System.Globalization.CultureInfo.InvariantCulture),
                speed => SetMotion("frameSpeed", double.Parse(speed, System.Globalization.CultureInfo.InvariantCulture)))));
            movement.Add(Slide("Strength", "frameStrength", 0.8));
        }
        foreach (var (label, key, speed, strength) in new[] { ("Edge lighting", "lights", 0.75, 0.55), ("Hue shifts", "hue", 1, 0.65) })
        {
            if (!shows) break;
            movement.Add(Channel(label, key));
            if (motion.Is(key)) movement.AddRange([Slide("Speed", key + "Speed", speed, 0.25, 2, times: true), Slide("Strength", key + "Strength", strength)]);
        }

        TextBlock? legend = null;
        if (studio.Settings.Text("waveform") is not (null or "off"))
        {
            legend = Ui.Text("");
            foreach (var (label, colour) in new[] { "Peak", "Bass", "Voice", "Melody", "Quiet" }.Zip(studio.Equaliser))
            {
                legend.Inlines.Add(new Run("● ") { Foreground = new SolidColorBrush(Ui.Parse(colour)) });
                legend.Inlines.Add(label + "   ");
            }
        }
        var strobe = EffectRules.IsStrobing(studio.Settings);
        movement.AddRange(
        [
            Ui.Button(strobe ? "Disable Extreme Strobe" : "Enable Extreme Strobe…", () =>
            {
                if (strobe || Ui.Ask(this, "Enable Extreme Strobe?", "Rapid full-frame flashes can trigger seizures. Warn viewers before sharing an export.", "Enable Extreme Strobe") is not null)
                    studio.Change(changed => EffectRules.Strobe(!strobe, changed, motion));
            }),
            Ui.Note("Rapid full-frame flashes on every beat, in the preview too. Seizure risk.", warning: true)
        ]);
        return
        [
            .. DirectorSections(), Ui.Section("Motion & light", movement),
            Ui.Section("Equaliser", [Pick("Equaliser", "waveform", [("off", "Off"), ("center", "Centred"), ("bottom", "Bottom"), ("side", "Right side")], rebuild: true), legend]),
            OlderAutomationSection()
        ];
    }
}
