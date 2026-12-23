using System.Globalization;
using System.Text.Json.Serialization;

namespace Protoke.Engine;

public sealed class Song
{
    public required string Audio { get; init; }
    public string? Cover { get; set; }
    public string? Lyrics { get; set; }
    public string? Vocals { get; set; }
    public string? LyricsText { get; set; }
    public bool Face { get; set; }
    /// <summary>The saved project that owns this audio, when it was found or imported.</summary>
    public string? Project { get; init; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public Dictionary<string, string[]>? Alternatives { get; init; }
    [JsonIgnore] public string Name => Path.GetFileNameWithoutExtension(Audio);
}

public sealed record MissingFile(string Id, string Title, string Name, bool Changed);
public sealed record FoundSongs(Song[]? Songs, string? Manifest, MissingFile[]? Missing);
public sealed record StudioJobId(string JobId);
public sealed record WindowRules(string[] Redraw, string[] Redirect, string[] Director, string[] Song, string[] Palettes,
                                 Dictionary<string, string> Status, string[] FellShort);
public sealed record Recoloured(Settings Settings, string[] Equaliser);

public sealed record StudioJob(
    string Id, string Status, string Stage, double Progress, string Current, int ItemIndex,
    bool? Preparing, bool? Rendering, bool? CancelRequested, string[] Log, string[] Errors, RenderSummary?[] Review)
{
    public bool Running => Status == "running";
    public int Pending => Review.Sum(row => row?.Remaining ?? 0);
}

public sealed record RenderSummary(string Name, string? State, string? Output, string? Error, double? Duration, int? Remaining)
{
    public PerformanceSummary? Performance { get; init; }
    public AcousticSource[]? AcousticSources { get; init; }
    public string[]? AcousticWarnings { get; init; }
    public AnalysisStage[]? Stages { get; init; }
    public string? StageSummary { get; init; }
}

public sealed record PerformanceSummary(string Analysis, int Unresolved, int? Added, int? Repeated, int? Fragments);
public sealed record AcousticSource(string Id, string Origin);
public sealed record AnalysisStage(string Stage, string Title, string Status, string? Detail, int? Words, int? WordsWithSounds, int? Events);
public sealed record AcousticPilot(string Status, string? Mode);

public sealed record StudioTrack(
    LyricWord[] Words, WordFocus? Focus, int? PendingWord, bool? CanEditWords,
    RenderSummary Summary, bool VocalPreview, Visuals? Visuals, Settings Settings)
{
    public AcousticPilot? AcousticPilot { get; init; }
    public string? KaraokeMode { get; init; }
    public bool? GeneratedTimeline { get; init; }
    public bool? CanCompareSource { get; init; }
    public string? TimingSource { get; init; }
}

public sealed record Visuals(double[] Wave, double WaveRate, double[]? VocalWave);
public sealed record LyricWord(string Text, double Start, double End, string? Kind = null, string? TimingStatus = null, string? Presentation = null);
public sealed record WordFocus(int Index, string Text, double Low, double High, double Start, double End,
                               string? Previous = null, string? Next = null, int? LeftAnchor = null, int? RightAnchor = null);

public sealed record FacePreset(string Name, string Label, bool Builtin, Settings Dials);
public sealed record FaceCatalogue(FacePreset[] Presets);
public sealed record FaceFrame(double[][][] Shapes, double[] Offset, double Tilt);
public sealed record FaceAnimation(FaceFrame[] Frames, double Fps, double Unit);

public sealed record RenderStatistics(int Total, PopularLook[] Popular, EffectCount[] Choices, EffectCount[] Effects, SavedPreset[] Presets);
public sealed record PopularLook(string Id, Settings Settings, int Count);
public sealed record EffectCount(string Key, int Count);
public sealed record SavedPreset(string Name, Settings Settings);

/// <summary>A word's time while it is edited, inside the room its neighbours leave.</summary>
public readonly record struct WordTiming(double Start, double End)
{
    public const double Minimum = 0.06;

    public static bool CanEdit(WordFocus focus) => focus.High - focus.Low + 1e-8 >= Minimum;

    public static bool TryParsePart(string input, out double seconds)
    {
        seconds = 0;
        var parts = input.Trim().Split(':');
        if (parts.Length is < 1 or > 2 ||
            !double.TryParse(parts[^1], NumberStyles.Float, CultureInfo.InvariantCulture, out var time) ||
            !double.IsFinite(time) || time < 0)
            return false;
        if (parts.Length == 1)
        {
            seconds = time;
            return true;
        }

        if (time >= 60 || !int.TryParse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture, out var minutes))
            return false;
        seconds = minutes * 60.0 + time;
        return true;
    }

    public static bool TryCreate(WordFocus focus, string start, string end, out WordTiming timing)
    {
        timing = default;
        if (!TryParsePart(start, out var low) || !TryParsePart(end, out var high) ||
            low < focus.Low - 0.00051 || high > focus.High + 0.00051 || high - low + 0.00051 < Minimum)
            return false;

        // A three-digit display can round a duration or anchor by less than a millisecond.
        var first = Math.Clamp(low, focus.Low, Math.Max(focus.Low, focus.High - Minimum));
        var last = Math.Min(high, focus.High);
        if (last - first + 0.00051 < Minimum || !CanEdit(focus))
            return false;
        timing = new WordTiming(first, Math.Min(focus.High, Math.Max(last, first + Minimum)));
        return true;
    }
}
