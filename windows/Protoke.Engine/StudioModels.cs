using System.Globalization;
using System.Text.Json.Serialization;

namespace Protoke.Engine;

public sealed class Song
{
    public required string Audio { get; init; }
    public string? Cover { get; set; }
    public string? Lyrics { get; set; }
    public bool Face { get; set; }

    [JsonIgnore] public string Name => Path.GetFileNameWithoutExtension(Audio);
    [JsonIgnore] public string ArtworkName => Cover is null ? "Choose artwork…" : Path.GetFileName(Cover);
    [JsonIgnore] public string LyricsName => Lyrics is null ? "Use transcription" : Path.GetFileName(Lyrics);
}

public sealed record Assets(Song[] Items);
public sealed record ExpandedPaths(string[] Paths, string? Error);
public sealed record StudioJobId(string JobId);
public sealed record RenderDevice(string Name, string Backend, bool Software);
public sealed record RenderCapabilities(bool Ready, string Backend, string? Problem, RenderDevice? Renderer);
public sealed record EngineOption(string Name, string Label, bool Available);

public sealed record StudioDefaults(
    bool Ffmpeg, string FfmpegHint, string Format, string Font, string SizeMode, string Waveform, string Engine,
    string Accent, string Active, string Inactive, string LyricPalette, int Bpm, string PartyEffect,
    bool SeparateVocals, EngineOption[] Engines, Dictionary<string, string> MotionOptions, MotionSettings MotionDefaults)
{
    public string[]? AutomationPresets { get; init; }
    public string? FaceColor { get; init; }
    public string? FacePlacement { get; init; }
    public string? FaceStyle { get; init; }
    public string? FaceExpression { get; init; }
    public double? FaceScale { get; init; }
    public double? FaceMotion { get; init; }
    public double? FaceBlink { get; init; }
    public int? FaceColumns { get; init; }
    public bool? FaceGlow { get; init; }
    public bool? FaceVocals { get; init; }
    public string[] FacePlacements { get; init; } = [];
    public Dictionary<string, double> FacePlacementRatios { get; init; } = [];
    public string[] FaceStyles { get; init; } = [];
    [JsonPropertyName("faceDials")]
    public Dictionary<string, Dictionary<string, double[]>> DialLimits { get; init; } = [];

    public FaceOptions CreateFaceOptions() => new()
    {
        FaceColor = FaceColor, FacePlacement = FacePlacement, FaceStyle = FaceStyle, FaceExpression = FaceExpression,
        FaceScale = FaceScale, FaceMotion = FaceMotion, FaceBlink = FaceBlink, FaceColumns = FaceColumns,
        FaceGlow = FaceGlow, FaceVocals = FaceVocals
    };
}

public sealed record StudioJob(
    string Id, string Status, string Stage, double Progress, string Current, int ItemIndex,
    bool Preparing, bool Rendering, bool CancelRequested, string[] Log, string[] Errors, RenderSummary?[] Review)
{
    public bool Running => Status == "running";
    public int Pending => Review.Sum(row => row?.Remaining ?? 0);
}

public sealed record RenderSummary(
    string Name, string State, string? Output, string? Error, double? Duration, int? Remaining,
    string? Format, string? Waveform, bool? Face, string? Cover, string? Lyrics);

public sealed record StudioTrack(
    LyricWord[] Words, WordFocus? Focus, int? PendingWord, bool? CanEditWords,
    RenderSummary Summary, bool VocalPreview, Visuals? Visuals);

public sealed record Visuals(double[] Wave, double WaveRate, double[]? VocalWave);
public sealed record LyricWord(string Text, double Start, double End);
public sealed record WordFocus(int Index, string Text, double Low, double High, double Start, double End);

public readonly record struct WordTiming(double Start, double End)
{
    public const double Minimum = 0.06;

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
        if (last - first + 0.00051 < Minimum || focus.High - focus.Low + 1e-8 < Minimum)
            return false;
        timing = new WordTiming(first, Math.Min(focus.High, Math.Max(last, first + Minimum)));
        return true;
    }
}
