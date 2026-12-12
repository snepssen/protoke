using System.Text.Json;

namespace Protoke.Engine;

public sealed record RenderStatistics(int Total, PopularLook[] Popular, EffectCount[] Choices,
                                      EffectCount[] Effects, SavedPreset[] Presets);
public sealed record PopularLook(string Id, RecordedLook Settings, int Count);
public sealed record EffectCount(string Key, int Count);
public sealed record SavedPreset(string Name, RecordedLook Settings);

public sealed record RecordedLook : FaceOptions
{
    public string? Format { get; init; }
    public string? Font { get; init; }
    public string? SizeMode { get; init; }
    public string? Waveform { get; init; }
    public string? LyricPalette { get; init; }
    public string? Accent { get; init; }
    public string? Active { get; init; }
    public string? Inactive { get; init; }
    public string[]? ActiveColors { get; init; }
    public string[]? EffectColors { get; init; }
    public string? PartyEffect { get; init; }
    public MotionSettings? MotionControls { get; init; }
    public string? VisualMode { get; init; }
    public bool? ExtremeMode { get; init; }
    public int? Bpm { get; init; }
    public bool? SmartSize { get; init; }
    public string? Spacing { get; init; }
    public int? LineCount { get; init; }
    public string? LyricPosition { get; init; }
    public bool? SeparateVocals { get; init; }
    public string? SeparationQuality { get; init; }
    public string? AutomationPreset { get; init; }
    public string? StemMode { get; init; }
    public string? AcousticQuality { get; init; }
    public double? AutomationIntensity { get; init; }
    public JsonElement[]? AutomationRoutes { get; init; }
}
