using System.Text.Json;
using System.Text.Json.Serialization;

namespace Protoke.Engine;

public sealed record MotionSettings(
    bool Frame, double FrameSpeed, double FrameStrength,
    bool Lights, double LightsSpeed, double LightsStrength,
    bool Hue, double HueSpeed, double HueStrength,
    string[] Enabled);

public sealed record LookSettings(
    Song[] Tracks, string? Cover, string? OutputDir,
    string Format, string SizeMode, string Waveform, string Font, string Engine,
    string LyricPalette, string Accent, string Active, string Inactive, string[] ActiveColors, string[] EffectColors,
    string PartyEffect, MotionSettings? MotionControls, int Bpm, bool ExtremeMode,
    bool ReuseJson, bool SeparateVocals) : FaceOptions
{
    public bool Interruptible => true;
    public double? Position { get; init; }
    public bool PreviewStrobe { get; init; }
    public string Renderer { get; init; } = "automatic";
    public string AutomationPreset { get; init; } = "off";
    public string StemMode { get; init; } = "automatic";
    public string AcousticQuality { get; init; } = "standard";
    public double AutomationIntensity { get; init; } = 1;
    public JsonElement[]? AutomationRoutes { get; init; }
    public bool VisualOverride { get; init; }
    public bool? Recognise { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? VisualMode { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? SmartSize { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? Spacing { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public int? LineCount { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? LyricPosition { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? SeparationQuality { get; init; }

    public LookSettings WithFace(FaceOptions face) => this with
    {
        FaceColor = face.FaceColor, FacePlacement = face.FacePlacement, FaceStyle = face.FaceStyle,
        FaceExpression = face.FaceExpression, FaceScale = face.FaceScale, FaceMotion = face.FaceMotion,
        FaceBlink = face.FaceBlink, FaceColumns = face.FaceColumns, FaceGlow = face.FaceGlow,
        FaceVocals = face.FaceVocals, FaceDials = face.FaceDials
    };
}

public sealed record LyricPalette(string Name, string[] Colours)
{
    // The named palettes and colour roles mirror ProtokeCore's StudioPalette.
    public static IReadOnlyList<LyricPalette> Themes { get; } =
    [
        new("Custom", []),
        new("Default", ["#FFD400", "#FFFFFF", "#8A99A8", "#A7EAFF", "#FFD1EF", "#A5F2D1"]),
        new("Christmas", ["#FF676B", "#F4FFF5", "#9AADA2", "#A6F2B2", "#FFE1A0", "#CEF5ED"]),
        new("Halloween", ["#FF9B3D", "#F1DCFF", "#AC94B3", "#E1B5FF", "#BDE696", "#FFB8CE"]),
        new("Spring", ["#A5E26F", "#FFF0FA", "#A4A59F", "#FFAED7", "#CFF2FF", "#E1D3FF"]),
        new("Summer", ["#FFDA57", "#FFF5DC", "#A1B7BB", "#A3F4ED", "#FFABC0", "#A0E3FF"]),
        new("Autumn", ["#FF9C55", "#FFE9CC", "#B0A090", "#FFC3A0", "#F4C8DB", "#E2EBB1"]),
        new("Winter", ["#73DCFF", "#F2FAFF", "#99ADC4", "#C0D8FF", "#E5D4FF", "#C6F4EE"]),
        new("Rave", ["#40FFD7", "#F9F2FF", "#9F9ABD", "#FF80E6", "#E4FF79", "#A1A1FF"])
    ];

    public string Key => Name.ToLowerInvariant();

    public string[] EqualiserColours(string accent, string active, string inactive) =>
        [accent, Colours.Length == 0 ? "#8DCFFF" : Colours[3], active,
                 Colours.Length == 0 ? "#C2A3EC" : Colours[4], inactive];

    public string[] ActiveColours(string accent, string active, string inactive)
    {
        var choices = Colours.Length == 0 ? Themes[1].Colours : Colours;
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { accent, inactive };
        return new[] { active }.Concat(choices.Skip(3)).Where(seen.Add).ToArray();
    }

    public static string? ParseHex(string input)
    {
        var hex = input.Trim();
        if (hex.StartsWith('#')) hex = hex[1..];
        return hex.Length == 6 && hex.All(Uri.IsHexDigit) ? "#" + hex.ToUpperInvariant() : null;
    }
}
