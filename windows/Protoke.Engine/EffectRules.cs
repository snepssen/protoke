namespace Protoke.Engine;

public sealed record DirectorEffect(string Id, string Title, string About, string Strength);

/// <summary>What the switches of the Effects tab do to the settings, with the same rules as EffectRules.swift.</summary>
public static class EffectRules
{
    private static Settings Row(string effect, Settings settings) => settings.Fields("directorEffects")?.Fields(effect) ?? [];
    private static void Change(string effect, string key, object value, Settings settings)
    {
        var (all, own) = (settings.Fields("directorEffects") ?? [], Row(effect, settings));
        own.Put(key, value);
        all.Put(effect, own);
        settings.Put("directorEffects", all);
    }

    public static bool KeepsOlderArrangement(Settings settings) => settings.Text("directorGeneration") is "e54" or "e27";
    public static bool ShowsArtwork(Settings settings, bool hasArtwork) => settings.Text("compositionMode") is not ("protogen" or "legacy") && hasArtwork;

    /// <summary>What the director can draw for this composition. Empty where an older arrangement or a still picture draws none of it.</summary>
    public static IEnumerable<DirectorEffect> Shown(IEnumerable<DirectorEffect> all, Settings settings, bool hasArtwork)
    {
        if (!settings.Is("director") || KeepsOlderArrangement(settings) || settings.Text("compositionMode") == "legacy") return [];
        var isArtwork = ShowsArtwork(settings, hasArtwork);
        if (isArtwork && settings.Text("directorArtwork") == "static") return [];
        string[] names = isArtwork ? ["lamps", "subjects", "sky", "snow", "haze", "glow"] : ["ribbons", "bars", "backdrop", "glow"];
        return all.Where(effect => names.Contains(effect.Id));
    }

    public static bool IsOn(string effect, Settings settings)
    {
        var isShown = Row(effect, settings).Flag("on") ?? true;
        return isShown && effect switch
        {
            "ribbons" => settings.Text("directorLook") != "relay", "bars" => settings.Text("directorLook") != "silk",
            "subjects" => settings.Text("directorArtwork") == "depth", _ => true
        };
    }

    /// <summary>Ribbons and bars share the stage: with one of them off, the director arranges the song for the other alone.</summary>
    public static void Turn(string effect, bool on, Settings settings)
    {
        if (effect is "ribbons" or "bars")
        {
            var other = effect == "ribbons" ? "bars" : "ribbons";
            var hasOther = IsOn(other, settings);
            Change(effect, "on", on, settings);
            Change(other, "on", hasOther, settings);
            var ribbons = effect == "ribbons" ? on : hasOther;
            settings.Put("directorLook", on == hasOther ? "auto" : ribbons ? "silk" : "relay");
            return;
        }
        Change(effect, "on", on, settings);
        if (effect == "subjects") settings.Put("directorArtwork", on ? "depth" : "protect");
    }

    public static double Amount(string effect, Settings settings) => Row(effect, settings).Number("amount") ?? 1;
    public static void SetAmount(string effect, double value, Settings settings) => Change(effect, "amount", value, settings);

    /// <summary>Whether Motion &amp; light draws. Under the director it is a choice of its own, so songs keep the picture they were saved with.</summary>
    public static bool ShowsMotion(Settings settings) => !settings.Is("director") || settings.Is("directorMotion");
    /// <summary>Songs saved with one of the retired musical presets keep it until somebody removes it. The director replaces it.</summary>
    public static bool HasOlderAutomation(Settings settings) => settings.Text("automationPreset") is not (null or "off") || settings.Rows("automationRoutes").Length > 0;
    /// <summary>A video that follows the music makes sense without lyrics.</summary>
    public static bool CanSkipLyrics(Settings settings) => settings.Is("director") || settings.Text("visualMode") == "party";
    public static bool IsStrobing(Settings settings) => settings.Is("extremeMode") && ShowsMotion(settings);

    /// <summary>The strobe belongs to Motion &amp; light and brings it along.</summary>
    public static void Strobe(bool on, Settings settings, Settings motion)
    {
        settings.Put("extremeMode", on);
        if (!on) return;
        if (settings.Is("director")) settings.Put("directorMotion", true);
        if (settings.Fields("motionControls") is null) settings.Put("motionControls", motion);
    }
}
